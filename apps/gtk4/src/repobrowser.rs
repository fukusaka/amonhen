//! Repositories（Ctrl+Shift+R。macOS 版の `RepositoryBrowser.swift` のページと `RepositoryHome.swift`）: ブックマーク・
//! 最近開いたもの・スキャンで見つけたものを見渡して開くページ。左に分類（すべて・お気に入り・場所（このコンピュータと
//! SSH のホストごと。その下にスキャンするフォルダとフォルダの木）・手で作ったグループ）と件数、右にその中のリポジトリを
//! 列（名前とパス・ブランチ・状態・最後のコミット・開いた日時）で並べる。リポジトリを開いていないタブ
//! （`tabs::show_home`）の中身で、開く（ダブルクリック・Enter）とそのタブが選んだリポジトリになる。
//!
//! ツールバーのリポジトリ名から出す小さな一覧（[`compact`]）も、ここで作る。

use std::cell::{Cell, RefCell};
use std::path::PathBuf;
use std::rc::Rc;

use amonhen_model::tr;
use gtk::prelude::*;
use gtk::{gio, glib};

use crate::bookmarks;
use crate::filepicker::{self, Kind, Request, Source};
use crate::menu::{self, Item};
use crate::sheets::{Response, Sheet};

/// リポジトリを新しい窓で開く。
/// リポジトリを開く（場所と、開く先: 前の窓のタブか新しい窓か）。
/// 表の行をドラッグしたときに運ぶもの（リポジトリの場所）。文字ではなくこのアプリだけの型にして、ほかの欄や
/// ほかのアプリに落としても何も入らないようにする（macOS 版の専用のドラッグの型と同じ）。
#[derive(Clone, Debug, glib::Boxed)]
#[boxed_type(name = "AmonhenRepositoriesDrag")]
struct RepositoriesDrag(Vec<String>);

/// 並べ替えた列（`name`・`branch`・`status`・`commit`・`opened`）と、上る向きか（macOS 版と同じ鍵）。
const SORT_KEY: &str = "repositoryPageSort";
const SORT_ASCENDING_KEY: &str = "repositoryPageSortAscending";
/// 列の幅（列 → 幅の JSON）と、左右の境目の位置。
const COLUMN_WIDTHS_KEY: &str = "repositoryPageColumns";
/// 列の並び（`name,branch,…`）。
const COLUMN_ORDER_KEY: &str = "repositoryPageColumnOrder";
const SPLIT_KEY: &str = "repositoryPageSplit";

pub type Open = Rc<dyn Fn(PathBuf, crate::tabs::Place)>;

/// 左の一覧のいちばん狭い幅（macOS 版と同じ）。
const SIDEBAR_MIN: i32 = 200;

/// 左の分類。
#[derive(Clone, Debug, PartialEq, Eq)]
enum Category {
    All,
    Favorites,
    /// この機械のリポジトリ（手元の共有の daemon 越しも含む）。
    Local,
    /// SSH のホストごと。
    Host(String),
    Group(String),
    /// スキャンするフォルダ。
    Scan(String),
    /// この機械のフォルダの下（スキャンするフォルダの外のリポジトリ。場所の木）。
    Folder(String),
    /// SSH のホストのフォルダの下（ホストと、ホストの上のパス）。
    HostFolder(String, String),
    /// スキャンするフォルダの中のフォルダの下（スキャンするフォルダと、その中のパス）。
    ScanFolder(String, String),
}

impl Category {
    /// 覚えておくための文字列（macOS 版の `Category.key` と同じ形）。
    fn key(&self) -> String {
        match self {
            Self::All => "all".into(),
            Self::Favorites => "favorites".into(),
            Self::Local => "local".into(),
            Self::Host(h) => format!("host:{h}"),
            Self::Group(g) => format!("group:{g}"),
            Self::Scan(p) => format!("scan:{p}"),
            Self::Folder(p) => format!("folder:{p}"),
            Self::HostFolder(h, p) => format!("hostfolder:{h}\n{p}"),
            Self::ScanFolder(r, p) => format!("scanfolder:{r}\n{p}"),
        }
    }

    fn from_key(key: &str) -> Option<Self> {
        Some(match key {
            "all" => Self::All,
            "favorites" => Self::Favorites,
            "local" => Self::Local,
            _ => {
                let (kind, rest) = key.split_once(':')?;
                match kind {
                    "host" => Self::Host(rest.into()),
                    "group" => Self::Group(rest.into()),
                    "scan" => Self::Scan(rest.into()),
                    "folder" => Self::Folder(rest.into()),
                    "hostfolder" => {
                        let (h, p) = rest.split_once('\n')?;
                        Self::HostFolder(h.into(), p.into())
                    }
                    "scanfolder" => {
                        let (r, p) = rest.split_once('\n')?;
                        Self::ScanFolder(r.into(), p.into())
                    }
                    _ => return None,
                }
            }
        })
    }
}

const CATEGORY_KEY: &str = "repositoryPageCategory";
/// 手元のリポジトリを選んだ、前のフォルダ。
const LAST_LOCAL_FOLDER_KEY: &str = "lastLocalRepositoryFolder";
/// SSH 先でスキャンするフォルダを加えた、前のホスト。
/// 前回入れた接続先（SSH 接続を加えるシートと SSH 先のスキャンするフォルダで共通。macOS 版と同じ鍵）。
const LAST_HOST_KEY: &str = "lastRemoteHost";
/// 開いている左の節（鍵を改行で区切る）。
const EXPANDED_KEY: &str = "repositoryPageExpanded";

/// 覚えている、開いている左の節（初めは、見出しとこのコンピュータ。macOS 版と同じ）。
fn saved_expanded() -> std::collections::HashSet<String> {
    expanded_from(crate::settings::string(EXPANDED_KEY).as_deref())
}

/// 見出しの開閉を覚えていることの印（見出しを閉じられなかったころに覚えたものと見分ける）。
const HEADERS_MARK: &str = "header:";

fn expanded_from(saved: Option<&str>) -> std::collections::HashSet<String> {
    let headers = [Side::Places.key(), Side::Groups.key()];
    match saved {
        Some(s) => {
            let mut keys: std::collections::HashSet<String> = s
                .split('\n')
                .filter(|k| !k.is_empty())
                .map(str::to_owned)
                .collect();
            // 見出しを閉じられなかったころのもの: 見出しは開いている。
            if !keys.iter().any(|k| k.starts_with(HEADERS_MARK)) {
                keys.extend(headers);
            }
            keys
        }
        None => headers.into_iter().chain([Category::Local.key()]).collect(),
    }
}

/// 覚えるときの形（`expanded_from` で読み戻せる。見出しの印を付ける）。
fn expanded_text(expanded: &std::collections::HashSet<String>) -> String {
    let mut keys: Vec<&str> = expanded.iter().map(String::as_str).collect();
    keys.push(HEADERS_MARK);
    keys.sort();
    keys.dedup();
    keys.join("\n")
}

/// 左の行: 見出し（場所・グループ）か分類。
#[derive(Clone, Debug, PartialEq, Eq)]
enum Side {
    Places,
    Groups,
    Category(Category),
}

impl Side {
    fn category(&self) -> Option<&Category> {
        match self {
            Self::Category(c) => Some(c),
            _ => None,
        }
    }

    /// 開いた・閉じたを覚える鍵（見出しは訳さない名前で。macOS 版の `SideNode.key` と同じ）。
    fn key(&self) -> String {
        match self {
            Self::Places => "header:場所".into(),
            Self::Groups => "header:グループ".into(),
            Self::Category(c) => c.key(),
        }
    }
}

/// 左に並べる 1 行（開いた節の中だけ）。
struct SideRow {
    side: Side,
    title: String,
    /// 木の深さ（字下げ）。
    depth: i32,
    tip: Option<String>,
    /// 子のある節か（開く・閉じるの印を出す）。
    parent: bool,
}

/// 分類の中のリポジトリ（絞り込み・並べ替えの前）。
fn paths_in(category: &Category) -> Vec<String> {
    Sources::read().paths_in(category)
}

/// `all` のうち、隠す追加した worktree（メインのリポジトリも一覧にあるもの。メインのリポジトリのタブの Worktrees
/// から使う。macOS 版の `LocationIndex.hidden`、docs/ux.md の「Worktrees」）。手元のものだけ（`.git` を読む）。
pub fn hidden_worktrees(all: &[String]) -> std::collections::HashSet<String> {
    let local = |l: &str| l.strip_prefix("daemon:").unwrap_or(l).to_owned();
    let listed: std::collections::HashSet<String> = all.iter().map(|l| local(l)).collect();
    all.iter()
        .filter(|l| !l.contains("ssh://"))
        .filter(|l| {
            main_of_worktree(&local(l)).is_some_and(|main| {
                listed.contains(&main) || listed.contains(&crate::repos::normalize(main.as_ref()))
            })
        })
        .cloned()
        .collect()
}

thread_local! {
    /// 場所ごとの、追加した worktree のメインのリポジトリ（macOS 版の `worktreeMains`）。打つたび・読み直すたびに
    /// 全部の `.git` を読まないよう、一度読んだら覚えておく。
    static WORKTREE_MAINS: RefCell<std::collections::HashMap<String, Option<String>>> =
        RefCell::default();
}

fn main_of_worktree(location: &str) -> Option<String> {
    if let Some(cached) = WORKTREE_MAINS.with(|m| m.borrow().get(location).cloned()) {
        return cached;
    }
    let main = crate::repos::main_of_worktree(std::path::Path::new(location))
        .map(|m| m.to_string_lossy().into_owned());
    WORKTREE_MAINS.with(|m| m.borrow_mut().insert(location.to_owned(), main.clone()));
    main
}

/// 分類の中身を引くもと（ブックマーク・すべての場所・スキャンするフォルダ）。左の行ごとの数を出すときは、一度
/// 読んだものを使い回す（行ごとに読み直すと、数百のリポジトリで目に見えて遅い）。
struct Sources {
    data: bookmarks::Data,
    all: Vec<String>,
    roots: Roots,
    /// 隠す追加した worktree（`hidden_worktrees`）。
    hidden: std::collections::HashSet<String>,
}

impl Sources {
    fn read() -> Self {
        let data = bookmarks::data();
        let roots = Roots::new(&data);
        let all = bookmarks::all_locations();
        Self {
            hidden: hidden_worktrees(&all),
            data,
            all,
            roots,
        }
    }

    fn paths_in(&self, category: &Category) -> Vec<String> {
        let mut paths = self.paths_with_worktrees(category);
        paths.retain(|l| !self.hidden.contains(l));
        paths
    }

    fn paths_with_worktrees(&self, category: &Category) -> Vec<String> {
        let data = &self.data;
        let all = || self.all.iter().cloned();
        // 場所の下のフォルダは、スキャンするフォルダの外のものだけ（左の木と同じ。スキャンした分は 🔍 の下に出す）。
        let outside_under = |host: Option<&str>, prefix: &str| -> Vec<String> {
            let under = format!("{prefix}/");
            all()
                .filter(|l| {
                    bookmarks::ssh_host(l).as_deref() == host
                        && !self.roots.contains(l)
                        && bookmarks::tree_path(l).starts_with(&under)
                })
                .collect()
        };
        match category {
            Category::All => all().collect(),
            Category::Local => all().filter(|l| bookmarks::ssh_host(l).is_none()).collect(),
            Category::Host(h) => all()
                .filter(|l| bookmarks::ssh_host(l).as_ref() == Some(h))
                .collect(),
            Category::Favorites => data
                .items
                .iter()
                .filter(|b| b.favorite)
                .map(|b| b.path.clone())
                .collect(),
            Category::Group(g) => data
                .items
                .iter()
                .filter(|b| b.group.as_ref() == Some(g))
                .map(|b| b.path.clone())
                .collect(),
            Category::Scan(root) => bookmarks::scanned(root),
            Category::Folder(prefix) => outside_under(None, prefix),
            Category::HostFolder(host, prefix) => outside_under(Some(host), prefix),
            Category::ScanFolder(root, prefix) => {
                let under = format!("{prefix}/");
                bookmarks::scanned(root)
                    .into_iter()
                    .filter(|l| bookmarks::tree_path(l).starts_with(&under))
                    .collect()
            }
        }
    }
}

/// スキャンするフォルダ（どれかの下にあるか、を引く）。
struct Roots {
    /// (ホスト, フォルダのパス, 見つけたもの)。
    roots: Vec<(Option<String>, String, std::collections::HashSet<String>)>,
}

impl Roots {
    fn new(data: &bookmarks::Data) -> Self {
        Self {
            roots: data
                .scan_roots
                .iter()
                .map(|r| {
                    (
                        bookmarks::ssh_host(&r.path),
                        root_base(&r.path),
                        bookmarks::scanned(&r.path).into_iter().collect(),
                    )
                })
                .collect(),
        }
    }

    /// `location` がスキャンするフォルダの下にあるか（見つけたもの、またはパスがその下のもの）。
    fn contains(&self, location: &str) -> bool {
        let host = bookmarks::ssh_host(location);
        let path = bookmarks::tree_path(location);
        self.roots.iter().any(|(h, base, found)| {
            found.contains(location)
                || (*h == host && (path == *base || path.starts_with(&format!("{base}/"))))
        })
    }
}

/// スキャンするフォルダのパス（手元なら `~` を広げる。比べるため）。
fn root_base(root: &str) -> String {
    match bookmarks::ssh_host(root) {
        Some(_) => bookmarks::tree_path(root).trim_end_matches('/').to_owned(),
        None => bookmarks::expand(&bookmarks::tree_path(root))
            .to_string_lossy()
            .trim_end_matches('/')
            .to_owned(),
    }
}

/// SSH 先のパスの見せ方（`/~/prj` は `~/prj`、Windows の SSH 先の `/C:/src` は `C:/src`）。
pub(crate) fn remote_title(path: &str) -> String {
    // 頭の 1 文字を除いたもの（多バイト文字で始まる相対パスでも落ちないよう、文字で数える）。
    let rest = path.chars().next().map_or("", |c| &path[c.len_utf8()..]);
    let b = rest.as_bytes();
    if path.starts_with("/~") || (b.len() >= 2 && b[0].is_ascii_alphabetic() && b[1] == b':') {
        rest.to_owned()
    } else {
        path.to_owned()
    }
}

/// 左の木の節（分類と、その下の節）。
struct Node {
    title: String,
    category: Category,
    /// 短くした名前なら、元のパス（ツールチップ）。
    tip: Option<String>,
    children: Vec<Node>,
}

