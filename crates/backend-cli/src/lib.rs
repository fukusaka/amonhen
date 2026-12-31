//! `git` を起動して行う操作（デスクトップ向け）。書き込み系の操作は正しさと互換性を優先して
//! git 本体に任せる。読み取りでも、git の仕組み（untracked cache・fsmonitor）が効く status はここ。

mod archive;
mod bundle;
mod directory;
mod extras;
mod form;
mod held;
mod ops;
mod programs;
mod signing;
mod status;
mod submodule;
mod subtree;
mod verify;
mod watchman;

use amonhen_model::tr;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use amonhen_model::Result;

pub use amonhen_model::BundleInfo;
pub use bundle::{bundle_default_branch, bundle_info};
pub use directory::expand_home;
pub use held::{held_environment, runs_a_program};
pub use programs::programs;
pub use status::parse_status;
pub use verify::LocalVerifier;
pub use watchman::{run_hook as fsmonitor_watchman_hook, watchman};

/// status で git の fsmonitor を使うか。macOS と Windows は `git fsmonitor--daemon`、ほかの Unix（Linux・BSD）は
/// Watchman（`watchman.rs`）。
static FSMONITOR: AtomicBool = AtomicBool::new(false);

/// Linux・BSD で hook として起動するエンジン（`amonhen`）。決まっていなければ fsmonitor を使わない。
static FSMONITOR_ENGINE: Mutex<Option<PathBuf>> = Mutex::new(None);

/// git の `fsmonitor--daemon` がある OS か（macOS と Windows）。ほかでは Watchman を使う。
const FSMONITOR_DAEMON: bool = cfg!(any(target_os = "macos", target_os = "windows"));

/// status で fsmonitor を使うかを決める（アプリの設定から呼ぶ）。macOS と Windows はリポジトリごとに daemon が
/// 常駐し、`.git` にソケットを作る。Linux・BSD は Watchman がリポジトリを見張る。
pub fn set_fsmonitor(enabled: bool) {
    FSMONITOR.store(enabled, Ordering::Relaxed);
}

/// Linux・BSD で、Watchman の hook として git に起動させるエンジン（`amonhen` の実行ファイル）。エンジン自身なら
/// 自分のパス、コアを取り込んだ FE（GTK4 のアプリ）なら共有の daemon に使うエンジン。
pub fn set_fsmonitor_engine(engine: Option<PathBuf>) {
    *FSMONITOR_ENGINE.lock().unwrap() = engine;
}

/// この OS で fsmonitor を使えるか: macOS と Windows はいつも、Linux・BSD は PATH に `watchman` があり、git が
/// hook の版 2 を話すとき（git 2.26 から。それより古い git は版 1 しか使わない）。
pub fn fsmonitor_available() -> bool {
    FSMONITOR_DAEMON || watchman_usable()
}

/// Linux・BSD で、Watchman の hook を git に渡せるか。
fn watchman_usable() -> bool {
    watchman::watchman().is_some() && git_at_least(2, 26)
}

/// status に足す `-c` の設定（fsmonitor を使わなければ空）。Linux・BSD では hook をこの起動にだけ渡し、リポジトリの
/// 設定には書かない。
fn fsmonitor_config() -> Vec<String> {
    if !FSMONITOR.load(Ordering::Relaxed) {
        return Vec::new();
    }
    if FSMONITOR_DAEMON {
        return vec!["-c".into(), "core.fsmonitor=true".into()];
    }
    if !watchman_usable() {
        return Vec::new();
    }
    let Some(engine) = FSMONITOR_ENGINE.lock().unwrap().clone() else {
        return Vec::new();
    };
    vec![
        "-c".into(),
        format!("core.fsmonitor={}", watchman::hook_command(&engine)),
        "-c".into(),
        format!("core.fsmonitorHookVersion={}", watchman::HOOK_VERSION),
    ]
}

/// status の結果（untracked cache・fsmonitor の状態）を index に書き残す間隔。ふだんの status は
/// 利用者の git とロックを奪い合わないよう index に書かないので、ときどきだけ書いてキャッシュを新しくする。
const SAVE_STATUS_EVERY: Duration = Duration::from_secs(60);

/// Amon Hen のデータの置き場所（`${XDG_DATA_HOME:-~/.local/share}/amonhen`、Windows は `%LOCALAPPDATA%\amonhen`）。
/// エンジンの置き場所もここ（`amonhen install`）。
pub fn data_dir() -> Result<PathBuf> {
    if cfg!(windows) {
        let local =
            std::env::var_os("LOCALAPPDATA").ok_or_else(|| tr!("LOCALAPPDATA isn’t set"))?;
        return Ok(PathBuf::from(local).join("amonhen"));
    }
    if let Some(d) = std::env::var_os("XDG_DATA_HOME").filter(|d| !d.is_empty()) {
        return Ok(PathBuf::from(d).join("amonhen"));
    }
    let home = std::env::var_os("HOME").ok_or_else(|| tr!("HOME isn’t set"))?;
    Ok(PathBuf::from(home).join(".local/share/amonhen"))
}

/// この機械の「すべてのリポジトリ」の設定（`git config --global`）を読み書きするための、空のリポジトリ
/// （`<データの置き場所>/settings-repo`）。なければ `git init` で作る。エンジンがリポジトリなしで起動したとき
/// （`amonhen --stdio` だけ）と、アプリの Settings > Git がこれを開き、local の値は見ずに global だけを扱う。
pub fn settings_repository() -> Result<PathBuf> {
    let dir = data_dir()?.join("settings-repo");
    prepare_settings_repository(&dir)?;
    Ok(dir)
}

/// `dir` に設定のための空のリポジトリを用意する。選んだ git がなくても（`process::missing_git`）、自分で
/// 最小の形を置く。そうしないとエンジンが起動できず、SSH 先の Settings > Git > Programs で選び直せない。
fn prepare_settings_repository(dir: &std::path::Path) -> Result<()> {
    if dir.join(".git").is_dir() {
        return Ok(());
    }
    std::fs::create_dir_all(dir)?;
    if amonhen_model::process::missing_git().is_some() {
        let git = dir.join(".git");
        for sub in ["objects", "refs/heads", "refs/tags"] {
            std::fs::create_dir_all(git.join(sub))?;
        }
        std::fs::write(git.join("HEAD"), "ref: refs/heads/main\n")?;
        std::fs::write(
            git.join("config"),
            "[core]\n\trepositoryformatversion = 0\n\tbare = false\n",
        )?;
        return Ok(());
    }
    let out = amonhen_model::process::command("git")
        .args(["init", "-q"])
        .current_dir(dir)
        .output()
        .map_err(|e| {
            tr!(
                "Couldn’t run git ({git}): {error}",
                git = amonhen_model::process::git_program().to_string_lossy(),
                error = e
            )
        })?;
    if !out.status.success() {
        return Err(tr!(
            "Couldn’t prepare the settings repository at {path}: {error}",
            path = dir.display(),
            error = String::from_utf8_lossy(&out.stderr).trim()
        )
        .into());
    }
    Ok(())
}

/// clone で取得する範囲と、取り出すもの（`clone`）。既定は git の既定（すべて取得し、すべて取り出す）。
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct CloneOptions {
    /// partial clone の `--filter`（`blob:none` なら、ファイルの中身は必要なときに取る）。サーバーが対応して
    /// いなければ、git はそう書いてふつうの clone をする（Activity の出力に残る）。
    pub filter: Option<String>,
    /// shallow clone の `--depth`（最近のこの数のコミットだけ取る。`file://` でない手元のパスでは git が無視する）。
    pub depth: Option<u32>,
    /// `--sparse`: 根のファイルだけを取り出す sparse checkout（cone mode）で始める（git 2.27 から）。
    pub sparse: bool,
    /// `-b`: 取り出すブランチ（タグなら detached）。bundle から clone するとき、bundle に HEAD がなければ選ばなくても
    /// main・master・最初のブランチを取り出す（git は何も取り出さない）。
    pub branch: Option<String>,
    /// `--recurse-submodules`: submodule も取り出す（git の既定は取り出さない）。
    pub recurse_submodules: bool,
}

/// sparse checkout で始める clone（`git clone --sparse`）が使える git の版。2.25 は URL を渡すと失敗し（2.26 で
/// 直った）、2.26 までは根にファイルがないと取り出しに失敗する。
const CLONE_SPARSE: (u32, u32) = (2, 27);

