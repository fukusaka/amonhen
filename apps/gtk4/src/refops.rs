//! サイドバーの項目の操作（右クリックのメニューと、ドラッグ＆ドロップ）。項目と文言は macOS 版の
//! `SidebarViewController` と同じ。

use std::rc::Rc;

use amonhen_model::{RefKind, tr};
use gtk::glib;
use gtk::prelude::*;
use serde_json::json;

use crate::actions::Actions;
use crate::menu::{self, Item};
use crate::reffacts::TagState;
use crate::sidebar::{self, Data, Known};
use crate::{sheets, titles};

/// サブモジュールを新しい窓で開く（作業ツリーからのパス）。
pub type OpenSubmodule = Rc<dyn Fn(&str)>;

/// 右クリックのメニュー。`head` はチェックアウト中のブランチ。
pub fn menu(
    actions: &Rc<Actions>,
    data: &Data,
    known: &Known,
    head: Option<&str>,
    open_submodule: &OpenSubmodule,
    range_diff: &crate::rangediff::Opener,
    worktrees: Option<&Rc<crate::worktrees::Worktrees>>,
) -> Vec<Item> {
    let sidebar::Item::Ref(entry) = &data.item else {
        return remote_menu(actions, data);
    };
    // 複数選んだ行の上で開いたら、選んだものをまとめて扱う。
    if known.selected.len() > 1 {
        return several(actions, known, head);
    }
    let name = entry.name.clone();
    let current = head.unwrap_or("HEAD").to_owned();
    let mut items = Vec::new();
    match entry.kind {
        // Stashes の画面の一覧の行と同じメニュー。
        RefKind::Stash => {
            items.extend(crate::stashes::menu(
                actions,
                &name,
                entry.detail.as_deref(),
            ));
            return items;
        }
        RefKind::Submodule => return submodule_menu(actions, &name, known, open_submodule),
        _ => {}
    }
    // docs/ux.md の並び（コピー・移る・今のブランチに・上流と・新規・書き出す・管理・消す）。ブランチ・リモート
    // ブランチ・タグで同じ形にし、git でできないものだけを出さない。よく使うものは見出しを付けて上に、あまり使わない
    // ものは下に開くメニューに（macOS 版と同じ）。
    // 名前をコピー（ターミナルや PR に貼るため。リモートブランチは origin/ を付けたまま）。
    let title = match entry.kind {
        RefKind::Local | RefKind::Remote => tr!("Copy Branch Name"),
        _ => tr!("Copy Tag Name"),
    };
    items.push(copy(title, name.clone()));
    // コミットを指す ref の ID（16 進。Reset と detached の Checkout に渡す）。
    let hex = entry.target.map(|t| t.to_string());
    let other = actions.worktree_using(&name);
    // ローカルブランチ `branch` へ移る項目。ほかの worktree が checkout しているブランチは checkout できない
    // （git が断る）ので、その worktree を書き込む先にする。その worktree のフォルダがなければ開けないので、
    // 移ったフォルダを探す（macOS 版と同じ）。
    let checkout = |items: &mut Vec<Item>, branch: &str| match actions.worktree_using(branch) {
        Some((worktree, path)) => {
            let moved = worktrees.and_then(|w| {
                let info = w.list().into_iter().find(|i| i.path == path)?;
                info.prunable.is_some().then(|| (w.clone(), info))
            });
            match moved {
                Some((w, info)) => {
                    let a = actions.clone();
                    items.push(menu::action(
                        tr!("Locate Moved Folder of Worktree {name}…", name = worktree),
                        move || crate::worktrees::locate(&a, &w, &info),
                    ));
                }
                None => {
                    let a = actions.clone();
                    items.push(menu::action(
                        tr!("Open Worktree {name}", name = worktree),
                        move || a.edit_worktree(&path),
                    ));
                }
            }
        }
        None => {
            let (a, n) = (actions.clone(), branch.to_owned());
            items.push(menu::action(titles::checkout(branch), move || {
                sheets::checkout(&a, sheets::CheckoutTarget::Branch(n.clone()))
            }));
        }
    };
    // 移る。
    let local_of_remote = (entry.kind == RefKind::Remote)
        .then(|| known.local_of_remote(&name))
        .flatten();
    let movable = match entry.kind {
        RefKind::Local => Some(name.as_str()) != head,
        // 同じ名前のローカルブランチが今のブランチなら、移る先がない。
        RefKind::Remote => local_of_remote.as_deref().is_none_or(|l| Some(l) != head),
        _ => true,
    };
    if movable {
        items.push(Item::Separator);
        match entry.kind {
            RefKind::Local => checkout(&mut items, &name),
            // 同じ名前のローカルブランチがあれば作れない（git が断る）ので、そのブランチへ移る。
            RefKind::Remote => match &local_of_remote {
                Some(local) => checkout(&mut items, local),
                None => {
                    let (a, n) = (actions.clone(), name.clone());
                    items.push(menu::action(titles::checkout(&name), move || {
                        sheets::checkout(&a, sheets::CheckoutTarget::Track(n.clone()))
                    }));
                }
            },
            // タグは detached HEAD で（シートでそう断る）。
            _ => {
                if let Some(hex) = &hex {
                    let (a, h, n) = (actions.clone(), hex.clone(), name.clone());
                    items.push(menu::action(titles::checkout(&name), move || {
                        sheets::checkout(
                            &a,
                            sheets::CheckoutTarget::DetachNamed(h.clone(), n.clone()),
                        )
                    }));
                }
            }
        }
    }
    // 今のブランチに: この ref で今のブランチを書き換える。
    if entry.kind != RefKind::Local || Some(name.as_str()) != head {
        items.push(Item::Heading(tr!(
            "Current Branch ({name})",
            name = current
        )));
        let (a, n, c) = (actions.clone(), name.clone(), current.clone());
        items.push(menu::action(titles::merge(&name, &current), move || {
            sheets::integrate(&a, &n, &c, false)
        }));
        let (a, n, c) = (actions.clone(), name.clone(), current.clone());
        items.push(menu::action(titles::rebase(&current, &name), move || {
            sheets::integrate(&a, &n, &c, true)
        }));
        if let Some(hex) = &hex {
            items.push(crate::commitops::reset_to_ref(actions, hex, &name));
        }
    }
    // この ref を今のブランチで書き換える（ローカルブランチだけ。checkout していなくても、ドラッグと同じく
    // fast-forward で済めばブランチだけ進め、そうでなければ先に checkout する）。
    if entry.kind == RefKind::Local
        && let Some(head) = head.filter(|h| *h != name)
    {
        let mut sub = Vec::new();
        if let Some((_, path)) = &other {
            let (a, p) = (actions.clone(), path.clone());
            sub.push(menu::action(
                tr!(
                    "Open the Worktree of {branch} to Merge or Rebase",
                    branch = name
                ),
                move || a.edit_worktree(&p),
            ));
        } else {
            let (a, n, h) = (actions.clone(), name.clone(), head.to_owned());
            sub.push(menu::action(titles::merge(head, &name), move || {
                sheets::confirm_integrate(
                    &a,
                    tr!("Merge {rev} into {target}?", rev = h, target = n),
                    "Merge",
                    n.clone(),
                    vec![h.clone()],
                    false,
                    vec![json!({ "op": "mergeInto", "target": n, "rev": h })],
                )
            }));
            let (a, n, h) = (actions.clone(), name.clone(), head.to_owned());
            sub.push(menu::action(titles::rebase(&name, head), move || {
                sheets::confirm_integrate(
                    &a,
                    tr!("Rebase {target} onto {rev}?", target = n, rev = h),
                    "Rebase",
                    n.clone(),
                    vec![h.clone()],
                    true,
                    vec![
                        json!({ "op": "checkout", "branch": n }),
                        json!({ "op": "rebase", "onto": h }),
                    ],
                )
            }));
        }
        items.push(Item::Submenu(tr!("Rewrite {name}", name = name), sub));
    }
    // 上流と（ローカルブランチ）。Pull と Push はどのブランチでも同じシート。上流がなければ Publish。
    if entry.kind == RefKind::Local {
        items.push(Item::Heading(tr!("Upstream")));
        let has_remotes = !known.remote_names().is_empty();
        match &entry.detail {
            Some(upstream) if !entry.gone => {
                // ほかの worktree が checkout しているブランチは、ここでは動かせない（その作業ツリーとずれる）。上の
                // Open Worktree から。
                if entry.behind > 0 && other.is_none() {
                    let (a, n) = (actions.clone(), name.clone());
                    items.push(menu::action(
                        tr!(
                            "Pull {branch} from {upstream}…",
                            branch = name,
                            upstream = upstream
                        ),
                        move || sheets::pull_branch(&a, &n),
                    ));
                }
                if entry.ahead > 0 {
                    let (a, n) = (actions.clone(), name.clone());
                    items.push(menu::action(titles::push(&name, upstream), move || {
                        sheets::push(&a, Some(n.clone()), false, None)
                    }));
                }
            }
            // リモートがなければ Publish の先がないので出さない（macOS 版と同じ）。
            _ if has_remotes => {
                let (a, n) = (actions.clone(), name.clone());
                items.push(menu::action(
                    tr!("Publish {name}…", name = name),
                    move || sheets::publish(&a, &n, None),
                ));
            }
            _ => {}
        }
        if has_remotes {
            let (a, n) = (actions.clone(), name.clone());
            items.push(menu::action(
                tr!("Set Upstream of {branch}…", branch = name),
                move || crate::appmenu::set_upstream_of(&a, &n),
            ));
        }
        items.extend(pull_request_items(actions, &name, known));
    }
    items.push(Item::Separator);
    // 新規。
    let mut new = vec![new_branch(actions, &name)];
    if entry.kind != RefKind::Tag {
        new.push(new_tag(actions, &name));
    }
    // worktree: checkout していないローカルブランチはそのまま、それ以外は新しいブランチを作って。
    if let Some(w) = worktrees
        && (entry.kind != RefKind::Local || (Some(name.as_str()) != head && other.is_none()))
    {
        let (a, w, n, existing) = (
            actions.clone(),
            w.clone(),
            name.clone(),
            entry.kind == RefKind::Local,
        );
        new.push(menu::action(
            tr!("New Worktree from {name}…", name = name),
            move || crate::worktrees::new_worktree(&a, &w, n.clone(), existing),
        ));
    }
    items.push(Item::Submenu(tr!("New"), new));
    // 書き出す。
    if crate::bundle::full_ref(entry.kind, &name).is_some() {
        items.push(Item::Submenu(
            tr!("Export"),
            vec![
                export_archive(actions, entry.kind, &name),
                save_bundle(actions, entry.kind, &name),
            ],
        ));
    }
    match entry.kind {
        RefKind::Local => {
            // 管理。お気に入りとアーカイブは git の設定に書く（ブランチを消せば一緒に消え、名前を変えればついていく）。
            items.push(Item::Separator);
            let (r, n) = (range_diff.clone(), name.clone());
            items.push(menu::action(
                tr!("Compare with Previous Version"),
                move || r.previous(Some(n.clone())),
            ));
            items.extend(favorite_items(actions, &name, known));
            let (a, from) = (actions.clone(), name.clone());
            items.push(menu::action(tr!("Rename…"), move || {
                ask_rename_branch(&a, &from)
            }));
            // ほかの worktree が checkout しているブランチは、git が消すのを断る（まとめて消すときと同じ）。
            if Some(name.as_str()) != head && other.is_none() {
                items.push(Item::Separator);
                let (a, n) = (actions.clone(), name.clone());
                items.push(menu::action(titles::delete(&name), move || {
                    sheets::delete_branches(&a, vec![n.clone()])
                }));
            }
        }
        RefKind::Tag => {
            items.push(Item::Separator);
            items.extend(tag_items(actions, std::slice::from_ref(&name), known));
        }
        RefKind::Remote => {
            // リモートからブランチを消す（みんなから消え、戻せない）。見せたときのコミットのときだけ消す。
            let remote = known
                .remote_names()
                .into_iter()
                .chain(known.branch_remotes.iter().cloned())
                .filter(|r| {
                    name.strip_prefix(r.as_str())
                        .is_some_and(|rest| rest.starts_with('/'))
                })
                .max_by_key(String::len);
            if let Some(remote) = remote {
                let branch = name[remote.len() + 1..].to_owned();
                let mut command =
                    json!({ "op": "deleteRemoteBranch", "remote": remote, "branch": branch });
                if let Some(hex) = &hex {
                    command["expect"] = json!(hex);
                }
                let question = tr!("Delete {tag} from {remote}?", tag = branch, remote = remote);
                let message = format!(
                    "{}{}{}",
                    tr!(
                        "Everyone who fetches from {remote} loses it; your branches stay.",
                        remote = remote
                    ),
                    amonhen_model::i18n::sentence_gap(),
                    sheets::cant_undo()
                );
                items.push(Item::Separator);
                let a = actions.clone();
                items.push(menu::action(
                    tr!("Delete {tag} from {remote}…", tag = branch, remote = remote),
                    move || {
                        sheets::confirm_ref_then(
                            &a,
                            question.clone(),
                            message.clone(),
                            tr!("Delete"),
                            true,
                            vec![command.clone()],
                        )
                    },
                ));
            }
        }
        _ => {}
    }
    items
}

