//! 操作の前の確認（macOS 版の `SyncSheets.swift`。docs/ux.md の「Confirmations and wording」）。外と話す・HEAD や
//! ブランチや作業ツリーを動かす・消す操作は、何が起きるかを窓に付いたシートで見せてから実行する。題は動詞で
//! 始まる問い 1 つ、説明は 2 文まで、ボタンは題の動詞（OK にしない）。取り消せないものだけ赤くし、Return で押さない。
//!
//! GTK にはシートがないので、窓に付いた modal の小さな窓（[`Sheet`]）で出す。

use std::rc::Rc;
use std::sync::Arc;

use amonhen_core::Repository;
use amonhen_model::tr;
use gtk::prelude::*;
use gtk::{gio, glib};
use serde_json::{Value, json};

use crate::actions::Actions;

/// シートの答え。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Response {
    Ok,
    /// 3 つ目のボタン（Push のシートの Pull… など）。
    Other,
    Cancel,
}

/// ボタンの色。
#[derive(Clone, Copy, PartialEq, Eq)]
pub enum Style {
    /// 既定（Return で押す）。
    Suggested,
    /// 取り消せない（赤。Return では押さない）。
    Destructive,
}

/// 窓に付いた確認（題・説明・中身・ボタン）。
pub struct Sheet {
    pub window: gtk::Window,
    pub heading: gtk::Label,
    pub message: gtk::Label,
    body: gtk::Box,
    /// 右寄せのボタン（Cancel と既定のもの）。
    buttons: gtk::Box,
    /// 左端のボタン（Remove… や Other。macOS 版の Spacer の前のもの）。
    left: gtk::Box,
    tx: async_channel::Sender<Response>,
    rx: async_channel::Receiver<Response>,
    /// 答えた後も窓を壊さずに隠す（[`Sheet::reusable`]）。
    reuse: Rc<std::cell::Cell<bool>>,
}

thread_local! {
    /// 窓ごとの、書き込む先の worktree の名前（worktree が 2 つ以上あるときだけ）。
    static WORKTREE_NAMES: std::cell::RefCell<Vec<(glib::WeakRef<gtk::Window>, String)>> =
        std::cell::RefCell::default();
}

/// `window` の確認のシートに出す、書き込む先の worktree の名前（None なら出さない）。
pub fn set_worktree_name(window: &gtk::Window, name: Option<String>) {
    WORKTREE_NAMES.with(|names| {
        let mut names = names.borrow_mut();
        names.retain(|(w, _)| w.upgrade().is_some_and(|w| &w != window));
        if let Some(name) = name {
            names.push((window.downgrade(), name));
        }
    });
}

pub fn worktree_name(window: &gtk::Window) -> Option<String> {
    WORKTREE_NAMES.with(|names| {
        names
            .borrow()
            .iter()
            .find(|(w, _)| w.upgrade().as_ref() == Some(window))
            .map(|(_, n)| n.clone())
    })
}

/// シートの説明: worktree が 2 つ以上あれば、どの worktree に対する操作かを先頭に書く（説明を書き換えるときも
/// これを通す）。
pub fn with_worktree(parent: Option<&gtk::Window>, message: &str) -> String {
    named(parent.and_then(worktree_name).as_deref(), message)
}

/// [`with_worktree`] の、worktree の名前を渡す形（`None` なら書かない）。
fn named(worktree: Option<&str>, message: &str) -> String {
    match worktree {
        Some(name) => {
            let mut text = tr!("In the worktree “{name}”.", name = name);
            if !message.is_empty() {
                text.push('\n');
                text.push_str(message);
            }
            text
        }
        None => message.to_owned(),
    }
}

/// 操作の相手の worktree: 選んだときに書き込む先だったもの。シートの前に読むもの・シートに書く名前・OK で
/// 書くものをこれに揃える（読んでいる間やシートを出している間に書き込む先を替えても。macOS 版は worktree ごとに
/// `Actions` があり、シートはその worktree を書く）。
#[derive(Clone)]
pub struct Target {
    pub repo: Arc<Repository>,
    /// シートに書く worktree の名前（worktree が 1 つなら None）。
    pub worktree: Option<String>,
}

impl Target {
    /// 今の書き込む先。
    pub fn current(actions: &Actions) -> Option<Self> {
        let repo = actions.repo()?;
        let worktree = parent(actions).as_ref().and_then(worktree_name);
        Some(Self { repo, worktree })
    }

    /// この worktree の名前を書いた確認のシート。
    pub fn sheet(&self, parent: Option<&gtk::Window>, title: &str, message: &str) -> Sheet {
        Sheet::unnamed(parent, title, &self.describe(message))
    }

    /// シートの説明（この worktree の名前を先頭に。説明を書き直すときも）。
    pub fn describe(&self, message: &str) -> String {
        named(self.worktree.as_deref(), message)
    }

    /// この worktree の名前を書いて知らせる（[`inform`]）。
    pub async fn inform(&self, parent: Option<&gtk::Window>, title: &str, message: &str) {
        let sheet = self.sheet(parent, title, message);
        sheet.button("OK", Response::Ok, Some(Style::Suggested));
        sheet.run().await;
    }
}

impl Sheet {
    /// 確認のシート。worktree が 2 つ以上あれば、どの worktree に対する操作かを説明の先頭に書く
    /// （docs/ux.md の「Worktrees」）。
    pub fn new(parent: Option<&gtk::Window>, title: &str, message: &str) -> Self {
        Self::unnamed(parent, title, &with_worktree(parent, message))
    }

    /// worktree の名前を書かないシート（worktree そのものの操作など）。
    pub fn unnamed(parent: Option<&gtk::Window>, title: &str, message: &str) -> Self {
        let heading = gtk::Label::new(Some(title));
        heading.add_css_class("title-3");
        heading.set_wrap(true);
        heading.set_max_width_chars(48);
        heading.set_xalign(0.0);
        // 見出しのないシート（macOS 版のテンプレートを書くシートなど）。
        heading.set_visible(!title.is_empty());
        let label = gtk::Label::new(Some(message));
        label.set_wrap(true);
        label.set_max_width_chars(60);
        label.set_xalign(0.0);
        label.set_visible(!message.is_empty());
        let body = gtk::Box::new(gtk::Orientation::Vertical, 10);
        body.append(&heading);
        body.append(&label);
        let buttons = gtk::Box::new(gtk::Orientation::Horizontal, 8);
        buttons.set_halign(gtk::Align::End);
        buttons.set_hexpand(true);
        let left = gtk::Box::new(gtk::Orientation::Horizontal, 8);
        let button_row = gtk::Box::new(gtk::Orientation::Horizontal, 8);
        button_row.set_margin_top(6);
        button_row.append(&left);
        button_row.append(&buttons);
        let content = gtk::Box::new(gtk::Orientation::Vertical, 10);
        content.set_margin_top(18);
        content.set_margin_bottom(18);
        content.set_margin_start(20);
        content.set_margin_end(20);
        content.append(&body);
        content.append(&button_row);
        let window = gtk::Window::builder()
            .modal(true)
            .resizable(false)
            .default_width(480)
            .child(&content)
            .build();
        // 見出しの帯は出さない（シートの形）。
        window.set_titlebar(Some(&gtk::Box::new(gtk::Orientation::Horizontal, 0)));
        window.set_transient_for(parent);
        let (tx, rx) = async_channel::bounded(1);
        let t = tx.clone();
        window.connect_close_request(move |_| {
            let _ = t.try_send(Response::Cancel);
            glib::Propagation::Proceed
        });
        let keys = gtk::EventControllerKey::new();
        let w = window.downgrade();
        keys.connect_key_pressed(move |_, key, _, _| {
            if key == gtk::gdk::Key::Escape
                && let Some(w) = w.upgrade()
            {
                w.close();
                return glib::Propagation::Stop;
            }
            glib::Propagation::Proceed
        });
        window.add_controller(keys);
        window.add_controller(return_presses_default(&window));
        Self {
            window,
            heading,
            message: label,
            body,
            buttons,
            left,
            tx,
            rx,
            reuse: Rc::default(),
        }
    }

    /// 答えた後も窓を隠すだけにして、[`Sheet::ask`] でもう一度出せるようにする（入れたものを残して聞き直す。
    /// 終えたら呼ぶ側が `window.destroy()` する）。
    pub fn reusable(&self) {
        self.reuse.set(true);
        self.window.set_hide_on_close(true);
    }

    /// 大きさを変えられる、広いシートにする（中身を見せるもの。Push のシートなど）。
    pub fn wide(&self, width: i32, height: i32) {
        self.window.set_resizable(true);
        self.window.set_default_size(width, height);
        self.body.set_vexpand(true);
    }

    /// 説明の下に部品を足す。
    pub fn add(&self, widget: &impl IsA<gtk::Widget>) {
        self.body.append(widget);
    }

    /// ボタンを足す（右から Ok、その左に Cancel、さらに左に Other の順に並ぶよう、足した順に左から並べる）。
    pub fn button(&self, label: &str, response: Response, style: Option<Style>) -> gtk::Button {
        let button = gtk::Button::with_label(label);
        match style {
            Some(Style::Suggested) => {
                button.add_css_class("suggested-action");
                self.window.set_default_widget(Some(&button));
            }
            Some(Style::Destructive) => button.add_css_class("destructive-action"),
            None => {}
        }
        let (tx, w, reuse) = (self.tx.clone(), self.window.downgrade(), self.reuse.clone());
        button.connect_clicked(move |_| {
            let _ = tx.try_send(response);
            if let Some(w) = w.upgrade() {
                if reuse.get() {
                    w.set_visible(false);
                } else {
                    w.destroy();
                }
            }
        });
        self.buttons.append(&button);
        button
    }

    /// 押してもシートを閉じない、左端のボタン（シートの上で、さらに確かめるもの）。押したときの動きは呼ぶ側が付ける。
    pub fn side_button(&self, label: &str, style: Option<Style>) -> gtk::Button {
        let button = gtk::Button::with_label(label);
        if style == Some(Style::Destructive) {
            button.add_css_class("destructive-action");
        }
        self.left.append(&button);
        button
    }

    /// よくある形: [Other] Cancel <ok>。
    pub fn buttons(&self, ok: &str, destructive: bool, other: Option<&str>) -> gtk::Button {
        if let Some(other) = other {
            let b = self.button(other, Response::Other, None);
            self.buttons.remove(&b);
            self.left.append(&b);
        }
        self.button(&tr!("Cancel"), Response::Cancel, None);
        self.button(
            ok,
            Response::Ok,
            Some(if destructive {
                Style::Destructive
            } else {
                Style::Suggested
            }),
        )
    }

    /// 出して、答えを待つ。
    pub async fn run(self) -> Response {
        self.ask().await
    }

    /// 出して、答えを待つ（[`Sheet::reusable`] なら、答えた後にもう一度呼べる）。
    pub async fn ask(&self) -> Response {
        self.window.present();
        // 最初の入力がボタンの列に来たら（欄のないシート）、既定のボタンに移す: Return で既定の操作になる（macOS 版の
        // シートと同じ。GTK は並びの最初の Cancel に入力を置くので、そのままだと Return で取り消しになる）。
        let (w, buttons, left) = (
            self.window.downgrade(),
            self.buttons.downgrade(),
            self.left.downgrade(),
        );
        glib::idle_add_local_once(move || {
            let (Some(w), Some(buttons), Some(left)) =
                (w.upgrade(), buttons.upgrade(), left.upgrade())
            else {
                return;
            };
            let Some(default) = w.default_widget() else {
                return;
            };
            let on_buttons = GtkWindowExt::focus(&w).is_none_or(|f| {
                let parent = f.parent();
                parent.as_ref() == Some(buttons.upcast_ref())
                    || parent.as_ref() == Some(left.upcast_ref())
            });
            if on_buttons && default.is_sensitive() {
                default.grab_focus();
            }
        });
        self.rx.recv().await.unwrap_or(Response::Cancel)
    }
}

/// Return で、入力がどこにあっても既定のボタンを押す（macOS 版のシートと同じ。GTK のままでは、ドロップダウンや
/// ラジオに入力があると Return でそれを開く・選ぶだけになる）。文字の欄（自分で既定のボタンに渡すか、改行を入れる）と、
/// 開いたドロップダウンの一覧の中はそのまま。既定のボタンが押せないときは何もしない。
pub fn return_presses_default(window: &gtk::Window) -> gtk::EventControllerKey {
    let keys = gtk::EventControllerKey::new();
    keys.set_propagation_phase(gtk::PropagationPhase::Capture);
    let w = window.downgrade();
    keys.connect_key_pressed(move |_, key, _, state| {
        use gtk::gdk::{Key, ModifierType};
        let Some(w) = w.upgrade() else {
            return glib::Propagation::Proceed;
        };
        if !matches!(key, Key::Return | Key::KP_Enter | Key::ISO_Enter)
            || state.intersects(
                ModifierType::CONTROL_MASK | ModifierType::ALT_MASK | ModifierType::SHIFT_MASK,
            )
        {
            return glib::Propagation::Proceed;
        }
        let Some(default) = w.default_widget() else {
            return glib::Propagation::Proceed;
        };
        if let Some(focus) = GtkWindowExt::focus(&w)
            && (focus.is::<gtk::Text>()
                || focus.is::<gtk::TextView>()
                || focus.ancestor(gtk::Popover::static_type()).is_some())
        {
            return glib::Propagation::Proceed;
        }
        if default.is_sensitive() && default.is_visible() {
            default.activate();
        } else {
            w.error_bell();
        }
        glib::Propagation::Stop
    });
    keys
}

/// 説明の文の行（小さく、薄く）。`lines` 行分の高さを取っておく（答えが来ても大きさを変えない）。
pub fn note(text: &str) -> gtk::Label {
    let l = gtk::Label::new(Some(text));
    l.set_wrap(true);
    l.set_max_width_chars(60);
    l.set_xalign(0.0);
    l.add_css_class("dim-label");
    l.add_css_class("caption");
    l
}

/// 「名前: 部品」の行。
pub fn row(name: &str, widget: &impl IsA<gtk::Widget>) -> gtk::Box {
    let b = gtk::Box::new(gtk::Orientation::Horizontal, 8);
    let l = gtk::Label::new(Some(name));
    l.set_xalign(1.0);
    l.set_width_chars(12);
    b.append(&l);
    b.append(widget);
    b
}

/// 入力欄の表: ラベルを左に、欄を右に（リモートのシートと同じ形。macOS 版の `AlertForm.grid`）。ラベルが空の行
/// （チェックボックスなど）は、欄の列にそろえて置く。
pub fn form(sheet: &Sheet, rows: &[(String, &gtk::Widget)]) {
    // 表にして、ラベルの列の幅をそろえ、欄はどれも残りの幅いっぱいに（行ごとに長さが違わないように）。
    let grid = gtk::Grid::new();
    grid.set_row_spacing(8);
    grid.set_column_spacing(8);
    for (i, (label, widget)) in rows.iter().enumerate() {
        let l = gtk::Label::new(Some(label));
        l.set_xalign(1.0);
        grid.attach(&l, 0, i as i32, 1, 1);
        if widget.is::<gtk::Entry>() {
            widget.set_hexpand(true);
        }
        grid.attach(*widget, 1, i as i32, 1, 1);
    }
    sheet.add(&grid);
}

