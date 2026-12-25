//! ペアリングした端末の門番（`amonhen paired`）。sshd の代わりに、`command=` と同じく、頼まれたコマンドを
//! `SSH_ORIGINAL_COMMAND` に入れて門番だけを起動する偽の ssh でつなぐ。
#![allow(clippy::disallowed_methods)] // テストの git などはそのまま起動する
#![cfg(unix)]

use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{Duration, Instant};

use amonhen_model::{
    GitBackend, Oid, Operations, Outcome, PullMode, RemoteChange, ResetMode, Result, Root,
    WorktreeChange,
};
use amonhen_remote::RemoteBackend;
use amonhen_remote::ssh::{self, Daemons, HostOptions, Target};

const ID: &str = "SHA256:0123456789012345678901234567890123456789+/a";
const AMONHEN: &str = env!("CARGO_BIN_EXE_amonhen");

struct Machine {
    _tmp: tempfile::TempDir,
    home: PathBuf,
    ssh: PathBuf,
}

impl Machine {
    fn new() -> Self {
        let tmp = tempfile::tempdir().unwrap();
        let home = tmp.path().canonicalize().unwrap().join("home");
        std::fs::create_dir_all(home.join(".ssh")).unwrap();
        std::fs::write(home.join(".ssh/authorized_keys"), "untouched\n").unwrap();
        std::fs::write(
            home.join(".gitconfig"),
            "[user]\nname = a\nemail = a@example.com\n",
        )
        .unwrap();
        let ssh = home.join("ssh");
        // 最後の引数が、頼まれたコマンド。
        script(
            &ssh,
            &format!(
                "for last; do :; done\nexec env -i HOME='{home}' PATH=\"$PATH\" GIT_CONFIG_NOSYSTEM=1 \
                 GIT_SSH_COMMAND=/bin/false SSH_ORIGINAL_COMMAND=\"$last\" '{AMONHEN}' paired '{ID}'",
                home = home.display()
            ),
        );
        Self {
            _tmp: tmp,
            home,
            ssh,
        }
    }

    fn git(&self, dir: &Path, args: &[&str]) -> String {
        let out = Command::new("git")
            .current_dir(dir)
            .args(args)
            .env("HOME", &self.home)
            .env("GIT_CONFIG_NOSYSTEM", "1")
            .env_remove("XDG_CONFIG_HOME")
            .output()
            .unwrap();
        assert!(
            out.status.success(),
            "git {args:?}: {}",
            String::from_utf8_lossy(&out.stderr)
        );
        String::from_utf8(out.stdout).unwrap().trim().to_owned()
    }

    fn repository(&self, name: &str) -> PathBuf {
        let dir = self.home.join(name);
        std::fs::create_dir_all(&dir).unwrap();
        self.git(&dir, &["init", "-q"]);
        self.git(&dir, &["symbolic-ref", "HEAD", "refs/heads/main"]);
        std::fs::write(dir.join("a.txt"), "a\n").unwrap();
        self.git(&dir, &["add", "."]);
        self.git(&dir, &["commit", "-q", "-m", "first"]);
        dir
    }

    fn devices(&self, args: &[&str]) -> (String, bool) {
        let out = Command::new(AMONHEN)
            .arg("devices")
            .args(args)
            .env("HOME", &self.home)
            .env("AMONHEN_LANG", "en")
            .env_remove("XDG_CONFIG_HOME")
            .env_remove("XDG_DATA_HOME")
            .output()
            .unwrap();
        let text = String::from_utf8_lossy(&out.stdout).into_owned()
            + &String::from_utf8_lossy(&out.stderr);
        (text, out.status.success())
    }

    fn allow(&self, repo: &Path) {
        let (text, ok) = self.devices(&["allow", ID, repo.to_str().unwrap()]);
        assert!(ok, "{text}");
    }

    fn target(&self, path: &str) -> Target {
        Target::parse(&format!("ssh://mac{path}")).unwrap()
    }

    fn daemons(&self) -> Daemons {
        Daemons {
            dir: self.home.join("none"),
            local: None,
            remote_engine: None,
            push: None,
        }
    }