/// submodule の行のメニュー（macOS 版と同じ）: Copy Path・Copy URL、Update <path>（git の既定: 記録したコミット、
/// 中の submodule には入らない）・Update <path>…（変えられる）・Open in New Window、URL と追うブランチ、Remove…。
fn submodule_menu(
    actions: &Rc<Actions>,
    name: &str,
    known: &Known,
    open_submodule: &OpenSubmodule,
) -> Vec<Item> {
    let name = name.to_owned();
    let state = known.submodules.get(&name).cloned();
    let mut items = vec![copy(tr!("Copy Path"), name.clone())];
    if let Some(url) = state.as_ref().and_then(|s| s.url.clone()) {
        items.push(copy(tr!("Copy URL"), url));
    }
    items.push(Item::Separator);
    let a = actions.clone();
    let command = json!({ "op": "updateSubmodules", "paths": [name] });
    items.push(menu::action(tr!("Update {path}", path = name), move || {
        a.perform(command.clone())
    }));
    let (a, p) = (actions.clone(), name.clone());
    items.push(menu::action(
        tr!("Update {path}…", path = name),
        move || crate::submodulesheet::update(&a, vec![p.clone()]),
    ));
    if state.as_ref().is_none_or(|s| s.initialized) {
        let (open, path) = (open_submodule.clone(), name.clone());
        items.push(menu::action(tr!("Open in New Window"), move || open(&path)));
    }
    items.push(Item::Separator);
    let state = state.unwrap_or_else(|| amonhen_model::SubmoduleState {
        path: name.clone(),
        name: name.clone(),
        initialized: true,
        ..Default::default()
    });
    let (a, s) = (actions.clone(), state.clone());
    items.push(menu::action(tr!("Edit URL…"), move || {
        crate::submodulesheet::set_url(&a, &s)
    }));
    let (a, s) = (actions.clone(), state.clone());
    items.push(menu::action(tr!("Branch to Follow…"), move || {
        crate::submodulesheet::set_branch(&a, &s)
    }));
    // 自分のフォルダにリポジトリのデータを持っていれば、.git/modules に移せる（macOS 版と同じ）。
    if state.own_git_dir {
        let (a, p) = (actions.clone(), state.path.clone());
        items.push(menu::action(
            tr!("Move Repository Data into .git/modules"),
            move || crate::submodulesheet::absorb(&a, &p),
        ));
    }
    items.push(Item::Separator);
    let (a, s) = (actions.clone(), state);
    items.push(menu::action(tr!("Remove…"), move || {
        crate::submodulesheet::remove(&a, &s)
    }));
    items
}

