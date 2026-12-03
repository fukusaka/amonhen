//! マージエディタ（macOS 版の `MergeEditor.swift`）: コンフリクトのあるファイル 1 つを解決する。左に Current、
//! 真ん中に編集できる Result（今の作業ツリーの内容から始める）、右に Incoming（左右は、すべてのコンフリクトを
//! その側にした内容）。共通の祖先（diff3）があれば、Base を左端に出せる。Working Copy の右に埋め込むほか、
//! 別の窓（[`open`]・埋め込んだものを移す [`show_in_window`]）でも開ける。
//!
//! 列の間の帯は、左右の欄のコンフリクトと Result のコンフリクトをつなぎ、≫・≪ を押すとその側で解決する。
//!
//! 選んだコンフリクトを Accept Current・Incoming・Both・Base で解き、✨ Magic Merge は決まった規則で解ける
//! コンフリクトをまとめて解く（どれも Result の変わった所だけを置き換えるので、Ctrl+Z で 1 つずつ戻せる）。
//! 4 つの欄のスクロールは、コンフリクトの位置で揃える。解決の計算はコアの `amonhen_core::conflict`（文字だけを
//! 扱うので、daemon 越しのリポジトリでも手元で計算する）、読むのは `mergeSides`、書くのは `saveMerge`。

use std::cell::{Cell, RefCell};
use std::path::{Path, PathBuf};
use std::rc::Rc;
use std::sync::Arc;

use amonhen_core::Repository;
use amonhen_core::conflict::{self, Choice, MagicRules};
use amonhen_model::tr;
use gtk::prelude::*;
use gtk::{gdk, gio, glib};
use serde_json::{Value, json};

use crate::theme::DiffColor;

use crate::actions::Actions;

/// 欄の一方の中身（すべてのコンフリクトをその側にした文章と、各コンフリクトの行範囲）。
#[derive(Default)]
struct Side {
    text: String,
    regions: Vec<(usize, usize)>,
}

impl Side {
    fn from(v: &Value) -> Option<Self> {
        let text = v["text"].as_str()?.to_owned();
        let regions = v["regions"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|r| Some((r[0].as_u64()? as usize, r[1].as_u64()? as usize)))
            .collect();
        Some(Self { text, regions })
    }
}

/// Result に残っているコンフリクト（マーカーを含む行範囲と、両側の中身）。
#[derive(Clone, PartialEq)]
struct Region {
    lines: (usize, usize),
    current: String,
    incoming: String,
}

fn regions(text: &str) -> Vec<Region> {
    let data = text.as_bytes();
    let ls = conflict::line_ranges(data);
    let join = |r: &std::ops::Range<usize>| -> String {
        r.clone()
            .map(|i| String::from_utf8_lossy(&data[ls[i].clone()]))
            .collect()
    };
    conflict::parse(data)
        .iter()
        .map(|c| Region {
            lines: (c.lines.start, c.lines.end),
            current: join(&c.ours),
            incoming: join(&c.theirs),
        })
        .collect()
}

/// 1 つの欄（見出しと、等幅の文字の欄）。長い行は、差分と同じアプリ全体の設定（`diff::wrap_lines`）のときだけ
/// 欄の幅で折り返す。行の位置はいつも GtkTextView が並べたものから読む（`line_yrange`）ので、帯・スクロールの
/// 揃え・コンフリクトへの移動は、折り返しても合う。
struct Pane {
    root: gtk::Box,
    view: gtk::TextView,
    scrolled: gtk::ScrolledWindow,
    /// 構文の色付けを頼んだ回数（解析している間に書き換わったら、古い結果を捨てる）。
    syntax_generation: Rc<Cell<u64>>,
    /// コンフリクトを塗る色合い。
    color: DiffColor,
}

impl Pane {
    /// `color` はコンフリクトを塗る色合い（配色テーマの差分の色。濃さはここで決める）。
    fn new(title: &str, editable: bool, color: DiffColor) -> Self {
        let label = gtk::Label::new(Some(title));
        label.set_xalign(0.0);
        // 小さな太字で、薄く（macOS 版と同じ）。
        label.add_css_class("caption-heading");
        label.add_css_class("dim-label");
        label.set_ellipsize(gtk::pango::EllipsizeMode::End);
        label.set_margin_start(6);
        let view = gtk::TextView::builder()
            .monospace(true)
            .editable(editable)
            .cursor_visible(true)
            .wrap_mode(wrap_mode())
            .left_margin(4)
            .build();
        let buffer = view.buffer();
        for name in ["conflict", "selected", "resolved"] {
            buffer.create_tag(Some(name), &[]);
        }
        let scrolled = gtk::ScrolledWindow::builder()
            .child(&view)
            .vexpand(true)
            .hexpand(true)
            .build();
        let root = gtk::Box::new(gtk::Orientation::Vertical, 2);
        root.append(&label);
        root.append(&scrolled);
        let pane = Self {
            root,
            view,
            scrolled,
            syntax_generation: Rc::default(),
            color,
        };
        pane.tint();
        pane
    }

    /// コンフリクトの地を、今の配色テーマで塗り直す（解決済みのものは、ごく薄く。macOS 版と同じ）。
    fn tint(&self) {
        let hue = crate::theme::diff_color_now(self.color);
        let table = self.view.buffer().tag_table();
        for (name, alpha) in [("conflict", 0.12), ("selected", 0.32), ("resolved", 0.05)] {
            if let Some(tag) = table.lookup(name) {
                let mut c = hue;
                c.set_alpha(alpha);
                tag.set_paragraph_background_rgba(Some(&c));
            }
        }
    }

    /// 構文の色を付け直す（macOS 版と同じく、解析は裏で。色は文字の色のタグで、中身や Undo の履歴は変えない）。
    fn color_syntax(&self, path: &str) {
        let generation = self.syntax_generation.get() + 1;
        self.syntax_generation.set(generation);
        let text = self.text();
        let path = path.to_owned();
        let (view, current) = (self.view.downgrade(), self.syntax_generation.clone());
        glib::spawn_future_local(async move {
            let spans = gio::spawn_blocking(move || {
                let spans = amonhen_core::diff::text_syntax(&path, text.as_bytes());
                char_spans(&text, &spans)
            })
            .await
            .unwrap_or_default();
            let Some(view) = view.upgrade() else { return };
            // 解析している間に書き換わっていたら、次の色付けに任せる。
            if current.get() != generation {
                return;
            }
            let buffer = view.buffer();
            let table = buffer.tag_table();
            let fg = view.color();
            let (start, end) = (buffer.start_iter(), buffer.end_iter());
            for kind in 0..16u8 {
                if let Some(tag) = table.lookup(&format!("syntax-{kind}")) {
                    buffer.remove_tag(&tag, &start, &end);
                }
            }
            for (from, to, kind) in spans {
                let name = format!("syntax-{kind}");
                let tag = match table.lookup(&name) {
                    Some(tag) => tag,
                    None => {
                        let Some((r, g, b)) = crate::diff::syntax_color(kind, &fg) else {
                            continue;
                        };
                        let tag = gtk::TextTag::new(Some(&name));
                        tag.set_foreground_rgba(Some(&gdk::RGBA::new(r, g, b, 1.0)));
                        table.add(&tag);
                        // コンフリクトの印より下にする。
                        tag.set_priority(0);
                        tag
                    }
                };
                buffer.apply_tag(
                    &tag,
                    &buffer.iter_at_offset(from as i32),
                    &buffer.iter_at_offset(to as i32),
                );
            }
        });
    }

    fn text(&self) -> String {
        let b = self.view.buffer();
        b.text(&b.start_iter(), &b.end_iter(), true).into()
    }

    fn line_iter(&self, line: usize) -> gtk::TextIter {
        let b = self.view.buffer();
        b.iter_at_line(line as i32).unwrap_or_else(|| b.end_iter())
    }

    /// 行範囲 `[start, end)` に `tag` を付ける（空の範囲は、その位置の 1 行に付ける）。
    fn tag(&self, tag: &str, (start, end): (usize, usize)) {
        let end = end.max(start + 1);
        self.view
            .buffer()
            .apply_tag_by_name(tag, &self.line_iter(start), &self.line_iter(end));
    }

    /// コンフリクトの印（構文の色は残す）を外す。
    fn clear(&self) {
        let b = self.view.buffer();
        for name in ["conflict", "selected", "resolved"] {
            b.remove_tag_by_name(name, &b.start_iter(), &b.end_iter());
        }
    }

    /// 一番上に見えている行（小数は行の中の位置）。
    fn top_line(&self) -> f64 {
        let y = self.scrolled.vadjustment().value();
        let (iter, top) = self.view.line_at_y(y as i32);
        let (_, height) = self.view.line_yrange(&iter);
        iter.line() as f64
            + if height > 0 {
                (y - top as f64) / height as f64
            } else {
                0.0
            }
    }

    /// 行 `line`（小数は行の中の位置）が一番上に来るようにスクロールする。
    fn scroll_to_line(&self, line: f64) {
        let iter = self.line_iter(line.max(0.0).floor() as usize);
        let (top, height) = self.view.line_yrange(&iter);
        let adj = self.scrolled.vadjustment();
        let y = top as f64 + line.fract().max(0.0) * height as f64;
        adj.set_value(y.clamp(0.0, (adj.upper() - adj.page_size()).max(0.0)));
    }

    fn cursor_line(&self) -> usize {
        let b = self.view.buffer();
        b.iter_at_offset(b.cursor_position()).line() as usize
    }
}

