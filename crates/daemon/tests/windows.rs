//! 名前付きパイプでの共有の daemon（Unix のソケットでのものは `daemon.rs`）。
#![allow(clippy::disallowed_methods)] // テストの git などはそのまま起動する
#![cfg(windows)]

use std::process::Command;
use std::time::{Duration, Instant};

use amonhen_model::GitBackend;
use amonhen_remote::{Connection, RemoteBackend, endpoint, frame, local};

/// 起動した daemon。試験が途中で失敗しても止める。
struct Daemon(std::process::Child);

impl Drop for Daemon {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

/// 交代を頼まれた daemon は、開いていた相手が離れたら、変化の知らせがなくても終わる。
#[test]
fn a_retired_daemon_ends_when_its_client_leaves() {
    amonhen_model::testing::isolate_from_user_settings();
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path().join("repo");
    std::fs::create_dir(&dir).unwrap();
    let ok = Command::new("git")
        .args(["init", "-q"])
        .current_dir(&dir)
        .status()
        .unwrap()
        .success();
    assert!(ok);
    let home = tmp.path().join("home");
    std::fs::create_dir(&home).unwrap();
    let pipe = format!(
        r"\\.\pipe\amonhen-test-{}",
        tmp.path().file_name().unwrap().display()
    );
    let mut daemon = Daemon(
        Command::new(env!("CARGO_BIN_EXE_amonhend"))
            .arg("--serve")
            .arg(&pipe)
            .env("HOME", &home)
            .env("USERPROFILE", &home)
            .env("LOCALAPPDATA", &home)
            .spawn()
            .unwrap(),
    );
    let wait = |what: &str, done: &mut dyn FnMut() -> bool| {
        let started = Instant::now();
        while !done() {
            assert!(started.elapsed() < Duration::from_secs(10), "{what}");
            std::thread::sleep(Duration::from_millis(20));
        }
    };
    wait("the daemon starts", &mut || {
        endpoint::connect(&pipe).is_ok()
    });

    let mut duplex = endpoint::connect(&pipe).unwrap();
    local::write_preamble(&mut duplex.writer, &dir.display().to_string()).unwrap();
    let conn = Connection::new(duplex.reader, std::io::BufWriter::new(duplex.writer));
    conn.mark_local();
    let backend = RemoteBackend::connect(conn).unwrap();
    backend.status().unwrap();

    let mut other = endpoint::connect(&pipe).unwrap();
    let text = format!("{}{}", local::CONTROL, local::RETIRE);
    local::write_preamble(&mut other.writer, &text).unwrap();
    let answer = frame::read(&mut other.reader).unwrap().unwrap();
    assert_eq!(answer.payload, b"retiring");
    drop(other);
    assert!(daemon.0.try_wait().unwrap().is_none());

    drop(backend);
    wait("the daemon ends", &mut || {
        daemon.0.try_wait().unwrap().is_some()
    });
}
