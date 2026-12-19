use amonhen_model::tr;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock};

use amonhen_layout::{DiffRow, Node};
use amonhen_model::{
    CommitGraph, ContentsToFetch, Eol, FileChange, GitBackend, HistoryOrder, LineEndings, Oid,
    OidMap, Refs, RepoPaths, Result, Status, StatusEntry, topo,
};
use amonhen_projection::{FrontendProfile, HistoryChunk};
use arc_swap::ArcSwapOption;

use crate::cache::{self, CachedHistory};
use crate::diff::{self, DiffView, FileDiff};
use crate::graph::Layouter;
use crate::graph::{self, GraphLayout};
use crate::undo::UndoLog;

/// History の不変のスナップショット。公開したら書き換えない。
pub struct HistorySnapshot {
    pub generation: u64,
    /// 起点と HEAD。どちらも変わっていなければ History も変わらない（コミットは不変）。
    pub tips: Vec<Oid>,
    pub head: Option<Oid>,
    /// shallow clone の境界。変われば（`git fetch --deepen` など）前回の History から引き継がずに作り直す。
    pub shallow: Vec<Oid>,
    pub graph: CommitGraph,
    pub layout: GraphLayout,
    /// マージ済みブランチを折りたたんだ History なら、行ごとの隠したコミットの数（そうでなければ空）。
    pub folded: Vec<u32>,
    /// 一致したコミットだけの History（`Repository::history_matching`）なら、行ごとの本当の最初の親（グラフの親は
    /// 次に一致したコミットに替わっている）。そうでなければ空。
    first_parents: Vec<Option<Oid>>,
    /// コミット ID から行への索引。次に読み直すとき、既知のコミットで走査を止めるのに使う。
    rows: OnceLock<OidMap<u32>>,
}

/// 作業ツリーと index の状態の不変のスナップショット。
pub struct StatusSnapshot {
    pub generation: u64,
    pub status: Status,
}

/// Working Copy の 1 ファイルの差分。行を選んで stage・unstage するために、元の差分も持つ。
pub struct WorkingDiff {
    pub entry: StatusEntry,
    /// stage 済みの変更（HEAD と index の差分）か、stage していない変更（index と作業ツリー）か。
    /// `combined` なら false。
    pub staged: bool,
    /// HEAD と作業ツリーの差分で、行ごとに index に入っているか（`working_diff_combined`）。
    pub combined: Option<Vec<bool>>,
    pub file: FileDiff,
    pub view: DiffView,
    /// ファイルの改行（stage していない差分だけ。改行の変換や混ざった改行は差分に出ないので、FE が別に見せる）。
    pub line_endings: Option<LineEndings>,
}

impl WorkingDiff {
    /// Working Copy で選んだいくつかのファイルの差分を、見出しの行（`DiffRow::FILE`）でつないだ表示（History の
    /// コミットの全ファイルと同じ形）。`collapsed[i]` が true のファイルは見出しだけ。HEAD と作業ツリーの差分
    /// （`combined`）の行には、index に入っているかの印（`STAGED`）を付ける。ファイルの行は、見出しの次の行から
    /// そのファイルの `view` の行と同じ順に並ぶ。
    pub fn stacked_view(
        diffs: &[&WorkingDiff],
        collapsed: &[bool],
        profile: &FrontendProfile,
    ) -> DiffView {
        let stacked = diff::StackedDiff {
            files: diffs
                .iter()
                .map(|d| (d.entry.path.clone(), d.file.clone()))
                .collect(),
        };
        let mut view = stacked.view(collapsed, profile);
        let mut at = 0;
        for (i, d) in diffs.iter().enumerate() {
            at += 1;
            let hidden = collapsed.get(i).copied().unwrap_or(false) || d.file.binary;
            if hidden {
                continue;
            }
            if let Some(staged) = &d.combined {
                for (row, &on) in view.rows[at..].iter_mut().zip(staged) {
                    if on {
                        row.flags |= DiffRow::STAGED;
                    }
                }
            }
            at += d.file.lines.len();
        }
        view
    }
}

/// 2 つ選んだときの差分の取り方。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum PairMode {
    /// 古いほうから新しいほうまで（A..B）。
    #[default]
    Forward,
    /// 新しいほうから古いほうまで（向きを入れ替える）。
    Reverse,
    /// 共通の祖先から新しいほうまで（A...B。新しいほうの側で変わったことだけ）。
    MergeBase,
}

/// `a` と `b`（History の行）の共通の祖先のうち、一番新しいもの（行の小さいもの）。行はトポロジカル順で、親は
/// 子より後ろにあるので、それぞれの祖先を前から順に印を付ければよい。
pub fn merge_base(graph: &CommitGraph, a: u32, b: u32) -> Option<u32> {
    let n = graph.len();
    let ancestors = |start: u32| {
        let mut mark = vec![false; n];
        mark[start as usize] = true;
        for r in start as usize..n {
            if mark[r] {
                for &p in graph.parents(r) {
                    mark[p as usize] = true;
                }
            }
        }
        mark
    };
    let (ma, mb) = (ancestors(a), ancestors(b));
    (a.min(b) as usize..n)
        .find(|&r| ma[r] && mb[r])
        .map(|r| r as u32)
}

/// History で選んだ複数のコミットの差分の見せ方（`Repository::selection_diff`）。
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Selection {
    /// first-parent でつながる `count` 個のコミット。`base`（一番古いものの最初の親。なければ None）から `tip` まで。
    Range {
        base: Option<Oid>,
        tip: Oid,
        count: usize,
    },
    /// つながっていない 2 つ。`from`（古いほう）から `to` まで。
    Pair { from: Oid, to: Oid },
    /// とびとびの 3 つ以上（古い順）。
    Each(Vec<Oid>),
}

impl Selection {
    /// `rows`（History の行。0 が一番新しい）の選び方。つながりは本当の最初の親で見る（一致したコミットだけの
    /// History の行は、隣でも間のコミットが隠れていることがある）。
    pub fn of(snapshot: &HistorySnapshot, rows: &[u32]) -> Result<Self> {
        let graph = &snapshot.graph;
        let mut rows = rows.to_vec();
        rows.sort_unstable();
        rows.dedup();
        let (Some(&newest), Some(&oldest)) = (rows.first(), rows.last()) else {
            return Err(tr!("No commit selected").into());
        };
        if rows.iter().any(|&r| r as usize >= graph.len()) {
            return Err(tr!("Row out of range").into());
        }
        let id = |r: u32| graph.ids()[r as usize];
        let first_parent = |r: u32| snapshot.first_parent(r as usize);
        if rows
            .windows(2)
            .all(|w| first_parent(w[0]) == Some(id(w[1])))
        {
            return Ok(Selection::Range {
                base: first_parent(oldest),
                tip: id(newest),
                count: rows.len(),
            });
        }
        if rows.len() == 2 {
            return Ok(Selection::Pair {
                from: id(oldest),
                to: id(newest),
            });
        }
        Ok(Selection::Each(rows.iter().rev().map(|&r| id(r)).collect()))
    }
}

/// サイドバーの ref の一覧の不変のスナップショット。
pub struct RefsSnapshot {
    pub generation: u64,
    pub refs: Refs,
}

impl HistorySnapshot {
    /// 行 `row` のコミットの、本当の最初の親。
    fn first_parent(&self, row: usize) -> Option<Oid> {
        match self.first_parents.get(row) {
            Some(parent) => *parent,
            None => self
                .graph
                .parents(row)
                .first()
                .map(|&p| self.graph.ids()[p as usize]),
        }
    }

    /// スクロールバーに描く密度。行を `buckets` 個の区間に分け、区間ごとに [コミットの頻度, ブランチの活動量]
    /// をそれぞれ 0〜1 で返す。頻度は時間あたりのコミット数（対数で縮める）、活動量は区間の中で点のあるレーンの数。
    /// どちらも、いちばん少ない区間を 0、多い区間を 1 にする。
    pub fn density(&self, buckets: usize) -> Vec<[f32; 2]> {
        let n = self.graph.len();
        if n == 0 || buckets == 0 {
            return Vec::new();
        }
        let buckets = buckets.min(n);
        let times = self.graph.commit_times();
        let nodes = self.layout.nodes();
        let mut lanes = Vec::new();
        let mut raw: Vec<(f64, f64)> = (0..buckets)
            .map(|b| {
                let (start, end) = (b * n / buckets, (b + 1) * n / buckets);
                let (lo, hi) = times[start..end]
                    .iter()
                    .fold((i64::MAX, i64::MIN), |(lo, hi), &t| (lo.min(t), hi.max(t)));
                // 1 時間より短い区間は 1 時間とみなす（同じ時刻のコミットで無限大にしない）。
                let hours = ((hi - lo).max(3600) as f64) / 3600.0;
                let frequency = ((end - start) as f64 / hours).ln_1p();
                lanes.clear();
                lanes.extend(
                    nodes
                        .get(start..end)
                        .unwrap_or(&[])
                        .iter()
                        .filter(|node| node.flags & Node::PENDING == 0)
                        .map(|node| node.lane),
                );
                lanes.sort_unstable();
                lanes.dedup();
                (frequency, lanes.len() as f64)
            })
            .collect();
        // いちばん少ない区間を 0、多い区間を 1 に広げる（差を見やすくする）。
        let range = |values: &mut dyn Iterator<Item = f64>| {
            values.fold((f64::MAX, f64::MIN), |(lo, hi), v| (lo.min(v), hi.max(v)))
        };
        let (lo_f, hi_f) = range(&mut raw.iter().map(|r| r.0));
        let (lo_a, hi_a) = range(&mut raw.iter().map(|r| r.1));
        let scale = |v: f64, lo: f64, hi: f64| {
            if hi > lo {
                ((v - lo) / (hi - lo)) as f32
            } else {
                0.5
            }
        };
        raw.drain(..)
            .map(|(f, a)| [scale(f, lo_f, hi_f), scale(a, lo_a, hi_a)])
            .collect()
    }

    /// コミットの行。初回は索引を作る（150 万コミットで 80 ms ほど）。
    pub fn row_of(&self, id: &Oid) -> Option<u32> {
        self.rows().get(id).copied()
    }

    /// shallow clone の境界のコミット（親を取得していない）の行（昇順）。shallow clone でなければ空。索引は
    /// 作らずに全行を見る（境界はたいてい数個なので、150 万コミットでも数 ms）。
    pub fn boundary_rows(&self) -> Vec<u32> {
        if self.shallow.is_empty() {
            return Vec::new();
        }
        if let Some(rows) = self.rows.get() {
            let mut found: Vec<u32> = self
                .shallow
                .iter()
                .filter_map(|id| rows.get(id).copied())
                .collect();
            found.sort_unstable();
            return found;
        }
        self.graph
            .ids()
            .iter()
            .enumerate()
            .filter(|(_, id)| self.shallow.contains(id))
            .map(|(r, _)| r as u32)
            .collect()
    }

    fn rows(&self) -> &OidMap<u32> {
        self.rows.get_or_init(|| {
            self.graph
                .ids()
                .iter()
                .enumerate()
                .map(|(r, id)| (*id, r as u32))
                .collect()
        })
    }
}

impl HistorySnapshot {
    /// レイアウトの配列を、コピーせずに渡す形にする（共有の daemon が、つないだ側に渡す）。
    pub fn prepared_layout(self: &Arc<Self>) -> amonhen_model::PreparedLayout {
        /// スナップショットのレイアウトの配列の 1 つ（`GraphLayout::arrays` の添字）。
        struct Array(Arc<HistorySnapshot>, usize);
        impl AsRef<[u8]> for Array {
            fn as_ref(&self) -> &[u8] {
                self.0.layout.arrays()[self.1]
            }
        }
        let blob = |i: usize| {
            let len = self.layout.arrays()[i].len();
            amonhen_layout::Blob::part(Arc::new(Array(self.clone(), i)), 0..len)
        };
        amonhen_model::PreparedLayout {
            nodes: blob(0),
            edges: blob(1),
            mainline: blob(2),
            lane_count: self.layout.lane_count(),
        }
    }
}

/// キャッシュから開いたとき、すぐレイアウトする行の数（linux で 1.8 ms）。残りは `load_history` で計算する。
const FIRST_LAID_OUT_ROWS: u32 = 10_000;

/// 永続キャッシュに書く History（書くまで持っておく）。
struct ToCache {
    snapshot: Arc<HistorySnapshot>,
    order: HistoryOrder,
}

impl cache::AsEntry for ToCache {
    fn entry(&self) -> cache::Entry<'_> {
        cache::Entry {
            tips: &self.snapshot.tips,
            shallow: &self.snapshot.shallow,
            head: self.snapshot.head,
            order: self.order,
            graph: &self.snapshot.graph,
        }
    }
}

/// 1 つのリポジトリの状態。読み取りはロックなしで、最新のスナップショットを取るだけ。
pub struct Repository {
    backend: Box<dyn GitBackend>,
    history: ArcSwapOption<HistorySnapshot>,
    refs: ArcSwapOption<RefsSnapshot>,
    status: ArcSwapOption<StatusSnapshot>,
    generation: AtomicU64,
    /// 検索のたびに進める。進んだら、走っている検索はやめる。
    search_generation: AtomicU64,
    /// History の永続キャッシュ（`with_cache`）。書き込みはまとめる。
    cache: Option<cache::Writer>,
    undo: OnceLock<UndoLog>,
    /// 署名の検証の結果（`%G?`）。コミットもタグのオブジェクトも変わらないので、一度検証したら ID で覚えて
    /// おく。検証する側を変えたら捨てる（番号を進め、変える前に始めた検証の結果は覚えない）。
    signatures: std::sync::Mutex<(
        u64,
        std::collections::HashMap<Oid, amonhen_model::SignatureCheck>,
    )>,
    /// 手元で検証するもの。あれば、daemon 越しのリポジトリでもコミットのオブジェクトを受け取って手元で検証する。
    verifier: std::sync::Mutex<Option<Arc<dyn amonhen_model::SignatureVerifier>>>,
    /// History の検索で探す、件名と作者名の索引（初めて探すときに作る）。
    texts: amonhen_model::search::TextIndexCache,
    /// History の並び順（`set_history_order`）。
    history_order: std::sync::Mutex<HistoryOrder>,
    /// 走っている検索（`search_history`）の、そこまでに分かった行と探し終えた割合。番号は `search_generation`。
    search_partial: std::sync::Mutex<(u64, Vec<u32>, f32)>,
    /// 最後に数えた、内容の検索の前に取る中身（起点と範囲ごと。`contents_to_fetch` のあとに探すとき数え直さない）。
    contents_counted: std::sync::Mutex<Option<ContentsCounted>>,
    /// 内容の検索の前にまとめて取る中身の数の上限（`CONTENTS_FETCH_LIMIT`。テストでは小さくする）。
    contents_limit: usize,
}

type ContentsCounted = (Vec<Oid>, Vec<amonhen_model::LogScope>, ContentsToFetch);

/// 内容の検索の前に、まとめて取る中身の数の上限。超える検索は、範囲を絞るか中身をすべて取るよう頼む（ID を並べて
/// 取る fetch は、git の手元の処理が ID の数の 2 乗で遅くなり、数十万を超えると終わらない）。
pub const CONTENTS_FETCH_LIMIT: usize = 50_000;

/// 内容の検索の前に取る、手元にない中身（`Repository::contents_to_fetch`）。
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ContentsNeed {
    pub count: usize,
    /// 上限（`CONTENTS_FETCH_LIMIT`）を超えた。`count` は上限まで。
    pub more: bool,
}

impl Repository {
    pub fn new(backend: impl GitBackend + 'static) -> Self {
        Self {
            backend: Box::new(backend),
            history: ArcSwapOption::empty(),
            refs: ArcSwapOption::empty(),
            status: ArcSwapOption::empty(),
            generation: AtomicU64::new(0),
            search_generation: AtomicU64::new(0),
            search_partial: Default::default(),
            contents_counted: Default::default(),
            contents_limit: CONTENTS_FETCH_LIMIT,
            cache: None,
            undo: OnceLock::new(),
            signatures: Default::default(),
            verifier: Default::default(),
            texts: Default::default(),
            history_order: Default::default(),
        }
    }

    /// History の並び順。
    pub fn history_order(&self) -> HistoryOrder {
        *self.history_order.lock().unwrap()
    }

    /// History の並び順を変える。公開している History があればその順に並べ直して公開し直し、永続キャッシュも
    /// その順で書く（git は読み直さない）。手元の共有の daemon につないでいれば、daemon の分も変える。
    pub fn set_history_order(&self, order: HistoryOrder) -> Result<()> {
        self.delegate_done(&crate::delegate::Request::SetHistoryOrder(
            order.name().to_owned(),
        ))?;
        let previous = std::mem::replace(&mut *self.history_order.lock().unwrap(), order);
        if previous == order {
            return Ok(());
        }
        if let Some(current) = self.history.load_full() {
            self.publish_reordered(&current, order);
        }
        Ok(())
    }

    /// 公開している History `current` を `order` に並べ直して公開する。
    fn publish_reordered(
        &self,
        current: &HistorySnapshot,
        order: HistoryOrder,
    ) -> Arc<HistorySnapshot> {
        let graph = topo::reorder(&current.graph, order);
        let head_row = Self::head_row(&graph, current.head);
        let layout = graph::layout(&graph, head_row);
        let snapshot = self.publish(
            current.tips.clone(),
            current.shallow.clone(),
            current.head,
            graph,
            layout,
        );
        self.schedule_cache(snapshot.clone(), order);
        snapshot
    }

    fn head_row(graph: &CommitGraph, head: Option<Oid>) -> Option<u32> {
        head.and_then(|h| graph.ids().iter().position(|id| *id == h))
            .map(|r| r as u32)
    }

    /// キャッシュから読んだ History を公開する。並び順が今のものと違えば（別の順で書いたキャッシュ）、並べ直す。
    /// `full` でなければ、レイアウトは上の `FIRST_LAID_OUT_ROWS` 行だけにして、すぐ見せる（残りは次の
    /// `load_history` で計算する）。
    fn publish_cached(&self, cached: CachedHistory, full: bool) -> Arc<HistorySnapshot> {
        let order = self.history_order();
        let graph = if cached.order == order {
            cached.graph
        } else {
            topo::reorder(&cached.graph, order)
        };
        let head_row = Self::head_row(&graph, cached.head);
        let layout = if full {
            graph::layout(&graph, head_row)
        } else {
            let mut l = Layouter::new(&graph, head_row);
            l.advance(FIRST_LAID_OUT_ROWS);
            if l.is_done() { l.finish() } else { l.partial() }
        };
        self.publish(cached.tips, cached.shallow, cached.head, graph, layout)
    }

    /// `snapshot` を永続キャッシュに書く（少し後にまとめて）。
    fn schedule_cache(&self, snapshot: Arc<HistorySnapshot>, order: HistoryOrder) {
        if let Some(writer) = &self.cache {
            writer.schedule(Arc::new(ToCache { snapshot, order }));
        }
    }

    /// 待っている永続キャッシュの書き込みを、すぐ書く（共有の daemon が、つないだ側に読ませる前に）。
    pub fn flush_cache(&self) -> Result<()> {
        match &self.cache {
            Some(writer) => writer.flush(),
            None => Ok(()),
        }
    }

    /// 署名を手元で検証するもの（`None` ならリポジトリのある側の git で検証する）。変えると、覚えていた
    /// 検証の結果を捨てる（検証する側によって鍵や信用度が違うので、結果を引き継がない）。
    pub fn set_signature_verifier(
        &self,
        verifier: Option<Arc<dyn amonhen_model::SignatureVerifier>>,
    ) {
        let mut signatures = self.signatures.lock().unwrap();
        *self.verifier.lock().unwrap() = verifier;
        signatures.0 += 1;
        signatures.1.clear();
    }

