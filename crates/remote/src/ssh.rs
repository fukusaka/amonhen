//! SSH 先のエンジン（`amonhen --stdio`）。SSH 先に入っていなければ、手元に同梱したものを送り込んでから起動する
//! （VSCode の Remote-SSH・Zed のリモート開発と同じ形）。
//!
//! 1. SSH の接続は使い回す（ControlMaster。Windows からつなぐときは使えないので毎回つなぐ）。調べる・送る・起動する
//!    を少ないログインで済ませる。
//! 2. SSH 先の OS と CPU（`uname -sm`）、`PATH` の `amonhen` の版、置いてあるエンジンを 1 回で調べる。
//! 3. 使うエンジンを決める: `AMONHEN_REMOTE_ENGINE` で指定したもの → `PATH` の `amonhen`（通信の形の版が合えば）
//!    → 置いてある同じ中身のもの → 送り込む（`AMONHEN_PUSH=0` なら送らずにやめる）。
//! 4. 送るのは `~/.local/share/amonhen/engine/<中身のハッシュ>/amonhen`（手元の置き場所と同じ形）。書いてから
//!    SSH 先で中身のハッシュを確かめ、合わなければ消してやめる。
//! 5. ほかの版は消さない（違う版の Amon Hen が同じ SSH 先を使っても、取り合いにならない）。30 日使われていない
//!    ものだけを片付ける（使うたびに `used` の印を更新する）。
//!
//! Windows の SSH 先は sh がないので、調べる・送る・起動するのしかたが違う（`crate::windows_host`）。sh での調べが
//! 失敗したら PowerShell で調べ、Windows だった接続先は覚えておく。

use amonhen_model::tr;
use std::io::Write;
use std::path::PathBuf;
use std::process::Stdio;
use std::sync::Arc;
use std::time::{Duration, Instant};

use amonhen_model::Result;

use crate::windows_host::{self, Shell};

use crate::Connection;

pub mod paired_host;

/// ペアリングした端末の鍵でつないだときの、SSH のコマンドの先頭（`amonhen-paired open "…"`）。その鍵の行の
/// `command=` が起動する門番（`amonhen paired`）が読む。この名前のプログラムはないので、`command=` のない行で
/// つながっても何も動かない。
pub const PAIRED: &str = "amonhen-paired";

/// `ssh://[user@]host[:port]/path` を分けたもの。終わりに `?via=[user@]relay[:port]` があれば、`relay`（ペアリング
/// した Mac など）を中継して `host` につなぐ（OpenSSH の `-J` にあたる。中継の先へは、中継の機械の鍵・agent・
/// known_hosts でつなぐ）。URL として読んでも、host とパスは先の機械のものになる。
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Target {
    /// `user@host` か `host`。
    pub destination: String,
    pub port: Option<String>,
    /// SSH 先のリポジトリのパス。`/~/` で始まればホームからの相対。空なら（`ssh://host` だけ）リポジトリではなく、
    /// その機械の設定（`git config --global` など）を扱うエンジン（`amonhen --stdio` にパスを渡さない）。
    pub path: String,
    /// 中継する機械（`?via=`。パスは空）。中継は 1 段だけ。
    pub via: Option<Box<Target>>,
}

impl Target {
    pub fn parse(location: &str) -> Result<Self> {
        let rest = location
            .strip_prefix("ssh://")
            .ok_or_else(|| tr!("Not an ssh:// location"))?;
        let (rest, via) = match rest.split_once("?via=") {
            Some((_, "")) => {
                return Err(tr!("No SSH host to relay through").into());
            }
            Some((rest, via)) => {
                let via = Self::parse(&format!("ssh://{via}"))?;
                if via.via.is_some() || !via.path.is_empty() {
                    return Err(tr!("Only one SSH host can relay a connection").into());
                }
                (rest, Some(Box::new(via)))
            }
            None => (rest, None),
        };
        // `/` がなければ、ホストだけ（その機械の設定を扱う）。
        let (authority, path) = match rest.find('/') {
            Some(slash) => (&rest[..slash], &rest[slash..]),
            None => (rest, ""),
        };
        let (destination, port) = match authority.rsplit_once(':') {
            Some((d, p)) if !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit()) => {
                (d, Some(p.to_owned()))
            }
            _ => (authority, None),
        };
        // `-` で始まる名前は、ssh がオプションと読む。
        if destination.is_empty() || destination.starts_with('-') {
            return Err(tr!("No SSH destination").into());
        }
        Ok(Self {
            destination: destination.to_owned(),
            port,
            path: path.to_owned(),
            via,
        })
    }

    /// パスなしの `ssh://user@host:port`（中継は含まない。中継の機械で `amonhen relay` に渡す）。
    pub fn host_location(&self) -> String {
        format!("ssh://{}", self.authority())
    }

    /// `user@host:port`（場所の `ssh://` と `/` の間。利用者に SSH 先の名前として見せる）。
    pub fn authority(&self) -> String {
        match &self.port {
            Some(port) => format!("{}:{port}", self.destination),
            None => self.destination.clone(),
        }
    }

    /// SSH 先のシェルに渡すパス（`/~/x` は `"$HOME"/'x'`、それ以外は引用符で囲む。空なら空）。
    fn shell_path(&self) -> String {
        if self.path.is_empty() {
            return String::new();
        }
        match self.path.strip_prefix("/~/") {
            Some(rest) => format!("\"$HOME\"/{}", shell_quote(rest)),
            None => shell_quote(&self.path),
        }
    }
}

/// `user@host:port`（Windows だったかを覚えるときの名前）。
fn destination_key(target: &Target) -> String {
    let key = format!(
        "{}:{}",
        target.destination,
        target.port.as_deref().unwrap_or("")
    );
    // 中継の先の名前は、中継の機械が引く（同じ名前でも、直接つなぐ機械とは別のことがある）。
    match &target.via {
        Some(via) => format!("{}>{key}", destination_key(via)),
        None => key,
    }
}

/// Windows だった接続先（このプロセスの間、覚えておく。次からは PowerShell で先に調べる）。
static WINDOWS_HOSTS: std::sync::Mutex<Vec<String>> = std::sync::Mutex::new(Vec::new());

fn known_windows(key: &str) -> bool {
    WINDOWS_HOSTS.lock().unwrap().iter().any(|k| k == key)
}

fn remember_windows(key: &str) {
    let mut hosts = WINDOWS_HOSTS.lock().unwrap();
    if !hosts.iter().any(|k| k == key) {
        hosts.push(key.to_owned());
    }
}

/// `HostOptions::engine` の、パスで指定したもの（`/…`、Windows の `C:\…`・`\\server\…`）。
fn is_engine_path(value: &str) -> bool {
    let bytes = value.as_bytes();
    value.starts_with('/')
        || value.starts_with("\\\\")
        || (bytes.len() >= 3
            && bytes[0].is_ascii_alphabetic()
            && bytes[1] == b':'
            && matches!(bytes[2], b'\\' | b'/'))
}

fn shell_quote(s: &str) -> String {
    format!("'{}'", s.replace('\'', r"'\''"))
}

/// SSH 先で実行する sh の文を、利用者のログインシェルが何でも sh で動くように。sshd は送った文を利用者の
/// ログインシェル（tcsh・csh・fish もある）に渡すので、sh を起動して渡し直す。fish は一重引用符の中でも
/// `\'` と `\\` を読むので、`\` は `'` と同じく引用符の外に出す（sh・csh も同じに読む）。
fn in_sh(script: &str) -> String {
    let mut quoted = String::from("exec /bin/sh -c '");
    for c in script.chars() {
        match c {
            '\'' => quoted.push_str(r"'\''"),
            '\\' => quoted.push_str(r"'\\'"),
            c => quoted.push(c),
        }
    }
    quoted.push('\'');
    quoted
}

/// SSH 先ごとの選択（アプリの Settings > SSH Hosts の「接続」と「環境変数」）。FE がつなぐときに送る
/// （`crate::local::opening`。共有の daemon は、そのつながりでエンジンを起動するときに使う）。環境変数
/// （`AMONHEN_REMOTE_ENGINE`・`AMONHEN_PUSH`）があれば、そちらが優先。SSH 先で使う git はここにはなく、SSH 先の
/// Amon Hen の設定（`amonhen_model::settings`）にある。
#[derive(Clone, Debug, Default, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(default, rename_all = "camelCase")]
pub struct HostOptions {
    /// SSH 先で動かすエンジン: `installed`（PATH の amonhen。このビルドでなければつながない）、`sent`（Amon Hen が
    /// 置いたもの。なければ送る）、パス（`/…`、Windows なら `C:\…`）ならそれ。なければ自動（PATH のもの →
    /// 置いたもの → 送る）。
    pub engine: Option<String>,
    /// 合うものがなければ送り込むか。`true` なら聞かずに送り、`false` なら送らない。なければ、送る前に利用者に
    /// 聞く（`EngineConsent` のエラーを返し、FE が聞いて `send_engine` を添えてつなぎ直す）。
    pub push: Option<bool>,
    /// 利用者が送ってよいと答えたエンジン（`EngineConsent::hash`）。このつなぎ方 1 回だけのもので、FE は覚えない。
    /// 送ろうとするものがこれと違えば（その間に版が変わった）、また聞く。
    #[serde(skip_serializing_if = "Option::is_none")]
    pub send_engine: Option<String>,
    /// エンジンを SSH 先のログインシェル経由で起動するか（`~/.profile` などで足した PATH・`GIT_*` を、エンジンと
    /// git が受け取る）。なければ起動しない（ssh がそのまま動かす、ログインでないシェルの環境）。
    pub login_shell: Option<bool>,
    /// 中継する機械（`Target::via`）の選択。なければ、送ってよいか（`push`・`send_engine`）だけこちらと同じ。
    #[serde(skip_serializing_if = "Option::is_none")]
    pub via: Option<Box<HostOptions>>,
    /// ペアリングした機械か。端末の鍵では、その機械の Amon Hen の門番（`amonhen paired`）しか動かないので、
    /// エンジンを調べも送りもせず、`PAIRED` の頼みだけを送る。
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub paired: bool,
}

