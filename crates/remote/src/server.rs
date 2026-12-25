//! daemon の側: 要求を読み、手元の `GitBackend` で実行して応答を書く。要求はそれぞれ別のスレッドで処理し、
//! 応答は番号で対応づける（重い要求が軽い要求を待たせない）。

use amonhen_model::tr;
use std::collections::HashMap;
use std::io::{self, Read, Write};
use std::sync::atomic::{AtomicBool, AtomicU8, Ordering};
use std::sync::{Arc, Mutex};

use amonhen_model::i18n::{self, Lang};
use amonhen_model::{GitBackend, Oid, Result};
use serde::Serialize;

use crate::frame::{self, Kind};
use crate::guard::{Admission, Guard};
use crate::wire::{
    BUILD_ID, Bytes, CommitTextWire, GraphWire, HELLO_VERSION, Hello, Notification, Op, Request,
};

type Writer = Arc<Mutex<Box<dyn Write + Send>>>;

/// 手元の共有の daemon が、自分のコアでつないだ側を手伝う所。
pub trait Host: Send + Sync {
    /// History を用意して、その永続キャッシュのフォルダとレイアウトを返す。
    fn prepared_history(&self) -> Result<amonhen_model::PreparedHistory>;
    /// つないだ側のコアから任された処理を実行する。
    fn delegate(&self, request: &[u8]) -> Result<amonhen_model::Delegated>;
    /// `delegate` の、答えを少しずつ返すもの。途中の答えを `part` に渡し、最後の答えを返す。`cancelled` が true に
    /// なったら、残りはやめてよい。
    fn delegate_stream(
        &self,
        request: &[u8],
        part: &dyn Fn(amonhen_model::Delegated),
        cancelled: &(dyn Fn() -> bool + Sync),
    ) -> Result<amonhen_model::Delegated> {
        let _ = (part, cancelled);
        self.delegate(request)
    }
    /// このリポジトリのためにつないでいる SSH 先のエンジン（`ssh::RemoteEngine::describe`）。SSH 先でなければ None。
    fn remote_engine(&self) -> Option<String> {
        None
    }
}

/// 検索のために数えたコミット（同じ起点で何度も探すときに読み直さない）。
type CommitList = Mutex<Option<(Vec<Oid>, Arc<Vec<Oid>>)>>;

/// 件名・作者名の検索のための、数えたコミットと索引。共有の daemon では、同じリポジトリの相手のあいだで共有する。
#[derive(Default)]
pub struct SearchCache {
    commits: CommitList,
    texts: amonhen_model::search::TextIndexCache,
}

impl SearchCache {
    /// 検索の索引の行の数とバイト数（まだ作っていなければ None）。
    pub fn text_index_stats(&self) -> Option<(usize, usize)> {
        self.texts.stats()
    }
}

pub struct Server {
    backend: Arc<dyn GitBackend>,
    search: Arc<SearchCache>,
    writer: Writer,
    /// 走っている要求の、取り消しの印。
    cancels: Arc<Mutex<HashMap<u64, Arc<AtomicBool>>>>,

    /// 大きな応答を圧縮するか（SSH では圧縮し、手元のソケットではしない）。
    compress: bool,
    host: Option<Arc<dyn Host>>,
    /// 相手が挨拶で伝えた言語（`Lang` の値）。答えのエラーの文に使う。
    language: Arc<AtomicU8>,
    /// 相手（共有の daemon につないだ FE）の環境。要求で動かす git・ssh に渡す。
    client_env: Arc<std::sync::RwLock<Arc<amonhen_model::process::ClientEnv>>>,
    /// ペアリングした端末からの要求なら、通すものを決める門番。
    guard: Option<Arc<Guard>>,
}

impl Server {
    pub fn new(backend: Arc<dyn GitBackend>, output: impl Write + Send + 'static) -> Self {
        Self {
            backend,
            writer: Arc::new(Mutex::new(Box::new(output))),
            cancels: Arc::default(),
            search: Arc::default(),
            compress: true,
            host: None,
            language: Arc::new(AtomicU8::new(i18n::current() as u8)),
            client_env: Arc::default(),
            guard: None,
        }
    }

