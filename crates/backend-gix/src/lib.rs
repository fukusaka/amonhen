//! gix による GitBackend の実装。

use amonhen_model::tr;
use std::collections::HashMap;
use std::path::Path;

use std::ops::Range;
use std::sync::{Arc, Mutex, RwLock};

use amonhen_model::Operations as _;
use amonhen_model::{
    ChangeKind, CommitText, FileChange, GitBackend, Oid, OidSet, RawCommit, RefEntry, RefKind,
    Refs, RepoPaths, Result,
};
use gix::objs::Find;
use rayon::prelude::*;

mod mailmap;

/// 読み取りは gix で同じプロセスの中で行い、書き込みと status は git に任せる（`amonhen_backend_cli`）。
pub struct GixBackend {
    /// 開いたリポジトリと、そのときの `config` の印。gix は設定を開いたときに一度だけ読むので、`config` が
    /// 変わったら（Publish で上流を決めた、端末で `git config` した）開き直す（`local`）。
    repo: RwLock<Opened>,
    /// リポジトリの `config`（worktree が違っても共通の git dir のもの）。
    config_path: std::path::PathBuf,
    /// bare リポジトリでは `None`。
    git: Option<amonhen_backend_cli::Git>,
    filters: Mutex<Option<Filters>>,
    /// 開いた場所（mailmap の設定を読み直すため、開き直す）。
    opened_from: std::path::PathBuf,
    mailmap: mailmap::MailmapCache,
}

struct Opened {
    repo: gix::ThreadSafeRepository,
    config: Option<(std::time::SystemTime, u64)>,
}

/// ファイルの印（更新時刻と大きさ）。読めなければ `None`。
fn stamp(path: &Path) -> Option<(std::time::SystemTime, u64)> {
    let meta = std::fs::metadata(path).ok()?;
    Some((meta.modified().ok()?, meta.len()))
}

/// 改行の変換などの pipeline と属性の引き方。作るのに大きなリポジトリでは数 ms かかる（`.gitattributes` の対応表を
/// index から作る）ので、index が変わるまで使い回す。
struct Filters {
    index_stamp: Option<(std::time::SystemTime, u64)>,
    pipeline: gix::filter::plumbing::Pipeline,
    attributes: gix::worktree::Stack,
    index: gix::worktree::IndexPersistedOrInMemory,
}

impl GixBackend {
    pub fn open(path: impl AsRef<Path>) -> Result<Self> {
        let repo = Self::discover(path.as_ref())?;
        let git = repo.work_dir().map(amonhen_backend_cli::Git::new);
        let config_path = repo.to_thread_local().common_dir().join("config");
        Ok(Self {
            repo: RwLock::new(Opened {
                config: stamp(&config_path),
                repo,
            }),
            config_path,
            git,
            filters: Mutex::new(None),
            opened_from: path.as_ref().to_path_buf(),
            mailmap: Default::default(),
        })
    }

    fn discover(path: &Path) -> Result<gix::ThreadSafeRepository> {
        // gix は、開いたときの pack の数から読める pack の枠を決め（既定は 1.1 倍、最低 32）、後から増やせない。
        // partial clone では中身を取るたびに pack が 1 つ増える（fetch も、git が自分で取るときも）ので、開いた
        // ままでも読めるよう枠を多めにとる。
        let slots = gix::odb::store::init::Slots::AsNeededByDiskState {
            multiplier: 2.0,
            minimum: 4096,
        };
        Ok(gix::ThreadSafeRepository::discover_opts(
            path,
            Default::default(),
            |opts, _| opts.object_store_slots(slots),
        )?)
    }

    /// このスレッドで使うリポジトリ。`config` が開いたときから変わっていれば、開き直してから返す（ブランチの
    /// 上流やリモートなど、設定から読むものを新しくする）。変わっていなければ印を見るだけ（stat 1 回）。
    fn local(&self) -> gix::Repository {
        let now = stamp(&self.config_path);
        {
            let opened = self.repo.read().unwrap_or_else(|e| e.into_inner());
            if opened.config == now {
                return opened.repo.to_thread_local();
            }
        }
        let mut opened = self.repo.write().unwrap_or_else(|e| e.into_inner());
        if opened.config != now {
            // 開き直せなければ（途中まで書かれた設定など）、前のまま使い、次の呼び出しでまた試す。
            if let Ok(repo) = Self::discover(&self.opened_from) {
                *opened = Opened { repo, config: now };
            }
        }
        opened.repo.to_thread_local()
    }
}

/// `part` が `whole` の中で占める位置。
fn range_in(whole: &[u8], part: &[u8]) -> Range<u32> {
    let start = part.as_ptr() as usize - whole.as_ptr() as usize;
    start as u32..(start + part.len()) as u32
}

fn trim(bytes: &[u8]) -> &[u8] {
    bytes.trim_ascii()
}

/// History を作るとき、同じ深さのコミットがこれだけあれば並列に読む（少なければ 1 本のスレッドで順に読む）。
/// git/git（8.2 万コミット、32 コア）で 16〜64 がいちばん速く、ほぼ同じだった。スレッドを起こす回数の少ない 64 にする。
const PARALLEL_READ_MIN: usize = 64;

/// 並列に読むときの、スレッドごとの読み手（リポジトリと、展開に使うバッファ）。
type Reader = Mutex<Option<(gix::Repository, Vec<u8>)>>;

/// コミット 1 つの親と日時。commit-graph にあればオブジェクトを展開せずに済ませる。
/// shallow clone の境界のコミット（`shallow` にある）は、git と同じく親のないコミットとして扱う（親は手元にない）。
fn read_commit(
    repo: &gix::Repository,
    graph: Option<&gix::commitgraph::Graph>,
    hash: gix::hash::Kind,
    buf: &mut Vec<u8>,
    shallow: &OidSet,
    id: &Oid,
) -> Result<RawCommit> {
    let mut commit = read_commit_object(repo, graph, hash, buf, id)?;
    if shallow.contains(id) {
        commit.parents.clear();
    }
    Ok(commit)
}

fn read_commit_object(
    repo: &gix::Repository,
    graph: Option<&gix::commitgraph::Graph>,
    hash: gix::hash::Kind,
    buf: &mut Vec<u8>,
    id: &Oid,
) -> Result<RawCommit> {
    let oid = gix::ObjectId::from_bytes_or_panic(&id.0);
    if let Some(graph) = graph
        && let Some(pos) = graph.lookup(oid)
    {
        let commit = graph.commit_at(pos);
        let parents = commit
            .iter_parents()
            .map(|p| to_oid(graph.id_at(p?)))
            .collect::<Result<_>>()?;
        return Ok(RawCommit {
            id: *id,
            commit_time: commit.committer_timestamp() as i64,
            parents,
        });
    }
    let data = repo
        .objects
        .try_find(&oid, buf)?
        .ok_or_else(|| tr!("Commit {id} not found", id = id))?;
    let iter = || gix::objs::CommitRefIter::from_bytes(data.data, hash);
    let parents = iter()
        .parent_ids()
        .map(|p| to_oid(&p))
        .collect::<Result<_>>()?;
    let commit_time = iter().committer()?.time()?.seconds;
    Ok(RawCommit {
        id: *id,
        commit_time,
        parents,
    })
}

