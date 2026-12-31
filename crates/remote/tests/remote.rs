//! 手元のリポジトリを、同じプロセスの daemon（パイプでつないだ `Server`）越しに使い、直接使った場合と
//! 同じ結果になることを確かめる。
#![allow(clippy::disallowed_methods)] // テストの git などはそのまま起動する

use std::path::Path;
use std::process::Command;
use std::sync::Arc;

use amonhen_backend_gix::GixBackend;
use amonhen_core::Repository;
use amonhen_model::GitBackend;
use amonhen_projection::FrontendProfile;
use amonhen_remote::{Connection, Notification, RemoteBackend, Server};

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

fn init(dir: &Path) {
    git(dir, &["init", "-q"]);
    git(dir, &["symbolic-ref", "HEAD", "refs/heads/main"]);
    for (k, v) in [
        ("user.name", "a"),
        ("user.email", "a@example.com"),
        ("core.autocrlf", "false"),
        // 利用者の global の設定でコミットに署名すると、並べて走らせたときに gpg が失敗することがある。
        ("commit.gpgsign", "false"),
        ("tag.gpgsign", "false"),
    ] {
        git(dir, &["config", k, v]);
    }
}

fn commit(dir: &Path, name: &str, content: &str, message: &str) {
    std::fs::write(dir.join(name), content).unwrap();
    git(dir, &["add", name]);
    git(dir, &["commit", "-q", "-m", message]);
}

/// パイプでつないだ daemon（`Server`）越しのリポジトリ。
fn remote(dir: &Path) -> Repository {
    Repository::new(remote_backend(dir))
}

fn remote_backend(dir: &Path) -> RemoteBackend {
    let (client_read, server_write) = std::io::pipe().unwrap();
    let (server_read, client_write) = std::io::pipe().unwrap();
    let backend: Arc<dyn GitBackend> = Arc::new(GixBackend::open(dir).unwrap());
    std::thread::spawn(move || {
        let server = Server::new(backend, server_write);
        let _ = server.run(server_read);
    });
    let conn = Connection::new(client_read, client_write);
    RemoteBackend::connect(conn).unwrap()
}

/// 永続キャッシュの起点がもう SSH 先にないと（gc で消えた、同じパスに作り直した）、git が断る。最初から読み直す。
#[test]
fn history_is_read_again_when_the_cached_tips_are_gone() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path().join("repo");
    let cache = tmp.path().join("history.bin");
    let make = |message: &str| {
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir(&dir).unwrap();
        init(&dir);
        commit(&dir, "a.txt", message, message);
    };
    make("old");
    let repo = Repository::with_cache(remote_backend(&dir), cache.clone());
    assert_eq!(repo.load_history().unwrap().graph.len(), 1);
    drop(repo);

    make("new");
    let repo = Repository::with_cache(remote_backend(&dir), cache);
    let old = repo.load_cached_history().unwrap();
    let new = repo.load_history().unwrap();
    assert_ne!(old.tips, new.tips);
    assert_eq!(new.graph.len(), 1);
    assert_eq!(Some(new.graph.ids()[0]), new.head);
}