    fn open(&self, path: &str) -> Result<RemoteBackend> {
        let options = HostOptions {
            paired: true,
            ..Default::default()
        };
        RemoteBackend::connect(ssh::connect(
            self.ssh.to_str().unwrap(),
            &self.target(path),
            &self.daemons(),
            &options,
        )?)
    }

    fn open_repo(&self, repo: &Path) -> RemoteBackend {
        self.open(repo.to_str().unwrap()).unwrap()
    }

    fn places(&self) -> String {
        let options = HostOptions {
            paired: true,
            ..Default::default()
        };
        ssh::places_with(
            &ssh::OpenSsh(self.ssh.display().to_string()),
            &self.target(""),
            &self.daemons(),
            &options,
        )
        .unwrap()
    }
}

fn script(path: &Path, body: &str) {
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, format!("#!/bin/sh\n{body}\n")).unwrap();
    std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o755)).unwrap();
}

fn error<T>(result: Result<T>) -> String {
    match result {
        Ok(_) => panic!("通ってしまった"),
        Err(e) => e.to_string(),
    }
}

fn head(ops: &dyn Operations) -> Oid {
    ops.head_state().unwrap().oid.unwrap()
}

#[test]
fn only_allowed_repositories_open_and_are_listed() {
    let m = Machine::new();
    let (a, b) = (m.repository("a"), m.repository("b"));
    // はじめは 1 つも開けず、一覧にもない。
    assert!(error(m.open(a.to_str().unwrap())).contains("isn’t allowed"));
    assert!(!m.places().contains("/a"));

    m.allow(&a);
    assert_eq!(m.open_repo(&a).tips().unwrap().len(), 1);
    let places = m.places();
    assert!(places.contains(a.to_str().unwrap()), "{places}");
    assert!(!places.contains(b.to_str().unwrap()), "{places}");
    // 許していないものは、あってもなくても同じ答え。リンクを通しても、下のフォルダでも開けない。
    std::os::unix::fs::symlink(&b, a.join("link")).unwrap();
    std::fs::create_dir(a.join("sub")).unwrap();
    for path in ["b", "missing", "a/link", "a/sub", "a/../b"] {
        let path = m.home.join(path);
        assert!(
            error(m.open(path.to_str().unwrap())).contains("isn’t allowed"),
            "{path:?}"
        );
    }
    // 許したものへは、ホームからの形でも。
    assert!(m.open("/~/a").is_ok());
}

#[test]
fn nothing_but_the_gate_runs() {
    let m = Machine::new();
    let a = m.repository("a");
    m.allow(&a);
    let run = |command: &str| {
        let out = Command::new(&m.ssh).arg(command).output().unwrap();
        assert!(!out.status.success(), "{command}");
        assert!(out.stdout.is_empty(), "{command}");
    };
    for command in [
        "",
        "id",
        "sh -c 'echo hi'",
        "amonhen devices",
        "amonhen relay ssh://other id",
        "amonhen-paired places; id",
        "amonhen-paired allow x",
    ] {
        run(command);
    }
}

#[test]
fn ordinary_work_goes_through() {
    let m = Machine::new();
    let a = m.repository("a");
    m.allow(&a);
    let repo = m.open_repo(&a);
    let files = repo.files();
    files.write(Root::Workdir, "dir/b.txt", b"b\n").unwrap();
    repo.stage(&["dir/b.txt"]).unwrap();
    repo.commit("second", false).unwrap();
    assert_eq!(m.git(&a, &["log", "-1", "--format=%s"]), "second");
    let ops = repo.operations().unwrap();
    ops.create_branch("topic", "HEAD^", true).unwrap();
    files.write(Root::Workdir, "t.txt", b"t\n").unwrap();
    repo.stage(&["t.txt"]).unwrap();
    repo.commit("topic", false).unwrap();
    assert_eq!(ops.rebase("main", None).unwrap(), Outcome::Done);
    assert_eq!(m.git(&a, &["rev-list", "--count", "HEAD"]), "3");
    files
        .write(Root::GitDir, "amonhen/undo.json", b"[]")
        .unwrap();
    ops.config_set("branch.topic.description", Some("x"))
        .unwrap();
}