    /// 検索のための数えたコミットと索引を、ほかの相手と共有する。
    pub fn with_search_cache(mut self, search: Arc<SearchCache>) -> Self {
        self.search = search;
        self
    }

    /// daemon のコアで手伝えるようにする（`Request::PreparedHistory`・`Request::Delegate` に答える）。
    pub fn with_host(mut self, host: Arc<dyn Host>) -> Self {
        self.host = Some(host);
        self
    }

    /// 大きな応答も圧縮しない（手元のソケットで使う）。
    pub fn without_compression(mut self) -> Self {
        self.compress = false;
        self
    }

    /// 要求で動かす git・ssh に、つないだ FE の環境を渡す（`amonhen_model::process::with_client_env`）。
    pub fn with_client_env(mut self, env: amonhen_model::process::ClientEnv) -> Self {
        self.client_env = Arc::new(std::sync::RwLock::new(Arc::new(env)));
        self
    }

    /// 要求を門番に通す（ペアリングした端末からのつながり）。
    pub fn with_guard(mut self, guard: Guard) -> Self {
        self.guard = Some(Arc::new(guard));
        self
    }

    /// 知らせを送る関数（ファイルの監視から呼ぶ）。
    pub fn notifier(&self) -> impl Fn(Notification) + Send + Sync + 'static {
        let writer = self.writer.clone();
        let compress = self.compress;
        move |n| {
            if let Ok(payload) = postcard::to_allocvec(&n) {
                let _ = frame::write_with(
                    &mut *writer.lock().unwrap(),
                    Kind::Notify,
                    0,
                    &payload,
                    compress,
                );
            }
        }
    }

    /// 相手が閉じるまで要求を処理する。
    pub fn run(&self, mut input: impl Read) -> io::Result<()> {
        while let Some(f) = frame::read(&mut input)? {
            match f.kind {
                Kind::Request | Kind::LangRequest => {
                    // 言語つきなら先頭の 1 バイトが言語、なければ挨拶の言語。
                    let (asked, body) = match (f.kind, f.payload.split_first()) {
                        (Kind::LangRequest, Some((&b, rest))) => (Some(b), rest),
                        _ => (None, &f.payload[..]),
                    };
                    let request: Request = match postcard::from_bytes(body) {
                        Ok(r) => r,
                        Err(e) => {
                            self.reply(f.id, Err(tr!("Can’t read the request: {e}", e = e).into()));
                            continue;
                        }
                    };
                    if let Request::Hello { language, .. } = &request {
                        self.language
                            .store(Lang::parse(language) as u8, Ordering::Relaxed);
                    }
                    let asked = asked.unwrap_or_else(|| self.language.load(Ordering::Relaxed));
                    let lang = if asked == Lang::Ja as u8 {
                        Lang::Ja
                    } else {
                        Lang::En
                    };
                    let cancel = Arc::new(AtomicBool::new(false));
                    self.cancels.lock().unwrap().insert(f.id, cancel.clone());
                    let backend = self.backend.clone();
                    let writer = self.writer.clone();
                    let cancels = self.cancels.clone();
                    let search = self.search.clone();
                    let compress = self.compress;
                    let host = self.host.clone();
                    // 環境の差し替えは、この先の要求から（走っている要求は、始めたときの環境のまま）。
                    let guard = self.guard.clone();
                    if let Request::Environment(text) = &request
                        && guard.is_none()
                    {
                        *self.client_env.write().unwrap() =
                            Arc::new(amonhen_model::process::ClientEnv::decode(text));
                        self.reply(f.id, encode(&()));
                        continue;
                    }
                    let client_env = self.client_env.read().unwrap().clone();
                    std::thread::spawn(move || {
                        let result = amonhen_model::process::with_client_env(&client_env, || {
                            i18n::with(lang, || {
                                // 通したら、終わるまで `_permit` を持つ。
                                let _permit = match guard.as_ref().map(|g| g.admit(&request)) {
                                    None => None,
                                    Some(Err(e)) => return Err(e),
                                    Some(Ok(Admission::Reply(reply))) => return Ok(reply),
                                    Some(Ok(Admission::Run(permit))) => Some(permit),
                                };
                                match (request, &host) {
                                    (Request::PreparedHistory, Some(h)) => h
                                        .prepared_history()
                                        .and_then(|p| encode(&Some(share_prepared(p)))),
                                    (Request::Delegate(bytes), Some(h)) => {
                                        h.delegate(&bytes.0).and_then(|d| encode(&share(d)))
                                    }
                                    (Request::DelegateStream(bytes), Some(h)) => h
                                        .delegate_stream(
                                            &bytes.0,
                                            &|d| {
                                                if let Ok(payload) = encode(&share(d)) {
                                                    let mut out = writer.lock().unwrap();
                                                    let _ = frame::write_with(
                                                        &mut *out,
                                                        Kind::Part,
                                                        f.id,
                                                        &payload,
                                                        compress,
                                                    );
                                                }
                                            },
                                            &|| cancel.load(Ordering::Relaxed),
                                        )
                                        .and_then(|d| encode(&share(d))),
                                    (Request::Delegate(_) | Request::DelegateStream(_), None) => {
                                        Err(tr!("This daemon doesn’t take delegated work").into())
                                    }
                                    (Request::RemoteEngine, Some(h)) => encode(&h.remote_engine()),
                                    (request, _) => handle(&*backend, &search, request, &cancel),
                                }
                            })
                        });
                        cancels.lock().unwrap().remove(&f.id);
                        write_reply(&writer, f.id, result, compress);
                    });
                }
                Kind::Cancel => {
                    if let Some(c) = self.cancels.lock().unwrap().get(&f.id) {
                        c.store(true, Ordering::Relaxed);
                    }
                }
                _ => {}
            }
        }
        Ok(())
    }

    fn reply(&self, id: u64, result: Result<Vec<u8>>) {
        write_reply(&self.writer, id, result, self.compress);
    }
}

