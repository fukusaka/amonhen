//! `amonhend` を子プロセスとして起動してつなぐ（SSH の代わりに手元で起動するだけで、通信は同じ）。
//! 偽の ssh や daemon の停止に sh を使うので、Unix だけで動かす。
#![allow(clippy::disallowed_methods)] // テストの git などはそのまま起動する
#![cfg(unix)]

use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::mpsc;
use std::time::Duration;

use amonhen_core::Repository;
use amonhen_remote::{Connection, Notification, RemoteBackend};

/// 起動した daemon。試験が途中で失敗しても止める（残ると試験の出力を握ったままになり、`cargo test` の出力を
/// 読むものが終わらない）。
struct Daemon(std::process::Child);

impl Drop for Daemon {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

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
    // daemon が動かす git は利用者の global の設定を読む。そこでコミットに署名すると、並べて走らせたときに gpg が
    // 失敗することがある。
    if args.first() == Some(&"init") {
        for key in ["commit.gpgsign", "tag.gpgsign"] {
            git(dir, &["config", key, "false"]);
        }
    }
}

#[test]
fn talks_to_the_daemon_process_and_hears_about_changes() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path();
    git(dir, &["init", "-q"]);
    git(dir, &["symbolic-ref", "HEAD", "refs/heads/main"]);
    git(dir, &["commit", "-q", "--allow-empty", "-m", "first"]);

    let conn = Connection::spawn(
        env!("CARGO_BIN_EXE_amonhend"),
        &["--stdio".to_owned(), dir.display().to_string()],
    )
    .unwrap();
    let (tx, rx) = mpsc::channel();
    conn.on_notification(move |n| {
        let _ = tx.send(n);
    });
    let repo = Repository::new(RemoteBackend::connect(conn).unwrap());
    assert_eq!(repo.load_history().unwrap().graph.len(), 1);

    // daemon の側でリポジトリが変わると知らせが来る。
    git(dir, &["commit", "-q", "--allow-empty", "-m", "second"]);
    let Notification::Changed(bits) = rx
        .recv_timeout(Duration::from_secs(10))
        .expect("変化の知らせが来ない");
    assert_ne!(bits, 0);
    assert_eq!(repo.load_history().unwrap().graph.len(), 2);
}

/// パスなしの `--stdio` は、その機械の設定（`git config --global`）・git の版・プログラムを扱う。
#[test]
fn serves_the_machine_settings_without_a_repository() {
    use amonhen_core::command::Command;

    amonhen_model::testing::isolate_from_user_settings();
    let tmp = tempfile::tempdir().unwrap();
    let data = tmp.path().join("data");
    let home = tmp.path().join("home");
    std::fs::create_dir(&home).unwrap();
    let global = home.join(".gitconfig");
    // 設定のリポジトリはデータの置き場所（XDG_DATA_HOME）に作られ、global の設定はこのテストの HOME に書く
    // （GIT_CONFIG_GLOBAL は git 2.32 からなので使わない）。
    let conn = Connection::spawn(
        "sh",
        &[
            "-c".to_owned(),
            r#"HOME="$1" XDG_DATA_HOME="$2" GIT_CONFIG_NOSYSTEM=1 exec "$0" --stdio"#.to_owned(),
            env!("CARGO_BIN_EXE_amonhend").to_owned(),
            home.display().to_string(),
            data.display().to_string(),
        ],
    )
    .unwrap();
    let repo = Repository::new(RemoteBackend::connect(conn).unwrap());

    let set = repo
        .run(Command::ConfigSet {
            key: "user.name".to_owned(),
            value: Some("Ada".to_owned()),
            scope: Some("global".to_owned()),
            values: None,
        })
        .unwrap();
    assert!(set.ok, "{set:?}");
    // いくつも値を持てる設定も、daemon 越しに書ける。
    let all = repo
        .run(Command::ConfigSet {
            key: "remote.x.fetch".to_owned(),
            value: None,
            scope: Some("global".to_owned()),
            values: Some(vec!["a".to_owned(), "b".to_owned()]),
        })
        .unwrap();
    assert!(all.ok, "{all:?}");
    assert!(data.join("amonhen/settings-repo/.git").is_dir());
    assert!(
        std::fs::read_to_string(&global)
            .unwrap()
            .contains("name = Ada")
    );

    let list = repo.run(Command::ConfigList).unwrap();
    let entries = list.info.unwrap()["entries"].to_string();
    assert!(
        entries.contains("\"user.name\"") && entries.contains("\"Ada\""),
        "{entries}"
    );

    let version = repo.run(Command::GitVersion).unwrap();
    assert!(version.info.unwrap()["version"].is_string());

    let programs = repo
        .run(Command::Programs {
            name: "git".to_owned(),
        })
        .unwrap();
    assert!(
        !programs.info.unwrap()["programs"]
            .as_array()
            .unwrap()
            .is_empty()
    );
}

#[test]
fn reports_progress_and_the_reason_when_the_daemon_goes_away() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path();
    git(dir, &["init", "-q"]);
    git(dir, &["symbolic-ref", "HEAD", "refs/heads/main"]);
    git(dir, &["commit", "-q", "--allow-empty", "-m", "first"]);

    // 印のファイルができたら daemon を止める（ネットワークが切れた代わり）。時間で止めると、混んだ機械では最初の
    // 読み込みが済む前に止まる。テストが途中で落ちても待ち続けないよう、30 秒で諦める。
    let stop = tmp.path().join("stop");
    let conn = Connection::spawn(
        "sh",
        &[
            "-c".to_owned(),
            r#"(i=0; until [ -e "$2" ] || [ $i -ge 600 ]; do sleep 0.05; i=$((i+1)); done; echo 'gone' >&2; kill $$) & exec "$0" --stdio "$1""#
                .to_owned(),
            env!("CARGO_BIN_EXE_amonhend").to_owned(),
            dir.display().to_string(),
            stop.display().to_string(),
        ],
    )
    .unwrap();
    let repo = Repository::new(RemoteBackend::connect(conn).unwrap());
    assert_eq!(repo.load_history().unwrap().graph.len(), 1);
    let state = repo.connection_state().unwrap();
    assert!(state.received > 0 && state.closed.is_none());
    std::fs::write(&stop, "").unwrap();

    let deadline = std::time::Instant::now() + Duration::from_secs(10);
    let reason = loop {
        if let Some(r) = repo.connection_state().unwrap().closed {
            break r;
        }
        assert!(
            std::time::Instant::now() < deadline,
            "切れたことに気づかない"
        );
        std::thread::sleep(Duration::from_millis(50));
    };
    assert!(reason.contains("gone"), "{reason}");
    assert!(repo.load_status().is_err());
}

#[test]
fn refuses_a_missing_repository() {
    let conn = Connection::spawn(
        env!("CARGO_BIN_EXE_amonhend"),
        &["--stdio".to_owned(), "/nonexistent/repo".to_owned()],
    )
    .unwrap();
    assert!(RemoteBackend::connect(conn).is_err());
}