/// 欄の折り返し方（アプリ全体の設定「長い行を折り返す」）。
/// 帯の右端の表示の設定（History の右の列と同じ形。今はコードの折り返しだけ。macOS 版と同じ）。
fn view_options() -> gtk::Button {
    let (button, _) =
        crate::commitfiles::icon_button(crate::icon::Kind::Sliders, &tr!("View Options"));
    button.set_valign(gtk::Align::Center);
    let items = || {
        vec![
            crate::menu::Item::Heading(tr!("Code")),
            crate::diff::wrap_item(),
        ]
    };
    button.connect_clicked(move |b| {
        crate::menu::popup(b, b.width() as f64 / 2.0, b.height() as f64, items());
    });
    // 確かめる用（`--snapshot`）: 開いたらメニューを出す（History の右の列と同じ `AMH_VIEW_OPTIONS_MENU=1`）。
    if std::env::var("AMH_VIEW_OPTIONS_MENU").is_ok_and(|v| v == "1") {
        button.connect_map(move |b| {
            for title in crate::menu::titles(&items()) {
                println!("view options | {title}");
            }
            let b = b.clone();
            glib::idle_add_local_once(move || b.emit_clicked());
        });
    }
    button
}

fn wrap_mode() -> gtk::WrapMode {
    if crate::diff::wrap_lines() {
        gtk::WrapMode::WordChar
    } else {
        gtk::WrapMode::None
    }
}

/// 区切り（`from` の行, `to` の行）で、`from` の行 `line` に当たる `to` の行（間は比例で割り当てる）。
fn map(line: f64, from: &[usize], to: &[usize]) -> f64 {
    if from.is_empty() || from.len() != to.len() {
        return line;
    }
    if line <= from[0] as f64 {
        return line - from[0] as f64 + to[0] as f64;
    }
    for k in 1..from.len() {
        if line <= from[k] as f64 {
            let (f0, f1, t0, t1) = (
                from[k - 1] as f64,
                from[k] as f64,
                to[k - 1] as f64,
                to[k] as f64,
            );
            return if f1 == f0 {
                t1
            } else {
                t0 + (line - f0) * (t1 - t0) / (f1 - f0)
            };
        }
    }
    line - *from.last().unwrap() as f64 + *to.last().unwrap() as f64
}

/// 帯の矢印の押せる範囲（x, y, 幅, 高さ）と、そのコンフリクト。
type Arrow = (f64, f64, f64, f64, usize);

pub struct Editor {
    /// エディタの中身（Working Copy に埋め込むか、別の窓に入れる）。
    root: gtk::Box,
    /// 別の窓に入れたとき、その窓。
    window: RefCell<Option<glib::WeakRef<gtk::Window>>>,
    /// 別の窓で開くボタン（埋め込んだときだけ出す）。
    popout: gtk::Button,
    /// 別の窓を、解決したか Result を捨てると決めて閉じる（閉じたことを Working Copy に知らせない）。
    window_done: Cell<bool>,
    /// Current と Result、Result と Incoming の間の帯と、帯の矢印の押せる範囲（x, y, 幅, 高さ, コンフリクト）。
    bands: [gtk::DrawingArea; 2],
    arrows: [RefCell<Vec<Arrow>>; 2],
    actions: Rc<Actions>,
    /// 開いた worktree のリポジトリ。保存・AI はここに対して行う（タブが書き込む先の worktree を後で替えても）。
    repo: Arc<Repository>,
    /// コンフリクトのある worktree の作業ツリー（同じパスでも、worktree が違えば別のエディタ）。
    workdir: Option<PathBuf>,
    path: String,
    current: Pane,
    result: Pane,
    incoming: Pane,
    base: Pane,
    sides: [Option<Side>; 3],
    /// 最初の Result に入っていたコンフリクト（両側の中身）。添字が左右の欄の `regions` の添字に当たる。
    originals: Vec<(String, String)>,
    /// 今の Result に残っているコンフリクトと、それぞれが `originals` の何番目か。
    conflicts: RefCell<Vec<Region>>,
    original_of: RefCell<Vec<Option<usize>>>,
    selected: Cell<usize>,
    /// 最後に保存した Result（閉じるときに、保存していない変更があるか確かめる）。
    saved: RefCell<String>,
    /// ほかの欄をスクロールで揃えている間（揃えた結果で揃え返さない）。
    syncing: Cell<bool>,
    /// 打つたびに読み直さないよう、少し待つ。
    reparse: RefCell<Option<glib::SourceId>>,
    position: gtk::Label,
    note: gtk::Label,
    buttons: Vec<gtk::Button>,
    accept_base: Option<gtk::Button>,
    /// AI の解消・解説のボタン（コンフリクトがあり、AI を使えるときだけ押せる）。
    on_resolved: RefCell<Rc<dyn Fn()>>,
    /// 別の窓で開く（埋め込んだ側が決める）。
    on_pop_out: RefCell<Option<Rc<dyn Fn()>>>,
    /// rerere が当てた解決を忘れ、ファイルがコンフリクトのある形に戻った（読み直す。埋め込んだ側が決める）。
    on_reload: RefCell<Option<Rc<dyn Fn()>>>,
}

thread_local! {
    /// 開いているマージエディタ（パスごとに 1 つ）。
    static OPEN: RefCell<Vec<(WindowKey, glib::WeakRef<gtk::Window>)>> = RefCell::default();
    /// 次に開いたとき、最初のコンフリクトをこれで解く（`--accept`。確認用）。
    static ACCEPT_ONCE: Cell<Option<Choice>> = const { Cell::new(None) };
    /// 開いているマージエディタ（窓を閉じたら外す）。
    static KEEP: RefCell<Vec<Rc<Editor>>> = RefCell::default();
    /// 別の窓を解決せずに閉じたときの知らせ先。
    static CLOSED: RefCell<Vec<Closed>> = RefCell::default();
}

/// 別の窓のマージエディタを解決せずに閉じたときの知らせ（worktree の作業ツリーとパス）。false を返したら外す
/// （知らせ先がもうない）。
type Closed = Rc<dyn Fn(Option<&Path>, &str) -> bool>;

/// `workdir` の worktree の `path` を別の窓で開いているエディタ。
pub fn window_editor(workdir: Option<&Path>, path: &str) -> Option<Rc<Editor>> {
    KEEP.with(|k| {
        k.borrow()
            .iter()
            .find(|e| e.workdir.as_deref() == workdir && e.path == path)
            .cloned()
    })
}

/// `workdir` の worktree の `path` の別の窓を、聞かずに閉じる（片側のファイルを取って、Result を捨てると確かめた
/// 後。残しておくと、後で Save したときに取ったファイルを上書きしてしまう。macOS 版と同じ）。
pub fn discard_window(workdir: Option<&Path>, path: &str) {
    if let Some(editor) = window_editor(workdir, path) {
        editor.window_done.set(true);
    }
    if let Some(window) = open_window(workdir, path) {
        window.destroy();
    }
}

/// 別の窓のマージエディタを解決せずに閉じたら `f(作業ツリー, パス)` を呼ぶ。`f` が false を返したら（知らせ先の
/// Working Copy がなくなった）、それからは呼ばない。
pub fn connect_window_closed(f: impl Fn(Option<&Path>, &str) -> bool + 'static) {
    CLOSED.with(|c| c.borrow_mut().push(Rc::new(f)));
}

/// 別の窓を解決せずに閉じたことを知らせ、知らせ先がなくなったものを外す。
fn notify_closed(workdir: Option<&Path>, path: &str) {
    let listeners: Vec<Closed> = CLOSED.with(|c| c.borrow().clone());
    let gone: Vec<Closed> = listeners
        .into_iter()
        .filter(|f| !f(workdir, path))
        .collect();
    CLOSED.with(|c| {
        c.borrow_mut()
            .retain(|f| !gone.iter().any(|g| Rc::ptr_eq(f, g)))
    });
}

/// 次に開いたとき、最初のコンフリクトを `choice`（`ours`・`theirs`・`both`・`base`）で解く（確認用）。
pub fn accept_once(choice: &str) {
    let choice = match choice {
        "theirs" => Choice::Theirs,
        "both" => Choice::Both,
        "base" => Choice::Base,
        _ => Choice::Ours,
    };
    ACCEPT_ONCE.with(|a| a.set(Some(choice)));
}

/// `path` のマージエディタを別の窓で開く（開いていれば前に出す）。保存して解決済みにしたら `on_resolved` を呼ぶ。
pub fn open(
    parent: &gtk::Window,
    repo: Arc<Repository>,
    actions: Rc<Actions>,
    path: &str,
    on_resolved: impl Fn() + 'static,
) {
    if let Some(w) = open_window(repo.paths().workdir.as_deref(), path) {
        w.present();
        return;
    }
    let (parent, path) = (parent.clone(), path.to_owned());
    glib::spawn_future_local(async move {
        match load(repo, actions, &path).await {
            Ok(editor) => {
                editor.set_on_resolved(on_resolved);
                show_in_window(&editor, &parent);
                Editor::opened(&editor, true);
            }
            Err(error) => {
                let dialog = gtk::AlertDialog::builder()
                    .message(tr!("Couldn’t open {path} in the merge editor", path = path))
                    .detail(error)
                    .modal(true)
                    .build();
                let _ = dialog.choose_future(Some(&parent)).await;
            }
        }
    });
}

/// 別の窓で開いているマージエディタの窓のどれか（確認用の撮影・計測。リポジトリの窓の子ではないので、見つけて
/// 撮る・閉じる）。
pub fn any_window() -> Option<gtk::Window> {
    OPEN.with(|o| {
        o.borrow()
            .iter()
            .filter_map(|(_, w)| w.upgrade())
            .find(|w| w.is_visible())
    })
}

/// 別の窓で開いているマージエディタの鍵（worktree の作業ツリーとパス）。
type WindowKey = (Option<PathBuf>, String);

/// `workdir` の worktree の `path` のマージエディタを開いている別の窓（なければ None）。
pub fn open_window(workdir: Option<&Path>, path: &str) -> Option<gtk::Window> {
    OPEN.with(|o| {
        o.borrow()
            .iter()
            .find(|((w, p), _)| w.as_deref() == workdir && p == path)
            .and_then(|(_, w)| w.upgrade())
    })
}

