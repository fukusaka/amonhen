//! History の右の列の「すべてのファイル」（macOS 版の `CommitFilesBrowser`、GTK4 版の `commitbrowser.rs`）: その
//! 時点のリポジトリ全体の木（ツリーかリスト）。木全体は裏で 1 回で読み（`treePaths`。SSH 先でも往復が 1 回、
//! `read_whole_tree`）、読み終えるまでツリーのフォルダは開いたときに読む（`treeEntries`）。変更ファイルには
//! 種類の印、変更を含むフォルダには橙の点を付け、このコミットで消したファイルは赤で足す。ファイルを押すと、その
//! 時点の中身（コミットで変えた行に印）を差分の欄に出し、上にパスの帯（戻る・この変更を見る）を出す。

use std::collections::{HashMap, HashSet};
use std::sync::Arc;

use amonhen_core::Repository;
use amonhen_model::{ChangeKind, FileChange, Oid, tr};
use windows_reactor::*;

fn parent_of(path: &str) -> &str {
    path.rsplit_once('/').map_or("", |(p, _)| p)
}

fn name_of(path: &str) -> &str {
    path.rsplit_once('/').map_or(path, |(_, n)| n)
}

/// 木の中の 1 つ（名前とフォルダか）。
pub struct Entry {
    name: String,
    is_dir: bool,
}

/// 裏で 1 回で読んだコミットの木全体（フォルダのパス → 中身。`treeEntries` と同じ順）。
pub type WholeTree = Arc<HashMap<String, Vec<Entry>>>;

/// `treeEntries`・`treePaths` の答えの `info.entries`（名前かパスと、フォルダか）。
fn entries_of(response: &str) -> Vec<(String, bool)> {
    let response: serde_json::Value = serde_json::from_str(response).unwrap_or_default();
    response["info"]["entries"]
        .as_array()
        .into_iter()
        .flatten()
        .map(|e| {
            (
                e["name"].as_str().unwrap_or_default().to_owned(),
                e["kind"] == "folder",
            )
        })
        .collect()
}

/// コミット `commit` の木全体を読む（`treePaths`。SSH 先でも往復が 1 回）。読めなければ（`treePaths` を知らない
/// 古いエンジン）、フォルダごとに読む。裏のスレッドで呼ぶ。
pub fn read_whole_tree(repo: &Repository, commit: &Oid) -> HashMap<String, Vec<Entry>> {
    let mut folders: HashMap<String, Vec<Entry>> = HashMap::new();
    folders.insert(String::new(), Vec::new());
    let request = serde_json::json!({ "op": "treePaths", "oid": commit.to_string() });
    let response = repo.run_json(&request.to_string());
    let ok = serde_json::from_str::<serde_json::Value>(&response)
        .is_ok_and(|r| r["ok"] == true && r["info"]["entries"].is_array());
    if ok {
        for (path, is_dir) in entries_of(&response) {
            if is_dir {
                folders.entry(path.clone()).or_default();
            }
            folders
                .entry(parent_of(&path).to_owned())
                .or_default()
                .push(Entry {
                    name: name_of(&path).to_owned(),
                    is_dir,
                });
        }
        return folders;
    }
    let mut stack = vec![String::new()];
    while let Some(folder) = stack.pop() {
        let request = serde_json::json!({
            "op": "treeEntries",
            "oid": commit.to_string(),
            "path": folder,
        });
        let entries = entries_of(&repo.run_json(&request.to_string()));
        for (name, is_dir) in &entries {
            if *is_dir {
                stack.push(if folder.is_empty() {
                    name.clone()
                } else {
                    format!("{folder}/{name}")
                });
            }
        }
        folders.insert(
            folder,
            entries
                .into_iter()
                .map(|(name, is_dir)| Entry { name, is_dir })
                .collect(),
        );
    }
    folders
}

/// 木の 1 つ（フォルダかファイル）。
#[derive(Clone, Debug, PartialEq)]
pub struct Node {
    pub name: String,
    pub path: String,
    pub is_dir: bool,
    pub kind: Option<ChangeKind>,
    /// コンフリクトのファイル（Working Copy の「すべてのファイル」だけ）。印は変更の一覧と同じ U。
    pub conflict: bool,
    pub contains_changes: bool,
}

