//! コミットのメッセージの入力の補助（macOS 版の `WorkingCopyViewController` の「コミットの入力の補助」）:
//! - 書きかけの下書き（コミットするまで、アプリを終えても残る）と、なければテンプレート
//! - 最近のコミットのメッセージ（ボタンのメニューと、件名の欄の Alt+↑・Alt+↓）
//! - Conventional Commits の型、Co-authored-by・Signed-off-by のトレーラー
//! - Commit ▾ の Fixup Commit For・Squash Commit For

use std::cell::{Cell, RefCell};
use std::rc::Rc;
use std::sync::Arc;

use amonhen_core::Repository;
use amonhen_model::tr;
use gtk::prelude::*;
use gtk::{gio, glib};
use serde_json::json;

use crate::menu::{Item, action};

/// 最近のコミット（メッセージ、作者、メール）。
type Recent = Vec<(String, String, String)>;

thread_local! {
    /// 開いている入力欄（終えるときに、待っている下書きを書く）。
    static OPEN: RefCell<Vec<std::rc::Weak<MessageAids>>> = RefCell::default();
}

/// 待っている下書きをすべてすぐ書く（アプリを終えるとき。少し待つ間に終えても、最後に打った字を失わない）。
pub fn flush_all() {
    let open: Vec<Rc<MessageAids>> = OPEN.with(|o| {
        let mut o = o.borrow_mut();
        o.retain(|w| w.strong_count() > 0);
        o.iter().filter_map(std::rc::Weak::upgrade).collect()
    });
    for aids in open {
        aids.flush_draft();
    }
}

/// `repo` の下書きを覚える鍵（worktree ごと）。
/// 件名の先頭の `type(scope)!: ` を外したもの（`^[a-z]+(\([^)]*\))?!?:\s*`。macOS 版と同じ）。
fn without_commit_type(subject: &str) -> &str {
    let rest = subject.trim_start_matches(|c: char| c.is_ascii_lowercase());
    if rest.len() == subject.len() {
        return subject;
    }
    let rest = match rest.strip_prefix('(') {
        Some(scope) => match scope.split_once(')') {
            Some((_, after)) => after,
            None => return subject,
        },
        None => rest,
    };
    let rest = rest.strip_prefix('!').unwrap_or(rest);
    rest.strip_prefix(':')
        .map_or(subject, |after| after.trim_start())
}

fn draft_key_of(repo: &Repository) -> String {
    draft_key_for(repo.paths().workdir.as_deref())
}

fn draft_key_for(workdir: Option<&std::path::Path>) -> String {
    let place = workdir.map_or_else(|| "remote".to_owned(), |p| p.display().to_string());
    // KeyFile の鍵に使えない文字を避けるため、16 進にする。
    let hex: String = place.bytes().map(|b| format!("{b:02x}")).collect();
    format!("commitDraft.{hex}")
}

/// 下書きとして覚える中身（どちらも空なら None。鍵ごと消す）。
fn draft_value(subject: &str, body: &str) -> Option<String> {
    (!(subject.trim().is_empty() && body.trim().is_empty()))
        .then(|| json!([subject, body]).to_string())
}

const TYPES: [&str; 11] = [
    "feat", "fix", "docs", "style", "refactor", "perf", "test", "build", "ci", "chore", "revert",
];

pub struct MessageAids {
    /// 最近のメッセージを入れるボタン。
    pub history: gtk::Button,
    /// 型・トレーラーを入れるボタン。
    pub insert: gtk::Button,
    subject: gtk::Entry,
    body: gtk::TextView,
    amend: gtk::CheckButton,
    repo: RefCell<Option<Arc<Repository>>>,
    recent: RefCell<Recent>,
    /// Alt+↑・Alt+↓ で呼び出している最近のメッセージ（-1 は呼び出していない）と、呼び出す前の下書き。
    cursor: Cell<isize>,
    before_recall: RefCell<Option<(String, String)>>,
    /// 下書きを覚えないでいる間（中身を入れ替えているとき）。
    quiet: Cell<bool>,
    /// 離れた worktree の欄の中身（鍵は下書きと同じ）。
    fields: RefCell<std::collections::HashMap<String, (String, String)>>,
    /// まだ書いていない下書き（鍵と中身）。打つたびに設定のファイルを書かないよう、少し待ってまとめて書く。
    unsaved_draft: RefCell<Option<(String, String)>>,
    /// AI の提案を入れる前と後の件名・本文と、戻したか（Ctrl+Z 1 回で前に戻し、Ctrl+Shift+Z で入れ直す。
    /// 件名と本文の両方を 1 回で。欄の中身が前とも後とも違えば、ふつうの Undo に任せる）。
    suggestion_undo: RefCell<Option<SuggestionUndo>>,
}