impl HostOptions {
    pub fn is_empty(&self) -> bool {
        *self == Self::default()
    }

    pub fn to_json(&self) -> String {
        serde_json::to_string(self).unwrap_or_default()
    }

    /// JSON から。読めなければ何も選んでいないものとする。
    pub fn from_json(text: &str) -> Self {
        serde_json::from_str(text).unwrap_or_default()
    }
}

/// 送り込むエンジンの置き場所。手元の `dir` に `amonhen-<os>-<arch>` を置いておく。
pub struct Daemons {
    pub dir: PathBuf,
    /// 手元（macOS）のエンジン。SSH 先も同じ OS と CPU なら、これを送る。
    pub local: Option<(String, PathBuf)>,
    /// SSH 先で使うエンジンの場所（`AMONHEN_REMOTE_ENGINE`）。あれば、調べずにこれを使う。
    pub remote_engine: Option<String>,
    /// 使えるエンジンがなければ送り込むか（`AMONHEN_PUSH`。`0` で止め、ほかの値なら聞かずに送る）。環境になければ
    /// None（SSH 先ごとの選択、それもなければ送る前に聞く）。
    pub push: Option<bool>,
}

impl Daemons {
    /// `dir`・`local` と、環境変数（`AMONHEN_REMOTE_ENGINE`・`AMONHEN_PUSH`）から。
    pub fn new(dir: PathBuf, local: Option<(String, PathBuf)>) -> Self {
        Self {
            dir,
            local,
            remote_engine: std::env::var("AMONHEN_REMOTE_ENGINE")
                .ok()
                .filter(|s| !s.is_empty()),
            push: std::env::var("AMONHEN_PUSH").ok().map(|v| v != "0"),
        }
    }
}

impl Daemons {
    /// `uname -sm` の結果に合う、このビルドのエンジン（パスと中身）。置き場所の `amonhen-<os>-<arch>` と、SSH 先が
    /// 手元と同じ OS と CPU なら手元のエンジンのうち、このビルドのもの（置き場所のものが古くても、手元のものが
    /// このビルドなら送れる）。
    fn for_platform(&self, uname: &str) -> Result<(PathBuf, Vec<u8>)> {
        let mut words = uname.split_whitespace();
        let os = words.next().unwrap_or_default().to_ascii_lowercase();
        let arch = words.next().unwrap_or_default().to_ascii_lowercase();
        let arch = match arch.as_str() {
            "arm64" | "aarch64" => "aarch64",
            "x86_64" | "amd64" => "x86_64",
            other => other,
        };
        let name = format!("{os}-{arch}");
        let exe = if os == "windows" { ".exe" } else { "" };
        // そのままのものと、圧縮したもの（`.app` の Resources/engines）。
        let plain = format!("amonhen-{name}{exe}");
        let compressed = format!("{plain}{}", crate::engines::COMPRESSED);
        let mut candidates = vec![self.dir.join(plain), self.dir.join(compressed)];
        if let Some((local_name, path)) = &self.local
            && *local_name == name
        {
            candidates.push(path.clone());
        }
        let mut other_build = None;
        for path in candidates.into_iter().filter(|p| p.is_file()) {
            let data = crate::engines::read(&path)
                .map_err(|e| tr!("Can’t read {path}: {e}", path = path.display(), e = e))?;
            if crate::engines::has_build_mark(&data) {
                return Ok((path, data));
            }
            other_build.get_or_insert(path);
        }
        Err(match other_build {
            Some(path) => tr!(
                "The engine for the SSH host ({path}) is a different build of Amon Hen, and the SSH host has none of this build. Rebuild it (scripts/build-engine.sh) or install the matching app",
                path = path.display()
            ),
            None => tr!(
                "No engine (amonhen) for the SSH host ({platform}) in {dir}, and the SSH host has none of this build",
                platform = uname.trim(),
                dir = self.dir.display()
            ),
        }
        .into())
    }
}

/// ControlMaster のソケットの場所。Unix ソケットのパスは 104 バイトまでなので、`$TMPDIR` が長い
/// （macOS の `/var/folders/...`）ときは `/tmp` に置く。`%C` は 40 文字で、ssh はさらに 17 文字ほどの
/// 一時的な接尾辞を付ける。`/tmp` では、ほかの利用者と分けるため `%i`（手元の uid）を入れる。
fn control_path() -> String {
    let tmp = std::env::temp_dir().join("amonhen-ssh-%C");
    let tmp = tmp.display().to_string();
    if tmp.len() - "%C".len() + 40 + 17 <= 100 {
        tmp
    } else {
        "/tmp/amonhen-ssh-%i-%C".to_owned()
    }
}

/// SSH の共通の引数（接続先まで）。`share` なら、調べる・送る・起動するで同じ接続を使い回す（ControlMaster）。
/// しないなら、この ssh だけの接続を張る。
fn base_args(target: &Target, share: bool) -> Vec<String> {
    let mut args = vec![
        "-T".to_owned(),
        // パスワードは聞けない（画面がない）。鍵か ssh-agent でつなぐ。
        "-o".into(),
        "BatchMode=yes".into(),
    ];
    // Windows の OpenSSH は ControlMaster を使えない（`getsockname failed: Not a socket` で切れる）。Windows から
    // つなぐときは、毎回つなぐ。
    if share && !cfg!(windows) {
        args.extend([
            "-o".into(),
            "ControlMaster=auto".into(),
            "-o".into(),
            format!("ControlPath={}", control_path()),
            "-o".into(),
            "ControlPersist=60".into(),
        ]);
    } else {
        args.extend(["-o".into(), "ControlPath=none".into()]);
    }
    if let Some(p) = &target.port {
        args.extend(["-p".into(), p.clone()]);
    }
    args.push(target.destination.clone());
    args
}

/// 1 つの SSH の接続の上で、sshd が開けるセッションの数には限りがある（`MaxSessions`、既定は 10）。リポジトリ・
/// worktree ごとのエンジン（`--stdio`）は開いている間ずっとセッションを使うので、接続先ごとにここまでを使い回しの
/// 接続に載せ、超えた分はそれぞれの接続を張る（調べる・送るなどの短いセッションの分を残しておく）。
const SHARED_ENGINES: usize = 5;

/// 接続先ごとの、使い回しの接続に載せているエンジンの数。
static SHARED: std::sync::Mutex<Vec<(String, usize)>> = std::sync::Mutex::new(Vec::new());

/// 使い回しの接続に載せたエンジンの数え（つながりが切れたら減らす）。
struct SharedSlot(String);

impl SharedSlot {
    /// 載せられれば数えて返す。いっぱいなら None。
    fn take(key: &str) -> Option<Self> {
        let mut shared = SHARED.lock().unwrap();
        let count = match shared.iter_mut().find(|(k, _)| k == key) {
            Some((_, count)) => count,
            None => {
                shared.push((key.to_owned(), 0));
                &mut shared.last_mut().unwrap().1
            }
        };
        (*count < SHARED_ENGINES).then(|| {
            *count += 1;
            Self(key.to_owned())
        })
    }
}

impl Drop for SharedSlot {
    fn drop(&mut self) {
        if let Some((_, count)) = SHARED
            .lock()
            .unwrap()
            .iter_mut()
            .find(|(k, _)| *k == self.0)
        {
            *count = count.saturating_sub(1);
        }
    }
}

/// 使い回しの接続が、新しいセッションを断った（`MaxSessions` を超えた）。
fn session_refused(stderr: &str) -> bool {
    stderr.contains("Session open refused") || stderr.contains("mux_client_request_session")
}

/// SSH 先でコマンドを動かす手段。ふだんは OpenSSH の `ssh` を起動する（`OpenSsh`）。`ssh` を起動できない所
/// （iOS）では、プロセスの中の SSH の実装を渡す。`share` は、接続先ごとの使い回しの接続に載せるか（載せないなら、
/// このコマンドだけの接続を張る）。
pub trait Transport: Send + Sync {
    /// `command` を（SSH 先の既定のシェルが）実行し、標準出力を返す。`input` は標準入力に流す。`limit` を過ぎても
    /// 終わらなければ、止めて失敗にする。
    fn exec(
        &self,
        target: &Target,
        command: &str,
        input: Option<&[u8]>,
        share: bool,
        limit: Option<Duration>,
    ) -> std::result::Result<String, RunError>;

    /// `command` を起動し、その標準入出力でつなぐ（エンジンの `--stdio`）。
    fn open(&self, target: &Target, command: &str, share: bool) -> Result<Arc<Connection>>;

    /// 手元の `local` を SSH 先の `remote`（`/` 区切り）に置く（Windows の SSH 先にエンジンを送るとき）。
    fn upload(&self, target: &Target, local: &std::path::Path, remote: &str) -> Result<()>;
}

/// OpenSSH の `ssh`（と `scp`）を起動する。中身は ssh のコマンド（テストでは偽物）。
pub struct OpenSsh(pub String);

impl Transport for OpenSsh {
    fn exec(
        &self,
        target: &Target,
        command: &str,
        input: Option<&[u8]>,
        share: bool,
        limit: Option<Duration>,
    ) -> std::result::Result<String, RunError> {
        run_on(&self.0, target, command, input, share, limit)
    }

    fn open(&self, target: &Target, command: &str, share: bool) -> Result<Arc<Connection>> {
        let mut args = base_args(target, share);
        args.push(command.to_owned());
        Connection::spawn(&self.0, &args)
    }

