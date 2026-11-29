//! History の画面: グラフ・ref の札・件名・作者・日付。
//!
//! 行は窓口から範囲ごとに取り、見えている範囲の前後を手元に持つ（`Window`）。スクロールの 1 歩は手元の行だけで
//! 描き、端が近づいたら次の範囲を頼む。1 コミットは必ず 1 行なので、行と画面の位置は引き算で求まる。

use std::borrow::Cow;
use std::collections::{BTreeMap, HashMap, HashSet};

use amonhen_front::Reply;
use amonhen_layout::{Edge, Node};
use amonhen_model::{Oid, tr};
use amonhen_projection::terminal::{Graph, palette};
use ratatui_core::buffer::Buffer;
use ratatui_core::layout::Rect;
use ratatui_core::style::{Color, Modifier, Style};
use serde_json::Value;
use unicode_width::{UnicodeWidthChar, UnicodeWidthStr};

use crate::loader::Request;
use crate::rowcache::RowCache;

/// 署名の検証を、1 度に頼むコミットの数まで。
const SIGNATURE_BATCH: usize = 64;
/// 手元に持つ行は、見えている範囲の前後にこの倍数の画面分（少なくとも `MIN_WINDOW` 行）。
const WINDOW_SCREENS: u32 = 4;
const MIN_WINDOW: u32 = 256;
/// 行のセルを、見えている行の何倍まで持っておくか（少し戻るスクロールでも写せるよう）。
const CACHE_SCREENS: usize = 2;
/// グラフに使う幅は、画面のこの分の 1 まで。
const GRAPH_SHARE: u16 = 3;
/// ホイール 1 目盛りで動く行数。
pub const WHEEL_ROWS: i64 = 3;

const AUTHOR_WIDTH: u16 = 16;
const DATE_WIDTH: u16 = 4;
const ID_WIDTH: u16 = 8;

/// 行に出す項目のビット（アプリの History の Items と同じ値。件名はいつも出す）。
pub const ITEM_REFS: u8 = 1;
pub const ITEM_AUTHOR: u8 = 2;
pub const ITEM_DATE: u8 = 4;
pub const ITEM_ID: u8 = 8;
pub const ITEM_SIGNATURE: u8 = 16;
/// TUI の初め（コミット ID は出さない。幅が足りないことが多い）。
pub const ITEMS_DEFAULT: u8 = ITEM_REFS | ITEM_AUTHOR | ITEM_DATE | ITEM_SIGNATURE;
/// これより狭ければ、作者と日付を出さない。
const NARROW: u16 = 60;

const SELECTED: Color = Color::Indexed(238);
/// ほかの所を操作している間の、選んでいる行。
const SELECTED_UNFOCUSED: Color = Color::Indexed(236);
const DIM: Color = Color::Indexed(244);
/// 印をつけた行（複数選択）。カーソルも重なれば、少し明るく。
const MARKED: Color = Color::Indexed(24);
const MARKED_SELECTED: Color = Color::Indexed(31);

#[derive(Clone, Copy)]
enum LabelKind {
    /// worktree の HEAD（✎ 開いている作業ツリー、⌂ メインの作業ツリー、⑂ 追加した worktree）。
    Worktree,
    Head,
    Branch,
    Remote,
    Tag,
}

struct Label {
    name: String,
    kind: LabelKind,
}

/// 手元に持っている行（`start` から続けて）。
struct Window {
    start: u32,
    nodes: Vec<Node>,
    ids: Vec<Oid>,
    times: Vec<i64>,
    /// 行ごとに、件名と作者の `text` での位置と長さ（u32 × 4）。
    spans: Vec<u32>,
    text: Vec<u8>,
    /// この範囲に重なる線。
    edges: Vec<Edge>,
    /// `edges` の線の、History のすべての線の中での番号（祖先の強調で、光らせる線を引くのに使う）。
    edge_ids: Vec<u32>,
    /// 折りたたんだ History で、行ごとの、取り込んだ側の隠したコミットの数（折りたたんでいなければ空）。
    folded: Vec<u32>,
    /// 行ごとに、署名があれば 0 でない（古いエンジンなら空）。
    signed: Vec<u8>,
}

impl Window {
    fn len(&self) -> u32 {
        self.nodes.len() as u32
    }

    fn end(&self) -> u32 {
        self.start + self.len()
    }

    fn index(&self, row: u32) -> Option<usize> {
        (self.start <= row && row < self.end()).then(|| (row - self.start) as usize)
    }

    fn string(&self, index: usize, field: usize) -> &str {
        let at = index * 4 + field * 2;
        let (start, len) = (self.spans[at] as usize, self.spans[at + 1] as usize);
        std::str::from_utf8(&self.text[start..start + len]).unwrap_or("")
    }
}