/// リポジトリのあるフォルダの階層（macOS 版の `folderTree`）。`repositories` はリポジトリのパス（`base` の下）。
/// リポジトリの入っているフォルダとその上のフォルダを節にし、枝分かれもリポジトリもない途中のフォルダは 1 つに
/// まとめる（`a/b`）。一番上の節の名前は `title`（フルパスから）、その下はひとつ上からの相対。
fn folder_tree(
    repositories: &[String],
    base: &str,
    category: &dyn Fn(String) -> Category,
    title: &dyn Fn(&str) -> String,
) -> Vec<Node> {
    #[derive(Default)]
    struct Trie {
        children: std::collections::BTreeMap<String, Trie>,
        repositories: usize,
    }
    let mut root = Trie::default();
    for path in repositories {
        let Some(i) = path.rfind('/') else { continue };
        let parent = &path[..i];
        if !(base.is_empty() || parent == base || parent.starts_with(&format!("{base}/"))) {
            continue;
        }
        let mut node = &mut root;
        for part in parent[base.len()..].split('/').filter(|p| !p.is_empty()) {
            node = node.children.entry(part.to_owned()).or_default();
        }
        node.repositories += 1;
    }
    /// 枝分かれもリポジトリもない途中のフォルダを降りる。
    fn only_child(node: &Trie) -> Option<(&String, &Trie)> {
        (node.repositories == 0 && node.children.len() == 1)
            .then(|| node.children.iter().next())
            .flatten()
    }
    fn make(
        node: &Trie,
        prefix: &str,
        top: bool,
        category: &dyn Fn(String) -> Category,
        title: &dyn Fn(&str) -> String,
    ) -> Vec<Node> {
        let mut names: Vec<&String> = node.children.keys().collect();
        names.sort_by(|a, b| crate::patches::natural(a, b));
        names
            .into_iter()
            .map(|name| {
                let mut child = &node.children[name];
                let mut path = format!("{prefix}/{name}");
                let mut label = name.clone();
                while let Some((next, grand)) = only_child(child) {
                    path.push('/');
                    path.push_str(next);
                    label.push('/');
                    label.push_str(next);
                    child = grand;
                }
                let full = title(&path);
                Node {
                    title: if top { full.clone() } else { label },
                    category: category(path.clone()),
                    tip: Some(full),
                    children: make(child, &path, false, category, title),
                }
            })
            .collect()
    }
    // 一番上（`base` の直下）は、枝分かれがなければそのまま下の節に降りる。
    let mut start = &root;
    let mut prefix = base.to_owned();
    while let Some((next, child)) = only_child(start) {
        prefix.push('/');
        prefix.push_str(next);
        start = child;
    }
    if prefix == base {
        return make(start, base, base.is_empty(), category, title);
    }
    // まとめた途中のフォルダを 1 つの節にする（リポジトリが散っていれば、その下を枝に）。
    let full = title(&prefix);
    let label = if base.is_empty() {
        full.clone()
    } else {
        prefix[base.len() + 1..].to_owned()
    };
    vec![Node {
        title: label,
        category: category(prefix.clone()),
        tip: Some(full),
        children: make(start, &prefix, false, category, title),
    }]
}

/// 左の節の印（macOS 版の tray・star・laptop・network・magnifier・folder にあたるアイコン）。テーマにあるものを
/// 選び、どれもなければ None。
fn symbol(widget: &impl IsA<gtk::Widget>, category: &Category) -> Option<&'static str> {
    let candidates: &[&str] = match category {
        Category::All => &[
            "mail-inbox-symbolic",
            "inbox-symbolic",
            "view-list-symbolic",
        ],
        Category::Favorites => &["starred-symbolic", "non-starred-symbolic"],
        Category::Local => &["computer-symbolic", "laptop-symbolic"],
        Category::Host(_) => &["network-server-symbolic", "network-workgroup-symbolic"],
        Category::Scan(_) => &["system-search-symbolic", "edit-find-symbolic"],
        Category::Group(_)
        | Category::Folder(_)
        | Category::HostFolder(..)
        | Category::ScanFolder(..) => &["folder-symbolic"],
    };
    let theme = gtk::IconTheme::for_display(&widget.display());
    candidates.iter().copied().find(|name| theme.has_icon(name))
}

/// `nodes` とその下の節のツールチップの前に `host:` を付ける。
fn prefix_tips(nodes: &mut [Node], host: &str) {
    for n in nodes {
        if let Some(tip) = &n.tip {
            n.tip = Some(format!("{host}:{tip}"));
        }
        prefix_tips(&mut n.children, host);
    }
}

// 行の中身（Quick Open と共通）

fn esc(s: &str) -> String {
    glib::markup_escape_text(s).to_string()
}

/// 名前の行: 色ラベルの丸、お気に入りの ★、表示名（見つからなければ薄く）。
pub fn name_markup(location: &str) -> String {
    name_markup_in(&bookmarks::data(), location)
}

/// `name_markup` の、読んだブックマークから引く形（たくさんの行を描くとき用）。
pub fn name_markup_in(data: &bookmarks::Data, location: &str) -> String {
    let bookmark = data.items.iter().find(|b| b.path == location);
    let mut out = String::new();
    if let Some(color) = bookmarks::color(bookmark.and_then(|b| b.color.as_deref())) {
        out.push_str(&format!("<span foreground=\"{color}\">●</span> "));
    }
    if bookmark.is_some_and(|b| b.favorite) {
        out.push_str("★ ");
    }
    let name = esc(&bookmarks::display_name_in(data, location));
    if bookmarks::is_repository(location) {
        out.push_str(&format!("<b>{name}</b>"));
    } else {
        out.push_str(&format!("<b><span fgalpha=\"45%\">{name}</span></b>"));
    }
    out
}

/// 名前の下の行: パス（ホームの下は ~。見つからなければそう書く）。
pub fn path_text(location: &str) -> String {
    if amonhen_remote::location::is_remote(location) {
        location.to_owned()
    } else if bookmarks::is_repository(location) {
        bookmarks::tilde(location)
    } else {
        tr!("Not found — {path}", path = location)
    }
}

/// ブランチの列。
pub fn branch_text(location: &str) -> String {
    if amonhen_remote::location::is_remote(location) {
        return "—".into();
    }
    if !bookmarks::is_repository(location) {
        return String::new();
    }
    match bookmarks::peek(location) {
        Some(peek) => peek.branch.unwrap_or_else(|| "detached".into()),
        None => bookmarks::head_branch(location).unwrap_or_default(),
    }
}

/// リポジトリの一覧の小さい形（ツールバーの一覧・Quick Open。macOS 版の `RepositoryCell`）の、ブランチと状態を
/// 出す。SSH 先・daemon 越しはどちらも空、見つからないものは状態も空（名前の下に「見つかりません」と出る）。
/// 状態の説明（変更のあるファイル・上流との差・Fetch の失敗）は行の全体 `row` に付ける。
pub fn show_compact(branch: &gtk::Label, state: &gtk::Label, row: &gtk::Widget, location: &str) {
    install_state_css();
    state.set_tooltip_text(None);
    if amonhen_remote::location::is_remote(location) || !bookmarks::is_repository(location) {
        branch.set_text("");
        state.set_text("");
        row.set_tooltip_text(None);
        return;
    }
    branch.set_text(&branch_text(location));
    let (text, class, _) = state_text(location, false);
    state.set_text(&text);
    for c in STATE_CLASSES {
        if c == class {
            state.add_css_class(c);
        } else {
            state.remove_css_class(c);
        }
    }
    row.set_tooltip_text(row_tip(location).as_deref());
}

/// 行（名前のセル・小さい一覧の行）の説明: Fetch に失敗していればその訳を先に、変更と上流との差を続ける
/// （macOS 版の `RepositoryCell` の toolTip）。SSH 先・daemon 越しと見つからないものにはない。
fn row_tip(location: &str) -> Option<String> {
    if amonhen_remote::location::is_remote(location) || !bookmarks::is_repository(location) {
        return None;
    }
    let peek = bookmarks::peek(location).map(|p| peek_tip(&p));
    match bookmarks::fetch_error(location) {
        Some(e) => Some(
            std::iter::once(tr!("Fetch failed: {error}", error = e))
                .chain(peek)
                .collect::<Vec<_>>()
                .join("\n"),
        ),
        None => peek,
    }
}

/// 表のセルの部品 `cell` が載っている行の部品（右クリックした行を囲む）。
pub fn row_widget(cell: &gtk::Widget) -> Option<gtk::Widget> {
    let mut widget = cell.parent();
    while let Some(w) = widget {
        if w.css_name() == "row" {
            return Some(w);
        }
        widget = w.parent();
    }
    None
}

/// 状態の文字の色（CSS のクラス）。選んだ行の上ではテーマの選択の文字の色にする（強調色の地の上でも読める。
/// macOS 版の強調した行と同じ）。
const STATE_CLASSES: [&str; 3] = ["repo-state-error", "repo-state-changed", "dim-label"];

/// 状態の列を `label` に出す（文字・色・説明）。`check` は変更も差もないときの ✓（一覧の列だけ）。
pub fn show_state(label: &gtk::Label, location: &str, check: bool) {
    install_state_css();
    let (text, class, tip) = state_text(location, check);
    label.set_text(&text);
    for c in STATE_CLASSES {
        if c == class {
            label.add_css_class(c);
        } else {
            label.remove_css_class(c);
        }
    }
    label.set_tooltip_text(tip.as_deref());
}

fn install_state_css() {
    thread_local! {
        static DONE: Cell<bool> = const { Cell::new(false) };
    }
    if DONE.with(|d| d.replace(true)) {
        return;
    }
    let provider = gtk::CssProvider::new();
    provider.load_from_string(
        ".repo-state-error { color: #e01b24; } \
         .repo-state-changed { color: #e66100; } \
         row:selected .repo-state-error, row:selected .repo-state-changed { color: inherit; } \
         row.repo-clicked { box-shadow: inset 0 0 0 2px @accent_color; }",
    );
    if let Some(display) = gtk::gdk::Display::default() {
        gtk::style_context_add_provider_for_display(
            &display,
            &provider,
            gtk::STYLE_PROVIDER_PRIORITY_APPLICATION,
        );
    }
}

/// 状態の列の文字・色のクラス・説明（ツールチップ）。
fn state_text(location: &str, check: bool) -> (String, &'static str, Option<String>) {
    if amonhen_remote::location::is_remote(location) {
        // SSH 先・daemon 越しは、開くまで状態を読まない。
        let text = if bookmarks::ssh_host(location).is_some() {
            "SSH"
        } else {
            "daemon"
        };
        return (
            text.to_owned(),
            "dim-label",
            Some(tr!("The status isn’t read until you open it")),
        );
    }
    if !bookmarks::is_repository(location) {
        return (tr!("Not found"), "repo-state-error", None);
    }
    let peek = bookmarks::peek(location);
    let mut parts = Vec::new();
    let fetch_error = bookmarks::fetch_error(location);
    if fetch_error.is_some() {
        parts.push(tr!("Fetch failed"));
    }
    if bookmarks::is_fetching(location) {
        parts.push(tr!("Fetching…"));
    }
    if let Some(peek) = &peek {
        // ✓ は状態だけを見る（fetch 中でも「Fetching…  ✓」。macOS 版と同じ）。
        let before = parts.len();
        if peek.changed > 0 {
            parts.push(tr!("Changes {count}", count = peek.changed));
        }
        if peek.ahead > 0 {
            parts.push(format!("↑{}", peek.ahead));
        }
        if peek.behind > 0 {
            parts.push(format!("↓{}", peek.behind));
        }
        if parts.len() == before && check {
            parts.push("✓".into());
        }
    }
    let class = if fetch_error.is_some() {
        "repo-state-error"
    } else if peek.as_ref().is_some_and(|p| p.changed > 0) {
        "repo-state-changed"
    } else {
        "dim-label"
    };
    let text = parts.join("  ");
    // Fetch に失敗していれば、その訳だけを出す（macOS 版と同じ）。
    if let Some(e) = fetch_error {
        return (text, class, Some(tr!("Fetch failed: {error}", error = e)));
    }
    let tip = peek.as_ref().map(peek_tip);
    (text, class, tip)
}

/// 変更のあるファイルと、上流との差の説明（状態のツールチップ）。
fn peek_tip(p: &amonhen_backend_cli::Peek) -> String {
    [
        if p.changed > 0 {
            tr!("{count} files with changes", count = p.changed)
        } else {
            tr!("No changes")
        },
        if p.upstream {
            tr!(
                "{ahead} ahead of the upstream, {behind} behind",
                ahead = p.ahead,
                behind = p.behind
            )
        } else {
            tr!("No upstream")
        },
    ]
    .join("\n")
}

/// 最後のコミットの列（いつ — 件名）とツールチップ（件名と日時）。
fn commit_text(location: &str) -> (String, Option<String>) {
    if amonhen_remote::location::is_remote(location) {
        return ("—".into(), None);
    }
    match bookmarks::peek(location).and_then(|p| p.last_commit) {
        Some((time, subject)) => {
            let date = crate::titles::date_time(time, false);
            (
                format!("{} — {subject}", crate::stashes::ago(time)),
                Some(format!("{subject}\n{date}")),
            )
        }
        None => (String::new(), None),
    }
}

fn opened_text(opened: Option<i64>) -> String {
    opened.map_or_else(|| "—".into(), crate::stashes::ago)
}

/// 列。
#[derive(Clone, Copy, PartialEq, Eq, Hash)]
enum Column {
    Name,
    Branch,
    Status,
    Commit,
    Opened,
}

/// 表のセル（行の状態が届いたら、同じ場所のセルだけを描き直す）。
struct CellView {
    column: Column,
    title: gtk::Label,
    sub: gtk::Label,
    location: RefCell<String>,
    /// 一覧を作り直したときに読んだブックマークと開いた日時（セルごとに読み直さない）。
    keys: Rc<RefCell<SortKeys>>,
}

impl CellView {
    fn render(&self) {
        let location = self.location.borrow().clone();
        let keys = self.keys.borrow();
        match self.column {
            Column::Name => {
                self.title
                    .set_markup(&name_markup_in(&keys.data, &location));
                self.sub.set_text(&path_text(&location));
                let tip = row_tip(&location);
                self.title.set_tooltip_text(tip.as_deref());
                self.sub.set_tooltip_text(tip.as_deref());
            }
            Column::Branch => self.title.set_text(&branch_text(&location)),
            Column::Status => {
                show_state(&self.title, &location, true);
            }
            Column::Commit => {
                let (text, tip) = commit_text(&location);
                self.title.set_text(&text);
                self.title.set_tooltip_text(tip.as_deref());
            }
            Column::Opened => self
                .title
                .set_text(&opened_text(keys.opened.get(&location).copied())),
        }
    }
}

pub struct Browser {
    /// ページの中身（タブに入れる）。
    pub root: gtk::Paned,
    open: Open,
    /// このページを置き換えずに開く（Quick Open・Clone は、ページの隣の新しいタブに開く。macOS 版と同じ）。
    beside: Open,
    category: RefCell<Category>,
    side: gtk::ListBox,
    /// 左の行ごとの分類と見出し。
    side_rows: RefCell<Vec<Side>>,
    /// 左の行ごとの深さと、開け閉めできるか（← → で使う）。
    side_shape_rows: RefCell<Vec<(i32, bool)>>,
    /// 開いている節の鍵。
    expanded: RefCell<std::collections::HashSet<String>>,
    rebuilding: Cell<bool>,
    filter: gtk::SearchEntry,
    model: gtk::StringList,
    selection: gtk::MultiSelection,
    view: gtk::ColumnView,
    cells: RefCell<Vec<Rc<CellView>>>,
    scanning: gtk::Spinner,
    add: gtk::Button,
    /// 並べ替えとセルの描画に使う、行ごとの値（一覧を作り直すたびに読む）。
    sort_keys: Rc<RefCell<SortKeys>>,
    /// 左の木の形（節・名前・数・開き方・選び）。変わらなければ作り直さない（macOS 版と同じ）。
    side_shape: RefCell<String>,
    /// ブックマークの知らせをまとめて読み直す（0.1 秒待つ。macOS 版と同じ）。
    pending_reload: RefCell<Option<glib::SourceId>>,
}