/// 端末がコマンドを動かせるようにする道を 1 つずつ試す。
#[test]
fn roads_to_running_commands_are_closed() {
    let m = Machine::new();
    let a = m.repository("a");
    m.allow(&a);
    let repo = m.open_repo(&a);
    let ops = repo.operations().unwrap();
    let files = repo.files();
    let config = std::fs::read_to_string(a.join(".git/config")).unwrap();

    for (root, path) in [
        (Root::GitDir, "hooks/pre-commit"),
        (Root::CommonDir, "config"),
        (Root::GitDir, "amonhen/rebase-merges.awk"),
        (Root::Workdir, ".git/config"),
        (Root::Workdir, ".GIT/config"),
        (Root::Workdir, "../b"),
    ] {
        assert!(files.write(root, path, b"x").is_err(), "{path}");
    }
    assert!(files.set_mode(Root::GitDir, "config", 0o755).is_err());
    assert!(files.read(Root::GitDir, "config").is_err());
    assert!(
        files
            .write(Root::GitDir, "amonhen/rebase-todo", b"exec id\n")
            .is_err()
    );
    assert!(
        files
            .write(Root::GitDir, "amonhen/rebase-messages/next", b"a[$(id)]")
            .is_err()
    );
    // この機械の利用者が Undo したときに、設定が書き戻される。
    let undo = |key: &str| {
        format!(
            r#"[{{"label":"x","time":0,"mode":"keep","before":{{"head":{{}},"refs":{{}}}},"after":{{"head":{{}},"refs":{{}}}},"config":[{{"key":"{key}","values":["y"]}}]}}]"#
        )
    };
    let write = |key: &str| files.write(Root::GitDir, "amonhen/undo.json", undo(key).as_bytes());
    assert!(write("core.sshCommand").is_err());
    assert!(write("branch.x.remote").is_err());
    write("branch.x.description").unwrap();

    assert!(ops.config_set("core.sshCommand", Some("id")).is_err());
    assert!(ops.config_set("alias.x", Some("!id")).is_err());
    assert!(ops.config_set("branch.main.remote", Some("/x")).is_err());
    assert!(ops.config_set_global("user.name", Some("x")).is_err());
    assert!(
        ops.config_set_all("core.pager", &["x".into()], true)
            .is_err()
    );
    assert!(ops.set_machine_git(Some("/bin/sh")).is_err());
    assert!(ops.assistant("claude", &[], "", None).is_err());
    assert!(ops.gh(&["auth".into(), "token".into()]).unwrap().is_none());
    assert!(ops.list_directory("/").is_err());
    assert!(ops.process_environment().is_err());
    assert!(ops.fetch(Some("ssh://other/x")).is_err());
    assert!(ops.fetch(Some("--upload-pack=id")).is_err());
    assert!(
        ops.change_remote(&RemoteChange::Add {
            name: "x".into(),
            url: "/x".into()
        })
        .is_err()
    );
    assert!(
        ops.change_worktree(&WorktreeChange::Add {
            path: m.home.join("w").display().to_string(),
            start: None,
            new_branch: Some("w".into())
        })
        .is_err()
    );
    assert!(ops.switch_branch("--orphan=x").is_err());
    assert!(
        ops.merge(&["--strategy=x".into()], Default::default())
            .is_err()
    );
    assert!(
        ops.rebase_todo(None, &a.join("todo"), None, false, None)
            .is_err()
    );
    assert_eq!(
        std::fs::read_to_string(a.join(".git/config")).unwrap(),
        config
    );
}

/// 作業ツリーのリンクで、外のファイルを読み書きできない。
#[test]
fn links_out_of_the_worktree_are_not_followed() {
    let m = Machine::new();
    let a = m.repository("a");
    let keys = m.home.join(".ssh/authorized_keys");
    m.allow(&a);
    let repo = m.open_repo(&a);
    // 端末の側で、リンクをコミットして checkout する。
    for (path, to) in [("keys", keys.clone()), ("dot-ssh", m.home.join(".ssh"))] {
        repo.set_index_content(path, 0o120_000, to.to_str().unwrap().as_bytes())
            .unwrap();
    }
    repo.commit("links", false).unwrap();
    let ops = repo.operations().unwrap();
    ops.reset(ResetMode::Hard, &head(ops)).unwrap();
    assert!(a.join("keys").is_symlink() && a.join("dot-ssh").is_symlink());
    let files = repo.files();
    for path in ["keys", "dot-ssh/authorized_keys", "dot-ssh/new"] {
        assert!(files.read(Root::Workdir, path).is_err(), "{path}");
        assert!(files.write(Root::Workdir, path, b"x").is_err(), "{path}");
        assert!(files.remove(Root::Workdir, path).is_err(), "{path}");
        assert!(repo.worktree_file(path).is_err(), "{path}");
    }
    assert_eq!(std::fs::read_to_string(&keys).unwrap(), "untouched\n");
}

