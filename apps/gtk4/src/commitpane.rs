//! Stashes・Reflog・Range Diff の右の列: 1 つのコミット（か stash）の詳細と、上の帯と差分。History の右の列と
//! 同じ部品（[`Details`]・[`CommitDiff`]）で、macOS 版がこの 3 つの画面に埋め込む `CommitDetailViewController` に
//! 当たる。変更ファイルの見出し・畳む・見出しの ⋯（Blame・File History・パスのコピーなど）、表示の設定（詳細の
//! 見せ方・AI の翻訳・解説）、差分の中の検索は History と同じ。

use std::cell::{Cell, RefCell};
use std::rc::Rc;
use std::sync::Arc;

use amonhen_core::Repository;
use amonhen_model::{Oid, tr};
use gtk::prelude::*;
use gtk::{gio, glib};

use crate::commitfiles::{CommitDiff, Prepared};
use crate::details::Details;
use crate::filetools::OnCommit;
use crate::menu;

pub struct CommitPane {
    /// 詳細（上）と、帯と差分（下）。
    pub root: gtk::Paned,
    pub details: Rc<Details>,
    files: Rc<CommitDiff>,
    /// 出しているコミットのリポジトリ（変更ファイルのメニュー・AI が使う）。
    repo: RefCell<Option<Arc<Repository>>>,
    /// Blame・File History を開くリポジトリ（書き込む先の worktree。None なら出しているコミットのリポジトリ）。
    tools_repo: RefCell<Option<Arc<Repository>>>,
    /// 出しているコミット（stash なら None。Blame はコミットでだけ出す）。
    commit: RefCell<Option<String>>,
    /// 詳細の親・メッセージの中の ID、Blame・File History の行を押したら、History でそのコミットを選ぶ。
    on_commit: RefCell<Option<OnCommit>>,
    /// File History の「この版に戻す…」。
    restore: RefCell<Option<crate::filetools::Restore>>,
    /// 裏で読んでいる数（`--snapshot` はなくなるまで待つ）。
    pending: Rc<Cell<u32>>,
    /// 選び直したら増やし、古い結果を捨てる。
    generation: Cell<u64>,
    /// 出しているもの（空白の扱いを変えて読み直すため）。
    shown: RefCell<Option<Shown>>,
}

/// 出しているもの。
#[derive(Clone)]
enum Shown {
    /// コミットか stash。
    Commit(Arc<Repository>, Oid, bool),
    /// Push のシートの「送る変更すべて」（base、tip、見出し、送るコミットの 1 行ずつ）。
    Range(Arc<Repository>, Option<Oid>, Oid, String, String),
}

impl CommitPane {
    pub fn new(pending: Rc<Cell<u32>>) -> Rc<Self> {
        Self::build(pending, false)
    }

    /// Push のシートの右の欄（macOS 版の `isPreview`）: 見せ方は標準のままで切り替えを出さず（覚えている見せ方も
    /// 変えない）、詳細を広げるボタンと AI の翻訳・解説も出さない。
    pub fn preview(pending: Rc<Cell<u32>>) -> Rc<Self> {
        Self::build(pending, true)
    }