/// partial clone なら、足りないオブジェクトを取ってくる remote（git 2.24 からの `remote.<name>.promisor`、
/// それより古い git が書く `extensions.partialClone`）。
fn promisor_remote(repo: &gix::Repository) -> Option<String> {
    let config = repo.config_snapshot();
    if let Some(name) = config.string("extensions.partialClone") {
        return Some(name.to_string());
    }
    repo.remote_names()
        .into_iter()
        .map(|name| name.to_string())
        .find(|name| config.boolean(&format!("remote.{name}.promisor")) == Some(true))
}

/// `git log --raw --no-renames` と同じく、`tips` から辿ったマージでないコミットが変えた blob を `visit` に渡す
/// （`visit` が false を返したらやめる）。blob は読まず tree だけを比べるので、partial clone でも取りに行かない。
/// パスはそのファイルかフォルダの下だけを比べる（git の pathspec のワイルドカードは読まない）。git の
/// `-- <path>` と違って履歴を簡略化しないので、マージで捨てられた横の枝の変更も数える。
fn changed_blobs(
    repo: &gix::Repository,
    tips: &[Oid],
    scope: &amonhen_model::LogScope,
    cancelled: &dyn Fn() -> bool,
    visit: &mut dyn FnMut(Oid) -> bool,
) -> Result<()> {
    use gix::revision::walk::Sorting;
    use gix::traverse::commit::simple::CommitTimeOrder;

    let mut repo = repo.clone();
    // 親の tree は、ひとつ前に比べたコミットの tree であることが多い。
    repo.object_cache_size_if_unset(64 << 20);
    let order = CommitTimeOrder::NewestFirst;
    let sorting = match scope.after {
        Some(seconds) => Sorting::ByCommitTimeCutoff { order, seconds },
        None => Sorting::ByCommitTime(order),
    };
    let tips = tips
        .iter()
        .map(|t| gix::ObjectId::from_bytes_or_panic(&t.0));
    let shallow = repo.shallow_commits()?;
    let paths: Vec<&str> = scope
        .paths
        .iter()
        .map(|p| p.trim_end_matches('/'))
        .collect();
    let mut differ = TreeDiffer::default();
    for info in repo.rev_walk(tips).sorting(sorting).all()? {
        if cancelled() {
            return Err(amonhen_model::i18n::cancelled().into());
        }
        let info = info.map_err(|e| e.to_string())?;
        if info.parent_ids.len() > 1 {
            continue;
        }
        let commit = info.object()?;
        if scope
            .before
            .is_some_and(|before| commit.time().is_ok_and(|t| t.seconds > before))
        {
            continue;
        }
        let boundary = shallow.as_ref().is_some_and(|s| s.contains(&info.id));
        let old = match info.parent_ids.first().filter(|_| !boundary) {
            Some(parent) => Some(repo.find_commit(*parent)?.tree_id()?.detach()),
            None => None,
        };
        let new = commit.tree_id()?.detach();
        let tree = gix::object::tree::EntryKind::Tree.into();
        let roots = [(old.map(|id| (tree, id)), Some((tree, new)))];
        let entries: Vec<_> = if paths.is_empty() {
            roots.to_vec()
        } else {
            let at = |root: Option<gix::ObjectId>, path: &str| -> Result<_> {
                let Some(root) = root else { return Ok(None) };
                Ok(repo
                    .find_tree(root)?
                    .peel_to_entry_by_path(path)?
                    .map(|e| (e.mode(), e.object_id())))
            };
            paths
                .iter()
                .map(|p| Ok((at(old, p)?, at(Some(new), p)?)))
                .collect::<Result<_>>()?
        };
        for (old, new) in entries {
            if !differ.changed(&repo, old, new, visit)? {
                return Ok(());
            }
        }
    }
    Ok(())
}

type Entry = (gix::object::tree::EntryMode, gix::ObjectId);

/// `changed_blobs` で、2 つの版の tree の項目を比べる。使い回す入れ物を持つ。
#[derive(Default)]
struct TreeDiffer {
    state: gix::diff::tree::State,
    old: Vec<u8>,
    new: Vec<u8>,
}

impl TreeDiffer {
    /// `old` から `new` で変わった blob を `visit` に渡す（tree なら中を比べる）。`visit` が false を返したら false。
    fn changed(
        &mut self,
        repo: &gix::Repository,
        old: Option<Entry>,
        new: Option<Entry>,
        visit: &mut dyn FnMut(Oid) -> bool,
    ) -> Result<bool> {
        use gix::diff::tree::recorder::Change;
        use gix::objs::FindExt as _;

        if old == new {
            return Ok(true);
        }
        let tree = |e: Option<Entry>| e.filter(|(mode, _)| mode.is_tree()).map(|(_, id)| id);
        let (old_tree, new_tree) = (tree(old), tree(new));
        let mut changes = Vec::new();
        // ファイルの版はそのまま数える（フォルダは下で中を比べる。ファイルとフォルダが入れ替わることもある）。
        for (mode, id) in [old, new].into_iter().flatten() {
            changes.push((mode, id));
        }
        if old_tree.is_some() || new_tree.is_some() {
            let empty = gix::objs::TreeRefIter::from_bytes(&[], repo.object_hash());
            let lhs = match old_tree {
                Some(id) => repo.objects.find_tree_iter(&id, &mut self.old)?,
                None => empty,
            };
            let rhs = match new_tree {
                Some(id) => repo.objects.find_tree_iter(&id, &mut self.new)?,
                None => empty,
            };
            let mut recorder = gix::diff::tree::Recorder::default().track_location(None);
            gix::diff::tree(lhs, rhs, &mut self.state, &repo.objects, &mut recorder)
                .map_err(|e| e.to_string())?;
            for change in recorder.records {
                match change {
                    Change::Addition {
                        entry_mode, oid, ..
                    }
                    | Change::Deletion {
                        entry_mode, oid, ..
                    } => changes.push((entry_mode, oid)),
                    Change::Modification {
                        previous_entry_mode,
                        previous_oid,
                        entry_mode,
                        oid,
                        ..
                    } => {
                        changes.push((previous_entry_mode, previous_oid));
                        changes.push((entry_mode, oid));
                    }
                }
            }
        }
        // tree そのものの変化は中のファイルの変化として出る。submodule（コミット）は数えない。
        for (mode, id) in changes {
            if mode.is_blob_or_symlink() && !visit(to_oid(&id)?) {
                return Ok(false);
            }
        }
        Ok(true)
    }
}

fn to_oid(id: &gix::oid) -> Result<Oid> {
    let bytes: [u8; 20] = id
        .as_bytes()
        .try_into()
        .map_err(|_| tr!("Only SHA-1 repositories are supported"))?;
    Ok(Oid(bytes))
}