/// 一覧の 1 行（木の深さと、その木の 1 つ）。
#[derive(Clone, Debug, PartialEq)]
pub struct Row {
    pub depth: usize,
    pub node: Node,
    /// 開いているフォルダか（行の向きの印）。
    pub open: bool,
}

/// その時点の木と、開いているフォルダ・ファイル。
pub struct Browser {
    repo: Arc<Repository>,
    pub commit: Oid,
    changes: Vec<FileChange>,
    /// コンフリクトのファイル（Working Copy の「すべてのファイル」だけ）。
    conflicts: HashSet<String>,
    /// 変更ファイル（パス → 番号）と、変更を含むフォルダ、このコミットで消したファイル（親のフォルダ → パス）。
    changed: HashMap<String, usize>,
    changed_folders: HashSet<String>,
    deleted: HashMap<String, Vec<String>>,
    /// 変更を含むフォルダの、親のフォルダごとのパス（フォルダを読むたびにすべてをなめない）。
    changed_folders_by_parent: HashMap<String, Vec<String>>,
    /// Working Copy の「すべてのファイル」か（木を読み終えるまで、HEAD の木のフォルダを 1 つずつ読まない）。
    working: bool,
    /// 裏で読んだ木全体（読み終えるまで None。`set_tree`）。
    whole: Option<WholeTree>,
    /// 木全体を読み終えたらすべてのフォルダを開く（読み終える前に頼まれた）。
    pending_expand_all: bool,
    /// 読んだフォルダの中身（フォルダのパス → 子。根は ""）。
    children: HashMap<String, Vec<Node>>,
    pub expanded: HashSet<String>,
    /// 開いているファイル。
    pub open: Option<String>,
    /// 今の一覧の行（`refresh` で作り直す）。一覧は見えている行だけを作るので、行は描くたびに写さず共有する。
    pub rows: Arc<Vec<Row>>,
    /// 行のパスの並びの印（ハッシュと、改行でつないだときの長さ。`refresh` で求める）。
    rows_key: (u64, usize),
}

impl Browser {
    /// コミット `commit`（変更 `changes`）の木。変更を含むフォルダは開いておく（macOS 版と同じ）。
    pub fn new(repo: Arc<Repository>, commit: Oid, changes: Vec<FileChange>) -> Self {
        Self::build(repo, commit, changes, HashSet::new(), false)
    }

    /// Working Copy の「すべてのファイル」（GTK4 版の `Browser::new_working`）: `head` の木に作業ツリーの変更
    /// `changes` を重ねる。足したファイル（untracked を含む）は木にないので足し、消したファイルは木にあるので
    /// 印を付けるだけ。コンフリクトのファイル `conflicts` には、変更の一覧と同じ印（U）を付ける。
    pub fn new_working(
        repo: Arc<Repository>,
        head: Oid,
        changes: Vec<FileChange>,
        conflicts: HashSet<String>,
    ) -> Self {
        Self::build(repo, head, changes, conflicts, true)
    }

    fn build(
        repo: Arc<Repository>,
        commit: Oid,
        changes: Vec<FileChange>,
        conflicts: HashSet<String>,
        working: bool,
    ) -> Self {
        let mut changed = HashMap::new();
        let mut changed_folders = HashSet::new();
        let mut deleted: HashMap<String, Vec<String>> = HashMap::new();
        for (i, c) in changes.iter().enumerate() {
            changed.insert(c.path.clone(), i);
            let mut folder = parent_of(&c.path);
            loop {
                changed_folders.insert(folder.to_owned());
                if folder.is_empty() {
                    break;
                }
                folder = parent_of(folder);
            }
            // 木にないファイル（コミットでは消したもの、作業ツリーでは足したもの）は足す。
            let missing = if working {
                matches!(
                    c.kind,
                    ChangeKind::Added | ChangeKind::Renamed | ChangeKind::Copied
                )
            } else {
                c.kind == ChangeKind::Deleted
            };
            if missing {
                deleted
                    .entry(parent_of(&c.path).to_owned())
                    .or_default()
                    .push(c.path.clone());
            }
        }
        let mut changed_folders_by_parent: HashMap<String, Vec<String>> = HashMap::new();
        for f in changed_folders.iter().filter(|f| !f.is_empty()) {
            changed_folders_by_parent
                .entry(parent_of(f).to_owned())
                .or_default()
                .push(f.clone());
        }
        let mut browser = Self {
            repo,
            commit,
            changes,
            conflicts,
            changed,
            changed_folders,
            deleted,
            changed_folders_by_parent,
            working,
            whole: None,
            pending_expand_all: false,
            children: HashMap::new(),
            expanded: HashSet::new(),
            open: None,
            rows: Arc::default(),
            rows_key: (0, 0),
        };
        browser.expanded = browser
            .changed_folders
            .iter()
            .filter(|f| !f.is_empty())
            .cloned()
            .collect();
        browser
    }