    fn upload(&self, target: &Target, local: &std::path::Path, remote: &str) -> Result<()> {
        let ssh = &self.0;
        let mut args = vec!["-q".to_owned(), "-S".into(), ssh.clone()];
        // ssh の引数（`-T` と接続先を除く）は、scp にもそのまま渡せる。
        let ssh_args = base_args(target, true);
        args.extend(ssh_args[1..ssh_args.len() - 1].iter().map(|a| {
            if a == "-p" {
                "-P".to_owned()
            } else {
                a.clone()
            }
        }));
        args.push(scp_local_path(local));
        args.push(format!("{}:{remote}", target.destination));
        let out = amonhen_model::process::command(scp_program(ssh))
            .args(&args)
            .stdin(Stdio::null())
            .output()
            .map_err(|e| {
                tr!(
                    "Can’t start {program}: {e}",
                    program = scp_program(ssh),
                    e = e
                )
            })?;
        if !out.status.success() {
            return Err(tr!(
                "Error on the SSH host ({host}): {message}",
                host = target.destination,
                message = String::from_utf8_lossy(&out.stderr).trim()
            )
            .into());
        }
        Ok(())
    }
}

/// 調べる・置くなどの短いコマンドの ssh を待つ上限。ssh が終わらないことがある（Windows で、SSH のセッションの中から
/// 起動した ssh は、標準出力がパイプだと、SSH 先のコマンドが終わっても終わらない）。待ち続けると、共有の daemon と、
/// それを待つ CLI・アプリが黙って止まる。エンジンを送る・リポジトリを探すなど、長くかかりうるものには付けない。
const SHORT_COMMAND_LIMIT: Duration = Duration::from_secs(60);

/// SSH 先で sh の `script` を実行し、標準出力を返す。`input` は標準入力に流す。
fn run(ssh: &dyn Transport, target: &Target, script: &str, input: Option<&[u8]>) -> Result<String> {
    run_command(ssh, target, &in_sh(script), input, None)
}

/// SSH 先で `command` を（既定のシェルが）実行し、標準出力を返す。`limit` を過ぎても ssh が終わらなければ、止めて
/// 失敗にする。
fn run_command(
    ssh: &dyn Transport,
    target: &Target,
    command: &str,
    input: Option<&[u8]>,
    limit: Option<Duration>,
) -> Result<String> {
    run_detailed(ssh, target, command, input, limit).map_err(RunError::into_error)
}

/// `run_command` の、失敗したのが SSH 先のコマンドか（ssh はつながったか）がわかる形。使い回しの接続がセッションを
/// 断ったら、この ssh だけの接続でやり直す。
fn run_detailed(
    ssh: &dyn Transport,
    target: &Target,
    command: &str,
    input: Option<&[u8]>,
    limit: Option<Duration>,
) -> std::result::Result<String, RunError> {
    match ssh.exec(target, command, input, true, limit) {
        Err(RunError::Refused) => ssh.exec(target, command, input, false, limit),
        result => result,
    }
}

/// SSH 先でのコマンドの失敗。
pub enum RunError {
    /// 使い回しの接続が、新しいセッションを断った（この接続だけの接続でやり直す）。
    Refused,
    /// SSH 先のコマンドが失敗した（ssh はつながった）。
    Command(amonhen_model::Error),
    /// つながらないなど、SSH そのものの失敗。
    Other(amonhen_model::Error),
}

impl RunError {
    pub fn into_error(self) -> amonhen_model::Error {
        match self {
            RunError::Command(e) | RunError::Other(e) => e,
            RunError::Refused => tr!("The SSH host refused another session").into(),
        }
    }
}

impl<E: Into<amonhen_model::Error>> From<E> for RunError {
    fn from(e: E) -> Self {
        RunError::Other(e.into())
    }
}

fn run_on(
    ssh: &str,
    target: &Target,
    command: &str,
    input: Option<&[u8]>,
    share: bool,
    limit: Option<Duration>,
) -> std::result::Result<String, RunError> {
    let mut child = amonhen_model::process::command(ssh)
        .args(base_args(target, share))
        .arg(command)
        .stdin(if input.is_some() {
            Stdio::piped()
        } else {
            Stdio::null()
        })
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|e| tr!("Can’t start {program}: {e}", program = ssh, e = e))?;
    if let Some(data) = input {
        let mut stdin = child.stdin.take().unwrap();
        let data = data.to_vec();
        std::thread::spawn(move || stdin.write_all(&data));
    }
    let Some(out) = wait_within(child, limit)? else {
        return Err(RunError::Other(
            tr!(
                "ssh to {host} didn’t finish in {seconds} seconds",
                host = target.destination,
                seconds = limit.map_or(0, |l| l.as_secs())
            )
            .into(),
        ));
    };
    if !out.status.success() {
        let message = String::from_utf8_lossy(&out.stderr).trim().to_owned();
        if share && session_refused(&message) {
            return Err(RunError::Refused);
        }
        let error = tr!(
            "Error on the SSH host ({host}): {message}",
            host = target.destination,
            message = amonhen_model::process::explain_agent(message)
        )
        .into();
        // ssh そのものの失敗（つながらないなど）は 255。
        return Err(if out.status.code() == Some(255) {
            RunError::Other(error)
        } else {
            RunError::Command(error)
        });
    }
    Ok(String::from_utf8_lossy(&out.stdout).into_owned())
}

/// `child` が終わるのを `limit` まで待ち、標準出力と標準エラーを集める（`wait_with_output` と同じ）。`limit` を
/// 過ぎたら止めて None。止めた後は出力を待たない（ssh が残した子が、パイプを開いたままのことがある）。
fn wait_within(
    mut child: std::process::Child,
    limit: Option<Duration>,
) -> std::io::Result<Option<std::process::Output>> {
    let Some(limit) = limit else {
        return child.wait_with_output().map(Some);
    };
    fn drain<R: std::io::Read + Send + 'static>(
        pipe: Option<R>,
    ) -> Option<std::thread::JoinHandle<Vec<u8>>> {
        pipe.map(|mut pipe| {
            std::thread::spawn(move || {
                let mut data = Vec::new();
                let _ = pipe.read_to_end(&mut data);
                data
            })
        })
    }
    let stdout = drain(child.stdout.take());
    let stderr = drain(child.stderr.take());
    let started = Instant::now();
    let status = loop {
        if let Some(status) = child.try_wait()? {
            break status;
        }
        if started.elapsed() >= limit {
            let _ = child.kill();
            let _ = child.wait();
            return Ok(None);
        }
        std::thread::sleep(Duration::from_millis(10));
    };
    let collect = |h: Option<std::thread::JoinHandle<Vec<u8>>>| {
        h.map(|h| h.join().unwrap_or_default()).unwrap_or_default()
    };
    Ok(Some(std::process::Output {
        status,
        stdout: collect(stdout),
        stderr: collect(stderr),
    }))
}

/// SSH 先のエンジンの置き場所（手元の置き場所と同じ形）。
const ENGINE_DIR: &str = "${XDG_DATA_HOME:-$HOME/.local/share}/amonhen/engine";

/// エンジンのフォルダに置く、そのエンジンのビルドの指紋（`amonhen install` も置く）。
pub const BUILD_FILE: &str = "build";

/// エンジンのフォルダに置く、そのエンジンの版と Feature リスト（`features::line`。`amonhen install` も置く）。別の
/// ビルドのエンジンを使えるかを、起動する前に決める。
pub const FEATURES_FILE: &str = "features";

/// 使わなくなったエンジンを片付けるまでの日数。
const KEEP_DAYS: u32 = 30;

/// SSH 先で使うエンジンと、その用意のしかた（Activity・`amonhen daemon status` に出す）。
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RemoteEngine {
    /// SSH 先でのパス。
    pub path: String,
    /// `configured`（`AMONHEN_REMOTE_ENGINE`）・`installed`（`PATH` の `amonhen`）・`present`（前に送ったもの）・
    /// `pushed`（今回送った）。
    pub source: &'static str,
    /// 送ったときの大きさ（バイト）。
    pub pushed_bytes: Option<u64>,
    /// 別のビルドのものなら、その版。
    pub version: Option<String>,
    /// Windows の SSH 先なら、その既定のシェル（エンジンを起動するコマンドの書き方）。
    pub(crate) windows: Option<Shell>,
    /// ビルドの指紋と Feature リストをまだ記録していない（前の版が置いた、このビルドのもの）。
    unrecorded: bool,
}

impl RemoteEngine {
    pub(crate) fn new(path: String, source: &'static str, windows: Option<Shell>) -> Self {
        Self {
            path,
            source,
            pushed_bytes: None,
            version: None,
            windows,
            unrecorded: false,
        }
    }

    pub fn describe(&self) -> String {
        let how = match self.source {
            "configured" => tr!("specified"),
            "installed" => tr!("installed on the SSH host"),
            "present" => tr!("sent earlier"),
            "paired" => tr!("from the paired machine"),
            _ => tr!("sent now"),
        };
        let how = match &self.version {
            Some(version) => tr!("{how}, version {version}", how = how, version = version),
            None => how,
        };
        match self.pushed_bytes {
            Some(n) => tr!(
                "{path} ({how}, {size} MB)",
                path = self.path,
                how = how,
                size = format!("{:.1}", n as f64 / 1e6)
            ),
            None => tr!("{path} ({how})", path = self.path, how = how),
        }
    }
}

/// SSH 先にエンジンを送る前に、利用者の承認が要る（`HostOptions::push` を決めていない）。エラーの文の終わりに
/// `[amonhen:send-engine {JSON}]` の形で載せる（共有の daemon・C ABI を文のまま通る）。FE は `find` で取り出して
/// 利用者に聞き、送ってよければ `HostOptions::send_engine` に `hash` を入れてつなぎ直す。
#[derive(Clone, Debug, PartialEq, Eq, serde::Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct EngineConsent {
    /// SSH 先（`user@host:port`）。
    pub host: String,
    /// SSH 先の OS と CPU（`uname -sm`、Windows なら `windows x86_64` など）。
    pub platform: String,
    /// 送るエンジンの大きさ（バイト）。
    pub size: u64,
    /// 送るエンジンの中身のハッシュ（置き場所の名前）。承認はこれに対して。
    pub hash: String,
    /// 前に送ったエンジンがある（新しい版に入れ替える）。
    pub update: bool,
}