    /// 覚えていた検証の結果を捨てる（検証の設定 `gpg.*` を書いたとき。鍵や信用度が変わったかもしれない）。
    pub fn forget_signatures(&self) {
        let mut signatures = self.signatures.lock().unwrap();
        signatures.0 += 1;
        signatures.1.clear();
    }

    /// 今の検証する側の番号と、手元で検証するもの。
    fn signature_checker(&self) -> (u64, Option<Arc<dyn amonhen_model::SignatureVerifier>>) {
        let signatures = self.signatures.lock().unwrap();
        (signatures.0, self.verifier.lock().unwrap().clone())
    }

    /// 今の検証する側の番号（検証を始める前に読み、`remember_signatures` に渡す）。
    pub(crate) fn signature_generation(&self) -> u64 {
        self.signatures.lock().unwrap().0
    }

    /// 1 つのコミットの検証の詳細を手元で求める。手元で検証するものがなければ `None`。
    pub(crate) fn local_signature_details(
        &self,
        commit: &Oid,
    ) -> Option<Result<(u64, Option<amonhen_model::SignatureCheck>)>> {
        let (generation, verifier) = self.signature_checker();
        let verifier = verifier?;
        Some((|| {
            let text = self
                .backend
                .commit_texts(std::slice::from_ref(commit))?
                .remove(0);
            Ok((generation, verifier.details(commit, &text.raw)?))
        })())
    }

    /// `ids` の署名の検証の結果（`%G?` の 1 文字）を同じ順に返す。覚えていないものだけを検証する。
    pub fn verify_signatures(&self, ids: &[Oid]) -> Result<Vec<amonhen_model::SignatureCheck>> {
        let unknown: Vec<Oid> = {
            let known = self.signatures.lock().unwrap();
            let mut seen = std::collections::HashSet::new();
            ids.iter()
                .filter(|id| !known.1.contains_key(id) && seen.insert(**id))
                .copied()
                .collect()
        };
        let mut fresh = std::collections::HashMap::new();
        if !unknown.is_empty() {
            let (generation, verifier) = self.signature_checker();
            let found = match verifier {
                // コミットのオブジェクトを受け取り（daemon 越しなら数 KB ずつ）、手元の鍵で検証する。
                Some(verifier) => {
                    let texts = self.backend.commit_texts(&unknown)?;
                    let commits: Vec<(Oid, &[u8])> = unknown
                        .iter()
                        .zip(&texts)
                        .map(|(id, t)| (*id, &t.raw[..]))
                        .collect();
                    verifier.verify(&commits)?
                }
                None => self.backend.verify_signatures(&unknown)?,
            };
            fresh.extend(unknown.iter().copied().zip(found));
            self.remember_signatures(generation, fresh.clone());
        }
        let known = self.signatures.lock().unwrap();
        Ok(ids
            .iter()
            .map(|id| {
                fresh
                    .get(id)
                    .or_else(|| known.1.get(id))
                    .cloned()
                    .unwrap_or(amonhen_model::SignatureCheck {
                        status: 'E',
                        ..Default::default()
                    })
            })
            .collect())
    }

    /// タグ（タグのオブジェクトの ID と中身）の署名の検証の結果を同じ順に返す。結果はコミットと同じところに
    /// タグのオブジェクトの ID で覚える（同じタグを merge したマージコミットの mergetag とも分け合う）。
    pub fn verify_tags(
        &self,
        tags: &[(Oid, Vec<u8>)],
    ) -> Result<Vec<amonhen_model::SignatureCheck>> {
        let unknown: Vec<&(Oid, Vec<u8>)> = {
            let known = self.signatures.lock().unwrap();
            let mut seen = std::collections::HashSet::new();
            tags.iter()
                .filter(|(id, _)| !known.1.contains_key(id) && seen.insert(*id))
                .collect()
        };
        let mut fresh = std::collections::HashMap::new();
        if !unknown.is_empty() {
            let (generation, verifier) = self.signature_checker();
            let found = match verifier {
                // 手元の鍵で検証する（daemon 越しなら、タグのオブジェクトは受け取ってある）。
                Some(verifier) => {
                    let tags: Vec<(Oid, &[u8])> =
                        unknown.iter().map(|(id, raw)| (*id, &raw[..])).collect();
                    verifier.verify_tags(&tags)?
                }
                None => {
                    let tags: Vec<(Oid, Vec<u8>)> = unknown.iter().map(|t| (*t).clone()).collect();
                    self.backend.verify_tags(&tags)?
                }
            };
            fresh.extend(unknown.iter().map(|(id, _)| *id).zip(found));
            self.remember_signatures(generation, fresh.clone());
        }
        let known = self.signatures.lock().unwrap();
        Ok(tags
            .iter()
            .map(|(id, _)| {
                fresh
                    .get(id)
                    .or_else(|| known.1.get(id))
                    .cloned()
                    .unwrap_or(amonhen_model::SignatureCheck {
                        status: 'E',
                        ..Default::default()
                    })
            })
            .collect())
    }

    /// 検証の結果を覚える（コミットの詳細で検証したときにも呼ぶ）。`generation` は検証を始めたときの番号で、
    /// その後に検証する側が変わっていたら覚えない。
    pub(crate) fn remember_signatures(
        &self,
        generation: u64,
        results: impl IntoIterator<Item = (Oid, amonhen_model::SignatureCheck)>,
    ) {
        let mut signatures = self.signatures.lock().unwrap();
        if signatures.0 == generation {
            signatures.1.extend(results);
        }
    }

    /// リポジトリの変化を知らせてもらう（daemon 越しなら true。手元なら false で、呼び出し側が監視する）。
    pub fn subscribe_changes(&self, f: Box<dyn Fn(u32) + Send + Sync>) -> bool {
        self.backend.subscribe_changes(f)
    }

    /// daemon とのつながりの様子。手元なら `None`。
    pub fn connection_state(&self) -> Option<amonhen_model::ConnectionState> {
        self.backend.connection_state()
    }

    pub(crate) fn backend(&self) -> &dyn GitBackend {
        &*self.backend
    }

    pub(crate) fn undo_log(&self) -> Result<&UndoLog> {
        Ok(self.undo.get_or_init(|| UndoLog::new(self.backend.files())))
    }

    /// History を `cache_path`（`cache::path_for` のフォルダ）に永続化する。
    pub fn with_cache(backend: impl GitBackend + 'static, cache_path: PathBuf) -> Self {
        Self {
            cache: Some(cache::Writer::new(cache_path)),
            ..Self::new(backend)
        }
    }

    fn publish(
        &self,
        tips: Vec<Oid>,
        shallow: Vec<Oid>,
        head: Option<Oid>,
        graph: CommitGraph,
        layout: GraphLayout,
    ) -> Arc<HistorySnapshot> {
        let snapshot = Arc::new(HistorySnapshot {
            generation: self.generation.fetch_add(1, Ordering::Relaxed) + 1,
            tips,
            head,
            shallow,
            graph,
            layout,
            folded: Vec::new(),
            first_parents: Vec::new(),
            rows: OnceLock::new(),
        });
        self.history.store(Some(snapshot.clone()));
        snapshot
    }

    /// 永続キャッシュから前回の History を公開する。まだ何も公開していないときだけ。
    /// 表を読み、上の方だけレイアウトするので速い（linux で 10 ms ほど）。この後 `load_history` で最新にし、
    /// レイアウトも終える。
    pub fn load_cached_history(&self) -> Option<Arc<HistorySnapshot>> {
        if let Some(current) = self.history.load_full() {
            return Some(current);
        }
        let path = self.cache_path()?;
        // 今の並び順の表がなければ、ほかの並び順のものを並べ直す。
        let order = self.history_order();
        let cached = [order, HistoryOrder::Date, HistoryOrder::Topo]
            .into_iter()
            .find_map(|o| cache::read(path, o))?;
        Some(self.publish_cached(cached, false))
    }

    /// History を読み直して公開する。起点と HEAD が前回と同じなら何もしない。
    /// 変わっていれば、新しい起点から前回の History に当たるまでだけ辿り、レイアウトも
    /// 変わった所だけ計算し直す。
    pub fn load_history(&self) -> Result<Arc<HistorySnapshot>> {
        // 手元の共有の daemon が用意してくれるなら、レイアウトは計算せず、そのファイルを mmap する。
        if let Some(prepared) = self.backend.prepared_history()? {
            let path = &prepared.cache;
            if let Some(current) = self.history.load_full()
                && current.layout.is_complete()
                && let Some(state) = cache::read_state(path, self.history_order())
                && current.tips == state.tips
                && current.head == state.head
                && current.shallow == state.shallow
                && current.graph.len() as u64 == state.rows
            {
                return Ok(current);
            }
            let cached = cache::read(path, self.history_order())
                .ok_or_else(|| tr!("Can’t read the History the daemon prepared"))?;
            // daemon が計算したレイアウトを使う（並び順が同じなら。違えば、ここで計算する）。
            let layout = prepared
                .layout
                .filter(|_| cached.order == self.history_order())
                .and_then(|l| GraphLayout::from_prepared(l, cached.graph.len()));
            return Ok(match layout {
                Some(layout) => self.publish(
                    cached.tips,
                    cached.shallow,
                    cached.head,
                    cached.graph,
                    layout,
                ),
                None => self.publish_cached(cached, true),
            });
        }
        let tips = self.backend.tips()?;
        let head = self.backend.head()?;
        let shallow = self.backend.shallow()?;
        // shallow clone の境界が変わっていれば、前回の境界のコミットに親ができている（前回の History には、その先が
        // ない）ので、引き継がずに最初から読む。
        let mut current = self
            .history
            .load_full()
            .filter(|current| current.shallow == shallow);
        if let Some(current) = &current
            && current.tips == tips
            && current.head == head
        {
            if !current.layout.is_complete() {
                // キャッシュから開いた直後。残りの行をレイアウトする。
                let head_row = Self::head_row(&current.graph, head);
                return Ok(self.publish(
                    tips,
                    shallow,
                    head,
                    current.graph.clone(),
                    graph::layout(&current.graph, head_row),
                ));
            }
            // 行の索引を裏のスレッドで作っておく（サイドバーから History の行に飛ぶときに使う）。
            current.rows();
            return Ok(current.clone());
        }
        let extended = current.as_ref().and_then(|old| {
            let rows = old.rows();
            // 前回の起点がもうないと（gc で消えた、同じパスに作り直した）、SSH 先の git は断る。最初から読む。
            let new = self
                .backend
                .read_new_commits(&tips, &old.tips, &|id| rows.contains_key(id))
                .ok()?;
            Some(topo::extend(new, &old.graph, rows, &tips))
        });
        let graph = match extended {
            Some(graph) => graph,
            None => {
                current = None;
                self.backend.commit_graph(&tips)?
            }
        };
        // 日付順以外は全体を並べ直す（読み足した分は先頭に置かれるだけなので）。
        let order = self.history_order();
        let graph = match order {
            HistoryOrder::Date => graph,
            HistoryOrder::Topo => topo::reorder(&graph, order),
        };
        let head_row = Self::head_row(&graph, head);
        let layout = match current {
            Some(old) => graph::relayout(&old.layout, &old.graph, &graph, head_row),
            None => graph::layout(&graph, head_row),
        };
        let snapshot = self.publish(tips, shallow, head, graph, layout);
        self.schedule_cache(snapshot.clone(), order);
        // 読んでいる間に並び順を替えられた: `set_history_order` はまだ公開していない History を並べ直せないので、
        // ここで今の順に並べ直す（替えたのが公開の後なら、`set_history_order` が並べ直す）。
        let now = self.history_order();
        if now != order {
            return Ok(self.publish_reordered(&snapshot, now));
        }
        Ok(snapshot)
    }

    /// History を最初から作り直して公開する（永続キャッシュを捨て、前回の History から引き継がない）。手元の共有の
    /// daemon につないでいれば、daemon のコアに作り直させてから、そのファイルを読み直す。
    pub fn rebuild_history(&self) -> Result<Arc<HistorySnapshot>> {
        self.delegate_done(&crate::delegate::Request::RebuildHistory)?;
        self.history.store(None);
        if let Some(writer) = &self.cache {
            writer.discard()?;
        }
        self.load_history()
    }

    /// `tips` から辿れるコミットだけの History（ブランチで絞り込む）。最新の History から作り、公開はしない。
    pub fn history_filtered(&self, tips: &[Oid]) -> Result<Arc<HistorySnapshot>> {
        self.history_shaped(Some(tips), None)
    }

    /// マージ済みブランチを折りたたんだ History。`tips` があればそこから辿れるものだけ。`folded` なら merge を
    /// 既定でたたみ、`except` の merge はその逆にする（たたまない・たたむ）。最新の History から作り、公開はしない。
    /// 何もたたまなければ（`folded` でなく `except` が空）、折りたたまない History と同じ。
    pub fn history_folded(
        &self,
        tips: Option<&[Oid]>,
        folded: bool,
        except: &[Oid],
    ) -> Result<Arc<HistorySnapshot>> {
        if !folded && except.is_empty() {
            return match tips {
                Some(tips) => self.history_filtered(tips),
                None => self.history_shaped(None, None),
            };
        }
        self.history_shaped(tips, Some((folded, except)))
    }

    fn history_shaped(
        &self,
        tips: Option<&[Oid]>,
        fold: Option<(bool, &[Oid])>,
    ) -> Result<Arc<HistorySnapshot>> {
        let full = match self.history.load_full() {
            Some(h) => h,
            None => self.load_history()?,
        };
        let filtered = tips.map(|tips| {
            let roots: Vec<u32> = tips.iter().filter_map(|t| full.row_of(t)).collect();
            full.graph.reachable_from(&roots)
        });
        let mut merges = Vec::new();
        let (graph, folded) = match (fold, filtered) {
            (Some((folded, except)), filtered) => {
                let base = filtered.as_ref().unwrap_or(&full.graph);
                // 起点（絞り込んだ ref と HEAD）は、ほかのブランチの途中にあっても幹として残す。
                // ID から行は 1 回なめて引く（ref が数千あっても、行ごとに探さない）。
                // 同じ ID が何度出ても（HEAD が起点にも含まれるなど）、番号は 1 つにする。
                let mut wanted: std::collections::HashMap<Oid, usize> =
                    std::collections::HashMap::new();
                for id in tips
                    .unwrap_or(&[])
                    .iter()
                    .chain(full.head.iter())
                    .chain(except.iter())
                {
                    let next = wanted.len();
                    wanted.entry(*id).or_insert(next);
                }
                let mut found = vec![u32::MAX; wanted.len()];
                for (r, id) in base.ids().iter().enumerate() {
                    if let Some(&i) = wanted.get(id) {
                        found[i] = r as u32;
                    }
                }
                let rows_of = |ids: &[Oid]| -> Vec<u32> {
                    ids.iter()
                        .filter_map(|id| wanted.get(id).map(|&i| found[i]))
                        .filter(|&r| r != u32::MAX)
                        .collect()
                };
                // 全ブランチのときは、ほかのコミットの親になっていない先端（と HEAD）だけを幹にする。取り込み済みの
                // ブランチの先端は merge の親なので、折りたたまれる。
                let mut roots = tips.map(rows_of).unwrap_or_default();
                roots.extend(
                    full.head
                        .iter()
                        .filter_map(|h| wanted.get(h).map(|&i| found[i]))
                        .filter(|&r| r != u32::MAX),
                );
                let except = rows_of(except);
                let f = crate::fold::fold_merged(base, &roots, folded, &except);
                merges = f.merges;
                (f.graph, f.hidden)
            }
            (None, Some(filtered)) => (filtered, Vec::new()),
            (None, None) => return Ok(full),
        };
        let head_row = full
            .head
            .and_then(|h| graph.ids().iter().position(|id| *id == h))
            .map(|r| r as u32);
        let mut layout = graph::layout(&graph, head_row);
        layout.mark_merges(&merges);
        Ok(Arc::new(HistorySnapshot {
            generation: self.generation.fetch_add(1, Ordering::Relaxed) + 1,
            tips: tips.map_or_else(|| full.tips.clone(), <[Oid]>::to_vec),
            head: full.head,
            shallow: full.shallow.clone(),
            graph,
            layout,
            folded,
            first_parents: Vec::new(),
            rows: OnceLock::new(),
        }))
    }

    /// History の永続キャッシュのファイル（あれば）。
    /// History の永続キャッシュの大きさ（バイト）と、起動してから書いたもの。キャッシュを持たなければ `None`。
    pub fn history_cache(&self) -> Option<(u64, cache::WriteStats)> {
        let writer = self.cache.as_ref()?;
        Some((cache::size(writer.path()), writer.stats()))
    }

    pub fn cache_path(&self) -> Option<&std::path::Path> {
        self.cache.as_ref().map(cache::Writer::path)
    }

    /// `snapshot` の `rows` の行（検索で一致したコミット）だけの History。一致しないコミットは飛ばし、線は最初の親を
    /// たどって次に一致したコミットへつなぐ。公開はしない。
    pub fn history_matching(
        &self,
        snapshot: &HistorySnapshot,
        rows: &[u32],
    ) -> Arc<HistorySnapshot> {
        let mut keep = vec![false; snapshot.graph.len()];
        for &r in rows {
            if let Some(k) = keep.get_mut(r as usize) {
                *k = true;
            }
        }
        let first_parents = (0..snapshot.graph.len())
            .filter(|&r| keep[r])
            .map(|r| snapshot.first_parent(r))
            .collect();
        let graph = snapshot.graph.retain_linked(&keep);
        let head_row = snapshot
            .head
            .and_then(|h| graph.ids().iter().position(|id| *id == h))
            .map(|r| r as u32);
        let layout = graph::layout(&graph, head_row);
        Arc::new(HistorySnapshot {
            generation: self.generation.fetch_add(1, Ordering::Relaxed) + 1,
            tips: snapshot.tips.clone(),
            head: snapshot.head,
            shallow: snapshot.shallow.clone(),
            graph,
            layout,
            folded: Vec::new(),
            first_parents,
            rows: OnceLock::new(),
        })
    }

    pub fn history(&self) -> Option<Arc<HistorySnapshot>> {
        self.history.load_full()
    }

    pub fn paths(&self) -> RepoPaths {
        self.backend.paths()
    }

    /// ref の一覧を読み直して公開する。前回と同じなら前回のものを返す。
    /// 最後に読んだ ref の一覧。まだ読んでいなければ読む（変化の検知で `load_refs` が読み直すので、
    /// コミットの詳細のような頻繁な問い合わせではこちらを使う）。
    pub fn refs(&self) -> Result<Arc<RefsSnapshot>> {
        match self.refs.load_full() {
            Some(refs) => Ok(refs),
            None => self.load_refs(),
        }
    }

    pub fn load_refs(&self) -> Result<Arc<RefsSnapshot>> {
        let refs = self.backend.refs()?;
        if let Some(current) = self.refs.load_full()
            && current.refs == refs
        {
            return Ok(current);
        }
        let snapshot = Arc::new(RefsSnapshot {
            generation: self.generation.fetch_add(1, Ordering::Relaxed) + 1,
            refs,
        });
        self.refs.store(Some(snapshot.clone()));
        Ok(snapshot)
    }

    /// `commit` で変わったファイル。
    pub fn commit_changes(&self, commit: &Oid) -> Result<Vec<FileChange>> {
        self.backend.commit_changes(commit)
    }

