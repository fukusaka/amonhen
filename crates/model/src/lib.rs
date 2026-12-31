//! 内部モデル。FE のことを知らず、git の処理と計算に都合の良い形だけを持つ。

pub mod activity;
pub mod assistant_output;
mod backend;
pub mod bookmarks;
mod bundle_file;
mod change;
mod eol;
mod extras;
mod files;
mod graph;
pub mod i18n;
pub mod mailmap;
mod oid;
mod ops;
pub mod paired;
pub mod process;
mod range_diff;
pub mod recent;
mod refs;
pub mod repo_programs;
pub mod scan;
pub mod search;
pub mod settings;
mod status;
pub mod testing;
mod text;
pub mod topo;

pub use backend::{
    ConnectionState, Delegated, Error, GitBackend, MissingContents, PreparedHistory,
    PreparedLayout, Result,
};
pub use bundle_file::{BundleInfo, parse_bundle_header};
pub use change::{
    ChangeKind, DiffAttributes, FileChange, FuncNameRule, TreeEntry, TreeEntryKind, rename_label,
};
pub use eol::{Eol, LineEndings};
pub use extras::{CommitExtras, FileStat, SignatureCheck, SignatureVerifier, SignerEmail};
pub use files::{LocalFiles, RepoFiles, Root};
pub use graph::{CommitGraph, CommitGraphBuilder};
pub use mailmap::{Mailmap, MailmapEntry};
pub use oid::{Oid, OidMap, OidSet};
pub use ops::{
    ApplyPatch, Archive, Bundle, BundlePreview, CloneRequest, ConfigEntry, ContentsToFetch, Deepen,
    Directory, DirectoryEntry, FormatPatch, GhOutput, HeadState, LogScope, MachineGit, MergeMode,
    Operations, Outcome, PartialClone, PatchFile, Program, PullMode, RefUpdate, RemoteChange,
    RemoteCheck, RemoteEntry, RepositoryForm, ResetMode, Sequence, SigningKey, SparseCheckout,
    StashOptions, SubmoduleChange, SubmoduleState, SubmoduleUpdate, Subtree, SubtreeOp, Subtrees,
    WorktreeChange, WorktreeChanges,
};
pub use range_diff::{
    RangeCommit, RangePair, RangeStatus, parse_range_diff, rebase_onto, rebase_onto_from_head,
    reflog_keeps_history,
};
pub use refs::{RefEntry, RefKind, ReflogEntry, Refs, RepoPaths};
pub use repo_programs::{ProgramsHeld, RepositoryProgram, RepositoryPrograms};
pub use status::{Status, StatusEntry, StatusKind};
pub use text::CommitText;
pub use topo::{Order as HistoryOrder, RawCommit};