/// SSH の代わりに、送られたコマンドを手元で（偽の HOME で）実行するスクリプト。
fn fake_ssh(dir: &Path, home: &Path) -> std::path::PathBuf {
    amonhen_model::testing::isolate_from_user_settings();
    let script = dir.join("fake-ssh");
    std::fs::write(
        &script,
        format!(
            r#"#!/bin/sh
while [ $# -gt 0 ]; do
    case "$1" in
        -T) shift ;;
        -o|-p) shift 2 ;;
        *) break ;;
    esac
done
shift
# 手元の daemon が ssh に渡した環境（つないだ FE のもの）を残す。
echo "${{GIT_AMONHEN_TEST:-}}" >> '{1}/ssh-env.log'
# SSH 先の環境は手元から引き継がない（手元に入れた amonhen を SSH 先のものと見なさない）。sshd と同じく、
# 利用者のログインシェル（`login-shell` に書いたもの。なければ sh）で実行する。
shell=$(cat '{1}/login-shell' 2>/dev/null || echo /bin/sh)
exec env -i HOME='{0}' SHELL="$shell" PATH='{0}/bin:/usr/bin:/bin' "$shell" -c "$*"
"#,
            home.display(),
            dir.display()
        ),
    )
    .unwrap();
    use std::os::unix::fs::PermissionsExt;
    std::fs::set_permissions(&script, std::fs::Permissions::from_mode(0o755)).unwrap();
    script
}

/// SSH 先のエンジンの置き場所（`~/.local/share/amonhen/engine`）にあるもの。
fn engines(home: &Path) -> Vec<String> {
    let mut names: Vec<String> = std::fs::read_dir(home.join(".local/share/amonhen/engine"))
        .map(|d| {
            d.map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
                .collect()
        })
        .unwrap_or_default();
    names.sort();
    names
}

fn touch_old(path: &Path) {
    let ok = Command::new("touch")
        .args(["-t", "202001010000"])
        .arg(path)
        .status()
        .unwrap()
        .success();
    assert!(ok);
}

#[cfg(unix)]
#[test]
fn provisions_the_engine_on_ssh_hosts() {
    use amonhen_remote::ssh;
    let tmp = tempfile::tempdir().unwrap();
    let repo_dir = tmp.path().join("repo");
    std::fs::create_dir(&repo_dir).unwrap();
    git(&repo_dir, &["init", "-q"]);
    git(&repo_dir, &["symbolic-ref", "HEAD", "refs/heads/main"]);
    git(&repo_dir, &["commit", "-q", "--allow-empty", "-m", "first"]);
    let home = tmp.path().join("home");
    std::fs::create_dir(&home).unwrap();
    let ssh_program = fake_ssh(tmp.path(), &home);
    let ssh_program = ssh_program.to_str().unwrap();
    // 送り込むエンジンの置き場所。手元の OS 向けに、テストで作ったものを置く。
    let bundled = tmp.path().join("engines");
    std::fs::create_dir(&bundled).unwrap();
    std::fs::copy(
        env!("CARGO_BIN_EXE_amonhend"),
        bundled.join(format!("amonhen-{}", ssh::local_platform())),
    )
    .unwrap();
    let daemons = ssh::Daemons {
        dir: bundled.clone(),
        local: None,
        remote_engine: None,
        push: None,
    };
    let target = ssh::Target::parse(&format!("ssh://dev{}", repo_dir.display())).unwrap();
    let open_with =
        |daemons: &ssh::Daemons, options: &ssh::HostOptions| -> amonhen_model::Result<String> {
            let conn = ssh::connect(ssh_program, &target, daemons, options)?;
            let engine = conn.remote_engine().unwrap_or_default();
            let repo = Repository::new(RemoteBackend::connect(conn)?);
            assert_eq!(repo.load_history()?.graph.len(), 1);
            Ok(engine)
        };
    let open = |daemons: &ssh::Daemons| open_with(daemons, &Default::default());

    // 1 回目: 送ってよいかを決めていなければ、送らずに承認を求める。
    let err = open(&daemons).unwrap_err().to_string();
    let consent = ssh::EngineConsent::find(&err).expect(&err);
    assert_eq!(consent.host, "dev");
    assert!(!consent.update && consent.size > 0, "{consent:?}");
    assert!(engines(&home).is_empty());
    // 違うものへの承認では送らない。
    let wrong = ssh::HostOptions {
        send_engine: Some("0000000000000000".into()),
        ..Default::default()
    };
    assert!(
        ssh::EngineConsent::find(&open_with(&daemons, &wrong).unwrap_err().to_string()).is_some()
    );
    // 承認したら送る。置いたら中身を確かめる。
    let approved = ssh::HostOptions {
        send_engine: Some(consent.hash.clone()),
        ..Default::default()
    };
    let engine = open_with(&daemons, &approved).unwrap();
    assert!(engine.contains("sent now"), "{engine}");
    let sent = engines(&home);
    assert_eq!(sent.len(), 1, "{sent:?}");
    let binary = home
        .join(".local/share/amonhen/engine")
        .join(&sent[0])
        .join("amonhen");
    let first = std::fs::metadata(&binary).unwrap().modified().unwrap();
    // 送ったエンジンのビルドの指紋も置く。
    assert_eq!(
        std::fs::read_to_string(binary.with_file_name("build")).unwrap(),
        amonhen_remote::BUILD_ID
    );

    // ほかのマシンが最近送った版・30 日使われていない版・前の置き場所の古い daemon・書きかけを置いておく。
    let root = home.join(".local/share/amonhen/engine");
    for name in ["0000000000000000", "1111111111111111"] {
        std::fs::create_dir_all(root.join(name)).unwrap();
        std::fs::write(root.join(name).join("amonhen"), b"").unwrap();
        std::fs::write(root.join(name).join("used"), b"").unwrap();
    }
    touch_old(&root.join("1111111111111111/used"));
    let stale_tmp = root.join(&sent[0]).join("amonhen.tmp.43");
    std::fs::write(&stale_tmp, b"").unwrap();
    touch_old(&stale_tmp);
    let legacy = home.join(".cache/amonhen/amonhend-2222222222222222");
    std::fs::create_dir_all(legacy.parent().unwrap()).unwrap();
    std::fs::write(&legacy, b"").unwrap();
    touch_old(&legacy);

    // 2 回目: 送らずに、置いてあるものを使う。最近使われたほかの版は残し、使われていないものだけを片付ける。
    let engine = open(&daemons).unwrap();
    assert!(engine.contains("sent earlier"), "{engine}");
    assert_eq!(
        std::fs::metadata(&binary).unwrap().modified().unwrap(),
        first
    );
    assert_eq!(
        engines(&home),
        ["0000000000000000".to_owned(), sent[0].clone()]
    );
    assert!(!stale_tmp.exists() && !legacy.exists());

    // 手元に送れるエンジンがなくても（別のビルドのものだけ）、SSH 先にこのビルドのものがあれば、それを使う。
    let elsewhere = tmp.path().join("other-engines");
    std::fs::create_dir(&elsewhere).unwrap();
    std::fs::write(
        elsewhere.join(format!("amonhen-{}", ssh::local_platform())),
        b"amonhen-build=0000000000000000;",
    )
    .unwrap();
    let other_build = ssh::Daemons {
        dir: elsewhere,
        local: None,
        remote_engine: None,
        push: None,
    };
    let engine = open(&other_build).unwrap();
    assert!(
        engine.contains("sent earlier") && engine.contains(&sent[0]),
        "{engine}"
    );
    // Feature リストも、送ったエンジン自身に聞いて置いてある。
    assert_eq!(
        std::fs::read_to_string(binary.with_file_name("features"))
            .unwrap()
            .trim(),
        amonhen_remote::features::line()
    );
    // SSH 先にもなければ、別のビルドだと断る（送らない）。
    std::fs::remove_file(binary.with_file_name("build")).unwrap();
    std::fs::remove_file(binary.with_file_name("features")).unwrap();
    let err = open(&other_build).unwrap_err().to_string();
    assert!(err.contains("different build"), "{err}");
    // 前の版が置いた（指紋の記録がない）このビルドのものは、中身のハッシュで見つけて、指紋を記録し直す。
    open(&daemons).unwrap();
    assert_eq!(
        std::fs::read_to_string(binary.with_file_name("build")).unwrap(),
        amonhen_remote::BUILD_ID
    );

    // SSH 先の PATH に同じビルドの amonhen があれば、それを使う。
    let bin = home.join("bin");
    std::fs::create_dir(&bin).unwrap();
    std::fs::copy(env!("CARGO_BIN_EXE_amonhend"), bin.join("amonhen")).unwrap();
    let engine = open(&daemons).unwrap();
    assert!(
        engine.contains("installed on the SSH host") && engine.contains("/bin/amonhen"),
        "{engine}"
    );
    std::fs::remove_dir_all(&bin).unwrap();

    // 別のビルドでも、要る Feature がそろっていれば、送らずにそれを使う。使った印も新しくする。
    let older = root.join("2222222222222222");
    std::fs::rename(root.join(&sent[0]), &older).unwrap();
    std::fs::write(older.join("build"), "0000000000000000").unwrap();
    let features = amonhen_remote::features::own().join(" ");
    std::fs::write(older.join("features"), format!("0.4.9 {features}")).unwrap();
    let engine = open(&daemons).unwrap();
    assert!(
        engine.contains("2222222222222222") && engine.contains("version 0.4.9"),
        "{engine}"
    );
    assert_eq!(
        std::fs::read_to_string(older.join("build")).unwrap(),
        "0000000000000000"
    );
    // 要る Feature が欠けているか、Feature リストのない版だけなら、入れ替えとして承認を求める。聞かずに送ると決めて
    // あれば（`push`）、聞かない。
    std::fs::write(
        older.join("features"),
        format!("0.4.9 {}", features.replace(" Refs ", " ")),
    )
    .unwrap();
    let err = open(&daemons).unwrap_err().to_string();
    assert!(ssh::EngineConsent::find(&err).expect(&err).update);
    std::fs::remove_file(older.join("features")).unwrap();
    let err = open(&daemons).unwrap_err().to_string();
    assert!(ssh::EngineConsent::find(&err).expect(&err).update);
    let always = ssh::HostOptions {
        push: Some(true),
        ..Default::default()
    };
    let engine = open_with(&daemons, &always).unwrap();
    assert!(engine.contains("sent now"), "{engine}");

    // 送り込みを止めていて、使えるものがなければ、理由を返す（聞かない）。
    std::fs::remove_dir_all(&root).unwrap();
    let no_push = ssh::Daemons {
        dir: bundled,
        local: None,
        remote_engine: None,
        push: Some(false),
    };
    let err = open_with(&no_push, &approved).unwrap_err().to_string();
    assert!(err.contains("No usable engine"), "{err}");
    assert!(engines(&home).is_empty());
}