#[test]
fn hooks_stop_the_operation_until_scripts_are_allowed() {
    let m = Machine::new();
    let a = m.repository("a");
    let mark = m.home.join("ran");
    let touch = format!("touch '{}'", mark.display());
    script(&a.join(".git/hooks/pre-commit"), &touch);
    m.allow(&a);
    let repo = m.open_repo(&a);
    // 読めるし、stage もできる。コミットは、黙ってフックを飛ばさずに断る。
    repo.files().write(Root::Workdir, "b", b"b").unwrap();
    repo.stage(&["b"]).unwrap();
    assert!(error(repo.commit("x", false)).contains("pre-commit"));
    assert!(!mark.exists());
    assert_eq!(m.git(&a, &["rev-list", "--count", "HEAD"]), "1");
    drop(repo);

    let (text, ok) = m.devices(&["allow", "--scripts", ID, a.to_str().unwrap()]);
    assert!(ok, "{text}");
    m.open_repo(&a).commit("x", false).unwrap();
    assert!(mark.exists());
}

/// `core.hooksPath` が作業ツリーの中だと、端末がフックを置ける。
#[test]
fn a_hook_written_by_the_device_does_not_run() {
    let m = Machine::new();
    let a = m.repository("a");
    m.git(&a, &["config", "core.hooksPath", ".husky"]);
    m.allow(&a);
    let repo = m.open_repo(&a);
    let mark = m.home.join("ran");
    repo.files()
        .write(
            Root::Workdir,
            ".husky/post-index-change",
            format!("#!/bin/sh\ntouch '{}'\n", mark.display()).as_bytes(),
        )
        .unwrap();
    repo.files()
        .set_mode(Root::Workdir, ".husky/post-index-change", 0o755)
        .unwrap();
    assert!(error(repo.stage(&[".husky/post-index-change"])).contains("post-index-change"));
    repo.status().unwrap();
    assert!(!mark.exists());
}

#[test]
fn settings_that_run_a_script_in_the_repository_are_refused() {
    let m = Machine::new();
    for (key, value, ok) in [
        ("filter.x.clean", "./clean.sh", false),
        ("filter.x.clean", "node clean.js", false),
        ("filter.x.clean", "sh -c x", false),
        ("merge.x.driver", "scripts/merge %A %B", false),
        ("core.fsmonitor", ".git-watch/hook", false),
        ("include.path", "../.gitconfig", false),
        ("filter.lfs.clean", "git-lfs clean -- %f", true),
        ("core.fsmonitor", "false", true),
        ("credential.helper", "osxkeychain", true),
        (
            "credential.https://h.helper",
            "!/opt/bin/gh auth git-credential",
            true,
        ),
        (
            "credential.https://h.helper",
            "!GITLAB_HOST=git.example.com glab auth git-credential",
            true,
        ),
        (
            "credential.https://h.helper",
            "!PATH=bin glab auth git-credential",
            false,
        ),
        (
            "credential.https://h.helper",
            "!GITLAB_HOST=h PATH=. glab auth git-credential",
            false,
        ),
        (
            "credential.https://h.helper",
            "!GITLAB_HOST=h ./glab auth git-credential",
            false,
        ),
        ("credential.https://h.helper", "!GITLAB_HOST=h sh x", false),
    ] {
        let name = format!("r{}", key.len() * 100 + value.len());
        let repo = m.repository(&name);
        std::fs::write(repo.join(".gitconfig"), "[user]\nname = x\n").unwrap();
        m.git(&repo, &["config", key, value]);
        m.allow(&repo);
        let opened = m.open(repo.to_str().unwrap()).and_then(|r| r.status());
        assert_eq!(opened.is_ok(), ok, "{key} = {value}: {:?}", opened.err());
    }
}

