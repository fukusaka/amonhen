//! リポジトリ自身の設定（`.git/config` と、そこから読み込むファイル）とフックが動かすプログラムを見つけ、利用者が
//! 許可するまで止めて git を動かす（`amonhen_model::repo_programs`）。
//!
//! 止めている間は、見るだけの git に、それらを打ち消す設定を渡す。書き込みとネットワークの操作は断る（打ち消したまま
//! 進めると、フックの検査やファイルの変換が抜けた結果が残る）。
//!
//! 利用者全体（global・system）の設定のものは、利用者自身が選んだものなので数えない。

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::{Arc, Mutex};
use std::time::SystemTime;

use amonhen_model::repo_programs::{allowed, asks, set_allowed};
use amonhen_model::{ProgramsHeld, RepositoryProgram, RepositoryPrograms, Result};

use crate::Git;

/// 止めて動かす git に付ける印（`refuse` が見る）。
const HELD: &str = "AMONHEN_PROGRAMS_HELD";

/// フック（ファイルの名前）と、いつ動くか。
const HOOKS: &[(&str, &str)] = &[
    ("applypatch-msg", "commit"),
    ("pre-applypatch", "commit"),
    ("post-applypatch", "commit"),
    ("pre-commit", "commit"),
    ("pre-merge-commit", "merge"),
    ("prepare-commit-msg", "commit"),
    ("commit-msg", "commit"),
    ("post-commit", "commit"),
    ("pre-rebase", "merge"),
    ("post-checkout", "checkout"),
    ("post-merge", "merge"),
    ("post-rewrite", "commit"),
    ("pre-push", "network"),
    ("reference-transaction", "commit"),
    ("pre-auto-gc", "other"),
    ("post-index-change", "view"),
];

/// 設定 1 つの読み取り（キー、値、書いてあるファイル）。
struct Setting {
    key: String,
    value: String,
    file: PathBuf,
}

type Stamp = Option<(SystemTime, u64, u64)>;

/// ファイルが変わったかを見る印。
fn stamp(path: &Path) -> Stamp {
    let meta = std::fs::metadata(path).ok()?;
    #[cfg(unix)]
    let more = {
        use std::os::unix::fs::MetadataExt;
        // 更新時刻を戻した書き換えも、ctime と inode で分かる。
        meta.ino() ^ (meta.ctime() as u64).rotate_left(32) ^ (meta.ctime_nsec() as u64)
    };
    #[cfg(not(unix))]
    let more = 0;
    Some((meta.modified().ok()?, meta.len(), more))
}

/// 読んだものと、読み直すかを決めるファイルの印。
struct Kept<T> {
    stamps: Vec<(PathBuf, Stamp)>,
    value: Arc<T>,
}

impl<T> Kept<T> {
    fn fresh(&self) -> bool {
        self.stamps.iter().all(|(p, s)| stamp(p) == *s)
    }
}

static SETTINGS: Mutex<Option<HashMap<PathBuf, Kept<Vec<Setting>>>>> = Mutex::new(None);
static LINKS: Mutex<Option<HashMap<PathBuf, Kept<Vec<String>>>>> = Mutex::new(None);

/// `path` の覚えがまだ新しければそれを、なければ `read`（値と、見張るファイル）で読んで覚える。
fn kept<T>(
    store: &Mutex<Option<HashMap<PathBuf, Kept<T>>>>,
    path: &Path,
    read: impl FnOnce() -> (T, Vec<(PathBuf, Stamp)>),
) -> Arc<T> {
    if let Some(k) = store
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .get_or_insert_default()
        .get(path)
        && k.fresh()
    {
        return k.value.clone();
    }
    let (value, stamps) = read();
    let value = Arc::new(value);
    store
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .get_or_insert_default()
        .insert(
            path.to_path_buf(),
            Kept {
                stamps,
                value: value.clone(),
            },
        );
    value
}

/// 作業ツリー（かその中のフォルダ）の、git のフォルダと、worktree で共通の git のフォルダ。
fn git_dirs(workdir: &Path) -> Option<(PathBuf, PathBuf)> {
    let git_dir = workdir.ancestors().find_map(|dir| {
        let dot = dir.join(".git");
        if dot.is_dir() {
            return Some(dot);
        }
        let text = std::fs::read_to_string(&dot).ok()?;
        Some(dir.join(text.strip_prefix("gitdir:")?.trim()))
    })?;
    let common = match std::fs::read_to_string(git_dir.join("commondir")) {
        Ok(text) => git_dir.join(text.trim()),
        Err(_) => git_dir.clone(),
    };
    Some((git_dir, common))
}

/// リポジトリの中のことを読むだけの git。設定にあるものは何も動かさない。
fn quiet_git(workdir: &Path, args: &[&str]) -> Option<Vec<u8>> {
    let out = amonhen_model::process::command("git")
        .current_dir(workdir)
        .env("LC_ALL", "C")
        .env("GIT_OPTIONAL_LOCKS", "0")
        .args([
            "-c",
            "core.fsmonitor=false",
            "-c",
            "core.hooksPath=/dev/null",
        ])
        .args(args)
        .output()
        .ok()?;
    out.status.success().then_some(out.stdout)
}