/// Remotes の見出しとその下のリモート（docs/ux.md の 4.5 のリモート: リポジトリの設定のページと同じ操作）。
/// 見出しは Add Remote…、リモートは Edit…・Prune…・Remove…（設定のリモートの行と同じ。macOS 版と同じ）。
fn remote_menu(actions: &Rc<Actions>, data: &Data) -> Vec<Item> {
    // subtree と Subtrees の見出し（macOS 版と同じ）。
    if let sidebar::Item::Subtree(subtree) = &data.item {
        let item = |title: &str, f: fn(&Rc<Actions>, &amonhen_model::Subtree)| {
            let (a, s) = (actions.clone(), subtree.clone());
            menu::action(title, move || f(&a, &s))
        };
        let mut items = vec![copy(tr!("Copy Path"), subtree.dir.clone())];
        if let Some(url) = &subtree.url {
            items.push(copy(tr!("Copy URL"), url.clone()));
        }
        items.push(Item::Separator);
        items.extend([
            item("Pull…", |a, s| {
                crate::subtreesheet::pull_or_push(a, s, false)
            }),
            item("Push…", |a, s| {
                crate::subtreesheet::pull_or_push(a, s, true)
            }),
            item("Split…", crate::subtreesheet::split),
        ]);
        return items;
    }
    if matches!(data.item, sidebar::Item::Group) && data.title == "Subtrees" {
        let a = actions.clone();
        return vec![menu::action(tr!("Add Subtree…"), move || {
            crate::subtreesheet::add(&a)
        })];
    }
    if let Some(remote) = &data.remote {
        let (a, r) = (actions.clone(), remote.clone());
        let copy_url = menu::action(tr!("Copy URL"), move || copy_remote_url(&a, &r));
        let (a, r) = (actions.clone(), remote.clone());
        let fetch = menu::action(format!("Fetch {remote}"), move || {
            a.perform(json!({ "op": "fetch", "remote": r }))
        });
        let (a, r) = (actions.clone(), remote.clone());
        let edit = menu::action(tr!("Edit…"), move || crate::remotesheet::edit(&a, &r));
        // Prune もリモートと話す（消えたブランチを読む）ので、先に聞く。
        let (a, r) = (actions.clone(), remote.clone());
        let prune = menu::action("Prune…", move || {
            sheets::confirm_ref_then(
                &a,
                tr!("Prune {remote}?", remote = r),
                format!(
                    "{}{}{}",
                    tr!(
                        "Removes the remote-tracking branches whose branches are gone from {remote} (git remote prune).",
                        remote = r
                    ),
                    amonhen_model::i18n::sentence_gap(),
                    sheets::cant_undo()
                ),
                "Prune".to_owned(),
                true,
                vec![json!({ "op": "changeRemote", "change": { "kind": "prune", "name": r } })],
            )
        });
        let (a, r) = (actions.clone(), remote.clone());
        let remove = menu::action(tr!("Remove…"), move || {
            crate::remotesheet::confirm_remove(&a, &r)
        });
        return vec![
            copy_url,
            Item::Separator,
            fetch,
            edit,
            prune,
            Item::Separator,
            remove,
        ];
    }
    if matches!(data.item, sidebar::Item::Group) && data.title == "Branches" {
        let a = actions.clone();
        let new = menu::action(tr!("New Branch…"), move || ask_new_branch(&a, "HEAD"));
        let a = actions.clone();
        let clean = menu::action(tr!("Clean Up Branches…"), move || a.clean_up_branches());
        return vec![new, clean];
    }
    if matches!(data.item, sidebar::Item::Group) && data.title == "Remotes" {
        let a = actions.clone();
        let fetch = menu::action(tr!("Fetch All Remotes"), move || {
            a.perform(json!({ "op": "fetch" }))
        });
        let a = actions.clone();
        let add = menu::action(tr!("Add Remote…"), move || crate::remotesheet::add(&a));
        return vec![fetch, add];
    }
    if matches!(data.item, sidebar::Item::Group) && data.title == "Tags" {
        let a = actions.clone();
        return vec![menu::action(tr!("New Tag…"), move || {
            ask_new_tag(&a, "HEAD")
        })];
    }
    // Submodules の見出し（macOS 版と同じ）。
    if matches!(data.item, sidebar::Item::Group) && data.title == "Submodules" {
        let a = actions.clone();
        let all = menu::action(tr!("Update All"), move || {
            a.perform(json!({ "op": "updateSubmodules", "paths": [] }))
        });
        let a = actions.clone();
        let update = menu::action(tr!("Update Submodules…"), move || {
            crate::submodulesheet::update(&a, Vec::new())
        });
        let a = actions.clone();
        let sync = menu::action(tr!("Sync URLs"), move || {
            a.perform(
                json!({ "op": "changeSubmodule", "change": { "kind": "sync", "recursive": true } }),
            )
        });
        let a = actions.clone();
        let foreach = menu::action(tr!("Run in Each Submodule…"), move || {
            crate::submodulesheet::foreach(&a)
        });
        let a = actions.clone();
        let add = menu::action(tr!("Add Submodule…"), move || {
            crate::submodulesheet::add(&a)
        });
        return vec![all, update, sync, foreach, Item::Separator, add];
    }
    Vec::new()
}