    /// stash の中身（作業中の変更と、含めていれば untracked のファイル）。
    pub fn stash_changes(&self, stash: &Oid) -> Result<Vec<FileChange>> {
        self.backend.stash_changes(stash)
    }

    /// コミット `base` から `tip` への変更（push で送る範囲 upstream..HEAD など）。`base` が None なら
    /// 全ファイルの追加。
    pub fn changes_between(&self, base: Option<&Oid>, tip: &Oid) -> Result<Vec<FileChange>> {
        self.backend.changes_between(base, tip)
    }

    /// 変わったファイル 1 つの、前後 3 行の文脈つきの差分。
    pub fn file_diff(&self, change: &FileChange, profile: &FrontendProfile) -> Result<DiffView> {
        self.file_diff_with_context(change, 3, profile)
    }

    /// `file_diff` の、前後 `context` 行のもの（`u32::MAX` ならファイル全体。History の「すべてのファイル」で、
    /// 変えたファイルをその時点の中身として見せる）。
    pub fn file_diff_with_context(
        &self,
        change: &FileChange,
        context: u32,
        profile: &FrontendProfile,
    ) -> Result<DiffView> {
        self.file_diff_ws(change, context, diff::Whitespace::Exact, profile)
    }

    /// `file_diff_with_context` の、`whitespace` の空白を無視して行を比べるもの。
    pub fn file_diff_ws(
        &self,
        change: &FileChange,
        context: u32,
        whitespace: diff::Whitespace,
        profile: &FrontendProfile,
    ) -> Result<DiffView> {
        let mut diff = match self.change_diffs(std::slice::from_ref(change))? {
            Some(mut diffs) if diffs.len() == 1 => diffs.remove(0),
            _ => {
                self.refuse_missing(&self.missing_of(change)?)?;
                let attrs = self.diff_attributes(std::slice::from_ref(&change.path.as_str()));
                self.change_diff(change, &attrs[0], diff::Whitespace::Exact)?
            }
        };
        if !diff.missing.is_empty() {
            return Err(amonhen_model::MissingContents { ids: diff.missing }.into());
        }
        if (context != 3 || whitespace != diff::Whitespace::Exact) && !diff.binary {
            let attrs = self.diff_attributes(std::slice::from_ref(&change.path.as_str()));
            let funcname = crate::funcname::FuncName::new(attrs[0].funcname.as_ref());
            let generated = diff.generated;
            diff = diff::file_diff_ws(
                diff.old.clone(),
                diff.new.clone(),
                context,
                &funcname,
                whitespace,
            );
            diff.generated = generated;
        }
        Ok(DiffView::new(&diff, profile).with_path(&change.path))
    }

    /// blob の中身（画像の比較など）。partial clone で手元になければ取りに行かず、`MissingContents` で断る。
    pub fn blob(&self, id: &Oid) -> Result<Arc<Vec<u8>>> {
        self.refuse_missing(&self.backend.missing_blobs(std::slice::from_ref(id))?)?;
        self.backend.blob(id)
    }

    /// 足りない中身があれば `MissingContents` で断る（読む画面は、利用者が頼むまで取りに行かない）。
    fn refuse_missing(&self, missing: &[Oid]) -> Result<()> {
        if missing.is_empty() {
            return Ok(());
        }
        Err(amonhen_model::MissingContents {
            ids: missing.to_vec(),
        }
        .into())
    }

    /// 変更 `change` の前後の中身のうち、partial clone で手元にないもの（サブモジュールは中身を読まない）。
    fn missing_of(&self, change: &FileChange) -> Result<Vec<Oid>> {
        if change.submodule {
            return Ok(Vec::new());
        }
        let ids: Vec<Oid> = [change.old_id, change.new_id]
            .into_iter()
            .flatten()
            .collect();
        self.backend.missing_blobs(&ids)
    }

    /// コミット `commit` の `path` を見せる（History の「すべてのファイル」）のに要る中身のうち、partial clone で手元に
    /// ないもの（取りには行かない）。そのコミットで変わったファイルなら前後の版、変わっていなければその版。フォルダ・
    /// submodule・ないパスなら空。
    pub fn file_missing(&self, commit: &Oid, path: &str) -> Result<Vec<Oid>> {
        let path = path.trim_matches('/');
        if let Some(change) = self
            .backend
            .commit_changes(commit)?
            .into_iter()
            .find(|c| c.path == path)
        {
            return self.missing_of(&change);
        }
        let (folder, name) = path.rsplit_once('/').unwrap_or(("", path));
        let Some(entry) = self
            .backend
            .tree_entries(commit, folder)?
            .into_iter()
            .find(|e| e.name == name)
        else {
            return Ok(Vec::new());
        };
        if matches!(
            entry.kind,
            amonhen_model::TreeEntryKind::Folder | amonhen_model::TreeEntryKind::Submodule
        ) {
            return Ok(Vec::new());
        }
        self.backend.missing_blobs(&[entry.oid])
    }

    /// partial clone で取りに行かなかった中身を、利用者が頼んだので取ってくる（`ids` をまとめて 1 回で）。
    pub fn fetch_contents(&self, ids: &[Oid]) -> Result<()> {
        self.backend.prefetch_blobs(ids)?;
        // まとめて取れない git（2.29 より前）では取れずに残るので、1 つずつ読ませて取る（頼まれた分だけ）。
        for id in self.backend.missing_blobs(ids)? {
            self.backend.blob(&id)?;
        }
        Ok(())
    }

    /// `stacked` の、partial clone で手元になかったファイルの中身を取ってきて、それらの差分を取る（利用者が
    /// 「取ってくる」を押したとき）。ファイルの多いコミットでまだ開いていないファイルは、取らずに開いたときに取る。
    pub fn fetch_stacked_missing(&self, stacked: &mut diff::StackedDiff) -> Result<()> {
        let ids = stacked.missing_ids();
        if ids.is_empty() {
            return Ok(());
        }
        self.fetch_contents(&ids)?;
        for file in 0..stacked.files.len() {
            if stacked.files[file].1.missing.is_empty() {
                continue;
            }
            stacked.files[file].1.missing.clear();
            self.set_stacked_context(stacked, file, 3)?;
        }
        Ok(())
    }

    /// `stacked` の、中身が手元になかったファイルのうち、その後ほかの画面（すべてのファイル）で取って手元にそろった
    /// ものの差分を取る（取りには行かない）。まだ足りないファイルは、足りない中身だけを印に残す。
    pub fn refresh_stacked_missing(&self, stacked: &mut diff::StackedDiff) -> Result<()> {
        for file in 0..stacked.files.len() {
            let ids = stacked.files[file].1.missing.clone();
            if ids.is_empty() {
                continue;
            }
            let still = self.backend.missing_blobs(&ids)?;
            if still.is_empty() {
                stacked.files[file].1.missing.clear();
                self.set_stacked_context(stacked, file, 3)?;
            } else {
                stacked.files[file].1.missing = still;
            }
        }
        Ok(())
    }

    /// `stacked_diff` が、すべてのファイルの差分を先に取るのはこの数まで（多ければ開いたときに取る）。
    pub const STACK_EAGER: usize = 200;

    /// `stacked` の `file` 番目のファイルの差分を、前後 `context` 行で取り直す（`u32::MAX` ならファイル全体）。
    /// まだ取っていないファイル（ファイルの多いコミット）なら、ここで取る。見出しの関数名と生成物の印は、その
    /// ファイルの属性のまま。無視する空白も、そのファイルの差分を取ったときのまま。
    pub fn set_stacked_context(
        &self,
        stacked: &mut diff::StackedDiff,
        file: usize,
        context: u32,
    ) -> Result<()> {
        let Some((path, d)) = stacked.files.get_mut(file) else {
            return Ok(());
        };
        let path = path.split(" — ").next().unwrap_or(path);
        let attrs = self.diff_attributes(&[path]);
        let whitespace = d.whitespace;
        if let Some(change) = d.pending.take() {
            // partial clone で中身が手元になければ、取りに行かずに印を付ける（利用者が頼んだら取る）。
            let missing = self.missing_of(&change)?;
            if !missing.is_empty() {
                *d = diff::missing_file(*change, missing, whitespace);
                return Ok(());
            }
            match self.change_diff(&change, &attrs[0], whitespace) {
                Ok(loaded) => *d = loaded,
                Err(e) => {
                    d.pending = Some(change);
                    return Err(e);
                }
            }
            if context == 3 {
                return Ok(());
            }
        }
        if d.binary || !d.missing.is_empty() {
            return Ok(());
        }
        let funcname = crate::funcname::FuncName::new(attrs[0].funcname.as_ref());
        let generated = d.generated;
        *d = diff::file_diff_ws(d.old.clone(), d.new.clone(), context, &funcname, whitespace);
        d.generated = generated;
        Ok(())
    }

    /// コミット `commit` の `path` の中身を、変わっていない行として並べた表示（History の「すべてのファイル」で、
    /// このコミットで変えていないファイルを開く）。
    pub fn tree_file(
        &self,
        commit: &Oid,
        path: &str,
        profile: &FrontendProfile,
    ) -> Result<DiffView> {
        let path = path.trim_matches('/');
        let data = self.file_at(commit, path)?;
        Ok(DiffView::new(&diff::whole_file(data), profile).with_path(path))
    }

    /// 作業ツリーの `path`（リポジトリの根から）のファイルの中身（Working Copy のプレビューの画像など）。
    pub fn worktree_file(&self, path: &str) -> Result<std::sync::Arc<Vec<u8>>> {
        self.backend.worktree_file(path)
    }

    /// コミット `commit` の `path` のファイルの中身（フォルダ・submodule なら断る）。
    pub fn file_at(&self, commit: &Oid, path: &str) -> Result<std::sync::Arc<Vec<u8>>> {
        let path = path.trim_matches('/');
        let (folder, name) = path.rsplit_once('/').unwrap_or(("", path));
        let entry = self
            .backend
            .tree_entries(commit, folder)?
            .into_iter()
            .find(|e| e.name == name)
            .ok_or_else(|| tr!("{path} isn’t in this commit", path = path))?;
        if entry.kind == amonhen_model::TreeEntryKind::Folder
            || entry.kind == amonhen_model::TreeEntryKind::Submodule
        {
            return Err(tr!("{path} isn’t a file", path = path).into());
        }
        self.blob(&entry.oid)
    }

    /// コミット `commit` の `path` の Android の VectorDrawable（中身 `xml`）を絵にする（History の「すべての
    /// ファイル」）。色の参照などは同じコミットの資源から（`dark` なら暗い外観の `values-night` などを先に）引き、
    /// 引けない色は `fallback`（画面の文字の色）で描く（`vectordrawable::picture`）。裏のスレッドで呼ぶ。
    pub fn vector_drawable(
        &self,
        commit: &Oid,
        path: &str,
        xml: &[u8],
        fallback: Option<&str>,
        dark: bool,
    ) -> Result<crate::vectordrawable::Picture> {
        self.vector_drawable_from(commit, false, path, xml, fallback, dark)
    }

    /// `vector_drawable` の、色の参照などを作業ツリーのファイルから引くもの（Working Copy）。フォルダの中は
    /// HEAD `head` の木で数え、中身は作業ツリーから（なければ HEAD から）読む。裏のスレッドで呼ぶ。
    pub fn vector_drawable_in_worktree(
        &self,
        head: &Oid,
        path: &str,
        xml: &[u8],
        fallback: Option<&str>,
        dark: bool,
    ) -> Result<crate::vectordrawable::Picture> {
        self.vector_drawable_from(head, true, path, xml, fallback, dark)
    }