/// 印をつけたコミット（History の複数選択）。読み直しても印を残せるよう、ID と、詳細に並べる中身も持つ。
#[derive(Clone, Debug, PartialEq)]
pub struct Marked {
    pub id: Oid,
    pub subject: String,
    pub author: String,
    pub time: i64,
    pub merge: bool,
}

#[derive(Default)]
pub struct History {
    id: Value,
    total: u32,
    /// HEAD のコミットの行。
    head_row: Option<u32>,
    labels: HashMap<Oid, Vec<Label>>,
    /// 行に出す項目（`ITEM_*` のビット。0 なら初めの `ITEMS_DEFAULT`）。
    items: Option<u8>,
    /// refs の worktree の一覧と、それぞれの変更の数（札に出す）。
    worktrees: Value,
    worktree_counts: HashMap<String, u64>,
    /// shallow clone の History（最後の行の下に、取り足す帯を出す）。
    shallow: bool,
    /// shallow clone の境界のコミット（親を取っていない）の行。
    boundary: HashSet<u32>,
    /// 署名を検証したコミットの印（アプリの行の署名の印）。読み直しても覚えている。
    signatures: HashMap<Oid, (char, Color)>,
    /// 検証を頼んで、答えを待っているコミット。
    verifying: Vec<Oid>,
    /// 答えを待っている検証は、結果を捨てる前に頼んだもの（届いたら使わない）。
    stale_verifying: bool,
    window: Option<Window>,
    loading: bool,
    /// 一番上に見えている行。
    top: u32,
    /// 最後に描いたときの `top`。
    drawn_top: u32,
    selected: u32,
    /// 行を出す所の高さ（最後に知らされた大きさ）。
    height: u32,
    incomplete: bool,
    /// 検索に合った行（上から順）。検索していなければ空。
    matches: Vec<u32>,
    /// 動いている検索の、途中の結果を入れた。
    partial: bool,
    /// 祖先を強調しているコミットの行と、その祖先（行ごとに 1 ビット）、線ごとの光らせ始める行（History の
    /// すべての線の並び）。
    lineage: Option<(u32, Vec<u64>, Vec<u32>)>,
    /// 祖先を頼んで、答えを待っている。
    lineage_loading: bool,
    /// 前のフレームで組み立てた行の、グラフより右のセル（ラベル・件名・作者・日付。選択と祖先の色は入れない）。
    /// 中身を決めるのは、幅、グラフの幅、今の時刻、`generation`。
    cache: RowCache<(u16, u16, i64, u64)>,
    /// 行の中身（ラベル・件名の色）が変わるたびに進める。
    generation: u64,
    /// 印をつけた行（複数選択。行の番号 → コミット）。
    marks: BTreeMap<u32, Marked>,
    /// 読み直す前の印（新しい History での行を聞いてから戻す）。
    remap: Vec<Marked>,
}

impl History {
    /// worktree ごとの変更のあるファイルの数（パスごと）。札の名前の後ろに「· 数」を出す（アプリと同じ）。
    pub fn set_worktree_counts(&mut self, counts: &HashMap<String, u64>) {
        if &self.worktree_counts != counts {
            self.worktree_counts = counts.clone();
            self.worktree_labels();
        }
    }

    /// worktree が 2 つ以上あれば、それぞれの HEAD に札（アプリと同じ印。開いているものを先に。変更があれば数も）。
    fn worktree_labels(&mut self) {
        for labels in self.labels.values_mut() {
            labels.retain(|l| !matches!(l.kind, LabelKind::Worktree));
        }
        let worktrees: Vec<Value> = self.worktrees.as_array().cloned().unwrap_or_default();
        if worktrees.len() > 1 {
            let mut ordered = worktrees;
            ordered.sort_by_key(|w| (w["current"] != true, w["main"] != true));
            for w in ordered {
                let (Some(path), Some(head)) = (w["path"].as_str(), w["head"].as_str()) else {
                    continue;
                };
                let Some(oid) = Oid::from_hex(head) else {
                    continue;
                };
                let folder = path.rsplit(['/', '\\']).next().unwrap_or(path);
                let mark = match (w["current"] == true, w["main"] == true) {
                    (true, _) => '✎',
                    (false, true) => '⌂',
                    (false, false) => '⑂',
                };
                let name = match self.worktree_counts.get(path) {
                    Some(&count) if count > 0 => format!("{mark} {folder} · {count}"),
                    _ => format!("{mark} {folder}"),
                };
                self.labels.entry(oid).or_default().push(Label {
                    name,
                    kind: LabelKind::Worktree,
                });
            }
        }
        // worktree の札、今のブランチの順に先頭へ。
        for labels in self.labels.values_mut() {
            labels.sort_by_key(|l| match l.kind {
                LabelKind::Worktree => 0,
                LabelKind::Head => 1,
                _ => 2,
            });
        }
    }