/// 要求に答えられないことを、相手の挨拶への答えとして伝える（標準エラーは、つなぐ側が読めるとは限らない）。
/// `reason` は相手の言語で呼ぶ。
pub fn refuse(
    mut input: impl Read,
    mut output: impl Write,
    reason: impl FnOnce() -> amonhen_model::Error,
) -> io::Result<()> {
    while let Some(f) = frame::read(&mut input)? {
        if !matches!(f.kind, Kind::Request | Kind::LangRequest) {
            continue;
        }
        let body = &f.payload[usize::from(f.kind == Kind::LangRequest).min(f.payload.len())..];
        let (lang, other) = match postcard::from_bytes(body) {
            Ok(Request::Hello {
                language, build, ..
            }) => (Lang::parse(&language), (build != BUILD_ID).then_some(build)),
            _ => (i18n::current(), None),
        };
        let message = i18n::with(lang, || match other {
            Some(build) => other_build(&build, BUILD_ID),
            None => reason().to_string(),
        });
        frame::write_with(&mut output, Kind::Err, f.id, message.as_bytes(), true)?;
        return output.flush();
    }
    Ok(())
}

fn write_reply(writer: &Writer, id: u64, result: Result<Vec<u8>>, compress: bool) {
    let mut out = writer.lock().unwrap();
    let _ = match result {
        Ok(payload) => frame::write_with(&mut *out, Kind::Ok, id, &payload, compress),
        Err(e) => frame::write_with(&mut *out, Kind::Err, id, e.to_string().as_bytes(), compress),
    };
}

/// 用意した History を送る形にする。レイアウトは共有メモリに置く（作れなければ送らず、つないだ側が計算する）。
fn share_prepared(p: amonhen_model::PreparedHistory) -> crate::wire::PreparedReply {
    #[cfg_attr(not(all(unix, not(target_os = "android"))), allow(unused_mut))]
    let mut out = crate::wire::PreparedReply {
        path: p.cache.display().to_string(),
        ..Default::default()
    };
    #[cfg(all(unix, not(target_os = "android")))]
    if let Some(layout) = p.layout
        && let Ok((name, offsets)) =
            crate::shm::publish(&[layout.nodes, layout.edges, layout.mainline])
    {
        out.region = Some(name);
        out.parts = offsets;
        out.lane_count = layout.lane_count;
    }
    out
}