/// AI の提案の Undo（[`MessageAids::remember_suggestion`]）。
struct SuggestionUndo {
    before: (String, String),
    after: (String, String),
    undone: bool,
}

fn icon_button(icon: &str, fallback: &str, tip: &str) -> gtk::Button {
    let button = gtk::Button::new();
    if gtk::IconTheme::for_display(&button.display()).has_icon(icon) {
        button.set_icon_name(icon);
    } else {
        button.set_label(fallback);
    }
    button.set_tooltip_text(Some(tip));
    button.add_css_class("flat");
    button
}

impl MessageAids {
    pub fn new(subject: &gtk::Entry, body: &gtk::TextView, amend: &gtk::CheckButton) -> Rc<Self> {
        let history = icon_button(
            "document-open-recent-symbolic",
            "⟲",
            &tr!(
                "Insert the message of a recent commit (Alt+Up and Alt+Down in the Summary field also work)"
            ),
        );
        let insert = icon_button(
            "list-add-symbolic",
            "+",
            &tr!("Insert a Conventional Commits type, Co-authored-by or Signed-off-by"),
        );
        let this = Rc::new(Self {
            history,
            insert,
            subject: subject.clone(),
            body: body.clone(),
            amend: amend.clone(),
            repo: RefCell::default(),
            recent: RefCell::default(),
            cursor: Cell::new(-1),
            before_recall: RefCell::default(),
            suggestion_undo: RefCell::default(),
            quiet: Cell::new(false),
            fields: RefCell::default(),
            unsaved_draft: RefCell::default(),
        });
        OPEN.with(|o| {
            let mut o = o.borrow_mut();
            o.retain(|w| w.strong_count() > 0);
            o.push(Rc::downgrade(&this));
        });
        let w = Rc::downgrade(&this);
        this.history.connect_clicked(move |b| {
            if let Some(this) = w.upgrade() {
                crate::menu::popup(
                    b.upcast_ref::<gtk::Widget>(),
                    0.0,
                    b.height() as f64,
                    this.history_menu(),
                );
            }
        });
        let w = Rc::downgrade(&this);
        this.insert.connect_clicked(move |b| {
            if let Some(this) = w.upgrade() {
                crate::menu::popup(
                    b.upcast_ref::<gtk::Widget>(),
                    0.0,
                    b.height() as f64,
                    this.insert_menu(),
                );
            }
        });
        // 打つたびに下書きを覚える。
        let w = Rc::downgrade(&this);
        subject.connect_changed(move |_| {
            if let Some(this) = w.upgrade() {
                this.save_draft();
            }
        });
        let w = Rc::downgrade(&this);
        body.buffer().connect_changed(move |_| {
            if let Some(this) = w.upgrade() {
                this.save_draft();
            }
        });
        // 件名の欄の Alt+↑・Alt+↓ で、最近のメッセージを順に呼び出す。
        let keys = gtk::EventControllerKey::new();
        let w = Rc::downgrade(&this);
        keys.connect_key_pressed(move |_, key, _, state| {
            let Some(this) = w.upgrade() else {
                return glib::Propagation::Proceed;
            };
            // Caps Lock などは見ない（macOS 版も ⌥ を含むかだけを見る）。
            let mods = state & gtk::accelerator_get_default_mod_mask();
            if mods != gtk::gdk::ModifierType::ALT_MASK {
                return glib::Propagation::Proceed;
            }
            let step = match key {
                gtk::gdk::Key::Up => 1,
                gtk::gdk::Key::Down => -1,
                _ => return glib::Propagation::Proceed,
            };
            this.recall(step);
            glib::Propagation::Stop
        });
        subject.add_controller(keys);
        // AI の提案の Ctrl+Z・Ctrl+Shift+Z（件名と本文を 1 回で戻す。欄のふつうの Undo より先に見る）。
        for widget in [subject.upcast_ref::<gtk::Widget>(), body.upcast_ref()] {
            let keys = gtk::EventControllerKey::new();
            keys.set_propagation_phase(gtk::PropagationPhase::Capture);
            let w = Rc::downgrade(&this);
            keys.connect_key_pressed(move |_, key, _, state| {
                let Some(this) = w.upgrade() else {
                    return glib::Propagation::Proceed;
                };
                let mods = state & gtk::accelerator_get_default_mod_mask();
                let control = gtk::gdk::ModifierType::CONTROL_MASK;
                let redo = match (key.to_lower(), mods) {
                    (gtk::gdk::Key::z, m) if m == control => false,
                    (gtk::gdk::Key::z, m) if m == control | gtk::gdk::ModifierType::SHIFT_MASK => {
                        true
                    }
                    (gtk::gdk::Key::y, m) if m == control => true,
                    _ => return glib::Propagation::Proceed,
                };
                if this.undo_suggestion(redo) {
                    glib::Propagation::Stop
                } else {
                    glib::Propagation::Proceed
                }
            });
            widget.add_controller(keys);
        }
        this
    }

