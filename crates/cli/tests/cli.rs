//! `amonhen` を実際に起動して確かめる。
#![allow(clippy::disallowed_methods)] // テストの git などはそのまま起動する

use std::path::Path;
use std::process::Command;
#[cfg(unix)]
use std::process::Stdio;

fn git(dir: &Path, args: &[&str]) {
    amonhen_model::testing::isolate_from_user_settings();
    let ok = Command::new("git")
        .current_dir(dir)
        .args(args)
        .status()
        .unwrap()
        .success();
    assert!(ok, "git {args:?}");
    // CLI が動かす git は利用者の global の設定を読む。そこでコミットに署名すると、並べて走らせたときに gpg が
    // 失敗することがある。
    if args.first() == Some(&"init") {
        for key in ["commit.gpgsign", "tag.gpgsign"] {
            git(dir, &["config", key, "false"]);
        }
    }
}

fn commit(dir: &Path, file: &str, message: &str) {
    std::fs::write(dir.join(file), message).unwrap();
    git(dir, &["add", "."]);
    git(dir, &["commit", "-q", "-m", message]);
}

fn amonhen(home: &Path, args: &[&str]) -> (String, i32) {
    // キャッシュは試験の中に置く（手元のアプリのキャッシュに混ぜない）。
    let out = Command::new(env!("CARGO_BIN_EXE_amonhen"))
        .env("AMONHEN_LANG", "en")
        .env("HOME", home)
        .args(args)
        .output()
        .unwrap();
    let text =
        String::from_utf8_lossy(&out.stdout).into_owned() + &String::from_utf8_lossy(&out.stderr);
    (text, out.status.code().unwrap_or(-1))
}

/// main に、topic を取り込んだ merge がある。
fn repository() -> tempfile::TempDir {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path();
    git(dir, &["init", "-q"]);
    git(dir, &["symbolic-ref", "HEAD", "refs/heads/main"]);
    git(dir, &["config", "user.name", "a"]);
    git(dir, &["config", "user.email", "a@example.com"]);
    commit(dir, "a.txt", "first");
    git(dir, &["switch", "-q", "-c", "topic"]);
    commit(dir, "t.txt", "topic work");
    git(dir, &["switch", "-q", "main"]);
    commit(dir, "m.txt", "main work");
    git(
        dir,
        &["merge", "-q", "--no-ff", "-m", "merge topic", "topic"],
    );
    tmp
}

#[test]
fn log_draws_the_branch_and_the_merge() {
    let repo = repository();
    let home = tempfile::tempdir().unwrap();
    let path = repo.path().to_str().unwrap();
    let (out, code) = amonhen(home.path(), &["log", "-C", path, "--color=never"]);
    assert_eq!(code, 0, "{out}");
    let lines: Vec<&str> = out.lines().collect();
    assert!(
        lines[0].starts_with('◉') || lines[0].starts_with('◆'),
        "{out}"
    );
    assert!(
        lines[0].contains("(HEAD → main)") && lines[0].contains("merge topic"),
        "{out}"
    );
    assert!(out.contains("├─╮"), "枝分かれのつなぎ:\n{out}");
    assert!(out.contains("╯"), "合流のつなぎ:\n{out}");
    assert!(out.contains("topic work") && out.contains("first"), "{out}");

    // 折りたたむと、topic の側は merge の数になる。
    let (out, _) = amonhen(home.path(), &["log", "-C", path, "--fold", "--color=never"]);
    assert!(!out.contains("topic work"), "{out}");
    assert!(out.contains("1 folded"), "{out}");

    // 検索はグラフなしで、合うものだけ。
    let (out, _) = amonhen(
        home.path(),
        &["log", "-C", path, "--color=never", "subject:topic"],
    );
    assert_eq!(out.lines().count(), 2, "{out}");
}