/// `fields` のどれかが空のあいだ、`button` を押せなくする（空のまま押して何も起きない、をなくす。macOS 版と同じ）。
pub fn require(fields: &[&gtk::Entry], button: &gtk::Button) {
    let weak_fields: Vec<glib::WeakRef<gtk::Entry>> =
        fields.iter().map(|e| e.downgrade()).collect();
    let weak = button.downgrade();
    let update = Rc::new(move || {
        let Some(button) = weak.upgrade() else { return };
        let filled = weak_fields
            .iter()
            .all(|e| e.upgrade().is_some_and(|e| !e.text().trim().is_empty()));
        button.set_sensitive(filled);
    });
    update();
    for field in fields {
        let u = update.clone();
        field.connect_changed(move |_| u());
    }
}

/// 「Undo で戻せます」の文。
pub fn can_undo() -> String {
    tr!("You can Undo this (Ctrl+Alt+Z).")
}

/// 「取り消せません」の文。
pub fn cant_undo() -> String {
    tr!("This can’t be undone.")
}

/// コアの命令を裏で実行し、答え（JSON）を返す。
pub async fn run(repo: &Arc<Repository>, command: Value) -> Value {
    let repo = repo.clone();
    gio::spawn_blocking(move || {
        serde_json::from_str(&repo.run_json(&command.to_string())).unwrap_or_default()
    })
    .await
    .unwrap_or_default()
}

/// `between` の答え: 片側にだけあるコミット（新しい順）。
#[derive(Clone, Default)]
pub struct CommitRange {
    pub count: u64,
    /// (oid, 件名, 作者, 時刻)。
    pub commits: Vec<(String, String, String, i64)>,
}

impl CommitRange {
    fn from(info: &Value) -> Self {
        Self {
            count: info["count"].as_u64().unwrap_or(0),
            commits: info["commits"]
                .as_array()
                .into_iter()
                .flatten()
                .map(|c| {
                    (
                        c["oid"].as_str().unwrap_or_default().to_owned(),
                        c["subject"].as_str().unwrap_or_default().to_owned(),
                        c["author"].as_str().unwrap_or_default().to_owned(),
                        c["time"].as_i64().unwrap_or(0),
                    )
                })
                .collect(),
        }
    }
}

/// `tip` にあって `base` にないコミット。
pub async fn between(repo: &Arc<Repository>, base: &str, tip: &str, limit: u32) -> CommitRange {
    let reply = run(
        repo,
        json!({ "op": "between", "base": base, "tip": tip, "limit": limit }),
    )
    .await;
    CommitRange::from(&reply["info"])
}

/// [`between`] と同じで、調べられなければその理由。
pub async fn try_between(
    repo: &Arc<Repository>,
    base: &str,
    tip: &str,
    limit: u32,
) -> Result<CommitRange, String> {
    let reply = run(
        repo,
        json!({ "op": "between", "base": base, "tip": tip, "limit": limit }),
    )
    .await;
    if reply["ok"].as_bool() == Some(true) {
        Ok(CommitRange::from(&reply["info"]))
    } else {
        Err(reply["error"]
            .as_str()
            .map_or_else(|| tr!("Couldn’t check the branches"), str::to_owned))
    }
}

/// コミットの時刻（どのくらい前か。macOS 版と同じ短い形）。
fn time(t: i64) -> String {
    crate::stashes::ago(t)
}

/// コミットの一覧（見出しと、短い ID・件名・作者・日時）。空の一覧は出さない。`warn` は消えるもの（赤）。
pub fn commit_lists(lists: &[(String, &CommitRange, bool)]) -> gtk::Box {
    let out = gtk::Box::new(gtk::Orientation::Vertical, 4);
    for (title, range, warn) in lists {
        if range.count == 0 {
            continue;
        }
        let header = gtk::Label::new(Some(&format!("{title} ({})", range.count)));
        header.set_xalign(0.0);
        header.add_css_class("heading");
        if *warn {
            header.add_css_class("error");
        }
        out.append(&header);
        let list = gtk::Box::new(gtk::Orientation::Vertical, 2);
        list.set_margin_start(4);
        for (oid, subject, author, t) in &range.commits {
            let line = gtk::Box::new(gtk::Orientation::Horizontal, 8);
            let id = gtk::Label::new(Some(&oid[..oid.len().min(8)]));
            id.add_css_class("monospace");
            id.add_css_class("dim-label");
            let s = gtk::Label::new(Some(subject));
            s.set_ellipsize(gtk::pango::EllipsizeMode::End);
            s.set_xalign(0.0);
            s.set_hexpand(true);
            if *warn {
                s.add_css_class("error");
            }
            let who = gtk::Label::new(Some(&format!("{author} · {}", time(*t))));
            who.add_css_class("dim-label");
            who.add_css_class("caption");
            line.append(&id);
            line.append(&s);
            line.append(&who);
            list.append(&line);
        }
        if range.count > range.commits.len() as u64 {
            let more = note(&tr!(
                "and {count} more",
                count = range.count - range.commits.len() as u64
            ));
            list.append(&more);
        }
        let scrolled = gtk::ScrolledWindow::builder()
            .child(&list)
            .hscrollbar_policy(gtk::PolicyType::Never)
            .min_content_width(440)
            .min_content_height((range.commits.len().min(8) as i32) * 22 + 6)
            .max_content_height(8 * 22 + 6)
            .propagate_natural_height(true)
            .build();
        scrolled.add_css_class("frame");
        out.append(&scrolled);
    }
    out
}

/// `predictMerge` の答え（コンフリクトするファイル。git が古くて調べられなければ None）。
pub struct MergeForecast {
    pub conflicts: Option<Vec<String>>,
}

impl MergeForecast {
    pub fn has_conflicts(&self) -> bool {
        self.conflicts.as_ref().is_some_and(|c| !c.is_empty())
    }

    /// 見せる文。`estimate` なら、rebase の目安だと書き添える。
    pub fn text(&self, estimate: bool) -> String {
        let Some(conflicts) = &self.conflicts else {
            return tr!("Can’t check for conflicts ahead (needs git 2.38 or newer).");
        };
        let mut names = conflicts
            .iter()
            .take(3)
            .cloned()
            .collect::<Vec<_>>()
            .join(", ");
        if conflicts.len() > 3 {
            names.push_str(", …");
        }
        let line = if conflicts.is_empty() {
            tr!("No conflicts expected.")
        } else {
            tr!(
                "⚠︎ Conflicts expected in {count} files: {names}",
                count = conflicts.len(),
                names = names
            )
        };
        if estimate {
            // コンフリクトするファイルの名前で終わる行は、日本語でも空白で区切る。
            let gap = if line.ends_with('。') {
                amonhen_model::i18n::sentence_gap()
            } else {
                " "
            };
            format!(
                "{line}{gap}{}",
                tr!("Rebase applies the commits one at a time, so this is only an estimate.")
            )
        } else {
            line
        }
    }
}

/// `theirs` を `ours` にマージしたらコンフリクトするか（作業ツリーと index には触らない）。命令が失敗したら
/// （SSH が切れた、rev がないなど）None。git の版のせいにしない（macOS 版と同じ）。
pub async fn predict_merge(
    repo: &Arc<Repository>,
    ours: &str,
    theirs: &[String],
) -> Option<MergeForecast> {
    let theirs: Value = if theirs.len() == 1 {
        json!(theirs[0])
    } else {
        json!(theirs)
    };
    let reply = run(
        repo,
        json!({ "op": "predictMerge", "ours": ours, "theirs": theirs }),
    )
    .await;
    MergeForecast::from_reply(&reply)
}

impl MergeForecast {
    /// `predictMerge` の答えから。失敗した答えなら None。
    fn from_reply(reply: &Value) -> Option<Self> {
        (reply["ok"].as_bool() == Some(true)).then(|| Self {
            conflicts: reply["info"]["conflicts"].as_array().map(|a| {
                a.iter()
                    .filter_map(|v| v.as_str().map(str::to_owned))
                    .collect()
            }),
        })
    }
}

/// コンフリクトの見込みの行（最初は「調べています」）。
pub fn forecast_label() -> gtk::Label {
    let l = note(&tr!("Checking for conflicts…"));
    l.set_lines(3);
    l
}

/// 見込みの行に答えを書く（調べられなかったら空にする。macOS 版と同じ）。
pub fn show_forecast(label: &gtk::Label, forecast: Option<&MergeForecast>, estimate: bool) {
    label.set_text(&forecast.map(|f| f.text(estimate)).unwrap_or_default());
    if forecast.is_some_and(MergeForecast::has_conflicts) {
        label.add_css_class("warning");
    } else {
        label.remove_css_class("warning");
    }
}

/// `rewritePreview` の答えを、確認に出す行にする（動く・残るブランチ、push 済み、コンフリクト）。
pub fn rewrite_lines(info: &Value) -> (Vec<String>, bool) {
    let names = |list: &[Value]| -> String {
        amonhen_model::i18n::list(
            &list
                .iter()
                .filter_map(|b| b["name"].as_str())
                .collect::<Vec<_>>(),
        )
    };
    let moving = info["moving"].as_array().cloned().unwrap_or_default();
    let staying = info["staying"].as_array().cloned().unwrap_or_default();
    let mut out = Vec::new();
    if !moving.is_empty() {
        out.push(tr!("Also moves {names}.", names = names(&moving)));
    }
    let stay = |reason: &str| -> Vec<Value> {
        staying
            .iter()
            .filter(|b| b["reason"].as_str() == Some(reason))
            .cloned()
            .collect()
    };
    for (reason, key) in [
        (
            "setting",
            "{names} stays where it is (rebase.updateRefs is off).",
        ),
        (
            "git",
            "{names} stays where it is (moving it needs git 2.38).",
        ),
        (
            "checkedOut",
            "{names} stays where it is (checked out in another worktree).",
        ),
        ("off", "{names} stays where it is (not moved this time)."),
    ] {
        let list = stay(reason);
        if !list.is_empty() {
            out.push(amonhen_model::i18n::fill(
                &amonhen_model::i18n::translate(key),
                &[("names", &names(&list))],
            ));
        }
    }
    let mut pushed: Vec<String> = Vec::new();
    if info["currentPushed"] == true
        && let Some(c) = info["current"].as_str()
    {
        pushed.push(c.to_owned());
    }
    pushed.extend(
        moving
            .iter()
            .filter(|b| b["pushed"] == true)
            .filter_map(|b| b["name"].as_str().map(str::to_owned)),
    );
    if !pushed.is_empty() {
        let list = amonhen_model::i18n::list(&pushed);
        out.push(if pushed.len() == 1 {
            tr!(
                "{names} is pushed, so pushing afterwards needs Force Push.",
                names = list
            )
        } else {
            tr!(
                "{names} are pushed, so pushing afterwards needs Force Push.",
                names = list
            )
        });
    }
    let mut conflicts = false;
    if let Some(list) = info["conflicts"].as_array() {
        if let Some(first) = list.first() {
            conflicts = true;
            let oid = first["oid"].as_str().unwrap_or_default();
            let files: Vec<&str> = first["files"]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(|f| f.as_str())
                .collect();
            let mut shown = files.iter().take(3).copied().collect::<Vec<_>>().join(", ");
            if files.len() > 3 {
                shown.push_str(", …");
            }
            let short = &oid[..oid.len().min(8)];
            out.push(if list.len() == 1 {
                tr!(
                    "⚠︎ Conflicts expected at {commit}: {files}",
                    commit = short,
                    files = shown
                )
            } else {
                tr!(
                    "⚠︎ Conflicts expected at {count} commits, first at {commit}: {files}",
                    count = list.len(),
                    commit = short,
                    files = shown
                )
            });
        } else {
            out.push(tr!("No conflicts expected."));
        }
    }
    (out, conflicts)
}

/// 今のブランチとその上流、上流との差（push・pull の確認に使う）。
pub struct SyncState {
    pub branch: Option<String>,
    pub upstream: Option<String>,
    /// 上流になくて手元にある（push で送る）。
    pub outgoing: CommitRange,
    /// 上流にあって手元にない（pull で取り込む）。
    pub incoming: CommitRange,
    /// 上流のコミット（16 進、最後の Fetch の時点）。Force Push はリモートがこれのときだけ置き換える。
    pub upstream_target: Option<String>,
    /// コミットしていない変更のあるファイルの数（untracked を除く）。
    pub changed: usize,
    /// 送るブランチの先端（16 進）。
    pub tip: Option<String>,
}

/// `branch`（なければ今のブランチ）の同期の状態。読めなければそう知らせて None（macOS 版と同じ。SSH が
/// 切れたときなどに、押しても何も起きないように見えないように）。
pub async fn sync_state(
    actions: &Actions,
    target: &Target,
    branch: Option<String>,
) -> Option<SyncState> {
    let repo = &target.repo;
    let r = repo.clone();
    let b = branch.clone();
    let read = gio::spawn_blocking(move || {
        let status = r.load_status().map_err(|e| e.to_string())?;
        let refs = r.load_refs().map_err(|e| e.to_string())?;
        Ok::<_, String>((status, refs))
    })
    .await
    .unwrap_or_else(|_| Err(tr!("Can’t read the status")));
    let (status, refs) = match read {
        Ok(read) => read,
        Err(error) => {
            target
                .inform(
                    parent(actions).as_ref(),
                    &tr!("Can’t read the status"),
                    &error,
                )
                .await;
            return None;
        }
    };
    let local = b.as_deref().and_then(|name| {
        refs.refs
            .entries
            .iter()
            .find(|i| i.kind == amonhen_model::RefKind::Local && i.name == name)
    });
    let name = local
        .map(|l| l.name.clone())
        .or_else(|| status.status.branch.clone());
    // 上流が消えた（gone）ブランチは、今のブランチでも上流なしとして扱う（Publish・Pull で取り込み元を選ぶ）。
    // status は git と同じく、消えた上流もそのまま返す。
    let entry = local.or_else(|| {
        name.as_deref().and_then(|name| {
            refs.refs
                .entries
                .iter()
                .find(|i| i.kind == amonhen_model::RefKind::Local && i.name == name)
        })
    });
    let upstream = match entry {
        Some(l) if l.gone => None,
        Some(l) => l.detail.clone(),
        None => status.status.upstream.clone(),
    };
    let changed = status
        .status
        .entries
        .iter()
        .filter(|e| e.kind != amonhen_model::StatusKind::Untracked)
        .count();
    let tip = local.map_or("HEAD".to_owned(), |l| l.name.clone());
    let Some(upstream) = upstream else {
        return Some(SyncState {
            branch: name,
            upstream: None,
            outgoing: CommitRange::default(),
            incoming: CommitRange::default(),
            upstream_target: None,
            changed,
            tip: None,
        });
    };
    let upstream_target = refs
        .refs
        .entries
        .iter()
        .find(|i| i.kind == amonhen_model::RefKind::Remote && i.name == upstream)
        .and_then(|i| i.target.map(|t| t.to_string()));
    // 範囲が読めなければ 0 件とみなさず、知らせて止める（macOS 版と同じ。送るものがない・上流が進んでいないと
    // 誤って見て、Push が何もしない・Commit and Push が聞かずに送る、とならないように）。
    let ranges: Result<_, String> = async {
        Ok((
            try_between(repo, &upstream, &tip, 500).await?,
            try_between(repo, &tip, &upstream, 500).await?,
        ))
    }
    .await;
    let (outgoing, incoming) = match ranges {
        Ok(ranges) => ranges,
        Err(error) => {
            target
                .inform(
                    parent(actions).as_ref(),
                    &tr!("Can’t read the status"),
                    &error,
                )
                .await;
            return None;
        }
    };
    let tip_oid = local
        .and_then(|l| l.target)
        .or(refs.refs.head)
        .map(|o| o.to_string());
    Some(SyncState {
        branch: name,
        upstream: Some(upstream),
        outgoing,
        incoming,
        upstream_target,
        changed,
        tip: tip_oid,
    })
}