    /// 木を読む元のリポジトリ。
    pub fn repo(&self) -> &Arc<Repository> {
        &self.repo
    }

    /// 木全体をまだ読み終えていないか。
    pub fn needs_tree(&self) -> bool {
        self.whole.is_none()
    }

    /// 裏で読んだ木全体を使う（読んだフォルダは読み直す）。読み終える前に頼まれていれば、すべてのフォルダを開く。
    /// 一覧は呼ぶ側が `refresh` で作り直す。
    pub fn set_tree(&mut self, whole: WholeTree) {
        self.whole = Some(whole);
        self.children.clear();
        if std::mem::take(&mut self.pending_expand_all) {
            self.set_all(true);
        }
    }

    /// `path` の変更（このコミットで変えたファイルなら）。
    pub fn change_of(&self, path: &str) -> Option<&FileChange> {
        self.changes.get(*self.changed.get(path)?)
    }

    /// 変更ファイルの中での番号（この変更を見るとき）。
    pub fn change_index(&self, path: &str) -> Option<usize> {
        self.changed.get(path).copied()
    }

    /// フォルダの中を読む（まだなら）。このコミットで消したファイル・フォルダも足す。木全体を読み終えていれば
    /// そこから、まだなら History ではそのフォルダだけを読み、Working Copy では変更だけを出す（読み終えたら作り直す）。
    fn load(&mut self, folder: &str) {
        if self.children.contains_key(folder) {
            return;
        }
        let entries: Vec<(String, bool)> = match &self.whole {
            Some(whole) => whole
                .get(folder)
                .into_iter()
                .flatten()
                .map(|e| (e.name.clone(), e.is_dir))
                .collect(),
            None if self.working => Vec::new(),
            None => {
                let request = serde_json::json!({
                    "op": "treeEntries",
                    "oid": self.commit.to_string(),
                    "path": folder,
                });
                entries_of(&self.repo.run_json(&request.to_string()))
            }
        };
        let mut nodes: Vec<Node> = entries
            .into_iter()
            .map(|(name, is_dir)| {
                let path = if folder.is_empty() {
                    name.clone()
                } else {
                    format!("{folder}/{name}")
                };
                let kind = self.change_of(&path).map(|c| c.kind);
                let contains_changes =
                    kind.is_some() || (is_dir && self.changed_folders.contains(&path));
                let conflict = !is_dir && self.conflicts.contains(&path);
                Node {
                    name,
                    path,
                    is_dir,
                    kind,
                    conflict,
                    contains_changes,
                }
            })
            .collect();
        for path in self.deleted.get(folder).into_iter().flatten() {
            nodes.push(Node {
                name: name_of(path).to_owned(),
                path: path.clone(),
                is_dir: false,
                kind: self.change_of(path).map(|c| c.kind),
                conflict: self.conflicts.contains(path),
                contains_changes: true,
            });
        }
        // 消したフォルダ（このコミットで中のファイルをすべて消した）も、変更を含むフォルダとして足す。
        let mut names: HashSet<String> = nodes.iter().map(|n| n.name.clone()).collect();
        // 木を読み終える前の Working Copy では、足したファイルと HEAD のファイルを区別できないので、変えたファイルも
        // ここで足す（読み終えたら作り直す）。
        if self.whole.is_none() && self.working {
            for path in self.changed.keys() {
                if parent_of(path) == folder && names.insert(name_of(path).to_owned()) {
                    nodes.push(Node {
                        name: name_of(path).to_owned(),
                        path: path.clone(),
                        is_dir: false,
                        kind: self.change_of(path).map(|c| c.kind),
                        conflict: self.conflicts.contains(path),
                        contains_changes: true,
                    });
                }
            }
        }
        for f in self
            .changed_folders_by_parent
            .get(folder)
            .into_iter()
            .flatten()
        {
            if !names.contains(name_of(f)) {
                nodes.push(Node {
                    name: name_of(f).to_owned(),
                    path: f.clone(),
                    is_dir: true,
                    kind: None,
                    conflict: false,
                    contains_changes: true,
                });
            }
        }
        // 比べるたびに小文字にしない。
        nodes.sort_by_cached_key(|n| (!n.is_dir, n.name.to_lowercase()));
        self.children.insert(folder.to_owned(), nodes);
    }