#[test]
fn a_remote_repository_matches_the_local_one() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path();
    init(dir);
    commit(dir, "a.txt", "1\n", "first");
    git(dir, &["switch", "-q", "-c", "topic"]);
    commit(dir, "b.txt", "b\n", "topic work");
    git(dir, &["switch", "-q", "main"]);
    commit(dir, "a.txt", "1\n2\n", "second");

    let local = Repository::new(GixBackend::open(dir).unwrap());
    let remote = remote(dir);

    // 初めての読み込み（daemon が並べた History を受け取る）。
    let (l, r) = (
        local.load_history().unwrap(),
        remote.load_history().unwrap(),
    );
    assert_eq!(l.graph, r.graph);
    assert_eq!(l.layout.nodes(), r.layout.nodes());
    assert_eq!(r.graph.len(), 3);

    // 新しいコミットだけを読み足す（daemon は rev-list で前回からの差分を返す）。
    commit(dir, "c.txt", "c\n", "third");
    git(dir, &["merge", "-q", "--no-edit", "topic"]);
    let (l, r) = (
        local.load_history().unwrap(),
        remote.load_history().unwrap(),
    );
    assert_eq!(r.graph.len(), 5);
    assert_eq!(l.graph, r.graph);
    assert_eq!(l.layout.edges(), r.layout.edges());

    assert_eq!(
        local.load_refs().unwrap().refs,
        remote.load_refs().unwrap().refs
    );
    std::fs::write(dir.join("a.txt"), "changed\n").unwrap();
    assert_eq!(
        local.load_status().unwrap().status,
        remote.load_status().unwrap().status
    );

    // コミットの詳細と差分（blob を受け取って手元で差分を取る）。
    let head = r.graph.ids()[1];
    let changes = remote.commit_changes(&head).unwrap();
    assert_eq!(changes, local.commit_changes(&head).unwrap());
    let diff = remote
        .file_diff(&changes[0], &FrontendProfile::MACOS)
        .unwrap();
    assert_eq!(
        diff.rows.len(),
        local
            .file_diff(&changes[0], &FrontendProfile::MACOS)
            .unwrap()
            .rows
            .len()
    );
    // 署名・notes・行数は daemon の git に、子・含むブランチは手元のグラフで求める。
    remote.load_refs().unwrap();
    local.load_refs().unwrap();
    let extras = format!(r#"{{"op":"commitExtras","oid":"{head}"}}"#);
    assert_eq!(remote.run_json(&extras), local.run_json(&extras));
    assert!(remote.run_json(&extras).contains("\"stats\":[{"));
    let verify = format!(r#"{{"op":"verifySignatures","oids":["{head}"]}}"#);
    assert_eq!(remote.run_json(&verify), local.run_json(&verify));
    let chunk = remote
        .history_chunk(&r, 0, 5, &FrontendProfile::MACOS)
        .unwrap();
    assert_eq!(chunk.start_row, 0);

    // 検索: 件名は手元で走査し、パスは daemon の git に問い合わせる。
    assert_eq!(
        remote.search_history(&r, "topic").unwrap(),
        local.search_history(&l, "topic").unwrap()
    );
    assert_eq!(
        remote.search_history(&r, "path:b.txt").unwrap(),
        local.search_history(&l, "path:b.txt").unwrap()
    );
}

#[test]
fn commands_and_undo_run_against_the_remote_repository() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path();
    init(dir);
    commit(dir, "a.txt", "1\n", "first");
    let remote = remote(dir);
    remote.load_history().unwrap();

    let run =
        |json: &str| -> serde_json::Value { serde_json::from_str(&remote.run_json(json)).unwrap() };
    assert_eq!(
        run(r#"{"op":"createBranch","name":"feature","start":"main","checkout":false}"#)["ok"],
        true
    );
    assert!(
        dir.join(".git/refs/heads/feature").exists(),
        "daemon の側のリポジトリに作られる"
    );

    // ファイルの変更の破棄と Undo（作業ツリーのファイルを daemon 越しに読み書きする）。
    std::fs::write(dir.join("a.txt"), "edited\n").unwrap();
    assert_eq!(run(r#"{"op":"discard","paths":["a.txt"]}"#)["ok"], true);
    assert_eq!(std::fs::read_to_string(dir.join("a.txt")).unwrap(), "1\n");
    assert_eq!(run(r#"{"op":"undo"}"#)["ok"], true);
    assert_eq!(
        std::fs::read_to_string(dir.join("a.txt")).unwrap(),
        "edited\n"
    );
    assert!(
        dir.join(".git/amonhen/undo.json").exists(),
        "Undo の記録も daemon の側に残る"
    );
}

#[test]
fn the_mailmap_comes_from_the_remote_side() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path();
    init(dir);
    commit(dir, "a.txt", "1\n", "first");
    std::fs::write(
        dir.join(".mailmap"),
        "Ann Example <ann@example.com> <a@example.com>\n",
    )
    .unwrap();
    let remote = remote(dir);
    let history = remote.load_history().unwrap();

    let chunk = remote
        .history_chunk(&history, 0, 1, &FrontendProfile::MACOS)
        .unwrap();
    let author = chunk.bytes(chunk.author_names[0]);
    assert_eq!(
        author, b"Ann Example",
        "History の行は daemon の側の mailmap で"
    );
    for query in ["author:ann", "author:a"] {
        assert_eq!(
            remote.search_history(&history, query).unwrap(),
            [0],
            "{query}"
        );
    }
    let oid = history.graph.ids()[0].to_string();
    let info: serde_json::Value =
        serde_json::from_str(&remote.run_json(&format!(r#"{{"op":"commitInfo","oid":"{oid}"}}"#)))
            .unwrap();
    assert_eq!(info["info"]["authorEmail"], "ann@example.com");
    assert_eq!(info["info"]["recordedAuthor"]["name"], "a");
    let log: serde_json::Value =
        serde_json::from_str(&remote.run_json(r#"{"op":"fileHistory","path":"a.txt"}"#)).unwrap();
    assert_eq!(log["info"]["entries"][0]["author"], "Ann Example");
}

/// shallow clone の履歴を daemon 越しに取り足す（git fetch は daemon の側で動く）。
#[test]
fn a_shallow_clone_gets_deeper_through_the_daemon() {
    let tmp = tempfile::tempdir().unwrap();
    let src = tmp.path().join("src");
    std::fs::create_dir(&src).unwrap();
    init(&src);
    for message in ["root", "second", "third"] {
        git(&src, &["commit", "--allow-empty", "-q", "-m", message]);
    }
    // --depth はパスの clone では効かないので file:// にする（Windows は file:///C:/…）。
    let path = src.to_str().unwrap().replace('\\', "/");
    let url = if path.starts_with('/') {
        format!("file://{path}")
    } else {
        format!("file:///{path}")
    };
    git(
        tmp.path(),
        &["clone", "-q", "--depth", "1", &url, "shallow"],
    );
    let remote = remote(&tmp.path().join("shallow"));
    assert_eq!(remote.load_history().unwrap().shallow.len(), 1);
    let run =
        |json: &str| -> serde_json::Value { serde_json::from_str(&remote.run_json(json)).unwrap() };
    assert_eq!(run(r#"{"op":"deepen","commits":1}"#)["ok"], true);
    assert_eq!(remote.load_history().unwrap().graph.len(), 2);
    assert_eq!(run(r#"{"op":"unshallow"}"#)["ok"], true);
    let history = remote.load_history().unwrap();
    assert_eq!(history.graph.len(), 3);
    assert!(history.shallow.is_empty());
}

/// リポジトリの形を読み、HEAD の木のフォルダを読み、sparse checkout を daemon 越しに変える（git は daemon の側で
/// 動く）。
#[test]
fn sparse_checkout_through_the_daemon() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path();
    init(dir);
    for folder in ["a", "b"] {
        std::fs::create_dir(dir.join(folder)).unwrap();
        commit(dir, &format!("{folder}/f.txt"), folder, folder);
    }
    let remote = remote(dir);
    let run =
        |json: &str| -> serde_json::Value { serde_json::from_str(&remote.run_json(json)).unwrap() };
    let folders = run(r#"{"op":"treeFolders","path":"/"}"#);
    assert_eq!(folders["info"]["entries"][1]["name"], "b", "{folders}");
    assert!(run(r#"{"op":"repositoryForm"}"#)["info"]["sparse"].is_null());
    if amonhen_backend_cli::git_version().is_some_and(|(a, b, _)| (a, b) < (2, 25)) {
        return;
    }
    assert_eq!(
        run(r#"{"op":"sparseCheckout","folders":["a"]}"#)["ok"],
        true
    );
    assert!(!dir.join("b/f.txt").exists());
    let form = run(r#"{"op":"repositoryForm"}"#);
    assert_eq!(
        form["info"]["sparse"]["folders"],
        serde_json::json!(["a"]),
        "{form}"
    );
    assert_eq!(run(r#"{"op":"disableSparseCheckout"}"#)["ok"], true);
    assert!(dir.join("b/f.txt").exists());
}

/// mailmap を聞き直して返事を待つ間に変化の知らせが届いても、止まらない（返事を読むスレッドが、知らせを受けて
/// mailmap のロックを待っていた）。その変化は、次に聞くときに拾う。
#[test]
fn a_change_notice_while_asking_for_the_mailmap_does_not_stall() {
    use amonhen_remote::frame::{self, Kind};
    use amonhen_remote::wire::{BUILD_ID, HELLO_VERSION, Hello, Request};

    let (client_read, mut server_write) = std::io::pipe().unwrap();
    let (mut server_read, client_write) = std::io::pipe().unwrap();
    let (asked_tx, asked) = std::sync::mpsc::channel();
    // mailmap の要求には、先に変化を知らせてから答える daemon。
    std::thread::spawn(move || {
        while let Ok(Some(f)) = frame::read(&mut server_read) {
            // 挨拶のほかは、先頭の 1 バイトが言語。
            let body = match f.kind {
                Kind::LangRequest => &f.payload[1..],
                _ => &f.payload[..],
            };
            let reply = match postcard::from_bytes::<Request>(body).unwrap() {
                Request::Hello { .. } => postcard::to_stdvec(&Hello {
                    version: HELLO_VERSION,
                    build: BUILD_ID.to_owned(),
                    features: amonhen_remote::features::own().to_vec(),
                }),
                Request::Paths => postcard::to_stdvec(&amonhen_model::RepoPaths {
                    git_dir: "/r/.git".into(),
                    common_dir: "/r/.git".into(),
                    workdir: Some("/r".into()),
                }),
                Request::Mailmap { .. } => {
                    let changed = postcard::to_stdvec(&Notification::Changed(1)).unwrap();
                    frame::write(&mut server_write, Kind::Notify, 0, &changed).unwrap();
                    asked_tx.send(()).unwrap();
                    postcard::to_stdvec(&None::<amonhen_model::Mailmap>)
                }
                other => panic!("{other:?}"),
            };
            frame::write(&mut server_write, Kind::Ok, f.id, &reply.unwrap()).unwrap();
        }
    });
    let backend = RemoteBackend::connect(Connection::new(client_read, client_write)).unwrap();

    let (done_tx, done) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        for _ in 0..2 {
            backend.mailmap().unwrap();
        }
        done_tx.send(()).unwrap();
    });
    let limit = std::time::Duration::from_secs(10);
    done.recv_timeout(limit)
        .expect("mailmap の返事を待ったまま止まった");
    // 1 回目の途中で知らされた変化で、2 回目も聞き直す（間を置かずに聞いても）。
    assert_eq!(asked.try_iter().count(), 2);
}

#[test]
fn a_lost_connection_is_explained_in_each_caller_language() {
    // 共有の daemon では、1 つのつながりを言語の違う FE が使う。切れた理由は、読む側（待っていた要求・様子を
    // 尋ねた相手）の言語で。
    use amonhen_model::i18n::{self, Lang};
    struct Pipe(std::sync::mpsc::Receiver<()>);
    impl std::io::Read for Pipe {
        fn read(&mut self, _: &mut [u8]) -> std::io::Result<usize> {
            let _ = self.0.recv();
            Ok(0)
        }
    }
    let (hang_up, rx) = std::sync::mpsc::channel();
    let conn = Connection::new(Pipe(rx), std::io::sink());
    let waiting = {
        let conn = conn.clone();
        std::thread::spawn(move || {
            i18n::with(Lang::Ja, || {
                conn.call::<Option<amonhen_model::Oid>>(&amonhen_remote::wire::Request::Head)
                    .unwrap_err()
                    .to_string()
            })
        })
    };
    // 要求が送られるのを待ってから切る。
    while conn.traffic().0 == 0 {
        std::thread::sleep(std::time::Duration::from_millis(5));
    }
    drop(hang_up);
    assert_eq!(waiting.join().unwrap(), "daemon との接続が切れました");
    let started = std::time::Instant::now();
    while conn.closed().is_none() {
        assert!(started.elapsed().as_secs() < 5);
        std::thread::sleep(std::time::Duration::from_millis(5));
    }
    assert_eq!(
        i18n::with(Lang::En, || conn.closed()).as_deref(),
        Some("Lost connection to the daemon")
    );
    assert_eq!(
        i18n::with(Lang::Ja, || conn.closed()).as_deref(),
        Some("daemon との接続が切れました")
    );
}

/// 木のすべて（`tree_paths`）は 1 回の要求で、手元で読んだものと同じ。フォルダごとにたどる既定の読み方とも同じ
/// ものが並ぶ。
#[test]
fn the_whole_tree_comes_in_one_request() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path();
    init(dir);
    std::fs::create_dir_all(dir.join("src/old")).unwrap();
    std::fs::write(dir.join("src/old/x.rs"), "x").unwrap();
    std::fs::write(dir.join("src/b.rs"), "b").unwrap();
    git(dir, &["add", "."]);
    commit(dir, "a.txt", "1\n", "first");
    let local = GixBackend::open(dir).unwrap();
    let head = local.head().unwrap().unwrap();
    let remote = remote_backend(dir);
    let names = |entries: Vec<amonhen_model::TreeEntry>| {
        entries
            .into_iter()
            .map(|e| (e.name, e.kind, e.oid))
            .collect::<Vec<_>>()
    };
    let whole = names(local.tree_paths(&head).unwrap());
    assert_eq!(names(remote.tree_paths(&head).unwrap()), whole);
    let paths: Vec<&str> = whole.iter().map(|(n, _, _)| n.as_str()).collect();
    assert_eq!(
        paths,
        ["src", "a.txt", "src/old", "src/b.rs", "src/old/x.rs"]
    );
    // フォルダごとに読む既定の読み方（ほかの実装）と同じものが並ぶ。
    let mut walked = Vec::new();
    let mut folders = vec![String::new()];
    while let Some(folder) = folders.pop() {
        for mut e in local.tree_entries(&head, &folder).unwrap() {
            if !folder.is_empty() {
                e.name = format!("{folder}/{}", e.name);
            }
            if e.kind == amonhen_model::TreeEntryKind::Folder {
                folders.push(e.name.clone());
            }
            walked.push((e.name, e.kind, e.oid));
        }
    }
    assert_eq!(walked, whole);
}

/// 要求の並びが違い、いくつかの要求がないエンジンとも、共通の要求でやりとりできる。ない要求は、送らずに断る。
#[test]
fn another_build_is_used_through_the_requests_it_has() {
    use amonhen_remote::frame::{self, Kind};
    use amonhen_remote::wire::{HELLO_VERSION, Hello, Request};

    // `Op` を先頭に近い所へ動かした、`TreePaths` のないエンジン。
    let mut theirs: Vec<String> = amonhen_remote::features::own()
        .iter()
        .filter(|f| *f != "TreePaths" && *f != "Op")
        .cloned()
        .collect();
    theirs.insert(1, "Op".into());
    let at = |name: &str| theirs.iter().position(|f| f == name).unwrap() as u8;
    let (head, paths) = (at("Head"), at("Paths"));
    let serve = |features: Vec<String>| {
        let (client_read, mut server_write) = std::io::pipe().unwrap();
        let (mut server_read, client_write) = std::io::pipe().unwrap();
        std::thread::spawn(move || {
            while let Ok(Some(f)) = frame::read(&mut server_read) {
                let reply = match f.kind {
                    Kind::Request => {
                        let hello = postcard::from_bytes(&f.payload).unwrap();
                        assert!(matches!(hello, Request::Hello { .. }));
                        postcard::to_stdvec(&Hello {
                            version: HELLO_VERSION,
                            build: "another".into(),
                            features: features.clone(),
                        })
                    }
                    _ if f.payload[1..] == [paths] => {
                        postcard::to_stdvec(&amonhen_model::RepoPaths {
                            git_dir: "/r/.git".into(),
                            common_dir: "/r/.git".into(),
                            workdir: Some("/r".into()),
                        })
                    }
                    _ if f.payload[1..] == [head] => {
                        postcard::to_stdvec(&Some(amonhen_model::Oid::default()))
                    }
                    _ => panic!("知らない要求: {:?}", f.payload),
                };
                frame::write(&mut server_write, Kind::Ok, f.id, &reply.unwrap()).unwrap();
            }
        });
        Connection::new(client_read, client_write)
    };
    let backend = RemoteBackend::connect(serve(theirs.clone())).unwrap();
    let oid = amonhen_model::Oid::default();
    assert_eq!(backend.head().unwrap(), Some(oid));
    let err = backend.tree_paths(&oid).unwrap_err().to_string();
    assert!(err.contains("TreePaths"), "{err}");
    // 断ったあとも、つながりは使える。
    assert_eq!(backend.head().unwrap(), Some(oid));

    // 画面を出すのに要る要求がなければ、つながない。
    theirs.retain(|f| f != "Refs");
    let Err(err) = RemoteBackend::connect(serve(theirs)) else {
        panic!("必須の要求がないのにつながった");
    };
    assert!(err.to_string().contains("Refs"), "{err}");
}

/// 確かめる FE の要求だけが、同じつながりの先でもプログラムを止めて動く。
#[cfg(unix)]
#[test]
fn programs_wait_only_for_the_front_ends_that_ask() {
    use amonhen_model::ProgramsHeld;
    use amonhen_model::repo_programs::with_asks;
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path().join("repo");
    std::fs::create_dir(&dir).unwrap();
    init(&dir);
    commit(&dir, "a.txt", "one", "one");
    let ran = tmp.path().join("ran");
    let program = format!("echo x >> '{}'; false", ran.display());
    git(&dir, &["config", "core.fsmonitor", &program]);
    let _ = std::fs::remove_file(&ran);
    std::fs::write(dir.join("a.txt"), "two").unwrap();

    let backend = remote_backend(&dir);
    with_asks(true, || {
        let state = backend.operations().unwrap().repository_programs().unwrap();
        assert!(state.held);
        assert_eq!(state.programs[0].name, "core.fsmonitor");
        assert_eq!(backend.status().unwrap().entries.len(), 1);
        let refused = backend.stage(&["a.txt"]).unwrap_err().to_string();
        assert!(ProgramsHeld::is(&refused), "{refused}");
        // 文は、頼んだ FE の言語で届く。
        use amonhen_model::i18n::{Lang, with};
        let refused = with(Lang::Ja, || {
            backend.stage(&["a.txt"]).unwrap_err().to_string()
        });
        assert_eq!(
            refused,
            with(Lang::Ja, || ProgramsHeld::error().to_string())
        );
        assert!(!ran.exists());
    });
    backend.status().unwrap();
    assert!(ran.exists());
}
