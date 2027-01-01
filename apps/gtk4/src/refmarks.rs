//! サイドバーの行の右端の印を押したときの吹き出し（macOS 版の `BranchStatusPopover`・`TagStatusPopover`）。何を
//! 意味するか、どこから分かったか、そのブランチの状態（上流・土台・最後のコミット）やタグのリモートごとの様子と、
//! 次にできること（消す・アーカイブ、タグの push・置き換え）。

use std::rc::Rc;

use amonhen_model::{RefEntry, tr};
use gtk::glib;
use gtk::prelude::*;
use serde_json::json;

use crate::actions::Actions;
use crate::icon::{self, Icon};
use crate::reffacts::TagState;
use crate::sheets;
use crate::sidebar::Known;

thread_local! {
    /// 出している印の吹き出しと、その鍵（`branch:名前` など）。
    static SHOWN: std::cell::RefCell<Option<(String, glib::WeakRef<gtk::Popover>)>> =
        const { std::cell::RefCell::new(None) };
    /// 最後に閉じた印の吹き出しの鍵と、閉じた時刻。
    static CLOSED: std::cell::RefCell<Option<(String, std::time::Instant)>> =
        const { std::cell::RefCell::new(None) };
}

/// 印を押したとき、`key` の吹き出しを出すか。同じ印をもう一度押したら閉じるだけ（出していれば閉じ、押した瞬間に
/// 閉じた直後の 0.3 秒の間なら何もしない。macOS 版の `statusClosed` と同じ）。
pub(crate) fn should_show(key: &str) -> bool {
    let open = SHOWN.with(|s| {
        s.borrow()
            .as_ref()
            .filter(|(k, _)| k == key)
            .and_then(|(_, p)| p.upgrade())
            .filter(|p| p.is_visible())
    });
    if let Some(open) = open {
        open.popdown();
        return false;
    }
    let just_closed = CLOSED.with(|c| {
        c.borrow()
            .as_ref()
            .is_some_and(|(k, at)| k == key && at.elapsed() < std::time::Duration::from_millis(300))
    });
    if just_closed {
        CLOSED.with(|c| c.replace(None));
        return false;
    }
    true
}

/// 出した吹き出し `popover` を `key` の印のものとして覚える（閉じたら時刻を残す）。
pub(crate) fn remember(popover: &gtk::Popover, key: &str) {
    SHOWN.with(|s| s.replace(Some((key.to_owned(), popover.downgrade()))));
    let key = key.to_owned();
    popover.connect_closed(move |p| {
        CLOSED.with(|c| c.replace(Some((key.clone(), std::time::Instant::now()))));
        SHOWN.with(|s| {
            let mut s = s.borrow_mut();
            if s.as_ref()
                .is_some_and(|(_, w)| w.upgrade().as_ref() == Some(p))
            {
                *s = None;
            }
        });
    });
}

/// 見出し（アイコン・題）、説明、「名前: 値」の表、ボタンの吹き出しを `anchor` の下に出す。
struct Popover {
    popover: gtk::Popover,
    content: gtk::Box,
    grid: gtk::Grid,
    rows: i32,
    buttons: gtk::Box,
}

impl Popover {
    fn new(
        anchor: &gtk::Widget,
        kind: icon::Kind,
        css: Option<&str>,
        title: &str,
        text: &str,
    ) -> Self {
        let mark = Icon::default();
        mark.set(kind, false);
        if let Some(css) = css {
            mark.add_css_class(css);
        }
        let heading = gtk::Label::new(Some(title));
        heading.add_css_class("heading");
        heading.set_xalign(0.0);
        heading.set_wrap(true);
        let header = gtk::Box::new(gtk::Orientation::Horizontal, 6);
        header.append(&mark);
        header.append(&heading);
        let content = gtk::Box::new(gtk::Orientation::Vertical, 10);
        content.set_margin_top(12);
        content.set_margin_bottom(12);
        content.set_margin_start(14);
        content.set_margin_end(14);
        content.set_width_request(400);
        content.append(&header);
        if !text.is_empty() {
            let explanation = sheets::note(text);
            explanation.set_max_width_chars(56);
            content.append(&explanation);
        }
        let grid = gtk::Grid::new();
        grid.set_row_spacing(5);
        grid.set_column_spacing(10);
        content.append(&grid);
        let buttons = gtk::Box::new(gtk::Orientation::Horizontal, 8);
        let popover = gtk::Popover::new();
        popover.set_child(Some(&content));
        popover.set_parent(anchor);
        // 印の下に出す（macOS 版の .maxY と同じ）。
        popover.set_position(gtk::PositionType::Bottom);
        // 閉じたら外す（次は作り直す）。
        popover.connect_closed(|p| {
            let p = p.clone();
            glib::idle_add_local_once(move || p.unparent());
        });
        Self {
            popover,
            content,
            grid,
            rows: 0,
            buttons,
        }
    }

