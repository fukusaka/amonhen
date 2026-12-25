//! プロセスの中の SSH で SSH 先のリポジトリを開き、History の行数とかかった時間を出す（本物の sshd との試し）。
//!
//! `cargo run -p amonhen-ssh --example open -- ssh://user@host/path/to/repo <engine>`
//!
//! 鍵は環境変数 `AMONHEN_KEY` の秘密鍵のファイル（なければ ssh-agent）、SSH 先の鍵は `~/.ssh/known_hosts` で確かめる。`<engine>` は SSH 先と同じ OS と CPU の
//! エンジン（手元と同じなら `target/debug/amonhen`）。送る前に聞かず、送る。`AMONHEN_PAIRED=1` なら、ペアリングした端末として
//! 門番（鍵の行の `command=`）につなぐ。

use std::time::Instant;

use amonhen_remote::ssh::{self, Daemons, HostOptions, Target};
use amonhen_ssh::{Auth, NativeSsh};

fn main() -> amonhen_model::Result<()> {
    let mut args = std::env::args().skip(1);
    let (Some(location), Some(engine)) = (args.next(), args.next()) else {
        eprintln!("usage: open ssh://user@host/path <engine>");
        std::process::exit(2);
    };
    let target = Target::parse(&location)?;
    let home = std::env::var("HOME").unwrap_or_default();
    let user = std::env::var("USER").unwrap_or_default();
    let auth = match std::env::var_os("AMONHEN_KEY") {
        Some(key) => Auth::key_file(std::path::Path::new(&key), None)?,
        #[cfg(unix)]
        None => Auth::Agent,
        #[cfg(not(unix))]
        None => Auth::key_file(&std::path::Path::new(&home).join(".ssh/id_ed25519"), None)?,
    };
    let native = NativeSsh::new(
        auth,
        std::path::Path::new(&home).join(".ssh/known_hosts"),
        user,
    )?;
    let daemons = Daemons {
        dir: std::path::PathBuf::from(&engine)
            .parent()
            .map(Into::into)
            .unwrap_or_default(),
        local: Some((ssh::local_platform(), engine.into())),
        remote_engine: None,
        push: Some(true),
    };
    let options = HostOptions {
        paired: std::env::var_os("AMONHEN_PAIRED").is_some(),
        ..Default::default()
    };
    let started = Instant::now();
    let conn = ssh::connect_with(&native, &target, &daemons, &options)?;
    println!(
        "connected in {:?}: {}",
        started.elapsed(),
        conn.remote_engine().unwrap_or_default()
    );
    let started = Instant::now();
    let repo = amonhen_core::Repository::new(amonhen_remote::RemoteBackend::connect(conn)?);
    let history = repo.load_history()?;
    println!(
        "history: {} commits in {:?}",
        history.graph.len(),
        started.elapsed()
    );
    Ok(())
}