/// 保存していない Result を捨てて閉じてよいかを、`window` のシートで確かめる（赤い「Close」。
/// Return は Cancel。macOS 版と同じ）。別の窓のマージエディタ、リポジトリのタブ・窓を閉じるとき、終えるときに。
pub async fn confirm_discarding(window: &impl IsA<gtk::Window>) -> bool {
    let sheet = crate::sheets::Sheet::unnamed(
        Some(window.upcast_ref()),
        &tr!("Close without saving?"),
        &tr!("Your changes to Result are lost."),
    );
    sheet.buttons(&tr!("Close"), true, None);
    sheet.run().await == crate::sheets::Response::Ok
}

/// Result を保存していない、別の窓のマージエディタの窓（終える前に確かめる）。
pub fn unsaved_window() -> Option<gtk::Window> {
    KEEP.with(|k| {
        k.borrow()
            .iter()
            .filter(|e| e.has_unsaved_changes())
            .find_map(|e| e.window.borrow().as_ref().and_then(|w| w.upgrade()))
    })
}

/// `path` の両側と Result を裏で読んで、エディタを作る（まだどこにも入れない）。失敗はその理由。
pub async fn load(
    repo: Arc<Repository>,
    actions: Rc<Actions>,
    path: &str,
) -> Result<Rc<Editor>, String> {
    let p = path.to_owned();
    let opened = repo.clone();
    let reply: Value = gio::spawn_blocking(move || {
        let command = json!({ "op": "mergeSides", "path": p });
        serde_json::from_str(&repo.run_json(&command.to_string())).unwrap_or_default()
    })
    .await
    .unwrap_or_default();
    if let Some(error) = reply["error"].as_str() {
        return Err(error.to_owned());
    }
    let info = &reply["info"];
    let sides = [
        Side::from(&info["current"]),
        Side::from(&info["incoming"]),
        Side::from(&info["base"]),
    ];
    let result = info["result"].as_str().unwrap_or_default().to_owned();
    // マーカーが残っていなければ（rerere が解決を当てた、ほかのエディタで直した）、その案内。
    let without_markers = (info["markers"].as_u64() == Some(0)).then(|| {
        if info["rerere"].as_bool() == Some(true) {
            tr!("git rerere applied the earlier resolution. Check the result, then Mark Resolved.")
        } else {
            tr!("No conflict markers are left. Check the result, then Mark Resolved.")
        }
    });
    Ok(Editor::new(
        actions,
        opened,
        path,
        sides,
        result,
        without_markers,
        info["rerere"].as_bool() == Some(true),
    ))
}

/// エディタを（編集中の内容のまま）別の窓に入れて出す。埋め込んでいた側は、先に外しておく。
pub fn show_in_window(editor: &Rc<Editor>, parent: &gtk::Window) {
    let window = gtk::Window::builder()
        .title(format!("Merge — {}", editor.path))
        .default_width(1300)
        .default_height(820)
        .child(&crate::backdrop::host(&editor.root))
        .build();
    // リポジトリの窓とは別の窓にする（macOS 版と同じ）。リポジトリの窓を閉じても道連れにしない（道連れだと
    // close-request が来ないので、保存していない Result を確かめずに失う）。アプリにも入れて、この窓が開いている
    // 間はアプリを終えない。
    if let Some(app) = parent.application() {
        window.set_application(Some(&app));
    }
    // 窓の背景は、開いたリポジトリの窓に合わせる（macOS 版と同じ）。
    crate::backdrop::follow(&window, parent);
    // Ctrl+W（`win.close`）で閉じ（保存していない Result は下で確かめる）、Ctrl+M（`win.minimize`）でしまう
    // （macOS 版の閉じられる・しまえる窓の ⌘W・⌘M）。
    let actions = gio::SimpleActionGroup::new();
    for (name, minimize) in [("close", false), ("minimize", true)] {
        let action = gio::SimpleAction::new(name, None);
        let weak = window.downgrade();
        action.connect_activate(move |_, _| {
            if let Some(w) = weak.upgrade() {
                if minimize {
                    w.minimize();
                } else {
                    w.close();
                }
            }
        });
        actions.add_action(&action);
    }
    window.insert_action_group("win", Some(&actions));
    OPEN.with(|o| {
        let mut o = o.borrow_mut();
        o.retain(|(_, w)| w.upgrade().is_some());
        o.push((
            (editor.workdir.clone(), editor.path.clone()),
            window.downgrade(),
        ));
    });
    // 窓の中のエディタ（rerere の解決を忘れると、読み直したものに替わる）。
    let current = Rc::new(RefCell::new(Rc::downgrade(editor)));
    let key = (editor.workdir.clone(), editor.path.clone());
    let c = current.clone();
    window.connect_destroy(move |window| {
        let weak = c.borrow().clone();
        let done = weak.upgrade().is_none_or(|e| e.window_done.get());
        KEEP.with(|k| {
            k.borrow_mut()
                .retain(|e| !std::ptr::eq(Rc::as_ptr(e), weak.as_ptr()))
        });
        OPEN.with(|o| {
            o.borrow_mut()
                .retain(|(_, w)| w.upgrade().is_some_and(|w| w != *window))
        });
        // 解決せずに閉じたら知らせる（Working Copy が、そのファイルを出していれば埋め込み直す）。
        if !done {
            notify_closed(key.0.as_deref(), &key.1);
        }
    });
    adopt_in_window(editor, &window, &current);
    // 保存していない変更があれば、閉じる前に確かめる。
    let c = current.clone();
    window.connect_close_request(move |window| {
        let Some(this) = c.borrow().upgrade() else {
            return glib::Propagation::Proceed;
        };
        if !this.has_unsaved_changes() {
            return glib::Propagation::Proceed;
        }
        let window = window.clone();
        glib::spawn_future_local(async move {
            if confirm_discarding(&window).await {
                window.destroy();
            }
        });
        glib::Propagation::Stop
    });
    window.present();
}

/// `editor` を別の窓 `window` のエディタにする。
fn adopt_in_window(
    editor: &Rc<Editor>,
    window: &gtk::Window,
    current: &Rc<RefCell<std::rc::Weak<Editor>>>,
) {
    editor.set_on_pop_out(None);
    editor.window.replace(Some(window.downgrade()));
    current.replace(Rc::downgrade(editor));
    // 窓がある間は持っておく（ボタンなどは弱い参照で呼ぶので、持たなければ開いた直後に消える）。
    KEEP.with(|k| k.borrow_mut().push(editor.clone()));
    // 解決済みにしたら閉じる（その前に、渡されていた知らせを呼ぶ）。
    let previous = editor.on_resolved.borrow().clone();
    let base = previous.clone();
    let (w, e) = (window.downgrade(), Rc::downgrade(editor));
    editor.set_on_resolved(move || {
        previous();
        if let Some(e) = e.upgrade() {
            e.window_done.set(true);
        }
        if let Some(w) = w.upgrade() {
            w.destroy();
        }
    });
    // rerere の解決を忘れたら、読み直したエディタに替える（古い Result のまま解決済みにしないように）。
    let (w, e, c) = (window.downgrade(), Rc::downgrade(editor), current.clone());
    editor.set_on_reload(Some(Rc::new(move || {
        let (Some(window), Some(editor)) = (w.upgrade(), e.upgrade()) else {
            return;
        };
        let (base, current) = (base.clone(), c.clone());
        glib::spawn_future_local(async move {
            let next = load(
                editor.repo.clone(),
                editor.actions.clone(),
                editor.path.as_str(),
            )
            .await;
            match next {
                Ok(next) => {
                    next.set_on_resolved(move || base());
                    window.set_child(Some(&next.root));
                    KEEP.with(|k| k.borrow_mut().retain(|e| !Rc::ptr_eq(e, &editor)));
                    adopt_in_window(&next, &window, &current);
                    Editor::opened(&next, true);
                }
                Err(error) => {
                    let title = tr!("Couldn’t reload {path}", path = editor.path);
                    crate::sheets::alert(Some(&window), &title, &error).await;
                }
            }
        });
    })));
}

impl Editor {
    /// エディタの中身（埋め込む側が入れる）。
    pub fn widget(&self) -> &gtk::Box {
        &self.root
    }

    pub fn path(&self) -> &str {
        &self.path
    }

    /// Result を保存していない変更があるか。
    pub fn has_unsaved_changes(&self) -> bool {
        self.result.text() != *self.saved.borrow()
    }

    /// 保存して解決済みにしたときの知らせ。
    pub fn set_on_reload(&self, f: Option<Rc<dyn Fn()>>) {
        self.on_reload.replace(f);
    }

    pub fn set_on_resolved(&self, f: impl Fn() + 'static) {
        self.on_resolved.replace(Rc::new(f));
    }

    /// 別の窓で開くボタンを押したとき（None ならボタンを出さない）。
    pub fn set_on_pop_out(&self, f: Option<Rc<dyn Fn()>>) {
        self.popout.set_visible(f.is_some());
        self.on_pop_out.replace(f);
    }

    /// ダイアログを出す窓（埋め込んだ窓か、別の窓）。
    fn parent_window(&self) -> Option<gtk::Window> {
        self.root.root().and_downcast()
    }
}