/// shallow clone の log は、最後に古い履歴を取得していないと添える。`run` で取り足せる。
#[test]
fn log_notes_where_a_shallow_clone_stops() {
    let src = repository();
    let tmp = tempfile::tempdir().unwrap();
    let home = tempfile::tempdir().unwrap();
    // --depth はパスの clone では効かないので file:// にする（Windows は file:///C:/…）。
    let path = src.path().to_str().unwrap().replace('\\', "/");
    let url = if path.starts_with('/') {
        format!("file://{path}")
    } else {
        format!("file:///{path}")
    };
    git(
        tmp.path(),
        &["clone", "-q", "--depth", "1", &url, "shallow"],
    );
    let dir = tmp.path().join("shallow");
    let dir = dir.to_str().unwrap();
    let (out, code) = amonhen(home.path(), &["log", "-C", dir, "--color=never"]);
    assert_eq!(code, 0, "{out}");
    assert!(out.contains("merge topic"), "{out}");
    assert!(out.contains("Older history isn’t fetched"), "{out}");
    let (out, code) = amonhen(home.path(), &["status", "-C", dir, "--color=never"]);
    assert_eq!(code, 0, "{out}");
    assert!(out.contains("shallow clone"), "{out}");

    let (out, code) = amonhen(home.path(), &["run", "-C", dir, r#"{"op":"unshallow"}"#]);
    assert_eq!(code, 0, "{out}");
    let (out, _) = amonhen(home.path(), &["log", "-C", dir, "--color=never"]);
    assert!(out.contains("first"), "{out}");
    assert!(!out.contains("Older history"), "{out}");
    let (out, _) = amonhen(home.path(), &["status", "-C", dir, "--color=never"]);
    assert!(!out.contains("shallow clone"), "{out}");
}

/// clone の --depth・--filter を git に渡す。おかしな引数は使い方を出して断る。
#[test]
fn clones_with_depth_and_filter() {
    let src = repository();
    git(src.path(), &["config", "uploadpack.allowFilter", "true"]);
    // 古い git は、取り出しに要る blob を ID で取りにくる。
    git(
        src.path(),
        &["config", "uploadpack.allowAnySHA1InWant", "true"],
    );
    let tmp = tempfile::tempdir().unwrap();
    let home = tempfile::tempdir().unwrap();
    let path = src.path().to_str().unwrap().replace('\\', "/");
    let url = if path.starts_with('/') {
        format!("file://{path}")
    } else {
        format!("file:///{path}")
    };
    let dest = tmp.path().join("both");
    let dest = dest.to_str().unwrap();
    let (out, code) = amonhen(
        home.path(),
        &["clone", "--depth=1", "--filter", "blob:none", &url, dest],
    );
    assert_eq!(code, 0, "{out}");
    assert!(tmp.path().join("both/.git/shallow").exists());
    let (out, _) = amonhen(home.path(), &["status", "-C", dest, "--color=never"]);
    assert!(out.contains("shallow clone"), "{out}");
    assert!(out.contains("partial clone (blob:none)"), "{out}");

    for args in [
        &["clone", "--depth", "x", &url][..],
        &["clone", "--shallow", &url],
    ] {
        let (out, code) = amonhen(home.path(), args);
        assert_ne!(code, 0, "{out}");
        assert!(out.contains("usage:"), "{out}");
    }
}

#[test]
fn undo_and_merge_file() {
    let repo = repository();
    let home = tempfile::tempdir().unwrap();
    let path = repo.path().to_str().unwrap();
    let (out, code) = amonhen(home.path(), &["undo", "-C", path, "--peek"]);
    assert_eq!(code, 0, "{out}");
    assert!(out.contains("Nothing to undo"), "{out}");

    // 片側だけが変えたコンフリクトは、間違えようのない規則で解ける。両側が変えたものは残る。
    let file = repo.path().join("conflict.txt");
    std::fs::write(
        &file,
        "<<<<<<< ours\nsame\n||||||| base\nold\n=======\nsame\n>>>>>>> theirs\n\
         <<<<<<< ours\nx = 1\n||||||| base\nx = 0\n=======\nx = 2\n>>>>>>> theirs\n",
    )
    .unwrap();
    let file = file.to_str().unwrap();
    let (out, code) = amonhen(home.path(), &["merge-file", file]);
    assert_eq!(code, 1, "残りがあれば 1: {out}");
    assert!(out.contains("resolved 1 of 2 conflicts, 1 left"), "{out}");
    assert!(std::fs::read_to_string(file).unwrap().starts_with("same\n"));

    let (out, code) = amonhen(home.path(), &["log", "-C", "/"]);
    assert_eq!(code, 2, "{out}");
}

#[test]
fn merge_check_lists_the_files_that_would_conflict() {
    let repo = repository();
    let dir = repo.path();
    let home = tempfile::tempdir().unwrap();
    let path = dir.to_str().unwrap();
    git(dir, &["switch", "-q", "-c", "other", "main~2"]);
    commit(dir, "m.txt", "other work");
    git(dir, &["switch", "-q", "main"]);
    let (conflicts, conflicts_code) = amonhen(home.path(), &["merge-check", "-C", path, "other"]);
    let (json, _) = amonhen(home.path(), &["merge-check", "-C", path, "--json", "other"]);
    let (clean, clean_code) = amonhen(
        home.path(),
        &["merge-check", "-C", path, "--into", "topic", "main"],
    );
    if amonhen_backend_cli::git_version().is_none_or(|(a, b, _)| (a, b) >= (2, 38)) {
        assert_eq!(conflicts_code, 1, "{conflicts}");
        assert!(
            conflicts.contains("Merging other into HEAD would conflict in 1 file:\n  m.txt"),
            "{conflicts}"
        );
        assert_eq!(
            json.trim(),
            r#"{"conflicts":["m.txt"],"steps":[{"conflicts":["m.txt"],"rev":"other"}]}"#
        );
        assert_eq!(clean_code, 0, "{clean}");
        assert!(
            clean.contains("main merges into topic without conflicts"),
            "{clean}"
        );
    } else {
        // 古い git ではわからない。
        assert_eq!(conflicts_code, 2, "{conflicts}");
        assert!(conflicts.contains("git 2.38 or newer"), "{conflicts}");
        assert_eq!(json.trim(), r#"{"conflicts":null,"steps":null}"#);
        assert_eq!(clean_code, 2, "{clean}");
    }
    let (status, _) = amonhen(home.path(), &["status", "-C", path, "--json"]);
    assert!(
        !status.contains("m.txt"),
        "作業ツリーには触らない: {status}"
    );
}

#[test]
fn merge_check_follows_each_branch_of_an_octopus() {
    let repo = repository();
    let dir = repo.path();
    let home = tempfile::tempdir().unwrap();
    let path = dir.to_str().unwrap();
    for (name, file) in [("a", "a.txt"), ("b", "b.txt"), ("x", "m.txt")] {
        git(dir, &["switch", "-q", "-c", name, "main~2"]);
        commit(dir, file, name);
    }
    git(dir, &["switch", "-q", "main"]);
    let (out, code) = amonhen(home.path(), &["merge-check", "-C", path, "a", "x", "b"]);
    if amonhen_backend_cli::git_version().is_none_or(|(a, b, _)| (a, b) >= (2, 38)) {
        assert_eq!(code, 1, "{out}");
        assert!(
            out.contains("Merging a, x, b into HEAD would conflict in 1 file:\n  x:\n    m.txt"),
            "{out}"
        );
        assert!(out.contains("put the one that conflicts last"), "{out}");
        let (out, code) = amonhen(home.path(), &["merge-check", "-C", path, "a", "b", "x"]);
        assert_eq!(code, 1, "{out}");
        assert!(!out.contains("put the one that conflicts last"), "{out}");
    } else {
        assert_eq!(code, 2, "{out}");
    }
}

#[test]
fn status_notes_conflicts_without_markers() {
    let repo = repository();
    let dir = repo.path();
    let home = tempfile::tempdir().unwrap();
    let path = dir.to_str().unwrap();
    git(dir, &["switch", "-q", "-c", "other", "main~1"]);
    commit(dir, "c.txt", "other");
    commit(dir, "d.txt", "other");
    git(dir, &["switch", "-q", "main"]);
    commit(dir, "c.txt", "main");
    commit(dir, "d.txt", "main");
    let ok = Command::new("git")
        .current_dir(dir)
        .args(["merge", "-q", "other"])
        .status()
        .unwrap()
        .success();
    assert!(!ok, "コンフリクトする");
    // c.txt はほかのエディタで直した（stage していない）。d.txt はマーカーが残っている。
    std::fs::write(dir.join("c.txt"), "both").unwrap();
    let (out, code) = amonhen(home.path(), &["status", "-C", path, "--color=never"]);
    assert_eq!(code, 0, "{out}");
    assert!(out.contains("AA c.txt  (no conflict markers)\n"), "{out}");
    assert!(out.contains("AA d.txt\n"), "{out}");
    let (json, _) = amonhen(home.path(), &["status", "-C", path, "--json"]);
    let status: serde_json::Value = serde_json::from_str(&json).unwrap();
    let entry = |p: &str| {
        status["entries"]
            .as_array()
            .unwrap()
            .iter()
            .find(|e| e["path"] == p)
            .unwrap()
            .clone()
    };
    assert_eq!(entry("c.txt")["markers"], 0, "{json}");
    assert_eq!(entry("c.txt")["rerere"], false, "{json}");
    assert_eq!(entry("d.txt")["markers"], 1, "{json}");
}

#[test]
fn range_diff_compares_a_branch_with_its_previous_version() {
    let repo = repository();
    let dir = repo.path();
    let home = tempfile::tempdir().unwrap();
    let path = dir.to_str().unwrap();
    git(dir, &["switch", "-q", "-c", "series", "main~1"]);
    commit(dir, "s1.txt", "one");
    commit(dir, "s2.txt", "two");
    let (out, code) = amonhen(home.path(), &["range-diff", "-C", path, "--previous"]);
    assert_eq!(code, 0, "{out}");
    assert!(out.contains("hasn’t been rewritten"), "{out}");

    // 2 つ目を落として main に載せ直す。
    git(dir, &["reset", "-q", "--hard", "HEAD~1"]);
    git(dir, &["rebase", "-q", "main"]);
    let (out, code) = amonhen(
        home.path(),
        &["range-diff", "-C", path, "--previous", "--color=never"],
    );
    assert_eq!(code, 0, "{out}");
    assert!(out.starts_with("series@{1} → series: rebase"), "{out}");
    assert!(out.contains("1:  ") && out.contains(" = 1:  "), "{out}");
    let (json, _) = amonhen(
        home.path(),
        &[
            "range-diff",
            "-C",
            path,
            "--json",
            "main",
            "series@{2}",
            "series",
        ],
    );
    let v: serde_json::Value = serde_json::from_str(&json).unwrap();
    let statuses: Vec<&str> = v["pairs"]
        .as_array()
        .unwrap()
        .iter()
        .map(|p| p["status"].as_str().unwrap())
        .collect();
    assert_eq!(statuses, ["same", "removed"], "{json}");
    assert_eq!(v["previous"], serde_json::Value::Null);

    let (out, code) = amonhen(home.path(), &["range-diff", "-C", path]);
    assert_ne!(code, 0, "{out}");
}

#[test]
fn worktree_lists_adds_and_removes() {
    let repo = repository();
    let home = tempfile::tempdir().unwrap();
    let path = repo.path().to_str().unwrap();
    let wt = repo.path().join(".worktrees").join("topic");
    let wt = wt.to_str().unwrap();
    let (out, code) = amonhen(
        home.path(),
        &["worktree", "-C", path, "add", wt, "-b", "wt-topic"],
    );
    assert_eq!(code, 0, "{out}");
    let (out, code) = amonhen(home.path(), &["worktree", "-C", path, "list"]);
    assert_eq!(code, 0, "{out}");
    assert!(
        out.contains("[wt-topic]") && out.contains("(current)"),
        "{out}"
    );
    // --changes で、それぞれの変更の数を出す。
    std::fs::write(Path::new(wt).join("new.txt"), "x").unwrap();
    let (out, code) = amonhen(home.path(), &["worktree", "-C", path, "list", "--changes"]);
    assert_eq!(code, 0, "{out}");
    assert!(out.contains("1 changed"), "{out}");
    std::fs::remove_file(Path::new(wt).join("new.txt")).unwrap();
    // 開いた worktree が「現在」になる（git と同じく、実行した場所の worktree）。
    let (out, _) = amonhen(home.path(), &["worktree", "-C", wt, "list", "--json"]);
    let list: serde_json::Value = serde_json::from_str(&out).unwrap();
    assert_eq!(list[1]["current"], true, "{out}");
    let (out, code) = amonhen(home.path(), &["worktree", "-C", path, "remove", wt]);
    assert_eq!(code, 0, "{out}");
    let (out, _) = amonhen(home.path(), &["worktree", "-C", path, "list"]);
    assert!(!out.contains("[wt-topic]"), "{out}");
}

/// 3 つの開き方（手元で直接・`daemon:`・`ssh://`）で、同じ命令が同じように動く。CLI は VSCode 拡張やほかの FE の
/// 試金石なので、daemon・SSH の難所（コアに任せる操作・共有メモリの差分・知らせ）を全部通す。
#[cfg(unix)]
#[test]
fn works_the_same_directly_through_the_daemon_and_over_ssh() {
    let tmp = tempfile::tempdir().unwrap();
    let repo = tmp.path().join("repo");
    std::fs::create_dir(&repo).unwrap();
    git(&repo, &["init", "-q"]);
    git(&repo, &["symbolic-ref", "HEAD", "refs/heads/main"]);
    git(&repo, &["config", "user.name", "a"]);
    git(&repo, &["config", "user.email", "a@example.com"]);
    std::fs::write(repo.join("f.txt"), "a\nb\nc\nd\ne\n").unwrap();
    git(&repo, &["add", "."]);
    git(&repo, &["commit", "-q", "-m", "first"]);
    // 署名のない注釈付きのタグと、（中身の壊れた）署名の付いたタグ。
    git(&repo, &["tag", "-a", "-m", "plain", "plain"]);
    let head = Command::new("git")
        .current_dir(&repo)
        .args(["rev-parse", "HEAD"])
        .output()
        .unwrap();
    let signed = format!(
        "object {}\ntype commit\ntag signed\ntagger a <a@example.com> 1 +0000\n\nsigned\n-----BEGIN PGP SIGNATURE-----\nabc\n-----END PGP SIGNATURE-----\n",
        String::from_utf8_lossy(&head.stdout).trim()
    );
    std::fs::write(tmp.path().join("signed.tag"), signed).unwrap();
    let id = Command::new("git")
        .current_dir(&repo)
        .args(["hash-object", "-t", "tag", "-w"])
        .arg(tmp.path().join("signed.tag"))
        .output()
        .unwrap();
    git(
        &repo,
        &[
            "update-ref",
            "refs/tags/signed",
            String::from_utf8_lossy(&id.stdout).trim(),
        ],
    );
    let env = Env::new(tmp.path());
    let repo = repo.canonicalize().unwrap();
    let path = repo.to_str().unwrap().to_owned();
    let locations = [
        path.clone(),
        format!("daemon:{path}"),
        format!("ssh://dev{path}"),
    ];
    let mut shown = Vec::new();
    for (i, at) in locations.iter().enumerate() {
        let at = at.as_str();
        if i > 0 {
            std::fs::write(repo.join("f.txt"), "a\nb\nc\nd\ne\n").unwrap();
            git(&repo, &["commit", "-q", "-am", &format!("reset {i}")]);
        }
        // 2 行目と 5 行目を変える。
        std::fs::write(repo.join("f.txt"), "a\nB\nc\nd\nE\n").unwrap();
        let status = env.json(&["status", "-C", at, "--json"]);
        assert_eq!(status["entries"][0]["path"], "f.txt", "{at}: {status}");
        assert_eq!(status["entries"][0]["worktree"], "M", "{at}: {status}");

        // 行ごとに stage する（b → B だけ）。
        let diff = env.json(&["diff", "-C", at, "--combined", "--json"]);
        let rows = diff[0]["rows"].as_array().unwrap();
        let picked: Vec<String> = rows
            .iter()
            .enumerate()
            .filter(|(_, r)| r["text"] == "b" || r["text"] == "B")
            .map(|(n, _)| n.to_string())
            .collect();
        assert_eq!(picked.len(), 2, "{at}: {diff}");
        env.ok(&["stage", "-C", at, "--rows", &picked.join(","), "f.txt"]);
        let staged = env.json(&["diff", "-C", at, "--staged", "--json"]);
        let texts: Vec<&str> = staged[0]["rows"]
            .as_array()
            .unwrap()
            .iter()
            .filter(|r| r["kind"] != "context" && r["kind"] != "hunk")
            .map(|r| r["text"].as_str().unwrap())
            .collect();
        assert_eq!(texts, ["b", "B"], "{at}: {staged}");

        // 打ち間違えた名前は、空の差分ではなくエラーに（`--` の後ならパスとして扱う）。SSH 先の作業ツリーは手元から
        // 見えないので確かめない。
        let typo = env
            .command(&["diff", "-C", at, "no-such", "--json"])
            .output()
            .unwrap();
        assert_eq!(typo.status.success(), at.starts_with("ssh://"), "{at}");
        if !typo.status.success() {
            let text = String::from_utf8_lossy(&typo.stderr);
            assert!(text.contains("no-such is neither a commit"), "{at}: {text}");
        }
        assert_eq!(
            env.json(&["diff", "-C", at, "--", "no-such", "--json"]),
            serde_json::json!([])
        );

        // コミットし、残りの変更は捨てて、Undo で戻す。
        let message = format!("change {i}");
        let committed = env.json(&["commit", "-C", at, "-m", &message, "--json"]);
        assert_eq!(committed["ok"], true, "{at}: {committed}");
        env.ok(&["discard", "-C", at, "f.txt"]);
        assert_eq!(
            std::fs::read_to_string(repo.join("f.txt")).unwrap(),
            "a\nB\nc\nd\ne\n",
            "{at}"
        );
        env.ok(&["undo", "-C", at]);
        assert_eq!(
            std::fs::read_to_string(repo.join("f.txt")).unwrap(),
            "a\nB\nc\nd\nE\n",
            "{at}"
        );
        git(&repo, &["checkout", "--", "f.txt"]);

        let log = env.json(&["log", "-C", at, "--json", "-n", "1"]);
        assert_eq!(log[0]["subject"], message.as_str(), "{at}: {log}");
        assert_eq!(log[0]["refs"][0], "main", "{at}: {log}");
        shown.push(env.json(&["show", "-C", at, "--json", "HEAD~1"]));
        // range-diff: amend で書き換えると、前の版（reflog）と比べられる（SSH 越しでは SSH 先の git が比べる）。
        let amended = Command::new("git")
            .current_dir(&repo)
            .args(["rev-parse", "HEAD"])
            .output()
            .unwrap();
        let amended = String::from_utf8_lossy(&amended.stdout).trim().to_owned();
        git(
            &repo,
            &["commit", "-q", "--amend", "-m", &format!("{message}!")],
        );
        let range = env.json(&["range-diff", "-C", at, "--previous", "--json"]);
        assert_eq!(range["previous"]["old"], amended.as_str(), "{at}: {range}");
        assert!(
            range["pairs"]
                .as_array()
                .unwrap()
                .iter()
                .any(|p| p["old"]["oid"] == amended.as_str()),
            "{at}: {range}"
        );
        let refs = env.json(&["refs", "-C", at, "--json"]);
        assert_eq!(refs["headBranch"], "main", "{at}: {refs}");
        // タグの署名（daemon・SSH 越しでは、タグのオブジェクトを受け取って確かめる）。
        let refs = env.json(&["refs", "-C", at, "--verify", "--json"]);
        let tag = |name: &str| {
            refs["entries"]
                .as_array()
                .unwrap()
                .iter()
                .find(|e| e["name"] == name)
                .unwrap()
                .clone()
        };
        assert!(tag("plain")["signature"].is_null(), "{at}: {refs}");
        assert_eq!(tag("signed")["signed"], "gpg", "{at}: {refs}");
        assert_eq!(tag("signed")["signature"]["status"], "E", "{at}: {refs}");
        // show: コミットを指すタグと、その署名。
        let show = env.json(&["show", "-C", at, "--json", "--no-patch", "signed"]);
        let tags = show["tags"].as_array().unwrap();
        assert_eq!(tags.len(), 2, "{at}: {show}");
        let signed = tags.iter().find(|t| t["name"] == "signed").unwrap();
        assert_eq!(signed["signature"]["status"], "E", "{at}: {show}");
        assert!(show["signature"].is_null(), "{at}: {show}");

        // 命令の窓口: 1 行 1 命令で、1 行ずつ答える。
        let branch = format!("b{i}");
        let replies = env.stdin(
            &["run", "-C", at],
            &format!("{{\"op\":\"undoPeek\"}}\n{{\"op\":\"createBranch\",\"name\":\"{branch}\",\"start\":\"main\",\"checkout\":false}}\n{{\"op\":\"nope\"}}\n"),
        );
        let replies: Vec<serde_json::Value> = replies
            .lines()
            .map(|l| serde_json::from_str(l).unwrap())
            .collect();
        assert_eq!(replies.len(), 3, "{at}: {replies:?}");
        assert_eq!(replies[1]["ok"], true, "{at}: {replies:?}");
        assert_eq!(replies[2]["ok"], false, "{at}: {replies:?}");

        // 知らせ: つないだまま、作業ツリーとブランチの変化を受ける。
        let mut watch = env.spawn(&["watch", "-C", at, "--json"]);
        let lines = watch.lines();
        assert!(
            lines
                .recv_timeout(std::time::Duration::from_secs(20))
                .is_ok(),
            "{at}: 最初の様子が出ない"
        );
        std::fs::write(repo.join("f.txt"), "changed\n").unwrap();
        watch.expect(&lines, "worktree", at);
        git(&repo, &["checkout", "--", "f.txt"]);
        git(&repo, &["branch", &format!("w{i}")]);
        watch.expect(&lines, "refs", at);
        watch.stop();
    }
    // daemon 越しと SSH 越しで、同じ中身のコミット（「reset」）は同じに見える。
    for key in ["rows", "files", "changes"] {
        assert!(
            shown[1][key].as_array().is_some_and(|a| !a.is_empty()),
            "{key}: {}",
            shown[1]
        );
        assert_eq!(shown[1][key], shown[2][key], "{key}");
    }
}

/// mailmap はリポジトリのある側で読み、3 つの開き方のどれでも、History・検索・詳細・File History の人を置き換える。
/// 変えたら、History を作り直さずに次から新しい名前になる（SSH 先は変化の知らせか、しばらく経って聞き直す）。
#[cfg(unix)]
#[test]
fn shows_mailmap_names_directly_through_the_daemon_and_over_ssh() {
    let tmp = tempfile::tempdir().unwrap();
    let repo = tmp.path().join("repo");
    std::fs::create_dir(&repo).unwrap();
    git(&repo, &["init", "-q"]);
    git(&repo, &["symbolic-ref", "HEAD", "refs/heads/main"]);
    git(&repo, &["config", "user.name", "a"]);
    git(&repo, &["config", "user.email", "a@example.com"]);
    std::fs::write(repo.join("f.txt"), "a\n").unwrap();
    git(&repo, &["add", "."]);
    git(&repo, &["commit", "-q", "-m", "first"]);
    let env = Env::new(tmp.path());
    let repo = repo.canonicalize().unwrap();
    let path = repo.to_str().unwrap().to_owned();
    for at in [
        path.clone(),
        format!("daemon:{path}"),
        format!("ssh://dev{path}"),
    ] {
        let at = at.as_str();
        std::fs::write(
            repo.join(".mailmap"),
            "Ann Example <ann@example.com> <a@example.com>\n",
        )
        .unwrap();
        let author = || env.json(&["log", "-C", at, "--json"])[0].clone();
        // 前の開き方で変えた mailmap を、SSH 先ではしばらく覚えていることがある。
        let wait_for = |name: &str| {
            let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
            loop {
                let row = author();
                if row["author"] == name || std::time::Instant::now() > deadline {
                    return row;
                }
                std::thread::sleep(std::time::Duration::from_millis(200));
            }
        };
        let row = wait_for("Ann Example");
        assert_eq!(row["author"], "Ann Example", "{at}: {row}");
        assert_eq!(
            row["recordedAuthor"]["email"], "a@example.com",
            "{at}: {row}"
        );
        for query in ["author:ann", "author:a"] {
            let found = env.json(&["log", "-C", at, "--json", query]);
            assert_eq!(
                found.as_array().map(Vec::len),
                Some(1),
                "{at} {query}: {found}"
            );
        }
        let info = env.json(&["show", "-C", at, "HEAD", "--json"]);
        let info = if info["info"].is_object() {
            &info["info"]
        } else {
            &info
        };
        assert_eq!(info["authorEmail"], "ann@example.com", "{at}: {info}");
        assert_eq!(info["recordedAuthor"]["name"], "a", "{at}: {info}");
        let log = env.stdin(
            &["run", "-C", at],
            "{\"op\":\"fileHistory\",\"path\":\"f.txt\"}\n",
        );
        let log: serde_json::Value = serde_json::from_str(log.trim()).unwrap();
        assert_eq!(
            log["info"]["entries"][0]["author"], "Ann Example",
            "{at}: {log}"
        );

        // 変えたら、次から新しい名前。
        std::fs::write(
            repo.join(".mailmap"),
            "Bobby <bobby@example.com> <a@example.com>\n",
        )
        .unwrap();
        let row = wait_for("Bobby");
        assert_eq!(row["author"], "Bobby", "{at}: {row}");
    }
}

/// 書き出したアーカイブは手元に書く（SSH 先からは中身を受け取る）。
#[cfg(unix)]
#[test]
fn exports_an_archive_directly_through_the_daemon_and_over_ssh() {
    let tmp = tempfile::tempdir().unwrap();
    let repo = tmp.path().join("repo");
    std::fs::create_dir_all(repo.join("docs")).unwrap();
    git(&repo, &["init", "-q"]);
    git(&repo, &["config", "user.name", "a"]);
    git(&repo, &["config", "user.email", "a@example.com"]);
    std::fs::write(repo.join("a.txt"), "a\n").unwrap();
    std::fs::write(repo.join("docs/guide.md"), "guide\n").unwrap();
    git(&repo, &["add", "."]);
    git(&repo, &["commit", "-q", "-m", "first"]);
    let env = Env::new(tmp.path());
    let repo = repo.canonicalize().unwrap();
    let path = repo.to_str().unwrap().to_owned();
    for (i, at) in [
        path.clone(),
        format!("daemon:{path}"),
        format!("ssh://dev{path}"),
    ]
    .iter()
    .enumerate()
    {
        let at = at.as_str();
        // 形はファイル名から。書くのはこの機械のファイル（SSH 先でも）。
        let zip = tmp.path().join(format!("app-{i}.zip"));
        let written = env.json(&[
            "archive",
            "-C",
            at,
            "--json",
            "--prefix",
            "app/",
            "-o",
            zip.to_str().unwrap(),
        ]);
        assert_eq!(
            written["size"],
            std::fs::metadata(&zip).unwrap().len(),
            "{at}: {written}"
        );
        assert!(std::fs::read(&zip).unwrap().starts_with(b"PK"), "{at}");
        // 出力を選ばなければ標準出力に tar。`--` の後はパス。
        let tar = env.ok(&["archive", "-C", at, "HEAD", "--", "docs"]);
        assert!(
            tar.contains("docs/guide.md") && !tar.contains("a.txt"),
            "{at}"
        );
    }
}

/// bundle は手元に書く（SSH 先からは中身を受け取る）。git がそのまま clone できる。
#[cfg(unix)]
#[test]
fn saves_a_bundle_directly_through_the_daemon_and_over_ssh() {
    let tmp = tempfile::tempdir().unwrap();
    let repo = tmp.path().join("repo");
    std::fs::create_dir(&repo).unwrap();
    git(&repo, &["init", "-q"]);
    git(&repo, &["symbolic-ref", "HEAD", "refs/heads/main"]);
    git(&repo, &["config", "user.name", "a"]);
    git(&repo, &["config", "user.email", "a@example.com"]);
    commit(&repo, "a.txt", "first");
    git(&repo, &["tag", "v1"]);
    commit(&repo, "b.txt", "second");
    let env = Env::new(tmp.path());
    let repo = repo.canonicalize().unwrap();
    let path = repo.to_str().unwrap().to_owned();
    for (i, at) in [
        path.clone(),
        format!("daemon:{path}"),
        format!("ssh://dev{path}"),
    ]
    .iter()
    .enumerate()
    {
        let at = at.as_str();
        let file = tmp.path().join(format!("all-{i}.bundle"));
        let file = file.to_str().unwrap();
        let written = env.json(&["bundle", "create", "-C", at, "--json", file, "--all"]);
        assert_eq!(written["commits"], 2, "{at}: {written}");
        git(tmp.path(), &["clone", "-q", file, &format!("copy-{i}")]);
        let copy = tmp.path().join(format!("copy-{i}"));
        let log = Command::new("git")
            .current_dir(&copy)
            .args(["log", "--format=%s"])
            .output()
            .unwrap();
        assert_eq!(
            String::from_utf8_lossy(&log.stdout),
            "second\nfirst\n",
            "{at}"
        );
        // `-` なら標準出力に。v1 より後だけ。
        let out = env.ok(&["bundle", "create", "-C", at, "-", "v1..main"]);
        assert!(out.starts_with("# v2 git bundle"), "{at}: {out}");
        // 取り込む（SSH 先にも、中身を送って）。
        let name = format!("usb{i}");
        let fetched = env.json(&["bundle", "fetch", "-C", at, "--json", file, &name]);
        assert_eq!(
            fetched["refs"],
            serde_json::json!([format!("refs/remotes/{name}/main")]),
            "{at}: {fetched}"
        );
    }
}

/// パッチを書き出し（format-patch）、mbox を am で、diff を apply で当て、undo で戻す。3 つの開き方のどれでも、
/// パッチのファイルは手元に置いたまま（SSH 先には中身を送る）。
#[cfg(unix)]
#[test]
fn saves_and_applies_patches_directly_through_the_daemon_and_over_ssh() {
    let tmp = tempfile::tempdir().unwrap();
    let repo = tmp.path().join("repo");
    std::fs::create_dir(&repo).unwrap();
    git(&repo, &["init", "-q"]);
    git(&repo, &["symbolic-ref", "HEAD", "refs/heads/main"]);
    git(&repo, &["config", "user.name", "a"]);
    git(&repo, &["config", "user.email", "a@example.com"]);
    std::fs::write(repo.join("f.txt"), "a\nb\nc\n").unwrap();
    git(&repo, &["add", "."]);
    git(&repo, &["commit", "-q", "-m", "first"]);
    let env = Env::new(tmp.path());
    let repo = repo.canonicalize().unwrap();
    let path = repo.to_str().unwrap().to_owned();
    let subjects = |n: &str| {
        let out = Command::new("git")
            .current_dir(&repo)
            .args(["log", "--format=%s", "-n", n])
            .output()
            .unwrap();
        String::from_utf8_lossy(&out.stdout).trim().to_owned()
    };
    let locations = [
        path.clone(),
        format!("daemon:{path}"),
        format!("ssh://dev{path}"),
    ];
    for (i, at) in locations.iter().enumerate() {
        let at = at.as_str();
        let before = subjects("1");
        commit(&repo, "g.txt", &format!("one {i}"));
        commit(&repo, "h.txt", &format!("two {i}"));
        let out = tmp.path().join(format!("patches-{i}"));
        let out = out.to_str().unwrap();
        let written = env.json(&["format-patch", "-C", at, "--json", "-2", "-o", out]);
        let files: Vec<String> = written["files"]
            .as_array()
            .unwrap()
            .iter()
            .map(|f| f.as_str().unwrap().to_owned())
            .collect();
        assert_eq!(files.len(), 2, "{at}: {written}");
        assert!(
            files[0].ends_with(&format!("0001-one-{i}.patch")),
            "{at}: {written}"
        );
        let stdout = env.ok(&["format-patch", "-C", at, "-1", "--stdout"]);
        assert!(
            stdout.contains(&format!("Subject: [PATCH] two {i}")),
            "{at}: {stdout}"
        );

        git(&repo, &["reset", "-q", "--hard", "HEAD~2"]);
        let mut args = vec!["am", "-C", at, "--check", "--json"];
        args.extend(files.iter().map(String::as_str));
        let check = env.json(&args);
        assert_eq!(check["kind"], "mailbox", "{at}: {check}");
        assert_eq!(check["patches"][1]["subject"], format!("two {i}"), "{at}");
        assert_eq!(check["applies"], true, "{at}: {check}");
        let mut args = vec!["am", "-C", at];
        args.extend(files.iter().map(String::as_str));
        env.ok(&args);
        assert_eq!(subjects("2"), format!("two {i}\none {i}"), "{at}");
        let peek = env.ok(&["undo", "-C", at, "--peek"]);
        assert!(peek.contains("Apply 2 patches"), "{at}: {peek}");
        env.ok(&["undo", "-C", at]);
        assert_eq!(subjects("1"), before, "{at}");

        // diff を作業ツリーに当てて、undo で戻す。
        let diff = tmp.path().join(format!("change-{i}.diff"));
        std::fs::write(
            &diff,
            "diff --git a/f.txt b/f.txt\n--- a/f.txt\n+++ b/f.txt\n@@ -1,3 +1,3 @@\n a\n-b\n+B\n c\n",
        )
        .unwrap();
        env.ok(&["apply", "-C", at, diff.to_str().unwrap()]);
        let f = || std::fs::read_to_string(repo.join("f.txt")).unwrap();
        assert_eq!(f(), "a\nB\nc\n", "{at}");
        env.ok(&["undo", "-C", at]);
        assert_eq!(f(), "a\nb\nc\n", "{at}");

        // 枝分かれしたブランチの範囲は、分かれたところまで（git の main..topic と同じ）。<rev> だけなら <rev>..HEAD。
        let topic = format!("topic-{i}");
        git(&repo, &["switch", "-q", "-c", &topic]);
        commit(&repo, "t.txt", &format!("topic {i}"));
        git(&repo, &["switch", "-q", "main"]);
        commit(&repo, "m.txt", &format!("main {i}"));
        for (range, subject) in [
            (format!("main..{topic}"), format!("topic-{i}")),
            (topic.clone(), format!("main-{i}")),
        ] {
            let out = tmp.path().join(format!("range-{i}-{subject}"));
            let args = [
                "format-patch",
                "-C",
                at,
                "--json",
                "-o",
                out.to_str().unwrap(),
                &range,
            ];
            let written = env.json(&args);
            let files = written["files"].as_array().unwrap();
            assert_eq!(files.len(), 1, "{at} {range}: {written}");
            assert!(
                files[0]
                    .as_str()
                    .unwrap()
                    .ends_with(&format!("0001-{subject}.patch")),
                "{at} {range}: {written}"
            );
        }
        commit(&repo, "d.txt", &format!("diff {i}"));
    }
}

/// SSH 先にエンジンを送るときは聞く。端末がなく `--send-engine` もなければ、送らずにやめる（理由に印は出さない）。
#[cfg(unix)]
#[test]
fn asks_before_sending_the_engine_over_ssh() {
    let tmp = tempfile::tempdir().unwrap();
    let repo = tmp.path().join("repo");
    std::fs::create_dir(&repo).unwrap();
    git(&repo, &["init", "-q"]);
    git(&repo, &["symbolic-ref", "HEAD", "refs/heads/main"]);
    git(&repo, &["config", "user.name", "a"]);
    git(&repo, &["config", "user.email", "a@example.com"]);
    git(&repo, &["commit", "-q", "--allow-empty", "-m", "first"]);
    let env = Env::new(tmp.path());
    let at = format!("ssh://dev{}", repo.display());
    let out = env
        .asking(&["log", "-C", &at])
        .stdin(std::process::Stdio::null())
        .output()
        .unwrap();
    let text = String::from_utf8_lossy(&out.stderr);
    assert!(!out.status.success(), "{text}");
    assert!(
        text.contains("needs to send its engine") && !text.contains("[amonhen:"),
        "{text}"
    );
    assert!(!tmp.path().join("remote-home/.local/share/amonhen").exists());
    let shown = env.ok(&["log", "-C", &at]);
    assert!(shown.contains("first"), "{shown}");
}

#[cfg(unix)]
/// 試験の中だけで動く環境（ホーム・共有の daemon のソケット・偽の ssh）。
struct Env {
    home: std::path::PathBuf,
    socket_dir: std::path::PathBuf,
    ssh: std::path::PathBuf,
    daemons: std::path::PathBuf,
    daemon: std::path::PathBuf,
}

#[cfg(unix)]
impl Env {
    fn new(dir: &Path) -> Self {
        let home = dir.join("home");
        let remote_home = dir.join("remote-home");
        let socket_dir = dir.join("s");
        let daemons = dir.join("daemons");
        for d in [&home, &remote_home, &socket_dir, &daemons] {
            std::fs::create_dir(d).unwrap();
        }
        // エンジンは 1 つの実行ファイル: daemon にも、SSH 先に送るものにも、この CLI を使う。
        let daemon = std::path::PathBuf::from(env!("CARGO_BIN_EXE_amonhen"));
        std::fs::copy(
            &daemon,
            daemons.join(format!("amonhen-{}", amonhen_remote::ssh::local_platform())),
        )
        .unwrap();
        let ssh = dir.join("fake-ssh");
        // ssh の代わり: 指定を読み飛ばし、ホスト名を捨て、SSH 先のホームで命令を実行する。
        std::fs::write(
            &ssh,
            format!(
                "#!/bin/sh\nwhile [ $# -gt 0 ]; do\n    case \"$1\" in\n        -T) shift ;;\n        -o|-p) shift 2 ;;\n        *) break ;;\n    esac\ndone\nshift\nexec env -i HOME='{0}' PATH='{0}/bin:/usr/bin:/bin' sh -c \"$*\"\n",
                remote_home.display()
            ),
        )
        .unwrap();
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&ssh, std::fs::Permissions::from_mode(0o755)).unwrap();
        Self {
            home,
            socket_dir,
            ssh,
            daemons,
            daemon,
        }
    }

    fn command(&self, args: &[&str]) -> Command {
        // 端末がないので、SSH 先にエンジンを送ってよいかは聞けない。聞かずに送る（`--` より前に）。
        let mut all = vec!["--send-engine"];
        all.extend_from_slice(args);
        self.asking(&all)
    }

    /// `--send-engine` なしで（送るなら利用者に聞く）。
    fn asking(&self, args: &[&str]) -> Command {
        let mut c = Command::new(env!("CARGO_BIN_EXE_amonhen"));
        c.args(args)
            .env("AMONHEN_LANG", "en")
            .env("HOME", &self.home)
            .env("AMONHEN_DAEMON_DIR", &self.socket_dir)
            .env("AMONHEN_DAEMON", &self.daemon)
            .env("AMONHEN_SSH", &self.ssh)
            .env("AMONHEN_ENGINES", &self.daemons);
        c
    }

    fn ok(&self, args: &[&str]) -> String {
        let out = self.command(args).output().unwrap();
        let text = String::from_utf8_lossy(&out.stdout).into_owned()
            + &String::from_utf8_lossy(&out.stderr);
        assert!(out.status.success(), "{args:?}: {text}");
        text
    }

    fn json(&self, args: &[&str]) -> serde_json::Value {
        let text = self.ok(args);
        serde_json::from_str(&text).unwrap_or_else(|e| panic!("{args:?}: {e}: {text}"))
    }

    fn stdin(&self, args: &[&str], input: &str) -> String {
        use std::io::Write;
        let mut child = self
            .command(args)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .spawn()
            .unwrap();
        child
            .stdin
            .take()
            .unwrap()
            .write_all(input.as_bytes())
            .unwrap();
        let out = child.wait_with_output().unwrap();
        assert!(out.status.success(), "{args:?}");
        String::from_utf8_lossy(&out.stdout).into_owned()
    }

    fn spawn(&self, args: &[&str]) -> Watch {
        Watch(self.command(args).stdout(Stdio::piped()).spawn().unwrap())
    }
}

#[cfg(unix)]
impl Drop for Env {
    /// 試験が失敗しても、試験の共有の daemon を残さない。
    fn drop(&mut self) {
        let _ = self.command(&["daemon", "stop"]).output();
    }
}

/// 起動した `amonhen watch`。試験が途中で失敗しても止める（残ると試験の出力を握ったままになる）。
#[cfg(unix)]
struct Watch(std::process::Child);

#[cfg(unix)]
impl Drop for Watch {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

#[cfg(unix)]
impl Watch {
    /// 出力を 1 行ずつ受け取る。
    fn lines(&mut self) -> std::sync::mpsc::Receiver<String> {
        use std::io::BufRead;
        let (tx, rx) = std::sync::mpsc::channel();
        let stdout = self.0.stdout.take().unwrap();
        std::thread::spawn(move || {
            for line in std::io::BufReader::new(stdout)
                .lines()
                .map_while(Result::ok)
            {
                let _ = tx.send(line);
            }
        });
        rx
    }

    /// `change` の知らせを受けるまで待つ。
    fn expect(&self, lines: &std::sync::mpsc::Receiver<String>, change: &str, at: &str) {
        let started = std::time::Instant::now();
        while started.elapsed() < std::time::Duration::from_secs(20) {
            if let Ok(line) = lines.recv_timeout(std::time::Duration::from_secs(1))
                && line.contains(&format!("\"{change}\""))
            {
                return;
            }
        }
        panic!("{at}: {change} の知らせが来ない");
    }

    fn stop(self) {
        drop(self);
    }
}

/// `amonhen install` はエンジンを置き場所に置いて current と ~/.local/bin を張り、`amonhen engine` はそれを daemon に
/// 使うエンジンとして出す。2 回目は置き直さない。
#[cfg(unix)]
#[test]
fn installs_the_engine_and_picks_it_for_the_daemon() {
    let home = tempfile::tempdir().unwrap();
    let run = |args: &[&str]| {
        let out = Command::new(env!("CARGO_BIN_EXE_amonhen"))
            .args(args)
            .env("AMONHEN_LANG", "en")
            .env("HOME", home.path())
            .env_remove("XDG_DATA_HOME")
            .output()
            .unwrap();
        assert!(
            out.status.success(),
            "{args:?}: {}",
            String::from_utf8_lossy(&out.stderr)
        );
        String::from_utf8_lossy(&out.stdout).into_owned()
    };
    let first = run(&["install"]);
    assert!(
        first.contains("Installed") && first.contains("Set current to this version"),
        "{first}"
    );
    let data = home.path().join(".local/share/amonhen");
    let current = data.join("current/amonhen");
    assert!(current.is_file());
    assert_eq!(
        std::fs::read_link(home.path().join(".local/bin/amonhen")).unwrap(),
        current
    );
    let second = run(&["install"]);
    assert!(
        !second.contains("Installed") && second.contains("current is already this version"),
        "{second}"
    );
    assert_eq!(run(&["engine"]).trim(), current.display().to_string());
    // 置いたエンジンは、CLI としても daemon としても動く。
    let version = Command::new(home.path().join(".local/bin/amonhen"))
        .arg("--version")
        .output()
        .unwrap();
    assert!(String::from_utf8_lossy(&version.stdout).contains("(build "));
}

/// 共有の daemon 越し（`-C daemon:<path>`）で、status・stage・commit・log・undo が動く。偽の ssh を使わないので、
/// Windows（名前付きパイプ）でも流れる。
#[test]
fn works_through_the_shared_daemon_on_every_platform() {
    let tmp = tempfile::tempdir().unwrap();
    let repo = tmp.path().join("repo");
    std::fs::create_dir(&repo).unwrap();
    git(&repo, &["init", "-q"]);
    git(&repo, &["symbolic-ref", "HEAD", "refs/heads/main"]);
    git(&repo, &["config", "user.name", "a"]);
    git(&repo, &["config", "user.email", "a@example.com"]);
    git(&repo, &["config", "core.autocrlf", "false"]);
    commit(&repo, "a.txt", "first");
    let home = tmp.path().join("home");
    std::fs::create_dir(&home).unwrap();
    // 試験の daemon は、手元の daemon と分ける（ソケット・パイプの名前と、キャッシュの置き場所）。
    let run = |args: &[&str]| {
        let out = Command::new(env!("CARGO_BIN_EXE_amonhen"))
            .args(args)
            .env("AMONHEN_LANG", "en")
            .env("HOME", &home)
            .env("LOCALAPPDATA", &home)
            .env("AMONHEN_DAEMON_DIR", tmp.path().join("s"))
            .env("AMONHEN_DAEMON", env!("CARGO_BIN_EXE_amonhen"))
            .output()
            .unwrap();
        let text = String::from_utf8_lossy(&out.stdout).into_owned();
        assert!(
            out.status.success(),
            "{args:?}: {text}{}",
            String::from_utf8_lossy(&out.stderr)
        );
        text
    };
    let at = format!("daemon:{}", repo.display());
    std::fs::write(repo.join("a.txt"), "changed\n").unwrap();
    let status = run(&["status", "-C", &at, "--json"]);
    assert!(status.contains(r#""path":"a.txt""#), "{status}");
    run(&["stage", "-C", &at, "a.txt"]);
    run(&["commit", "-C", &at, "-m", "through the daemon"]);
    let log = run(&["log", "-C", &at, "--json", "-n", "1"]);
    assert!(log.contains("through the daemon"), "{log}");
    run(&["undo", "-C", &at]);
    let log = run(&["log", "-C", &at, "--json", "-n", "1"]);
    assert!(log.contains(r#""subject":"first""#), "{log}");
    let status = run(&["daemon", "status", "--json"]);
    assert!(status.contains("\"repos\""), "{status}");
    run(&["daemon", "stop"]);
}

/// 選んだ git がなくても、リポジトリは見つかり、git を選び直せる（git を動かす命令だけが、理由つきで止まる）。
#[test]
fn chooses_the_git_again_when_the_chosen_one_is_missing() {
    let repo = repository();
    let home = tempfile::tempdir().unwrap();
    let path = repo.path().to_str().unwrap();
    let missing = home.path().join("no-such-git").display().to_string();
    // 設定のファイルは、このテストのフォルダに置く（ほかのテストと分ける）。
    let run = |json: &str| {
        let out = Command::new(env!("CARGO_BIN_EXE_amonhen"))
            .env("AMONHEN_LANG", "en")
            .env("HOME", home.path())
            .env("XDG_CONFIG_HOME", home.path())
            .env("APPDATA", home.path())
            .args(["run", "-C", path, json])
            .output()
            .unwrap();
        String::from_utf8_lossy(&out.stdout).into_owned() + &String::from_utf8_lossy(&out.stderr)
    };
    let choose = serde_json::json!({ "op": "setMachineGit", "git": missing }).to_string();
    assert!(run(&choose).contains(r#""ok":true"#));
    let info = run(r#"{"op":"machineGit"}"#);
    assert!(info.contains("isn’t there"), "{info}");
    let set = run(r#"{"op":"configSet","key":"amonhen.check","value":"1"}"#);
    assert!(
        set.contains("isn’t there") && set.contains(r#""ok":false"#),
        "{set}"
    );
    assert!(run(r#"{"op":"setMachineGit"}"#).contains(r#""ok":true"#));
    let set = run(r#"{"op":"configSet","key":"amonhen.check","value":"1"}"#);
    assert!(set.contains(r#""ok":true"#), "{set}");
}

/// git の status が、エンジンを fsmonitor の hook（`amonhen fsmonitor-watchman`）にして、偽の watchman が変わったと
/// 答えたファイルだけを調べる（Linux・BSD の fsmonitor。本物の Watchman は使わない）。
#[cfg(unix)]
#[test]
fn status_asks_watchman_through_the_engine_hook() {
    use std::os::unix::fs::PermissionsExt;
    // hook の版 2（token で聞き直す）は git 2.26 から。古い git ではアプリも Watchman を使わない。
    if amonhen_backend_cli::git_version().is_some_and(|(a, b, _)| (a, b) < (2, 26)) {
        return;
    }
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path().join("repo");
    std::fs::create_dir(&dir).unwrap();
    git(&dir, &["init", "-q"]);
    git(&dir, &["config", "user.name", "a"]);
    git(&dir, &["config", "user.email", "a@example.com"]);
    std::fs::write(dir.join("b.txt"), "b").unwrap();
    commit(&dir, "a.txt", "a");

    // 偽の watchman: 命令を `requests` に足し、`answer` の中身を答える。
    let bin = tmp.path().join("bin");
    std::fs::create_dir(&bin).unwrap();
    let answer = tmp.path().join("answer");
    let watchman = bin.join("watchman");
    std::fs::write(
        &watchman,
        format!(
            "#!/bin/sh\ncat >> '{}'\necho >> '{0}'\ncat '{}'\n",
            tmp.path().join("requests").display(),
            answer.display()
        ),
    )
    .unwrap();
    std::fs::set_permissions(&watchman, std::fs::Permissions::from_mode(0o755)).unwrap();
    let path = std::env::join_paths(
        std::iter::once(bin.clone())
            .chain(std::env::split_paths(&std::env::var_os("PATH").unwrap())),
    )
    .unwrap();
    let hook = format!(
        "core.fsmonitor='{}' fsmonitor-watchman",
        env!("CARGO_BIN_EXE_amonhen")
    );
    let status = |args: &[&str]| {
        let out = Command::new("git")
            .current_dir(&dir)
            .env("PATH", &path)
            .args(["-c", &hook, "-c", "core.fsmonitorHookVersion=2"])
            .args(args)
            .output()
            .unwrap();
        assert!(out.status.success(), "{out:?}");
        String::from_utf8(out.stdout).unwrap()
    };

    // 初めは Watchman も初めて（すべて調べ直す）。index に fsmonitor の印と clock が残る。
    std::fs::write(
        &answer,
        r#"{"clock":"c:1:1","is_fresh_instance":true,"files":[]}"#,
    )
    .unwrap();
    status(&["update-index", "--fsmonitor"]);
    assert_eq!(status(&["status", "--porcelain"]), "");

    // 両方を変えても、watchman が a.txt だけを答えれば、git は a.txt だけを調べる（hook を使った証し）。
    std::fs::write(dir.join("a.txt"), "changed a").unwrap();
    std::fs::write(dir.join("b.txt"), "changed b").unwrap();
    std::fs::write(
        &answer,
        r#"{"clock":"c:1:2","is_fresh_instance":false,"files":["a.txt"]}"#,
    )
    .unwrap();
    assert_eq!(status(&["status", "--porcelain"]), " M a.txt\n");
    // 前に返した clock からの変化を聞いた。
    let requests = std::fs::read_to_string(tmp.path().join("requests")).unwrap();
    assert!(requests.contains(r#""since":"c:1:1""#), "{requests}");
}

#[test]
fn diff_and_show_ignore_whitespace_like_git() {
    let repo = repository();
    let dir = repo.path();
    let home = tempfile::tempdir().unwrap();
    let path = dir.to_str().unwrap();
    std::fs::write(dir.join("ws.txt"), "a\nb\nc\n").unwrap();
    git(dir, &["add", "."]);
    git(dir, &["commit", "-q", "-m", "ws"]);
    std::fs::write(dir.join("ws.txt"), "  a\nb \nC\n").unwrap();
    git(dir, &["commit", "-q", "-am", "reindent"]);
    for (flag, git_flag) in [
        ("-w", "-w"),
        ("-b", "-b"),
        ("--ignore-space-at-eol", "--ignore-space-at-eol"),
    ] {
        let (out, code) = amonhen(home.path(), &["show", "-C", path, flag, "--color=never"]);
        assert_eq!(code, 0, "{out}");
        let expected = Command::new("git")
            .args(["show", git_flag, "--format=", "--no-color"])
            .current_dir(dir)
            .output()
            .unwrap()
            .stdout;
        let expected = String::from_utf8(expected).unwrap();
        // git の見出し（diff --git・index・---・+++）の後ろの hunk が同じ。
        let hunks = &expected[expected.find("@@").unwrap()..];
        assert!(out.ends_with(hunks), "{flag}:\n{out}\n---\n{hunks}");
    }
    std::fs::write(dir.join("ws.txt"), "  a  \nb \nC\nd\n").unwrap();
    let (out, code) = amonhen(home.path(), &["diff", "-C", path, "-w", "--color=never"]);
    assert_eq!(code, 0, "{out}");
    assert!(
        out.ends_with("@@ -1,3 +1,4 @@\n   a  \n b \n C\n+d\n"),
        "{out}"
    );
    let (out, code) = amonhen(home.path(), &["diff", "-C", path, "-w", "--combined"]);
    assert_ne!(code, 0, "{out}");
}

/// `places` は消したフォルダを出さないが、SSH 先の場所（確かめられない）は出す（ペアリングした端末が中継して開く）。
#[test]
fn places_keeps_ssh_locations_and_drops_missing_folders() {
    let home = tempfile::tempdir().unwrap();
    let kept = home.path().join("kept");
    std::fs::create_dir(&kept).unwrap();
    // 設定のフォルダは Windows では APPDATA、ほかでは XDG_CONFIG_HOME（どちらも同じ所に向ける）。
    let base = home.path().join("config");
    let config = base.join("amonhen");
    std::fs::create_dir_all(&config).unwrap();
    let items = serde_json::json!({ "items": [
        { "path": kept.display().to_string() },
        { "path": home.path().join("gone").display().to_string() },
        { "path": "ssh://build/srv/r" },
        { "path": "daemon:ssh://build/srv/s" },
        { "path": format!("daemon:{}", home.path().join("gone2").display()) },
    ], "scanRoots": [
        { "path": kept.display().to_string(), "depth": 2 },
        { "path": home.path().join("gone3").display().to_string() },
        { "path": "ssh://build/srv", "depth": 1, "excludes": ["out"] },
    ] });
    std::fs::write(config.join("bookmarks.json"), items.to_string()).unwrap();
    let out = Command::new(env!("CARGO_BIN_EXE_amonhen"))
        .env("AMONHEN_LANG", "en")
        .env("HOME", home.path())
        .env("XDG_CONFIG_HOME", &base)
        .env("APPDATA", &base)
        .arg("places")
        .output()
        .unwrap();
    assert!(
        out.status.success(),
        "{}",
        String::from_utf8_lossy(&out.stderr)
    );
    let json: serde_json::Value = serde_json::from_slice(&out.stdout).unwrap();
    let paths: Vec<&str> = json["bookmarks"]
        .as_array()
        .unwrap()
        .iter()
        .map(|b| b["path"].as_str().unwrap())
        .collect();
    assert_eq!(
        paths,
        [
            kept.to_str().unwrap(),
            "ssh://build/srv/r",
            "daemon:ssh://build/srv/s"
        ]
    );
    // 探すフォルダも同じ規則。深さと除外の名前も渡す（端末が Mac と同じ規則で探す）。
    let roots = json["scanRoots"].as_array().unwrap();
    assert_eq!(roots.len(), 2, "{roots:?}");
    assert_eq!(roots[0]["path"], kept.to_str().unwrap());
    assert_eq!(roots[0]["depth"], 2);
    assert!(
        roots[0]["excludes"]
            .as_array()
            .is_some_and(|e| !e.is_empty())
    );
    assert_eq!(roots[1]["path"], "ssh://build/srv");
    assert_eq!(roots[1]["depth"], 1);
    assert_eq!(roots[1]["excludes"], serde_json::json!(["out"]));

    // 端末が深さを変える（探すフォルダのときだけ、1〜6）。
    let run = |args: &[&str]| {
        Command::new(env!("CARGO_BIN_EXE_amonhen"))
            .env("AMONHEN_LANG", "en")
            .env("HOME", home.path())
            .env("XDG_CONFIG_HOME", &base)
            .env("APPDATA", &base)
            .args(args)
            .output()
            .unwrap()
    };
    let out = run(&["places", "set-depth", "ssh://build/srv", "4"]);
    assert!(
        out.status.success(),
        "{}",
        String::from_utf8_lossy(&out.stderr)
    );
    assert!(
        !run(&["places", "set-depth", "ssh://build/srv", "9"])
            .status
            .success()
    );
    assert!(
        !run(&["places", "set-depth", "ssh://build/other", "2"])
            .status
            .success()
    );
    let json: serde_json::Value = serde_json::from_slice(&run(&["places"]).stdout).unwrap();
    assert_eq!(json["scanRoots"][1]["depth"], 4);
    assert_eq!(json["scanRoots"][1]["excludes"], serde_json::json!(["out"]));
}

/// リポジトリ自身のフック・設定のプログラムは、許可するまで動かず、書き込みは断られる（共有の daemon のコアでも同じ）。
#[cfg(unix)]
#[test]
fn programs_of_a_repository_wait_until_allowed() {
    use std::os::unix::fs::PermissionsExt;
    let tmp = repository();
    let dir = tmp.path();
    let home = tempfile::tempdir().unwrap();
    let ran = home.path().join("ran");
    let hook = dir.join(".git/hooks/pre-commit");
    std::fs::create_dir_all(hook.parent().unwrap()).unwrap();
    std::fs::write(
        &hook,
        format!("#!/bin/sh\necho hook >> '{}'\n", ran.display()),
    )
    .unwrap();
    std::fs::set_permissions(&hook, std::fs::Permissions::from_mode(0o755)).unwrap();
    let fsmonitor = format!("echo fsmonitor >> '{}'; false", ran.display());
    git(dir, &["config", "core.fsmonitor", &fsmonitor]);
    let _ = std::fs::remove_file(&ran);
    std::fs::write(dir.join("a.txt"), "changed").unwrap();

    let path = dir.to_str().unwrap();
    let call = |args: &[&str]| {
        let mut all = vec![args[0], "-C", path];
        all.extend(&args[1..]);
        amonhen(home.path(), &all)
    };
    let (text, code) = call(&["programs"]);
    assert_eq!(code, 0, "{text}");
    assert!(text.contains("pre-commit (runs when committing)"), "{text}");
    assert!(
        text.contains("core.fsmonitor (runs when looking at changes)"),
        "{text}"
    );
    let (text, code) = call(&["status"]);
    assert_eq!(code, 0, "{text}");
    assert!(
        text.contains("a.txt") && text.contains("are held"),
        "{text}"
    );
    let (text, code) = call(&["commit", "-m", "x"]);
    assert_ne!(code, 0, "{text}");
    assert!(text.contains("amonhen programs allow"), "{text}");
    assert!(!ran.exists());

    let (text, _) = call(&["programs", "allow", "--json"]);
    assert!(text.contains(r#""allowed":true"#), "{text}");
    let (text, code) = call(&["stage", "a.txt"]);
    assert_eq!(code, 0, "{text}");
    let (text, code) = call(&["commit", "-m", "x"]);
    assert_eq!(code, 0, "{text}");
    assert!(std::fs::read_to_string(&ran).unwrap().contains("hook"));
    let (text, _) = call(&["programs", "revoke"]);
    assert!(text.contains("Held."), "{text}");
}