    fn vector_drawable_from(
        &self,
        commit: &Oid,
        worktree: bool,
        path: &str,
        xml: &[u8],
        fallback: Option<&str>,
        dark: bool,
    ) -> Result<crate::vectordrawable::Picture> {
        /// コミットの木（読んだフォルダは覚える）。`worktree` なら中身は作業ツリーから読む。
        struct Tree<'a> {
            backend: &'a dyn GitBackend,
            commit: &'a Oid,
            worktree: bool,
            folders: std::cell::RefCell<
                std::collections::HashMap<String, Vec<amonhen_model::TreeEntry>>,
            >,
        }
        impl Tree<'_> {
            fn entries(&self, folder: &str) -> Vec<amonhen_model::TreeEntry> {
                let mut folders = self.folders.borrow_mut();
                folders
                    .entry(folder.to_owned())
                    .or_insert_with(|| {
                        self.backend
                            .tree_entries(self.commit, folder)
                            .unwrap_or_default()
                    })
                    .clone()
            }
        }
        impl crate::vectordrawable::Files for Tree<'_> {
            fn list(&self, folder: &str) -> Vec<(String, bool)> {
                self.entries(folder)
                    .into_iter()
                    .map(|e| (e.name, e.kind == amonhen_model::TreeEntryKind::Folder))
                    .collect()
            }

            fn read(&self, path: &str) -> Option<Arc<Vec<u8>>> {
                if self.worktree
                    && let Ok(data) = self.backend.worktree_file(path)
                {
                    return Some(data);
                }
                let (folder, name) = path.rsplit_once('/').unwrap_or(("", path));
                let entry = self.entries(folder).into_iter().find(|e| {
                    e.name == name
                        && matches!(
                            e.kind,
                            amonhen_model::TreeEntryKind::File
                                | amonhen_model::TreeEntryKind::Executable
                        )
                })?;
                self.backend.blob(&entry.oid).ok()
            }
        }
        let tree = Tree {
            backend: self.backend.as_ref(),
            commit,
            worktree,
            folders: Default::default(),
        };
        crate::vectordrawable::picture(path.trim_matches('/'), xml, &tree, fallback, dark)
    }

    /// `changes` のすべてのファイルの差分（History で全ファイルを縦に並べて見せる）。ファイルの数だけ blob を読んで
    /// 差分を取るので、裏のスレッドで呼ぶ。
    pub fn stacked_diff(&self, changes: &[FileChange]) -> Result<diff::StackedDiff> {
        self.stacked_diff_ws(changes, diff::Whitespace::Exact)
    }

    /// `stacked_diff` の、`whitespace` の空白を無視して行を比べるもの。
    pub fn stacked_diff_ws(
        &self,
        changes: &[FileChange],
        whitespace: diff::Whitespace,
    ) -> Result<diff::StackedDiff> {
        // ファイルの多いコミットは、見出しだけ並べて、開いたファイルの差分だけを取る（`set_stacked_context`）。
        if changes.len() > Self::STACK_EAGER {
            let files = changes
                .iter()
                .map(|c| {
                    let mut d = diff::whole_file(Vec::new());
                    d.pending = Some(Box::new(c.clone()));
                    d.whitespace = whitespace;
                    (c.path.clone(), d)
                })
                .collect();
            return Ok(diff::StackedDiff { files });
        }
        self.eager_stacked_diff(changes, whitespace)
    }

    /// まだ差分を取っていないファイル（`StackedDiff::pending`）の差分を取り、できたファイルから順に `on_file` に渡す
    /// （「差分をすべて開く」。番号は `changes` の中の位置で、順はそろわない）。並べた差分には触らず変更だけを
    /// 受け取るので、表示を作っている間も裏のスレッドで呼べる。結果は `StackedDiff::fill` で入れる。
    ///
    /// 共有の daemon につないでいれば要求は 1 回で、daemon ができたファイルから少しずつ返す。`cancelled` が true に
    /// なったら daemon にも取り消しを送り、残りのファイルは取らない（取り消したら `Err`）。
    pub fn pending_diffs_each(
        &self,
        changes: &[FileChange],
        whitespace: diff::Whitespace,
        cancelled: &(dyn Fn() -> bool + Sync),
        on_file: &(dyn Fn(usize, FileDiff) + Sync),
    ) -> Result<()> {
        use crate::delegate::{Reply, Request};
        if changes.is_empty() {
            return Ok(());
        }
        // daemon は空白を無視せずに取る。無視するなら、もらった中身でここで取り直す。
        let mut attrs: Option<Vec<amonhen_model::DiffAttributes>> = None;
        let mut part = |d: amonhen_model::Delegated| -> Result<()> {
            let Reply::FileDiffs(metas) = crate::delegate::decode(&d.reply)? else {
                return Err(tr!("Unexpected reply from the daemon").into());
            };
            if d.parts.len() != metas.len() * 2 {
                return Err(tr!("The daemon’s diff has the wrong number of files").into());
            }
            let attrs = attrs.get_or_insert_with(|| {
                if whitespace == diff::Whitespace::Exact {
                    Vec::new()
                } else {
                    let paths: Vec<&str> = changes.iter().map(|c| c.path.as_str()).collect();
                    self.diff_attributes(&paths)
                }
            });
            let mut parts = d.parts.into_iter();
            for (i, meta) in metas {
                let (old, new) = (parts.next().unwrap(), parts.next().unwrap());
                let i = i as usize;
                let change = changes
                    .get(i)
                    .ok_or_else(|| tr!("The daemon’s diff has the wrong number of files"))?;
                let d = meta.into_diff(old, new);
                // 手元になかった中身は、頼まれたら取り直せるよう変更を持っておく。
                let d = if !d.missing.is_empty() {
                    diff::missing_file(change.clone(), d.missing, whitespace)
                } else {
                    match attrs.get(i) {
                        Some(a) => Self::rediff(d, a, whitespace),
                        None => d,
                    }
                };
                on_file(i, d);
            }
            Ok(())
        };
        let request = crate::delegate::encode(&Request::StreamDiffs(changes.to_vec()))?;
        match self
            .backend
            .delegate_stream(&request, &mut part, cancelled)?
        {
            Some(last) => match crate::delegate::decode(&last.reply)? {
                Reply::Done => Ok(()),
                _ => Err(tr!("Unexpected reply from the daemon").into()),
            },
            None => self.diffs_each(changes, whitespace, cancelled, on_file),
        }
    }

    /// `changes` のすべてのファイルの差分を、すぐに取る（ファイルが多くても見出しだけにしない）。
    fn eager_stacked_diff(
        &self,
        changes: &[FileChange],
        whitespace: diff::Whitespace,
    ) -> Result<diff::StackedDiff> {
        if let Some(diffs) = self.change_diffs(changes)? {
            // daemon は空白を無視せずに取る。無視するなら、もらった中身でここで取り直す。
            let paths: Vec<&str> = changes.iter().map(|c| c.path.as_str()).collect();
            let attrs = if whitespace == diff::Whitespace::Exact {
                Vec::new()
            } else {
                self.diff_attributes(&paths)
            };
            let diffs = diffs
                .into_iter()
                .zip(changes)
                .enumerate()
                .map(|(i, (d, c))| {
                    // 手元になかった中身は、頼まれたら取り直せるよう変更を持っておく。
                    if !d.missing.is_empty() {
                        return diff::missing_file(c.clone(), d.missing, whitespace);
                    }
                    match attrs.get(i) {
                        Some(a) => Self::rediff(d, a, whitespace),
                        None => d,
                    }
                });
            let files = changes.iter().map(|c| c.path.clone()).zip(diffs).collect();
            return Ok(diff::StackedDiff { files });
        }
        let slots: Vec<Mutex<Option<FileDiff>>> =
            changes.iter().map(|_| Mutex::new(None)).collect();
        self.diffs_each(changes, whitespace, &|| false, &|i, d| {
            *slots[i].lock().unwrap() = Some(d);
        })?;
        let files = changes
            .iter()
            .zip(slots)
            .map(|(c, slot)| {
                let d = slot.into_inner().unwrap();
                Ok((c.path.clone(), d.ok_or_else(|| tr!("Can’t get the diff"))?))
            })
            .collect::<Result<_>>()?;
        Ok(diff::StackedDiff { files })
    }

    /// このプロセスで `changes` の差分を取り、できたファイルから `on_file` に渡す（番号は `changes` の中の位置）。
    /// ファイルごとの差分は独立しているので、多ければいくつかのスレッドで前から順に取る（コミットを選んでから
    /// 表示までの時間。前から取るので、見ている所から並べて頼めば、そこから埋まる）。`cancelled` が true になったら
    /// 残りは取らずに `Err` を返す。どれかのファイルで失敗したら、残りは取らずにそのエラーを返す。
    fn diffs_each(
        &self,
        changes: &[FileChange],
        whitespace: diff::Whitespace,
        cancelled: &(dyn Fn() -> bool + Sync),
        on_file: &(dyn Fn(usize, FileDiff) + Sync),
    ) -> Result<()> {
        // partial clone で手元にない中身は取りに行かない（利用者が頼んだら取る、`fetch_stacked_missing`）。
        // 足りないファイルは差分を取らずに印を付け、ほかのファイルの差分は出す。
        let ids: Vec<Oid> = changes
            .iter()
            .filter(|c| !c.submodule)
            .flat_map(|c| [c.old_id, c.new_id])
            .flatten()
            .collect();
        let missing: amonhen_model::OidSet =
            self.backend.missing_blobs(&ids)?.into_iter().collect();
        let paths: Vec<&str> = changes.iter().map(|c| c.path.as_str()).collect();
        let attrs = self.diff_attributes(&paths);
        let one = |c: &FileChange, a: &amonhen_model::DiffAttributes| -> Result<FileDiff> {
            let absent: Vec<Oid> = if c.submodule {
                Vec::new()
            } else {
                [c.old_id, c.new_id]
                    .into_iter()
                    .flatten()
                    .filter(|id| missing.contains(id))
                    .collect()
            };
            if !absent.is_empty() {
                return Ok(diff::missing_file(c.clone(), absent, whitespace));
            }
            self.change_diff(c, a, whitespace)
        };
        let next = std::sync::atomic::AtomicUsize::new(0);
        let failed: Mutex<Option<amonhen_model::Error>> = Mutex::new(None);
        let stop = std::sync::atomic::AtomicBool::new(false);
        let work = || {
            loop {
                if stop.load(Ordering::Relaxed) || cancelled() {
                    return;
                }
                let i = next.fetch_add(1, Ordering::Relaxed);
                let Some(c) = changes.get(i) else {
                    return;
                };
                match one(c, &attrs[i]) {
                    Ok(d) => on_file(i, d),
                    Err(e) => {
                        stop.store(true, Ordering::Relaxed);
                        failed.lock().unwrap().get_or_insert(e);
                        return;
                    }
                }
            }
        };
        let threads = std::thread::available_parallelism()
            .map_or(1, |n| n.get())
            .min(8)
            .min(changes.len().div_ceil(2))
            .max(1);
        // 分けたスレッドでも、共有の daemon なら要求した FE の環境と言語で動かす。
        let carried = &amonhen_model::process::carry();
        std::thread::scope(|scope| {
            for _ in 1..threads {
                scope.spawn(|| carried.run(work));
            }
            work();
        });
        if let Some(e) = failed.into_inner().unwrap() {
            return Err(e);
        }
        if next.load(Ordering::Relaxed) < changes.len() && cancelled() {
            return Err(amonhen_model::i18n::cancelled().into());
        }
        Ok(())
    }

    /// History で選んだコミット（行、順不同）の差分の見せ方と、その全ファイルの差分。
    /// - first-parent でつながる範囲: 一番古いものの親から一番新しいものまで（まとめて 1 つにしたのと同じ）
    /// - 2 つ（つながっていない）: 古いほうから新しいほうまで
    /// - 3 つ以上でとびとび: コミットごとの差分を、ファイルのパス順・コミットの古い順に並べる（見出しは
    ///   「パス — 短い ID」）
    ///
    /// 裏のスレッドで呼ぶ。
    pub fn selection_diff(
        &self,
        snapshot: &HistorySnapshot,
        rows: &[u32],
        pair: PairMode,
    ) -> Result<(Selection, diff::StackedDiff)> {
        self.selection_diff_ws(snapshot, rows, pair, diff::Whitespace::Exact)
    }

    /// `selection_diff` の、`whitespace` の空白を無視して行を比べるもの。
    pub fn selection_diff_ws(
        &self,
        snapshot: &HistorySnapshot,
        rows: &[u32],
        pair: PairMode,
        whitespace: diff::Whitespace,
    ) -> Result<(Selection, diff::StackedDiff)> {
        let ws = whitespace;
        let selection = Selection::of(snapshot, rows)?;
        let stacked = match &selection {
            Selection::Pair { from, to } if pair == PairMode::Reverse => {
                self.stacked_diff_ws(&self.backend.changes_between(Some(to), from)?, ws)?
            }
            Selection::Pair { to, .. } if pair == PairMode::MergeBase => {
                let base = self.selection_merge_base(snapshot, rows);
                self.stacked_diff_ws(&self.backend.changes_between(base.as_ref(), to)?, ws)?
            }
            Selection::Range { base, tip, .. } => {
                self.stacked_diff_ws(&self.backend.changes_between(base.as_ref(), tip)?, ws)?
            }
            Selection::Pair { from, to } => {
                self.stacked_diff_ws(&self.backend.changes_between(Some(from), to)?, ws)?
            }
            Selection::Each(commits) => {
                let mut files = Vec::new();
                for (order, id) in commits.iter().enumerate() {
                    let short = id.to_string()[..8].to_owned();
                    let changes = self.backend.commit_changes(id)?;
                    for (path, diff) in self.stacked_diff_ws(&changes, ws)?.files {
                        files.push((path.clone(), order, format!("{path} — {short}"), diff));
                    }
                }
                files.sort_by(|a, b| (&a.0, a.1).cmp(&(&b.0, b.1)));
                diff::StackedDiff {
                    files: files.into_iter().map(|(_, _, name, d)| (name, d)).collect(),
                }
            }
        };
        Ok((selection, stacked))
    }

    /// 選んだ 2 行の分岐点。一致したコミットだけの History のグラフでは親が替わっているので、読み込んだ元の History で
    /// 求める。
    fn selection_merge_base(&self, snapshot: &HistorySnapshot, rows: &[u32]) -> Option<Oid> {
        let mut sorted = rows.to_vec();
        sorted.sort_unstable();
        let (a, b) = (*sorted.first()?, *sorted.get(1)?);
        if !snapshot.first_parents.is_empty()
            && let Some(full) = self.history()
        {
            let ids = snapshot.graph.ids();
            let (a, b) = (
                full.row_of(&ids[a as usize])?,
                full.row_of(&ids[b as usize])?,
            );
            return merge_base(&full.graph, a, b).map(|r| full.graph.ids()[r as usize]);
        }
        merge_base(&snapshot.graph, a, b).map(|r| snapshot.graph.ids()[r as usize])
    }

    /// 手元の共有の daemon のコアに任せる（つないでいなければ `None`）。答えと、大きなバイト列（`parts`）を返す。
    pub(crate) fn delegate(
        &self,
        request: &crate::delegate::Request,
    ) -> Result<Option<(crate::delegate::Reply, Vec<amonhen_layout::Blob>)>> {
        let Some(answer) = self.backend.delegate(&crate::delegate::encode(request)?)? else {
            return Ok(None);
        };
        Ok(Some((
            crate::delegate::decode(&answer.reply)?,
            answer.parts,
        )))
    }

    /// 手元の共有の daemon のコアに任せ、できたら true（つないでいなければ false）。
    fn delegate_done(&self, request: &crate::delegate::Request) -> Result<bool> {
        match self.delegate(request)? {
            Some((crate::delegate::Reply::Done, _)) => Ok(true),
            Some(_) => Err(tr!("Unexpected reply from the daemon").into()),
            None => Ok(false),
        }
    }

    /// 変更ごとの差分。手元の共有の daemon につないでいれば、daemon で計算して 1 回でもらう（中身は共有メモリ）。
    fn change_diffs(&self, changes: &[FileChange]) -> Result<Option<Vec<FileDiff>>> {
        match self.delegate(&crate::delegate::Request::ChangeDiffs(changes.to_vec()))? {
            Some((crate::delegate::Reply::ChangeDiffs(metas), parts)) => {
                if parts.len() != metas.len() * 2 {
                    return Err(tr!("The daemon’s diff has the wrong number of files").into());
                }
                let mut parts = parts.into_iter();
                Ok(Some(
                    metas
                        .into_iter()
                        .map(|m| {
                            let (old, new) = (parts.next().unwrap(), parts.next().unwrap());
                            m.into_diff(old, new)
                        })
                        .collect(),
                ))
            }
            Some(_) => Err(tr!("Unexpected reply from the daemon").into()),
            None => Ok(None),
        }
    }

    /// daemon の側: つないだ側のコアから任された処理を実行する。
    pub fn serve_delegated(&self, request: &[u8]) -> Result<amonhen_model::Delegated> {
        use crate::delegate::{DiffMeta, Reply, Request};
        let (reply, parts) = match crate::delegate::decode::<Request>(request)? {
            Request::Command(json) => (Reply::Command(self.run_json(&json)), Vec::new()),
            Request::Commit { message, amend } => {
                self.commit(&message, amend)?;
                (Reply::Done, Vec::new())
            }
            Request::RestoreFile { path, content } => {
                self.restore_file(&path, &content)?;
                (Reply::Done, Vec::new())
            }
            Request::RebuildHistory => {
                self.rebuild_history()?;
                (Reply::Done, Vec::new())
            }
            Request::SetHistoryOrder(name) => {
                let order = HistoryOrder::from_name(&name)
                    .ok_or_else(|| tr!("Unknown History order: {name}", name = name))?;
                self.set_history_order(order)?;
                (Reply::Done, Vec::new())
            }
            Request::StreamDiffs(changes) => {
                // 少しずつ返せない所から頼まれたら、全部取ってから返す。
                let diffs = self.eager_stacked_diff(&changes, diff::Whitespace::Exact)?;
                let metas = diffs
                    .files
                    .iter()
                    .enumerate()
                    .map(|(i, (_, d))| (i as u32, DiffMeta::from(d)))
                    .collect();
                let parts = diffs
                    .files
                    .into_iter()
                    .flat_map(|(_, d)| [d.old, d.new])
                    .collect();
                (Reply::FileDiffs(metas), parts)
            }
            Request::ChangeDiffs(changes) => {
                let diffs = self.stacked_diff(&changes)?;
                let metas = diffs.files.iter().map(|(_, d)| DiffMeta::from(d)).collect();
                let parts = diffs
                    .files
                    .into_iter()
                    .flat_map(|(_, d)| [d.old, d.new])
                    .collect();
                (Reply::ChangeDiffs(metas), parts)
            }
        };
        Ok(amonhen_model::Delegated {
            reply: crate::delegate::encode(&reply)?,
            parts,
        })
    }

    /// daemon の側: `serve_delegated` の、答えを少しずつ返すもの。差分（`Request::StreamDiffs`）は、できたファイルを
    /// `part` に渡していく（前の分を送っている間にできたものは、まとめて次に渡す）。`cancelled` が true になったら
    /// 残りのファイルは取らない。ほかの要求は `serve_delegated` と同じで、答えは最後に 1 回。
    pub fn serve_delegated_stream(
        &self,
        request: &[u8],
        part: &dyn Fn(amonhen_model::Delegated),
        cancelled: &(dyn Fn() -> bool + Sync),
    ) -> Result<amonhen_model::Delegated> {
        use crate::delegate::{DiffMeta, Reply, Request};
        let Request::StreamDiffs(changes) = crate::delegate::decode::<Request>(request)? else {
            return self.serve_delegated(request);
        };
        let (tx, rx) = std::sync::mpsc::channel::<(usize, FileDiff)>();
        let result = std::thread::scope(|scope| {
            let carried = amonhen_model::process::carry();
            let changes = &changes;
            let work = scope.spawn(move || {
                carried.run(|| {
                    self.diffs_each(changes, diff::Whitespace::Exact, cancelled, &|i, d| {
                        let _ = tx.send((i, d));
                    })
                })
            });
            while let Ok(first) = rx.recv() {
                let batch: Vec<(usize, FileDiff)> =
                    std::iter::once(first).chain(rx.try_iter()).collect();
                let metas = batch
                    .iter()
                    .map(|(i, d)| (*i as u32, DiffMeta::from(d)))
                    .collect();
                let parts = batch
                    .into_iter()
                    .flat_map(|(_, d)| [d.old, d.new])
                    .collect();
                let reply = crate::delegate::encode(&Reply::FileDiffs(metas));
                match reply {
                    Ok(reply) => part(amonhen_model::Delegated { reply, parts }),
                    Err(_) => break,
                }
            }
            work.join()
                .unwrap_or_else(|_| Err(tr!("Can’t get the diff").into()))
        });
        result?;
        Ok(amonhen_model::Delegated {
            reply: crate::delegate::encode(&Reply::Done)?,
            parts: Vec::new(),
        })
    }

    /// 差分の見せ方にかかる属性。引けなければ既定のもの（見出しの関数名が既定の規則になるだけなので、差分は出す）。
    fn diff_attributes(&self, paths: &[&str]) -> Vec<amonhen_model::DiffAttributes> {
        match self.backend.diff_attributes(paths) {
            Ok(attrs) if attrs.len() == paths.len() => attrs,
            _ => vec![amonhen_model::DiffAttributes::default(); paths.len()],
        }
    }

    /// `path` の 2 つの版の、前後 3 行の差分（見出しの関数名は `path` の属性の規則で）。
    fn path_diff(
        &self,
        path: &str,
        old: Arc<Vec<u8>>,
        new: Arc<Vec<u8>>,
        context: u32,
        open: Option<&[diff::GapOpen]>,
        whitespace: diff::Whitespace,
    ) -> FileDiff {
        let attrs = self.diff_attributes(&[path]);
        let funcname = crate::funcname::FuncName::new(attrs[0].funcname.as_ref());
        let mut diff = diff::file_diff_folded(old, new, context, open, &funcname, whitespace);
        diff.generated = attrs[0].generated;
        diff
    }

    /// 取った差分 `d` を、`whitespace` の空白を無視して取り直す（前後 3 行）。
    fn rediff(
        d: FileDiff,
        attrs: &amonhen_model::DiffAttributes,
        whitespace: diff::Whitespace,
    ) -> FileDiff {
        if d.binary {
            return d;
        }
        let funcname = crate::funcname::FuncName::new(attrs.funcname.as_ref());
        let mut out = diff::file_diff_ws(d.old, d.new, 3, &funcname, whitespace);
        out.generated = d.generated;
        out
    }

    fn change_diff(
        &self,
        change: &FileChange,
        attrs: &amonhen_model::DiffAttributes,
        whitespace: diff::Whitespace,
    ) -> Result<FileDiff> {
        let side = |id: &Option<Oid>| -> Result<Arc<Vec<u8>>> {
            match id {
                None => Ok(Arc::default()),
                // サブモジュールは git と同じく、指すコミットを 1 行の文字列にして比べる。
                Some(id) if change.submodule => {
                    Ok(Arc::new(format!("Subproject commit {id}\n").into_bytes()))
                }
                Some(id) => self.backend.blob(id),
            }
        };
        let funcname = crate::funcname::FuncName::new(attrs.funcname.as_ref());
        let mut diff = diff::file_diff_ws(
            side(&change.old_id)?,
            side(&change.new_id)?,
            3,
            &funcname,
            whitespace,
        );
        diff.generated = attrs.generated;
        Ok(diff)
    }

    /// 最後に読んだ作業ツリーと index の状態（まだ読んでいなければ読む）。
    pub fn last_status(&self) -> Result<Arc<StatusSnapshot>> {
        match self.status.load_full() {
            Some(s) => Ok(s),
            None => self.load_status(),
        }
    }

    /// 作業ツリーと index の状態を読み直す。前回と同じなら前回のものを返す。
    pub fn load_status(&self) -> Result<Arc<StatusSnapshot>> {
        let status = self.backend.status()?;
        if let Some(current) = self.status.load_full()
            && current.status == status
        {
            return Ok(current);
        }
        let snapshot = Arc::new(StatusSnapshot {
            generation: self.generation.fetch_add(1, Ordering::Relaxed) + 1,
            status,
        });
        self.status.store(Some(snapshot.clone()));
        Ok(snapshot)
    }

    /// Working Copy の 1 ファイルの差分。`staged` なら HEAD と index、そうでなければ index と作業ツリー。
    pub fn working_diff(
        &self,
        entry: &StatusEntry,
        staged: bool,
        profile: &FrontendProfile,
    ) -> Result<WorkingDiff> {
        self.working_diff_ws(entry, staged, diff::Whitespace::Exact, profile)
    }

    /// `working_diff` の、`whitespace` の空白を無視して行を比べるもの。行ごとの stage・取り消しには使えない。
    pub fn working_diff_ws(
        &self,
        entry: &StatusEntry,
        staged: bool,
        whitespace: diff::Whitespace,
        profile: &FrontendProfile,
    ) -> Result<WorkingDiff> {
        self.working_diff_context(entry, staged, 3, None, whitespace, profile)
    }

    /// `working_diff_ws` の、前後 `context` 行のもの（`u32::MAX` ならファイル全体。Working Copy の「ファイル全体を
    /// 表示」）。`open` があれば、変更のない所を開いたり閉じたりできる形にする（`diff::file_diff_folded`）。
    pub fn working_diff_context(
        &self,
        entry: &StatusEntry,
        staged: bool,
        context: u32,
        open: Option<&[diff::GapOpen]>,
        whitespace: diff::Whitespace,
        profile: &FrontendProfile,
    ) -> Result<WorkingDiff> {
        let blob = |id: &Option<Oid>| -> Result<Arc<Vec<u8>>> {
            match id {
                Some(id) if entry.submodule => {
                    Ok(Arc::new(format!("Subproject commit {id}\n").into_bytes()))
                }
                Some(id) => self.backend.blob(id),
                None => Ok(Arc::default()),
            }
        };
        let (old, new, line_endings) = if staged {
            (blob(&entry.head_id)?, blob(&entry.index_id)?, None)
        } else {
            let worktree = match entry.worktree {
                b'D' => Arc::default(),
                _ if entry.submodule || entry.is_directory() => Arc::default(),
                _ => self.backend.worktree_file(&entry.path)?,
            };
            let index = blob(&entry.index_id)?;
            let line_endings = self.line_endings(entry, &index)?;
            (index, worktree, line_endings)
        };
        let file = self.path_diff(&entry.path, old, new, context, open, whitespace);
        let view = DiffView::new(&file, profile).with_path(&entry.path);
        Ok(WorkingDiff {
            entry: entry.clone(),
            staged,
            combined: None,
            file,
            view,
            line_endings,
        })
    }

    /// 作業ツリーのファイルの改行（`git ls-files --eol` と同じ見方）。差分は git に入れる形どうしで比べるので、
    /// 改行の変換や混ざった改行は差分に出ない。サブモジュール・ディレクトリ・消したファイルでは None。
    fn line_endings(&self, entry: &StatusEntry, index: &[u8]) -> Result<Option<LineEndings>> {
        if entry.submodule || entry.is_directory() || entry.worktree == b'D' {
            return Ok(None);
        }
        let Some(raw) = self
            .backend
            .files()
            .read(amonhen_model::Root::Workdir, &entry.path)?
        else {
            return Ok(None);
        };
        let checkout = if index.is_empty() {
            Eol::None
        } else {
            Eol::of(&self.backend.to_worktree_form(&entry.path, index)?)
        };
        let mut line_endings = LineEndings {
            index: Eol::of(index),
            worktree: Eol::of(&raw),
            checkout,
            rule: String::new(),
        };
        // 変換の名前は、見せるときだけ引く（SSH 先では 1 往復かかる）。
        if line_endings.notable() {
            line_endings.rule = self.backend.line_ending_rule(&entry.path)?;
        }
        Ok(Some(line_endings))
    }

    /// Working Copy の 1 ファイルの、HEAD と作業ツリーの差分。変更の行ごとに、index に入っているか
    /// （次のコミットに含めるか）を `DiffRow::STAGED` で示す。index がその形で表せないとき・サブモジュール・
    /// ディレクトリ・バイナリ・コンフリクトでは None（FE は stage 済みと作業ツリーの差分を分けて見せる）。
    pub fn working_diff_combined(
        &self,
        entry: &StatusEntry,
        profile: &FrontendProfile,
    ) -> Result<Option<WorkingDiff>> {
        self.working_diff_combined_context(entry, 3, None, profile)
    }

    /// `working_diff_combined` の、前後 `context` 行のもの（`u32::MAX` ならファイル全体）。`open` は
    /// `working_diff_context` と同じ。
    pub fn working_diff_combined_context(
        &self,
        entry: &StatusEntry,
        context: u32,
        open: Option<&[diff::GapOpen]>,
        profile: &FrontendProfile,
    ) -> Result<Option<WorkingDiff>> {
        if entry.submodule
            || entry.is_directory()
            || entry.kind == amonhen_model::StatusKind::Unmerged
        {
            return Ok(None);
        }
        let blob = |id: &Option<Oid>| -> Result<Arc<Vec<u8>>> {
            match id {
                Some(id) => self.backend.blob(id),
                None => Ok(Arc::default()),
            }
        };
        let head = blob(&entry.head_id)?;
        let index = blob(&entry.index_id)?;
        // index で消したファイル（`git rm`、`git rm --cached`）は、追跡の上では作業ツリーにもない（残っていれば
        // 別の未追跡のファイルとして出る）。
        let worktree = if entry.worktree == b'D' || entry.index == b'D' {
            Arc::default()
        } else {
            self.backend.worktree_file(&entry.path)?
        };
        let file = self.path_diff(
            &entry.path,
            head,
            worktree,
            context,
            open,
            diff::Whitespace::Exact,
        );
        let Some(staged) = diff::staged_lines(&file, &index) else {
            return Ok(None);
        };
        let line_endings = self.line_endings(entry, &index)?;
        let mut view = DiffView::new(&file, profile).with_path(&entry.path);
        for (row, &on) in view.rows.iter_mut().zip(&staged) {
            if on {
                row.flags |= DiffRow::STAGED;
            }
        }
        Ok(Some(WorkingDiff {
            entry: entry.clone(),
            staged: false,
            combined: Some(staged),
            file,
            view,
            line_endings,
        }))
    }

    /// `working_diff_combined` の差分の `rows` 行目の変更を、index に入れる（`stage`）・外す。ほかの行はそのまま。
    /// すべて入れるなら `git add`、すべて外すなら `git reset` と同じにする（新しいファイル・消したファイルも
    /// 正しく扱うため）。
    pub fn set_rows_staged(&self, diff: &WorkingDiff, rows: &[usize], stage: bool) -> Result<()> {
        Self::exact_lines(diff)?;
        let Some(current) = &diff.combined else {
            return Err(tr!("Not a diff between HEAD and the working tree").into());
        };
        let state = |r: usize| if rows.contains(&r) { stage } else { current[r] };
        let changes: Vec<usize> = (0..diff.file.lines.len())
            .filter(|&r| matches!(diff.file.lines[r].kind, DiffRow::ADDED | DiffRow::REMOVED))
            .collect();
        let path = diff.entry.path.as_str();
        if changes.iter().all(|&r| state(r)) {
            return self.backend.stage(&[path]);
        }
        if !changes.iter().any(|&r| state(r)) {
            return self.backend.unstage(&[path]);
        }
        let content = diff::apply_selection(&diff.file, state);
        let mode = match diff.entry.index_mode {
            0 => 0o100644,
            mode => mode,
        };
        self.backend.set_index_content(path, mode, &content)
    }

    /// 空白を無視した差分の行は中身をそのまま表していないので、行ごとの stage・取り消しを断る。
    fn exact_lines(diff: &WorkingDiff) -> Result<()> {
        if diff.file.whitespace != diff::Whitespace::Exact {
            return Err(tr!("Can’t stage or discard lines while whitespace is ignored").into());
        }
        Ok(())
    }

    pub fn stage(&self, paths: &[&str]) -> Result<()> {
        self.backend.stage(paths)
    }

    pub fn unstage(&self, paths: &[&str]) -> Result<()> {
        self.backend.unstage(paths)
    }

    /// `diff` の `rows` 行目の変更だけを stage する（stage 済みの差分なら unstage する）。
    pub fn stage_rows(&self, diff: &WorkingDiff, rows: &[usize]) -> Result<()> {
        Self::exact_lines(diff)?;
        let selected = |r: usize| rows.contains(&r);
        let content = if diff.staged {
            // index から選んだ変更を取り除く = HEAD に選ばなかった変更だけを反映する。
            diff::apply_selection(&diff.file, |r| !selected(r))
        } else {
            diff::apply_selection(&diff.file, selected)
        };
        let mode = match diff.entry.index_mode {
            0 => 0o100644,
            mode => mode,
        };
        self.backend
            .set_index_content(&diff.entry.path, mode, &content)
    }

    /// コミットする（Undo できる。index と作業ツリーはそのままでブランチだけ戻る）。
    pub fn commit(&self, message: &str, amend: bool) -> Result<()> {
        // 手元の共有の daemon につないでいれば、daemon のコアでコミットし、Undo の記録もそこで書く。
        if self.delegate_done(&crate::delegate::Request::Commit {
            message: message.to_owned(),
            amend,
        })? {
            return Ok(());
        }
        let label = if amend { "Amend commit" } else { "Commit" };
        let ops = self.backend.operations()?;
        self.undo_log()?.record(
            ops,
            label,
            &[],
            true,
            || self.backend.commit(message, amend),
            |_| false,
        )
    }

    /// コンフリクトのある作業ツリーのファイルを、FE 向けの行にする。
    pub fn conflict_view(&self, path: &str, profile: &FrontendProfile) -> Result<DiffView> {
        Ok(crate::conflict::view(self.backend.worktree_file(path)?, profile).with_path(path))
    }

    /// `diff` の `rows` 行目の変更を作業ツリーから取り除く（Undo できる）。stage していない差分にだけ使える。
    pub fn discard_rows(&self, diff: &WorkingDiff, rows: &[usize]) -> Result<()> {
        Self::exact_lines(diff)?;
        let staged_row = diff
            .combined
            .as_ref()
            .is_some_and(|c| rows.iter().any(|&r| c[r]));
        if diff.staged || staged_row {
            return Err(tr!("Can’t discard staged changes (unstage them first)").into());
        }
        // 作業ツリーの内容を、選ばなかった変更だけを index に当てたものにする = 選んだ行を戻す。
        // 差分は git に入れる形（改行の変換をかけたもの）なので、作業ツリーの形で組み立てる。
        let path = diff.entry.path.clone();
        let worktree = self
            .backend
            .files()
            .read(amonhen_model::Root::Workdir, &path)?
            .unwrap_or_default();
        let index_worktree = self.backend.to_worktree_form(&path, &diff.file.old)?;
        let content = diff::discard_selection(
            &diff.file,
            |r| rows.contains(&r),
            &worktree,
            &index_worktree,
        )
        .ok_or_else(|| {
            tr!(
                "Can’t discard lines in {path}: its working tree form doesn’t match what git stores line by line",
                path = path
            )
        })?;
        if self.delegate_done(&crate::delegate::Request::RestoreFile {
            path: path.clone(),
            content: content.clone(),
        })? {
            return Ok(());
        }
        self.restore_file(&path, &content)
    }

    /// 作業ツリーの `path` を `content` にし、Undo できるように記録する（変更を捨てる）。
    fn restore_file(&self, path: &str, content: &[u8]) -> Result<()> {
        let path = path.to_owned();
        let ops = self.backend.operations()?;
        let files = self.backend.files();
        self.undo_log()?
            .record_files(ops, &format!("Discard lines in {path}"), &[&path], || {
                files.write(amonhen_model::Root::Workdir, &path, content)
            })
    }

    /// commit-graph を最新にする。なければ全体を書き出して true を、あれば後から増えたコミットだけを
    /// 書き足して false を返す（増えていなければ git は何も書かない）。開いたときと fetch の後に呼ぶ。
    /// リポジトリの `.git` に書き込むので、利用者が設定で選んだときだけ呼ぶ。大きなリポジトリでは
    /// 全体の書き出しに数十秒〜数分かかるので、裏のスレッドで呼ぶこと。git maintenance に登録してあれば、
    /// 毎時そちらが書くので、何もせずに false を返す。
    pub fn update_commit_graph(&self) -> Result<bool> {
        let registered = self.backend.operations()?.repository_form();
        if registered.is_ok_and(|form| form.maintenance) {
            return Ok(false);
        }
        let missing = !self.backend.has_commit_graph()?;
        self.backend.write_commit_graph(!missing)?;
        Ok(missing)
    }

    /// `snapshot` の `start` 行から `count` 行分の、FE 向けの列。
    pub fn history_chunk(
        &self,
        snapshot: &HistorySnapshot,
        start: u32,
        count: u32,
        profile: &FrontendProfile,
    ) -> Result<HistoryChunk> {
        let ids = snapshot.graph.ids();
        let start = (start as usize).min(ids.len());
        let end = start.saturating_add(count as usize).min(ids.len());
        let texts = self.backend.commit_summaries(&ids[start..end])?;
        let mailmap = self.mailmap();
        Ok(HistoryChunk::new(
            start as u32,
            &texts,
            profile,
            mailmap.as_deref(),
        ))
    }

    /// 名前とメールを置き換える mailmap。`log.mailmap` が false か、mailmap がなければ `None`。読むのはリポジトリの
    /// ある側（daemon 越しなら daemon・SSH 先の `.mailmap` と設定）。
    pub fn mailmap(&self) -> Option<Arc<amonhen_model::Mailmap>> {
        self.backend.mailmap().ok().filter(|m| m.is_active())
    }

    /// mailmap と `log.mailmap` の指紋。FE は、リポジトリが変わったときにこれが変わっていたら、作者名を出し直す
    /// （History のキャッシュは作り直さない）。
    pub fn mailmap_fingerprint(&self) -> u64 {
        self.backend.mailmap().map_or(0, |m| m.fingerprint())
    }

    /// コミットの件名・作者・日時（CLI の log など、FE 向けの形にしないで使うとき）。
    pub fn commit_texts(&self, ids: &[Oid]) -> Result<Vec<amonhen_model::CommitText>> {
        self.backend.commit_summaries(ids)
    }

    /// 走っている検索をやめる。
    pub fn cancel_search(&self) {
        self.search_generation.fetch_add(1, Ordering::Relaxed);
    }

    /// `query`（`crate::query` の構文）に合うコミットの行（昇順）。件名・作者・ID はコミットを読みながら
    /// 行を分けて並列に、パス・内容は git に問い合わせて探し、行の集合を組み合わせる。新しい検索を始めるか
    /// `cancel_search` すると、走っている検索は `Err` で終わる。走っているあいだ、そこまでに分かった行は
    /// `search_partial` で読める。
    pub fn search_history(&self, snapshot: &HistorySnapshot, query: &str) -> Result<Vec<u32>> {
        let generation = self.search_generation.fetch_add(1, Ordering::Relaxed) + 1;
        let cancelled = || self.search_generation.load(Ordering::Relaxed) != generation;
        *self.search_partial.lock().unwrap() = (generation, Vec::new(), 0.0);
        self.search_history_streaming(snapshot, query, &cancelled, &|rows, done| {
            let mut partial = self.search_partial.lock().unwrap();
            if partial.0 == generation {
                *partial = (generation, rows.to_vec(), done);
            }
        })
    }

    /// 走っている `search_history` の、そこまでに分かった行（昇順。最後の答えの一部）と、探し終えた割合（0〜1。
    /// 内容の条件がなければ 0 のまま）。
    pub fn search_partial(&self) -> (Vec<u32>, f32) {
        let partial = self.search_partial.lock().unwrap();
        if partial.0 == self.search_generation.load(Ordering::Relaxed) {
            (partial.1.clone(), partial.2)
        } else {
            (Vec::new(), 0.0)
        }
    }

    /// `contents_to_fetch` を、検索と同じく `cancel_search`（と新しい検索）でやめられるように数える（大きな履歴で、
    /// 中身がほとんど手元にあると、数え終えるまで履歴をすべて辿る）。
    pub fn count_contents_to_fetch(
        &self,
        snapshot: &HistorySnapshot,
        query: &str,
    ) -> Result<Option<ContentsNeed>> {
        let generation = self.search_generation.fetch_add(1, Ordering::Relaxed) + 1;
        let cancelled = || self.search_generation.load(Ordering::Relaxed) != generation;
        self.contents_to_fetch(snapshot, query, &cancelled)
    }

    /// `search_history` と同じだが、ほかの検索とは関係なく、`cancelled` が true になったときだけやめる（共有の
    /// daemon のコアを、つないでいる相手ごとの検索で使うとき）。
    pub fn search_history_until(
        &self,
        snapshot: &HistorySnapshot,
        query: &str,
        cancelled: &(dyn Fn() -> bool + Sync),
    ) -> Result<Vec<u32>> {
        self.search_history_streaming(snapshot, query, cancelled, &|_, _| {})
    }

    /// partial clone で、`query` の内容の条件（`contents:`）を探す前に取る、手元にない中身。取るものがなければ
    /// `None`。上限（`CONTENTS_FETCH_LIMIT`）を超えたら数えるのをやめる。数えたものは覚えておき、続けて同じ
    /// 問い合わせを探すときは数え直さない。
    pub fn contents_to_fetch(
        &self,
        snapshot: &HistorySnapshot,
        query: &str,
        cancelled: &(dyn Fn() -> bool + Sync),
    ) -> Result<Option<ContentsNeed>> {
        let Some(expr) = crate::query::parse(query)? else {
            return Ok(None);
        };
        let scopes: Vec<_> = log_scopes(&expr)?.into_iter().flatten().collect();
        if scopes.is_empty() {
            return Ok(None);
        }
        let found = self.missing_contents(snapshot, &scopes, cancelled)?;
        Ok(
            (!found.ids.is_empty() || found.more).then_some(ContentsNeed {
                count: found.ids.len(),
                more: found.more,
            }),
        )
    }

    /// `scopes` の内容の検索に要る、手元にない中身（上限まで）。
    fn missing_contents(
        &self,
        snapshot: &HistorySnapshot,
        scopes: &[amonhen_model::LogScope],
        cancelled: &(dyn Fn() -> bool + Sync),
    ) -> Result<ContentsToFetch> {
        let mut scopes = scopes.to_vec();
        scopes.dedup();
        if let Some((tips, counted, found)) = &*self.contents_counted.lock().unwrap()
            && *tips == snapshot.tips
            && *counted == scopes
        {
            return Ok(found.clone());
        }
        let mut all = ContentsToFetch::default();
        let mut seen = amonhen_model::OidSet::default();
        for scope in &scopes {
            let left = self.contents_limit - all.ids.len();
            let found = self
                .backend
                .contents_to_fetch(&snapshot.tips, scope, left, cancelled)?;
            all.ids
                .extend(found.ids.into_iter().filter(|id| seen.insert(*id)));
            if found.more {
                all.more = true;
                break;
            }
        }
        *self.contents_counted.lock().unwrap() = Some((snapshot.tips.clone(), scopes, all.clone()));
        Ok(all)
    }

    /// `search_history_until` と同じだが、内容の条件はコミットを区切って新しい方から探し、区切るごとに、そこまでに
    /// 分かった行（昇順）と探し終えた割合（0〜1）を `progress` に渡す（大きな履歴を内容で探すと数分かかる）。
    /// 条件は AND と OR だけなので、分かった行は最後の答えの一部になる（増えることはあっても減らない）。
    /// partial clone では、先に要る中身をまとめて取る。上限（`CONTENTS_FETCH_LIMIT`）を超えるならエラー。
    pub fn search_history_streaming(
        &self,
        snapshot: &HistorySnapshot,
        query: &str,
        cancelled: &(dyn Fn() -> bool + Sync),
        progress: &(dyn Fn(&[u32], f32) + Sync),
    ) -> Result<Vec<u32>> {
        use crate::query::Field;
        let Some(expr) = crate::query::parse(query)? else {
            return Ok(Vec::new());
        };
        let rows = snapshot.graph.len();
        let terms = expr.terms();
        let scopes = log_scopes(&expr)?;
        // 葉の条件ごとの、合う行の集合（ビット列）。日時の条件は、行の日時で決まる。
        let mut sets: Vec<Option<RowSet>> = vec![None; terms.len()];
        for (i, term) in terms.iter().enumerate() {
            if term.field.is_date() {
                let at = parse_date(&term.value)?;
                sets[i] = Some(rows_in_time(snapshot, |t| {
                    if term.field == Field::After {
                        t >= at
                    } else {
                        t <= at
                    }
                }));
            }
        }
        let wanted: Vec<_> = scopes.iter().flatten().cloned().collect();
        if !wanted.is_empty() {
            let found = self.missing_contents(snapshot, &wanted, cancelled)?;
            if found.more {
                return Err(too_many_contents(self.contents_limit).into());
            }
            if !found.ids.is_empty() {
                self.backend.prefetch_blobs(&found.ids)?;
                *self.contents_counted.lock().unwrap() = None;
            }
            if cancelled() {
                return Err(amonhen_model::i18n::cancelled().into());
            }
        }
        let textual: Vec<usize> = (0..terms.len())
            .filter(|&i| terms[i].field.is_textual())
            .collect();
        let ops = self.backend.operations()?;
        // 途中の答え: 分かった集合（まだのものは空とみなす）と、内容の条件ごとの探し終えた割合。
        let partial = Mutex::new((sets.clone(), vec![0.0f32; terms.len()]));
        let contents_terms = scopes.iter().flatten().count().max(1) as f32;
        let publish = || {
            let (mut sets, done) = {
                let partial = partial.lock().unwrap();
                (
                    partial.0.clone(),
                    partial.1.iter().sum::<f32>() / contents_terms,
                )
            };
            let mut next = 0;
            progress(&combine(&expr, &mut sets, &mut next, rows).rows(), done);
        };
        // パス・内容の問い合わせ（git）は、件名・作者を読む走査と同時に進める。分けたスレッドでも、共有の daemon
        // なら要求した FE の環境と言語で git を動かす。
        let carried = &amonhen_model::process::carry();
        let (scanned, queried) = std::thread::scope(|scope| {
            let queries: Vec<_> = terms
                .iter()
                .enumerate()
                .filter(|(_, t)| !t.field.is_textual() && !t.field.is_date())
                .map(|(i, term)| {
                    let cancelled = &cancelled;
                    let (partial, publish) = (&partial, &publish);
                    let contents = scopes[i].clone();
                    let handle = scope.spawn(move || {
                        carried.run(|| match &contents {
                            Some(within) => self.search_contents(
                                snapshot,
                                &term.value,
                                within,
                                cancelled,
                                &mut |set, done| {
                                    {
                                        let mut p = partial.lock().unwrap();
                                        p.0[i] = Some(set.clone());
                                        p.1[i] = done;
                                    }
                                    publish();
                                },
                            ),
                            None => {
                                let ids = ops.log_matching(
                                    &snapshot.tips,
                                    Some(&term.value),
                                    None,
                                    cancelled,
                                )?;
                                let set = rows_of(snapshot, &ids);
                                partial.lock().unwrap().0[i] = Some(set.clone());
                                Ok(set)
                            }
                        })
                    });
                    (i, handle)
                })
                .collect();
            let scanned = if textual.is_empty() {
                Ok(Vec::new())
            } else {
                let textual_terms: Vec<_> = textual.iter().map(|&i| terms[i]).collect();
                self.scan_texts(snapshot, &textual_terms, &cancelled)
            };
            if let Ok(found) = &scanned {
                let mut p = partial.lock().unwrap();
                for (i, set) in textual.iter().zip(found) {
                    p.0[*i] = Some(set.clone());
                }
            }
            let queried: Vec<_> = queries
                .into_iter()
                .map(|(i, handle)| {
                    let set = handle
                        .join()
                        .unwrap_or_else(|_| Err(tr!("Search failed unexpectedly").into()));
                    (i, set)
                })
                .collect();
            (scanned, queried)
        });
        for (i, set) in textual.iter().zip(scanned?) {
            sets[*i] = Some(set);
        }
        for (i, set) in queried {
            sets[i] = Some(set?);
        }
        if cancelled() {
            return Err(amonhen_model::i18n::cancelled().into());
        }
        let mut next = 0;
        let result = combine(&expr, &mut sets, &mut next, rows);
        Ok(result.rows())
    }

    /// 内容の条件 1 つを、`within` のコミットを区切って新しい方から探す。区切るごとに、そこまでの集合と探し終えた
    /// 割合を `found` に渡す。
    fn search_contents(
        &self,
        snapshot: &HistorySnapshot,
        contents: &str,
        within: &amonhen_model::LogScope,
        cancelled: &(dyn Fn() -> bool + Sync),
        found: &mut dyn FnMut(&RowSet, f32),
    ) -> Result<RowSet> {
        let ops = self.backend.operations()?;
        let rows = snapshot.graph.len();
        // パスで絞るなら、先にそのパスを変えたコミットを git に挙げさせる（パスだけなら差分の中身を読まないので速い）。
        let mut candidates: Vec<u32> = if within.paths.is_empty() {
            (0..rows as u32).collect()
        } else {
            let mut ids = Vec::new();
            for path in &within.paths {
                ids.extend(ops.log_matching(&snapshot.tips, Some(path), None, cancelled)?);
            }
            rows_of(snapshot, &ids).rows()
        };
        let times = snapshot.graph.commit_times();
        candidates.retain(|&row| {
            let t = times[row as usize];
            within.after.is_none_or(|a| t >= a) && within.before.is_none_or(|b| t <= b)
        });
        let ids = snapshot.graph.ids();
        let mut set = RowSet::new(rows);
        let total = candidates.len().max(1) as f32;
        let (mut at, mut size) = (0, 2_000);
        while at < candidates.len() {
            let chunk = &candidates[at..(at + size).min(candidates.len())];
            let commits: Vec<Oid> = chunk.iter().map(|&row| ids[row as usize]).collect();
            let started = std::time::Instant::now();
            for id in ops.log_matching_commits(&commits, &within.paths, contents, cancelled)? {
                if let Some(row) = snapshot.row_of(&id) {
                    set.insert(row as usize);
                }
            }
            at += chunk.len();
            found(&set, at as f32 / total);
            // 1 回が 2〜8 秒になるよう区切りを変える。大きなリポジトリでは git を起こすたびに 0.1 秒ほどかかる
            // （linux の 1 年分を 2,000 個ずつ探すと、区切らないときより 3 割遅い）。最初の答えは小さな区切りで早く出す。
            let took = started.elapsed();
            if took < std::time::Duration::from_secs(2) {
                size = (size * 2).min(200_000);
            } else if took > std::time::Duration::from_secs(8) {
                size = (size / 2).max(500);
            }
        }
        Ok(set)
    }

    /// 件名・作者・ID の条件を、コミットを読みながら行を分けて並列に調べる。
    fn scan_texts(
        &self,
        snapshot: &HistorySnapshot,
        terms: &[&crate::query::Term],
        cancelled: &(dyn Fn() -> bool + Sync),
    ) -> Result<Vec<RowSet>> {
        use crate::query::Field;
        use amonhen_model::search::{TextField, TextTerm};
        let terms: Vec<TextTerm> = terms
            .iter()
            .map(|t| {
                let field = match t.field {
                    Field::Author => TextField::Author,
                    Field::Subject => TextField::Subject,
                    Field::Commit => TextField::Commit,
                    Field::Committer => TextField::Committer,
                    Field::Message => TextField::Message,
                    _ => TextField::Any,
                };
                TextTerm::new(field, &t.value)
            })
            .collect();
        let rows = snapshot.graph.len();
        let mailmap = self.mailmap();
        // daemon 越しなら daemon の側で探してもらい、合ったコミットの ID を行に直す。
        if let Some(found) =
            self.backend
                .search_texts(&snapshot.tips, &terms, mailmap.as_deref(), cancelled)?
        {
            return Ok(found
                .iter()
                .map(|ids| {
                    let mut set = RowSet::new(rows);
                    for id in ids {
                        if let Some(row) = snapshot.row_of(id) {
                            set.insert(row as usize);
                        }
                    }
                    set
                })
                .collect());
        }
        let words = self.texts.search(
            snapshot.graph.ids(),
            &terms,
            mailmap.as_deref(),
            &|batch| self.backend.commit_texts(batch),
            cancelled,
        )?;
        Ok(words.into_iter().map(|words| RowSet { words }).collect())
    }
}

