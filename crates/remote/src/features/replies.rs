//! 要求ごとの答えの型。`Request`・`Op` には答えの型が現れないので、形の記録（`features.txt`）のためにここに並べる。
//! 開発中のビルドでは、つなぐ側が待つ型とこの表が合うかを `check` で確かめる。

use amonhen_model::*;
use serde::de::DeserializeOwned;
use std::any::type_name;

#[cfg(test)]
use super::shape::{Shapes, trace};
use crate::wire::{Bytes, CommitTextWire, DelegateReply, GraphWire, Hello, PreparedReply, Request};

pub(super) struct Reply {
    pub type_name: &'static str,
    #[cfg(test)]
    pub trace: fn(&mut Shapes) -> String,
}

fn of<T: DeserializeOwned>() -> Reply {
    Reply {
        type_name: type_name::<T>(),
        #[cfg(test)]
        trace: trace::<T>,
    }
}

macro_rules! replies {
    ($($t:ty: $($name:literal)+;)*) => {
        /// `name` の要求の答え。表になければ `None`。
        pub(super) fn reply(name: &str) -> Option<Reply> {
            // 形を変えて付けた番号（`Merge.2`）も、表では名前どおりに引く。
            Some(match name {
                $($($name)|+ => of::<$t>(),)*
                _ => return None,
            })
        }
    };
}