/// リモート `name` の URL（fetch の）をクリップボードに入れる（なければ鳴らす）。
fn copy_remote_url(actions: &Rc<Actions>, name: &str) {
    let (actions, name) = (actions.clone(), name.to_owned());
    glib::spawn_future_local(async move {
        let Some(repo) = actions.repo() else { return };
        let reply = sheets::run(&repo, json!({ "op": "remotes" })).await;
        let url = reply["info"]["remotes"]
            .as_array()
            .into_iter()
            .flatten()
            .find(|r| r["name"].as_str() == Some(name.as_str()))
            .and_then(|r| r["fetchUrl"].as_str().map(str::to_owned));
        match (url, gtk::gdk::Display::default()) {
            (Some(url), Some(display)) => display.clipboard().set_text(&url),
            _ => {
                if let Some(w) = actions.window() {
                    w.error_bell();
                }
            }
        }
    });
}

/// ブランチのプルリクエストの項目（macOS 版と同じ）: 既定のブランチ以外から。開いているものがあれば作らずに
/// それを開く。
fn pull_request_items(actions: &Rc<Actions>, name: &str, known: &Known) -> Vec<Item> {
    if !known.can_create_pull_request_from(name) {
        return Vec::new();
    }
    let item = match known.pull_request(name) {
        Some(pr) => {
            let (url, w) = (pr.url.clone(), actions.window());
            menu::action(
                tr!("Open Pull Request #{number}", number = pr.number),
                move || crate::github::open_uri(w.as_ref().map(|w| w.upcast_ref()), &url),
            )
        }
        None => {
            let (a, n) = (actions.clone(), name.to_owned());
            menu::action(tr!("Create Pull Request…"), move || {
                crate::github::create_pull_request(&a, n.clone(), false)
            })
        }
    };
    vec![item]
}

/// `text` をクリップボードに入れる項目。
fn copy(title: String, text: String) -> Item {
    menu::action(title, move || {
        if let Some(display) = gtk::gdk::Display::default() {
            display.clipboard().set_text(&text);
        }
    })
}