/// リポジトリ自身の設定（local と worktree。`include` で読み込むものも）。
fn settings(workdir: &Path, git_dir: &Path, common: &Path) -> Arc<Vec<Setting>> {
    kept(&SETTINGS, workdir, || {
        let config = common.join("config");
        // `includeIf "onbranch:…"` は HEAD で変わる。
        let mut watched = vec![
            config.clone(),
            git_dir.join("config.worktree"),
            git_dir.join("HEAD"),
        ];
        // 読む前の印を覚える（読んでいる間に変わったら、次に読み直す）。
        let mut stamps: Vec<_> = watched.iter().map(|p| (p.clone(), stamp(p))).collect();
        let mut all: Vec<Setting> = Vec::new();
        for scope in ["--local", "--worktree"] {
            // 作業ツリーごとの設定を使わなければ、`--worktree` は `--local` と同じものを答える。
            if scope == "--worktree" && !git_dir.join("config.worktree").exists() {
                continue;
            }
            let args = [
                "config",
                scope,
                "--includes",
                "--list",
                "--show-origin",
                "-z",
            ];
            let Some(out) = quiet_git(workdir, &args) else {
                continue;
            };
            let text = |b: &[u8]| String::from_utf8_lossy(b).into_owned();
            let fields: Vec<&[u8]> = out.split(|&b| b == 0).collect();
            for [origin, item] in fields.as_chunks::<2>().0 {
                let (key, value) = match item.iter().position(|&b| b == b'\n') {
                    Some(i) => (text(&item[..i]), text(&item[i + 1..])),
                    None => (text(item), String::new()),
                };
                let origin = text(origin);
                let file = workdir.join(origin.strip_prefix("file:").unwrap_or(&origin));
                let lower = key.to_ascii_lowercase();
                if lower == "include.path"
                    || lower.starts_with("includeif.") && lower.ends_with(".path")
                {
                    let target = crate::expand_home(&value);
                    watched.push(file.parent().unwrap_or(workdir).join(target));
                }
                watched.push(file.clone());
                all.push(Setting { key, value, file });
            }
        }
        for path in watched {
            if !stamps.iter().any(|(p, _)| *p == path) {
                let s = stamp(&path);
                stamps.push((path, s));
            }
        }
        (all, stamps)
    })
}

/// index に submodule がありうるか。`ls-files` は 9 万ファイルで 40 ms ほどかかり、index は操作のたびに変わるので、
/// submodule のないふつうのリポジトリでは起動しない。どの版の index も、項目の mode を 4 バイトでそのまま持つ（submodule
/// は 0160000）。ほかのファイルに分けた index（`sharedindex.…`）と、フォルダをまとめた index（拡張 `sdir`）は、中身を git に
/// 尋ねる。
fn may_have_submodules(index: &Path) -> bool {
    use std::io::Read;
    const MARKS: [&[u8]; 2] = [b"\0\0\xe0\0", b"sdir\0\0\0\0"];
    const LONGEST: usize = 8;
    let Ok(mut file) = std::fs::File::open(index) else {
        return index.exists();
    };
    let split = index.parent().and_then(|dir| std::fs::read_dir(dir).ok());
    if split.is_some_and(|dir| {
        dir.flatten()
            .any(|e| e.file_name().to_string_lossy().starts_with("sharedindex."))
    }) {
        return true;
    }
    let mut buffer = vec![0; 1 << 20];
    let mut kept = 0;
    loop {
        let read = match file.read(&mut buffer[kept..]) {
            Ok(0) => return false,
            Ok(n) => n,
            Err(_) => return true,
        };
        let seen = &buffer[..kept + read];
        if MARKS
            .iter()
            .any(|mark| memchr::memmem::find(seen, mark).is_some())
        {
            return true;
        }
        // 読んだ区切りにまたがるものを見落とさない。
        let end = seen.len();
        kept = end.min(LONGEST - 1);
        buffer.copy_within(end - kept..end, 0);
    }
}

/// index にある submodule の場所。`.gitmodules` にないものも、git は中に入って様子を見る。
fn submodules(workdir: &Path, git_dir: &Path) -> Arc<Vec<String>> {
    kept(&LINKS, workdir, || {
        let index = git_dir.join("index");
        let stamps = vec![(index.clone(), stamp(&index))];
        if !may_have_submodules(&index) {
            return (Vec::new(), stamps);
        }
        let out = quiet_git(workdir, &["ls-files", "--stage", "-z", ":/"]).unwrap_or_default();
        let links = out
            .split(|&b| b == 0)
            .filter(|line| line.starts_with(b"160000 "))
            .filter_map(|line| line.splitn(2, |&b| b == b'\t').nth(1))
            .map(|path| String::from_utf8_lossy(path).into_owned())
            .collect();
        (links, stamps)
    })
}