impl GixBackend {
    /// `.gitmodules` のサブモジュールの行（パスの順）。gix は作業ツリーになければ index か HEAD のツリーの blob を
    /// 読むので、partial clone で取り出していない（`--no-checkout` など）と中身が手元になく、ref の一覧ごと失敗する。
    /// そのときはその blob だけを取ってから読み直す。
    fn submodule_entries(&self, repo: &gix::Repository) -> Result<Vec<RefEntry>> {
        let read = |repo: &gix::Repository| -> Result<Vec<RefEntry>> {
            let mut subs = Vec::new();
            for sm in repo.submodules()?.into_iter().flatten() {
                let target = sm
                    .index_id()
                    .ok()
                    .flatten()
                    .map(|id| to_oid(id.as_ref()))
                    .transpose()?;
                subs.push(RefEntry {
                    kind: RefKind::Submodule,
                    name: sm.path()?.to_string(),
                    target,
                    detail: None,
                    ahead: 0,
                    behind: 0,
                    gone: false,
                });
            }
            subs.sort_by(|a, b| a.name.cmp(&b.name));
            Ok(subs)
        };
        let error = match read(repo) {
            Ok(subs) => return Ok(subs),
            Err(e) => e,
        };
        let blob = promisor_remote(repo).and_then(|_| {
            let tree = repo.head_tree().ok()?;
            let entry = tree.lookup_entry_by_path(".gitmodules").ok()??;
            to_oid(entry.oid()).ok()
        });
        let Some(blob) = blob else {
            return Err(error);
        };
        // 足りなければ git に読ませる（取ってくる）。どの版の git でも 1 つなら取れる。
        self.blob(&blob)?;
        read(&self.local())
    }

    /// 改行の変換などの pipeline を使う（index が変わっていれば作り直す）。
    fn with_filters<T>(
        &self,
        f: impl FnOnce(&mut Filters, &gix::Repository) -> Result<T>,
    ) -> Result<T> {
        let repo = self.local();
        let stamp = std::fs::metadata(repo.index_path())
            .ok()
            .and_then(|m| Some((m.modified().ok()?, m.len())));
        let mut cached = self.filters.lock().unwrap();
        if cached.as_ref().is_none_or(|c| c.index_stamp != stamp) {
            let (pipeline, attributes, index) = builtin_filters(&repo)?;
            *cached = Some(Filters {
                index_stamp: stamp,
                pipeline,
                attributes,
                index,
            });
        }
        f(cached.as_mut().expect("作ったところ"), &repo)
    }

    fn git(&self) -> Result<&amonhen_backend_cli::Git> {
        self.git
            .as_ref()
            .ok_or_else(|| tr!("The repository has no working tree").into())
    }
}

/// git の組み込みのフィルター（改行の変換・`working-tree-encoding`・`ident`）だけの pipeline と、属性の引き方、index。
/// `.gitattributes` の `filter=`（git-lfs など）の外部のプログラムは起動しない（差分を見るたびに起動して遅くなるため）。
/// 改行が混ざっていても失敗させない（`core.safecrlf` は書き込むときの git の確かめで、見るときには関係しない）。
fn builtin_filters(
    repo: &gix::Repository,
) -> Result<(
    gix::filter::plumbing::Pipeline,
    gix::worktree::Stack,
    gix::worktree::IndexPersistedOrInMemory,
)> {
    let (pipeline, index) = repo.filter_pipeline(None)?;
    let (mut filters, attributes) = pipeline.into_parts();
    let options = filters.options_mut();
    options.drivers.clear();
    options.crlf_roundtrip_check = gix::filter::plumbing::pipeline::CrlfRoundTripCheck::Skip;
    Ok((filters, attributes, index))
}

impl GitBackend for GixBackend {
    fn head(&self) -> Result<Option<Oid>> {
        let repo = self.local();
        match repo.head_id() {
            Ok(id) => Ok(Some(to_oid(id.as_ref())?)),
            Err(_) if repo.head()?.is_unborn() => Ok(None),
            Err(e) => Err(e.into()),
        }
    }

    fn tips(&self) -> Result<Vec<Oid>> {
        let repo = self.local();
        let mut seen = OidSet::default();
        let mut tips = Vec::new();
        let mut add = |id: Oid| {
            if seen.insert(id) {
                tips.push(id);
            }
        };

        if let Some(head) = self.head()? {
            add(head);
        }
        // サイドバーと同じ ref（ブランチ・リモート・タグ）だけ。stash（サイドバーで扱う）や notes・refs/prefetch・
        // refs/original など、ブランチでない ref のコミットは History に出さない（`git log --branches --remotes
        // --tags HEAD` と同じ）。
        let platform = repo.references()?;
        for iter in [
            platform.local_branches()?,
            platform.remote_branches()?,
            platform.tags()?,
        ] {
            for reference in iter {
                let mut reference = reference?;
                // コミット以外（ツリーや blob）を指すタグは History に出さない。
                if let Ok(commit) = reference.peel_to_commit() {
                    add(to_oid(commit.id().as_ref())?);
                }
            }
        }
        Ok(tips)
    }

    fn shallow(&self) -> Result<Vec<Oid>> {
        let repo = self.local();
        let Some(commits) = repo.shallow_commits()? else {
            return Ok(Vec::new());
        };
        // `git fetch --deepen` で根に届くと、git は根のコミットを境界として `shallow` に残す。親のないコミットは
        // 取得していないものがないので、境界に数えない（読めなければ境界のままにする）。
        commits
            .iter()
            .filter(|id| {
                repo.find_commit(**id)
                    .map_or(true, |c| c.parent_ids().next().is_some())
            })
            .map(|id| to_oid(id))
            .collect()
    }

    fn read_commits(
        &self,
        tips: &[Oid],
        known: &(dyn Fn(&Oid) -> bool + Sync),
    ) -> Result<Vec<RawCommit>> {
        let repo = self.local();
        let graph = repo.commit_graph_if_enabled()?;
        let hash = repo.object_hash();
        let shallow: OidSet = self.shallow()?.into_iter().collect();
        let mut seen = OidSet::default();
        let mut frontier: Vec<Oid> = tips
            .iter()
            .copied()
            .filter(|t| !known(t) && seen.insert(*t))
            .collect();
        let mut out = Vec::new();
        let mut buf = Vec::new();
        // 並列に読むときの、スレッドごとの読み手（大きなバッファ付き）。rayon のスレッドの番号ごとに 1 つ、最初に
        // 使うときに作り、History を作り終えるまで使い回す。rayon は仕事を分けるたびに map_init の初期化をするので、
        // そのたびに作り直すと読むより高くつく（musl ではバッファのたびに mmap・munmap して、5 倍遅くなっていた）。
        let threads = rayon::current_num_threads();
        let readers: Vec<Reader> = (0..=threads).map(|_| Mutex::new(None)).collect();
        // rayon のスレッドは頼んだ FE の言語を引き継がない。読めないときの文はその言語で（共有の daemon）。
        let lang = amonhen_model::i18n::current();

        // 幅優先で辿り、同じ深さのコミットが多ければまとめて並列に読む（展開が時間の大半を占める）。ふつうの履歴は
        // ほとんどの深さで 1〜数個しかないので、そこはスレッドを起こさずに順に読む。
        while !frontier.is_empty() {
            let read: Vec<RawCommit> = if frontier.len() < PARALLEL_READ_MIN {
                frontier
                    .iter()
                    .map(|id| read_commit(&repo, graph.as_ref(), hash, &mut buf, &shallow, id))
                    .collect::<Result<_>>()?
            } else {
                frontier
                    .par_iter()
                    .map(|id| {
                        let slot = rayon::current_thread_index()
                            .unwrap_or(threads)
                            .min(threads);
                        let mut reader = readers[slot].lock().unwrap_or_else(|e| e.into_inner());
                        let (repo, buf) = reader.get_or_insert_with(|| (self.local(), Vec::new()));
                        amonhen_model::i18n::with(lang, || {
                            read_commit(repo, graph.as_ref(), hash, buf, &shallow, id)
                        })
                    })
                    .collect::<Result<_>>()?
            };
            frontier.clear();
            for commit in &read {
                for p in &commit.parents {
                    if !known(p) && seen.insert(*p) {
                        frontier.push(*p);
                    }
                }
            }
            out.extend(read);
        }
        Ok(out)
    }