/// 複数選んだブランチ・タグのメニュー: 名前をコピー、ローカルブランチだけならまとめてお気に入り・アーカイブ・削除。
fn several(actions: &Rc<Actions>, known: &Known, head: Option<&str>) -> Vec<Item> {
    let selected = &known.selected;
    let names: Vec<String> = selected.iter().map(|e| e.name.clone()).collect();
    let mut items = vec![copy(
        tr!("Copy {count} Names", count = names.len()),
        names.join("\n"),
    )];
    // 今のブランチ以外を、選んだ順（上から）に 1 つのコミットで merge する（octopus。macOS 版と同じ）。
    let sources: Vec<crate::mergeseveral::Source> = selected
        .iter()
        .filter_map(|e| {
            let kind = match e.kind {
                RefKind::Local if Some(e.name.as_str()) != head => {
                    crate::mergeseveral::Kind::Branch
                }
                RefKind::Remote => crate::mergeseveral::Kind::RemoteBranch,
                RefKind::Tag => crate::mergeseveral::Kind::Tag,
                _ => return None,
            };
            Some(crate::mergeseveral::Source {
                rev: e.name.clone(),
                kind,
            })
        })
        .collect();
    if sources.len() > 1 {
        let branch = head.map(str::to_owned);
        let title = tr!(
            "Merge {count} into {branch}…",
            count = sources.len(),
            branch = head.unwrap_or("HEAD")
        );
        let a = actions.clone();
        items.push(menu::action(title, move || {
            crate::mergeseveral::confirm(&a, sources.clone(), branch.clone());
        }));
    }
    // ブランチ・タグだけなら、まとめて bundle に。
    let refs: Vec<String> = selected
        .iter()
        .filter_map(|e| crate::bundle::full_ref(e.kind, &e.name))
        .collect();
    if refs.len() == selected.len() {
        let (a, names) = (actions.clone(), names.clone());
        let label = names.first().cloned().unwrap_or_default();
        items.push(menu::action(
            tr!("Save {count} as Bundle…", count = refs.len()),
            move || crate::bundle::save(&a, refs.clone(), names.clone(), label.clone()),
        ));
    }
    let locals: Vec<String> = selected
        .iter()
        .filter(|e| e.kind == RefKind::Local)
        .map(|e| e.name.clone())
        .collect();
    if locals.len() == selected.len() {
        items.push(Item::Separator);
        // お気に入りは、全部入っていれば外す、そうでなければ（まだのものを）入れる。
        let all_pinned = locals.iter().all(|n| known.pinned.contains(n));
        let commands = favorite_commands(&locals, known, all_pinned);
        let a = actions.clone();
        items.push(menu::action(
            if all_pinned {
                tr!("Remove {count} from Favorites", count = locals.len())
            } else {
                tr!("Add {count} to Favorites", count = locals.len())
            },
            move || a.perform_sequence(commands.clone()),
        ));
        let all_archived = locals
            .iter()
            .all(|n| known.groups.as_ref().is_some_and(|g| g.is_archived(n)));
        let commands = archive_commands(&locals, all_archived);
        let a = actions.clone();
        items.push(menu::action(
            if all_archived {
                tr!("Unarchive {count} Branches", count = locals.len())
            } else {
                tr!("Archive {count} Branches", count = locals.len())
            },
            move || a.perform_sequence(commands.clone()),
        ));
        // 上流より先にだけあるブランチは、まとめて上流へ Push する（1 つの確認で、名前と数を並べる。macOS 版と同じ）。
        let branches: Vec<amonhen_model::RefEntry> = selected
            .iter()
            .filter(|e| e.kind == RefKind::Local)
            .cloned()
            .collect();
        if branches
            .iter()
            .all(|e| e.detail.is_some() && !e.gone && e.ahead > 0 && e.behind == 0)
        {
            let a = actions.clone();
            items.push(menu::action(
                tr!("Push {count} Branches…", count = branches.len()),
                move || confirm_push_branches(&a, &branches),
            ));
        }
        // 今のブランチと、ほかの worktree が checkout しているブランチは消せない（git が断る）。
        if locals
            .iter()
            .all(|n| Some(n.as_str()) != head && actions.worktree_using(n).is_none())
        {
            let a = actions.clone();
            items.push(menu::action(
                tr!("Delete {count} Branches…", count = locals.len()),
                move || sheets::delete_branches(&a, locals.clone()),
            ));
        }
    }
    let tags: Vec<String> = selected
        .iter()
        .filter(|e| e.kind == RefKind::Tag)
        .map(|e| e.name.clone())
        .collect();
    if tags.len() == selected.len() {
        items.push(Item::Separator);
        items.extend(tag_items(actions, &tags, known));
    }
    items
}

/// タグの push と削除。fetch のときに読んだリモートの様子に合わせて、まだないリモートにだけ Push、同じ名前の別の
/// タグがあるリモートには Replace（置き換え）、あるリモートにだけ「… から削除」を出す。まだ読んでいないリモートには
/// 全部出し、そう断る。手元の削除は Undo できる。リモートでの置き換え・削除は戻せない（もう一度 push する
/// しかない）ので、名前を並べて確かめる（赤いボタン）。
fn tag_items(actions: &Rc<Actions>, names: &[String], known: &Known) -> Vec<Item> {
    let tags = known.tags.as_ref();
    let list = |names: &[String]| format!("{}\n\n", names.join("\n"));
    let (mut pushes, mut replaces, mut deletes) = (Vec::new(), Vec::new(), Vec::new());
    for remote in known.remote_names() {
        let checked = tags.is_some_and(|t| t.checked(&remote).is_some());
        let state = |name: &String| tags.and_then(|t| t.state(name, &remote));
        let pick = |want: fn(Option<TagState>) -> bool| -> Vec<String> {
            names.iter().filter(|n| want(state(n))).cloned().collect()
        };
        let to_push = if checked {
            pick(|s| s == Some(TagState::Missing))
        } else {
            names.to_vec()
        };
        let to_replace = if checked {
            pick(|s| s == Some(TagState::Different))
        } else {
            Vec::new()
        };
        let on_remote = if checked {
            pick(|s| s != Some(TagState::Missing))
        } else {
            names.to_vec()
        };
        if !to_push.is_empty() {
            pushes.push((remote.clone(), to_push));
        }
        if !to_replace.is_empty() {
            replaces.push((remote.clone(), to_replace));
        }
        if !on_remote.is_empty() {
            deletes.push((remote.clone(), on_remote, !checked));
        }
    }
    let mut items = Vec::new();
    for (remote, tags) in &pushes {
        let title = if tags.len() == 1 {
            titles::push(&tags[0], remote)
        } else {
            tr!(
                "Push {count} Tags to {remote}…",
                count = tags.len(),
                remote = remote
            )
        };
        let (a, t, r) = (actions.clone(), tags.clone(), remote.clone());
        items.push(menu::action(title, move || confirm_push_tags(&a, &t, &r)));
    }
    for (remote, tags) in &replaces {
        let title = if tags.len() == 1 {
            tr!("Replace {tag} on {remote}…", tag = tags[0], remote = remote)
        } else {
            tr!(
                "Replace {count} Tags on {remote}…",
                count = tags.len(),
                remote = remote
            )
        };
        let (a, t, r) = (actions.clone(), tags.clone(), remote.clone());
        items.push(menu::action(title, move || confirm_replace(&a, &t, &r)));
    }
    if !pushes.is_empty() || !replaces.is_empty() {
        items.push(Item::Separator);
    }
    let (title, question) = if names.len() == 1 {
        (
            titles::delete(&names[0]),
            tr!("Delete tag {name}?", name = names[0]),
        )
    } else {
        (
            tr!("Delete {count} Tags…", count = names.len()),
            tr!("Delete {count} tags?", count = names.len()),
        )
    };
    let message = format!(
        "{}{}{}{}",
        list(names),
        tr!("The remotes keep theirs."),
        amonhen_model::i18n::sentence_gap(),
        sheets::can_undo()
    );
    let commands: Vec<serde_json::Value> = names
        .iter()
        .map(|n| json!({ "op": "deleteTag", "name": n }))
        .collect();
    let a = actions.clone();
    items.push(menu::action(title, move || {
        sheets::confirm_ref_then(
            &a,
            question.clone(),
            message.clone(),
            tr!("Delete"),
            false,
            commands.clone(),
        )
    }));
    for (remote, tags, unchecked) in deletes {
        let (title, question) = if tags.len() == 1 {
            (
                tr!(
                    "Delete {tag} from {remote}…",
                    tag = tags[0],
                    remote = remote
                ),
                tr!(
                    "Delete {tag} from {remote}?",
                    tag = tags[0],
                    remote = remote
                ),
            )
        } else {
            (
                tr!(
                    "Delete {count} Tags from {remote}…",
                    count = tags.len(),
                    remote = remote
                ),
                tr!(
                    "Delete {count} tags from {remote}?",
                    count = tags.len(),
                    remote = remote
                ),
            )
        };
        let mut message = format!(
            "{}{}{}{}",
            list(&tags),
            tr!(
                "Everyone who fetches from {remote} loses them; yours stay.",
                remote = remote
            ),
            amonhen_model::i18n::sentence_gap(),
            sheets::cant_undo()
        );
        if unchecked {
            message.push_str(amonhen_model::i18n::sentence_gap());
            message.push_str(&tr!(
                "Whether {remote} has them hasn’t been checked yet (Fetch reads it).",
                remote = remote
            ));
        }
        let command = json!({ "op": "pushTags", "remote": remote, "names": tags, "delete": true });
        let a = actions.clone();
        items.push(menu::action(title, move || {
            sheets::confirm_ref_then(
                &a,
                question.clone(),
                message.clone(),
                tr!("Delete"),
                true,
                vec![command.clone()],
            )
        }));
    }
    items
}