/// 設定 `key` がプログラムを動かすなら、いつ動くか。
pub fn runs_a_program(key: &str, value: &str) -> Option<&'static str> {
    let key = key.to_ascii_lowercase();
    let last = key.rsplit('.').next().unwrap_or_default();
    let section = key.split('.').next().unwrap_or_default();
    if value.trim().is_empty() {
        return None;
    }
    Some(match (section, last) {
        ("filter", "clean" | "process") => "view",
        ("filter", "smudge") => "checkout",
        ("diff", "command" | "textconv" | "external") => "view",
        ("gpg", "program") => "view",
        ("gpg", "defaultkeycommand") => "commit",
        ("merge", "driver") => "merge",
        ("core", "fsmonitor") => match value.to_ascii_lowercase().as_str() {
            "true" | "false" | "yes" | "no" | "on" | "off" | "0" | "1" => return None,
            _ => "view",
        },
        ("core" | "sequence", "editor") => "commit",
        ("core", "sshcommand" | "gitproxy" | "askpass" | "alternaterefscommand") => "network",
        ("credential", "helper") => match value.trim() {
            // git に付いてくるもの（名前だけで、ほかのプログラムを指していない）。
            "store" | "cache" | "osxkeychain" | "wincred" | "manager" | "manager-core"
            | "libsecret" => return None,
            _ => "network",
        },
        ("remote", "uploadpack" | "receivepack" | "vcs") => "network",
        // `ext::` の URL は、書かれたコマンドを動かす（git は既定で断る）。
        ("protocol", "allow") if key == "protocol.ext.allow" && value != "never" => "network",
        ("lfs", "path" | "args") if key.starts_with("lfs.customtransfer.") => "network",
        ("lfs", "clean" | "smudge") if key.starts_with("lfs.extension.") => "view",
        ("trailer", "command" | "cmd") => "commit",
        ("tar", "command") | ("uploadpack", "packobjectshook") => "other",
        ("submodule", "update") if value.trim_start().starts_with('!') => "checkout",
        _ => return None,
    })
}

/// `git lfs install --local` が書くとおりの設定か（git-lfs は利用者が入れたもの）。
fn is_lfs_setting(key: &str, value: &str) -> bool {
    let words: Vec<&str> = value
        .split_whitespace()
        .filter(|w| *w != "--skip")
        .collect();
    matches!(
        (key.to_ascii_lowercase().as_str(), &words[..]),
        ("filter.lfs.clean", ["git-lfs", "clean", "--", "%f"])
            | ("filter.lfs.smudge", ["git-lfs", "smudge", "--", "%f"])
            | ("filter.lfs.process", ["git-lfs", "filter-process"])
    )
}

/// `git lfs install` が置くとおりのフックか: git-lfs があるかを確かめる 1 行と、`git lfs <name> "$@"` だけ。
fn is_lfs_hook(name: &str, text: &str) -> bool {
    let run = format!("git lfs {name} \"$@\"");
    let mut ran = false;
    text.lines()
        .map(str::trim)
        .filter(|l| !l.is_empty() && !l.starts_with('#'))
        .all(|line| {
            ran |= line == run;
            line == run || is_lfs_check(line)
        })
        && ran
}

/// `command -v git-lfs >/dev/null 2>&1 || { echo >&2 "…"; exit 2; }`。文の中で別のものを動かしていないかも見る。
fn is_lfs_check(line: &str) -> bool {
    let rest = line.strip_prefix("command -v git-lfs >/dev/null 2>&1 || { ");
    let ended = |r| str::strip_suffix(r, "; exit 2; }").or_else(|| r.strip_suffix("; exit 0; }"));
    let Some(rest) = rest.and_then(ended) else {
        return false;
    };
    let text = rest
        .strip_prefix("printf >&2 \"")
        .or_else(|| rest.strip_prefix("echo >&2 \""));
    // git-lfs の文は `\"` と `'` を含む。`$(…)` や `` ` ``、引用の外に出るものは認めない。
    text.and_then(|t| t.strip_suffix('"')).is_some_and(|t| {
        !t.contains(['$', '`']) && !t.replace("\\\\", "").replace("\\\"", "").contains('"')
    })
}

fn is_runnable(path: &Path) -> bool {
    let Ok(meta) = std::fs::metadata(path) else {
        return false;
    };
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        meta.is_file() && meta.permissions().mode() & 0o111 != 0
    }
    #[cfg(not(unix))]
    meta.is_file()
}

/// 作業ツリーのリポジトリで動きうるもの。submodule の中も見る（git が status・diff で中に入る）。
fn find(workdir: &Path) -> Vec<RepositoryProgram> {
    let mut found = Vec::new();
    collect(workdir, None, 0, &mut found);
    found
}