/// `url` を `dest`（まだないフォルダ）に clone する。`dest` の親で git を起動する（Activity に残る）。
pub fn clone(url: &str, dest: &std::path::Path, options: &CloneOptions) -> Result<()> {
    if options.sparse
        && let Some((a, b, c)) = git_version()
        && (a, b) < CLONE_SPARSE
    {
        return Err(tr!(
            "Needs git {needed} or later. This machine’s git is {version}.",
            needed = format!("{}.{}", CLONE_SPARSE.0, CLONE_SPARSE.1),
            version = format!("{a}.{b}.{c}"),
        )
        .into());
    }
    if options.depth == Some(0) {
        return Err(tr!("The number of commits to fetch must be 1 or more").into());
    }
    // bundle のファイルから: 前提のコミットがあれば clone できない（git は理由のわからないエラーで止まる）。HEAD が
    // なければ、取り出すブランチを決めておく。
    let mut branch = options.branch.clone();
    if let Some(info) = bundle_info(std::path::Path::new(url)) {
        if info.prerequisites > 0 {
            return Err(tr!(
                "This bundle has only the commits after ones it doesn’t include, so it can’t be cloned. Fetch it into a repository that has them"
            )
            .into());
        }
        if !info.head && branch.is_none() {
            branch = bundle_default_branch(&info);
        }
    }
    let parent = dest
        .parent()
        .ok_or_else(|| tr!("The clone destination folder is invalid"))?;
    std::fs::create_dir_all(parent)?;
    let name = dest
        .file_name()
        .and_then(|n| n.to_str())
        .ok_or_else(|| tr!("The clone destination folder’s name is invalid"))?;
    let filter = options.filter.as_ref().map(|f| format!("--filter={f}"));
    let depth = options.depth.map(|n| n.to_string());
    let mut args = vec!["clone"];
    if let Some(filter) = &filter {
        args.push(filter);
    }
    if let Some(depth) = &depth {
        args.extend(["--depth", depth]);
    }
    if options.sparse {
        args.push("--sparse");
    }
    if let Some(branch) = &branch {
        args.extend(["-b", branch]);
    }
    if options.recurse_submodules {
        args.push("--recurse-submodules");
    }
    args.extend(["--", url, name]);
    Git::new(parent).write(&args)?;
    if options.sparse {
        // git 2.36 までの `clone --sparse` は cone mode でないパターン（根のファイルだけ）で始める。フォルダで
        // 選べるよう（`sparse_checkout`）、同じ中身のまま cone mode にする。
        let git = Git::new(dest);
        if git.repository_form()?.sparse.is_some_and(|s| !s.cone) {
            git.init_sparse_cone()?;
        }
    }
    Ok(())
}

/// リポジトリの一覧に出す軽い状態（`Git::peek`）。
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Peek {
    /// 今のブランチ。detached なら None。
    pub branch: Option<String>,
    pub upstream: bool,
    pub ahead: u32,
    pub behind: u32,
    /// 変更のあるファイルの数（untracked も数える）。
    pub changed: u32,
    /// HEAD のコミットの日時（UNIX 時間、コミッターの日時）と件名。まだコミットがなければ None。
    pub last_commit: Option<(i64, String)>,
}

/// 1 つのリポジトリで git を実行する。
#[derive(Clone, Debug)]
pub struct Git {
    workdir: PathBuf,
    /// status の結果を最後に index に書き残した時刻。
    status_saved: Arc<Mutex<Option<Instant>>>,
    /// ほかの worktree の変更の数と、その変化の見張り（`Operations::worktree_changes`）。
    pub(crate) worktrees: Arc<Mutex<ops::WorktreeCounts>>,
}

impl Git {
    pub fn new(workdir: impl Into<PathBuf>) -> Self {
        Self {
            workdir: workdir.into(),
            status_saved: Arc::default(),
            worktrees: Arc::default(),
        }
    }

    pub fn workdir(&self) -> &Path {
        &self.workdir
    }

    /// `args` の git。リポジトリ自身の設定やフックが動かすプログラムは、許可していなければ止める（`held`）。
    pub(crate) fn command(&self, args: &[&str]) -> Command {
        let hold = held::Hold::needed(&self.workdir, args);
        let mut cmd = amonhen_model::process::command("git");
        cmd.current_dir(&self.workdir)
            // 利用者の端末に依存しない出力にする。
            .env("LC_ALL", "C")
            .env("GIT_TERMINAL_PROMPT", "0")
            .args(["-c", "core.quotepath=off", "-c", "color.ui=false"]);
        match hold {
            Some(hold) => {
                hold.apply(&mut cmd);
                cmd.args(hold.arguments(args));
            }
            None => {
                cmd.args(args);
            }
        }
        // 端末がないので、資格情報は FE が渡した askpass（ダイアログ）で尋ねる。git は GIT_ASKPASS を、git が動かす
        // ssh は SSH_ASKPASS を使う（ssh は端末がなくても使うよう SSH_ASKPASS_REQUIRE）。
        if let Some(askpass) = amonhen_model::process::var_os("AMONHEN_ASKPASS") {
            cmd.env("GIT_ASKPASS", &askpass)
                .env("SSH_ASKPASS", &askpass)
                .env("SSH_ASKPASS_REQUIRE", "prefer");
        }
        cmd
    }

    /// rebase で、積み重ねたブランチも一緒に動かすか（`--update-refs`）。git 2.38 から。利用者が
    /// `rebase.updateRefs` を true にしているときだけ動かす（git の既定はオフ）。
    pub fn updates_refs_in_rebase(&self) -> bool {
        git_at_least(2, 38) && self.rebase_update_refs_on()
    }

    /// `rebase.updateRefs` が true に設定されている。
    fn rebase_update_refs_on(&self) -> bool {
        self.read(&["config", "--bool", "--get", "rebase.updateRefs"])
            .is_ok_and(|out| String::from_utf8_lossy(&out).trim() == "true")
    }

    /// 読み取り系。利用者自身の git 操作とロックを奪い合わないよう、任意のロックを取らない。
    pub fn read(&self, args: &[&str]) -> Result<Vec<u8>> {
        let mut cmd = self.command(args);
        cmd.env("GIT_OPTIONAL_LOCKS", "0");
        run(cmd, None)
    }

    /// リポジトリの一覧に出す、軽い状態（ブランチ・上流との差・変更のあるファイルの数）。untracked のファイルも
    /// Working Copy と同じく 1 つずつ数え（[`Git::status`] と同じ untracked cache を使う）、ロックは取らない
    /// （一覧の行ごとに裏で呼ぶ）。
    pub fn peek(&self) -> Result<Peek> {
        let out = self.read(&[
            "-c",
            "core.untrackedCache=true",
            "-c",
            "status.showUntrackedFiles=all",
            "status",
            "--porcelain=v2",
            "--branch",
            "--untracked-files=all",
        ])?;
        let mut peek = Peek::default();
        for line in String::from_utf8_lossy(&out).lines() {
            if let Some(head) = line.strip_prefix("# branch.head ") {
                peek.branch = (head != "(detached)").then(|| head.to_owned());
            } else if line.starts_with("# branch.upstream ") {
                peek.upstream = true;
            } else if let Some(ab) = line.strip_prefix("# branch.ab ") {
                for part in ab.split(' ') {
                    if let Some(n) = part.strip_prefix('+') {
                        peek.ahead = n.parse().unwrap_or(0);
                    } else if let Some(n) = part.strip_prefix('-') {
                        peek.behind = n.parse().unwrap_or(0);
                    }
                }
            } else if !line.starts_with('#') && !line.is_empty() {
                peek.changed += 1;
            }
        }
        // 最後のコミット（一覧で、いつ何をしたリポジトリかを見渡すため）。まだコミットがなければ失敗するので無視する。
        if let Ok(out) = self.read(&["log", "-1", "--format=%ct%x09%s"]) {
            let text = String::from_utf8_lossy(&out);
            if let Some((time, subject)) = text.trim_end().split_once('\t') {
                peek.last_commit = time.parse().ok().map(|t| (t, subject.to_owned()));
            }
        }
        Ok(peek)
    }

    /// 書き込み系。
    pub fn write(&self, args: &[&str]) -> Result<Vec<u8>> {
        retry_on_index_lock(args, || run(self.command(args), None))
    }

    /// 読み取り系で、標準入力を渡す。
    pub fn read_with_input(&self, args: &[&str], input: &[u8]) -> Result<Vec<u8>> {
        let mut cmd = self.command(args);
        cmd.env("GIT_OPTIONAL_LOCKS", "0");
        run(cmd, Some(input))
    }

    /// 書き込み系で、標準入力を渡す。
    pub fn write_with_input(&self, args: &[&str], input: &[u8]) -> Result<Vec<u8>> {
        retry_on_index_lock(args, || run(self.command(args), Some(input)))
    }

    /// 読み取り系の `git log` で、出力を 1 行ずつ `on_line` に渡す（結果がなかなか出ない `log -G` でも、取り消しに応え、見つかった
    /// 分から使える）。`on_line` が false を返したら git を止めて `Ok` で戻る。`cancelled` なら止めて `Err`。
    pub fn stream_lines(
        &self,
        args: &[&str],
        input: String,
        cancelled: &dyn Fn() -> bool,
        on_line: &mut dyn FnMut(&str) -> bool,
    ) -> Result<()> {
        use std::io::BufRead;
        let mut cmd = self.command(args);
        cmd.env("GIT_OPTIONAL_LOCKS", "0")
            .stdin(std::process::Stdio::piped())
            .stdout(std::process::Stdio::piped())
            .stderr(std::process::Stdio::piped());
        held::refuse(&cmd)?;
        if let Some(reason) = amonhen_model::process::missing_git() {
            return Err(reason.into());
        }
        let mut child = cmd.spawn()?;
        let mut stderr = child.stderr.take().unwrap();
        let errors = std::thread::spawn(move || {
            let mut text = String::new();
            let _ = std::io::Read::read_to_string(&mut stderr, &mut text);
            text
        });
        let mut stdin = child.stdin.take().unwrap();
        std::thread::spawn(move || stdin.write_all(input.as_bytes()));
        // 読むのは別のスレッドで行い、待つあいだも取り消しを見る。
        let stdout = child.stdout.take().unwrap();
        let (tx, rx) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            for line in std::io::BufReader::new(stdout).lines() {
                let Ok(line) = line else { break };
                if tx.send(line).is_err() {
                    break;
                }
            }
        });
        loop {
            if cancelled() {
                kill_tree(&mut child);
                let _ = child.wait();
                return Err(amonhen_model::i18n::cancelled().into());
            }
            match rx.recv_timeout(std::time::Duration::from_millis(50)) {
                Ok(line) => {
                    if !on_line(&line) {
                        kill_tree(&mut child);
                        let _ = child.wait();
                        return Ok(());
                    }
                }
                Err(std::sync::mpsc::RecvTimeoutError::Timeout) => {}
                Err(std::sync::mpsc::RecvTimeoutError::Disconnected) => break,
            }
        }
        let status = child.wait()?;
        if !status.success() {
            let message = errors.join().unwrap_or_default();
            return Err(tr!("git log failed: {message}", message = message.trim()).into());
        }
        Ok(())
    }
}

