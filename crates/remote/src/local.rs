//! 手元に常駐する共有の daemon（`amonhend --serve`）につなぐ側と、つないだときの取り決め。
//!
//! daemon は利用者ごとに 1 つ、Unix ドメインソケット（Windows は名前付きパイプ。`crate::endpoint`）で待つ。アプリ・CLI・VSCode 拡張は、同じリポジトリを
//! 開くと同じ daemon の同じ `GitBackend`（git の読み込みと監視）を共有する。つないだら、最初に開くリポジトリの
//! パスを送り（長さ u32 と UTF-8）、その後はふつうのフレーム（`crate::frame`）でやりとりする。
//!
//! 配る版の daemon は、版が違っても共通の 1 つのソケットで待つ。つなぐ側はまず版と Feature リストを聞き（`AGREE`）、
//! 使えるならそのまま使う。daemon のほうが古ければ、新しい相手を受けないように頼んで（`RETIRE`）自分の daemon を起動する
//! （古い daemon は、今の相手が離れたら終わる）。使えなければ、ビルドごとのソケットの daemon を使う。開発中のビルドは、
//! いつもビルドごとのもの（`crate::wire::RELEASED`）。

use amonhen_model::tr;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::{Duration, Instant};

use crate::endpoint::Endpoints;
use crate::ssh::HostOptions;
use amonhen_model::Result;
use amonhen_model::process::ClientEnv;

use crate::Connection;

/// 共有の daemon のソケット。macOS は利用者ごとの `$TMPDIR`、ほかは `$XDG_RUNTIME_DIR`（なければ
/// `/tmp/amonhen-<uid>`）に置く。`build` があれば、そのビルドだけのもの。
pub fn socket_path(build: Option<&str>) -> PathBuf {
    let dir = std::env::var_os("AMONHEN_DAEMON_DIR")
        .or_else(|| {
            if cfg!(target_os = "macos") {
                std::env::var_os("TMPDIR")
            } else {
                None
            }
        })
        .or_else(|| std::env::var_os("XDG_RUNTIME_DIR"))
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            #[cfg(unix)]
            // SAFETY: 引数のない呼び出し。
            let uid = unsafe { libc::getuid() };
            #[cfg(not(unix))]
            let uid = 0;
            PathBuf::from(format!("/tmp/amonhen-{uid}"))
        });
    // Unix ソケットのパスは 104 バイトまでなので、名前には指紋の頭 8 文字だけを使う。
    dir.join(match build {
        Some(build) => format!("amonhend-{}.sock", &build[..8]),
        None => "amonhend.sock".to_owned(),
    })
}

/// History の永続キャッシュの置き場所（アプリと同じ）: macOS は `~/Library/Caches/io.github.fukusaka.amonhen`、Windows は
/// `%LOCALAPPDATA%\amonhen\cache`、ほかは `$XDG_CACHE_HOME/amonhen`（なければ `~/.cache/amonhen`）。
pub fn cache_dir() -> Option<PathBuf> {
    let dir = if cfg!(windows) {
        PathBuf::from(std::env::var_os("LOCALAPPDATA")?)
            .join("amonhen")
            .join("cache")
    } else {
        let home = PathBuf::from(std::env::var_os("HOME")?);
        if cfg!(target_os = "macos") {
            home.join("Library/Caches/io.github.fukusaka.amonhen")
        } else {
            std::env::var_os("XDG_CACHE_HOME")
                .map_or_else(|| home.join(".cache"), PathBuf::from)
                .join("amonhen")
        }
    };
    std::fs::create_dir_all(&dir).ok()?;
    Some(dir)
}

/// 手元のリポジトリの場所を、daemon で共有するときの名前に（絶対パス。Windows の `\\?\C:\...` は `C:\...` に）。
pub fn canonical_path(path: &str) -> std::io::Result<String> {
    let full = std::fs::canonicalize(path)?.display().to_string();
    Ok(match full.strip_prefix(r"\\?\") {
        Some(rest) if rest.as_bytes().get(1) == Some(&b':') => rest.to_owned(),
        _ => full,
    })
}