impl Editor {
    fn new(
        actions: Rc<Actions>,
        repo: Arc<Repository>,
        path: &str,
        sides: [Option<Side>; 3],
        result: String,
        without_markers: Option<String>,
        rerere: bool,
    ) -> Rc<Self> {
        // 欄の色合いは配色テーマの差分の色（Result のコンフリクトは削除の色。macOS 版と同じ）。
        let current = Pane::new(&tr!("Current (your branch)"), false, DiffColor::Current);
        let result_pane = Pane::new(&tr!("Result (editable)"), true, DiffColor::Removed);
        let incoming = Pane::new(
            &tr!("Incoming (being merged in)"),
            false,
            DiffColor::Incoming,
        );
        let base = Pane::new(&tr!("Base (common ancestor)"), false, DiffColor::Base);
        let has_base = sides[2].is_some();

        let position = gtk::Label::new(None);
        position.add_css_class("numeric");
        let previous = gtk::Button::from_icon_name("go-up-symbolic");
        previous.set_tooltip_text(Some(&tr!("Previous Conflict (Alt+↑)")));
        let next = gtk::Button::from_icon_name("go-down-symbolic");
        next.set_tooltip_text(Some(&tr!("Next Conflict (Alt+↓)")));
        let magic = gtk::Button::with_label("✨ Magic Merge");
        magic.set_tooltip_text(Some(&tr!(
            "Resolve all conflicts that fixed rules can solve: both sides are the same, only one side changed (diff3), only whitespace differs, or different words on the same line changed (diff3). You can Undo it."
        )));
        let ai_resolve = gtk::Button::with_label(&tr!("Resolve with AI"));
        let ai_explain = gtk::Button::with_label(&tr!("Explain with AI"));
        crate::assist::track(
            &ai_resolve,
            tr!(
                "AI: Suggest a resolution for the selected conflict (Result doesn’t change until you accept it)."
            ),
        );
        crate::assist::track(
            &ai_explain,
            tr!("AI: Explain what each side of the selected conflict is trying to do."),
        );
        let note = gtk::Label::new(None);
        note.add_css_class("dim-label");
        note.set_ellipsize(gtk::pango::EllipsizeMode::End);
        note.set_xalign(0.0);
        let mut accepts = vec![
            ("Accept Current", Choice::Ours),
            ("Accept Incoming", Choice::Theirs),
            ("Accept Both", Choice::Both),
        ];
        if has_base {
            accepts.push(("Accept Base", Choice::Base));
        }
        let accept_buttons: Vec<(gtk::Button, Choice)> = accepts
            .into_iter()
            .map(|(title, choice)| {
                (
                    gtk::Button::with_label(&amonhen_model::i18n::translate(title)),
                    choice,
                )
            })
            .collect();
        let base_toggle = gtk::CheckButton::with_label("Base");
        base_toggle.set_tooltip_text(Some(&tr!("Show the common ancestor on the left.")));
        base_toggle.set_visible(has_base);
        // Save にはキーも説明もない（macOS 版と同じ）。
        let save = gtk::Button::with_label(&tr!("Save"));
        let resolve = gtk::Button::with_label(&tr!("Save & Mark Resolved"));
        // 色は付けない（macOS 版と同じ、ふつうのボタン。Ctrl+Return はエディタのキーで）。
        resolve.set_tooltip_text(Some(&tr!("Save and mark as resolved (Ctrl+Return).")));

        // テーマにアイコンがなければ（macOS の GTK など）、文字にする。
        let has_icon = gdk::Display::default()
            .is_some_and(|d| gtk::IconTheme::for_display(&d).has_icon("window-new-symbolic"));
        let popout = if has_icon {
            gtk::Button::from_icon_name("window-new-symbolic")
        } else {
            gtk::Button::with_label("⧉")
        };
        popout.set_tooltip_text(Some(&tr!("Open in a Separate Window")));
        popout.set_visible(false);
        // 帯のボタンはどれも小さく（macOS 版の controlSize small）。
        for button in [
            &previous,
            &next,
            &magic,
            &ai_resolve,
            &ai_explain,
            &save,
            &resolve,
            &popout,
        ]
        .into_iter()
        .chain(accept_buttons.iter().map(|(b, _)| b))
        {
            button.add_css_class("small-push");
            button.set_valign(gtk::Align::Center);
        }

        // 操作の帯は 1 段（macOS 版と同じ並び）: 位置・∧ ∨・Magic Merge・AI・知らせ・Accept…・Base、右に
        // 別の窓・Save・Save & Mark Resolved。狭いときは、ボタンの名前を切り詰めずに、軽いボタンから隠す
        // （AI・別の窓・Magic Merge・Base・Accept… の順。位置・∧ ∨・Save・Save & Mark Resolved は残す。
        // macOS 版と同じ）。隠すのは包みの箱で、ボタンそのものの表示（AI の設定など）とは別に決める。
        // 名前は切り詰められるままにする（隠す前の最小の幅で窓を広げない）。
        for button in [&magic, &ai_resolve, &ai_explain, &save, &resolve]
            .into_iter()
            .chain(accept_buttons.iter().map(|(b, _)| b))
        {
            if let Some(label) = button.child().and_downcast::<gtk::Label>() {
                label.set_ellipsize(gtk::pango::EllipsizeMode::End);
            }
        }
        let slot = |w: &gtk::Widget| {
            let b = gtk::Box::new(gtk::Orientation::Horizontal, 0);
            b.append(w);
            b
        };
        let widget = |w: &dyn AsRef<gtk::Widget>| w.as_ref().clone();
        // 隠す順に並べる。
        let lesser: Vec<(gtk::Widget, gtk::Box)> = [
            widget(&ai_explain),
            widget(&ai_resolve),
            widget(&popout),
            widget(&magic),
            widget(&base_toggle),
        ]
        .into_iter()
        .chain(accept_buttons.iter().map(|(b, _)| widget(b)))
        .map(|w| {
            let s = slot(&w);
            (w, s)
        })
        .collect();
        let slot_of = |w: gtk::Widget| {
            lesser
                .iter()
                .find(|(x, _)| *x == w)
                .map(|(_, s)| s.clone().upcast::<gtk::Widget>())
                .unwrap_or(w)
        };
        let spacer = gtk::Box::new(gtk::Orientation::Horizontal, 0);
        spacer.set_hexpand(true);
        // 幅が変わったことは、帯に重ねた（何も描かない）面の大きさで知る（はみ出す間は隙間の幅が 0 のままで
        // 変わらないので、隙間では知れない）。
        let watch = gtk::DrawingArea::new();
        watch.set_can_target(false);
        let bar = gtk::Box::new(gtk::Orientation::Horizontal, 6);
        bar.set_margin_start(10);
        bar.set_margin_end(10);
        bar.set_margin_top(6);
        bar.set_margin_bottom(6);
        for w in [
            widget(&position),
            widget(&previous),
            widget(&next),
            slot_of(widget(&magic)),
            slot_of(widget(&ai_resolve)),
            slot_of(widget(&ai_explain)),
            widget(&note),
        ]
        .into_iter()
        .chain(accept_buttons.iter().map(|(b, _)| slot_of(widget(b))))
        .chain([
            slot_of(widget(&base_toggle)),
            widget(&spacer),
            slot_of(widget(&popout)),
            widget(&save),
            widget(&resolve),
            widget(&view_options()),
        ]) {
            bar.append(&w);
        }
        {
            let fit = {
                let bar = bar.downgrade();
                let note = note.downgrade();
                let lesser = lesser.clone();
                let fitted = Cell::new(-1);
                Rc::new(move |force: bool| {
                    let (Some(bar), Some(note)) = (bar.upgrade(), note.upgrade()) else {
                        return;
                    };
                    let width = bar.width();
                    if width <= 0 || (!force && width == fitted.get()) {
                        return;
                    }
                    fitted.set(width);
                    for (w, s) in &lesser {
                        s.set_visible(w.is_visible());
                    }
                    // 要る幅は足し上げる（知らせはいつ出ても切り詰まるので、少しだけ数える。空でも間隔は取る）。
                    let needed = || {
                        let mut total = 0;
                        let mut shown = 0;
                        let mut child = bar.first_child();
                        while let Some(c) = child {
                            child = c.next_sibling();
                            let is_note = c == *note.upcast_ref::<gtk::Widget>();
                            if !c.is_visible() {
                                continue;
                            }
                            shown += 1;
                            total += if is_note {
                                if note.text().is_empty() { 0 } else { 40 }
                            } else {
                                c.measure(gtk::Orientation::Horizontal, -1).1
                            };
                        }
                        total + bar.spacing() * (shown - 1).max(0)
                    };
                    for (_, s) in &lesser {
                        if s.is_visible() && needed() > width {
                            s.set_visible(false);
                        }
                    }
                })
            };
            // 割り当ての最中には表示を変えないので、後で行う（重なった頼みは 1 回にまとめる）。
            let later = {
                let fit = fit.clone();
                // 頼まれているか、そのうち 1 つでも測り直しを求めたか。
                let pending: Rc<Cell<Option<bool>>> = Rc::default();
                move |force: bool| {
                    let queued = pending.get();
                    pending.set(Some(force || queued == Some(true)));
                    if queued.is_some() {
                        return;
                    }
                    let fit = fit.clone();
                    let pending = pending.clone();
                    glib::idle_add_local_once(move || {
                        fit(pending.take() == Some(true));
                    });
                }
            };
            let f = later.clone();
            watch.connect_resize(move |_, _, _| f(false));
            for (w, _) in &lesser {
                let f = later.clone();
                w.connect_visible_notify(move |_| f(true));
            }
            note.connect_label_notify(move |_| later(true));
        }

        // 列: Base（出すとき）・Current と帯・Result・帯と Incoming（同じ幅に分ける）。
        let columns = gtk::Box::new(gtk::Orientation::Horizontal, 0);
        columns.set_homogeneous(true);
        columns.set_margin_start(6);
        columns.set_margin_end(6);
        columns.set_margin_bottom(6);
        base.root.set_visible(false);
        base.root.set_margin_end(6);
        let bands = [Self::band_area(), Self::band_area()];
        let pair = |a: &gtk::Widget, b: &gtk::Widget| {
            let p = gtk::Box::new(gtk::Orientation::Horizontal, 0);
            p.append(a);
            p.append(b);
            p
        };
        columns.append(&base.root);
        columns.append(&pair(
            current.root.upcast_ref(),
            Self::band_column(&bands[0]).upcast_ref(),
        ));
        columns.append(&result_pane.root);
        columns.append(&pair(
            Self::band_column(&bands[1]).upcast_ref(),
            incoming.root.upcast_ref(),
        ));
        // 切り詰めても入りきらないほど狭ければ、帯の右を切る（帯の幅で窓・Working Copy の欄を広げない。macOS 版も
        // 帯の外は出さない）。
        let bar = gtk::ScrolledWindow::builder()
            .child(&bar)
            .hscrollbar_policy(gtk::PolicyType::External)
            .vscrollbar_policy(gtk::PolicyType::Never)
            .propagate_natural_height(true)
            .build();
        let bar_area = gtk::Overlay::new();
        bar_area.set_child(Some(&bar));
        bar_area.add_overlay(&watch);
        let root = gtk::Box::new(gtk::Orientation::Vertical, 0);
        // 別の窓に入れたとき、窓の背景の型で塗る・塗らない（`backdrop.rs`）。
        root.add_css_class("amonhen-merge");
        root.append(&bar_area);
        // マーカーの残っていないファイル（rerere が解決を当てた、ほかのエディタで直した）の案内。
        let mut banner_forget = None;
        let banner_resolve = without_markers.as_ref().map(|text| {
            let (banner, button) = Self::without_markers_banner(text);
            // rerere が当てた解決が違っていれば、忘れてコンフリクトからやり直せる（Undo でこの形に戻る。macOS 版と同じ）。
            if rerere {
                let forget = gtk::Button::with_label(&tr!("Forget This Resolution"));
                forget.set_valign(gtk::Align::Center);
                forget.set_tooltip_text(Some(&tr!(
                    "Forgets what git rerere recorded for this file and brings its conflict back (git rerere forget). Undo brings back the file as it is now."
                )));
                banner.insert_child_after(&forget, banner.last_child().and_then(|c| c.prev_sibling()).as_ref());
                banner_forget = Some(forget);
            }
            root.append(&banner);
            button
        });
        root.append(&columns);

        let mut buttons = vec![previous.clone(), next.clone(), magic.clone()];
        buttons.extend(accept_buttons.iter().map(|(b, _)| b.clone()));
        let accept_base = accept_buttons
            .iter()
            .find(|(_, c)| *c == Choice::Base)
            .map(|(b, _)| b.clone());

        // 中身。Result の最初の中身は Undo で消せないようにする。
        for (pane, side) in [
            (&current, &sides[0]),
            (&incoming, &sides[1]),
            (&base, &sides[2]),
        ] {
            pane.view
                .buffer()
                .set_text(side.as_ref().map_or("", |s| s.text.as_str()));
        }
        let buffer = result_pane.view.buffer();
        buffer.begin_irreversible_action();
        buffer.set_text(&result);
        buffer.end_irreversible_action();
        buffer.place_cursor(&buffer.start_iter());
        // 構文の色（4 つの欄とも。Result は書き換えたら付け直す）。
        for pane in [&current, &incoming, &base, &result_pane] {
            pane.color_syntax(path);
        }
        let originals = regions(&result)
            .into_iter()
            .map(|r| (r.current, r.incoming))
            .collect();

        let this = Rc::new(Self {
            root,
            window: RefCell::default(),
            popout: popout.clone(),
            window_done: Cell::new(false),
            bands,
            arrows: Default::default(),
            actions,
            workdir: repo.paths().workdir,
            repo,
            path: path.to_owned(),
            current,
            result: result_pane,
            incoming,
            base,
            sides,
            originals,
            conflicts: RefCell::default(),
            original_of: RefCell::default(),
            selected: Cell::new(0),
            saved: RefCell::new(result),
            syncing: Cell::new(false),
            reparse: RefCell::default(),
            position,
            note,
            buttons,
            accept_base,
            on_resolved: RefCell::new(Rc::new(|| {})),
            on_reload: RefCell::default(),
            on_pop_out: RefCell::default(),
        });
        this.update_conflicts();
        let weak = Rc::downgrade(&this);
        let with = move |f: fn(&Rc<Self>)| {
            let weak = weak.clone();
            move || {
                if let Some(this) = weak.upgrade() {
                    f(&this);
                }
            }
        };
        let f = with(|t| t.step(-1));
        previous.connect_clicked(move |_| f());
        let f = with(|t| t.step(1));
        next.connect_clicked(move |_| f());
        let f = with(Self::magic_merge);
        magic.connect_clicked(move |_| f());
        let f = with(Self::ai_resolve);
        ai_resolve.connect_clicked(move |_| f());
        let f = with(Self::ai_explain);
        ai_explain.connect_clicked(move |_| f());
        crate::assist::auto_click(&ai_resolve, "resolve");
        crate::assist::auto_click(&ai_explain, "explain-conflict");
        for (button, choice) in accept_buttons {
            let weak = Rc::downgrade(&this);
            button.connect_clicked(move |_| {
                if let Some(this) = weak.upgrade() {
                    this.resolve(this.selected.get(), choice);
                }
            });
        }
        let weak = Rc::downgrade(&this);
        base_toggle.connect_toggled(move |b| {
            if let Some(this) = weak.upgrade() {
                let shown = b.is_active();
                this.base.root.set_visible(shown);
                if shown {
                    // 隠れている間はスクロールできないので、大きさが決まってから Result に揃える（macOS 版は
                    // 隠れていても揃っている）。
                    let weak = Rc::downgrade(&this);
                    glib::timeout_add_local_once(std::time::Duration::from_millis(30), move || {
                        if let Some(this) = weak.upgrade() {
                            this.scrolled(3);
                        }
                    });
                }
            }
        });
        let f = with(|t| t.save(false));
        save.connect_clicked(move |_| f());
        let f = with(Self::save_and_resolve);
        resolve.connect_clicked(move |_| f());
        if let Some(button) = banner_resolve {
            let f = with(Self::save_and_resolve);
            button.connect_clicked(move |_| f());
        }
        if let Some(button) = banner_forget {
            let weak = Rc::downgrade(&this);
            button.connect_clicked(move |_| {
                let Some(this) = weak.upgrade() else { return };
                let reload = this.on_reload.borrow().clone();
                // 別の窓のエディタも、開いた worktree で。失敗したら、編集中の Result を残す（読み直さない）。
                this.actions.perform_in(
                    this.repo.clone(),
                    vec![serde_json::json!({ "op": "forgetResolution", "path": this.path })],
                    move |reply| {
                        if !reply["error"].is_string()
                            && let Some(f) = &reload
                        {
                            f();
                        }
                    },
                );
            });
        }

        let weak = Rc::downgrade(&this);
        popout.connect_clicked(move |_| {
            let f = weak.upgrade().and_then(|t| t.on_pop_out.borrow().clone());
            if let Some(f) = f {
                f();
            }
        });

        // キー: Alt+↑↓ でコンフリクトの間を移り（macOS 版の ⌥⌘↑↓。Ctrl+Alt+↑↓ は GNOME がワークスペースの切り替えに使う）、Ctrl+Return で保存して解決済みにする。
        // エディタの中にフォーカスがあるときだけ（埋め込んだ Working Copy では、外の Ctrl+Return はコミット）。
        // Result の欄より先に受ける。
        let keys = gtk::ShortcutController::new();
        keys.set_scope(gtk::ShortcutScope::Local);
        keys.set_propagation_phase(gtk::PropagationPhase::Capture);
        let add = |trigger: &str, f: Box<dyn Fn()>| {
            keys.add_shortcut(gtk::Shortcut::new(
                gtk::ShortcutTrigger::parse_string(trigger),
                Some(gtk::CallbackAction::new(move |_, _| {
                    f();
                    glib::Propagation::Stop
                })),
            ));
        };
        add("<Alt>Up", Box::new(with(|t| t.step(-1))));
        add("<Alt>Down", Box::new(with(|t| t.step(1))));
        add("<Control>Return", Box::new(with(Self::save_and_resolve)));
        add("<Control>KP_Enter", Box::new(with(Self::save_and_resolve)));
        this.root.add_controller(keys);

        // Result を書き換えたら、少し待ってからコンフリクトを読み直す。
        let weak = Rc::downgrade(&this);
        this.result.view.buffer().connect_changed(move |_| {
            let Some(this) = weak.upgrade() else { return };
            if let Some(id) = this.reparse.take() {
                id.remove();
            }
            let weak = Rc::downgrade(&this);
            let id =
                glib::timeout_add_local_once(std::time::Duration::from_millis(250), move || {
                    if let Some(this) = weak.upgrade() {
                        this.reparse.take();
                        this.update_conflicts();
                        this.result.color_syntax(&this.path);
                    }
                });
            this.reparse.replace(Some(id));
        });
        // 欄でクリックした位置のコンフリクトを選ぶ。
        for side in 0..4 {
            let weak = Rc::downgrade(&this);
            this.pane(side)
                .view
                .buffer()
                .connect_cursor_position_notify(move |_| {
                    if let Some(this) = weak.upgrade() {
                        this.select_at_cursor(side);
                    }
                });
        }
        // どれかの欄をスクロールしたら、ほかの欄を揃え、帯を描き直す。
        for side in 0..4 {
            let weak = Rc::downgrade(&this);
            this.pane(side)
                .scrolled
                .vadjustment()
                .connect_value_changed(move |_| {
                    if let Some(this) = weak.upgrade() {
                        this.scrolled(side);
                        this.redraw_bands();
                    }
                });
            // 行を並べ直したら（折り返す・幅が変わった・裏で行の高さが決まった）、帯の位置も変わる。
            let weak = Rc::downgrade(&this);
            this.pane(side)
                .scrolled
                .vadjustment()
                .connect_changed(move |_| {
                    if let Some(this) = weak.upgrade() {
                        this.redraw_bands();
                    }
                });
        }
        Self::connect_bands(&this);
        Self::follow_theme(&this);
        Self::follow_wrap(&this);
        this
    }

