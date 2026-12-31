//! daemon（Amon Hen のエンジンの、FE とつなぐ側）。実行ファイルは CLI と 1 つで、`amonhen --stdio`・`--serve`・
//! `--socket`（または `amonhend` という名前での起動）でこちらになる。
//!
//! `--stdio <repo>`: リポジトリの git の操作を、標準入出力の要求に応じて行う daemon。
//! SSH 先では `ssh host amonhend --stdio <repo>` で起動し、手元の Amon Hen がつなぐ。
//! `--stdio` だけなら、リポジトリではなくこの機械の設定（`git config --global`・git の版・プログラム・署名の鍵）を
//! 扱う。中身は、データの置き場所の空のリポジトリ（`amonhen_backend_cli::settings_repository`）を開いたもの。
//! `amonhend --serve [<socket>]`: 手元に常駐し、アプリ・CLI・VSCode 拡張がソケットでつなぐ共有の daemon（`serve`）。
//! `amonhend --socket`: そのソケットの場所を出す。

pub mod paired;
mod serve;

use amonhen_model::tr;
use std::sync::Arc;

use amonhen_backend_gix::GixBackend;
use amonhen_model::GitBackend;
use amonhen_remote::{Guard, Notification, Server};

/// daemon としての起動か（`--stdio`・`--serve`・`--socket` で始まる引数、または `amonhend` という名前）。
pub fn is_daemon(argv0: &str, args: &[String]) -> bool {
    let name = std::path::Path::new(argv0)
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or_default();
    name.starts_with("amonhend")
        || matches!(
            args.first().map(String::as_str),
            Some("--stdio" | "--serve" | "--socket" | "--features")
        )
}

/// daemon として動き、終わったら終了コードを返す（`args` は実行ファイルの名前を除いた引数）。
pub fn run(args: &[String]) -> i32 {
    // 版の印を実行ファイルに残す（SSH 先へ送る側が、中身でこの版かを確かめる）。
    std::hint::black_box(amonhen_remote::BUILD_MARK);
    // 既定の言語は起動した側が `AMONHEN_LANG` で渡す（つないだ相手ごとの言語は挨拶で受け取る）。
    amonhen_model::i18n::set_default(amonhen_model::i18n::Lang::from_env());
    // macOS のアプリ（AppKit）は SIGTERM などを無視・保留する設定にしていて、子のプロセスはそれを引き継ぐ。
    // 手元で起動されたときにも、ふつうに止められるよう既定に戻す（スレッドを作る前に）。
    #[cfg(unix)]
    // SAFETY: 既定の動作に戻し、保留を解くだけで、ハンドラは登録しない。
    unsafe {
        let mut set: libc::sigset_t = std::mem::zeroed();
        libc::sigemptyset(&mut set);
        for signal in [libc::SIGTERM, libc::SIGINT, libc::SIGHUP] {
            libc::signal(signal, libc::SIG_DFL);
            libc::sigaddset(&mut set, signal);
        }
        libc::pthread_sigmask(libc::SIG_UNBLOCK, &set, std::ptr::null_mut());
    }
    let repo = match args {
        [flag, repo] if flag == "--stdio" => Some(repo.clone()),
        [flag] if flag == "--stdio" => None,
        [flag, rest @ ..] if flag == "--serve" && rest.len() <= 1 => {
            if let Err(e) = serve::run(rest.first().cloned()) {
                eprintln!("amonhen: {e}");
                return 1;
            }
            return 0;
        }
        // 共有の daemon のソケットの場所（VSCode 拡張などが、どの daemon を使えるかを知らずにつなげるように）。
        // `--take-over` なら、古い版の daemon は交代させる（リポジトリを開くとき）。
        [flag, rest @ ..]
            if flag == "--socket"
                && matches!(rest, [] | [_])
                && rest.iter().all(|a| a == "--take-over") =>
        {
            println!("{}", amonhen_remote::local::endpoint(!rest.is_empty()));
            return 0;
        }
        // 版と Feature リスト（SSH 先につなぐ側が、別のビルドのこのエンジンを使えるかを、起動する前に決める）。
        [flag] if flag == "--features" => {
            println!("{}", amonhen_remote::features::line());
            return 0;
        }
        [flag] if flag == "--version" => {
            println!("{}", version());
            return 0;
        }
        _ => {
            eprintln!(
                "{}",
                tr!(
                    "Usage: amonhen --stdio [<repository path>] | amonhen --serve [<socket>] | amonhen --socket"
                )
            );
            return 2;
        }
    };
    match stdio(repo.as_deref()) {
        Ok(()) => 0,
        Err(e) => {
            eprintln!("amonhen: {e}");
            1
        }
    }
}

pub use amonhen_remote::VERSION;

/// `amonhen 0.1.0 (build 0123456789abcdef)`。SSH 先では、ここの build（ビルドの指紋）が同じものを先に使う。
pub fn version() -> String {
    format!("amonhen {VERSION} (build {})", amonhen_remote::BUILD_ID)
}

fn stdio(repo: Option<&str>) -> amonhen_model::Result<()> {
    // 置き場所のエンジンなら、使った印を新しくする（使われていないものを片付けるときに残す）。
    if let Ok(exe) = std::env::current_exe() {
        let used = exe.with_file_name("used");
        if used.is_file() {
            let _ = std::fs::write(used, b"");
        }
    }
    // パスがなければ、この機械の設定のための空のリポジトリ（global だけを扱う）。
    let settings;
    let repo = match repo {
        Some(r) => r,
        None => {
            settings = amonhen_backend_cli::settings_repository()?;
            settings.to_str().ok_or_else(|| {
                tr!(
                    "The settings repository’s path isn’t UTF-8: {path}",
                    path = settings.display()
                )
            })?
        }
    };
    // `~/…` は、このエンジンがホームから読む（Windows のシェルは展開しない）。
    let backend: Arc<dyn GitBackend> =
        Arc::new(GixBackend::open(amonhen_backend_cli::expand_home(repo))?);
    serve_stdio(backend, None)
}

/// 標準入出力の要求に、相手が閉じるまで答える。`guard` があれば、通すものを決める（ペアリングした端末）。
fn serve_stdio(backend: Arc<dyn GitBackend>, guard: Option<Guard>) -> amonhen_model::Result<()> {
    // 標準出力は応答だけに使う（ログは標準エラーへ）。
    let mut server = Server::new(backend.clone(), std::io::stdout());
    if let Some(guard) = guard {
        server = server.with_guard(guard);
    }
    let notify = server.notifier();
    // リポジトリの変化を手元に知らせる（監視できなくても、要求には答える）。
    let _watcher = match amonhen_watch::Watcher::new(backend.paths(), move |changes| {
        notify(Notification::Changed(changes.0));
    }) {
        Ok(w) => Some(w),
        Err(e) => {
            eprintln!("{}", tr!("amonhen: Can’t watch the repository: {e}", e = e));
            None
        }
    };
    server.run(std::io::stdin().lock())?;
    Ok(())
}