/// つないで最初に送るものが、この文字で始まれば、リポジトリではなく daemon への指示（`status`・`stop`）。
pub const CONTROL: char = '\0';

/// 版と Feature リスト（`Greeting` の JSON）を聞く指示。答えのあと、同じつながりで、最初の文をもう一度送れる。
pub const AGREE: &str = "agree";

/// 新しい版に交代する指示。daemon は待つところを片付けてから答え、今の相手が離れたら終わる。
pub const RETIRE: &str = "retire";

/// 共有の daemon の版と Feature リスト（`AGREE` の答え）。
#[derive(Clone, Debug, serde::Serialize, serde::Deserialize)]
pub struct Greeting {
    pub version: String,
    pub build: String,
    pub features: Vec<String>,
}

impl Greeting {
    /// このビルドの daemon の答え。
    pub fn own() -> Self {
        Self {
            version: crate::VERSION.into(),
            build: crate::BUILD_ID.into(),
            features: crate::features::shared(),
        }
    }
}

/// つなぐ側（ふつうはこのプロセス。テストではほかの版のつもりになる）。
struct Client<'a> {
    version: &'a str,
    build: &'a str,
    released: bool,
    needs: &'a [&'a str],
}

const THIS: Client = Client {
    version: crate::VERSION,
    build: crate::BUILD_ID,
    released: crate::wire::RELEASED,
    needs: crate::features::SHARED,
};

/// 共通のソケットの daemon が、つなぐ側に合うか。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Fit {
    Usable,
    /// 古いので、交代させる。
    Older,
    /// 使えず、交代もさせない（新しいが前の形を読めない・同じ版の別のビルド・開発中のビルド）。
    Other,
}

impl Client<'_> {
    fn fit(&self, daemon: &Greeting) -> Fit {
        use crate::engines::version_key;
        if daemon.build == self.build {
            return Fit::Usable;
        }
        if !self.released {
            return Fit::Other;
        }
        match version_key(&daemon.version).cmp(&version_key(self.version)) {
            std::cmp::Ordering::Less => Fit::Older,
            std::cmp::Ordering::Greater
                if crate::features::shareable(&daemon.features, self.needs) =>
            {
                Fit::Usable
            }
            _ => Fit::Other,
        }
    }

    /// 使える daemon を探す。`take_over` なら、古い daemon は交代させる（させなければ、それを返す）。
    fn find(&self, at: &Endpoints, take_over: bool) -> Search {
        // このビルドのものが動いていれば、必ず使える。先に見るのは、Windows で、交代した daemon に相手が残っている間、
        // 共通のパイプが空くのを待たないように。
        if let Ok(duplex) = crate::endpoint::connect(&at.own) {
            return Search::Found(Found {
                duplex,
                endpoint: at.own.clone(),
                history: true,
            });
        }
        let mut free = true;
        let mut retired = false;
        if let Ok(duplex) = crate::endpoint::connect(&at.common) {
            // 答えない・途中で切れた（交代しているところ）なら、使えない。
            free = false;
            if let Ok((duplex, daemon)) = agree(duplex) {
                let fit = self.fit(&daemon);
                if fit == Fit::Usable || (fit == Fit::Older && !take_over) {
                    return Search::Found(Found {
                        duplex,
                        endpoint: at.common.clone(),
                        history: daemon.features.contains(&crate::features::history()),
                    });
                }
                if fit == Fit::Older {
                    retired = ask(duplex, &format!("{CONTROL}{RETIRE}")).is_ok();
                    free = retired;
                }
            }
        }
        let endpoint = if free && self.released {
            &at.common
        } else {
            &at.own
        };
        Search::Absent {
            endpoint: endpoint.clone(),
            retired,
        }
    }
}

/// つないだ共有の daemon（最初に送るものは、まだ送っていない）。
pub struct Found {
    pub duplex: crate::endpoint::Duplex,
    pub endpoint: String,
    /// daemon が用意した History を、このビルドで読めるか。
    pub history: bool,
}

