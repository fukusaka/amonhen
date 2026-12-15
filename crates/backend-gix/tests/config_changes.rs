//! 開いた後に変わった設定を読む（gix は開いたときに一度だけ読むので、`config` が変われば開き直す）。
#![allow(clippy::disallowed_methods)] // テストの git などはそのまま起動する

use std::path::Path;
use std::process::Command;

use amonhen_backend_gix::GixBackend;
use amonhen_model::GitBackend;

fn git(dir: &Path, args: &[&str]) {
    amonhen_model::testing::isolate_from_user_settings();
    let status = Command::new("git")
        .args(args)
        .current_dir(dir)
        .env("GIT_CONFIG_GLOBAL", "/dev/null")
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env("GIT_AUTHOR_NAME", "a")
        .env("GIT_AUTHOR_EMAIL", "a@x")
        .env("GIT_COMMITTER_NAME", "a")
        .env("GIT_COMMITTER_EMAIL", "a@x")
        .status()
        .unwrap();
    assert!(status.success(), "git {args:?}");
}

fn upstream(backend: &GixBackend, branch: &str) -> Option<String> {
    backend
        .refs()
        .unwrap()
        .entries
        .into_iter()
        .find(|e| e.name == branch)
        .and_then(|e| e.detail)
}

/// Publish（`git push --set-upstream`）や端末の `git config` で後から決めた上流が、開いたままでも見える。
#[test]
fn sees_an_upstream_set_after_opening() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path();
    // `git init -b` は git 2.28 から。サポートする最低の git（2.23）でも通るよう、作ってから HEAD を向ける。
    git(dir, &["init", "-q"]);
    git(dir, &["symbolic-ref", "HEAD", "refs/heads/main"]);
    git(dir, &["commit", "-q", "--allow-empty", "-m", "first"]);
    git(
        dir,
        &["remote", "add", "origin", "https://example.com/repo.git"],
    );
    git(dir, &["update-ref", "refs/remotes/origin/main", "HEAD"]);
    let backend = GixBackend::open(dir).unwrap();
    assert_eq!(upstream(&backend, "main"), None);

    git(dir, &["config", "branch.main.remote", "origin"]);
    git(dir, &["config", "branch.main.merge", "refs/heads/main"]);
    assert_eq!(upstream(&backend, "main").as_deref(), Some("origin/main"));

    git(dir, &["config", "--unset", "branch.main.merge"]);
    assert_eq!(upstream(&backend, "main"), None);
}