    /// 開いた（か、読み直した）History と ref。
    pub fn opened(&mut self, refs: &Value, history: &Value) {
        self.id = history["history"].clone();
        self.total = history["rows"].as_u64().unwrap_or(0) as u32;
        self.head_row = history["headRow"].as_u64().map(|r| r as u32);
        self.shallow = history["shallow"] == true;
        self.boundary = (history["boundaryRows"].as_array().into_iter().flatten())
            .filter_map(|r| r.as_u64().map(|r| r as u32))
            .collect();
        self.window = None;
        // 行の番号が変わるので、検索の結果は捨てる（検索し直すのは呼ぶ側）。
        self.matches.clear();
        self.lineage = None;
        self.generation += 1;
        self.labels.clear();
        let head = refs["headBranch"].as_str();
        for e in refs["entries"].as_array().into_iter().flatten() {
            let (Some(name), Some(target)) = (e["name"].as_str(), e["target"].as_str()) else {
                continue;
            };
            let kind = match e["kind"].as_str() {
                Some("branch") if Some(name) == head => LabelKind::Head,
                Some("branch") => LabelKind::Branch,
                Some("remote") => LabelKind::Remote,
                Some("tag") => LabelKind::Tag,
                _ => continue,
            };
            if let Some(oid) = Oid::from_hex(target) {
                self.labels.entry(oid).or_default().push(Label {
                    name: name.to_owned(),
                    kind,
                });
            }
        }
        self.worktrees = refs["worktrees"].clone();
        self.worktree_labels();
        self.selected = self.selected.min(self.last());
        self.clamp_top();
        // 印は行の番号が変わるので、新しい History での行を聞いてから戻す（`remapped`）。
        if !self.marks.is_empty() {
            self.remap = std::mem::take(&mut self.marks).into_values().collect();
        }
    }

    /// 読み直す前に印をつけていたコミット（新しい History での行を聞く）。
    pub fn take_remap(&mut self) -> Vec<Marked> {
        std::mem::take(&mut self.remap)
    }

    /// 印をつけていたコミットの、新しい History での行（`take_remap` の順。なくなったものは `None`）。
    pub fn remapped(&mut self, marks: Vec<Marked>, rows: Vec<Option<u32>>) {
        for (mark, row) in marks.into_iter().zip(rows) {
            if let Some(row) = row {
                self.marks.insert(row, mark);
            }
        }
    }

    /// `row` 行目のコミット（届いていなければ `None`）。
    fn marked_at(&self, row: u32) -> Option<Marked> {
        let window = self.window.as_ref()?;
        let i = window.index(row)?;
        Some(Marked {
            id: window.ids[i],
            subject: window.string(i, 0).to_owned(),
            author: window.string(i, 1).to_owned(),
            time: window.times[i],
            merge: window.nodes[i].flags & Node::MERGE != 0,
        })
    }

    /// 選んでいる行の印をつける・外す。
    pub fn toggle_mark(&mut self) -> bool {
        let row = self.selected;
        if self.marks.remove(&row).is_none() {
            let Some(mark) = self.marked_at(row) else {
                return false;
            };
            self.marks.insert(row, mark);
        }
        true
    }

    /// 選んでいる行と、`delta` 行動いた先の行に印をつける（Shift-↑↓。アプリの ⇧-クリックの代わり）。
    pub fn mark_and_move(&mut self, delta: i64) -> bool {
        let marked = self.mark_selected();
        let moved = self.move_selection(delta);
        let marked = marked | (moved && self.mark_selected());
        marked || moved
    }

    /// 選んでいる行に印をつける（ついていなければ）。つけたら true。
    fn mark_selected(&mut self) -> bool {
        let row = self.selected;
        if self.marks.contains_key(&row) {
            return false;
        }
        match self.marked_at(row) {
            Some(mark) => {
                self.marks.insert(row, mark);
                true
            }
            None => false,
        }
    }

    /// 印をすべて外す。外したら true。
    pub fn clear_marks(&mut self) -> bool {
        if self.marks.is_empty() {
            return false;
        }
        self.marks.clear();
        true
    }

    /// 印をつけた行とコミット（上から、つまり新しい順）。
    pub fn marks(&self) -> impl Iterator<Item = (u32, &Marked)> {
        self.marks.iter().map(|(row, mark)| (*row, mark))
    }

    pub fn mark_count(&self) -> usize {
        self.marks.len()
    }

    /// 前のフレームで組み立てた行を捨てる。
    /// 行に出す項目（`ITEM_*` のビット）。
    pub fn items(&self) -> u8 {
        self.items.unwrap_or(ITEMS_DEFAULT)
    }