enum Search {
    Found(Found),
    /// 使える daemon がない。`endpoint` で起動する。
    Absent {
        endpoint: String,
        /// 古い daemon を交代させた。
        retired: bool,
    },
}

/// 共有の daemon の場所。動いていなければ、起動する場所。`take_over` なら、古い daemon は交代させる。VSCode 拡張は、これを
/// エンジンに聞いて（`amonhen --socket`、開くときは `--take-over` を付けて）つなぐ。
pub fn endpoint(take_over: bool) -> String {
    match THIS.find(&Endpoints::current(), take_over) {
        Search::Found(found) => found.endpoint,
        Search::Absent { endpoint, .. } => endpoint,
    }
}

/// 共有の daemon に指示を送り、答え（`status` なら JSON）を返す。daemon が動いていなければ `None`。答えの文は
/// 今の言語で（指示に言語を添える。添えた形を知らない前の版の daemon には、添えずに送り直す）。
pub fn control(command: &str) -> Result<Option<String>> {
    let tagged = format!("{command}\0{}", amonhen_model::i18n::current().code());
    match control_as_is(&tagged) {
        Err(_) => control_as_is(command),
        answer => answer,
    }
}

fn control_as_is(command: &str) -> Result<Option<String>> {
    let Search::Found(found) = THIS.find(&Endpoints::current(), false) else {
        return Ok(None);
    };
    ask(found.duplex, &format!("{CONTROL}{command}")).map(|(_, answer)| Some(answer))
}

fn agree(duplex: crate::endpoint::Duplex) -> Result<(crate::endpoint::Duplex, Greeting)> {
    let (duplex, answer) = ask(duplex, &format!("{CONTROL}{AGREE}"))?;
    Ok((duplex, serde_json::from_str(&answer)?))
}

/// 指示 `text` を送り、答えを待つ（5 秒まで）。
fn ask(
    mut duplex: crate::endpoint::Duplex,
    text: &str,
) -> Result<(crate::endpoint::Duplex, String)> {
    write_preamble(&mut duplex.writer, text)?;
    let (tx, rx) = std::sync::mpsc::channel();
    let mut reader = duplex.reader;
    std::thread::spawn(move || {
        // 続けて使うので、先読みはしない。
        let frame = crate::frame::read(&mut reader);
        let _ = tx.send((reader, frame));
    });
    let (reader, frame) = rx
        .recv_timeout(Duration::from_secs(5))
        .map_err(|_| tr!("The daemon didn’t answer"))?;
    duplex.reader = reader;
    match frame? {
        Some(f) if f.kind == crate::frame::Kind::Ok => {
            Ok((duplex, String::from_utf8_lossy(&f.payload).into_owned()))
        }
        Some(f) => Err(String::from_utf8_lossy(&f.payload).into_owned().into()),
        None => Err(tr!("The daemon closed without answering").into()),
    }
}

/// 共有の daemon を起動する（もう動いていれば何もしない）。
pub fn start(daemon: &str) -> Result<()> {
    stream(daemon).map(drop)
}

/// つないで最初に送る文: 開く場所と、この FE の環境（`amonhen_model::process::ClientEnv`）を NUL でつないだもの。
/// 共有の daemon は、このつながりで動かす git・ssh（開くときの ssh も）を、この環境で動かす。
pub fn opening(location: &str, env: &ClientEnv) -> String {
    opening_with(location, env, &HostOptions::default())
}

/// 環境の対の形で、SSH 先ごとの選択を運ぶ名前（`AMONHEN_*` は FE の環境としては渡さない名前なので、環境と
/// 混ざらない）。
const HOST_OPTIONS: &str = "AMONHEN_HOST_OPTIONS";

/// `opening` に、SSH 先ごとの選択（`ssh://` の場所を開くときのエンジンと、その起動のしかた）を添えたもの。
pub fn opening_with(location: &str, env: &ClientEnv, options: &HostOptions) -> String {
    let mut parts = Vec::new();
    if !env.is_empty() {
        parts.push(env.encode());
    }
    if !options.is_empty() {
        parts.push(format!("{HOST_OPTIONS}={}", options.to_json()));
    }
    if parts.is_empty() {
        location.to_owned()
    } else {
        format!("{location}\0{}", parts.join("\0"))
    }
}