    /// 一覧の行を作り直す（木かリストか）。
    pub fn refresh(&mut self, flat: bool) {
        let rows = self.make_rows(flat);
        let mut hash = std::hash::DefaultHasher::new();
        for r in &rows {
            std::hash::Hash::hash(&r.node.path, &mut hash);
        }
        let joined =
            rows.iter().map(|r| r.node.path.len()).sum::<usize>() + rows.len().saturating_sub(1);
        self.rows_key = (std::hash::Hasher::finish(&hash), joined);
        self.rows = Arc::new(rows);
    }

    /// 一覧の行: 木なら開いているフォルダの中まで、リストならすべてのファイル（パスの順）。木全体を読み終える前の
    /// リストは、読んだフォルダのファイルだけ（フォルダごとに読んで待たない。SSH 先では 1 つごとに往復になる）。
    fn make_rows(&mut self, flat: bool) -> Vec<Row> {
        let mut out = Vec::new();
        if flat {
            let mut stack = vec![String::new()];
            while let Some(folder) = stack.pop() {
                if self.whole.is_some() || self.working || folder.is_empty() {
                    self.load(&folder);
                }
                let Some(children) = self.children.get(&folder) else {
                    continue;
                };
                for node in children.clone() {
                    if node.is_dir {
                        stack.push(node.path.clone());
                    } else {
                        out.push(Row {
                            depth: 0,
                            node,
                            open: false,
                        });
                    }
                }
            }
            // 比べるたびに小文字にしない（数万のファイルでは並べ替えに時間がかかる）。
            out.sort_by_cached_key(|r| r.node.path.to_lowercase());
            return out;
        }
        self.walk("", 0, &mut out);
        out
    }

    fn walk(&mut self, folder: &str, depth: usize, out: &mut Vec<Row>) {
        self.load(folder);
        for node in self.children[folder].clone() {
            let open = node.is_dir && self.expanded.contains(&node.path);
            let path = node.path.clone();
            out.push(Row { depth, node, open });
            if open {
                self.walk(&path, depth + 1, out);
            }
        }
    }

    /// フォルダを開く・畳む。
    pub fn toggle(&mut self, folder: &str) {
        if !self.expanded.remove(folder) {
            self.expanded.insert(folder.to_owned());
        }
    }

    /// どれかのフォルダを開いているか（帯のフォルダのボタンの向き）。
    pub fn any_expanded(&self) -> bool {
        !self.expanded.is_empty()
    }

    /// すべてのフォルダを開く（中を読みながら）・畳む。木全体を読み終える前なら、読み終えてから開く。
    pub fn set_all(&mut self, expanded: bool) {
        self.pending_expand_all = false;
        if expanded && self.whole.is_none() {
            self.pending_expand_all = true;
            return;
        }
        self.expanded.clear();
        if !expanded {
            return;
        }
        let mut stack = vec![String::new()];
        while let Some(folder) = stack.pop() {
            self.load(&folder);
            for node in self.children[&folder].clone() {
                if node.is_dir {
                    self.expanded.insert(node.path.clone());
                    stack.push(node.path);
                }
            }
        }
    }
}