/// 共有の daemon（`--serve`）: 2 つの相手が同じリポジトリを開くと、どちらにも変化の知らせが来る。開けない
/// パスは理由を返す。
/// 共有の daemon は、つないだ FE の環境で git を動かし、つないだまま送り直した環境にも替える（コミットのフックで
/// 確かめる。daemon 自身は GIT_AMONHEN_TEST を持たない）。
#[cfg(unix)]
#[test]
fn runs_git_with_the_client_environment_and_its_updates() {
    use amonhen_model::process::ClientEnv;
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path().join("repo");
    std::fs::create_dir(&dir).unwrap();
    git(&dir, &["init", "-q"]);
    git(&dir, &["symbolic-ref", "HEAD", "refs/heads/main"]);
    git(&dir, &["config", "user.name", "a"]);
    git(&dir, &["config", "user.email", "a@example.com"]);
    git(&dir, &["config", "commit.gpgsign", "false"]);
    git(&dir, &["commit", "-q", "--allow-empty", "-m", "first"]);
    let log = tmp.path().join("hook.log");
    let hook = dir.join(".git/hooks/pre-commit");
    std::fs::write(
        &hook,
        format!(
            "#!/bin/sh\necho \"$GIT_AMONHEN_TEST\" >> '{}'\n",
            log.display()
        ),
    )
    .unwrap();
    use std::os::unix::fs::PermissionsExt;
    std::fs::set_permissions(&hook, std::fs::Permissions::from_mode(0o755)).unwrap();
    let socket = tmp.path().join("d.sock");
    let home = tmp.path().join("home");
    std::fs::create_dir(&home).unwrap();
    let _daemon = Daemon(
        Command::new(env!("CARGO_BIN_EXE_amonhend"))
            .env("AMONHEN_LANG", "en")
            .env_remove("GIT_AMONHEN_TEST")
            .arg("--serve")
            .arg(&socket)
            .env("HOME", &home)
            .spawn()
            .unwrap(),
    );
    let env = |value: &str| {
        ClientEnv::from_vars([
            ("PATH".to_owned(), std::env::var("PATH").unwrap_or_default()),
            ("GIT_AMONHEN_TEST".to_owned(), value.to_owned()),
        ])
    };
    let started = std::time::Instant::now();
    let stream = loop {
        match std::os::unix::net::UnixStream::connect(&socket) {
            Ok(s) => break s,
            Err(_) if started.elapsed() < Duration::from_secs(5) => {
                std::thread::sleep(Duration::from_millis(20))
            }
            Err(e) => panic!("つなげない: {e}"),
        }
    };
    let mut writer = stream.try_clone().unwrap();
    let path = dir.display().to_string();
    amonhen_remote::local::write_preamble(
        &mut writer,
        &amonhen_remote::local::opening(&path, &env("first")),
    )
    .unwrap();
    let conn = Connection::new(stream, std::io::BufWriter::new(writer));
    conn.mark_local();
    let repo = Repository::new(RemoteBackend::connect(conn.clone()).unwrap());
    let commit = |name: &str| {
        std::fs::write(dir.join(name), "x\n").unwrap();
        repo.stage(&[name]).unwrap();
        repo.commit(name, false).unwrap();
    };
    commit("one.txt");
    let _: () = conn
        .call(&amonhen_remote::wire::Request::Environment(
            env("second").encode(),
        ))
        .unwrap();
    commit("two.txt");
    assert_eq!(std::fs::read_to_string(&log).unwrap(), "first\nsecond\n");
}