replies! {
    Hello: "Hello";
    (): "PrefetchBlobs" "Stage" "Unstage" "SetIndexContent" "Commit" "WriteCommitGraph" "FileWrite" "FileRemove"
        "FileSetMode" "Environment" "Op.UpdateRef" "Op.UpdateRefs" "Op.Reset" "Op.SwitchTo" "Op.SwitchBranch"
        "Op.TrackBranch" "Op.CreateBranch" "Op.DeleteBranch" "Op.RenameBranch" "Op.CreateTag" "Op.DeleteTag"
        "Op.PushTags" "Op.Abort" "Op.TakeSide" "Op.Fetch" "Op.Deepen" "Op.FetchAllContents" "Op.Push"
        "Op.RestoreWorktree" "Op.StashPush" "Op.StashDrop" "Op.StashStore" "Op.UpdateSubmodules" "Op.ConfigSet"
        "Op.ConfigSetGlobal" "Op.ConfigSetAll" "Op.SparseCheckout" "Op.Maintenance" "Op.SaveExcludesFile"
        "Op.SetMachineGit" "Op.AllowRepositoryPrograms" "Op.LfsTrack" "Op.ChangeRemote" "Op.ChangeWorktree" "Op.ChangeSubmodule"
        "Op.RestoreFrom" "Op.StashPushWith" "Op.OrphanBranch" "Op.RerereForget" "Op.DeleteIgnored"
        "Op.DeleteRemoteBranch";
    Outcome: "Op.Merge" "Op.Rebase" "Op.CherryPick" "Op.Revert" "Op.RebaseTodo" "Op.ContinueSequence"
        "Op.SkipSequence" "Op.Am" "Op.AmThreeWay" "Op.ApplyPatch" "Op.Pull" "Op.StashApply" "Op.StashBranch"
        "Op.Subtree";
    bool: "HasCommitGraph" "Op.IsAncestor" "Op.CancelActivity";
    usize: "Op.RerereForgetAll";
    Oid: "Op.WriteBlob" "Op.Resolve";
    Option<Oid>: "Head";
    [Option<Oid>; 3]: "Op.ConflictStages";
    Vec<Oid>: "Tips" "Shallow" "MissingBlobs" "Op.LogMatching" "Op.LogMatchingCommits";
    Vec<Option<Oid>>: "BranchCreatedAt";
    Vec<Vec<Oid>>: "SearchTexts";
    Vec<(String, Option<Oid>)>: "Op.ResolveRefs";
    Vec<(String, Oid)>: "Op.RemoteTags";
    Bytes: "Blob" "WorktreeFile" "ToWorktreeForm" "Op.Blame" "Op.FileLog" "Op.ReadBlob" "Op.WorktreeList"
        "Op.Archive" "Op.Bundle";
    Option<Bytes>: "FileRead";
    Vec<Option<Bytes>>: "TagObjects";
    Option<u32>: "FileMode";
    String: "LineEndingRule" "Op.CloneRepository";
    Option<String>: "RemoteEngine" "Op.CheckBranchName";
    Vec<String>: "Op.ConfigKeys" "Op.TreeFolders" "Op.FetchBundle" "Op.MissingCommits" "Op.IgnoredFiles";
    Vec<RawCommit>: "NewCommits";
    GraphWire: "CommitGraph";
    RepoPaths: "Paths";
    Refs: "Refs";
    Vec<FileChange>: "CommitChanges" "StashChanges" "ChangesBetween";
    ContentsToFetch: "ContentsToFetch" "Op.ArchiveContentsToFetch";
    Status: "Status";
    Vec<CommitTextWire>: "CommitTexts" "CommitSummaries";
    CommitExtras: "CommitExtras";
    Vec<SignatureCheck>: "VerifySignatures" "VerifyTags";
    Vec<ReflogEntry>: "Reflog";
    Option<Mailmap>: "Mailmap";
    Vec<DiffAttributes>: "DiffAttributes";
    Vec<TreeEntry>: "TreeEntries" "TreePaths";
    Option<PreparedReply>: "PreparedHistory";
    DelegateReply: "Delegate" "DelegateStream";
    HeadState: "Op.HeadState";
    Option<Vec<Vec<String>>>: "Op.PredictMerge" "Op.PredictReplay";
    Option<Sequence>: "Op.SequenceInProgress";
    Option<(u32, u32)>: "Op.RebaseProgress";
    Vec<PatchFile>: "Op.FormatPatch";
    Vec<(String, u32, u32, bool)>: "Op.BranchTracking";
    (u32, u32): "Op.CountApart";
    Vec<ConfigEntry>: "Op.ConfigList";
    Option<(u32, u32, u32)>: "Op.GitVersion";
    RepositoryForm: "Op.RepositoryForm";
    RepositoryPrograms: "Op.RepositoryPrograms";
    Vec<RemoteEntry>: "Op.Remotes";
    RemoteCheck: "Op.CheckRemote";
    Vec<SigningKey>: "Op.SigningKeys";
    Vec<Program>: "Op.Programs";
    Directory: "Op.ListDirectory";
    Option<GhOutput>: "Op.Gh" "Op.Assistant";
    (String, u64): "Op.AssistantOutput";
    Option<(String, Option<String>)>: "Op.AssistantCli";
    Option<BundleInfo>: "Op.BundleFile";
    (String, Option<String>): "Op.ExcludesFile";
    Vec<(String, String)>: "Op.ProcessEnvironment";
    MachineGit: "Op.MachineGit";
    Option<usize>: "Op.LfsFileCount";
    Vec<FileStat>: "Op.WorkingStats";
    (Vec<FileStat>, Vec<FileStat>): "Op.WorkingStatsSplit";
    Vec<(Vec<String>, usize)>: "Op.IgnoreMatches";
    Vec<activity::Entry>: "Op.Activity";
    Vec<WorktreeChanges>: "Op.WorktreeChanges";
    Vec<RangePair>: "Op.RangeDiff";
    BundlePreview: "Op.BundlePreview";
    Vec<SubmoduleState>: "Op.Submodules";
    Subtrees: "Op.Subtrees";
}

/// つなぐ側が `request` の答えとして読む型 `T` が、表と合うか。
pub(crate) fn check<T>(request: &Request) {
    let Some(name) = postcard::to_allocvec(request)
        .ok()
        .and_then(|body| super::name_of(&body))
    else {
        return;
    };
    let listed = reply(&name).map(|r| r.type_name);
    assert_eq!(
        listed,
        Some(type_name::<T>()),
        "{name} の答えの型が features/replies.rs の表と違う"
    );
}