thread_local! {
    /// 最後に作ったページ（確認用の `--menu-row`）。
    static BROWSER: RefCell<std::rc::Weak<Browser>> = RefCell::default();
}

/// `--repositories --menu-row <row> [--menu-item <title>]`: 行の右クリックのメニューを出すか、その項目を選ぶ
/// （確認用。下に開くメニューの中は ` > ` でつなぐ）。
pub fn debug_menu(row: u32, item: Option<String>) {
    let Some(b) = BROWSER.with(|w| w.borrow().upgrade()) else {
        return;
    };
    b.selection.select_item(row, true);
    let items = b.row_menu(row);
    match item {
        Some(title) => {
            if !menu::activate(&items, &title) {
                eprintln!("項目がない: {title}\n{}", menu::titles(&items).join("\n"));
            }
        }
        None => menu::popup(&b.view, 200.0, 140.0 + row as f64 * 52.0, items),
    }
}

/// リポジトリのページの中身を作る。`group` にページのアクション（Quick Open・Clone）を入れる。返したものは
/// ページを閉じるまで持っておく（ブックマークの知らせは、それを手放すと止まる）。
pub fn page(app: &gtk::Application, open: Open, group: &gio::SimpleActionGroup) -> Rc<Browser> {
    let a = app.clone();
    let beside: Open = Rc::new(move |location, place| crate::tabs::open(&a, location, place));
    let browser = Browser::new(open, beside);
    BROWSER.with(|w| *w.borrow_mut() = Rc::downgrade(&browser));
    browser.install_actions(app, group);
    bookmarks::refresh();
    bookmarks::forget_peeks();
    bookmarks::rescan();
    browser.reload();
    // 始めた知らせは聞き手を足す前に出ているので、ここで回す（macOS 版と同じ）。
    browser.scanning.set_visible(bookmarks::is_scanning());
    browser.scanning.set_spinning(bookmarks::is_scanning());
    // ページを閉じるまで知らせを受ける。
    let weak = Rc::downgrade(&browser);
    bookmarks::connect(move |path| {
        let Some(b) = weak.upgrade() else {
            return false;
        };
        match path {
            Some(p) => b.row_changed(p),
            None => b.bookmarks_changed(),
        }
        true
    });
    browser
}

impl Browser {
    fn new(open: Open, beside: Open) -> Rc<Self> {
        // 左: 分類と、下の ＋。
        let side = gtk::ListBox::new();
        side.add_css_class("navigation-sidebar");
        side.set_selection_mode(gtk::SelectionMode::Single);
        let side_scrolled = gtk::ScrolledWindow::builder()
            .child(&side)
            .hscrollbar_policy(gtk::PolicyType::Never)
            .vexpand(true)
            .build();
        // ＋ の印と「Add」（macOS 版の、枠のないプルダウン）。
        let add_content = gtk::Box::new(gtk::Orientation::Horizontal, 4);
        add_content.append(&gtk::Image::from_icon_name("list-add-symbolic"));
        add_content.append(&gtk::Label::new(Some(&tr!("Add"))));
        let add = gtk::Button::builder().child(&add_content).build();
        add.add_css_class("flat");
        add.set_tooltip_text(Some(&tr!(
            "Add repositories, SSH connections, groups and folders to scan"
        )));
        let scanning = gtk::Spinner::new();
        scanning.set_visible(false);
        let bar = gtk::Box::new(gtk::Orientation::Horizontal, 6);
        bar.set_margin_start(6);
        bar.set_margin_end(6);
        bar.set_margin_top(4);
        bar.set_margin_bottom(6);
        bar.append(&add);
        bar.append(&scanning);
        let left = gtk::Box::new(gtk::Orientation::Vertical, 0);
        left.append(&side_scrolled);
        left.append(&bar);
        // 左は 200 より狭くしない（macOS 版と同じ）。
        left.set_size_request(SIDEBAR_MIN, -1);

        // 右: 絞り込みと一覧だけ（開くのはダブルクリックと Enter、加えるのは左の ＋ と右クリック）。
        let filter = gtk::SearchEntry::new();
        filter.set_placeholder_text(Some(&tr!("Filter by name or path")));
        filter.set_margin_top(10);
        filter.set_margin_bottom(8);
        filter.set_margin_start(12);
        filter.set_margin_end(12);
        let model = gtk::StringList::new(&[]);
        let view = gtk::ColumnView::new(None::<gtk::MultiSelection>);
        view.set_show_row_separators(false);
        // 1 行おきに地の色を変える（macOS 版の `usesAlternatingRowBackgroundColors`）。
        view.add_css_class("zebra");
        let sorted = gtk::SortListModel::new(Some(model.clone()), view.sorter());
        let selection = gtk::MultiSelection::new(Some(sorted));
        view.set_model(Some(&selection));
        let table = gtk::ScrolledWindow::builder()
            .child(&view)
            .vexpand(true)
            .hexpand(true)
            .build();
        let right = gtk::Box::new(gtk::Orientation::Vertical, 0);
        right.append(&filter);
        right.append(&table);

        let paned = gtk::Paned::new(gtk::Orientation::Horizontal);
        paned.set_start_child(Some(&left));
        paned.set_end_child(Some(&right));
        paned.set_resize_start_child(false);
        paned.set_shrink_start_child(false);
        // 左右の境目は覚えておく（macOS 版と同じ）。
        let split = crate::settings::string(SPLIT_KEY)
            .and_then(|s| s.parse::<i32>().ok())
            .filter(|&p| p >= SIDEBAR_MIN)
            .unwrap_or(250);
        paned.set_position(split);
        paned.connect_position_notify(|p| {
            if p.position() >= SIDEBAR_MIN {
                crate::settings::set_string(SPLIT_KEY, &p.position().to_string());
            }
        });

        let saved = crate::settings::string(CATEGORY_KEY)
            .and_then(|k| Category::from_key(&k))
            .unwrap_or(Category::All);
        let browser = Rc::new(Self {
            root: paned,
            open,
            beside,
            side_shape: RefCell::default(),
            pending_reload: RefCell::default(),
            category: RefCell::new(saved),
            side,
            side_rows: RefCell::default(),
            side_shape_rows: RefCell::default(),
            expanded: RefCell::new(saved_expanded()),
            rebuilding: Cell::new(false),
            filter,
            model,
            selection,
            view,
            cells: RefCell::default(),
            scanning,
            add,
            sort_keys: Rc::default(),
        });
        browser.build_columns();
        browser.connect();
        browser
    }

    /// ページのある窓（ページは窓にある間にしか操作できない）。
    fn window(&self) -> gtk::Window {
        self.root.root().and_downcast().expect("ページが窓にない")
    }

    /// Settings の窓を出して、`target`（`settings::select` の形）を選ぶ。
    fn show_settings(&self, target: &str) {
        crate::settings::show(&self.root);
        crate::settings::select(target);
    }

    /// 絞り込みの欄に入る（ページを前に出したとき）。
    pub fn focus_filter(&self) {
        self.filter.grab_focus();
    }

    /// 列（名前とパス・ブランチ・状態・最後のコミット・開いた日時）。見出しを押すと並べ替える（既定は開いた順）。
    /// 並べ替えた列と向き・列の幅は覚えておく（macOS 版と同じ）。
    fn build_columns(self: &Rc<Self>) {
        let mut columns = [
            (Column::Name, "name", tr!("Name"), None),
            (Column::Branch, "branch", tr!("Branch"), Some(150)),
            (Column::Status, "status", tr!("Status"), Some(100)),
            (Column::Commit, "commit", tr!("Last Commit"), Some(300)),
            (Column::Opened, "opened", tr!("Opened"), Some(100)),
        ];
        // 覚えている並びで（見出しをドラッグして変える。macOS 版と同じ）。覚えていない列は後ろに。
        let order = crate::settings::string(COLUMN_ORDER_KEY).unwrap_or_default();
        let order: Vec<&str> = order.split(',').collect();
        columns
            .sort_by_key(|(_, id, ..)| order.iter().position(|o| o == id).unwrap_or(order.len()));
        let count = columns.len() as u32;
        let widths: serde_json::Map<String, serde_json::Value> =
            crate::settings::string(COLUMN_WIDTHS_KEY)
                .and_then(|s| serde_json::from_str(&s).ok())
                .unwrap_or_default();
        let sort_key = crate::settings::string(SORT_KEY).unwrap_or_else(|| "opened".to_owned());
        let mut sorted = None;
        let mut opened = None;
        for (kind, id, title, width) in columns {
            let width = width.map(|w| {
                widths
                    .get(id)
                    .and_then(serde_json::Value::as_i64)
                    .map_or(w, |w| w.max(40) as i32)
            });
            let factory = gtk::SignalListItemFactory::new();
            let weak = Rc::downgrade(self);
            factory.connect_setup(move |_, item| {
                let Some(b) = weak.upgrade() else { return };
                let item = item.downcast_ref::<gtk::ListItem>().expect("ListItem");
                let title = gtk::Label::new(None);
                title.set_xalign(0.0);
                title.set_ellipsize(gtk::pango::EllipsizeMode::End);
                let sub = gtk::Label::new(None);
                sub.set_xalign(0.0);
                sub.set_ellipsize(gtk::pango::EllipsizeMode::Middle);
                sub.add_css_class("caption");
                sub.add_css_class("dim-label");
                sub.set_visible(kind == Column::Name);
                if kind != Column::Name {
                    title.add_css_class("caption");
                }
                // 最後のコミットと開いた日時は薄い文字（ブランチは普通の文字。状態は自分で色を付ける。macOS 版と
                // 同じ）。
                if matches!(kind, Column::Commit | Column::Opened) {
                    title.add_css_class("dim-label");
                }
                let cell = gtk::Box::new(gtk::Orientation::Vertical, 1);
                cell.set_valign(gtk::Align::Center);
                cell.set_height_request(36);
                cell.set_margin_start(4);
                cell.set_margin_end(4);
                cell.append(&title);
                cell.append(&sub);
                // 右クリックで、その行のメニュー。選びは変えない: 選んでいない行なら、その行だけに効き、メニュー
                // を出している間は行を枠で囲む（macOS 版の clickedRow）。
                let click = gtk::GestureClick::new();
                click.set_button(gtk::gdk::BUTTON_SECONDARY);
                let (w, list_item) = (Rc::downgrade(&b), item.downgrade());
                click.connect_pressed(move |gesture, _, x, y| {
                    let (Some(b), Some(item)) = (w.upgrade(), list_item.upgrade()) else {
                        return;
                    };
                    let row = item.position();
                    if row == gtk::INVALID_LIST_POSITION {
                        return;
                    }
                    let Some(widget) = gesture.widget() else {
                        return;
                    };
                    let outlined = (!b.selection.is_selected(row))
                        .then(|| row_widget(&widget))
                        .flatten();
                    if let Some(popover) = menu::popup_returning(&widget, x, y, b.row_menu(row))
                        && let Some(outlined) = outlined
                    {
                        outlined.add_css_class("repo-clicked");
                        popover.connect_closed(move |_| outlined.remove_css_class("repo-clicked"));
                    }
                });
                cell.add_controller(click);
                // 行を左のお気に入り・グループへドラッグして入れる（選んだ行の上からなら、選んだものすべて。
                // macOS 版と同じ）。
                let drag = gtk::DragSource::new();
                drag.set_actions(gtk::gdk::DragAction::MOVE);
                let (w, list_item) = (Rc::downgrade(&b), item.downgrade());
                drag.connect_prepare(move |_, _, _| {
                    let (b, item) = (w.upgrade()?, list_item.upgrade()?);
                    let row = item.position();
                    if row == gtk::INVALID_LIST_POSITION {
                        return None;
                    }
                    let drag = RepositoriesDrag(b.targets(row));
                    Some(gtk::gdk::ContentProvider::for_value(&drag.to_value()))
                });
                cell.add_controller(drag);
                item.set_child(Some(&cell));
                let view = Rc::new(CellView {
                    column: kind,
                    title,
                    sub,
                    location: RefCell::default(),
                    keys: b.sort_keys.clone(),
                });
                // 消えたセルの分は、作るたびに片づける。
                let mut cells = b.cells.borrow_mut();
                cells.retain(|c| c.title.parent().is_some());
                cells.push(view);
            });
            let weak = Rc::downgrade(self);
            factory.connect_bind(move |_, item| {
                let Some(b) = weak.upgrade() else { return };
                let item = item.downcast_ref::<gtk::ListItem>().expect("ListItem");
                if kind == Column::Name {
                    crate::stripe_rows(item);
                }
                let Some(location) = item
                    .item()
                    .and_downcast::<gtk::StringObject>()
                    .map(|s| s.string().to_string())
                else {
                    return;
                };
                // setup で作ったセル（見出しの文字の部品で見分ける）。
                let label = item
                    .child()
                    .and_then(|c| c.first_child())
                    .and_downcast::<gtk::Label>();
                let cell =
                    label.and_then(|l| b.cells.borrow().iter().find(|c| c.title == l).cloned());
                if let Some(cell) = cell {
                    *cell.location.borrow_mut() = location;
                    cell.render();
                }
            });
            let column = gtk::ColumnViewColumn::new(Some(&title), Some(factory));
            column.set_id(Some(id));
            match width {
                Some(w) => {
                    column.set_fixed_width(w);
                    column.set_resizable(true);
                    column.connect_fixed_width_notify(move |c| {
                        let mut widths: serde_json::Map<String, serde_json::Value> =
                            crate::settings::string(COLUMN_WIDTHS_KEY)
                                .and_then(|s| serde_json::from_str(&s).ok())
                                .unwrap_or_default();
                        widths.insert(id.to_owned(), c.fixed_width().into());
                        crate::settings::set_string(
                            COLUMN_WIDTHS_KEY,
                            &serde_json::Value::Object(widths).to_string(),
                        );
                    });
                }
                None => column.set_expand(true),
            }
            column.set_sorter(Some(&sorter(
                kind,
                self.view.downgrade(),
                self.sort_keys.clone(),
            )));
            if kind == Column::Opened {
                opened = Some(column.clone());
            }
            if id == sort_key {
                sorted = Some(column.clone());
            }
            self.view.append_column(&column);
        }
        // 動かすと、いったん外してから入れ直す。全部そろったときに覚える。
        self.view
            .columns()
            .connect_items_changed(move |list, _, _, _| {
                if list.n_items() == count {
                    let ids: Vec<String> = (0..count)
                        .filter_map(|i| list.item(i).and_downcast::<gtk::ColumnViewColumn>())
                        .filter_map(|c| c.id().map(|id| id.to_string()))
                        .collect();
                    crate::settings::set_string(COLUMN_ORDER_KEY, &ids.join(","));
                }
            });
        match sorted {
            Some(column) => {
                let ascending =
                    crate::settings::string(SORT_ASCENDING_KEY).as_deref() == Some("true");
                self.view.sort_by_column(
                    Some(&column),
                    if ascending {
                        gtk::SortType::Ascending
                    } else {
                        gtk::SortType::Descending
                    },
                );
            }
            None => self
                .view
                .sort_by_column(opened.as_ref(), gtk::SortType::Descending),
        }
        // 見出しの説明（macOS 版の `headerToolTip`）。列の見出しの部品は表の見出しの行の子に、今の列の順に並ぶ
        // （並べ替えた列にも、その列の説明を付ける）。
        let tip = |id: &str| match id {
            "branch" => Some(tr!("Current branch")),
            "status" => Some(tr!(
                "Changes n: files with changes\n↑ commits ahead of the upstream · ↓ commits behind it\n✓ no changes and same as the upstream"
            )),
            "commit" => Some(tr!("Date and subject of the last commit")),
            "opened" => Some(tr!("When you last opened it in this app (— if never)")),
            _ => None,
        };
        let titles = std::iter::successors(
            self.view.first_child().and_then(|h| h.first_child()),
            gtk::Widget::next_sibling,
        )
        .filter(|w| w.type_().name() == "GtkColumnViewTitle");
        let columns = self.view.columns();
        for (i, title) in titles.enumerate() {
            let id = columns
                .item(i as u32)
                .and_downcast::<gtk::ColumnViewColumn>()
                .and_then(|c| c.id());
            title.set_tooltip_text(id.and_then(|id| tip(&id)).as_deref());
        }
        // 並べ替えを変えたら覚える。Status・Last Commit・Opened は、初めて押したとき新しい順・多い順にする（名前と
        // ブランチは昇順。macOS 版の列の `sortDescriptorPrototype` と同じ）。
        if let Some(sorter) = self.view.sorter().and_downcast::<gtk::ColumnViewSorter>() {
            let last = RefCell::new(sorter.primary_sort_column().and_then(|c| c.id()));
            let view = self.view.downgrade();
            sorter.connect_changed(move |s, _| {
                let column = s.primary_sort_column();
                let id = column.as_ref().and_then(|c| c.id());
                let switched = *last.borrow() != id;
                last.replace(id.clone());
                if switched
                    && s.primary_sort_order() == gtk::SortType::Ascending
                    && id.as_deref().is_some_and(descending_first)
                {
                    let view = view.clone();
                    glib::idle_add_local_once(move || {
                        if let Some(view) = view.upgrade() {
                            view.sort_by_column(column.as_ref(), gtk::SortType::Descending);
                        }
                    });
                    return;
                }
                if let Some(id) = id {
                    crate::settings::set_string(SORT_KEY, &id);
                    crate::settings::set_bool(
                        SORT_ASCENDING_KEY,
                        s.primary_sort_order() == gtk::SortType::Ascending,
                    );
                }
            });
        }
    }