/// ブランチをまとめてそれぞれの上流へ送る前に確かめる（送ったものは Undo では戻せない。macOS 版と同じ）。
fn confirm_push_branches(actions: &Rc<Actions>, branches: &[amonhen_model::RefEntry]) {
    let lines: Vec<String> = branches
        .iter()
        .map(|e| {
            tr!(
                "{branch} → {upstream} ({count} commits)",
                branch = e.name,
                upstream = e.detail.as_deref().unwrap_or_default(),
                count = e.ahead
            )
        })
        .collect();
    let commands: Vec<serde_json::Value> = branches
        .iter()
        .filter_map(|e| {
            let (remote, branch) = e.detail.as_deref()?.split_once('/')?;
            Some(json!({
                "op": "push", "remote": remote, "branch": e.name, "remoteBranch": branch,
                "force": false, "setUpstream": false,
            }))
        })
        .collect();
    sheets::confirm_ref_then(
        actions,
        tr!("Push {count} branches?", count = branches.len()),
        format!("{}\n\n{}", lines.join("\n"), sheets::cant_undo()),
        "Push".to_owned(),
        false,
        commands,
    );
}

/// タグをリモートへ送る前に確かめる（リモートと話す操作は先に聞く。送ったものは Undo では戻せない。macOS 版と同じ）。
pub fn confirm_push_tags(actions: &Rc<Actions>, tags: &[String], remote: &str) {
    let title = if tags.len() == 1 {
        tr!(
            "Push {branch} to {target}?",
            branch = tags[0],
            target = remote
        )
    } else {
        tr!(
            "Push {count} tags to {remote}?",
            count = tags.len(),
            remote = remote
        )
    };
    let message = format!(
        "{}\n\n{}{}{}",
        tags.join("\n"),
        tr!(
            "Everyone who fetches from {remote} gets them.",
            remote = remote
        ),
        amonhen_model::i18n::sentence_gap(),
        sheets::cant_undo()
    );
    sheets::confirm_ref_then(
        actions,
        title,
        message,
        "Push".to_owned(),
        true,
        vec![json!({ "op": "pushTags", "remote": remote, "names": tags })],
    );
}

/// リモートにある同じ名前の別のタグを、手元のもので置き換える前に確かめる（戻せないので赤いボタン）。
pub fn confirm_replace(actions: &Rc<Actions>, tags: &[String], remote: &str) {
    let title = if tags.len() == 1 {
        tr!("Replace {tag} on {remote}?", tag = tags[0], remote = remote)
    } else {
        tr!(
            "Replace {count} tags on {remote}?",
            count = tags.len(),
            remote = remote
        )
    };
    let message = format!(
        "{}\n{}{}{}",
        tags.join("\n"),
        tr!(
            "{remote} has a different tag with this name; yours replaces it for everyone who fetches.",
            remote = remote
        ),
        amonhen_model::i18n::sentence_gap(),
        sheets::cant_undo()
    );
    sheets::confirm_ref_then(
        actions,
        title,
        message,
        tr!("Replace"),
        true,
        vec![json!({ "op": "pushTags", "remote": remote, "names": tags, "force": true })],
    );
}

/// お気に入りの順を書く（`branch.<name>.amonhenPinned` に 1 から順に）命令。
pub fn pinned_order(names: &[String]) -> Vec<serde_json::Value> {
    names
        .iter()
        .enumerate()
        .map(|(i, name)| {
            json!({ "op": "configSet", "key": format!("branch.{name}.amonhenPinned"), "value": (i + 1).to_string() })
        })
        .collect()
}

/// `names` をお気に入りから外す・入れる命令（外すときは残りの順を詰める）。
pub fn favorite_commands(names: &[String], known: &Known, remove: bool) -> Vec<serde_json::Value> {
    if remove {
        let rest: Vec<String> = known
            .pinned
            .iter()
            .filter(|n| !names.contains(n))
            .cloned()
            .collect();
        let mut commands = pinned_order(&rest);
        commands.extend(names.iter().map(|name| {
            json!({ "op": "configSet", "key": format!("branch.{name}.amonhenPinned"), "value": null })
        }));
        commands
    } else {
        let mut order = known.pinned.clone();
        order.extend(names.iter().filter(|n| !known.pinned.contains(n)).cloned());
        pinned_order(&order)
    }
}