    /// 「長い行を折り返す」を切り替えたら、どの欄も折り返し直す（Result の一番上の行を保ち、ほかの欄を揃える）。
    fn follow_wrap(this: &Rc<Self>) {
        let weak = Rc::downgrade(this);
        crate::settings::connect_changed_while(&this.root, move |key| {
            let Some(this) = weak.upgrade().filter(|_| key == crate::diff::WRAP_LINES) else {
                return;
            };
            let top = this.result.top_line();
            let mode = wrap_mode();
            for side in 0..4 {
                this.pane(side).view.set_wrap_mode(mode);
            }
            // 並べ直してから戻す。
            let weak = Rc::downgrade(&this);
            glib::idle_add_local_once(move || {
                if let Some(this) = weak.upgrade() {
                    this.result.scroll_to_line(top);
                    this.scrolled(3);
                    this.redraw_bands();
                }
            });
        });
    }

    /// 欄の番号: 0 Current、1 Incoming、2 Base、3 Result。
    fn pane(&self, side: usize) -> &Pane {
        match side {
            0 => &self.current,
            1 => &self.incoming,
            2 => &self.base,
            _ => &self.result,
        }
    }

    /// 開いたとき（作ったあと一度だけ）: 間違えようのないコンフリクトを解く（設定で切れる）。スクロールはしない
    /// （ファイルの先頭から。macOS 版と同じ）。
    pub fn opened(this: &Rc<Self>, auto_magic: bool) {
        if auto_magic && crate::settings::bool(crate::settings::AUTO_MAGIC_MERGE) {
            let solved = this.apply_magic(MagicRules::Safe);
            if solved > 0 {
                this.note.set_text(&tr!(
                    "Resolved {count} when opened (Ctrl+Z to undo).",
                    count = solved
                ));
            }
        }
        if let Some(choice) = ACCEPT_ONCE.with(|a| a.take()) {
            this.resolve(this.selected.get(), choice);
        }
    }