/// 任せた処理の答えを送る形にする。大きなバイト列は共有メモリに置く（作れなければ、そのまま送る）。
fn share(d: amonhen_model::Delegated) -> crate::wire::DelegateReply {
    let mut out = crate::wire::DelegateReply {
        reply: Bytes(d.reply),
        ..Default::default()
    };
    if d.parts.is_empty() {
        return out;
    }
    #[cfg(all(unix, not(target_os = "android")))]
    if let Ok((name, offsets)) = crate::shm::publish(&d.parts) {
        out.region = Some(name);
        out.parts = offsets;
        return out;
    }
    out.inline = d.parts.iter().map(|p| Bytes(p.to_vec())).collect();
    out
}

fn strs(v: &[String]) -> Vec<&str> {
    v.iter().map(String::as_str).collect()
}

fn encode(value: &impl Serialize) -> Result<Vec<u8>> {
    Ok(postcard::to_allocvec(value)?)
}

/// `tips` から辿れるコミット（並びは問わない）。前回と同じ起点なら数え直さない。
fn commits_from(
    backend: &dyn GitBackend,
    cache: &CommitList,
    tips: &[Oid],
) -> Result<Arc<Vec<Oid>>> {
    if let Some((cached_tips, ids)) = &*cache.lock().unwrap()
        && cached_tips == tips
    {
        return Ok(ids.clone());
    }
    let ids: Arc<Vec<Oid>> = Arc::new(
        backend
            .read_commits(tips, &|_| false)?
            .into_iter()
            .map(|c| c.id)
            .collect(),
    );
    *cache.lock().unwrap() = Some((tips.to_vec(), ids.clone()));
    Ok(ids)
}

/// 相手のエンジンが別のビルドだった（つなぐ側は、自分と同じビルドのエンジンを選ぶので、ふつうは起きない）。
pub(crate) fn other_build(local: &str, daemon: &str) -> String {
    tr!(
        "The engine is a different build of Amon Hen (here {local}, engine {daemon})",
        local = local,
        daemon = daemon
    )
}