fn collect(
    workdir: &Path,
    inside: Option<&str>,
    depth: usize,
    found: &mut Vec<RepositoryProgram>,
) -> Option<()> {
    let (git_dir, common) = git_dirs(workdir)?;
    let settings = settings(workdir, &git_dir, &common);
    for s in settings.iter() {
        if let Some(when) = runs_a_program(&s.key, &s.value)
            && !is_lfs_setting(&s.key, &s.value)
        {
            found.push(RepositoryProgram {
                name: s.key.clone(),
                hook: false,
                command: s.value.clone(),
                file: tidy(&s.file),
                submodule: inside.map(str::to_owned),
                when: when.to_owned(),
            });
        }
    }
    let hooks = settings
        .iter()
        .rev()
        .find(|s| s.key.eq_ignore_ascii_case("core.hooksPath"))
        .filter(|s| !s.value.is_empty())
        .map(|s| top(workdir).join(crate::expand_home(&s.value)))
        .unwrap_or_else(|| common.join("hooks"));
    for (name, when) in HOOKS {
        let path = hooks.join(name);
        if is_runnable(&path)
            && !std::fs::read_to_string(&path).is_ok_and(|text| is_lfs_hook(name, &text))
        {
            found.push(RepositoryProgram {
                name: (*name).to_owned(),
                hook: true,
                command: tidy(&path),
                file: tidy(&path),
                submodule: inside.map(str::to_owned),
                when: (*when).to_owned(),
            });
        }
    }
    // submodule が輪になることはないが、作り込まれたものでも止まるようにしておく。
    if depth < 8 {
        let top = top(workdir);
        for path in submodules(workdir, &git_dir).iter() {
            let dir = top.join(path);
            if dir.join(".git").exists() {
                let name = match inside {
                    Some(parent) => format!("{parent}/{path}"),
                    None => path.clone(),
                };
                collect(&dir, Some(&name), depth + 1, found);
            }
        }
    }
    Some(())
}

/// 作業ツリーの根。
fn top(workdir: &Path) -> &Path {
    workdir
        .ancestors()
        .find(|d| d.join(".git").exists())
        .unwrap_or(workdir)
}

fn tidy(path: &Path) -> String {
    path.canonicalize()
        .unwrap_or_else(|_| path.to_path_buf())
        .display()
        .to_string()
}

/// 見つけた設定を打ち消す設定。`gpg.*` は、利用者全体の設定（なければ git の既定）に戻す。
fn neutral(workdir: &Path, found: &[RepositoryProgram]) -> Vec<(String, String)> {
    let mut out: Vec<(String, String)> = [
        ("core.hooksPath", "/dev/null"),
        ("core.fsmonitor", "false"),
        ("protocol.ext.allow", "never"),
        // 差分のプログラムは `--no-ext-diff` などでも止める（`arguments`）。
    ]
    .map(|(k, v)| (k.to_owned(), v.to_owned()))
    .to_vec();
    for p in found.iter().filter(|p| !p.hook) {
        let lower = p.name.to_ascii_lowercase();
        let (section, last) = (
            lower.split('.').next().unwrap_or_default(),
            lower.rsplit('.').next().unwrap_or_default(),
        );
        let value = match (section, last) {
            ("core", "fsmonitor") | ("protocol", _) => continue,
            ("gpg", "program") => {
                let own = |scope: &str| {
                    let out =
                        quiet_git(workdir, &["config", scope, "--includes", "--get", &p.name])?;
                    let text = String::from_utf8_lossy(&out).trim().to_owned();
                    (!text.is_empty()).then_some(text)
                };
                own("--global")
                    .or_else(|| own("--system"))
                    .unwrap_or_else(|| {
                        match lower.as_str() {
                            "gpg.ssh.program" => "ssh-keygen",
                            "gpg.x509.program" => "gpgsm",
                            _ => "gpg",
                        }
                        .to_owned()
                    })
            }
            // git 自身のふつうの merge と同じ結果にする。
            ("merge", "driver") => "git merge-file --marker-size=%L %A %O %B".to_owned(),
            ("core", "sshcommand") => "ssh".to_owned(),
            ("core", "gitproxy") => "none".to_owned(),
            ("remote", "uploadpack") => "git-upload-pack".to_owned(),
            ("remote", "receivepack") => "git-receive-pack".to_owned(),
            ("submodule", "update") => "checkout".to_owned(),
            _ => String::new(),
        };
        if section == "filter" {
            // 変換できなくても止めずに、そのままの中身で比べる。
            let driver = &p.name[..p.name.len() - last.len()];
            out.push((format!("{driver}required"), "false".to_owned()));
        }
        out.push((p.name.clone(), value));
    }
    out
}

/// 差分を出す命令か（`--no-ext-diff`・`--no-textconv` を受け取る）。
fn shows_a_diff(subcommand: &str) -> bool {
    matches!(
        subcommand,
        "diff" | "show" | "log" | "diff-tree" | "diff-index" | "diff-files" | "blame"
    )
}