    /// Result を読み直して、残っているコンフリクトと左右の欄との対応を決め、強調し直す。
    fn update_conflicts(&self) {
        let found = regions(&self.result.text());
        // 最初のどのコンフリクトに当たるか（手で書き換えたものも、前後と片側から結ぶ）。
        let sides: Vec<_> = found
            .iter()
            .map(|c| (c.current.clone(), c.incoming.clone()))
            .collect();
        let original_of = conflict::match_originals(&self.originals, &sides);
        let count = found.len();
        self.conflicts.replace(found);
        self.original_of.replace(original_of);
        self.selected
            .set(self.selected.get().min(count.saturating_sub(1)));
        self.refresh();
    }

    fn refresh(&self) {
        let conflicts = self.conflicts.borrow();
        let original_of = self.original_of.borrow();
        let selected = self.selected.get();
        self.position.set_text(&if conflicts.is_empty() {
            tr!("No conflicts")
        } else {
            tr!(
                "Conflict {index} of {count}",
                index = selected + 1,
                count = conflicts.len()
            )
        });
        for b in &self.buttons {
            b.set_sensitive(!conflicts.is_empty());
        }
        // 共通の祖先は、対応のわかるコンフリクトでだけ選べる。
        if let Some(b) = &self.accept_base {
            b.set_sensitive(!conflicts.is_empty() && original_of[selected].is_some());
        }
        // 解決済み（Result に残っていない）のコンフリクトは、左右の欄で薄くする。
        let chosen = original_of.get(selected).copied().flatten();
        for (side, pane) in [&self.current, &self.incoming, &self.base]
            .into_iter()
            .enumerate()
        {
            pane.clear();
            let Some(s) = &self.sides[side] else { continue };
            for (j, &r) in s.regions.iter().enumerate() {
                let live = original_of.contains(&Some(j));
                pane.tag(
                    if chosen == Some(j) {
                        "selected"
                    } else if live {
                        "conflict"
                    } else {
                        "resolved"
                    },
                    r,
                );
            }
        }
        self.result.clear();
        for (i, c) in conflicts.iter().enumerate() {
            self.result.tag(
                if i == selected {
                    "selected"
                } else {
                    "conflict"
                },
                c.lines,
            );
        }
        drop((conflicts, original_of));
        self.redraw_bands();
    }

    /// Result と欄 `side` の、対応する行の区切り（Result の行, 欄の行）。
    fn anchors(&self, side: usize) -> (Vec<usize>, Vec<usize>) {
        let (mut r, mut s) = (vec![0], vec![0]);
        let Some(regions) = self
            .sides
            .get(side)
            .and_then(|s| s.as_ref())
            .map(|s| &s.regions)
        else {
            return (r, s);
        };
        let conflicts = self.conflicts.borrow();
        for (i, c) in conflicts.iter().enumerate() {
            let Some(j) = self.original_of.borrow()[i] else {
                continue;
            };
            let Some(&(s0, s1)) = regions.get(j) else {
                continue;
            };
            // 前の区切りより後ろのものだけ（順が入れ替わった対応は使わない）。
            if c.lines.0 < *r.last().unwrap() || s0 < *s.last().unwrap() {
                continue;
            }
            r.extend([c.lines.0, c.lines.1]);
            s.extend([s0, s1]);
        }
        (r, s)
    }

    fn scrolled(&self, source: usize) {
        if self.syncing.replace(true) {
            return;
        }
        let top = self.pane(source).top_line();
        // 一度 Result の行に直してから、ほかの欄の行にする。
        let line = if source == 3 {
            top
        } else {
            let (r, s) = self.anchors(source);
            map(top, &s, &r)
        };
        for side in 0..3 {
            if side != source {
                let (r, s) = self.anchors(side);
                self.pane(side).scroll_to_line(map(line, &r, &s));
            }
        }
        if source != 3 {
            self.result.scroll_to_line(line);
        }
        self.syncing.set(false);
    }

    /// 選んだコンフリクトが Result の上から 3 分の 1 あたりに来るようにスクロールする（ほかの欄は揃う）。
    fn reveal(&self) {
        let Some(c) = self.conflicts.borrow().get(self.selected.get()).cloned() else {
            return;
        };
        let iter = self.result.line_iter(c.lines.0);
        let (top, _) = self.result.view.line_yrange(&iter);
        let adj = self.result.scrolled.vadjustment();
        let y = top as f64 - adj.page_size() / 3.0;
        adj.set_value(y.clamp(0.0, (adj.upper() - adj.page_size()).max(0.0)));
        self.scrolled(3);
    }

    fn step(&self, by: isize) {
        let count = self.conflicts.borrow().len() as isize;
        if count == 0 {
            return;
        }
        self.selected
            .set((self.selected.get() as isize + by).rem_euclid(count) as usize);
        self.refresh();
        self.reveal();
    }

    fn select_at_cursor(&self, side: usize) {
        if self.syncing.get() {
            return;
        }
        let line = self.pane(side).cursor_line();
        let index = if side == 3 {
            self.conflicts
                .borrow()
                .iter()
                .position(|c| c.lines.0 <= line && line < c.lines.1)
        } else {
            self.sides[side].as_ref().and_then(|s| {
                let j = s
                    .regions
                    .iter()
                    .position(|&(a, b)| a <= line && line < b.max(a + 1))?;
                self.original_of.borrow().iter().position(|&o| o == Some(j))
            })
        };
        if let Some(index) = index
            && index != self.selected.get()
        {
            self.selected.set(index);
            self.refresh();
        }
    }

    /// Result の変わった所だけを置き換える（Undo の 1 歩になる）。
    fn replace(&self, new: &str) {
        let buffer = self.result.view.buffer();
        let old = self.result.text();
        let (a, b): (Vec<char>, Vec<char>) = (old.chars().collect(), new.chars().collect());
        let prefix = a.iter().zip(&b).take_while(|(x, y)| x == y).count();
        let suffix = a[prefix..]
            .iter()
            .rev()
            .zip(b[prefix..].iter().rev())
            .take_while(|(x, y)| x == y)
            .count();
        let replacement: String = b[prefix..b.len() - suffix].iter().collect();
        buffer.begin_user_action();
        let mut start = buffer.iter_at_offset(prefix as i32);
        let mut end = buffer.iter_at_offset((a.len() - suffix) as i32);
        buffer.delete(&mut start, &mut end);
        buffer.insert(&mut start, &replacement);
        buffer.end_user_action();
    }

    /// `index` 番目のコンフリクトを `choice` で解決する。
    fn resolve(&self, index: usize, choice: Choice) {
        if index >= self.conflicts.borrow().len() {
            return;
        }
        let text = self.result.text();
        // 解けなければ知らせる（macOS 版と同じく、コアの `resolveText` と同じ理由の文で）。
        let Some(resolved) = conflict::resolve(text.as_bytes(), index, choice) else {
            // エディタのある窓に出す（別の窓に出していても）。
            let dialog = gtk::AlertDialog::builder()
                .message(tr!("That conflict no longer exists"))
                .modal(true)
                .build();
            dialog.show(self.parent_window().as_ref());
            return;
        };
        self.replace(&String::from_utf8_lossy(&resolved));
        self.selected.set(index);
        self.update_conflicts();
        self.reveal();
    }

    /// ✨ Magic Merge: 決まった規則で解けるコンフリクトをまとめて解く。
    fn magic_merge(this: &Rc<Self>) {
        let solved = this.apply_magic(MagicRules::All);
        this.note.set_text(&if solved == 0 {
            tr!("Nothing to resolve")
        } else {
            tr!(
                "Resolved {count} (Ctrl+Z undoes them one at a time).",
                count = solved
            )
        });
        if solved > 0 {
            this.reveal();
        }
    }

    /// Magic Merge をコンフリクト 1 つずつかける（それぞれ別の Undo にする）。後ろから解くので、前の番号は
    /// 変わらない。解いた数を返す。
    fn apply_magic(&self, rules: MagicRules) -> usize {
        let count = self.conflicts.borrow().len();
        let mut solved = 0;
        for index in (0..count).rev() {
            let text = self.result.text();
            let (merged, resolved) = conflict::magic(text.as_bytes(), rules, Some(index));
            if resolved > 0 {
                self.replace(&String::from_utf8_lossy(&merged));
                solved += 1;
            }
        }
        if solved > 0 {
            self.update_conflicts();
        }
        solved
    }