/// `names` をアーカイブする・戻す命令。
pub fn archive_commands(names: &[String], unarchive: bool) -> Vec<serde_json::Value> {
    names
        .iter()
        .map(|name| {
            let value = if unarchive { json!(null) } else { json!("true") };
            json!({ "op": "configSet", "key": format!("branch.{name}.amonhenArchived"), "value": value })
        })
        .collect()
}

/// お気に入りとアーカイブ（git の設定に書く。ブランチを消せば一緒に消え、名前を変えればついていく）。
fn favorite_items(actions: &Rc<Actions>, name: &str, known: &Known) -> Vec<Item> {
    let names = vec![name.to_owned()];
    let pinned = known.pinned.iter().any(|n| n == name);
    let commands = favorite_commands(&names, known, pinned);
    let a = actions.clone();
    let favorite = menu::action(
        if pinned {
            tr!("Remove from Favorites")
        } else {
            tr!("Add to Favorites")
        },
        move || a.perform_sequence(commands.clone()),
    );
    let archived = known.groups.as_ref().is_some_and(|g| g.is_archived(name));
    let commands = archive_commands(&names, archived);
    let a = actions.clone();
    let archive = menu::action(
        if archived {
            tr!("Unarchive")
        } else {
            tr!("Archive")
        },
        move || a.perform_sequence(commands.clone()),
    );
    vec![favorite, archive]
}

/// `start` から新しいブランチを作って切り替える。
pub fn new_branch(actions: &Rc<Actions>, start: &str) -> Item {
    let (a, start) = (actions.clone(), start.to_owned());
    menu::action(
        tr!(
            "New Branch from {name}…",
            name = crate::titles::shown_start(&start)
        ),
        move || {
            ask_new_branch(&a, &start);
        },
    )
}

/// `start` から作るブランチの名前を聞いて、作って切り替える（文言は macOS 版と同じ）。
pub fn ask_new_branch(actions: &Rc<Actions>, start: &str) {
    let (a, start) = (actions.clone(), start.to_owned());
    glib::spawn_future_local(async move {
        // 見出し・説明・ボタンは macOS 版と同じ。
        let title = tr!(
            "New Branch from {name}",
            name = crate::titles::shown_start(&start)
        );
        let message = tr!("Name of the branch. It is checked out.");
        if let Some(name) = a.ask(&title, &message, "", &tr!("Create")).await {
            a.perform(
                json!({ "op": "createBranch", "name": name, "start": start, "checkout": true }),
            );
        }
    });
}

/// ブランチ `name` の新しい名前を聞いて変える（サイドバーと Repository > Rename Branch…。macOS 版と同じ）。
pub fn ask_rename_branch(actions: &Rc<Actions>, name: &str) {
    let (a, from) = (actions.clone(), name.to_owned());
    glib::spawn_future_local(async move {
        let title = tr!("Rename {name}", name = from);
        if let Some(to) = a
            .ask(
                &title,
                &tr!("New name of the branch."),
                &from,
                &tr!("Rename"),
            )
            .await
            && to != from
        {
            a.perform(json!({ "op": "renameBranch", "from": from, "to": to }));
        }
    });
}

/// Export Archive…: ref（完全な名前で。同じ名前のブランチとタグを取り違えない）の時点を書き出す。
fn export_archive(actions: &Rc<Actions>, kind: RefKind, name: &str) -> Item {
    let rev = crate::bundle::full_ref(kind, name).unwrap_or_else(|| name.to_owned());
    let (a, label) = (actions.clone(), name.to_owned());
    menu::action(tr!("Export Archive…"), move || {
        crate::archive::export(&a, rev.clone(), label.clone())
    })
}

/// Save as Bundle…: 1 つのブランチ・リモートブランチ・タグを bundle に。
fn save_bundle(actions: &Rc<Actions>, kind: RefKind, name: &str) -> Item {
    let (a, label) = (actions.clone(), name.to_owned());
    let refs: Vec<String> = crate::bundle::full_ref(kind, name).into_iter().collect();
    menu::action(tr!("Save as Bundle…"), move || {
        crate::bundle::save(&a, refs.clone(), vec![label.clone()], label.clone())
    })
}

/// `target` に新しいタグを付ける。
pub fn new_tag(actions: &Rc<Actions>, target: &str) -> Item {
    let (a, target) = (actions.clone(), target.to_owned());
    menu::action(
        tr!(
            "New Tag at {name}…",
            name = crate::titles::shown_start(&target)
        ),
        move || {
            ask_new_tag(&a, &target);
        },
    )
}

pub fn ask_new_tag(actions: &Rc<Actions>, target: &str) {
    let (a, target) = (actions.clone(), target.to_owned());
    glib::spawn_future_local(async move {
        let title = tr!(
            "New Tag at {name}",
            name = crate::titles::shown_start(&target)
        );
        if let Some(name) = a
            .ask(&title, &tr!("Name of the tag."), "", &tr!("Create"))
            .await
        {
            a.perform(
                json!({ "op": "createTag", "name": name, "target": target, "message": null }),
            );
        }
    });
}

/// `dragged`（`drop_menu` と同じ形）を `target` に落とせるか（`drop_menu` が何か出すか）。落とせない行の上では、
/// 落とせないことを先に見せる（macOS 版の `validateDrop` と同じ）。
pub fn accepts_drop(dragged: &str, target: &Data) -> bool {
    let Some((kind, dragged)) = dragged
        .split_once(':')
        .filter(|(k, _)| matches!(*k, "local" | "other"))
    else {
        return false;
    };
    match &target.item {
        sidebar::Item::Ref(e) if e.kind == RefKind::Local => e.name != dragged,
        sidebar::Item::Folder => kind == "local" && is_remote_folder(target),
        sidebar::Item::Ref(e) if e.kind == RefKind::Remote => kind == "local",
        _ => false,
    }
}

