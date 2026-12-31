//! Working Copy: 左の上にコミットの入力、その下に変更のあるファイルの一覧（チェックで次のコミットに含めるか）。
//! 右に選んだファイルの差分（行を選んで含める・外す・捨てる）。項目と文言は macOS 版の
//! `WorkingCopyViewController` と同じ。
//!
//! チェックは index の状態そのもので、FE だけの選択状態は持たない（ターミナルで `git add` しても揃う）。
//! 差分は、できれば HEAD と作業ツリーの 1 本の差分に行ごとの印を付けて見せ（`working_diff_combined`）、
//! それで表せないファイルは、作業ツリーの側（Unstaged）か stage 済みの側（Staged）の差分を見せる。空白を無視する
//! 間（差分の帯で選ぶ）も、1 本の差分にせず選んだ側の差分を見せ、行ごとには含めない・捨てない（macOS 版と同じ）。
//! コンフリクトのファイルは、差分の代わりにマージエディタ（`merge.rs`）を埋め込み、上にファイルごとの解決のボタンを出す。

use std::cell::{Cell, RefCell};
use std::collections::{HashMap, HashSet};
use std::rc::Rc;
use std::sync::Arc;

use amonhen_core::diff::{self, DiffView, Whitespace};
use amonhen_core::{Repository, StatusSnapshot, WorkingDiff};
use amonhen_layout::DiffRow;
use amonhen_model::{ChangeKind, FileChange, Oid, StatusEntry, StatusKind, tr};
use amonhen_projection::FrontendProfile;
use gtk::prelude::*;
use gtk::{gio, glib};
use serde_json::{Value, json};

use crate::actions::Actions;
use crate::diff::{DiffWidget, View};

type CountCallback = Box<dyn Fn(usize)>;

/// コミットできた後にすること（Commit and Push の push）。コミットした worktree（リポジトリと名前）を渡す（その間に
/// 書き込む先の worktree を替えても、コミットした worktree を push し、シートにはその名前を書く。macOS 版と同じ）。
pub type AfterCommit = Box<dyn FnOnce(crate::sheets::Target)>;

/// `.gitignore` の中身に `pattern` の行を足したもの（もうあれば None）。
fn with_ignore_pattern(gitignore: &str, pattern: &str) -> Option<String> {
    if gitignore.lines().any(|l| l.trim() == pattern) {
        return None;
    }
    let mut text = gitignore.to_owned();
    if !text.is_empty() && !text.ends_with('\n') {
        text.push('\n');
    }
    text.push_str(pattern);
    text.push('\n');
    Some(text)
}

/// 同じ worktree か（作業ツリーの場所で比べる）。
fn same_worktree(a: &Repository, b: Option<&Repository>) -> bool {
    b.is_some_and(|b| a.paths().workdir == b.paths().workdir)
}

/// コミットしている途中の worktree（作業ツリーの場所）。
#[derive(Default)]
struct Committing(std::collections::HashSet<Option<std::path::PathBuf>>);

impl Committing {
    /// 始める。もうその worktree でコミットしている途中なら false。
    fn start(&mut self, workdir: Option<std::path::PathBuf>) -> bool {
        self.0.insert(workdir)
    }

    fn finish(&mut self, workdir: &Option<std::path::PathBuf>) {
        self.0.remove(workdir);
    }

    fn contains(&self, workdir: &Option<std::path::PathBuf>) -> bool {
        self.0.contains(workdir)
    }
}

thread_local! {
    /// 確認用に押したことにするキー（`--keys`）。
    static KEYS: RefCell<std::collections::VecDeque<String>> = RefCell::default();
}

/// 確認用（`--keys list:space,diff:j,…`）: Working Copy で差分を出すたびに、キーを 1 つずつ押したことにする。
pub fn press_keys_once(keys: &str) {
    KEYS.with(|k| {
        k.borrow_mut()
            .extend(keys.split(',').map(|s| s.trim().to_owned()));
    });
}

/// 一覧の見せ方（macOS 版と同じ 3 つ）。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Layout {
    /// パスの一覧。
    List,
    /// ディレクトリの木。
    Tree,
    /// ファイル名を先に、親のディレクトリを薄く。
    Flat,
}

impl Layout {
    /// 設定に覚える名前（`--layout` と同じ）。
    fn name(self) -> &'static str {
        match self {
            Layout::List => "list",
            Layout::Tree => "tree",
            Layout::Flat => "flat",
        }
    }
}
/// 追加と削除の行数（バイナリなどで数えられなければ None）。
type LineCounts = (Option<u64>, Option<u64>);

/// 一覧で 2 つ以上選んだときに並べている差分（選んだファイルのパス、並べた差分、畳んだファイル、ファイルごとの
/// 隙間の番号の始まり: ファイルの番号・並べた差分での最初の番号・数）。
struct Multi {
    paths: Vec<String>,
    diffs: Arc<Vec<WorkingDiff>>,
    collapsed: HashSet<String>,
    offsets: Vec<(usize, u32, u32)>,
}

/// 並べた差分のファイルの見出しの印（A・D・M・R）。
fn header_mark(entry: &StatusEntry) -> &'static str {
    let state = if entry.worktree != b'.' {
        entry.worktree
    } else {
        entry.index
    };
    match state {
        b'?' | b'A' => "A",
        b'D' => "D",
        b'R' => "R",
        _ => "M",
    }
}

/// 隙間の番号 → 上・下から見せる行数。
type GapOpenings = HashMap<u32, (u32, u32)>;

/// 差分で見る側（git の index → 作業ツリー・HEAD → index・HEAD → 作業ツリー）。Working Copy で 1 つで、ファイルを
/// 替えても変わらない（macOS 版と同じ）。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
enum Side {
    Unstaged,
    Staged,
    All,
}

/// 裏のスレッドで作った 1 ファイルの差分。行の操作に使う。コンフリクトなら None（行の操作はしない）。
struct Working(Option<WorkingDiff>);

// SAFETY: `WorkingDiff` の表示（`DiffView`）のポインタは、自分が持つバッファの先頭を指すだけ。
unsafe impl Send for Working {}
unsafe impl Sync for Working {}

/// sparse checkout の知らせを押したときに呼ぶもの。
type ShowFolders = Rc<RefCell<Option<Rc<dyn Fn()>>>>;

pub struct WorkingCopy {
    pub root: gtk::Paned,
    inner: Rc<Inner>,
    /// 一覧の見せ方の切り替え（`--layout`）。
    layouts: Vec<(gtk::ToggleButton, Layout)>,
    /// 見せ方を変えたら設定に覚えるか。
    remember: Rc<Cell<bool>>,
    /// sparse checkout なら、一覧の上にそう出す（押すと、リポジトリの設定の「取得とフォルダ」へ）。
    sparse_note: gtk::Button,
    sparse_label: gtk::Label,
    on_show_folders: ShowFolders,
}

struct Inner {
    repo: RefCell<Option<Arc<Repository>>>,
    actions: RefCell<Option<Rc<Actions>>>,
    /// Commit の横の ▾（Commit and Push・Amend Last Commit）。
    commit_menu: gtk::MenuButton,
    status: RefCell<Option<Arc<StatusSnapshot>>>,
    /// 一覧に出しているファイル（絞り込み済み）。
    entries: RefCell<Vec<StatusEntry>>,
    /// 一覧の行ごとの、`entries` の番号（ディレクトリの行は None）。
    row_entries: RefCell<Vec<Option<usize>>>,
    /// 一覧の行（並びのまま。`store` と同じ）。部品は見えている行の分だけ作り、使い回す（変更が何千もあっても、
    /// 最初に出すときも status が届くたびも、全部の行の部品は作らない）。
    rows: RefCell<Vec<Row>>,
    /// 一覧の行の中身（`Row` を入れた BoxedAnyObject）と、その選択。
    store: gio::ListStore,
    selection: gtk::MultiSelection,
    /// 作った行の部品（行の部品の箱ごと）。行数・コンフリクトの状態が届いたら、見えている行だけ直す。
    cells: RefCell<HashMap<gtk::Box, Rc<RowCell>>>,
    /// 選び直しを待っている（選択の変化は、フォーカスが移り終えてから読む）世代。作り直したら捨てる。
    follow: Cell<u64>,
    layout: Cell<Layout>,
    /// 木で畳んでいるディレクトリ。
    collapsed: RefCell<std::collections::HashSet<String>>,
    /// 絞り込む前のすべてのファイル。
    all_entries: RefCell<Vec<StatusEntry>>,
    /// ファイルごとの行数（追加, 削除）。HEAD と作業ツリーの比べ。
    stats: RefCell<HashMap<String, LineCounts>>,
    /// 内容のコンフリクトのファイルに残っているマーカーの数と、rerere が解決を当てたか（パスごと）。
    conflict_states: RefCell<HashMap<String, ConflictState>>,
    list: gtk::ListView,
    /// 一覧が空のときの文（変更がない・絞り込みに合うファイルがない）。
    empty: gtk::Label,
    all: gtk::CheckButton,
    count: gtk::Label,
    filter: gtk::SearchEntry,
    subject: gtk::Entry,
    body: gtk::TextView,
    /// メッセージの入力の補助（下書き・最近のメッセージ・型とトレーラー・fixup!）。
    aids: Rc<crate::commitmsg::MessageAids>,
    amend: gtk::CheckButton,
    /// worktree ごとの Amend と絞り込み（書き込む先を切り替えたら、前の worktree の分をここに預け、戻ったら戻す。
    /// macOS 版は worktree ごとに Working Copy がある）。
    worktree_states: RefCell<HashMap<Option<std::path::PathBuf>, (bool, String)>>,
    commit: gtk::Button,
    /// コミットしている途中の worktree（2 回目の Ctrl+Return で、もう 1 つ git commit を始めない。worktree ごと
    /// なので、A の hooks を待つ間に B ではコミットできる。macOS 版は worktree ごとに Working Copy がある）。
    committing: RefCell<Committing>,
    /// 件名の文字数。
    summary_count: gtk::Label,
    message: gtk::Label,
    /// AI でメッセージを提案するボタンとそのアイコン（提案している間は「止める」）。
    suggest: gtk::Button,
    suggest_icon: crate::icon::Icon,
    /// 提案している問い合わせを止める印（提案している間だけ）。
    suggesting: RefCell<Option<Arc<std::sync::atomic::AtomicBool>>>,
    /// 最後に入れた提案（欄がまだその文なら、もう一度押したときにキャッシュを使わずに頼み直す）。
    last_suggestion: RefCell<Option<String>>,
    /// 本文の欄を畳む・開く（提案に本文があれば開く）。
    commit_collapse: CommitCollapse,
    diff: DiffWidget,
    /// 差分の中を探す帯（Ctrl+F）。
    find: crate::difffind::DiffFind,
    path: gtk::Label,
    lines: gtk::Button,
    discard: gtk::Button,
    /// 1 本の差分で表せないファイルで、作業ツリーの側と stage 済みの側を切り替える。
    sides: gtk::Box,
    worktree_side: gtk::ToggleButton,
    staged_side: gtk::ToggleButton,
    all_side: gtk::ToggleButton,
    /// 差分で見る側。
    side: Cell<Side>,
    /// すべてのファイルで、変えたファイルの差分で見る側。変更の一覧の側（`side`）とは別に持ち、初めは All。
    tree_side: Cell<Side>,
    /// 一覧を git status のように Staged・Unstaged の節に分けるか（覚える）と、その切り替え。
    sections: Cell<bool>,
    sections_button: gtk::ToggleButton,
    /// 一覧の行の `entries` の番号ごとの節（節分けでないときはすべて None）。
    entry_sections: RefCell<Vec<Option<Side>>>,
    /// 「すべてのファイル」の切り替え・木（出している間だけ）と、その置き場所。出している間は変更の一覧を隠す。
    all_files: gtk::ToggleButton,
    browser: RefCell<Option<Rc<crate::commitbrowser::Browser>>>,
    browser_holder: gtk::Box,
    include_row: gtk::Box,
    list_area: gtk::Overlay,
    /// すべてのファイルで開いているファイル（作り直しで選び直す）。
    tree_open: RefCell<Option<String>>,
    /// 画像の比べ方（ファイルを替えても保つ。プレビューの前後の絵も）。
    image_mode: Cell<crate::imagediff::Mode>,
    /// Markdown・SVG・VectorDrawable の見せ方の切り替えを置く所（`filepreview::switch`）と、開いているファイルを
    /// プレビューで開くボタン（History のすべてのファイルと同じ）。
    preview_switch: gtk::Box,
    preview_button: gtk::Button,
    /// 差分の代わりに出しているプレビュー（パスと部品）と、最後に外したプレビューのパスとスクロールの位置（同じ
    /// ファイルを読み直したら位置を保つ）。
    preview_shown: RefCell<Option<(String, gtk::Widget)>>,
    last_preview: RefCell<Option<(String, f64)>>,
    /// プレビューを描けなかったファイル（テキストで見せる。別のファイルを開くまで）。
    preview_off: RefCell<Option<String>>,
    /// すべてのファイルの木の HEAD（コミットして HEAD が動いたら作り直す）。
    browser_head: Cell<Option<Oid>>,
    /// すべてのファイルの HEAD の木（裏で 1 回で読み、HEAD が変わるまで使い回す）。
    browser_tree: Rc<crate::commitbrowser::TreeCache>,
    /// 一覧で 2 つ以上選んだときに並べている差分。
    multi: RefCell<Option<Multi>>,
    /// ファイルと見る側ごとの、変更のない所（隙間）の開き方（隙間の番号 → 上・下から見せる行数）。覚えない。
    open_gaps: RefCell<HashMap<(Side, String), GapOpenings>>,
    /// ファイル全体を表示（変更のない所をすべて開く・閉じる）。
    whole_file: gtk::ToggleButton,
    /// 節ごとの行数（Staged は HEAD と index、Unstaged は index と作業ツリー）。
    split_stats: RefCell<(HashMap<String, LineCounts>, HashMap<String, LineCounts>)>,
    /// コンフリクトのファイルの解決のボタン。
    conflict_buttons: gtk::Box,
    /// 差分（`diff`）か、コンフリクトのファイルのマージエディタ（`merge`）。
    right_stack: gtk::Stack,
    merge_holder: gtk::Box,
    /// 作ったマージエディタ（worktree とパスごと。ファイルを選び直しても、書き込む先の worktree を切り替えて
    /// 戻っても、編集中の Result を保つ）と、埋め込んでいるもの。
    editors: RefCell<HashMap<EditorKey, Rc<crate::merge::Editor>>>,
    /// 開いたときの自動の解決を済ませたファイル。
    auto_magic_done: RefCell<HashSet<EditorKey>>,
    embedded: RefCell<Option<Rc<crate::merge::Editor>>>,
    /// 改行を変換している・改行が混ざっているファイルの印（普段のファイルでは出さない）。
    line_endings: gtk::Label,
    /// 行を比べるときに無視する空白。無視している間は、1 本の差分（行ごとのチェック）にせず、行ごとの stage・
    /// 破棄もできない。覚えない。
    whitespace: crate::whitespace::Picker,
    /// 長い行を折り返す切り替え（アプリ全体の設定。空白のボタンの隣）。
    wrap: gtk::Button,
    /// 選んでいるファイル。
    selected: RefCell<Option<String>>,
    /// 出している差分。
    current: RefCell<Option<Arc<Working>>>,
    generation: Cell<u64>,
    /// プレビューを作り終えたファイル。status の読み直しで同じ中身の差分を読んでも、このファイルのプレビューが
    /// まだなら出し直す: 作っている間に読み直しが始まると、出来上がったプレビューは古いものとして捨てられ、読み
    /// 直しは同じ中身なので何も出さず、右の欄が空のまま残る（macOS 版と同じ）。
    preview_resolved: RefCell<Option<String>>,
    /// 一覧を作り直している間は、チェックの変化を操作として扱わない。
    rebuilding: Cell<bool>,
    /// 裏で読んでいる数（`--snapshot` はなくなるまで待つ）。
    pending: Rc<Cell<u32>>,
    /// 次に差分を出したとき、この行の印をクリックしたことにする（`--toggle-row`）。
    toggle_once: Cell<Option<u32>>,
    /// 変更のあるファイルの数が変わったときに呼ぶ。
    on_count: RefCell<Option<CountCallback>>,
    /// ファイルの行の右クリックのメニューに足す項目（パス、Blame できるか、File History を出せるか）。
    on_file_menu: RefCell<Option<FileMenuCallback>>,
}

/// コンフリクトのファイルの中身の状態（`conflictFiles`）: 残っているマーカーの数と、rerere が解決を当てたか。
#[derive(Clone, Copy, PartialEq, Eq)]
struct ConflictState {
    markers: u64,
    rerere: bool,
}

/// 一覧の 1 行の部品（使い回す。出している行は `item`）。
struct RowCell {
    item: RefCell<Option<Row>>,
    list_item: glib::WeakRef<gtk::ListItem>,
    line: gtk::Box,
    /// 木のディレクトリの ▸・▾（クリックで畳む・開く）。
    arrow: gtk::Label,
    check: gtk::CheckButton,
    state: gtk::Label,
    name: gtk::Label,
    /// 名前の後ろの薄い注記（Flat の親のディレクトリ、コンフリクトの「rerere」「no markers」）。
    detail: gtk::Label,
    counts: gtk::Box,
    discard: gtk::Button,
    /// 節の見出しの Stage All・Unstage All（ほかの行では出さない）。
    action: gtk::Button,
    /// 変更を捨てるボタンを、マウスを載せたときに出すか（コンフリクトと、stage 済みだけのファイルにはない）。
    can_discard: Cell<bool>,
    /// 中身を入れている間（チェックの変化を操作として扱わない）。
    binding: Cell<bool>,
}

/// マージエディタの鍵: worktree（作業ツリーの場所）とパス。
type EditorKey = (Option<std::path::PathBuf>, String);

type FileMenuCallback = Box<dyn Fn(&str, bool, bool) -> Vec<crate::menu::Item>>;

impl WorkingCopy {
    pub fn new(pending: Rc<Cell<u32>>) -> Self {
        // 左の上: コミットの入力。
        let subject = gtk::Entry::builder().placeholder_text("Summary").build();
        // 本文は等幅（macOS 版と同じ。72 桁の目安の縦線が 72 桁に合うように）。
        let body = gtk::TextView::builder()
            .monospace(true)
            .wrap_mode(gtk::WrapMode::WordChar)
            .top_margin(6)
            .bottom_margin(6)
            .left_margin(6)
            .right_margin(6)
            .build();
        let body_scrolled = gtk::ScrolledWindow::builder()
            .child(&body)
            .min_content_height(80)
            .vexpand(true)
            .hscrollbar_policy(gtk::PolicyType::Never)
            .has_frame(true)
            .build();
        // 本文の 72 桁の目安の縦線（72 桁で改行する慣習。macOS 版と同じ）。
        let body_box = gtk::Overlay::new();
        body_box.set_child(Some(&body_scrolled));
        body_box.add_overlay(&body_guide(&body));
        body_box.add_overlay(&body_placeholder(&body));
        let amend = gtk::CheckButton::with_label("Amend");
        let commit = gtk::Button::with_label("Commit");
        commit.add_css_class("suggested-action");
        // 押しても入力を取らない（macOS 版の NSButton と同じ。押した後も Summary・Description に入力が残る。取ると、
        // コミットでメッセージが空になってボタンが押せなくなり、入力がどこにもなくなる）。
        commit.set_focus_on_click(false);
        commit.set_tooltip_text(Some(&tr!("Commit the checked files (Ctrl+Return)")));
        // Commit の横の小さな ▾（枠なし、Commit の色にしない。macOS 版と同じ）。
        let commit_menu = gtk::MenuButton::builder()
            .tooltip_text(tr!("Commit and Push (Ctrl+Shift+Return), Amend"))
            .build();
        commit_menu.add_css_class("flat");
        commit_menu.add_css_class("compact-icon");
        let menu = gio::Menu::new();
        menu.append(Some("Commit and Push"), Some("win.commit-and-push"));
        menu.append(
            Some(&tr!("Amend Last Commit")),
            Some("win.amend-last-commit"),
        );
        commit_menu.set_menu_model(Some(&menu));
        // 開いて閉じた後も、Summary・差分などにフォーカスを残す（macOS 版と同じ）。
        crate::menu::keep_focus(&commit_menu);
        let aids = crate::commitmsg::MessageAids::new(&subject, &body, &amend);
        aids.install_fixups(&commit_menu, menu);
        let commit_group = gtk::Box::new(gtk::Orientation::Horizontal, 0);
        commit_group.append(&commit);
        commit_group.append(&commit_menu);
        // 詰めて並べる（macOS 版と同じ 3。左の列を macOS 版と同じ 280 の幅に収める）。
        let commit_row = gtk::Box::new(gtk::Orientation::Horizontal, 3);
        commit_row.append(&amend);
        for b in [&aids.history, &aids.insert] {
            b.add_css_class("compact-icon");
            commit_row.append(b);
        }
        // 件名の文字数（50 を超えたら黄、72 を超えたら橙。git の慣習）。
        let summary_count = gtk::Label::new(None);
        summary_count.set_hexpand(true);
        summary_count.set_xalign(1.0);
        summary_count.add_css_class("numeric");
        summary_count.add_css_class("caption");
        summary_count.set_tooltip_text(Some(&tr!(
            "Length of the summary (yellow over 50, orange over 72)"
        )));
        commit_row.append(&summary_count);
        // AI: stage 済みの変更からメッセージを提案する。
        let suggest = gtk::Button::new();
        // macOS 版と同じ sparkles のアイコン。
        let icon = crate::icon::Icon::default();
        icon.set(crate::icon::Kind::Sparkles, false);
        // 枠のあるボタン（macOS 版と同じ）。
        suggest.set_child(Some(&icon));
        crate::assist::track(
            &suggest,
            tr!("AI: suggest a commit message from the staged changes"),
        );
        commit_row.append(&suggest);
        commit_row.append(&commit_group);
        let message = gtk::Label::new(None);
        message.set_xalign(0.0);
        message.set_wrap(true);
        message.add_css_class("error");
        message.set_visible(false);

        // 左の下: 変更のあるファイルの一覧。
        // 太字の「Changes」と、すぐ右に「含めた数 / 変更の数」、右端に見せ方の切り替え（macOS 版と同じ）。
        let all = gtk::CheckButton::new();
        all.set_tooltip_text(Some(&tr!(
            "Include or exclude all listed files in the next commit"
        )));
        let count = gtk::Label::new(None);
        count.set_xalign(0.0);
        count.add_css_class("dim-label");
        count.add_css_class("caption");
        count.add_css_class("numeric");
        count.set_tooltip_text(Some(&tr!("Files in the next commit / changed files")));
        // 上の行: 変更｜すべてのファイル、右端に節分けと見せ方。その下の行: すべてを含めるチェックと数
        // （macOS 版と同じ。すべてのファイルでは下の行を隠す）。
        let changes_button = gtk::ToggleButton::with_label(&tr!("Changes"));
        changes_button.set_tooltip_text(Some(&tr!(
            "Changed files, with checkboxes for the next commit"
        )));
        let all_files = gtk::ToggleButton::with_label(&tr!("All Files"));
        all_files.set_group(Some(&changes_button));
        changes_button.set_active(true);
        all_files.set_tooltip_text(Some(&tr!(
            "Every file in the working tree (ignored files are left out)"
        )));
        let view_switch = gtk::Box::new(gtk::Orientation::Horizontal, 0);
        view_switch.add_css_class("linked");
        for b in [&changes_button, &all_files] {
            b.add_css_class("small-push");
            b.set_valign(gtk::Align::Center);
            view_switch.append(b);
        }
        let list_header = gtk::Box::new(gtk::Orientation::Horizontal, 6);
        list_header.append(&view_switch);
        let include_row = gtk::Box::new(gtk::Orientation::Horizontal, 2);
        include_row.append(&all);
        include_row.append(&count);
        let spacer = gtk::Box::new(gtk::Orientation::Horizontal, 0);
        spacer.set_hexpand(true);
        list_header.append(&spacer);
        // 一覧の見せ方の切り替え。
        let layouts = gtk::Box::new(gtk::Orientation::Horizontal, 0);
        layouts.add_css_class("linked");
        let mut layout_buttons: Vec<(gtk::ToggleButton, Layout)> = Vec::new();
        for (kind, tip, layout) in [
            (
                crate::icon::Kind::List,
                "Show files as a list of paths",
                Layout::List,
            ),
            (
                crate::icon::Kind::Tree,
                "Show files as a directory tree",
                Layout::Tree,
            ),
            (
                crate::icon::Kind::Doc,
                "Show the file name first and the parent directory dimmed",
                Layout::Flat,
            ),
        ] {
            let icon = crate::icon::Icon::default();
            icon.set(kind, false);
            let button = gtk::ToggleButton::new();
            button.set_child(Some(&icon));
            // 変更｜すべてのファイルと同じ高さに（macOS 版の小さなセグメント）。
            button.add_css_class("small-push");
            button.set_valign(gtk::Align::Center);
            button.set_tooltip_text(Some(&amonhen_model::i18n::translate(tip)));
            if let Some(first) = layout_buttons.first() {
                button.set_group(Some(&first.0));
            }
            layouts.append(&button);
            layout_buttons.push((button, layout));
        }
        layout_buttons[0].0.set_active(true);
        // 一覧を Staged・Unstaged の節に分ける（git status と同じ。macOS 版と同じ）。
        let sections_button = gtk::ToggleButton::new();
        let sections_icon = crate::icon::Icon::default();
        sections_icon.set(crate::icon::Kind::TwoUp, false);
        sections_button.set_child(Some(&sections_icon));
        sections_button.add_css_class("flat");
        sections_button.set_tooltip_text(Some(&tr!(
            "Split the list into Staged and Unstaged, like git status (a partly staged file is in both)"
        )));
        sections_button.set_active(crate::settings::bool(SECTIONS));
        list_header.append(&sections_button);
        list_header.append(&layouts);
        let filter = gtk::SearchEntry::builder()
            .placeholder_text(tr!("Filter by path"))
            .build();
        // 見えている行だけに部品を作る（変更が何千もあっても、最初に出すときに固まらない）。何行も選べる（Space・
        // Enter で選んだファイルをまとめて含める・外す。macOS 版と同じ）。クリックは選ぶだけ（activate しない）。
        let store = gio::ListStore::new::<glib::BoxedAnyObject>();
        let selection = gtk::MultiSelection::new(Some(store.clone()));
        let factory = gtk::SignalListItemFactory::new();
        let list = gtk::ListView::new(Some(selection.clone()), Some(factory.clone()));
        list.add_css_class("navigation-sidebar");
        // 一覧の真ん中に（macOS 版と同じ）。
        let empty = gtk::Label::new(None);
        empty.add_css_class("dim-label");
        empty.set_valign(gtk::Align::Center);
        empty.set_can_target(false);
        let list_scrolled = gtk::ScrolledWindow::builder()
            .child(&list)
            .vexpand(true)
            .hscrollbar_policy(gtk::PolicyType::Never)
            .build();
        // 一覧が空のときの文は、一覧の上に重ねる（GtkListView には placeholder がない）。
        let list_area = gtk::Overlay::new();
        list_area.set_child(Some(&list_scrolled));
        list_area.add_overlay(&empty);

        // 右の列は上下 2 段: 上にコミットの入力、下に差分。間の仕切りをドラッグするとメッセージの欄の高さが変わり、
        // 位置は覚えておく。窓の高さが変わったときは、差分の側が伸び縮みする（macOS 版と同じ）。件名の左のボタンで、
        // 件名の 1 行に畳める（数と Commit はその行に移る）。
        let collapse = gtk::Button::from_icon_name("pan-down-symbolic");
        collapse.add_css_class("flat");
        collapse.set_valign(gtk::Align::Center);
        let subject_row = gtk::Box::new(gtk::Orientation::Horizontal, 4);
        subject.set_hexpand(true);
        subject_row.append(&collapse);
        subject_row.append(&subject);
        let message_part = gtk::Box::new(gtk::Orientation::Vertical, 8);
        message_part.set_margin_top(10);
        message_part.set_margin_bottom(6);
        message_part.set_margin_start(10);
        message_part.set_margin_end(10);
        message_part.append(&subject_row);
        message_part.append(&body_box);
        message_part.append(&commit_row);
        message_part.append(&message);
        // 左の列: 変更のあるファイルの一覧（上から下まで。macOS 版と同じ）。
        let files_part = gtk::Box::new(gtk::Orientation::Vertical, 8);
        files_part.set_margin_top(10);
        files_part.set_margin_bottom(10);
        files_part.set_margin_start(10);
        files_part.set_margin_end(10);
        list_scrolled.set_min_content_height(100);
        files_part.append(&list_header);
        files_part.append(&include_row);
        // sparse checkout なら、一覧の上にそう出す（取り出していないフォルダのファイルは変更に出ない。macOS 版と同じ）。
        let sparse_label = gtk::Label::new(None);
        sparse_label.add_css_class("dim-label");
        sparse_label.add_css_class("caption");
        sparse_label.set_ellipsize(gtk::pango::EllipsizeMode::End);
        let sparse_icon = crate::icon::Icon::default();
        sparse_icon.set(crate::icon::Kind::FolderMinus, false);
        let sparse_box = gtk::Box::new(gtk::Orientation::Horizontal, 4);
        sparse_box.append(&sparse_icon);
        sparse_box.append(&sparse_label);
        let sparse_note = gtk::Button::new();
        sparse_note.set_child(Some(&sparse_box));
        sparse_note.add_css_class("flat");
        sparse_note.set_halign(gtk::Align::Start);
        sparse_note.set_visible(false);
        let on_show_folders: ShowFolders = Rc::default();
        let f = on_show_folders.clone();
        sparse_note.connect_clicked(move |_| {
            let show = f.borrow().clone();
            if let Some(show) = show {
                show();
            }
        });
        files_part.append(&sparse_note);
        files_part.append(&filter);
        files_part.append(&list_area);
        let browser_holder = gtk::Box::new(gtk::Orientation::Vertical, 0);
        browser_holder.set_vexpand(true);
        browser_holder.set_visible(false);
        files_part.append(&browser_holder);
        let left = files_part;

        // 右: 操作のボタンと差分。
        let path = gtk::Label::new(None);
        path.set_xalign(0.0);
        path.set_hexpand(true);
        // ふつうの太さで、長いパスは真ん中を省く（macOS 版と同じ）。
        path.set_ellipsize(gtk::pango::EllipsizeMode::Middle);
        let lines = gtk::Button::with_label("Stage Lines");
        let discard = gtk::Button::with_label("Discard File");
        // 見る側の切り替えと同じ小さなボタン（macOS 版の controlSize small）。
        for b in [&lines, &discard] {
            b.add_css_class("small-push");
            b.set_valign(gtk::Align::Center);
        }
        let worktree_side = gtk::ToggleButton::with_label("Unstaged");
        worktree_side.set_tooltip_text(Some(&tr!(
            "Changes in the working tree that are not staged yet"
        )));
        let staged_side = gtk::ToggleButton::with_label("Staged");
        staged_side.set_tooltip_text(Some(&tr!("Staged changes (included in the next commit)")));
        staged_side.set_group(Some(&worktree_side));
        let all_side = gtk::ToggleButton::with_label("All");
        all_side.set_tooltip_text(Some(&tr!(
            "Every change from HEAD to the working tree (the bar on the left of each line shows whether it’s staged)"
        )));
        all_side.set_group(Some(&worktree_side));
        worktree_side.set_active(true);
        // macOS 版の小さいセグメントと同じ大きさ（`small-push`）。
        for b in [&worktree_side, &staged_side, &all_side] {
            b.add_css_class("small-push");
            b.set_valign(gtk::Align::Center);
        }
        let sides = gtk::Box::new(gtk::Orientation::Horizontal, 0);
        sides.add_css_class("linked");
        sides.append(&worktree_side);
        sides.append(&staged_side);
        sides.append(&all_side);
        sides.set_visible(false);
        let conflict_buttons = gtk::Box::new(gtk::Orientation::Horizontal, 6);
        conflict_buttons.set_visible(false);
        let bar = gtk::Box::new(gtk::Orientation::Horizontal, 6);
        bar.set_margin_top(6);
        bar.set_margin_bottom(6);
        bar.set_margin_start(10);
        bar.set_margin_end(10);
        bar.append(&path);
        let line_endings = gtk::Label::new(None);
        line_endings.add_css_class("caption");
        line_endings.set_visible(false);
        bar.append(&line_endings);
        // ファイル全体を表示: 変更のない所をすべて開く・閉じる（macOS 版と同じ）。
        let whole_file = gtk::ToggleButton::new();
        let whole_icon = crate::icon::Icon::default();
        whole_icon.set(crate::icon::Kind::Doc, false);
        whole_file.set_child(Some(&whole_icon));
        whole_file.add_css_class("flat");
        whole_file.set_tooltip_text(Some(&tr!(
            "Open every unchanged part of the file (each part also opens from its own row)"
        )));
        whole_file.set_visible(false);
        bar.append(&whole_file);
        let whitespace = crate::whitespace::Picker::new();
        whitespace.widget().set_visible(false);
        bar.append(whitespace.widget());
        // 長い行を折り返す（空白のボタンの隣。macOS 版と同じ）。
        let wrap = crate::diff::wrap_button();
        wrap.set_visible(false);
        bar.append(&wrap);
        // 開いているファイルをプレビューで開く（History のすべてのファイルと同じ。macOS 版の Quick Look）。
        let preview_icon = crate::icon::Icon::default();
        preview_icon.set(crate::icon::Kind::Eye, false);
        let preview_button = gtk::Button::new();
        preview_button.set_child(Some(&preview_icon));
        preview_button.add_css_class("flat");
        preview_button.set_valign(gtk::Align::Center);
        preview_button.set_tooltip_text(Some(&tr!("Open this file in a preview")));
        preview_button.update_property(&[gtk::accessible::Property::Label(&tr!("Preview"))]);
        preview_button.set_visible(false);
        bar.append(&preview_button);
        // Markdown・SVG・VectorDrawable の見せ方の切り替え（そのファイルを開いたときだけ）。
        let preview_switch = gtk::Box::new(gtk::Orientation::Horizontal, 0);
        preview_switch.set_valign(gtk::Align::Center);
        preview_switch.set_visible(false);
        bar.append(&preview_switch);
        bar.append(&sides);
        bar.append(&conflict_buttons);
        // macOS 版と同じく、捨てる・行を含める の順。
        bar.append(&discard);
        bar.append(&lines);
        // 帯のボタンは押してもフォーカスを取らない（押した後も差分の J・K・Space が効くように。macOS 版と同じ）。
        for b in [
            whole_file.upcast_ref::<gtk::Widget>(),
            preview_button.upcast_ref(),
            worktree_side.upcast_ref(),
            staged_side.upcast_ref(),
            all_side.upcast_ref(),
            discard.upcast_ref(),
            lines.upcast_ref(),
        ] {
            b.set_focus_on_click(false);
        }
        let diff = DiffWidget::default();
        let diff_scrolled = gtk::ScrolledWindow::builder()
            .child(&diff)
            .vexpand(true)
            .build();
        let right = gtk::Box::new(gtk::Orientation::Vertical, 0);
        right.append(&bar);
        right.append(&gtk::Separator::new(gtk::Orientation::Horizontal));
        // コンフリクトのファイルは、差分の代わりにマージエディタを出す（macOS 版と同じ）。
        let merge_holder = gtk::Box::new(gtk::Orientation::Vertical, 0);
        let right_stack = gtk::Stack::new();
        right_stack.set_vexpand(true);
        // 差分の上に検索の帯（macOS 版と同じく、どの差分でも Ctrl+F で探せる）。
        let diff_area = gtk::Box::new(gtk::Orientation::Vertical, 0);
        let (find, find_bar) = crate::difffind::DiffFind::new(&diff, &diff_area);
        diff_area.append(&find_bar);
        diff_area.append(&diff_scrolled);
        right_stack.add_named(&diff_area, Some("diff"));
        right_stack.add_named(&merge_holder, Some("merge"));
        right.append(&right_stack);
        let message_split = gtk::Paned::new(gtk::Orientation::Vertical);
        message_split.set_start_child(Some(&message_part));
        message_split.set_end_child(Some(&right));
        message_split.set_resize_start_child(false);
        message_split.set_shrink_start_child(false);
        message_split.set_shrink_end_child(false);
        let collapsed = Rc::new(Cell::new(crate::settings::bool(COMMIT_COLLAPSED)));
        remember_message_height(&message_split, collapsed.clone());
        let commit_collapse = CommitCollapse {
            button: collapse.clone(),
            subject_row,
            commit_row: commit_row.clone(),
            body_box: body_box.clone(),
            summary_count: summary_count.clone(),
            after_count: aids.insert.clone(),
            commit_group: commit_group.clone(),
            split: message_split.clone(),
            collapsed,
        };
        commit_collapse.apply();
        let c = commit_collapse.clone();
        collapse.connect_clicked(move |_| c.toggle());
        let right = message_split;

        let root = gtk::Paned::new(gtk::Orientation::Horizontal);
        root.set_start_child(Some(&left));
        root.set_end_child(Some(&right));
        root.set_resize_start_child(false);
        // 左の列は最小の幅より狭くしない（「Commit 3 Files」などで行が伸びると、左の余白が削られて詰まる）。
        root.set_shrink_start_child(false);
        root.set_position(280);

        let inner = Rc::new(Inner {
            repo: RefCell::default(),
            actions: RefCell::default(),
            commit_menu: commit_menu.clone(),
            status: RefCell::default(),
            entries: RefCell::default(),
            row_entries: RefCell::default(),
            rows: RefCell::default(),
            store,
            selection,
            cells: RefCell::default(),
            follow: Cell::new(0),
            layout: Cell::new(Layout::List),
            collapsed: RefCell::default(),
            all_entries: RefCell::default(),
            stats: RefCell::default(),
            conflict_states: RefCell::default(),
            list,
            empty,
            all,
            count,
            filter,
            subject,
            body,
            aids,
            amend,
            worktree_states: RefCell::default(),
            commit,
            committing: RefCell::default(),
            summary_count,
            message,
            suggest: suggest.clone(),
            suggest_icon: icon.clone(),
            suggesting: RefCell::default(),
            last_suggestion: RefCell::default(),
            commit_collapse: commit_collapse.clone(),
            diff,
            find,
            path,
            lines,
            discard,
            sides,
            worktree_side,
            staged_side,
            all_side,
            side: Cell::new(Side::Unstaged),
            tree_side: Cell::new(Side::All),
            sections: Cell::new(crate::settings::bool(SECTIONS)),
            sections_button: sections_button.clone(),
            entry_sections: RefCell::default(),
            open_gaps: RefCell::default(),
            multi: RefCell::default(),
            all_files: all_files.clone(),
            browser: RefCell::default(),
            browser_holder: browser_holder.clone(),
            include_row: include_row.clone(),
            list_area: list_area.clone(),
            tree_open: RefCell::default(),
            browser_head: Cell::default(),
            browser_tree: Rc::default(),
            image_mode: Cell::default(),
            preview_switch,
            preview_button,
            preview_shown: RefCell::default(),
            last_preview: RefCell::default(),
            preview_off: RefCell::default(),
            whole_file: whole_file.clone(),
            split_stats: RefCell::default(),
            conflict_buttons,
            right_stack,
            merge_holder,
            editors: RefCell::default(),
            auto_magic_done: RefCell::default(),
            embedded: RefCell::default(),
            line_endings,
            whitespace,
            wrap,
            selected: RefCell::default(),
            current: RefCell::default(),
            generation: Cell::new(0),
            preview_resolved: RefCell::new(None),
            rebuilding: Cell::new(false),
            pending,
            toggle_once: Cell::new(None),
            on_count: RefCell::default(),
            on_file_menu: RefCell::default(),
        });
        Inner::connect(&inner);
        Inner::install_factory(&inner, &factory);
        // プレビューの見せ方を選び直したら（History の変更でも）、出しているファイルを出し直す。
        let weak = Rc::downgrade(&inner);
        crate::settings::connect_changed_while(&inner.preview_switch, move |key| {
            if crate::filepreview::is_choice_key(key)
                && let Some(this) = weak.upgrade()
            {
                Inner::reload_shown(&this);
            }
        });
        let weak = Rc::downgrade(&inner);
        inner.preview_button.connect_clicked(move |_| {
            if let Some(this) = weak.upgrade() {
                Inner::open_in_preview(&this);
            }
        });
        let weak = Rc::downgrade(&inner);
        inner.whitespace.connect_changed(move || {
            if let Some(this) = weak.upgrade() {
                Inner::whitespace_changed(&this);
            }
        });
        let weak = Rc::downgrade(&inner);
        suggest.connect_clicked(move |_| {
            if let Some(this) = weak.upgrade() {
                Inner::suggest_message(&this);
            }
        });
        // 確認用（`--ai suggest`）: 状態を読んでから押す。
        let (b, w) = (suggest.downgrade(), Rc::downgrade(&inner));
        crate::assist::auto(
            "suggest",
            move || {
                b.upgrade().is_some_and(|b| b.is_mapped())
                    && w.upgrade().is_some_and(|w| w.status.borrow().is_some())
            },
            {
                let b = suggest.downgrade();
                move || {
                    if let Some(b) = b.upgrade() {
                        b.emit_clicked();
                    }
                }
            },
        );
        let layouts = layout_buttons.clone();
        let remember = Rc::new(Cell::new(true));
        for (button, layout) in layout_buttons {
            let weak = Rc::downgrade(&inner);
            let remember = remember.clone();
            button.connect_toggled(move |b| {
                if let Some(this) = weak.upgrade()
                    && b.is_active()
                {
                    this.layout.set(layout);
                    Inner::rebuild_list(&this);
                    if let Some(browser) = this.browser.borrow().as_ref() {
                        browser.set_flat(layout != Layout::Tree);
                    }
                    // 次に開く窓も同じ見せ方にする（`--layout` では覚えない）。
                    if remember.get() {
                        crate::settings::set_string(
                            crate::settings::WORKING_COPY_LAYOUT,
                            layout.name(),
                        );
                    }
                }
            });
        }
        // 前に選んだ見せ方。
        let saved = crate::settings::string(crate::settings::WORKING_COPY_LAYOUT);
        if let Some((button, _)) = layouts
            .iter()
            .find(|(_, l)| Some(l.name()) == saved.as_deref())
        {
            remember.set(false);
            button.set_active(true);
            remember.set(true);
        }
        inner.update_buttons();
        Self {
            root,
            inner,
            layouts,
            remember,
            sparse_note,
            sparse_label,
            on_show_folders,
        }
    }