/// 作業ツリーごとの設定（`config.worktree`）も見る。
#[test]
fn settings_of_a_worktree_are_checked() {
    let m = Machine::new();
    let repo = m.repository("r");
    m.git(&repo, &["config", "extensions.worktreeConfig", "true"]);
    m.git(
        &repo,
        &["config", "--worktree", "core.fsmonitor", ".git-watch/hook"],
    );
    m.allow(&repo);
    let opened = m.open(repo.to_str().unwrap()).and_then(|r| r.status());
    assert!(error(opened).contains("core.fsmonitor"));
}

#[test]
fn places_holding_the_keys_cannot_be_allowed() {
    let m = Machine::new();
    m.git(&m.home, &["init", "-q"]);
    let (text, ok) = m.devices(&["allow", ID, m.home.to_str().unwrap()]);
    assert!(!ok && text.contains(".ssh"), "{text}");
}

#[test]
fn credentials_in_the_settings_are_not_shown() {
    let m = Machine::new();
    let a = m.repository("a");
    m.git(
        &a,
        &["remote", "add", "origin", "https://me:t0ken@h.invalid/x"],
    );
    m.git(&a, &["config", "http.extraHeader", "Authorization: t0ken"]);
    m.allow(&a);
    let repo = m.open_repo(&a);
    let ops = repo.operations().unwrap();
    assert!(!format!("{:?}", ops.config_list().unwrap()).contains("t0ken"));
    let remotes = ops.remotes().unwrap();
    assert_eq!(remotes[0].fetch_url, "https://h.invalid/x");
}

#[test]
fn a_configured_remote_can_be_fetched_and_pushed() {
    let m = Machine::new();
    let a = m.repository("a");
    let bare = m.home.join("bare.git");
    m.git(&m.home, &["init", "-q", "--bare", bare.to_str().unwrap()]);
    m.git(&a, &["remote", "add", "origin", bare.to_str().unwrap()]);
    m.allow(&a);
    let repo = m.open_repo(&a);
    let ops = repo.operations().unwrap();
    ops.push("origin", "main", "main", false, None, true)
        .unwrap();
    ops.fetch(Some("origin")).unwrap();
    assert_eq!(ops.pull(PullMode::Git).unwrap(), Outcome::Done);
}

/// 許すのをやめると、つながっているものも切れる。
#[test]
fn revoking_cuts_the_open_connection() {
    let m = Machine::new();
    let a = m.repository("a");
    m.allow(&a);
    let repo = m.open_repo(&a);
    repo.tips().unwrap();
    let (text, ok) = m.devices(&["revoke", ID, a.to_str().unwrap()]);
    assert!(ok, "{text}");
    let started = Instant::now();
    while repo.tips().is_ok() {
        assert!(started.elapsed() < Duration::from_secs(10), "切れない");
        std::thread::sleep(Duration::from_millis(50));
    }
    assert!(m.open(a.to_str().unwrap()).is_err());
}