    fn connect(self: &Rc<Self>) {
        let weak = Rc::downgrade(self);
        self.side.connect_row_selected(move |_, row| {
            let (Some(b), Some(row)) = (weak.upgrade(), row) else {
                return;
            };
            if b.rebuilding.get() {
                return;
            }
            let chosen = b
                .side_rows
                .borrow()
                .get(row.index() as usize)
                .and_then(|s| s.category().cloned());
            if let Some(chosen) = chosen
                && chosen != *b.category.borrow()
            {
                b.set_category(chosen);
                b.reload_table();
            }
        });
        // 見出しを押すと、中を隠す・出す。
        let weak = Rc::downgrade(self);
        self.side.connect_row_activated(move |_, row| {
            let Some(b) = weak.upgrade() else { return };
            let index = row.index();
            let side = b.side_rows.borrow().get(index as usize).cloned();
            if let Some(side @ (Side::Places | Side::Groups)) = side {
                b.toggle_expanded(&side.key());
                // 作り直した見出しの行に戻す（Enter・Space で続けて開け閉めできるように）。
                if let Some(row) = b.side.row_at_index(index) {
                    row.grab_focus();
                }
            }
        });
        // ← → で節を開く・閉じる（macOS 版の NSOutlineView と同じ）。
        let keys = gtk::EventControllerKey::new();
        let weak = Rc::downgrade(self);
        keys.connect_key_pressed(move |_, key, _, modifiers| {
            let Some(b) = weak.upgrade() else {
                return glib::Propagation::Proceed;
            };
            if modifiers.intersects(
                gtk::gdk::ModifierType::CONTROL_MASK
                    | gtk::gdk::ModifierType::ALT_MASK
                    | gtk::gdk::ModifierType::SUPER_MASK,
            ) {
                return glib::Propagation::Proceed;
            }
            let handled = match key {
                gtk::gdk::Key::Right | gtk::gdk::Key::KP_Right => b.side_arrow(true),
                gtk::gdk::Key::Left | gtk::gdk::Key::KP_Left => b.side_arrow(false),
                _ => false,
            };
            if handled {
                glib::Propagation::Stop
            } else {
                glib::Propagation::Proceed
            }
        });
        self.side.add_controller(keys);
        // 左の右クリック: その分類のメニュー。
        let click = gtk::GestureClick::new();
        click.set_button(gtk::gdk::BUTTON_SECONDARY);
        let weak = Rc::downgrade(self);
        click.connect_pressed(move |_, _, x, y| {
            let Some(b) = weak.upgrade() else { return };
            let Some(row) = b.side.row_at_y(y as i32) else {
                return;
            };
            let index = row.index() as usize;
            let items = b.side_menu(index);
            menu::popup(&b.side, x, y, items);
        });
        self.side.add_controller(click);

        let weak = Rc::downgrade(self);
        self.add.connect_clicked(move |button| {
            let Some(b) = weak.upgrade() else { return };
            let h = button.height() as f64;
            menu::popup(button, 0.0, h, b.add_menu());
        });

        let weak = Rc::downgrade(self);
        self.filter.connect_search_changed(move |_| {
            if let Some(b) = weak.upgrade() {
                b.reload_table();
            }
        });
        // 絞り込みの欄から、↑↓ で行を選び、Enter で開く（Ctrl+Enter は新しい窓に。macOS 版の ⌘⏎）。
        let open_first = {
            let weak = Rc::downgrade(self);
            move |in_tab: bool| {
                if let Some(b) = weak.upgrade() {
                    let rows = b.selected_rows();
                    if let Some(&row) = rows.first() {
                        b.open_row(row, in_tab);
                    } else if b.selection.n_items() > 0 {
                        b.open_row(0, in_tab);
                    }
                }
            }
        };
        let o = open_first.clone();
        self.filter.connect_activate(move |_| o(true));
        // 欄の Enter より先に受ける。
        let keys = gtk::EventControllerKey::new();
        keys.set_propagation_phase(gtk::PropagationPhase::Capture);
        keys.connect_key_pressed(move |_, key, _, modifiers| match key {
            gtk::gdk::Key::Return | gtk::gdk::Key::KP_Enter
                if modifiers.contains(gtk::gdk::ModifierType::CONTROL_MASK) =>
            {
                open_first(false);
                glib::Propagation::Stop
            }
            _ => glib::Propagation::Proceed,
        });
        self.filter.add_controller(keys);
        // Esc: 打ってあれば消す（macOS 版と同じ）。
        self.filter.connect_stop_search(|f| f.set_text(""));
        let keys = gtk::EventControllerKey::new();
        let weak = Rc::downgrade(self);
        keys.connect_key_pressed(move |_, key, _, _| {
            let Some(b) = weak.upgrade() else {
                return glib::Propagation::Proceed;
            };
            let step = match key {
                gtk::gdk::Key::Down => 1i64,
                gtk::gdk::Key::Up => -1,
                _ => return glib::Propagation::Proceed,
            };
            let n = b.selection.n_items() as i64;
            if n == 0 {
                return glib::Propagation::Stop;
            }
            let current = b.selected_rows().first().map_or(-1, |&r| r as i64);
            let next = (current + step).clamp(0, n - 1) as u32;
            b.selection.select_item(next, true);
            b.view
                .scroll_to(next, None, gtk::ListScrollFlags::NONE, None);
            glib::Propagation::Stop
        });
        self.filter.add_controller(keys);
        // ダブルクリック・Enter で開く。Ctrl を押しながらなら新しい窓に（macOS 版の ⌘ と同じ）。開くときの
        // 知らせには押していたキーがないので、押したときに覚えておく。
        let ctrl = Rc::new(Cell::new(false));
        let click = gtk::GestureClick::new();
        click.set_propagation_phase(gtk::PropagationPhase::Capture);
        let c = ctrl.clone();
        click.connect_pressed(move |g, _, _, _| {
            c.set(
                g.current_event_state()
                    .contains(gtk::gdk::ModifierType::CONTROL_MASK),
            );
        });
        self.view.add_controller(click);
        let keys = gtk::EventControllerKey::new();
        keys.set_propagation_phase(gtk::PropagationPhase::Capture);
        let c = ctrl.clone();
        keys.connect_key_pressed(move |_, _, _, modifiers| {
            c.set(modifiers.contains(gtk::gdk::ModifierType::CONTROL_MASK));
            glib::Propagation::Proceed
        });
        self.view.add_controller(keys);
        let weak = Rc::downgrade(self);
        self.view.connect_activate(move |_, row| {
            if let Some(b) = weak.upgrade() {
                b.open_row(row, !ctrl.get());
            }
        });
    }

    /// ページのアクション（Quick Open・Clone）。窓のメニューから来るショートカットは、このページにも効く。
    fn install_actions(self: &Rc<Self>, app: &gtk::Application, group: &gio::SimpleActionGroup) {
        let quick = gio::SimpleAction::new("quick-open", None);
        let weak = Rc::downgrade(self);
        quick.connect_activate(move |_, _| {
            if let Some(b) = weak.upgrade() {
                crate::quickopen::show(Some(&b.window()), b.beside.clone());
            }
        });
        group.add_action(&quick);
        let clone = gio::SimpleAction::new("clone", None);
        let weak = Rc::downgrade(self);
        clone.connect_activate(move |_, _| {
            if let Some(b) = weak.upgrade() {
                b.clone_repository();
            }
        });
        group.add_action(&clone);
        // Ctrl+Shift+R: このページにいれば、絞り込みの欄へ。
        let repositories = gio::SimpleAction::new("repositories", None);
        let weak = Rc::downgrade(self);
        repositories.connect_activate(move |_, _| {
            if let Some(b) = weak.upgrade() {
                b.focus_filter();
            }
        });
        group.add_action(&repositories);
        let settings = gio::SimpleAction::new("settings", None);
        let weak = Rc::downgrade(self);
        settings.connect_activate(move |_, _| {
            if let Some(w) = weak
                .upgrade()
                .and_then(|b| b.window().downcast::<gtk::ApplicationWindow>().ok())
            {
                crate::settings::show(&w);
            }
        });
        group.add_action(&settings);
        // 起動したときにこのページしかなければ、ショートカットはまだ登録されていない。
        for (action, accel) in [
            ("win.quick-open", "<Control><Shift>o"),
            ("win.clone", "<Control><Alt>c"),
            ("win.repositories", "<Control><Shift>r"),
            ("win.settings", "<Control>comma"),
        ] {
            if app.accels_for_action(action).is_empty() {
                app.set_accels_for_action(action, &[accel]);
            }
        }
    }

    // 作り直す

    fn bookmarks_changed(self: &Rc<Self>) {
        self.scanning.set_visible(bookmarks::is_scanning());
        self.scanning.set_spinning(bookmarks::is_scanning());
        // 続けて来る知らせ（スキャンの途中など）は、まとめて 1 回読み直す。
        if let Some(id) = self.pending_reload.borrow_mut().take() {
            id.remove();
        }
        let w = Rc::downgrade(self);
        let id = glib::timeout_add_local_once(std::time::Duration::from_millis(100), move || {
            if let Some(b) = w.upgrade() {
                b.pending_reload.borrow_mut().take();
                b.reload();
            }
        });
        self.pending_reload.borrow_mut().replace(id);
    }

    /// 行の状態が変わった。その場所のセルだけ描き直す（並びは変えない。読めるたびに行が動くと選びにくい）。
    fn row_changed(&self, location: &str) {
        for cell in self.cells.borrow().iter() {
            if *cell.location.borrow() == location {
                cell.render();
            }
        }
    }

    fn reload(self: &Rc<Self>) {
        self.reload_sidebar();
        self.reload_table();
    }

    /// 左の木: すべて・お気に入り、場所（このコンピュータ・SSH のホストごと。その下にスキャンするフォルダ（🔍。その下は
    /// フォルダの階層）と、それ以外のリポジトリ（開いた・手で入れたもの）のあるフォルダの木）、グループ。
    fn side_tree(&self) -> Vec<(Side, Vec<Node>)> {
        let data = bookmarks::data();
        let all = bookmarks::all_locations();
        let roots = Roots::new(&data);
        let node = |title: String, category: Category, children: Vec<Node>| Node {
            title,
            category,
            tip: None,
            children,
        };
        // スキャンするフォルダ（🔍）と、その中のフォルダの木。
        let scan_nodes = |host: Option<&str>| -> Vec<Node> {
            data.scan_roots
                .iter()
                .filter(|r| bookmarks::ssh_host(&r.path).as_deref() == host)
                .map(|root| {
                    let base = root_base(&root.path);
                    let found: Vec<String> = bookmarks::scanned(&root.path)
                        .iter()
                        .map(|l| bookmarks::tree_path(l))
                        .collect();
                    // SSH 先は `~` のまま探すので、見つけたものが絶対パスで返ることがある。そのときは根から木にする。
                    let inside = format!("{base}/");
                    let under = found.iter().all(|p| p.starts_with(&inside));
                    let r = root.path.clone();
                    let children = folder_tree(
                        &found,
                        if under { &base } else { "" },
                        &|p| Category::ScanFolder(r.clone(), p),
                        &|p| match host {
                            Some(_) => remote_title(p),
                            None => bookmarks::tilde(p),
                        },
                    );
                    let title = match host {
                        Some(_) => remote_title(&bookmarks::tree_path(&root.path)),
                        None => bookmarks::tilde(&base),
                    };
                    Node {
                        tip: Some(tr!(
                            "Searches {path}",
                            path = host.map(|h| format!("{h}:")).unwrap_or_default() + &title
                        )),
                        title,
                        category: Category::Scan(root.path.clone()),
                        children,
                    }
                })
                .collect()
        };
        let outside = |host: Option<&str>| -> Vec<String> {
            all.iter()
                .filter(|l| bookmarks::ssh_host(l).as_deref() == host && !roots.contains(l))
                .map(|l| bookmarks::tree_path(l))
                .collect()
        };
        let mut local = scan_nodes(None);
        local.extend(folder_tree(
            &outside(None),
            "",
            &Category::Folder,
            &bookmarks::tilde,
        ));
        let mut places = vec![node(tr!("This Computer"), Category::Local, local)];
        let mut hosts: Vec<String> = all
            .iter()
            .filter_map(|l| bookmarks::ssh_host(l))
            .chain(
                data.scan_roots
                    .iter()
                    .filter_map(|r| bookmarks::ssh_host(&r.path)),
            )
            .collect();
        hosts.sort();
        hosts.dedup();
        for host in hosts {
            // ホームを知らなければ問い合わせる（分かったら木を作り直す。macOS 版と同じ）。
            bookmarks::learn_remote_home(&host);
            let mut children = scan_nodes(Some(&host));
            let h = host.clone();
            children.extend(folder_tree(
                &outside(Some(&host)),
                "",
                &move |p| Category::HostFolder(h.clone(), p),
                &remote_title,
            ));
            // SSH 先の下のフォルダーは、ツールチップを `host:パス` に（macOS 版と同じ。探すフォルダーの節は
            // 「Searches host:…」のまま、その下のフォルダーに付ける）。
            for child in &mut children {
                match child.category {
                    Category::Scan(_) => prefix_tips(&mut child.children, &host),
                    _ => prefix_tips(std::slice::from_mut(child), &host),
                }
            }
            places.push(node(host.clone(), Category::Host(host), children));
        }
        let mut tree = vec![
            (
                Side::Category(Category::All),
                vec![node(tr!("All"), Category::All, Vec::new())],
            ),
            (
                Side::Category(Category::Favorites),
                vec![node(tr!("Favorites"), Category::Favorites, Vec::new())],
            ),
            (Side::Places, places),
        ];
        // グループは作ってから出す（空の見出しを並べない）。
        if !data.groups.is_empty() {
            tree.push((
                Side::Groups,
                data.groups
                    .iter()
                    .map(|g| node(g.clone(), Category::Group(g.clone()), Vec::new()))
                    .collect(),
            ));
        }
        tree
    }