    /// 表に「名前: 値」の行を足し、値の部品を返す。
    fn row(&mut self, name: &str, value: &str, mono: bool, css: Option<&str>) -> gtk::Label {
        let l = gtk::Label::new(Some(name));
        l.set_xalign(1.0);
        l.set_yalign(0.0);
        l.add_css_class("dim-label");
        l.add_css_class("caption-heading");
        let v = gtk::Label::new(Some(value));
        v.set_xalign(0.0);
        v.set_wrap(true);
        v.set_wrap_mode(gtk::pango::WrapMode::WordChar);
        v.set_max_width_chars(40);
        v.set_hexpand(true);
        // 値は選んでコピーできる（macOS 版と同じ）。フォーカスは取らない（取ると開いたときに全体が選ばれる）。
        v.set_selectable(true);
        v.set_focusable(false);
        if mono {
            v.add_css_class("monospace");
        }
        if let Some(css) = css {
            v.add_css_class(css);
        }
        self.grid.attach(&l, 0, self.rows, 1, 1);
        self.grid.attach(&v, 1, self.rows, 1, 1);
        self.rows += 1;
        v
    }

    /// 次にできることのボタン（最初のものを強調する）。押したら閉じて `f`。
    fn button(&self, label: &str, f: impl Fn() + 'static) {
        self.button_styled(label, self.buttons.first_child().is_none(), f);
    }

    /// 次にできることのボタン（`accent` なら強調する）。押したら閉じて `f`。
    fn button_styled(&self, label: &str, accent: bool, f: impl Fn() + 'static) {
        let b = gtk::Button::with_label(label);
        // macOS 版の小さなボタン（controlSize small）。
        b.add_css_class("small-push");
        if accent {
            b.add_css_class("suggested-action");
        }
        let p = self.popover.downgrade();
        b.connect_clicked(move |_| {
            if let Some(p) = p.upgrade() {
                p.popdown();
            }
            f();
        });
        self.buttons.append(&b);
    }

    fn popup(self) -> gtk::Popover {
        if self.buttons.first_child().is_some() {
            self.content.append(&self.buttons);
        }
        self.popover.popup();
        self.popover
    }
}