    /// 行に出す項目を変える（すべての行を描き直す）。
    pub fn set_items(&mut self, items: u8) {
        self.items = Some(items);
        self.generation += 1;
    }

    pub fn forget_drawn(&mut self) {
        self.generation += 1;
    }

    pub fn total(&self) -> u32 {
        self.total
    }

    /// 検索に合った行を入れる。選んでいる行か、その下の最初の行（なければ一番上の行）を選ぶ。
    pub fn set_matches(&mut self, rows: Vec<u32>) {
        self.matches = rows;
        self.generation += 1;
        let at = self.matches.partition_point(|&r| r < self.selected);
        if let Some(&row) = self.matches.get(at).or(self.matches.first()) {
            self.select(row);
        }
    }

    /// 新しい検索を始めた（前の検索で合った行は、答えが届くまで残す）。
    pub fn begin_search(&mut self) {
        self.partial = false;
    }

    /// 動いている検索の、ここまでに合った行を入れる。最初に合った行が届いたときだけ、選ぶ行を動かす（後から
    /// 届く分で、見ている所を動かさない）。
    pub fn set_partial_matches(&mut self, rows: Vec<u32>) {
        if !std::mem::replace(&mut self.partial, true) {
            self.set_matches(rows);
        } else if rows != self.matches {
            self.matches = rows;
            self.generation += 1;
        }
    }

    pub fn clear_matches(&mut self) -> bool {
        let had = !self.matches.is_empty();
        self.matches.clear();
        self.generation += u64::from(had);
        had
    }

    /// 選んでいる行が何番目に合った行か（合った行でなければ `None`）と、合った行の数。
    pub fn match_position(&self) -> (Option<usize>, usize) {
        (
            self.matches
                .binary_search(&self.selected)
                .ok()
                .map(|i| i + 1),
            self.matches.len(),
        )
    }

    /// 次（`forward`）か前の合った行を選ぶ。端では反対の端へ回る。
    pub fn next_match(&mut self, forward: bool) -> bool {
        let row = if forward {
            let at = self.matches.partition_point(|&r| r <= self.selected);
            self.matches.get(at).or(self.matches.first())
        } else {
            let at = self.matches.partition_point(|&r| r < self.selected);
            at.checked_sub(1)
                .and_then(|i| self.matches.get(i))
                .or(self.matches.last())
        };
        row.copied().is_some_and(|row| self.select(row))
    }

    /// 選んでいるコミットの祖先がまだなら、頼む中身（答えを待っている間は、次を頼まない）。
    pub fn lineage_request(&mut self) -> Option<Request> {
        if self.lineage_loading
            || self.total == 0
            || self.id.is_null()
            || self.lineage.as_ref().is_some_and(|l| l.0 == self.selected)
        {
            return None;
        }
        self.lineage_loading = true;
        Some(Request::Lineage {
            history: self.id.clone(),
            row: self.selected,
        })
    }

    /// 祖先が届いた。待つ間に選択が動いていたら捨てる（`lineage_request` が次を頼む）。
    pub fn set_lineage(&mut self, row: u32, bits: Option<(Vec<u64>, Vec<u32>)>) {
        self.lineage_loading = false;
        self.lineage = match bits {
            Some((bits, edge_from)) if row == self.selected => Some((row, bits, edge_from)),
            // 取れなかった行は、頼み直さない。
            None if row == self.selected => Some((row, Vec::new(), Vec::new())),
            _ => self.lineage.take(),
        };
    }

    /// 窓口での History の番号。
    pub fn id(&self) -> &Value {
        &self.id
    }

    /// 選んでいるコミット（その行がまだ届いていなければ `None`）。
    pub fn selected_id(&self) -> Option<Oid> {
        let window = self.window.as_ref()?;
        Some(window.ids[window.index(self.selected)?])
    }

    /// 選んでいるコミットと、それが merge か、その件名（その行がまだ届いていなければ `None`）。
    pub fn selected_commit(&self) -> Option<(Oid, bool, &str)> {
        let window = self.window.as_ref()?;
        let i = window.index(self.selected)?;
        Some((
            window.ids[i],
            window.nodes[i].flags & Node::MERGE != 0,
            window.string(i, 0),
        ))
    }

    pub fn selected(&self) -> u32 {
        self.selected
    }

    /// 最後に描いたフレームに、まだ届いていない行があった。
    pub fn incomplete(&self) -> bool {
        self.incomplete
    }

    /// `down` の向きに、もうスクロールできない。
    pub fn at_end(&self, down: bool) -> bool {
        if down {
            self.top >= self.max_top()
        } else {
            self.top == 0
        }
    }

    fn last(&self) -> u32 {
        self.total.saturating_sub(1)
    }