/// Push の前の注意（送るコミットの件名と、送る範囲で足すファイルから）。
fn push_warnings(
    upstream: &str,
    outgoing: &CommitRange,
    added: &[String],
    binaries: usize,
) -> Vec<String> {
    let mut out = Vec::new();
    let remote_branch = upstream.split_once('/').map_or(upstream, |(_, b)| b);
    if ["main", "master", "trunk", "develop"].contains(&remote_branch) {
        out.push(tr!(
            "This pushes straight to {upstream}.",
            upstream = upstream
        ));
    }
    let unfinished = outgoing
        .commits
        .iter()
        .filter(|(_, subject, _, _)| {
            let s = subject.to_lowercase();
            s.starts_with("fixup!")
                || s.starts_with("squash!")
                || s.starts_with("amend!")
                || s.starts_with("wip")
                || s.contains(" wip ")
                || s.ends_with(" wip")
        })
        .count();
    if unfinished > 0 {
        out.push(tr!(
            "{count} commits look unfinished (fixup!, squash! or WIP).",
            count = unfinished
        ));
    }
    let secret_like: Vec<&str> = added
        .iter()
        .map(String::as_str)
        .filter(|path| {
            let name = path.rsplit('/').next().unwrap_or(path).to_lowercase();
            name == ".env"
                || name.starts_with(".env.")
                || [".pem", ".key", ".p12", ".pfx"]
                    .iter()
                    .any(|e| name.ends_with(e))
                || name.starts_with("id_rsa")
                || name.starts_with("id_ed25519")
                || name.contains("credential")
                || name.contains("secret")
        })
        .take(3)
        .collect();
    if !secret_like.is_empty() {
        out.push(tr!(
            "Adds files that may hold secrets: {files}",
            files = secret_like.join(", ")
        ));
    }
    if binaries > 0 {
        out.push(tr!("Adds {count} binary files.", count = binaries));
    }
    out
}

/// 中身を見せる広いシートの大きさ: 親の窓の 85%、少なくとも 820×480（macOS 版の PushSheet と同じ）。
fn wide_size(parent_width: i32, parent_height: i32) -> (i32, i32) {
    (
        (parent_width * 85 / 100).max(820),
        (parent_height * 85 / 100).max(480),
    )
}

/// Push のシートの中身: 左に送るコミット（一番上は「送る変更すべて」。Force Push と分岐では上流から消える
/// コミットも）、右に選んだものの詳細と差分（History の右の欄と同じ表示。読み取り専用）。
fn push_preview(
    repo: &Arc<Repository>,
    outgoing: &CommitRange,
    lost: &CommitRange,
    range: Option<(String, String)>,
) -> gtk::Paned {
    use amonhen_model::Oid;
    // 行: (見出し, 下の行, コミット（なければ送る変更すべて）, 選べない見出しか, 消えるものか)。
    // 「送る変更すべて（N）」は、行と右の詳細の題の両方に出す（macOS 版の rangeTitle）。
    let range_title = tr!("All changes to send ({count})", count = outgoing.count);
    let mut rows: Vec<(String, String, Option<String>, bool, bool)> = vec![(
        range_title.clone(),
        tr!("From upstream to HEAD, all files"),
        None,
        false,
        false,
    )];
    let line = |c: &(String, String, String, i64)| {
        format!("{} · {} · {}", crate::titles::short(&c.0), c.2, time(c.3))
    };
    for c in &outgoing.commits {
        rows.push((c.1.clone(), line(c), Some(c.0.clone()), false, false));
    }
    if lost.count > 0 {
        rows.push((
            tr!("Commits upstream will lose ({count})", count = lost.count),
            String::new(),
            None,
            true,
            true,
        ));
        for c in &lost.commits {
            rows.push((c.1.clone(), line(c), Some(c.0.clone()), false, true));
        }
    }
    let list = gtk::ListBox::new();
    list.add_css_class("navigation-sidebar");
    // 一覧にフォーカスがあっても、Return はシートの既定のボタン（Push）を押す（macOS 版と同じ）。ListBox は
    // Return を行の activate として受けて止めるので、その前に取る。
    let keys = gtk::EventControllerKey::new();
    keys.set_propagation_phase(gtk::PropagationPhase::Capture);
    let l = list.downgrade();
    keys.connect_key_pressed(move |_, key, _, modifiers| {
        if matches!(
            key,
            gtk::gdk::Key::Return | gtk::gdk::Key::KP_Enter | gtk::gdk::Key::ISO_Enter
        ) && modifiers.is_empty()
            && let Some(l) = l.upgrade()
            && l.activate_action("default.activate", None).is_ok()
        {
            return glib::Propagation::Stop;
        }
        glib::Propagation::Proceed
    });
    list.add_controller(keys);
    for (title, detail, commit, heading, lost) in &rows {
        let b = gtk::Box::new(gtk::Orientation::Vertical, 1);
        let t = gtk::Label::new(Some(title));
        t.set_xalign(0.0);
        t.set_ellipsize(gtk::pango::EllipsizeMode::End);
        // 見出しと「送る変更すべて」は太字（macOS 版と同じ）。
        if *heading || commit.is_none() {
            t.add_css_class("heading");
        }
        if *lost {
            t.add_css_class("error");
        }
        b.append(&t);
        if !detail.is_empty() {
            let d = gtk::Label::new(Some(detail));
            d.set_xalign(0.0);
            d.add_css_class("caption");
            d.add_css_class("dim-label");
            d.set_ellipsize(gtk::pango::EllipsizeMode::End);
            b.append(&d);
        }
        let row = gtk::ListBoxRow::new();
        row.set_child(Some(&b));
        row.set_selectable(!heading);
        row.set_activatable(!heading);
        list.append(&row);
    }
    let left = gtk::ScrolledWindow::builder()
        .child(&list)
        .hscrollbar_policy(gtk::PolicyType::Never)
        .min_content_width(260)
        .build();
    // 右: 選んだものの詳細と、変更ファイルの一覧と差分（History の右の欄と同じ部品。macOS 版の
    // `CommitDetailViewController`）。
    let pane = crate::commitpane::CommitPane::preview(Rc::default());
    let paned = gtk::Paned::new(gtk::Orientation::Horizontal);
    paned.set_start_child(Some(&left));
    paned.set_end_child(Some(&pane.root));
    paned.set_resize_start_child(false);
    paned.set_shrink_start_child(false);
    paned.set_position(320);
    paned.set_vexpand(true);
    paned.add_css_class("frame");
    let (repo, rows) = (repo.clone(), Rc::new(rows));
    let range_lines: String = outgoing
        .commits
        .iter()
        .map(|c| format!("{}  {}  — {}", crate::titles::short(&c.0), c.1, c.2))
        .collect::<Vec<_>>()
        .join("\n");
    list.connect_row_selected(move |_, row| {
        let Some(row) = row else { return };
        let Some((_, _, commit, _, _)) = rows.get(row.index() as usize).cloned() else {
            return;
        };
        match commit.as_deref().and_then(Oid::from_hex) {
            Some(id) => pane.show(repo.clone(), id, false),
            // 送る変更すべて: 送るコミットの一覧を本文に、上流から先端までの差分。
            None => match range
                .as_ref()
                .and_then(|(b, t)| Some((Oid::from_hex(b), Oid::from_hex(t)?)))
            {
                Some((base, tip)) => {
                    pane.show_range(repo.clone(), base, tip, &range_title, &range_lines)
                }
                None => pane.clear(),
            },
        }
    });
    if let Some(first) = list.row_at_index(0) {
        list.select_row(Some(&first));
    }
    paned
}

/// 知らせる（ボタンは OK だけ。macOS 版の `inform`）。
pub async fn inform(parent: Option<&gtk::Window>, title: &str, message: &str) {
    let sheet = Sheet::new(parent, title, message);
    sheet.button("OK", Response::Ok, Some(Style::Suggested));
    sheet.run().await;
}

/// 知らせる（ボタンは OK だけで、worktree は書かない。macOS 版の `NSAlert` を窓のシートで出すものと同じ）。
pub async fn alert(parent: Option<&gtk::Window>, title: &str, message: &str) {
    let sheet = Sheet::unnamed(parent, title, message);
    sheet.button("OK", Response::Ok, Some(Style::Suggested));
    sheet.run().await;
}

/// 確認の窓の親（操作の窓）。
pub fn parent(actions: &Actions) -> Option<gtk::Window> {
    actions.window().map(|w| w.upcast())
}

/// することがないとき（macOS 版の `NSSound.beep()`）。
fn beep(actions: &Actions) {
    if let Some(w) = actions.window() {
        w.error_bell();
    }
}

/// Fetch の前に、どこから取るかを見せる。リモートがいくつもあれば選べる（最初はすべて）。
pub fn fetch(actions: &Rc<Actions>) {
    // 選んだときの worktree のリモートを読み、その名前を書き、そこで取る（読んでいる間に書き込む先を替えても）。
    let Some(target) = Target::current(actions) else {
        return;
    };
    let actions = actions.clone();
    glib::spawn_future_local(async move {
        let repo = target.repo.clone();
        let remotes: Vec<String> = run(&repo, json!({ "op": "remotes" })).await["info"]["remotes"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|r| r["name"].as_str().map(str::to_owned))
            .collect();
        if remotes.is_empty() {
            return beep(&actions);
        }
        let config = run(&repo, json!({ "op": "configList" })).await;
        let entries: Vec<(String, String)> = config["info"]["entries"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|e| {
                Some((
                    e["key"].as_str()?.to_lowercase(),
                    e["value"].as_str()?.to_lowercase(),
                ))
            })
            .collect();
        let value = move |key: &str| {
            entries
                .iter()
                .rev()
                .find(|(k, _)| *k == key.to_lowercase())
                .map(|(_, v)| v.clone())
        };
        // 片づけるかは git と同じく、remote.<name>.prune、なければ fetch.prune。効いている設定の名前。
        let prune_key = move |remote: &str| -> Option<String> {
            let own = format!("remote.{remote}.prune");
            let key = if value(&own).is_some() {
                own
            } else {
                "fetch.prune".to_owned()
            };
            (value(&key).as_deref() == Some("true")).then_some(key)
        };
        let prune_line = move |chosen: &[String]| -> String {
            let names: Vec<&String> = chosen.iter().filter(|r| prune_key(r).is_some()).collect();
            if names.is_empty() {
                return String::new();
            }
            let mut keys: Vec<String> = Vec::new();
            for key in names.iter().filter_map(|r| prune_key(r)) {
                if !keys.contains(&key) {
                    keys.push(key);
                }
            }
            if names.len() == chosen.len() {
                tr!(
                    "Remote branches deleted there are removed here too ({settings}).",
                    settings = amonhen_model::i18n::list(&keys)
                )
            } else {
                tr!(
                    "Remote branches deleted on {remotes} are removed here too ({settings}).",
                    remotes = amonhen_model::i18n::list(&names),
                    settings = amonhen_model::i18n::list(&keys)
                )
            }
        };
        let title = if remotes.len() == 1 {
            tr!("Fetch from {remote}?", remote = remotes[0])
        } else {
            tr!("Fetch?")
        };
        let window = parent(&actions);
        let sheet = target.sheet(window.as_ref(), &title, &prune_line(&remotes));
        let mut choices = vec![tr!(
            "All Remotes ({names})",
            names = amonhen_model::i18n::list(&remotes)
        )];
        choices.extend(remotes.iter().cloned());
        let refs: Vec<&str> = choices.iter().map(String::as_str).collect();
        let from = gtk::DropDown::from_strings(&refs);
        // 「すべてのリモート」の下に区切りの線（macOS 版と同じ）。
        crate::settings::separate_items(&from, Rc::new(std::cell::RefCell::new(vec![1])));
        if remotes.len() > 1 {
            sheet.add(&row(&tr!("From"), &from));
            let (message, remotes, prune_line, target) = (
                sheet.message.clone(),
                remotes.clone(),
                prune_line.clone(),
                target.clone(),
            );
            from.connect_selected_notify(move |d| {
                let chosen = match d.selected() {
                    0 => remotes.clone(),
                    i => vec![remotes[i as usize - 1].clone()],
                };
                // worktree の行は残す（macOS 版と同じく、説明はシートを出したときと同じ形で書き直す）。
                let text = target.describe(&prune_line(&chosen));
                message.set_text(&text);
                message.set_visible(!text.is_empty());
            });
        }
        sheet.buttons("Fetch", false, None);
        if sheet.run().await != Response::Ok {
            return;
        }
        let remote = match from.selected() {
            0 => None,
            i => remotes.get(i as usize - 1).cloned(),
        };
        actions.perform_in(
            repo,
            vec![json!({ "op": "fetch", "remote": remote })],
            |_| {},
        );
    });
}

/// 取り込み方（Settings の Pull の既定と同じ名前）。
const PULL_MODES: [&str; 4] = ["git", "merge", "rebase", "fastForwardOnly"];

fn pull_mode_title(mode: &str) -> String {
    match mode {
        "git" => tr!("Follow git’s settings"),
        "rebase" => "Rebase".to_owned(),
        "fastForwardOnly" => "Fast-Forward Only".to_owned(),
        _ => "Merge".to_owned(),
    }
}