    fn paths(&self) -> RepoPaths {
        let repo = self.local();
        RepoPaths {
            git_dir: repo.git_dir().to_owned(),
            common_dir: repo.common_dir().to_owned(),
            workdir: repo.workdir().map(ToOwned::to_owned),
        }
    }

    fn files(&self) -> Arc<dyn amonhen_model::RepoFiles> {
        let paths = self.paths();
        amonhen_model::LocalFiles::new(paths.git_dir, paths.workdir)
    }

    fn refs(&self) -> Result<Refs> {
        let repo = self.local();
        let mut entries = Vec::new();
        let platform = repo.references()?;
        let mut push = |kind, iter: gix::reference::iter::Iter<'_, '_>| -> Result<()> {
            for r in iter {
                let mut r = r?;
                // origin/HEAD のような別名は出さない。
                if r.target().try_id().is_none() && kind == RefKind::Remote {
                    continue;
                }
                let name = r.name().shorten().to_string();
                let detail = (kind == RefKind::Local)
                    .then(|| {
                        repo.branch_remote_tracking_ref_name(
                            r.name(),
                            gix::remote::Direction::Fetch,
                        )
                    })
                    .flatten()
                    .and_then(|upstream| upstream.ok())
                    .map(|upstream| upstream.as_ref().shorten().to_string());
                let target = r
                    .peel_to_commit()
                    .ok()
                    .map(|c| to_oid(c.id().as_ref()))
                    .transpose()?;
                entries.push(RefEntry {
                    kind,
                    name,
                    target,
                    detail,
                    ahead: 0,
                    behind: 0,
                    gone: false,
                });
            }
            Ok(())
        };
        push(RefKind::Local, platform.local_branches()?)?;
        push(RefKind::Remote, platform.remote_branches()?)?;
        push(RefKind::Tag, platform.tags()?)?;
        entries.sort_by(|a, b| (a.kind, &a.name).cmp(&(b.kind, &b.name)));

        if let Ok(stash) = repo.find_reference("refs/stash") {
            let mut log = stash.log_iter();
            if let Some(lines) = log.all()? {
                let lines: Vec<_> = lines.collect::<std::result::Result<_, _>>()?;
                for (i, line) in lines.iter().rev().enumerate() {
                    entries.push(RefEntry {
                        kind: RefKind::Stash,
                        name: format!("stash@{{{i}}}"),
                        target: Some(to_oid(&line.new_oid())?),
                        detail: Some(line.message.to_string()),
                        ahead: 0,
                        behind: 0,
                        gone: false,
                    });
                }
            }
        }

        entries.extend(self.submodule_entries(&repo)?);

        // 上流との差は git に数えさせる（gix で数えるより速く、git と同じ結果になる）。
        if let Some(git) = &self.git
            && let Ok(tracking) = git.branch_tracking()
        {
            for (name, ahead, behind, gone) in tracking {
                if let Some(e) = entries
                    .iter_mut()
                    .find(|e| e.kind == RefKind::Local && e.name == name)
                {
                    (e.ahead, e.behind, e.gone) = (ahead, behind, gone);
                }
            }
        }

        Ok(Refs {
            head_branch: repo.head_name()?.map(|n| n.as_ref().shorten().to_string()),
            head: self.head()?,
            entries,
        })
    }

    fn commit_changes(&self, commit: &Oid) -> Result<Vec<FileChange>> {
        let repo = self.local();
        let commit = repo.find_commit(gix::ObjectId::from_bytes_or_panic(&commit.0))?;
        // shallow clone の境界のコミットは、git と同じく親のないコミットとして全体を足した差分にする。
        let boundary = repo
            .shallow_commits()?
            .is_some_and(|c| c.binary_search(&commit.id).is_ok());
        let parent = commit
            .parent_ids()
            .next()
            .filter(|_| !boundary)
            .map(|p| to_oid(p.as_ref()))
            .transpose()?;
        self.changes_between(parent.as_ref(), &to_oid(commit.id.as_ref())?)
    }