/// 受け取った最初の文を（開く場所, FE の環境, SSH 先ごとの選択）に分ける。daemon への指示（`CONTROL` で始まる）は
/// そのまま。
pub fn split_opening(text: &str) -> (&str, ClientEnv, HostOptions) {
    if text.starts_with(CONTROL) {
        return (text, ClientEnv::default(), HostOptions::default());
    }
    let Some((location, rest)) = text.split_once('\0') else {
        return (text, ClientEnv::default(), HostOptions::default());
    };
    let mut options = HostOptions::default();
    let env: Vec<&str> = rest
        .split('\0')
        .filter(|pair| {
            match pair
                .strip_prefix(HOST_OPTIONS)
                .and_then(|p| p.strip_prefix('='))
            {
                Some(json) => {
                    options = HostOptions::from_json(json);
                    false
                }
                None => true,
            }
        })
        .collect();
    (location, ClientEnv::decode(&env.join("\0")), options)
}

/// つないで最初に送る、開くリポジトリのパス（`opening`）。
pub fn write_preamble(out: &mut impl Write, repo: &str) -> std::io::Result<()> {
    out.write_all(&(repo.len() as u32).to_le_bytes())?;
    out.write_all(repo.as_bytes())?;
    out.flush()
}

pub fn read_preamble(input: &mut impl Read) -> std::io::Result<String> {
    let mut len = [0u8; 4];
    input.read_exact(&mut len)?;
    let len = u32::from_le_bytes(len) as usize;
    if len > 64 * 1024 {
        return Err(std::io::Error::other(tr!(
            "The repository path is too long"
        )));
    }
    let mut path = vec![0u8; len];
    input.read_exact(&mut path)?;
    String::from_utf8(path).map_err(std::io::Error::other)
}

/// 共有の daemon で `repo` を開いてつなぐ。daemon がいなければ `daemon`（エンジンのパス）を起動してから。
pub fn connect(repo: &str, daemon: &str) -> Result<Arc<Connection>> {
    connect_with(repo, daemon, &HostOptions::default())
}

/// `connect` に、SSH 先ごとの選択（`daemon:ssh://…` のとき daemon がエンジンを起動するのに使う）を添えて。
pub fn connect_with(repo: &str, daemon: &str, options: &HostOptions) -> Result<Arc<Connection>> {
    let Found {
        mut duplex,
        history,
        ..
    } = stream(daemon)?;
    write_preamble(
        &mut duplex.writer,
        &opening_with(repo, &ClientEnv::current(), options),
    )?;
    let conn = Connection::new(duplex.reader, std::io::BufWriter::new(duplex.writer));
    conn.mark_local();
    conn.set_reads_history(history);
    let mut open = OPEN.lock().unwrap();
    open.retain(|c| c.strong_count() > 0);
    open.push(Arc::downgrade(&conn));
    Ok(conn)
}

/// このプロセスが共有の daemon に張っているつながり（`update_environment` で環境を送り直す）。
static OPEN: std::sync::Mutex<Vec<std::sync::Weak<Connection>>> = std::sync::Mutex::new(Vec::new());

/// このプロセスの環境が変わったとき（アプリの設定・シェルの読み直し）に、共有の daemon への今のつながりに送り直す。
/// daemon は、この先の要求で動かす git・ssh をその環境で動かす（つなぎ直さなくてよい）。切れたつながりは飛ばす。
pub fn update_environment() {
    let env = ClientEnv::current().encode();
    let open: Vec<Arc<Connection>> = OPEN
        .lock()
        .unwrap()
        .iter()
        .filter_map(std::sync::Weak::upgrade)
        .collect();
    for conn in open.iter().filter(|c| c.closed().is_none()) {
        let _: Result<()> = conn.call(&crate::wire::Request::Environment(env.clone()));
    }
}

