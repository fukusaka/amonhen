//! ペアリングした端末からの要求の門番（`amonhen paired`）。端末の鍵でできることを、許したリポジトリの中の git の
//! 操作だけにする。
//!
//! エンジンへの要求は、もともと同じ利用者からのものなので、設定・フック・`.git` の中のファイルを書けて、そこから
//! 任意のコマンドを動かせる。端末は同じ利用者とは限らない（なくした・乗っ取られた）ので、要求を 1 つずつ見て、
//! 通すものだけを通す。`Request`・`Op` は `_` を使わずに分ける（増やしたときに、ここで決めないとコンパイルできない）。

use std::path::{Component, Path, PathBuf};
use std::sync::{Arc, RwLock, RwLockReadGuard, RwLockWriteGuard};

use amonhen_model::{
    ConfigEntry, Deepen, GitBackend, Operations, RemoteChange, RepoPaths, Result, Root, tr,
};

use crate::wire::{Op, Request};

/// 門番が通した要求の扱い。
pub(crate) enum Admission<'a> {
    /// 実行する。持っている間、作業ツリーを変えるほかの要求と重ならない。
    Run(Permit<'a>),
    /// 実行せずに、この答えを返す。
    Reply(Vec<u8>),
}

/// 作業ツリーのパスは、リンクで外を指していないかを確かめてから使う。確かめてから使うまでに、並んだ要求（checkout
/// など）がリンクに差し替えないよう、変えるものは 1 つずつ動かす。
pub(crate) enum Permit<'a> {
    Free,
    Read(#[allow(dead_code)] RwLockReadGuard<'a, ()>),
    Write(#[allow(dead_code)] RwLockWriteGuard<'a, ()>),
}

/// 要求が、何をするか。
enum Kind {
    /// 読むだけ（決まった引数の git）。
    Read,
    /// 作業ツリー・index・ref を変える。並びは、git が呼びうるフック。
    Change(&'static [&'static str]),
    /// リモートとのやりとり（長くかかるので、ほかの要求を待たせない。作業ツリーは変えない）。
    Network(&'static [&'static str]),
}

const NONE: &[&str] = &["reference-transaction", "post-index-change"];
const COMMIT: &[&str] = &[
    "pre-commit",
    "prepare-commit-msg",
    "commit-msg",
    "post-commit",
    "post-rewrite",
    "reference-transaction",
    "post-index-change",
];
const CHECKOUT: &[&str] = &[
    "post-checkout",
    "reference-transaction",
    "post-index-change",
];
/// merge・rebase・cherry-pick・revert・am・pull（途中でコミットも checkout もする）。
const INTEGRATE: &[&str] = &[
    "pre-commit",
    "pre-merge-commit",
    "prepare-commit-msg",
    "commit-msg",
    "post-commit",
    "post-merge",
    "pre-rebase",
    "post-rewrite",
    "post-checkout",
    "applypatch-msg",
    "pre-applypatch",
    "post-applypatch",
    "reference-transaction",
    "post-index-change",
];
const FETCH: &[&str] = &["reference-transaction"];
const PUSH: &[&str] = &["pre-push", "reference-transaction"];

pub struct Guard {
    backend: Arc<dyn GitBackend>,
    paths: RepoPaths,
    /// フック・フィルタなどを動かしてよい。
    scripts: bool,
    worktree: RwLock<()>,
}

impl Guard {
    /// `backend` を守る。`scripts` でないのに、端末が書き換えられるスクリプトを git が呼ぶ設定になっていれば断る。
    pub fn new(backend: Arc<dyn GitBackend>, scripts: bool) -> Result<Self> {
        let guard = Self {
            paths: backend.paths(),
            backend,
            scripts,
            worktree: RwLock::new(()),
        };
        guard.check_programs(guard.backend.operations()?)?;
        Ok(guard)
    }