/// 変更の種類の印と色（macOS 版の `FileCell.mark`）。
fn kind_mark(kind: ChangeKind) -> (&'static str, Color) {
    match kind {
        ChangeKind::Added => ("A", Color::rgb(0x2e, 0xa0, 0x43)),
        ChangeKind::Deleted => ("D", Color::rgb(0xdc, 0x38, 0x33)),
        ChangeKind::Modified => ("M", Color::rgb(0xed, 0x8c, 0x1a)),
        ChangeKind::Renamed => ("R", Color::rgb(0x35, 0x85, 0xe4)),
        ChangeKind::Copied => ("C", Color::rgb(0x35, 0x85, 0xe4)),
    }
}

/// 木・リストの一覧。行を選ぶと `selected`（`rows` の番号）。`chosen` は選んでおく行（開いているファイル）。
/// 行は見えている所だけを作る（ListView の遅延の項目。数万のファイルでも、切り替えたときに止まらない）。
pub fn list(
    browser: &Browser,
    flat: bool,
    chosen: Option<usize>,
    selected: Callback<Option<usize>>,
) -> View {
    let (key_revision, joined) = browser.rows_key;
    let rows = Arc::clone(&browser.rows);
    let keys = Arc::clone(&rows);
    let source = VirtualSource::new(
        key_revision,
        rows.len(),
        move |i| keys[i].node.path.clone(),
        move |i| row_view(&rows[i], flat),
    )
    .item_min_height(26.0);
    let list = ListView::new()
        .selected_index(chosen)
        .on_selection_changed(selected)
        .virtual_source(source);
    // 木とリストを切り替えたとき・行の並びが替わったときは、一覧ごと作り直す（前と同じ）。
    View::keyed_fragment([(format!("{flat}{joined}"), list)])
}

/// 一覧の 1 行の中身。
fn row_view(r: &Row, flat: bool) -> View {
    let n = &r.node;
    let chevron: View = if n.is_dir {
        FontIcon::new()
            .glyph(if r.open { "\u{E70D}" } else { "\u{E76C}" })
            .into()
    } else {
        View::empty()
    };
    // リストならフォルダを薄く添える。変更を含まないものは薄く、消したものは赤。
    let folder: View = if flat && !parent_of(&n.path).is_empty() {
        TextBlock::new()
            .text(format!("{}/", parent_of(&n.path)))
            .opacity(0.45)
            .into()
    } else {
        View::empty()
    };
    // このコミットで消したファイルは、赤の取り消し線（macOS 版・GTK4 版と同じ）。
    let name: View = if n.kind == Some(ChangeKind::Deleted) {
        RichTextBlock::new()
            .paragraphs(RichText::single_paragraph([RichTextInline::Run(
                RichTextRun {
                    text: n.name.clone(),
                    foreground: Some(Color::rgb(0xdc, 0x38, 0x33)),
                    is_strikethrough: true,
                    ..RichTextRun::default()
                },
            )]))
            .into()
    } else {
        let name = TextBlock::new()
            .text(n.name.clone())
            .text_trimming(TextTrimming::CharacterEllipsis);
        if n.contains_changes {
            name.into()
        } else {
            name.opacity(0.6).into()
        }
    };
    // コンフリクトのファイルは、変更の一覧と同じ U（色は macOS 版のコンフリクトの印と同じ赤）。
    let mark = if n.conflict {
        Some(("U", Color::rgb(0xdc, 0x38, 0x33)))
    } else {
        n.kind.map(kind_mark)
    };
    let mark: View = match mark {
        Some((mark, color)) => TextBlock::new()
            .text(mark)
            .font_weight(FontWeight::BOLD)
            .font_size(11.0)
            .foreground(Brush::Solid(color))
            .margin(Thickness::new(6.0, 0.0, 0.0, 0.0))
            .into(),
        None if n.is_dir && n.contains_changes => TextBlock::new()
            .text("●")
            .font_size(8.0)
            .foreground(Brush::Solid(Color::rgb(0xe6, 0x61, 0x00)))
            .vertical_alignment(VerticalAlignment::Center)
            .margin(Thickness::new(6.0, 0.0, 0.0, 0.0))
            .into(),
        None => View::empty(),
    };
    StackPanel::new()
        .orientation(Orientation::Horizontal)
        .spacing(5.0)
        .margin(Thickness::new(r.depth as f64 * 14.0, 0.0, 0.0, 0.0))
        .children((
            Border::new().width(14.0).content(chevron),
            Grid::new()
                .opacity(if n.is_dir { 1.0 } else { 0.6 })
                .children((crate::icons::icon(
                    if n.is_dir { "folder" } else { "files" },
                    16.0,
                ),)),
            folder,
            name,
            mark,
        ))
}