    /// 下書きを覚える鍵（リポジトリごと）。
    fn draft_key(&self) -> Option<String> {
        let repo = self.repo.borrow().clone()?;
        Some(draft_key_of(&repo))
    }

    /// 今の入力欄が `repo` の worktree のものか。
    fn is_on(&self, repo: &Repository) -> bool {
        self.draft_key().as_deref() == Some(draft_key_of(repo).as_str())
    }

    /// `repo` の下書きを消す（コミットしている間に、ほかの worktree に替えていたとき。替えたときに預けた
    /// メッセージは、いまコミットしたもの）。
    pub fn clear_draft_of(&self, repo: &Repository) {
        let key = draft_key_of(repo);
        if self
            .unsaved_draft
            .borrow()
            .as_ref()
            .is_some_and(|(k, _)| *k == key)
        {
            self.unsaved_draft.replace(None);
        }
        crate::settings::remove(&key);
    }

    /// `repo` の下書きを `subject`・`body` にする（AI の提案を、頼んだ worktree に入れる。いまは別の worktree を
    /// 出しているので、戻ったときに入る）。
    pub fn store_draft_of(&self, repo: &Repository, subject: &str, body: &str) {
        let key = draft_key_of(repo);
        if self
            .unsaved_draft
            .borrow()
            .as_ref()
            .is_some_and(|(k, _)| *k == key)
        {
            self.unsaved_draft.replace(None);
        }
        match draft_value(subject, body) {
            Some(value) => crate::settings::set_string(&key, &value),
            None => crate::settings::remove(&key),
        }
    }

    fn texts(&self) -> (String, String) {
        let b = self.body.buffer();
        (
            self.subject.text().to_string(),
            b.text(&b.start_iter(), &b.end_iter(), false).to_string(),
        )
    }

    fn set_texts(&self, subject: &str, body: &str) {
        self.fill(subject, Some(body));
    }

    /// プログラムから件名（と、`body` があれば本文）を入れる。下書きには覚えない（Amend で入れた HEAD の
    /// メッセージ・fixup!・squash!・AI の提案。打ったときだけ覚える。macOS 版と同じ）。
    pub fn fill(&self, subject: &str, body: Option<&str>) {
        self.quiet.set(true);
        self.subject.set_text(subject);
        if let Some(body) = body {
            self.body.buffer().set_text(body);
        }
        self.quiet.set(false);
    }

    /// AI の提案を入れる（流れてくる途中のものも）。件名と本文を入れ替え、下書きも覚える。
    pub fn put_suggestion(self: &Rc<Self>, subject: &str, body: &str) {
        self.fill(subject, Some(body));
        self.save_draft();
    }