    pub(crate) fn admit(&self, request: &Request) -> Result<Admission<'_>> {
        let kind = match request {
            Request::Hello { .. } => return Ok(Admission::Run(Permit::Free)),
            // 環境（PATH・GIT_*）の差し替えと、共有の daemon だけのもの。
            Request::Environment(_)
            | Request::PreparedHistory
            | Request::Delegate(_)
            | Request::DelegateStream(_)
            | Request::RemoteEngine => return Err(refused()),
            Request::Head
            | Request::Tips
            | Request::Shallow
            | Request::NewCommits { .. }
            | Request::CommitGraph { .. }
            | Request::Paths
            | Request::Refs
            | Request::CommitChanges(_)
            | Request::StashChanges(_)
            | Request::ChangesBetween(..)
            | Request::Blob(_)
            | Request::MissingBlobs(_)
            | Request::Status
            | Request::ContentsToFetch { .. }
            | Request::HasCommitGraph
            | Request::CommitTexts(_)
            | Request::CommitSummaries(_)
            | Request::CommitExtras(_)
            | Request::VerifySignatures(_)
            | Request::TagObjects(_)
            | Request::VerifyTags(_)
            | Request::SearchTexts { .. }
            | Request::Mailmap { .. }
            | Request::TreeEntries(..)
            | Request::TreePaths(_) => Kind::Read,
            Request::BranchCreatedAt(names) => {
                plain(names)?;
                Kind::Read
            }
            Request::Reflog { name, .. } => {
                plain([name])?;
                Kind::Read
            }
            Request::DiffAttributes(paths) => {
                for path in paths {
                    self.relative(path)?;
                }
                Kind::Read
            }
            Request::ToWorktreeForm { path, .. } | Request::LineEndingRule(path) => {
                self.relative(path)?;
                Kind::Read
            }
            // 手元にない中身を、設定済みのリモートから取る。
            Request::PrefetchBlobs(_) => Kind::Network(FETCH),
            Request::WriteCommitGraph { .. } => Kind::Change(NONE),
            Request::WorktreeFile(path) => {
                return self.with_worktree_file(path, false);
            }
            Request::Stage(paths) | Request::Unstage(paths) => {
                for path in paths {
                    self.relative(path)?;
                }
                Kind::Change(NONE)
            }
            Request::SetIndexContent { path, mode, .. } => {
                self.relative(path)?;
                if !matches!(mode, 0o100_644 | 0o100_755 | 0o120_000) {
                    return Err(refused());
                }
                Kind::Change(NONE)
            }
            Request::Commit { .. } => Kind::Change(COMMIT),
            Request::FileRead { root, path } | Request::FileMode { root, path } => match root {
                Root::Workdir => return self.with_worktree_file(path, false),
                Root::GitDir | Root::CommonDir => {
                    if !readable_in_git_dir(path) {
                        return Err(refused());
                    }
                    Kind::Read
                }
            },
            Request::FileWrite { root, path, data } => match root {
                Root::Workdir => return self.with_worktree_file(path, true),
                Root::GitDir | Root::CommonDir => {
                    self.check_git_dir_write(path, &data.0)?;
                    Kind::Read
                }
            },
            Request::FileRemove { root, path } => match root {
                Root::Workdir => return self.with_worktree_file(path, true),
                Root::GitDir | Root::CommonDir => {
                    if !own_state_file(path) {
                        return Err(refused());
                    }
                    Kind::Read
                }
            },
            Request::FileSetMode { root, path, .. } => match root {
                Root::Workdir => return self.with_worktree_file(path, true),
                Root::GitDir | Root::CommonDir => return Err(refused()),
            },
            Request::Op(op) => match self.admit_op(op)? {
                Ok(kind) => kind,
                Err(reply) => return Ok(Admission::Reply(reply)),
            },
        };
        Ok(Admission::Run(match kind {
            Kind::Read => Permit::Free,
            Kind::Change(hooks) => {
                self.check_scripts(hooks)?;
                Permit::Write(self.worktree.write().unwrap_or_else(|e| e.into_inner()))
            }
            Kind::Network(hooks) => {
                self.check_scripts(hooks)?;
                Permit::Free
            }
        }))
    }

    /// `Ok(Ok(扱い))`、実行せずに答えるなら `Ok(Err(答え))`。
    #[allow(clippy::type_complexity)]
    fn admit_op(&self, op: &Op) -> Result<std::result::Result<Kind, Vec<u8>>> {
        let ops = self.backend.operations()?;
        let kind = match op {
            Op::HeadState
            | Op::ReadBlob(_)
            | Op::SequenceInProgress
            | Op::RebaseProgress
            | Op::AmThreeWay
            | Op::BranchTracking
            | Op::ConfigKeys
            | Op::GitVersion
            | Op::RepositoryForm
            | Op::LfsFileCount
            | Op::MachineGit
            | Op::WorkingStats
            | Op::WorkingStatsSplit
            | Op::Activity
            | Op::CancelActivity(_)
            | Op::WorktreeList
            | Op::Submodules
            | Op::Subtrees
            | Op::IgnoredFiles
            | Op::FormatPatch { .. }
            | Op::IgnoreMatches(..) => Kind::Read,
            Op::LogMatching { path, .. } => {
                if let Some(path) = path {
                    self.relative(path)?;
                }
                Kind::Read
            }
            Op::LogMatchingCommits { paths, .. } => {
                for path in paths {
                    self.relative(path)?;
                }
                Kind::Read
            }
            Op::Blame { path, .. } | Op::FileLog { path, .. } | Op::ConflictStages(path) => {
                self.relative(path)?;
                Kind::Read
            }
            Op::ResolveRefs(names) | Op::MissingCommits(names) | Op::RangeDiff(names, _) => {
                plain(names)?;
                Kind::Read
            }
            Op::CheckBranchName(name) | Op::Resolve(name) => {
                plain([name])?;
                Kind::Read
            }
            Op::IsAncestor {
                ancestor: a,
                descendant: b,
            }
            | Op::CountApart { left: a, right: b } => {
                plain([a, b])?;
                Kind::Read
            }
            Op::PredictMerge { ours, theirs } => {
                plain([ours])?;
                plain(theirs)?;
                Kind::Read
            }
            Op::PredictReplay { onto, picks } => {
                plain([onto])?;
                plain(picks)?;
                Kind::Read
            }
            Op::TreeFolders(rev, path) => {
                plain([rev, path])?;
                Kind::Read
            }
            Op::Archive(a) => {
                plain([&a.rev, &a.prefix])?;
                plain(&a.paths)?;
                if !matches!(a.format.as_str(), "zip" | "tar" | "tar.gz") {
                    return Err(refused());
                }
                Kind::Read
            }
            Op::ArchiveContentsToFetch(rev, paths, _) => {
                plain([rev])?;
                plain(paths)?;
                Kind::Read
            }
            Op::Bundle(b) | Op::BundlePreview(b, _) => {
                plain(&b.refs)?;
                plain(&b.bases)?;
                Kind::Read
            }
            // 設定の値には、資格情報が入っていることがある。
            Op::ConfigList => {
                let mut entries = ops.config_list()?;
                entries.retain(|e| !secret_key(&e.key));
                for e in &mut entries {
                    e.value = without_password(&e.value);
                }
                return Ok(Err(postcard::to_allocvec(&entries)?));
            }
            Op::Remotes => {
                let mut remotes = ops.remotes()?;
                for r in &mut remotes {
                    r.fetch_url = without_password(&r.fetch_url);
                    r.push_url = without_password(&r.push_url);
                }
                return Ok(Err(postcard::to_allocvec(&remotes)?));
            }
            // この機械で動かすプログラム。「ない」と答える（画面は、入っていないときと同じになる）。
            Op::Gh(_) => {
                return Ok(Err(postcard::to_allocvec(
                    &Option::<amonhen_model::GhOutput>::None,
                )?));
            }
            Op::AssistantCli(_) => {
                return Ok(Err(postcard::to_allocvec(
                    &Option::<(String, Option<String>)>::None,
                )?));
            }
            // ほかの worktree は、別に許したリポジトリとして開く。
            Op::WorktreeChanges(paths, _) => {
                let own = self.paths.workdir.as_deref().map(canonical);
                if paths
                    .iter()
                    .any(|p| own.as_deref() != Some(&*canonical(Path::new(p))))
                {
                    return Err(refused());
                }
                Kind::Read
            }

            Op::UpdateRef { name, .. } => {
                full_ref(name)?;
                Kind::Change(NONE)
            }
            Op::UpdateRefs(updates) => {
                for u in updates {
                    full_ref(&u.name)?;
                }
                Kind::Change(NONE)
            }
            Op::WriteBlob(_) => Kind::Read,
            Op::Reset { .. } => Kind::Change(NONE),
            Op::SwitchTo(head) => {
                if let Some(branch) = &head.branch {
                    plain([branch.trim_start_matches("refs/heads/")])?;
                }
                Kind::Change(CHECKOUT)
            }
            Op::SwitchBranch(name) | Op::TrackBranch(name) | Op::OrphanBranch(name, _) => {
                plain([name])?;
                Kind::Change(CHECKOUT)
            }
            Op::CreateBranch { name, start, .. } => {
                plain([name, start])?;
                Kind::Change(CHECKOUT)
            }
            Op::DeleteBranch { name, .. } | Op::DeleteTag(name) => {
                plain([name])?;
                Kind::Change(NONE)
            }
            Op::RenameBranch { from, to } => {
                plain([from, to])?;
                Kind::Change(NONE)
            }
            Op::CreateTag { name, target, .. } => {
                plain([name, target])?;
                Kind::Change(NONE)
            }
            Op::Merge(revs, _) => {
                plain(revs)?;
                Kind::Change(INTEGRATE)
            }
            Op::Rebase { onto, .. } => {
                plain([onto])?;
                Kind::Change(INTEGRATE)
            }
            Op::CherryPick { .. } | Op::Revert { .. } | Op::Am { .. } => Kind::Change(INTEGRATE),
            Op::Pull(_) => Kind::Change(INTEGRATE),
            Op::RebaseTodo {
                todo,
                message,
                rebase_merges,
                ..
            } => {
                // merge を作り直す書き換えは、awk のプログラムを渡す（中から任意のコマンドを動かせる）。
                if *rebase_merges {
                    return Err(tr!(
                        "Rewriting across a merge isn’t available from a paired device. Do it on the machine with the repository"
                    )
                    .into());
                }
                let own = self.paths.git_dir.join("amonhen");
                if *todo != own.join("rebase-todo")
                    || message.as_ref().is_some_and(|m| {
                        *m != own.join("rebase-message") && *m != own.join("rebase-messages")
                    })
                {
                    return Err(refused());
                }
                // 置いてあるもの（前にほかの手段で書かれたかもしれない）も、使う前に確かめる。
                check_todo(&std::fs::read(todo)?)?;
                if message.as_ref().is_some_and(|m| m.is_dir()) {
                    check_next(&std::fs::read(own.join("rebase-messages/next"))?)?;
                }
                Kind::Change(INTEGRATE)
            }
            Op::ContinueSequence(_) | Op::SkipSequence(_) | Op::Abort(_) => {
                // 止まっている rebase の残りに `exec` があれば、続けるとコマンドが動く。
                let rest = self.paths.git_dir.join("rebase-merge/git-rebase-todo");
                if !self.scripts
                    && let Ok(rest) = std::fs::read(rest)
                {
                    check_todo(&rest)?;
                }
                Kind::Change(INTEGRATE)
            }
            Op::ApplyPatch { .. } => Kind::Change(NONE),
            Op::TakeSide { path, .. } | Op::RerereForget(path) => {
                self.relative(path)?;
                Kind::Change(CHECKOUT)
            }
            Op::RerereForgetAll => Kind::Change(NONE),
            Op::RestoreWorktree(paths) | Op::DeleteIgnored(paths) => {
                for path in paths {
                    self.relative(path)?;
                }
                Kind::Change(CHECKOUT)
            }
            Op::RestoreFrom(rev, paths, _) => {
                plain([rev])?;
                for path in paths {
                    self.relative(path)?;
                }
                Kind::Change(CHECKOUT)
            }
            Op::StashPush { .. } => Kind::Change(NONE),
            Op::StashPushWith(options) => {
                for path in &options.paths {
                    self.relative(path)?;
                }
                Kind::Change(NONE)
            }
            Op::StashApply { name, .. } | Op::StashDrop(name) => {
                plain([name])?;
                Kind::Change(NONE)
            }
            Op::StashStore { .. } => Kind::Change(NONE),
            Op::StashBranch { branch, name } => {
                plain([branch, name])?;
                Kind::Change(CHECKOUT)
            }
            Op::FetchBundle(_, name) => {
                plain([name])?;
                Kind::Change(NONE)
            }
            // ブランチの設定（お気に入り・上流など）だけ。
            Op::ConfigSet(key, value) => {
                self.branch_config(ops, key, value.as_slice())?;
                Kind::Change(NONE)
            }
            Op::ConfigSetAll(key, values, false) => {
                self.branch_config(ops, key, values)?;
                Kind::Change(NONE)
            }

            Op::Fetch(remote) => {
                if let Some(remote) = remote {
                    configured_remote(ops, remote)?;
                }
                Kind::Network(FETCH)
            }
            Op::Deepen(how) => {
                if let Deepen::Since(date) = how {
                    plain([date])?;
                }
                Kind::Network(FETCH)
            }
            Op::FetchAllContents(remote) | Op::RemoteTags(remote) => {
                configured_remote(ops, remote)?;
                Kind::Network(FETCH)
            }
            Op::PushTags { remote, names, .. } => {
                configured_remote(ops, remote)?;
                plain(names)?;
                Kind::Network(PUSH)
            }
            Op::Push {
                remote,
                branch,
                remote_branch,
                ..
            } => {
                configured_remote(ops, remote)?;
                plain([branch, remote_branch])?;
                Kind::Network(PUSH)
            }
            Op::DeleteRemoteBranch { remote, branch, .. } => {
                configured_remote(ops, remote)?;
                plain([branch])?;
                Kind::Network(PUSH)
            }
            Op::ChangeRemote(change) => match &change.0 {
                RemoteChange::Prune { name } => {
                    configured_remote(ops, name)?;
                    Kind::Network(FETCH)
                }
                RemoteChange::Add { .. }
                | RemoteChange::Rename { .. }
                | RemoteChange::SetUrl { .. }
                | RemoteChange::SetPushUrl { .. }
                | RemoteChange::Remove { .. } => return Err(refused()),
            },

            // git・この機械の設定を変えるもの、リポジトリの外を読み書きするもの、プログラムを動かすもの。
            Op::ConfigSetGlobal(..)
            | Op::ConfigSetAll(_, _, true)
            | Op::SparseCheckout(_)
            | Op::Maintenance(_)
            | Op::SetMachineGit(_)
            | Op::RepositoryPrograms
            | Op::AllowRepositoryPrograms(_)
            | Op::SaveExcludesFile(_)
            | Op::ExcludesFile
            | Op::ProcessEnvironment
            | Op::CheckRemote(_)
            | Op::SigningKeys(_)
            | Op::Programs(_)
            | Op::ListDirectory(_)
            | Op::Assistant { .. }
            | Op::AssistantOutput(..)
            | Op::CloneRepository(_)
            | Op::BundleFile(_)
            | Op::LfsTrack(..)
            | Op::ChangeWorktree(_)
            | Op::UpdateSubmodules(..)
            | Op::ChangeSubmodule(_)
            | Op::Subtree(_) => return Err(refused()),
        };
        Ok(Ok(kind))
    }

    /// 作業ツリーのファイルを読む・書く要求。
    fn with_worktree_file(&self, path: &str, write: bool) -> Result<Admission<'_>> {
        let permit = if write {
            Permit::Write(self.worktree.write().unwrap_or_else(|e| e.into_inner()))
        } else {
            Permit::Read(self.worktree.read().unwrap_or_else(|e| e.into_inner()))
        };
        // 確かめるのは、ほかの要求を止めてから。
        self.inside(path, write)?;
        Ok(Admission::Run(permit))
    }

    /// `path` が作業ツリーの中の、`.git` でない相対パスの形か。
    fn relative(&self, path: &str) -> Result<()> {
        relative_path(path)
    }

    /// `path` が、リンクをたどっても作業ツリーの中か。書くなら、`path` そのものがリンクでもいけない。
    fn inside(&self, path: &str, write: bool) -> Result<()> {
        relative_path(path)?;
        let workdir = self
            .paths
            .workdir
            .as_deref()
            .ok_or_else(|| tr!("The repository has no working tree"))?;
        let root = workdir.canonicalize()?;
        let file = root.join(path);
        if write && file.symlink_metadata().is_ok_and(|m| m.is_symlink()) {
            return Err(outside(path));
        }
        // ある所までをたどる（その先は、これから作る普通のフォルダ）。
        let mut existing = file.as_path();
        while existing.symlink_metadata().is_err() {
            existing = existing.parent().ok_or_else(|| outside(path))?;
        }
        let real = existing.canonicalize().map_err(|_| outside(path))?;
        let git_dirs = [&self.paths.git_dir, &self.paths.common_dir];
        if !real.starts_with(&root)
            || git_dirs.iter().any(|d| real.starts_with(canonical(d)))
            || real
                .strip_prefix(&root)
                .is_ok_and(|r| r.components().any(|c| is_git_name(&c)))
        {
            return Err(outside(path));
        }
        Ok(())
    }

    /// `.git` の中に書いてよいのは、コアが自分の記録に使うファイルだけ。シェルが読むものは中身も確かめる。
    fn check_git_dir_write(&self, path: &str, data: &[u8]) -> Result<()> {
        if !own_state_file(path) {
            return Err(refused());
        }
        match path {
            "amonhen/rebase-todo" => check_todo(data),
            "amonhen/rebase-messages/next" => check_next(data),
            // 後でこの機械の利用者が Undo すると、記録した設定とファイルを書き戻す。
            "amonhen/undo.json" => self.check_undo(data),
            _ => Ok(()),
        }
    }

    fn check_undo(&self, data: &[u8]) -> Result<()> {
        let ops = self.backend.operations()?;
        let entries: Vec<serde_json::Value> = serde_json::from_slice(data)?;
        for entry in &entries {
            let list = |key: &str| -> Result<Vec<serde_json::Value>> {
                match entry.get(key) {
                    None | Some(serde_json::Value::Null) => Ok(Vec::new()),
                    Some(serde_json::Value::Array(list)) => Ok(list.clone()),
                    Some(_) => Err(refused()),
                }
            };
            for config in list("config")? {
                let key = config
                    .get("key")
                    .and_then(|k| k.as_str())
                    .ok_or_else(refused)?;
                let values: Vec<String> = config
                    .get("values")
                    .cloned()
                    .map(serde_json::from_value)
                    .transpose()?
                    .unwrap_or_default();
                self.branch_config(ops, key, &values)?;
            }
            for file in list("files")? {
                let path = file
                    .get("path")
                    .and_then(|p| p.as_str())
                    .ok_or_else(refused)?;
                self.inside(path, true)?;
            }
        }
        Ok(())
    }

    /// `branch.<名前>.*` の設定で、リモートは設定済みのものだけ。
    fn branch_config(&self, ops: &dyn Operations, key: &str, values: &[String]) -> Result<()> {
        let mut parts = key.splitn(2, '.');
        let section = parts.next().unwrap_or_default();
        let rest = parts.next().unwrap_or_default();
        let Some((_, variable)) = rest.rsplit_once('.') else {
            return Err(refused());
        };
        plain([key])?;
        plain(values)?;
        if !section.eq_ignore_ascii_case("branch") {
            return Err(refused());
        }
        if ["remote", "pushremote"]
            .iter()
            .any(|v| variable.eq_ignore_ascii_case(v))
        {
            for value in values.iter().filter(|v| *v != ".") {
                configured_remote(ops, value)?;
            }
        }
        Ok(())
    }

    fn check_scripts(&self, hooks: &[&str]) -> Result<()> {
        if self.scripts {
            return Ok(());
        }
        let ops = self.backend.operations()?;
        let config = self.check_programs(ops)?;
        let dir = self.hooks_dir(&config);
        if let Some(hook) = hooks.iter().find(|h| is_program(&dir.join(h))) {
            return Err(tr!(
                "This repository has a {hook} hook, and running scripts isn’t allowed for this device. Allow it for the repository in Amon Hen on the machine with the repository, or do this there",
                hook = hook
            )
            .into());
        }
        // git 2.54 からの、設定に書くフック（`hook.<名前>.command`）。
        if let Some(e) = config.iter().find(|e| {
            let key = e.key.to_ascii_lowercase();
            key.starts_with("hook.") && key.ends_with(".command") && !from_command_line(e)
        }) {
            return Err(scripts_needed(&e.key));
        }
        Ok(())
    }

    fn hooks_dir(&self, config: &[ConfigEntry]) -> PathBuf {
        let set = config
            .iter()
            .rev()
            .find(|e| e.key.eq_ignore_ascii_case("core.hooksPath") && !from_command_line(e));
        match set {
            // 相対なら作業ツリー（bare なら git dir）から。
            Some(e) => self.root().join(expand_home(&e.value)),
            None => self.paths.common_dir.join("hooks"),
        }
    }

    /// git が動かすコマンドの根元（作業ツリー。なければ git dir）。
    fn root(&self) -> &Path {
        self.paths.workdir.as_deref().unwrap_or(&self.paths.git_dir)
    }

    /// git がいつでも（status でも）呼びうる設定のコマンドが、端末の書き換えられるものを指していないか。
    fn check_programs(&self, ops: &dyn Operations) -> Result<Vec<ConfigEntry>> {
        let config = ops.config_list()?;
        if self.scripts {
            return Ok(config);
        }
        let root = canonical(self.root());
        for e in config.iter().filter(|e| !from_command_line(e)) {
            // 作業ツリーの中のファイルを `include` していると、端末が設定を書ける。
            if let Some(file) = e.origin.strip_prefix("file:") {
                let file = canonical(&self.root().join(file));
                if self.paths.workdir.is_some()
                    && file.starts_with(&root)
                    && !file.starts_with(canonical(&self.paths.common_dir))
                    && !file.starts_with(canonical(&self.paths.git_dir))
                {
                    return Err(scripts_needed(&file.display().to_string()));
                }
            }
            if runs_a_command(&e.key, &e.value) && !self.trusted_command(&e.value, &root) {
                return Err(scripts_needed(&e.key));
            }
        }
        Ok(config)
    }

    /// 設定の値のコマンドが、作業ツリーのファイルを動かさないと言い切れるか。言い切れなければ偽。
    fn trusted_command(&self, value: &str, root: &Path) -> bool {
        let value = value.trim();
        let command = value.strip_prefix('!').unwrap_or(value).trim();
        if command.is_empty() {
            return true;
        }
        if command.contains([
            '$', '`', ';', '|', '&', '<', '>', '(', ')', '\n', '\\', '*', '?',
        ]) {
            return false;
        }
        let words: Vec<String> = command
            .split_whitespace()
            .map(|w| w.trim_matches(['"', '\'']).to_owned())
            .collect();
        let in_repository = |word: &str| {
            let word = word.rsplit_once('=').map_or(word, |(_, v)| v);
            let path = expand_home(word);
            if path.is_absolute() {
                canonical(&path).starts_with(root)
            } else {
                word.contains('/')
            }
        };
        if words.iter().any(|w| in_repository(w)) {
            return false;
        }
        // `glab`・`gh` が自分で書く形（`!GITLAB_HOST=<ホスト> glab auth git-credential`）。`PATH`・`LD_PRELOAD` などは
        // 動くものを変えられるので、つなぐホストを決めるものだけを飛ばす。
        let hosts = words.iter().take_while(|w| names_a_host(w)).count();
        let words = &words[hosts..];
        let Some(program) = words.first() else {
            return false;
        };
        let program = Path::new(program)
            .file_name()
            .map(|n| n.to_string_lossy().into_owned())
            .unwrap_or_default();
        // 引数のコマンドを名前で動かさない、よく使うもの。
        const KNOWN: &[&str] = &["git-lfs", "gh", "glab", "gpg", "gpg2", "gpgsm", "ssh"];
        if KNOWN.contains(&program.as_str()) || program.starts_with("git-credential-") {
            return true;
        }
        // 作業ツリーのファイル名やスクリプトを引数で受け取るものは、名前だけでは分からない。
        const INTERPRETERS: &[&str] = &[
            "sh", "bash", "zsh", "dash", "ksh", "fish", "env", "node", "deno", "bun", "npx", "npm",
            "pnpm", "yarn", "make", "ruby", "perl", "php", "git", "xargs", "sudo",
        ];
        !INTERPRETERS.contains(&program.as_str())
            && !program.starts_with("python")
            && words[1..]
                .iter()
                .all(|w| w.starts_with('-') || w.starts_with('%'))
    }
}