/// ペアリングした機械（`m`）が、利用者の SSH で SSH 先（`host`）に門番と許可を置く。
#[test]
fn an_ssh_host_gets_its_own_gate_and_list() {
    let (m, host) = (Machine::new(), Machine::new());
    let repo = host.repository("on-host");
    host.repository("other");
    // 利用者の SSH: 頼まれたコマンドをシェルで動かす。`-G` には接続の設定を答える。
    let login = m.home.join("login");
    script(
        &login,
        &format!(
            "if [ \"$1\" = -G ]; then printf 'user a\\nhostname box.example.com\\nport 2222\\n'; [ ! -e '{jump}' ] || echo 'proxyjump gate'; exit; fi\n\
             for last; do :; done\nexec env -i HOME='{home}' PATH=\"$PATH\" GIT_CONFIG_NOSYSTEM=1 /bin/sh -c \"$last\"",
            home = host.home.display(),
            jump = m.home.join("jump").display()
        ),
    );
    let run = |args: &[&str]| {
        let out = Command::new(AMONHEN)
            .arg("devices")
            .args(args)
            .env("HOME", &m.home)
            .env("AMONHEN_LANG", "en")
            .env("AMONHEN_SSH", &login)
            .env_remove("AMONHEN_PUSH")
            .env_remove("XDG_CONFIG_HOME")
            .env_remove("XDG_DATA_HOME")
            .output()
            .unwrap();
        (
            String::from_utf8_lossy(&out.stdout).into_owned(),
            String::from_utf8_lossy(&out.stderr).into_owned(),
            out.status.success(),
        )
    };
    let on_host = |args: &[&str]| run(&[&["--host", "ssh://box"], args].concat());
    let status = || -> serde_json::Value {
        let (out, err, ok) = on_host(&["status"]);
        assert!(ok, "{err}");
        serde_json::from_str(&out).unwrap()
    };

    let before = status();
    assert_eq!(before["installed"], false);
    assert_eq!(before["lines"][0], "untouched");
    // 送ってよいと言われるまで送らない。
    let (_, err, ok) = on_host(&["install"]);
    assert!(!ok && err.contains("[amonhen:send-engine "), "{err}");
    assert_eq!(status()["installed"], false);
    let (_, err, ok) = on_host(&["install", "--send-engine"]);
    assert!(ok, "{err}");
    let after = status();
    assert_eq!(after["current"], true);
    let engine = after["engine"].as_str().unwrap().to_owned();
    assert!(engine.starts_with(host.home.to_str().unwrap()), "{engine}");
    assert_eq!(before["engine"], after["engine"]);

    // 許可は SSH 先にだけ置かれる。
    let (out, err, ok) = on_host(&["allow", ID, repo.to_str().unwrap()]);
    assert!(ok, "{err}");
    assert_eq!(out.trim(), repo.to_str().unwrap());
    assert!(!m.home.join(".config/amonhen/paired.json").exists());
    let (_, err, ok) = on_host(&["allow", ID, "/a'; touch pwned; '"]);
    assert!(!ok, "{err}");
    assert!(!host.home.join("pwned").exists());

    // 端末の鍵の行（置いた門番）で、許したものだけが開く。
    script(
        &host.ssh,
        &format!(
            "for last; do :; done\nexec env -i HOME='{home}' PATH=\"$PATH\" GIT_CONFIG_NOSYSTEM=1 \
             SSH_ORIGINAL_COMMAND=\"$last\" '{engine}' paired '{ID}'",
            home = host.home.display()
        ),
    );
    assert!(host.open(repo.to_str().unwrap()).is_ok());
    assert!(error(host.open("/~/other")).contains("isn’t allowed"));
    // 門番と許可の一覧を書き換えられるリポジトリは許せない。
    host.git(&host.home, &["init", "-q"]);
    assert!(!on_host(&["allow", ID, host.home.to_str().unwrap()]).2);

    // つなぐ相手を、ペアリングした機械の一覧で端末に伝える。
    let (_, err, ok) = run(&["host", "add", ID, "ssh://box"]);
    assert!(ok, "{err}");
    let places: serde_json::Value = serde_json::from_str(&m.places()).unwrap();
    assert_eq!(places["hosts"][0]["host"], "box.example.com");
    assert_eq!(places["hosts"][0]["port"], 2222);
    assert_eq!(places["bookmarks"].as_array().unwrap().len(), 0);
    // 踏み台を通す SSH 先には、端末から直接つなげない。
    std::fs::write(m.home.join("jump"), "").unwrap();
    let (_, err, ok) = run(&["host", "add", ID, "ssh://box"]);
    assert!(!ok && err.contains("through another host"), "{err}");

    let (_, err, ok) = on_host(&["revoke", ID]);
    assert!(ok, "{err}");
    assert!(error(host.open(repo.to_str().unwrap())).contains("isn’t allowed"));
    assert!(run(&["host", "remove", ID, "ssh://box"]).2);
    assert!(!m.places().contains("box.example.com"));
    // `authorized_keys` はどちらでも書き換えない。
    for home in [&m.home, &host.home] {
        let keys = std::fs::read_to_string(home.join(".ssh/authorized_keys")).unwrap();
        assert_eq!(keys, "untouched\n");
    }
}