    /// 提案している間は、件名と本文を読み取り専用にする。
    pub fn set_editable(&self, editable: bool) {
        self.subject.set_editable(editable);
        self.body.set_editable(editable);
    }

    /// 件名と本文（提案の前の文を覚えておくため）。
    pub fn fields(&self) -> (String, String) {
        self.texts()
    }

    /// 入れた提案を、Ctrl+Z 1 回で `before` に戻せるようにする。
    pub fn remember_suggestion(&self, before: (String, String)) {
        let after = self.texts();
        self.suggestion_undo.replace(Some(SuggestionUndo {
            before,
            after,
            undone: false,
        }));
    }

    /// 提案の Undo（`redo` なら入れ直す）。欄が提案の前か後のままなら入れ替えて true、違えば（もう打った）
    /// 覚えた分を捨てて false（ふつうの Undo に任せる）。
    fn undo_suggestion(self: &Rc<Self>, redo: bool) -> bool {
        let texts = self.texts();
        let target = {
            let undo = self.suggestion_undo.borrow();
            let Some(u) = undo.as_ref() else { return false };
            match (redo, u.undone) {
                (false, false) if texts == u.after => Some(u.before.clone()),
                (true, true) if texts == u.before => Some(u.after.clone()),
                (false, true) | (true, false) if texts == u.before || texts == u.after => None,
                _ => {
                    drop(undo);
                    self.suggestion_undo.replace(None);
                    return false;
                }
            }
        };
        let Some((subject, body)) = target else {
            // 戻す・入れ直すものがない向き（もう戻した後の Ctrl+Z など）: ふつうの Undo に渡す。
            return false;
        };
        if let Some(u) = self.suggestion_undo.borrow_mut().as_mut() {
            u.undone = !redo;
        }
        self.put_suggestion(&subject, &body);
        true
    }

    /// 書きかけのメッセージを覚える（コミットするまで、アプリを終えても残る）。設定のファイルに書くのは、
    /// 打つのが止まってから（macOS 版の UserDefaults も、まとめて書く）。
    fn save_draft(self: &Rc<Self>) {
        if self.quiet.get() || self.cursor.get() >= 0 {
            return;
        }
        let Some(key) = self.draft_key() else { return };
        let (subject, body) = self.texts();
        let value = draft_value(&subject, &body).unwrap_or_default();
        let waiting = self.unsaved_draft.replace(Some((key, value))).is_some();
        if waiting {
            return;
        }
        let w = Rc::downgrade(self);
        glib::timeout_add_local_once(std::time::Duration::from_millis(500), move || {
            if let Some(this) = w.upgrade() {
                this.flush_draft();
            }
        });
    }

    /// 待っている下書きを書く（タブ・窓を閉じたら `Drop` でも）。空なら鍵ごと消す（使わなくなった鍵を設定のファイルに残さない）。
    fn flush_draft(&self) {
        let Some((key, value)) = self.unsaved_draft.take() else {
            return;
        };
        if value.is_empty() {
            crate::settings::remove(&key);
        } else if crate::settings::string(&key).as_deref() != Some(value.as_str()) {
            crate::settings::set_string(&key, &value);
        }
    }

    /// 最近のコミットのメッセージ（新しい順に `n` 個まで。AI のメッセージの提案の手本）。
    pub fn recent_messages(&self, n: usize) -> Vec<String> {
        self.recent
            .borrow()
            .iter()
            .take(n)
            .map(|(m, _, _)| m.clone())
            .collect()
    }

    /// コミットした: 下書きを消す。
    pub fn clear_draft(&self) {
        self.unsaved_draft.replace(None);
        if let Some(key) = self.draft_key() {
            crate::settings::remove(&key);
        }
        self.cursor.set(-1);
        self.before_recall.replace(None);
    }