/// `GITLAB_HOST=<ホスト>` のような、つなぐホストを決めるだけの環境変数の指定。
fn names_a_host(word: &str) -> bool {
    word.split_once('=').is_some_and(|(name, value)| {
        ["GITLAB_HOST", "GH_HOST"].contains(&name)
            && value
                .chars()
                .all(|c| c.is_ascii_alphanumeric() || ".-:".contains(c))
    })
}

fn refused() -> amonhen_model::Error {
    tr!("This isn’t available from a paired device. Do it on the machine with the repository")
        .into()
}

fn outside(path: &str) -> amonhen_model::Error {
    tr!("Can’t point outside the repository: {path}", path = path).into()
}

fn scripts_needed(what: &str) -> amonhen_model::Error {
    tr!(
        "This repository’s git settings can run a script in it ({what}), and running scripts isn’t allowed for this device. Allow it for the repository in Amon Hen on the machine with the repository",
        what = what
    )
    .into()
}

/// git の引数にそのまま渡る名前。`-` で始まればオプションになる。
fn plain<S: AsRef<str>>(names: impl IntoIterator<Item = S>) -> Result<()> {
    for name in names {
        let name = name.as_ref();
        if name.starts_with('-') || name.chars().any(char::is_control) {
            return Err(refused());
        }
    }
    Ok(())
}