/// 引数の中の git の命令の位置（前置きの `-c key=value` を飛ばす）。
fn subcommand_at(args: &[&str]) -> Option<usize> {
    let mut i = 0;
    while let Some(arg) = args.get(i) {
        match *arg {
            "-c" | "-C" => i += 2,
            a if a.starts_with('-') => i += 1,
            _ => return Some(i),
        }
    }
    None
}

/// 止めて動かす git の、打ち消す設定。
pub(crate) struct Hold {
    settings: Vec<(String, String)>,
}

impl Hold {
    /// `args` を `workdir` で動かすとき、プログラムを止めるなら、その打ち消し方。
    pub(crate) fn needed(workdir: &Path, args: &[&str]) -> Option<Self> {
        if !asks() {
            return None;
        }
        match args[subcommand_at(args)?..] {
            // 今のリポジトリを使わない。
            ["clone" | "init" | "version" | "help", ..] => return None,
            // 設定の読み書きは何も動かさない。打ち消した値は、gpg の場所を尋ねるときにだけ見せる。
            ["config", ..] if !args.iter().any(|a| a.starts_with("gpg.")) => return None,
            ["config", ..] if !args.contains(&"--get") => return None,
            _ => {}
        }
        let (_, common) = git_dirs(workdir)?;
        if allowed(&common) {
            return None;
        }
        let found = find(workdir);
        (!found.is_empty()).then(|| Self {
            settings: neutral(workdir, &found),
        })
    }

    /// `args` に足りないもの（差分のプログラムを使わない）を足した引数。
    pub(crate) fn arguments<'a>(&self, args: &[&'a str]) -> Vec<&'a str> {
        let mut out = args.to_vec();
        if let Some(i) = subcommand_at(args)
            && shows_a_diff(args[i])
        {
            let more: &[&str] = if args[i] == "blame" {
                &["--no-textconv"]
            } else {
                &["--no-ext-diff", "--no-textconv"]
            };
            out.splice(i + 1..i + 1, more.iter().copied());
        }
        out
    }

    /// `workdir` で動かす、中で git を使うプログラム（gh・AI の CLI）にも、同じ打ち消す設定を渡す。打ち消せない古い
    /// git なら断る。
    pub(crate) fn child(workdir: &Path, cmd: &mut Command) -> Result<()> {
        let Some(hold) = Self::needed(workdir, &["status"]) else {
            return Ok(());
        };
        if !crate::git_at_least(2, 31) {
            return Err(ProgramsHeld::error());
        }
        hold.apply(cmd);
        Ok(())
    }

    /// 打ち消す設定を `cmd` に渡す（引数を足す前に呼ぶ）。
    pub(crate) fn apply(&self, cmd: &mut Command) {
        // partial clone の足りない中身を、見るだけの操作で取りに行かせない（git 2.44 から）。
        cmd.env(HELD, "1").env("GIT_NO_LAZY_FETCH", "1");
        if crate::git_at_least(2, 31) {
            // 名前に `=` を含む設定は `-c` で渡せない（最初の `=` で切られ、打ち消せない）ので、環境変数で渡す。
            let before = amonhen_model::process::var_os("GIT_CONFIG_COUNT")
                .and_then(|n| n.to_str()?.parse::<usize>().ok())
                .unwrap_or(0);
            for (i, (key, value)) in self.settings.iter().enumerate() {
                let i = before + i;
                cmd.env(format!("GIT_CONFIG_KEY_{i}"), key)
                    .env(format!("GIT_CONFIG_VALUE_{i}"), value);
            }
            cmd.env(
                "GIT_CONFIG_COUNT",
                (before + self.settings.len()).to_string(),
            );
            return;
        }
        for (key, value) in &self.settings {
            if key.contains('=') {
                // 打ち消せないので、何も動かさない（`refuse`）。
                cmd.env(HELD, "all");
            }
            cmd.arg("-c").arg(format!("{key}={value}"));
        }
    }
}

/// FE が自分で起動する、中で git を使うプログラム（gh・AI の CLI）に足す環境変数。`workdir` のプログラムを止めて
/// いなければ空。打ち消せない古い git なら `ProgramsHeld`。
pub fn held_environment(workdir: &Path) -> Result<Vec<(String, String)>> {
    let mut cmd = amonhen_model::process::command("git");
    let before: Vec<_> = cmd.get_envs().map(|(k, _)| k.to_os_string()).collect();
    Hold::child(workdir, &mut cmd)?;
    Ok(cmd
        .get_envs()
        .filter(|(k, _)| !before.iter().any(|b| b == k))
        .filter_map(|(k, v)| Some((k.to_str()?.to_owned(), v?.to_str()?.to_owned())))
        .collect())
}

