//! ペアリングした端末の入口（`amonhen paired <端末の鍵の指紋>`）。
//!
//! 端末の鍵の行（`authorized_keys` の `restrict,command="…"`）から sshd が起動する。端末の頼んだコマンドは
//! `SSH_ORIGINAL_COMMAND` に入っていて、シェルには渡さず、次の 2 つだけを読む:
//!
//! - `amonhen-paired places`: 開いてよいリポジトリの一覧（`amonhen places` と同じ形の JSON）
//! - `amonhen-paired open <パスの JSON の文字列>`: そのリポジトリの要求に答える（`--stdio` と同じ通信）
//!
//! 開いてよいリポジトリは `amonhen_model::paired`、要求ごとの門番は `amonhen_remote::Guard`。

use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use amonhen_backend_gix::GixBackend;
use amonhen_model::paired::{self, Allowed};
use amonhen_model::{GitBackend, Result, tr};
use amonhen_remote::Guard;

/// 端末の頼み。
#[derive(Debug, PartialEq, Eq)]
enum Ask {
    Places,
    Open(String),
}

impl Ask {
    fn parse(command: &str) -> Option<Self> {
        let rest = command.strip_prefix(amonhen_remote::ssh::PAIRED)?;
        if rest == " places" {
            return Some(Ask::Places);
        }
        serde_json::from_str(rest.strip_prefix(" open ")?)
            .ok()
            .map(Ask::Open)
    }
}

/// `amonhen paired <id>`。終了コードを返す。
pub fn run(args: &[String]) -> i32 {
    // 送る側が中身でこの版かを確かめる印（`run` と同じ）。
    std::hint::black_box(amonhen_remote::BUILD_MARK);
    let result = match args {
        [id] if paired::is_fingerprint(id) => serve(id),
        _ => Err(tr!("Not the fingerprint of a key: {id}", id = args.join(" ")).into()),
    };
    match result {
        Ok(()) => 0,
        Err(e) => {
            eprintln!("amonhen: {e}");
            1
        }
    }
}

fn serve(id: &str) -> Result<()> {
    clean_environment();
    let command = std::env::var("SSH_ORIGINAL_COMMAND").unwrap_or_default();
    match Ask::parse(&command) {
        Some(Ask::Places) => {
            println!("{}", places(id)?);
            Ok(())
        }
        Some(Ask::Open(path)) => open(id, &path),
        None => Err(tr!("This key can only open repositories in Amon Hen").into()),
    }
}

/// 端末から渡りうる環境（sshd の `AcceptEnv`）で、git・エンジンの動きを変えられるものを除く。`PATH` の相対の項目は、
/// 作業ツリーの中のプログラムを拾うので除く。
fn clean_environment() {
    let names: Vec<_> = std::env::vars_os()
        .map(|(name, _)| name)
        .filter(|name| {
            let name = name.to_string_lossy();
            name.starts_with("GIT_") || name.starts_with("AMONHEN_")
        })
        .collect();
    let path = std::env::var_os("PATH").and_then(|path| {
        std::env::join_paths(std::env::split_paths(&path).filter(|p| p.is_absolute())).ok()
    });
    // SAFETY: スレッドを作る前に、1 つのスレッドから呼ぶ。
    unsafe {
        for name in names {
            std::env::remove_var(name);
        }
        if let Some(path) = path {
            std::env::set_var("PATH", path);
        }
    }
}

fn allowed(id: &str) -> Result<Vec<Allowed>> {
    Ok(paired::device(id)?
        .map(|d| d.repositories)
        .unwrap_or_default())
}

/// 開いてよいリポジトリを、`amonhen places` の形で。ブックマークの名前とお気に入りと、直接つなぐ SSH 先を添える。
fn places(id: &str) -> Result<String> {
    let bookmarks = amonhen_model::bookmarks::read().unwrap_or_default();
    let real = |path: &str| amonhen_backend_cli::expand_home(path).canonicalize().ok();
    let device = paired::device(id)?;
    let (repositories, hosts) = device
        .map(|d| (d.repositories, d.hosts))
        .unwrap_or_default();
    let hosts: Vec<_> = hosts.iter().map(paired::Host::to_json).collect();
    let items: Vec<_> = repositories
        .into_iter()
        .filter(|r| Path::new(&r.path).exists())
        .map(|r| {
            let bookmark = bookmarks
                .iter()
                .find(|b| real(&b.path).as_deref() == Some(Path::new(&r.path)));
            serde_json::json!({
                "path": r.path,
                "name": bookmark.and_then(|b| b.name.clone()),
                "group": bookmark.and_then(|b| b.group.clone()),
                "favorite": bookmark.is_some_and(|b| b.favorite),
            })
        })
        .collect();
    Ok(serde_json::json!({
        "home": amonhen_backend_cli::expand_home("~").display().to_string(),
        "bookmarks": items,
        "scanRoots": [],
        "recent": [],
        "hosts": hosts,
    })
    .to_string())
}

fn not_allowed(path: &str) -> amonhen_model::Error {
    // あるかどうかも伝えない。
    tr!(
        "This device isn’t allowed to open {path}. Allow it in Amon Hen on the machine with the repository",
        path = path
    )
    .into()
}