fn full_ref(name: &str) -> Result<()> {
    plain([name])?;
    if name != "HEAD" && !name.starts_with("refs/") || name.contains([' ', '\\']) {
        return Err(refused());
    }
    Ok(())
}

/// 設定済みのリモートの名前か（URL を渡して、この機械の鍵でほかの機械につながせない）。
fn configured_remote(ops: &dyn Operations, name: &str) -> Result<()> {
    if ops.remotes()?.iter().any(|r| r.name == name) {
        Ok(())
    } else {
        Err(tr!("No such remote: {name}", name = name).into())
    }
}

/// `.git` か、ファイルシステムが同じとみなす名前（大文字小文字、HFS+ が無視する文字、Windows の短い名前）。
fn is_git_name(component: &Component) -> bool {
    let Component::Normal(name) = component else {
        return false;
    };
    let Some(name) = name.to_str() else {
        return true;
    };
    let name: String = name
        .chars()
        .filter(|c| c.is_ascii())
        .collect::<String>()
        .to_ascii_lowercase();
    let name = name.split(':').next().unwrap_or_default();
    matches!(name.trim_end_matches(['.', ' ']), ".git" | "git~1")
}

fn relative_path(path: &str) -> Result<()> {
    let ok = !path.is_empty()
        && !path.contains(['\0', '\n'])
        && !(cfg!(windows) && path.contains(':'))
        && Path::new(path)
            .components()
            .all(|c| matches!(c, Component::Normal(_) | Component::CurDir) && !is_git_name(&c));
    if ok { Ok(()) } else { Err(outside(path)) }
}