/// 取り込み方が何をするか（選ぶ一覧のツールチップ。macOS 版と同じ）。
fn pull_mode_tooltip(mode: &str) -> String {
    match mode {
        "rebase" => tr!(
            "Puts your local commits on top of the upstream commits, keeping the History in one line."
        ),
        "fastForwardOnly" => tr!(
            "Only moves the branch forward. Stops without changing anything if you have local commits too."
        ),
        "git" => {
            tr!("Uses this repository’s pull.rebase and pull.ff, as git pull in a terminal does.")
        }
        _ => tr!(
            "Brings the upstream commits in. When both sides have new commits, a merge commit joins them."
        ),
    }
}

/// 取り込み方の一覧の行（[`PULL_MODES`] の順。それぞれにツールチップ）。
fn pull_mode_factory() -> gtk::SignalListItemFactory {
    mode_factory(&PULL_MODES, pull_mode_tooltip)
}

/// 取り込み方の一覧の行（`modes` の順。それぞれに `tooltip` のツールチップ）。
fn mode_factory(modes: &[&'static str], tooltip: fn(&str) -> String) -> gtk::SignalListItemFactory {
    let modes = modes.to_vec();
    let factory = gtk::SignalListItemFactory::new();
    factory.connect_setup(|_, item| {
        let Some(item) = item.downcast_ref::<gtk::ListItem>() else {
            return;
        };
        let label = gtk::Label::new(None);
        label.set_xalign(0.0);
        item.set_child(Some(&label));
    });
    factory.connect_bind(move |_, item| {
        let Some(item) = item.downcast_ref::<gtk::ListItem>() else {
            return;
        };
        let (Some(label), Some(text)) = (
            item.child().and_downcast::<gtk::Label>(),
            item.item().and_downcast::<gtk::StringObject>(),
        ) else {
            return;
        };
        label.set_text(&text.string());
        if let Some(mode) = modes.get(item.position() as usize) {
            label.set_tooltip_text(Some(&tooltip(mode)));
        }
    });
    factory
}

/// Merge の取り込み方（コアの `merge`・`mergeInto` の `mode`。macOS 版の `MergeMode`）。覚えず、毎回 git の設定から。
const MERGE_MODES: [&str; 4] = ["git", "fastForwardOnly", "noFastForward", "squash"];

fn merge_mode_title(mode: &str) -> String {
    match mode {
        "fastForwardOnly" => "Fast-Forward Only".to_owned(),
        "noFastForward" => tr!("Always Create a Merge Commit"),
        "squash" => tr!("Squash into One Commit"),
        _ => tr!("Follow git’s settings"),
    }
}

fn merge_mode_tooltip(mode: &str) -> String {
    match mode {
        "fastForwardOnly" => tr!(
            "Only moves the branch forward; stops if the branches have diverged (git merge --ff-only)."
        ),
        "noFastForward" => {
            tr!("Makes a merge commit even when the branch could move forward (git merge --no-ff).")
        }
        "squash" => tr!(
            "Makes one ordinary commit with all the changes (git merge --squash, then commit). The branch isn’t marked as merged."
        ),
        _ => tr!(
            "Uses merge.ff, as git merge in a terminal does: fast-forward when possible, otherwise a merge commit."
        ),
    }
}

/// Merge の確認に出す取り込み方の選ぶ欄（「取り込み方:」の行）。Fast-Forward Only は取り込むものが 1 つのときだけ
/// （octopus は fast-forward できない）。最初は git の設定のとおり。選んだものは [`MergeModes::mode`] で読む。
pub struct MergeModes {
    pub row: gtk::Box,
    pub dropdown: gtk::DropDown,
    modes: Vec<&'static str>,
}

impl MergeModes {
    pub fn new(single: bool) -> Self {
        let modes: Vec<&'static str> = MERGE_MODES
            .into_iter()
            .filter(|m| single || *m != "fastForwardOnly")
            .collect();
        let titles: Vec<String> = modes.iter().map(|m| merge_mode_title(m)).collect();
        let refs: Vec<&str> = titles.iter().map(String::as_str).collect();
        let dropdown = gtk::DropDown::from_strings(&refs);
        dropdown.set_list_factory(Some(&mode_factory(&modes, merge_mode_tooltip)));
        let row = row(&tr!("Integrate with"), &dropdown);
        Self {
            row,
            dropdown,
            modes,
        }
    }

    /// 選んだ取り込み方。
    pub fn mode(&self) -> &'static str {
        self.modes
            .get(self.dropdown.selected() as usize)
            .copied()
            .unwrap_or("git")
    }

    /// 前と後の絵は git の設定のとおりのときの形なので、ほかを選んだら `drawing` を隠す。
    pub fn hide_drawing_unless_git(&self, drawing: &impl IsA<gtk::Widget>) {
        let (drawing, modes) = (drawing.clone().upcast::<gtk::Widget>(), self.modes.clone());
        self.dropdown.connect_selected_notify(move |d| {
            drawing.set_visible(modes.get(d.selected() as usize) == Some(&"git"));
        });
    }
}

/// merge・mergeInto の命令に取り込み方を添える（git の設定のとおりなら何も足さない。macOS 版の `withMergeMode`）。
pub fn with_merge_mode(commands: Vec<Value>, mode: &str) -> Vec<Value> {
    if mode == "git" {
        return commands;
    }
    commands
        .into_iter()
        .map(|mut c| {
            if matches!(c["op"].as_str(), Some("merge" | "mergeInto")) {
                c["mode"] = json!(mode);
            }
            c
        })
        .collect()
}

/// Pull の前に、取り込むコミットと取り込み方を見せる。上流がなければ、取り込み元のリモートのブランチを選び、それを
/// 上流にして取り込む。
pub fn pull(actions: &Rc<Actions>, mode: &str) {
    if let Some(target) = Target::current(actions) {
        pull_in(actions, target, mode);
    }
}

/// [`pull`] を `target` の worktree で（読むのも、シートに書くのも、取り込むのも）。
pub fn pull_in(actions: &Rc<Actions>, target: Target, mode: &str) {
    let (actions, mode) = (actions.clone(), mode.to_owned());
    glib::spawn_future_local(async move {
        let repo = target.repo.clone();
        let Some(state) = sync_state(&actions, &target, None).await else {
            return;
        };
        let Some(branch) = state.branch.clone() else {
            return beep(&actions);
        };
        // 上流がなければ、取り込み元を選ぶ（同じ名前のリモートのブランチを先に）。
        let mut sources: Vec<String> = Vec::new();
        if state.upstream.is_none() {
            let r = repo.clone();
            let refs = gio::spawn_blocking(move || r.load_refs().ok())
                .await
                .ok()
                .flatten();
            let remotes: Vec<String> = refs
                .iter()
                .flat_map(|r| r.refs.entries.iter())
                .filter(|i| i.kind == amonhen_model::RefKind::Remote && !i.name.ends_with("/HEAD"))
                .map(|i| i.name.clone())
                .collect();
            let same = |n: &String| n.split_once('/').is_some_and(|(_, b)| b == branch);
            sources = remotes.iter().filter(|n| same(n)).cloned().collect();
            sources.extend(remotes.iter().filter(|n| !same(n)).cloned());
            if sources.is_empty() {
                target
                    .inform(
                        parent(&actions).as_ref(),
                        &tr!("No remote branch to pull from"),
                        &tr!("Fetch, or add a remote in Repository Settings."),
                    )
                    .await;
                return;
            }
        }
        let defaults = run(&repo, json!({ "op": "syncDefaults" })).await["info"].clone();
        let by_git = defaults["pull"].as_str().unwrap_or("merge").to_owned();
        let (incoming, outgoing) = (state.incoming.count, state.outgoing.count);
        // 取り込み方を何も決めていなければ、git（2.33.1 から）は分かれたブランチの pull を断る（2.34.1 からは両方に
        // 新しいコミットがあるときだけ。それまでは手元だけが進んでいても）。設定は書かず、この pull だけの取り込み方を
        // 選んでもらう（macOS 版と同じ）。
        let refuses = defaults["pullRefuses"].as_str();
        let unset = refuses.is_some();
        let refused = unset
            && state.upstream.is_some()
            && outgoing > 0
            && (incoming > 0 || refuses == Some("notFastForward"));
        let title = match &state.upstream {
            Some(u) if incoming > 0 => {
                tr!(
                    "Pull {count} commits from {upstream}?",
                    count = incoming,
                    upstream = u
                )
            }
            Some(u) => tr!("Pull from {upstream}?", upstream = u),
            None => tr!("Pull into {branch}?", branch = branch),
        };
        let sheet = target.sheet(parent(&actions).as_ref(), &title, "");
        let source_refs: Vec<&str> = sources.iter().map(String::as_str).collect();
        let source = gtk::DropDown::from_strings(&source_refs);
        if !sources.is_empty() {
            sheet.add(&row(&tr!("From"), &source));
        }
        let mode_titles: Vec<String> = PULL_MODES
            .iter()
            .map(|m| {
                if *m == "git" {
                    let by = if unset {
                        tr!("not set")
                    } else {
                        pull_mode_title(&by_git)
                    };
                    format!("{} ({})", pull_mode_title(m), by)
                } else {
                    pull_mode_title(m)
                }
            })
            .collect();
        let mode_refs: Vec<&str> = mode_titles.iter().map(String::as_str).collect();
        let modes = gtk::DropDown::from_strings(&mode_refs);
        modes.set_list_factory(Some(&pull_mode_factory()));
        modes.set_selected(PULL_MODES.iter().position(|m| *m == mode).unwrap_or(0) as u32);
        sheet.add(&row(&tr!("Integrate with"), &modes));
        // 説明は取り込み方ごとに並べて重ね、高さをいちばん長いものに合わせる（選び直してもシートの大きさを
        // 変えない。macOS 版と同じ）。
        let explain = gtk::Stack::new();
        let explains: Vec<gtk::Label> = PULL_MODES
            .iter()
            .map(|m| {
                let l = note("");
                explain.add_named(&l, Some(m));
                l
            })
            .collect();
        // 取り込み方ごとの前と後の絵を重ね、選んだものだけを見せる（高さはいちばん高い絵に合わせ、選び直しても
        // シートの大きさを変えない。読んでからシートを出す。macOS 版と同じ）。
        let drawings = gtk::Stack::new();
        drawings.add_named(&gtk::Box::new(gtk::Orientation::Vertical, 0), Some("none"));
        let mut drawn: Vec<&str> = Vec::new();
        let mut now = None;
        if let Some(upstream) = state.upstream.clone()
            && incoming > 0
        {
            if outgoing == 0 {
                // 手元に新しいコミットがなければ、どの取り込み方でも先へ進めるだけ。
                let preview = run(
                    &repo,
                    json!({ "op": "movePreview", "from": "HEAD", "to": upstream, "branch": branch }),
                )
                .await["info"]
                    .clone();
                if !preview["drawing"].is_null() {
                    let (area, set) = crate::rewritedraw::new_move(crate::rewritedraw::Move {
                        moving: branch.clone(),
                        kind: "local",
                        after_title: tr!("After the pull"),
                        lost_note: String::new(),
                        lost_red: false,
                        removes: false,
                    });
                    set(&preview);
                    drawings.add_named(&area, Some("fastForward"));
                    drawn.push("fastForward");
                }
            } else {
                let merge = run(
                    &repo,
                    json!({ "op": "mergePreview", "theirs": upstream, "ffSetting": "pull.ff" }),
                )
                .await["info"]
                    .clone();
                if let Some(area) =
                    crate::rewritedraw::for_merge(&merge, &branch, tr!("After the pull"))
                {
                    drawings.add_named(&area, Some("merge"));
                    drawn.push("merge");
                }
                // 押せない取り込み方（Fast-Forward Only、断られる git の設定）では、左に今だけを描く。
                now = crate::rewritedraw::for_merge_now(&merge, &branch, tr!("After the pull"));
                let rebase = run(&repo, json!({ "op": "rewritePreview", "onto": upstream })).await
                    ["info"]
                    .clone();
                if !rebase["drawing"].is_null() {
                    let (area, set) = crate::rewritedraw::new();
                    set(&rebase);
                    drawings.add_named(&area, Some("rebase"));
                    drawn.push("rebase");
                }
            }
        }
        // 押せないときは、後の絵の代わりに「Pull できません」と理由を、真ん中の高さに。今の絵があれば左に残す
        // （macOS 版と同じ）。
        let blocked_reason = gtk::Label::new(None);
        blocked_reason.set_wrap(true);
        blocked_reason.set_max_width_chars(60);
        blocked_reason.set_xalign(0.0);
        blocked_reason.add_css_class("dim-label");
        {
            let title = gtk::Label::new(Some(&tr!("Can’t pull")));
            title.add_css_class("heading");
            let icon = gtk::Image::from_icon_name("dialog-warning-symbolic");
            icon.add_css_class("warning");
            let heading = gtk::Box::new(gtk::Orientation::Horizontal, 6);
            heading.append(&icon);
            heading.append(&title);
            let panel = gtk::Box::new(gtk::Orientation::Vertical, 6);
            panel.set_valign(gtk::Align::Center);
            panel.set_halign(gtk::Align::Start);
            panel.append(&heading);
            panel.append(&blocked_reason);
            let overlay = gtk::Overlay::new();
            match &now {
                Some((area, x)) => {
                    overlay.set_child(Some(area));
                    panel.set_margin_start(*x as i32);
                    // 右の見出し（Pull の後）の下から。
                    panel.set_valign(gtk::Align::Start);
                    panel.set_margin_top(28);
                    // 右の列の幅で折り返す。
                    blocked_reason.set_max_width_chars(1);
                    blocked_reason.set_size_request((*x - 36.0) as i32, -1);
                }
                None => {
                    overlay.set_child(Some(&gtk::Box::new(gtk::Orientation::Vertical, 0)));
                    panel.set_margin_start(4);
                }
            }
            overlay.add_overlay(&panel);
            drawings.add_named(&overlay, Some("blocked"));
        }
        if !drawn.is_empty() {
            sheet.add(&drawings);
        }
        sheet.add(&explain);
        let forecast =
            (state.upstream.is_some() && incoming > 0 && outgoing > 0).then(forecast_label);
        if let Some(f) = &forecast {
            sheet.add(f);
        }
        sheet.add(&commit_lists(&[
            (tr!("Commits to pull"), &state.incoming, false),
            (tr!("Commits only here"), &state.outgoing, false),
        ]));
        let ok = sheet.buttons("Pull", false, None);
        let chosen = {
            let modes = modes.clone();
            move || PULL_MODES[modes.selected() as usize].to_owned()
        };
        let method = {
            let by_git = by_git.clone();
            move |m: &str| {
                if m == "git" {
                    by_git.clone()
                } else {
                    m.to_owned()
                }
            }
        };
        // 今の状態で、選んだ取り込み方が何をするか。
        let describe = {
            let (branch, upstream, source, method) = (
                branch.clone(),
                state.upstream.clone(),
                source.clone(),
                method.clone(),
            );
            let changed = state.changed;
            move |m: &str| -> (String, Option<String>) {
                let mut lines = Vec::new();
                let mut blocked = None;
                if upstream.is_none() {
                    let picked = source
                        .selected_item()
                        .and_downcast::<gtk::StringObject>()
                        .map(|s| s.string().to_string())
                        .unwrap_or_default();
                    lines.push(tr!(
                        "Sets {source} as the upstream, then pulls.",
                        source = picked
                    ));
                } else if m == "git" && refused {
                    blocked = Some(tr!(
                        "git won’t pull: the branches have diverged, and neither pull.rebase nor pull.ff says how to reconcile them. Choose Merge or Rebase for this pull (your settings stay as they are)."
                    ));
                } else if incoming == 0 {
                    lines.push(tr!(
                        "Nothing new as of the last Fetch (Pull fetches first)."
                    ));
                } else if outgoing == 0 {
                    lines.push(tr!(
                        "Moves {branch} forward (fast-forward).",
                        branch = branch
                    ));
                } else {
                    match method(m).as_str() {
                        "rebase" => lines.push(tr!(
                            "Your {count} local commits are replayed on top (their IDs change).",
                            count = outgoing
                        )),
                        "fastForwardOnly" => {
                            blocked = Some(tr!(
                                "Fast-Forward Only can’t pull these: you have {count} local commits. Choose Merge or Rebase.",
                                count = outgoing
                            ));
                        }
                        _ => lines.push(tr!(
                            "You have {count} local commits, so this makes a merge commit.",
                            count = outgoing
                        )),
                    }
                }
                if changed > 0 {
                    lines.push(tr!(
                        "{count} files have uncommitted changes. Pull stops if the incoming changes touch them.",
                        count = changed
                    ));
                }
                // 押せないときは、戻すものもない。
                if blocked.is_none() {
                    lines.push(can_undo());
                }
                (lines.join("\n"), blocked)
            }
        };
        let forecast_answer: Rc<std::cell::RefCell<Option<Option<MergeForecast>>>> = Rc::default();
        let update = {
            let (explain, explains, ok, forecast, answer, chosen, method, describe) = (
                explain.clone(),
                explains.clone(),
                ok.clone(),
                forecast.clone(),
                forecast_answer.clone(),
                chosen.clone(),
                method.clone(),
                describe.clone(),
            );
            let (drawings, drawn, blocked_reason) = (
                drawings.clone(),
                drawn.iter().map(|s| (*s).to_owned()).collect::<Vec<_>>(),
                blocked_reason.clone(),
            );
            Rc::new(move || {
                // 選んだ取り込み方の絵（押せないときは出さない）。
                let m = method(&chosen());
                let name = if outgoing == 0 {
                    "fastForward".to_owned()
                } else {
                    m.clone()
                };
                let blocked = describe(&chosen()).1;
                blocked_reason.set_text(blocked.as_deref().unwrap_or_default());
                drawings.set_visible_child_name(if blocked.is_some() {
                    "blocked"
                } else if drawn.contains(&name) {
                    &name
                } else {
                    "none"
                });
                // 押せない理由は絵の場所に出す。絵がなければ説明に。
                for (m, label) in PULL_MODES.iter().zip(&explains) {
                    let (text, blocked) = describe(m);
                    label.set_text(&match blocked {
                        Some(reason) if drawn.is_empty() && text.is_empty() => {
                            format!("⚠︎ {reason}")
                        }
                        Some(reason) if drawn.is_empty() => format!("⚠︎ {reason}\n{text}"),
                        _ => text,
                    });
                }
                explain.set_visible_child_name(&chosen());
                ok.set_sensitive(blocked.is_none());
                if let Some(label) = &forecast {
                    let m = method(&chosen());
                    if m == "fastForwardOnly" || (chosen() == "git" && refused) {
                        label.set_text("");
                    } else if let Some(f) = answer.borrow().as_ref() {
                        show_forecast(label, f.as_ref(), m == "rebase");
                    } else {
                        // 答えがまだなら、調べていることを出し直す（Fast-Forward Only で消した後）。
                        label.set_text(&tr!("Checking for conflicts…"));
                    }
                }
            })
        };
        update();
        let u = update.clone();
        modes.connect_selected_notify(move |_| u());
        let u = update.clone();
        source.connect_selected_notify(move |_| u());
        if forecast.is_some()
            && let Some(upstream) = state.upstream.clone()
        {
            let (repo, answer, update) = (repo.clone(), forecast_answer.clone(), update.clone());
            glib::spawn_future_local(async move {
                let f = predict_merge(&repo, "HEAD", &[upstream]).await;
                answer.replace(Some(f));
                update();
            });
        }
        if sheet.run().await != Response::Ok {
            return;
        }
        let pull = json!({ "op": "pull", "mode": chosen() });
        let picked = source
            .selected_item()
            .and_downcast::<gtk::StringObject>()
            .map(|s| s.string().to_string());
        match (state.upstream.is_none(), picked.as_deref().and_then(|p| p.split_once('/'))) {
            (true, Some((remote, name))) => actions.perform_in(
                repo,
                vec![
                    json!({ "op": "configSet", "key": format!("branch.{branch}.remote"), "value": remote }),
                    json!({ "op": "configSet", "key": format!("branch.{branch}.merge"), "value": format!("refs/heads/{name}") }),
                    pull,
                ],
                |_| {},
            ),
            _ => actions.perform_in(repo, vec![pull], |_| {}),
        }
    });
}