/// 止めている間は断る操作なら、そのエラー。見るだけの git は通す。
pub(crate) fn refuse(cmd: &Command) -> Result<()> {
    let env = |name: &str| {
        cmd.get_envs()
            .find(|(k, _)| *k == name)
            .and_then(|(_, v)| v.map(|v| v.to_os_string()))
    };
    let Some(held) = env(HELD) else { return Ok(()) };
    let subcommand = crate::git_subcommand(cmd).unwrap_or_default();
    let writes = env("GIT_OPTIONAL_LOCKS").is_none()
        && !matches!(
            subcommand.as_str(),
            // 作業ツリーにも ref にも触れず、何も動かさない。
            "config" | "commit-graph" | "hash-object"
        );
    let network = matches!(
        subcommand.as_str(),
        "fetch" | "pull" | "push" | "ls-remote" | "archive"
    );
    if held == "all" || writes || network {
        return Err(ProgramsHeld::error());
    }
    Ok(())
}

impl Git {
    pub(crate) fn find_repository_programs(&self) -> Result<RepositoryPrograms> {
        let allowed = git_dirs(self.workdir()).is_some_and(|(_, common)| allowed(&common));
        let programs = find(self.workdir());
        Ok(RepositoryPrograms {
            held: asks() && !allowed && !programs.is_empty(),
            allowed,
            programs,
        })
    }

    pub(crate) fn set_programs_allowed(&self, allow: bool) -> Result<()> {
        let (_, common) = git_dirs(self.workdir())
            .ok_or_else(|| amonhen_model::tr!("The repository has no working tree"))?;
        set_allowed(&common, allow)
    }
}

#[cfg(all(test, unix))]
#[allow(clippy::disallowed_methods)] // テストの git などはそのまま起動する
mod tests {
    use super::*;

    #[test]
    fn finds_the_mark_of_a_submodule_across_reads() {
        let tmp = tempfile::tempdir().unwrap();
        let index = tmp.path().join("index");
        for at in [0, (1 << 20) - 2, (1 << 20) + 5, (2 << 20) - 3] {
            let mut bytes = vec![b'x'; 3 << 20];
            std::fs::write(&index, &bytes).unwrap();
            assert!(!may_have_submodules(&index));
            bytes[at..at + 4].copy_from_slice(b"\0\0\xe0\0");
            std::fs::write(&index, &bytes).unwrap();
            assert!(may_have_submodules(&index), "{at}");
        }
        assert!(!may_have_submodules(&tmp.path().join("none")));
    }

    use amonhen_model::process::{ClientEnv, with_client_env};
    use amonhen_model::repo_programs::with_asks;
    use std::os::unix::fs::PermissionsExt;

    /// 動いたら `ran` に自分の名前を書くプログラムを仕込めるリポジトリ。
    struct Sandbox {
        dir: tempfile::TempDir,
    }

    impl Sandbox {
        fn new() -> Self {
            amonhen_model::testing::isolate_from_user_settings();
            let dir = tempfile::tempdir().unwrap();
            let program = dir.path().join("program");
            std::fs::write(
                &program,
                format!(
                    "#!/bin/sh\necho \"$1\" >> '{}'\ncase $1 in clean) cat;; textconv) cat \"$2\";; esac\n",
                    dir.path().join("ran").display()
                ),
            )
            .unwrap();
            std::fs::set_permissions(&program, std::fs::Permissions::from_mode(0o755)).unwrap();
            let sandbox = Self { dir };
            sandbox.init("repo");
            sandbox
        }

        fn init(&self, name: &str) {
            let repo = self.dir.path().join(name);
            std::fs::create_dir_all(&repo).unwrap();
            // `init -b` は git 2.28 から。
            self.git(name, &["init", "-q"]);
            self.git(name, &["symbolic-ref", "HEAD", "refs/heads/main"]);
            for (k, v) in [
                ("user.name", "a"),
                ("user.email", "a@example.com"),
                ("commit.gpgsign", "false"),
            ] {
                self.git(name, &["config", k, v]);
            }
            std::fs::write(repo.join("f.txt"), "one\n").unwrap();
            self.git(name, &["add", "-A"]);
            self.git(name, &["commit", "-qm", "one"]);
        }

        fn git(&self, name: &str, args: &[&str]) {
            let out = Command::new("git")
                .args(["-c", "core.hooksPath=/dev/null"])
                .args(args)
                .current_dir(self.dir.path().join(name))
                .output()
                .unwrap();
            assert!(out.status.success(), "{args:?}: {out:?}");
        }

        fn repo(&self) -> PathBuf {
            self.dir.path().join("repo")
        }

        fn program(&self, name: &str) -> String {
            format!("{} {name}", self.dir.path().join("program").display())
        }

        fn config(&self, key: &str, name: &str) {
            self.git("repo", &["config", key, &self.program(name)]);
        }

        fn hook(&self, name: &str) {
            let path = self.repo().join(".git/hooks").join(name);
            std::fs::create_dir_all(path.parent().unwrap()).unwrap();
            std::fs::write(&path, format!("#!/bin/sh\n{}\n", self.program(name))).unwrap();
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
        }

        /// これまでに動いたもの（読んだら消す）。
        fn ran(&self) -> Vec<String> {
            let path = self.dir.path().join("ran");
            let text = std::fs::read_to_string(&path).unwrap_or_default();
            let _ = std::fs::remove_file(&path);
            text.lines().map(str::to_owned).collect()
        }