/// タグの印（どのリモートにもない・同じ名前の別のタグがあるリモートがある）の詳細。タグはブランチと違って手元に
/// リモートの写しがないので、どこから分かったか（fetch のときに読んだ）と、リモートごとの様子を出す。
pub fn tag(actions: &Rc<Actions>, item: &RefEntry, known: &Known, anchor: &gtk::Widget) {
    let key = format!("tag:{}", item.name);
    if !should_show(&key) {
        return;
    }
    let Some(tags) = &known.tags else { return };
    let Some((kind, title, css)) = tags.mark(&item.name) else {
        return;
    };
    let remotes = known.remote_names();
    let different = remotes
        .iter()
        .any(|r| tags.state(&item.name, r) == Some(TagState::Different));
    let text = if different {
        tr!(
            "There, a tag with the same name is a different tag: it points to another commit, or it is another annotated tag on the same commit. Fetch doesn’t overwrite your tag and Push is refused, so the two stay apart until one of them is replaced."
        )
    } else {
        tr!(
            "Tags have no remote copies here the way branches do, so this was read from each remote at the last Fetch. Push doesn’t send tags; push this one to share it."
        )
    };
    let mut p = Popover::new(anchor, kind, css, &title, &text);
    p.row(&tr!("Tag"), &item.name, false, None);
    if let Some(target) = item.target {
        let hex = target.to_string();
        p.row(&tr!("Commit"), &hex[..hex.len().min(12)], true, None);
    }
    for remote in &remotes {
        let (text, css) = match tags.state(&item.name, remote) {
            Some(TagState::Same) => (tr!("Has it"), None),
            Some(TagState::Different) => {
                (tr!("Has a different tag with this name"), Some("warning"))
            }
            Some(TagState::Missing) => (tr!("Doesn’t have it"), Some("dim-label")),
            None => (tr!("Not checked yet (Fetch reads it)"), Some("dim-label")),
        };
        let when = tags
            .checked(remote)
            .map(|ms| {
                let time = crate::stashes::ago(ms / 1000);
                format!(" · {}", tr!("read {time}", time = time))
            })
            .unwrap_or_default();
        p.row(remote, &format!("{text}{when}"), false, css);
    }
    // 次にできること: ないリモートへ push、別のタグがあるリモートは置き換え（確かめてから）。
    for remote in &remotes {
        if tags.state(&item.name, remote) == Some(TagState::Missing) {
            let (a, name, r) = (actions.clone(), item.name.clone(), remote.clone());
            p.button(&tr!("Push to {remote}…", remote = remote), move || {
                crate::refops::confirm_push_tags(&a, std::slice::from_ref(&name), &r)
            });
        }
    }
    for remote in &remotes {
        if tags.state(&item.name, remote) == Some(TagState::Different) {
            let (a, name, r) = (actions.clone(), item.name.clone(), remote.clone());
            p.button(&tr!("Replace on {remote}…", remote = remote), move || {
                crate::refops::confirm_replace(&a, std::slice::from_ref(&name), &r)
            });
        }
    }
    remember(&p.popup(), &key);
}

/// 日時（macOS 版の詳細と同じ、秒まで）。
fn date(t: i64) -> String {
    crate::titles::date_time(t, true)
}