    /// shallow clone では、最後の行の下に帯の 1 行を足す。
    fn max_top(&self) -> u32 {
        (self.total + u32::from(self.shallow)).saturating_sub(self.height)
    }

    pub fn is_shallow(&self) -> bool {
        self.shallow
    }

    fn clamp_top(&mut self) {
        self.top = self.top.min(self.max_top());
    }

    pub fn set_height(&mut self, height: u16) {
        self.height = u32::from(height);
        self.clamp_top();
    }

    /// 次に頼む行の範囲（もう頼んでいるか、足りていれば None）。見えている範囲の前後 1 画面が手元になければ、
    /// 前後 `WINDOW_SCREENS` 画面を取り直す。
    pub fn request(&mut self) -> Option<Request> {
        if self.loading || self.total == 0 || self.height == 0 {
            return None;
        }
        let need =
            self.top.saturating_sub(self.height)..(self.top + self.height * 2).min(self.total);
        if self
            .window
            .as_ref()
            .is_some_and(|w| w.start <= need.start && need.end <= w.end())
        {
            return None;
        }
        let around = (self.height * WINDOW_SCREENS).max(MIN_WINDOW);
        let start = self.top.saturating_sub(around);
        let end = (self.top + self.height + around).min(self.total);
        self.loading = true;
        Some(Request::Rows {
            history: self.id.clone(),
            start,
            count: end - start,
        })
    }

    pub fn loaded(&mut self, history: &Value, start: u32, reply: &Reply) {
        self.loading = false;
        // 頼んだ後に History を読み直していたら、前の History の行なので捨てる（`request` が頼み直す）。
        if *history != self.id {
            return;
        }
        self.window = Some(Window {
            start,
            nodes: reply.items("nodes"),
            ids: reply.items("ids"),
            times: reply.items("times"),
            spans: reply.u32s("spans"),
            text: reply.section("text").to_vec(),
            edges: reply.items("edges"),
            edge_ids: reply.u32s("edgeIds"),
            folded: reply.u32s("folded"),
            signed: reply.section("signatures").to_vec(),
        });
    }

    /// 読んである行のうち、署名があってまだ検証していないコミット（答えを待っている間は None）。頼んだもの
    /// として覚える。
    pub fn signatures_to_verify(&mut self) -> Option<Vec<String>> {
        let window = self.window.as_ref()?;
        if !self.verifying.is_empty() || window.signed.len() != window.ids.len() {
            return None;
        }
        self.verifying = (window.ids.iter().zip(&window.signed))
            .filter(|(id, signed)| **signed != 0 && !self.signatures.contains_key(id))
            .map(|(id, _)| *id)
            .take(SIGNATURE_BATCH)
            .collect();
        (!self.verifying.is_empty()).then(|| self.verifying.iter().map(Oid::to_string).collect())
    }

    /// 覚えていた署名の検証の結果を捨てる（Verify Signatures Again）。答えを待っている検証は、届いたら捨てる。
    pub fn forget_signatures(&mut self) {
        self.signatures.clear();
        self.stale_verifying = !self.verifying.is_empty();
        self.generation += 1;
    }

    /// 検証の答え（`verifySignatures` の checks、頼んだ順）。読めなければ None で、「?」の印にする。
    pub fn set_signatures(&mut self, checks: Option<&Value>) {
        if std::mem::take(&mut self.stale_verifying) {
            self.verifying.clear();
            return;
        }
        for (i, id) in std::mem::take(&mut self.verifying).into_iter().enumerate() {
            let status = checks.and_then(|c| c[i]["status"].as_str()).unwrap_or("");
            self.signatures
                .insert(id, crate::details::signature_mark(status));
        }
        self.generation += 1;
    }

    pub fn failed(&mut self) {
        self.loading = false;
    }

    /// 選択を `delta` 行動かし、見える所に入れる。
    pub fn move_selection(&mut self, delta: i64) -> bool {
        let to = (i64::from(self.selected) + delta).clamp(0, i64::from(self.last())) as u32;
        self.select(to)
    }

    pub fn page(&self) -> i64 {
        i64::from(self.height.saturating_sub(1).max(1))
    }

    /// 選んでいる行が merge コミット。
    pub fn selected_is_merge(&self) -> bool {
        self.marked_at(self.selected).is_some_and(|m| m.merge)
    }

    /// 選んでいる行で、折りたたんで隠したコミットの数（折りたたんでいない、読んでいなければ 0）。
    pub fn selected_folded(&self) -> u32 {
        let Some(window) = &self.window else {
            return 0;
        };
        (window.index(self.selected))
            .and_then(|i| window.folded.get(i))
            .copied()
            .unwrap_or(0)
    }