    fn build(pending: Rc<Cell<u32>>, preview: bool) -> Rc<Self> {
        Rc::new_cyclic(|weak: &std::rc::Weak<Self>| {
            let current: crate::aiactions::CurrentRepo = {
                let weak = weak.clone();
                Rc::new(move || weak.upgrade().and_then(|p| p.repo.borrow().clone()))
            };
            let details = Rc::new(Details::new());
            if !preview {
                details.show_style_switch();
            }
            let files = Rc::new(CommitDiff::new(pending.clone(), current.clone()));
            // 帯で無視する空白を選び直した: 出しているものを読み直す（macOS 版の `setWhitespace`）。
            let w = weak.clone();
            files.connect_whitespace_changed(move || {
                if let Some(pane) = w.upgrade() {
                    pane.reload();
                }
            });
            let root = gtk::Paned::new(gtk::Orientation::Vertical);
            root.set_start_child(Some(&details.root));
            root.set_end_child(Some(&files.root));
            root.set_resize_start_child(false);
            crate::keep_details_divider(&root);
            root.set_position(170);
            // 帯の表示の設定: 詳細の見せ方・詳細を広げる・AI の翻訳・解説（History と同じ。Push のシートでは出さない）。
            if !preview {
                let ai = crate::aiactions::details(&details, files.diff(), current);
                let d = Rc::downgrade(&details);
                files.connect_view_options(move || {
                    let styles = d.upgrade().map(|d| d.style_items()).unwrap_or_default();
                    (styles, ai())
                });
                details.tools.append(&files.expand_button());
            }
            // hunk の見出しの ✨: その hunk を解説する（右クリックの項目と同じ）。
            let (w, dw, dt) = (weak.clone(), files.diff().downgrade(), details.clone());
            files.diff().connect_explain_hunk(move |row| {
                let (Some(pane), Some(diff)) = (w.upgrade(), dw.upgrade()) else {
                    return;
                };
                let Some(repo) = pane.repo.borrow().clone() else {
                    return;
                };
                if let Some((path, hunk)) = diff.hunk_text(row) {
                    crate::assist::explain_hunk(
                        diff.root().and_downcast::<gtk::Window>(),
                        repo.paths().workdir,
                        path.unwrap_or_default(),
                        hunk,
                        dt.message(),
                    );
                }
            });
            // 変更ファイルの右クリック: AI でこの hunk を解説、Blame（コミットのときだけ）・File History。
            let (w, dw, dt) = (weak.clone(), files.diff().downgrade(), details.clone());
            files.connect_file_items(move |path, y, can_blame, hunk_only| {
                let Some(pane) = w.upgrade() else {
                    return Vec::new();
                };
                let (Some(repo), Some(window)) = (pane.repo.borrow().clone(), pane.window()) else {
                    return Vec::new();
                };
                let on_commit = pane
                    .on_commit
                    .borrow()
                    .clone()
                    .unwrap_or_else(|| Rc::new(|_| {}));
                let mut items = Vec::new();
                if let Some(y) = y
                    && let Some(item) = dw
                        .upgrade()
                        .and_then(|d| crate::aiactions::history_hunk_item(&d, &dt, &repo, y))
                {
                    items.push(item);
                    items.push(menu::Item::Separator);
                }
                // 差分の行の上では、AI でこの hunk を解説だけ（macOS 版と同じ）。
                if hunk_only {
                    items.retain(|i| !matches!(i, menu::Item::Separator));
                    return items;
                }
                // Blame・File History は書き込む先の worktree で開く（File History の起点はその HEAD。macOS 版と同じ）。
                let repo = pane.tools_repo.borrow().clone().unwrap_or(repo);
                // 一覧の消したファイルには Blame を出さない（macOS 版と同じ）。
                if can_blame && let Some(hex) = pane.commit.borrow().clone() {
                    let (repo, window, path, oc) = (
                        repo.clone(),
                        window.clone(),
                        path.to_owned(),
                        on_commit.clone(),
                    );
                    items.push(menu::action(
                        tr!("Blame at {commit}", commit = &hex[..8.min(hex.len())]),
                        move || {
                            crate::filetools::blame(
                                &window,
                                repo.clone(),
                                &path,
                                Some(&hex),
                                oc.clone(),
                            );
                        },
                    ));
                }
                let path = path.to_owned();
                let restore = pane.restore.borrow().clone();
                items.push(menu::action("File History", move || {
                    crate::filetools::file_history(
                        &window,
                        repo.clone(),
                        &path,
                        on_commit.clone(),
                        restore.clone(),
                    );
                }));
                items
            });
            Self {
                root,
                details,
                files,
                repo: RefCell::default(),
                tools_repo: RefCell::default(),
                commit: RefCell::default(),
                on_commit: RefCell::default(),
                restore: RefCell::default(),
                pending,
                generation: Cell::new(0),
                shown: RefCell::default(),
            }
        })
    }