/// `ids` のうち History にあるコミットの行。
fn rows_of(snapshot: &HistorySnapshot, ids: &[Oid]) -> RowSet {
    let mut set = RowSet::new(snapshot.graph.len());
    for id in ids {
        if let Some(row) = snapshot.row_of(id) {
            set.insert(row as usize);
        }
    }
    set
}

/// コミットの日時が `keep` に合う行。
fn rows_in_time(snapshot: &HistorySnapshot, keep: impl Fn(i64) -> bool) -> RowSet {
    let mut set = RowSet::new(snapshot.graph.len());
    for (row, &t) in snapshot.graph.commit_times().iter().enumerate() {
        if keep(t) {
            set.insert(row);
        }
    }
    set
}

/// `after:`・`before:` の値（日付、`1 year ago` のような相対の日時など、git が読むおもな形）を秒に。
fn parse_date(value: &str) -> Result<i64> {
    gix_date::parse(value, Some(gix_date::ZonedDateTime::now()))
        .map(|t| t.seconds)
        .map_err(|_| tr!("Can’t read the date “{date}”", date = value).into())
}

/// 葉の条件ごとの、内容の条件を探す範囲（git に渡す形。内容の条件でなければ `None`）。日時の条件が重なれば
/// いちばん狭いもの。
fn log_scopes(expr: &crate::query::Expr) -> Result<Vec<Option<amonhen_model::LogScope>>> {
    expr.contents_scopes()
        .into_iter()
        .map(|scope| {
            scope
                .map(|s| -> Result<_> {
                    let dates = |values: &[String]| -> Result<Vec<i64>> {
                        values.iter().map(|v| parse_date(v)).collect()
                    };
                    Ok(amonhen_model::LogScope {
                        paths: s.paths,
                        after: dates(&s.after)?.into_iter().max(),
                        before: dates(&s.before)?.into_iter().min(),
                    })
                })
                .transpose()
        })
        .collect()
}