    /// HEAD のコミットを選ぶ（HEAD が History になければ、何もしない）。
    pub fn go_to_head(&mut self) -> bool {
        self.head_row.is_some_and(|row| self.select(row))
    }

    /// 選んでいるコミットの親（1 つ目の親。なければいちばん近い親）を選ぶ。線は、両端の行のどちらかが読んである
    /// 範囲にあれば、窓に入っている。
    pub fn go_to_parent(&mut self) -> bool {
        let Some(window) = &self.window else {
            return false;
        };
        let selected = self.selected;
        let from = |first: bool| {
            (window.edges.iter())
                .filter(|e| e.child == selected && e.parent != selected)
                .filter(|e| !first || e.kind & Edge::FIRST_PARENT != 0)
                .map(|e| e.parent)
                .min()
        };
        from(true)
            .or_else(|| from(false))
            .is_some_and(|row| self.select(row))
    }

    /// 選んでいるコミットの子のうち、いちばん近いもの（すぐ上の子）を選ぶ。
    pub fn go_to_child(&mut self) -> bool {
        let Some(window) = &self.window else {
            return false;
        };
        let selected = self.selected;
        let child = (window.edges.iter())
            .filter(|e| e.parent == selected && e.child != selected)
            .map(|e| e.child)
            .max();
        child.is_some_and(|row| self.select(row))
    }

    pub fn select(&mut self, row: u32) -> bool {
        let row = row.min(self.last());
        let before = (self.selected, self.top);
        self.selected = row;
        if row < self.top {
            self.top = row;
        } else if row >= self.top + self.height {
            self.top = row + 1 - self.height;
        }
        // 最後の行なら、下の帯も見せる。
        if row == self.last() {
            self.top = self.max_top();
        }
        self.clamp_top();
        before != (self.selected, self.top)
    }

    /// 選択はそのままで、見える範囲を `delta` 行動かす。
    pub fn scroll(&mut self, delta: i64) -> bool {
        let to = (i64::from(self.top) + delta).clamp(0, i64::from(self.max_top())) as u32;
        let changed = to != self.top;
        self.top = to;
        changed
    }

    /// 上から `line` 行目に見えている行を選ぶ。
    pub fn click(&mut self, line: u16) -> bool {
        let row = self.top + u32::from(line);
        row < self.total && self.select(row)
    }

    /// 最後に描いてから、縦に何行ずれたか（正なら、中身が上へ）。
    pub fn scrolled(&self) -> i32 {
        (i64::from(self.top) - i64::from(self.drawn_top)) as i32
    }