    /// 左: [`Self::side_tree`] を、開いた節の中だけ並べる（選んでいる分類が閉じた節の中なら、そこまで開く）。
    fn reload_sidebar(self: &Rc<Self>) {
        let tree = self.side_tree();
        /// `category` の節までの道の、上の節の鍵。
        fn path_to(category: &Category, nodes: &[Node]) -> Option<Vec<String>> {
            for n in nodes {
                if n.category == *category {
                    return Some(Vec::new());
                }
                if let Some(mut rest) = path_to(category, &n.children) {
                    rest.insert(0, n.category.key());
                    return Some(rest);
                }
            }
            None
        }
        let found = tree
            .iter()
            .find_map(|(_, nodes)| path_to(&self.category.borrow(), nodes));
        match found {
            Some(ancestors) => self.expanded.borrow_mut().extend(ancestors),
            // 消えたグループ・フォルダを選んでいたら、すべてに戻す。
            None => self.set_category(Category::All),
        }
        // 行ごとの数は、一度読んだものから数える。
        let sources = Sources::read();
        let mut rows: Vec<SideRow> = Vec::new();
        fn flatten(
            nodes: &[Node],
            depth: i32,
            expanded: &std::collections::HashSet<String>,
            rows: &mut Vec<SideRow>,
        ) {
            for n in nodes {
                rows.push(SideRow {
                    side: Side::Category(n.category.clone()),
                    title: n.title.clone(),
                    depth,
                    tip: n.tip.clone(),
                    parent: !n.children.is_empty(),
                });
                if expanded.contains(&n.category.key()) {
                    flatten(&n.children, depth + 1, expanded, rows);
                }
            }
        }
        for (side, nodes) in &tree {
            let title = match side {
                Side::Places => Some(tr!("Places")),
                Side::Groups => Some(tr!("Groups")),
                Side::Category(_) => None,
            };
            if let Some(title) = title {
                rows.push(SideRow {
                    side: side.clone(),
                    title,
                    depth: 0,
                    tip: None,
                    parent: !nodes.is_empty(),
                });
                // 閉じた見出しの中は出さない（macOS 版の見出しの「隠す」）。
                if !self.expanded.borrow().contains(&side.key()) {
                    continue;
                }
            }
            flatten(nodes, 0, &self.expanded.borrow(), &mut rows);
        }
        let current = self.category.borrow().clone();
        // 形が前と同じなら作り直さない（スクロールと選びがそのまま。macOS 版と同じ）。
        let shape = format!(
            "{:?}|{}",
            current.key(),
            rows.iter()
                .map(|r| {
                    let count = r
                        .side
                        .category()
                        .map(|c| Self::count_text(&sources, c))
                        .unwrap_or_default();
                    format!(
                        "{}\u{1}{}\u{1}{}\u{1}{:?}\u{1}{}\u{1}{}\u{1}{count}",
                        r.side.key(),
                        r.title,
                        r.depth,
                        r.tip,
                        r.parent,
                        self.expanded.borrow().contains(&r.side.key()),
                    )
                })
                .collect::<Vec<_>>()
                .join("\n")
        );
        if *self.side_shape.borrow() == shape {
            return;
        }
        self.side_shape.replace(shape);
        self.rebuilding.set(true);
        self.side.remove_all();
        let mut selected = None;
        for r in &rows {
            let row = gtk::ListBoxRow::new();
            let line = gtk::Box::new(gtk::Orientation::Horizontal, 2);
            let label = gtk::Label::new(Some(&r.title));
            label.set_xalign(0.0);
            label.set_hexpand(true);
            label.set_ellipsize(gtk::pango::EllipsizeMode::Middle);
            match r.side.category() {
                None => {
                    // 見出し。押すと中を隠す・出す（macOS 版の見出しの Hide・Show）。
                    line.append(&label);
                    label.add_css_class("caption-heading");
                    label.add_css_class("dim-label");
                    line.set_margin_top(8);
                    row.set_selectable(false);
                    row.set_activatable(r.parent);
                    if r.parent {
                        let open = self.expanded.borrow().contains(&r.side.key());
                        let disclosure = gtk::Image::from_icon_name(if open {
                            "pan-down-symbolic"
                        } else {
                            "pan-end-symbolic"
                        });
                        disclosure.add_css_class("dim-label");
                        line.append(&disclosure);
                        row.set_tooltip_text(Some(&if open { tr!("Hide") } else { tr!("Show") }));
                    }
                }
                Some(c) => {
                    line.set_margin_start(r.depth * 14);
                    // 開く・閉じる（子のない節は、同じ幅を空ける）。
                    let open = self.expanded.borrow().contains(&c.key());
                    let disclosure = gtk::Image::from_icon_name(if open {
                        "pan-down-symbolic"
                    } else {
                        "pan-end-symbolic"
                    });
                    disclosure.add_css_class("dim-label");
                    disclosure.set_size_request(16, -1);
                    if r.parent {
                        let click = gtk::GestureClick::new();
                        let (w, key) = (Rc::downgrade(self), c.key());
                        click.connect_released(move |gesture, _, _, _| {
                            gesture.set_state(gtk::EventSequenceState::Claimed);
                            if let Some(b) = w.upgrade() {
                                b.toggle_expanded(&key);
                            }
                        });
                        disclosure.add_controller(click);
                    } else {
                        disclosure.set_opacity(0.0);
                    }
                    line.append(&disclosure);
                    // 節の印（macOS 版の記号。テーマにあるものだけ）。スキャンするフォルダは、印がなければ 🔍。
                    match symbol(&line, c) {
                        Some(icon) => {
                            let image = gtk::Image::from_icon_name(icon);
                            image.set_margin_end(4);
                            line.append(&image);
                        }
                        None if matches!(c, Category::Scan(_)) => {
                            label.set_text(&format!("🔍 {}", r.title));
                        }
                        None => {}
                    }
                    line.append(&label);
                    let count = gtk::Label::new(Some(&Self::count_text(&sources, c)));
                    count.add_css_class("dim-label");
                    count.add_css_class("caption");
                    line.append(&count);
                    row.set_tooltip_text(r.tip.as_deref());
                    // お気に入り・グループには、表の行を落として入れられる（macOS 版と同じ）。
                    if matches!(c, Category::Favorites | Category::Group(_)) {
                        let drop = gtk::DropTarget::new(
                            RepositoriesDrag::static_type(),
                            gtk::gdk::DragAction::MOVE,
                        );
                        let target = c.clone();
                        drop.connect_drop(move |_, value, _, _| {
                            let Ok(RepositoriesDrag(paths)) = value.get::<RepositoriesDrag>()
                            else {
                                return false;
                            };
                            let target = target.clone();
                            // 落とした後で（一覧を作り直すと、落とした先の行が消える）。
                            glib::idle_add_local_once(move || {
                                for path in &paths {
                                    match &target {
                                        Category::Favorites => {
                                            if !bookmarks::bookmark(path)
                                                .is_some_and(|b| b.favorite)
                                            {
                                                bookmarks::toggle_favorite(path);
                                            }
                                        }
                                        Category::Group(name) => {
                                            bookmarks::move_to(path, Some(name))
                                        }
                                        _ => {}
                                    }
                                }
                            });
                            true
                        });
                        row.add_controller(drop);
                    }
                }
            }
            row.set_child(Some(&line));
            self.side.append(&row);
            if r.side.category() == Some(&current) {
                selected = Some(row);
            }
        }
        self.side.select_row(selected.as_ref());
        *self.side_shape_rows.borrow_mut() = rows.iter().map(|r| (r.depth, r.parent)).collect();
        *self.side_rows.borrow_mut() = rows.into_iter().map(|r| r.side).collect();
        self.rebuilding.set(false);
    }

    /// 節を開く・閉じる（覚えておく）。
    fn toggle_expanded(self: &Rc<Self>, key: &str) {
        {
            let mut expanded = self.expanded.borrow_mut();
            if !expanded.remove(key) {
                expanded.insert(key.to_owned());
            }
            crate::settings::set_string(EXPANDED_KEY, &expanded_text(&expanded));
        }
        self.reload_sidebar();
    }

    /// ← →（macOS 版の NSOutlineView）: → は選んでいる節を開く、← は開いていれば閉じ、閉じていれば上の節を選ぶ。
    fn side_arrow(self: &Rc<Self>, open: bool) -> bool {
        let Some(index) = self.side.selected_row().map(|r| r.index() as usize) else {
            return false;
        };
        let (side, shape) = {
            let (rows, shapes) = (self.side_rows.borrow(), self.side_shape_rows.borrow());
            match (rows.get(index), shapes.get(index)) {
                (Some(side), Some(&shape)) => (side.clone(), shape),
                _ => return false,
            }
        };
        let (depth, parent) = shape;
        let key = side.key();
        let expanded = self.expanded.borrow().contains(&key);
        if parent && expanded != open {
            self.toggle_expanded(&key);
            // 作り直すと行が替わるので、選んでいる行に戻す（続けてキーで動けるように）。
            if let Some(row) = self.side.selected_row() {
                row.grab_focus();
            }
            return true;
        }
        if open {
            return true;
        }
        // 上の節（深さの浅い、分類の行）へ。
        let target = (0..index).rev().find(|&i| {
            self.side_shape_rows
                .borrow()
                .get(i)
                .is_some_and(|&(d, _)| d < depth)
                && self.side_rows.borrow()[i].category().is_some()
        });
        if let Some(row) = target.and_then(|i| self.side.row_at_index(i as i32)) {
            self.side.select_row(Some(&row));
            row.grab_focus();
        }
        true
    }

    /// 選んでいる分類を替えて覚える（次にページを開いたときもそれを選ぶ。macOS 版の `didSet` と同じ）。
    fn set_category(&self, category: Category) {
        crate::settings::set_string(CATEGORY_KEY, &category.key());
        *self.category.borrow_mut() = category;
    }

    fn count_text(sources: &Sources, category: &Category) -> String {
        if let Category::Scan(root) = category {
            if bookmarks::is_scanning() {
                return "…".into();
            }
            if bookmarks::scan_error(root).is_some() {
                return "⚠︎".into();
            }
        }
        sources.paths_in(category).len().to_string()
    }

    /// 右の一覧を作り直す（選んでいたものは選び直す）。
    fn reload_table(&self) {
        let selected: Vec<String> = self
            .selected_rows()
            .iter()
            .filter_map(|&r| self.location(r))
            .collect();
        let query = self.filter.text().trim().to_lowercase();
        let all = paths_in(&self.category.borrow());
        let keys = SortKeys::new(&all);
        let list: Vec<String> = all
            .into_iter()
            .filter(|l| {
                query.is_empty()
                    || keys.name(l).contains(&query)
                    || l.to_lowercase().contains(&query)
            })
            .collect();
        *self.sort_keys.borrow_mut() = keys;
        // 中身が同じなら入れ直さない。入れ直すときは、表のスクロールの位置を残す（macOS 版と同じ）。
        let same = self.model.n_items() as usize == list.len()
            && list
                .iter()
                .enumerate()
                .all(|(i, l)| self.model.string(i as u32).as_deref() == Some(l.as_str()));
        if same {
            // 名前などが変われば並びも変わるので、並べ直す（入れ直しはしない）。
            if let Some(sorter) = self.view.sorter() {
                sorter.changed(gtk::SorterChange::Different);
            }
            for cell in self.cells.borrow().iter() {
                cell.render();
            }
            // 絞り込んでいれば、同じ行でも先頭を選ぶ（Enter で開くもの。macOS 版と同じ）。
            if !query.is_empty() && self.selection.n_items() > 0 {
                self.selection.select_item(0, true);
            }
            return;
        }
        // 絞り込んでいれば先頭（選ぶ行）を見せる。そうでなければスクロールの位置を残す（macOS 版と同じ）。
        let scroll = if query.is_empty() {
            self.view.vadjustment().map(|a| a.value())
        } else {
            Some(0.0)
        };
        let refs: Vec<&str> = list.iter().map(String::as_str).collect();
        self.model.splice(0, self.model.n_items(), &refs);
        if let (Some(value), Some(adjustment)) = (scroll, self.view.vadjustment()) {
            glib::idle_add_local_once(move || adjustment.set_value(value));
        }
        self.selection.unselect_all();
        let mut any = false;
        if query.is_empty() {
            for row in 0..self.selection.n_items() {
                if self.location(row).is_some_and(|l| selected.contains(&l)) {
                    self.selection.select_item(row, false);
                    any = true;
                }
            }
        }
        if !any && self.selection.n_items() > 0 {
            self.selection.select_item(0, true);
        }
    }

    fn location(&self, row: u32) -> Option<String> {
        self.selection
            .item(row)
            .and_downcast::<gtk::StringObject>()
            .map(|s| s.string().to_string())
    }

    fn selected_rows(&self) -> Vec<u32> {
        let set = self.selection.selection();
        (0..set.size() as u32).map(|i| set.nth(i)).collect()
    }

    // 開く

    /// 開く。`in_tab` ならこのページの隣のタブに（ページは残す。macOS 版と同じ）、でなければ新しい窓に開く。
    fn open_row(self: &Rc<Self>, row: u32, in_tab: bool) {
        if let Some(location) = self.location(row) {
            self.open_location(&location, in_tab);
        }
    }

    fn open_location(self: &Rc<Self>, location: &str, in_tab: bool) {
        let b = self.clone();
        if !found_or_offer_removal(&self.window(), location, move || b.reload()) {
            return;
        }
        let place = if in_tab {
            crate::tabs::Place::Tab
        } else {
            crate::tabs::Place::NewWindow
        };
        (self.open)(PathBuf::from(location), place);
    }