/// 開いたファイルのパスの帯: 戻る、フォルダ / 名前 @ 短い ID（消したなら赤の注記）、この変更を見る。
pub fn path_bar(
    browser: &Browser,
    back: Callback<()>,
    show_change: Callback<()>,
    markdown: Option<(bool, Callback<()>, Callback<()>)>,
    svg: View,
    preview: Callback<()>,
) -> View {
    let Some(path) = &browser.open else {
        return View::empty();
    };
    let folder = parent_of(path);
    let hex = browser.commit.to_string();
    let deleted = browser
        .change_of(path)
        .is_some_and(|c| c.kind == ChangeKind::Deleted);
    let changed = browser.change_of(path).is_some();
    // Markdown は、整形（プレビュー）とソース（テキスト）を切り替える。今のものを押したときはそのまま。
    let switch: View = match markdown {
        Some((text, preview, source)) => StackPanel::new()
            .orientation(Orientation::Horizontal)
            .children((
                crate::small::toggle(tr!("Preview"), !text, |b| b.on_click(preview))
                    .tooltip(tr!("Show the Markdown formatted")),
                crate::small::toggle(tr!("Text"), text, |b| b.on_click(source))
                    .tooltip(tr!("Show the Markdown source")),
            )),
        None => View::empty(),
    };
    Grid::new()
        .columns([
            GridLength::Auto,
            GridLength::Star(1.0),
            GridLength::Auto,
            GridLength::Auto,
            GridLength::Auto,
        ])
        .column_spacing(8.0)
        .margin(Thickness::new(8.0, 3.0, 8.0, 3.0))
        .children((
            crate::small::icon_button(crate::icons::icon("back", 16.0), |b| {
                b.grid_column(0).style(ButtonStyle::Subtle).on_click(back)
            })
            .tooltip(tr!("Back to the files")),
            StackPanel::new()
                .grid_column(1)
                .orientation(Orientation::Horizontal)
                .vertical_alignment(VerticalAlignment::Center)
                .spacing(4.0)
                .children((
                    if folder.is_empty() {
                        View::empty()
                    } else {
                        TextBlock::new()
                            .text(format!("{} /", folder.replace('/', " / ")))
                            .opacity(0.6)
                            .into()
                    },
                    TextBlock::new()
                        .text(name_of(path).to_owned())
                        .font_weight(FontWeight::SEMI_BOLD),
                    TextBlock::new()
                        .text(format!("@ {}", &hex[..8]))
                        .font_size(11.0)
                        .opacity(0.6)
                        .vertical_alignment(VerticalAlignment::Center),
                    if deleted {
                        TextBlock::new()
                            .text(tr!("(deleted in this commit)"))
                            .font_size(11.0)
                            .foreground(Brush::Solid(Color::rgb(0xe0, 0x1b, 0x24)))
                            .vertical_alignment(VerticalAlignment::Center)
                            .into()
                    } else {
                        View::empty()
                    },
                )),
            StackPanel::new()
                .grid_column(2)
                .orientation(Orientation::Horizontal)
                .spacing(8.0)
                .children((switch, svg)),
            if changed {
                crate::small::button(tr!("Show This Change"), |b| {
                    b.grid_column(3).on_click(show_change)
                })
            } else {
                View::empty()
            },
            // アプリの外で見る（macOS 版の Quick Look、GTK4 版のプレビューのボタン。消したファイルは前の中身）。
            crate::small::icon_button(crate::icons::icon("preview", 16.0), |b| {
                b.grid_column(4)
                    .style(ButtonStyle::Subtle)
                    .on_click(preview)
            })
            .tooltip(tr!("Open this file at the commit in a preview")),
        ))
}