    pub fn draw(&mut self, area: Rect, buf: &mut Buffer, now: i64, focused: bool) {
        self.incomplete = false;
        self.drawn_top = self.top;
        let Some(window) = &self.window else {
            self.incomplete = self.total > 0;
            return;
        };
        let rows = self.top..(self.top + u32::from(area.height)).min(self.total);
        // shallow clone なら、最後の行の下に、ここより古い履歴を取っていないことと、取り足すキー。
        if self.shallow && rows.end == self.total && rows.end - self.top < u32::from(area.height) {
            let y = area.y + (rows.end - self.top) as u16;
            buf.set_stringn(
                area.x,
                y,
                tr!("┄ Older history isn’t fetched (shallow clone)   + fetch more"),
                usize::from(area.width),
                Style::new().fg(DIM),
            );
        }
        if rows.is_empty() {
            return;
        }
        // 見えている行の点と、そこに重なる線だけで列を決める。
        // 読み込んである範囲と重なる所だけ（速くスクロールすると、見える行がまだ届いていないことがある）。
        let (low, high) = (rows.start.max(window.start), rows.end.min(window.end()));
        let visible = match low < high {
            true => (low - window.start) as usize..(high - window.start) as usize,
            false => 0..0,
        };
        let shown = |e: &&Edge| e.row_start < rows.end && rows.start <= e.row_end;
        let edges: Vec<Edge> = window.edges.iter().filter(shown).copied().collect();
        // 選んでいるコミットの祖先でない行は薄くする（祖先がまだ届いていなければ、薄くしない）。
        let lineage = self
            .lineage
            .as_ref()
            .filter(|l| l.0 == self.selected && !l.1.is_empty());
        // グラフは、祖先へ続く線と祖先の点だけを光らせる（線ごとの、光らせ始める行。線の番号が届いていれば）。
        let lit_from: Option<Vec<u32>> = lineage
            .filter(|_| window.edge_ids.len() == window.edges.len())
            .map(|l| {
                let from = |id: &u32| l.2.get(*id as usize).copied().unwrap_or(u32::MAX);
                (window.edges.iter().zip(&window.edge_ids))
                    .filter(|(e, _)| shown(e))
                    .map(|(_, id)| from(id))
                    .collect()
            });
        let lineage = lineage.map(|l| l.1.as_slice());
        let graph = Graph::new(&window.nodes[visible], &edges);
        let graph = match &lit_from {
            Some(lit_from) => graph.lit_from(lit_from),
            None => graph,
        };
        let graph_width = (graph.width() as u16).min(area.width / GRAPH_SHARE);
        let wide = area.width >= NARROW;
        // グラフより右は、前のフレームで組み立てた行なら写すだけ。
        let text_x = (area.x + graph_width + 1).min(area.right());
        let text_width = usize::from(area.right() - text_x);
        self.cache.prepare(
            (area.width, graph_width, now, self.generation),
            text_width,
            usize::from(area.height) * CACHE_SCREENS,
        );
        for row in rows {
            let y = area.y + (row - self.top) as u16;
            let Some(i) = window.index(row) else {
                self.incomplete = true;
                continue;
            };
            // HEAD の印は、レイアウトではなく History の答えが持つ。
            let mut node = window.nodes[i];
            if Some(row) == self.head_row {
                node.flags |= Node::HEAD;
            }
            let ancestor = lineage.is_none_or(|bits| {
                bits.get((row / 64) as usize)
                    .is_some_and(|word| word & (1 << (row % 64)) != 0)
            });
            let line = graph.row_line_lit(row, Some(&node), ancestor);
            for (x, ((ch, color), lit)) in
                (area.x..area.x + graph_width).zip(line.cells().zip(line.lit()))
            {
                let cell = &mut buf[(x, y)];
                cell.set_char(ch);
                if let Some(color) = color {
                    cell.set_fg(Color::Indexed(palette(color)));
                }
                // 線ごとの印がなければ（古いエンジン）、祖先でない行のグラフをまとめて薄くする。
                let dim = match lit_from {
                    Some(_) => lineage.is_some() && !lit,
                    None => !ancestor,
                };
                if dim {
                    cell.set_style(Style::new().add_modifier(Modifier::DIM));
                }
            }
            let text = buf.index_of(text_x, y);
            let text = text..text + text_width;
            if !self.cache.copy_to(row, &mut buf.content[text.clone()]) {
                let at = Rect::new(text_x, y, text_width as u16, 1);
                self.text(window, i, row, at, wide, buf, now);
                self.cache.store(row, &buf.content[text]);
            }
            if !ancestor {
                buf.set_style(
                    Rect::new(text_x, y, text_width as u16, 1),
                    Style::new().add_modifier(Modifier::DIM),
                );
            }
            let marked = self.marks.contains_key(&row);
            let background = match (row == self.selected, marked) {
                (true, true) => Some(MARKED_SELECTED),
                (false, true) => Some(MARKED),
                (true, false) if focused => Some(SELECTED),
                (true, false) => Some(SELECTED_UNFOCUSED),
                (false, false) => None,
            };
            if let Some(background) = background {
                buf.set_style(
                    Rect::new(area.x, y, area.width, 1),
                    Style::new().bg(background),
                );
            }
        }
    }