/// index の鍵を待つ長さ。ほかの git（エディタや利用者の端末の `git status` が index を書き残す、など）が一瞬だけ
/// 持っている鍵とぶつかったら、この長さまで待ってやり直す。
const INDEX_LOCK_WAIT: Duration = Duration::from_secs(1);

/// 「index.lock: File exists」で失敗したら、少し待ってやり直す。やり直すのは、始めに index の鍵を取り、取れなければ
/// 何も変えずに止まる命令だけ（rebase のように途中まで進んでから止まるものは、やり直すと別の失敗になる）。
fn retry_on_index_lock(args: &[&str], mut run: impl FnMut() -> Result<Vec<u8>>) -> Result<Vec<u8>> {
    let retries = args.iter().find(|a| !a.starts_with('-')).is_some_and(|a| {
        [
            "add",
            "apply",
            "checkout",
            "commit",
            "mv",
            "read-tree",
            "reset",
            "restore",
            "rm",
            "switch",
            "update-index",
        ]
        .contains(a)
    });
    let start = Instant::now();
    let mut wait = Duration::from_millis(50);
    loop {
        match run() {
            Err(e)
                if retries && index_locked(&e.to_string()) && start.elapsed() < INDEX_LOCK_WAIT =>
            {
                std::thread::sleep(wait);
                wait = (wait * 2).min(Duration::from_millis(200));
            }
            result => return result,
        }
    }
}

/// ほかの git が index の鍵を持っていて失敗した。
fn index_locked(message: &str) -> bool {
    message.contains("index.lock") && message.contains("File exists")
}

/// 設定のファイルが読めずに止まった git をやり直すまでの待ち。Windows の git は `.git/config` を `config.lock` で
/// 置き換えるので、ほかの git が書き換えているその一瞬に読みにいった git は、開けずに何もしないまま止まる。
const UNREADABLE_CONFIG_WAITS: [Duration; 3] = [
    Duration::from_millis(50),
    Duration::from_millis(150),
    Duration::from_millis(400),
];

/// 設定のファイルが読めずに git が止まったら、少し待ってやり直す（3 回まで）。そのときの git はまだ何もしていない
/// ので、やり直してよい。ほかの失敗はやり直さない。
fn retry_on_unreadable_config(
    mut once: impl FnMut() -> std::io::Result<std::process::Output>,
) -> std::io::Result<std::process::Output> {
    for wait in UNREADABLE_CONFIG_WAITS {
        let out = once()?;
        if out.status.success() || !config_unreadable(&out.stderr) {
            return Ok(out);
        }
        std::thread::sleep(wait);
    }
    once()
}

/// `cmd.output()` で、設定のファイルが読めずに止まったらやり直す。
pub(crate) fn output(cmd: &mut Command) -> std::io::Result<std::process::Output> {
    retry_on_unreadable_config(|| cmd.output())
}

/// ほかの git が書き換えている最中で、設定のファイルが読めなかった。
fn config_unreadable(stderr: &[u8]) -> bool {
    String::from_utf8_lossy(stderr)
        .contains("unknown error occurred while reading the configuration files")
}

/// git を実行し、Activity に記録する（どのリポジトリで、何を、どれだけかかったか）。
/// 作業ツリーごとの、書き込みの鍵。git の書き込みは共有で取り（同時に動いてよい）、status の結果を index に
/// 書き残すのは独り占めできたときだけにする（書き残すときは index の鍵を取るので、同じエンジンの書き込みと重なると、
/// 書き込みの側が「index.lock: File exists」で失敗する）。
fn writes_in(dir: &Path) -> Arc<std::sync::RwLock<()>> {
    static LOCKS: std::sync::OnceLock<
        Mutex<std::collections::HashMap<PathBuf, Arc<std::sync::RwLock<()>>>>,
    > = std::sync::OnceLock::new();
    LOCKS
        .get_or_init(Mutex::default)
        .lock()
        .unwrap()
        .entry(dir.to_path_buf())
        .or_default()
        .clone()
}

/// 書き込みなら、その作業ツリーの書き込みの鍵を共有で取る。`GIT_OPTIONAL_LOCKS` を決めてある git は取らない
/// （0 は読み取り、1 は鍵を自分で持っている status の書き残し）。
fn writing(cmd: &Command) -> Option<Arc<std::sync::RwLock<()>>> {
    if cmd.get_envs().any(|(k, _)| k == "GIT_OPTIONAL_LOCKS") {
        return None;
    }
    cmd.get_current_dir().map(writes_in)
}

fn run(cmd: Command, input: Option<&[u8]>) -> Result<Vec<u8>> {
    // 選んだ git がなければ、PATH の git に戻さずに止める。
    if let Some(reason) = amonhen_model::process::missing_git() {
        return Err(reason.into());
    }
    held::refuse(&cmd)?;
    let writes = writing(&cmd);
    let _writing = writes
        .as_ref()
        .map(|l| l.read().unwrap_or_else(|e| e.into_inner()));
    let repo = cmd
        .get_current_dir()
        .map(|d| d.to_string_lossy().into_owned())
        .unwrap_or_default();
    // `-c` の設定は毎回同じなので省く。
    let mut label = String::from("git");
    let mut args = cmd.get_args();
    while let Some(arg) = args.next() {
        if arg == "-c" {
            args.next();
            continue;
        }
        label.push(' ');
        label.push_str(&arg.to_string_lossy());
    }
    // ネットワークを使う操作は、進み具合を流しながら読み、取り消せるようにする。
    let subcommand = git_subcommand(&cmd);
    let network = subcommand
        .as_deref()
        .is_some_and(|a| ["fetch", "pull", "push", "clone", "ls-remote"].contains(&a));
    if network && !cmd.get_args().any(|a| a == "--") {
        // ls-remote は進み具合を出さない（`--progress` を受け付けない）。
        let progress = subcommand.as_deref() != Some("ls-remote");
        return amonhen_model::activity::track_with("git", &repo, label, |seq| {
            spawn_streaming(cmd, input, seq, progress)
        })
        .map_err(explain_old_git);
    }
    // `git submodule foreach` は、動かした命令の出力そのものが結果なので、標準出力も残す。
    let foreach =
        subcommand.as_deref() == Some("submodule") && cmd.get_args().any(|a| a == "foreach");
    amonhen_model::activity::track_with("git", &repo, label, |seq| {
        let (out, err) = spawn_with_stderr(cmd, input)?;
        // 成功しても hooks などが標準エラーに書いていれば、記録に残す（コミットの後に見せる）。
        let err = String::from_utf8_lossy(&err);
        let shown = if foreach {
            format!("{}{err}", String::from_utf8_lossy(&out))
        } else {
            err.into_owned()
        };
        if !shown.trim().is_empty() {
            amonhen_model::activity::set_output(seq, shown.trim());
        }
        Ok(out)
    })
    .map_err(explain_old_git)
}

/// git を実行し、終わり方（成功したか）と標準出力・標準エラーを返す。失敗しても出力を読みたいとき（`verify-tag`
/// は検証できない署名で失敗し、そのわけを標準エラーに書く）。Activity には記録する。
fn run_lenient(mut cmd: Command) -> Result<(bool, Vec<u8>, Vec<u8>)> {
    if let Some(reason) = amonhen_model::process::missing_git() {
        return Err(reason.into());
    }
    held::refuse(&cmd)?;
    let writes = writing(&cmd);
    let _writing = writes
        .as_ref()
        .map(|l| l.read().unwrap_or_else(|e| e.into_inner()));
    let repo = cmd
        .get_current_dir()
        .map(|d| d.to_string_lossy().into_owned())
        .unwrap_or_default();
    let mut label = String::from("git");
    let mut args = cmd.get_args();
    while let Some(arg) = args.next() {
        if arg == "-c" {
            args.next();
            continue;
        }
        label.push(' ');
        label.push_str(&arg.to_string_lossy());
    }
    amonhen_model::activity::track_with("git", &repo, label, |seq| {
        cmd.stdin(Stdio::null());
        let out = output(&mut cmd)?;
        let err = String::from_utf8_lossy(&out.stderr);
        if !err.trim().is_empty() {
            amonhen_model::activity::set_output(seq, err.trim());
        }
        Ok::<_, amonhen_model::Error>((out.status.success(), out.stdout, out.stderr))
    })
}

/// Amon Hen が使う git の最低の版（`git switch` が 2.23 から）。それより新しい機能は、版を見て古いやり方に戻す。
pub const MIN_GIT_VERSION: (u32, u32) = (2, 23);

/// `git` の版（`git version` の数の 3 つ）。読めなければ `None`。使う git（`AMONHEN_GIT`）ごとに 1 回だけ調べる。
pub fn git_version() -> Option<(u32, u32, u32)> {
    // 使えない git は動かさない（macOS の /usr/bin/git なら、インストールのダイアログが出る）。覚えもしないので、
    // 入れたり選び直したりすれば、次に調べるときから読める。
    if amonhen_model::process::missing_git().is_some() {
        return None;
    }
    type Cached = Option<(std::ffi::OsString, Option<(u32, u32, u32)>)>;
    static VERSION: std::sync::Mutex<Cached> = std::sync::Mutex::new(None);
    let program = amonhen_model::process::git_program();
    let mut cached = VERSION.lock().unwrap_or_else(|e| e.into_inner());
    if let Some((p, v)) = cached.as_ref()
        && *p == program
    {
        return *v;
    }
    let version = amonhen_model::process::command("git")
        .arg("version")
        .output()
        .ok()
        .and_then(|out| parse_git_version(&String::from_utf8_lossy(&out.stdout)));
    *cached = Some((program, version));
    version
}