/// 新しい版に交代するよう頼まれた daemon は、待つところをすぐ空け、つないでいる相手には答え続け、離れたら終わる。
/// 同じ場所で待ち始めた新しい daemon のソケットには触らない。
#[cfg(unix)]
#[test]
fn retires_when_asked_and_keeps_serving_its_clients() {
    use amonhen_remote::{endpoint, frame, local};
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path().join("repo");
    std::fs::create_dir(&dir).unwrap();
    git(&dir, &["init", "-q"]);
    git(&dir, &["symbolic-ref", "HEAD", "refs/heads/main"]);
    git(&dir, &["commit", "-q", "--allow-empty", "-m", "first"]);
    let socket = tmp.path().join("d.sock").display().to_string();
    let home = tmp.path().join("home");
    std::fs::create_dir(&home).unwrap();
    let serve = || {
        Daemon(
            Command::new(env!("CARGO_BIN_EXE_amonhend"))
                .env("AMONHEN_LANG", "en")
                .arg("--serve")
                .arg(&socket)
                .env("HOME", &home)
                .spawn()
                .unwrap(),
        )
    };
    let wait = |what: &str, done: &mut dyn FnMut() -> bool| {
        let started = std::time::Instant::now();
        while !done() {
            assert!(started.elapsed() < Duration::from_secs(5), "{what}");
            std::thread::sleep(Duration::from_millis(20));
        }
    };
    let ask = |duplex: &mut endpoint::Duplex, command: &str| {
        let text = format!("{}{command}", local::CONTROL);
        local::write_preamble(&mut duplex.writer, &text).unwrap();
        let answer = frame::read(&mut duplex.reader).unwrap().unwrap();
        assert_eq!(answer.kind, frame::Kind::Ok);
        String::from_utf8(answer.payload).unwrap()
    };

    let mut old = serve();
    wait("the daemon starts", &mut || {
        endpoint::connect(&socket).is_ok()
    });
    // 場所を確かめるだけの接続は、様子の数に入らない。
    let probe = endpoint::connect(&socket).unwrap();
    let mut asked = endpoint::connect(&socket).unwrap();
    ask(&mut asked, local::AGREE);
    let connections = || {
        let status = ask(&mut endpoint::connect(&socket).unwrap(), "status");
        serde_json::from_str::<serde_json::Value>(&status).unwrap()["connections"].clone()
    };
    assert_eq!(connections(), 0);
    drop((probe, asked));
    // 版と Feature リストを聞いたつながりで、そのままリポジトリを開ける。
    let mut duplex = endpoint::connect(&socket).unwrap();
    let greeting: local::Greeting = serde_json::from_str(&ask(&mut duplex, local::AGREE)).unwrap();
    assert_eq!(greeting.build, amonhen_remote::BUILD_ID);
    local::write_preamble(&mut duplex.writer, &dir.display().to_string()).unwrap();
    let conn = Connection::new(duplex.reader, std::io::BufWriter::new(duplex.writer));
    conn.mark_local();
    let repo = Repository::new(RemoteBackend::connect(conn).unwrap());
    assert_eq!(repo.load_history().unwrap().graph.len(), 1);

    let mut other = endpoint::connect(&socket).unwrap();
    assert_eq!(ask(&mut other, local::RETIRE), "retiring");
    drop(other);
    assert!(endpoint::connect(&socket).is_err());
    let _new = serve();
    wait("the new daemon starts", &mut || {
        endpoint::connect(&socket).is_ok()
    });

    git(&dir, &["commit", "-q", "--allow-empty", "-m", "second"]);
    assert_eq!(repo.load_history().unwrap().graph.len(), 2);
    assert!(old.0.try_wait().unwrap().is_none());
    drop(repo);
    wait("the old daemon ends", &mut || {
        old.0.try_wait().unwrap().is_some()
    });
    assert!(endpoint::connect(&socket).is_ok());
}