    // メニュー

    fn targets(&self, row: u32) -> Vec<String> {
        let rows = if self.selection.is_selected(row) {
            self.selected_rows()
        } else {
            vec![row]
        };
        rows.iter().filter_map(|&r| self.location(r)).collect()
    }

    /// 行の右クリック（macOS 版の `rowMenu`）。
    fn row_menu(self: &Rc<Self>, row: u32) -> Vec<Item> {
        let Some(path) = self.location(row) else {
            return Vec::new();
        };
        let targets = self.targets(row);
        let b = self.clone();
        let open: RowOpener = Rc::new(move |location, how| match how {
            RowOpen::Here => b.open_location(&location, true),
            // ページを残して、隣の新しいタブに開く（macOS 版と同じ）。
            RowOpen::NewTab if bookmarks::is_repository(&location) => {
                (b.beside)(PathBuf::from(&location), crate::tabs::Place::Tab)
            }
            RowOpen::NewTab => b.open_location(&location, true),
            RowOpen::NewWindow => b.open_location(&location, false),
        });
        let mut items = row_items(&self.window(), &path, &targets, true, open);
        let category = self.category.borrow().clone();
        let remove = match category {
            Category::All
            | Category::Local
            | Category::Host(_)
            | Category::Folder(_)
            | Category::HostFolder(..) => Some(tr!("Remove from List")),
            Category::Favorites => Some(tr!("Remove from Favorites")),
            Category::Group(_) => Some(tr!("Remove from Group")),
            Category::Scan(_) | Category::ScanFolder(..) => None,
        };
        if let Some(title) = remove {
            items.push(Item::Separator);
            let b = self.clone();
            items.push(menu::action(title, move || b.remove(&targets)));
        }
        items
    }

    /// 今の分類から外す: すべて・場所なら一覧から（ブックマークと開いた記録を消す）、お気に入りなら印を外す、
    /// グループならグループから出す。スキャンで見つけたものは外せない（フォルダを外す）。
    fn remove(self: &Rc<Self>, paths: &[String]) {
        let category = self.category.borrow().clone();
        for path in paths {
            match &category {
                Category::All
                | Category::Local
                | Category::Host(_)
                | Category::Folder(_)
                | Category::HostFolder(..) => {
                    crate::repos::forget(path);
                    bookmarks::remove(path);
                }
                Category::Favorites => bookmarks::set_favorite(path, false),
                Category::Group(_) => bookmarks::move_to(path, None),
                Category::Scan(_) | Category::ScanFolder(..) => self.root.error_bell(),
            }
        }
        self.reload();
    }

    /// 左の右クリック（macOS 版の `sidebarMenu`）。
    fn side_menu(self: &Rc<Self>, index: usize) -> Vec<Item> {
        let rows = self.side_rows.borrow().clone();
        let mut items = Vec::new();
        let target = match rows.get(index) {
            Some(Side::Category(c)) => c.clone(),
            // 見出し: そこに加えるもの。
            Some(Side::Groups) => {
                let b = self.clone();
                items.push(menu::action(tr!("New Group…"), move || b.new_group()));
                return items;
            }
            Some(Side::Places) => return self.place_items(),
            None => return items,
        };
        let paths = paths_in(&target);
        if !paths.is_empty() {
            items.push(menu::action(
                crate::titles::fetch_all(paths.len()),
                move || bookmarks::fetch(&paths),
            ));
            items.push(Item::Separator);
        }
        match &target {
            Category::Host(name) => {
                // Settings > SSH Hosts のその SSH 先（macOS 版と同じ）。
                let (b, h) = (self.clone(), name.clone());
                items.push(menu::action(tr!("Settings…"), move || {
                    b.show_settings(&format!("ssh-hosts/{h}"))
                }));
                items.push(Item::Separator);
                let (b, h) = (self.clone(), name.clone());
                items.push(menu::action(
                    tr!("Add Repository on This Host…"),
                    move || b.add_remote(Some(&h)),
                ));
                let (b, h) = (self.clone(), name.clone());
                items.push(menu::action(
                    tr!("Add Folder to Scan on This Host…"),
                    move || b.add_remote_scan_folder(Some(&h)),
                ));
                items.push(Item::Separator);
                let (b, h) = (self.clone(), name.clone());
                items.push(menu::action(
                    crate::titles::remove_from_list(name),
                    move || b.remove_host(&h),
                ));
            }
            Category::Local => {
                // この機械の git の設定（Settings > Git。SSH 先の Settings… と同じ入口。macOS 版と同じ）。
                let b = self.clone();
                items.push(menu::action(tr!("Settings…"), move || {
                    b.show_settings("git")
                }));
                items.push(Item::Separator);
                let b = self.clone();
                items.push(menu::action(tr!("Add Local Repository…"), move || {
                    b.add_repository()
                }));
                let b = self.clone();
                items.push(menu::action(tr!("Add Folder to Scan…"), move || {
                    b.add_scan_folder()
                }));
            }
            Category::Group(name) => {
                let (b, n) = (self.clone(), name.clone());
                items.push(menu::action(tr!("Rename…"), move || {
                    let (b, n) = (b.clone(), n.clone());
                    glib::spawn_future_local(async move {
                        if let Some(new) = b
                            .ask(&tr!("Rename Group"), &tr!("Group name"), &n, &tr!("Rename"))
                            .await
                        {
                            bookmarks::rename_group(&n, &new);
                            // 選んでいたグループなら新しい名前を選んだままに。ほかを選んでいたらそのまま
                            // （macOS 版と同じ）。
                            let selected = *b.category.borrow() == Category::Group(n.clone());
                            if selected {
                                b.set_category(Category::Group(new));
                            }
                            b.reload();
                        }
                    });
                }));
                let n = name.clone();
                items.push(menu::action(tr!("Delete Group"), move || {
                    bookmarks::remove_group(&n)
                }));
            }
            Category::Scan(path) => {
                if let Some(error) = bookmarks::scan_error(path) {
                    items.push(Item::Disabled(tr!(
                        "Couldn’t search: {error}",
                        error = error
                    )));
                    items.push(Item::Separator);
                }
                // 今の深さに印（macOS 版と同じ）。
                let depth = bookmarks::data()
                    .scan_roots
                    .iter()
                    .find(|r| r.path == *path)
                    .map_or(3, |r| r.depth);
                let mut depths = Vec::new();
                for d in 1..=6u32 {
                    let p = path.clone();
                    depths.push(menu::choice(d.to_string(), d == depth, move || {
                        bookmarks::set_depth(&p, d)
                    }));
                }
                items.push(Item::Submenu(tr!("Search Depth"), depths));
                items.push(menu::action(tr!("Search Again"), bookmarks::rescan));
                if bookmarks::ssh_host(path).is_none() {
                    let (b, p) = (self.clone(), path.clone());
                    items.push(menu::action(tr!("Show in Files"), move || {
                        crate::appmenu::reveal(&b.window(), &bookmarks::expand(&p))
                    }));
                }
                let p = path.clone();
                items.push(menu::action(tr!("Stop Scanning"), move || {
                    bookmarks::remove_scan_root(&p)
                }));
            }
            Category::All
            | Category::Favorites
            | Category::Folder(_)
            | Category::HostFolder(..)
            | Category::ScanFolder(..) => {}
        }
        items
    }

    /// 場所の見出しの、加える項目。
    fn place_items(self: &Rc<Self>) -> Vec<Item> {
        let mut items = Vec::new();
        let b = self.clone();
        items.push(menu::action(tr!("Add Local Repository…"), move || {
            b.add_repository()
        }));
        let b = self.clone();
        items.push(menu::action(tr!("Add SSH Connection…"), move || {
            b.add_remote(None)
        }));
        let b = self.clone();
        items.push(menu::action(tr!("Add Folder to Scan…"), move || {
            b.add_scan_folder()
        }));
        let b = self.clone();
        items.push(menu::action(
            tr!("Add Folder to Scan over SSH…"),
            move || b.add_remote_scan_folder(None),
        ));
        items
    }

    /// 左の下の ＋（macOS 版と同じ並び）。
    fn add_menu(self: &Rc<Self>) -> Vec<Item> {
        let mut items = Vec::new();
        let b = self.clone();
        items.push(menu::action(tr!("Local Repository…"), move || {
            b.add_repository()
        }));
        let b = self.clone();
        items.push(menu::action("Clone…", move || b.clone_repository()));
        let b = self.clone();
        items.push(menu::action(tr!("SSH Connection…"), move || {
            // ホストを選んでいれば、そのホストに決めて開く（macOS 版の ＋ と同じ）。
            let host = match &*b.category.borrow() {
                Category::Host(h) => Some(h.clone()),
                _ => None,
            };
            b.add_remote(host.as_deref())
        }));
        items.push(Item::Separator);
        let b = self.clone();
        items.push(menu::action(tr!("Group…"), move || b.new_group()));
        let b = self.clone();
        items.push(menu::action(tr!("Folder to Scan…"), move || {
            b.add_scan_folder()
        }));
        let b = self.clone();
        items.push(menu::action(tr!("Folder to Scan over SSH…"), move || {
            b.add_remote_scan_folder(None)
        }));
        items
    }

    // 加える

    /// 左で手で作ったグループを選んでいれば、その名前（加えるものをそこに入れる）。
    fn selected_group(&self) -> Option<String> {
        match &*self.category.borrow() {
            Category::Group(g) => Some(g.clone()),
            _ => None,
        }
    }

    /// 手元のリポジトリを選んで加える（列で選ぶシート。Ctrl+クリックでいくつでも。すぐ行ける所はスキャンする
    /// フォルダ。macOS 版と同じ）。
    fn add_repository(self: &Rc<Self>) {
        let places = bookmarks::data()
            .scan_roots
            .iter()
            .filter(|r| bookmarks::ssh_host(&r.path).is_none())
            .map(|r| bookmarks::tilde(&r.path))
            .collect();
        let request = Request {
            title: tr!("Add Repositories"),
            message: tr!(
                "Choose the repositories to add to the list (green). Ctrl-click to choose more than one."
            ),
            kind: Kind::Repository,
            initial: crate::settings::string(LAST_LOCAL_FOLDER_KEY).unwrap_or_else(|| "~".into()),
            places,
            multiple: true,
            ..Default::default()
        };
        let b = self.clone();
        glib::spawn_future_local(async move {
            let Some(chosen) =
                filepicker::choose_several(Some(&b.window()), request, Source::Local).await
            else {
                return;
            };
            if let Some(parent) = chosen
                .first()
                .and_then(|c| std::path::Path::new(&c.path).parent())
            {
                crate::settings::set_string(LAST_LOCAL_FOLDER_KEY, &parent.to_string_lossy());
            }
            let group = b.selected_group();
            for c in chosen.iter().filter(|c| bookmarks::is_repository(&c.path)) {
                bookmarks::add(&c.path, group.as_deref());
            }
        });
    }

    fn clone_repository(self: &Rc<Self>) {
        let b = self.clone();
        // clone したものはブックマークにも入れて開く（グループには入れない。macOS 版と同じ）。
        let open: Rc<dyn Fn(PathBuf)> = Rc::new(move |path: PathBuf| {
            bookmarks::add(&path.to_string_lossy(), None);
            (b.beside)(path, crate::tabs::Place::Tab);
        });
        crate::repos::clone(&self.window(), open);
    }

    fn add_scan_folder(self: &Rc<Self>) {
        let request = Request {
            title: tr!("Add a Folder to Scan"),
            message: tr!("Choose a folder to search for repositories (up to 3 levels deep)."),
            kind: Kind::Folder,
            initial: "~".into(),
            places: Vec::new(),
            ..Default::default()
        };
        let b = self.clone();
        glib::spawn_future_local(async move {
            if let Some(chosen) =
                filepicker::choose(Some(&b.window()), request, Source::Local).await
            {
                bookmarks::add_scan_root(&chosen.path);
            }
        });
    }

    /// SSH 先のリポジトリを加えて開く。`host` があれば、そのホストの場所を最初に入れておく。Choose… で、
    /// そのホストのフォルダを列で見て選べる。
    fn add_remote(self: &Rc<Self>, host: Option<&str>) {
        // ホストの行から（右クリック・ホストを選んでいるときの ＋）なら、接続先は決まっている。場所の見出しの
        // 「SSH 接続を追加…」やホストの下のフォルダを選んでいるときは決めない（macOS 版と同じ）。
        let fixed = host.map(str::to_owned);
        let b = self.clone();
        glib::spawn_future_local(async move {
            let Some((host, path)) = ssh_connection_sheet(&b.window(), fixed).await else {
                return;
            };
            let Some(location) = filepicker::ssh_location(&host, &path) else {
                return;
            };
            crate::settings::set_string(LAST_HOST_KEY, &host);
            bookmarks::add(&location, b.selected_group().as_deref());
            // つなぐ前に Open Recent と「開いた」の列に入れる（つながらなくても残る。macOS 版と同じ）。
            crate::repos::record(std::path::Path::new(&location));
            b.open_location(&location, true);
        });
    }

    /// SSH 先でスキャンするフォルダを加える（そのホストの上で、エンジンが探す）。`host` がなければ、シートで
    /// ホストも選ぶ。
    fn add_remote_scan_folder(self: &Rc<Self>, host: Option<&str>) {
        let b = self.clone();
        let host = host.map(str::to_owned);
        glib::spawn_future_local(async move {
            if let Some(location) = choose_remote_scan_folder(&b.window(), host, None).await {
                bookmarks::add_scan_root(&location);
                if let Some(h) = bookmarks::ssh_host(&location) {
                    b.set_category(Category::Host(h));
                    b.reload();
                }
            }
        });
    }

    fn new_group(self: &Rc<Self>) {
        let b = self.clone();
        glib::spawn_future_local(async move {
            if let Some(name) = b
                .ask(&tr!("New Group"), &tr!("Group name"), "", &tr!("Create"))
                .await
            {
                bookmarks::add_group(&name);
                b.set_category(Category::Group(name));
                b.reload();
            }
        });
    }

    /// 接続先ごと一覧から外す（そのホストのリポジトリと、スキャンするフォルダ）。
    fn remove_host(self: &Rc<Self>, name: &str) {
        let b = self.clone();
        let name = name.to_owned();
        glib::spawn_future_local(async move {
            let paths = paths_in(&Category::Host(name.clone()));
            let roots: Vec<String> = bookmarks::data()
                .scan_roots
                .into_iter()
                .map(|r| r.path)
                .filter(|p| bookmarks::ssh_host(p).as_ref() == Some(&name))
                .collect();
            let sheet = Sheet::unnamed(
                Some(&b.window()),
                &tr!("Remove {host} from List?", host = name),
                &tr!(
                    "This removes its {repositories} repositories and {folders} folders to scan from the list. Nothing on the host is touched.",
                    repositories = paths.len(),
                    folders = roots.len()
                ),
            );
            sheet.buttons(&tr!("Remove from List"), false, None);
            if sheet.run().await != Response::Ok {
                return;
            }
            for p in &paths {
                crate::repos::forget(p);
                bookmarks::remove(p);
            }
            for r in &roots {
                bookmarks::remove_scan_root(r);
            }
            b.set_category(Category::All);
            b.reload();
        });
    }