/// この機械の `path` のフォルダの中身（`~` 可。アプリがこの Mac のパスを選ぶシートで読む）。
pub fn list_directory(path: &str) -> Result<amonhen_model::Directory> {
    directory::list(path)
}

/// この機械で署名に使える鍵（`format` は openpgp・ssh・x509。アプリの Settings > Git の鍵の一覧）。
pub fn signing_keys(format: &str) -> Result<Vec<amonhen_model::SigningKey>> {
    Git::new(std::env::temp_dir()).signing_keys_for(format)
}

/// この機械のユーザー全体（`git config --global`）の `key` の値。なければ `None`。
pub fn global_config(key: &str) -> Result<Option<String>> {
    let git = Git::new(std::env::temp_dir());
    match git.read(&["config", "--global", "--get", key]) {
        Ok(out) => Ok(Some(String::from_utf8_lossy(&out).trim().to_owned())),
        // ない（終了コード 1）なら None。ほかの失敗は、もう一度一覧で確かめる。
        Err(_) if git.read(&["config", "--global", "--get-all", key]).is_err() => Ok(None),
        Err(e) => Err(e),
    }
}

/// この機械のユーザー全体（`git config --global`）の `key` を変える。`value` が None なら消す。
pub fn set_global_config(key: &str, value: Option<&str>) -> Result<()> {
    use amonhen_model::Operations;
    Git::new(std::env::temp_dir()).config_set_global(key, value)
}

/// git が `major.minor` 以上か（版を読めなければ新しいとみなす）。新しい機能は、これで見て古いやり方に戻す。
pub(crate) fn git_at_least(major: u32, minor: u32) -> bool {
    git_version().is_none_or(|(a, b, _)| (a, b) >= (major, minor))
}

/// `git version 2.39.5 (Apple Git-154)`・`git version 2.45.1.windows.1` などの、先頭の数を 3 つ読む。
fn parse_git_version(text: &str) -> Option<(u32, u32, u32)> {
    let rest = text.trim().strip_prefix("git version ")?;
    let mut numbers = rest
        .split(|c: char| !c.is_ascii_digit())
        .take_while(|part| !part.is_empty())
        .map(|part| part.parse::<u32>().ok());
    Some((
        numbers.next()??,
        numbers.next()??,
        numbers.next().flatten().unwrap_or(0),
    ))
}

/// git が失敗したとき、版が最低より古ければ、それが理由かもしれないと添える（古い git は知らない命令やオプションを
/// 分かりにくい言葉で断る）。取り消しには添えない。
fn explain_old_git(error: amonhen_model::Error) -> amonhen_model::Error {
    let message = error.to_string();
    match git_version() {
        Some((major, minor, patch))
            if (major, minor) < MIN_GIT_VERSION && !amonhen_model::i18n::is_cancelled(&message) =>
        {
            tr!(
                "{message}\n(git {version} is older than {minimum}, which Amon Hen needs. Update git.)",
                message = message,
                version = format!("{major}.{minor}.{patch}"),
                minimum = format!("{}.{}", MIN_GIT_VERSION.0, MIN_GIT_VERSION.1),
            )
            .into()
        }
        _ => error,
    }
}

/// ネットワークを使う git が、これだけ何も出さなければ止める（`--progress` なので、動いていれば数秒ごとに出す）。
const NETWORK_SILENCE: Duration = Duration::from_secs(120);
/// askpass（ダイアログ）があるときの上限。黙っているのは、人がダイアログに向かっている間かもしれない。
const NETWORK_SILENCE_WITH_ASKPASS: Duration = Duration::from_secs(600);

fn network_silence() -> Duration {
    if amonhen_model::process::var_os("AMONHEN_ASKPASS").is_some() {
        NETWORK_SILENCE_WITH_ASKPASS
    } else {
        NETWORK_SILENCE
    }
}

/// `--progress` を付けて実行し、標準エラーの進み具合（\r で上書きされる行）を Activity に書く。取り消しを
/// 頼まれたら git を止める。
fn spawn_streaming(
    mut cmd: Command,
    input: Option<&[u8]>,
    seq: u64,
    progress: bool,
) -> Result<Vec<u8>> {
    use amonhen_model::activity;
    use std::io::{Read, Write};
    if progress {
        cmd.arg("--progress");
    }
    cmd.stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .stdin(if input.is_some() {
            Stdio::piped()
        } else {
            Stdio::null()
        });
    // 取り消すときに git が起動した ssh なども止められるよう、別のプロセスグループにする。
    #[cfg(unix)]
    std::os::unix::process::CommandExt::process_group(&mut cmd, 0);
    let mut child = cmd.spawn()?;
    // 標準入力は別のスレッドで書く（大きくても、git が読みながら出力を詰まらせないように）。
    if let (Some(input), Some(mut stdin)) = (input, child.stdin.take()) {
        let input = input.to_vec();
        std::thread::spawn(move || stdin.write_all(&input));
    }
    activity::set_cancellable(seq);
    // 最後に標準エラーに何か出た時刻（始めてからのミリ秒）。認証の入力待ちなどで黙ったままのときに止める。
    let started = Instant::now();
    let heard = Arc::new(AtomicU64::new(0));
    let heard_in_thread = heard.clone();
    let mut stdout = child.stdout.take().unwrap();
    let mut stderr = child.stderr.take().unwrap();
    let out_thread = std::thread::spawn(move || {
        let mut buf = Vec::new();
        let _ = stdout.read_to_end(&mut buf);
        buf
    });
    // 標準エラーは、進み具合の行（\r 区切り）を拾いながら、ほかの行はエラーの文に残す。
    let err_thread = std::thread::spawn(move || {
        let mut all = Vec::new();
        let mut line = Vec::new();
        let mut chunk = [0u8; 4096];
        while let Ok(n) = stderr.read(&mut chunk) {
            if n == 0 {
                break;
            }
            heard_in_thread.store(started.elapsed().as_millis() as u64, Ordering::Relaxed);
            for &b in &chunk[..n] {
                if b == b'\r' || b == b'\n' {
                    let text = String::from_utf8_lossy(&line).trim().to_owned();
                    if !text.is_empty() {
                        if text.contains('%') || text.contains("objects") {
                            activity::set_progress(seq, &text);
                        }
                        if b == b'\n' {
                            all.extend_from_slice(text.as_bytes());
                            all.push(b'\n');
                        }
                    }
                    line.clear();
                } else {
                    line.push(b);
                }
            }
        }
        all
    });
    let status = loop {
        if let Some(status) = child.try_wait()? {
            break status;
        }
        // 止めたあとは、出力を読む 2 つのスレッドを待たない。git の子（git-remote-https・ssh・ext:: の
        // コマンド）が親より先に切り離されていると、Windows の taskkill /T はそれを殺せず、パイプを握ったまま
        // 残る。待つと、その子が終わるまで（ext::sleep 30 なら 30 秒）返らない。スレッドはパイプが閉じれば
        // 勝手に終わる。
        if activity::take_cancel(seq) {
            kill_tree(&mut child);
            let _ = child.wait();
            return Err(amonhen_model::i18n::cancelled().into());
        }
        // 読むスレッドは、ここで時刻を測った後にもっと新しい時刻を書きうる（そのときは黙っていない）。
        let silent =
            (started.elapsed().as_millis() as u64).saturating_sub(heard.load(Ordering::Relaxed));
        let limit = network_silence();
        if silent > limit.as_millis() as u64 {
            kill_tree(&mut child);
            let _ = child.wait();
            return Err(tr!(
                "Stopped after {seconds} seconds without a response. It may have been waiting for a sign-in (a password or passphrase dialog, or the SSH agent) or for the network",
                seconds = limit.as_secs()
            )
            .into());
        }
        std::thread::sleep(std::time::Duration::from_millis(50));
    };
    let out = out_thread.join().unwrap_or_default();
    let err = err_thread.join().unwrap_or_default();
    if !status.success() {
        // 進み具合の行（remote: Counting など）を除いた、最後の数行をエラーの文にする。
        let text = String::from_utf8_lossy(&err);
        let message = text
            .lines()
            .filter(|l| !l.contains('%'))
            .collect::<Vec<_>>()
            .join("\n")
            .trim()
            .to_owned();
        return Err(if message.is_empty() {
            silent_failure(&cmd, status)
        } else {
            amonhen_model::process::explain_agent(message)
        }
        .into());
    }
    Ok(out)
}

/// 何も言わずに失敗した git の文: どの命令が、どの終了コードで終えたか（`ExitStatus` の中身そのままにしない）。
fn silent_failure(cmd: &Command, status: std::process::ExitStatus) -> String {
    let Some(command) = git_subcommand(cmd) else {
        return match status.code() {
            Some(code) => tr!("git failed with exit code {code}", code = code),
            None => tr!("git was stopped"),
        };
    };
    if let Some(code) = status.code() {
        return tr!(
            "git {command} failed with exit code {code}",
            command = command,
            code = code
        );
    }
    #[cfg(unix)]
    if let Some(signal) = std::os::unix::process::ExitStatusExt::signal(&status) {
        return tr!(
            "git {command} was stopped by signal {signal}",
            command = command,
            signal = signal
        );
    }
    tr!("git {command} was stopped", command = command)
}

/// git の命令の名前（`-c key=value` や `-C dir` などの前置きを飛ばした最初の引数）。
fn git_subcommand(cmd: &Command) -> Option<String> {
    let mut args = cmd.get_args().map(|a| a.to_string_lossy().into_owned());
    while let Some(arg) = args.next() {
        match arg.as_str() {
            "-c" | "-C" | "--git-dir" | "--work-tree" | "--namespace" | "--config-env" => {
                args.next();
            }
            a if a.starts_with('-') => {}
            _ => return Some(arg),
        }
    }
    None
}