/// ドラッグ＆ドロップ: ブランチの上なら merge・rebase、リモート（かリモートブランチ）の上なら push。
/// `dragged` は `local:<名前>` か `other:<名前>`。最後に区切りと「キャンセル」を置く（macOS 版と同じ）。
pub fn drop_menu(
    actions: &Rc<Actions>,
    dragged: &str,
    target: &Data,
    head: Option<&str>,
) -> Vec<Item> {
    let mut items = drop_items(actions, dragged, target, head);
    if !items.is_empty() {
        items.push(Item::Separator);
        items.push(menu::action(tr!("Cancel"), || {}));
    }
    items
}

fn drop_items(
    actions: &Rc<Actions>,
    dragged: &str,
    target: &Data,
    head: Option<&str>,
) -> Vec<Item> {
    let Some((kind, dragged)) = dragged.split_once(':') else {
        return Vec::new();
    };
    let (local, dragged) = (kind == "local", dragged.to_owned());
    let mut items = Vec::new();
    match &target.item {
        sidebar::Item::Ref(e) if e.kind == RefKind::Local && e.name != dragged => {
            let to = e.name.clone();
            // ほかの worktree が checkout しているブランチは、ここでは checkout できず、fast-forward でも動かせない
            // （その作業ツリーとずれる）。その worktree で行う（macOS 版と同じ）。
            if let Some((_, path)) = actions.worktree_using(&to) {
                let a = actions.clone();
                items.push(menu::action(
                    tr!(
                        "Open the Worktree of {branch} to Merge or Rebase",
                        branch = to
                    ),
                    move || a.edit_worktree(&path),
                ));
                return items;
            }
            let a = actions.clone();
            let (d, t) = (dragged.clone(), to.clone());
            // checkout していなくても、fast-forward で済むならブランチだけ進める。
            items.push(menu::action(titles::merge(&dragged, &to), move || {
                sheets::confirm_integrate(
                    &a,
                    tr!("Merge {rev} into {target}?", rev = d, target = t),
                    "Merge",
                    t.clone(),
                    vec![d.clone()],
                    false,
                    vec![json!({ "op": "mergeInto", "target": t, "rev": d })],
                );
            }));
            // 落とした先が今のブランチでなければ、先にチェックアウトする。
            let mut sequence = Vec::new();
            if Some(to.as_str()) != head {
                sequence.push(json!({ "op": "checkout", "branch": to }));
            }
            sequence.push(json!({ "op": "rebase", "onto": dragged }));
            let (a, d, t) = (actions.clone(), dragged.clone(), to.clone());
            items.push(menu::action(titles::rebase(&to, &dragged), move || {
                // 落とした先のブランチに取り込む見込み（rebase のときはコミットごと）。落とした先が今のブランチでも
                // 同じ確認（macOS 版と同じ）。
                sheets::confirm_integrate(
                    &a,
                    tr!("Rebase {target} onto {rev}?", target = t, rev = d),
                    "Rebase",
                    t.clone(),
                    vec![d.clone()],
                    true,
                    sequence.clone(),
                );
            }));
        }
        // push できるのはローカルブランチだけ。リモートの見出し（フォルダ）か、リモートブランチの上。
        item if local => {
            let remote_target = match item {
                sidebar::Item::Folder if is_remote_folder(target) => {
                    Some((target.title.clone(), dragged.clone(), true))
                }
                sidebar::Item::Ref(e) if e.kind == RefKind::Remote => e
                    .name
                    .split_once('/')
                    .map(|(r, b)| (r.to_owned(), b.to_owned(), false)),
                _ => None,
            };
            if let Some((remote, branch, set_upstream)) = remote_target {
                for force in [false, true] {
                    let command = json!({
                        "op": "push", "remote": remote, "branch": dragged, "remoteBranch": branch,
                        "force": force, "setUpstream": set_upstream && !force,
                    });
                    let target = format!("{remote}/{branch}");
                    let title = if force {
                        titles::force_push(&dragged, &target)
                    } else {
                        titles::push(&dragged, &target)
                    };
                    let (a, d) = (actions.clone(), dragged.clone());
                    items.push(menu::action(title, move || {
                        sheets::push_to(&a, &d, &target, command.clone(), force)
                    }));
                }
            }
        }
        _ => {}
    }
    items
}

/// Remotes の下の、リモートそのもの（`Remotes/origin`）。
fn is_remote_folder(data: &Data) -> bool {
    data.key
        .strip_prefix("Remotes/")
        .is_some_and(|rest| !rest.contains('/'))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn data(key: &str, item: sidebar::Item) -> Data {
        Data {
            key: key.into(),
            item,
            ..Data::default()
        }
    }

    fn entry(kind: RefKind, name: &str) -> sidebar::Item {
        sidebar::Item::Ref(amonhen_model::RefEntry {
            kind,
            name: name.into(),
            target: None,
            detail: None,
            ahead: 0,
            behind: 0,
            gone: false,
        })
    }

    #[test]
    fn drops_only_where_the_menu_has_items() {
        let branch = data("Local/main", entry(RefKind::Local, "main"));
        assert!(accepts_drop("local:topic", &branch));
        assert!(accepts_drop("other:origin/topic", &branch));
        // 自分の上・History のコミット。
        assert!(!accepts_drop("local:main", &branch));
        assert!(!accepts_drop("commit:0123", &branch));
        // push できるのはローカルブランチだけ。
        let remote = data("Remotes/origin", sidebar::Item::Folder);
        assert!(accepts_drop("local:topic", &remote));
        assert!(!accepts_drop("other:v1", &remote));
        let remote_branch = data("Remote/origin/x", entry(RefKind::Remote, "origin/x"));
        assert!(accepts_drop("local:topic", &remote_branch));
        // タグ・名前のフォルダ・Workspace の行。
        assert!(!accepts_drop(
            "local:topic",
            &data("Tag/v1", entry(RefKind::Tag, "v1"))
        ));
        assert!(!accepts_drop(
            "local:topic",
            &data("Branches/#feature", sidebar::Item::Folder)
        ));
        assert!(!accepts_drop(
            "local:topic",
            &data("page/history", sidebar::Item::Page(sidebar::Page::History))
        ));
    }
}