    /// Mark Resolved: Result を保存してから解決済みにする（コンフリクトが残っていれば確かめる）。Working Copy の帯の
    /// Mark Resolved も、保存していない Result があればこれを使う。
    pub fn save_and_resolve(this: &Rc<Self>) {
        let remaining = this.conflicts.borrow().len();
        if remaining == 0 {
            this.save(true);
            return;
        }
        let this = this.clone();
        glib::spawn_future_local(async move {
            // ほかの確認と同じシートで（Return で Mark Resolved、Esc で取り消す。macOS 版と同じ）。
            let sheet = crate::sheets::Sheet::unnamed(
                this.parent_window().as_ref(),
                &tr!(
                    "Mark as resolved with {count} conflicts left?",
                    count = remaining
                ),
                &tr!("The conflict markers stay in the file."),
            );
            sheet.buttons(&tr!("Mark Resolved"), false, None);
            if sheet.run().await == crate::sheets::Response::Ok {
                this.save(true);
            }
        });
    }

    /// Result を書く（Undo できる）。`stage` なら解決済みにして閉じる。失敗は `Actions` が知らせる。
    fn save(self: &Rc<Self>, stage: bool) {
        let text = self.result.text();
        let command = json!({ "op": "saveMerge", "path": self.path, "text": text, "stage": stage });
        let weak = Rc::downgrade(self);
        self.actions
            .perform_in(self.repo.clone(), vec![command], move |reply| {
                let Some(this) = weak.upgrade() else { return };
                if reply["ok"].as_bool() != Some(true) {
                    return;
                }
                this.saved.replace(text);
                if stage {
                    let f = this.on_resolved.borrow().clone();
                    f();
                }
            });
    }
}

/// テキスト全体の UTF-16 の位置の色を、文字（Unicode のスカラー値）の位置に直す（GtkTextBuffer の位置）。
fn char_spans(text: &str, spans: &[amonhen_layout::SyntaxSpan]) -> Vec<(u32, u32, u8)> {
    if spans.is_empty() {
        return Vec::new();
    }
    // UTF-16 の位置ごとの文字の位置（サロゲートの後半は同じ文字）。
    let mut char_at = Vec::with_capacity(text.len() + 1);
    for (i, c) in text.chars().enumerate() {
        for _ in 0..c.len_utf16() {
            char_at.push(i as u32);
        }
    }
    let total = text.chars().count() as u32;
    char_at.push(total);
    let at = |unit: u32| char_at.get(unit as usize).copied().unwrap_or(total);
    spans
        .iter()
        .map(|s| (at(s.start), at(s.end), s.kind))
        .filter(|(a, b, _)| a < b)
        .collect()
}

// 列の間の帯（macOS 版の `ConflictBand`）: コンフリクトごとに、左右の欄の行範囲と Result の行範囲を曲線で
// つなぎ、欄の側にその側で解決する矢印（≫・≪）を出す。
impl Editor {
    fn band_area() -> gtk::DrawingArea {
        let area = gtk::DrawingArea::new();
        area.set_content_width(40);
        area.set_vexpand(true);
        area
    }

    /// 帯と、欄の見出しと同じ高さの空き（帯の上端を文字の欄の上端に揃える）。
    fn band_column(area: &gtk::DrawingArea) -> gtk::Box {
        let spacer = gtk::Label::new(Some(" "));
        spacer.add_css_class("heading");
        spacer.add_css_class("caption");
        let b = gtk::Box::new(gtk::Orientation::Vertical, 2);
        b.append(&spacer);
        b.append(area);
        b
    }

    /// マーカーの残っていないファイルの案内の帯と、その Mark Resolved のボタン（macOS 版と同じ）。
    fn without_markers_banner(text: &str) -> (gtk::Box, gtk::Button) {
        // macOS 版と同じく、窓の幅いっぱいの橙の帯（高さ 30）に、橙の ✓ の丸・小さな字の案内・小さな Mark Resolved。
        let icon = crate::icon::Icon::default();
        icon.set(crate::icon::Kind::CheckCircle, false);
        icon.add_css_class("merge-without-markers-icon");
        icon.set_valign(gtk::Align::Center);
        let label = gtk::Label::new(Some(text));
        label.add_css_class("caption");
        label.set_xalign(0.0);
        label.set_hexpand(true);
        label.set_ellipsize(gtk::pango::EllipsizeMode::End);
        label.set_tooltip_text(Some(text));
        let b = gtk::Box::new(gtk::Orientation::Horizontal, 6);
        b.add_css_class("merge-without-markers");
        b.append(&icon);
        b.append(&label);
        let resolve = gtk::Button::with_label(&tr!("Mark Resolved"));
        resolve.set_valign(gtk::Align::Center);
        b.append(&resolve);
        let css = gtk::CssProvider::new();
        css.load_from_string(
            ".merge-without-markers { background: alpha(#e66100, 0.14); min-height: 30px; padding: 0 10px; } \
             .merge-without-markers-icon { color: #e66100; } \
             .merge-without-markers button { min-height: 0; padding: 2px 10px; font-size: smaller; }",
        );
        gtk::style_context_add_provider_for_display(
            &b.display(),
            &css,
            gtk::STYLE_PROVIDER_PRIORITY_APPLICATION,
        );
        (b, resolve)
    }

    fn redraw_bands(&self) {
        for b in &self.bands {
            b.queue_draw();
        }
    }

    /// 欄 `pane` の行 `line` の上端の、帯 `band` の中の y（見えている範囲の外なら外の値）。
    fn band_y(pane: &Pane, line: usize, band: &gtk::DrawingArea) -> Option<f64> {
        let buffer = pane.view.buffer();
        let lines = buffer.line_count().max(1) as usize;
        let y = if line < lines {
            pane.view.line_yrange(&pane.line_iter(line)).0
        } else {
            let (top, height) = pane.view.line_yrange(&buffer.end_iter());
            top + height
        };
        let (_, wy) = pane
            .view
            .buffer_to_window_coords(gtk::TextWindowType::Widget, 0, y);
        pane.view
            .compute_point(band, &gtk::graphene::Point::new(0.0, wy as f32))
            .map(|p| p.y() as f64)
    }

    /// 帯 `index`（0 左、1 右）を描く。
    fn draw_band(&self, index: usize, cr: &gtk::cairo::Context, width: f64, height: f64) {
        let band = &self.bands[index];
        let ours = index == 0;
        let (pane, side) = if ours {
            (&self.current, &self.sides[0])
        } else {
            (&self.incoming, &self.sides[1])
        };
        let mut arrows = self.arrows[index].borrow_mut();
        arrows.clear();
        let Some(side) = side else { return };
        let hue = crate::theme::diff_color_now(if ours {
            DiffColor::Current
        } else {
            DiffColor::Incoming
        });
        let color = (hue.red() as f64, hue.green() as f64, hue.blue() as f64);
        let conflicts = self.conflicts.borrow();
        let original_of = self.original_of.borrow();
        let layout = pangocairo::functions::create_layout(cr);
        let mut font = gtk::pango::FontDescription::new();
        font.set_weight(gtk::pango::Weight::Bold);
        font.set_absolute_size(13.0 * gtk::pango::SCALE as f64);
        layout.set_font_description(Some(&font));
        layout.set_text(if ours { "≫" } else { "≪" });
        let (aw, ah) = layout.pixel_size();
        let (aw, ah) = (aw as f64, ah as f64);
        for (i, c) in conflicts.iter().enumerate() {
            let Some(Some(j)) = original_of.get(i) else {
                continue;
            };
            let Some(&(s0, s1)) = side.regions.get(*j) else {
                continue;
            };
            let (Some(sy0), Some(sy1), Some(ry0), Some(ry1)) = (
                Self::band_y(pane, s0, band),
                Self::band_y(pane, s1, band),
                Self::band_y(&self.result, c.lines.0, band),
                Self::band_y(&self.result, c.lines.1, band),
            ) else {
                continue;
            };
            let sy1 = sy1.max(sy0 + 2.0);
            // 左の帯は左が欄・右が Result、右の帯はその逆。
            let (l0, l1, r0, r1) = if ours {
                (sy0, sy1, ry0, ry1)
            } else {
                (ry0, ry1, sy0, sy1)
            };
            if l1.max(r1) < 0.0 || l0.min(r0) > height {
                continue;
            }
            let w = width;
            cr.move_to(0.0, l0);
            cr.curve_to(w / 2.0, l0, w / 2.0, r0, w, r0);
            cr.line_to(w, r1);
            cr.curve_to(w / 2.0, r1, w / 2.0, l1, 0.0, l1);
            cr.close_path();
            let selected = i == self.selected.get();
            cr.set_source_rgba(
                color.0,
                color.1,
                color.2,
                if selected { 0.35 } else { 0.16 },
            );
            let _ = cr.fill_preserve();
            cr.set_source_rgba(color.0, color.1, color.2, 0.5);
            cr.set_line_width(1.0);
            let _ = cr.stroke();
            // 欄の側の上端に、その側で解決する矢印。
            let x = if ours { 2.0 } else { w - aw - 2.0 };
            cr.set_source_rgb(color.0, color.1, color.2);
            cr.move_to(x, sy0);
            pangocairo::functions::show_layout(cr, &layout);
            arrows.push((x - 4.0, sy0 - 2.0, aw + 8.0, ah + 4.0, i));
        }
    }

    /// 帯 `index` の (x, y) にある矢印のコンフリクト。
    fn arrow_at(&self, index: usize, x: f64, y: f64) -> Option<usize> {
        self.arrows[index]
            .borrow()
            .iter()
            .find(|(ax, ay, w, h, _)| x >= *ax && x < ax + w && y >= *ay && y < ay + h)
            .map(|a| a.4)
    }