/// 共有の daemon につないだ通り道（最初に送るものはまだ送っていない）。daemon がいなければ `daemon` を起動してから。
pub fn stream(daemon: &str) -> Result<Found> {
    THIS.open(&Endpoints::current(), &|endpoint| launch(daemon, endpoint))
}

impl Client<'_> {
    fn open(&self, at: &Endpoints, launch: &dyn Fn(&str) -> Result<()>) -> Result<Found> {
        let started = Instant::now();
        let mut launched = false;
        loop {
            let (endpoint, retired) = match self.find(at, true) {
                Search::Found(found) => return Ok(found),
                Search::Absent { endpoint, retired } => (endpoint, retired),
            };
            // 起動している間に、別の相手が起動した古い daemon が先に待ったなら、交代させて、もう一度起動する。
            if !launched || retired {
                launch(&endpoint)?;
                launched = true;
            } else if started.elapsed() > Duration::from_secs(5) {
                let e = match crate::endpoint::connect(&endpoint) {
                    Err(e) => e.to_string(),
                    Ok(_) => tr!("The daemon didn’t answer"),
                };
                return Err(tr!(
                    "Can’t connect to the daemon ({endpoint}): {e}",
                    endpoint = endpoint,
                    e = e
                )
                .into());
            }
            std::thread::sleep(Duration::from_millis(20));
        }
    }
}

/// daemon を、つないだ側と切り離して起動する（つないだ側が終わっても残る）。
// 窓を出さない・切り離すフラグを自分で付けるので、process::command は使わない
#[allow(clippy::disallowed_methods)]
fn launch(daemon: &str, endpoint: &str) -> Result<()> {
    // 別のビルドのエンジンは、このソケットで待っても挨拶で断るだけなので、起動する前に断る（開発中に古い
    // target/release/amonhen を起動していた）。`PATH` から探す名前（`amonhen`）のときは確かめない。
    let path = Path::new(daemon);
    // ないファイルを「別のビルド」とは言わない（置き場所を間違えたのか、消えたのかが分からなくなる）。
    if path.is_absolute() && !path.is_file() {
        return Err(tr!(
            "The engine to start as the shared daemon ({path}) isn’t there",
            path = daemon
        )
        .into());
    }
    if path.is_absolute() && !crate::engines::is_this_build(path) {
        return Err(tr!(
            "The engine to start as the shared daemon ({path}) is a different build of Amon Hen",
            path = daemon
        )
        .into());
    }
    let mut command = std::process::Command::new(daemon);
    command
        .arg("--serve")
        .arg(endpoint)
        // 共有の daemon が SSH 先につなぐときなどに使う、既定の言語（起動した側の言語）。
        .env("AMONHEN_LANG", amonhen_model::i18n::current().code())
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null());
    #[cfg(unix)]
    {
        use std::os::unix::process::CommandExt;
        command.process_group(0);
    }
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        // 窓を出さず、親のコンソールから切り離す（DETACHED_PROCESS | CREATE_NEW_PROCESS_GROUP）。
        command.creation_flags(0x0000_0008 | 0x0000_0200);
        // Windows では、引き継げる形のハンドルはすべて子に渡る。自分の標準入出力（呼んだ側のパイプのことがある）を
        // daemon に渡すと、daemon が終わるまで呼んだ側はこちらが終わったと分からない。起動する間だけ渡さない。
    }
    #[cfg(windows)]
    let spawned = no_inherit_std(|| command.spawn());
    #[cfg(not(windows))]
    let spawned = command.spawn();
    spawned
        .map(drop)
        .map_err(|e| tr!("Can’t start {program}: {e}", program = daemon, e = e).into())
}