const CONSENT_MARK: &str = "[amonhen:send-engine ";

impl EngineConsent {
    /// エラーの文から取り出す（なければ None）。
    pub fn find(message: &str) -> Option<Self> {
        let start = message.find(CONSENT_MARK)? + CONSENT_MARK.len();
        serde_json::Deserializer::from_str(&message[start..])
            .into_iter::<Self>()
            .next()?
            .ok()
    }

    /// 大きさ（MB、小数 1 桁）。
    pub fn megabytes(&self) -> String {
        format!("{:.1}", self.size as f64 / 1e6)
    }

    /// エラーの文から印（`[amonhen:send-engine …]`）を除いたもの（利用者に見せる文）。
    pub fn strip(message: &str) -> &str {
        match message.find(CONSENT_MARK) {
            Some(i) => message[..i].trim_end(),
            None => message,
        }
    }
}

impl std::fmt::Display for EngineConsent {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        let text = tr!(
            "Amon Hen needs to send its engine ({size} MB, {platform}) to the SSH host ({host}), and that hasn’t been allowed. Allow it when Amon Hen asks, use --send-engine with the CLI, or install amonhen on the host’s PATH",
            size = self.megabytes(),
            platform = self.platform,
            host = self.host
        );
        let json = serde_json::to_string(self).unwrap_or_default();
        write!(f, "{text} {CONSENT_MARK}{json}]")
    }
}

impl std::error::Error for EngineConsent {}

/// 中継の機械の `amonhen relay` が、先の機械への ssh そのものが失敗した（終了の値が 255）ときに標準エラーの終わりに
/// 書く印。`Relay` が見て、つながらなかった失敗（`RunError::Other`）に分ける。
pub const RELAY_SSH_FAILED: &str = "[amonhen:relay-ssh-failed]";

/// 中継の機械で `amonhen relay` が起動する ssh の引数（`location` は `ssh://user@host:port`、パスなし）。`share` なら
/// 中継の機械で接続を使い回す（ControlMaster）。
pub fn relay_args(location: &str, share: bool, command: &str) -> Result<Vec<String>> {
    let target = Target::parse(location)?;
    if target.via.is_some() || !target.path.is_empty() {
        return Err(tr!(
            "Give amonhen relay an SSH host without a path: {location}",
            location = location
        )
        .into());
    }
    let mut args = base_args(&target, share);
    args.push(command.to_owned());
    Ok(args)
}

/// 中継の機械（`Target::via`）を通る SSH。中継の機械に用意したエンジンの `amonhen relay` が、その機械の ssh・鍵・
/// agent・known_hosts で先の機械につなぎ、標準入出力をそのまま渡す。
pub struct Relay<'a> {
    inner: &'a dyn Transport,
    via: Target,
    engine: String,
}

impl<'a> Relay<'a> {
    /// `inner` で `via` にエンジンを用意する（`amonhen relay` を動かすため。Windows の機械は中継できない）。
    pub fn through(
        inner: &'a dyn Transport,
        via: &Target,
        daemons: &Daemons,
        options: &HostOptions,
    ) -> Result<Self> {
        let engine = prepare(inner, via, daemons, options, false)?;
        if engine.windows.is_some() {
            return Err(tr!(
                "{host} is a Windows host, which can’t relay connections to other SSH hosts",
                host = via.authority()
            )
            .into());
        }
        Ok(Self {
            inner,
            via: via.clone(),
            engine: engine.path,
        })
    }

    /// 中継の機械で、先の機械の `command` を実行する文。
    fn command(&self, target: &Target, command: &str, share: bool) -> String {
        in_sh(&format!(
            "exec {} relay{} {} {}",
            shell_quote(&self.engine),
            if share { " --share" } else { "" },
            shell_quote(&target.host_location()),
            shell_quote(command)
        ))
    }
}

impl Transport for Relay<'_> {
    fn exec(
        &self,
        target: &Target,
        command: &str,
        input: Option<&[u8]>,
        share: bool,
        limit: Option<Duration>,
    ) -> std::result::Result<String, RunError> {
        let relayed = self.command(target, command, share);
        match self.inner.exec(&self.via, &relayed, input, share, limit) {
            Err(RunError::Command(e)) => {
                let message = e.to_string();
                if share && session_refused(&message) {
                    Err(RunError::Refused)
                } else if message.contains(RELAY_SSH_FAILED) {
                    Err(RunError::Other(
                        message
                            .replace(RELAY_SSH_FAILED, "")
                            .trim_end()
                            .to_owned()
                            .into(),
                    ))
                } else {
                    Err(RunError::Command(e))
                }
            }
            result => result,
        }
    }

    fn open(&self, target: &Target, command: &str, share: bool) -> Result<Arc<Connection>> {
        self.inner
            .open(&self.via, &self.command(target, command, share), share)
    }

    fn upload(&self, target: &Target, _local: &std::path::Path, _remote: &str) -> Result<()> {
        Err(tr!(
            "Amon Hen can’t send its engine to {host} through {via}. Install amonhen on {host}’s PATH.",
            host = target.authority(),
            via = self.via.authority()
        )
        .into())
    }
}

/// SSH 先にエンジンを用意して起動し、つなぐ。`ssh` は ssh のコマンド（テストでは偽物を渡す）。
pub fn connect(
    ssh: &str,
    target: &Target,
    daemons: &Daemons,
    options: &HostOptions,
) -> Result<Arc<Connection>> {
    connect_with(&OpenSsh(ssh.to_owned()), target, daemons, options)
}

/// `target` に中継の機械があれば、それを通る SSH を用意する（`relay` に置く）。なければ `ssh` のまま。
fn relayed<'a>(
    ssh: &'a dyn Transport,
    relay: &'a mut Option<Relay<'a>>,
    target: &Target,
    daemons: &Daemons,
    options: &HostOptions,
) -> Result<&'a dyn Transport> {
    let Some(via) = &target.via else {
        return Ok(ssh);
    };
    // 中継の機械の選択がなければ、送ってよいか（`--send-engine`・承認）だけ先の機械のものを使う（承認は送るエンジンの
    // hash なので、違うエンジンには効かない）。
    let via_options = options
        .via
        .as_deref()
        .cloned()
        .unwrap_or_else(|| HostOptions {
            push: options.push,
            send_engine: options.send_engine.clone(),
            ..Default::default()
        });
    Ok(relay.insert(Relay::through(ssh, via, daemons, &via_options)?))
}

/// ペアリングした機械の門番への頼み（`amonhen-paired <words>`）。ほかの SSH 先への中継はできない。
fn paired_command(target: &Target, words: &str) -> Result<String> {
    if target.via.is_some() {
        return Err(tr!(
            "A paired machine doesn’t connect to other SSH hosts. Connect to {host} directly",
            host = target.authority()
        )
        .into());
    }
    Ok(format!("{PAIRED} {words}"))
}

/// `connect` の、SSH の手段（`Transport`）を選べる形。
pub fn connect_with(
    ssh: &dyn Transport,
    target: &Target,
    daemons: &Daemons,
    options: &HostOptions,
) -> Result<Arc<Connection>> {
    if options.paired || options.via.as_ref().is_some_and(|v| v.paired) {
        // `/~/x` はホームから。
        let path = match target.path.strip_prefix("/~") {
            Some(rest) => format!("~{rest}"),
            None => target.path.clone(),
        };
        let command = paired_command(target, &format!("open {}", serde_json::to_string(&path)?))?;
        let slot = SharedSlot::take(&destination_key(target));
        let conn = ssh.open(target, &command, slot.is_some())?;
        if let Some(slot) = slot {
            conn.hold(Box::new(slot));
        }
        conn.set_ssh_engine(
            target.authority(),
            RemoteEngine::new("amonhen".into(), "paired", None),
        );
        return Ok(conn);
    }
    let mut relay = None;
    let ssh = relayed(ssh, &mut relay, target, daemons, options)?;
    let engine = prepare(ssh, target, daemons, options, false)?;
    // 使い回しの接続に載せられるのは、接続先ごとに `SHARED_ENGINES` 個まで。
    let slot = SharedSlot::take(&destination_key(target));
    let command = match engine.windows {
        // 片付けは調べるときに済んでいる。既定のシェルが直接起動する（標準入出力をそのまま渡す）。
        Some(shell) => {
            let mut words = vec!["--stdio".to_owned()];
            if !target.path.is_empty() {
                words.push(windows_host::engine_path(&target.path));
            }
            let words: Vec<&str> = words.iter().map(String::as_str).collect();
            shell.command(&engine.path, &words)?
        }
        None => {
            let start = format!(
                "exec {} --stdio {}",
                shell_quote(&engine.path),
                target.shell_path()
            );
            in_sh(&format!(
                "{}; {}",
                cleanup_script(&engine),
                through_login_shell(options, start.trim_end())
            ))
        }
    };
    let conn = ssh.open(target, &command, slot.is_some())?;
    if let Some(slot) = slot {
        conn.hold(Box::new(slot));
    }
    conn.set_ssh_engine(target.authority(), engine);
    Ok(conn)
}

/// SSH 先の `target.path` の下のリポジトリを探す（リポジトリの一覧の、SSH 先のスキャンするフォルダ）。エンジンを
/// 用意して `amonhen find-repositories` を実行し、見つけたものを `target.path` からのパスで返す（`/~/prj` の下なら
/// `/~/prj/x` の形）。
pub fn find_repositories(
    ssh: &str,
    target: &Target,
    daemons: &Daemons,
    options: &HostOptions,
    depth: u32,
    excludes: &[String],
) -> Result<Vec<String>> {
    find_repositories_with(
        &OpenSsh(ssh.to_owned()),
        target,
        daemons,
        options,
        depth,
        excludes,
    )
}