fn handle(
    backend: &dyn GitBackend,
    search: &SearchCache,
    request: Request,
    cancel: &AtomicBool,
) -> Result<Vec<u8>> {
    let files = || backend.files();
    match request {
        Request::Hello { build, .. } => {
            if build != BUILD_ID {
                return Err(other_build(&build, BUILD_ID).into());
            }
            encode(&Hello {
                version: HELLO_VERSION,
                build: BUILD_ID.to_owned(),
            })
        }
        Request::PreparedHistory => encode(&Option::<String>::None),
        Request::RemoteEngine => encode(&Option::<String>::None),
        // `Server::run` が受け取る（ここには来ない）。
        Request::Environment(_) => encode(&()),
        Request::Delegate(_) | Request::DelegateStream(_) => {
            Err(tr!("This daemon doesn’t take delegated work").into())
        }
        Request::Head => encode(&backend.head()?),
        Request::Tips => encode(&backend.tips()?),
        Request::Shallow => encode(&backend.shallow()?),
        Request::NewCommits { tips, known_tips } => {
            let commits = if known_tips.is_empty() {
                backend.read_commits(&tips, &|_| false)?
            } else {
                backend.commits_since(&tips, &known_tips)?
            };
            encode(&commits)
        }
        Request::CommitGraph { tips } => encode(&GraphWire::from(&backend.commit_graph(&tips)?)),
        Request::Paths => encode(&backend.paths()),
        Request::Refs => encode(&backend.refs()?),
        Request::CommitChanges(id) => encode(&backend.commit_changes(&id)?),
        Request::StashChanges(id) => encode(&backend.stash_changes(&id)?),
        Request::ChangesBetween(old, new) => encode(&backend.changes_between(old.as_ref(), &new)?),
        Request::Blob(id) => encode(&Bytes(backend.blob(&id)?.to_vec())),
        Request::PrefetchBlobs(ids) => encode(&backend.prefetch_blobs(&ids)?),
        Request::MissingBlobs(ids) => encode(&backend.missing_blobs(&ids)?),
        Request::ContentsToFetch { tips, scope, limit } => {
            encode(
                &backend
                    .contents_to_fetch(&tips, &scope, limit, &|| cancel.load(Ordering::Relaxed))?,
            )
        }
        Request::Status => encode(&backend.status()?),
        Request::WorktreeFile(path) => encode(&Bytes(backend.worktree_file(&path)?.to_vec())),
        Request::LineEndingRule(path) => encode(&backend.line_ending_rule(&path)?),
        Request::DiffAttributes(paths) => encode(&backend.diff_attributes(&strs(&paths))?),
        Request::TreeEntries(commit, path) => encode(&backend.tree_entries(&commit, &path)?),
        Request::TreePaths(commit) => encode(&backend.tree_paths(&commit)?),
        Request::ToWorktreeForm { path, content } => {
            encode(&Bytes(backend.to_worktree_form(&path, &content.0)?))
        }
        Request::Stage(paths) => encode(&backend.stage(&strs(&paths))?),
        Request::Unstage(paths) => encode(&backend.unstage(&strs(&paths))?),
        Request::SetIndexContent {
            path,
            mode,
            content,
        } => encode(&backend.set_index_content(&path, mode, &content.0)?),
        Request::Commit { message, amend } => encode(&backend.commit(&message, amend)?),
        Request::HasCommitGraph => encode(&backend.has_commit_graph()?),
        Request::WriteCommitGraph { split } => encode(&backend.write_commit_graph(split)?),
        Request::CommitTexts(ids) => {
            let texts: Vec<CommitTextWire> =
                backend.commit_texts(&ids)?.iter().map(Into::into).collect();
            encode(&texts)
        }
        Request::CommitSummaries(ids) => {
            let texts: Vec<CommitTextWire> = backend
                .commit_texts(&ids)?
                .iter()
                .map(CommitTextWire::summary)
                .collect();
            encode(&texts)
        }
        Request::CommitExtras(id) => encode(&backend.commit_extras(&id)?),
        Request::VerifySignatures(ids) => encode(&backend.verify_signatures(&ids)?),
        Request::TagObjects(ids) => {
            let objects: Vec<Option<Bytes>> = backend
                .tag_objects(&ids)?
                .into_iter()
                .map(|o| o.map(Bytes))
                .collect();
            encode(&objects)
        }
        Request::VerifyTags(tags) => {
            let tags: Vec<(Oid, Vec<u8>)> = tags.into_iter().map(|(id, b)| (id, b.0)).collect();
            encode(&backend.verify_tags(&tags)?)
        }
        Request::BranchCreatedAt(names) => {
            let names: Vec<&str> = names.iter().map(String::as_str).collect();
            encode(&backend.branch_created_at(&names)?)
        }
        Request::Reflog { name, limit } => encode(&backend.reflog(&name, limit)?),
        Request::Mailmap { known } => {
            let mailmap = backend.mailmap()?;
            encode(&(known != Some(mailmap.fingerprint())).then_some(&*mailmap))
        }
        Request::SearchTexts {
            tips,
            terms,
            mailmap,
        } => {
            let ids = commits_from(backend, &search.commits, &tips)?;
            let mailmap = if mailmap {
                Some(backend.mailmap()?).filter(|m| m.is_active())
            } else {
                None
            };
            let words = search.texts.search(
                &ids,
                &terms,
                mailmap.as_deref(),
                &|batch| backend.commit_texts(batch),
                &|| cancel.load(Ordering::Relaxed),
            )?;
            let found: Vec<Vec<Oid>> = words
                .iter()
                .map(|w| {
                    (0..ids.len())
                        .filter(|&i| w[i / 64] & (1 << (i % 64)) != 0)
                        .map(|i| ids[i])
                        .collect()
                })
                .collect();
            encode(&found)
        }
        Request::FileRead { root, path } => encode(&files().read(root, &path)?.map(Bytes)),
        Request::FileWrite { root, path, data } => encode(&files().write(root, &path, &data.0)?),
        Request::FileRemove { root, path } => encode(&files().remove(root, &path)?),
        Request::FileMode { root, path } => encode(&files().mode(root, &path)?),
        Request::FileSetMode { root, path, mode } => encode(&files().set_mode(root, &path, mode)?),
        Request::Op(op) => handle_op(backend, op, cancel),
    }
}