    /// リポジトリを開いた（読み直した）: 最近のコミットを読み、下書きか、なければテンプレートを入れる。
    /// 書き込む先の worktree を切り替えたとき（下書きの鍵が変わったとき）も、その worktree の下書きに入れ替える
    /// （前の worktree の下書きは打つたびに覚えてある）。
    pub fn set_repo(self: &Rc<Self>, repo: Arc<Repository>) {
        // 待っている下書きは、もとのリポジトリの鍵に先に書く（読み直す下書きが古くならないように）。
        self.flush_draft();
        let first = self.repo.borrow().is_none();
        let before = self.draft_key();
        self.repo.replace(Some(repo.clone()));
        if first {
            self.restore_draft_or_template();
        } else if self.draft_key() != before {
            // worktree ごとの欄を残す（AI の提案・fixup!・呼び戻したメッセージは下書きにならない。テンプレートも、
            // コミットで空にした欄に戻さない。macOS 版は worktree ごとに欄を持つ）。
            if let Some(before) = before {
                self.fields.borrow_mut().insert(before, self.texts());
            }
            self.set_texts("", "");
            self.cursor.set(-1);
            self.before_recall.replace(None);
            let kept = self
                .draft_key()
                .and_then(|key| self.fields.borrow().get(&key).cloned());
            match kept {
                Some((subject, body)) => self.set_texts(&subject, &body),
                None => self.restore_draft_or_template(),
            }
        }
        // 最近のコミット 30 個のメッセージと作者（一覧と Co-authored-by の候補）。
        let w = Rc::downgrade(self);
        let source = repo.clone();
        glib::spawn_future_local(async move {
            let recent = gio::spawn_blocking(move || {
                let Some(history) = repo.history() else {
                    return Vec::new();
                };
                history
                    .graph
                    .ids()
                    .iter()
                    .take(30)
                    .filter_map(|id| {
                        let info = repo.commit_info(id).ok()?;
                        Some((
                            info["message"].as_str()?.trim().to_owned(),
                            info["author"].as_str().unwrap_or_default().to_owned(),
                            info["authorEmail"].as_str().unwrap_or_default().to_owned(),
                        ))
                    })
                    .collect()
            })
            .await
            .unwrap_or_default();
            // 読む間にほかの worktree に替えていたら捨てる（その worktree の分が別に届く）。
            if let Some(this) = w.upgrade().filter(|t| t.is_on(&source)) {
                this.recent.replace(recent);
            }
        });
    }

    /// 下書きがあればそれを、なければテンプレートを入れる: リポジトリが Settings > Git > Commits の共有の一覧から
    /// 選んだもの（`amonhen.commitTemplate`）、なければ `commit.template`（このリポジトリ専用のものはコアから
    /// 読むので daemon・SSH 越しでも入る。ほかのファイルは手元のリポジトリだけ）。ファイルのほうがリポジトリに近い段で
    /// 決まっていればファイル（設定のページと同じ決め方）。どれも # の行は除く。
    fn restore_draft_or_template(self: &Rc<Self>) {
        if let Some(key) = self.draft_key()
            && let Some(draft) = crate::settings::string(&key)
            && let Ok(serde_json::Value::Array(parts)) = serde_json::from_str(&draft)
            && parts.len() == 2
        {
            self.set_texts(
                parts[0].as_str().unwrap_or_default(),
                parts[1].as_str().unwrap_or_default(),
            );
            return;
        }
        let Some(repo) = self.repo.borrow().clone() else {
            return;
        };
        let w = Rc::downgrade(self);
        glib::spawn_future_local(async move {
            let config = crate::sheets::run(&repo, json!({ "op": "configList" })).await;
            let entry = |key: &str| {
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
                    .map(|e| {
                        (
                            e["scope"].as_str().unwrap_or_default().to_owned(),
                            e["value"].as_str().unwrap_or_default().to_owned(),
                        )
                    })
            };
            let file = entry("commit.template").filter(|(_, v)| !v.is_empty());
            let shared = entry("amonhen.commitTemplate")
                .filter(|(scope, _)| {
                    !crate::repopages::shared_yields(scope, file.as_ref().map(|(s, _)| s.as_str()))
                })
                .and_then(|(_, name)| crate::templates::text_of(&name));
            let text = if let Some(text) = shared {
                Some(text)
            } else if let Some((_, path)) = file {
                Self::file_template(&repo, path).await
            } else {
                return;
            };
            let (Some(this), Some(text)) = (w.upgrade(), text) else {
                return;
            };
            // 読む間にほかの worktree に替えていたら入れない（その worktree の下書きかテンプレートが入っている）。
            // Amend なら入れない: HEAD のメッセージを別に読んで入れる（Amend のまま worktree に戻ったとき、
            // 先に届いたほうが入って、テンプレートで HEAD のメッセージを書き換えてしまわないように。macOS 版は
            // worktree ごとの画面が入れた HEAD のメッセージを持ったまま）。
            if !this.is_on(&repo) || this.amend.is_active() {
                return;
            }
            let (subject, body) = this.texts();
            if !subject.is_empty() || !body.is_empty() {
                return;
            }
            let text: Vec<&str> = text.lines().filter(|l| !l.starts_with('#')).collect();
            let text = text.join("\n");
            let text = text.trim();
            let (s, b) = text.split_once('\n').unwrap_or((text, ""));
            this.set_texts(s, b.trim_matches('\n'));
        });
    }