/// 実行して、標準出力と標準エラーを返す。失敗したら標準エラーの文を返す。
fn spawn_with_stderr(mut cmd: Command, input: Option<&[u8]>) -> Result<(Vec<u8>, Vec<u8>)> {
    cmd.stdout(Stdio::piped()).stderr(Stdio::piped());
    cmd.stdin(if input.is_some() {
        Stdio::piped()
    } else {
        Stdio::null()
    });
    let out = retry_on_unreadable_config(|| {
        let mut child = cmd.spawn()?;
        if let Some(input) = input {
            // 大きな入力で詰まらないよう、書き込みは別のスレッドで行う。
            let mut stdin = child.stdin.take().unwrap();
            let input = input.to_vec();
            std::thread::spawn(move || stdin.write_all(&input));
        }
        child.wait_with_output()
    })?;
    if !out.status.success() {
        let mut message = String::from_utf8_lossy(&out.stderr).trim().to_owned();
        // commit と merge は、失敗のわけ（何も stage していない、など）を標準出力の最後に書く。
        if message.is_empty() && matches!(git_subcommand(&cmd).as_deref(), Some("commit" | "merge"))
        {
            let stdout = String::from_utf8_lossy(&out.stdout);
            if let Some(last) = stdout.lines().rev().find(|l| !l.trim().is_empty()) {
                message = last.trim().to_owned();
            }
        }
        return Err(if message.is_empty() {
            silent_failure(&cmd, out.status)
        } else {
            amonhen_model::process::explain_agent(message)
        }
        .into());
    }
    Ok((out.stdout, out.stderr))
}

/// History の読み込み。
impl Git {
    /// `tips` から辿れ、`known_tips` からは辿れないコミット（`git rev-list`。commit-graph があれば速い）。
    pub fn commits_since(
        &self,
        tips: &[amonhen_model::Oid],
        known_tips: &[amonhen_model::Oid],
    ) -> Result<Vec<amonhen_model::RawCommit>> {
        // 起点は標準入力で渡す（ref が数千あっても引数の長さの制限にかからない）。
        let mut input = String::new();
        for t in tips {
            input.push_str(&format!("{t}\n"));
        }
        for k in known_tips {
            input.push_str(&format!("^{k}\n"));
        }
        let mut cmd = self.command(&["rev-list", "--stdin", "--parents", "--timestamp"]);
        cmd.env("GIT_OPTIONAL_LOCKS", "0");
        let out = run(cmd, Some(input.as_bytes()))?;
        // 1 行が「時刻 ID 親...」。
        Ok(String::from_utf8_lossy(&out)
            .lines()
            .filter_map(|line| {
                let mut words = line.split(' ');
                let time = words.next()?.parse().ok()?;
                let id = amonhen_model::Oid::from_hex(words.next()?)?;
                let parents = words.filter_map(amonhen_model::Oid::from_hex).collect();
                Some(amonhen_model::RawCommit {
                    id,
                    commit_time: time,
                    parents,
                })
            })
            .collect())
    }
}

/// 作業ツリーと index の操作。
impl Git {
    pub fn status(&self) -> Result<amonhen_model::Status> {
        // 追跡していないファイルを探した結果をディレクトリごとに覚えておく（untracked cache）。
        // `--untracked-files=all` と設定が揃っていないとキャッシュを使わないので、両方を渡す。
        let fsmonitor = fsmonitor_config();
        let mut args = vec![
            "-c",
            "core.untrackedCache=true",
            "-c",
            "status.showUntrackedFiles=all",
        ];
        args.extend(fsmonitor.iter().map(String::as_str));
        args.extend([
            "status",
            "--porcelain=v2",
            "-z",
            "--branch",
            "--untracked-files=all",
        ]);
        // 初めてと、前に書き残してから時間がたったときだけ、結果を index に書き残す（ロックは任意なので、
        // 取れなければ git は書かずに済ませる）。それ以外は書かずに、残してあるキャッシュを読むだけ。
        let save = {
            let mut saved = self.status_saved.lock().unwrap();
            let due = saved.is_none_or(|t| t.elapsed() >= SAVE_STATUS_EVERY);
            if due {
                *saved = Some(Instant::now());
            }
            due
        };
        // 書き残すのは、このエンジンの書き込みが動いていないときだけ（重なると、書き込みが index の鍵を取れずに失敗する）
        let writes = writes_in(&self.workdir);
        let alone = if save { writes.try_write().ok() } else { None };
        parse_status(&if alone.is_some() {
            let mut cmd = self.command(&args);
            cmd.env("GIT_OPTIONAL_LOCKS", "1");
            run(cmd, None)?
        } else {
            self.read(&args)?
        })
    }

    /// `paths` の変更（追加・削除を含む）を index に入れる。
    pub fn stage(&self, paths: &[&str]) -> Result<()> {
        let mut args = vec!["add", "-A", "--"];
        args.extend(paths);
        self.write(&args).map(drop)
    }

    /// `paths` を HEAD の状態に戻す（index だけ）。HEAD がなければ index から外す。
    pub fn unstage(&self, paths: &[&str]) -> Result<()> {
        let has_head = self.read(&["rev-parse", "-q", "--verify", "HEAD"]).is_ok();
        let mut args = if has_head {
            vec!["reset", "-q", "--"]
        } else {
            vec!["rm", "--cached", "-q", "-r", "--"]
        };
        args.extend(paths);
        self.write(&args).map(drop)
    }

    /// `path` の index の中身を `content` にする（行単位の stage・unstage に使う）。
    pub fn set_index_content(&self, path: &str, mode: u32, content: &[u8]) -> Result<()> {
        // 作業ツリーのファイルではないので、改行の変換などのフィルターは通さない。
        let oid =
            self.write_with_input(&["hash-object", "-w", "--no-filters", "--stdin"], content)?;
        let oid = String::from_utf8(oid)?;
        let entry = format!("{mode:o},{},{path}", oid.trim());
        self.write(&["update-index", "--add", "--cacheinfo", &entry])
            .map(drop)
    }

    /// stage した変更をコミットする。`amend` なら直前のコミットを作り直す。
    pub fn commit(&self, message: &str, amend: bool) -> Result<()> {
        let mut args = vec!["commit", "-q", "--cleanup=strip", "-F", "-"];
        if amend {
            args.push("--amend");
        }
        self.write_with_input(&args, message.as_bytes()).map(drop)
    }
}

/// 起動した git を、その子のプロセス（`git-remote-https`・ssh など）ごと止める。子が残ると、出力のパイプが閉じずに
/// 読み取りが終わらない。Unix はプロセスグループ（起動するときに分けてある）に、Windows は `taskkill /T` で。
pub(crate) fn kill_tree(child: &mut std::process::Child) {
    #[cfg(unix)]
    // SAFETY: 自分で起動したプロセスグループ（pid = グループの番号）にシグナルを送るだけ。
    unsafe {
        libc::kill(-(child.id() as i32), libc::SIGKILL);
    }
    #[cfg(windows)]
    let _ = amonhen_model::process::command("taskkill")
        .args(["/PID", &child.id().to_string(), "/T", "/F"])
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .status();
    let _ = child.kill();
}

#[cfg(test)]
#[allow(clippy::disallowed_methods)] // テストの git などはそのまま起動する
mod tests {
    use super::*;

    #[test]
    fn names_the_git_command_that_failed_silently() {
        let mut cmd = amonhen_model::process::command("git");
        cmd.args([
            "-c",
            "core.quotePath=false",
            "-C",
            "/x",
            "--no-optional-locks",
        ]);
        cmd.args(["rev-list", "--count", "a..b"]);
        assert_eq!(git_subcommand(&cmd).as_deref(), Some("rev-list"));
        let status = amonhen_model::process::command("git")
            .args([
                "rev-parse",
                "--verify",
                "--quiet",
                "no-such-ref-for-amonhen-test",
            ])
            .status()
            .unwrap();
        let message = silent_failure(&cmd, status);
        assert!(
            message.contains("rev-list") && message.contains('1'),
            "{message}"
        );
        assert!(!message.contains("ExitStatus"), "{message}");
        let mut bare = amonhen_model::process::command("git");
        bare.args(["--config-env", "core.x=VAR", "-c", "a=b"]);
        assert_eq!(git_subcommand(&bare), None);
        assert!(!silent_failure(&bare, status).contains("  "));
    }

    #[test]
    fn reads_the_git_version() {
        assert_eq!(
            parse_git_version("git version 2.39.5 (Apple Git-154)\n"),
            Some((2, 39, 5))
        );
        assert_eq!(
            parse_git_version("git version 2.45.1.windows.1"),
            Some((2, 45, 1))
        );
        assert_eq!(parse_git_version("git version 1.8.3.1"), Some((1, 8, 3)));
        assert_eq!(parse_git_version("git version 2.50"), Some((2, 50, 0)));
        assert_eq!(parse_git_version("usage: git"), None);
        assert!(git_version().is_some_and(|(major, minor, _)| (major, minor) >= MIN_GIT_VERSION));
    }

    /// 選んだ git がなくても、設定のための空のリポジトリはでき、git が読める形になっている。
    #[test]
    fn prepares_the_settings_repository_without_the_chosen_git() {
        amonhen_model::testing::isolate_from_user_settings();
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path().join("settings-repo");
        let env = amonhen_model::process::ClientEnv::from_vars([(
            "AMONHEN_GIT".to_owned(),
            tmp.path().join("no-git").display().to_string(),
        )]);
        amonhen_model::process::with_client_env(&env, || {
            prepare_settings_repository(&dir).unwrap();
        });
        let out = std::process::Command::new("git")
            .args(["rev-parse", "--is-inside-work-tree"])
            .current_dir(&dir)
            .output()
            .unwrap();
        assert_eq!(String::from_utf8_lossy(&out.stdout).trim(), "true");
    }