fn handle_op(backend: &dyn GitBackend, op: Op, cancel: &AtomicBool) -> Result<Vec<u8>> {
    let ops = backend.operations()?;
    match op {
        Op::LogMatching {
            tips,
            path,
            contents,
        } => encode(
            &ops.log_matching(&tips, path.as_deref(), contents.as_deref(), &|| {
                cancel.load(Ordering::Relaxed)
            })?,
        ),
        Op::LogMatchingCommits {
            commits,
            paths,
            contents,
        } => encode(&ops.log_matching_commits(&commits, &paths, &contents, &|| {
            cancel.load(Ordering::Relaxed)
        })?),
        Op::Blame { path, rev } => encode(&Bytes(ops.blame(&path, rev.as_ref())?)),
        Op::FileLog {
            path,
            limit,
            merges,
        } => encode(&Bytes(ops.file_log(&path, limit, merges)?)),
        Op::HeadState => encode(&ops.head_state()?),
        Op::ResolveRefs(names) => encode(&ops.resolve_refs(&names)?),
        Op::UpdateRef {
            name,
            value,
            expected,
        } => encode(&ops.update_ref(&name, value.as_ref(), expected.as_ref())?),
        Op::UpdateRefs(updates) => encode(&ops.update_refs(&updates)?),
        Op::Reset { mode, oid } => encode(&ops.reset(mode, &oid)?),
        Op::SwitchTo(head) => encode(&ops.switch_to(&head)?),
        Op::WriteBlob(content) => encode(&ops.write_blob(&content.0)?),
        Op::ReadBlob(oid) => encode(&Bytes(ops.read_blob(&oid)?)),
        Op::SwitchBranch(name) => encode(&ops.switch_branch(&name)?),
        Op::TrackBranch(name) => encode(&ops.track_branch(&name)?),
        Op::CreateBranch {
            name,
            start,
            checkout,
        } => encode(&ops.create_branch(&name, &start, checkout)?),
        Op::DeleteBranch { name, force } => encode(&ops.delete_branch(&name, force)?),
        Op::RenameBranch { from, to } => encode(&ops.rename_branch(&from, &to)?),
        Op::CreateTag {
            name,
            target,
            message,
        } => encode(&ops.create_tag(&name, &target, message.as_deref())?),
        Op::DeleteTag(name) => encode(&ops.delete_tag(&name)?),
        Op::RemoteTags(remote) => encode(&ops.remote_tags(&remote)?),
        Op::PushTags {
            remote,
            names,
            force,
            delete,
        } => encode(&ops.push_tags(&remote, &strs(&names), force, delete)?),
        Op::CheckBranchName(name) => encode(&ops.check_branch_name(&name)?),
        Op::IsAncestor {
            ancestor,
            descendant,
        } => encode(&ops.is_ancestor(&ancestor, &descendant)?),
        Op::PredictMerge { ours, theirs } => encode(&ops.predict_merge(&ours, &theirs)?),
        Op::PredictReplay { onto, picks } => encode(&ops.predict_replay(&onto, &picks)?),
        Op::RangeDiff(ranges, factor) => encode(&ops.range_diff(&ranges, factor)?),
        Op::Archive(options) => {
            let data = ops.archive(&options)?;
            // 答えは 1 つのフレームで送るので、それに収まらなければ送る前に断る（つながりを切らない）。
            if data.len() as u64 + 4096 > u64::from(frame::MAX_FRAME) {
                return Err(tr!(
                    "The archive is {size} MB, more than can be brought here at once (1 GB). Choose a folder to export, or run git archive where the repository is",
                    size = data.len() >> 20
                )
                .into());
            }
            encode(&Bytes(data))
        }
        Op::Bundle(options) => {
            let data = ops.bundle(&options)?;
            // 答えは 1 つのフレームで送るので、それに収まらなければ送る前に断る（つながりを切らない）。
            if data.len() as u64 + 4096 > u64::from(frame::MAX_FRAME) {
                return Err(tr!(
                    "The bundle is {size} MB, more than can be brought here at once (1 GB). Leave out older history (choose a base), or run git bundle where the repository is",
                    size = data.len() >> 20
                )
                .into());
            }
            encode(&Bytes(data))
        }
        Op::BundlePreview(options, limit) => encode(&ops.bundle_preview(&options, limit)?),
        Op::FetchBundle(bundle, name) => encode(&ops.fetch_bundle(&bundle.0, &name)?),
        Op::MissingCommits(ids) => encode(&ops.missing_commits(&ids)?),
        Op::ArchiveContentsToFetch(rev, paths, limit) => {
            encode(&ops.archive_contents_to_fetch(&rev, &paths, limit)?)
        }
        Op::Resolve(rev) => encode(&ops.resolve(&rev)?),
        Op::Merge(revs, mode) => encode(&ops.merge(&revs, mode)?),
        Op::Rebase { onto, update_refs } => encode(&ops.rebase(&onto, update_refs)?),
        Op::CherryPick { oids, is_merge } => encode(&ops.cherry_pick(&oids, is_merge)?),
        Op::Revert { oids, is_merge } => encode(&ops.revert(&oids, is_merge)?),
        Op::RebaseTodo {
            base,
            todo,
            message,
            rebase_merges,
            update_refs,
        } => encode(&ops.rebase_todo(
            base.as_ref(),
            &todo,
            message.as_deref(),
            rebase_merges,
            update_refs,
        )?),
        Op::SequenceInProgress => encode(&ops.sequence_in_progress()?),
        Op::RebaseProgress => encode(&ops.rebase_progress()?),
        Op::Abort(s) => encode(&ops.abort(s)?),
        Op::ContinueSequence(s) => encode(&ops.continue_sequence(s)?),
        Op::SkipSequence(s) => encode(&ops.skip_sequence(s)?),
        Op::FormatPatch { commits, options } => encode(&ops.format_patch(&commits, &options)?),
        Op::Am { mbox, three_way } => encode(&ops.am(&mbox.0, three_way)?),
        Op::AmThreeWay => encode(&ops.am_three_way()?),
        Op::ApplyPatch { patch, options } => encode(&ops.apply_patch(&patch.0, &options)?),
        Op::TakeSide { path, ours } => encode(&ops.take_side(&path, ours)?),
        Op::ConflictStages(path) => encode(&ops.conflict_stages(&path)?),
        Op::Fetch(remote) => encode(&ops.fetch(remote.as_deref())?),
        Op::Deepen(how) => encode(&ops.deepen(&how)?),
        Op::FetchAllContents(remote) => encode(&ops.fetch_all_contents(&remote)?),
        Op::Pull(mode) => encode(&ops.pull(mode)?),
        Op::BranchTracking => encode(&ops.branch_tracking()?),
        Op::Push {
            remote,
            branch,
            remote_branch,
            force,
            expect,
            set_upstream,
        } => encode(&ops.push(
            &remote,
            &branch,
            &remote_branch,
            force,
            expect.as_ref(),
            set_upstream,
        )?),
        Op::RestoreWorktree(paths) => encode(&ops.restore_worktree(&strs(&paths))?),
        Op::StashPush {
            message,
            include_untracked,
        } => encode(&ops.stash_push(message.as_deref(), include_untracked)?),
        Op::StashApply { name, pop } => encode(&ops.stash_apply(&name, pop)?),
        Op::StashDrop(name) => encode(&ops.stash_drop(&name)?),
        Op::StashStore { oid, message } => encode(&ops.stash_store(&oid, &message)?),
        Op::StashBranch { branch, name } => encode(&ops.stash_branch(&branch, &name)?),
        Op::CountApart { left, right } => encode(&ops.count_apart(&left, &right)?),
        Op::UpdateSubmodules(paths, options) => {
            encode(&ops.update_submodules(&strs(&paths), &options)?)
        }
        Op::Submodules => encode(&ops.submodules()?),
        Op::ChangeSubmodule(change) => encode(&ops.change_submodule(&change.0)?),
        Op::Subtrees => encode(&ops.subtrees()?),
        Op::Subtree(op) => encode(&ops.subtree(&op.0)?),
        Op::StashPushWith(options) => encode(&ops.stash_push_with(&options)?),
        Op::OrphanBranch(name, keep_files) => encode(&ops.orphan_branch(&name, keep_files)?),
        Op::RerereForget(path) => encode(&ops.rerere_forget(&path)?),
        Op::RerereForgetAll => encode(&ops.rerere_forget_all()?),
        Op::IgnoredFiles => encode(&ops.ignored_files()?),
        Op::DeleteIgnored(paths) => encode(&ops.delete_ignored(&strs(&paths))?),
        Op::RestoreFrom(rev, paths, staged) => {
            encode(&ops.restore_from(&rev, &strs(&paths), staged)?)
        }
        Op::ConfigList => encode(&ops.config_list()?),
        Op::ConfigKeys => encode(&ops.config_keys()?),
        Op::ConfigSet(key, value) => encode(&ops.config_set(&key, value.as_deref())?),
        Op::ConfigSetGlobal(key, value) => encode(&ops.config_set_global(&key, value.as_deref())?),
        Op::ConfigSetAll(key, values, global) => {
            encode(&ops.config_set_all(&key, &values, global)?)
        }
        Op::GitVersion => encode(&ops.git_version()?),
        Op::RepositoryForm => encode(&ops.repository_form()?),
        Op::SparseCheckout(folders) => encode(&ops.sparse_checkout(folders.as_deref())?),
        Op::TreeFolders(rev, path) => encode(&ops.tree_folders(&rev, &path)?),
        Op::Maintenance(on) => encode(&ops.maintenance(on)?),
        Op::Remotes => encode(&ops.remotes()?),
        Op::CheckRemote(url) => encode(&ops.check_remote(&url)?),
        Op::LfsTrack(pattern, track) => encode(&ops.lfs_track(&pattern, track)?),
        Op::LfsFileCount => encode(&ops.lfs_file_count()?),
        Op::SigningKeys(format) => encode(&ops.signing_keys(&format)?),
        Op::Programs(name) => encode(&ops.programs(&name)?),
        Op::ListDirectory(path) => encode(&ops.list_directory(&path)?),
        Op::Gh(args) => encode(&ops.gh(&args)?),
        Op::Assistant {
            program,
            args,
            input,
            stream,
        } => encode(&ops.assistant(&program, &args, &input, stream.as_deref())?),
        Op::AssistantOutput(stream, from) => encode(&ops.assistant_output(&stream, from)?),
        Op::AssistantCli(program) => encode(&ops.assistant_cli(&program)?),
        Op::CloneRepository(request) => encode(&ops.clone_repository(&request)?),
        Op::BundleFile(path) => encode(&ops.bundle_file(&path)?),
        Op::ExcludesFile => encode(&ops.excludes_file()?),
        Op::SaveExcludesFile(text) => encode(&ops.save_excludes_file(&text)?),
        Op::ProcessEnvironment => encode(&ops.process_environment()?),
        Op::MachineGit => encode(&ops.machine_git()?),
        Op::SetMachineGit(git) => encode(&ops.set_machine_git(git.as_deref())?),
        Op::ChangeRemote(change) => encode(&ops.change_remote(&change.0)?),
        Op::WorktreeList => encode(&Bytes(ops.worktree_list()?)),
        Op::WorktreeChanges(paths, fresh) => encode(&ops.worktree_changes(&paths, fresh)?),
        Op::ChangeWorktree(change) => encode(&ops.change_worktree(&change)?),
        Op::WorkingStats => encode(&ops.working_stats()?),
        Op::WorkingStatsSplit => encode(&ops.working_stats_split()?),
        Op::DeleteRemoteBranch {
            remote,
            branch,
            expect,
        } => encode(&ops.delete_remote_branch(&remote, &branch, expect.as_ref())?),
        Op::IgnoreMatches(patterns, limit) => encode(&ops.ignore_matches(&patterns, limit)?),
        // daemon の中の記録（daemon では、git を動かしているのは手元の backend）。
        Op::Activity => encode(&amonhen_model::activity::entries()),
        Op::CancelActivity(seq) => encode(&amonhen_model::activity::cancel(seq)),
    }
}