/// Push の前に、送るコミットを見せる（1 つのシート）。上流が先に進んでいれば、同じシートで消えるコミットを見せて
/// Pull… か Force Push を選ばせる。Force Push は、シートで見せた上流のコミットのときだけ置き換える。上流がなければ
/// Publish。`branch` を渡せば今のブランチ以外も送れる。送り終えたら `then`。
pub fn push(
    actions: &Rc<Actions>,
    branch: Option<String>,
    force: bool,
    then: Option<Box<dyn FnOnce()>>,
) {
    if let Some(target) = Target::current(actions) {
        push_in(actions, target, branch, force, then);
    }
}

/// [`push`] を `target` の worktree で（Commit and Push で、コミットした worktree を送る）。
pub fn push_in(
    actions: &Rc<Actions>,
    target: Target,
    branch: Option<String>,
    force: bool,
    then: Option<Box<dyn FnOnce()>>,
) {
    let actions = actions.clone();
    glib::spawn_future_local(async move {
        let repo = target.repo.clone();
        let Some(state) = sync_state(&actions, &target, branch).await else {
            return;
        };
        let Some(branch) = state.branch.clone() else {
            return beep(&actions);
        };
        let Some(upstream) = state.upstream.clone() else {
            return publish_in(&actions, target, &branch, then);
        };
        let (outgoing, incoming) = (state.outgoing.count, state.incoming.count);
        let diverged = !force && incoming > 0;
        if !(force || diverged || outgoing > 0) || (diverged && outgoing == 0) {
            return beep(&actions);
        }
        let (title, message) = if diverged {
            (
                tr!(
                    "{upstream} has {count} commits you don’t have",
                    upstream = upstream,
                    count = incoming
                ),
                tr!("Pull them first, or force push to replace them. Force Push can’t be undone."),
            )
        } else if force {
            (
                tr!("Force push {branch}?", branch = branch),
                if incoming > 0 {
                    tr!(
                        "{upstream} loses {count} commits. This can’t be undone.",
                        upstream = upstream,
                        count = incoming
                    )
                } else {
                    tr!(
                        "It fails if {upstream} has moved since you last fetched.",
                        upstream = upstream
                    )
                },
            )
        } else {
            (
                tr!(
                    "Push {count} commits to {upstream}?",
                    count = outgoing,
                    upstream = upstream
                ),
                String::new(),
            )
        };
        let sheet = target.sheet(parent(&actions).as_ref(), &title, &message);
        let lost = if force || diverged {
            state.incoming.clone()
        } else {
            CommitRange::default()
        };
        // 送る範囲の両端: 上流のコミットから先端まで。上流が先に進んでいれば、分かれたところ（一番古い送る
        // コミットの親）から（上流にしかない変更まで「送る変更」に見えないように）。分かれたところが求められなければ
        // （root コミットなど）、上流のコミットから（macOS 版と同じ）。
        let forked =
            state.incoming.count > 0 && state.outgoing.count == state.outgoing.commits.len() as u64;
        let fork_point = match state.outgoing.commits.last() {
            Some(oldest) if forked => run(
                &repo,
                json!({ "op": "resolveCommit", "rev": format!("{}^", oldest.0) }),
            )
            .await["text"]
                .as_str()
                .map(str::to_owned),
            _ => None,
        };
        let base = fork_point.or_else(|| state.upstream_target.clone());
        let range = match (&base, &state.tip) {
            (Some(b), Some(t)) if state.outgoing.count > 0 => Some((b.clone(), t.clone())),
            _ => None,
        };
        // 注意（既定のブランチへ直接、整理し忘れのコミット、秘密らしきファイル・バイナリの追加）。
        let (added, binaries): (Vec<String>, usize) = match &range {
            Some((b, t)) => {
                let (r, b, t) = (repo.clone(), b.clone(), t.clone());
                gio::spawn_blocking(move || {
                    use amonhen_model::{ChangeKind, Oid};
                    let tip = Oid::from_hex(&t)?;
                    let changes = r.changes_between(Oid::from_hex(&b).as_ref(), &tip).ok()?;
                    // バイナリの追加（画像や成果物をうっかり入れたとき）。数えるのに blob を読むので、先頭の
                    // 100 ファイルまで（macOS 版と同じ）。
                    let binaries = changes
                        .iter()
                        .take(100)
                        .filter(|c| c.kind == ChangeKind::Added)
                        .filter(|c| {
                            r.file_diff(c, &amonhen_projection::FrontendProfile::GTK)
                                .is_ok_and(|d| d.binary)
                        })
                        .count();
                    let added = changes
                        .into_iter()
                        .filter(|c| c.kind == ChangeKind::Added)
                        .map(|c| c.path)
                        .collect::<Vec<_>>();
                    Some((added, binaries))
                })
                .await
                .ok()
                .flatten()
                .unwrap_or_default()
            }
            None => (Vec::new(), 0),
        };
        // 送る範囲がなければ（送るものがない Force Push など）、注意は出さない（macOS 版と同じ）。
        let warnings = if range.is_some() {
            push_warnings(&upstream, &state.outgoing, &added, binaries)
        } else {
            Vec::new()
        };
        for warning in warnings {
            let l = note(&format!("⚠︎ {warning}"));
            l.remove_css_class("dim-label");
            l.add_css_class("warning");
            sheet.add(&l);
        }
        // 送った後の形（上流の札が手元の先端へ。Force Push なら上流から消えるコミットを赤で。macOS 版と同じ）。
        let preview = run(
            &repo,
            json!({ "op": "movePreview", "from": upstream, "to": branch }),
        )
        .await["info"]
            .clone();
        if !preview["drawing"].is_null() {
            let replacing = force || diverged;
            let (drawing, set) = crate::rewritedraw::new_move(crate::rewritedraw::Move {
                moving: upstream.clone(),
                kind: "remote",
                after_title: if replacing {
                    tr!("After the force push")
                } else {
                    tr!("After the push")
                },
                lost_note: tr!("removed from {upstream}", upstream = upstream),
                lost_red: true,
                removes: false,
            });
            set(&preview);
            sheet.add(&drawing);
        }
        // 送る範囲があれば、送るコミットとその中身を見せる広いシート。なければ（送るコミットがなく、上流だけが
        // 進んでいる Force Push など）一覧だけの小さなシート（macOS 版と同じ）。
        if range.is_some() {
            // 親の窓の 85%（少なくとも 820×480。macOS 版と同じ）。
            let (width, height) = parent(&actions)
                .map(|w| (w.width(), w.height()))
                .unwrap_or_default();
            let (width, height) = wide_size(width, height);
            sheet.wide(width, height);
            sheet.add(&push_preview(&repo, &state.outgoing, &lost, range));
        } else {
            sheet.add(&commit_lists(&[
                (tr!("Commits to send"), &state.outgoing, false),
                (
                    tr!("Commits {upstream} will lose", upstream = upstream),
                    &lost,
                    true,
                ),
            ]));
        }
        let replace = force || diverged;
        if diverged {
            // Cancel・Pull…・Force Push の順。Force Push は Return では押せず、Return は Pull…（macOS 版と同じ）。
            sheet.button(&tr!("Cancel"), Response::Cancel, None);
            // Pull… は目立たせないが、Return で押せる（macOS 版の keyEquivalent "\r" の素のボタン）。
            let pull = sheet.button("Pull…", Response::Other, None);
            sheet.window.set_default_widget(Some(&pull));
            sheet.button("Force Push", Response::Ok, Some(Style::Destructive));
        } else {
            sheet.buttons(if replace { "Force Push" } else { "Push" }, replace, None);
        }
        match sheet.run().await {
            Response::Ok => {
                let (remote, remote_branch) = upstream
                    .split_once('/')
                    .map(|(r, b)| (r.to_owned(), b.to_owned()))
                    .unwrap_or_default();
                let command = json!({
                    "op": "push", "remote": remote, "branch": branch, "remoteBranch": remote_branch,
                    "force": replace, "expect": if replace { state.upstream_target.clone() } else { None },
                    "setUpstream": false,
                });
                actions.perform_in(repo, vec![command], move |reply| {
                    if reply["ok"].as_bool() == Some(true)
                        && let Some(then) = then
                    {
                        then();
                    }
                });
            }
            Response::Other => pull_in(&actions, target, "git"),
            Response::Cancel => {}
        }
    });
}

/// 上流のないブランチを初めて送る（Publish）。送り先のリモートとそこでの名前を選ばせ、送ったらそれを上流にする。
pub fn publish(actions: &Rc<Actions>, branch: &str, then: Option<Box<dyn FnOnce()>>) {
    if let Some(target) = Target::current(actions) {
        publish_in(actions, target, branch, then);
    }
}