/// `find_repositories` の、SSH の手段（`Transport`）を選べる形。
pub fn find_repositories_with(
    ssh: &dyn Transport,
    target: &Target,
    daemons: &Daemons,
    options: &HostOptions,
    depth: u32,
    excludes: &[String],
) -> Result<Vec<String>> {
    // 開いてよいリポジトリは `places` にある。フォルダは探せない。
    if options.paired || options.via.as_ref().is_some_and(|v| v.paired) {
        return Err(tr!(
            "This isn’t available from a paired device. Do it on the machine with the repository"
        )
        .into());
    }
    let mut relay = None;
    let ssh = relayed(ssh, &mut relay, target, daemons, options)?;
    let engine = prepare(ssh, target, daemons, options, false)?;
    let out = match engine.windows {
        Some(shell) => {
            let depth = depth.to_string();
            let mut words = vec!["find-repositories", "--depth", &depth];
            for e in excludes {
                words.extend(["--exclude", e.as_str()]);
            }
            let path = windows_host::engine_path(&target.path);
            words.push(&path);
            run_command(
                ssh,
                target,
                &shell.command(&engine.path, &words)?,
                None,
                None,
            )?
        }
        None => {
            let excludes: String = excludes
                .iter()
                .map(|e| format!(" --exclude {}", shell_quote(e)))
                .collect();
            let start = format!(
                "exec {} find-repositories --depth {depth}{excludes} {}",
                shell_quote(&engine.path),
                target.shell_path()
            );
            run(
                ssh,
                target,
                &format!(
                    "{}; {}",
                    cleanup_script(&engine),
                    through_login_shell(options, &start)
                ),
                None,
            )?
        }
    };
    let base = target.path.trim_end_matches('/');
    Ok(out
        .lines()
        .filter(|line| !line.is_empty())
        .map(|line| {
            if line == "." {
                base.to_owned()
            } else {
                format!("{base}/{line}")
            }
        })
        .collect())
}

/// SSH 先の、アプリ・TUI のブックマーク・探すフォルダ・最近開いたもの（エンジンの `places` の JSON。形は
/// `amonhen places`）。ペアリングした端末が、その機械を開くときの候補に使う。
pub fn places_with(
    ssh: &dyn Transport,
    target: &Target,
    daemons: &Daemons,
    options: &HostOptions,
) -> Result<String> {
    places_command_with(ssh, target, daemons, options, &[])
}

/// SSH 先の探すフォルダ `folder`（その機械から見た場所。`places` の `scanRoots` の `path`）の深さを変える
/// （`amonhen places set-depth`）。ペアリングした端末が、その機械のフォルダの深さを変えるのに使う。
pub fn set_scan_depth_with(
    ssh: &dyn Transport,
    target: &Target,
    daemons: &Daemons,
    options: &HostOptions,
    folder: &str,
    depth: u32,
) -> Result<()> {
    let depth = depth.to_string();
    places_command_with(
        ssh,
        target,
        daemons,
        options,
        &["set-depth", folder, &depth],
    )?;
    Ok(())
}

/// SSH 先のエンジンで `amonhen places <args>…` を動かし、標準出力を返す。
fn places_command_with(
    ssh: &dyn Transport,
    target: &Target,
    daemons: &Daemons,
    options: &HostOptions,
    args: &[&str],
) -> Result<String> {
    if options.paired || options.via.as_ref().is_some_and(|v| v.paired) {
        if !args.is_empty() {
            return Err(tr!(
                "This isn’t available from a paired device. Do it on the machine with the repository"
            )
            .into());
        }
        let command = paired_command(target, "places")?;
        return run_command(ssh, target, &command, None, Some(SHORT_COMMAND_LIMIT));
    }
    let mut relay = None;
    let ssh = relayed(ssh, &mut relay, target, daemons, options)?;
    let engine = prepare(ssh, target, daemons, options, false)?;
    let mut all = vec!["places"];
    all.extend_from_slice(args);
    match engine.windows {
        Some(shell) => run_command(ssh, target, &shell.command(&engine.path, &all)?, None, None),
        None => {
            let quoted: Vec<String> = all.iter().map(|a| shell_quote(a)).collect();
            let start = format!("exec {} {}", shell_quote(&engine.path), quoted.join(" "));
            run(
                ssh,
                target,
                &format!(
                    "{}; {}",
                    cleanup_script(&engine),
                    through_login_shell(options, &start)
                ),
                None,
            )
        }
    }
}

/// シェルの文（`command`。エンジンの起動と、PATH の amonhen を探す文）を、選んでいれば SSH 先のログインシェルの
/// 環境で（`HostOptions::login_shell`）。ログインシェルの中で sh を起動して環境を書き出し（`export -p`）、それを
/// 取り込んでから `command` を実行する。ログインシェルの起動ファイルが何かを表示しても、印より前は捨てるので通信に
/// 混ざらない。起動ファイルが標準入力を読んでも、通信を食わないよう `/dev/null` を渡す。csh・tcsh は `-l` と `-c`
/// を一緒に使えないので、起動ファイルを読まずに始め（`-f`）、ログインシェルが読むものを同じ順に読む（そこでの表示は
/// 標準エラーへ）。
fn through_login_shell(options: &HostOptions, command: &str) -> String {
    if options.login_shell != Some(true) {
        return command.to_owned();
    }
    const MARK: &str = "--amonhen-login-environment--";
    let dump = format!(
        "exec /bin/sh -c {}",
        shell_quote(&format!("echo {MARK}; export -p"))
    );
    let csh = format!(
        "if ( -r /etc/csh.cshrc ) source /etc/csh.cshrc > /dev/stderr; \
         if ( -r /etc/csh.login ) source /etc/csh.login > /dev/stderr; \
         if ( -r ~/$AMONHEN_RC ) source ~/$AMONHEN_RC > /dev/stderr; \
         if ( -r ~/.login ) source ~/.login > /dev/stderr; \
         unsetenv AMONHEN_RC; {dump}"
    );
    format!(
        r#"case "${{SHELL##*/}}" in csh|tcsh) r=.cshrc; [ "${{SHELL##*/}}" = tcsh ] && [ -r ~/.tcshrc ] && r=.tcshrc; e=$(AMONHEN_RC=$r "$SHELL" -f -c {csh} </dev/null);; *) e=$("${{SHELL:-/bin/sh}}" -l -c {dump} </dev/null);; esac; case "$e" in *{MARK}*) eval "${{e#*{MARK}}}";; esac; {command}"#,
        csh = shell_quote(&csh),
        dump = shell_quote(&dump),
    )
}

/// 調べた SSH 先のエンジン 1 つ。
struct Candidate {
    path: String,
    source: &'static str,
    /// 置いたものなら、中身のハッシュの名前。
    hash: Option<String>,
    build: String,
    /// 版と Feature リスト（前の版のエンジンにはない）。
    features: Option<(String, Vec<String>)>,
}

/// 使うものを選ぶ: このビルドのもの（先に挙げたものから）、なければ、要る Feature がそろう中でいちばん新しいもの
/// （同じ版なら、このビルドにある Feature の欠けが少ないもの）。`exact` なら、このビルドのものだけ。
fn choose(candidates: &[Candidate], exact: bool) -> Option<&Candidate> {
    if let Some(same) = candidates.iter().find(|c| c.build == crate::BUILD_ID) {
        return Some(same);
    }
    let rank = |c: &Candidate| {
        let (version, features) = c.features.as_ref()?;
        if !crate::features::missing_required(features).is_empty() {
            return None;
        }
        let lacks = crate::features::own()
            .iter()
            .filter(|f| !features.contains(f))
            .count();
        Some((
            crate::engines::version_key(version),
            std::cmp::Reverse(lacks),
        ))
    };
    candidates
        .iter()
        .filter(|_| !exact)
        .filter_map(|c| rank(c).map(|r| (r, c)))
        .max_by(|(a, _), (b, _)| a.cmp(b))
        .map(|(_, c)| c)
}

