//! プロセスの中の SSH（`amonhen-ssh`）で SSH 先にエンジンを送ってつなぐ。SSH 先の代わりに、テストの中で russh の
//! SSH サーバーを立て、受けたコマンドを手元で（偽の HOME で）実行する。
#![allow(clippy::disallowed_methods)] // テストの git・ssh-keygen はそのまま起動する
#![cfg(unix)]

use std::collections::HashMap;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::Arc;

use amonhen_core::Repository;
use amonhen_remote::RemoteBackend;
use amonhen_remote::ssh;
use amonhen_ssh::{Auth, NativeSsh};
use russh::keys::PublicKey;
use russh::server::{self, Auth as ServerAuth, Msg, Server as _, Session};
use russh::{Channel, ChannelId, ChannelMsg};
use tokio_util::io::SyncIoBridge;

fn git(dir: &Path, args: &[&str]) {
    amonhen_model::testing::isolate_from_user_settings();
    let ok = Command::new("git")
        .args(args)
        .current_dir(dir)
        .env("GIT_CONFIG_GLOBAL", "/dev/null")
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env("GIT_AUTHOR_NAME", "a")
        .env("GIT_AUTHOR_EMAIL", "a@example.com")
        .env("GIT_COMMITTER_NAME", "a")
        .env("GIT_COMMITTER_EMAIL", "a@example.com")
        .status()
        .unwrap()
        .success();
    assert!(ok, "git {args:?}");
}

/// `path` に ed25519 の鍵を作る（`path.pub` も）。
fn keygen(path: &Path) {
    let ok = Command::new("ssh-keygen")
        .args(["-q", "-t", "ed25519", "-N", "", "-f"])
        .arg(path)
        .status()
        .unwrap()
        .success();
    assert!(ok);
}

/// 受けたコマンドを `home` を HOME にして手元の sh で実行する SSH サーバー。
#[derive(Clone)]
struct TestServer {
    home: PathBuf,
    user: PublicKey,
}

impl server::Server for TestServer {
    type Handler = TestSession;
    fn new_client(&mut self, _: Option<std::net::SocketAddr>) -> TestSession {
        TestSession {
            server: self.clone(),
            channels: HashMap::new(),
        }
    }
}

struct TestSession {
    server: TestServer,
    channels: HashMap<ChannelId, Channel<Msg>>,
}

impl server::Handler for TestSession {
    type Error = russh::Error;

    async fn auth_publickey(
        &mut self,
        _: &str,
        key: server::VerifiedPublicKey<'_>,
    ) -> Result<ServerAuth, Self::Error> {
        Ok(
            if key.public_key.key_data() == self.server.user.key_data() {
                ServerAuth::Accept
            } else {
                ServerAuth::reject()
            },
        )
    }

    async fn channel_open_session(
        &mut self,
        channel: Channel<Msg>,
        reply: server::ChannelOpenHandle,
        _: &mut Session,
    ) -> Result<(), Self::Error> {
        self.channels.insert(channel.id(), channel);
        reply.accept().await;
        Ok(())
    }

    async fn exec_request(
        &mut self,
        id: ChannelId,
        data: &[u8],
        session: &mut Session,
    ) -> Result<(), Self::Error> {
        let command = String::from_utf8_lossy(data).into_owned();
        let channel = self.channels.remove(&id).expect("channel");
        let handle = session.handle();
        session.channel_success(id)?;
        let home = self.server.home.clone();
        let runtime = tokio::runtime::Handle::current();
        std::thread::spawn(move || run_command(runtime, channel, handle, &home, &command));
        Ok(())
    }
}

/// `command` を sh で実行し、チャネルの入出力をつなぐ。終わったら終了コードを返して閉じる。
fn run_command(
    runtime: tokio::runtime::Handle,
    channel: Channel<Msg>,
    handle: server::Handle,
    home: &Path,
    command: &str,
) {
    let id = channel.id();
    // sshd と同じく、手元の環境は引き継がない。
    let mut child = Command::new("/usr/bin/env")
        .arg("-i")
        .arg(format!("HOME={}", home.display()))
        .args([
            "SHELL=/bin/sh",
            "PATH=/usr/bin:/bin",
            "/bin/sh",
            "-c",
            command,
        ])
        .stdin(Stdio::piped())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .unwrap();
    let (mut read_half, write_half) = channel.split();
    let mut stdin = child.stdin.take().unwrap();
    let input = runtime.clone();
    std::thread::spawn(move || {
        input.block_on(async {
            while let Some(msg) = read_half.wait().await {
                match msg {
                    ChannelMsg::Data { data } => {
                        if stdin.write_all(&data).is_err() {
                            break;
                        }
                    }
                    ChannelMsg::Eof => break,
                    _ => {}
                }
            }
        });
    });
    let copy = |mut from: Box<dyn Read + Send>, ext: Option<u32>| {
        let mut to =
            SyncIoBridge::new_with_handle(write_half.make_writer_ext(ext), runtime.clone());
        std::thread::spawn(move || {
            let _ = std::io::copy(&mut from, &mut to);
            let _ = to.flush();
        })
    };
    let out = copy(Box::new(child.stdout.take().unwrap()), None);
    let err = copy(Box::new(child.stderr.take().unwrap()), Some(1));
    let _ = out.join();
    let _ = err.join();
    let code = child.wait().unwrap().code().unwrap_or(255) as u32;
    runtime.block_on(async {
        let _ = handle.exit_status_request(id, code).await;
        let _ = handle.eof(id).await;
        let _ = handle.close(id).await;
    });
}