    fn repo() -> (tempfile::TempDir, Git) {
        amonhen_model::testing::isolate_from_user_settings();
        let tmp = tempfile::tempdir().unwrap();
        let git = Git::new(tmp.path());
        for args in [
            &["init", "-q"][..],
            &["symbolic-ref", "HEAD", "refs/heads/main"],
            &["config", "user.name", "a"],
            &["config", "user.email", "a@example.com"],
            // Windows の CI では autocrlf が有効で、取り出したファイルの改行が変わる。
            &["config", "core.autocrlf", "false"],
            // 利用者の global の設定でコミットに署名すると、並べて走らせたときに gpg が失敗することがある。
            &["config", "commit.gpgsign", "false"],
            &["config", "tag.gpgsign", "false"],
        ] {
            git.write(args).unwrap();
        }
        (tmp, git)
    }

    /// `stderr` を書いて `code` で終わる命令の、終わった結果。
    fn finished(code: i32, stderr: &str) -> std::process::Output {
        #[cfg(unix)]
        let mut cmd = amonhen_model::process::command("sh");
        #[cfg(unix)]
        cmd.args([
            "-c",
            &format!("printf '%s' \"$0\" >&2; exit {code}"),
            stderr,
        ]);
        #[cfg(windows)]
        let mut cmd = amonhen_model::process::command("cmd");
        #[cfg(windows)]
        cmd.args(["/C", &format!("(echo {stderr})>&2 & exit {code}")]);
        cmd.output().unwrap()
    }

    #[test]
    fn retries_only_when_the_config_could_not_be_read() {
        let unreadable = "warning: unable to access '.git/config': Permission denied / fatal: unknown error occurred while reading the configuration files";
        // 2 回読めずに止まり、3 回目に通る。
        let mut runs = 0;
        let out = retry_on_unreadable_config(|| {
            runs += 1;
            Ok(if runs < 3 {
                finished(128, unreadable)
            } else {
                finished(0, "")
            })
        })
        .unwrap();
        assert!(out.status.success());
        assert_eq!(runs, 3);
        // 読めないままなら、3 回やり直してから失敗を返す。
        let mut runs = 0;
        let out = retry_on_unreadable_config(|| {
            runs += 1;
            Ok(finished(128, unreadable))
        })
        .unwrap();
        assert!(!out.status.success());
        assert_eq!(runs, 1 + UNREADABLE_CONFIG_WAITS.len());
        // ほかの失敗はやり直さない。
        let mut runs = 0;
        let out = retry_on_unreadable_config(|| {
            runs += 1;
            Ok(finished(128, "fatal: not a git repository"))
        })
        .unwrap();
        assert!(!out.status.success());
        assert_eq!(runs, 1);
    }

    #[test]
    fn waits_for_an_index_lock_another_git_holds_briefly() {
        let (tmp, git) = repo();
        std::fs::write(tmp.path().join("a.txt"), "1\n").unwrap();
        let lock = tmp.path().join(".git/index.lock");
        std::fs::write(&lock, "").unwrap();
        let held = lock.clone();
        let release = std::thread::spawn(move || {
            std::thread::sleep(Duration::from_millis(300));
            std::fs::remove_file(held).unwrap();
        });
        git.write(&["add", "a.txt"]).unwrap();
        release.join().unwrap();
        let staged = git.read(&["diff", "--cached", "--name-only"]).unwrap();
        assert_eq!(String::from_utf8_lossy(&staged).trim(), "a.txt");
        // 鍵が残ったままなら、待つのをやめて失敗を返す。
        std::fs::write(&lock, "").unwrap();
        let start = Instant::now();
        let error = git.write(&["rm", "--cached", "-q", "a.txt"]).unwrap_err();
        assert!(index_locked(&error.to_string()), "{error}");
        assert!(start.elapsed() < Duration::from_secs(3));
    }

    #[test]
    fn clones_into_a_new_folder() {
        let (tmp, git) = repo();
        std::fs::write(tmp.path().join("a.txt"), "1\n").unwrap();
        git.stage(&["a.txt"]).unwrap();
        git.commit("first", false).unwrap();
        let out = tempfile::tempdir().unwrap();
        let dest = out.path().join("deep/copy");
        let plain = CloneOptions::default();
        clone(tmp.path().to_str().unwrap(), &dest, &plain).unwrap();
        // Windows の CI では、clone の取り出しで改行が \r\n になる（全体の autocrlf）。
        assert_eq!(
            std::fs::read_to_string(dest.join("a.txt"))
                .unwrap()
                .replace("\r\n", "\n"),
            "1\n"
        );
        // もうあるフォルダには clone できない。
        assert!(clone(tmp.path().to_str().unwrap(), &dest, &plain).is_err());
    }

    /// 取得する範囲（`--filter`・`--depth`）と、根のファイルだけの取り出し（`--sparse`）で clone する。
    #[test]
    fn clones_part_of_a_repository() {
        let (tmp, git) = repo();
        for (n, text) in ["one", "two", "three"].iter().enumerate() {
            std::fs::create_dir_all(tmp.path().join("sub/deep")).unwrap();
            std::fs::write(tmp.path().join("top.txt"), format!("{text}\n")).unwrap();
            std::fs::write(tmp.path().join("sub/deep/a.txt"), format!("{text}\n")).unwrap();
            git.stage(&["top.txt", "sub/deep/a.txt"]).unwrap();
            git.commit(&format!("commit {n}"), false).unwrap();
        }
        git.write(&["config", "uploadpack.allowFilter", "true"])
            .unwrap();
        git.write(&["config", "uploadpack.allowAnySHA1InWant", "true"])
            .unwrap();
        // `--depth` と `--filter` は手元のパスでは効かないので、`file://` の URL にする（Windows は `file:///C:/…`）。
        let path = tmp.path().to_str().unwrap().replace('\\', "/");
        let url = if path.starts_with('/') {
            format!("file://{path}")
        } else {
            format!("file:///{path}")
        };
        let out = tempfile::tempdir().unwrap();
        let config = |dir: &Path, key: &str| {
            Git::new(dir)
                .read(&["config", "--get", key])
                .map(|out| String::from_utf8_lossy(&out).trim().to_owned())
                .ok()
        };

        let shallow = out.path().join("shallow");
        let options = CloneOptions {
            depth: Some(2),
            ..Default::default()
        };
        clone(&url, &shallow, &options).unwrap();
        assert!(shallow.join(".git/shallow").exists());
        let count = Git::new(&shallow)
            .read(&["rev-list", "--count", "HEAD"])
            .unwrap();
        assert_eq!(String::from_utf8_lossy(&count).trim(), "2");
        let zero = CloneOptions {
            depth: Some(0),
            ..Default::default()
        };
        assert!(clone(&url, &out.path().join("zero"), &zero).is_err());

        let partial = out.path().join("partial");
        let options = CloneOptions {
            filter: Some("blob:none".to_owned()),
            ..Default::default()
        };
        clone(&url, &partial, &options).unwrap();
        // git 2.23 は core.partialclonefilter、新しい git は remote.origin.partialclonefilter に書く。
        assert_eq!(
            config(&partial, "remote.origin.partialclonefilter")
                .or_else(|| config(&partial, "core.partialclonefilter"))
                .as_deref(),
            Some("blob:none")
        );
        assert!(!partial.join(".git/shallow").exists());

        let sparse = out.path().join("sparse");
        let options = CloneOptions {
            sparse: true,
            ..Default::default()
        };
        if !git_at_least(CLONE_SPARSE.0, CLONE_SPARSE.1) {
            // 古い git では、git を起動する前に版を言って断る（フォルダも作らない）。
            let error = clone(&url, &sparse, &options).unwrap_err().to_string();
            assert!(error.contains("2.27"), "{error}");
            assert!(!sparse.exists());
            return;
        }
        clone(&url, &sparse, &options).unwrap();
        assert_eq!(
            config(&sparse, "core.sparseCheckout").as_deref(),
            Some("true")
        );
        let form = Git::new(&sparse).repository_form().unwrap().sparse.unwrap();
        assert!(form.cone);
        assert!(form.folders.is_empty());
        assert!(sparse.join("top.txt").exists());
        assert!(!sparse.join("sub").exists());
    }

    /// 根にファイルがないリポジトリでも、`--sparse` で clone してフォルダを選べる（git 2.26 までは
    /// `sparse-checkout init` が「取り出すものがない」で失敗する）。
    #[test]
    fn clones_folders_only_repository_sparsely() {
        if !git_at_least(CLONE_SPARSE.0, CLONE_SPARSE.1) {
            return;
        }
        let (tmp, git) = repo();
        for folder in ["a", "b"] {
            std::fs::create_dir(tmp.path().join(folder)).unwrap();
            std::fs::write(tmp.path().join(folder).join("f.txt"), "x\n").unwrap();
        }
        git.stage(&["a/f.txt", "b/f.txt"]).unwrap();
        git.commit("folders", false).unwrap();
        let out = tempfile::tempdir().unwrap();
        let dest = out.path().join("sparse");
        let options = CloneOptions {
            sparse: true,
            ..Default::default()
        };
        clone(tmp.path().to_str().unwrap(), &dest, &options).unwrap();
        let git = Git::new(&dest);
        assert!(git.repository_form().unwrap().sparse.unwrap().cone);
        assert!(!dest.join("a").exists());
        git.sparse_checkout(Some(&["a".to_owned()])).unwrap();
        assert!(dest.join("a/f.txt").exists());
        assert!(!dest.join("b").exists());
    }