#[test]
fn shares_one_daemon_between_clients() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path().join("repo");
    std::fs::create_dir(&dir).unwrap();
    git(&dir, &["init", "-q"]);
    git(&dir, &["symbolic-ref", "HEAD", "refs/heads/main"]);
    // daemon が起動する git でもコミットできるように（CI には全体の設定がない）。
    git(&dir, &["config", "user.name", "a"]);
    git(&dir, &["config", "user.email", "a@example.com"]);
    git(&dir, &["commit", "-q", "--allow-empty", "-m", "first"]);
    // ソケットのパスは短くする（macOS は 104 バイトまで）。
    let socket = tmp.path().join("d.sock");
    // History のキャッシュは試験の中に書かせる（手元のアプリのキャッシュに混ぜない）。
    let home = tmp.path().join("home");
    std::fs::create_dir(&home).unwrap();
    let _daemon = Daemon(
        Command::new(env!("CARGO_BIN_EXE_amonhend"))
            .env("AMONHEN_LANG", "en")
            .arg("--serve")
            .arg(&socket)
            .env("HOME", &home)
            .spawn()
            .unwrap(),
    );
    let connect = |path: &str| {
        let started = std::time::Instant::now();
        let stream = loop {
            match std::os::unix::net::UnixStream::connect(&socket) {
                Ok(s) => break s,
                Err(_) if started.elapsed() < Duration::from_secs(5) => {
                    std::thread::sleep(Duration::from_millis(20))
                }
                Err(e) => panic!("つなげない: {e}"),
            }
        };
        let mut writer = stream.try_clone().unwrap();
        amonhen_remote::local::write_preamble(&mut writer, path).unwrap();
        let conn = Connection::new(stream, std::io::BufWriter::new(writer));
        conn.mark_local();
        conn
    };
    let path = dir.display().to_string();
    let (a, b) = (connect(&path), connect(&path));
    let (tx, rx) = mpsc::channel();
    for (name, conn) in [("a", &a), ("b", &b)] {
        let tx = tx.clone();
        conn.on_notification(move |_| {
            let _ = tx.send(name);
        });
    }
    let ra = Repository::new(RemoteBackend::connect(a).unwrap());
    let rb = Repository::new(RemoteBackend::connect(b).unwrap());
    assert_eq!(ra.load_history().unwrap().graph.len(), 1);
    assert_eq!(rb.load_history().unwrap().graph.len(), 1);
    // History は daemon が 1 つだけ作ってファイルに書き、どちらもそれを読む。
    let caches = history_caches(&home);
    assert_eq!(caches.len(), 1, "{caches:?}");

    git(&dir, &["commit", "-q", "--allow-empty", "-m", "second"]);
    let mut heard = std::collections::HashSet::new();
    while heard.len() < 2 {
        heard.insert(
            rx.recv_timeout(Duration::from_secs(10))
                .expect("両方に知らせが来ない"),
        );
    }
    let h = rb.load_history().unwrap();
    assert_eq!(h.graph.len(), 2);
    // レイアウトは daemon が計算して渡したもので、手元で計算したものと同じ。
    assert!(h.layout.is_complete());
    let head = h
        .head
        .and_then(|id| h.graph.ids().iter().position(|i| *i == id))
        .map(|r| r as u32);
    let local = amonhen_core::graph::layout(&h.graph, head);
    assert_eq!(h.layout.nodes(), local.nodes());
    assert_eq!(h.layout.edges(), local.edges());

    // History の作り直しは daemon のコアで行い、同じ 1 つのキャッシュを書き直す。
    let before = ra.load_history().unwrap();
    let rebuilt = ra.rebuild_history().unwrap();
    assert_eq!(rebuilt.graph, before.graph);
    assert!(rebuilt.generation > before.generation);
    let caches = history_caches(&home);
    assert_eq!(caches.len(), 1, "{caches:?}");
    assert_eq!(rb.load_history().unwrap().graph.len(), 2);

    // 命令は daemon のコアで実行される（ブランチができる）。
    let reply =
        ra.run_json(r#"{"op":"createBranch","name":"topic","start":"main","checkout":false}"#);
    assert!(reply.contains(r#""ok":true"#), "{reply}");
    let out = Command::new("git")
        .args(["branch", "--list", "topic"])
        .current_dir(&dir)
        .output()
        .unwrap();
    assert!(String::from_utf8_lossy(&out.stdout).contains("topic"));

    // コミットは daemon のコアで行い、Undo の記録も daemon の側に書く（daemon のコアの Undo で戻せる）。
    std::fs::write(dir.join("c.txt"), "c\n").unwrap();
    rb.stage(&["c.txt"]).unwrap();
    rb.commit("from b", false).unwrap();
    let log = Command::new("git")
        .args(["log", "-1", "--format=%s"])
        .current_dir(&dir)
        .output()
        .unwrap();
    assert_eq!(String::from_utf8_lossy(&log.stdout).trim(), "from b");
    let peek = ra.run_json(r#"{"op":"undoPeek"}"#);
    assert!(
        peek.contains("Commit"),
        "a からも daemon の記録が見える: {peek}"
    );

    // 変更を捨てる操作も daemon のコアで行い、daemon の Undo で戻せる。
    std::fs::write(dir.join("c.txt"), "changed\n").unwrap();
    let status = rb.load_status().unwrap();
    let entry = status
        .status
        .entries
        .iter()
        .find(|e| e.path == "c.txt")
        .unwrap();
    let diff = rb
        .working_diff(entry, false, &amonhen_projection::FrontendProfile::MACOS)
        .unwrap();
    let removed_and_added: Vec<usize> = (0..diff.file.lines.len())
        .filter(|&r| {
            diff.file.lines[r].kind == amonhen_layout::DiffRow::ADDED
                || diff.file.lines[r].kind == amonhen_layout::DiffRow::REMOVED
        })
        .collect();
    rb.discard_rows(&diff, &removed_and_added).unwrap();
    assert_eq!(std::fs::read_to_string(dir.join("c.txt")).unwrap(), "c\n");
    let undo = ra.run_json(r#"{"op":"undo"}"#);
    assert!(undo.contains("Discard lines in c.txt"), "{undo}");
    assert_eq!(
        std::fs::read_to_string(dir.join("c.txt")).unwrap(),
        "changed\n"
    );
    git(&dir, &["checkout", "--", "c.txt"]);

    // daemon 越しの差分は、手元で計算したものと同じになる。
    std::fs::write(dir.join("a.txt"), "1\n2\n3\n").unwrap();
    std::fs::write(dir.join("b.txt"), "x\n").unwrap();
    git(&dir, &["add", "."]);
    git(&dir, &["commit", "-q", "-m", "files"]);
    let head = ra.load_history().unwrap().graph.ids()[0];
    let changes = ra.commit_changes(&head).unwrap();
    let remote = ra.stacked_diff(&changes).unwrap();
    let local = Repository::new(amonhen_backend_gix::GixBackend::open(&dir).unwrap())
        .stacked_diff(&changes)
        .unwrap();
    assert_eq!(remote.files.len(), 2);
    for ((rp, rd), (lp, ld)) in remote.files.iter().zip(&local.files) {
        assert_eq!(rp, lp);
        assert_eq!(rd.lines, ld.lines);
        assert_eq!(rd.new, ld.new);
    }
    // 「差分をすべて開く」は、daemon ができたファイルから少しずつ返す。
    let streamed = std::sync::Mutex::new(Vec::new());
    ra.pending_diffs_each(
        &changes,
        amonhen_core::diff::Whitespace::Exact,
        &|| false,
        &|i, d| streamed.lock().unwrap().push((i, d)),
    )
    .unwrap();
    let mut streamed = streamed.into_inner().unwrap();
    streamed.sort_by_key(|(i, _)| *i);
    assert_eq!(streamed.len(), 2);
    for ((i, sd), (_, ld)) in streamed.iter().zip(&local.files) {
        assert_eq!(sd.lines, ld.lines, "{i}");
        assert_eq!(sd.new, ld.new, "{i}");
    }
    // 取り消すと、daemon は答えを返さずに終わる（つながりはそのまま使える）。
    let cancelled = ra.pending_diffs_each(
        &changes,
        amonhen_core::diff::Whitespace::Exact,
        &|| true,
        &|_, _| {},
    );
    assert!(cancelled.is_err());
    assert_eq!(ra.stacked_diff(&changes).unwrap().files.len(), 2);

    // 開けないパスは、最初の要求に理由が返る。
    let bad = connect("/nonexistent-amonhen");
    let error = RemoteBackend::connect(bad)
        .err()
        .expect("開けないはず")
        .to_string();
    assert!(error.contains("Can’t open"), "{error}");

    // 2 つ目の daemon は、動いているものに任せてすぐ終わる。
    let second = Command::new(env!("CARGO_BIN_EXE_amonhend"))
        .env("AMONHEN_LANG", "en")
        .arg("--serve")
        .arg(&socket)
        .status()
        .unwrap();
    assert!(second.success());
}

/// `home` の下の History のキャッシュ（フォルダ 1 つが 1 つのキャッシュ）。
fn history_caches(home: &Path) -> Vec<PathBuf> {
    let mut caches: Vec<PathBuf> = walk(home)
        .into_iter()
        .filter_map(|p| {
            p.ancestors()
                .find(|a| {
                    a.file_name()
                        .is_some_and(|n| n.to_string_lossy().starts_with("history-"))
                })
                .map(Path::to_path_buf)
        })
        .collect();
    caches.sort();
    caches.dedup();
    caches
}

fn walk(dir: &Path) -> Vec<std::path::PathBuf> {
    let mut out = Vec::new();
    for entry in std::fs::read_dir(dir).into_iter().flatten().flatten() {
        let path = entry.path();
        if path.is_dir() {
            out.extend(walk(&path));
        } else {
            out.push(path);
        }
    }
    out
}

/// 共有の daemon が、パスなしの `ssh://host` で SSH 先のリポジトリではなくその機械の設定を開く（Settings > SSH Hosts）。
/// SSH 先ではエンジンがパスなしの `--stdio` で動き、global の設定を読み書きする。
#[test]
fn shared_daemon_opens_an_ssh_host_without_a_repository() {
    use amonhen_remote::ssh;
    let tmp = tempfile::tempdir().unwrap();
    let remote_home = tmp.path().join("remote-home");
    let local_home = tmp.path().join("local-home");
    std::fs::create_dir(&remote_home).unwrap();
    std::fs::create_dir(&local_home).unwrap();
    let ssh_program = fake_ssh(tmp.path(), &remote_home);
    let bundled = tmp.path().join("daemons");
    std::fs::create_dir(&bundled).unwrap();
    std::fs::copy(
        env!("CARGO_BIN_EXE_amonhend"),
        bundled.join(format!("amonhen-{}", ssh::local_platform())),
    )
    .unwrap();
    let socket = tmp.path().join("d.sock");
    let _daemon = Daemon(
        Command::new(env!("CARGO_BIN_EXE_amonhend"))
            .env("AMONHEN_LANG", "en")
            .arg("--serve")
            .arg(&socket)
            .env("HOME", &local_home)
            .env("AMONHEN_SSH", &ssh_program)
            .env("AMONHEN_ENGINES", &bundled)
            // 承認を聞く相手がいないので、聞かずに送る。
            .env("AMONHEN_PUSH", "1")
            .spawn()
            .unwrap(),
    );
    let started = std::time::Instant::now();
    let stream = loop {
        match std::os::unix::net::UnixStream::connect(&socket) {
            Ok(s) => break s,
            Err(_) if started.elapsed() < Duration::from_secs(5) => {
                std::thread::sleep(Duration::from_millis(20))
            }
            Err(e) => panic!("つなげない: {e}"),
        }
    };
    let mut writer = stream.try_clone().unwrap();
    let env = amonhen_model::process::ClientEnv::from_vars([(
        "GIT_AMONHEN_TEST".to_owned(),
        "from the client".to_owned(),
    )]);
    amonhen_remote::local::write_preamble(
        &mut writer,
        &amonhen_remote::local::opening("ssh://dev", &env),
    )
    .unwrap();
    let conn = Connection::new(stream, std::io::BufWriter::new(writer));
    conn.mark_local();
    let repo = Repository::new(RemoteBackend::connect(conn).unwrap());

    // SSH 先（偽の ssh の HOME）の global の設定に書かれ、設定のリポジトリはそのデータの置き場所にできる。
    let set = repo
        .run(amonhen_core::command::Command::ConfigSet {
            key: "user.name".to_owned(),
            value: Some("Ada".to_owned()),
            scope: Some("global".to_owned()),
            values: None,
        })
        .unwrap();
    assert!(set.ok, "{set:?}");
    assert!(
        std::fs::read_to_string(remote_home.join(".gitconfig"))
            .unwrap()
            .contains("name = Ada")
    );
    assert!(
        remote_home
            .join(".local/share/amonhen/settings-repo/.git")
            .is_dir()
    );
    assert_eq!(engines(&remote_home).len(), 1);
    let programs = repo
        .run(amonhen_core::command::Command::Programs {
            name: "git".to_owned(),
        })
        .unwrap();
    assert!(
        !programs.info.unwrap()["programs"]
            .as_array()
            .unwrap()
            .is_empty()
    );
    // フォルダの中身も SSH 先のもの（`~` は SSH 先のホーム）。
    let listed = repo
        .run(amonhen_core::command::Command::ListDirectory {
            path: "~/.local/share".to_owned(),
        })
        .unwrap()
        .info
        .unwrap();
    assert_eq!(
        listed["path"],
        remote_home.join(".local/share").display().to_string(),
        "{listed}"
    );
    assert!(
        listed["entries"]
            .as_array()
            .unwrap()
            .iter()
            .any(|e| e["name"] == "amonhen" && e["kind"] == "folder"),
        "{listed}"
    );
}

/// SSH 先ごとの選択（エンジンと起動のしかた）は、開くときの最初の文に乗って daemon に届き、エンジンの起動に使われる。
/// SSH 先で使う git は、SSH 先の Amon Hen の設定にある。
#[test]
fn shared_daemon_uses_the_host_options_it_is_given() {
    use amonhen_remote::ssh::{self, HostOptions};
    let tmp = tempfile::tempdir().unwrap();
    let remote_home = tmp.path().join("remote-home");
    let local_home = tmp.path().join("local-home");
    std::fs::create_dir(&remote_home).unwrap();
    std::fs::create_dir(&local_home).unwrap();
    let ssh_program = fake_ssh(tmp.path(), &remote_home);
    let bundled = tmp.path().join("daemons");
    std::fs::create_dir(&bundled).unwrap();
    std::fs::copy(
        env!("CARGO_BIN_EXE_amonhend"),
        bundled.join(format!("amonhen-{}", ssh::local_platform())),
    )
    .unwrap();
    let socket = tmp.path().join("d.sock");
    let _daemon = Daemon(
        Command::new(env!("CARGO_BIN_EXE_amonhend"))
            .env("AMONHEN_LANG", "en")
            .arg("--serve")
            .arg(&socket)
            .env("HOME", &local_home)
            .env("AMONHEN_SSH", &ssh_program)
            .env("AMONHEN_ENGINES", &bundled)
            .spawn()
            .unwrap(),
    );
    let connect = |location: &str, options: &HostOptions| {
        let started = std::time::Instant::now();
        let stream = loop {
            match std::os::unix::net::UnixStream::connect(&socket) {
                Ok(s) => break s,
                Err(_) if started.elapsed() < Duration::from_secs(5) => {
                    std::thread::sleep(Duration::from_millis(20))
                }
                Err(e) => panic!("つなげない: {e}"),
            }
        };
        let mut writer = stream.try_clone().unwrap();
        amonhen_remote::local::write_preamble(
            &mut writer,
            &amonhen_remote::local::opening_with(
                location,
                &amonhen_model::process::ClientEnv::default(),
                options,
            ),
        )
        .unwrap();
        let conn = Connection::new(stream, std::io::BufWriter::new(writer));
        conn.mark_local();
        RemoteBackend::connect(conn)
    };

    // SSH 先で使う git は、SSH 先の Amon Hen の設定に書き、同じつながりの次の操作から使われる（選んだ git が
    // 動いた印を残す）。
    let used = tmp.path().join("git-used");
    let wrapper = tmp.path().join("my-git");
    std::fs::write(
        &wrapper,
        format!(
            "#!/bin/sh\necho used >> '{}'\nexec git \"$@\"\n",
            used.display()
        ),
    )
    .unwrap();
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&wrapper, std::fs::Permissions::from_mode(0o755)).unwrap();
    }
    // 送ってよいかを決めていなければ、daemon も送らずに承認を求める。承認（`sendEngine`）を添えれば送る。
    let err = connect("ssh://dev", &HostOptions::default())
        .err()
        .unwrap()
        .to_string();
    let consent = ssh::EngineConsent::find(&err).expect(&err);
    let approved = HostOptions {
        send_engine: Some(consent.hash),
        ..Default::default()
    };
    let repo = Repository::new(connect("ssh://dev", &approved).unwrap());
    let set = |git: Option<&std::path::Path>| {
        repo.run(amonhen_core::command::Command::SetMachineGit {
            git: git.map(|g| g.display().to_string()),
        })
        .unwrap();
    };
    let machine_git = || {
        repo.run(amonhen_core::command::Command::MachineGit)
            .unwrap()
            .info
            .unwrap()
    };
    let git_version = || {
        repo.run(amonhen_core::command::Command::GitVersion)
            .unwrap()
            .info
            .unwrap()["version"]
            .clone()
    };
    set(Some(&wrapper));
    let settings = remote_home.join(".config/amonhen/settings.json");
    assert!(
        std::fs::read_to_string(&settings)
            .unwrap()
            .contains(&*wrapper.display().to_string()),
        "SSH 先の設定に書かれていない"
    );
    assert_eq!(machine_git()["source"], "settings");
    assert!(git_version().is_string());
    assert!(used.exists(), "選んだ git が使われていない");

    // 動かない git を選んでも、つながりはそのままで、理由が読め、git の版は読めない。PATH の git に戻せる。
    set(Some(std::path::Path::new("/nonexistent/git")));
    let info = machine_git();
    assert!(
        info["problem"]
            .as_str()
            .unwrap()
            .contains("/nonexistent/git"),
        "{info}"
    );
    assert!(git_version().is_null());
    set(None);
    assert_eq!(machine_git()["source"], "path");
    assert!(git_version().is_string());

    // 選んだ git がなく、設定のリポジトリもまだないときも、エンジンは起動する（選び直せる）。
    std::fs::write(&settings, r#"{"git": "/nonexistent/git"}"#).unwrap();
    std::fs::remove_dir_all(remote_home.join(".local/share/amonhen/settings-repo")).unwrap();
    let fresh = Repository::new(
        connect(
            "ssh://dev",
            &HostOptions {
                engine: Some("sent".into()),
                ..Default::default()
            },
        )
        .unwrap(),
    );
    let info = fresh
        .run(amonhen_core::command::Command::MachineGit)
        .unwrap()
        .info
        .unwrap();
    assert_eq!(info["chosen"], "/nonexistent/git", "{info}");
    fresh
        .run(amonhen_core::command::Command::SetMachineGit { git: None })
        .unwrap();

    // ログインシェル経由なら、SSH 先のログインシェルが読むファイル（sh は ~/.profile）の変数がエンジンに届く。
    // そこで何かを表示しても、通信は壊れない。
    std::fs::write(
        remote_home.join(".profile"),
        "echo 'hello from the profile'\nexport PROFILE_ONLY_VAR=from-profile\n",
    )
    .unwrap();
    let has_profile_var_on = |url: &str, options: &HostOptions| {
        let repo = Repository::new(connect(url, options).unwrap());
        let env = repo
            .run(amonhen_core::command::Command::ProcessEnvironment)
            .unwrap();
        env.info.unwrap()["vars"]
            .as_array()
            .unwrap()
            .iter()
            .any(|v| v["name"] == "PROFILE_ONLY_VAR" && v["value"] == "from-profile")
    };
    let has_profile_var = |options: &HostOptions| has_profile_var_on("ssh://dev", options);
    assert!(has_profile_var(&HostOptions {
        login_shell: Some(true),
        ..Default::default()
    }));
    assert!(!has_profile_var(&HostOptions {
        push: Some(true),
        ..Default::default()
    }));

    // 利用者のログインシェルが sh でなくても（sshd は送った文をそれに渡す）つながる。ログインシェル経由なら、
    // そのシェルがログインのときに読むファイルの変数が届き、そこでの表示は通信に混ざらない。
    std::fs::write(
        remote_home.join(".zprofile"),
        "echo 'hello from zsh'\nexport PROFILE_ONLY_VAR=from-profile\n",
    )
    .unwrap();
    // ~/.tcshrc・~/.cshrc は ssh で実行するたびに読む（そこで表示すると scp も壊れる）ので、表示しない。
    for rc in [".tcshrc", ".cshrc"] {
        std::fs::write(remote_home.join(rc), "set from_the_rc = 1\n").unwrap();
    }
    std::fs::write(
        remote_home.join(".login"),
        "echo 'hello from the login'\nsetenv PROFILE_ONLY_VAR from-profile\n",
    )
    .unwrap();
    let fish_config = remote_home.join(".config/fish");
    std::fs::create_dir_all(&fish_config).unwrap();
    std::fs::write(
        fish_config.join("config.fish"),
        "if status is-login\n    echo 'hello from fish'\n    set -gx PROFILE_ONLY_VAR from-profile\nend\n",
    )
    .unwrap();
    for shell in [
        "/bin/zsh",
        "/bin/bash",
        "/bin/tcsh",
        "/bin/csh",
        "/usr/bin/fish",
        "/opt/homebrew/bin/fish",
        "/usr/local/bin/fish",
    ] {
        if !Path::new(shell).exists() {
            continue;
        }
        std::fs::write(tmp.path().join("login-shell"), shell).unwrap();
        // 共有の daemon は SSH 先と選択ごとのつながりを使い回すので、シェルごとに別の SSH 先として開く。
        let url = format!("ssh://{}", shell.rsplit('/').next().unwrap());
        assert!(
            has_profile_var_on(
                &url,
                &HostOptions {
                    login_shell: Some(true),
                    ..Default::default()
                }
            ),
            "{shell}"
        );
        assert!(
            !has_profile_var_on(
                &url,
                &HostOptions {
                    push: Some(true),
                    ..Default::default()
                }
            ),
            "{shell}"
        );
    }
    std::fs::remove_file(tmp.path().join("login-shell")).unwrap();

    // 「PATH の amonhen」を選ぶと、偽の SSH 先の PATH にはないので、送らずに断る。
    let err = connect(
        "ssh://other",
        &HostOptions {
            engine: Some("installed".to_owned()),
            ..Default::default()
        },
    )
    .err()
    .map(|e| e.to_string())
    .unwrap_or_default();
    assert!(err.contains("PATH"), "{err}");
    assert_eq!(engines(&remote_home).len(), 1);

    // ログインシェル経由なら、PATH の amonhen もログインシェルの PATH（~/.profile で足したもの）で探す。
    let login_bin = remote_home.join("login-bin");
    std::fs::create_dir(&login_bin).unwrap();
    std::fs::copy(env!("CARGO_BIN_EXE_amonhend"), login_bin.join("amonhen")).unwrap();
    std::fs::write(
        remote_home.join(".profile"),
        "echo 'hello from the profile'\nexport PATH=\"$HOME/login-bin:$PATH\"\n",
    )
    .unwrap();
    let installed = HostOptions {
        engine: Some("installed".to_owned()),
        login_shell: Some(true),
        ..Default::default()
    };
    let engine = Repository::new(connect("ssh://other", &installed).unwrap())
        .connection_state()
        .and_then(|s| s.engine)
        .unwrap_or_default();
    assert!(
        engine.contains(login_bin.join("amonhen").to_str().unwrap()),
        "{engine}"
    );
    assert!(
        connect(
            "ssh://other",
            &HostOptions {
                login_shell: None,
                ..installed
            }
        )
        .is_err()
    );
}

/// 共有の daemon が SSH 先を開く: 2 つの相手が同じ SSH 先を開いても、SSH 先の daemon は 1 つだけ送り込み、
/// History は手元の daemon が作ってファイルで渡す。命令も手元の daemon のコアから SSH 先に届く。
#[test]
fn shared_daemon_opens_an_ssh_repository_for_everyone() {
    use amonhen_remote::ssh;
    let tmp = tempfile::tempdir().unwrap();
    let repo_dir = tmp.path().join("repo");
    std::fs::create_dir(&repo_dir).unwrap();
    git(&repo_dir, &["init", "-q"]);
    git(&repo_dir, &["symbolic-ref", "HEAD", "refs/heads/main"]);
    git(&repo_dir, &["commit", "-q", "--allow-empty", "-m", "first"]);
    // SSH 先のホーム（送り込んだ daemon が置かれる）と、手元の daemon のホーム（History のキャッシュ）。
    let remote_home = tmp.path().join("remote-home");
    let local_home = tmp.path().join("local-home");
    std::fs::create_dir(&remote_home).unwrap();
    std::fs::create_dir(&local_home).unwrap();
    let ssh_program = fake_ssh(tmp.path(), &remote_home);
    let bundled = tmp.path().join("daemons");
    std::fs::create_dir(&bundled).unwrap();
    std::fs::copy(
        env!("CARGO_BIN_EXE_amonhend"),
        bundled.join(format!("amonhen-{}", ssh::local_platform())),
    )
    .unwrap();
    let socket = tmp.path().join("d.sock");
    let _daemon = Daemon(
        Command::new(env!("CARGO_BIN_EXE_amonhend"))
            .env("AMONHEN_LANG", "en")
            .arg("--serve")
            .arg(&socket)
            .env("HOME", &local_home)
            .env("AMONHEN_SSH", &ssh_program)
            .env("AMONHEN_ENGINES", &bundled)
            // 承認を聞く相手がいないので、聞かずに送る。
            .env("AMONHEN_PUSH", "1")
            .spawn()
            .unwrap(),
    );
    let connect = |location: &str| {
        let started = std::time::Instant::now();
        let stream = loop {
            match std::os::unix::net::UnixStream::connect(&socket) {
                Ok(s) => break s,
                Err(_) if started.elapsed() < Duration::from_secs(5) => {
                    std::thread::sleep(Duration::from_millis(20))
                }
                Err(e) => panic!("つなげない: {e}"),
            }
        };
        let mut writer = stream.try_clone().unwrap();
        // FE の環境も送る（daemon は、このつながりのために動かす ssh・git にそれを渡す）。
        let env = amonhen_model::process::ClientEnv::from_vars([(
            "GIT_AMONHEN_TEST".to_owned(),
            "from the client".to_owned(),
        )]);
        amonhen_remote::local::write_preamble(
            &mut writer,
            &amonhen_remote::local::opening(location, &env),
        )
        .unwrap();
        let conn = Connection::new(stream, std::io::BufWriter::new(writer));
        conn.mark_local();
        conn
    };
    let location = format!("ssh://dev{}", repo_dir.display());
    let a = Repository::new(RemoteBackend::connect(connect(&location)).unwrap());
    let b = Repository::new(RemoteBackend::connect(connect(&location)).unwrap());
    assert_eq!(a.load_history().unwrap().graph.len(), 1);
    assert_eq!(b.load_history().unwrap().graph.len(), 1);
    // SSH 先にはエンジンを 1 つだけ送った（2 つ目の相手は同じつながりを使う）。
    assert_eq!(engines(&remote_home).len(), 1);
    // daemon 越しの相手も、daemon が SSH 先で使っているエンジンを知っている（画面に出す）。
    for repo in [&a, &b] {
        let engine = repo
            .connection_state()
            .and_then(|s| s.engine)
            .unwrap_or_default();
        assert!(engine.contains(&engines(&remote_home)[0]), "{engine}");
    }
    // daemon は、つないだ FE の環境で ssh を動かした（daemon 自身は GIT_AMONHEN_TEST を持たない）。
    let seen = std::fs::read_to_string(tmp.path().join("ssh-env.log")).unwrap();
    assert!(
        !seen.is_empty() && seen.lines().all(|l| l == "from the client"),
        "{seen}"
    );

    // 命令は手元の daemon のコアから SSH 先の git に届き、History にも出る。
    let reply =
        a.run_json(r#"{"op":"createBranch","name":"topic","start":"main","checkout":false}"#);
    assert!(reply.contains(r#""ok":true"#), "{reply}");
    git(
        &repo_dir,
        &["commit", "-q", "--allow-empty", "-m", "second"],
    );
    assert_eq!(b.load_history().unwrap().graph.len(), 2);

    // SSH 先のエラーの文は、daemon（英語）や SSH 先へのつながりを先に開いた相手ではなく、頼んだ相手の言語で。
    let missing = r#"{"op":"resolveCommit","rev":"no-such"}"#;
    let english = a.run_json(missing);
    let japanese = amonhen_model::i18n::with(amonhen_model::i18n::Lang::Ja, || b.run_json(missing));
    assert!(english.contains(r#""ok":false"#), "{english}");
    assert!(japanese.contains(r#""ok":false"#), "{japanese}");
    assert_ne!(english, japanese);
    assert_eq!(english, a.run_json(missing));

    // daemon の様子に、SSH 先のつながりが出る。
    let mut status = std::os::unix::net::UnixStream::connect(&socket).unwrap();
    amonhen_remote::local::write_preamble(&mut status, "\0status").unwrap();
    let frame = amonhen_remote::frame::read(&mut status).unwrap().unwrap();
    let text = String::from_utf8_lossy(&frame.payload).into_owned();
    assert!(
        text.contains(r#""ssh":true"#) && text.contains("ssh://dev"),
        "{text}"
    );
    assert!(
        text.contains("sent now") || text.contains("sent earlier"),
        "SSH 先のエンジンが出る: {text}"
    );
    // 様子を尋ねた相手の言語で（SSH 先のエンジンをつないだ相手や daemon の言語ではなく）。
    let mut status = std::os::unix::net::UnixStream::connect(&socket).unwrap();
    amonhen_remote::local::write_preamble(&mut status, "\0status\0ja").unwrap();
    let frame = amonhen_remote::frame::read(&mut status).unwrap().unwrap();
    let text = String::from_utf8_lossy(&frame.payload).into_owned();
    assert!(
        text.contains("今回送った") || text.contains("前に送った"),
        "SSH 先のエンジンが日本語で出る: {text}"
    );
    // 日本語の FE（b）にも、その言語で。
    let engine = amonhen_model::i18n::with(amonhen_model::i18n::Lang::Ja, || {
        Repository::new(RemoteBackend::connect(connect(&location)).unwrap())
            .connection_state()
            .and_then(|s| s.engine)
            .unwrap_or_default()
    });
    assert!(
        engine.contains("今回送った") || engine.contains("前に送った"),
        "{engine}"
    );
}