/// コアが `.git` の中に置く、自分の記録（`Repository` の書くもの）。
fn own_state_file(path: &str) -> bool {
    let numbered = |prefix: &str| {
        path.strip_prefix(prefix)
            .is_some_and(|n| !n.is_empty() && n.bytes().all(|b| b.is_ascii_digit()))
    };
    matches!(
        path,
        "amonhen/undo.json"
            | "amonhen/undo-pending.json"
            | "amonhen/commit-draft"
            | "amonhen/commit-template"
            | "amonhen/tui.json"
            | "amonhen/fold.json"
            | "amonhen/remote-tags.json"
            | "amonhen/rebase-todo"
            | "amonhen/rebase-message"
            | "amonhen/rebase-messages/next"
            | "rebase-apply/amonhen-retried"
    ) || numbered("amonhen/undo.json.broken-")
        || numbered("amonhen/rebase-messages/")
}

/// `.git` の中の、読んでよいもの（`config` には資格情報が入りうる）。
fn readable_in_git_dir(path: &str) -> bool {
    relative_path(path).is_ok()
        && !Path::new(path).components().any(|c| {
            matches!(c, Component::Normal(n)
                if n.to_string_lossy().to_ascii_lowercase().starts_with("config"))
        })
}

/// rebase の todo に、コマンドを動かす行がないか。
fn check_todo(data: &[u8]) -> Result<()> {
    let text = std::str::from_utf8(data)?;
    let ok = text.lines().all(|line| {
        let line = line.trim_start();
        line.is_empty()
            || line.starts_with('#')
            || matches!(
                line.split_whitespace().next().unwrap_or_default(),
                "pick"
                    | "p"
                    | "reword"
                    | "r"
                    | "edit"
                    | "e"
                    | "squash"
                    | "s"
                    | "fixup"
                    | "f"
                    | "drop"
                    | "d"
                    | "break"
                    | "b"
                    | "label"
                    | "l"
                    | "reset"
                    | "t"
                    | "merge"
                    | "m"
                    | "update-ref"
                    | "u"
                    | "noop"
            )
    });
    if ok { Ok(()) } else { Err(refused()) }
}