    /// sparse checkout なら、一覧の上にそう出す（取り出していないフォルダのファイルは変更に出ない）。
    pub fn set_sparse(&self, sparse: Option<&crate::repoform::Sparse>) {
        self.sparse_note.set_visible(sparse.is_some());
        let Some(sparse) = sparse else { return };
        self.sparse_label.set_text(&if sparse.cone {
            tr!(
                "Only some folders are checked out ({count})",
                count = sparse.folders.len()
            )
        } else {
            tr!("Only some files are checked out")
        });
        self.sparse_note.set_tooltip_text(Some(&format!(
            "{}\n{}",
            sparse.help(),
            tr!("Click to change them in Settings > Fetching and Folders.")
        )));
    }

    /// sparse checkout の知らせを押したら `f` を呼ぶ（リポジトリの設定の「取得とフォルダ」を開く）。
    pub fn connect_show_folders(&self, f: impl Fn() + 'static) {
        self.on_show_folders.replace(Some(Rc::new(f)));
    }

    pub fn set_repo(&self, repo: Arc<Repository>) {
        let old = self.inner.repo.replace(Some(repo.clone()));
        let workdir = repo.paths().workdir;
        // 書き込む先の worktree を切り替えた: 前の worktree のマージエディタを外す（作ったものは戻ったときに使う）。
        let moved = old
            .as_ref()
            .map(|old| old.paths().workdir)
            .filter(|old| *old != workdir);
        if moved.is_some() {
            self.inner.unembed();
            // 前の worktree の一覧・差分・コンフリクトの帯は、すぐ外す（新しい status が届くまでの間に、前の
            // worktree のファイルを捨てる・含めると、同じパスの今の worktree のファイルに効いてしまう）。
            Inner::forget_status(&self.inner);
        }
        self.inner.aids.set_repo(repo);
        // Amend と絞り込みも worktree ごと（A で入れた Amend のまま B でコミットすると、B の HEAD を直してしまう）。
        if let Some(old) = moved {
            let inner = &self.inner;
            let (amend, filter) = {
                let mut states = inner.worktree_states.borrow_mut();
                states.insert(old, (inner.amend.is_active(), inner.filter.text().into()));
                states.remove(&workdir).unwrap_or_default()
            };
            inner.amend.set_active(amend);
            inner.filter.set_text(&filter);
            // Amend のまま戻ってきて、メッセージが空なら HEAD のメッセージを入れる（入れる前に替えていたとき。
            // Amend が前の worktree でも入っていれば toggled が来ない）。
            if amend && inner.message_is_empty() {
                Inner::fill_head_message(inner);
            }
            inner.update_buttons();
        }
    }

    /// 確かめる窓や、知らせに使う。
    pub fn set_actions(&self, actions: Rc<Actions>) {
        crate::appmenu::retitle_on_show(&self.inner.commit_menu, &actions);
        // 上流がなければ、Commit ▾ のツールチップも Commit and Publish（macOS 版と同じ）。
        let (menu, weak) = (self.inner.commit_menu.downgrade(), Rc::downgrade(&actions));
        let retip = move || {
            let (Some(menu), Some(actions)) = (menu.upgrade(), weak.upgrade()) else {
                return;
            };
            menu.set_tooltip_text(Some(&if actions.publishes() {
                tr!("Commit and Publish (Ctrl+Shift+Return), Amend")
            } else {
                tr!("Commit and Push (Ctrl+Shift+Return), Amend")
            }));
        };
        retip();
        actions.connect_publishes_changed(retip);
        self.inner.actions.replace(Some(actions));
        self.inner.update_buttons();
    }

    /// 新しい status を出す。同じスナップショットなら何もしない。
    pub fn show(&self, status: Arc<StatusSnapshot>) {
        Inner::show(&self.inner, status);
    }

    /// 次に差分を出したとき、`row` 行の印をクリックしたことにする（確認用）。
    pub fn toggle_row_once(&self, row: u32) {
        self.inner.toggle_once.set(Some(row));
    }

    /// 一覧の見せ方を `list`・`tree`・`flat` にする。
    pub fn set_layout(&self, name: &str) {
        let wanted = match name {
            "tree" => Layout::Tree,
            "flat" => Layout::Flat,
            _ => Layout::List,
        };
        if let Some((button, _)) = self.layouts.iter().find(|(_, l)| *l == wanted) {
            self.remember.set(false);
            button.set_active(true);
            self.remember.set(true);
        }
    }

    /// マーカーの残っていないコンフリクトのファイルを、まとめて解決済みにする（帯から）。
    pub fn mark_without_markers(&self, paths: Vec<String>) {
        self.inner.mark_without_markers(paths);
    }

    /// 次に status が届いたとき、`path` を選ぶ。
    pub fn select_path(&self, path: &str) {
        // その 1 行だけにする（作り直しが前の選びを残さないように。macOS 版と同じ）。
        self.inner.rebuilding.set(true);
        self.inner.selection.unselect_all();
        self.inner.rebuilding.set(false);
        self.inner.selected.replace(Some(path.to_owned()));
    }

    /// `path` の行の右クリックのメニューの項目の名前（確認用。区切りは `---`）。
    pub fn file_menu_titles(&self, path: &str) -> Option<Vec<String>> {
        let entry = self
            .inner
            .all_entries
            .borrow()
            .iter()
            .find(|e| e.path == path)
            .cloned()?;
        Some(crate::menu::titles(&Inner::file_menu(&self.inner, &entry)))
    }

    /// Commit メニューの Commit（コミットできるときだけ）。`then` はコミットできた後に呼ぶ。
    pub fn commit_from_menu(&self, then: Option<AfterCommit>) {
        if self.inner.commit.is_sensitive() {
            Inner::commit(&self.inner, then);
        }
    }

    /// 覚えている・埋め込んだマージエディタに、保存していない Result の変更がある（閉じる前に確かめる）。
    pub fn has_unsaved_merge_edits(&self) -> bool {
        self.inner
            .editors
            .borrow()
            .values()
            .any(|e| e.has_unsaved_changes())
            || self
                .inner
                .embedded
                .borrow()
                .as_ref()
                .is_some_and(|e| e.has_unsaved_changes())
    }

    /// Amend Last Commit: 直前のコミットを直す（メッセージを入れておく）。
    pub fn amend_last_commit(&self) {
        let inner = &self.inner;
        if inner.amend.is_active() {
            // もう入っていれば toggled が来ないので、ここで直前のメッセージを入れる（macOS 版と同じ）。
            if inner.message_is_empty() {
                Inner::fill_head_message(inner);
            }
        } else {
            inner.amend.set_active(true);
        }
    }

    /// Commit メニューの Stage All（コンフリクト以外の、stage していない変更をすべて含める）。
    pub fn stage_all(&self) {
        let paths: Vec<String> = self
            .inner
            .all_entries
            .borrow()
            .iter()
            .filter(|e| e.kind != StatusKind::Unmerged && e.is_unstaged())
            .map(|e| e.path.clone())
            .collect();
        if paths.is_empty() {
            return;
        }
        Inner::perform(&self.inner, move |repo| {
            let paths: Vec<&str> = paths.iter().map(String::as_str).collect();
            repo.stage(&paths)
        });
    }

    /// ファイルの行の右クリックのメニューに、`f(パス, Blame できるか, File History を出せるか)` の項目
    /// （Blame・File History）を足す。
    pub fn connect_file_menu(
        &self,
        f: impl Fn(&str, bool, bool) -> Vec<crate::menu::Item> + 'static,
    ) {
        self.inner.on_file_menu.replace(Some(Box::new(f)));
    }

    pub fn connect_count(&self, f: impl Fn(usize) + 'static) {
        self.inner.on_count.replace(Some(Box::new(f)));
    }
}

impl Inner {
    fn connect(this: &Rc<Self>) {
        let weak = Rc::downgrade(this);
        this.selection.connect_selection_changed(move |_, _, _| {
            let Some(this) = weak.upgrade() else { return };
            if this.rebuilding.get() {
                return;
            }
            // クリック・キーでフォーカスが移り終えてから、どの行かを読む（続けて変わったら 1 回だけ）。
            let generation = this.follow.get() + 1;
            this.follow.set(generation);
            let weak = Rc::downgrade(&this);
            glib::idle_add_local_once(move || {
                if let Some(this) = weak.upgrade()
                    && this.follow.get() == generation
                {
                    Inner::follow_selection(&this);
                }
            });
        });
        let weak = Rc::downgrade(this);
        this.all.connect_toggled(move |all| {
            let Some(this) = weak.upgrade() else { return };
            if this.rebuilding.get() {
                return;
            }
            let paths: Vec<String> = this
                .entries
                .borrow()
                .iter()
                .filter(|e| e.kind != StatusKind::Unmerged)
                .map(|e| e.path.clone())
                .collect();
            let stage = all.is_active();
            Inner::run(&this, move |repo| {
                let paths: Vec<&str> = paths.iter().map(String::as_str).collect();
                if stage {
                    repo.stage(&paths)
                } else {
                    repo.unstage(&paths)
                }
            });
        });
        let weak = Rc::downgrade(this);
        this.filter.connect_search_changed(move |_| {
            if let Some(this) = weak.upgrade() {
                Inner::rebuild_list(&this);
            }
        });
        // 別の窓のマージエディタを解決せずに閉じた: そのファイルを出していれば（「別の窓で開いている」の案内の
        // まま）、ここに埋め込み直す（同じ行を押し直しても何も起きないので。macOS 版と同じ）。
        let weak = Rc::downgrade(this);
        crate::merge::connect_window_closed(move |workdir, path| {
            let Some(this) = weak.upgrade() else {
                return false;
            };
            let same_worktree = this.repo().and_then(|r| r.paths().workdir).as_deref() == workdir;
            if same_worktree
                && this.embedded.borrow().is_none()
                && this.conflict_buttons.is_visible()
                && this.selected.borrow().as_deref() == Some(path)
            {
                Inner::show_conflict(&this, path, this.generation.get());
            }
            true
        });
        // 埋め込んだマージエディタにフォーカスがある間は、Ctrl+Return をエディタに渡す（Commit のキーだけを外す。
        // メニューの項目は使えるまま。macOS 版と同じ）。
        let focus = gtk::EventControllerFocus::new();
        let weak = Rc::downgrade(this);
        focus.connect_contains_focus_notify(move |focus| {
            let Some(app) = weak
                .upgrade()
                .and_then(|this| this.list.root())
                .and_downcast::<gtk::Window>()
                .and_then(|w| w.application())
            else {
                return;
            };
            let key = amonhen_commands::COMMANDS
                .iter()
                .find(|c| c.id == "commit")
                .and_then(|c| c.gtk_accel())
                .filter(|_| !focus.contains_focus());
            let keys: Vec<&str> = key.as_deref().into_iter().collect();
            app.set_accels_for_action("win.commit", &keys);
        });
        this.merge_holder.add_controller(focus);
        // Esc で絞り込みを消す（macOS 版の検索欄と同じ）。
        this.filter.connect_stop_search(|entry| entry.set_text(""));
        let weak = Rc::downgrade(this);
        this.diff.connect_mark(move |rows| {
            let Some(this) = weak.upgrade() else { return };
            Inner::set_rows(&this, rows, None);
        });
        // 隙間の行のボタン: 出しているファイルの、その変更のない所の開き方を変えて読み直す。
        let weak = Rc::downgrade(this);
        this.diff.connect_set_gap(move |gap, opening| {
            let Some(this) = weak.upgrade() else { return };
            // 並べた差分: 隙間の番号をファイルとその中の番号に直す。
            let target = this.multi.borrow().as_ref().and_then(|m| {
                let &(file, first, _) =
                    m.offsets.iter().rev().find(|(_, first, _)| *first <= gap)?;
                Some((m.diffs.get(file)?.entry.path.clone(), gap - first))
            });
            if let Some((path, local)) = target {
                {
                    let mut gaps = this.open_gaps.borrow_mut();
                    let map = gaps.entry((this.side.get(), path)).or_default();
                    match opening {
                        Some(o) => {
                            map.insert(local, o);
                        }
                        None => {
                            map.remove(&local);
                        }
                    }
                }
                let chosen = this.chosen_entries();
                Inner::show_multi(&this, chosen, true);
                return;
            }
            let Some(entry) = this.selected_entry() else {
                return;
            };
            {
                let mut gaps = this.open_gaps.borrow_mut();
                let map = gaps
                    .entry((this.side.get(), entry.path.clone()))
                    .or_default();
                match opening {
                    Some(o) => {
                        map.insert(gap, o);
                    }
                    None => {
                        map.remove(&gap);
                    }
                }
            }
            Inner::load_diff(&this, entry, true);
        });
        // 並べた差分の見出し: 押すとそのファイルを畳む・開く、⋯ でそのファイルの Stage・Unstage・Discard…。
        let weak = Rc::downgrade(this);
        this.diff.connect_toggle_file(move |file| {
            let Some(this) = weak.upgrade() else { return };
            {
                let mut multi = this.multi.borrow_mut();
                let Some(m) = multi.as_mut() else { return };
                let Some(path) = m.diffs.get(file).map(|d| d.entry.path.clone()) else {
                    return;
                };
                if !m.collapsed.remove(&path) {
                    m.collapsed.insert(path);
                }
            }
            Inner::show_multi_view(&this, true);
        });
        let weak = Rc::downgrade(this);
        this.diff.connect_file_menu(move |file, _, x, y| {
            let Some(this) = weak.upgrade() else { return };
            let entry = file.and_then(|f| {
                let multi = this.multi.borrow();
                let path = multi.as_ref()?.diffs.get(f)?.entry.path.clone();
                this.all_entries
                    .borrow()
                    .iter()
                    .find(|e| e.path == path)
                    .cloned()
            });
            let Some(entry) = entry else { return };
            let unstage = entry.is_staged() && !entry.is_unstaged();
            let mut items = Vec::new();
            let (w, e) = (Rc::downgrade(&this), entry.clone());
            items.push(crate::menu::action(
                if unstage { "Unstage" } else { "Stage" },
                move || {
                    if let Some(this) = w.upgrade() {
                        Inner::toggle_entry(&this, &e);
                    }
                },
            ));
            if entry.is_unstaged() {
                let (w, e) = (Rc::downgrade(&this), entry.clone());
                items.push(crate::menu::action("Discard…", move || {
                    if let Some(this) = w.upgrade() {
                        Inner::discard_file(&this, &e);
                    }
                }));
            }
            crate::menu::popup(&this.diff, x, y, items);
        });
        // 行・hunk の Discard（hunk の見出し・右クリック）: 確かめずに捨てる（Undo で戻せる。macOS 版と同じ）。
        let weak = Rc::downgrade(this);
        this.diff.connect_discard_rows(move |rows| {
            if let Some(this) = weak.upgrade() {
                Inner::discard_rows(&this, rows);
            }
        });
        // ファイル全体を表示: 変更のない所をすべて開く・すべて閉じる。
        let weak = Rc::downgrade(this);
        this.whole_file.connect_clicked(move |b| {
            let Some(this) = weak.upgrade() else { return };
            let Some(entry) = this.selected_entry() else {
                return;
            };
            let gaps = this
                .current
                .borrow()
                .as_ref()
                .and_then(|c| c.0.as_ref())
                .map_or(0, |w| {
                    w.file
                        .lines
                        .iter()
                        .filter(|l| l.kind == DiffRow::HUNK)
                        .count()
                });
            let open: HashMap<u32, (u32, u32)> = if b.is_active() {
                (0..gaps as u32).map(|g| (g, (0, u32::MAX))).collect()
            } else {
                HashMap::new()
            };
            this.open_gaps
                .borrow_mut()
                .insert((this.side.get(), entry.path.clone()), open);
            Inner::load_diff(&this, entry, true);
        });
        // 行の Stage の仕方を変えたら、出している差分を描き直す。
        let weak = Rc::downgrade(this);
        crate::settings::connect_changed_while(&this.diff, move |key| {
            if key != crate::settings::LINE_STAGE_STYLE {
                return;
            }
            let Some(this) = weak.upgrade() else { return };
            if let Some(entry) = this.selected_entry() {
                Inner::load_diff(&this, entry, true);
            }
            this.update_buttons();
        });
        // 一覧のキー（macOS 版と同じ）: Space・Enter で選んだファイルを含める・外す、⌫・Delete で捨てる（確かめて）。
        let keys = gtk::EventControllerKey::new();
        keys.set_propagation_phase(gtk::PropagationPhase::Capture);
        let weak = Rc::downgrade(this);
        keys.connect_key_pressed(move |_, key, _, modifiers| {
            let Some(this) = weak.upgrade() else {
                return glib::Propagation::Proceed;
            };
            if modifiers.intersects(
                gtk::gdk::ModifierType::CONTROL_MASK
                    | gtk::gdk::ModifierType::ALT_MASK
                    | gtk::gdk::ModifierType::SUPER_MASK,
            ) || this.filter.has_focus()
            {
                return glib::Propagation::Proceed;
            }
            if Inner::list_key(&this, key) {
                glib::Propagation::Stop
            } else {
                glib::Propagation::Proceed
            }
        });
        this.list.add_controller(keys);
        // 差分のキー: Space で選んだ行を含める・外す、⌥J・⌥K で次・前のファイル。
        let weak = Rc::downgrade(this);
        this.diff.connect_toggle_rows(move |rows| {
            let Some(this) = weak.upgrade() else { return };
            let (staged, total) = this.diff.selected_staged();
            Inner::set_rows(&this, rows, Some(staged < total));
        });
        let weak = Rc::downgrade(this);
        this.diff.connect_move_file(move |step| {
            if let Some(this) = weak.upgrade() {
                Inner::move_file(&this, step);
            }
        });
        let weak = Rc::downgrade(this);
        this.diff.connect_selection(move || {
            if let Some(this) = weak.upgrade() {
                this.update_buttons();
            }
        });
        // 差分の行の右クリック: AI でこの hunk を解説だけ（コピーは Ctrl+C。macOS 版と同じ）。
        let weak = Rc::downgrade(this);
        this.diff.connect_row_menu(move |row, x, y| {
            let Some(this) = weak.upgrade() else { return };
            // 選んだ行・その hunk・その行の Stage（Unstage）と Discard（macOS 版と同じ）。
            let mut items: Vec<_> = Vec::new();
            for (title, rows, discard) in this.diff.stage_menu(row) {
                let weak = Rc::downgrade(&this);
                items.push(crate::menu::action(title, move || {
                    let Some(this) = weak.upgrade() else { return };
                    if discard {
                        Inner::discard_rows(&this, rows.clone());
                    } else {
                        Inner::set_rows(&this, rows.clone(), None);
                    }
                }));
            }
            items.extend(this.hunk_item(row));
            // 隙間の行なら、幅によらず開く・畳むを先に出し（札に入りきらないボタンもここで使える）、今までの
            // 項目は区切りの後ろに残す。
            let mut gap = this.diff.gap_menu(row);
            if !gap.is_empty() {
                if !items.is_empty() {
                    gap.push(crate::menu::Item::Separator);
                }
                gap.append(&mut items);
                items = gap;
            }
            if !items.is_empty() {
                crate::menu::popup(&this.diff, x, y, items);
            }
        });
        // hunk の見出しの ✨: その hunk を解説する（右クリックの項目と同じ）。
        let weak = Rc::downgrade(this);
        this.diff.connect_explain_hunk(move |row| {
            let Some(this) = weak.upgrade() else { return };
            if let Some((_, hunk)) = this.diff.hunk_text(row) {
                crate::assist::explain_hunk(
                    this.diff.root().and_downcast(),
                    this.repo().and_then(|r| r.paths().workdir),
                    this.selected.borrow().clone().unwrap_or_default(),
                    hunk,
                    String::new(),
                );
            }
        });
        let (a, b) = (Rc::downgrade(this), Rc::downgrade(this));
        crate::assist::auto(
            "working-hunk",
            move || {
                a.upgrade()
                    .is_some_and(|t| t.diff.is_mapped() && t.diff.first_hunk().is_some())
            },
            move || {
                let Some(this) = b.upgrade() else { return };
                if let Some((_, hunk)) = this.diff.first_hunk() {
                    crate::assist::explain_hunk(
                        this.diff.root().and_downcast(),
                        this.repo().and_then(|r| r.paths().workdir),
                        this.selected.borrow().clone().unwrap_or_default(),
                        hunk,
                        String::new(),
                    );
                }
            },
        );
        let weak = Rc::downgrade(this);
        this.lines.connect_clicked(move |_| {
            let Some(this) = weak.upgrade() else { return };
            // 1 本の差分では、選んだ行がすべて含まれていれば外す、そうでなければ含める。
            let rows = this.diff.selected_rows();
            let (staged, total) = this.diff.selected_staged();
            Inner::set_rows(&this, rows, Some(staged < total));
        });
        let weak = Rc::downgrade(this);
        this.discard.connect_clicked(move |_| {
            if let Some(this) = weak.upgrade() {
                Inner::discard(&this);
            }
        });
        let weak = Rc::downgrade(this);
        this.sections_button.connect_toggled(move |b| {
            let Some(this) = weak.upgrade() else { return };
            this.sections.set(b.is_active());
            crate::settings::set_bool(SECTIONS, b.is_active());
            Inner::rebuild_list(&this);
            if b.is_active() {
                Inner::load_split_stats(&this);
            }
        });
        let weak = Rc::downgrade(this);
        this.all_files.connect_toggled(move |_| {
            if let Some(this) = weak.upgrade() {
                Inner::all_files_changed(&this);
            }
        });
        // 見る側の切り替え: Working Copy で 1 つ。押した側で読み直す（節分けなら、一覧の選択もその節の行に移す）。
        for (button, side) in [
            (this.worktree_side.clone(), Side::Unstaged),
            (this.staged_side.clone(), Side::Staged),
            (this.all_side.clone(), Side::All),
        ] {
            let weak = Rc::downgrade(this);
            button.connect_toggled(move |b| {
                let Some(this) = weak.upgrade() else { return };
                if !b.is_active() || this.shown_side() == side {
                    return;
                }
                if this.all_files.is_active() {
                    this.tree_side.set(side);
                    if let Some(entry) = this.selected_entry() {
                        Inner::load_diff(&this, entry, false);
                    }
                    return;
                }
                this.side.set(side);
                Inner::side_changed(&this);
            });
        }
        for (title, ours) in [("Take Current File", true), ("Take Incoming File", false)] {
            let button = gtk::Button::with_label(&amonhen_model::i18n::translate(title));
            let weak = Rc::downgrade(this);
            button.connect_clicked(move |_| {
                if let Some(this) = weak.upgrade() {
                    Inner::take_side(&this, ours, title);
                }
            });
            this.conflict_buttons.append(&button);
        }
        let resolved = gtk::Button::with_label(&tr!("Mark Resolved"));
        let weak = Rc::downgrade(this);
        resolved.connect_clicked(move |_| {
            if let Some(this) = weak.upgrade() {
                Inner::mark_resolved(&this);
            }
        });
        this.conflict_buttons.append(&resolved);
        let weak = Rc::downgrade(this);
        this.subject.connect_changed(move |_| {
            if let Some(this) = weak.upgrade() {
                this.update_buttons();
            }
        });
        // カーソルの前が `#` になったら（打ったときも、消して `#` の後ろに戻ったときも）、開いている Issue・PR の
        // 番号を選べる（macOS 版と同じ。全角の ＃ でもよい。前の文字は `offer_issues` が確かめる）。
        let weak = Rc::downgrade(this);
        // Entry の文字は中の GtkText が持ち、insert-text もそこに来る。
        let editable: gtk::Editable = this
            .subject
            .delegate()
            .unwrap_or_else(|| this.subject.clone().upcast());
        editable.connect_insert_text(move |_, _, _| {
            if let Some(this) = weak.upgrade() {
                Inner::offer_issues(&this, false);
            }
        });
        let weak = Rc::downgrade(this);
        editable.connect_delete_text(move |_, _, _| {
            if let Some(this) = weak.upgrade() {
                Inner::offer_issues(&this, false);
            }
        });
        let weak = Rc::downgrade(this);
        this.body.buffer().connect_insert_text(move |_, _, _| {
            if let Some(this) = weak.upgrade() {
                Inner::offer_issues(&this, true);
            }
        });
        let weak = Rc::downgrade(this);
        this.body.buffer().connect_delete_range(move |_, _, _| {
            if let Some(this) = weak.upgrade() {
                Inner::offer_issues(&this, true);
            }
        });
        // Description だけでもコミットできるので、本文の変化でもボタンを直す（macOS 版と同じ）。
        let weak = Rc::downgrade(this);
        this.body.buffer().connect_changed(move |_| {
            if let Some(this) = weak.upgrade() {
                this.update_buttons();
            }
        });
        let weak = Rc::downgrade(this);
        this.amend.connect_toggled(move |amend| {
            let Some(this) = weak.upgrade() else { return };
            if amend.is_active() && this.message_is_empty() {
                Inner::fill_head_message(&this);
            }
            this.update_buttons();
        });
        // Summary の欄の Enter ではコミットしない（macOS 版と同じ。コミットは Ctrl+Return か Commit のボタン）。
        let weak = Rc::downgrade(this);
        this.commit.connect_clicked(move |_| {
            if let Some(this) = weak.upgrade() {
                Inner::commit(&this, None);
            }
        });
    }