    /// 文字を入れてもらう。キャンセルか空なら None。
    async fn ask(&self, title: &str, message: &str, initial: &str, ok: &str) -> Option<String> {
        ask(&self.window(), title, message, initial, ok).await
    }
}

/// 行の開き方（行のメニューの開く項目）。
#[derive(Clone, Copy)]
pub enum RowOpen {
    /// ページならここに（ページを閉じる）、ツールバーの一覧ならこのタブを切り替える。
    Here,
    NewTab,
    NewWindow,
}

/// 行を開く処理（場所と開き方）。
pub type RowOpener = Rc<dyn Fn(String, RowOpen)>;

/// リポジトリの行の右クリックのメニュー（macOS 版の `rowMenu`。リポジトリのページとツールバーの一覧で共通）。
/// `targets` は選んでいるもの（Fetch・Group・Color Label をかける）、`page` はリポジトリのページか（ツールバーの
/// 一覧なら最初の項目は「このリポジトリに切り替える」）。今の分類から外す項目はページが後ろに足す。
pub fn row_items(
    window: &gtk::Window,
    path: &str,
    targets: &[String],
    page: bool,
    open: RowOpener,
) -> Vec<Item> {
    let bookmark = bookmarks::bookmark(path);
    let mut items = Vec::new();
    // ツールバーの一覧では、このタブを切り替える（macOS 版と同じ）。
    let here = if page {
        tr!("Open")
    } else {
        tr!("Switch to This Repository")
    };
    // ページの Open はもう新しいタブに開くので、「新しいタブで開く」は一覧だけに出す（macOS 版と同じ）。
    let new_tab = (!page).then(|| (tr!("Open in New Tab"), RowOpen::NewTab));
    for (title, how) in [
        Some((here, RowOpen::Here)),
        new_tab,
        Some((tr!("Open in New Window"), RowOpen::NewWindow)),
    ]
    .into_iter()
    .flatten()
    {
        let (o, p) = (open.clone(), path.to_owned());
        items.push(menu::action(title, move || o(p.clone(), how)));
    }
    // SSH 先も（`daemon:ssh://…`。共有の daemon が SSH 先につなぐ。macOS 版と同じ）。
    if !path.starts_with("daemon:") && !crate::settings::bool(crate::settings::OPEN_THROUGH_DAEMON)
    {
        let (o, p) = (open.clone(), path.to_owned());
        items.push(menu::hint(
            tr!("Open Through the Shared daemon"),
            tr!("Share History, the search index and the operation log with the CLI and others"),
            move || o(format!("daemon:{p}"), RowOpen::Here),
        ));
    }
    items.push(Item::Separator);
    let t = targets.to_vec();
    let title = if targets.len() > 1 {
        crate::titles::fetch_several(targets.len())
    } else {
        "Fetch".to_owned()
    };
    items.push(menu::action(title, move || bookmarks::fetch(&t)));
    items.push(Item::Separator);
    // 選んだ行すべてを、押した行と逆の側にそろえる（Fetch・Group・Color Label と同じく、選んだ行に効く。macOS 版と同じ）。
    let t = targets.to_vec();
    let favorite = !bookmark.as_ref().is_some_and(|b| b.favorite);
    items.push(menu::action(
        if favorite {
            tr!("Add to Favorites")
        } else {
            tr!("Remove from Favorites")
        },
        move || {
            for p in &t {
                if bookmarks::bookmark(p).is_some_and(|b| b.favorite) != favorite {
                    bookmarks::toggle_favorite(p);
                }
            }
        },
    ));
    let mut groups = Vec::new();
    let t = targets.to_vec();
    let group = bookmark.as_ref().and_then(|b| b.group.clone());
    groups.push(menu::choice(tr!("None"), group.is_none(), move || {
        for p in &t {
            bookmarks::move_to(p, None);
        }
    }));
    for g in bookmarks::data().groups {
        let t = targets.to_vec();
        let on = group.as_deref() == Some(g.as_str());
        groups.push(menu::choice(g.clone(), on, move || {
            for p in &t {
                bookmarks::move_to(p, Some(&g));
            }
        }));
    }
    groups.push(Item::Separator);
    let (w, t) = (window.clone(), targets.to_vec());
    groups.push(menu::action(tr!("New Group…"), move || {
        let (w, t) = (w.clone(), t.clone());
        glib::spawn_future_local(async move {
            if let Some(name) = ask(
                &w,
                &tr!("New Group"),
                &tr!("Group name"),
                "",
                &tr!("Create"),
            )
            .await
            {
                bookmarks::add_group(&name);
                for p in &t {
                    bookmarks::move_to(p, Some(&name));
                }
            }
        });
    }));
    items.push(Item::Submenu(tr!("Group"), groups));
    let mut colors = Vec::new();
    let t = targets.to_vec();
    let color = bookmark.as_ref().and_then(|b| b.color.clone());
    colors.push(menu::choice(tr!("None"), color.is_none(), move || {
        for p in &t {
            bookmarks::set_color(p, None);
        }
    }));
    for (name, title, hex) in bookmarks::COLORS {
        let t = targets.to_vec();
        let title = amonhen_model::i18n::translate(title).into_owned();
        // macOS 版と同じく、名前の前にその色の丸。
        colors.push(Item::Choice {
            color: Some(hex),
            title,
            on: color.as_deref() == Some(*name),
            tip: None,
            f: Box::new(move || {
                for p in &t {
                    bookmarks::set_color(p, Some(name));
                }
            }),
        });
    }
    items.push(Item::Submenu(tr!("Color Label"), colors));
    let (w, p) = (window.clone(), path.to_owned());
    items.push(menu::action(tr!("Rename…"), move || {
        let (w, p) = (w.clone(), p.clone());
        glib::spawn_future_local(async move {
            let current = bookmarks::display_name(&p);
            // 空にするとフォルダの名前に戻す。
            if let Some(name) = ask_allowing_empty(
                &w,
                &tr!("Rename"),
                &tr!("Name shown in the list (leave empty for the folder name)"),
                &current,
                &tr!("Rename"),
            )
            .await
            {
                bookmarks::rename(&p, Some(name));
            }
        });
    }));
    let (w, p) = (window.clone(), path.to_owned());
    items.push(menu::action(tr!("Window Background…"), move || {
        crate::themesettings::show_repository(&w, &p)
    }));
    if !amonhen_remote::location::is_remote(path) {
        items.push(Item::Separator);
        let (w, p) = (window.clone(), path.to_owned());
        items.push(menu::action(tr!("Show in Files"), move || {
            crate::appmenu::reveal(&w, std::path::Path::new(&p))
        }));
        let (w, p) = (window.clone(), path.to_owned());
        items.push(menu::action(tr!("Open in Terminal"), move || {
            if !crate::appmenu::terminal_at(std::path::Path::new(&p)) {
                w.error_bell();
            }
        }));
        let (w, p) = (window.clone(), path.to_owned());
        items.push(menu::hint(
            tr!("Open in Editor"),
            crate::editor::tooltip(),
            move || crate::editor::open_folder_in(Some(&w), std::path::Path::new(&p)),
        ));
    }
    items
}

/// 文字を入れてもらう。キャンセルか空なら None。
async fn ask(
    window: &gtk::Window,
    title: &str,
    message: &str,
    initial: &str,
    ok: &str,
) -> Option<String> {
    ask_entry(window, title, message, initial, ok, true)
        .await
        .filter(|s| !s.is_empty())
}

/// 文字を入れてもらう（空でもよい）。キャンセルなら None。
async fn ask_allowing_empty(
    window: &gtk::Window,
    title: &str,
    message: &str,
    initial: &str,
    ok: &str,
) -> Option<String> {
    ask_entry(window, title, message, initial, ok, false).await
}

/// 文字を入れてもらう。ボタンは題の動詞（docs/ux.md）。`required` なら空のあいだ押せない。
async fn ask_entry(
    window: &gtk::Window,
    title: &str,
    message: &str,
    initial: &str,
    ok: &str,
    required: bool,
) -> Option<String> {
    let sheet = Sheet::unnamed(Some(window), title, message);
    let entry = gtk::Entry::builder()
        .text(initial)
        .activates_default(true)
        .hexpand(true)
        .build();
    sheet.add(&entry);
    let button = sheet.buttons(ok, false, None);
    if required {
        crate::sheets::require(&[&entry], &button);
    }
    entry.grab_focus();
    (sheet.run().await == Response::Ok).then(|| entry.text().trim().to_owned())
}

/// SSH 先でスキャンするフォルダを列で選んでもらい、その場所（`ssh://host/~/src`）を返す。`host` がなければ、
/// シートでホストも選ぶ（最後に選んだホストから）。Settings > SSH Hosts の Connection と共通。
pub async fn choose_remote_scan_folder(
    parent: &gtk::Window,
    host: Option<String>,
    repo: Option<std::sync::Arc<amonhen_core::Repository>>,
) -> Option<String> {
    let request = Request {
        title: match &host {
            Some(h) => tr!("Add a Folder to Scan on {host}", host = h),
            None => tr!("Add a Folder to Scan over SSH"),
        },
        message: tr!("The engine on the host searches up to 3 levels below the folder."),
        kind: Kind::Folder,
        initial: "~/prj".into(),
        places: Vec::new(),
        ..Default::default()
    };
    let source = match (host, repo) {
        (Some(h), Some(repo)) => Source::Connected(h, repo),
        (Some(h), None) => Source::Host(h),
        (None, _) => Source::AnyHost(crate::settings::string(LAST_HOST_KEY).unwrap_or_default()),
    };
    let chosen = filepicker::choose(Some(parent), request, source).await?;
    if chosen.host.is_empty() {
        return None;
    }
    crate::settings::set_string(LAST_HOST_KEY, &chosen.host);
    Some(chosen.ssh_location())
}

/// SSH 接続のシートの ▾ の候補: `used`（場所）のホストを名前の順に、そのあと `known` のうちまだないもの。
fn host_candidates<'a>(used: impl Iterator<Item = &'a String>, known: Vec<String>) -> Vec<String> {
    let used: std::collections::BTreeSet<String> = used
        .filter_map(|l| bookmarks::ssh_host(l))
        .filter(|h| !h.is_empty())
        .collect();
    let mut out: Vec<String> = used.iter().cloned().collect();
    out.extend(known.into_iter().filter(|h| !used.contains(h)));
    let mut seen = std::collections::HashSet::new();
    out.retain(|h| seen.insert(h.clone()));
    out
}

/// 開く前に: 見つからない場所なら、一覧から外すか聞いて false（外したら `removed`）。見つかれば true（macOS 版の
/// `open` の始め。ページとツールバーの一覧で同じ）。
pub fn found_or_offer_removal(
    parent: &gtk::Window,
    location: &str,
    removed: impl FnOnce() + 'static,
) -> bool {
    if bookmarks::is_repository(location) {
        return true;
    }
    let (parent, location) = (parent.clone(), location.to_owned());
    glib::spawn_future_local(async move {
        let sheet = Sheet::unnamed(
            Some(&parent),
            // 名前はフォルダの名前（表示名ではなく。macOS 版と同じ）。
            &tr!(
                "{name} not found",
                name = std::path::Path::new(&location)
                    .file_name()
                    .map_or(location.clone(), |n| n.to_string_lossy().into_owned())
            ),
            &tr!("{path}\nRemove it from the list?", path = location),
        );
        sheet.buttons(&tr!("Remove from List"), false, None);
        if sheet.run().await == Response::Ok {
            crate::repos::forget(&location);
            bookmarks::remove(&location);
            removed();
        }
    });
    false
}