    /// 配色テーマ・外観が変わったら、欄のコンフリクトと帯を塗り直す。
    fn follow_theme(this: &Rc<Self>) {
        let retint = {
            let weak = Rc::downgrade(this);
            move || {
                let Some(this) = weak.upgrade() else { return };
                for pane in [&this.current, &this.result, &this.incoming, &this.base] {
                    pane.tint();
                }
                for band in &this.bands {
                    band.queue_draw();
                }
            }
        };
        let r = retint.clone();
        crate::settings::connect_changed_while(&this.root, move |key| {
            if matches!(
                key,
                crate::theme::SYNTAX_THEME_LIGHT
                    | crate::theme::SYNTAX_THEME_DARK
                    | crate::theme::IMPORTED_SYNTAX_THEMES
                    | crate::theme::DIFF_STANDARD_COLORS
            ) {
                r();
            }
        });
        let weak = this.root.downgrade();
        let id = adw::StyleManager::default().connect_dark_notify(move |_| retint());
        // 欄がなくなったら、外観の知らせを外す。
        let id = RefCell::new(Some(id));
        weak.upgrade().inspect(|root| {
            root.connect_destroy(move |_| {
                if let Some(id) = id.borrow_mut().take() {
                    adw::StyleManager::default().disconnect(id);
                }
            });
        });
    }

    fn connect_bands(this: &Rc<Self>) {
        for index in 0..2 {
            let band = &this.bands[index];
            let weak = Rc::downgrade(this);
            band.set_draw_func(move |_, cr, w, h| {
                if let Some(this) = weak.upgrade() {
                    this.draw_band(index, cr, w as f64, h as f64);
                }
            });
            // ≫・≪ を押したら、その側で解決する。
            let click = gtk::GestureClick::new();
            let weak = Rc::downgrade(this);
            click.connect_pressed(move |_, _, x, y| {
                let Some(this) = weak.upgrade() else { return };
                if let Some(i) = this.arrow_at(index, x, y) {
                    this.resolve(
                        i,
                        if index == 0 {
                            Choice::Ours
                        } else {
                            Choice::Theirs
                        },
                    );
                }
            });
            band.add_controller(click);
            let motion = gtk::EventControllerMotion::new();
            let weak = Rc::downgrade(this);
            motion.connect_motion(move |m, x, y| {
                let Some(this) = weak.upgrade() else { return };
                let over = this.arrow_at(index, x, y).is_some();
                if let Some(w) = m.widget() {
                    w.set_cursor_from_name(over.then_some("pointer"));
                }
            });
            band.add_controller(motion);
            // 欄の大きさが変わったら（Base を出す・窓の大きさ）描き直す。
            let weak = Rc::downgrade(this);
            band.connect_resize(move |_, _, _| {
                if let Some(this) = weak.upgrade() {
                    this.redraw_bands();
                }
            });
        }
    }
}

// AI: 選んだコンフリクトの解消の提案と、両側の意図の解説（どちらも macOS 版と同じく窓で。提案は「Result に入れる」で
// 採用する）。
impl Editor {
    /// 選んだコンフリクトの両側と、共通の祖先の中身（と、その時の Result のコンフリクト）。
    fn selected_texts(&self) -> Option<(Region, String)> {
        let conflicts = self.conflicts.borrow();
        let index = self.selected.get();
        let c = conflicts.get(index)?.clone();
        let mut base = String::new();
        if let (Some(Some(j)), Some(side)) = (self.original_of.borrow().get(index), &self.sides[2])
            && let Some(&(start, end)) = side.regions.get(*j)
        {
            let lines: Vec<&str> = side.text.split('\n').collect();
            let (start, end) = (start.min(lines.len()), end.min(lines.len()));
            base = lines[start..end].join("\n");
        }
        Some((c, base))
    }

    fn workdir(&self) -> Option<std::path::PathBuf> {
        self.workdir.clone()
    }

    fn ai_variables(&self, c: &Region, base: String) -> amonhen_assist::Variables {
        crate::assist::variables([
            ("path", self.path.clone()),
            ("ours", c.current.clone()),
            ("theirs", c.incoming.clone()),
            ("base", base),
        ])
    }

    /// 両側が何をしようとしているかを解説する（窓で）。
    fn ai_explain(this: &Rc<Self>) {
        let Some((c, base)) = this.selected_texts() else {
            this.root.error_bell();
            return;
        };
        let vars = this.ai_variables(&c, base);
        let (workdir, path) = (this.workdir(), this.path.clone());
        let parent = this.parent_window();
        glib::spawn_future_local(async move {
            let key = crate::assist::repository_key(workdir.as_deref());
            let summary = tr!("One conflict in {path}", path = path);
            if !crate::assist::confirm(parent.as_ref(), &key, &summary).await {
                return;
            }
            let p = parent.clone();
            crate::assist::panel(
                parent.as_ref(),
                &tr!("Conflict Explanation"),
                workdir.clone(),
                None,
                None,
                crate::assist::work(move |run: crate::assist::Run| {
                    crate::assist::run_with(
                        p.clone(),
                        amonhen_assist::Purpose::ExplainConflict,
                        vars.clone(),
                        workdir.clone(),
                        run,
                    )
                }),
            );
        });
    }

    /// 解消の提案を頼み、窓で見せる。形の違う返事・マーカーの残る提案は失敗として見せる（Regenerate で
    /// キャッシュを使わずに聞き直せる）。「Result に入れる」で、そのコンフリクトを提案で置き換える。
    fn ai_resolve(this: &Rc<Self>) {
        let Some((c, base)) = this.selected_texts() else {
            this.root.error_bell();
            return;
        };
        let vars = this.ai_variables(&c, base);
        let (workdir, path) = (this.workdir(), this.path.clone());
        let parent = this.parent_window();
        let weak = Rc::downgrade(this);
        glib::spawn_future_local(async move {
            let key = crate::assist::repository_key(workdir.as_deref());
            let summary = tr!("One conflict in {path}", path = path);
            if !crate::assist::confirm(parent.as_ref(), &key, &summary).await {
                return;
            }
            // 返事を読めたら、ここに入れる（「Result に入れる」で使う）。
            let found: Rc<RefCell<Option<amonhen_assist::Proposal>>> = Rc::default();
            let f = found.clone();
            let on_use: crate::assist::OnText = Rc::new(move |_| {
                let proposal = f.borrow().clone();
                if let (Some(this), Some(proposal)) = (weak.upgrade(), proposal) {
                    this.accept_proposal(&c, &proposal);
                }
            });
            let p = parent.clone();
            crate::assist::panel(
                parent.as_ref(),
                &tr!("Conflict Resolution"),
                workdir.clone(),
                Some(&tr!("Put in Result")),
                Some(on_use),
                crate::assist::work(move |run: crate::assist::Run| {
                    let (found, vars, workdir, p) =
                        (found.clone(), vars.clone(), workdir.clone(), p.clone());
                    async move {
                        found.replace(None);
                        let raw = crate::assist::run_with(
                            p,
                            amonhen_assist::Purpose::ResolveConflict,
                            vars,
                            workdir,
                            run,
                        )
                        .await?;
                        let proposal = amonhen_assist::Proposal::parse(&raw).ok_or_else(|| {
                            format!(
                                "{}\n\n{raw}",
                                tr!("Couldn’t read the reply (not JSON in the expected shape):")
                            )
                        })?;
                        if proposal.has_markers() {
                            return Err(format!(
                                "{}\n\n{}",
                                tr!("The suggestion still has conflict markers. Try again."),
                                proposal.text
                            ));
                        }
                        let shown = format!(
                            "{}\n\n{}\n{}",
                            tr!(
                                "Reason: {reason}",
                                reason = proposal.reason.clone().unwrap_or_else(|| tr!("(none)"))
                            ),
                            tr!("── Suggestion ──"),
                            proposal.text
                        );
                        found.replace(Some(proposal));
                        Ok(shown)
                    }
                }),
            );
        });
    }

    /// 提案で、そのコンフリクト（マーカーを含む行）を置き換える（Undo で戻せる）。コンフリクトが動いていれば
    /// 中身で探し直す。
    fn accept_proposal(&self, original: &Region, proposal: &amonhen_assist::Proposal) {
        let found = {
            let conflicts = self.conflicts.borrow();
            conflicts
                .iter()
                .find(|c| c.current == original.current && c.incoming == original.incoming)
                .or_else(|| conflicts.iter().find(|c| c.lines == original.lines))
                .map(|c| c.lines)
        };
        let Some((start, end)) = found else {
            self.root.error_bell();
            return;
        };
        let old = self.result.text();
        let mut lines: Vec<&str> = old.split('\n').collect();
        let (start, end) = (start.min(lines.len()), end.min(lines.len()));
        let mut replacement: Vec<&str> = proposal.text.split('\n').collect();
        if replacement.last() == Some(&"") {
            replacement.pop();
        }
        lines.splice(start..end, replacement);
        self.replace(&lines.join("\n"));
        self.update_conflicts();
        self.note
            .set_text(&tr!("Put in the AI’s suggestion (Ctrl+Z to undo)."));
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn span(start: u32, end: u32, kind: u8) -> amonhen_layout::SyntaxSpan {
        amonhen_layout::SyntaxSpan {
            row: 0,
            start,
            end,
            kind,
            _pad: [0; 3],
        }
    }

    /// 知らせ先がなくなった（false を返した）ものは、次からは呼ばない（タブを閉じても残り続けない）。
    #[test]
    fn drops_closed_listeners_that_are_gone() {
        let calls = Rc::new(Cell::new(0));
        let alive = Rc::new(());
        let (c, a) = (calls.clone(), Rc::downgrade(&alive));
        connect_window_closed(move |_, _| {
            c.set(c.get() + 1);
            a.upgrade().is_some()
        });
        notify_closed(None, "a");
        assert_eq!(calls.get(), 1);
        drop(alive);
        notify_closed(None, "a");
        assert_eq!(calls.get(), 2);
        notify_closed(None, "a");
        assert_eq!(calls.get(), 2);
        assert_eq!(CLOSED.with(|c| c.borrow().len()), 0);
    }

    /// UTF-16 の位置を文字の位置に直す（😀 は UTF-16 で 2、文字では 1）。
    #[test]
    fn converts_utf16_spans_to_chars() {
        let text = "a😀b é";
        let spans = [span(0, 1, 1), span(3, 4, 2), span(5, 6, 3), span(9, 12, 4)];
        assert_eq!(
            char_spans(text, &spans),
            vec![(0, 1, 1), (2, 3, 2), (4, 5, 3)]
        );
    }
}