/// [`publish`] を `target` の worktree で（送ったら、その worktree のブランチの上流にする）。
pub fn publish_in(
    actions: &Rc<Actions>,
    target: Target,
    branch: &str,
    then: Option<Box<dyn FnOnce()>>,
) {
    let (actions, branch) = (actions.clone(), branch.to_owned());
    glib::spawn_future_local(async move {
        let repo = target.repo.clone();
        let remotes: Vec<String> = run(&repo, json!({ "op": "remotes" })).await["info"]["remotes"]
            .as_array()
            .into_iter()
            .flatten()
            .filter_map(|r| r["name"].as_str().map(str::to_owned))
            .collect();
        let window = parent(&actions);
        if remotes.is_empty() {
            target
                .inform(
                    window.as_ref(),
                    &tr!("Can’t Publish"),
                    &tr!("This repository has no remotes. Add one in Repository > Add Remote…."),
                )
                .await;
            return;
        }
        let config = run(&repo, json!({ "op": "configList" })).await;
        let value = |key: &str| {
            config["info"]["entries"]
                .as_array()
                .into_iter()
                .flatten()
                .rev()
                .find(|e| {
                    e["key"]
                        .as_str()
                        .is_some_and(|k| k.eq_ignore_ascii_case(key))
                })
                .and_then(|e| e["value"].as_str().map(str::to_owned))
        };
        let preferred = [
            value(&format!("branch.{branch}.pushRemote")),
            value("remote.pushDefault"),
            Some(if remotes.len() == 1 {
                remotes[0].clone()
            } else {
                "origin".to_owned()
            }),
        ]
        .into_iter()
        .flatten()
        .find(|r| remotes.contains(r));
        let sheet = target.sheet(
            window.as_ref(),
            &tr!("Publish {branch}?", branch = branch),
            &tr!(
                "This creates the branch on the remote and makes it the upstream (where Pull and Push go from now on)."
            ),
        );
        let refs: Vec<&str> = remotes.iter().map(String::as_str).collect();
        let remote = gtk::DropDown::from_strings(&refs);
        if let Some(p) = &preferred {
            remote.set_selected(remotes.iter().position(|r| r == p).unwrap_or(0) as u32);
        }
        // Return で Publish（macOS 版の入力欄と同じ）。
        let name = gtk::Entry::builder()
            .text(&branch)
            .hexpand(true)
            .activates_default(true)
            .build();
        sheet.add(&row(&tr!("Remote"), &remote));
        sheet.add(&row(&tr!("Name there"), &name));
        let publish = sheet.buttons("Publish", false, None);
        // 名前が空なら押せない（黙って閉じない）。
        name.connect_changed(move |e| publish.set_sensitive(!e.text().trim().is_empty()));
        if sheet.run().await != Response::Ok {
            return;
        }
        let remote = remotes[remote.selected() as usize].clone();
        let remote_branch = name.text().trim().to_owned();
        if remote_branch.is_empty() {
            return;
        }
        let there = format!("{remote}/{remote_branch}");
        let r = repo.clone();
        let exists = gio::spawn_blocking(move || r.load_refs().ok())
            .await
            .ok()
            .flatten()
            .is_some_and(|refs| {
                refs.refs
                    .entries
                    .iter()
                    .any(|i| i.kind == amonhen_model::RefKind::Remote && i.name == there)
            });
        // その名前のブランチがもうリモートにある（最後の Fetch の時点）。作るのではなく、それを上流にして送る。
        if exists {
            let outgoing = between(&repo, &there, &branch, 1).await.count;
            let incoming = between(&repo, &branch, &there, 1).await.count;
            let set_upstream = vec![
                json!({ "op": "configSet", "key": format!("branch.{branch}.remote"), "value": remote }),
                json!({ "op": "configSet", "key": format!("branch.{branch}.merge"), "value": format!("refs/heads/{remote_branch}") }),
            ];
            let title = tr!("{target} already exists", target = there);
            if incoming > 0 {
                let sheet = target.sheet(
                    window.as_ref(),
                    &title,
                    &tr!(
                        "It has {count} commits that {branch} doesn’t (as of the last Fetch), so pushing would be refused. Make it the upstream and Pull first.",
                        count = incoming,
                        branch = branch
                    ),
                );
                sheet.buttons(&tr!("Set Upstream"), false, None);
                if sheet.run().await == Response::Ok {
                    actions.perform_in(repo, set_upstream, |_| {});
                }
                return;
            }
            let sheet = target.sheet(
                window.as_ref(),
                &title,
                &if outgoing > 0 {
                    tr!(
                        "This pushes {count} commits to it and makes it the upstream.",
                        count = outgoing
                    )
                } else {
                    tr!(
                        "It is the same as {branch}. This makes it the upstream.",
                        branch = branch
                    )
                },
            );
            let ok = if outgoing > 0 {
                "Push".to_owned()
            } else {
                tr!("Set Upstream")
            };
            sheet.buttons(&ok, false, None);
            if sheet.run().await != Response::Ok {
                return;
            }
        }
        actions.perform_in(
            repo,
            vec![json!({
                "op": "push", "remote": remote, "branch": branch, "remoteBranch": remote_branch,
                "force": false, "setUpstream": true,
            })],
            move |reply| {
                if reply["ok"].as_bool() == Some(true)
                    && let Some(then) = then
                {
                    then();
                }
            },
        );
    });
}

/// 切り替える先。
pub enum CheckoutTarget {
    Branch(String),
    /// リモートのブランチを追跡するローカルブランチを作って切り替える。
    Track(String),
    /// コミットを detached HEAD で。
    Detach(String),
    /// コミット（16 進）を detached HEAD で。シートには短い ID の代わりに名前（タグなど）を出す。
    DetachNamed(String, String),
}

/// Checkout の前に、何が起きるか（作業中の変更はそのまま持って行く、追跡ブランチを作る、detached になる）を見せる。
pub fn checkout(actions: &Rc<Actions>, target: CheckoutTarget) {
    // ほかの worktree が checkout しているブランチは、git と同じく押し通さず（--ignore-other-worktrees は
    // 使わない）、その worktree を書き込む先にする。
    if let CheckoutTarget::Branch(name) = &target
        && let Some((_, path)) = actions.worktree_using(name)
    {
        return actions.edit_worktree(&path);
    }
    // 選んだときの worktree で読み、その名前を書き、そこで切り替える（読んでいる間に書き込む先を替えても）。
    let Some(target_tree) = Target::current(actions) else {
        return;
    };
    let actions = actions.clone();
    glib::spawn_future_local(async move {
        let r = target_tree.repo.clone();
        let changed = gio::spawn_blocking(move || {
            r.load_status().map_or(0, |s| {
                s.status
                    .entries
                    .iter()
                    .filter(|e| e.kind != amonhen_model::StatusKind::Untracked)
                    .count()
            })
        })
        .await
        .unwrap_or(0);
        let (title, command, line) = match &target {
            CheckoutTarget::Branch(name) => (
                tr!("Checkout {name}?", name = name),
                json!({ "op": "checkout", "branch": name }),
                String::new(),
            ),
            CheckoutTarget::Track(remote) => (
                tr!("Checkout {name}?", name = remote),
                json!({ "op": "track", "remoteBranch": remote }),
                tr!(
                    "Creates {local} tracking {remote}.",
                    local = remote.split_once('/').map_or(remote.as_str(), |(_, b)| b),
                    remote = remote
                ),
            ),
            CheckoutTarget::Detach(oid) => (
                tr!("Checkout {name}?", name = &oid[..oid.len().min(8)]),
                json!({ "op": "detach", "oid": oid }),
                tr!("HEAD is detached (on no branch)."),
            ),
            CheckoutTarget::DetachNamed(oid, name) => (
                tr!("Checkout {name}?", name = name),
                json!({ "op": "detach", "oid": oid }),
                tr!("HEAD is detached (on no branch)."),
            ),
        };
        let mut lines = vec![line];
        if changed > 0 {
            lines.push(tr!(
                "{count} files with uncommitted changes come along.",
                count = changed
            ));
        }
        let message = lines
            .into_iter()
            .filter(|l| !l.is_empty())
            .collect::<Vec<_>>()
            .join(" ");
        let sheet = target_tree.sheet(parent(&actions).as_ref(), &title, &message);
        sheet.buttons("Checkout", false, None);
        if sheet.run().await == Response::Ok {
            actions.perform_in(target_tree.repo, vec![command], |_| {});
        }
    });
}

/// 確かめてから `commands` を順に実行する（Undo できる操作）。
pub fn confirm_then(
    actions: &Rc<Actions>,
    title: String,
    message: String,
    ok: String,
    destructive: bool,
    commands: Vec<Value>,
) {
    confirm_sheet(
        actions,
        None,
        true,
        title,
        message,
        ok,
        destructive,
        commands,
    );
}

/// [`confirm_then`] と同じで、worktree の名前を書かない（作業ツリーによらない ref・リモートの操作: タグ、
/// fast-forward、リモートの削除など。macOS 版の `confirm` と同じ）。
pub fn confirm_ref_then(
    actions: &Rc<Actions>,
    title: String,
    message: String,
    ok: String,
    destructive: bool,
    commands: Vec<Value>,
) {
    confirm_sheet(
        actions,
        None,
        false,
        title,
        message,
        ok,
        destructive,
        commands,
    );
}

/// [`confirm_ref_then`] と同じで、書き込む先の worktree ではなく `repo` で実行する（Working Copy で選んだ
/// ファイルを捨てる。確かめている間に書き込む先を替えても、そのファイルの worktree に効かせる）。
pub fn confirm_ref_in(
    actions: &Rc<Actions>,
    repo: Arc<Repository>,
    title: String,
    message: String,
    ok: String,
    destructive: bool,
    commands: Vec<Value>,
) {
    confirm_sheet(
        actions,
        Some(Target {
            repo,
            worktree: None,
        }),
        false,
        title,
        message,
        ok,
        destructive,
        commands,
    );
}

#[allow(clippy::too_many_arguments)]
fn confirm_sheet(
    actions: &Rc<Actions>,
    target: Option<Target>,
    named: bool,
    title: String,
    message: String,
    ok: String,
    destructive: bool,
    commands: Vec<Value>,
) {
    let actions = actions.clone();
    glib::spawn_future_local(async move {
        let parent = parent(&actions);
        let sheet = match (&target, named) {
            (Some(target), true) => target.sheet(parent.as_ref(), &title, &message),
            (None, true) => Sheet::new(parent.as_ref(), &title, &message),
            (_, false) => Sheet::unnamed(parent.as_ref(), &title, &message),
        };
        sheet.buttons(&ok, destructive, None);
        if sheet.run().await == Response::Ok {
            match target {
                Some(target) => actions.perform_in(target.repo, commands, |_| {}),
                None => actions.perform_sequence(commands),
            }
        }
    });
}

/// 確かめてから merge・rebase の `commands` を順に実行する。`ours` に `theirs` を取り込むとコンフリクトするかを
/// 裏で調べて見せる（`estimate` なら rebase の見込み）。サイドバーへのドロップのように、今のブランチ以外へ
/// 取り込むとき（macOS 版の `integrateWithConfirmation`）。
pub fn confirm_integrate(
    actions: &Rc<Actions>,
    title: String,
    ok: &'static str,
    ours: String,
    theirs: Vec<String>,
    estimate: bool,
    commands: Vec<Value>,
) {
    // 選んだときの worktree の名前を書き、そこで取り込む。
    let Some(target) = Target::current(actions) else {
        return;
    };
    let actions = actions.clone();
    glib::spawn_future_local(async move {
        let repo = target.repo.clone();
        let sheet = target.sheet(parent(&actions).as_ref(), &title, &can_undo());
        // merge なら取り込み方を選べる（macOS 版と同じ）。
        let merging = commands
            .iter()
            .any(|c| matches!(c["op"].as_str(), Some("merge" | "mergeInto")));
        let modes = merging.then(|| MergeModes::new(theirs.len() == 1));
        if let Some(modes) = &modes {
            sheet.add(&modes.row);
        }
        // 1 つを merge するなら、前と後の絵（読んでからシートを出す。macOS 版と同じ）。
        if !estimate && let [rev] = theirs.as_slice() {
            let preview = run(
                &repo,
                json!({ "op": "mergePreview", "theirs": rev, "ours": ours }),
            )
            .await["info"]
                .clone();
            let into = if ours == "HEAD" {
                actions.head().unwrap_or_else(|| "HEAD".to_owned())
            } else {
                ours.clone()
            };
            if let Some(drawing) =
                crate::rewritedraw::for_merge(&preview, &into, tr!("After the merge"))
            {
                if let Some(modes) = &modes {
                    modes.hide_drawing_unless_git(&drawing);
                }
                sheet.add(&drawing);
            }
        }
        let forecast = forecast_label();
        sheet.add(&forecast);
        sheet.buttons(ok, false, None);
        let (label, several) = (forecast.clone(), theirs.len() > 1);
        glib::spawn_future_local(async move {
            let f = predict_merge(&repo, &ours, &theirs).await;
            show_forecast(&label, f.as_ref(), estimate || several);
        });
        if sheet.run().await == Response::Ok {
            let commands = match &modes {
                Some(modes) => with_merge_mode(commands, modes.mode()),
                None => commands,
            };
            actions.perform_in(target.repo, commands, |_| {});
        }
    });
}

/// Cherry-pick・Revert の前に確かめる。`commits` は（16 進, merge か）を、実行する順に。
pub fn pick(actions: &Rc<Actions>, revert: bool, commits: Vec<(String, bool)>) {
    // 選んだときの worktree のブランチを読み、そこに足す（読んでいる間に書き込む先を替えても）。
    let Some(target) = Target::current(actions) else {
        return;
    };
    let actions = actions.clone();
    glib::spawn_future_local(async move {
        let repo = target.repo.clone();
        let onto = gio::spawn_blocking(move || repo.load_status().ok()?.status.branch.clone())
            .await
            .ok()
            .flatten()
            .unwrap_or_else(|| "HEAD".to_owned());
        let what = if commits.len() == 1 {
            crate::titles::short(&commits[0].0).to_owned()
        } else {
            tr!("{count} commits", count = commits.len())
        };
        let title = if revert {
            tr!("Revert {what} on {onto}?", what = what, onto = onto)
        } else {
            tr!("Cherry-pick {what} onto {onto}?", what = what, onto = onto)
        };
        let message = format!(
            "{}{}{}",
            if revert {
                tr!("Adds commits that undo them.")
            } else {
                tr!("Adds copies of them.")
            },
            amonhen_model::i18n::sentence_gap(),
            can_undo()
        );
        // 1 つの命令で（git cherry-pick A B C と同じく、コンフリクトで止まったら残りは git が覚えていて、Continue・
        // Skip で続く。1 つずつ実行すると、止まったところで残りが黙って落ちる）。
        let op = if revert { "revert" } else { "cherryPick" };
        let merge = commits.iter().any(|(_, merge)| *merge);
        let oids: Vec<String> = commits.into_iter().map(|(oid, _)| oid).collect();
        // 前と後の絵（今の先端の上に、作るコミット。macOS 版と同じ）。読んでからシートを出す。
        let preview = run(
            &target.repo,
            json!({ "op": "pickPreview", "oids": oids, "revert": revert }),
        )
        .await["info"]
            .clone();
        let commands = vec![json!({ "op": op, "oids": oids, "isMerge": merge })];
        let ok = if revert { "Revert" } else { "Cherry-pick" };
        let sheet = target.sheet(parent(&actions).as_ref(), &title, &message);
        let kind = if revert {
            crate::rewritedraw::PickKind::Revert
        } else {
            crate::rewritedraw::PickKind::CherryPick
        };
        if let Some(drawing) = crate::rewritedraw::for_pick(&preview, &onto, kind) {
            sheet.add(&drawing);
        }
        sheet.buttons(ok, false, None);
        if sheet.run().await == Response::Ok {
            actions.perform_in(target.repo, commands, |_| {});
        }
    });
}