fn too_many_contents(limit: usize) -> String {
    tr!(
        "This search needs more than {limit} file contents that aren’t fetched yet. Narrow it with path:, after: or before:, or fetch all contents in Repository Settings.",
        limit = limit
    )
}

/// 行の集合（行番号のビット列）。
#[derive(Clone, Debug)]
struct RowSet {
    words: Vec<u64>,
}

impl RowSet {
    fn new(rows: usize) -> Self {
        Self {
            words: vec![0; rows.div_ceil(64)],
        }
    }

    fn insert(&mut self, row: usize) {
        self.words[row / 64] |= 1 << (row % 64);
    }

    fn rows(&self) -> Vec<u32> {
        let mut out = Vec::new();
        for (i, &w) in self.words.iter().enumerate() {
            let mut w = w;
            while w != 0 {
                out.push((i * 64 + w.trailing_zeros() as usize) as u32);
                w &= w - 1;
            }
        }
        out
    }
}

/// 葉の集合（`terms()` の順）を、式に従って組み合わせる。
fn combine(
    expr: &crate::query::Expr,
    sets: &mut [Option<RowSet>],
    next: &mut usize,
    rows: usize,
) -> RowSet {
    use crate::query::Expr;
    match expr {
        Expr::Term(_) => {
            let set = sets[*next].take().unwrap_or_else(|| RowSet::new(rows));
            *next += 1;
            set
        }
        Expr::And(all) | Expr::Or(all) => {
            let is_and = matches!(expr, Expr::And(_));
            let mut acc: Option<RowSet> = None;
            for e in all {
                let set = combine(e, sets, next, rows);
                acc = Some(match acc {
                    None => set,
                    Some(mut a) => {
                        for (x, y) in a.words.iter_mut().zip(&set.words) {
                            if is_and { *x &= y } else { *x |= y }
                        }
                        a
                    }
                });
            }
            acc.unwrap_or_else(|| RowSet::new(rows))
        }
    }
}

#[cfg(test)]
#[allow(clippy::disallowed_methods)] // テストの git などはそのまま起動する
mod tests {
    use super::*;
    use amonhen_backend_gix::GixBackend;
    use std::process::Command;

    fn git(dir: &std::path::Path, args: &[&str]) {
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
        // テスト用のリポジトリは、CI の環境（利用者名がない・Windows の autocrlf）や、利用者の global の設定（コミットの
        // 署名。テストするコードの git は global を読むので、並べて走らせると gpg が失敗することがある）に左右されないようにする。
        if args.first() == Some(&"init") {
            for (key, value) in [
                ("user.name", "a"),
                ("user.email", "a@example.com"),
                ("core.autocrlf", "false"),
                ("commit.gpgsign", "false"),
                ("tag.gpgsign", "false"),
            ] {
                git(dir, &["config", key, value]);
            }
        }
    }

    #[test]
    fn shows_the_cached_history_first_and_skips_work_when_nothing_changed() {
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path().join("repo");
        std::fs::create_dir(&dir).unwrap();
        git(&dir, &["init", "-q"]);
        git(&dir, &["symbolic-ref", "HEAD", "refs/heads/main"]);
        git(&dir, &["commit", "--allow-empty", "-q", "-m", "first"]);
        let cache = tmp.path().join("cache/history");

        let repo = Repository::with_cache(GixBackend::open(&dir).unwrap(), cache.clone());
        assert!(repo.load_cached_history().is_none());
        let loaded = repo.load_history().unwrap();
        // 書き込みはまとめるので、すぐには書かない。閉じるときに書く。
        assert!(!cache.exists());
        drop(repo);
        assert!(cache.exists());

        // 次の起動。キャッシュの History は、上の方だけレイアウトしてすぐ見せる（この大きさなら全体）。
        let repo = Repository::with_cache(GixBackend::open(&dir).unwrap(), cache.clone());
        let cached = repo.load_cached_history().unwrap();
        assert_eq!(cached.graph, loaded.graph);
        let same = repo.load_history().unwrap();
        assert!(
            Arc::ptr_eq(&same, &cached),
            "変わっていなければ作り直さない"
        );

        git(&dir, &["commit", "--allow-empty", "-q", "-m", "second"]);
        let updated = repo.load_history().unwrap();
        assert_eq!((updated.generation, updated.graph.len()), (2, 2));
        repo.flush_cache().unwrap();
        let repo = Repository::with_cache(GixBackend::open(&dir).unwrap(), cache.clone());
        assert_eq!(repo.load_cached_history().unwrap().graph.len(), 2);

        // 作り直すと、前回のものを引き継がずに作り、キャッシュも書き直す。
        let cached = repo.load_history().unwrap();
        std::fs::write(cache.join("state"), b"broken").unwrap();
        let rebuilt = repo.rebuild_history().unwrap();
        assert!(!Arc::ptr_eq(&rebuilt, &cached));
        assert_eq!(rebuilt.graph, cached.graph);
        assert!(rebuilt.generation > cached.generation);
        repo.flush_cache().unwrap();
        let repo = Repository::with_cache(GixBackend::open(&dir).unwrap(), cache);
        assert_eq!(repo.load_cached_history().unwrap().graph.len(), 2);
    }

    #[test]
    fn hunk_headers_name_the_function_as_git_does_and_generated_files_are_marked() {
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path().join("repo");
        std::fs::create_dir(&dir).unwrap();
        git(&dir, &["init", "-q"]);
        git(
            &dir,
            &["config", "diff.py.xfuncname", "^[ \t]*(def [a-z_]+)"],
        );
        git(
            &dir,
            &["config", "diff.basic.funcname", "^\\(sub [a-z]*\\)"],
        );
        std::fs::write(
            dir.join(".gitattributes"),
            "*.py diff=py\n*.pl diff=basic\ngen/** linguist-generated\nCargo.lock -linguist-generated\n",
        )
        .unwrap();
        let body = |change: &str| {
            let mut lines: Vec<String> = (1..=30).map(|i| format!("    x{i} = {i}")).collect();
            lines[20] = format!("    x21 = {change}");
            lines.join("\n") + "\n"
        };
        let files = |change: &str| {
            [
                (
                    "a.py",
                    format!("class A:\n  def run_it(self):\n{}", body(change)),
                ),
                ("b.pl", format!("sub hello {{\n{}", body(change))),
                ("c.rs", format!("fn main() {{\n{}", body(change))),
                ("gen/out.js", format!("var a;\n{}", body(change))),
                ("Cargo.lock", format!("v\n{}", body(change))),
            ]
        };
        std::fs::create_dir(dir.join("gen")).unwrap();
        for (name, text) in files("1") {
            std::fs::write(dir.join(name), text).unwrap();
        }
        git(&dir, &["add", "-A"]);
        git(&dir, &["commit", "-q", "-m", "first"]);
        for (name, text) in files("2") {
            std::fs::write(dir.join(name), text).unwrap();
        }
        git(&dir, &["commit", "-qam", "second"]);

        let out = Command::new("git")
            .args(["diff", "HEAD~", "HEAD"])
            .current_dir(&dir)
            .env("GIT_CONFIG_GLOBAL", "/dev/null")
            .env("GIT_CONFIG_NOSYSTEM", "1")
            .output()
            .unwrap();
        let expected: Vec<String> = String::from_utf8(out.stdout)
            .unwrap()
            .lines()
            .filter(|l| l.starts_with("@@"))
            .map(str::to_owned)
            .collect();

        let repo = Repository::with_cache(GixBackend::open(&dir).unwrap(), tmp.path().join("c"));
        let head = repo.backend.head().unwrap().unwrap();
        let mut changes = repo.commit_changes(&head).unwrap();
        changes.sort_by(|a, b| a.path.cmp(&b.path));
        let stacked = repo.stacked_diff(&changes).unwrap();
        let headers: Vec<String> = stacked
            .files
            .iter()
            .map(|(_, d)| d.headers.clone())
            .collect();
        // git の出力もパスの順（Cargo.lock, a.py, b.pl, c.rs, gen/out.js）。
        assert_eq!(headers, expected);
        assert!(expected[1].ends_with("@@ def run_it"), "{expected:?}");
        assert!(expected[2].ends_with("@@ sub hello"), "{expected:?}");
        assert!(expected[3].ends_with("@@ fn main() {"), "{expected:?}");
        let generated: Vec<Option<bool>> = stacked.files.iter().map(|(_, d)| d.generated).collect();
        assert_eq!(generated, [Some(false), None, None, None, Some(true)]);
    }

    #[test]
    fn a_commit_with_many_files_loads_each_diff_when_opened() {
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path().join("repo");
        std::fs::create_dir(&dir).unwrap();
        git(&dir, &["init", "-q"]);
        let count = Repository::STACK_EAGER + 1;
        for i in 0..count {
            std::fs::write(dir.join(format!("f{i:03}.txt")), "a\n").unwrap();
        }
        git(&dir, &["add", "-A"]);
        git(&dir, &["commit", "-q", "-m", "first"]);
        for i in 0..count {
            std::fs::write(dir.join(format!("f{i:03}.txt")), "b\n").unwrap();
        }
        git(&dir, &["commit", "-qam", "second"]);
        let repo = Repository::with_cache(GixBackend::open(&dir).unwrap(), tmp.path().join("c"));
        let head = repo.backend.head().unwrap().unwrap();
        let changes = repo.commit_changes(&head).unwrap();
        let mut stacked = repo.stacked_diff(&changes).unwrap();
        assert!(stacked.files.iter().all(|(_, d)| d.pending.is_some()));
        let view = stacked.view(&[], &FrontendProfile::MACOS);
        assert_eq!(view.rows.len(), count);
        assert!(view.rows[0].flags & DiffRow::PENDING != 0);
        repo.set_stacked_context(&mut stacked, 0, 3).unwrap();
        let (_, first) = &stacked.files[0];
        assert!(first.pending.is_none());
        assert_eq!((first.added, first.removed), (1, 1));
        let view = stacked.view(&[], &FrontendProfile::MACOS);
        assert_eq!(view.rows.len(), count + 3);
        assert_eq!(view.rows[0].flags & DiffRow::PENDING, 0);

        // 残りはまとめて取る（「差分をすべて開く」）。もう取ったファイル 0 は写さない。
        let all: Vec<usize> = (0..count).collect();
        let (files, pending, whitespace) = stacked.pending(&all);
        assert_eq!(files, (1..count).collect::<Vec<_>>());
        let got = Mutex::new(Vec::new());
        repo.pending_diffs_each(&pending, whitespace, &|| false, &|i, d| {
            got.lock().unwrap().push((files[i], d));
        })
        .unwrap();
        let mut got = got.into_inner().unwrap();
        got.sort_by_key(|(i, _)| *i);
        assert_eq!(got.len(), count - 1);
        // 取っている間に 1 つを別に取っても、入れるときはそのまま。
        repo.set_stacked_context(&mut stacked, 1, 3).unwrap();
        let (filled, diffs): (Vec<usize>, Vec<FileDiff>) = got.into_iter().unzip();
        stacked.fill(&filled, diffs);
        assert!(stacked.files.iter().all(|(_, d)| d.pending.is_none()));
        assert!(
            stacked
                .files
                .iter()
                .all(|(_, d)| (d.added, d.removed) == (1, 1))
        );
        let view = stacked.view(&[], &FrontendProfile::MACOS);
        assert_eq!(view.rows.len(), count * 4);
    }

    #[test]
    fn pending_diffs_stop_when_cancelled() {
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path().join("repo");
        std::fs::create_dir(&dir).unwrap();
        git(&dir, &["init", "-q"]);
        let count = 40;
        for i in 0..count {
            std::fs::write(dir.join(format!("f{i:03}.txt")), "a\n").unwrap();
        }
        git(&dir, &["add", "-A"]);
        git(&dir, &["commit", "-q", "-m", "first"]);
        for i in 0..count {
            std::fs::write(dir.join(format!("f{i:03}.txt")), "b\n").unwrap();
        }
        git(&dir, &["commit", "-qam", "second"]);
        let repo = Repository::with_cache(GixBackend::open(&dir).unwrap(), tmp.path().join("c"));
        let head = repo.backend.head().unwrap().unwrap();
        let changes = repo.commit_changes(&head).unwrap();
        // 3 つ目が届いたら取り消す。走っているスレッドの分のほかは取らない。
        let got = std::sync::atomic::AtomicUsize::new(0);
        let result = repo.pending_diffs_each(
            &changes,
            diff::Whitespace::Exact,
            &|| got.load(Ordering::Relaxed) >= 3,
            &|_, _| {
                got.fetch_add(1, Ordering::Relaxed);
            },
        );
        assert!(result.is_err());
        assert!(got.load(Ordering::Relaxed) < count, "{got:?}");
    }