/// `rebase-messages/next` は、sh が `$((…))` で計算する（数字でなければコマンドになりうる）。
fn check_next(data: &[u8]) -> Result<()> {
    let text = std::str::from_utf8(data)?.trim_end_matches('\n');
    if !text.is_empty() && text.len() < 9 && text.bytes().all(|b| b.is_ascii_digit()) {
        Ok(())
    } else {
        Err(refused())
    }
}

fn from_command_line(e: &ConfigEntry) -> bool {
    e.scope == "command" || e.origin.starts_with("command line")
}

/// 値がコマンド（かプログラム）になる設定。
fn runs_a_command(key: &str, value: &str) -> bool {
    let key = key.to_ascii_lowercase();
    let last = key.rsplit('.').next().unwrap_or_default();
    let section = key.split('.').next().unwrap_or_default();
    match (section, last) {
        ("filter", "clean" | "smudge" | "process")
        | ("merge", "driver")
        | ("diff", "command" | "textconv" | "external")
        | ("core", "sshcommand" | "gitproxy" | "askpass" | "alternaterefscommand")
        | ("gpg", "program" | "defaultkeycommand")
        | ("credential", "helper")
        | ("remote", "uploadpack" | "receivepack" | "vcs")
        | ("tar", "command")
        | ("trailer", "command" | "cmd")
        | ("uploadpack", "packobjectshook") => true,
        ("core", "fsmonitor") => !matches!(
            value.to_ascii_lowercase().as_str(),
            "" | "true" | "false" | "yes" | "no" | "on" | "off" | "0" | "1"
        ),
        ("submodule", "update") => value.trim_start().starts_with('!'),
        _ => false,
    }
}