    /// `commit.template` のファイルの中身（このリポジトリ専用のものはコアから。ほかは手元で読む）。
    async fn file_template(repo: &Arc<Repository>, path: String) -> Option<String> {
        if path.ends_with("/amonhen/commit-template") {
            return crate::sheets::run(repo, json!({ "op": "commitTemplate" })).await["info"]["text"]
                .as_str()
                .map(str::to_owned);
        }
        let file = match path.strip_prefix("~/") {
            Some(rest) => glib::home_dir().join(rest),
            None if path.starts_with('/') => path.into(),
            None => repo.paths().workdir?.join(&path),
        };
        std::fs::read_to_string(file).ok()
    }

    fn use_message(&self, text: &str) {
        let (s, b) = text.split_once('\n').unwrap_or((text, ""));
        self.subject.set_text(s);
        self.body.buffer().set_text(b.trim());
    }

    /// Alt+↑（`step` = 1、古い方へ）・Alt+↓ で、最近のメッセージを順に呼び出す。戻りきったら呼び出す前の下書き。
    fn recall(&self, step: isize) {
        let count = self.recent.borrow().len() as isize;
        if count == 0 {
            return;
        }
        if self.cursor.get() < 0 {
            self.before_recall.replace(Some(self.texts()));
        }
        let cursor = (self.cursor.get() + step).clamp(-1, count - 1);
        self.cursor.set(cursor);
        if cursor < 0 {
            if let Some((s, b)) = self.before_recall.borrow().clone() {
                self.set_texts(&s, &b);
            }
        } else {
            let text = self.recent.borrow()[cursor as usize].0.clone();
            self.quiet.set(true);
            self.use_message(&text);
            self.quiet.set(false);
        }
        self.subject.set_position(-1);
    }

    fn history_menu(self: &Rc<Self>) -> Vec<Item> {
        let mut seen = Vec::new();
        let mut items = Vec::new();
        for (message, _, _) in self.recent.borrow().iter() {
            if seen.contains(message) {
                continue;
            }
            seen.push(message.clone());
            let subject: String = message
                .lines()
                .next()
                .unwrap_or_default()
                .chars()
                .take(80)
                .collect();
            // メッセージ全体はツールチップで見せる（macOS 版と同じ）。
            let (w, m) = (Rc::downgrade(self), message.clone());
            items.push(crate::menu::hint(subject, message.clone(), move || {
                if let Some(this) = w.upgrade() {
                    this.use_message(&m);
                }
            }));
        }
        if items.is_empty() {
            items.push(Item::Disabled(tr!("Not loaded yet")));
        }
        items
    }