        /// 許可の記録を手元のフォルダに分け、確かめる FE（`asks`）として動かす。
        fn run<R>(&self, asks: bool, f: impl FnOnce(&Git) -> R) -> R {
            let mut vars = amonhen_model::settings::config_vars(self.dir.path().to_str().unwrap());
            vars.extend(std::env::vars().filter(|(k, _)| k == "PATH" || k.starts_with("GIT_")));
            let env = ClientEnv::from_vars(vars);
            with_client_env(&env, || with_asks(asks, || f(&Git::new(self.repo()))))
        }
    }

    fn is_held<T: std::fmt::Debug>(result: Result<T>) -> bool {
        ProgramsHeld::is(&result.unwrap_err().to_string())
    }

    /// 見るだけの操作（status・差分・コミット・予測・blame・署名）。
    fn look(git: &Git) {
        // 大きさは同じにして、中身を比べさせる（違えば、フィルターを動かさずに変更と決まる）。
        std::fs::write(git.workdir().join("f.txt"), "other\n").unwrap();
        git.status().unwrap();
        git.read(&["diff"]).unwrap();
        git.read(&["log", "-p", "--all"]).unwrap();
        git.read(&["show", "--format=%G?", "HEAD"]).unwrap();
        git.read(&["blame", "f.txt"]).unwrap();
        if crate::git_at_least(2, 38) {
            // 終了コードは、コンフリクトすれば 1。
            let _ = git.read(&["merge-tree", "--write-tree", "main", "other"]);
        }
    }

    fn everything(s: &Sandbox) {
        s.git("repo", &["switch", "-qc", "other"]);
        std::fs::write(s.repo().join("f.txt"), "two\n").unwrap();
        s.git("repo", &["commit", "-qam", "two"]);
        s.git("repo", &["switch", "-q", "main"]);
        std::fs::write(s.repo().join("f.txt"), "three\n").unwrap();
        s.git("repo", &["commit", "-qam", "three"]);
        // 属性の名前に `=` は書けるので、設定の名前にもあってよい（`-c` では打ち消せないので、git 2.31 から）。
        let filter = if crate::git_at_least(2, 31) {
            "a=b"
        } else {
            "a"
        };
        std::fs::write(
            s.repo().join(".git/info/attributes"),
            format!("*.txt filter={filter} diff=x merge=x\n"),
        )
        .unwrap();
        let clean = format!("filter.{filter}.clean");
        for (key, name) in [
            (clean.as_str(), "clean"),
            ("diff.x.textconv", "textconv"),
            ("diff.x.command", "command"),
            ("diff.external", "external"),
            ("merge.x.driver", "driver"),
            ("core.fsmonitor", "fsmonitor"),
            ("gpg.program", "gpg"),
        ] {
            s.config(key, name);
        }
        s.git(
            "repo",
            &["config", &format!("filter.{filter}.required"), "true"],
        );
        s.hook("post-index-change");
        s.hook("pre-commit");
    }

    #[test]
    fn looking_runs_nothing_until_allowed() {
        let s = Sandbox::new();
        everything(&s);
        s.ran();
        // 確かめない FE では、これまでどおり動く（仕込んだものが本当に動くことの確かめでもある）。
        s.run(false, |git| {
            std::fs::write(git.workdir().join("f.txt"), "other\n").unwrap();
            git.status().unwrap();
        });
        let ran = s.ran();
        assert!(ran.contains(&"clean".to_owned()), "{ran:?}");
        assert!(ran.contains(&"fsmonitor".to_owned()), "{ran:?}");
        assert!(ran.contains(&"post-index-change".to_owned()), "{ran:?}");

        s.run(true, |git| {
            let state = git.find_repository_programs().unwrap();
            assert!(state.held && !state.allowed);
            assert_eq!(state.programs.len(), 9, "{state:#?}");
            look(git);
            assert_eq!(s.ran(), Vec::<String>::new());
            assert_eq!(git.status().unwrap().entries.len(), 1);

            git.set_programs_allowed(true).unwrap();
            assert!(!git.find_repository_programs().unwrap().held);
            git.status().unwrap();
            assert!(s.ran().contains(&"fsmonitor".to_owned()));
            git.set_programs_allowed(false).unwrap();
            look(git);
            assert_eq!(s.ran(), Vec::<String>::new());
        });
    }

    #[test]
    fn writing_waits_until_allowed() {
        let s = Sandbox::new();
        s.hook("pre-commit");
        s.run(true, |git| {
            std::fs::write(git.workdir().join("f.txt"), "two\n").unwrap();
            assert!(is_held(git.stage(&["f.txt"])));
            assert!(is_held(git.commit("two", false)));
            assert!(is_held(git.write(&["fetch", "origin"])));
            assert!(is_held(git.read(&["ls-remote", "."])));
            // 設定は変えられる（問題の設定を消して済ませることもできる）。
            git.write(&["config", "user.name", "b"]).unwrap();
            assert_eq!(s.ran(), Vec::<String>::new());
            git.set_programs_allowed(true).unwrap();
            git.stage(&["f.txt"]).unwrap();
            git.commit("two", false).unwrap();
            assert_eq!(s.ran(), ["pre-commit"]);
        });
    }