#[test]
fn provisions_and_opens_through_the_built_in_ssh() {
    amonhen_model::testing::isolate_from_user_settings();
    let tmp = tempfile::tempdir().unwrap();
    let repo_dir = tmp.path().join("repo");
    std::fs::create_dir(&repo_dir).unwrap();
    git(&repo_dir, &["init", "-q"]);
    git(&repo_dir, &["symbolic-ref", "HEAD", "refs/heads/main"]);
    git(&repo_dir, &["commit", "-q", "--allow-empty", "-m", "first"]);
    git(
        &repo_dir,
        &["commit", "-q", "--allow-empty", "-m", "second"],
    );
    let home = tmp.path().join("home");
    std::fs::create_dir(&home).unwrap();

    // SSH サーバーの鍵と、利用者の鍵。
    let host_key = tmp.path().join("host_key");
    let user_key = tmp.path().join("user_key");
    keygen(&host_key);
    keygen(&user_key);
    let user_public = russh::keys::load_secret_key(&user_key, None)
        .unwrap()
        .public_key()
        .clone();
    let server = TestServer {
        home: home.clone(),
        user: user_public,
    };
    let config = Arc::new(server::Config {
        keys: vec![russh::keys::load_secret_key(&host_key, None).unwrap()],
        auth_rejection_time: std::time::Duration::from_millis(10),
        ..Default::default()
    });
    let runtime = tokio::runtime::Runtime::new().unwrap();
    let port = runtime.block_on(async {
        let socket = tokio::net::TcpListener::bind(("127.0.0.1", 0))
            .await
            .unwrap();
        let port = socket.local_addr().unwrap().port();
        let mut server = server;
        tokio::spawn(async move {
            let _ = server.run_on_socket(config, &socket).await;
        });
        port
    });

    // 送り込むエンジン。手元の OS 向けに、テストで作ったものを置く。
    let bundled = tmp.path().join("engines");
    std::fs::create_dir(&bundled).unwrap();
    std::fs::copy(
        env!("CARGO_BIN_EXE_amonhend"),
        bundled.join(format!("amonhen-{}", ssh::local_platform())),
    )
    .unwrap();
    let daemons = ssh::Daemons {
        dir: bundled,
        local: None,
        remote_engine: None,
        push: Some(true),
    };
    let target =
        ssh::Target::parse(&format!("ssh://me@127.0.0.1:{port}{}", repo_dir.display())).unwrap();
    let known_hosts = tmp.path().join("known_hosts");
    let native = NativeSsh::new(
        Auth::key_file(&user_key, None).unwrap(),
        known_hosts.clone(),
        "me".into(),
    )
    .unwrap();

    // 知らない SSH 先にはつながず、指紋を伝える。
    let err = ssh::connect_with(&native, &target, &daemons, &Default::default())
        .err()
        .expect("an unknown host is refused")
        .to_string();
    assert!(err.contains("SHA256:"), "{err}");
    // 覚えたらつながる。エンジンを送り、History を読む。
    let fingerprint = native.trust_host(&target).unwrap();
    assert!(err.contains(&fingerprint), "{err} / {fingerprint}");
    let conn = ssh::connect_with(&native, &target, &daemons, &Default::default()).unwrap();
    let engine = conn.remote_engine().unwrap_or_default();
    assert!(engine.contains("sent now"), "{engine}");
    let repo = Repository::new(RemoteBackend::connect(conn).unwrap());
    assert_eq!(repo.load_history().unwrap().graph.len(), 2);

    // 2 回目は置いてあるものを使う。使い回しの接続の上で、もう 1 つつなぐ。
    let again = ssh::connect_with(&native, &target, &daemons, &Default::default()).unwrap();
    let engine = again.remote_engine().unwrap_or_default();
    assert!(!engine.contains("sent now"), "{engine}");
    let repo = Repository::new(RemoteBackend::connect(again).unwrap());
    assert_eq!(repo.load_history().unwrap().graph.len(), 2);
}