    fn repo(&self) -> Option<Arc<Repository>> {
        self.repo.borrow().clone()
    }

    /// 今も `source` の worktree を出しているか（裏で始めた仕事が終わったとき、その間に替えていないか）。
    fn is_on(&self, source: &Repository) -> bool {
        same_worktree(source, self.repo().as_deref())
    }

    /// 今の worktree でコミットしている途中か。
    fn is_committing(&self) -> bool {
        let workdir = self.repo().and_then(|r| r.paths().workdir);
        self.committing.borrow().contains(&workdir)
    }

    /// 出している status を捨てる（書き込む先の worktree を替えたとき）。一覧・差分・コンフリクトの帯を空にし、
    /// 読んでいる途中の差分も捨てる。選んでいたパスは覚えておく（新しい status で同じパスを選ぶ）。
    fn forget_status(this: &Rc<Self>) {
        let selected = this.selected.borrow().clone();
        this.status.replace(None);
        this.all_entries.borrow_mut().clear();
        this.stats.borrow_mut().clear();
        this.conflict_states.borrow_mut().clear();
        this.generation.set(this.generation.get() + 1);
        Inner::rebuild_list(this);
        this.sides.set_visible(false);
        Inner::configure_preview(this, None, true);
        this.unembed();
        this.show_line_endings(None);
        // 読み込むまでは「No changes」と言わない。
        this.empty.set_visible(false);
        this.diff.clear();
        this.find.refresh();
        this.selected.replace(selected);
        this.update_buttons();
    }

    /// 文字の位置（Summary か Description）の、カーソルの前の 1 文字（文字の数え方の位置と、その文字）。
    fn char_before_cursor(&self, body: bool) -> Option<(i32, char)> {
        let (text, at) = if body {
            let buffer = self.body.buffer();
            let at = buffer.iter_at_mark(&buffer.get_insert()).offset();
            let text = buffer.text(&buffer.start_iter(), &buffer.end_iter(), false);
            (text.to_string(), at)
        } else {
            (self.subject.text().to_string(), self.subject.position())
        };
        let c = text.chars().nth(usize::try_from(at - 1).ok()?)?;
        Some((at, c))
    }

    /// `#` を打った直後: 開いている Issue・PR の一覧を出し、選んだら `#番号` を入れる（全角の ＃ は半角に直す）。
    /// 読んでいる間に打ち進めていたら出さない（macOS 版と同じ）。
    fn offer_issues(this: &Rc<Self>, body: bool) {
        let Some(actions) = this.actions.borrow().clone() else {
            return;
        };
        let weak = Rc::downgrade(this);
        // 文字が入り終えてから位置を読む。
        glib::idle_add_local_once(move || {
            let Some(this) = weak.upgrade() else { return };
            let Some((at, _)) = this
                .char_before_cursor(body)
                .filter(|(_, c)| matches!(c, '#' | '＃'))
            else {
                return;
            };
            let weak = Rc::downgrade(&this);
            glib::spawn_future_local(async move {
                let items = crate::github::issue_candidates(&actions).await;
                let Some(this) = weak.upgrade() else { return };
                if items.is_empty() || this.char_before_cursor(body).map(|(p, _)| p) != Some(at) {
                    return;
                }
                let menu: Vec<crate::menu::Item> = items
                    .into_iter()
                    .take(30)
                    .map(|(number, title)| {
                        let w = Rc::downgrade(&this);
                        crate::menu::action(format!("#{number}  {title}"), move || {
                            if let Some(this) = w.upgrade() {
                                this.put_issue(body, at, number);
                            }
                        })
                    })
                    .collect();
                // 文字の位置の下に出す。
                let (x, y) = if body {
                    let buffer = this.body.buffer();
                    let iter = buffer.iter_at_offset(at);
                    let rect = this.body.iter_location(&iter);
                    let (x, y) = this.body.buffer_to_window_coords(
                        gtk::TextWindowType::Widget,
                        rect.x(),
                        rect.y() + rect.height(),
                    );
                    (x as f64, y as f64)
                } else {
                    // 件名の欄でも、文字の位置の下（中の GtkText のカーソルの位置から）。
                    let text = this.subject.delegate().and_downcast::<gtk::Text>();
                    let x = text
                        .and_then(|t| {
                            let (strong, _) = t.compute_cursor_extents(at as usize);
                            let point = gtk::graphene::Point::new(strong.x(), 0.0);
                            t.compute_point(&this.subject, &point)
                        })
                        .map_or(8.0, |p| p.x() as f64);
                    (x, this.subject.height() as f64)
                };
                if body {
                    crate::menu::popup(&this.body, x, y, menu);
                } else {
                    crate::menu::popup(&this.subject, x, y, menu);
                }
            });
        });
    }

    /// `at`（`#` の直後）の `#`（全角でも）を `#番号` にする。
    fn put_issue(&self, body: bool, at: i32, number: u64) {
        if self.char_before_cursor(body).map(|(p, _)| p) != Some(at) {
            return;
        }
        let text = format!("#{number}");
        if body {
            let buffer = self.body.buffer();
            let mut start = buffer.iter_at_offset(at - 1);
            let mut end = buffer.iter_at_offset(at);
            buffer.delete(&mut start, &mut end);
            buffer.insert(&mut start, &text);
            self.body.grab_focus();
        } else {
            self.subject.delete_text(at - 1, at);
            let mut position = at - 1;
            self.subject.insert_text(&text, &mut position);
            self.subject.grab_focus();
            self.subject.set_position(position);
        }
    }

    /// 差分の `row` 行目を含む hunk の「AI でこの hunk を解説」（hunk の外か、AI を使えなければ None）。
    fn hunk_item(&self, row: usize) -> Option<crate::menu::Item> {
        let (_, hunk) = self.diff.hunk_text(row)?;
        crate::assist::hunk_item(
            self.diff.root().and_downcast(),
            self.repo().and_then(|r| r.paths().workdir),
            self.selected.borrow().clone().unwrap_or_default(),
            hunk,
            String::new(),
        )
    }