    /// 行のグラフより右（`at`）: ラベル、件名、広ければ作者と日付。
    #[allow(clippy::too_many_arguments)]
    fn text(
        &self,
        window: &Window,
        i: usize,
        row: u32,
        at: Rect,
        wide: bool,
        buf: &mut Buffer,
        now: i64,
    ) {
        let y = at.y;
        let items = self.items();
        let shows = |item: u8| items & item != 0;
        // 右端から: 日付、作者、コミット ID（出すものだけ）。
        let mut right = at.right();
        let date_x = (wide && shows(ITEM_DATE)).then(|| {
            right = right.saturating_sub(DATE_WIDTH);
            let x = right;
            right = right.saturating_sub(1);
            x
        });
        let author_x = (wide && shows(ITEM_AUTHOR)).then(|| {
            right = right.saturating_sub(AUTHOR_WIDTH);
            let x = right;
            right = right.saturating_sub(1);
            x
        });
        let id_x = (wide && shows(ITEM_ID)).then(|| {
            right = right.saturating_sub(ID_WIDTH);
            let x = right;
            right = right.saturating_sub(1);
            x
        });
        let text_end = right.max(at.x);
        let mut x = at.x;
        let labels = shows(ITEM_REFS)
            .then(|| self.labels.get(&window.ids[i]))
            .flatten();
        for label in labels.into_iter().flatten() {
            if x + 2 >= text_end {
                break;
            }
            let style = match label.kind {
                LabelKind::Worktree => Style::new().fg(Color::Indexed(78)),
                LabelKind::Head => Style::new()
                    .fg(Color::Indexed(114))
                    .add_modifier(Modifier::BOLD),
                LabelKind::Branch => Style::new().fg(Color::Indexed(114)),
                LabelKind::Remote => Style::new().fg(Color::Indexed(174)),
                LabelKind::Tag => Style::new().fg(Color::Indexed(179)),
            };
            let name = fit(&label.name, usize::from(text_end - x - 1));
            x = buf
                .set_stringn(x, y, format!("[{name}]"), usize::from(text_end - x), style)
                .0
                + 1;
        }
        // shallow clone の境界のコミット（親を取っていない）は、件名の前に点線の印。
        if self.boundary.contains(&row) && x + 2 < text_end {
            buf.set_stringn(x, y, "┄", 1, Style::new().fg(DIM));
            x += 2;
        }
        // 署名の印（検証した結果。アプリの行の印と同じ）。
        if let Some(&(mark, color)) = self.signatures.get(&window.ids[i])
            && shows(ITEM_SIGNATURE)
            && x + 2 < text_end
        {
            buf.set_stringn(
                x,
                y,
                mark.to_string(),
                usize::from(text_end - x),
                Style::new().fg(color),
            );
            x += 2;
        }
        // 折りたたんだマージは、取り込んだ側の隠したコミットの数を、件名の前に（アプリと同じ）。
        if let Some(&count) = window.folded.get(i).filter(|&&c| c > 0)
            && x + 2 < text_end
        {
            let folded = format!("+{count}");
            x =
                buf.set_stringn(
                    x,
                    y,
                    &folded,
                    usize::from(text_end - x),
                    Style::new().fg(DIM),
                )
                .0 + 1;
        }
        if x < text_end {
            let subject = fit(window.string(i, 0), usize::from(text_end - x));
            // 検索に合った行は、件名に色をつける。
            let style = match self.matches.binary_search(&row) {
                Ok(_) => Style::new().fg(Color::Yellow),
                Err(_) => Style::new(),
            };
            buf.set_string(x, y, subject, style);
        }
        let dim = Style::new().fg(DIM);
        if let Some(author_x) = author_x.filter(|&x| x >= at.x) {
            let author = fit(window.string(i, 1), usize::from(AUTHOR_WIDTH));
            buf.set_string(author_x, y, author, dim);
        }
        if let Some(date_x) = date_x.filter(|&x| x >= at.x) {
            let date = ago(now, window.times[i]);
            let pad = DATE_WIDTH.saturating_sub(date.width() as u16);
            buf.set_string(date_x + pad, y, date, dim);
        }
        if let Some(id_x) = id_x.filter(|&x| x >= at.x) {
            let id = window.ids[i].to_string();
            buf.set_string(id_x, y, &id[..id.len().min(usize::from(ID_WIDTH))], dim);
        }
    }
}

/// `width` セルに収まるよう切り詰める（収まらなければ「…」で終える）。
pub(crate) fn fit(text: &str, width: usize) -> Cow<'_, str> {
    if text.width() <= width {
        return Cow::Borrowed(text);
    }
    let mut out = String::new();
    let mut used = 0;
    for ch in text.chars() {
        let w = ch.width().unwrap_or(0);
        if used + w + 1 > width {
            break;
        }
        used += w;
        out.push(ch);
    }
    if width > 0 {
        out.push('…');
    }
    Cow::Owned(out)
}

/// `time` が `now` からどれだけ前かを、4 文字までで（「5m」「3h」「2d」「6w」「11mo」「3y」）。
pub(crate) fn ago(now: i64, time: i64) -> String {
    let secs = (now - time).max(0);
    let (minute, hour, day) = (60, 3600, 86400);
    match secs {
        s if s < minute => "now".to_owned(),
        s if s < hour => format!("{}m", s / minute),
        s if s < day => format!("{}h", s / hour),
        s if s < day * 14 => format!("{}d", s / day),
        s if s < day * 60 => format!("{}w", s / (day * 7)),
        s if s < day * 365 => format!("{}mo", s / (day * 30)),
        s => format!("{}y", s / (day * 365)),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// 全角の文字も、セルの幅で切り詰める
    #[test]
    fn fit_truncates_by_cell_width() {
        assert_eq!(fit("abc", 3), "abc");
        assert_eq!(fit("abcd", 3), "ab…");
        assert_eq!(fit("日本語の件名", 7), "日本語…");
        assert_eq!(fit("abc", 0), "");
    }

    /// 日付は 4 文字までの「どれだけ前か」
    #[test]
    fn ago_stays_within_four_cells() {
        let day = 86400;
        assert_eq!(ago(100, 90), "now");
        assert_eq!(ago(day, 0), "1d");
        assert_eq!(ago(day * 20, 0), "2w");
        assert_eq!(ago(day * 200, 0), "6mo");
        assert_eq!(ago(day * 364, 0), "12mo");
        assert_eq!(ago(day * 800, 0), "2y");
    }
}