    #[test]
    fn clones_from_a_bundle_checking_out_a_branch_when_it_has_no_head() {
        let (tmp, git) = repo();
        for (i, name) in ["a", "b", "c"].iter().enumerate() {
            std::fs::write(tmp.path().join("f.txt"), format!("{i}\n")).unwrap();
            git.stage(&["f.txt"]).unwrap();
            git.commit(name, false).unwrap();
        }
        git.write(&["branch", "topic", "HEAD~1"]).unwrap();
        let out = tempfile::tempdir().unwrap();
        let file = |name: &str| out.path().join(name);
        let bundle = |name: &str, revs: &[&str]| {
            let path = file(name);
            let mut args = vec!["bundle", "create", path.to_str().unwrap()];
            args.extend(revs);
            git.write(&args).unwrap();
            path
        };
        let topic = bundle("topic.bundle", &["topic"]);
        let info = bundle_info(&topic).unwrap();
        assert_eq!(info.refs, ["refs/heads/topic"]);
        assert!(!info.head && info.prerequisites == 0);
        assert_eq!(bundle_default_branch(&info).as_deref(), Some("topic"));
        assert!(bundle_info(&tmp.path().join("f.txt")).is_none());

        // HEAD がなくても、ブランチを取り出す（git だけなら何も取り出さない）。
        clone(
            topic.to_str().unwrap(),
            &file("copy"),
            &CloneOptions::default(),
        )
        .unwrap();
        assert_eq!(
            std::fs::read_to_string(file("copy").join("f.txt")).unwrap(),
            "1\n"
        );

        // 前提のコミットがある bundle は、わけを言って断る。
        let range = bundle("range.bundle", &["HEAD", "^HEAD~1"]);
        assert_eq!(bundle_info(&range).unwrap().prerequisites, 1);
        let e = clone(
            range.to_str().unwrap(),
            &file("no"),
            &CloneOptions::default(),
        )
        .unwrap_err();
        assert!(e.to_string().contains("can’t be cloned"), "{e}");
        assert!(!file("no").exists());
    }

    #[test]
    fn peeks_branch_changes_and_tracking() {
        let (tmp, git) = repo();
        std::fs::write(tmp.path().join("a.txt"), "1\n").unwrap();
        git.stage(&["a.txt"]).unwrap();
        git.commit("first", false).unwrap();
        // 上流を作って 1 つ先に進める。
        git.write(&["branch", "up"]).unwrap();
        git.write(&["branch", "--set-upstream-to", "up"]).unwrap();
        std::fs::write(tmp.path().join("a.txt"), "2\n").unwrap();
        git.stage(&["a.txt"]).unwrap();
        git.commit("second", false).unwrap();
        std::fs::write(tmp.path().join("a.txt"), "3\n").unwrap();
        std::fs::write(tmp.path().join("new.txt"), "untracked\n").unwrap();
        let peek = git.peek().unwrap();
        assert_eq!(peek.branch.as_deref(), Some("main"));
        assert!(peek.upstream);
        // untracked も Working Copy と同じく 1 つずつ数える（新しいフォルダの中も）。
        assert_eq!((peek.ahead, peek.behind, peek.changed), (1, 0, 2));
        std::fs::create_dir(tmp.path().join("dir")).unwrap();
        for f in ["x", "y"] {
            std::fs::write(tmp.path().join("dir").join(f), "new\n").unwrap();
        }
        assert_eq!(git.peek().unwrap().changed, 4);
        assert_eq!(peek.last_commit.map(|(_, s)| s).as_deref(), Some("second"));
    }

    #[test]
    fn stages_unstages_and_commits() {
        let (tmp, git) = repo();
        std::fs::write(tmp.path().join("a.txt"), "1\n").unwrap();
        assert_eq!(
            git.status().unwrap().entries[0].kind,
            amonhen_model::StatusKind::Untracked
        );

        git.stage(&["a.txt"]).unwrap();
        assert!(git.status().unwrap().entries[0].is_staged());
        // HEAD がなくても外せる。
        git.unstage(&["a.txt"]).unwrap();
        assert!(!git.status().unwrap().entries[0].is_staged());

        git.stage(&["a.txt"]).unwrap();
        git.commit("first\n\nbody", false).unwrap();
        assert!(git.status().unwrap().entries.is_empty());
        let log = git.read(&["log", "--format=%B"]).unwrap();
        assert_eq!(String::from_utf8(log).unwrap().trim(), "first\n\nbody");

        std::fs::write(tmp.path().join("a.txt"), "1\n2\n3\n").unwrap();
        git.set_index_content("a.txt", 0o100644, b"1\n2\n").unwrap();
        let s = git.status().unwrap();
        assert_eq!((s.entries[0].index, s.entries[0].worktree), (b'M', b'M'));
        let staged = git.read(&["show", ":a.txt"]).unwrap();
        assert_eq!(staged, b"1\n2\n");

        git.commit("second", false).unwrap();
        git.commit("second (amended)", true).unwrap();
        let log = git.read(&["log", "--format=%s"]).unwrap();
        assert_eq!(String::from_utf8(log).unwrap(), "second (amended)\nfirst\n");
    }
}

#[cfg(test)]
mod ops_tests {
    use super::*;
    use amonhen_model::{HeadState, MergeMode, Oid, Operations, Outcome, ResetMode, Sequence};

    fn repo() -> (tempfile::TempDir, Git) {
        amonhen_model::testing::isolate_from_user_settings();
        let tmp = tempfile::tempdir().unwrap();
        let git = Git::new(tmp.path());
        for args in [
            &["init", "-q"][..],
            &["symbolic-ref", "HEAD", "refs/heads/main"],
            &["config", "user.name", "a"],
            &["config", "user.email", "a@example.com"],
            // Windows の CI では autocrlf が有効で、取り出したファイルの改行が変わる。
            &["config", "core.autocrlf", "false"],
            // 利用者の global の設定でコミットに署名すると、並べて走らせたときに gpg が失敗することがある。
            &["config", "commit.gpgsign", "false"],
            &["config", "tag.gpgsign", "false"],
        ] {
            git.write(args).unwrap();
        }
        (tmp, git)
    }

    #[test]
    fn resolve_names_a_missing_rev_but_keeps_other_failures() {
        let (tmp, git) = repo();
        let first = commit_file(&tmp, &git, "a", "1");
        git.write(&["tag", "-a", "-m", "t", "t1"]).unwrap();
        assert_eq!(git.resolve("t1").unwrap(), first);
        let missing = git.resolve("no-such").unwrap_err().to_string();
        assert!(missing.contains("no-such"), "{missing}");
        assert!(!missing.contains("^{commit}"), "{missing}");
        // リポジトリでなければ、「見つからない」ではなく git の文を出す。
        let elsewhere = tempfile::tempdir().unwrap();
        let other = Git::new(elsewhere.path())
            .resolve("main")
            .unwrap_err()
            .to_string();
        assert!(!other.contains("main"), "{other}");
    }

    #[test]
    fn commit_with_nothing_staged_says_why() {
        let (tmp, git) = repo();
        commit_file(&tmp, &git, "a", "1");
        std::fs::write(tmp.path().join("a"), "2").unwrap();
        let message = git.commit("x", false).unwrap_err().to_string();
        assert!(message.contains("no changes added to commit"), "{message}");
    }

    fn commit_file(tmp: &tempfile::TempDir, git: &Git, name: &str, content: &str) -> Oid {
        std::fs::write(tmp.path().join(name), content).unwrap();
        git.stage(&[name]).unwrap();
        git.commit(&format!("{name}: {content}"), false).unwrap();
        git.head_state().unwrap().oid.unwrap()
    }

    /// 同じリポジトリに同時にパッチを書き出させても、互いの一時フォルダを消し合わない（SSH 先のエンジンや共有の
    /// daemon は、1 つのプロセスで要求を同時に処理する）。
    #[test]
    fn saves_patches_from_several_threads_at_once() {
        let (tmp, git) = repo();
        let first = commit_file(&tmp, &git, "a", "1");
        let second = commit_file(&tmp, &git, "b", "2");
        std::thread::scope(|s| {
            for _ in 0..8 {
                s.spawn(|| {
                    for _ in 0..5 {
                        let patches = git
                            .format_patch(&[first, second], &amonhen_model::FormatPatch::default())
                            .unwrap();
                        let names: Vec<_> = patches.iter().map(|p| p.name.as_str()).collect();
                        assert_eq!(names, ["0001-a-1.patch", "0002-b-2.patch"]);
                    }
                });
            }
        });
    }

    #[test]
    fn merges_rebases_and_aborts_conflicts() {
        let (tmp, git) = repo();
        let base = commit_file(&tmp, &git, "a.txt", "base\n");
        assert_eq!(
            git.head_state().unwrap(),
            HeadState {
                branch: Some("refs/heads/main".into()),
                oid: Some(base)
            }
        );

        git.create_branch("topic", "main", true).unwrap();
        commit_file(&tmp, &git, "a.txt", "topic\n");
        git.switch_branch("main").unwrap();
        commit_file(&tmp, &git, "a.txt", "main\n");

        assert_eq!(
            git.merge(&revs(&["topic"]), MergeMode::Git).unwrap(),
            Outcome::Conflict
        );
        assert_eq!(git.sequence_in_progress().unwrap(), Some(Sequence::Merge));
        // merge の途中に始めた merge・rebase は git が断る。コンフリクトではなく失敗で、途中の merge はそのまま。
        for result in [
            git.merge(&revs(&["topic"]), MergeMode::Git),
            git.rebase("topic", None),
        ] {
            let message = result.unwrap_err().to_string();
            assert!(message.contains("merge in progress"), "{message}");
        }
        assert_eq!(git.sequence_in_progress().unwrap(), Some(Sequence::Merge));
        git.abort(Sequence::Merge).unwrap();
        assert_eq!(git.sequence_in_progress().unwrap(), None);

        commit_file(&tmp, &git, "b.txt", "b\n");
        git.switch_branch("topic").unwrap();
        assert_eq!(git.rebase("main", None).unwrap(), Outcome::Conflict);
        assert_eq!(git.sequence_in_progress().unwrap(), Some(Sequence::Rebase));
        git.abort(Sequence::Rebase).unwrap();
    }