/// ローカルブランチの印（取り込み済み・gone・↑↓、ほかの worktree が checkout している ⌂・⑂、書き込む先の ✎）の
/// 詳細。`editing` は、worktree が 2 つ以上あり、書き込む先の worktree が checkout している今のブランチ。
pub fn branch(
    actions: &Rc<Actions>,
    item: &RefEntry,
    known: &Known,
    is_head: bool,
    editing: bool,
    anchor: &gtk::Widget,
) -> Option<gtk::Popover> {
    let key = format!("branch:{}", item.name);
    if !should_show(&key) {
        return None;
    }
    // ほかの worktree が checkout している（名前・パス）。
    let other = actions.worktree_using(&item.name);
    let main_worktree = actions.is_main_worktree_branch(&item.name);
    let fact = known.groups.as_ref().and_then(|g| g.get(&item.name));
    let pull_request = fact.and_then(|f| f.pull_request);
    let merged = fact.is_some_and(|f| f.merged && !f.at_base) || pull_request.is_some();
    let base = known
        .groups
        .as_ref()
        .map_or("main", |g| g.base_name())
        .to_owned();
    let upstream = item.detail.clone().unwrap_or_default();
    // 既定のブランチではなく、ほかのブランチに取り込み済み。
    let merged_into = fact.and_then(|f| f.merged_into.clone()).filter(|_| !merged);
    // 見出し: いちばん大事な状態。
    let (kind, css, title, text) = match (merged, item.gone) {
        _ if let Some(into) = &merged_into => (
            icon::Kind::Merge,
            Some("success"),
            tr!("Merged into {base}", base = into),
            tr!(
                "All of this branch’s commits are reachable from {branch} (found in the local history), but not yet from {base}. It is listed under {branch}.",
                branch = into,
                base = base
            ),
        ),
        _ if let Some(number) = pull_request => (
            icon::Kind::Merge,
            Some("success"),
            tr!("Merged by pull request #{number}", number = number),
            tr!(
                "Pull request #{number} was merged into {base} by squash or rebase with this branch’s tip as its head (read from GitHub). Its commits were rewritten on the way, so they aren’t in the local history, but their changes are. It is safe to delete.",
                number = number,
                base = base
            ),
        ),
        (true, true) => (
            icon::Kind::Merge,
            Some("success"),
            tr!("Merged and cleaned up on the remote"),
            tr!(
                "All of this branch’s commits are in {base}, and its upstream {upstream} has been deleted on the remote (typically after the pull request was merged). It is safe to delete.",
                base = base,
                upstream = upstream
            ),
        ),
        (true, false) => (
            icon::Kind::Merge,
            Some("success"),
            tr!("Merged into {base}", base = base),
            tr!(
                "All of this branch’s commits are reachable from {base} (found in the local history, not from GitHub). A branch merged by squash or rebase on GitHub does not count, because its commits were rewritten.",
                base = base
            ),
        ),
        (false, true) => (
            icon::Kind::CloudSlash,
            Some("warning"),
            tr!("Upstream is gone"),
            tr!(
                "This branch tracks {upstream}, which no longer exists on the remote. Its commits are not in {base} in the local history: the pull request was merged by squash or rebase, or it was closed without merging. Check before deleting.",
                upstream = upstream,
                base = base
            ),
        ),
        // メインの worktree なら家（灰色）、追加した worktree なら緑のブランチ（macOS 版と同じ）。
        _ if let Some((name, path)) = &other => (
            if main_worktree {
                icon::Kind::House
            } else {
                icon::Kind::Branch
            },
            (!main_worktree).then_some("success"),
            tr!("Checked out in the worktree “{name}”", name = name),
            tr!(
                "Git lets a branch be checked out in only one worktree, so it can’t be checked out here. Open that worktree to work on it (its folder: {path}).",
                path = path
            ),
        ),
        _ if item.ahead > 0 || item.behind > 0 => {
            let title = if item.ahead > 0 && item.behind > 0 {
                tr!("Diverged from {upstream}", upstream = upstream)
            } else if item.ahead > 0 {
                tr!("Ahead of {upstream}", upstream = upstream)
            } else {
                tr!("Behind {upstream}", upstream = upstream)
            };
            let text = if item.ahead > 0 && item.behind > 0 {
                tr!(
                    "{ahead} commits here are not on the upstream, and {behind} commits there are not here. Pull brings theirs in (merge or rebase), then Push sends yours.",
                    ahead = item.ahead,
                    behind = item.behind
                )
            } else if item.ahead > 0 {
                tr!(
                    "{count} commits here are not on the upstream yet. Push sends them.",
                    count = item.ahead
                )
            } else {
                tr!(
                    "{count} commits on the upstream are not here yet. Pull brings them in.",
                    count = item.behind
                )
            };
            (icon::Kind::UpDown, None, title, text)
        }
        _ if editing => (
            icon::Kind::PencilCircle,
            Some("accent"),
            tr!("Current branch, being edited"),
            tr!(
                "Working Copy shows and commits to this branch’s worktree. Other worktrees are listed under Working Copy."
            ),
        ),
        _ => (icon::Kind::Branch, None, item.name.clone(), String::new()),
    };
    let mut p = Popover::new(anchor, kind, css, &title, &text);
    p.row(&tr!("Branch"), &item.name, false, None);
    if let Some(target) = item.target {
        let hex = target.to_string();
        p.row(&tr!("Tip"), &hex[..hex.len().min(12)], true, None);
    }
    if let Some(time) = fact.and_then(|f| f.time) {
        p.row(&tr!("Last commit"), &date(time), false, None);
    }
    if item.detail.is_some() {
        let state = if item.gone {
            tr!("{upstream} (deleted on the remote)", upstream = upstream)
        } else {
            let mut parts = Vec::new();
            if item.ahead > 0 {
                parts.push(tr!("{count} ahead", count = item.ahead));
            }
            if item.behind > 0 {
                parts.push(tr!("{count} behind", count = item.behind));
            }
            if parts.is_empty() {
                upstream.clone()
            } else {
                format!("{upstream} ({})", parts.join(&tr!(", ")))
            }
        };
        let css = item.gone.then_some("warning");
        p.row(&tr!("Upstream"), &state, false, css);
    }
    // 見出しが取り込み済み・gone・上流との差でも、ほかの worktree にあることは残す（macOS 版と同じ）。
    if let Some((name, _)) = &other {
        p.row(&tr!("Worktree"), name, false, None);
    }
    if let Some(parent) = fact.and_then(|f| f.parent.as_deref())
        && merged_into.as_deref() != Some(parent)
    {
        p.row(&tr!("Built on"), parent, false, None);
    }
    if merged || merged_into.is_some() {
        p.row(
            &tr!("Merged into"),
            merged_into.as_deref().unwrap_or(&base),
            false,
            Some("success"),
        );
    }
    // 既定のブランチに取り込んだらコンフリクトするか。既定のブランチが分からない・取り込み済み・既定のブランチ
    // そのものなら調べない（macOS 版と同じ）。
    let forecast = (known.groups.as_ref().is_some_and(|g| g.base.is_some())
        && !merged
        && !fact.is_some_and(|f| f.at_base)
        && item.name != base
        && !base.ends_with(&format!("/{}", item.name)))
    .then(|| {
        p.row(
            &tr!("Merging into {base}", base = base),
            &tr!("Checking for conflicts…"),
            false,
            Some("dim-label"),
        )
    });
    let pull_request = known.pull_request(&item.name);
    if let Some(pr) = pull_request {
        let draft = if pr.is_draft {
            format!(" {}", tr!("(draft)"))
        } else {
            String::new()
        };
        p.row(
            &tr!("Pull Request"),
            &format!("#{} {}{draft}", pr.number, pr.title),
            false,
            None,
        );
    }
    // 次にできること。消すのは merged のときだけ（git の -d と同じく、取り込んでいないものは消さない）。ほかの
    // worktree が checkout しているなら、その worktree を開くだけ（消せない・ここでは動かせない）。
    if let Some((_, path)) = &other {
        let (a, path) = (actions.clone(), path.clone());
        p.button_styled(&tr!("Open Worktree"), true, move || a.edit_worktree(&path));
    } else if !is_head {
        if merged {
            let (a, name) = (actions.clone(), item.name.clone());
            p.button_styled(&tr!("Delete Branch"), true, move || {
                sheets::delete_branches(&a, vec![name.clone()])
            });
        }
        if !fact.is_some_and(|f| f.archived) {
            let (a, name) = (actions.clone(), item.name.clone());
            p.button_styled(&tr!("Archive"), false, move || {
                a.perform(json!({
                    "op": "configSet", "key": format!("branch.{name}.amonhenArchived"), "value": "true",
                }))
            });
        }
    }
    // プルリクエスト: 開いていればそれを開く。なければ、push 済み（上流があり先行コミットがない）で未マージのときに
    // 作る（push 起因の CI を見てから作る流れ）。
    if let Some(pr) = pull_request {
        let (url, w) = (pr.url.clone(), actions.window());
        // 開いているプルリクエストは、ほかのボタンがあってもいつも強調する（macOS 版と同じ）。
        p.button_styled(
            &tr!("Open Pull Request #{number}", number = pr.number),
            true,
            move || crate::github::open_uri(w.as_ref().map(|w| w.upcast_ref()), &url),
        );
    } else if known.can_create_pull_request_from(&item.name)
        && !merged
        && item.detail.is_some()
        && !item.gone
        && item.ahead == 0
    {
        let (a, name) = (actions.clone(), item.name.clone());
        p.button(&tr!("Create Pull Request…"), move || {
            crate::github::create_pull_request(&a, name.clone(), false)
        });
    }
    let popover = p.popup();
    remember(&popover, &key);
    if let (Some(label), Some(repo)) = (forecast, actions.repo()) {
        let name = item.name.clone();
        glib::spawn_future_local(async move {
            let answer = sheets::predict_merge(&repo, &base, &[name]).await;
            label.remove_css_class("dim-label");
            label.set_text(
                &answer
                    .as_ref()
                    .map_or_else(|| tr!("Couldn’t check for conflicts."), |a| a.text(false)),
            );
            if answer
                .as_ref()
                .is_some_and(sheets::MergeForecast::has_conflicts)
            {
                label.add_css_class("warning");
            }
        });
    }
    Some(popover)
}