/// 値を端末に見せない設定。
fn secret_key(key: &str) -> bool {
    let key = key.to_ascii_lowercase();
    key.starts_with("http.") && (key.ends_with("extraheader") || key.contains("cookie"))
        || key.starts_with("http.") && key.contains("proxy")
        || key.starts_with("credential.")
        || key.starts_with("sendemail.")
        || key.contains("token")
        || key.contains("password")
        || key.contains("secret")
}

/// `https://user:password@host/…` のパスワードを除く。
fn without_password(value: &str) -> String {
    let Some((scheme, rest)) = value.split_once("://") else {
        return value.to_owned();
    };
    let end = rest.find('/').unwrap_or(rest.len());
    match rest[..end].rfind('@') {
        // 利用者名の所にトークンを書くこともあるので、http ならまとめて除く。
        Some(at) if scheme.starts_with("http") => format!("{scheme}://{}", &rest[at + 1..]),
        Some(at) => {
            let user = rest[..at].split(':').next().unwrap_or_default();
            format!("{scheme}://{user}{}", &rest[at..])
        }
        None => value.to_owned(),
    }
}

fn canonical(path: &Path) -> PathBuf {
    path.canonicalize().unwrap_or_else(|_| path.to_path_buf())
}

pub(crate) fn expand_home(path: &str) -> PathBuf {
    match (path.strip_prefix("~/"), std::env::var_os("HOME")) {
        (Some(rest), Some(home)) => PathBuf::from(home).join(rest),
        _ => path.into(),
    }
}