    #[test]
    fn predicts_the_files_a_merge_would_conflict_in() {
        let (tmp, git) = repo();
        commit_file(&tmp, &git, "a.txt", "base\n");
        commit_file(&tmp, &git, "b c.txt", "base\n");
        git.create_branch("topic", "main", true).unwrap();
        commit_file(&tmp, &git, "a.txt", "topic\n");
        commit_file(&tmp, &git, "b c.txt", "topic\n");
        commit_file(&tmp, &git, "t.txt", "topic\n");
        git.switch_branch("main").unwrap();
        commit_file(&tmp, &git, "a.txt", "main\n");
        commit_file(&tmp, &git, "b c.txt", "main\n");
        let head = git.head_state().unwrap();

        let predicted = git.predict_merge("main", &revs(&["topic"])).unwrap();
        let clean = git.predict_merge("topic", &revs(&["topic~1"])).unwrap();
        if git_at_least(2, 38) {
            assert_eq!(predicted, Some(vec![revs(&["a.txt", "b c.txt"])]));
            assert_eq!(clean, Some(vec![vec![]]));
            assert!(git.predict_merge("main", &revs(&["nothing"])).is_err());
        } else {
            assert_eq!(
                predicted, None,
                "merge-tree --write-tree がない git では調べない"
            );
            assert_eq!(clean, None);
        }
        // 作業ツリーと index、HEAD はそのまま。
        assert_eq!(git.head_state().unwrap(), head);
        assert!(git.status().unwrap().entries.is_empty());
        assert_eq!(git.sequence_in_progress().unwrap(), None);
    }

    fn revs(names: &[&str]) -> Vec<String> {
        names.iter().map(|n| n.to_string()).collect()
    }

    /// main から分かれた a・b・c（それぞれ自分のファイルを変える）と、main と同じファイルを変える x。
    fn octopus_repo() -> (tempfile::TempDir, Git) {
        let (tmp, git) = repo();
        commit_file(&tmp, &git, "f.txt", "base\n");
        for name in ["a", "b", "c", "x"] {
            git.create_branch(name, "main", true).unwrap();
            let file = if name == "x" { "f.txt" } else { name };
            commit_file(&tmp, &git, file, name);
            git.switch_branch("main").unwrap();
        }
        commit_file(&tmp, &git, "f.txt", "main\n");
        (tmp, git)
    }

    #[test]
    fn merges_several_branches_in_one_commit() {
        let (_tmp, git) = octopus_repo();
        assert_eq!(
            git.merge(&revs(&["a", "b", "c"]), MergeMode::Git).unwrap(),
            Outcome::Done
        );
        let parents = text(git.read(&["log", "-1", "--format=%P"]).unwrap()).unwrap();
        assert_eq!(parents.split(' ').count(), 4);
    }

    #[test]
    fn stops_at_a_conflict_in_the_last_branch_of_an_octopus() {
        let (_tmp, git) = octopus_repo();
        assert_eq!(
            git.merge(&revs(&["a", "b", "x"]), MergeMode::Git).unwrap(),
            Outcome::Conflict
        );
        assert_eq!(git.sequence_in_progress().unwrap(), Some(Sequence::Merge));
        git.abort(Sequence::Merge).unwrap();
        assert!(git.status().unwrap().entries.is_empty());
    }

    #[test]
    fn puts_things_back_when_an_octopus_gives_up() {
        let (tmp, git) = octopus_repo();
        // 作業中の変更（関係ないファイル）は残る。
        std::fs::write(tmp.path().join("c"), "edited").unwrap();
        let head = git.head_state().unwrap();
        assert!(git.merge(&revs(&["a", "x", "b"]), MergeMode::Git).is_err());
        assert_eq!(git.head_state().unwrap(), head);
        assert_eq!(git.sequence_in_progress().unwrap(), None);
        let status = git.status().unwrap();
        let paths: Vec<&str> = status.entries.iter().map(|e| e.path.as_str()).collect();
        assert_eq!(paths, ["c"]);
        assert!(git.read(&["ls-files", "--unmerged"]).unwrap().is_empty());
    }

    #[test]
    fn leaves_staged_changes_alone_when_an_octopus_refuses() {
        let (tmp, git) = octopus_repo();
        std::fs::write(tmp.path().join("c"), "staged").unwrap();
        git.stage(&["c"]).unwrap();
        assert!(git.merge(&revs(&["a", "b"]), MergeMode::Git).is_err());
        let staged = git.read(&["diff", "--cached", "--name-only"]).unwrap();
        assert_eq!(text(staged).unwrap(), "c", "staged の変更はそのまま");
    }

    #[test]
    fn predicts_each_branch_of_an_octopus_on_top_of_the_ones_before() {
        let (_tmp, git) = octopus_repo();
        let head = git.head_state().unwrap();
        let steps = git.predict_merge("HEAD", &revs(&["a", "x", "b"])).unwrap();
        if git_at_least(2, 38) {
            assert_eq!(steps, Some(vec![vec![], revs(&["f.txt"]), vec![]]));
        } else {
            assert_eq!(steps, None);
        }
        assert_eq!(git.head_state().unwrap(), head);
        assert!(git.status().unwrap().entries.is_empty());
    }

    #[test]
    fn moves_refs_only_when_they_are_where_we_expect() {
        let (tmp, git) = repo();
        let first = commit_file(&tmp, &git, "a.txt", "1\n");
        let second = commit_file(&tmp, &git, "a.txt", "2\n");
        let name = "refs/heads/other".to_string();

        git.update_ref(&name, Some(&first), None).unwrap();
        assert!(
            git.update_ref(&name, Some(&second), Some(&second)).is_err(),
            "期待した値と違う"
        );
        git.update_ref(&name, Some(&second), Some(&first)).unwrap();
        assert_eq!(
            git.resolve_refs(std::slice::from_ref(&name)).unwrap(),
            [(name.clone(), Some(second))]
        );
        git.update_ref(&name, None, Some(&second)).unwrap();
        assert_eq!(
            git.resolve_refs(std::slice::from_ref(&name)).unwrap(),
            [(name, None)]
        );

        git.reset(ResetMode::Soft, &first).unwrap();
        assert_eq!(git.head_state().unwrap().oid, Some(first));
        assert!(
            git.status().unwrap().entries[0].is_staged(),
            "soft なので変更は index に残る"
        );
    }

    #[test]
    fn drops_and_restores_stashes() {
        let (tmp, git) = repo();
        commit_file(&tmp, &git, "a.txt", "1\n");
        std::fs::write(tmp.path().join("a.txt"), "changed\n").unwrap();
        git.stash_push(Some("wip"), false).unwrap();
        let oid =
            Oid::from_hex(&text(git.read(&["rev-parse", "stash@{0}"]).unwrap()).unwrap()).unwrap();
        git.stash_drop("stash@{0}").unwrap();
        assert!(
            git.read(&["rev-parse", "-q", "--verify", "refs/stash"])
                .is_err()
        );

        git.stash_store(&oid, "wip").unwrap();
        assert_eq!(git.stash_apply("stash@{0}", true).unwrap(), Outcome::Done);
        assert_eq!(
            std::fs::read_to_string(tmp.path().join("a.txt")).unwrap(),
            "changed\n"
        );
    }

    fn text(out: Vec<u8>) -> Result<String> {
        Ok(String::from_utf8(out)?.trim().to_owned())
    }
}

#[cfg(test)]
#[allow(clippy::disallowed_methods)] // テストの git などはそのまま起動する
mod streaming_tests {
    use super::*;

    #[test]
    fn cancels_a_running_fetch() {
        amonhen_model::testing::isolate_from_user_settings();
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path();
        assert!(
            Command::new("git")
                .args(["init", "-q"])
                .current_dir(dir)
                .status()
                .unwrap()
                .success()
        );
        // いつまでも返らないリモート（ext:: で sleep を起動する）。
        let mut cmd = Command::new("git");
        cmd.current_dir(dir).args([
            "-c",
            "protocol.ext.allow=always",
            "fetch",
            "ext::sleep 30",
            "main",
        ]);
        let started = Instant::now();
        let handle = std::thread::spawn(move || run(cmd, None));
        let seq = loop {
            if let Some(r) = amonhen_model::activity::records()
                .into_iter()
                .find(|r| r.label.contains("ext::sleep") && r.cancellable && r.ok.is_none())
            {
                break r.seq;
            }
            assert!(started.elapsed().as_secs() < 10, "記録が出ない");
            std::thread::sleep(std::time::Duration::from_millis(20));
        };
        assert!(amonhen_model::activity::cancel(seq));
        let result = handle.join().unwrap();
        assert!(amonhen_model::i18n::is_cancelled(
            &result.unwrap_err().to_string()
        ));
        assert!(started.elapsed().as_secs() < 10);
        let record = amonhen_model::activity::records()
            .into_iter()
            .find(|r| r.seq == seq)
            .unwrap();
        assert_eq!(record.ok, Some(false));
    }
}