    /// AI: stage 済みの変更からメッセージを提案し、流れてくるまま Summary と Description に入れる（別の窓は
    /// 開かない。macOS 版と同じ）。前の文は Ctrl+Z 1 回で戻る。提案している間にもう一度押すと止め、前の文に戻す。
    fn suggest_message(this: &Rc<Self>) {
        if let Some(cancel) = this.suggesting.borrow().as_ref() {
            cancel.store(true, std::sync::atomic::Ordering::Relaxed);
            return;
        }
        let (Some(repo), Some(status)) = (this.repo(), this.status.borrow().clone()) else {
            return;
        };
        let staged: Vec<StatusEntry> = status
            .status
            .entries
            .iter()
            .filter(|e| e.is_staged() && e.kind != StatusKind::Unmerged)
            .cloned()
            .collect();
        if staged.is_empty() {
            this.subject.error_bell();
            return;
        }
        let parent = this.list.root().and_downcast::<gtk::Window>();
        // 書き方の手本: 最近のコミットのメッセージ（まだ読めていなければ直前のもの）。
        let examples = this.aids.recent_messages(10).join("\n---\n");
        let weak = Rc::downgrade(this);
        glib::spawn_future_local(async move {
            let workdir = repo.paths().workdir;
            let key = crate::assist::repository_key(workdir.as_deref());
            let summary = tr!("The diff of {count} staged files", count = staged.len());
            if !crate::assist::confirm(parent.as_ref(), &key, &summary).await {
                return;
            }
            let Some(this) = weak.upgrade() else { return };
            // 入れた提案のままもう一度押したら、キャッシュを使わずに別の提案を頼む。
            let use_cache = this
                .last_suggestion
                .borrow()
                .as_ref()
                .is_none_or(|s| *s != this.composed_message());
            let before = this.aids.fields();
            let cancel = Arc::new(std::sync::atomic::AtomicBool::new(false));
            this.suggesting.replace(Some(cancel.clone()));
            Inner::set_suggesting(&this, true);
            drop(this);
            // 提案を頼んだ worktree に入れる（途中で書き込む先を替えたら、流れてくる分は入れず、できた提案を
            // その worktree の下書きに。macOS 版は頼んだ Working Copy に入れる）。
            let source = repo.clone();
            let (w, s) = (weak.clone(), source.clone());
            let on_text: crate::assist::OnText = Rc::new(move |text: &str| {
                let Some(this) = w.upgrade() else { return };
                if this.suggesting.borrow().is_some() && this.is_on(&s) {
                    Inner::put_suggestion(&this, text);
                }
            });
            let files: Vec<String> = staged.iter().map(|e| e.path.clone()).collect();
            // 差分の文字は裏で作る（大きければ切る）。
            let (diff, recent) = gio::spawn_blocking(move || {
                let mut out = amonhen_assist::DiffText::new();
                for e in &staged {
                    if out.is_full() {
                        break;
                    }
                    if let Ok(d) = repo.working_diff(e, true, &FrontendProfile::GTK) {
                        crate::diff::ai_text(&d.view, Some(&e.path), &mut out);
                    }
                }
                let recent = if examples.is_empty() {
                    let reply: Value = serde_json::from_str(
                        &repo.run_json(r#"{"op":"commitMessage","oid":"HEAD"}"#),
                    )
                    .unwrap_or_default();
                    reply["text"].as_str().unwrap_or_default().to_owned()
                } else {
                    examples
                };
                (out.finish(), recent)
            })
            .await
            .unwrap_or_default();
            let vars = crate::assist::variables([
                ("diff", diff),
                ("files", files.join("\n")),
                ("recent_messages", recent),
            ]);
            let result = crate::assist::run(
                parent,
                amonhen_assist::Purpose::SuggestMessage,
                vars,
                workdir,
                use_cache,
                cancel.clone(),
                on_text,
            )
            .await;
            let Some(this) = weak.upgrade() else { return };
            this.suggesting.replace(None);
            let stopped = cancel.load(std::sync::atomic::Ordering::Relaxed);
            match result {
                Ok(text) if !stopped => {
                    if this.is_on(&source) {
                        Inner::put_suggestion(&this, &text);
                        this.last_suggestion.replace(Some(this.composed_message()));
                        this.aids.remember_suggestion(before);
                    } else {
                        let text = text.trim();
                        let (subject, body) = text.split_once('\n').unwrap_or((text, ""));
                        this.aids
                            .store_draft_of(&source, subject.trim(), body.trim());
                    }
                }
                result => {
                    // 止めた・失敗した: 前の文に戻す。
                    if this.is_on(&source) {
                        this.aids.put_suggestion(&before.0, &before.1);
                    }
                    if let (Err(e), false) = (result, stopped) {
                        this.show_error(&tr!(
                            "Couldn’t suggest a commit message: {reason}",
                            reason = e
                        ));
                    }
                }
            }
            Inner::set_suggesting(&this, false);
        });
    }

    /// 提案している間: 件名と本文を読み取り専用に、✨ を「止める」に、文字数の所に「提案しています…」。
    fn set_suggesting(this: &Rc<Self>, on: bool) {
        this.aids.set_editable(!on);
        this.suggest_icon.set(
            if on {
                crate::icon::Kind::StopCircle
            } else {
                crate::icon::Kind::Sparkles
            },
            false,
        );
        this.suggest.set_tooltip_text(Some(&if on {
            tr!("Stop and go back to the message before")
        } else {
            tr!("AI: suggest a commit message from the staged changes")
        }));
        if on {
            this.message.set_visible(false);
        }
        this.update_buttons();
    }

    /// 返事（それまでの全文）を、1 行目は件名に、残りは本文に入れる。本文があれば Description を開く。
    fn put_suggestion(this: &Rc<Self>, text: &str) {
        let text = text.trim();
        let (subject, body) = text.split_once('\n').unwrap_or((text, ""));
        let body = body.trim();
        this.aids.put_suggestion(subject.trim(), body);
        if !body.is_empty() && this.commit_collapse.collapsed.get() {
            this.commit_collapse.toggle();
        }
        this.update_buttons();
    }

    /// `source` で読んだ status を出す。その間に書き込む先の worktree を替えていたら捨てる（古い worktree の
    /// 一覧で、今の worktree のマージエディタを捨ててしまわないように。新しい worktree の status は別に届く）。
    fn show_from(this: &Rc<Self>, source: &Repository, status: Arc<StatusSnapshot>) {
        let workdir = this.repo().and_then(|r| r.paths().workdir);
        if source.paths().workdir != workdir {
            return;
        }
        Inner::show(this, status);
    }

    fn show(this: &Rc<Self>, status: Arc<StatusSnapshot>) {
        if this
            .status
            .borrow()
            .as_ref()
            .is_some_and(|s| Arc::ptr_eq(s, &status))
        {
            // status は同じでも、作業ツリーのファイルが変わった知らせ（ほかのエディタでマーカーを消した、
            // 変更のあるファイルをさらに書き換えた）なので、コンフリクトの中身・行数・出している差分は読み直す
            // （macOS 版は読み直すたびに一覧を作り直し、差分を位置を保って読み直す）。
            Inner::load_conflict_states(this);
            Inner::load_stats(this);
            let shown = this.selected.borrow().as_ref().and_then(|p| {
                this.entries
                    .borrow()
                    .iter()
                    .find(|e| &e.path == p && e.kind != StatusKind::Unmerged)
                    .cloned()
            });
            if let Some(entry) = shown {
                Inner::reload_diff(this, entry);
            }
            // status は同じでも HEAD が動いた（変えていないファイルだけのコミット）なら、木を作り直す。
            if this.all_files.is_active()
                && let Some(repo) = this.repo()
                && head_of(&repo) != this.browser_head.get()
            {
                Inner::rebuild_browser(this);
            }
            return;
        }
        // コンフリクトを先に、あとはパスの順。
        let mut entries = status.status.entries.clone();
        entries.sort_by(|a, b| {
            (a.kind != StatusKind::Unmerged, &a.path)
                .cmp(&(b.kind != StatusKind::Unmerged, &b.path))
        });
        this.status.replace(Some(status));
        let count = entries.len();
        this.all_entries.replace(entries);
        this.prune_editors();
        Inner::rebuild_list(this);
        if this.all_files.is_active() {
            Inner::rebuild_browser(this);
        }
        Inner::load_stats(this);
        Inner::load_conflict_states(this);
        if let Some(f) = this.on_count.borrow().as_ref() {
            f(count);
        }
    }

    /// 絞り込みに合うファイルで一覧を作り直し、選んでいたファイルを選び直す（なければ最初のもの）。
    fn rebuild_list(this: &Rc<Self>) {
        // いくつか選んで並べていたか（選び直しの途中で 1 ファイルの読み込みが消すので、先に覚える）。
        let was_multi = this.multi.borrow().is_some();
        // 並べた差分の見る側（選び直しで最初のファイルの節に合わせても、並べたままなら戻す）。
        let side_before = this.side.get();
        // 前後の空白は除いて比べる（macOS 版と同じ）。
        let filter = this.filter.text().trim().to_lowercase();
        let filtered: Vec<StatusEntry> = this
            .all_entries
            .borrow()
            .iter()
            .filter(|e| filter.is_empty() || e.path.to_lowercase().contains(&filter))
            .cloned()
            .collect();
        // 節分けなら、コンフリクト・Staged・Unstaged の順に（一部だけ stage したファイルは 2 度）。
        let (entries, sections): (Vec<StatusEntry>, Vec<Option<Side>>) = if this.sections.get() {
            let conflict = |e: &&StatusEntry| e.kind == StatusKind::Unmerged;
            let mut out: Vec<(StatusEntry, Option<Side>)> = filtered
                .iter()
                .filter(conflict)
                .map(|e| (e.clone(), None))
                .collect();
            out.extend(
                filtered
                    .iter()
                    .filter(|e| !conflict(e) && e.is_staged())
                    .map(|e| (e.clone(), Some(Side::Staged))),
            );
            out.extend(
                filtered
                    .iter()
                    .filter(|e| !conflict(e) && e.is_unstaged())
                    .map(|e| (e.clone(), Some(Side::Unstaged))),
            );
            out.into_iter().unzip()
        } else {
            let n = filtered.len();
            (filtered, vec![None; n])
        };
        // 一覧にフォーカスがあれば、作り直した後も選んだ行に戻す（Space・Enter で続けて含める・外せるように）。
        let focused = this.list.root().and_then(|r| r.focus()).is_some_and(|f| {
            &f == this.list.upcast_ref::<gtk::Widget>() || f.is_ancestor(&this.list)
        });
        // ディレクトリの行を選んでいたら、作り直した後もその行に戻す（畳む・開く、Space で含める）。
        let kept_dir = this
            .focused_position()
            .filter(|&p| this.selection.is_selected(p as u32))
            .and_then(|p| match this.rows.borrow().get(p) {
                Some(Row::Dir { path, .. }) => Some(path.clone()),
                _ => None,
            });
        // 選んでいた行（いくつでも）。作り直した後も、一覧に残っているものは選んだままにする。
        let kept: Vec<RowKey> = {
            let rows = this.rows.borrow();
            this.selected_positions()
                .into_iter()
                .filter_map(|p| rows.get(p).map(Row::key))
                .collect()
        };
        this.rebuilding.set(true);
        // 待っている選び直しは捨てる（ここで選び直す）。
        this.follow.set(this.follow.get() + 1);
        let (rows, row_entries) = {
            let collapsed = this.collapsed.borrow();
            if this.sections.get() {
                section_rows(&entries, &sections, this.layout.get(), &collapsed)
            } else {
                list_rows(&entries, this.layout.get(), &collapsed)
            }
        };
        // 中身の変わった所だけを入れ替える（変わらない行は部品も選択もそのまま）。
        let (start, old_end, new_end) = changed_span(&this.rows.borrow(), &rows);
        // 同じファイル・ディレクトリの行は、中身（状態・チェック）だけを入れ替える。入れ替えると GtkListView
        // は行を消して足したと見て、その行がスクロールの基準なら隣の行が代わりに来て一覧がずれる（Space で
        // 含めるたびに 1 行ずつ動いた）。
        let (head, tail) = {
            let old = &this.rows.borrow()[start..old_end];
            let new = &rows[start..new_end];
            let head = old
                .iter()
                .zip(new)
                .take_while(|(a, b)| a.same_place(b))
                .count();
            let tail = old[head..]
                .iter()
                .rev()
                .zip(new[head..].iter().rev())
                .take_while(|(a, b)| a.same_place(b))
                .count();
            (head, tail)
        };
        let replace = |at: usize, row: &Row| {
            if let Some(object) = this
                .store
                .item(at as u32)
                .and_downcast::<glib::BoxedAnyObject>()
            {
                object.replace(row.clone());
            }
        };
        for i in 0..head {
            replace(start + i, &rows[start + i]);
        }
        for j in 0..tail {
            replace(old_end - 1 - j, &rows[new_end - 1 - j]);
        }
        let added: Vec<glib::BoxedAnyObject> = rows[start + head..new_end - tail]
            .iter()
            .cloned()
            .map(glib::BoxedAnyObject::new)
            .collect();
        this.rows.replace(rows);
        this.row_entries.replace(row_entries);
        this.store.splice(
            (start + head) as u32,
            (old_end - tail - start - head) as u32,
            &added,
        );
        if head + tail > 0 {
            this.rebind_cells();
        }
        // 選び直すので、残った行の選択も外す（作り直していたときと同じ）。
        this.selection.unselect_all();
        // 空のときの文（macOS 版と同じ）。
        this.empty.set_visible(this.store.n_items() == 0);
        this.empty
            .set_text(&if this.all_entries.borrow().is_empty() {
                tr!("No changes")
            } else {
                tr!("No matching files")
            });
        this.set_all_check(&entries);
        this.entry_sections.replace(sections.clone());
        // 次のコミットに含めるファイルの数 / 変更のあるファイルの数。
        let all = this.all_entries.borrow();
        if all.is_empty() {
            this.count.set_text("");
        } else {
            this.count
                .set_text(&format!("{} / {}", staged_count(&all), all.len()));
        }
        drop(all);
        let wanted = this.selected.borrow().clone();
        let row_of = |i: usize| this.row_entries.borrow().iter().position(|&r| r == Some(i));
        // 差分に出していたファイルがなくなれば、ほかに選んでいて一覧に残ったファイル。節分けでは、今見ている
        // 側の節の行を選ぶ（なければもう一方の節）。All なら前に選んでいた行の節。
        let side = this.side.get();
        let found = wanted
            .as_ref()
            .and_then(|p| {
                let preferred = reselect_section(side, p, &kept);
                (0..entries.len())
                    .find(|&i| {
                        entries[i].path == *p && preferred.is_some() && sections[i] == preferred
                    })
                    .or_else(|| entries.iter().position(|e| e.path == *p))
            })
            .or_else(|| {
                entries
                    .iter()
                    .enumerate()
                    .position(|(i, e)| row_of(i).is_some() && kept_file(&kept, &e.path))
            });
        let index = found.unwrap_or(0);
        this.entries.replace(entries);
        // そのファイルの行。畳んだディレクトリの中に隠れたら、行は選ばず差分もそのまま（macOS 版の
        // NSOutlineView と同じ）。選んでいたファイルがなくなったときだけ、最初のファイルの行に移る。
        let hidden = found.is_some_and(|i| row_of(i).is_none());
        let row_index = if hidden {
            None
        } else {
            row_of(index).or_else(|| this.row_entries.borrow().iter().position(Option::is_some))
        };
        let index = row_index
            .and_then(|r| this.row_entries.borrow()[r])
            .unwrap_or(index);
        if let Some(row) = row_index {
            this.selection.select_item(row as u32, true);
            if focused {
                this.list
                    .scroll_to(row as u32, gtk::ListScrollFlags::FOCUS, None);
            }
            this.rebuilding.set(false);
            // 選び直しでは選択の変化を扱わないので、差分は自分で読み直す。利用者が行を押したのではないので、
            // 見る側が All なら All のまま。Unstaged・Staged なら、選んでいた行がもう一方の節へ移ったとき
            // （すべて stage した・外した）だけ、その節の側に替える。
            let reselected = this.entry_sections.borrow().get(index).copied().flatten();
            this.side
                .set(side_after_reload(this.side.get(), reselected));
            this.sync_side_buttons();
            let entry = this.entries.borrow()[index].clone();
            let same = this.selected.borrow().as_deref() == Some(entry.path.as_str());
            this.selected.replace(Some(entry.path.clone()));
            Inner::load_diff(this, entry, same);
        } else if hidden {
            this.rebuilding.set(false);
        } else {
            this.rebuilding.set(false);
            this.selected.replace(None);
            this.current.replace(None);
            this.path.set_text("");
            // 選んでいたコンフリクトがなくなった（merge --abort など）: 解決のボタンとマージエディタも外す。
            this.conflict_buttons.set_visible(false);
            this.unembed();
            this.update_buttons();
            // 変更がひとつもなければその旨（macOS 版と同じ）。
            if this.all_entries.borrow().is_empty() {
                this.diff.show_message(&tr!("No changes"));
            } else {
                this.diff.clear();
            }
        }
        // 選んでいたディレクトリの行があれば、そこを選び直す（差分は選んでいたファイルのまま）。
        let dir_row = kept_dir.and_then(|dir| {
            this.rows
                .borrow()
                .iter()
                .position(|r| matches!(r, Row::Dir { path, .. } if *path == dir))
        });
        if let Some(row) = dir_row {
            this.rebuilding.set(true);
            this.selection.select_item(row as u32, true);
            if focused {
                this.list
                    .scroll_to(row as u32, gtk::ListScrollFlags::FOCUS, None);
            }
            this.rebuilding.set(false);
        }
        // ほかに選んでいた行も選び直す（差分とフォーカスは上で決めた行のまま）。
        this.rebuilding.set(true);
        for row in rows_to_reselect(&kept, &this.rows.borrow()) {
            this.selection.select_item(row as u32, false);
        }
        this.rebuilding.set(false);
        // いくつか選んでいれば、並べた差分のまま読み直す。見る側は替えない（Unstaged の側で並べていて 1 つを
        // stage したら、そのファイルは Staged の節へ移っても選んだまま、並べた差分からは外れる）。
        if was_multi {
            let chosen = this.chosen_entries();
            if chosen.len() >= 2 {
                if this.side.get() != side_before {
                    this.side.set(side_before);
                    this.sync_side_buttons();
                }
                Inner::show_multi(this, chosen, true);
            }
        }
        this.update_buttons();
    }

    /// すべてのチェックを、一覧に出しているファイル `entries` の状態に合わせる（押すとそれらを含める・外す）。
    fn set_all_check(&self, entries: &[StatusEntry]) {
        let (on, mixed, enabled) = all_check(entries);
        self.all.set_inconsistent(mixed);
        self.all.set_active(on);
        self.all.set_sensitive(enabled);
    }

    /// チェックを押した後、すべてのチェックと見えている行のチェックを index の状態から入れ直す。
    /// 押した時点で GTK がチェックを進めるが、何も変わらなかった（失敗した・断られた）ときは status が
    /// 同じで一覧を入れ直さないので、押した見た目が残ってしまう（macOS 版の `toggled` と同じく、正しい
    /// 状態は index を読み直して決める）。
    fn restore_checks(&self) {
        self.rebuilding.set(true);
        self.set_all_check(&self.entries.borrow());
        self.rebuilding.set(false);
        self.refresh_cells();
    }

    /// 選んだ行が変わった: 差分に出すのは、クリックした（フォーカスのある）行。なければ選んだ最初の行。
    fn follow_selection(this: &Rc<Self>) {
        let focused = this
            .focused_position()
            .filter(|&p| this.selection.is_selected(p as u32));
        let first = || {
            let bits = this.selection.selection();
            (!bits.is_empty()).then(|| bits.minimum() as usize)
        };
        let Some(row) = focused.or_else(first) else {
            return;
        };
        // 2 つ以上選んだら、選んだファイルの差分を並べる（macOS 版と同じ）。
        let chosen = this.chosen_entries();
        if chosen.len() >= 2 {
            Inner::show_multi(this, chosen, false);
            return;
        }
        let index = this.row_entries.borrow().get(row).copied().flatten();
        let entry = index.and_then(|i| this.entries.borrow().get(i).cloned());
        // 節の行を選んだら、見る側をその節に合わせる（替えたら同じファイルでも読み直す）。
        let section = index.and_then(|i| this.entry_sections.borrow().get(i).copied().flatten());
        let moved = section.is_some_and(|s| s != this.side.get());
        if let Some(s) = section {
            this.side.set(s);
            this.sync_side_buttons();
        }
        if let Some(entry) = entry {
            let same = !moved && this.selected.borrow().as_deref() == Some(entry.path.as_str());
            this.selected.replace(Some(entry.path.clone()));
            Inner::load_diff(this, entry, same);
        }
    }

    /// 一覧でフォーカスのある行（なければ None）。
    fn focused_position(&self) -> Option<usize> {
        let focus = self.list.root().and_then(|r| r.focus())?;
        if &focus == self.list.upcast_ref::<gtk::Widget>() || !focus.is_ancestor(&self.list) {
            return None;
        }
        self.cells.borrow().values().find_map(|cell| {
            let inside = focus == *cell.line.upcast_ref::<gtk::Widget>()
                || focus.is_ancestor(&cell.line)
                || cell.line.is_ancestor(&focus);
            let position = cell.list_item.upgrade()?.position();
            (inside && position != gtk::INVALID_LIST_POSITION).then_some(position as usize)
        })
    }

    /// 選んでいる行（並びの順）。
    fn selected_positions(&self) -> Vec<usize> {
        let bits = self.selection.selection();
        (0..bits.size())
            .map(|i| bits.nth(i as u32) as usize)
            .collect()
    }

    /// 一覧の行の部品を作る・中身を入れる（見えている行の分だけ。スクロールすると使い回す）。
    fn install_factory(this: &Rc<Self>, factory: &gtk::SignalListItemFactory) {
        let weak = Rc::downgrade(this);
        factory.connect_setup(move |_, item| {
            let (Some(this), Some(item)) = (weak.upgrade(), item.downcast_ref::<gtk::ListItem>())
            else {
                return;
            };
            let cell = Inner::new_cell(&this, item);
            item.set_child(Some(&cell.line));
            this.cells.borrow_mut().insert(cell.line.clone(), cell);
        });
        let weak = Rc::downgrade(this);
        factory.connect_bind(move |_, item| {
            let (Some(this), Some(item)) = (weak.upgrade(), item.downcast_ref::<gtk::ListItem>())
            else {
                return;
            };
            let (Some(line), Some(object)) = (
                item.child().and_downcast::<gtk::Box>(),
                item.item().and_downcast::<glib::BoxedAnyObject>(),
            ) else {
                return;
            };
            let Some(cell) = this.cells.borrow().get(&line).cloned() else {
                return;
            };
            let row = object.borrow::<Row>().clone();
            cell.item.replace(Some(row));
            this.fill_cell(&cell);
        });
        let weak = Rc::downgrade(this);
        factory.connect_unbind(move |_, item| {
            let (Some(this), Some(item)) = (weak.upgrade(), item.downcast_ref::<gtk::ListItem>())
            else {
                return;
            };
            if let Some(line) = item.child().and_downcast::<gtk::Box>()
                && let Some(cell) = this.cells.borrow().get(&line)
            {
                cell.item.replace(None);
            }
        });
        let weak = Rc::downgrade(this);
        factory.connect_teardown(move |_, item| {
            let (Some(this), Some(item)) = (weak.upgrade(), item.downcast_ref::<gtk::ListItem>())
            else {
                return;
            };
            if let Some(line) = item.child().and_downcast::<gtk::Box>() {
                this.cells.borrow_mut().remove(&line);
            }
        });
    }

    /// 行の部品: ▸・▾（ディレクトリ）、チェック（次のコミットに含めるか）、状態の文字、名前、薄い
    /// 注記、行数、変更を捨てるボタン。どの行を出しているかは押したときに `item` で見る（使い回すので）。
    fn new_cell(this: &Rc<Self>, list_item: &gtk::ListItem) -> Rc<RowCell> {
        let arrow = gtk::Label::new(None);
        arrow.add_css_class("dim-label");
        let check = gtk::CheckButton::new();
        let state = gtk::Label::new(None);
        state.set_width_chars(2);
        state.add_css_class("monospace");
        let name = gtk::Label::new(None);
        name.set_xalign(0.0);
        // 長い名前・パスは真ん中を省く（macOS 版と同じ。注記は頭を省く）。
        name.set_ellipsize(gtk::pango::EllipsizeMode::Middle);
        let detail = gtk::Label::new(None);
        detail.set_xalign(0.0);
        detail.set_ellipsize(gtk::pango::EllipsizeMode::Start);
        detail.add_css_class("dim-label");
        detail.add_css_class("caption");
        // 行数（+ 追加 − 削除）。まだ読めていなければ、届いたときに入れる。
        let counts = gtk::Box::new(gtk::Orientation::Horizontal, 4);
        let discard = gtk::Button::new();
        let icon = crate::icon::Icon::default();
        icon.set(crate::icon::Kind::Undo, false);
        discard.set_child(Some(&icon));
        discard.add_css_class("flat");
        discard.set_tooltip_text(Some(&tr!(
            "Discard the working tree changes (return to the content of the index)"
        )));
        let action = gtk::Button::new();
        action.add_css_class("flat");
        action.add_css_class("caption");
        action.set_visible(false);
        let line = gtk::Box::new(gtk::Orientation::Horizontal, 6);
        for w in [
            arrow.upcast_ref::<gtk::Widget>(),
            check.upcast_ref(),
            state.upcast_ref(),
            name.upcast_ref(),
            detail.upcast_ref(),
            counts.upcast_ref(),
            discard.upcast_ref(),
            action.upcast_ref(),
        ] {
            line.append(w);
        }
        let cell = Rc::new(RowCell {
            item: RefCell::default(),
            list_item: list_item.downgrade(),
            line,
            arrow,
            check,
            state,
            name,
            detail,
            counts,
            discard,
            action,
            can_discard: Cell::new(false),
            binding: Cell::new(false),
        });
        reveal_discard(&cell.discard, false);
        // チェック: ファイルなら含める・外す、ディレクトリなら中のファイル（一覧に出しているもののうち
        // コンフリクト以外）をまとめて（macOS 版と同じ）。
        let (weak, c) = (Rc::downgrade(this), Rc::downgrade(&cell));
        cell.check.connect_toggled(move |_| {
            let (Some(this), Some(cell)) = (weak.upgrade(), c.upgrade()) else {
                return;
            };
            if this.rebuilding.get() || cell.binding.get() {
                return;
            }
            let item = cell.item.borrow().clone();
            match item {
                Some(Row::File {
                    entry,
                    section: Some(section),
                    ..
                }) => Inner::toggle_entries_in(&this, &[entry], Some(section)),
                Some(Row::File { entry, .. }) => Inner::toggle_entry(&this, &entry),
                Some(Row::Dir { path, check, .. }) => Inner::toggle_dir(&this, &path, check.all()),
                Some(Row::Section { .. }) | None => {}
            }
        });
        // 節の見出しの Stage All・Unstage All: その節のファイルをまとめて。
        let (weak, c) = (Rc::downgrade(this), Rc::downgrade(&cell));
        cell.action.connect_clicked(move |_| {
            let (Some(this), Some(cell)) = (weak.upgrade(), c.upgrade()) else {
                return;
            };
            let Some(Row::Section { side, .. }) = cell.item.borrow().clone() else {
                return;
            };
            let entries: Vec<StatusEntry> = {
                let all = this.entries.borrow();
                let sections = this.entry_sections.borrow();
                (0..all.len())
                    .filter(|&i| sections.get(i).copied().flatten() == side)
                    .map(|i| all[i].clone())
                    .collect()
            };
            Inner::toggle_entries_in(&this, &entries, side);
        });
        // ▸・▾ のクリックで畳む・開く（macOS 版の NSOutlineView の三角と同じ）。
        let click = gtk::GestureClick::new();
        let (weak, c) = (Rc::downgrade(this), Rc::downgrade(&cell));
        click.connect_released(move |gesture, _, _, _| {
            gesture.set_state(gtk::EventSequenceState::Claimed);
            let (Some(this), Some(cell)) = (weak.upgrade(), c.upgrade()) else {
                return;
            };
            let item = cell.item.borrow().clone();
            if let Some(Row::Dir {
                path, collapsed, ..
            }) = item
            {
                Inner::set_collapsed(&this, &path, !collapsed);
            }
        });
        cell.arrow.add_controller(click);
        // 変更を捨てるボタン（マウスを載せたときだけ出す）。
        let (weak, c) = (Rc::downgrade(this), Rc::downgrade(&cell));
        cell.discard.connect_clicked(move |_| {
            let (Some(this), Some(cell)) = (weak.upgrade(), c.upgrade()) else {
                return;
            };
            let item = cell.item.borrow().clone();
            if let Some(Row::File { entry, .. }) = item {
                Inner::discard_file(&this, &entry);
            }
        });
        let motion = gtk::EventControllerMotion::new();
        let c = Rc::downgrade(&cell);
        motion.connect_enter(move |_, _, _| {
            if let Some(cell) = c.upgrade() {
                reveal_discard(&cell.discard, cell.can_discard.get());
            }
        });
        let c = Rc::downgrade(&cell);
        motion.connect_leave(move |_| {
            if let Some(cell) = c.upgrade() {
                reveal_discard(&cell.discard, false);
            }
        });
        cell.line.add_controller(motion);
        // 右クリック（macOS 版と同じ）: 含める・外す・捨てる、.gitignore に足す（untracked）、Blame（消した
        // ファイルにはない）と File History（untracked にはまだ履歴がない）、パスのコピー、ファイルで開く。
        let menu = gtk::GestureClick::new();
        menu.set_button(gtk::gdk::BUTTON_SECONDARY);
        let (weak, c) = (Rc::downgrade(this), Rc::downgrade(&cell));
        menu.connect_pressed(move |_, _, x, y| {
            let (Some(this), Some(cell)) = (weak.upgrade(), c.upgrade()) else {
                return;
            };
            let item = cell.item.borrow().clone();
            if let Some(Row::File { entry, .. }) = item {
                let items = Inner::file_menu(&this, &entry);
                crate::menu::popup(cell.line.upcast_ref::<gtk::Widget>(), x, y, items);
            }
        });
        cell.line.add_controller(menu);
        cell
    }

    /// 行の部品に、出している行の中身を入れる。
    fn fill_cell(&self, cell: &RowCell) {
        let Some(item) = cell.item.borrow().clone() else {
            return;
        };
        cell.binding.set(true);
        reveal_discard(&cell.discard, false);
        cell.action.set_visible(false);
        cell.name.remove_css_class("heading");
        if let Some(list_item) = cell.list_item.upgrade() {
            list_item.set_selectable(!matches!(item, Row::Section { .. }));
        }
        match item {
            Row::Section { side, count } => {
                cell.line.set_margin_start(0);
                cell.arrow.set_visible(false);
                cell.check.set_visible(false);
                cell.state.set_visible(false);
                cell.name.set_text(match side {
                    Some(Side::Staged) => "Staged",
                    Some(_) => "Unstaged",
                    None => "Unmerged",
                });
                cell.name.remove_css_class("dim-label");
                cell.name.add_css_class("heading");
                cell.name.set_hexpand(false);
                cell.detail.set_text(&count.to_string());
                cell.detail.set_visible(true);
                cell.detail.set_hexpand(true);
                cell.counts.set_visible(false);
                cell.can_discard.set(false);
                if let Some(side) = side.filter(|_| count > 0) {
                    cell.action.set_label(if side == Side::Staged {
                        "Unstage All"
                    } else {
                        "Stage All"
                    });
                    cell.action.set_visible(true);
                }
                cell.line.set_tooltip_text(None);
            }
            Row::Dir {
                name,
                depth,
                collapsed,
                check,
                ..
            } => {
                cell.line.set_margin_start((depth * 16) as i32);
                cell.arrow.set_text(if collapsed { "▸" } else { "▾" });
                cell.arrow.set_visible(true);
                let (all, mixed) = (check.all(), check.mixed());
                cell.check.set_active(all);
                cell.check.set_inconsistent(mixed);
                // 中に含められるファイルがなければ（コンフリクトだけ）チェックを出さない（macOS 版と同じ）。
                cell.check.set_visible(check.files > 0);
                cell.check.set_tooltip_text(Some(&check_tip(all, mixed)));
                cell.state.set_visible(false);
                // 名前は「/」を付けて薄く（macOS 版と同じ）。
                cell.name.set_text(&format!("{name}/"));
                cell.name.add_css_class("dim-label");
                cell.name.set_hexpand(true);
                cell.detail.set_visible(false);
                cell.detail.set_hexpand(false);
                cell.counts.set_visible(false);
                cell.can_discard.set(false);
                cell.line.set_tooltip_text(None);
            }
            Row::File {
                entry,
                layout,
                depth,
                section,
            } => {
                let conflict = entry.kind == StatusKind::Unmerged;
                cell.line.set_margin_start((depth * 16) as i32);
                cell.arrow.set_visible(false);
                cell.name.remove_css_class("dim-label");
                // 節の行: Staged の行は含める、Unstaged の行は含めない（一部だけでも、その節の側で見る）。
                let (on, mixed) = match section {
                    Some(Side::Staged) => (true, false),
                    Some(_) => (false, false),
                    None => (
                        entry.is_staged() && !entry.is_unstaged(),
                        entry.is_staged() && entry.is_unstaged(),
                    ),
                };
                cell.check.set_active(on);
                cell.check.set_inconsistent(mixed);
                // コンフリクトのファイルにはチェックを出さない（index は両方の側で「一部」に見える。macOS 版と同じ）。
                cell.check.set_visible(!conflict);
                cell.check
                    .set_tooltip_text((!conflict).then(|| check_tip(on, mixed)).as_deref());
                let (letter, css) = state_letter(&entry);
                cell.state.set_text(&letter);
                for c in ["error", "success", "accent", "warning"] {
                    cell.state.remove_css_class(c);
                }
                cell.state.add_css_class(css);
                cell.state.set_visible(true);
                let (parent, file) = match entry.path.rsplit_once('/') {
                    Some((p, f)) => (p, f),
                    None => ("", entry.path.as_str()),
                };
                // 名前を変えたファイルのもとのパスは、ツールチップだけに出す（macOS 版と同じ）。
                cell.name.set_text(match layout {
                    Layout::List => entry.path.as_str(),
                    _ => file,
                });
                // 名前の後ろの薄い注記: Flat では親のディレクトリ、マーカーの残っていないコンフリクトでは
                // 「rerere」か「no markers」（macOS 版と同じ）。
                let plain_detail = if layout == Layout::Flat { parent } else { "" };
                cell.detail.set_text(plain_detail);
                cell.detail.set_visible(!plain_detail.is_empty());
                let flat_parent = layout == Layout::Flat && !parent.is_empty();
                cell.detail.set_hexpand(flat_parent);
                cell.name.set_hexpand(!flat_parent);
                // 節の行は、その節の側の行数（Staged は HEAD と index、Unstaged は index と作業ツリー）。
                let counts = match section {
                    Some(Side::Staged) => self.split_stats.borrow().0.get(&entry.path).copied(),
                    Some(_) => self
                        .split_stats
                        .borrow()
                        .1
                        .get(&entry.path)
                        .copied()
                        .or_else(|| self.stats.borrow().get(&entry.path).copied()),
                    None => self.stats.borrow().get(&entry.path).copied(),
                };
                fill_counts(&cell.counts, counts);
                cell.can_discard
                    .set(!conflict && entry.is_unstaged() && section != Some(Side::Staged));
                // パス（名前を変えたファイルはもとのパス → 今のパス。macOS 版と同じ）。
                let tip = match &entry.orig_path {
                    Some(orig) => format!("{orig} → {}", entry.path),
                    None => entry.path.clone(),
                };
                cell.line.set_tooltip_text(Some(&tip));
                if conflict {
                    self.apply_conflict_state(cell, &entry.path, plain_detail, &tip);
                }
            }
        }
        cell.binding.set(false);
    }

    /// 見えている行の中身を入れ直す（行数・コンフリクトの状態が届いたとき。一覧は作り直さない）。
    /// 見えている行の部品に、今の行の中身を入れ直す（行を入れ替えずに中身だけを変えたとき）。
    fn rebind_cells(&self) {
        let cells: Vec<Rc<RowCell>> = self.cells.borrow().values().cloned().collect();
        for cell in cells {
            let row = cell
                .list_item
                .upgrade()
                .and_then(|item| item.item())
                .and_downcast::<glib::BoxedAnyObject>()
                .map(|object| object.borrow::<Row>().clone());
            if let Some(row) = row {
                cell.item.replace(Some(row));
                self.fill_cell(&cell);
            }
        }
    }

    fn refresh_cells(&self) {
        let cells: Vec<Rc<RowCell>> = self.cells.borrow().values().cloned().collect();
        for cell in cells {
            self.fill_cell(&cell);
        }
    }

    /// ファイルごとの行数を裏で読み、一覧に出す（数がなくても一覧は先に出す）。
    fn load_stats(this: &Rc<Self>) {
        let Some(repo) = this.repo() else { return };
        let source = repo.clone();
        let weak = Rc::downgrade(this);
        glib::spawn_future_local(async move {
            let reply: Value = gio::spawn_blocking(move || {
                serde_json::from_str(&repo.run_json(r#"{"op":"workingStats"}"#)).unwrap_or_default()
            })
            .await
            .unwrap_or_default();
            let Some(this) = weak.upgrade().filter(|t| t.is_on(&source)) else {
                return;
            };
            let stats = reply["info"]["stats"]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(|s| {
                    Some((
                        s["path"].as_str()?.to_owned(),
                        (s["added"].as_u64(), s["removed"].as_u64()),
                    ))
                })
                .collect();
            this.stats.replace(stats);
            // 一覧と差分は作り直さない（見えている行の行数を埋めるだけ）。
            this.refresh_cells();
            if this.sections.get() {
                Inner::load_split_stats(&this);
            }
        });
    }

    /// コンフリクトのファイルの中身を読み直す（index が変わらなくても、ほかのエディタでマーカーを消せば変わる）。
    /// 変わっていれば、一覧の印を直す（macOS 版と同じ）。
    fn load_conflict_states(this: &Rc<Self>) {
        let any = this
            .all_entries
            .borrow()
            .iter()
            .any(|e| e.kind == StatusKind::Unmerged);
        let Some(repo) = this.repo().filter(|_| any) else {
            this.conflict_states.borrow_mut().clear();
            return;
        };
        let weak = Rc::downgrade(this);
        glib::spawn_future_local(async move {
            let reply = crate::sheets::run(&repo, json!({ "op": "conflictFiles" })).await;
            let Some(files) = reply["info"]["files"].as_array() else {
                return;
            };
            if weak.upgrade().is_some_and(|t| !t.is_on(&repo)) {
                return;
            }
            let states: HashMap<String, ConflictState> = files
                .iter()
                .filter_map(|f| {
                    Some((
                        f["path"].as_str()?.to_owned(),
                        ConflictState {
                            markers: f["markers"].as_u64()?,
                            rerere: f["rerere"].as_bool().unwrap_or(false),
                        },
                    ))
                })
                .collect();
            let Some(this) = weak.upgrade() else { return };
            if *this.conflict_states.borrow() == states {
                return;
            }
            let old = this.conflict_states.replace(states.clone());
            this.refresh_cells();
            // ほかで書き換えたファイル（マーカーの数が変わった）のマージエディタは、手を付けていなければ読み直す。
            // 前の中身のまま「保存して解決済みにする」と、ほかでした解決をマーカー付きの中身で上書きしてしまう。
            let changed: Vec<String> = states
                .iter()
                .filter(|(path, state)| old.get(*path).is_some_and(|o| o != *state))
                .map(|(path, _)| path.clone())
                .collect();
            for path in changed {
                let key = this.editor_key(&path);
                let editor = this.editors.borrow().get(&key).cloned();
                let Some(editor) = editor.filter(|e| !e.has_unsaved_changes()) else {
                    continue;
                };
                this.editors.borrow_mut().remove(&key);
                let shown = this
                    .embedded
                    .borrow()
                    .as_ref()
                    .is_some_and(|e| Rc::ptr_eq(e, &editor));
                if shown {
                    this.unembed();
                    Inner::show_conflict(&this, &path, this.generation.get());
                }
            }
        });
    }

    /// コンフリクトの行の印: マーカーが残っていなければ、解決できていそうなことを橙の ✓ と短い注記で示す。
    /// `plain_detail` は印がないときの注記（Flat の親のディレクトリ）、`tip` は行の説明。
    fn apply_conflict_state(&self, cell: &RowCell, path: &str, plain_detail: &str, tip: &str) {
        let state = self
            .conflict_states
            .borrow()
            .get(path)
            .copied()
            .filter(|s| s.markers == 0);
        match state {
            Some(state) => {
                cell.state.set_text("✓");
                cell.state.remove_css_class("error");
                cell.state.add_css_class("warning");
                cell.detail.set_text(&if state.rerere {
                    "rerere".to_owned()
                } else {
                    tr!("no markers")
                });
                cell.detail.set_visible(true);
                let message = if state.rerere {
                    tr!(
                        "git rerere applied the earlier resolution. Check the result, then Mark Resolved."
                    )
                } else {
                    tr!("No conflict markers are left. Check the result, then Mark Resolved.")
                };
                cell.line
                    .set_tooltip_text(Some(&format!("{tip}\n{message}")));
            }
            None => {
                cell.state.set_text("⚠");
                cell.state.remove_css_class("warning");
                cell.state.add_css_class("error");
                cell.detail.set_text(plain_detail);
                cell.detail.set_visible(!plain_detail.is_empty());
                cell.line.set_tooltip_text(Some(tip));
            }
        }
    }

    /// 木のディレクトリ `dir` の中のファイル（一覧に出しているもののうちコンフリクト以外）を、`all`（すべて
    /// 含めている）なら外し、そうでなければ含める（macOS 版と同じ）。
    fn toggle_dir(this: &Rc<Self>, dir: &str, all: bool) {
        let paths: Vec<String> = this
            .entries
            .borrow()
            .iter()
            .filter(|e| e.kind != StatusKind::Unmerged && in_dir(&e.path, dir))
            .map(|e| e.path.clone())
            .collect();
        if paths.is_empty() {
            return;
        }
        Inner::run(this, move |repo| {
            let paths: Vec<&str> = paths.iter().map(String::as_str).collect();
            if all {
                repo.unstage(&paths)
            } else {
                repo.stage(&paths)
            }
        });
    }

    /// 木のディレクトリ `path` を畳む・開く。
    fn set_collapsed(this: &Rc<Self>, path: &str, collapsed: bool) {
        let changed = if collapsed {
            this.collapsed.borrow_mut().insert(path.to_owned())
        } else {
            this.collapsed.borrow_mut().remove(path)
        };
        if changed {
            Inner::rebuild_list(this);
        }
    }

    /// 木の ←・→（macOS 版の NSOutlineView と同じ）: ← は開いたディレクトリを畳み、そうでなければ親の
    /// ディレクトリの行に移る。→ は畳んだディレクトリを開く。扱ったら true。
    fn tree_key(this: &Rc<Self>, key: gtk::gdk::Key) -> bool {
        use gtk::gdk::Key;
        if this.layout.get() != Layout::Tree {
            return false;
        }
        let Some(at) = this.focused_position() else {
            return false;
        };
        let Some((depth, dir)) = this.rows.borrow().get(at).map(Row::tree_place) else {
            return false;
        };
        let folded = dir
            .as_ref()
            .is_some_and(|d| this.collapsed.borrow().contains(d));
        match key {
            Key::Left | Key::KP_Left => match dir {
                Some(dir) if !folded => Inner::set_collapsed(this, &dir, true),
                _ => {
                    let parent = this.rows.borrow()[..at]
                        .iter()
                        .rposition(|r| matches!(r, Row::Dir { depth: d, .. } if *d < depth));
                    match parent {
                        Some(parent) => this.list.scroll_to(
                            parent as u32,
                            gtk::ListScrollFlags::SELECT | gtk::ListScrollFlags::FOCUS,
                            None,
                        ),
                        None => this.list.error_bell(),
                    }
                }
            },
            Key::Right | Key::KP_Right => match dir {
                Some(dir) if folded => Inner::set_collapsed(this, &dir, false),
                _ => return false,
            },
            _ => return false,
        }
        true
    }

    /// 確認用（`--keys`）: 差分を出すたびに、残っているキーを 1 つ押したことにする。`list:space`・`list:delete`
    /// は一覧、`diff:space`・`diff:j`・`diff:k`・`diff:alt+j`・`diff:alt+k` は差分のキー、`commit` は Commit。
    fn press_next_key(this: &Rc<Self>) {
        let Some(key) = KEYS.with(|k| k.borrow_mut().pop_front()) else {
            return;
        };
        let this = this.clone();
        this.pending.set(this.pending.get() + 1);
        // 差分を出し終えてから（選び直しの後に）押す。
        glib::idle_add_local_once(move || {
            use gtk::gdk::{Key, ModifierType};
            let (place, name) = key.split_once(':').unwrap_or(("diff", key.as_str()));
            let (modifiers, name) = match name.strip_prefix("alt+") {
                Some(n) => (ModifierType::ALT_MASK, n),
                None => (ModifierType::empty(), name),
            };
            let key = Key::from_name(name).unwrap_or(Key::VoidSymbol);
            if name == "commit" {
                if this.commit.is_sensitive() {
                    Inner::commit(&this, None);
                }
            } else if place == "list" {
                Inner::list_key(&this, key);
            } else {
                this.diff.key_pressed(key, modifiers);
                // 次のキーは、差分を出し直さなくても押す（J・K はスクロールと選択だけ）。
                if !matches!(key, Key::space) {
                    Inner::press_next_key(&this);
                }
            }
            this.pending.set(this.pending.get() - 1);
        });
    }

    /// 一覧のキー: Space・Enter で選んだファイルを含める・外す、⌫・Delete で捨てる（確かめて）。扱ったら true。
    fn list_key(this: &Rc<Self>, key: gtk::gdk::Key) -> bool {
        use gtk::gdk::Key;
        if Inner::tree_key(this, key) {
            return true;
        }
        if matches!(key, Key::space | Key::Return | Key::KP_Enter) {
            // ディレクトリの行だけを選んでいても、その中のファイルを含める・外す。
            if this.selection.selection().is_empty() {
                return false;
            }
            Inner::toggle_selected(this);
            return true;
        }
        if !matches!(key, Key::BackSpace | Key::Delete | Key::KP_Delete) {
            return false;
        }
        // 一覧で選んだ行のファイル（差分に出しているものではない）。ディレクトリの行や、選んでいなければ音で
        // 知らせる。コンフリクトは何もしない（macOS 版と同じ）。
        match this.list_entry() {
            Some(entry) if entry.kind == StatusKind::Unmerged => {}
            Some(entry) if entry.is_unstaged() => Inner::discard_file(this, &entry),
            _ => this.list.error_bell(),
        }
        true
    }

    /// 一覧で選んだ行のファイル（macOS 版の `selectedRow`）。いくつも選んでいれば差分に出しているファイルの行、
    /// それが選んだ中になければ最後の行。ディレクトリの行なら None。
    fn list_entry(&self) -> Option<StatusEntry> {
        let positions = self.selected_positions();
        let shown = self.selected.borrow().clone();
        let row_entries = self.row_entries.borrow();
        let entries = self.entries.borrow();
        let entry_at = |at: usize| {
            row_entries
                .get(at)
                .copied()
                .flatten()
                .and_then(|i| entries.get(i))
        };
        let at = positions
            .iter()
            .copied()
            .find(|&at| entry_at(at).is_some_and(|e| Some(&e.path) == shown.as_ref()))
            .or_else(|| positions.last().copied())?;
        entry_at(at).cloned()
    }

    /// Space・Enter: 一覧で選んだファイル（コンフリクトを除く）を、すべて含めていれば外し、そうでなければ含める
    /// （macOS 版と同じ）。含める・外すものがなければ音で知らせる。
    fn toggle_selected(this: &Rc<Self>) {
        let targets: Vec<StatusEntry> = {
            let row_entries = this.row_entries.borrow();
            let rows = this.rows.borrow();
            let entries = this.entries.borrow();
            let mut indices = Vec::new();
            for at in this.selected_positions() {
                if let Some(i) = row_entries.get(at).copied().flatten() {
                    indices.push(i);
                } else if let Some(Row::Dir { path: dir, .. }) = rows.get(at) {
                    // ディレクトリの行: 中のファイル（畳んで見えていないものも。macOS 版と同じ）。
                    indices.extend(
                        entries
                            .iter()
                            .enumerate()
                            .filter_map(|(i, e)| in_dir(&e.path, dir).then_some(i)),
                    );
                }
            }
            // ディレクトリとその中のファイルを一緒に選んでいても、1 回ずつにする。
            indices.sort_unstable();
            indices.dedup();
            indices
                .into_iter()
                .filter_map(|i| entries.get(i).cloned())
                .filter(|e| e.kind != StatusKind::Unmerged)
                .collect()
        };
        if targets.is_empty() {
            this.list.error_bell();
            return;
        }
        let fully = targets.iter().all(|e| e.is_staged() && !e.is_unstaged());
        let paths: Vec<String> = targets.into_iter().map(|e| e.path).collect();
        Inner::run(this, move |repo| {
            let paths: Vec<&str> = paths.iter().map(String::as_str).collect();
            if fully {
                repo.unstage(&paths)
            } else {
                repo.stage(&paths)
            }
        });
    }

    /// ファイルを次のコミットに含める・外す（すべて含めていれば外し、そうでなければ含める）。
    /// 変更の一覧とすべてのファイルを切り替える。すべてのファイルは HEAD の木に作業ツリーの変更を重ねた木で、
    /// 開いたファイルは右に出す（変えたファイルはファイル全体の差分、変えていないファイルは中身）。
    fn all_files_changed(this: &Rc<Self>) {
        let on = this.all_files.is_active();
        this.filter.set_visible(!on);
        this.list_area.set_visible(!on);
        this.browser_holder.set_visible(on);
        this.include_row.set_visible(!on);
        this.sections_button.set_sensitive(!on);
        this.sync_side_buttons();
        // 変えたファイルを開けば出し直す。
        this.sides.set_visible(false);
        if let Some(b) = this.browser.take() {
            this.browser_holder.remove(&b.root);
        }
        // 差分に出していたファイルを、すべてのファイルの木でも選ぶ（ファイル全体の差分にする。macOS 版と同じ）。
        this.tree_open.replace(if on {
            this.selected.borrow().clone()
        } else {
            None
        });
        if on {
            Inner::rebuild_browser(this);
        } else {
            // 一覧を作り直して、差分に出していたファイルの行を選び直す（なければ最初の行。差分も読み直す）。
            this.diff.set_file_mode(false);
            this.keep_shown_row();
            Inner::rebuild_list(this);
        }
    }

    /// すべてのファイルから戻るとき、一覧で選んだままの行を、差分に出していたファイルの行だけにする（木で別の
    /// ファイルを開いても一覧の選びは変わらないので、そのままだと作り直しが前の行も選び直す。macOS 版と同じく
    /// 1 つだけ選ぶ）。
    fn keep_shown_row(&self) {
        let extra = {
            let rows = self.rows.borrow();
            let picked: Vec<(usize, RowKey)> = self
                .selected_positions()
                .into_iter()
                .filter_map(|p| rows.get(p).map(|r| (p, r.key())))
                .collect();
            rows_to_leave(&picked, self.selected.borrow().as_deref())
        };
        self.rebuilding.set(true);
        for row in extra {
            self.selection.unselect_item(row as u32);
        }
        self.rebuilding.set(false);
    }

    /// すべてのファイルの木を、今の HEAD と status で作り直す。
    fn rebuild_browser(this: &Rc<Self>) {
        let Some(repo) = this.repo() else { return };
        let expanded = this
            .browser
            .borrow()
            .as_ref()
            .map(|b| b.expanded_paths())
            .unwrap_or_default();
        if let Some(b) = this.browser.take() {
            this.browser_holder.remove(&b.root);
        }
        let head = head_of(&repo);
        this.browser_head.set(head);
        let Some(head) = head else {
            this.diff.show_message(&tr!("No commits yet"));
            return;
        };
        let mut changes = Vec::new();
        for e in this.all_entries.borrow().iter() {
            let state = if e.worktree != b'.' {
                e.worktree
            } else {
                e.index
            };
            let kind = match state {
                b'?' | b'A' => ChangeKind::Added,
                b'D' => ChangeKind::Deleted,
                b'R' => ChangeKind::Renamed,
                _ => ChangeKind::Modified,
            };
            changes.push(FileChange {
                kind,
                path: e.path.clone(),
                old_path: e.orig_path.clone(),
                old_id: None,
                new_id: None,
                submodule: false,
            });
            // 名前を変えたファイルの元の名前は、作業ツリーにはもうない（消したファイルと同じく赤の取り消し線）。
            if let Some(orig) = &e.orig_path {
                changes.push(FileChange {
                    kind: ChangeKind::Deleted,
                    path: orig.clone(),
                    old_path: None,
                    old_id: None,
                    new_id: None,
                    submodule: false,
                });
            }
        }
        // コンフリクトのファイルには、変更の一覧と同じ印を付ける（macOS 版の `WorkingTreeFiles.reload` は一覧の
        // 印の関数を使う）。
        let conflicts = this
            .all_entries
            .borrow()
            .iter()
            .filter(|e| e.kind == StatusKind::Unmerged)
            .map(|e| e.path.clone())
            .collect();
        let weak = Rc::downgrade(this);
        let browser = crate::commitbrowser::Browser::new_working(
            repo,
            head,
            changes,
            conflicts,
            this.layout.get() != Layout::Tree,
            this.pending.clone(),
            this.browser_tree.clone(),
            move |path| {
                if let Some(this) = weak.upgrade() {
                    Inner::open_tree_file(&this, head, path);
                }
            },
        );
        this.browser_holder.append(&browser.root);
        let open = this.tree_open.borrow().clone();
        browser.restore(&expanded, open.as_deref());
        this.browser.replace(Some(browser));
        // 開いていたファイルを読み直す（変えた・戻した・stage したで中身が変わる）。
        if let Some(path) = open {
            Inner::open_tree_file(this, head, &path);
        }
    }

    /// すべてのファイルで開いた: 変えたファイルはファイル全体の差分、変えていないファイルは HEAD の中身。
    fn open_tree_file(this: &Rc<Self>, head: Oid, path: &str) {
        this.tree_open.replace(Some(path.to_owned()));
        let entry = this
            .all_entries
            .borrow()
            .iter()
            .find(|e| e.path == path)
            .cloned();
        if let Some(entry) = entry {
            this.selected.replace(Some(entry.path.clone()));
            Inner::load_diff(this, entry, false);
            return;
        }
        let Some(repo) = this.repo() else { return };
        this.multi.replace(None);
        this.current.replace(None);
        this.selected.replace(None);
        this.path.set_text(path);
        this.sides.set_visible(false);
        this.whole_file.set_visible(false);
        this.conflict_buttons.set_visible(false);
        this.show_line_endings(None);
        let generation = this.generation.get() + 1;
        this.generation.set(generation);
        let path = path.to_owned();
        this.unembed();
        // Markdown・SVG・VectorDrawable は History のすべてのファイルと同じプレビュー（選びがテキストでなければ）。
        if this.preview_off.borrow().as_deref() != Some(path.as_str()) {
            this.preview_off.replace(None);
        }
        let preview =
            crate::filepreview::kind(&path).filter(|_| this.preview_off.borrow().is_none());
        Inner::configure_preview(this, preview, false);
        if preview.is_some_and(|k| !crate::filepreview::wants_text(k)) {
            this.diff.show_message("");
            this.pending.set(this.pending.get() + 1);
            let weak = Rc::downgrade(this);
            glib::spawn_future_local(async move {
                let p = path.clone();
                let data = gio::spawn_blocking(move || repo.file_at(&head, &p).ok())
                    .await
                    .ok()
                    .flatten();
                let Some(this) = weak.upgrade() else { return };
                this.pending.set(this.pending.get() - 1);
                if this.generation.get() != generation {
                    return;
                }
                let p = path.clone();
                Inner::show_preview(
                    &this,
                    &path,
                    None,
                    data,
                    false,
                    generation,
                    Box::new(move |this| {
                        this.preview_off.replace(Some(p.clone()));
                        Inner::open_tree_file(this, head, &p);
                    }),
                );
                this.update_buttons();
            });
            return;
        }
        if crate::imagediff::is_image(&path) && !crate::imagediff::is_svg(&path) {
            // 変えていない画像は、絵を 1 枚で（macOS 版と同じ。読めなければバイナリファイル）。
            this.pending.set(this.pending.get() + 1);
            let weak = Rc::downgrade(this);
            glib::spawn_future_local(async move {
                let data = gio::spawn_blocking(move || repo.file_at(&head, &path).ok()).await;
                let Some(this) = weak.upgrade() else { return };
                this.pending.set(this.pending.get() - 1);
                if this.generation.get() != generation {
                    return;
                }
                match data
                    .ok()
                    .flatten()
                    .and_then(|d| crate::imagediff::single(&d, None))
                {
                    Some(panel) => this.embed_widget(&panel),
                    None => this.diff.show_message(&tr!("Binary file")),
                }
                this.update_buttons();
            });
            return;
        }
        this.pending.set(this.pending.get() + 1);
        let weak = Rc::downgrade(this);
        glib::spawn_future_local(async move {
            let view = gio::spawn_blocking(move || {
                repo.tree_file(&head, &path, &FrontendProfile::GTK)
                    .map(|v| (v.binary, View::new(v)))
                    .map_err(|e| e.to_string())
            })
            .await;
            let Some(this) = weak.upgrade() else { return };
            this.pending.set(this.pending.get() - 1);
            if this.generation.get() != generation {
                return;
            }
            match view {
                // バイナリのファイルは、プレビューで開くボタン（History のすべてのファイルと同じ）。
                Ok(Ok((true, _))) => {
                    let label = gtk::Label::new(Some(&tr!("Binary file")));
                    label.add_css_class("dim-label");
                    let button = gtk::Button::with_label(&tr!("Preview"));
                    button.set_halign(gtk::Align::Center);
                    let weak = Rc::downgrade(&this);
                    button.connect_clicked(move |_| {
                        if let Some(this) = weak.upgrade() {
                            Inner::open_in_preview(&this);
                        }
                    });
                    let column = gtk::Box::new(gtk::Orientation::Vertical, 10);
                    column.set_halign(gtk::Align::Center);
                    column.set_valign(gtk::Align::Center);
                    column.append(&label);
                    column.append(&button);
                    this.embed_widget(&column);
                }
                Ok(Ok((false, view))) => {
                    this.diff.set_folds(false, HashMap::new(), None, false);
                    this.diff.set_file_mode(true);
                    this.diff.show_plain(view);
                }
                Ok(Err(e)) => this
                    .diff
                    .show_message(&tr!("Can’t read the diff: {e}", e = e)),
                Err(_) => {}
            }
            this.update_buttons();
        });
    }

    /// 差分で見る側（変更の一覧と、すべてのファイルとで別）。
    fn shown_side(&self) -> Side {
        if self.all_files.is_active() {
            self.tree_side.get()
        } else {
            self.side.get()
        }
    }

    /// 見る側の切り替えのボタンを、今の一覧の側に合わせる。
    fn sync_side_buttons(&self) {
        let side = self.shown_side();
        for (button, s) in [
            (&self.worktree_side, Side::Unstaged),
            (&self.staged_side, Side::Staged),
            (&self.all_side, Side::All),
        ] {
            if s == side && !button.is_active() {
                button.set_active(true);
            }
        }
    }

    /// 節ごとの行数を裏で読み、見えている行を描き直す（節分けのときだけ）。
    fn load_split_stats(this: &Rc<Self>) {
        let Some(repo) = this.repo() else { return };
        let source = repo.clone();
        let weak = Rc::downgrade(this);
        glib::spawn_future_local(async move {
            let reply: Value = gio::spawn_blocking(move || {
                serde_json::from_str(&repo.run_json(r#"{"op":"workingStatsSplit"}"#))
                    .unwrap_or_default()
            })
            .await
            .unwrap_or_default();
            let Some(this) = weak.upgrade().filter(|t| t.is_on(&source)) else {
                return;
            };
            let side = |key: &str| -> HashMap<String, LineCounts> {
                reply["info"][key]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .filter_map(|s| {
                        Some((
                            s["path"].as_str()?.to_owned(),
                            (s["added"].as_u64(), s["removed"].as_u64()),
                        ))
                    })
                    .collect()
            };
            this.split_stats.replace((side("staged"), side("unstaged")));
            this.refresh_cells();
        });
    }

    /// 節の行のチェック・見出しの Stage All・Unstage All: Staged の行は外し、Unstaged の行は含める。節のない行は
    /// 今の状態で切り替える。
    fn toggle_entries_in(this: &Rc<Self>, entries: &[StatusEntry], section: Option<Side>) {
        let paths: Vec<String> = entries
            .iter()
            .filter(|e| e.kind != StatusKind::Unmerged)
            .map(|e| e.path.clone())
            .collect();
        if paths.is_empty() {
            return;
        }
        let unstage = match section {
            Some(Side::Staged) => true,
            Some(_) => false,
            None => entries.iter().all(|e| e.is_staged() && !e.is_unstaged()),
        };
        Inner::run(this, move |repo| {
            let refs: Vec<&str> = paths.iter().map(String::as_str).collect();
            if unstage {
                repo.unstage(&refs)
            } else {
                repo.stage(&refs)
            }
        });
    }

    /// 見る側を替えた: 出しているファイルをその側で読み直す（節分けなら、一覧の選択もその側の節の行へ）。
    fn side_changed(this: &Rc<Self>) {
        let side = this.side.get();
        this.sync_side_buttons();
        if this.sections.get()
            && let Some(path) = this.selected.borrow().clone()
            && let Some(row) = this.rows.borrow().iter().position(|r| {
                matches!(r, Row::File { entry, section: Some(s), .. } if entry.path == path && *s == side)
            })
        {
            this.rebuilding.set(true);
            this.selection.select_item(row as u32, true);
            this.rebuilding.set(false);
        }
        if this.multi.borrow().is_some() {
            let chosen = this.chosen_entries();
            if chosen.len() >= 2 {
                return Inner::show_multi(this, chosen, false);
            }
        }
        if let Some(entry) = this.selected_entry() {
            Inner::load_diff(this, entry, false);
        }
    }

    fn toggle_entry(this: &Rc<Self>, entry: &StatusEntry) {
        let path = entry.path.clone();
        let fully = entry.is_staged() && !entry.is_unstaged();
        Inner::run(this, move |repo| {
            if fully {
                repo.unstage(&[&path])
            } else {
                repo.stage(&[&path])
            }
        });
    }

    /// ⌥J・⌥K: 一覧で次・前のファイルを選ぶ（ディレクトリの行は飛ばす）。
    fn move_file(this: &Rc<Self>, step: i32) {
        let rows = this.row_entries.borrow().clone();
        // 今の差分のファイルの行から数える（何行も選んでいても）。
        let current = this.selected.borrow().as_deref().and_then(|path| {
            let entries = this.entries.borrow();
            rows.iter()
                .position(|r| r.is_some_and(|i| entries.get(i).is_some_and(|e| e.path == path)))
        });
        let mut i = current.map_or(-1, |c| c as i32) + step;
        while i >= 0 && (i as usize) < rows.len() {
            if rows[i as usize].is_some() {
                this.list
                    .scroll_to(i as u32, gtk::ListScrollFlags::SELECT, None);
                this.diff.grab_focus();
                return;
            }
            i += step;
        }
        this.list.error_bell();
    }

    /// 一覧で選んでいるファイル（行の順。ディレクトリの行とコンフリクトは除く）。
    fn chosen_entries(&self) -> Vec<StatusEntry> {
        let rows = self.row_entries.borrow();
        let entries = self.entries.borrow();
        let mut seen = HashSet::new();
        self.selected_positions()
            .into_iter()
            .filter_map(|p| rows.get(p).copied().flatten())
            .filter_map(|i| entries.get(i).cloned())
            .filter(|e| e.kind != StatusKind::Unmerged && seen.insert(e.path.clone()))
            .collect()
    }

    /// 選んだいくつかのファイルの差分を、見出しでつないで並べる（上から Files to open together の数まで）。
    /// 見る側（Unstaged・Staged・All）は 1 ファイルのときと同じ。その側に変更のないファイルは並べない（macOS 版と同じ）。
    fn show_multi(this: &Rc<Self>, chosen: Vec<StatusEntry>, keep: bool) {
        let Some(repo) = this.repo() else { return };
        Inner::configure_preview(this, None, true);
        let side = this.side.get();
        let whitespace = this.whitespace.whitespace();
        let candidates: Vec<StatusEntry> = chosen
            .iter()
            .filter(|e| match side {
                Side::Unstaged => e.is_unstaged(),
                Side::Staged => e.is_staged(),
                Side::All => true,
            })
            .cloned()
            .collect();
        let shown: Vec<StatusEntry> = candidates
            .iter()
            .take(crate::settings::diff_open_files())
            .cloned()
            .collect();
        let paths: Vec<String> = chosen.iter().map(|e| e.path.clone()).collect();
        let collapsed_paths = match this.multi.borrow().as_ref() {
            Some(m) if m.paths == paths => m.collapsed.clone(),
            _ => HashSet::new(),
        };
        let mut title = tr!("{count} files", count = chosen.len());
        if candidates.len() > shown.len() {
            title += &format!("  {}", tr!("(showing the first {n})", n = shown.len()));
        }
        this.path.set_text(&title);
        this.unembed();
        this.conflict_buttons.set_visible(false);
        this.show_line_endings(None);
        this.sides.set_visible(true);
        this.whole_file.set_visible(false);
        this.selected.replace(None);
        this.current.replace(None);
        let generation = this.generation.get() + 1;
        this.generation.set(generation);
        if shown.is_empty() {
            this.multi.replace(Some(Multi {
                paths,
                diffs: Arc::new(Vec::new()),
                collapsed: collapsed_paths,
                offsets: Vec::new(),
            }));
            this.diff.show_message(&if side == Side::Staged {
                tr!("No staged changes in these files")
            } else {
                tr!("No unstaged changes in these files")
            });
            this.update_buttons();
            return;
        }
        let openings: Vec<Vec<amonhen_core::diff::GapOpen>> = shown
            .iter()
            .map(|e| {
                this.open_gaps
                    .borrow()
                    .get(&(side, e.path.clone()))
                    .map(|m| {
                        m.iter()
                            .map(|(&gap, &(top, bottom))| amonhen_core::diff::GapOpen {
                                gap,
                                top,
                                bottom,
                            })
                            .collect()
                    })
                    .unwrap_or_default()
            })
            .collect();
        this.pending.set(this.pending.get() + 1);
        let weak = Rc::downgrade(this);
        glib::spawn_future_local(async move {
            let diffs = gio::spawn_blocking(move || {
                let profile = FrontendProfile::GTK;
                shown
                    .iter()
                    .zip(&openings)
                    .filter_map(|(e, open)| match side {
                        Side::All => (whitespace == Whitespace::Exact)
                            .then(|| {
                                repo.working_diff_combined_context(e, 3, Some(open), &profile)
                                    .ok()
                                    .flatten()
                            })
                            .flatten(),
                        side => repo
                            .working_diff_context(
                                e,
                                side == Side::Staged,
                                3,
                                Some(open),
                                whitespace,
                                &profile,
                            )
                            .ok(),
                    })
                    .collect::<Vec<WorkingDiff>>()
            })
            .await;
            let Some(this) = weak.upgrade() else { return };
            this.pending.set(this.pending.get() - 1);
            let Ok(diffs) = diffs else { return };
            if this.generation.get() != generation {
                return;
            }
            this.multi.replace(Some(Multi {
                paths,
                diffs: Arc::new(diffs),
                collapsed: collapsed_paths,
                offsets: Vec::new(),
            }));
            Inner::show_multi_view(&this, keep);
        });
    }

    /// 並べた差分を、畳んだファイルを除いてつないで出す（読み直さない）。
    fn show_multi_view(this: &Rc<Self>, keep: bool) {
        let side = this.side.get();
        let (diffs, collapsed) = {
            let multi = this.multi.borrow();
            let Some(m) = multi.as_ref() else { return };
            let collapsed: Vec<bool> = m
                .diffs
                .iter()
                .map(|d| m.collapsed.contains(&d.entry.path))
                .collect();
            (m.diffs.clone(), collapsed)
        };
        let refs: Vec<&WorkingDiff> = diffs.iter().collect();
        let view = WorkingDiff::stacked_view(&refs, &collapsed, &FrontendProfile::GTK);
        // 隙間の番号は、並べた差分の頭から数える（畳んだファイルには隙間の行がない）。ファイルごとに直す。
        let mut offsets: Vec<(usize, u32, u32)> = Vec::new();
        let mut next = 0u32;
        let mut openings: GapOpenings = HashMap::new();
        for (i, d) in diffs.iter().enumerate() {
            if collapsed[i] || d.file.binary {
                continue;
            }
            let count = d
                .file
                .lines
                .iter()
                .filter(|l| l.kind == DiffRow::HUNK)
                .count() as u32;
            if let Some(own) = this.open_gaps.borrow().get(&(side, d.entry.path.clone())) {
                for (&gap, &o) in own {
                    if gap < count {
                        openings.insert(next + gap, o);
                    }
                }
            }
            offsets.push((i, next, count));
            next += count;
        }
        if let Some(m) = this.multi.borrow_mut().as_mut() {
            m.offsets = offsets;
        }
        let checks = side == Side::All;
        let split = (!checks).then_some(side == Side::Staged);
        this.diff
            .set_folds(true, openings, split, crate::settings::line_stage_bar());
        this.diff.show_working(View::new(view), keep, checks);
        let marks: HashMap<usize, &'static str> = diffs
            .iter()
            .enumerate()
            .map(|(i, d)| (i, header_mark(&d.entry)))
            .collect();
        this.diff.set_working_files(
            crate::diff::Decor {
                marks,
                ..Default::default()
            },
            collapsed,
        );
        this.update_buttons();
    }

    /// 並べた差分の `rows` を、ファイルごとの差分の行に分ける（ファイルの番号 → その中の行）。
    fn split_multi_rows(&self, rows: &[usize]) -> Vec<(usize, Vec<usize>)> {
        let file_rows = self.diff.file_rows();
        let mut out: Vec<(usize, Vec<usize>)> = Vec::new();
        for &row in rows {
            let Some(file) = file_rows.iter().rposition(|&f| (f as usize) < row) else {
                continue;
            };
            let local = row - file_rows[file] as usize - 1;
            match out.iter_mut().find(|(f, _)| *f == file) {
                Some((_, list)) => list.push(local),
                None => out.push((file, vec![local])),
            }
        }
        out
    }

    fn selected_entry(&self) -> Option<StatusEntry> {
        let selected = self.selected.borrow();
        let path = selected.as_deref()?;
        self.all_entries
            .borrow()
            .iter()
            .find(|e| e.path == path)
            .cloned()
    }

    /// 1 ファイルの差分を裏で読んで出す。`same` なら同じファイルの読み直し（位置を保つ）。
    fn load_diff(this: &Rc<Self>, entry: StatusEntry, same: bool) {
        Inner::read_diff(this, entry, same, false);
    }

    /// 出している差分を読み直す。中身（両側・含めた行）が変わったときだけ出し直す（選んだ行を外さない）。
    fn reload_diff(this: &Rc<Self>, entry: StatusEntry) {
        Inner::read_diff(this, entry, true, true);
    }

    /// 無視する空白を選び直した: 出している差分を読み直す（位置は保つ）。
    fn whitespace_changed(this: &Rc<Self>) {
        match this.selected_entry() {
            Some(entry) if entry.kind != StatusKind::Unmerged => {
                Inner::load_diff(this, entry, true)
            }
            _ => this.update_buttons(),
        }
    }

    /// 行ごとに含める・捨てるか（空白を無視した差分の行は中身をそのまま表していないので、しない）。
    fn exact(&self) -> bool {
        self.whitespace.whitespace() == Whitespace::Exact
    }

    fn read_diff(this: &Rc<Self>, entry: StatusEntry, same: bool, only_changed: bool) {
        let Some(repo) = this.repo() else { return };
        let whitespace = this.whitespace.whitespace();
        this.multi.replace(None);
        this.diff.set_file_mode(false);
        // すべてのファイルでは、変えたファイルもファイル全体で見せる（畳まない）。All で片側にしか変更がなければ、
        // その側の差分（同じ中身で、バイナリや空白を無視しているときも出せる）。
        let whole = this.all_files.is_active();
        let side = if !whole || this.tree_side.get() != Side::All {
            this.shown_side()
        } else if entry.is_staged() && entry.is_unstaged() {
            Side::All
        } else if entry.is_staged() {
            Side::Staged
        } else {
            Side::Unstaged
        };
        let context = if whole { u32::MAX } else { 3 };
        let opened: Vec<amonhen_core::diff::GapOpen> = this
            .open_gaps
            .borrow()
            .get(&(side, entry.path.clone()))
            .map(|m| {
                m.iter()
                    .map(|(&gap, &(top, bottom))| amonhen_core::diff::GapOpen { gap, top, bottom })
                    .collect()
            })
            .unwrap_or_default();
        let openings = this
            .open_gaps
            .borrow()
            .get(&(side, entry.path.clone()))
            .cloned()
            .unwrap_or_default();
        let generation = this.generation.get() + 1;
        this.generation.set(generation);
        this.path.set_text(&entry.path);
        if entry.kind == StatusKind::Unmerged {
            Inner::configure_preview(this, None, true);
            Inner::show_conflict(this, &entry.path, generation);
            return;
        }
        // Markdown・SVG・VectorDrawable は差分のプレビュー（選びがテキストでなければ。描けなかったファイルはテキスト）。
        if this.preview_off.borrow().as_deref() != Some(entry.path.as_str()) {
            this.preview_off.replace(None);
        }
        let preview =
            crate::filepreview::kind(&entry.path).filter(|_| this.preview_off.borrow().is_none());
        Inner::configure_preview(this, preview, true);
        let preview = preview.filter(|k| !crate::filepreview::wants_text(*k));
        // 同じファイルの読み直しでは、出しているプレビュー・画像を中身が変わるまで残す。
        let keep = only_changed
            && this.embedded.borrow().is_none()
            && this.right_stack.visible_child_name().as_deref() == Some("merge");
        if !keep {
            this.unembed();
        }
        this.sides.set_visible(true);
        // その側に変更がなければ、読まずにそう出す（macOS 版と同じ）。
        let nothing = match side {
            Side::Unstaged => !entry.is_unstaged(),
            Side::Staged => !entry.is_staged(),
            Side::All => false,
        };
        if nothing {
            this.unembed();
            this.whole_file.set_visible(false);
            this.conflict_buttons.set_visible(false);
            this.show_line_endings(None);
            this.current.replace(None);
            this.diff.show_message(&if side == Side::Staged {
                tr!("No staged changes in this file")
            } else {
                tr!("No unstaged changes in this file")
            });
            this.update_buttons();
            return;
        }
        this.pending.set(this.pending.get() + 1);
        let weak = Rc::downgrade(this);
        glib::spawn_future_local(async move {
            let result = gio::spawn_blocking(move || {
                let profile = FrontendProfile::GTK;
                let unreadable = |e: amonhen_model::Error| tr!("Can’t read the diff: {e}", e = e);
                // All は HEAD と作業ツリーの 1 本の差分（行ごとに staged か）。表せないとき・空白を無視するときは、
                // そう言って Unstaged と Staged へ案内する（macOS 版と同じ）。
                let mut working = match side {
                    Side::All => {
                        if whitespace != Whitespace::Exact {
                            return Err(tr!(
                                "All can’t be shown while whitespace is ignored. See Unstaged and Staged."
                            ));
                        }
                        match repo
                            .working_diff_combined_context(&entry, context, Some(&opened), &profile)
                            .map_err(unreadable)?
                        {
                            Some(d) => d,
                            None => {
                                return Err(tr!(
                                    "This file’s staged and unstaged changes can’t be shown in one diff. See Unstaged and Staged."
                                ));
                            }
                        }
                    }
                    side => repo
                        .working_diff_context(
                            &entry,
                            side == Side::Staged,
                            context,
                            Some(&opened),
                            whitespace,
                            &profile,
                        )
                        .map_err(unreadable)?,
                };
                let empty =
                    diff::file_diff(Arc::<Vec<u8>>::default(), Arc::<Vec<u8>>::default(), 0);
                let mut view =
                    std::mem::replace(&mut working.view, DiffView::new(&empty, &profile));
                // stage 済みの側の変更は、どれも index に入っている。
                if working.staged {
                    for row in &mut view.rows {
                        if matches!(row.kind, DiffRow::ADDED | DiffRow::REMOVED) {
                            row.flags |= DiffRow::STAGED;
                        }
                    }
                }
                Ok::<_, String>((Arc::new(Working(Some(working))), View::new(view)))
            })
            .await;
            let Some(this) = weak.upgrade() else { return };
            this.pending.set(this.pending.get() - 1);
            if this.generation.get() != generation {
                return;
            }
            match result {
                Ok(Ok((working, _)))
                    if only_changed
                        && this
                            .current
                            .borrow()
                            .as_ref()
                            .and_then(|c| c.0.as_ref())
                            .zip(working.0.as_ref())
                            .is_some_and(|(a, b)| {
                                a.entry.path == b.entry.path
                                    && a.staged == b.staged
                                    && a.combined == b.combined
                                    && a.file.whitespace == b.file.whitespace
                                    && a.file.old == b.file.old
                                    && a.file.new == b.file.new
                            })
                        && (preview.is_none()
                            || working.0.as_ref().is_some_and(|w| {
                                this.preview_resolved.borrow().as_deref()
                                    == Some(w.entry.path.as_str())
                            })) => {}
                Ok(Ok((working, _))) if preview.is_some() && working.0.is_some() => {
                    if let Some(w) = working.0.as_ref() {
                        let e = &w.entry;
                        let added = e.worktree == b'?'
                            || ((w.combined.is_some() || w.staged) && e.index == b'A');
                        let deleted = e.worktree == b'D' || (w.staged && e.index == b'D');
                        let before = (!added).then(|| Arc::new(w.file.old.to_vec()));
                        let after = (!deleted).then(|| Arc::new(w.file.new.to_vec()));
                        let path = e.path.clone();
                        Inner::show_preview(
                            &this,
                            &e.path,
                            before,
                            after,
                            true,
                            generation,
                            Box::new(move |this| {
                                this.preview_off.replace(Some(path.clone()));
                                if let Some(entry) = this.selected_entry() {
                                    Inner::load_diff(this, entry, true);
                                }
                            }),
                        );
                    }
                    this.show_line_endings(None);
                    this.whole_file.set_visible(false);
                    this.conflict_buttons.set_visible(false);
                    this.diff.show_message("");
                    this.current.replace(Some(working));
                }
                Ok(Ok((working, _)))
                    if working.0.as_ref().is_some_and(|w| this.shows_as_image(w)) =>
                {
                    // 画像は History と同じく、前後を並べる・スワイプ・重ねる・違いで比べる（macOS 版と同じ）。
                    if let Some(w) = working.0.as_ref() {
                        Inner::show_image(&this, w);
                    }
                    this.show_line_endings(None);
                    this.whole_file.set_visible(false);
                    this.conflict_buttons.set_visible(false);
                    this.current.replace(Some(working));
                }
                Ok(Ok((working, view))) => {
                    this.unembed();
                    let w = working.0.as_ref();
                    this.show_line_endings(w.and_then(|w| w.line_endings.as_ref()));
                    let checks = w.is_some_and(|w| w.combined.is_some());
                    // 隙間の数と、まだ隠している行のある隙間があるか（ファイル全体を表示の印）。
                    let (gaps, folded) = w.map_or((0, 0), |w| {
                        let rows = w.file.lines.iter().filter(|l| l.kind == DiffRow::HUNK);
                        let folded = rows.clone().filter(|l| l.old_no > 0).count();
                        (rows.count(), folded)
                    });
                    this.whole_file.set_visible(gaps > 0 && !whole);
                    this.whole_file.set_active(gaps > 0 && folded == 0);
                    let split = (!checks).then_some(side == Side::Staged);
                    this.diff
                        .set_folds(true, openings, split, crate::settings::line_stage_bar());
                    this.conflict_buttons.set_visible(false);
                    this.current.replace(Some(working));
                    this.diff.show_working(view, same, checks);
                    this.find.refresh();
                    if let Some(row) = this.toggle_once.take() {
                        Inner::set_rows(&this, vec![row as usize], None);
                    }
                    Inner::press_next_key(&this);
                }
                Ok(Err(e)) => {
                    // 前に出していたもの（コンフリクトのボタンなど）を残さない。理由は差分の場所に。
                    this.unembed();
                    this.whole_file.set_visible(false);
                    this.conflict_buttons.set_visible(false);
                    this.show_line_endings(None);
                    this.current.replace(None);
                    this.diff.show_message(&e);
                }
                Err(_) => {}
            }
            this.update_buttons();
        });
    }

    /// 選んだ行（`rows`）を含める・外す。`stage` が None なら、すべて含めていれば外し、そうでなければ含める。
    fn set_rows(this: &Rc<Self>, rows: Vec<usize>, stage: Option<bool>) {
        let multi = this.multi.borrow().as_ref().map(|m| m.diffs.clone());
        if let Some(diffs) = multi {
            if !this.exact() {
                this.diff.error_bell();
                return;
            }
            let parts = this.split_multi_rows(&rows);
            Inner::run(this, move |repo| {
                for (file, rows) in &parts {
                    let Some(w) = diffs.get(*file) else { continue };
                    match &w.combined {
                        Some(staged) => {
                            let stage = stage.unwrap_or_else(|| !rows.iter().all(|&r| staged[r]));
                            repo.set_rows_staged(w, rows, stage)?
                        }
                        None => repo.stage_rows(w, rows)?,
                    }
                }
                Ok(())
            });
            return;
        }
        let Some(current) = this.current.borrow().clone() else {
            return;
        };
        if rows.is_empty() || current.0.is_none() {
            return;
        }
        if !this.exact() {
            this.diff.error_bell();
            return;
        }
        Inner::run(this, move |repo| {
            let w = current.0.as_ref().expect("working diff");
            match &w.combined {
                Some(staged) => {
                    let stage = stage.unwrap_or_else(|| !rows.iter().all(|&r| staged[r]));
                    repo.set_rows_staged(w, &rows, stage)
                }
                // 片側だけの差分: 作業ツリーの側なら含める、stage 済みの側なら外す。
                None => repo.stage_rows(w, &rows),
            }
        });
    }

    /// Discard Lines・Discard File（macOS 版と同じ）: 選んだ行があれば行を、なければファイルを捨てる
    /// （ファイルは確かめてから。untracked のファイルは消す）。
    fn discard(this: &Rc<Self>) {
        let Some(current) = this.current.borrow().clone() else {
            return;
        };
        let Some(w) = current.0.as_ref() else { return };
        if w.staged {
            return;
        }
        let rows = if crate::settings::line_stage_bar() {
            this.diff.selected_rows()
        } else {
            Vec::new()
        };
        if !rows.is_empty() {
            if !this.exact() {
                this.diff.error_bell();
                return;
            }
            Inner::perform(this, move |repo| {
                repo.discard_rows(current.0.as_ref().expect("working diff"), &rows)
            });
            return;
        }
        // ファイル全体を一度に捨てるときは確かめる（行の単位は選んで押すので、そのまま。macOS 版と同じ）。
        let entry = w.entry.clone();
        Inner::discard_file(this, &entry);
    }

    /// 差分の `rows` 行目の変更を作業ツリーから捨てる（hunk の見出し・右クリック）。
    fn discard_rows(this: &Rc<Self>, rows: Vec<usize>) {
        let multi = this.multi.borrow().as_ref().map(|m| m.diffs.clone());
        if let Some(diffs) = multi {
            if !this.exact() || this.side.get() == Side::Staged {
                this.diff.error_bell();
                return;
            }
            let parts = this.split_multi_rows(&rows);
            Inner::perform(this, move |repo| {
                for (file, rows) in &parts {
                    if let Some(w) = diffs.get(*file) {
                        repo.discard_rows(w, rows)?;
                    }
                }
                Ok(())
            });
            return;
        }
        let Some(current) = this.current.borrow().clone() else {
            return;
        };
        if rows.is_empty() || current.0.as_ref().is_none_or(|w| w.staged) {
            return;
        }
        if !this.exact() {
            this.diff.error_bell();
            return;
        }
        Inner::perform(this, move |repo| {
            repo.discard_rows(current.0.as_ref().expect("working diff"), &rows)
        });
    }

    /// 一覧の行のボタン: 1 ファイルの変更を捨てる（確かめてから）。作業ツリーを index の内容に戻すので、
    /// 含めている分は残る。untracked のファイルは消す。
    fn discard_file(this: &Rc<Self>, entry: &StatusEntry) {
        let (Some(actions), Some(repo), path) = (
            this.actions.borrow().clone(),
            this.repo(),
            entry.path.clone(),
        ) else {
            return;
        };
        // 確かめるのは題と「元に戻せる・戻せない」だけ（worktree の名前は書かない。macOS 版の `confirm` と同じ）。
        if entry.kind == StatusKind::Untracked {
            crate::sheets::confirm_ref_in(
                &actions,
                repo,
                tr!("Delete {path}?", path = path),
                format!(
                    "{}{}{}",
                    tr!("It’s untracked."),
                    amonhen_model::i18n::sentence_gap(),
                    crate::sheets::cant_undo()
                ),
                tr!("Delete"),
                true,
                vec![json!({ "op": "deleteUntracked", "paths": [path] })],
            );
        } else {
            crate::sheets::confirm_ref_in(
                &actions,
                repo,
                tr!("Discard changes to {path}?", path = path),
                crate::sheets::can_undo(),
                "Discard".to_owned(),
                false,
                vec![json!({ "op": "discard", "paths": [path] })],
            );
        }
    }

    /// 選んでいる行のファイルのパス（上から順）。
    fn selected_paths(this: &Rc<Self>) -> Vec<String> {
        let rows = this.row_entries.borrow();
        let entries = this.entries.borrow();
        (0..rows.len())
            .filter(|&p| this.selection.is_selected(p as u32))
            .filter_map(|p| rows[p].and_then(|i| entries.get(i)).map(|e| e.path.clone()))
            .collect()
    }

    /// ファイルの行の右クリックのメニュー。
    fn file_menu(this: &Rc<Self>, entry: &StatusEntry) -> Vec<crate::menu::Item> {
        use crate::menu::{Item, action};
        let mut items = Vec::new();
        let path = entry.path.clone();
        let untracked = entry.kind == StatusKind::Untracked;
        let conflict = entry.kind == StatusKind::Unmerged;
        let name = path.rsplit('/').next().unwrap_or(&path).to_owned();
        if !conflict {
            let fully = entry.is_staged() && !entry.is_unstaged();
            let (w, p) = (Rc::downgrade(this), path.clone());
            items.push(action(if fully { "Unstage" } else { "Stage" }, move || {
                let Some(this) = w.upgrade() else { return };
                let p = p.clone();
                Inner::run(&this, move |repo| {
                    if fully {
                        repo.unstage(&[&p])
                    } else {
                        repo.stage(&[&p])
                    }
                });
            }));
            if untracked || entry.is_unstaged() {
                let (w, e) = (Rc::downgrade(this), entry.clone());
                let title = if untracked {
                    tr!("Delete {name}…", name = name)
                } else {
                    "Discard…".to_owned()
                };
                items.push(action(title, move || {
                    if let Some(this) = w.upgrade() {
                        Inner::discard_file(&this, &e);
                    }
                }));
            }
            // 右クリックした行を含めて選んでいれば、選んだファイルの変更を（macOS 版と同じ）。
            let selected = Inner::selected_paths(this);
            let paths = if selected.contains(&path) {
                selected
            } else {
                vec![path.clone()]
            };
            let has_untracked = this
                .entries
                .borrow()
                .iter()
                .any(|e| e.kind == StatusKind::Untracked && paths.contains(&e.path));
            let a = this.actions.borrow().clone();
            items.push(action("Stash…", move || {
                if let Some(a) = &a {
                    a.stash_paths(paths.clone(), has_untracked);
                }
            }));
            items.push(Item::Separator);
        }
        // 消したファイル（`git rm` なら index の側に D が付く）は開けない。
        let exists = entry.worktree != b'D' && entry.index != b'D';
        // untracked のファイルにはまだ履歴がない。代わりに .gitignore に足せる（そのパスか、拡張子のパターン）。
        if untracked {
            let mut patterns = vec![path.clone()];
            // `.env` のように名前だけのものに拡張子はない（macOS 版と同じ）。
            if let Some((stem, ext)) = name.rsplit_once('.')
                && !stem.is_empty()
                && !ext.is_empty()
            {
                patterns.push(format!("*.{ext}"));
            }
            for pattern in patterns {
                let w = Rc::downgrade(this);
                items.push(action(
                    tr!("Add “{pattern}” to .gitignore", pattern = pattern),
                    move || {
                        if let Some(this) = w.upgrade() {
                            Inner::add_to_gitignore(&this, &pattern);
                        }
                    },
                ));
            }
        } else if let Some(f) = this.on_file_menu.borrow().as_ref() {
            items.extend(f(&path, exists, true));
        }
        items.push(Item::Separator);
        let (w, p) = (this.list.downgrade(), path.clone());
        items.push(action(tr!("Copy Path"), move || {
            if let Some(w) = w.upgrade() {
                w.clipboard().set_text(&p);
            }
        }));
        // 手元のリポジトリなら、ファイルマネージャーとほかのアプリで開ける（daemon・SSH 越しのファイルは開けない）。
        let local = this
            .repo()
            .filter(|r| r.connection_state().is_none())
            .and_then(|r| r.paths().workdir);
        if let Some(workdir) = local
            && exists
        {
            let file = gio::File::for_path(workdir.join(&path));
            let (w, f) = (this.list.downgrade(), file.clone());
            items.push(action(tr!("Show in Files"), move || {
                let window = w
                    .upgrade()
                    .and_then(|w| w.root())
                    .and_downcast::<gtk::Window>();
                gtk::FileLauncher::new(Some(&f)).open_containing_folder(
                    window.as_ref(),
                    gio::Cancellable::NONE,
                    |_| {},
                );
            }));
            let (w, f) = (this.list.downgrade(), file.clone());
            items.push(crate::menu::hint(
                tr!("Open in Editor"),
                crate::editor::tooltip(),
                move || {
                    let window = w
                        .upgrade()
                        .and_then(|w| w.root())
                        .and_downcast::<gtk::Window>();
                    let path = f.path().into_iter().collect::<Vec<_>>();
                    crate::editor::open(&path, None, window.as_ref());
                },
            ));
            let w = this.list.downgrade();
            items.push(action(tr!("Open with Default App"), move || {
                let window = w
                    .upgrade()
                    .and_then(|w| w.root())
                    .and_downcast::<gtk::Window>();
                gtk::FileLauncher::new(Some(&file)).launch(
                    window.as_ref(),
                    gio::Cancellable::NONE,
                    |_| {},
                );
            }));
        }
        items
    }

    /// `pattern` を作業ツリーの直下の .gitignore の最後に足す（コアで読み書きするので、SSH 先でも同じ）。
    fn add_to_gitignore(this: &Rc<Self>, pattern: &str) {
        let (Some(repo), Some(actions)) = (this.repo(), this.actions.borrow().clone()) else {
            return;
        };
        let pattern = pattern.to_owned();
        glib::spawn_future_local(async move {
            let files = crate::sheets::run(&repo, json!({ "op": "ignoreFiles" })).await;
            // 読めなければ書かない（空として書くと、.gitignore と info/exclude の中身を失う。macOS 版と同じ）。
            let (Some(current), Some(exclude)) = (
                files["info"]["gitignore"].as_str(),
                files["info"]["exclude"].as_str(),
            ) else {
                actions
                    .fail(crate::statusbar::Failure {
                        message: files["error"]
                            .as_str()
                            .map_or_else(|| tr!("The operation failed"), str::to_owned),
                        kind: None,
                        path: None,
                        command: None,
                        heading: None,
                    })
                    .await;
                return;
            };
            let Some(gitignore) = with_ignore_pattern(current, &pattern) else {
                return;
            };
            // 読んだ worktree に書く（読んでいる間に書き込む先を替えても、ほかの worktree の .gitignore を、
            // 読んだものの写しで上書きしない）。
            actions.perform_in(
                repo,
                vec![json!({
                    "op": "saveIgnoreFiles",
                    "gitignore": gitignore,
                    "exclude": exclude,
                })],
                |_| {},
            );
        });
    }

    /// コンフリクトのファイルを選んだ: 差分の代わりに、そのファイルのマージエディタを埋め込む（作ったものが
    /// あれば編集中のまま、なければ裏で読んで作る）。別の窓で開いていれば、そう案内する。
    fn show_conflict(this: &Rc<Self>, path: &str, generation: u64) {
        this.current.replace(Some(Arc::new(Working(None))));
        this.show_line_endings(None);
        this.sides.set_visible(false);
        this.conflict_buttons.set_visible(true);
        this.update_buttons();
        let workdir = this.repo().and_then(|r| r.paths().workdir);
        if crate::merge::open_window(workdir.as_deref(), path).is_some() {
            this.embed_message(&tr!("The merge editor is open in a separate window"));
            return;
        }
        let existing = this.editors.borrow().get(&this.editor_key(path)).cloned();
        if let Some(editor) = existing {
            Inner::embed(this, &editor);
            return;
        }
        let (Some(repo), Some(actions)) = (this.repo(), this.actions.borrow().clone()) else {
            return;
        };
        this.pending.set(this.pending.get() + 1);
        let (weak, path, key) = (Rc::downgrade(this), path.to_owned(), this.editor_key(path));
        glib::spawn_future_local(async move {
            let loaded = crate::merge::load(repo, actions, &path).await;
            let Some(this) = weak.upgrade() else { return };
            this.pending.set(this.pending.get() - 1);
            if this.generation.get() != generation {
                return;
            }
            match loaded {
                Ok(editor) => {
                    // 開いたときの自動の解決は、コンフリクトの間に 1 回だけ（読み直したエディタで、Undo で戻したものを
                    // また解かない。macOS 版と同じ）。
                    let first = this.auto_magic_done.borrow_mut().insert(key.clone());
                    this.editors.borrow_mut().insert(key, editor.clone());
                    Inner::embed(&this, &editor);
                    crate::merge::Editor::opened(&editor, first);
                }
                Err(e) => this.embed_message(&tr!("Can’t read: {error}", error = e)),
            }
        });
    }

    /// 右の欄の差分の代わりに、マージエディタを出す。
    fn embed(this: &Rc<Self>, editor: &Rc<crate::merge::Editor>) {
        let same = this
            .embedded
            .borrow()
            .as_ref()
            .is_some_and(|e| Rc::ptr_eq(e, editor));
        if !same {
            this.clear_holder();
            this.merge_holder.append(editor.widget());
            editor.widget().set_vexpand(true);
            this.embedded.replace(Some(editor.clone()));
        }
        this.right_stack.set_visible_child_name("merge");
        // 埋め込むのは、今の worktree のエディタだけ（後で切り替えても、このエディタの鍵はこれ）。
        let key = this.editor_key(editor.path());
        // 別の窓に移す（編集中の内容のまま）。
        let (weak, k) = (Rc::downgrade(this), key.clone());
        let e = Rc::downgrade(editor);
        editor.set_on_pop_out(Some(Rc::new(move || {
            let (Some(this), Some(editor)) = (weak.upgrade(), e.upgrade()) else {
                return;
            };
            let Some(window) = this.merge_holder.root().and_downcast::<gtk::Window>() else {
                return;
            };
            this.unembed();
            this.editors.borrow_mut().remove(&k);
            crate::merge::show_in_window(&editor, &window);
            this.embed_message(&tr!("The merge editor is open in a separate window"));
        })));
        // rerere の解決を忘れたら、読み直して埋め込み直す（ファイルがコンフリクトのある形に戻った）。
        // 今そのファイルを選んでいるときだけ（別の窓で忘れた間に、別のファイルや worktree を選んでいれば、そのまま）。
        let (weak, k, p) = (Rc::downgrade(this), key.clone(), editor.path().to_owned());
        let e = Rc::downgrade(editor);
        editor.set_on_reload(Some(Rc::new(move || {
            let (Some(this), Some(editor)) = (weak.upgrade(), e.upgrade()) else {
                return;
            };
            let embedded = this
                .embedded
                .borrow()
                .as_ref()
                .is_some_and(|e| Rc::ptr_eq(e, &editor));
            if embedded {
                this.unembed();
            }
            this.editors.borrow_mut().remove(&k);
            if this.editor_key(&p) == k && this.selected.borrow().as_deref() == Some(p.as_str()) {
                Inner::show_conflict(&this, &p, this.generation.get());
            }
        })));
        // 保存して解決済みにしたら外す（status を読み直すと、普段の差分になる）。
        let weak = Rc::downgrade(this);
        let e = Rc::downgrade(editor);
        editor.set_on_resolved(move || {
            let (Some(this), Some(editor)) = (weak.upgrade(), e.upgrade()) else {
                return;
            };
            if this
                .embedded
                .borrow()
                .as_ref()
                .is_some_and(|x| Rc::ptr_eq(x, &editor))
            {
                this.unembed();
            }
            this.editors.borrow_mut().remove(&key);
        });
    }

    /// マージエディタを外して、差分に戻す。
    fn unembed(&self) {
        if let Some((path, widget)) = self.preview_shown.take() {
            let y = crate::markdownview::scroll_position(&widget).unwrap_or(0.0);
            self.last_preview.replace(Some((path, y)));
        }
        self.clear_holder();
        self.embedded.replace(None);
        self.right_stack.set_visible_child_name("diff");
    }

    fn clear_holder(&self) {
        while let Some(child) = self.merge_holder.first_child() {
            self.merge_holder.remove(&child);
        }
    }

    /// 差分の代わりに画像の比べる欄を出すか（画像のファイルで中身がバイナリ。SVG はプレビュー）。
    fn shows_as_image(&self, w: &WorkingDiff) -> bool {
        let path = &w.entry.path;
        crate::imagediff::is_image(path) && !crate::imagediff::is_svg(path) && w.file.binary
    }

    /// 画像の前と後を比べる欄を、差分の場所に出す。足したファイルは前を、消したファイルは後を空に（macOS 版と同じ）。
    fn show_image(this: &Rc<Self>, w: &WorkingDiff) {
        let e = &w.entry;
        let added = e.worktree == b'?' || ((w.combined.is_some() || w.staged) && e.index == b'A');
        let deleted = e.worktree == b'D' || (w.staged && e.index == b'D');
        let before = (!added).then_some(&w.file.old[..]);
        let after = (!deleted).then_some(&w.file.new[..]);
        let weak = Rc::downgrade(this);
        let on_mode: Rc<dyn Fn(crate::imagediff::Mode)> = Rc::new(move |mode| {
            if let Some(this) = weak.upgrade() {
                this.image_mode.set(mode);
            }
        });
        let panel = crate::imagediff::panel(
            before,
            after,
            false,
            this.image_mode.get(),
            on_mode,
            Rc::new(|| {}),
        );
        this.embed_widget(&panel);
    }

    /// 帯の見せ方の切り替えを `kind` の項目にする（None なら隠す）。`changed` は変えたファイルか（テキストの項目の
    /// 名前が Diff か Text か）。
    fn configure_preview(this: &Rc<Self>, kind: Option<crate::filepreview::Kind>, changed: bool) {
        while let Some(child) = this.preview_switch.first_child() {
            this.preview_switch.remove(&child);
        }
        let Some(kind) = kind else {
            this.preview_switch.set_visible(false);
            return;
        };
        // 選び直したら、設定が変わった知らせで出し直す（History の変更で選び直したときも）。
        let switch = crate::filepreview::switch(kind, changed, Rc::new(|| {}));
        this.preview_switch.append(&switch);
        this.preview_switch.set_visible(true);
    }

    /// 出しているファイルを出し直す（見せ方を選び直した）。
    fn reload_shown(this: &Rc<Self>) {
        let tree = this.tree_open.borrow().clone();
        if let (true, Some(path), Some(head)) =
            (this.all_files.is_active(), tree, this.browser_head.get())
        {
            Inner::open_tree_file(this, head, &path);
        } else if let Some(entry) = this.selected_entry() {
            Inner::load_diff(this, entry, false);
        }
    }

    /// 差分の代わりにプレビュー（`filepreview`）を出す。`before` は前の中身（足した・変えていないファイルなら
    /// None）、`after` は今の中身（消したファイルなら None）、`changed` は差分のプレビューにするか。描けなければ
    /// `fallback`（テキストで見せる）。同じファイルを読み直したら、整形した Markdown のスクロールの位置を保つ。
    #[allow(clippy::too_many_arguments)]
    fn show_preview(
        this: &Rc<Self>,
        path: &str,
        before: Option<Arc<Vec<u8>>>,
        after: Option<Arc<Vec<u8>>>,
        changed: bool,
        generation: u64,
        fallback: Fallback,
    ) {
        use crate::filepreview::{self, Kind};
        let (Some(repo), Some(kind)) = (this.repo(), filepreview::kind(path)) else {
            return fallback(this);
        };
        let mobile = kind == Kind::Svg && filepreview::svg_mobile();
        let renderer = filepreview::renderer();
        let (fallback_color, dark) = filepreview::drawable_colors();
        enum Made {
            Markdown(filepreview::MarkdownDoc),
            Mobile(Arc<Vec<u8>>, filepreview::Mobile),
            Picture,
            Drawable(
                Option<amonhen_core::vectordrawable::Picture>,
                Option<amonhen_core::vectordrawable::Picture>,
                usize,
            ),
        }
        this.pending.set(this.pending.get() + 1);
        this.preview_resolved.replace(None);
        let (p, b, a) = (path.to_owned(), before.clone(), after.clone());
        let weak = Rc::downgrade(this);
        let path = path.to_owned();
        glib::spawn_future_local(async move {
            let made = gio::spawn_blocking(move || -> Option<Made> {
                match kind {
                    Kind::Markdown => {
                        let github = github_of(&repo);
                        let r = repo.clone();
                        let read: filepreview::Read =
                            Arc::new(move |p: &str| r.worktree_file(p).ok());
                        Some(Made::Markdown(filepreview::load_markdown(
                            &p,
                            b.as_deref().map(|v| v.as_slice()),
                            a.as_deref().map(|v| v.as_slice()),
                            changed,
                            github.as_deref(),
                            read,
                        )))
                    }
                    Kind::Svg if mobile => {
                        let a = a?;
                        let data = filepreview::mobile_data(&a, renderer);
                        Some(Made::Mobile(a, data))
                    }
                    Kind::Svg => Some(Made::Picture),
                    Kind::Drawable => {
                        let shown = a.as_ref().or(b.as_ref())?;
                        if !amonhen_core::vectordrawable::is_vector_drawable(&p, shown) {
                            return None;
                        }
                        let head = head_of(&repo)?;
                        // 前は HEAD の資源（色・参照した drawable）で、今は作業ツリーの資源で描く。
                        let old = b.as_ref().filter(|_| changed).and_then(|d| {
                            repo.vector_drawable(&head, &p, d, Some(fallback_color), dark)
                                .ok()
                        });
                        let new = a.as_ref().and_then(|d| {
                            repo.vector_drawable_in_worktree(
                                &head,
                                &p,
                                d,
                                Some(fallback_color),
                                dark,
                            )
                            .ok()
                        });
                        Some(Made::Drawable(old, new, shown.len()))
                    }
                }
            })
            .await
            .ok()
            .flatten();
            let Some(this) = weak.upgrade() else { return };
            this.pending.set(this.pending.get() - 1);
            if this.generation.get() != generation {
                return;
            }
            this.preview_resolved.replace(Some(path.clone()));
            let weak = Rc::downgrade(&this);
            let on_mode: Rc<dyn Fn(crate::imagediff::Mode)> = Rc::new(move |mode| {
                if let Some(this) = weak.upgrade() {
                    this.image_mode.set(mode);
                }
            });
            let mode = this.image_mode.get();
            let widget = match made {
                Some(Made::Markdown(doc)) => {
                    let weak = Rc::downgrade(&this);
                    let on_open: crate::markdownview::OnOpenPath = Rc::new(move |target| {
                        if let Some(this) = weak.upgrade() {
                            Inner::open_linked(&this, &target);
                        }
                    });
                    Some(filepreview::markdown_view(doc, &path, on_open, false))
                }
                Some(Made::Mobile(data, mobile)) => {
                    let weak = Rc::downgrade(&this);
                    filepreview::mobile_panel(
                        &data,
                        &mobile,
                        Rc::new(move || {
                            if let Some(this) = weak.upgrade() {
                                Inner::reload_shown(&this);
                            }
                        }),
                        None,
                    )
                }
                Some(Made::Picture) => filepreview::picture_panel(
                    before.as_deref().map(|v| v.as_slice()),
                    after.as_deref().map(|v| v.as_slice()),
                    changed,
                    mode,
                    on_mode,
                    true,
                    None,
                ),
                Some(Made::Drawable(old, new, bytes)) => filepreview::drawable_panel(
                    old.as_ref(),
                    new.as_ref(),
                    changed,
                    bytes,
                    mode,
                    on_mode,
                    true,
                    None,
                ),
                None => None,
            };
            let Some(widget) = widget else {
                Inner::configure_preview(&this, None, changed);
                return fallback(&this);
            };
            let scroll = this
                .last_preview
                .borrow()
                .as_ref()
                .filter(|(p, _)| *p == path)
                .map(|(_, y)| *y);
            this.embed_widget(&widget);
            if let Some(y) = scroll {
                crate::markdownview::set_scroll_position(&widget, y);
            }
            this.preview_shown.replace(Some((path, widget)));
            this.update_buttons();
        });
    }

    /// 整形した Markdown の中のリンクのファイルを開く: すべてのファイルならそこで開き、変更の一覧にあれば選ぶ
    /// （なければエラー音）。
    fn open_linked(this: &Rc<Self>, path: &str) {
        if this.all_files.is_active() {
            if let (Some(browser), Some(head)) =
                (this.browser.borrow().clone(), this.browser_head.get())
            {
                browser.restore(&browser.expanded_paths(), Some(path));
                Inner::open_tree_file(this, head, path);
            }
            return;
        }
        let rows = this.row_entries.borrow().clone();
        let found = {
            let entries = this.entries.borrow();
            rows.iter()
                .position(|r| r.is_some_and(|i| entries.get(i).is_some_and(|e| e.path == path)))
        };
        match found {
            Some(i) => this
                .list
                .scroll_to(i as u32, gtk::ListScrollFlags::SELECT, None),
            None => this.list.error_bell(),
        }
    }

    /// 開いているファイルをプレビューで開く（見ている側の今の中身。消したファイルなら前の中身。変えていない
    /// ファイルは作業ツリーの中身）。
    fn open_in_preview(this: &Rc<Self>) {
        let Some(repo) = this.repo() else { return };
        let path = if this.all_files.is_active() {
            this.tree_open.borrow().clone()
        } else {
            this.selected.borrow().clone()
        };
        let Some(path) = path else {
            return this.preview_button.error_bell();
        };
        let shown = this
            .current
            .borrow()
            .as_ref()
            .and_then(|c| c.0.as_ref())
            .filter(|w| w.entry.path == path)
            .map(|w| {
                let e = &w.entry;
                let deleted = e.worktree == b'D' || (w.staged && e.index == b'D');
                if deleted {
                    w.file.old.to_vec()
                } else {
                    w.file.new.to_vec()
                }
            });
        let weak = Rc::downgrade(this);
        glib::spawn_future_local(async move {
            let p = path.clone();
            let data = match shown {
                Some(data) => Some(data),
                None => {
                    gio::spawn_blocking(move || repo.worktree_file(&p).ok().map(|d| d.to_vec()))
                        .await
                        .ok()
                        .flatten()
                }
            };
            let Some(this) = weak.upgrade() else { return };
            let name = path.rsplit('/').next().unwrap_or(&path);
            match data {
                Some(data) => crate::preview::show(&this.preview_button, &data, name),
                None => this.preview_button.error_bell(),
            }
        });
    }

    /// 差分の場所に、差分の代わりの部品（画像の欄）を出す。次に差分を読むと外れる。
    fn embed_widget(&self, widget: &impl IsA<gtk::Widget>) {
        self.unembed();
        widget.set_vexpand(true);
        self.merge_holder.append(widget);
        self.right_stack.set_visible_child_name("merge");
    }

    /// マージエディタの場所に、案内（別の窓で開いている・読めない）を出す。
    fn embed_message(&self, text: &str) {
        self.unembed();
        let label = gtk::Label::new(Some(text));
        label.add_css_class("dim-label");
        label.set_wrap(true);
        label.set_vexpand(true);
        label.set_valign(gtk::Align::Center);
        self.merge_holder.append(&label);
        self.right_stack.set_visible_child_name("merge");
    }

    /// 今の worktree の `path` のマージエディタの鍵。
    fn editor_key(&self, path: &str) -> EditorKey {
        (self.repo().and_then(|r| r.paths().workdir), path.to_owned())
    }

    /// 今の worktree で、コンフリクトでなくなったファイルのマージエディタを捨てる（埋め込んでいれば外す）。
    /// ほかの worktree のものは、その worktree の status が届くまで残す。
    fn prune_editors(&self) {
        let conflicted: std::collections::HashSet<String> = self
            .all_entries
            .borrow()
            .iter()
            .filter(|e| e.kind == StatusKind::Unmerged)
            .map(|e| e.path.clone())
            .collect();
        let workdir = self.repo().and_then(|r| r.paths().workdir);
        self.editors
            .borrow_mut()
            .retain(|(w, path), _| *w != workdir || conflicted.contains(path));
        self.auto_magic_done
            .borrow_mut()
            .retain(|(w, path)| *w != workdir || conflicted.contains(path));
        let stale = self
            .embedded
            .borrow()
            .as_ref()
            .is_some_and(|e| !conflicted.contains(e.path()));
        if stale {
            self.unembed();
        }
    }

    /// Take Current File・Take Incoming File: コンフリクトのファイルを片側のファイルそのものにする。マーカーが
    /// 残っていなければ、解決した内容（rerere・ほかのエディタ）を上書きしてしまうので確かめる（macOS 版と同じ）。
    /// マーカーの残っていないコンフリクトのファイルを、まとめて解決済みにする（帯から）。保存していない Result は、
    /// 保存してから解決済みにする（Mark Resolved と同じ。黙って捨てない）。
    fn mark_without_markers(&self, paths: Vec<String>) {
        let (Some(actions), Some(repo)) = (self.actions.borrow().clone(), self.repo()) else {
            return;
        };
        let paths: Vec<String> = paths
            .into_iter()
            .filter(|path| match self.unsaved_editor(path) {
                Some(editor) => {
                    crate::merge::Editor::save_and_resolve(&editor);
                    false
                }
                None => true,
            })
            .collect();
        if paths.is_empty() {
            return;
        }
        actions.perform_work_in(repo, None, move |repo| {
            let refs: Vec<&str> = paths.iter().map(String::as_str).collect();
            repo.stage(&refs)
        });
    }

    /// 下のマージエディタか別の窓のマージエディタに、`path` の保存していない Result がある。
    fn unsaved_editor(&self, path: &str) -> Option<Rc<crate::merge::Editor>> {
        let workdir = self.repo().and_then(|r| r.paths().workdir);
        self.embedded
            .borrow()
            .clone()
            .filter(|e| e.path() == path)
            .or_else(|| crate::merge::window_editor(workdir.as_deref(), path))
            .filter(|e| e.has_unsaved_changes())
    }

    fn take_side(this: &Rc<Self>, ours: bool, title: &'static str) {
        let (Some(path), Some(actions), Some(repo)) = (
            this.selected.borrow().clone(),
            this.actions.borrow().clone(),
            this.repo(),
        ) else {
            return;
        };
        let unsaved = this.unsaved_editor(&path).is_some();
        // 片側のファイルを取る。別の窓で開いていれば閉じる（Result は捨てると確かめてある・変えていない）。
        let workdir = repo.paths().workdir;
        // 選んだときの worktree で取る（調べている間に書き込む先を替えても、ほかの worktree の同じパスの
        // ファイルを置き換えない。macOS 版は worktree ごとに `Actions` がある）。
        let take = {
            let (actions, repo) = (actions.clone(), repo.clone());
            move |path: &str| {
                crate::merge::discard_window(workdir.as_deref(), path);
                actions.perform_in(
                    repo.clone(),
                    vec![json!({ "op": "takeSide", "path": path, "ours": ours })],
                    |_| {},
                );
            }
        };
        glib::spawn_future_local(async move {
            // 保存していない Result は、片側のファイルで上書きされて失われる（git checkout --ours・--theirs と同じく
            // 作業ツリーのファイルを置き換える）。閉じるときと同じく、失うことを確かめる（macOS 版と同じ）。
            if unsaved {
                let question = if ours {
                    tr!("Take the current file without saving Result?")
                } else {
                    tr!("Take the incoming file without saving Result?")
                };
                if actions
                    .confirm_destructive(
                        &question,
                        &tr!("Your changes to Result are lost."),
                        &amonhen_model::i18n::translate(title),
                    )
                    .await
                {
                    take(&path);
                }
                return;
            }
            // 内容のコンフリクトのファイルだけが載る（消した・足したの食い違いは載らないので、確かめない）。
            let files = crate::sheets::run(&repo, json!({ "op": "conflictFiles" })).await;
            let resolved = files["info"]["files"]
                .as_array()
                .into_iter()
                .flatten()
                .any(|f| {
                    f["path"].as_str() == Some(path.as_str()) && f["markers"].as_u64() == Some(0)
                });
            if resolved
                && !actions
                    .confirm(
                        &tr!("Replace the resolved content of {path}?", path = path),
                        &tr!(
                            "No conflict markers are left, so it may already be resolved. It becomes one side’s whole file."
                        ),
                        &amonhen_model::i18n::translate(title),
                    )
                    .await
            {
                return;
            }
            take(&path);
        });
    }

    /// Mark Resolved: 残っているコンフリクトがあれば確かめてから、解決済みにする（index に入れる）。
    fn mark_resolved(this: &Rc<Self>) {
        let (Some(path), Some(actions), Some(repo)) = (
            this.selected.borrow().clone(),
            this.actions.borrow().clone(),
            this.repo(),
        ) else {
            return;
        };
        // 保存していない Result があれば、エディタの Mark Resolved と同じく保存してから解決済みにする（git が解決済みに
        // するのは作業ツリーのファイルなので、Result の変更を書いてから。残りのコンフリクトは Result で数える）。
        if let Some(editor) = this.unsaved_editor(&path) {
            crate::merge::Editor::save_and_resolve(&editor);
            return;
        }
        glib::spawn_future_local(async move {
            let (p, r) = (path.clone(), repo.clone());
            let reply: Value = gio::spawn_blocking(move || {
                let command = json!({ "op": "conflictCount", "path": p });
                serde_json::from_str(&r.run_json(&command.to_string())).unwrap_or_default()
            })
            .await
            .unwrap_or_default();
            let remaining = reply["info"]["count"].as_u64().unwrap_or(0);
            if remaining > 0
                && !actions
                    .confirm(
                        &tr!(
                            "Mark {path} as resolved with {count} conflicts left?",
                            path = path,
                            count = remaining
                        ),
                        &tr!("The conflict markers stay in the file."),
                        &tr!("Mark Resolved"),
                    )
                    .await
            {
                return;
            }
            // 数えた worktree で解決済みにする（数えている間に書き込む先を替えても、ほかの worktree の同じパスの
            // ファイルを index に入れない）。
            actions.perform_work_in(repo, None, move |repo| repo.stage(&[&path]));
        });
    }

    /// `op` を裏で行い、status を読み直す。
    fn run(
        this: &Rc<Self>,
        op: impl FnOnce(&Repository) -> amonhen_model::Result<()> + Send + 'static,
    ) {
        let Some(repo) = this.repo() else { return };
        this.message.set_visible(false);
        this.pending.set(this.pending.get() + 1);
        let weak = Rc::downgrade(this);
        let source = repo.clone();
        glib::spawn_future_local(async move {
            // 失敗しても status は読み直す（途中まで進んだかもしれない。macOS 版と同じ）。
            let result = gio::spawn_blocking(move || {
                let done = op(&repo).map_err(|e| e.to_string());
                (done, repo.load_status())
            })
            .await;
            let Some(this) = weak.upgrade() else { return };
            this.pending.set(this.pending.get() - 1);
            let Ok((done, status)) = result else { return };
            if let Ok(status) = status {
                Inner::show_from(&this, &source, status);
            }
            this.restore_checks();
            let actions = this.actions.borrow().clone();
            if let Some(actions) = actions {
                // 取り消せる操作が変わったかもしれない（見張りの知らせを待たない）。
                actions.refresh_undo();
                // 失敗はシートで（macOS 版の `run` と同じ）。
                if let Err(e) = done {
                    actions.alert(&e, "").await;
                }
            } else if let Err(e) = done {
                this.show_error(&e);
            }
        });
    }

    /// `op` を操作として行う（macOS 版の `actions.perform`）。失敗は操作の失敗の知らせに出し、読み直しと
    /// Undo の更新は操作の窓口に任せる。
    fn perform(
        this: &Rc<Self>,
        op: impl FnOnce(&Repository) -> amonhen_model::Result<()> + Send + 'static,
    ) {
        let (actions, Some(repo)) = (this.actions.borrow().clone(), this.repo()) else {
            return;
        };
        match actions {
            Some(actions) => actions.perform_work_in(repo, None, op),
            None => Inner::run(this, op),
        }
    }

    /// コミットする。できたら `then` を呼ぶ（Commit and Push の push）。
    fn commit(this: &Rc<Self>, then: Option<AfterCommit>) {
        let Some(repo) = this.repo() else { return };
        let workdir = repo.paths().workdir;
        if !this.committing.borrow_mut().start(workdir.clone()) {
            this.list.error_bell();
            return;
        }
        let message = this.composed_message();
        let amend = this.amend.is_active();
        let weak = Rc::downgrade(this);
        this.update_buttons();
        let source = repo.clone();
        // Commit and Push のシートに書く、コミットする worktree の名前（コミットしている間に替えても）。
        let worktree = this
            .list
            .root()
            .and_downcast::<gtk::Window>()
            .as_ref()
            .and_then(crate::sheets::worktree_name);
        this.message.set_visible(false);
        // hooks の出力を探すため、始めた時刻（Activity の記録と同じ UNIX 時刻のミリ秒）を覚えておく。
        let started = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |d| d.as_millis() as u64);
        this.pending.set(this.pending.get() + 1);
        glib::spawn_future_local(async move {
            // できなくても status は読み直す（hooks がファイルを直していることがある。macOS 版と同じ）。
            let result = gio::spawn_blocking(move || {
                let done = repo.commit(&message, amend).map_err(|e| e.to_string());
                (done, repo.load_status().ok())
            })
            .await;
            let Some(this) = weak.upgrade() else { return };
            this.committing.borrow_mut().finish(&workdir);
            let parent = this.list.root().and_downcast::<gtk::Window>();
            match result {
                Ok((Ok(()), status)) => {
                    // hooks（pre-commit・commit-msg など）が何か書いていれば見せる（macOS 版と同じ）。
                    let output = amonhen_model::activity::records()
                        .into_iter()
                        .rev()
                        .find(|r| {
                            r.kind == "git"
                                && r.label.starts_with("git commit")
                                && r.started >= started
                                && r.ok == Some(true)
                        })
                        .and_then(|r| r.output)
                        .filter(|o| !o.trim().is_empty());
                    if let Some(output) = output {
                        hooks_sheet(parent.as_ref(), &tr!("Committed (hooks output)"), &output);
                    }
                    if this.is_on(&source) {
                        this.aids.clear_draft();
                        this.subject.set_text("");
                        this.body.buffer().set_text("");
                        this.amend.set_active(false);
                    } else {
                        // コミットしている間にほかの worktree に替えた: その worktree の下書き（替えたときに預けた、
                        // いまコミットしたメッセージ）を消し、Amend を戻しておく。戻ったときに同じメッセージで
                        // もう一度コミットできてしまわないように。
                        this.aids.clear_draft_of(&source);
                        if let Some((amend, _)) =
                            this.worktree_states.borrow_mut().get_mut(&workdir)
                        {
                            *amend = false;
                        }
                    }
                    if let Some(status) = status {
                        Inner::show_from(&this, &source, status);
                    }
                    if let Some(then) = then {
                        then(crate::sheets::Target {
                            repo: source.clone(),
                            worktree,
                        });
                    }
                }
                // hooks で止まったときは出力が長いので、読めるシートで出す。
                Ok((Err(e), status)) => {
                    hooks_sheet(parent.as_ref(), &tr!("Couldn’t Commit"), &e);
                    if let Some(status) = status {
                        Inner::show_from(&this, &source, status);
                    }
                }
                Err(_) => {}
            }
            this.update_buttons();
            // 出したシートが描かれるまで（`--snapshot` が撮れるように）少し待ってから終えたことにする。
            let pending = this.pending.clone();
            glib::timeout_add_local_once(std::time::Duration::from_millis(300), move || {
                pending.set(pending.get() - 1);
            });
        });
    }

    /// Summary と Description をつないだメッセージ（片方だけでもよい。macOS 版と同じ）。
    fn composed_message(&self) -> String {
        let subject = self.subject.text().trim().to_owned();
        let buffer = self.body.buffer();
        let body = buffer
            .text(&buffer.start_iter(), &buffer.end_iter(), false)
            .trim()
            .to_owned();
        match (subject.is_empty(), body.is_empty()) {
            (_, true) => subject,
            (true, false) => body,
            (false, false) => format!("{subject}\n\n{body}"),
        }
    }

    /// Summary も Description も空か（書きかけのメッセージを直前のコミットのもので上書きしない）。
    fn message_is_empty(&self) -> bool {
        self.subject.text().is_empty() && self.body.buffer().char_count() == 0
    }

    /// 直前のコミットを直すとき、そのメッセージを入れておく（1 行目を Summary、空行の後を本文に）。
    /// Summary と Description のどちらかに書いてあれば入れない（macOS 版と同じ）。
    fn fill_head_message(this: &Rc<Self>) {
        let Some(repo) = this.repo() else { return };
        let source = repo.clone();
        let weak = Rc::downgrade(this);
        glib::spawn_future_local(async move {
            let reply: Value = gio::spawn_blocking(move || {
                serde_json::from_str(&repo.run_json(r#"{"op":"commitMessage","oid":"HEAD"}"#))
                    .unwrap_or_default()
            })
            .await
            .unwrap_or_default();
            let Some(this) = weak.upgrade() else { return };
            // 読む間にほかの worktree に替えていたら入れない（その worktree の HEAD のメッセージではない。戻ったら
            // 読み直す）。
            if !this.is_on(&source) || !this.message_is_empty() || !this.amend.is_active() {
                return;
            }
            let message = reply["text"].as_str().unwrap_or_default().trim();
            let (subject, body) = message.split_once('\n').unwrap_or((message, ""));
            this.aids.fill(subject.trim(), Some(body.trim()));
            this.update_buttons();
        });
    }

    /// 改行の印: 作業ツリーの形 → git に入る形。説明に、作業ツリー・git・checkout の形と変換を出す。
    fn show_line_endings(&self, le: Option<&amonhen_model::LineEndings>) {
        use amonhen_model::Eol;
        let Some(le) = le.filter(|le| le.notable()) else {
            self.line_endings.set_visible(false);
            return;
        };
        let name = |e: Eol| match e {
            Eol::Lf => "LF".to_owned(),
            Eol::Crlf => "CRLF".to_owned(),
            Eol::Mixed => tr!("Mixed"),
            Eol::None => tr!("None"),
        };
        let mut text = if le.worktree != le.index && le.index != Eol::None {
            format!("{} → {}", name(le.worktree), name(le.index))
        } else {
            name(le.worktree)
        };
        if le.warning() {
            text = format!("⚠︎ {text}");
            self.line_endings.add_css_class("warning");
            self.line_endings.remove_css_class("dim-label");
        } else {
            self.line_endings.remove_css_class("warning");
            // 気にしなくてよいときは薄い色で（macOS 版と同じ）。
            self.line_endings.add_css_class("dim-label");
        }
        self.line_endings.set_text(&text);
        let mut tip = vec![tr!(
            "Line endings: working tree {worktree}, git {git}, checkout {checkout}",
            worktree = name(le.worktree),
            git = name(le.index),
            checkout = name(le.checkout)
        )];
        if !le.rule.is_empty() {
            tip.push(tr!("Conversion: {rule}", rule = le.rule));
        }
        if le.warning() {
            tip.push(tr!(
                "The next commit or checkout may change the line endings of the whole file"
            ));
        }
        self.line_endings.set_tooltip_text(Some(&tip.join("\n")));
        self.line_endings.set_visible(true);
    }

    fn show_error(&self, e: &str) {
        self.message.set_text(e);
        self.message.set_visible(true);
    }

    fn update_buttons(&self) {
        let staged_files = staged_count(&self.all_entries.borrow());
        let staged = staged_files > 0;
        let has_message = !self.composed_message().is_empty();
        let amend = self.amend.is_active();
        // 提案を流し込んでいる間は押せない（途中の文でコミットしない）。
        let can_commit = !self.is_committing()
            && self.suggesting.borrow().is_none()
            && has_message
            && (staged || amend);
        self.commit.set_sensitive(can_commit);
        // 押せないときは、ツールチップでわけを言う（docs/ux.md の決まり。macOS 版と同じ）。
        let mut reasons = Vec::new();
        if self.is_committing() {
            reasons.push(tr!("Committing…"));
        } else {
            if !staged && !amend {
                reasons.push(tr!("No files are checked"));
            }
            if !has_message {
                reasons.push(tr!("Write a commit message"));
            }
        }
        let tooltip = if reasons.is_empty() {
            tr!("Commit the checked files (Ctrl+Return)")
        } else {
            reasons.join("\n")
        };
        self.commit.set_tooltip_text(Some(&tooltip));
        // 含めるファイルの数も出す（macOS 版と同じ）。
        let label = match (amend, staged_files) {
            (true, _) => "Amend Commit".to_owned(),
            (false, 0) => "Commit".to_owned(),
            (false, 1) => "Commit 1 File".to_owned(),
            (false, n) => format!("Commit {n} Files"),
        };
        self.commit.set_label(&label);
        // Commit メニューの Commit・Commit and Push・Stage All も、押せるときだけ（macOS 版と同じ）。
        if let Some(actions) = self.actions.borrow().as_ref() {
            let can_stage_all = self
                .all_entries
                .borrow()
                .iter()
                .any(|e| e.kind != StatusKind::Unmerged && e.is_unstaged());
            actions.update_facts(|f| {
                f.can_commit = can_commit;
                f.can_stage_all = can_stage_all;
            });
        }
        // 件名の文字数（空なら出さない）。提案している間は「提案しています…」。
        let suggesting = self.suggesting.borrow().is_some();
        let length = if suggesting {
            0
        } else {
            self.subject.text().chars().count()
        };
        let color = if length > 72 {
            Some("#e66100")
        } else if length > 50 {
            Some("#c49000")
        } else {
            None
        };
        match (length, color) {
            (0, _) => self.summary_count.set_text(""),
            (n, Some(c)) => self
                .summary_count
                .set_markup(&format!("<span foreground=\"{c}\">{n}</span>")),
            (n, None) => self
                .summary_count
                .set_markup(&format!("<span alpha=\"45%\">{n}</span>")),
        }
        if suggesting {
            self.summary_count.set_markup(&format!(
                "<span alpha=\"60%\">{}</span>",
                glib::markup_escape_text(&tr!("Suggesting…"))
            ));
        }

        let current = self.current.borrow();
        let working = current.as_ref().and_then(|c| c.0.as_ref());
        let conflict = current.is_some() && working.is_none();
        let (selected_staged, selected) = self.diff.selected_staged();
        let staged_side = working.is_some_and(|w| w.staged);
        // 1 本の差分: 選んだ行がすべて含まれていれば Unstage、そうでなければ Stage。片側だけの差分では側で決まる。
        let unstage = if working.is_some_and(|w| w.combined.is_some()) {
            selected > 0 && selected_staged == selected
        } else {
            staged_side
        };
        // 選んだファイルがなければ、ファイルの操作は出さない（macOS 版と同じ）。
        let chosen = self.selected.borrow().is_some();
        // 「選んでから」の形では、選んだ行の操作は hunk の見出しの行と Space・右クリックで（帯のボタンは出さない）。
        let select_style = !crate::settings::line_stage_bar();
        let selected = if select_style { 0 } else { selected };
        self.lines.set_visible(!conflict && chosen && !select_style);
        self.lines.set_label(if unstage {
            "Unstage Lines"
        } else {
            "Stage Lines"
        });
        // 空白を無視した差分の行は中身をそのまま表していないので、行ごとには stage・破棄しない（macOS 版と同じ）。
        let exact = self.exact();
        let ignored = tr!("Can’t stage or discard lines while whitespace is ignored");
        // プレビュー・画像を出している間は、テキストの見せ方のボタンを出さない（macOS 版と同じ）。
        let panel = self.embedded.borrow().is_none()
            && self.right_stack.visible_child_name().as_deref() == Some("merge");
        self.whitespace
            .widget()
            .set_visible(!conflict && chosen && !panel);
        self.wrap.set_visible(!conflict && chosen && !panel);
        let open_file = if self.all_files.is_active() {
            self.tree_open.borrow().is_some()
        } else {
            chosen
        };
        self.preview_button.set_visible(!conflict && open_file);
        self.lines.set_sensitive(selected > 0 && exact);
        let lines_tip = if !exact {
            Some(ignored.clone())
        } else {
            working
                .is_some_and(|w| w.combined.is_some())
                .then(|| tr!("Include or exclude the selected lines in the next commit (Space)"))
        };
        self.lines.set_tooltip_text(lines_tip.as_deref());
        // stage 済みの側では捨てない。選んだ行がなければファイルを捨てる。
        self.discard
            .set_visible(!conflict && chosen && !staged_side);
        self.discard.set_label(if selected > 0 {
            "Discard Lines"
        } else {
            "Discard File"
        });
        self.discard.set_tooltip_text(Some(&if selected > 0 && !exact {
            ignored
        } else if selected > 0 {
            tr!(
                "Discard the selected lines’ changes from the working tree (included lines are excluded first)"
            )
        } else {
            tr!(
                "Discard the working tree changes and return to the content of the next commit (the index)"
            )
        }));
        self.discard.set_sensitive(
            working.is_some_and(|w| !w.staged && w.entry.is_unstaged())
                && selected_staged == 0
                && (selected == 0 || exact),
        );
    }
}

/// プレビューを描けなかったときに、代わりにテキストで見せる。
type Fallback = Box<dyn FnOnce(&Rc<Inner>)>;

/// コミットの入力とファイルの一覧の間の仕切りの位置（上の段の高さ）を覚える設定の鍵。
const MESSAGE_HEIGHT: &str = "workingCopyMessageHeight";
/// コミットの入力を件名の 1 行に畳んでいるか（macOS 版と同じキー）。
const COMMIT_COLLAPSED: &str = "workingCopyCommitCollapsed";
/// 一覧を Staged・Unstaged の節に分けるか（macOS 版と同じキー）。
const SECTIONS: &str = "workingCopySections";

/// 仕切りを覚えた位置に置き、動かしたら覚える（ドラッグの間は書かず、止まってから）。覚えた位置がなければ、
/// メッセージの欄を最小より少し広めに（macOS 版と同じく 60 pt ほど。Description が 150 ほどの高さになる）。
/// コミットの入力を件名の 1 行に畳む（覚える）。畳むと本文とボタンの行を隠し、件名の文字数・Commit を件名の行に
/// 移す。仕切りは件名の行の高さまで上げ、開いたら覚えた高さに戻す（macOS 版と同じ）。
#[derive(Clone)]
struct CommitCollapse {
    button: gtk::Button,
    subject_row: gtk::Box,
    commit_row: gtk::Box,
    body_box: gtk::Overlay,
    summary_count: gtk::Label,
    /// ボタンの行で、件名の文字数のすぐ前の部品（戻すときの場所）。
    after_count: gtk::Button,
    commit_group: gtk::Box,
    split: gtk::Paned,
    collapsed: Rc<Cell<bool>>,
}

impl CommitCollapse {
    fn toggle(&self) {
        self.collapsed.set(!self.collapsed.get());
        crate::settings::set_bool(COMMIT_COLLAPSED, self.collapsed.get());
        self.apply();
    }

    fn apply(&self) {
        let collapsed = self.collapsed.get();
        let in_subject =
            self.summary_count.parent().as_ref() == Some(self.subject_row.upcast_ref());
        if collapsed && !in_subject {
            self.commit_row.remove(&self.summary_count);
            self.commit_row.remove(&self.commit_group);
            self.summary_count.set_hexpand(false);
            self.subject_row.append(&self.summary_count);
            self.subject_row.append(&self.commit_group);
        } else if !collapsed && in_subject {
            self.subject_row.remove(&self.summary_count);
            self.subject_row.remove(&self.commit_group);
            self.summary_count.set_hexpand(true);
            self.commit_row
                .insert_child_after(&self.summary_count, Some(&self.after_count));
            self.commit_row.append(&self.commit_group);
        }
        self.body_box.set_visible(!collapsed);
        self.commit_row.set_visible(!collapsed);
        self.button.set_icon_name(if collapsed {
            "pan-end-symbolic"
        } else {
            "pan-down-symbolic"
        });
        self.button.set_tooltip_text(Some(&if collapsed {
            tr!("Show the description and the commit options")
        } else {
            tr!("Collapse to the summary line")
        }));
        if collapsed {
            // 件名の行の高さまで上げる（縮められない分は Paned が止める）。
            self.split.set_position(0);
        } else if let Some(height) =
            crate::settings::string(MESSAGE_HEIGHT).and_then(|s| s.parse::<i32>().ok())
        {
            self.split.set_position(height);
        }
    }
}

fn remember_message_height(paned: &gtk::Paned, collapsed: Rc<Cell<bool>>) {
    let placing = Rc::new(Cell::new(false));
    if collapsed.get() {
        // 畳んでいれば、`CommitCollapse::apply` が置く。
    } else if let Some(height) =
        crate::settings::string(MESSAGE_HEIGHT).and_then(|s| s.parse().ok())
    {
        paned.set_position(height);
    } else {
        let placing = placing.clone();
        let handler: Rc<RefCell<Option<glib::SignalHandlerId>>> = Rc::default();
        let h = handler.clone();
        let id = paned.connect_map(move |paned| {
            if let Some(id) = h.borrow_mut().take() {
                paned.disconnect(id);
            }
            let Some(top) = paned.start_child() else {
                return;
            };
            let minimum = top.measure(gtk::Orientation::Vertical, paned.width()).0;
            placing.set(true);
            paned.set_position(minimum + 72);
            placing.set(false);
        });
        handler.replace(Some(id));
    }
    let pending: Rc<RefCell<Option<glib::SourceId>>> = Rc::default();
    paned.connect_position_notify(move |paned| {
        // 自分で置いたとき・まだ大きさが決まっていないとき・畳んでいるときは覚えない。
        if !paned.is_mapped() || placing.get() || collapsed.get() {
            return;
        }
        if let Some(id) = pending.borrow_mut().take() {
            id.remove();
        }
        let (weak, slot) = (paned.downgrade(), pending.clone());
        let id = glib::timeout_add_local_once(std::time::Duration::from_millis(400), move || {
            slot.borrow_mut().take();
            if let Some(paned) = weak.upgrade() {
                crate::settings::set_string(MESSAGE_HEIGHT, &paned.position().to_string());
            }
        });
        pending.borrow_mut().replace(id);
    });
}

/// hooks の出力（git が標準エラーに書いたもの）を等幅の字体で読めるシート（macOS 版の `HookOutputSheet`）。
fn hooks_sheet(parent: Option<&gtk::Window>, title: &str, text: &str) {
    let sheet = crate::sheets::Sheet::unnamed(parent, title, "");
    let view = gtk::TextView::builder()
        .editable(false)
        .cursor_visible(false)
        .monospace(true)
        .wrap_mode(gtk::WrapMode::WordChar)
        .top_margin(6)
        .bottom_margin(6)
        .left_margin(6)
        .right_margin(6)
        .build();
    view.buffer().set_text(text.trim_end());
    let scrolled = gtk::ScrolledWindow::builder()
        .child(&view)
        .min_content_width(560)
        .min_content_height(260)
        .has_frame(true)
        .build();
    sheet.add(&scrolled);
    sheet.button(
        "OK",
        crate::sheets::Response::Ok,
        Some(crate::sheets::Style::Suggested),
    );
    glib::spawn_future_local(sheet.run());
}

/// 本文の欄に重ねる、72 桁の目安の縦線（`body` の字の「0」の幅から位置を決める）。
fn body_guide(body: &gtk::TextView) -> gtk::DrawingArea {
    let guide = gtk::DrawingArea::new();
    guide.set_can_target(false);
    let weak = body.downgrade();
    guide.set_draw_func(move |area, cr, _, height| {
        let Some(body) = weak.upgrade() else { return };
        let zero = body.create_pango_layout(Some("0")).pixel_size().0 as f64;
        // 欄の枠（1 px）と左の余白の後ろから数える。
        let x = 1.0 + body.left_margin() as f64 + zero * 72.0;
        if x >= area.width() as f64 - 2.0 {
            return;
        }
        let fg = area.color();
        cr.set_source_rgba(fg.red() as f64, fg.green() as f64, fg.blue() as f64, 0.15);
        cr.rectangle(x.round(), 1.0, 1.0, height as f64 - 2.0);
        let _ = cr.fill();
    });
    guide
}

/// 本文が空のときの薄い文（TextView には placeholder がないので、上に重ねる。macOS 版と同じ文）。
fn body_placeholder(body: &gtk::TextView) -> gtk::Label {
    let label = gtk::Label::new(Some(&tr!("Description (optional)")));
    label.add_css_class("dim-label");
    label.add_css_class("monospace");
    label.set_can_target(false);
    label.set_halign(gtk::Align::Start);
    label.set_valign(gtk::Align::Start);
    // 本文の 1 文字目の位置（欄の枠 1 px と余白）。
    label.set_margin_start(1 + body.left_margin());
    label.set_margin_top(1 + body.top_margin());
    let buffer = body.buffer();
    label.set_visible(buffer.char_count() == 0);
    let weak = label.downgrade();
    buffer.connect_changed(move |b| {
        if let Some(label) = weak.upgrade() {
            label.set_visible(b.char_count() == 0);
        }
    });
    label
}

/// すべてのチェックの状態（含めている, 一部, 押せる）。一覧に出しているファイルのうちコンフリクト以外を見る。
/// コンフリクトのファイルは index では stage 済みに見えるが、含めることも外すこともできない（macOS 版と同じ）。
fn all_check(entries: &[StatusEntry]) -> (bool, bool, bool) {
    let candidates: Vec<&StatusEntry> = entries
        .iter()
        .filter(|e| e.kind != StatusKind::Unmerged)
        .collect();
    let on = candidates
        .iter()
        .filter(|e| e.is_staged() && !e.is_unstaged())
        .count();
    let off = candidates.iter().filter(|e| !e.is_staged()).count();
    let mixed = on != candidates.len() && off != candidates.len();
    (
        !candidates.is_empty() && on == candidates.len(),
        mixed,
        !candidates.is_empty(),
    )
}

/// 一覧のチェックの説明（含めている・一部の行だけ・含めていない。macOS 版と同じ）。
fn check_tip(on: bool, mixed: bool) -> String {
    if on {
        tr!("Included in the next commit (click to exclude)")
    } else if mixed {
        tr!("Only some lines are included (click to include all)")
    } else {
        tr!("Not included in the next commit (click to include)")
    }
}

/// 一覧の行の行数（+ 追加 − 削除）を入れ直す（0 の側は出さない。なければ隠す）。
fn fill_counts(counts: &gtk::Box, stats: Option<LineCounts>) {
    while let Some(child) = counts.first_child() {
        counts.remove(&child);
    }
    // 行数のないファイル（バイナリ）は薄く「bin」（macOS 版と同じ）。まだ読めていなければ何も出さない。
    if stats == Some((None, None)) {
        let l = gtk::Label::new(Some("bin"));
        l.add_css_class("caption");
        l.add_css_class("dim-label");
        counts.append(&l);
    }
    let (added, removed) = stats.unwrap_or((None, None));
    for (n, mark, css) in [(added, "+", "success"), (removed, "−", "error")] {
        if let Some(n) = n.filter(|&n| n > 0) {
            let l = gtk::Label::new(Some(&format!("{mark}{n}")));
            l.add_css_class("caption");
            l.add_css_class("numeric");
            l.add_css_class(css);
            counts.append(&l);
        }
    }
    counts.set_visible(counts.first_child().is_some());
}

/// 次のコミットに含めるファイルの数（コンフリクトのファイルは index では stage 済みに見えるので除く）。
fn staged_count(entries: &[StatusEntry]) -> usize {
    entries
        .iter()
        .filter(|e| e.is_staged() && e.kind != StatusKind::Unmerged)
        .count()
}

/// 一覧に出す状態の文字と、その色の CSS のクラス（macOS 版と同じ）。作業ツリーの側を優先し、作業ツリーに変更が
/// なければ index の側。untracked は U（緑）、コンフリクトは ⚠（赤）。
fn state_letter(entry: &StatusEntry) -> (String, &'static str) {
    if entry.kind == StatusKind::Unmerged {
        return ("⚠".to_owned(), "error");
    }
    let state = if entry.worktree != b'.' {
        entry.worktree
    } else {
        entry.index
    };
    match state {
        b'?' => ("U".to_owned(), "success"),
        b'A' => ("A".to_owned(), "success"),
        b'D' => ("D".to_owned(), "error"),
        b'R' => ("R".to_owned(), "accent"),
        c => ((c as char).to_string(), "warning"),
    }
}

/// 木の行（ディレクトリかファイル）。
enum TreeItem {
    Dir {
        name: String,
        path: String,
        depth: usize,
        check: DirCheck,
    },
    File {
        index: usize,
        depth: usize,
    },
}

impl TreeItem {
    fn depth(&self) -> usize {
        match self {
            TreeItem::Dir { depth, .. } | TreeItem::File { depth, .. } => *depth,
        }
    }
}

/// ディレクトリのチェックの元: 中の（コンフリクト以外の）ファイルの数、すべて含めている数、一部でも含めている数。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
struct DirCheck {
    files: usize,
    fully: usize,
    some: usize,
}

impl DirCheck {
    fn add(&mut self, other: DirCheck) {
        self.files += other.files;
        self.fully += other.fully;
        self.some += other.some;
    }

    fn all(self) -> bool {
        self.files > 0 && self.fully == self.files
    }

    fn mixed(self) -> bool {
        self.some > 0 && !self.all()
    }
}

/// 一覧の 1 行の中身（同じなら部品を入れ直さない）。
#[derive(Clone, Debug, PartialEq, Eq)]
enum Row {
    File {
        entry: StatusEntry,
        layout: Layout,
        depth: usize,
        /// 節分けの一覧で、どの節の行か（Mixed とコンフリクトは None）。一部だけ stage したファイルは両方の節に出る。
        section: Option<Side>,
    },
    /// 節分けの一覧の節の見出し（None は Unmerged）と、中のファイルの数。
    Section { side: Option<Side>, count: usize },
    /// 木のディレクトリ（`name` は出す名前、`path` はパス。子が 1 つのディレクトリはつないだもの）。
    Dir {
        name: String,
        path: String,
        depth: usize,
        collapsed: bool,
        check: DirCheck,
    },
}

/// 作り直しをまたいで同じ行を探すための鍵（ファイルかディレクトリかと、そのパス）。
#[derive(Clone, Debug, PartialEq, Eq)]
enum RowKey {
    File(String, Option<Side>),
    Section(Option<Side>),
    Dir(String),
}

/// 作り直した一覧 `rows` で、前に選んでいた行 `kept` に当たる行（なくなったものは除く）。節分けでは行の鍵に節が
/// 入るので、すべて stage した・外したファイルは同じ鍵の行がない: そのときは別の節の同じパスの行を選ぶ（macOS 版は
/// パスで選び直すので、別の節に移っても選んだまま）。
fn rows_to_reselect(kept: &[RowKey], rows: &[Row]) -> Vec<usize> {
    let keys: Vec<RowKey> = rows.iter().map(Row::key).collect();
    (0..keys.len())
        .filter(|&i| {
            kept.contains(&keys[i])
                || matches!(&keys[i], RowKey::File(path, _) if kept.iter().any(|k| {
                    matches!(k, RowKey::File(p, _) if p == path) && !keys.contains(k)
                }))
        })
        .collect()
}

/// 選んでいる行 `picked` のうち、差分に出していたファイル `shown` のほかの行。変えていないファイルを開いていた
/// （`shown` がない）なら、最初に選んでいたファイルのほかの行。
fn rows_to_leave(picked: &[(usize, RowKey)], shown: Option<&str>) -> Vec<usize> {
    let file = |key: &RowKey| match key {
        RowKey::File(path, _) => Some(path.clone()),
        _ => None,
    };
    let shown = shown
        .map(str::to_owned)
        .or_else(|| picked.iter().find_map(|(_, key)| file(key)));
    picked
        .iter()
        .filter(|(_, key)| file(key) != shown || shown.is_none())
        .map(|(row, _)| *row)
        .collect()
}

/// 読み直した後に選び直す、パス `path` の行の節の好み: 見る側 `side` の節。All なら前に選んでいた行 `kept` の
/// うち同じパスの節（読み直しで選んだ行を別の節へ動かさない）。macOS 版の `WorkingCopyReselect.preferredSection`。
fn reselect_section(side: Side, path: &str, kept: &[RowKey]) -> Option<Side> {
    if side != Side::All {
        return Some(side);
    }
    kept.iter().find_map(|k| match k {
        RowKey::File(p, section) if p == path => *section,
        _ => None,
    })
}

/// 読み直した後の見る側。読み直しは利用者が行を押したのではないので、All なら替えない。Unstaged・Staged なら、
/// 選び直した行の節 `reselected`（前の行が同じ節に残っていれば同じ側、なくなってもう一方の節へ移っていればその
/// 側。節分けでなければ None で替えない）。macOS 版の `WorkingCopyReselect.side`。
fn side_after_reload(side: Side, reselected: Option<Side>) -> Side {
    if side == Side::All {
        side
    } else {
        reselected.unwrap_or(side)
    }
}

/// 前に選んでいた行 `kept` に、パスが `path` のファイルの行があったか（どの節の行でも）。
fn kept_file(kept: &[RowKey], path: &str) -> bool {
    kept.iter()
        .any(|k| matches!(k, RowKey::File(p, _) if p == path))
}

impl Row {
    fn key(&self) -> RowKey {
        match self {
            Row::File { entry, section, .. } => RowKey::File(entry.path.clone(), *section),
            Row::Dir { path, .. } => RowKey::Dir(path.clone()),
            Row::Section { side, .. } => RowKey::Section(*side),
        }
    }

    /// 同じファイル・ディレクトリの行か（状態・チェック・畳んだかは問わない）。
    fn same_place(&self, other: &Row) -> bool {
        match (self, other) {
            (
                Row::File {
                    entry: a,
                    depth: x,
                    section: p,
                    ..
                },
                Row::File {
                    entry: b,
                    depth: y,
                    section: q,
                    ..
                },
            ) => a.path == b.path && x == y && p == q,
            (Row::Section { side: a, .. }, Row::Section { side: b, .. }) => a == b,
            (
                Row::Dir {
                    path: a, depth: x, ..
                },
                Row::Dir {
                    path: b, depth: y, ..
                },
            ) => a == b && x == y,
            _ => false,
        }
    }

    /// 木の深さと、ディレクトリの行ならそのパス（← で親に移る・畳むのに使う）。
    fn tree_place(&self) -> (usize, Option<String>) {
        match self {
            Row::File { depth, .. } => (*depth, None),
            Row::Dir { depth, path, .. } => (*depth, Some(path.clone())),
            Row::Section { .. } => (0, None),
        }
    }
}

/// 一覧の行と、行ごとの `entries` の番号（ディレクトリの行は None）。木では畳んだディレクトリの中を飛ばす。
fn list_rows(
    entries: &[StatusEntry],
    layout: Layout,
    collapsed: &std::collections::HashSet<String>,
) -> (Vec<Row>, Vec<Option<usize>>) {
    let mut rows = Vec::new();
    let mut row_entries = Vec::new();
    if layout != Layout::Tree {
        for (i, entry) in entries.iter().enumerate() {
            rows.push(Row::File {
                entry: entry.clone(),
                layout,
                depth: 0,
                section: None,
            });
            row_entries.push(Some(i));
        }
        return (rows, row_entries);
    }
    let mut folded_at: Option<usize> = None;
    for item in tree(entries) {
        let depth = item.depth();
        if folded_at.is_some_and(|d| depth > d) {
            continue;
        }
        folded_at = None;
        match item {
            TreeItem::Dir {
                name,
                path,
                depth,
                check,
            } => {
                let folded = collapsed.contains(&path);
                if folded {
                    folded_at = Some(depth);
                }
                rows.push(Row::Dir {
                    name,
                    path,
                    depth,
                    collapsed: folded,
                    check,
                });
                row_entries.push(None);
            }
            TreeItem::File { index, depth } => {
                rows.push(Row::File {
                    entry: entries[index].clone(),
                    layout,
                    depth,
                    section: None,
                });
                row_entries.push(Some(index));
            }
        }
    }
    (rows, row_entries)
}

/// 節分けの一覧の行（git status の節: Unmerged があれば、Staged、Unstaged）。`sections[i]` は `entries[i]` の節。
/// 節ごとに `list_rows` で並べ、見出しの行を前に置く。行ごとの番号は `entries` の番号。
fn section_rows(
    entries: &[StatusEntry],
    sections: &[Option<Side>],
    layout: Layout,
    collapsed: &std::collections::HashSet<String>,
) -> (Vec<Row>, Vec<Option<usize>>) {
    let mut rows = Vec::new();
    let mut row_entries = Vec::new();
    for side in [None, Some(Side::Staged), Some(Side::Unstaged)] {
        let picked: Vec<usize> = (0..entries.len())
            .filter(|&i| sections[i] == side)
            .collect();
        if side.is_none() && picked.is_empty() {
            continue;
        }
        rows.push(Row::Section {
            side,
            count: picked.len(),
        });
        row_entries.push(None);
        let part: Vec<StatusEntry> = picked.iter().map(|&i| entries[i].clone()).collect();
        let (part_rows, part_entries) = list_rows(&part, layout, collapsed);
        for (mut row, index) in part_rows.into_iter().zip(part_entries) {
            if let Row::File { section, .. } = &mut row {
                *section = side;
            }
            rows.push(row);
            row_entries.push(index.map(|i| picked[i]));
        }
    }
    (rows, row_entries)
}

/// `old` を `new` にするのに入れ替える所: 前後の同じ所を除いた `(始め, old の終わり, new の終わり)`。
fn changed_span<T: PartialEq>(old: &[T], new: &[T]) -> (usize, usize, usize) {
    let start = old.iter().zip(new).take_while(|(a, b)| a == b).count();
    let tail = old[start..]
        .iter()
        .rev()
        .zip(new[start..].iter().rev())
        .take_while(|(a, b)| a == b)
        .count();
    (start, old.len() - tail, new.len() - tail)
}

/// `path` がディレクトリ `dir` の中か。
fn in_dir(path: &str, dir: &str) -> bool {
    path.strip_prefix(dir)
        .is_some_and(|rest| rest.starts_with('/'))
}

/// 行の変更を捨てるボタンを出す・隠す。隠している間は幅も取らず、行数が右端に寄る（出すと行数が左へずれる。
/// macOS 版と同じ）。
fn reveal_discard(discard: &gtk::Button, shown: bool) {
    discard.set_visible(shown);
}

/// ファイルをディレクトリの木の順に並べる（macOS 版と同じく、ファイルを持たず子が 1 つだけのディレクトリは
/// 名前をつないで 1 段にする。ディレクトリはファイルより先、どちらも名前の順）。
fn tree(entries: &[StatusEntry]) -> Vec<TreeItem> {
    #[derive(Default)]
    struct Dir {
        dirs: std::collections::BTreeMap<String, Dir>,
        files: Vec<usize>,
    }
    let mut root = Dir::default();
    for (i, e) in entries.iter().enumerate() {
        let mut dir = &mut root;
        let parts: Vec<&str> = e.path.split('/').collect();
        for part in &parts[..parts.len() - 1] {
            dir = dir.dirs.entry((*part).to_owned()).or_default();
        }
        dir.files.push(i);
    }
    /// `dir` の行を `out` に足し、中のファイルのチェックの元を返す（ファイルは 1 回ずつしか見ない）。
    fn walk(
        dir: &Dir,
        prefix: &str,
        depth: usize,
        entries: &[StatusEntry],
        out: &mut Vec<TreeItem>,
    ) -> DirCheck {
        let mut total = DirCheck::default();
        for (name, child) in &dir.dirs {
            // 子が 1 つのディレクトリだけなら、名前をつなぐ。
            let (mut name, mut child) = (name.clone(), child);
            while child.files.is_empty() && child.dirs.len() == 1 {
                let (n, c) = child.dirs.iter().next().expect("one");
                name = format!("{name}/{n}");
                child = c;
            }
            let path = if prefix.is_empty() {
                name.clone()
            } else {
                format!("{prefix}/{name}")
            };
            let at = out.len();
            out.push(TreeItem::Dir {
                name,
                path: path.clone(),
                depth,
                check: DirCheck::default(),
            });
            let inside = walk(child, &path, depth + 1, entries, out);
            if let TreeItem::Dir { check, .. } = &mut out[at] {
                *check = inside;
            }
            total.add(inside);
        }
        let mut files = dir.files.clone();
        // コンフリクトを先に（macOS 版と同じ）。
        files.sort_by_key(|&i| (entries[i].kind != StatusKind::Unmerged, &entries[i].path));
        for index in files {
            let e = &entries[index];
            if e.kind != StatusKind::Unmerged {
                total.add(DirCheck {
                    files: 1,
                    fully: usize::from(e.is_staged() && !e.is_unstaged()),
                    some: usize::from(e.is_staged()),
                });
            }
            out.push(TreeItem::File { index, depth });
        }
        total
    }
    let mut out = Vec::new();
    walk(&root, "", 0, entries, &mut out);
    out
}

/// HEAD のコミット（まだコミットがなければ None）。
/// origin（なければ最初の remote）が GitHub なら、そのページ（整形した Markdown の #123・@user のリンク先）。
/// 裏のスレッドで呼ぶ。
fn github_of(repo: &Repository) -> Option<String> {
    let reply: Value = serde_json::from_str(&repo.run_json(r#"{"op":"remotes"}"#)).ok()?;
    let remotes = reply["info"]["remotes"].as_array()?;
    let remote = remotes
        .iter()
        .find(|r| r["name"] == "origin")
        .or_else(|| remotes.first())?;
    let url = remote["fetchUrl"].as_str()?;
    crate::github::GitHubRepository::parse(url).map(|g| g.web_url())
}

fn head_of(repo: &Repository) -> Option<Oid> {
    serde_json::from_str::<Value>(&repo.run_json(r#"{"op":"resolveCommit","rev":"HEAD"}"#))
        .ok()
        .and_then(|v| v["text"].as_str().and_then(Oid::from_hex))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn adds_an_ignore_pattern_once() {
        assert_eq!(with_ignore_pattern("", "a.log").as_deref(), Some("a.log\n"));
        assert_eq!(
            with_ignore_pattern("build/", "a.log").as_deref(),
            Some("build/\na.log\n")
        );
        assert_eq!(with_ignore_pattern("build/\n a.log \n", "a.log"), None);
    }

    fn entry(kind: StatusKind, path: &str, index: u8, worktree: u8) -> StatusEntry {
        StatusEntry {
            kind,
            path: path.to_owned(),
            orig_path: None,
            index,
            worktree,
            head_id: None,
            index_id: None,
            index_mode: 0,
            submodule: false,
        }
    }

    /// 木のディレクトリのチェックは、中の（コンフリクト以外の）ファイルを数える。子が 1 つのディレクトリは
    /// つなぎ、ディレクトリはファイルより先、コンフリクトはほかのファイルより先。
    #[test]
    fn tree_counts_files_inside_each_directory() {
        let entries = [
            entry(StatusKind::Changed, "src/a.rs", b'M', b'.'),
            entry(StatusKind::Changed, "src/b.rs", b'M', b'M'),
            entry(StatusKind::Unmerged, "src/c.rs", b'U', b'U'),
            entry(StatusKind::Changed, "src/deep/x/y.rs", b'.', b'M'),
            entry(StatusKind::Changed, "top.txt", b'M', b'.'),
        ];
        let items = tree(&entries);
        let shape: Vec<String> = items
            .iter()
            .map(|item| match item {
                TreeItem::Dir {
                    path, depth, check, ..
                } => format!(
                    "{depth} {path}/ {}:{}:{}",
                    check.files, check.fully, check.some
                ),
                TreeItem::File { index, depth } => format!("{depth} {}", entries[*index].path),
            })
            .collect();
        assert_eq!(
            shape,
            [
                "0 src/ 3:1:2",
                "1 src/deep/x/ 1:0:0",
                "2 src/deep/x/y.rs",
                "1 src/c.rs",
                "1 src/a.rs",
                "1 src/b.rs",
                "0 top.txt",
            ]
        );
        let TreeItem::Dir { check, .. } = &items[0] else {
            panic!("dir")
        };
        assert!(check.mixed() && !check.all());
    }

    /// 木の行: 畳んだディレクトリの中は飛ばし、行ごとのファイルの番号はディレクトリの行で None。
    #[test]
    fn list_rows_skip_folded_directories() {
        let entries = [
            entry(StatusKind::Changed, "a/x.rs", b'M', b'.'),
            entry(StatusKind::Changed, "a/b/y.rs", b'.', b'M'),
            entry(StatusKind::Changed, "a/b/z.rs", b'.', b'M'),
            entry(StatusKind::Changed, "top.txt", b'M', b'.'),
        ];
        let shape = |rows: &[Row]| -> Vec<String> {
            rows.iter()
                .map(|r| match r {
                    Row::Dir {
                        path, collapsed, ..
                    } => format!("{path}/{}", if *collapsed { " ▸" } else { "" }),
                    Row::File { entry, depth, .. } => format!("{depth} {}", entry.path),
                    Row::Section { .. } => String::new(),
                })
                .collect()
        };
        let none = std::collections::HashSet::new();
        let (rows, indices) = list_rows(&entries, Layout::Tree, &none);
        assert_eq!(
            shape(&rows),
            [
                "a/",
                "a/b/",
                "2 a/b/y.rs",
                "2 a/b/z.rs",
                "1 a/x.rs",
                "0 top.txt"
            ]
        );
        assert_eq!(indices, [None, None, Some(1), Some(2), Some(0), Some(3)]);
        let folded: std::collections::HashSet<String> = ["a/b".to_owned()].into();
        let (rows, indices) = list_rows(&entries, Layout::Tree, &folded);
        assert_eq!(shape(&rows), ["a/", "a/b/ ▸", "1 a/x.rs", "0 top.txt"]);
        assert_eq!(indices, [None, None, Some(0), Some(3)]);
        // 一覧と Flat はファイルだけを並びのまま。
        let (rows, indices) = list_rows(&entries, Layout::Flat, &folded);
        assert_eq!(rows.len(), 4);
        assert_eq!(indices, [Some(0), Some(1), Some(2), Some(3)]);
    }

    /// 入れ替える所は、前後の同じ所を除いた真ん中だけ。
    #[test]
    fn changed_span_keeps_common_ends() {
        assert_eq!(changed_span(&[1, 2, 3], &[1, 2, 3]), (3, 3, 3));
        assert_eq!(changed_span(&[1, 2, 3], &[1, 9, 3]), (1, 2, 2));
        assert_eq!(changed_span(&[1, 2, 3], &[1, 3]), (1, 2, 1));
        assert_eq!(changed_span(&[1, 3], &[1, 2, 3]), (1, 1, 2));
        assert_eq!(changed_span::<i32>(&[], &[1, 2]), (0, 0, 2));
        assert_eq!(changed_span(&[1, 2], &[]), (0, 2, 0));
        // 同じ値が続いても、前と後ろで重ならない。
        assert_eq!(changed_span(&[1, 1], &[1, 1, 1]), (2, 2, 3));
    }

    /// 読み直した後は、選んでいたファイル・ディレクトリのうち一覧に残ったものをすべて選び直す。
    #[test]
    fn reselects_every_row_still_listed() {
        let a = entry(StatusKind::Changed, "src/a.rs", b'.', b'M');
        let b = entry(StatusKind::Changed, "src/b.rs", b'.', b'M');
        let c = entry(StatusKind::Changed, "z.txt", b'.', b'M');
        let none = std::collections::HashSet::new();
        let kept = vec![
            RowKey::File("src/a.rs".into(), None),
            RowKey::File("z.txt".into(), None),
            RowKey::Dir("src".into()),
        ];
        // 一覧: a・b・z。a と z を選んでいた。
        let (rows, _) = list_rows(&[a.clone(), b.clone(), c.clone()], Layout::List, &none);
        assert_eq!(rows_to_reselect(&kept, &rows), vec![0, 2]);
        // a がなくなった: z だけ残る（行の番号は新しい一覧で）。
        let (rows, _) = list_rows(&[b.clone(), c.clone()], Layout::List, &none);
        assert_eq!(rows_to_reselect(&kept, &rows), vec![1]);
        // 木: src/・a・b・z。ディレクトリの行も選び直す。
        let (rows, _) = list_rows(&[a, b, c], Layout::Tree, &none);
        assert_eq!(rows_to_reselect(&kept, &rows), vec![0, 1, 3]);
    }

    /// すべてのファイルから戻ると、差分に出していたファイルの行だけを選んだままにする。
    #[test]
    fn leaves_the_rows_of_other_files() {
        let picked = vec![
            (0, RowKey::Dir("src".into())),
            (1, RowKey::File("a".into(), Some(Side::Staged))),
            (3, RowKey::File("b".into(), None)),
            (5, RowKey::File("a".into(), Some(Side::Unstaged))),
        ];
        assert_eq!(rows_to_leave(&picked, Some("a")), vec![0, 3]);
        // 一覧で選んでいないファイルを開いていた: どれも外す。
        assert_eq!(rows_to_leave(&picked, Some("c")), vec![0, 1, 3, 5]);
        // 変えていないファイルを開いていた: 最初に選んでいたファイルだけ。
        assert_eq!(rows_to_leave(&picked, None), vec![0, 3]);
        assert_eq!(rows_to_leave(&[], None), Vec::<usize>::new());
    }

    /// 節分けでは、stage して別の節へ移ったファイルも選び直す（パスで選び直す。macOS 版と同じ）。
    #[test]
    fn reselects_files_moved_to_another_section() {
        let none = std::collections::HashSet::new();
        let kept = vec![
            RowKey::File("a".into(), Some(Side::Unstaged)),
            RowKey::File("b".into(), Some(Side::Unstaged)),
        ];
        // a を stage した: Staged の節に a、Unstaged の節に b。
        let a = entry(StatusKind::Changed, "a", b'M', b'.');
        let b = entry(StatusKind::Changed, "b", b'.', b'M');
        let (rows, _) = section_rows(
            &[a, b],
            &[Some(Side::Staged), Some(Side::Unstaged)],
            Layout::List,
            &none,
        );
        let files: Vec<usize> = rows
            .iter()
            .enumerate()
            .filter(|(_, r)| matches!(r, Row::File { .. }))
            .map(|(i, _)| i)
            .collect();
        assert_eq!(rows_to_reselect(&kept, &rows), files);
        assert_eq!(files.len(), 2);
        // 一部だけ stage した: a は両方の節にあり、選んでいた Unstaged の行だけを選ぶ（Staged の行は選ばない）。
        let a = entry(StatusKind::Changed, "a", b'M', b'M');
        let b = entry(StatusKind::Changed, "b", b'.', b'M');
        let (rows, _) = section_rows(
            &[a.clone(), a, b],
            &[
                Some(Side::Staged),
                Some(Side::Unstaged),
                Some(Side::Unstaged),
            ],
            Layout::List,
            &none,
        );
        let picked: Vec<RowKey> = rows_to_reselect(&kept, &rows)
            .into_iter()
            .map(|i| rows[i].key())
            .collect();
        assert_eq!(picked, kept);
    }

    /// 読み直しでは、見る側が All なら選び直した行がどちらの節でも All のまま。Unstaged・Staged なら、選んで
    /// いた行がもう一方の節へ移ったとき（すべて stage した・外した）だけその側に替える。
    #[test]
    fn reload_keeps_all_and_follows_a_moved_file() {
        for reselected in [Some(Side::Staged), Some(Side::Unstaged), None] {
            assert_eq!(side_after_reload(Side::All, reselected), Side::All);
        }
        assert_eq!(
            side_after_reload(Side::Unstaged, Some(Side::Staged)),
            Side::Staged
        );
        assert_eq!(
            side_after_reload(Side::Staged, Some(Side::Unstaged)),
            Side::Unstaged
        );
        assert_eq!(
            side_after_reload(Side::Unstaged, Some(Side::Unstaged)),
            Side::Unstaged
        );
        assert_eq!(side_after_reload(Side::Staged, None), Side::Staged);
    }

    /// All で選び直す行は、前に選んでいた行の節（一部を stage して両方の節にあっても動かさない）。
    #[test]
    fn reselect_section_under_all_is_the_selected_row() {
        let kept = vec![RowKey::File("a".into(), Some(Side::Unstaged))];
        assert_eq!(
            reselect_section(Side::All, "a", &kept),
            Some(Side::Unstaged)
        );
        assert_eq!(reselect_section(Side::All, "b", &kept), None);
        assert_eq!(
            reselect_section(Side::Staged, "a", &kept),
            Some(Side::Staged)
        );
    }

    /// ディレクトリの中かは、名前の区切りで見る（`src` に `srcx/a` は入らない）。
    #[test]
    fn in_dir_needs_a_separator() {
        assert!(in_dir("src/a.rs", "src"));
        assert!(in_dir("src/deep/a.rs", "src"));
        assert!(!in_dir("srcx/a.rs", "src"));
        assert!(!in_dir("src", "src"));
    }

    /// コンフリクトのファイル（index が U）は、次のコミットに含める数に入れない。
    #[test]
    fn all_check_follows_files_outside_conflicts() {
        let on = entry(StatusKind::Changed, "a", b'M', b'.');
        let off = entry(StatusKind::Changed, "b", b'.', b'M');
        let part = entry(StatusKind::Changed, "c", b'M', b'M');
        let conflict = entry(StatusKind::Unmerged, "d", b'U', b'U');
        assert_eq!(
            all_check(&[on.clone(), conflict.clone()]),
            (true, false, true)
        );
        assert_eq!(
            all_check(&[off.clone(), conflict.clone()]),
            (false, false, true)
        );
        assert_eq!(all_check(&[on.clone(), off]), (false, true, true));
        assert_eq!(all_check(&[part]), (false, true, true));
        // コンフリクトだけなら押せない。
        assert_eq!(all_check(&[conflict]), (false, false, false));
        assert_eq!(all_check(&[]), (false, false, false));
    }

    #[test]
    fn staged_count_skips_conflicts() {
        let entries = [
            entry(StatusKind::Unmerged, "a", b'U', b'U'),
            entry(StatusKind::Changed, "b", b'M', b'.'),
            entry(StatusKind::Changed, "c", b'.', b'M'),
            entry(StatusKind::Untracked, "d", b'?', b'?'),
        ];
        assert_eq!(staged_count(&entries), 1);
        assert_eq!(staged_count(&entries[..1]), 0);
    }

    /// 状態の文字は macOS 版と同じ: untracked は U、コンフリクトは ⚠、作業ツリーの側を先に見る。
    #[test]
    fn committing_is_per_worktree() {
        let (a, b) = (
            Some(std::path::PathBuf::from("/r/a")),
            Some(std::path::PathBuf::from("/r/b")),
        );
        let mut c = Committing::default();
        assert!(c.start(a.clone()));
        // A の hooks を待つ間に、A でもう一度は始めないが、B では始められる。
        assert!(!c.start(a.clone()));
        assert!(c.contains(&a) && !c.contains(&b));
        assert!(c.start(b.clone()));
        c.finish(&a);
        assert!(!c.contains(&a) && c.contains(&b));
        assert!(c.start(a.clone()));
    }

    #[test]
    fn state_letters_follow_macos() {
        let letter = |e: StatusEntry| state_letter(&e).0;
        assert_eq!(letter(entry(StatusKind::Untracked, "a", b'?', b'?')), "U");
        assert_eq!(letter(entry(StatusKind::Unmerged, "a", b'U', b'U')), "⚠");
        assert_eq!(letter(entry(StatusKind::Changed, "a", b'A', b'M')), "M");
        assert_eq!(letter(entry(StatusKind::Changed, "a", b'A', b'.')), "A");
        assert_eq!(letter(entry(StatusKind::Changed, "a", b'.', b'D')), "D");
        assert_eq!(letter(entry(StatusKind::Renamed, "a", b'R', b'.')), "R");
        assert_eq!(letter(entry(StatusKind::Changed, "a", b'T', b'.')), "T");
    }
}