/// `path` を開いてよければ、許した内容。
fn permission(id: &str, path: &str) -> Result<Allowed> {
    let real = amonhen_backend_cli::expand_home(path)
        .canonicalize()
        .map_err(|_| not_allowed(path))?;
    allowed(id)?
        .into_iter()
        .find(|r| Path::new(&r.path) == real)
        .ok_or_else(|| not_allowed(path))
}

/// 開いてよければ、許した内容とリポジトリ。
fn admitted(id: &str, path: &str) -> Result<(Allowed, Arc<dyn GitBackend>)> {
    let permission = permission(id, path)?;
    let backend: Arc<dyn GitBackend> = Arc::new(GixBackend::open(&permission.path)?);
    // フォルダの中身が替わって、上のフォルダのリポジトリが開いたのなら通さない。
    if root_of(&*backend) != Path::new(&permission.path) {
        return Err(not_allowed(path));
    }
    check_place(&*backend)?;
    Ok((permission, backend))
}

fn open(id: &str, path: &str) -> Result<()> {
    let Ok((permission, backend)) = admitted(id, path) else {
        // 理由は、端末の言語で作り直す。
        amonhen_remote::refuse(std::io::stdin().lock(), std::io::stdout(), || {
            admitted(id, path)
                .err()
                .unwrap_or_else(|| not_allowed(path))
        })?;
        return Ok(());
    };
    if !permission.scripts {
        // フックを動かさない（あれば門番が操作を断る。これは、後から作られたものも動かさないため）。
        // SAFETY: git を動かすスレッドを作る前。
        unsafe { std::env::set_var("GIT_CONFIG_PARAMETERS", "'core.hooksPath=/dev/null'") };
    }
    let guard = Guard::new(backend.clone(), permission.scripts)?;
    // 取り消されたら（許し方が変わっても）、つながっているものも切る。
    let id = id.to_owned();
    std::thread::spawn(move || {
        while allowed(&id).is_ok_and(|list| list.contains(&permission)) {
            std::thread::sleep(Duration::from_secs(1));
        }
        eprintln!(
            "amonhen: {}",
            tr!("Access to this repository was changed on the machine with it")
        );
        std::process::exit(1);
    });
    crate::serve_stdio(backend, Some(guard))
}

/// リポジトリの場所（作業ツリー、bare なら git dir）の、リンクをたどったもの。
fn root_of(backend: &dyn GitBackend) -> PathBuf {
    let paths = backend.paths();
    let root = paths.workdir.unwrap_or(paths.git_dir);
    root.canonicalize().unwrap_or(root)
}

/// 端末に許してよい場所か。作業ツリーに SSH の鍵や Amon Hen の設定・エンジンがあると（ホームのフォルダを git で
/// 管理しているときなど）、checkout やファイルの保存で、許す範囲そのものを書き換えられる。
fn check_place(backend: &dyn GitBackend) -> Result<()> {
    let root = root_of(backend);
    let protected = [
        Some(amonhen_backend_cli::expand_home("~/.ssh")),
        amonhen_model::settings::dir(),
        amonhen_backend_cli::data_dir().ok(),
        std::env::current_exe().ok(),
    ];
    for place in protected.into_iter().flatten() {
        // まだなければ、ある所までたどる。
        let mut real = place.clone();
        while !real.exists() && real.pop() {}
        let real = real.canonicalize().unwrap_or(real);
        if real.starts_with(&root) || place.starts_with(&root) {
            return Err(tr!(
                "{path} contains {place}, so a paired device can’t open it: it could change what it’s allowed to do",
                path = root.display(),
                place = place.display()
            )
            .into());
        }
    }
    Ok(())
}

/// `path` のリポジトリを `id` の端末に許す（利用者の側が呼ぶ）。許したリポジトリの場所を返す。
pub fn allow(id: &str, path: &str, scripts: bool) -> Result<String> {
    if !paired::is_fingerprint(id) {
        return Err(tr!("Not the fingerprint of a key: {id}", id = id).into());
    }
    let backend: Arc<dyn GitBackend> =
        Arc::new(GixBackend::open(amonhen_backend_cli::expand_home(path))?);
    check_place(&*backend)?;
    let root = root_of(&*backend);
    let root = root
        .to_str()
        .ok_or_else(|| tr!("The path isn’t UTF-8: {path}", path = root.display()))?;
    paired::allow(id, root, scripts)?;
    Ok(root.to_owned())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_the_two_asks_are_read() {
        assert_eq!(Ask::parse("amonhen-paired places"), Some(Ask::Places));
        assert_eq!(
            Ask::parse(r#"amonhen-paired open "/a b; id""#),
            Some(Ask::Open("/a b; id".into()))
        );
        for bad in [
            "",
            "id",
            "amonhen-paired",
            "amonhen-paired places; id",
            "amonhen-paired open /a",
            r#"amonhen-paired open "/a" "/b""#,
            "/bin/sh -c 'amonhen-paired places'",
        ] {
            assert_eq!(Ask::parse(bad), None, "{bad}");
        }
    }
}