/// SSH 先で使うエンジンを決め、なければ送り込む。`exact` なら、このビルドのものだけを使う（別の版で代わりにしない）。
fn prepare(
    ssh: &dyn Transport,
    target: &Target,
    daemons: &Daemons,
    options: &HostOptions,
    exact: bool,
) -> Result<RemoteEngine> {
    // 環境変数が先、次に SSH 先ごとの選択。
    let chosen = options.engine.as_deref().filter(|e| !e.is_empty());
    let configured = daemons
        .remote_engine
        .clone()
        .or_else(|| chosen.filter(|e| is_engine_path(e)).map(str::to_owned));
    let (only_installed, skip_installed) = match chosen {
        _ if configured.is_some() => (false, false),
        Some("installed") => (true, false),
        Some("sent") => (false, true),
        _ => (false, false),
    };
    let wanted = format!("(build {})", crate::BUILD_ID);
    // None なら、送る前に聞く。
    let push = daemons.push.or(options.push);
    // OS と CPU、置き場所、PATH の amonhen の版、置いてあるエンジン（ハッシュの名前と、記録したビルドの指紋・Feature
    // リスト）を 1 回で調べる。PATH のものが別のビルドなら、版の行のタブの後ろに Feature リストを添える。
    // ログインシェル経由なら、PATH の amonhen もログインシェルの PATH で探す。
    // sh で調べられなければ Windows かもしれない（PowerShell で調べる）。Windows だった接続先は、先に PowerShell で。
    let key = destination_key(target);
    let windows_probe = || {
        run_command(
            ssh,
            target,
            &windows_host::encoded(&windows_host::probe_script(
                crate::BUILD_ID,
                BUILD_FILE,
                FEATURES_FILE,
                KEEP_DAYS,
            )),
            None,
            Some(SHORT_COMMAND_LIMIT),
        )
    };
    let (probe, windows) = if known_windows(&key) {
        (windows_probe()?, true)
    } else {
        match run_detailed(
            ssh,
            target,
            &in_sh(&through_login_shell(
                options,
                &format!(
                    r#"uname -sm; D="{ENGINE_DIR}"; echo "$D"; a=$(command -v amonhen 2>/dev/null); if [ -n "$a" ]; then echo "$a"; v=$("$a" --version 2>/dev/null | head -1); case "$v" in *"{wanted}") echo "$v";; *) printf '%s\t%s\n' "$v" "$("$a" --features 2>/dev/null | head -1)";; esac; else echo; echo; fi; for e in "$D"/*/; do [ -x "${{e}}amonhen" ] || continue; e=${{e%/}}; echo "${{e##*/}} $(cat "$e/{BUILD_FILE}" 2>/dev/null) $(cat "$e/{FEATURES_FILE}" 2>/dev/null)"; done; true"#
                ),
            )),
            None,
            Some(SHORT_COMMAND_LIMIT),
        ) {
            Ok(probe) => (probe, false),
            // つながったのに sh が動かなければ、Windows かもしれない。Windows でもなければ、sh での失敗を伝える。
            Err(RunError::Command(e)) => match windows_probe() {
                Ok(probe) if probe.starts_with("windows ") => {
                    remember_windows(&key);
                    (probe, true)
                }
                _ => return Err(e),
            },
            Err(e) => return Err(e.into_error()),
        }
    };
    let mut lines = probe.lines();
    let uname = lines.next().unwrap_or_default().to_owned();
    let dir = lines.next().unwrap_or_default().to_owned();
    let installed = lines.next().unwrap_or_default().to_owned();
    let installed_version = lines.next().unwrap_or_default().to_owned();
    let shell = windows.then(|| Shell::from_default_shell(lines.next().unwrap_or_default()));
    let (installed_version, installed_features) = installed_version
        .split_once('\t')
        .unwrap_or((&installed_version, ""));
    // 置いたエンジンのパス。
    let engine_at = |hash: &str| match shell {
        Some(_) => format!("{}\\amonhen.exe", windows_host::engine_dir(&dir, hash)),
        None => format!("{dir}/{hash}/amonhen"),
    };
    // 置いてあるもの（前の版が置いたものは、ビルドの指紋や Feature リストの記録がなく空）。
    let present: Vec<Candidate> = lines
        .filter_map(|line| {
            let mut parts = line.splitn(3, ' ');
            let hash = parts.next().filter(|h| !h.is_empty())?;
            let build = parts.next()?;
            Some(Candidate {
                path: engine_at(hash),
                source: "present",
                hash: Some(hash.to_owned()),
                build: build.trim().to_owned(),
                features: crate::features::parse_line(parts.next().unwrap_or_default()),
            })
        })
        .collect();
    let has_present = !present.is_empty();
    let mut candidates = Vec::new();
    if !skip_installed && !installed.is_empty() {
        let same = installed_version.ends_with(&wanted);
        candidates.push(Candidate {
            path: installed.clone(),
            source: "installed",
            hash: None,
            build: if same { crate::BUILD_ID } else { "" }.to_owned(),
            features: crate::features::parse_line(installed_features),
        });
    }
    if !only_installed {
        candidates.extend(present);
    }

    let engine = if let Some(path) = configured {
        RemoteEngine::new(path, "configured", shell)
    } else if let Some(c) = choose(&candidates, exact) {
        // このビルドのもの（ほかの機械・VSCode 拡張が置いたものも）か、別のビルドでも使えるもの。
        let other = c.build != crate::BUILD_ID;
        RemoteEngine {
            version: other
                .then(|| c.features.as_ref().map(|(v, _)| v.clone()))
                .flatten(),
            ..RemoteEngine::new(c.path.clone(), c.source, shell)
        }
    } else if only_installed {
        // PATH のものを使うと決めたのに、ないか、このビルドではない。
        return Err(if installed.is_empty() {
            tr!(
                "No amonhen on the PATH of the SSH host ({host}). The host’s settings choose the one on the PATH; choose another engine there, or install this build on the host",
                host = target.destination
            )
        } else {
            tr!(
                "The amonhen on the PATH of the SSH host ({host}) is another build ({version}). The host’s settings choose the one on the PATH; choose another engine there, or install this build on the host",
                host = target.destination,
                version = installed_version.trim()
            )
        }
        .into());
    } else {
        let (local, data) = daemons.for_platform(&uname)?;
        let digest = sha1_smol::Sha1::from(&data).digest().to_string();
        let hash = &digest[..16];
        let path = engine_at(hash);
        if candidates.iter().any(|c| c.hash.as_deref() == Some(hash)) {
            // このビルドのものなのに、記録がない。
            RemoteEngine {
                unrecorded: true,
                ..RemoteEngine::new(path, "present", shell)
            }
        } else if push.is_none() && options.send_engine.as_deref() != Some(hash) {
            // 初めて送るときも、版が変わって送り直すときも、利用者に聞く。
            return Err(EngineConsent {
                host: target.authority(),
                platform: uname.trim().to_owned(),
                size: data.len() as u64,
                hash: hash.to_owned(),
                update: has_present,
            }
            .into());
        } else if push == Some(false) {
            return Err(tr!(
                "No usable engine on the SSH host ({host}), and sending one is turned off (the host’s settings, or AMONHEN_PUSH=0). Install amonhen on the host’s PATH, or set its location with AMONHEN_REMOTE_ENGINE",
                host = target.destination
            )
            .into());
        } else if shell.is_some() {
            let file = UploadFile::new(&local, &data, hash)?;
            push_windows(
                ssh,
                target,
                &file.path,
                &windows_host::engine_dir(&dir, hash),
                &digest,
            )?;
            RemoteEngine {
                pushed_bytes: Some(data.len() as u64),
                ..RemoteEngine::new(path, "pushed", shell)
            }
        } else {
            // 書きかけを使わないよう、一時的な名前で書いてから置き換える。置いたら中身のハッシュを確かめる。
            let d = format!("{}/{hash}", shell_quote(&dir));
            // ビルドの指紋も置く（次から、手元のエンジンを読まずにこれを選べる）。
            let script = format!(
                r#"mkdir -p {d} && printf '%s' {build} > {d}/{BUILD_FILE} && cat > {d}/amonhen.tmp.$$ && chmod 755 {d}/amonhen.tmp.$$ && mv {d}/amonhen.tmp.$$ {d}/amonhen && (sha1sum {d}/amonhen 2>/dev/null || shasum {d}/amonhen) | cut -d' ' -f1"#,
                build = crate::BUILD_ID
            );
            let got = run(ssh, target, &script, Some(&data))?;
            if got.trim() != digest {
                let _ = run(ssh, target, &format!("rm -rf {d}"), None);
                return Err(tr!(
                    "The engine sent to the SSH host ({host}) doesn’t match (sent {sent}, SSH host {got})",
                    host = target.destination,
                    sent = digest,
                    got = got.trim()
                )
                .into());
            }
            RemoteEngine {
                pushed_bytes: Some(data.len() as u64),
                unrecorded: true,
                ..RemoteEngine::new(path, "pushed", None)
            }
        }
    };
    Ok(engine)
}

/// scp で送るエンジンのファイル。scp はファイルを送るので、圧縮して置いたもの（`engines::COMPRESSED`）は、展開した
/// 中身 `data` を一時的なファイルに書く（なくなるときに消す）。そのままのものは、そのファイルを送る。
struct UploadFile {
    path: PathBuf,
    temporary: bool,
}

impl UploadFile {
    fn new(local: &std::path::Path, data: &[u8], hash: &str) -> Result<Self> {
        if !local
            .to_string_lossy()
            .ends_with(crate::engines::COMPRESSED)
        {
            return Ok(Self {
                path: local.to_path_buf(),
                temporary: false,
            });
        }
        let path =
            std::env::temp_dir().join(format!("amonhen-engine-{hash}-{}.exe", std::process::id()));
        std::fs::write(&path, data)
            .map_err(|e| tr!("Can’t write {path}: {e}", path = path.display(), e = e))?;
        Ok(Self {
            path,
            temporary: true,
        })
    }
}

impl Drop for UploadFile {
    fn drop(&mut self) {
        if self.temporary {
            let _ = std::fs::remove_file(&self.path);
        }
    }
}

/// Windows の SSH 先の `dir` に、手元の `local` を送る。scp で一時的な名前で送ってから置き換え、中身のハッシュ
/// （`digest`）を確かめる。合わなければ消してやめる。OpenSSH では scp を使っている ssh で（`-S`）、同じ使い回しの
/// 接続の上で。
fn push_windows(
    ssh: &dyn Transport,
    target: &Target,
    local: &std::path::Path,
    dir: &str,
    digest: &str,
) -> Result<()> {
    run_command(
        ssh,
        target,
        &windows_host::encoded(&windows_host::mkdir_script(dir)),
        None,
        Some(SHORT_COMMAND_LIMIT),
    )?;
    let tmp = format!("amonhen.tmp.{}", std::process::id());
    ssh.upload(target, local, &format!("{}/{tmp}", dir.replace('\\', "/")))?;
    let got = run_command(
        ssh,
        target,
        &windows_host::encoded(&windows_host::finish_script(
            dir,
            &tmp,
            crate::BUILD_ID,
            BUILD_FILE,
            FEATURES_FILE,
        )),
        None,
        Some(SHORT_COMMAND_LIMIT),
    )?;
    if got.trim() != digest {
        let _ = run_command(
            ssh,
            target,
            &windows_host::encoded(&windows_host::remove_script(dir)),
            None,
            Some(SHORT_COMMAND_LIMIT),
        );
        return Err(tr!(
            "The engine sent to the SSH host ({host}) doesn’t match (sent {sent}, SSH host {got})",
            host = target.destination,
            sent = digest,
            got = got.trim()
        )
        .into());
    }
    Ok(())
}

/// scp に渡す手元のパス。Windows の `\\?\` で始まるパス（`canonicalize` の形）は、scp が `:` の前を接続先と
/// 読む（`hostname contains invalid characters`）ので、ふつうの形にする。
fn scp_local_path(local: &std::path::Path) -> String {
    let text = local.display().to_string();
    if let Some(rest) = text.strip_prefix(r"\\?\UNC\") {
        format!(r"\\{rest}")
    } else if let Some(rest) = text.strip_prefix(r"\\?\") {
        rest.to_owned()
    } else {
        text
    }
}