fn is_program(path: &Path) -> bool {
    let Ok(meta) = std::fs::metadata(path) else {
        return false;
    };
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        meta.is_file() && meta.permissions().mode() & 0o111 != 0
    }
    #[cfg(not(unix))]
    meta.is_file()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn paths_that_reach_git_dir_or_outside_are_refused() {
        for path in [
            "",
            "../x",
            "/etc/passwd",
            ".git/config",
            "a/.GIT/hooks/x",
            ".g\u{200c}it/config",
            "GIT~1/config",
            "a/../../b",
        ] {
            assert!(relative_path(path).is_err(), "{path:?}");
        }
        for path in ["a", "a/b.txt", ".gitignore", ".github/x", "日本語.txt"] {
            assert!(relative_path(path).is_ok(), "{path:?}");
        }
    }

    #[test]
    fn shell_input_is_checked() {
        assert!(check_todo(b"pick 123 a\n# x\nupdate-ref refs/heads/a\n").is_ok());
        for bad in ["exec id", "x id", "pick 1\n  exec id\n"] {
            assert!(check_todo(bad.as_bytes()).is_err(), "{bad}");
        }
        assert!(check_next(b"1\n").is_ok());
        assert!(check_next(b"a[$(id)]\n").is_err());
        assert!(check_next(b"").is_err());
    }

    #[test]
    fn only_own_files_in_git_dir_are_written() {
        assert!(own_state_file("amonhen/undo.json"));
        assert!(own_state_file("amonhen/rebase-messages/12"));
        for path in [
            "config",
            "hooks/pre-commit",
            "amonhen/rebase-merges.awk",
            "amonhen/rebase-messages/../../config",
            "amonhen/../hooks/x",
        ] {
            assert!(!own_state_file(path), "{path}");
        }
        assert!(!readable_in_git_dir("config"));
        assert!(!readable_in_git_dir("../config"));
        assert!(readable_in_git_dir("MERGE_RR"));
    }

    #[test]
    fn credentials_are_left_out() {
        assert_eq!(without_password("https://u:p@h/x"), "https://h/x");
        assert_eq!(without_password("ssh://git@h/x"), "ssh://git@h/x");
        assert_eq!(without_password("git@h:x"), "git@h:x");
        assert!(secret_key("http.https://h/.extraHeader"));
        assert!(!secret_key("user.name"));
    }
}