    #[test]
    fn a_plain_repository_is_not_held() {
        let s = Sandbox::new();
        s.run(true, |git| {
            assert_eq!(
                git.find_repository_programs().unwrap(),
                RepositoryPrograms::default()
            );
            std::fs::write(git.workdir().join("f.txt"), "two\n").unwrap();
            git.stage(&["f.txt"]).unwrap();
            git.commit("two", false).unwrap();
        });
    }

    #[test]
    fn notices_what_is_added_later() {
        let s = Sandbox::new();
        let extra = s.repo().join("extra.cfg");
        s.git("repo", &["config", "include.path", "../extra.cfg"]);
        s.run(true, |git| {
            let held = || git.find_repository_programs().unwrap().held;
            assert!(!held());
            // まだなかった、読み込む先のファイル。
            std::fs::write(
                &extra,
                format!("[core]\n\tfsmonitor = {}\n", s.program("x")),
            )
            .unwrap();
            assert!(held());
            std::fs::remove_file(&extra).unwrap();
            assert!(!held());
            s.hook("commit-msg");
            assert!(held());
        });
    }

    /// git は status で submodule の中に入り、そこの設定のものを動かす。`.gitmodules` になくても入る。
    #[test]
    fn looks_inside_submodules() {
        let s = Sandbox::new();
        s.init("repo/inner");
        s.git("repo", &["add", "inner"]);
        s.git("repo", &["commit", "-qm", "inner"]);
        let program = s.program("inner");
        s.git("repo/inner", &["config", "core.fsmonitor", &program]);
        s.ran();
        s.run(false, |git| git.status().map(drop).unwrap());
        assert!(s.ran().contains(&"inner".to_owned()));
        s.run(true, |git| {
            let state = git.find_repository_programs().unwrap();
            assert_eq!(state.programs[0].submodule.as_deref(), Some("inner"));
            assert!(state.held);
            git.status().unwrap();
            assert_eq!(s.ran(), Vec::<String>::new());
        });
    }

    #[test]
    fn worktrees_share_the_answer() {
        let s = Sandbox::new();
        s.hook("pre-commit");
        s.git(
            "repo",
            &["worktree", "add", "-q", "../linked", "-b", "linked"],
        );
        s.run(true, |git| {
            let linked = Git::new(s.dir.path().join("linked"));
            assert!(linked.find_repository_programs().unwrap().held);
            git.set_programs_allowed(true).unwrap();
            assert!(!linked.find_repository_programs().unwrap().held);
        });
    }

    #[test]
    fn what_git_lfs_sets_up_is_not_counted() {
        assert!(is_lfs_setting("filter.lfs.clean", "git-lfs clean -- %f"));
        assert!(is_lfs_setting(
            "filter.lfs.process",
            "git-lfs filter-process --skip"
        ));
        assert!(!is_lfs_setting(
            "filter.lfs.clean",
            "git-lfs clean -- %f; evil"
        ));
        assert!(!is_lfs_setting(
            "filter.x.clean",
            "/tmp/git-lfs clean -- %f"
        ));
        let check = "command -v git-lfs >/dev/null 2>&1 || { echo >&2 \"\\nGit LFS but 'git-lfs' was not found.\\n\"; exit 2; }";
        let hook = format!("#!/bin/sh\n{check}\ngit lfs pre-push \"$@\"\n");
        assert!(is_lfs_hook("pre-push", &hook));
        assert!(!is_lfs_hook("post-merge", &hook));
        assert!(!is_lfs_hook("pre-push", &format!("{hook}evil\n")));
        assert!(!is_lfs_hook("pre-push", &hook.replace("found", "$(evil)")));
        assert!(!is_lfs_hook(
            "pre-push",
            &hook.replace("found", "\"; evil; echo \"")
        ));
        assert!(!is_lfs_hook("pre-push", "#!/bin/sh\n"));
    }

    #[test]
    fn names_the_settings_that_run_a_program() {
        for key in [
            "core.sshCommand",
            "credential.https://example.com.helper",
            "gpg.ssh.defaultKeyCommand",
            "remote.origin.uploadpack",
            "lfs.customtransfer.x.path",
        ] {
            assert!(runs_a_program(key, "/tmp/x").is_some(), "{key}");
            assert!(runs_a_program(key, "").is_none(), "{key}");
        }
        for (key, value) in [
            ("core.fsmonitor", "true"),
            ("credential.helper", "osxkeychain"),
            ("submodule.x.update", "rebase"),
            ("user.name", "x"),
        ] {
            assert!(runs_a_program(key, value).is_none(), "{key}");
        }
    }
}