/// `ssh` の隣の scp。隣になければ（`ssh` だけ、`AMONHEN_SSH` で差し替えたもの）PATH の scp。
fn scp_program(ssh: &str) -> String {
    let path = std::path::Path::new(ssh);
    let name = match path.file_name().and_then(|n| n.to_str()) {
        Some(n) if n.eq_ignore_ascii_case("ssh.exe") => "scp.exe",
        _ => "scp",
    };
    let beside = path.with_file_name(name);
    if path.parent().is_some_and(|p| !p.as_os_str().is_empty()) && beside.is_file() {
        beside.display().to_string()
    } else {
        name.to_owned()
    }
}

/// 使う印を更新し、`KEEP_DAYS` 日使われていないエンジン（と前の置き場所 `~/.cache/amonhen` の古い daemon）を
/// 片付けるシェルの文。動いているエンジンのファイルを消しても、そのプロセスはそのまま動く（Linux・macOS）。
/// 書きかけの一時ファイルも、1 日たったものだけ消す。
fn cleanup_script(engine: &RemoteEngine) -> String {
    let mark = if matches!(engine.source, "present" | "pushed") {
        let dir = shell_quote(engine.path.trim_end_matches("/amonhen"));
        let mut mark = format!("touch {dir}/used 2>/dev/null; ");
        // 送ったばかりか、前の版が置いた（指紋の記録がない）このビルドのもの。Feature リストはエンジン自身に聞く。
        if engine.unrecorded {
            mark.push_str(&format!(
                "[ -f {dir}/{BUILD_FILE} ] || printf '%s' {} > {dir}/{BUILD_FILE} 2>/dev/null; {dir}/amonhen --features > {dir}/{FEATURES_FILE}.tmp.$$ 2>/dev/null && mv {dir}/{FEATURES_FILE}.tmp.$$ {dir}/{FEATURES_FILE}; ",
                crate::BUILD_ID
            ));
        }
        mark
    } else {
        String::new()
    };
    format!(
        r#"{mark}D="{ENGINE_DIR}"; for e in "$D"/*; do [ -d "$e" ] || continue; [ -e "$e/used" ] || touch "$e/used"; [ -n "$(find "$e/used" -mtime +{KEEP_DAYS} 2>/dev/null)" ] && rm -rf "$e"; find "$e" -name 'amonhen.tmp.*' -mtime +0 -exec rm -f {{}} + 2>/dev/null; done 2>/dev/null; find "$HOME/.cache/amonhen" -name 'amonhend-*' -mtime +{KEEP_DAYS} -exec rm -f {{}} + 2>/dev/null; true"#
    )
}

/// 手元の OS と CPU を、`uname -sm` から作る名前と同じ形で（`darwin-aarch64` など）。
pub fn local_platform() -> String {
    let os = match std::env::consts::OS {
        "macos" => "darwin",
        other => other,
    };
    format!("{os}-{}", std::env::consts::ARCH)
}

#[cfg(test)]
mod host_options_tests {
    use super::{Candidate, HostOptions, choose};

    #[test]
    fn chooses_this_build_then_the_newest_usable_engine() {
        let all = crate::features::own().to_vec();
        let without =
            |name: &str| -> Vec<String> { all.iter().filter(|f| *f != name).cloned().collect() };
        let engine = |path: &str, build: &str, version: &str, features: &[String]| Candidate {
            path: path.into(),
            source: "present",
            hash: None,
            build: build.into(),
            features: (!version.is_empty()).then(|| (version.into(), features.to_vec())),
        };
        let mut engines = vec![
            engine("no-list", "a", "", &[]),
            engine("old", "b", "0.5.1", &all),
            engine("unusable", "c", "0.9.0", &without("Refs")),
            engine("new-but-lacking", "d", "0.5.10", &without("Op.Gh")),
            engine("new", "e", "0.5.10", &all),
            engine("snapshot", "f", "0.5.10-snapshot.3", &all),
        ];
        let path = |engines: &[Candidate], exact| choose(engines, exact).map(|c| c.path.clone());
        assert_eq!(path(&engines, false).as_deref(), Some("new"));
        assert_eq!(path(&engines[..1], false), None);
        // 別の版で代わりにしないとき。
        assert_eq!(path(&engines, true), None);
        engines.push(engine("same", crate::BUILD_ID, "", &[]));
        assert_eq!(path(&engines, false).as_deref(), Some("same"));
        assert_eq!(path(&engines, true).as_deref(), Some("same"));
    }