/// `f` の間だけ、自分の標準入出力のハンドルを子に引き継がない形にする（終わったら戻す）。
#[cfg(windows)]
fn no_inherit_std<T>(f: impl FnOnce() -> T) -> T {
    use windows_sys::Win32::Foundation::{
        GetHandleInformation, HANDLE_FLAG_INHERIT, SetHandleInformation,
    };
    use windows_sys::Win32::System::Console::{
        GetStdHandle, STD_ERROR_HANDLE, STD_INPUT_HANDLE, STD_OUTPUT_HANDLE,
    };
    let mut saved = Vec::new();
    // SAFETY: 自分の標準入出力のハンドルの、引き継ぎの印を読み書きするだけ。
    unsafe {
        for which in [STD_INPUT_HANDLE, STD_OUTPUT_HANDLE, STD_ERROR_HANDLE] {
            let h = GetStdHandle(which);
            let mut flags = 0u32;
            if !h.is_null()
                && GetHandleInformation(h, &mut flags) != 0
                && flags & HANDLE_FLAG_INHERIT != 0
            {
                SetHandleInformation(h, HANDLE_FLAG_INHERIT, 0);
                saved.push(h);
            }
        }
    }
    let result = f();
    // SAFETY: 上で外した印を戻すだけ。
    unsafe {
        for h in saved {
            SetHandleInformation(h, HANDLE_FLAG_INHERIT, HANDLE_FLAG_INHERIT);
        }
    }
    result
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 版 `version` の daemon の代わり。`AGREE` に答え、`RETIRE` で待つのをやめる。受けた指示を返す。
    #[cfg(unix)]
    fn fake_daemon(
        endpoint: &str,
        version: &str,
        build: &str,
        features: Vec<String>,
    ) -> std::thread::JoinHandle<Vec<String>> {
        let listener = crate::endpoint::Listener::bind(endpoint).unwrap().unwrap();
        let greeting = serde_json::to_string(&Greeting {
            version: version.into(),
            build: build.into(),
            features,
        })
        .unwrap();
        let endpoint = endpoint.to_owned();
        std::thread::spawn(move || {
            let mut asked = Vec::new();
            loop {
                let mut duplex = listener.accept().unwrap();
                while let Ok(text) = read_preamble(&mut duplex.reader) {
                    let command = text.trim_start_matches(CONTROL).to_owned();
                    asked.push(command.clone());
                    if command == RETIRE {
                        crate::endpoint::remove(&endpoint);
                    }
                    crate::frame::write_with(
                        &mut duplex.writer,
                        crate::frame::Kind::Ok,
                        0,
                        greeting.as_bytes(),
                        false,
                    )
                    .unwrap();
                    if command == RETIRE || command == "end" {
                        return asked;
                    }
                }
            }
        })
    }

    fn client<'a>(version: &'a str, released: bool) -> Client<'a> {
        Client {
            version,
            build: "me",
            released,
            needs: crate::features::SHARED,
        }
    }

    #[test]
    fn decides_by_version_and_features() {
        let daemon = |version: &str, build: &str, features: Vec<String>| Greeting {
            version: version.into(),
            build: build.into(),
            features,
        };
        let all = crate::features::shared();
        let lacks =
            |name: &str| -> Vec<String> { all.iter().filter(|f| *f != name).cloned().collect() };
        let me = client("0.6.0", true);
        assert_eq!(me.fit(&daemon("0.1.0", "me", vec![])), Fit::Usable);
        assert_eq!(me.fit(&daemon("0.5.9", "x", all.clone())), Fit::Older);
        assert_eq!(
            me.fit(&daemon("0.6.0-snapshot.3", "x", all.clone())),
            Fit::Older
        );
        assert_eq!(me.fit(&daemon("0.6.0", "x", all.clone())), Fit::Other);
        assert_eq!(me.fit(&daemon("0.7.0", "x", all.clone())), Fit::Usable);
        for name in ["Refs", "Delegate.1", "Front.6"] {
            assert_eq!(
                me.fit(&daemon("0.7.0", "x", lacks(name))),
                Fit::Other,
                "{name}"
            );
        }
        // 開発中のビルドは、同じビルドだけ。
        let dev = client("0.6.0", false);
        assert_eq!(dev.fit(&daemon("0.5.0", "x", all.clone())), Fit::Other);
        assert_eq!(dev.fit(&daemon("0.7.0", "x", all)), Fit::Other);
    }

    #[cfg(unix)]
    #[test]
    fn takes_over_from_an_older_daemon_only() {
        let dir = tempfile::tempdir().unwrap();
        let at = Endpoints {
            common: dir.path().join("c").display().to_string(),
            own: dir.path().join("o").display().to_string(),
        };
        let absent = |s: Search| match s {
            Search::Absent { endpoint, retired } => (endpoint, retired),
            Search::Found(f) => panic!("found {}", f.endpoint),
        };
        let me = client("0.6.0", true);
        assert_eq!(absent(me.find(&at, true)), (at.common.clone(), false));
        assert_eq!(
            absent(client("0.6.0", false).find(&at, true)),
            (at.own.clone(), false)
        );

        let old = fake_daemon(&at.common, "0.5.1", "old", crate::features::shared());
        // 様子を見るだけなら、交代させない。
        assert!(matches!(me.find(&at, false), Search::Found(f) if f.endpoint == at.common));
        // 開くときは交代させて、共通の場所で起動する。新しいものに変わった後は、それを使う。
        let new = std::sync::Mutex::new(None);
        let found = me
            .open(&at, &|endpoint| {
                assert_eq!(endpoint, at.common);
                *new.lock().unwrap() = Some(fake_daemon(
                    endpoint,
                    "0.6.0",
                    "me",
                    crate::features::shared(),
                ));
                Ok(())
            })
            .unwrap();
        assert_eq!(old.join().unwrap(), [AGREE, AGREE, RETIRE]);
        assert!(found.history && found.endpoint == at.common);

        // 前の版は、新しい daemon をそのまま使う（つながりはそのまま続く）。開発中のビルドは、別の場所で起動する。
        drop(found);
        let Search::Found(f) = client("0.5.1", true).find(&at, true) else {
            panic!("the newer daemon isn’t used");
        };
        drop(f);
        let dev = Client {
            build: "dev",
            ..client("0.9.0", false)
        };
        assert_eq!(absent(dev.find(&at, true)), (at.own.clone(), false));
        let Search::Found(f) = client("0.5.1", true).find(&at, true) else {
            panic!("the newer daemon isn’t used");
        };
        ask(f.duplex, "end").unwrap();
        let asked = new.into_inner().unwrap().unwrap().join().unwrap();
        assert!(!asked.iter().any(|a| a == RETIRE), "{asked:?}");
    }

    #[test]
    fn round_trips_the_preamble() {
        let mut buf = Vec::new();
        super::write_preamble(&mut buf, "/work/リポジトリ").unwrap();
        assert_eq!(
            super::read_preamble(&mut buf.as_slice()).unwrap(),
            "/work/リポジトリ"
        );
    }

    /// 別のビルドのエンジンは、共有の daemon として起動しない（挨拶で断られるだけなので）。
    #[test]
    fn refuses_to_start_another_build() {
        let dir = tempfile::tempdir().unwrap();
        let other = dir.path().join("amonhen");
        std::fs::write(&other, b"amonhen-build=0000000000000000;").unwrap();
        let err = super::launch(other.to_str().unwrap(), "unused").unwrap_err();
        assert!(err.to_string().contains("different build"), "{err}");
    }

    /// ないエンジンは、別のビルドではなく、ないと言う。
    #[test]
    fn says_when_the_engine_is_not_there() {
        let dir = tempfile::tempdir().unwrap();
        let missing = dir.path().join("amonhen");
        let err = super::launch(missing.to_str().unwrap(), "unused").unwrap_err();
        assert!(err.to_string().contains("isn’t there"), "{err}");
    }

    /// ソケットのパスが長すぎるときは、長さと直し方を出して断る。
    #[cfg(unix)]
    #[test]
    fn says_when_the_socket_path_is_too_long() {
        let long = format!("/tmp/{}/amonhend.sock", "x".repeat(200));
        let Err(err) = crate::endpoint::connect(&long) else {
            panic!("connected to {long}");
        };
        let err = err.to_string();
        assert!(
            err.contains("too long") && err.contains("AMONHEN_DAEMON_DIR"),
            "{err}"
        );
    }
}