    /// 「+」のメニュー（macOS 版と同じ）: Conventional Commits の型と Co-authored-by は下のメニューに、
    /// Signed-off-by はそのまま。
    fn insert_menu(self: &Rc<Self>) -> Vec<Item> {
        let mut types = Vec::new();
        for t in TYPES {
            let w = Rc::downgrade(self);
            types.push(action(format!("{t}:"), move || {
                if let Some(this) = w.upgrade() {
                    this.set_type(t);
                }
            }));
        }
        let mut authors = Vec::new();
        let mut seen: Vec<String> = Vec::new();
        for (_, author, email) in self.recent.borrow().iter() {
            if email.is_empty() || seen.contains(&email.to_lowercase()) {
                continue;
            }
            seen.push(email.to_lowercase());
            let (w, line) = (
                Rc::downgrade(self),
                format!("Co-authored-by: {author} <{email}>"),
            );
            authors.push(action(format!("{author} <{email}>"), move || {
                if let Some(this) = w.upgrade() {
                    this.add_trailer(&line);
                }
            }));
        }
        // 最近の作者がまだなければ、その旨（macOS 版と同じ）。
        if seen.is_empty() {
            authors.push(Item::Disabled(tr!("Recent authors aren’t loaded yet")));
        }
        let mut items = vec![
            Item::Submenu(tr!("Conventional Commits Type"), types),
            Item::Submenu("Co-authored-by".to_owned(), authors),
        ];
        let w = Rc::downgrade(self);
        items.push(action(tr!("Signed-off-by (Me)"), move || {
            if let Some(this) = w.upgrade() {
                this.add_sign_off();
            }
        }));
        items
    }

    /// 件名の先頭を `type: ` にする（もう型があれば置き換える）。
    fn set_type(&self, t: &str) {
        let s = self.subject.text().to_string();
        self.subject
            .set_text(&format!("{t}: {}", without_commit_type(&s)));
        self.subject.grab_focus();
        self.subject.set_position(-1);
    }

    /// 本文の末尾にトレーラーを足す（もうあれば足さない）。
    fn add_trailer(&self, line: &str) {
        let (_, body) = self.texts();
        if body.contains(line) {
            return;
        }
        let body = body.trim().to_owned();
        let last = body.lines().last().unwrap_or_default();
        // トレーラーは本文と空行で分ける（前の行がトレーラーなら続ける）。
        let last_is_trailer = last.split_once(": ").is_some_and(|(k, _)| {
            !k.is_empty() && k.chars().all(|c| c.is_ascii_alphabetic() || c == '-')
        });
        let text = if body.is_empty() {
            line.to_owned()
        } else if last_is_trailer {
            format!("{body}\n{line}")
        } else {
            format!("{body}\n\n{line}")
        };
        // 1 回の Undo で戻す（`set_text` は Undo の履歴を消す）。
        let buffer = self.body.buffer();
        buffer.begin_user_action();
        let (mut start, mut end) = buffer.bounds();
        buffer.delete(&mut start, &mut end);
        buffer.insert(&mut start, &text);
        buffer.end_user_action();
        // 閉じたメニューのボタンに入力を残さない（続けて打つ・Undo できるように）。
        let body = self.body.clone();
        glib::idle_add_local_once(move || {
            body.grab_focus();
        });
    }

    fn add_sign_off(self: &Rc<Self>) {
        let Some(repo) = self.repo.borrow().clone() else {
            return;
        };
        let w = Rc::downgrade(self);
        glib::spawn_future_local(async move {
            let config = crate::sheets::run(&repo, json!({ "op": "configList" })).await;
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
            let Some(this) = w.upgrade() else { return };
            // user.name か user.email がなければ、音で知らせる（macOS 版と同じ）。
            let (Some(name), Some(email)) = (value("user.name"), value("user.email")) else {
                this.body.error_bell();
                return;
            };
            this.add_trailer(&format!("Signed-off-by: {name} <{email}>"));
        });
    }