    #[test]
    fn host_options_round_trip_through_json() {
        let options = HostOptions {
            paired: false,
            engine: Some("sent".into()),
            push: Some(false),
            login_shell: Some(true),
            send_engine: None,
            via: None,
        };
        assert!(options.to_json().contains("\"loginShell\":true"));
        // 中継の機械の選択は、あるときだけ載せる。
        assert!(!options.to_json().contains("via"));
        let relayed = HostOptions::from_json(r#"{"push":true,"via":{"push":false}}"#);
        assert_eq!(relayed.via.as_deref().and_then(|v| v.push), Some(false));
        // 1 回だけの承認は、なければ JSON に載せない。
        assert!(!options.to_json().contains("sendEngine"));
        let login = super::through_login_shell(&options, "exec x");
        assert!(
            login.starts_with(r#"case "${SHELL##*/}" in csh|tcsh)"#),
            "{login}"
        );
        assert!(login.ends_with("; exec x"), "{login}");
        // 包んだ文の `\` は引用符の外に出す（fish は一重引用符の中の `\'` を引用符と読む）。
        assert_eq!(super::in_sh(r"a'b\c"), r"exec /bin/sh -c 'a'\''b'\\'c'");
        assert_eq!(
            super::through_login_shell(&HostOptions::default(), "exec x"),
            "exec x"
        );
        assert_eq!(HostOptions::from_json(&options.to_json()), options);
        assert!(HostOptions::from_json("").is_empty());
        assert!(HostOptions::from_json("{}").is_empty());
        // 前の版の git の選択（今は SSH 先の設定にある）は読み捨てる。
        assert!(HostOptions::from_json(r#"{"git":"/usr/local/bin/git"}"#).is_empty());
    }

    #[test]
    fn engine_consent_survives_the_error_text() {
        let consent = super::EngineConsent {
            host: "me@dev:2222".into(),
            platform: "Linux x86_64".into(),
            size: 12_345_678,
            hash: "0123456789abcdef".into(),
            update: true,
        };
        // 共有の daemon は理由の前に文を足す。
        let message = format!("Can’t open ssh://me@dev:2222/x: {consent}");
        assert_eq!(super::EngineConsent::find(&message), Some(consent));
        assert_eq!(
            super::EngineConsent::strip(&message),
            "Can’t open ssh://me@dev:2222/x: Amon Hen needs to send its engine (12.3 MB, Linux x86_64) to the SSH host (me@dev:2222), and that hasn’t been allowed. Allow it when Amon Hen asks, use --send-engine with the CLI, or install amonhen on the host’s PATH"
        );
        assert_eq!(super::EngineConsent::find("Can’t open x: no"), None);
        let approved = HostOptions {
            send_engine: Some("0123456789abcdef".into()),
            ..Default::default()
        };
        assert_eq!(HostOptions::from_json(&approved.to_json()), approved);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 何を渡されても `script` を実行する ssh の代わり。
    #[cfg(unix)]
    fn fake_ssh(dir: &std::path::Path, script: &str) -> String {
        use std::os::unix::fs::PermissionsExt;
        let path = dir.join("ssh");
        std::fs::write(&path, format!("#!/bin/sh\n{script}\n")).unwrap();
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
        path.display().to_string()
    }

    #[cfg(unix)]
    #[test]
    fn short_commands_give_up_when_ssh_does_not_finish() {
        let dir = tempfile::tempdir().unwrap();
        let target = Target::parse("ssh://host/repo").unwrap();
        // 出力は届くのに終わらない ssh（Windows で SSH のセッションの中から起動したときのように）。
        let stuck = fake_ssh(dir.path(), "echo hi; sleep 30");
        let started = Instant::now();
        let err = run_command(
            &OpenSsh(stuck),
            &target,
            "x",
            None,
            Some(Duration::from_millis(500)),
        )
        .unwrap_err()
        .to_string();
        assert!(
            started.elapsed() < Duration::from_secs(10),
            "{:?}",
            started.elapsed()
        );
        assert!(err.contains("host"), "{err}");
        // 終わるものは、上限があっても今までどおり出力を返す。
        let quick = fake_ssh(dir.path(), "echo hi");
        assert_eq!(
            run_command(
                &OpenSsh(quick),
                &target,
                "x",
                None,
                Some(Duration::from_secs(10))
            )
            .unwrap(),
            "hi\n"
        );
    }

    #[test]
    fn control_path_fits_a_unix_socket() {
        // %C は 40 文字の hash、%i は uid に置き換わる。
        let path = control_path()
            .replace("%C", &"0".repeat(40))
            .replace("%i", "4294967295");
        assert!(path.len() + 17 <= 104, "{path}");
    }

    #[test]
    fn parses_relayed_locations() {
        let t = Target::parse("ssh://dev@build:2222/srv/r?via=me@mac:2200").unwrap();
        assert_eq!(
            (t.destination.as_str(), t.port.as_deref(), t.path.as_str()),
            ("dev@build", Some("2222"), "/srv/r")
        );
        let via = t.via.as_deref().unwrap();
        assert_eq!(
            (
                via.destination.as_str(),
                via.port.as_deref(),
                via.path.as_str()
            ),
            ("me@mac", Some("2200"), "")
        );
        assert_eq!(t.host_location(), "ssh://dev@build:2222");
        assert_eq!(destination_key(&t), "me@mac:2200>dev@build:2222");
        // 中継は 1 段だけ、空の中継は不可。
        assert!(Target::parse("ssh://c/r?via=b?via=a").is_err());
        assert!(Target::parse("ssh://b/r?via=").is_err());
        assert!(Target::parse("ssh://b/r?via=a/x").is_err());
        assert!(Target::parse("ssh://dev/r").unwrap().via.is_none());
        // パスなし（その機械の設定）も中継できる。
        let host = Target::parse("ssh://build?via=mac").unwrap();
        assert_eq!(
            (host.destination.as_str(), host.path.as_str()),
            ("build", "")
        );
    }

    #[test]
    fn relay_args_reach_the_host_without_a_path() {
        let args = relay_args("ssh://dev@build:2222", false, "echo hi").unwrap();
        assert_eq!(
            &args[args.len() - 4..],
            ["-p", "2222", "dev@build", "echo hi"]
        );
        assert!(args.contains(&"BatchMode=yes".to_owned()));
        assert!(relay_args("ssh://build/srv/r", false, "x").is_err());
        assert!(relay_args("ssh://build?via=mac", false, "x").is_err());
    }

    /// 中継の機械で動かした文と、返す結果を決めておく SSH。
    struct Recorded {
        commands: std::sync::Mutex<Vec<(String, String, bool)>>,
        result: fn() -> std::result::Result<String, RunError>,
    }

    impl Transport for Recorded {
        fn exec(
            &self,
            target: &Target,
            command: &str,
            _input: Option<&[u8]>,
            share: bool,
            _limit: Option<Duration>,
        ) -> std::result::Result<String, RunError> {
            self.commands
                .lock()
                .unwrap()
                .push((target.authority(), command.to_owned(), share));
            (self.result)()
        }

        fn open(&self, _target: &Target, _command: &str, _share: bool) -> Result<Arc<Connection>> {
            Err("not used".into())
        }

        fn upload(&self, _target: &Target, _local: &std::path::Path, _remote: &str) -> Result<()> {
            Err("not used".into())
        }
    }

    #[test]
    fn relays_commands_through_the_engine_on_the_relay() {
        let target = Target::parse("ssh://dev@build/srv/r?via=mac").unwrap();
        let inner = Recorded {
            commands: Default::default(),
            result: || Ok("out".into()),
        };
        let relay = Relay {
            inner: &inner,
            via: (**target.via.as_ref().unwrap()).clone(),
            engine: "/u/.local/share/amonhen/engine/x/amonhen".into(),
        };
        assert_eq!(
            relay
                .exec(&target, "echo 'hi'", None, true, None)
                .ok()
                .as_deref(),
            Some("out")
        );
        let (host, command, share) = inner.commands.lock().unwrap()[0].clone();
        assert_eq!((host.as_str(), share), ("mac", true));
        assert_eq!(
            command,
            in_sh(&format!(
                "exec '/u/.local/share/amonhen/engine/x/amonhen' relay --share 'ssh://dev@build' {}",
                shell_quote("echo 'hi'")
            ))
        );
        assert!(
            relay
                .upload(&target, std::path::Path::new("/e"), "C:/e")
                .is_err()
        );
    }

    #[test]
    fn tells_relay_failures_apart() {
        let target = Target::parse("ssh://build/srv/r?via=mac").unwrap();
        let relay_with = |result: fn() -> std::result::Result<String, RunError>| Recorded {
            commands: Default::default(),
            result,
        };
        let check = |inner: &Recorded| {
            let relay = Relay {
                inner,
                via: (**target.via.as_ref().unwrap()).clone(),
                engine: "amonhen".into(),
            };
            relay.exec(&target, "true", None, true, None)
        };
        // 先の機械への ssh がつながらなければ、つながらなかった失敗（印は消す）。
        let failed = relay_with(|| {
            Err(RunError::Command(
                format!("Host key verification failed.\n{RELAY_SSH_FAILED}").into(),
            ))
        });
        match check(&failed) {
            Err(RunError::Other(e)) => assert_eq!(e.to_string(), "Host key verification failed."),
            _ => panic!("expected an SSH failure"),
        }
        // 中継の機械の使い回しの接続が断ったら、やり直せるように。
        let refused = relay_with(|| Err(RunError::Command("mux_client_request_session: x".into())));
        assert!(matches!(check(&refused), Err(RunError::Refused)));
        // 先の機械のコマンドの失敗は、そのまま。
        let command = relay_with(|| Err(RunError::Command("no such file".into())));
        assert!(matches!(check(&command), Err(RunError::Command(_))));
    }

    #[test]
    fn parses_ssh_locations() {
        let t = Target::parse("ssh://me@dev:2222/home/me/repo").unwrap();
        assert_eq!(
            (t.destination.as_str(), t.port.as_deref(), t.path.as_str()),
            ("me@dev", Some("2222"), "/home/me/repo")
        );
        assert_eq!(
            Target::parse("ssh://dev/~/src/it's").unwrap().shell_path(),
            r#""$HOME"/'src/it'\''s'"#
        );
        assert_eq!(
            Target::parse("ssh://dev/srv/r").unwrap().shell_path(),
            "'/srv/r'"
        );
        // ホストだけなら、その機械の設定を扱う（パスは空）。
        let host = Target::parse("ssh://me@dev:22").unwrap();
        assert_eq!(
            (
                host.destination.as_str(),
                host.port.as_deref(),
                host.path.as_str()
            ),
            ("me@dev", Some("22"), "")
        );
        assert_eq!(host.shell_path(), "");
        assert!(Target::parse("ssh:///x").is_err());
        assert!(Target::parse("ssh://").is_err());
    }

    #[test]
    fn tells_engine_paths_apart() {
        assert!(is_engine_path("/opt/amonhen/bin/amonhen"));
        assert!(is_engine_path(r"C:\Tools\amonhen.exe"));
        assert!(is_engine_path("c:/tools/amonhen.exe"));
        assert!(is_engine_path(r"\\nas\tools\amonhen.exe"));
        assert!(!is_engine_path("installed"));
        assert!(!is_engine_path("sent"));
        assert!(!is_engine_path("C:amonhen.exe"));
        assert_eq!(
            scp_local_path(std::path::Path::new(r"\\?\C:\src\amonhen.exe")),
            r"C:\src\amonhen.exe"
        );
        assert_eq!(
            scp_local_path(std::path::Path::new(r"\\?\UNC\server\share\amonhen.exe")),
            r"\\server\share\amonhen.exe"
        );
        assert_eq!(
            scp_local_path(std::path::Path::new("/opt/amonhen")),
            "/opt/amonhen"
        );
        assert_eq!(scp_program("ssh"), "scp");
        let dir = std::env::temp_dir().join(format!("amonhen-scp-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let ssh = dir.join("ssh").display().to_string();
        assert_eq!(scp_program(&ssh), "scp");
        std::fs::write(dir.join("scp"), b"").unwrap();
        assert_eq!(scp_program(&ssh), dir.join("scp").display().to_string());
        std::fs::remove_dir_all(dir).unwrap();
    }

    #[test]
    fn picks_the_daemon_for_the_host() {
        let dir = std::env::temp_dir().join(format!("amonhen-daemons-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let mut daemons = Daemons {
            dir: dir.clone(),
            local: Some(("darwin-aarch64".into(), PathBuf::from("/local"))),
            remote_engine: None,
            push: None,
        };
        let this = crate::BUILD_MARK.as_bytes();
        std::fs::write(dir.join("amonhen-linux-x86_64"), this).unwrap();
        // 置き場所の macOS 向けは別のビルドで、手元のエンジンがこのビルド。
        std::fs::write(dir.join("amonhen-darwin-aarch64"), b"amonhen-build=0;").unwrap();
        let local = dir.join("local");
        std::fs::write(&local, this).unwrap();
        daemons.local = Some(("darwin-aarch64".into(), local.clone()));
        assert_eq!(
            daemons.for_platform("Linux x86_64\n").unwrap().0,
            dir.join("amonhen-linux-x86_64")
        );
        assert_eq!(daemons.for_platform("Darwin arm64").unwrap().0, local);
        assert!(daemons.for_platform("Linux riscv64").is_err());
        // Windows の SSH 先（PowerShell の調べは `windows AMD64` を返す）には `.exe`。
        std::fs::write(dir.join("amonhen-windows-x86_64.exe"), this).unwrap();
        assert_eq!(
            daemons.for_platform("windows AMD64").unwrap().0,
            dir.join("amonhen-windows-x86_64.exe")
        );
        // 圧縮して置いたもの（`.app` の Resources/engines）は、展開した中身を送る。
        let mut engine = b"\x7fELF".to_vec();
        engine.extend_from_slice(this);
        std::fs::write(
            dir.join("amonhen-linux-aarch64.gz"),
            crate::engines::tests::gzip(&engine),
        )
        .unwrap();
        let (path, data) = daemons.for_platform("Linux aarch64").unwrap();
        assert_eq!(path, dir.join("amonhen-linux-aarch64.gz"));
        assert_eq!(data, engine);
        // Windows の SSH 先へは scp で送るので、圧縮したものは展開して一時的なファイルに書き、済んだら消す。
        let packed = dir.join("amonhen-windows-aarch64.exe.gz");
        let file = UploadFile::new(&packed, &engine, "0123456789abcdef").unwrap();
        assert_ne!(file.path, packed);
        assert_eq!(std::fs::read(&file.path).unwrap(), engine);
        let written = file.path.clone();
        drop(file);
        assert!(!written.exists());
        let plain = dir.join("amonhen-windows-x86_64.exe");
        let file = UploadFile::new(&plain, &engine, "0123456789abcdef").unwrap();
        assert_eq!(file.path, plain);
        drop(file);
        assert!(plain.exists(), "the bundled engine itself is kept");
        std::fs::write(dir.join("amonhen-linux-x86_64"), b"amonhen-build=0;").unwrap();
        let err = daemons
            .for_platform("Linux x86_64")
            .unwrap_err()
            .to_string();
        assert!(err.contains("different build"), "{err}");
        std::fs::remove_dir_all(dir).unwrap();
    }
}