    #[test]
    fn stacked_context_grows_per_file_and_tree_file_lists_the_whole_text() {
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path().join("repo");
        std::fs::create_dir(&dir).unwrap();
        git(&dir, &["init", "-q"]);
        let body = |change: &str| {
            let mut lines: Vec<String> = (1..=30).map(|i| format!("x{i}")).collect();
            lines[14] = change.to_owned();
            lines.join("\n") + "\n"
        };
        std::fs::write(dir.join("a.txt"), body("old")).unwrap();
        std::fs::write(dir.join("same.txt"), "one\ntwo\n").unwrap();
        git(&dir, &["add", "-A"]);
        git(&dir, &["commit", "-q", "-m", "first"]);
        std::fs::write(dir.join("a.txt"), body("new")).unwrap();
        git(&dir, &["commit", "-qam", "second"]);

        let repo = Repository::with_cache(GixBackend::open(&dir).unwrap(), tmp.path().join("c"));
        let head = repo.backend.head().unwrap().unwrap();
        let changes = repo.commit_changes(&head).unwrap();
        let mut stacked = repo.stacked_diff(&changes).unwrap();
        // 前後 3 行: 見出しと 3 + 2 + 3 行。
        assert_eq!(stacked.files[0].1.lines.len(), 9);
        repo.set_stacked_context(&mut stacked, 0, 10).unwrap();
        assert_eq!(stacked.files[0].1.lines.len(), 1 + 10 + 2 + 10);
        repo.set_stacked_context(&mut stacked, 0, u32::MAX).unwrap();
        assert_eq!(stacked.files[0].1.lines.len(), 1 + 29 + 2);
        assert_eq!(stacked.files[0].1.headers, "@@ -1,30 +1,30 @@");

        let profile = FrontendProfile::MACOS;
        let view = repo.tree_file(&head, "same.txt", &profile).unwrap();
        assert_eq!(view.rows.len(), 2);
        assert!(view.rows.iter().all(|r| r.kind == DiffRow::CONTEXT));
        assert_eq!((view.rows[1].old_no, view.rows[1].new_no), (2, 2));
        assert!(repo.tree_file(&head, "missing.txt", &profile).is_err());
    }

    #[test]
    fn a_stacked_diff_keeps_ignoring_whitespace_when_its_context_grows() {
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path().join("repo");
        std::fs::create_dir(&dir).unwrap();
        git(&dir, &["init", "-q"]);
        std::fs::write(dir.join("a.txt"), "a\nb\nc\n").unwrap();
        git(&dir, &["add", "-A"]);
        git(&dir, &["commit", "-q", "-m", "first"]);
        std::fs::write(dir.join("a.txt"), "  a\nb\nC\n").unwrap();
        git(&dir, &["commit", "-qam", "second"]);

        let repo = Repository::with_cache(GixBackend::open(&dir).unwrap(), tmp.path().join("c"));
        let head = repo.backend.head().unwrap().unwrap();
        let changes = repo.commit_changes(&head).unwrap();
        let exact = repo.stacked_diff(&changes).unwrap();
        assert_eq!((exact.files[0].1.added, exact.files[0].1.removed), (2, 2));
        let mut stacked = repo
            .stacked_diff_ws(&changes, diff::Whitespace::All)
            .unwrap();
        assert_eq!(
            (stacked.files[0].1.added, stacked.files[0].1.removed),
            (1, 1)
        );
        repo.set_stacked_context(&mut stacked, 0, u32::MAX).unwrap();
        let d = &stacked.files[0].1;
        assert_eq!(d.whitespace, diff::Whitespace::All);
        assert_eq!((d.added, d.removed), (1, 1));
        // 空白だけ違う行は、変更後の形の変わっていない行。
        assert_eq!(d.text(&d.lines[1]), b"  a");
    }

    #[test]
    fn searches_subjects_authors_and_commit_ids() {
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path();
        git(dir, &["init", "-q"]);
        git(dir, &["symbolic-ref", "HEAD", "refs/heads/main"]);
        for message in ["Add Parser", "fix typo", "parse more", "release"] {
            git(dir, &["commit", "--allow-empty", "-q", "-m", message]);
        }
        let repo =
            Repository::with_cache(GixBackend::open(dir).unwrap(), tmp.path().join("cache.bin"));
        let history = repo.load_history().unwrap();
        // 新しい順: release, parse more, fix typo, Add Parser。
        assert_eq!(repo.search_history(&history, "PARSE").unwrap(), [1, 3]);
        assert_eq!(
            repo.search_history(&history, "  ").unwrap(),
            Vec::<u32>::new()
        );
        // 作者名（テストでは "a"）。
        assert_eq!(repo.search_history(&history, "a").unwrap().len(), 4);
        let id = history.graph.ids()[2].to_string();
        assert_eq!(repo.search_history(&history, &id[..7]).unwrap(), [2]);
        assert_eq!(
            repo.search_history(&history, &format!("commit:{}", &id[..7]))
                .unwrap(),
            [2]
        );
        // 構文: AND・OR・括弧・接頭辞。
        assert_eq!(repo.search_history(&history, "parse more").unwrap(), [1]);
        assert_eq!(
            repo.search_history(&history, "typo or release").unwrap(),
            [0, 2]
        );
        assert_eq!(
            repo.search_history(&history, "subject:parse (add or more)")
                .unwrap(),
            [1, 3]
        );
        assert_eq!(
            repo.search_history(&history, "author:nobody").unwrap(),
            Vec::<u32>::new()
        );
        assert!(repo.search_history(&history, "(unclosed").is_err());
    }

    #[test]
    fn searches_author_emails_committers_and_whole_messages() {
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path();
        git(dir, &["init", "-q"]);
        git(dir, &["symbolic-ref", "HEAD", "refs/heads/main"]);
        git(dir, &["commit", "--allow-empty", "-q", "-m", "first"]);
        let body = "Reported-by: Eve <eve@example.net>";
        git(
            dir,
            &["commit", "--allow-empty", "-q", "-m", "second", "-m", body],
        );
        let repo =
            Repository::with_cache(GixBackend::open(dir).unwrap(), tmp.path().join("cache.bin"));
        let history = repo.load_history().unwrap();
        // 作者・コミッターはテストでは "a <a@example.com>"。
        let search = |q: &str| repo.search_history(&history, q).unwrap();
        assert_eq!(search("author:a@example.com"), [0, 1]);
        assert_eq!(search("committer:a@example.com"), [0, 1]);
        assert_eq!(search("committer:nobody"), Vec::<u32>::new());
        assert_eq!(search("message:\"reported-by: eve\""), [0]);
        assert_eq!(search("subject:reported-by"), Vec::<u32>::new());
        assert_eq!(search("message:first or committer:nobody"), [1]);
    }