    /// Commit ▾ のメニューに、Fixup Commit For・Squash Commit For（最近のコミットの件名）を、開くたびに作って
    /// 足す。`base` はもとの項目（Commit and Push・Amend Last Commit）。
    pub fn install_fixups(self: &Rc<Self>, button: &gtk::MenuButton, base: gio::Menu) {
        let group = gio::SimpleActionGroup::new();
        for (name, prefix, keep_body) in [("fixup", "fixup! ", false), ("squash", "squash! ", true)]
        {
            let action = gio::SimpleAction::new(name, Some(glib::VariantTy::STRING));
            let w = Rc::downgrade(self);
            action.connect_activate(move |_, value| {
                let (Some(this), Some(subject)) =
                    (w.upgrade(), value.and_then(|v| v.get::<String>()))
                else {
                    return;
                };
                // fixup! は件名だけ（元のメッセージを残す）、squash! は本文に書き足せる。
                this.fill(&format!("{prefix}{subject}"), (!keep_body).then_some(""));
                this.amend.set_active(false);
                if keep_body {
                    this.body.grab_focus();
                } else {
                    this.subject.grab_focus();
                }
            });
            group.add_action(&action);
        }
        button.insert_action_group("message", Some(&group));
        let w = Rc::downgrade(self);
        button.set_create_popup_func(move |button| {
            let Some(this) = w.upgrade() else { return };
            let menu = gio::Menu::new();
            menu.append_section(None, &base);
            let mut subjects: Vec<String> = Vec::new();
            for (message, _, _) in this.recent.borrow().iter() {
                let subject = message.lines().next().unwrap_or_default().to_owned();
                // fixup! を重ねない（rebase --autosquash は元のコミットの件名で探す）。
                if subject.is_empty()
                    || subject.starts_with("fixup! ")
                    || subject.starts_with("squash! ")
                    || subjects.contains(&subject)
                {
                    continue;
                }
                subjects.push(subject);
                if subjects.len() == 15 {
                    break;
                }
            }
            if !subjects.is_empty() {
                let section = gio::Menu::new();
                for (title, name, tip) in [
                    (
                        tr!("Fixup Commit For"),
                        "message.fixup",
                        tr!(
                            "Commit as a fixup! of the chosen commit (combine later with rebase -i --autosquash)"
                        ),
                    ),
                    (
                        tr!("Squash Commit For"),
                        "message.squash",
                        tr!(
                            "Commit as a squash! of the chosen commit (its message is added when combined)"
                        ),
                    ),
                ] {
                    let sub = gio::Menu::new();
                    for subject in &subjects {
                        let item = gio::MenuItem::new(Some(subject), None);
                        item.set_action_and_target_value(Some(name), Some(&subject.to_variant()));
                        sub.append_item(&item);
                    }
                    let item = gio::MenuItem::new_submenu(Some(&title), &sub);
                    item.set_attribute_value(crate::menu::TOOLTIP, Some(&tip.to_variant()));
                    section.append_item(&item);
                }
                menu.append_section(None, &section);
            }
            button.set_menu_model(Some(&menu));
            // 作り直したメニューの項目に、ツールチップを付ける（新しいメニューを出すたび）。
            crate::menu::tooltips_on_show(button);
        });
    }
}

/// タブ・窓を閉じたら、待っている下書きをすぐ書く。
impl Drop for MessageAids {
    fn drop(&mut self) {
        self.flush_draft();
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn replaces_only_a_whole_commit_type() {
        for (subject, rest) in [
            ("fix: x", "x"),
            ("feat!: x", "x"),
            ("fix(a:b): x", "x"),
            ("fix(a)!:x", "x"),
            ("fix(a)b: x", "fix(a)b: x"),
            ("Fix: x", "Fix: x"),
            ("no colon", "no colon"),
            (": x", ": x"),
            ("fix(a: x", "fix(a: x"),
        ] {
            assert_eq!(without_commit_type(subject), rest, "{subject}");
        }
    }

    #[test]
    fn drafts_are_kept_per_worktree() {
        let a = draft_key_for(Some(std::path::Path::new("/r/a")));
        let b = draft_key_for(Some(std::path::Path::new("/r/b")));
        assert_ne!(a, b);
        assert_eq!(a, format!("commitDraft.{}", "2f722f61"));
        assert_eq!(draft_key_for(None), "commitDraft.72656d6f7465");
        // 日本語のパスも KeyFile に使える文字だけに。
        let ja = draft_key_for(Some(std::path::Path::new("/作業")));
        assert!(ja.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'.'));
    }

    #[test]
    fn empty_drafts_are_forgotten() {
        assert_eq!(draft_value("", " \n"), None);
        assert_eq!(draft_value("Fix", "").as_deref(), Some(r#"["Fix",""]"#));
        assert_eq!(draft_value("", "本文").as_deref(), Some(r#"["","本文"]"#));
    }
}