    fn changes_between(&self, old: Option<&Oid>, new: &Oid) -> Result<Vec<FileChange>> {
        use gix::object::tree::diff::ChangeDetached as C;
        let repo = self.local();
        let tree = |id: &Oid| -> Result<gix::Tree<'_>> {
            Ok(repo
                .find_commit(gix::ObjectId::from_bytes_or_panic(&id.0))?
                .tree()?)
        };
        let new_tree = tree(new)?;
        let old_tree = old.map(tree).transpose()?;
        let opt = |id: gix::ObjectId| -> Result<Option<Oid>> { to_oid(id.as_ref()).map(Some) };
        let is_commit = |mode: gix::object::tree::EntryMode| mode.is_commit();
        let mut changes = Vec::new();
        // 名前の変更を似ている度合いで見つけるには、消した・足したファイルの中身を読む。partial clone で中身が手元に
        // なければ読めずに失敗するので、そのときは中身の同じ名前の変更だけを見つける（中身を取りには行かない）。
        let diff = match repo.diff_tree_to_tree(old_tree.as_ref(), Some(&new_tree), None) {
            Ok(diff) => diff,
            Err(_) if promisor_remote(&repo).is_some() => {
                let exact = gix::diff::Rewrites {
                    percentage: None,
                    ..Default::default()
                };
                let options = gix::diff::Options::default().with_rewrites(Some(exact));
                repo.diff_tree_to_tree(old_tree.as_ref(), Some(&new_tree), options)?
            }
            Err(e) => return Err(e.into()),
        };
        for change in diff {
            let (mode, previous) = match &change {
                C::Addition { entry_mode, .. } | C::Deletion { entry_mode, .. } => {
                    (*entry_mode, *entry_mode)
                }
                C::Modification {
                    entry_mode,
                    previous_entry_mode,
                    ..
                } => (*entry_mode, *previous_entry_mode),
                C::Rewrite {
                    entry_mode,
                    source_entry_mode,
                    ..
                } => (*entry_mode, *source_entry_mode),
            };
            // ディレクトリそのものの変化は、中のファイルの変化として出る。
            if mode.is_tree() || previous.is_tree() {
                continue;
            }
            let submodule = is_commit(mode) || is_commit(previous);
            changes.push(match change {
                C::Addition { location, id, .. } => FileChange {
                    kind: ChangeKind::Added,
                    path: location.to_string(),
                    old_path: None,
                    old_id: None,
                    new_id: opt(id)?,
                    submodule,
                },
                C::Deletion { location, id, .. } => FileChange {
                    kind: ChangeKind::Deleted,
                    path: location.to_string(),
                    old_path: None,
                    old_id: opt(id)?,
                    new_id: None,
                    submodule,
                },
                C::Modification {
                    location,
                    previous_id,
                    id,
                    ..
                } => FileChange {
                    kind: ChangeKind::Modified,
                    path: location.to_string(),
                    old_path: None,
                    old_id: opt(previous_id)?,
                    new_id: opt(id)?,
                    submodule,
                },
                C::Rewrite {
                    source_location,
                    source_id,
                    location,
                    id,
                    copy,
                    ..
                } => FileChange {
                    kind: if copy {
                        ChangeKind::Copied
                    } else {
                        ChangeKind::Renamed
                    },
                    path: location.to_string(),
                    old_path: Some(source_location.to_string()),
                    old_id: opt(source_id)?,
                    new_id: opt(id)?,
                    submodule,
                },
            });
        }
        changes.sort_by(|a, b| a.path.cmp(&b.path));
        Ok(changes)
    }

    fn stash_changes(&self, stash: &Oid) -> Result<Vec<FileChange>> {
        let mut changes = self.commit_changes(stash)?;
        // untracked のファイルを含めた stash は、3 番目の親にそれらだけを持つ。
        let repo = self.local();
        let commit = repo.find_commit(gix::ObjectId::from_bytes_or_panic(&stash.0))?;
        if let Some(untracked) = commit.parent_ids().nth(2) {
            let tree = untracked.object()?.into_commit().tree()?;
            for change in repo.diff_tree_to_tree(None, Some(&tree), None)? {
                if let gix::object::tree::diff::ChangeDetached::Addition {
                    location,
                    id,
                    entry_mode,
                    ..
                } = change
                    && !entry_mode.is_tree()
                {
                    changes.push(FileChange {
                        kind: ChangeKind::Added,
                        path: location.to_string(),
                        old_path: None,
                        old_id: None,
                        new_id: Some(to_oid(id.as_ref())?),
                        submodule: false,
                    });
                }
            }
            changes.sort_by(|a, b| a.path.cmp(&b.path));
        }
        Ok(changes)
    }

    fn blob(&self, id: &Oid) -> Result<Arc<Vec<u8>>> {
        let repo = self.local();
        let mut buf = Vec::new();
        let Some(data) = repo
            .objects
            .try_find(&gix::ObjectId::from_bytes_or_panic(&id.0), &mut buf)?
        else {
            // partial clone で手元にない blob は、git に読ませる（git が promisor の remote から取ってくる）。
            if promisor_remote(&repo).is_some()
                && let Ok(git) = self.git()
            {
                return Ok(Arc::new(git.write(&[
                    "cat-file",
                    "blob",
                    &id.to_string(),
                ])?));
            }
            return Err(tr!("Blob {id} not found", id = id).into());
        };
        let len = data.data.len();
        buf.truncate(len);
        Ok(Arc::new(buf))
    }

    fn prefetch_blobs(&self, ids: &[Oid]) -> Result<()> {
        let repo = self.local();
        let Some(remote) = promisor_remote(&repo) else {
            return Ok(());
        };
        let missing: Vec<String> = ids
            .iter()
            .filter(|id| !repo.has_object(gix::ObjectId::from_bytes_or_panic(&id.0)))
            .map(Oid::to_string)
            .collect::<std::collections::BTreeSet<_>>()
            .into_iter()
            .collect();
        if missing.is_empty() {
            return Ok(());
        }
        self.git()?.fetch_missing(&remote, &missing)
    }

    fn missing_blobs(&self, ids: &[Oid]) -> Result<Vec<Oid>> {
        let repo = self.local();
        if ids.is_empty() || promisor_remote(&repo).is_none() {
            return Ok(Vec::new());
        }
        let mut seen = amonhen_model::OidSet::default();
        Ok(ids
            .iter()
            .filter(|id| seen.insert(**id))
            .filter(|id| !repo.has_object(gix::ObjectId::from_bytes_or_panic(&id.0)))
            .copied()
            .collect())
    }

    fn contents_to_fetch(
        &self,
        tips: &[Oid],
        scope: &amonhen_model::LogScope,
        limit: usize,
        cancelled: &dyn Fn() -> bool,
    ) -> Result<amonhen_model::ContentsToFetch> {
        let repo = self.local();
        let mut found = amonhen_model::ContentsToFetch::default();
        let Some(remote) = promisor_remote(&repo) else {
            return Ok(found);
        };
        // filter を外して中身をすべて取り直したなら、足りないものはないので数えない（数えると履歴をすべて辿る）。
        let config = repo.config_snapshot();
        if config
            .string(&format!("remote.{remote}.partialclonefilter"))
            .is_none()
            && config.string("core.partialclonefilter").is_none()
        {
            return Ok(found);
        }
        let mut seen = amonhen_model::OidSet::default();
        let mut visit = |id: Oid| {
            if seen.insert(id) && !repo.has_object(gix::ObjectId::from_bytes_or_panic(&id.0)) {
                if found.ids.len() == limit {
                    found.more = true;
                    return false;
                }
                found.ids.push(id);
            }
            true
        };
        // git 2.27 より古い git は、partial clone で差分を出すと（`--raw` でも）出てくる blob をすべて取ってくる
        // （`diffcore_std`。2.27 から中身の要る形の出力のときだけ取る）。数えるだけで中身を取らないよう、gix で tree を比べる。
        if amonhen_backend_cli::git_version().is_some_and(|(a, b, _)| (a, b) < (2, 27)) {
            changed_blobs(&repo, tips, scope, cancelled, &mut visit)?;
        } else {
            self.git()?
                .changed_blobs(tips, scope, cancelled, &mut visit)?;
        }
        Ok(found)
    }

    fn operations(&self) -> Result<&dyn amonhen_model::Operations> {
        Ok(self.git()?)
    }

    fn commits_since(
        &self,
        tips: &[Oid],
        known_tips: &[Oid],
    ) -> Result<Vec<amonhen_model::RawCommit>> {
        self.git()?.commits_since(tips, known_tips)
    }

    fn status(&self) -> Result<amonhen_model::Status> {
        self.git()?.status()
    }

    fn commit_extras(&self, commit: &Oid) -> Result<amonhen_model::CommitExtras> {
        // partial clone で変わったファイルの中身が手元になければ、行数は数えない（git は数えるために取ってくる）。
        let stats = promisor_remote(&self.local()).is_none() || {
            let ids: Vec<Oid> = self
                .commit_changes(commit)?
                .iter()
                .filter(|c| !c.submodule)
                .flat_map(|c| [c.old_id, c.new_id])
                .flatten()
                .collect();
            self.missing_blobs(&ids)?.is_empty()
        };
        self.git()?.commit_extras_with(commit, stats)
    }

    fn verify_signatures(&self, ids: &[Oid]) -> Result<Vec<amonhen_model::SignatureCheck>> {
        self.git()?.verify_signatures(ids)
    }

    fn tag_objects(&self, ids: &[Oid]) -> Result<Vec<Option<Vec<u8>>>> {
        let repo = self.local();
        ids.iter()
            .map(|id| {
                let oid = gix::ObjectId::from_bytes_or_panic(&id.0);
                let mut buf = Vec::new();
                Ok(match repo.objects.try_find(&oid, &mut buf)? {
                    Some(object) if object.kind == gix::object::Kind::Tag => {
                        Some(object.data.to_vec())
                    }
                    _ => None,
                })
            })
            .collect()
    }

    fn verify_tags(&self, tags: &[(Oid, Vec<u8>)]) -> Result<Vec<amonhen_model::SignatureCheck>> {
        let tags: Vec<(Oid, &[u8])> = tags.iter().map(|(id, raw)| (*id, &raw[..])).collect();
        self.git()?.verify_tags(&tags)
    }

    /// gix が reflog の置き場所を決める（`refs/heads/*` のものは linked worktree からでも共通の git dir）。
    fn branch_created_at(&self, names: &[&str]) -> Result<Vec<Option<Oid>>> {
        let repo = self.local();
        names
            .iter()
            .map(|name| {
                let Ok(reference) = repo.find_reference(&format!("refs/heads/{name}")) else {
                    return Ok(None);
                };
                let mut log = reference.log_iter();
                let Some(mut lines) = log.all()? else {
                    return Ok(None);
                };
                let Some(first) = lines.next() else {
                    return Ok(None);
                };
                let first = first?;
                if !first.previous_oid().is_null() {
                    return Ok(None);
                }
                Ok(Some(to_oid(&first.new_oid())?))
            })
            .collect()
    }

    /// `HEAD` は開いた worktree の git dir の、ブランチは共通の git dir の reflog（置き場所は gix が決める）。
    fn reflog(&self, name: &str, limit: usize) -> Result<Vec<amonhen_model::ReflogEntry>> {
        let repo = self.local();
        let Ok(reference) = repo.find_reference(name) else {
            return Ok(Vec::new());
        };
        let mut log = reference.log_iter();
        let Some(lines) = log.rev()? else {
            return Ok(Vec::new());
        };
        let mut entries = Vec::new();
        for line in lines.take(limit) {
            let line = line?;
            entries.push(amonhen_model::ReflogEntry {
                old: (!line.previous_oid.is_null())
                    .then(|| to_oid(&line.previous_oid))
                    .transpose()?,
                new: to_oid(&line.new_oid)?,
                time: line.signature.time.seconds,
                message: line.message.to_string(),
            });
        }
        Ok(entries)
    }

    fn worktree_file(&self, path: &str) -> Result<Arc<Vec<u8>>> {
        let data = std::fs::read(self.git()?.workdir().join(path))?;
        self.with_filters(|filters, repo| {
            let Filters {
                pipeline,
                attributes,
                index,
                ..
            } = filters;
            let rela = Path::new(path);
            let mut others =
                attributes.selected_attribute_matches(["working-tree-encoding", "ident"]);
            let entry = attributes.at_path(rela, None, &repo.objects)?;
            // 改行の変換は CR を取り除くだけなので、CR がなく、ほかの変換（文字コード・`$Id$`）もかからなければ
            // そのまま返す（大きなファイルでは変換に 1 ms ほどかかる）。
            entry.matching_attributes(&mut others);
            let other_filters = others
                .iter_selected()
                .any(|m| !matches!(m.assignment.state, gix::attrs::StateRef::Unspecified));
            if !other_filters && !data.contains(&b'\r') {
                return Ok(Arc::new(data));
            }
            let out = pipeline.convert_to_git(
                &data[..],
                rela,
                &mut |_, attrs| {
                    entry.matching_attributes(attrs);
                },
                // 自動の改行の変換（`text=auto`）は、index の blob に CR があれば変換しない（git と同じ）。
                &mut |buf| {
                    let Some(entry) = index.entry_by_path(path.into()) else {
                        return Ok(None);
                    };
                    Ok(repo
                        .objects
                        .try_find(&entry.id, buf)
                        .ok()
                        .flatten()
                        .filter(|obj| obj.kind == gix::object::Kind::Blob)
                        .map(|_| ()))
                },
            )?;
            use gix::filter::plumbing::pipeline::convert::ToGitOutcome;
            Ok(Arc::new(match out {
                ToGitOutcome::Unchanged(_) => data,
                ToGitOutcome::Buffer(buf) => buf.to_vec(),
                ToGitOutcome::Process(_) => unreachable!("外部のフィルターは外してある"),
            }))
        })
    }

    fn tree_entries(&self, commit: &Oid, path: &str) -> Result<Vec<amonhen_model::TreeEntry>> {
        use amonhen_model::{TreeEntry, TreeEntryKind as K};
        use gix::object::tree::EntryKind;
        let repo = self.local();
        let root = repo
            .find_commit(gix::ObjectId::from_bytes_or_panic(&commit.0))?
            .tree()?;
        let tree = if path.is_empty() {
            root
        } else {
            let Some(entry) = root.lookup_entry_by_path(path)? else {
                return Err(tr!("{path} isn’t in this commit", path = path).into());
            };
            if !entry.mode().is_tree() {
                return Err(tr!("{path} isn’t a folder", path = path).into());
            }
            entry.object()?.into_tree()
        };
        let mut entries = Vec::new();
        for entry in tree.iter() {
            let entry = entry?;
            let kind = match entry.mode().kind() {
                EntryKind::Tree => K::Folder,
                EntryKind::Blob => K::File,
                EntryKind::BlobExecutable => K::Executable,
                EntryKind::Link => K::Link,
                EntryKind::Commit => K::Submodule,
            };
            entries.push(TreeEntry {
                name: entry.filename().to_string(),
                kind,
                oid: to_oid(entry.oid())?,
            });
        }
        entries.sort_by_cached_key(|e| (e.kind != K::Folder, e.name.to_lowercase()));
        Ok(entries)
    }

    fn tree_paths(&self, commit: &Oid) -> Result<Vec<amonhen_model::TreeEntry>> {
        use amonhen_model::{TreeEntry, TreeEntryKind as K};
        use gix::object::tree::EntryKind;
        let repo = self.local();
        let root = repo
            .find_commit(gix::ObjectId::from_bytes_or_panic(&commit.0))?
            .tree_id()?
            .detach();
        let mut out = Vec::new();
        // フォルダは中身の木の ID でたどる（パスで引き直さない）。
        let mut folders = vec![(String::new(), root)];
        while let Some((folder, id)) = folders.pop() {
            let tree = repo.find_object(id)?.into_tree();
            let mut entries = Vec::new();
            for entry in tree.iter() {
                let entry = entry?;
                let kind = match entry.mode().kind() {
                    EntryKind::Tree => K::Folder,
                    EntryKind::Blob => K::File,
                    EntryKind::BlobExecutable => K::Executable,
                    EntryKind::Link => K::Link,
                    EntryKind::Commit => K::Submodule,
                };
                let name = entry.filename().to_string();
                let path = if folder.is_empty() {
                    name
                } else {
                    format!("{folder}/{name}")
                };
                if kind == K::Folder {
                    folders.push((path.clone(), entry.oid().to_owned()));
                }
                entries.push(TreeEntry {
                    name: path,
                    kind,
                    oid: to_oid(entry.oid())?,
                });
            }
            entries.sort_by_cached_key(|e| {
                let name = e.name.rsplit('/').next().unwrap_or(&e.name).to_lowercase();
                (e.kind != K::Folder, name)
            });
            out.extend(entries);
        }
        Ok(out)
    }

    fn diff_attributes(&self, paths: &[&str]) -> Result<Vec<amonhen_model::DiffAttributes>> {
        if paths.is_empty() {
            return Ok(Vec::new());
        }
        self.with_filters(|filters, repo| {
            let attributes = &mut filters.attributes;
            let config = repo.config_snapshot();
            // 同じ diff ドライバーの規則は 1 度だけ引く。
            let mut rules: HashMap<String, Option<amonhen_model::FuncNameRule>> = HashMap::new();
            let mut out = Vec::with_capacity(paths.len());
            for path in paths {
                let mut matches =
                    attributes.selected_attribute_matches(["diff", "linguist-generated"]);
                attributes
                    .at_entry(*path, None, &repo.objects)?
                    .matching_attributes(&mut matches);
                let mut attrs = amonhen_model::DiffAttributes::default();
                for m in matches.iter_selected() {
                    use gix::attrs::StateRef;
                    match (m.assignment.name.as_str(), m.assignment.state) {
                        ("diff", StateRef::Value(driver)) => {
                            let driver = driver.as_bstr().to_string();
                            attrs.funcname = rules
                                .entry(driver.clone())
                                .or_insert_with(|| {
                                    let rule = |key: &str, extended| {
                                        config.string(format!("diff.{driver}.{key}").as_str()).map(
                                            |p| amonhen_model::FuncNameRule {
                                                pattern: p.to_string(),
                                                extended,
                                            },
                                        )
                                    };
                                    rule("xfuncname", true).or_else(|| rule("funcname", false))
                                })
                                .clone();
                        }
                        ("linguist-generated", StateRef::Set) => attrs.generated = Some(true),
                        ("linguist-generated", StateRef::Unset) => attrs.generated = Some(false),
                        ("linguist-generated", StateRef::Value(v)) => {
                            let v = v.as_bstr();
                            attrs.generated = Some(v != "false" && v != "0");
                        }
                        _ => {}
                    }
                }
                out.push(attrs);
            }
            Ok(out)
        })
    }

    fn line_ending_rule(&self, path: &str) -> Result<String> {
        self.with_filters(|filters, repo| {
            let Filters {
                pipeline,
                attributes,
                ..
            } = filters;
            let mut matches = attributes.selected_attribute_matches([
                "text",
                "eol",
                "crlf",
                "working-tree-encoding",
            ]);
            attributes
                .at_entry(path, None, &repo.objects)?
                .matching_attributes(&mut matches);
            // `git check-attr` と同じ書き方（`text`・`-text`・`eol=crlf`）。
            let mut parts: Vec<String> = matches
                .iter_selected()
                .filter_map(|m| {
                    let name = m.assignment.name.as_str();
                    match m.assignment.state {
                        gix::attrs::StateRef::Set => Some(name.to_owned()),
                        gix::attrs::StateRef::Unset => Some(format!("-{name}")),
                        gix::attrs::StateRef::Value(v) => Some(format!("{name}={}", v.as_bstr())),
                        gix::attrs::StateRef::Unspecified => None,
                    }
                })
                .collect();
            // 設定（core.autocrlf・core.eol）が効くときだけ足す。属性でテキストでないとしたファイルと、`eol` の
            // 属性があるファイルには効かない。core.eol は、テキストとしたファイルにだけ効く。
            let has = |name: &str| parts.iter().any(|p| p == name);
            let binary = has("-text") || has("-crlf");
            let eol_attr = parts.iter().any(|p| p.starts_with("eol="));
            let text = has("text") || has("text=auto") || has("crlf");
            let config = &pipeline.options_mut().eol_config;
            use gix::filter::plumbing::eol::{AutoCrlf, Mode};
            match (config.auto_crlf, config.eol) {
                _ if binary || eol_attr => {}
                (AutoCrlf::Enabled, _) => parts.push("core.autocrlf=true".into()),
                (AutoCrlf::Input, _) => parts.push("core.autocrlf=input".into()),
                (AutoCrlf::Disabled, Some(Mode::Lf)) if text => parts.push("core.eol=lf".into()),
                (AutoCrlf::Disabled, Some(Mode::CrLf)) if text => {
                    parts.push("core.eol=crlf".into())
                }
                (AutoCrlf::Disabled, _) => {}
            }
            Ok(parts.join(" "))
        })
    }

    fn to_worktree_form(&self, path: &str, content: &[u8]) -> Result<Vec<u8>> {
        self.with_filters(|filters, repo| {
            let Filters {
                pipeline,
                attributes,
                ..
            } = filters;
            let entry = attributes.at_entry(path, None, &repo.objects)?;
            let out = pipeline.convert_to_worktree(
                content,
                path.into(),
                &mut |_, attrs| {
                    entry.matching_attributes(attrs);
                },
                Default::default(),
            )?;
            use gix::filter::plumbing::pipeline::convert::ToWorktreeOutcome;
            Ok(match out {
                ToWorktreeOutcome::Unchanged(_) => content.to_vec(),
                ToWorktreeOutcome::Buffer(buf) => buf.to_vec(),
                ToWorktreeOutcome::Process(_) => unreachable!("外部のフィルターは外してある"),
            })
        })
    }

    fn stage(&self, paths: &[&str]) -> Result<()> {
        self.git()?.stage(paths)
    }

    fn unstage(&self, paths: &[&str]) -> Result<()> {
        self.git()?.unstage(paths)
    }

    fn set_index_content(&self, path: &str, mode: u32, content: &[u8]) -> Result<()> {
        self.git()?.set_index_content(path, mode, content)
    }

    fn commit(&self, message: &str, amend: bool) -> Result<()> {
        self.git()?.commit(message, amend)
    }

    fn has_commit_graph(&self) -> Result<bool> {
        Ok(self.local().commit_graph_if_enabled()?.is_some())
    }

    // gix には commit-graph を書く機能がないので git に任せる。書き込み系の CliBackend を作ったら移す。
    fn write_commit_graph(&self, split: bool) -> Result<()> {
        let repo = self.local();
        let write = |args: &[&str]| -> Result<()> {
            let out = amonhen_model::process::command("git")
                .arg("--git-dir")
                .arg(repo.common_dir())
                .args(["commit-graph", "write", "--reachable"])
                .args(args)
                .output()?;
            if !out.status.success() {
                return Err(String::from_utf8_lossy(&out.stderr)
                    .trim()
                    .to_owned()
                    .into());
            }
            Ok(())
        };
        // `--split` は、今の commit-graph にないコミットだけを新しい層に書く（増えた数に比例し、linux で
        // 1 万 7 千コミットなら 2 秒。全体の書き直しは 140 秒）。層が増えすぎないよう、git が小さい層を
        // まとめる。最低の git 2.23 も知っている。
        let split: &[&str] = if split { &["--split"] } else { &[] };
        // 変更のあったパスの Bloom フィルタも書き、パスでの履歴の検索（`git log -- <path>`）を速くする。
        // `--changed-paths`（2.27）・`--no-progress`（2.24）を知らない git では、付けずに書き直す
        // （標準エラーは端末でないので、進み具合はもともと出ない）。
        write(&[split, &["--changed-paths", "--no-progress"]].concat()).or_else(|_| write(split))
    }

    fn mailmap(&self) -> Result<Arc<amonhen_model::Mailmap>> {
        self.mailmap.get(&self.local(), &self.opened_from)
    }

    fn commit_texts(&self, ids: &[Oid]) -> Result<Vec<CommitText>> {
        let mut repo = self.local();
        repo.object_cache_size_if_unset(64 * 1024 * 1024);
        let hash = repo.object_hash();
        ids.iter()
            .map(|id| {
                let oid = gix::ObjectId::from_bytes_or_panic(&id.0);
                // 展開先のバッファをそのまま持ち続ける（これが唯一の書き込み）。
                let mut buf = Vec::new();
                let len = repo
                    .objects
                    .try_find(&oid, &mut buf)?
                    .ok_or_else(|| tr!("Commit {id} not found", id = id))?
                    .data
                    .len();
                buf.truncate(len);
                let (subject, author_name, author_email, author_time, signature) = {
                    let commit = gix::objs::CommitRef::from_bytes(&buf, hash)?;
                    let signature = commit
                        .extra_headers
                        .iter()
                        .find(|(name, _)| *name == "gpgsig" || *name == "gpgsig-sha256")
                        .map_or(0, |(_, value)| CommitText::signature_kind(value));
                    let author = commit.author()?;
                    let first_line = commit
                        .message
                        .split(|&b| b == b'\n')
                        .next()
                        .unwrap_or_default();
                    (
                        range_in(&buf, trim(first_line)),
                        range_in(&buf, trim(author.name)),
                        range_in(&buf, trim(author.email)),
                        author.time()?.seconds,
                        signature,
                    )
                };
                Ok(CommitText {
                    raw: Arc::new(buf),
                    subject,
                    author_name,
                    author_email,
                    author_time,
                    signature,
                })
            })
            .collect()
    }
}