/// stash を作業ツリーに戻す前に、どの stash かを見せる。`pop` なら一覧から消す（コンフリクトしたら残す）。
pub fn pop(actions: &Rc<Actions>, name: &str, message: Option<&str>, pop: bool) {
    let what = if pop {
        tr!("Applies it to the working tree and removes it from the list.")
    } else {
        tr!("Applies it to the working tree. It stays in the list.")
    };
    let mut text = message.map(|m| format!("“{m}”\n")).unwrap_or_default();
    text.push_str(&format!(
        "{what}{}{}",
        amonhen_model::i18n::sentence_gap(),
        can_undo()
    ));
    let title = if pop {
        tr!("Pop {name}?", name = name)
    } else {
        tr!("Apply the stash {name}?", name = name)
    };
    confirm_then(
        actions,
        title,
        text,
        if pop { "Pop" } else { "Apply" }.to_owned(),
        false,
        vec![json!({ "op": "stashApply", "name": name, "pop": pop })],
    );
}

/// ほかのブランチの Pull で、進めるだけで済むとき: checkout せずに上流まで進める前に確かめる（前と後の絵つき。
/// macOS 版の `fastForwardWithConfirmation(_:to:pull:)`）。
fn pull_fast_forward(actions: &Rc<Actions>, name: &str, upstream: &str) {
    let (actions, name, upstream) = (actions.clone(), name.to_owned(), upstream.to_owned());
    glib::spawn_future_local(async move {
        let Some(repo) = actions.repo() else { return };
        let preview = run(
            &repo,
            json!({ "op": "movePreview", "from": name, "to": upstream, "branch": name }),
        )
        .await["info"]
            .clone();
        let title = tr!(
            "Pull {branch} from {upstream}?",
            branch = name,
            upstream = upstream
        );
        let message = format!(
            "{}{}{}",
            tr!("Moves {name} forward (fast-forward).", name = name),
            amonhen_model::i18n::sentence_gap(),
            can_undo()
        );
        let sheet = Sheet::unnamed(parent(&actions).as_ref(), &title, &message);
        if !preview["drawing"].is_null() {
            let (area, set) = crate::rewritedraw::new_move(crate::rewritedraw::Move {
                moving: name.clone(),
                kind: "local",
                after_title: tr!("After the pull"),
                lost_note: String::new(),
                lost_red: false,
                removes: false,
            });
            set(&preview);
            sheet.add(&area);
        }
        sheet.buttons("Pull", false, None);
        if sheet.run().await == Response::Ok {
            actions.perform_sequence(vec![json!({ "op": "fastForward", "branch": name })]);
        }
    });
}

/// ローカルブランチ `name` に上流を Pull する。今のブランチなら Pull のシート（取り込み方を選ぶ）。ほかのブランチは、
/// 先に Fetch して、進めるだけで済めば checkout せずに進める（作業ツリーがないので merge・rebase はできない）。両方に
/// 新しいコミットがあれば、checkout してから Pull のシートで取り込み方を選ぶ（そう断ってから。macOS 版の
/// `pullBranchWithConfirmation`）。
pub fn pull_branch(actions: &Rc<Actions>, name: &str) {
    if actions.head().as_deref() == Some(name) {
        return pull(actions, "git");
    }
    let Some(target) = Target::current(actions) else {
        return;
    };
    let (actions, name) = (actions.clone(), name.to_owned());
    glib::spawn_future_local(async move {
        let Some(before) = sync_state(&actions, &target, Some(name.clone())).await else {
            return;
        };
        let Some((remote, _)) = before.upstream.as_deref().and_then(|u| u.split_once('/')) else {
            return beep(&actions);
        };
        let fetch = json!({ "op": "fetch", "remote": remote });
        let a = actions.clone();
        actions.perform_with(vec![fetch], move |reply| {
            let done = reply["ok"].as_bool() == Some(true)
                && reply["outcome"].as_str().is_none_or(|o| o == "done");
            if !done {
                return;
            }
            glib::spawn_future_local(async move {
                let Some(state) = sync_state(&a, &target, Some(name.clone())).await else {
                    return;
                };
                let upstream = state.upstream.clone().unwrap_or_default();
                if state.incoming.count == 0 {
                    return target
                        .inform(
                            parent(&a).as_ref(),
                            &tr!(
                                "{branch} is up to date with {upstream}",
                                branch = name,
                                upstream = upstream
                            ),
                            "",
                        )
                        .await;
                }
                if state.outgoing.count == 0 {
                    return pull_fast_forward(&a, &name, &upstream);
                }
                let sheet = Sheet::unnamed(
                    parent(&a).as_ref(),
                    &tr!("Checkout {branch} to Pull?", branch = name),
                    &tr!(
                        "{branch} and {upstream} both have new commits. Merging or rebasing them needs {branch} checked out; Pull then asks how.",
                        branch = name,
                        upstream = upstream
                    ),
                );
                sheet.buttons("Checkout", false, None);
                if sheet.run().await != Response::Ok {
                    return;
                }
                let after = a.clone();
                a.perform_with(
                    vec![json!({ "op": "checkout", "branch": name })],
                    move |reply| {
                        let done = reply["ok"].as_bool() == Some(true)
                            && reply["outcome"].as_str().is_none_or(|o| o == "done");
                        if done {
                            pull(&after, "git");
                        }
                    },
                );
            });
        });
    });
}

/// Undo の前に、何を戻すかを見せる。
pub fn undo(actions: &Rc<Actions>) {
    // 選んだときの worktree の最後の操作を見せ、それを戻す（読んでいる間に書き込む先を替えても）。
    let Some(target) = Target::current(actions) else {
        return;
    };
    let actions = actions.clone();
    glib::spawn_future_local(async move {
        let peek = run(&target.repo, json!({ "op": "undoPeek" })).await;
        let Some(label) = peek["label"].as_str() else {
            return beep(&actions);
        };
        let what = match peek["info"]["kind"].as_str() {
            Some("files") => tr!("Puts the files back as they were. HEAD and the index stay."),
            Some("stash") => tr!("Brings back the dropped stash."),
            Some("rename") => tr!("Gives the branch its earlier name back."),
            _ => tr!("Returns HEAD and the branches to where they were."),
        };
        let sheet = target.sheet(
            parent(&actions).as_ref(),
            &tr!("Undo “{label}”?", label = label),
            &what,
        );
        // ブランチが戻るなら、前と後の絵（今のブランチを先に。作られた・消されたブランチは描かない。macOS 版と同じ）。
        let moves = peek["info"]["moves"]
            .as_array()
            .cloned()
            .unwrap_or_default();
        let both = |m: &&Value| m["from"].is_string() && m["to"].is_string();
        let head = peek["info"]["head"].as_str();
        let chosen = moves
            .iter()
            .filter(both)
            .find(|m| m["name"].as_str() == head)
            .or_else(|| moves.iter().find(both));
        if let Some(m) = chosen {
            let preview = run(
                &target.repo,
                json!({ "op": "movePreview", "from": m["from"], "to": m["to"] }),
            )
            .await["info"]
                .clone();
            if !preview["drawing"].is_null() {
                let (area, set) = crate::rewritedraw::new_move(crate::rewritedraw::Move {
                    moving: m["name"].as_str().unwrap_or("HEAD").to_owned(),
                    kind: "local",
                    after_title: tr!("After the undo"),
                    lost_note: tr!("taken off"),
                    lost_red: false,
                    removes: false,
                });
                set(&preview);
                sheet.add(&area);
            }
        }
        sheet.buttons("Undo", false, None);
        if sheet.run().await == Response::Ok {
            actions.perform_in(target.repo, vec![json!({ "op": "undo" })], |_| {});
        }
    });
}

/// 相手の決まった Merge・Rebase の前に確かめる。
pub fn integrate(actions: &Rc<Actions>, rev: &str, current: &str, rebase: bool) {
    integrate_sheet(
        actions,
        vec![(rev.to_owned(), rev.to_owned())],
        current,
        rebase,
        false,
    );
}

/// メニューの Merge…・Rebase…: 同じシートで相手を選ぶ（`choices` は名前と rev、最初のものから）。題と説明は
/// 選ぶ前のもので変わらない（macOS 版の `chooseRevision`）。
pub fn integrate_choosing(
    actions: &Rc<Actions>,
    choices: Vec<(String, String)>,
    current: &str,
    rebase: bool,
) {
    integrate_sheet(actions, choices, current, rebase, true);
}

/// Merge・Rebase の前に確かめる。`chooser` なら相手を選ぶシート（題は「X に merge する」、選ぶ欄はいつも出す）、
/// でなければ決まった相手の問いと Undo の文。コンフリクトの見込み（rebase なら書き換えの見通し: 一緒に動く
/// ブランチ、push 済み、コミットごとのコンフリクト）を裏で調べて見せ、rebase なら積み重ねたブランチを動かすかを
/// この操作だけ選べる。
fn integrate_sheet(
    actions: &Rc<Actions>,
    choices: Vec<(String, String)>,
    current: &str,
    rebase: bool,
    chooser: bool,
) {
    // 選んだときの worktree（`current` はそのブランチ）の名前を書き、そこで取り込む。
    let Some(target) = Target::current(actions) else {
        return;
    };
    let (actions, current) = (actions.clone(), current.to_owned());
    glib::spawn_future_local(async move {
        let repo = target.repo.clone();
        if choices.is_empty() {
            return;
        }
        let title_for = {
            let current = current.clone();
            move |rev: &str| {
                if rebase {
                    tr!("Rebase {target} onto {rev}?", target = current, rev = rev)
                } else {
                    tr!("Merge {rev} into {target}?", rev = rev, target = current)
                }
            }
        };
        let sheet = if !chooser {
            target.sheet(
                parent(&actions).as_ref(),
                &title_for(&choices[0].0),
                &can_undo(),
            )
        } else if rebase {
            Sheet::unnamed(
                parent(&actions).as_ref(),
                &tr!("Rebase {name}", name = current),
                &tr!("The branch, tag or commit to rebase onto"),
            )
        } else {
            Sheet::unnamed(
                parent(&actions).as_ref(),
                &tr!("Merge into {name}", name = current),
                &tr!("The branch, tag or commit to merge in"),
            )
        };
        let labels: Vec<&str> = choices.iter().map(|(l, _)| l.as_str()).collect();
        let picker = gtk::DropDown::from_strings(&labels);
        // 探す欄は、名前で絞り込む式がないと何も絞らない（`Actions::choose` と同じ）。
        picker.set_expression(Some(gtk::PropertyExpression::new(
            gtk::StringObject::static_type(),
            gtk::Expression::NONE,
            "string",
        )));
        picker.set_enable_search(true);
        picker.set_halign(gtk::Align::Start);
        picker.set_size_request(320, -1);
        if chooser {
            sheet.add(&picker);
        }
        // merge なら取り込み方を選べる（相手は 1 つ。macOS 版と同じ）。
        let modes = (!rebase).then(|| MergeModes::new(true));
        if let Some(modes) = &modes {
            sheet.add(&modes.row);
        }
        // rebase なら、前と後の絵（今のブランチの rebase のとき）。
        let (drawing, set_drawing) = crate::rewritedraw::new();
        // merge なら、選んだ相手の前と後の絵（選び直すと替わる。macOS 版と同じ）。
        let merge_box = gtk::Box::new(gtk::Orientation::Vertical, 0);
        if rebase {
            sheet.add(&drawing);
        } else {
            sheet.add(&merge_box);
        }
        if let Some(modes) = &modes {
            modes.hide_drawing_unless_git(&merge_box);
        }
        let forecast = forecast_label();
        sheet.add(&forecast);
        let update_refs = gtk::CheckButton::with_label(&tr!("Also move the stacked branches"));
        update_refs.set_tooltip_text(Some(&tr!(
            "For this rebase only (git’s --update-refs). Starts from rebase.updateRefs."
        )));
        update_refs.set_visible(false);
        if rebase {
            sheet.add(&update_refs);
        }
        sheet.buttons(if rebase { "Rebase" } else { "Merge" }, false, None);
        let chosen = {
            let (picker, choices) = (picker.clone(), choices.clone());
            move || choices[picker.selected() as usize].clone()
        };
        // 見込みを読む（相手や、積み重ねたブランチを動かすかを変えたら読み直す。古い答えは捨てる）。
        let generation = Rc::new(std::cell::Cell::new(0u32));
        // 積み重ねたブランチを動かすかを自分で選んだか（選ぶまでは git の設定のとおり。onto を替えても選んだまま）、
        // git の設定（rebase.updateRefs）、プログラムから切り替えている間か（macOS 版と同じ）。
        let touched = Rc::new(std::cell::Cell::new(false));
        let configured = Rc::new(std::cell::Cell::new(false));
        let syncing = Rc::new(std::cell::Cell::new(false));
        // 最初の絵を描けた知らせ（シートを出すのを待つ）。
        let (drawn_tx, drawn_rx) = async_channel::bounded::<()>(1);
        let load = {
            let (repo, forecast, update_refs, chosen, generation, set_drawing) = (
                repo.clone(),
                forecast.clone(),
                update_refs.clone(),
                chosen.clone(),
                generation.clone(),
                set_drawing.clone(),
            );
            let (touched, configured, syncing) =
                (touched.clone(), configured.clone(), syncing.clone());
            let drawn_tx = drawn_tx.clone();
            let (merge_box, into) = (merge_box.clone(), current.clone());
            Rc::new(move || {
                let g = generation.get() + 1;
                generation.set(g);
                let choice = touched.get().then(|| update_refs.is_active());
                let (repo, forecast, update_refs, generation, set_drawing) = (
                    repo.clone(),
                    forecast.clone(),
                    update_refs.clone(),
                    generation.clone(),
                    set_drawing.clone(),
                );
                let (touched, configured, syncing, drawn_tx) = (
                    touched.clone(),
                    configured.clone(),
                    syncing.clone(),
                    drawn_tx.clone(),
                );
                let (merge_box, into) = (merge_box.clone(), into.clone());
                let rev = chosen().1;
                forecast.set_text(&tr!("Checking for conflicts…"));
                forecast.remove_css_class("warning");
                glib::spawn_future_local(async move {
                    if !rebase {
                        let preview = run(&repo, json!({ "op": "mergePreview", "theirs": rev }))
                            .await["info"]
                            .clone();
                        if generation.get() == g {
                            while let Some(child) = merge_box.first_child() {
                                merge_box.remove(&child);
                            }
                            if let Some(area) = crate::rewritedraw::for_merge(
                                &preview,
                                &into,
                                tr!("After the merge"),
                            ) {
                                merge_box.append(&area);
                            }
                            let _ = drawn_tx.try_send(());
                        }
                        let f = predict_merge(&repo, "HEAD", &[rev]).await;
                        if generation.get() == g {
                            show_forecast(&forecast, f.as_ref(), false);
                        }
                        return;
                    }
                    let mut command = json!({ "op": "rewritePreview", "onto": rev });
                    if let Some(c) = choice {
                        command["updateRefs"] = json!(c);
                    }
                    let info = run(&repo, command).await["info"].clone();
                    if generation.get() != g {
                        return;
                    }
                    set_drawing(&info);
                    let _ = drawn_tx.try_send(());
                    let (lines, conflicts) = rewrite_lines(&info);
                    forecast.set_text(&lines.join("\n"));
                    if conflicts {
                        forecast.add_css_class("warning");
                    }
                    // 積み重ねたブランチがあり、git が動かせるときだけ選べる（最初は git の設定のとおり）。
                    let stacked = info["moving"].as_array().is_some_and(|m| !m.is_empty())
                        || info["staying"].as_array().is_some_and(|s| {
                            s.iter()
                                .any(|b| matches!(b["reason"].as_str(), Some("setting" | "off")))
                        });
                    let available = info["updateRefs"]["available"].as_bool() == Some(true);
                    if !touched.get() {
                        let on = info["updateRefs"]["configured"].as_bool() == Some(true);
                        configured.set(on);
                        // 設定のとおりにするのは選んだことにしない（切り替えの知らせで読み直さない）。
                        syncing.set(true);
                        update_refs.set_active(on);
                        syncing.set(false);
                    }
                    // git が古くて動かせなければ、押せなくして理由を出す（macOS 版と同じ）。
                    update_refs.set_visible(stacked);
                    update_refs.set_sensitive(available);
                    if !available {
                        update_refs.set_tooltip_text(Some(&tr!(
                            "Moving stacked branches needs git 2.38 or newer."
                        )));
                    }
                });
            })
        };
        load();
        let (l, t, sy) = (load.clone(), touched.clone(), syncing.clone());
        update_refs.connect_toggled(move |_| {
            if !sy.get() {
                t.set(true);
                l();
            }
        });
        let (l, heading, title_for, c) = (
            load.clone(),
            sheet.heading.clone(),
            title_for.clone(),
            chosen.clone(),
        );
        picker.connect_selected_notify(move |_| {
            if !chooser {
                heading.set_text(&title_for(&c().0));
            }
            l();
        });
        // rebase・merge の絵は、読み終えてから出す（出した直後に窓の背が伸びると、GNOME の Mutter は開くときの拡大の
        // 動きのまま止め、シートが大きくずれて描かれる）。遅い場所（SSH 越し）では待ちすぎない。
        let _ = glib::future_with_timeout(std::time::Duration::from_secs(2), drawn_rx.recv()).await;
        if sheet.run().await != Response::Ok {
            return;
        }
        let rev = chosen().1;
        let command = if rebase {
            let mut c = json!({ "op": "rebase", "onto": rev });
            // 選んだときだけ、git の設定と違えば渡す（同じなら git に任せる。macOS 版の `updateRefs`）。
            if update_refs.is_visible()
                && touched.get()
                && update_refs.is_active() != configured.get()
            {
                c["updateRefs"] = json!(update_refs.is_active());
            }
            c
        } else {
            json!({ "op": "merge", "rev": rev })
        };
        let commands = match &modes {
            Some(modes) => with_merge_mode(vec![command], modes.mode()),
            None => vec![command],
        };
        actions.perform_in(target.repo, commands, |_| {});
    });
}