/// SSH 接続（SSH 先のリポジトリ）を加えるシート（macOS 版の `SSHConnectionSheet`）: 接続先（~/.ssh/config の名前か
/// user@host:port。▾ で候補から）、リポジトリのパス（Choose… でホストの中を見て選ぶ）、接続の確認（BatchMode の
/// ssh で git とエンジンの有無を読む）、Add and Open。`fixed` なら接続先は変えられない。選んだ接続先とパスを返す。
async fn ssh_connection_sheet(
    parent: &gtk::Window,
    fixed: Option<String>,
) -> Option<(String, String)> {
    let sheet = Sheet::unnamed(
        Some(parent),
        &match &fixed {
            Some(h) => tr!("Add a Repository on {host}", host = h),
            None => tr!("Add SSH Connection"),
        },
        &tr!(
            "Connects over SSH. Use a host you can log in to without a password (with a key or ssh-agent)."
        ),
    );
    let host = gtk::Entry::builder()
        .text(
            fixed
                .clone()
                .or_else(|| crate::settings::string(LAST_HOST_KEY))
                .unwrap_or_default(),
        )
        .placeholder_text(tr!("user@host:port (or a name in ~/.ssh/config)"))
        .hexpand(true)
        .activates_default(true)
        .sensitive(fixed.is_none())
        .build();
    let host_line = gtk::Box::new(gtk::Orientation::Horizontal, 4);
    host_line.append(&host);
    if fixed.is_none() {
        // 候補: 使ったことのあるホスト（一覧の場所とスキャンするフォルダ。名前の順）、そのあと ~/.ssh/config・
        // known_hosts のホスト（macOS 版の `sshHostCandidates`）。
        let roots: Vec<String> = bookmarks::data()
            .scan_roots
            .into_iter()
            .map(|r| r.path)
            .collect();
        let candidates = host_candidates(
            bookmarks::all_locations().iter().chain(&roots),
            crate::sshhosts::candidates(),
        );
        if !candidates.is_empty() {
            let list = gtk::Box::new(gtk::Orientation::Vertical, 0);
            let popover = gtk::Popover::new();
            for h in candidates {
                let item = gtk::Button::with_label(&h);
                item.add_css_class("flat");
                if let Some(l) = item.child().and_downcast::<gtk::Label>() {
                    l.set_xalign(0.0);
                }
                let (e, p) = (host.downgrade(), popover.downgrade());
                item.connect_clicked(move |_| {
                    if let Some(e) = e.upgrade() {
                        e.set_text(&h);
                        // 閉じた後に欄へ戻るので、続けて打った字は名前の後に入る（SSH ホストの欄と同じ）。
                        e.set_position(-1);
                    }
                    if let Some(p) = p.upgrade() {
                        p.popdown();
                    }
                });
                list.append(&item);
            }
            popover.set_child(Some(
                &gtk::ScrolledWindow::builder()
                    .child(&list)
                    .hscrollbar_policy(gtk::PolicyType::Never)
                    .max_content_height(320)
                    .propagate_natural_height(true)
                    .build(),
            ));
            let more = gtk::MenuButton::builder()
                .popover(&popover)
                .tooltip_text(tr!("Hosts in ~/.ssh/config and ones already in the list"))
                .build();
            crate::menu::keep_focus(&more);
            host_line.append(&more);
        }
    }
    let path = gtk::Entry::builder()
        .text("~")
        .placeholder_text(tr!("Folder of the repository on the host"))
        .hexpand(true)
        .activates_default(true)
        .build();
    let choose = gtk::Button::with_label(&tr!("Choose…"));
    let path_line = gtk::Box::new(gtk::Orientation::Horizontal, 4);
    path_line.append(&path);
    path_line.append(&choose);
    sheet.add(&crate::sheets::row(&tr!("Host"), &host_line));
    sheet.add(&crate::sheets::row(&tr!("Path"), &path_line));
    // 接続の確認。
    let check = gtk::Button::with_label(&tr!("Check Connection"));
    let spinner = gtk::Spinner::new();
    let result = gtk::Label::new(None);
    result.set_wrap(true);
    result.set_xalign(0.0);
    result.set_hexpand(true);
    result.set_lines(3);
    result.set_ellipsize(gtk::pango::EllipsizeMode::End);
    result.set_selectable(true);
    let check_line = gtk::Box::new(gtk::Orientation::Horizontal, 8);
    check_line.append(&check);
    check_line.append(&spinner);
    check_line.append(&result);
    sheet.add(&check_line);
    let ok = sheet.buttons(&tr!("Add and Open"), false, None);
    let checking = Rc::new(Cell::new(false));
    // 接続先とパスがそろい、確かめている途中でなければ加えられる（macOS 版の `canAdd`）。
    let valid = |h: &str, p: &str| {
        let h = h.trim();
        !h.is_empty()
            && !p.trim().is_empty()
            && !h.contains(char::is_whitespace)
            && !h.contains('/')
    };
    let update = {
        let (host, path, ok, choose, check, checking) = (
            host.downgrade(),
            path.downgrade(),
            ok.clone(),
            choose.clone(),
            check.clone(),
            checking.clone(),
        );
        Rc::new(move || {
            let (Some(host), Some(path)) = (host.upgrade(), path.upgrade()) else {
                return;
            };
            let h = host.text();
            let has_host = !h.trim().is_empty();
            ok.set_sensitive(valid(&h, &path.text()) && !checking.get());
            choose.set_sensitive(has_host);
            check.set_sensitive(has_host && !checking.get());
        })
    };
    update();
    let u = update.clone();
    host.connect_changed(move |_| u());
    let u = update.clone();
    path.connect_changed(move |_| u());
    let (h, sp, r, c, u) = (
        host.downgrade(),
        spinner.clone(),
        result.clone(),
        checking.clone(),
        update.clone(),
    );
    check.connect_clicked(move |_| {
        let Some(name) = h.upgrade().map(|e| e.text().trim().to_owned()) else {
            return;
        };
        if name.is_empty() {
            return;
        }
        c.set(true);
        u();
        sp.set_spinning(true);
        r.remove_css_class("error");
        r.remove_css_class("success");
        r.set_text(&tr!("Connecting…"));
        let (sp, r, c, u) = (sp.clone(), r.clone(), c.clone(), u.clone());
        glib::spawn_future_local(async move {
            let (text, ok) = gio::spawn_blocking(move || check_ssh_host(&name))
                .await
                .unwrap_or_else(|_| (tr!("Couldn’t run ssh"), false));
            sp.set_spinning(false);
            r.set_text(&text);
            r.add_css_class(if ok { "success" } else { "error" });
            c.set(false);
            u();
        });
    });
    let (h, p, w) = (host.downgrade(), path.downgrade(), sheet.window.downgrade());
    choose.connect_clicked(move |_| {
        let (Some(h), Some(p), Some(w)) = (h.upgrade(), p.upgrade(), w.upgrade()) else {
            return;
        };
        let name = h.text().trim().to_owned();
        if name.is_empty() {
            return;
        }
        let request = Request {
            title: tr!("Choose a Repository on {host}", host = name),
            message: tr!("Click a folder to open it, and choose a repository (green)."),
            kind: Kind::Folder,
            initial: p.text().trim().to_owned(),
            places: Vec::new(),
            ..Default::default()
        };
        glib::spawn_future_local(async move {
            if let Some(chosen) = filepicker::choose(Some(&w), request, Source::Host(name)).await {
                h.set_text(&chosen.host);
                p.set_text(&chosen.shown);
            }
        });
    });
    if fixed.is_none() {
        host.grab_focus();
    } else {
        path.grab_focus();
    }
    let window = sheet.window.clone();
    let response = sheet.run().await;
    let (h, p) = (host.text().trim().to_owned(), path.text().trim().to_owned());
    window.destroy();
    // Enter は押せない Add and Open でも届くので、ここでも確かめる。
    (response == Response::Ok && valid(&h, &p) && !checking.get()).then_some((h, p))
}

/// `host` に BatchMode の ssh でつなぎ、git の版とエンジン（`amonhen`）の有無を読む（パスワードを聞くホストには
/// つながない）。sh で読めなければ（つながったのに sh が動かなければ）、Windows とみて PowerShell で読む。macOS 版の
/// `SSHConnectionSheet.check`。返すのは、出す文と、使えそうか。
fn check_ssh_host(host: &str) -> (String, bool) {
    let program = std::env::var("AMONHEN_SSH").unwrap_or_else(|_| "ssh".into());
    let run = |command: &str| {
        amonhen_model::process::command(&program)
            .args([
                "-o",
                "BatchMode=yes",
                "-o",
                "ConnectTimeout=10",
                host,
                command,
            ])
            .stdin(std::process::Stdio::null())
            .output()
            .ok()
    };
    let Some(mut out) =
        run("git --version 2>/dev/null; command -v amonhen >/dev/null 2>&1 && echo engine; true")
    else {
        return (tr!("Couldn’t run ssh"), false);
    };
    // ssh そのものの失敗は 255。
    let code = out.status.code().unwrap_or(-1);
    if code != 0 && code != 255 {
        let script = "git --version; if (Get-Command amonhen -CommandType Application -ErrorAction SilentlyContinue) { 'engine' }";
        // `-EncodedCommand` は UTF-16LE の base64（cmd.exe・pwsh・Windows PowerShell のどれでも同じ意味に）。
        let bytes: Vec<u8> = script.encode_utf16().flat_map(u16::to_le_bytes).collect();
        let encoded = glib::base64_encode(&bytes);
        if let Some(windows) = run(&format!(
            "powershell -NoProfile -NonInteractive -EncodedCommand {encoded}"
        )) && windows.status.success()
        {
            out = windows;
        }
    }
    if !out.status.success() {
        let message = String::from_utf8_lossy(&out.stderr).trim().to_owned();
        return (
            if message.is_empty() {
                tr!(
                    "Couldn’t connect (exit {code})",
                    code = out.status.code().unwrap_or(-1)
                )
            } else {
                message
            },
            false,
        );
    }
    let text = String::from_utf8_lossy(&out.stdout);
    let git = text
        .lines()
        .find_map(|l| l.trim().strip_prefix("git version ").map(str::to_owned));
    let engine = text.lines().any(|l| l.trim() == "engine");
    let mut shown = match &git {
        Some(v) => tr!("Reachable: git {version}", version = v),
        None => tr!("Reachable, but git wasn’t found on the host"),
    };
    shown += &if engine {
        tr!(", engine found")
    } else {
        tr!(", engine not installed (Amon Hen sends one)")
    };
    (shown, git.is_some())
}

/// 並べ替えとセルの描画に使う、行ごとの名前（小文字）と開いた日時、読んだブックマーク。一覧を作り直すたびに
/// 一度だけ読む（比べるたび・セルを描くたびにブックマークと `repositoryOpenedAt` を読むと、数百行で何秒も
/// かかる。macOS 版も作り直すときに先に読む）。
#[derive(Default)]
struct SortKeys {
    names: std::collections::HashMap<String, String>,
    opened: std::collections::HashMap<String, i64>,
    data: bookmarks::Data,
    /// 列ごとの並べ替えの値（ブランチ・状態・コミット）。初めて比べるときに行ごとに一度だけ引き、作り直すまで使う
    /// （比べるたびに `.git` を読むと、数百行で並べ替えが遅い。macOS 版も並べる前に一度だけ引く）。
    values: RefCell<std::collections::HashMap<(Column, String), SortValue>>,
}

/// 並べ替えの値。
#[derive(Clone, PartialEq, Eq, PartialOrd, Ord)]
enum SortValue {
    Text(String),
    Number(i64),
}

impl SortKeys {
    fn new(list: &[String]) -> Self {
        let opened = crate::repos::opened_all_at();
        let data = bookmarks::data();
        let names = list
            .iter()
            .map(|l| {
                (
                    l.clone(),
                    bookmarks::display_name_in(&data, l).to_lowercase(),
                )
            })
            .collect();
        let opened = list
            .iter()
            .filter_map(|l| opened.get(l).map(|&t| (l.clone(), t)))
            .collect();
        Self {
            names,
            opened,
            data,
            values: RefCell::default(),
        }
    }

    fn name(&self, location: &str) -> String {
        self.names
            .get(location)
            .cloned()
            .unwrap_or_else(|| bookmarks::display_name(location).to_lowercase())
    }

    /// 列 `column` で並べる値（一度引いたら覚えておく）。
    fn value(&self, column: Column, location: &str) -> SortValue {
        let key = (column, location.to_owned());
        if let Some(v) = self.values.borrow().get(&key) {
            return v.clone();
        }
        let value = match column {
            Column::Name => SortValue::Text(self.name(location)),
            Column::Branch => SortValue::Text(branch_text(location)),
            Column::Status => SortValue::Number(bookmarks::peek(location).map_or(-1, |p| {
                p.changed as i64 * 10_000 + p.ahead as i64 + p.behind as i64
            })),
            Column::Commit => SortValue::Number(
                bookmarks::peek(location)
                    .and_then(|p| p.last_commit)
                    .map_or(i64::MIN, |c| c.0),
            ),
            Column::Opened => {
                SortValue::Number(self.opened.get(location).copied().unwrap_or(i64::MIN))
            }
        };
        self.values.borrow_mut().insert(key, value.clone());
        value
    }
}

/// 見出しを初めて押したとき逆順（新しい順・多い順）に並べる列か。
fn descending_first(id: &str) -> bool {
    matches!(id, "status" | "commit" | "opened")
}

/// 列の並べ替え（同じ値なら名前の順。並びが毎回変わらないように）。
fn sorter(
    column: Column,
    view: glib::WeakRef<gtk::ColumnView>,
    keys: Rc<RefCell<SortKeys>>,
) -> gtk::CustomSorter {
    gtk::CustomSorter::new(move |a, b| {
        let a = a.downcast_ref::<gtk::StringObject>().map(|s| s.string());
        let b = b.downcast_ref::<gtk::StringObject>().map(|s| s.string());
        let (Some(a), Some(b)) = (a, b) else {
            return gtk::Ordering::Equal;
        };
        let keys = keys.borrow();
        let name = |l: &str| keys.name(l);
        // 逆順に並べるときも、同じ値の中は名前の昇順にする（並べ替えは比べた結果ごと逆にするので、先に逆にしておく）。
        let descending = view
            .upgrade()
            .and_then(|v| v.sorter())
            .and_downcast::<gtk::ColumnViewSorter>()
            .is_some_and(|s| s.primary_sort_order() == gtk::SortType::Descending);
        let tie = name(&a).cmp(&name(&b));
        let order = keys
            .value(column, &a)
            .cmp(&keys.value(column, &b))
            .then(if descending { tie.reverse() } else { tie });
        order.into()
    })
}

/// `--repositories --snapshot <png>`: 裏で読むものがなくなってから撮って終わる（確認用）。
pub fn snapshot_when_ready(window: &gtk::Window, png: PathBuf) {
    let w = window.downgrade();
    let calm = Rc::new(Cell::new(0u32));
    glib::timeout_add_local(std::time::Duration::from_millis(100), move || {
        let Some(window) = w.upgrade() else {
            return glib::ControlFlow::Break;
        };
        // 読み終えてから少し（描き直すまで）待つ。
        if !window.is_mapped() || !bookmarks::idle() {
            calm.set(0);
            return glib::ControlFlow::Continue;
        }
        calm.set(calm.get() + 1);
        if calm.get() < 5 {
            return glib::ControlFlow::Continue;
        }
        // 開いているシート・メニューがあれば、そちらを撮る。
        let target = gtk::Window::list_toplevels()
            .into_iter()
            .filter_map(|t| t.downcast::<gtk::Window>().ok())
            .find(|t| t.transient_for().as_ref() == Some(&window) && t.is_visible())
            .unwrap_or_else(|| window.clone());
        // 並べ直しを待っている部品があれば、並べ終えるまで待つ（そのまま撮ると窓の地だけになる）。
        if !crate::laid_out(&target) && calm.get() < 50 {
            return glib::ControlFlow::Continue;
        }
        match crate::snapshot(&target, &png) {
            Ok(()) => eprintln!("{}", png.display()),
            Err(e) => eprintln!("撮れない: {e}"),
        }
        if let Some(app) = window.application() {
            app.quit();
        }
        glib::ControlFlow::Break
    });
}

#[cfg(test)]
mod tests {
    #[test]
    fn remote_titles_survive_multibyte_paths() {
        assert_eq!(remote_title("/~/prj"), "~/prj");
        assert_eq!(remote_title("/C:/src"), "C:/src");
        assert_eq!(remote_title("/srv/日本"), "/srv/日本");
        assert_eq!(remote_title("日本/x"), "日本/x");
        assert_eq!(remote_title(""), "");
    }

    use super::*;

    #[test]
    fn keeps_headers_open_for_lists_saved_before_they_could_close() {
        let old = expanded_from(Some("local"));
        assert!(old.contains("header:場所") && old.contains("header:グループ"));
        let saved = expanded_text(&old.iter().filter(|k| *k == "local").cloned().collect());
        let back = expanded_from(Some(&saved));
        assert!(!back.contains("header:場所") && back.contains("local"));
        let first = expanded_from(None);
        assert!(first.contains("header:場所") && first.contains(&Category::Local.key()));
    }

    #[test]
    fn lists_used_hosts_first_in_order() {
        let used: Vec<String> = [
            "ssh://zed/~/a",
            "/local",
            "daemon:ssh://alpha/~/b",
            "ssh://zed/~/c",
        ]
        .map(String::from)
        .to_vec();
        assert_eq!(
            host_candidates(used.iter(), vec!["beta".into(), "zed".into()]),
            ["alpha", "zed", "beta"]
        );
    }

    /// 行の名前は、渡したブックマークだけから描く（色・★・名前の上書き）。数百行を描いても速いこと。
    #[test]
    fn name_markup_reads_the_given_bookmarks() {
        let items = (0..400)
            .map(|i| bookmarks::Bookmark {
                path: format!("ssh://h/r{i}"),
                name: (i == 7).then(|| "Seven".to_owned()),
                favorite: i == 7,
                color: (i == 7).then(|| "red".to_owned()),
                ..bookmarks::Bookmark::default()
            })
            .collect();
        let data = bookmarks::Data {
            items,
            ..bookmarks::Data::default()
        };
        assert_eq!(
            name_markup_in(&data, "ssh://h/r7"),
            "<span foreground=\"#e01b24\">●</span> ★ <b>Seven</b>"
        );
        assert_eq!(name_markup_in(&data, "ssh://h/r8"), "<b>r8 — h</b>");
        let start = std::time::Instant::now();
        for i in 0..400 {
            name_markup_in(&data, &format!("ssh://h/r{i}"));
        }
        assert!(start.elapsed() < std::time::Duration::from_millis(100));
    }
}