    /// 詳細の親・子・メッセージの中の ID と、Blame・File History の窓の行を押したら `f(ID)` を呼ぶ（History で
    /// そのコミットを選ぶ。macOS 版の `detail.onSelectCommit`）。
    /// 変更ファイルの右クリックに、作業ツリーのファイルをこのコミットの版（その前の版）に戻す項目を出す（コミットを
    /// 出しているときだけ。stash は出さない）。
    pub fn connect_restore(self: &Rc<Self>, actions: &Rc<crate::actions::Actions>) {
        let (w, a) = (Rc::downgrade(self), Rc::downgrade(actions));
        self.files.connect_restore_items(move |change| {
            let (Some(pane), Some(actions)) = (w.upgrade(), a.upgrade()) else {
                return Vec::new();
            };
            match pane.commit.borrow().as_deref() {
                Some(hex) => crate::restoresheet::items(&actions, hex, change),
                None => Vec::new(),
            }
        });
    }

    pub fn connect_select_commit(self: &Rc<Self>, f: OnCommit) {
        self.on_commit.replace(Some(f.clone()));
        let weak = Rc::downgrade(self);
        self.details.connect_links(
            Rc::new(move || weak.upgrade().and_then(|p| p.repo.borrow().clone())),
            f,
            None,
        );
    }

    /// ここから開く File History の「この版に戻す…」を決める。
    pub fn set_restore(&self, restore: Option<crate::filetools::Restore>) {
        self.restore.replace(restore);
    }

    /// Blame・File History を開くリポジトリ（書き込む先の worktree）を決める。
    pub fn set_tools_repo(&self, repo: Arc<Repository>) {
        self.tools_repo.replace(Some(repo));
    }

    fn window(&self) -> Option<gtk::ApplicationWindow> {
        self.root.root().and_downcast::<gtk::ApplicationWindow>()
    }

    /// 何も選んでいない: 詳細を消し、差分の代わりに「コミットを選ぶと…」を出す（macOS 版と同じ）。
    pub fn clear(&self) {
        self.generation.set(self.generation.get() + 1);
        self.shown.replace(None);
        self.commit.replace(None);
        self.details.clear();
        self.files
            .show_message(&tr!("Select a commit to see its changes."));
    }

    /// Push のシートの「送る変更すべて」: `base`..`tip` の差分を、全ファイル縦に並べて出す（macOS 版の
    /// `show(range:)`）。詳細は `title` と、送るコミットの 1 行ずつ（`lines`）。
    pub fn show_range(
        self: &Rc<Self>,
        repo: Arc<Repository>,
        base: Option<Oid>,
        tip: Oid,
        title: &str,
        lines: &str,
    ) {
        let g = self.generation.get() + 1;
        self.generation.set(g);
        self.shown.replace(Some(Shown::Range(
            repo.clone(),
            base,
            tip,
            title.to_owned(),
            lines.to_owned(),
        )));
        self.repo.replace(Some(repo.clone()));
        self.commit.replace(None);
        self.details
            .show_range(title, &tr!("Loading the diff…"), lines);
        crate::fit_details(&self.root, self.details.clone());
        let (title, lines) = (title.to_owned(), lines.to_owned());
        self.files.clear();
        self.files.reset_stats();
        self.pending.set(self.pending.get() + 1);
        let this = self.clone();
        let whitespace = self.files.whitespace();
        glib::spawn_future_local(async move {
            let result = gio::spawn_blocking(move || {
                let changes = repo
                    .changes_between(base.as_ref(), &tip)
                    .map_err(|e| e.to_string())?;
                let count = changes.len();
                Prepared::from_changes(repo, changes, whitespace)
                    .map(|p| (count, p.with_sides((base, tip))))
            })
            .await;
            this.pending.set(this.pending.get() - 1);
            if this.generation.get() != g {
                return;
            }
            // 見出しの様子も、差分と合わせる（macOS 版と同じ）。
            match result {
                Ok(Ok((count, prepared))) => {
                    this.details.show_range(
                        &title,
                        &tr!("{count} files changed", count = count),
                        &lines,
                    );
                    if count == 0 {
                        this.files.show_message(&tr!("No changes"));
                    } else {
                        this.files.show(prepared, None);
                    }
                }
                Ok(Err(e)) => {
                    eprintln!("差分を読めない: {e}");
                    this.details
                        .show_range(&title, &tr!("Couldn’t load the diff"), &lines);
                    this.files.show_message(&tr!("Couldn’t load the diff"));
                }
                Err(_) => {}
            }
            crate::fit_details(&this.root, this.details.clone());
        });
    }