#[cfg(test)]
mod tests {
    #![allow(clippy::disallowed_methods)] // テストの git はそのまま起動する
    use super::*;
    use amonhen_model::LogScope;
    use std::process::Command;

    /// 日時は、この時刻からの秒数（git は小さすぎる数を日時として読まない）。
    const EPOCH: i64 = 1_700_000_000;

    fn git(dir: &Path, date: i64, args: &[&str]) -> String {
        amonhen_model::testing::isolate_from_user_settings();
        let date = EPOCH + date;
        let out = Command::new("git")
            .args(["-c", "user.name=a", "-c", "user.email=a@example.com"])
            .args(["-c", "commit.gpgsign=false", "-c", "core.autocrlf=false"])
            .args(args)
            .current_dir(dir)
            .env("GIT_CONFIG_NOSYSTEM", "1")
            .env("GIT_AUTHOR_DATE", format!("{date} +0000"))
            .env("GIT_COMMITTER_DATE", format!("{date} +0000"))
            .output()
            .unwrap();
        assert!(
            out.status.success(),
            "git {args:?}: {}",
            String::from_utf8_lossy(&out.stderr)
        );
        String::from_utf8(out.stdout).unwrap().trim().to_owned()
    }

    /// gix で数えた blob が、`git log --raw` で数えたもの（git 2.27 から）と同じになる。
    #[test]
    fn counts_changed_blobs_like_git_log_raw() {
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path();
        git(dir, 0, &["init", "-q"]);
        git(dir, 0, &["symbolic-ref", "HEAD", "refs/heads/main"]);
        std::fs::create_dir(dir.join("src")).unwrap();
        let commit = |date: i64, files: &[(&str, Option<&str>)]| {
            for (path, text) in files {
                match text {
                    Some(text) => std::fs::write(dir.join(path), text).unwrap(),
                    None => std::fs::remove_file(dir.join(path)).unwrap(),
                }
            }
            git(dir, date, &["add", "-A"]);
            git(dir, date, &["commit", "-q", "-m", &date.to_string()]);
        };
        commit(1000, &[("a.txt", Some("a1")), ("src/b.rs", Some("b1"))]);
        commit(2000, &[("a.txt", Some("a2")), ("src/c.rs", Some("c1"))]);
        git(dir, 2500, &["checkout", "-q", "-b", "side"]);
        commit(3000, &[("src/b.rs", Some("b2")), ("srcx.txt", Some("x"))]);
        git(dir, 3500, &["checkout", "-q", "main"]);
        commit(4000, &[("src/c.rs", None), ("a.txt", Some("a3"))]);
        git(
            dir,
            5000,
            &["merge", "-q", "--no-ff", "-m", "merge", "side"],
        );
        commit(6000, &[("src/b.rs", Some("b3"))]);

        let backend = GixBackend::open(dir).unwrap();
        let repo = backend.local();
        let tip = [Oid::from_hex(&git(dir, 0, &["rev-parse", "HEAD"])).unwrap()];
        let count = |scope: &LogScope, with_git: bool| {
            let mut ids = Vec::new();
            let mut visit = |id| {
                ids.push(id);
                true
            };
            if with_git {
                backend
                    .git()
                    .unwrap()
                    .changed_blobs(&tip, scope, &|| false, &mut visit)
                    .unwrap();
            } else {
                changed_blobs(&repo, &tip, scope, &|| false, &mut visit).unwrap();
            }
            ids.sort();
            ids
        };
        let scopes = [
            LogScope::default(),
            LogScope {
                paths: vec!["src".into()],
                ..LogScope::default()
            },
            LogScope {
                paths: vec!["src/".into(), "a.txt".into()],
                ..LogScope::default()
            },
            LogScope {
                after: Some(EPOCH + 2000),
                before: Some(EPOCH + 4000),
                ..LogScope::default()
            },
        ];
        for scope in &scopes {
            let by_gix = count(scope, false);
            assert!(!by_gix.is_empty(), "{scope:?}");
            assert_eq!(by_gix, count(scope, true), "{scope:?}");
        }
    }
}