/// Commit and Push のあとの push: 上流があって先に進んでいなければ、聞かずに送る。上流がない・上流が先に
/// 進んでいるときは Push のシート（docs/ux.md の「Toolbar」）。
/// `target` はコミットした worktree。コミットしている間に書き込む先の worktree を替えていても、そこを送り、
/// シートにはその worktree の名前を書く（macOS 版は worktree ごとの `Actions` で送る）。サイドバーは戻さない。
pub fn push_after_commit(actions: &Rc<Actions>, target: Target) {
    let actions = actions.clone();
    glib::spawn_future_local(async move {
        let Some(state) = sync_state(&actions, &target, None).await else {
            return;
        };
        let repo = target.repo.clone();
        match (&state.branch, &state.upstream) {
            (Some(branch), Some(upstream)) if state.incoming.count == 0 => {
                let Some((remote, remote_branch)) = upstream.split_once('/') else {
                    return;
                };
                actions.perform_in(
                    repo,
                    vec![json!({
                        "op": "push", "remote": remote, "branch": branch,
                        "remoteBranch": remote_branch, "force": false, "setUpstream": false,
                    })],
                    |_| {},
                );
            }
            _ => push_in(&actions, target, None, false, None),
        }
    });
}

/// それぞれのブランチにしかないコミット。git と同じく、今のブランチか上流のどちらかに取り込まれていれば消せる。
async fn unique_commits(
    repo: &Arc<Repository>,
    names: &[String],
) -> Result<Vec<(String, CommitRange, String)>, String> {
    let r = repo.clone();
    let refs = gio::spawn_blocking(move || r.load_refs().map_err(|e| e.to_string()))
        .await
        .unwrap_or_else(|_| Err(tr!("Couldn’t check the branches")))?;
    let mut unique = Vec::new();
    for name in names {
        let item = refs
            .refs
            .entries
            .iter()
            .find(|i| i.kind == amonhen_model::RefKind::Local && &i.name == name);
        let upstream = item.and_then(|i| if i.gone { None } else { i.detail.clone() });
        let from_head = try_between(repo, "HEAD", name, 30).await?;
        // 比べた相手（今のブランチか上流）も返す（消したときの絵に使う）。
        let (only, against) = match upstream {
            Some(u) if from_head.count > 0 => {
                let from_upstream = try_between(repo, &u, name, 30).await?;
                if from_upstream.count < from_head.count {
                    (from_upstream, u)
                } else {
                    (from_head, "HEAD".to_owned())
                }
            }
            _ => (from_head, "HEAD".to_owned()),
        };
        unique.push((name.clone(), only, against));
    }
    Ok(unique)
}

/// ブランチを消す前に確かめる。今のブランチにも上流にも取り込まれていないコミットがあれば、それを並べて見せ、
/// Delete Anyway（`-D`）で消す。どちらも Undo で戻せる。
pub fn delete_branches(actions: &Rc<Actions>, names: Vec<String>) {
    // 選んだときの worktree の HEAD と比べ、その名前を書き、そこで消す（`-d` が見る HEAD も同じ worktree）。
    let Some(target) = Target::current(actions) else {
        return;
    };
    let actions = actions.clone();
    // プルリクエストでマージされたもの（中身は既定のブランチにある）は、コミットを並べずに -D で消す（macOS 版と同じ）。
    let by_pull_request: Vec<(String, u64)> = names
        .iter()
        .filter_map(|n| Some((n.clone(), actions.merged_by_pull_request(n)?)))
        .collect();
    let others: Vec<String> = names
        .iter()
        .filter(|n| actions.merged_by_pull_request(n).is_none())
        .cloned()
        .collect();
    glib::spawn_future_local(async move {
        // 調べられなければ、そう知らせて消さない（macOS 版と同じ。数を 0 とみなして `-d` で断られないように）。
        let unique = match unique_commits(&target.repo, &others).await {
            Ok(unique) => unique,
            Err(error) => {
                return target
                    .inform(
                        parent(&actions).as_ref(),
                        &tr!("Couldn’t check the branches"),
                        &error,
                    )
                    .await;
            }
        };
        let unmerged = unique.iter().any(|(_, r, _)| r.count > 0);
        let title = if names.len() == 1 {
            tr!("Delete {name}?", name = names[0])
        } else {
            tr!("Delete {count} branches?", count = names.len())
        };
        let mut message = if names.len() == 1 {
            String::new()
        } else {
            format!("{}\n", names.join(", "))
        };
        match &by_pull_request[..] {
            [] => {}
            [(_, number)] if names.len() == 1 => {
                message.push_str(&tr!(
                    "Pull request #{number} merged its changes.",
                    number = number
                ));
                message.push_str(amonhen_model::i18n::sentence_gap());
            }
            list => {
                let merged: Vec<String> = list.iter().map(|(n, p)| format!("{n} (#{p})")).collect();
                message.push_str(&tr!(
                    "Merged by pull request: {branches}",
                    branches = merged.join(", ")
                ));
                message.push_str(amonhen_model::i18n::sentence_gap());
            }
        }
        if unmerged {
            message.push_str(&tr!(
                "Some commits are on no other branch; they go with the branch."
            ));
            message.push_str(amonhen_model::i18n::sentence_gap());
        }
        message.push_str(&can_undo());
        let sheet = target.sheet(parent(&actions).as_ref(), &title, &message);
        // 1 本を消して、ほかにないコミットがあれば、それが外れる前と後の絵（macOS 版と同じ）。
        if let [(name, range, against)] = &unique[..]
            && names.len() == 1
            && range.count > 0
        {
            let preview = run(
                &target.repo,
                json!({ "op": "deletePreview", "branch": name, "against": against }),
            )
            .await["info"]
                .clone();
            if !preview["drawing"].is_null() {
                let (area, set) = crate::rewritedraw::new_move(crate::rewritedraw::Move {
                    moving: name.clone(),
                    kind: "local",
                    after_title: tr!("After deleting"),
                    lost_note: tr!("goes with the branch"),
                    lost_red: true,
                    removes: true,
                });
                set(&preview);
                sheet.add(&area);
            }
        }
        if unmerged {
            let lists: Vec<(String, &CommitRange, bool)> = unique
                .iter()
                .filter(|(_, r, _)| r.count > 0)
                .map(|(n, r, _)| (tr!("Commits only on {branch}", branch = n), r, true))
                .collect();
            sheet.add(&commit_lists(&lists));
        }
        let ok = if unmerged {
            tr!("Delete Anyway")
        } else {
            tr!("Delete")
        };
        sheet.buttons(&ok, false, None);
        if sheet.run().await != Response::Ok {
            return;
        }
        actions.perform_in(
            target.repo,
            unique
                .into_iter()
                .map(
                    |(name, r, _)| json!({ "op": "deleteBranch", "name": name, "force": r.count > 0 }),
                )
                .chain(
                    by_pull_request.into_iter().map(
                        |(name, _)| json!({ "op": "deleteBranch", "name": name, "force": true }),
                    ),
                )
                .collect(),
            |_| {},
        );
    });
}

/// サイドバーにドラッグしたブランチを、リモートのブランチに送る前に確かめる。送り先が上流なら Push のシート。
/// `force` なら、そのリモートのブランチが最後の Fetch の時点のコミットのときだけ置き換える。
pub fn push_to(actions: &Rc<Actions>, branch: &str, target: &str, command: Value, force: bool) {
    // 選んだときの worktree で読み、そこで送る（上流へなら、その worktree の Push のシート）。
    if let Some(tree) = Target::current(actions) {
        push_to_in(actions, tree, branch, target, command, force, None);
    }
}

/// [`push_to`] を `tree` の worktree で。送り終えたら `then`（fork へ送ってからの Create Pull Request の続き）。
pub fn push_to_in(
    actions: &Rc<Actions>,
    tree: Target,
    branch: &str,
    target: &str,
    command: Value,
    force: bool,
    then: Option<Box<dyn FnOnce()>>,
) {
    let (actions, branch, target) = (actions.clone(), branch.to_owned(), target.to_owned());
    glib::spawn_future_local(async move {
        let r = tree.repo.clone();
        let refs = gio::spawn_blocking(move || r.load_refs().ok())
            .await
            .ok()
            .flatten();
        let find = |kind: amonhen_model::RefKind, name: &str| {
            refs.as_ref().and_then(|r| {
                r.refs
                    .entries
                    .iter()
                    .find(|e| e.kind == kind && e.name == name)
                    .cloned()
            })
        };
        let local = find(amonhen_model::RefKind::Local, &branch);
        if local
            .as_ref()
            .is_some_and(|l| !l.gone && l.detail.as_deref() == Some(target.as_str()))
        {
            return push_in(&actions, tree, Some(branch), force, then);
        }
        let there = find(amonhen_model::RefKind::Remote, &target).and_then(|e| e.target);
        let title = if force {
            tr!(
                "Force push {branch} to {target}?",
                branch = branch,
                target = target
            )
        } else {
            tr!(
                "Push {branch} to {target}?",
                branch = branch,
                target = target
            )
        };
        let message = if force {
            format!(
                "{}{}{}",
                tr!(
                    "{target} loses the commits {branch} doesn’t have.",
                    target = target,
                    branch = branch
                ),
                amonhen_model::i18n::sentence_gap(),
                cant_undo()
            )
        } else if there.is_none() {
            tr!("Creates {target}.", target = target)
        } else {
            String::new()
        };
        // 作業ツリーによらないので、worktree の名前は書かない（macOS 版と同じ）。
        let sheet = Sheet::unnamed(parent(&actions).as_ref(), &title, &message);
        sheet.buttons(if force { "Force Push" } else { "Push" }, force, None);
        if sheet.run().await != Response::Ok {
            return;
        }
        let mut command = command;
        if force && let Some(t) = there {
            command["expect"] = json!(t.to_string());
        }
        actions.perform_in(tree.repo, vec![command], move |reply| {
            if reply["ok"].as_bool() == Some(true)
                && let Some(then) = then
            {
                then();
            }
        });
    });
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_the_worktree_it_was_given() {
        assert_eq!(named(None, "Pushes."), "Pushes.");
        assert_eq!(named(Some("a"), "Pushes."), "In the worktree “a”.\nPushes.");
        assert_eq!(named(Some("a"), ""), "In the worktree “a”.");
    }

    #[test]
    fn rewrite_lines_list_the_branches() {
        let info = json!({
            "moving": [{ "name": "a" }, { "name": "b" }, { "name": "c" }],
            "staying": [],
        });
        assert_eq!(rewrite_lines(&info).0[0], "Also moves a, b, and c.");
    }

    #[test]
    fn the_wide_sheet_is_most_of_the_parent() {
        assert_eq!(wide_size(1600, 1000), (1360, 850));
        assert_eq!(wide_size(800, 400), (820, 480));
        assert_eq!(wide_size(0, 0), (820, 480));
    }

    #[test]
    fn forecast_from_reply() {
        // 失敗した答え（SSH が切れた、rev がないなど）は、版のせいにせず None。
        assert!(MergeForecast::from_reply(&json!({ "ok": false, "error": "x" })).is_none());
        // 調べられた答え。
        let f = MergeForecast::from_reply(&json!({ "ok": true, "info": { "conflicts": ["a"] } }))
            .unwrap();
        assert_eq!(f.conflicts, Some(vec!["a".to_owned()]));
        // 版が古くて調べられない（conflicts がない）。
        let f = MergeForecast::from_reply(&json!({ "ok": true, "info": {} })).unwrap();
        assert!(f.conflicts.is_none());
    }
}