    #[test]
    fn searches_paths_and_contents_through_git() {
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path();
        git(dir, &["init", "-q"]);
        git(dir, &["symbolic-ref", "HEAD", "refs/heads/main"]);
        std::fs::create_dir(dir.join("src")).unwrap();
        std::fs::write(dir.join("src/a.rs"), "fn a() {}\n").unwrap();
        git(dir, &["add", "."]);
        git(dir, &["commit", "-q", "-m", "add a"]);
        std::fs::write(dir.join("README"), "spin_lock(x)\n").unwrap();
        git(dir, &["add", "."]);
        git(dir, &["commit", "-q", "-m", "readme"]);
        std::fs::write(dir.join("src/a.rs"), "fn a() { spin_lock(y); }\n").unwrap();
        git(dir, &["commit", "-q", "-am", "lock in a"]);
        let repo =
            Repository::with_cache(GixBackend::open(dir).unwrap(), tmp.path().join("cache.bin"));
        let history = repo.load_history().unwrap();
        // 新しい順: lock in a, readme, add a。
        assert_eq!(repo.search_history(&history, "path:src").unwrap(), [0, 2]);
        // 正規表現の記号もそのままの文字として探す。
        assert_eq!(
            repo.search_history(&history, r#"contents:"spin_lock(""#)
                .unwrap(),
            [0, 1]
        );
        assert_eq!(
            repo.search_history(&history, r#"path:src contents:"spin_lock(""#)
                .unwrap(),
            [0]
        );
        assert_eq!(
            repo.search_history(&history, "path:README or subject:add")
                .unwrap(),
            [1, 2]
        );
    }

    #[test]
    fn searches_contents_within_paths_and_dates() {
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path();
        git(dir, &["init", "-q"]);
        git(dir, &["symbolic-ref", "HEAD", "refs/heads/main"]);
        std::fs::create_dir(dir.join("src")).unwrap();
        // `after:`・`before:` が見るコミットの日時（committer）は、環境変数でしか決められない。
        let commit = |message: &str, date: &str| {
            git(dir, &["add", "."]);
            let date = format!("{date}T12:00:00Z");
            let ok = Command::new("git")
                .args(["commit", "-q", "-m", message])
                .current_dir(dir)
                .env("GIT_CONFIG_GLOBAL", "/dev/null")
                .env("GIT_CONFIG_NOSYSTEM", "1")
                .env("GIT_AUTHOR_DATE", &date)
                .env("GIT_COMMITTER_DATE", &date)
                .status()
                .unwrap()
                .success();
            assert!(ok);
        };
        std::fs::write(dir.join("src/a.rs"), "lock()\n").unwrap();
        commit("a", "2020-01-01");
        std::fs::write(dir.join("README"), "lock()\n").unwrap();
        commit("readme", "2021-01-01");
        std::fs::write(dir.join("src/a.rs"), "lock(); unlock()\n").unwrap();
        std::fs::write(dir.join("README"), "only_in_readme\n").unwrap();
        commit("both", "2022-01-01");
        let repo =
            Repository::with_cache(GixBackend::open(dir).unwrap(), tmp.path().join("cache.bin"));
        let history = repo.load_history().unwrap();
        let search = |q: &str| repo.search_history(&history, q).unwrap();
        // 新しい順: both, readme, a。
        assert_eq!(search("contents:lock"), [0, 1, 2]);
        assert_eq!(search("path:src contents:lock"), [0, 2]);
        // パスと一緒なら、そのパスの差分だけを探す（both は README に足しているが src にはない）。
        assert_eq!(search("contents:only_in_readme"), [0]);
        assert!(search("path:src contents:only_in_readme").is_empty());
        assert_eq!(search("contents:lock after:2020-06-01"), [0, 1]);
        assert_eq!(search("contents:lock before:2021-06-01"), [1, 2]);
        assert_eq!(search("since:2021-06-01"), [0]);
        assert!(search(r#"after:"1 day ago""#).is_empty());
        assert!(repo.search_history(&history, "after:someday").is_err());

        // 区切って探すあいだ、分かった分を渡す。最後に渡す行は答えと同じ。
        let seen = Mutex::new(Vec::new());
        let rows = repo
            .search_history_streaming(&history, "contents:lock", &|| false, &|rows, done| {
                seen.lock().unwrap().push((rows.to_vec(), done));
            })
            .unwrap();
        let seen = seen.into_inner().unwrap();
        assert_eq!(seen.last().unwrap(), &(rows, 1.0));
    }

    #[test]
    fn fetches_the_contents_a_search_needs_unless_there_are_too_many() {
        let tmp = tempfile::tempdir().unwrap();
        let src = tmp.path().join("src");
        std::fs::create_dir(&src).unwrap();
        git(&src, &["init", "-q"]);
        git(&src, &["symbolic-ref", "HEAD", "refs/heads/main"]);
        for text in ["one", "two", "three"] {
            std::fs::write(src.join("a.txt"), format!("a {text}\n")).unwrap();
            std::fs::write(src.join("b.txt"), format!("b {text}\n")).unwrap();
            git(&src, &["add", "."]);
            git(&src, &["commit", "-q", "-m", text]);
        }
        git(&src, &["rm", "-q", "a.txt", "b.txt"]);
        git(&src, &["commit", "-q", "-m", "remove"]);
        git(&src, &["config", "uploadpack.allowFilter", "true"]);
        git(&src, &["config", "uploadpack.allowAnySHA1InWant", "true"]);
        let path = src.to_str().unwrap().replace('\\', "/");
        let url = if path.starts_with('/') {
            format!("file://{path}")
        } else {
            format!("file:///{path}")
        };
        git(
            tmp.path(),
            &["clone", "-q", "--filter=blob:none", &url, "partial"],
        );
        let dir = tmp.path().join("partial");
        let mut repo = Repository::with_cache(
            GixBackend::open(&dir).unwrap(),
            tmp.path().join("cache.bin"),
        );
        repo.contents_limit = 4;
        let history = repo.load_history().unwrap();
        let need = |q: &str| repo.contents_to_fetch(&history, q, &|| false).unwrap();
        // a と b の 3 つの版。上限を超えたら数えるのをやめる。
        assert_eq!(need("subject:two"), None);
        assert_eq!(
            need("contents:two path:b.txt"),
            Some(ContentsNeed {
                count: 3,
                more: false
            })
        );
        assert_eq!(
            need("contents:two"),
            Some(ContentsNeed {
                count: 4,
                more: true
            })
        );
        let error = repo.search_history(&history, "contents:two").unwrap_err();
        assert!(error.to_string().contains("more than 4"), "{error}");
        // 上限までなら、まとめて取ってから探す。
        assert_eq!(
            repo.search_history(&history, "contents:two path:b.txt")
                .unwrap(),
            [1, 2]
        );
        assert_eq!(need("contents:two path:b.txt"), None);
    }

    #[test]
    fn leaves_missing_contents_unfetched_until_asked() {
        let tmp = tempfile::tempdir().unwrap();
        let src = tmp.path().join("src");
        std::fs::create_dir(&src).unwrap();
        git(&src, &["init", "-q"]);
        git(&src, &["symbolic-ref", "HEAD", "refs/heads/main"]);
        for text in ["one", "two", "three"] {
            std::fs::write(src.join("a.txt"), format!("a {text}\n")).unwrap();
            std::fs::write(src.join("b.txt"), format!("b {text}\n")).unwrap();
            git(&src, &["add", "."]);
            git(&src, &["commit", "-q", "-m", text]);
        }
        git(&src, &["config", "uploadpack.allowFilter", "true"]);
        git(&src, &["config", "uploadpack.allowAnySHA1InWant", "true"]);
        let path = src.to_str().unwrap().replace('\\', "/");
        let url = if path.starts_with('/') {
            format!("file://{path}")
        } else {
            format!("file:///{path}")
        };
        git(
            tmp.path(),
            &["clone", "-q", "--filter=blob:none", &url, "partial"],
        );
        let dir = tmp.path().join("partial");
        let repo = Repository::new(GixBackend::open(&dir).unwrap());
        let resolve = |rev: &str| {
            let out = Command::new("git")
                .args(["rev-parse", rev])
                .current_dir(&dir)
                .output()
                .unwrap();
            Oid::from_hex(String::from_utf8_lossy(&out.stdout).trim()).unwrap()
        };
        // 取り出した HEAD（three）のほかは、中身が手元にない。
        let two = resolve("HEAD~1");
        let changes = repo.commit_changes(&two).unwrap();
        let ids: Vec<Oid> = changes
            .iter()
            .flat_map(|c| [c.old_id, c.new_id])
            .flatten()
            .collect();
        let absent = || repo.backend.missing_blobs(&ids).unwrap().len();
        assert_eq!(absent(), 4);

        // 差分は取りに行かず、ファイルに印を付ける。
        let mut stacked = repo.stacked_diff(&changes).unwrap();
        assert_eq!(stacked.missing_files(), 2);
        assert_eq!(stacked.missing_ids().len(), 4);
        let view = stacked.view(&[false, false], &FrontendProfile::MACOS);
        let headers: Vec<_> = view
            .rows
            .iter()
            .filter(|r| r.kind == DiffRow::FILE)
            .collect();
        assert_eq!(headers.len(), 2);
        assert!(headers.iter().all(|r| r.flags & DiffRow::MISSING != 0));
        // ファイルの中身を読む画面も、取りに行かずに断る。
        let error = repo.file_at(&two, "a.txt").unwrap_err();
        let missing = amonhen_model::MissingContents::of(&*error).unwrap();
        assert_eq!(missing.ids.len(), 1);
        let json: serde_json::Value = serde_json::from_str(&repo.run_json(&format!(
            r#"{{"op":"markdownBlocks","oid":"{two}","path":"a.txt"}}"#
        )))
        .unwrap();
        assert_eq!(json["errorKind"], "missingContents", "{json}");
        assert_eq!(json["info"]["missing"].as_array().unwrap().len(), 1);
        // 見せる前に、何が足りないかを数えられる（変わったファイルは前後の版）。
        assert_eq!(repo.file_missing(&two, "a.txt").unwrap().len(), 2);
        // HEAD でも変わったファイルなら、1 つ前の版が手元にない。
        let head = resolve("HEAD");
        assert_eq!(repo.file_missing(&head, "a.txt").unwrap().len(), 1);
        assert_eq!(absent(), 4);

        // ほかの画面で 1 つのファイルの中身を取ったら、取り直すとそのファイルだけ印が消える（取りには行かない）。
        let mut again = repo.stacked_diff(&changes).unwrap();
        repo.fetch_contents(&repo.file_missing(&two, "a.txt").unwrap())
            .unwrap();
        assert_eq!(absent(), 2);
        repo.refresh_stacked_missing(&mut again).unwrap();
        assert_eq!(again.missing_files(), 1);
        assert_eq!(absent(), 2);

        // 頼まれたら取って、差分を取り直す。
        repo.fetch_stacked_missing(&mut stacked).unwrap();
        assert_eq!(stacked.missing_files(), 0);
        assert!(
            stacked
                .files
                .iter()
                .all(|(_, d)| d.added == 1 && d.removed == 1)
        );
        assert_eq!(absent(), 0);
        assert_eq!(&**repo.file_at(&two, "a.txt").unwrap(), b"a two\n");
    }

    #[test]
    fn lists_a_renamed_and_edited_file_whose_contents_arent_here() {
        let tmp = tempfile::tempdir().unwrap();
        let src = tmp.path().join("src");
        std::fs::create_dir(&src).unwrap();
        git(&src, &["init", "-q"]);
        git(&src, &["symbolic-ref", "HEAD", "refs/heads/main"]);
        let lines: String = (1..=40).map(|i| format!("line {i}\n")).collect();
        std::fs::write(src.join("old.txt"), &lines).unwrap();
        git(&src, &["add", "."]);
        git(&src, &["commit", "-q", "-m", "one"]);
        git(&src, &["mv", "old.txt", "new.txt"]);
        std::fs::write(src.join("new.txt"), format!("{lines}one more\n")).unwrap();
        git(&src, &["add", "."]);
        git(&src, &["commit", "-q", "-m", "rename"]);
        std::fs::write(src.join("new.txt"), format!("{lines}changed\n")).unwrap();
        git(&src, &["add", "."]);
        git(&src, &["commit", "-q", "-m", "three"]);
        git(&src, &["config", "uploadpack.allowFilter", "true"]);
        git(&src, &["config", "uploadpack.allowAnySHA1InWant", "true"]);
        let path = src.to_str().unwrap().replace('\\', "/");
        let url = if path.starts_with('/') {
            format!("file://{path}")
        } else {
            format!("file:///{path}")
        };
        git(
            tmp.path(),
            &["clone", "-q", "--filter=blob:none", &url, "partial"],
        );
        let dir = tmp.path().join("partial");
        let repo = Repository::new(GixBackend::open(&dir).unwrap());
        let out = Command::new("git")
            .args(["rev-parse", "HEAD~1"])
            .current_dir(&dir)
            .output()
            .unwrap();
        let rename = Oid::from_hex(String::from_utf8_lossy(&out.stdout).trim()).unwrap();
        // 名前の変更を似ている度合いで見つけるのに要る中身がなくても、一覧は出る（取りには行かない）。
        let changes = repo.commit_changes(&rename).unwrap();
        let mut paths: Vec<_> = changes.iter().map(|c| c.path.as_str()).collect();
        paths.sort_unstable();
        assert_eq!(paths, ["new.txt", "old.txt"]);
        let stacked = repo.stacked_diff(&changes).unwrap();
        assert_eq!(stacked.missing_files(), 2);
    }

    #[test]
    fn rebuilds_history_when_a_shallow_clone_gets_deeper() {
        let tmp = tempfile::tempdir().unwrap();
        let src = tmp.path().join("src");
        std::fs::create_dir(&src).unwrap();
        git(&src, &["init", "-q"]);
        git(&src, &["symbolic-ref", "HEAD", "refs/heads/main"]);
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
        let dir = tmp.path().join("shallow");
        let cache = tmp.path().join("cache/history");

        let repo = Repository::with_cache(GixBackend::open(&dir).unwrap(), cache.clone());
        let history = repo.load_history().unwrap();
        assert_eq!(history.graph.len(), 1);
        assert_eq!(history.boundary_rows(), [0]);
        // 起点（ブランチ）は変わらないが、境界のコミットに親ができる。
        git(&dir, &["fetch", "-q", "--deepen", "1"]);
        assert_eq!(repo.load_history().unwrap().graph.len(), 2);

        // アプリを閉じているあいだに深くしても、次の起動で作り直す（キャッシュは先に見せてよい）。
        git(&dir, &["fetch", "-q", "--unshallow"]);
        drop(repo);
        let repo = Repository::with_cache(GixBackend::open(&dir).unwrap(), cache);
        assert_eq!(repo.load_cached_history().unwrap().graph.len(), 2);
        let history = repo.load_history().unwrap();
        assert_eq!(history.graph.len(), 3);
        assert!(history.shallow.is_empty());
        assert!(history.boundary_rows().is_empty());
    }

    #[test]
    fn reads_only_new_commits_and_drops_deleted_branches() {
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path();
        git(dir, &["init", "-q"]);
        git(dir, &["symbolic-ref", "HEAD", "refs/heads/main"]);
        git(dir, &["commit", "--allow-empty", "-q", "-m", "root"]);
        git(dir, &["switch", "-q", "-c", "topic"]);
        git(dir, &["commit", "--allow-empty", "-q", "-m", "topic"]);
        git(dir, &["switch", "-q", "main"]);
        let repo = Repository::new(GixBackend::open(dir).unwrap());
        assert_eq!(repo.load_history().unwrap().graph.len(), 2);

        git(dir, &["commit", "--allow-empty", "-q", "-m", "main 1"]);
        git(
            dir,
            &["merge", "-q", "--no-ff", "-m", "merge topic", "topic"],
        );
        git(dir, &["branch", "-q", "-D", "topic"]);
        git(dir, &["switch", "-q", "-c", "gone"]);
        git(dir, &["commit", "--allow-empty", "-q", "-m", "gone"]);
        git(dir, &["switch", "-q", "main"]);
        git(dir, &["branch", "-q", "-D", "gone"]);
        let incremental = repo.load_history().unwrap();
        let full = GixBackend::open(dir)
            .unwrap()
            .commit_graph(&incremental.tips)
            .unwrap();

        // 同じコミットと親子関係（並び順は違ってよい）。
        let edges = |g: &CommitGraph| {
            let mut e: Vec<_> = (0..g.len())
                .map(|r| {
                    (
                        g.ids()[r],
                        g.parents(r)
                            .iter()
                            .map(|&p| g.ids()[p as usize])
                            .collect::<Vec<_>>(),
                    )
                })
                .collect();
            e.sort();
            e
        };
        assert_eq!(incremental.graph.len(), 4);
        assert_eq!(edges(&incremental.graph), edges(&full));
        for r in 0..incremental.graph.len() {
            assert!(incremental.graph.parents(r).iter().all(|&p| p as usize > r));
        }
    }

    #[test]
    fn stages_and_unstages_selected_lines() {
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path();
        git(dir, &["init", "-q"]);
        git(dir, &["symbolic-ref", "HEAD", "refs/heads/main"]);
        std::fs::write(dir.join("a.txt"), "1\n2\n3\n").unwrap();
        git(dir, &["add", "."]);
        git(dir, &["commit", "-q", "-m", "first"]);
        std::fs::write(dir.join("a.txt"), "one\n2\nthree\n").unwrap();

        let repo = Repository::new(GixBackend::open(dir).unwrap());
        let status = repo.load_status().unwrap();
        let entry = &status.status.entries[0];
        let unstaged = repo
            .working_diff(entry, false, &FrontendProfile::MACOS)
            .unwrap();
        // @@, -1, +one, 2, -3, +three
        assert_eq!(unstaged.view.rows.len(), 6);
        repo.stage_rows(&unstaged, &[1, 2]).unwrap();
        let show = |spec: &str| {
            let out = Command::new("git")
                .args(["show", spec])
                .current_dir(dir)
                .output()
                .unwrap();
            String::from_utf8(out.stdout).unwrap()
        };
        assert_eq!(show(":a.txt"), "one\n2\n3\n");

        let status = repo.load_status().unwrap();
        let entry = &status.status.entries[0];
        let staged = repo
            .working_diff(entry, true, &FrontendProfile::MACOS)
            .unwrap();
        repo.stage_rows(&staged, &[1, 2]).unwrap();
        assert_eq!(show(":a.txt"), "1\n2\n3\n");

        repo.stage(&["a.txt"]).unwrap();
        repo.commit("change a", false).unwrap();
        assert!(repo.load_status().unwrap().status.entries.is_empty());
    }

    #[test]
    fn diffs_an_untracked_nested_repository_as_empty() {
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path();
        git(dir, &["init", "-q"]);
        git(dir, &["commit", "-q", "--allow-empty", "-m", "first"]);
        // 追跡していない入れ子のリポジトリは、ディレクトリのまま status に出る。
        let nested = dir.join("vendor/lib");
        std::fs::create_dir_all(&nested).unwrap();
        git(&nested, &["init", "-q"]);
        std::fs::write(nested.join("f.txt"), "x\n").unwrap();

        let repo = Repository::new(GixBackend::open(dir).unwrap());
        let status = repo.load_status().unwrap();
        let entry = &status.status.entries[0];
        assert_eq!(entry.path, "vendor/lib/");
        let diff = repo
            .working_diff(entry, false, &FrontendProfile::MACOS)
            .unwrap();
        assert!(diff.view.rows.is_empty());
        assert!(diff.line_endings.is_none());
        assert!(
            repo.working_diff_combined(entry, &FrontendProfile::MACOS)
                .unwrap()
                .is_none()
        );
    }

    #[test]
    fn marks_and_toggles_staged_lines_in_one_diff() {
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path();
        git(dir, &["init", "-q"]);
        git(dir, &["symbolic-ref", "HEAD", "refs/heads/main"]);
        std::fs::write(dir.join("a.txt"), "1\n2\n3\n").unwrap();
        git(dir, &["add", "."]);
        git(dir, &["commit", "-q", "-m", "first"]);
        // 1 行目の変更だけを stage し、3 行目は作業ツリーにだけある。
        std::fs::write(dir.join("a.txt"), "one\n2\n3\n").unwrap();
        git(dir, &["add", "."]);
        std::fs::write(dir.join("a.txt"), "one\n2\nthree\n").unwrap();
        let show = |spec: &str| {
            let out = Command::new("git")
                .args(["show", spec])
                .current_dir(dir)
                .output()
                .unwrap();
            String::from_utf8(out.stdout).unwrap()
        };
        let repo = Repository::new(GixBackend::open(dir).unwrap());
        let diff = |repo: &Repository| {
            let status = repo.load_status().unwrap();
            repo.working_diff_combined(&status.status.entries[0], &FrontendProfile::MACOS)
                .unwrap()
                .unwrap()
        };
        let staged = |d: &WorkingDiff| {
            d.view
                .rows
                .iter()
                .map(|r| r.flags & DiffRow::STAGED != 0)
                .collect::<Vec<_>>()
        };

        // @@, -1, +one, 2, -3, +three
        let d = diff(&repo);
        assert_eq!(staged(&d), [false, true, true, false, false, false]);
        // 3 行目の変更も入れる。
        repo.set_rows_staged(&d, &[4, 5], true).unwrap();
        assert_eq!(show(":a.txt"), "one\n2\nthree\n");
        // 1 行目の変更を外す。
        let d = diff(&repo);
        assert_eq!(staged(&d), [false, true, true, false, true, true]);
        repo.set_rows_staged(&d, &[1, 2], false).unwrap();
        assert_eq!(show(":a.txt"), "1\n2\nthree\n");
        // stage 済みの行は破棄できない。stage していない行は破棄できる。
        let d = diff(&repo);
        assert!(repo.discard_rows(&d, &[4, 5]).is_err());
        repo.discard_rows(&d, &[1, 2]).unwrap();
        assert_eq!(
            std::fs::read_to_string(dir.join("a.txt")).unwrap(),
            "1\n2\nthree\n"
        );
        // すべて外すと index は HEAD に戻る。差分は @@, 1, 2, -3, +three になっている。
        let d = diff(&repo);
        assert_eq!(staged(&d), [false, false, false, true, true]);
        repo.set_rows_staged(&d, &[3, 4], false).unwrap();
        assert_eq!(show(":a.txt"), "1\n2\n3\n");
    }

    #[test]
    fn falls_back_when_the_index_is_not_part_of_the_worktree_change() {
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path();
        git(dir, &["init", "-q"]);
        git(dir, &["symbolic-ref", "HEAD", "refs/heads/main"]);
        std::fs::write(dir.join("a.txt"), "1\n2\n3\n").unwrap();
        git(dir, &["add", "."]);
        git(dir, &["commit", "-q", "-m", "first"]);
        // index にだけある変更を、作業ツリーで書き戻す。
        std::fs::write(dir.join("a.txt"), "one\n2\n3\n").unwrap();
        git(dir, &["add", "."]);
        std::fs::write(dir.join("a.txt"), "1\n2\n3\nfour\n").unwrap();
        let repo = Repository::new(GixBackend::open(dir).unwrap());
        let status = repo.load_status().unwrap();
        let entry = &status.status.entries[0];
        assert!(
            repo.working_diff_combined(entry, &FrontendProfile::MACOS)
                .unwrap()
                .is_none()
        );
    }

    #[test]
    fn stages_part_of_a_new_file_and_unstages_it_entirely() {
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path();
        git(dir, &["init", "-q"]);
        git(dir, &["symbolic-ref", "HEAD", "refs/heads/main"]);
        std::fs::write(dir.join("a.txt"), "1\n").unwrap();
        git(dir, &["add", "."]);
        git(dir, &["commit", "-q", "-m", "first"]);
        std::fs::write(dir.join("new.txt"), "x\ny\n").unwrap();
        let repo = Repository::new(GixBackend::open(dir).unwrap());
        let diff = |repo: &Repository| {
            let status = repo.load_status().unwrap();
            let entry = status
                .status
                .entries
                .iter()
                .find(|e| e.path == "new.txt")
                .unwrap();
            repo.working_diff_combined(entry, &FrontendProfile::MACOS)
                .unwrap()
                .unwrap()
        };
        // @@, +x, +y
        let d = diff(&repo);
        repo.set_rows_staged(&d, &[1], true).unwrap();
        let out = Command::new("git")
            .args(["show", ":new.txt"])
            .current_dir(dir)
            .output()
            .unwrap();
        assert_eq!(String::from_utf8(out.stdout).unwrap(), "x\n");
        let d = diff(&repo);
        repo.set_rows_staged(&d, &[1], false).unwrap();
        // すべて外すと index から消え、untracked に戻る。
        let status = repo.load_status().unwrap();
        let entry = status
            .status
            .entries
            .iter()
            .find(|e| e.path == "new.txt")
            .unwrap();
        assert!(entry.index_id.is_none());
    }

    #[test]
    fn diffs_a_range_a_pair_or_each_selected_commit() {
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path();
        git(dir, &["init", "-q"]);
        git(dir, &["symbolic-ref", "HEAD", "refs/heads/main"]);
        // 0: c4（a を 4 に）、1: c3（b を足す）、2: c2（a を 2 に）、3: c1（a を作る）
        for (file, text, message) in [
            ("a.txt", "1\n", "c1"),
            ("a.txt", "2\n", "c2"),
            ("b.txt", "b\n", "c3"),
            ("a.txt", "4\n", "c4"),
        ] {
            std::fs::write(dir.join(file), text).unwrap();
            git(dir, &["add", "."]);
            git(dir, &["commit", "-q", "-m", message]);
        }
        let repo = Repository::new(GixBackend::open(dir).unwrap());
        let history = repo.load_history().unwrap();
        let paths =
            |d: &diff::StackedDiff| d.files.iter().map(|(p, _)| p.clone()).collect::<Vec<_>>();

        // 続く c2..c4 は、c1 から c4 までの差分。
        let (selection, stacked) = repo
            .selection_diff(&history, &[2, 0, 1], PairMode::Forward)
            .unwrap();
        assert!(matches!(selection, Selection::Range { count: 3, .. }));
        assert_eq!(paths(&stacked), ["a.txt", "b.txt"]);
        let (_, a) = &stacked.files[0];
        assert_eq!((a.added, a.removed), (1, 1));

        // とびとびの 2 つ（c4 と c2）は、c2 から c4 まで。
        let (selection, stacked) = repo
            .selection_diff(&history, &[0, 2], PairMode::Forward)
            .unwrap();
        assert!(matches!(selection, Selection::Pair { .. }));
        assert_eq!(paths(&stacked), ["a.txt", "b.txt"]);

        // とびとびの 3 つ（c4・c2・c1）は、コミットごとの差分をパス順・古い順に。
        let (selection, stacked) = repo
            .selection_diff(&history, &[0, 2, 3], PairMode::Forward)
            .unwrap();
        assert!(matches!(selection, Selection::Each(ref ids) if ids.len() == 3));
        let names = paths(&stacked);
        assert_eq!(names.len(), 3);
        assert!(names.iter().all(|n| n.starts_with("a.txt — ")));

        // 一致したコミットだけの History（c4・c2・c1）: 隣の行でも c3 が間に隠れていれば続いていない。
        let filtered = repo.history_matching(&history, &[0, 2, 3]);
        let (selection, stacked) = repo
            .selection_diff(&filtered, &[0, 1], PairMode::Forward)
            .unwrap();
        assert!(matches!(selection, Selection::Pair { .. }));
        assert_eq!(paths(&stacked), ["a.txt", "b.txt"]);
        // 本当に続いている c2・c1 は Range で、元は c1 の親（なし）。
        let (selection, _) = repo
            .selection_diff(&filtered, &[1, 2], PairMode::Forward)
            .unwrap();
        assert!(matches!(
            selection,
            Selection::Range {
                base: None,
                count: 2,
                ..
            }
        ));
        // c4 だけの History の c4 の元は、隠れた c3。
        let only = repo.history_matching(&history, &[0]);
        let (selection, stacked) = repo.selection_diff(&only, &[0], PairMode::Forward).unwrap();
        let c3 = history.graph.ids()[1];
        assert!(matches!(selection, Selection::Range { base: Some(b), .. } if b == c3));
        assert_eq!(paths(&stacked), ["a.txt"]);
    }

    #[test]
    fn diffs_a_pair_reversed_or_from_the_merge_base() {
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path();
        git(dir, &["init", "-q"]);
        git(dir, &["symbolic-ref", "HEAD", "refs/heads/main"]);
        std::fs::write(dir.join("a.txt"), "1\n").unwrap();
        git(dir, &["add", "."]);
        git(dir, &["commit", "-q", "-m", "base"]);
        git(dir, &["checkout", "-q", "-b", "topic"]);
        std::fs::write(dir.join("t.txt"), "t\n").unwrap();
        git(dir, &["add", "."]);
        git(dir, &["commit", "-q", "-m", "topic"]);
        git(dir, &["checkout", "-q", "main"]);
        std::fs::write(dir.join("m.txt"), "m\n").unwrap();
        git(dir, &["add", "."]);
        git(dir, &["commit", "-q", "-m", "main"]);
        let repo = Repository::new(GixBackend::open(dir).unwrap());
        let history = repo.load_history().unwrap();
        let row = |subject: &str| {
            let out = Command::new("git")
                .args(["rev-parse", subject])
                .current_dir(dir)
                .output()
                .unwrap();
            let oid = Oid::from_hex(String::from_utf8(out.stdout).unwrap().trim()).unwrap();
            history.row_of(&oid).unwrap()
        };
        let (main, topic) = (row("main"), row("topic"));
        let paths = |mode| {
            let (_, s) = repo.selection_diff(&history, &[main, topic], mode).unwrap();
            s.files
                .iter()
                .map(|(p, d)| (p.clone(), d.added, d.removed))
                .collect::<Vec<_>>()
        };
        // 古いほうから新しいほう: 片方は足し、片方は消す。
        assert_eq!(paths(PairMode::Forward).len(), 2);
        // 向きを入れ替えると、足すと消すが入れ替わる。
        let (f, r) = (paths(PairMode::Forward), paths(PairMode::Reverse));
        assert_eq!(
            f.iter().map(|x| (x.1, x.2)).collect::<Vec<_>>(),
            r.iter().map(|x| (x.2, x.1)).collect::<Vec<_>>()
        );
        // 共通の祖先からは、新しいほうの側の変更だけ。
        let newer = if main < topic { "m.txt" } else { "t.txt" };
        assert_eq!(paths(PairMode::MergeBase), [(newer.to_owned(), 1, 0)]);
        assert_eq!(merge_base(&history.graph, main, topic), Some(row("main~1")));
    }

    #[test]
    fn publishes_a_new_generation_on_every_load() {
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path();
        git(dir, &["init", "-q"]);
        git(dir, &["symbolic-ref", "HEAD", "refs/heads/main"]);
        git(dir, &["commit", "--allow-empty", "-q", "-m", "first"]);

        let repo = Repository::new(GixBackend::open(dir).unwrap());
        assert!(repo.history().is_none());
        let first = repo.load_history().unwrap();
        assert_eq!((first.generation, first.graph.len()), (1, 1));

        git(dir, &["commit", "--allow-empty", "-q", "-m", "second"]);
        let second = repo.load_history().unwrap();
        assert_eq!((second.generation, second.graph.len()), (2, 2));
        // 古いスナップショットは手元にある限り書き換わらない。
        assert_eq!(first.graph.len(), 1);
        assert!(Arc::ptr_eq(&repo.history().unwrap(), &second));

        let chunk = repo
            .history_chunk(&second, 0, 10, &FrontendProfile::MACOS)
            .unwrap();
        assert_eq!(chunk.len(), 2);
        assert_eq!(chunk.bytes(chunk.subjects[0]), b"second");
    }
}