    /// 出しているものを、帯で選んだ空白の扱いで読み直す。
    fn reload(self: &Rc<Self>) {
        let shown = self.shown.borrow().clone();
        match shown {
            Some(Shown::Commit(repo, id, stash)) => self.show(repo, id, stash),
            Some(Shown::Range(repo, base, tip, title, lines)) => {
                self.show_range(repo, base, tip, &title, &lines)
            }
            None => {}
        }
    }

    /// `repo` の `id` の詳細と変更を裏で読んで出す。`stash` なら stash の中身（untracked のファイルを含む）で、
    /// 時間のかかる分（署名の検証・含むブランチなど）は読まない（macOS 版と同じ）。「すべてのファイル」はコミットの
    /// ときだけ（stash では開けない。macOS 版と同じ）。
    pub fn show(self: &Rc<Self>, repo: Arc<Repository>, id: Oid, stash: bool) {
        let g = self.generation.get() + 1;
        self.generation.set(g);
        let hex = id.to_string();
        self.shown
            .replace(Some(Shown::Commit(repo.clone(), id, stash)));
        self.repo.replace(Some(repo.clone()));
        self.commit.replace((!stash).then(|| hex.clone()));
        // コミットの差分は、merge なら最初の親との差分（stash では書き添えない）。
        self.details.set_first_parent_note(!stash);
        self.details.clear();
        self.files.clear();
        self.files.reset_stats();
        // すぐ読める分を先に、時間のかかる分はその後に。
        for extras in [false, true] {
            if extras && stash {
                continue;
            }
            self.pending.set(self.pending.get() + 1);
            let (this, repo) = (self.clone(), repo.clone());
            glib::spawn_future_local(async move {
                let value = gio::spawn_blocking(move || {
                    if extras {
                        repo.commit_extras(&id)
                    } else {
                        repo.commit_info(&id)
                    }
                    .map_err(|e| e.to_string())
                })
                .await;
                this.pending.set(this.pending.get() - 1);
                if this.generation.get() != g {
                    return;
                }
                match value {
                    Ok(Ok(value)) if extras => {
                        this.details.show_extras(&value);
                        this.files.set_stats(&value);
                    }
                    Ok(Ok(value)) => this.details.show(&value),
                    Ok(Err(e)) => eprintln!("コミットの詳細を読めない: {e}"),
                    Err(_) => return,
                }
                crate::fit_details(&this.root, this.details.clone());
            });
        }
        self.pending.set(self.pending.get() + 1);
        let this = self.clone();
        let whitespace = self.files.whitespace();
        glib::spawn_future_local(async move {
            // History にないコミット（どのブランチにもない）もあるので、History の行ではなくコミットから読む。
            let result = gio::spawn_blocking(move || {
                let changes = if stash {
                    repo.stash_changes(&id)
                } else {
                    repo.commit_changes(&id)
                }
                .map_err(|e| e.to_string())?;
                // stash も、前は最初の親（stash した時の HEAD）、後は stash のコミット（作業ツリーの様子）。
                Prepared::from_changes(repo.clone(), changes, whitespace)
                    .map(|p| p.with_commit(&repo, id))
            })
            .await;
            this.pending.set(this.pending.get() - 1);
            if this.generation.get() != g {
                return;
            }
            match result {
                Ok(Ok(prepared)) => this.files.show(prepared, (!stash).then_some(id)),
                Ok(Err(e)) => {
                    eprintln!("差分を読めない: {e}");
                    this.files.show_message(&tr!("Couldn’t load the diff"));
                }
                Err(_) => {}
            }
        });
    }
}
