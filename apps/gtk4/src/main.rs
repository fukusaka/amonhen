//! Amon Hen の GTK4 の FE。Linux・BSD が本命で、GTK の動く Windows・macOS でも動く。
//!
//! `amonhen-gtk [<path>] [--snapshot <png>] [--edit-worktree <path>] [--measure-scroll [--scroll-rows <n>] | --measure-diff-scroll [--scroll-rows <n>] | --merge-editor <path> --measure-merge-scroll | --measure-select <n>] [--print-menus] [--scroll-to <row> | --select-rows <row,...> | --select-ref <name>] [--menu-ref <name> | --menu-row <row> [--menu-item <title>]] [--search <query> [--only-matching]] [--blame <path> | --file-history <path> | --activity <tab> | --settings <tab> | --merge-editor <path> [--accept ours|theirs|both|base]] [--reflog] [--apply-patch <path,...>] [--open-menu repository|primary] [--action <id>] [--print-file-menu <path>] [--perform <json>] [--stashes [--stash-button apply|pop|drop|branch]] [--working-copy [--select-path <path>] [--toggle-row <row>] [--layout list|tree|flat]] [--range-diff[=<ranges>] [--select-pair <n>] [--menu-pair <n>]] [--repositories | --quick-open <query>] [--tab <location>]...`

mod actions;
mod activity;
mod aiactions;
mod aisettings;
mod appmenu;
mod archive;
mod askpass;
mod assist;
mod avatars;
mod backdrop;
mod bookmarks;
mod branchswitcher;
mod bundle;
mod cipopover;
mod commitbrowser;
mod commitfiles;
mod commitmsg;
mod commitops;
mod commitpane;
mod configtable;
mod connecting;
mod density;
mod details;
mod diff;
mod difffind;
mod editor;
mod environment;
mod filepicker;
mod filepreview;
mod filetools;
mod github;
mod graph;
mod hangwatch;
mod history;
mod historydisplay;
mod historyedit;
mod icon;
mod imagediff;
mod markdownfind;
mod markdownview;
mod measure;
mod menu;
mod merge;
mod mergeseveral;
mod messagefind;
mod missingband;
mod patches;
mod preview;
mod programs;
mod quickopen;
mod rangediff;
mod reffacts;
mod reflog;
mod refmarks;
mod refops;
mod remotesheet;
mod repobrowser;
mod repoform;
mod repolist;
mod repopages;
mod repos;
mod reposettings;
mod restoresheet;
mod rewritedraw;
mod search;
mod settings;
mod shallow;
mod sheets;
mod sidebar;
mod signature;
mod sshhosts;
mod stashes;
mod statusbar;
mod submodulesheet;
mod subtreesheet;
mod tabs;
mod tagsign;
mod templates;
mod textfold;
mod theme;
mod themesettings;
mod titles;
mod toolbar;
mod whitespace;
mod workcopy;
mod worktrees;

use std::cell::{Cell, RefCell};
use std::path::{Path, PathBuf};
use std::rc::{Rc, Weak};
use std::sync::Arc;

use amonhen_backend_gix::GixBackend;
use amonhen_core::{PairMode, Repository, cache};
use amonhen_model::tr;
use gtk::prelude::*;
use gtk::{gio, glib, graphene};

use crate::actions::Actions;
use crate::details::Details;
use crate::history::HistoryView;
use crate::sidebar::{Page, Sidebar};
use crate::stashes::Stashes;
use crate::workcopy::WorkingCopy;

pub(crate) const APP_ID: &str = "io.github.fukusaka.amonhen";

#[derive(Clone, Default)]
struct Args {
    path: Option<PathBuf>,
    /// 同じ窓に、後ろのタブとして開いておく場所（確認用。`--tab` を重ねる。ほかの確認用の引数は最初のタブのもの）。
    tabs: Vec<PathBuf>,
    /// 見えている行がすべて読めたら、窓を PNG にして終わる。
    snapshot: Option<PathBuf>,
    /// 自動でスクロールして、1 フレームの時間を測って終わる。
    measure_scroll: bool,
    /// 出している差分を自動でスクロールして、1 フレームの時間と折り返しの作り直しの時間を測って終わる。
    measure_diff_scroll: bool,
    /// 開いたマージエディタ（`--merge-editor`）を自動でスクロールして、1 フレームの時間を測って終わる。
    measure_merge_scroll: bool,
    /// 見出しのメニューの中身を出して終わる（操作の表を作り直す前と後で比べる用）。
    print_menus: bool,
    /// History の行をこの数だけ順に選び、詳細と差分が出るまでの時間を測って終わる。
    measure_select: Option<usize>,
    /// `--measure-scroll` で 1 フレームにスクロールする行数。
    scroll_rows: Option<f64>,
    /// Working Copy を開いた状態で始める。
    working_copy: bool,
    /// このページを出して始める（つなぎ直したタブで、それまで出していたページ。`tabs::reopen`）。
    page: Option<Page>,
    /// Working Copy で選んでおくファイル。
    select_path: Option<String>,
    /// 最初に ref を読んだら、この名前の ref をサイドバーで選んだことにする（確認用）。
    select_ref: Option<String>,
    /// 確認用: サイドバーでこのブランチ・タグ（`,` 区切り）を選ぶ。
    select_refs: Option<String>,
    /// 最初に ref を読んだら、この名前の ref の右クリックのメニューを出す（確認用）。
    menu_ref: Option<String>,
    /// History でこれらの行を選んでおく（確認用。`1,3` のように）。
    select_rows: Vec<u32>,
    /// History をこの問い合わせで探しておく（確認用）。
    search: Option<String>,
    /// `--search` で、一致したコミットだけを出す（確認用）。
    only_matching: bool,
    /// このファイルの Blame・File History の窓を開いておく（確認用。`--snapshot` はその窓を撮る）。
    blame: Option<String>,
    /// Activity の窓をこのタブで開いておく（確認用）。
    activity: Option<String>,
    /// 設定の窓をこのタブで開いておく（確認用）。
    settings: Option<String>,
    /// リポジトリの設定の窓をこのページで開いておく（確認用）。
    repository_settings: Option<String>,
    /// このファイルのマージエディタを開いておく（確認用）。
    merge_editor: Option<String>,
    file_history: Option<String>,
    /// History のこの行の右クリックのメニューを開いておく（確認用）。
    menu_row: Option<u32>,
    /// `--menu-row`・`--reflog-row` のメニューを出す代わりに、この項目を選ぶ（確認用。下に開くメニューの中は
    /// `Reset main to 1a2b3c4d > Hard…` のように ` > ` でつなぐ）。
    menu_item: Option<String>,
    /// Reflog の画面を開いておく（確認用）。`--select-rows`・`--menu-row` は Reflog の行のこと。
    reflog: bool,
    /// 最初に status を読んだら、サイドバーの Conflicts を選ぶ（確認用）。
    conflicts: bool,
    /// つないでいる間のタブを、1.5 秒後に撮る（確認用。`--snapshot` と）。
    connecting: bool,
    /// 見出しのメニュー（`repository` か `primary`）を開いておく（確認用）。
    open_menu: Option<String>,
    /// 最初に History を出したら、この命令（JSON）を一度実行する（確認用）。
    perform: Option<String>,
    /// Working Copy のこのファイルの右クリックのメニューを、文字で書き出す（確認用）。
    print_file_menu: Option<String>,
    /// 最初に History を出したら、この窓のアクション（`win.<id>`）を一度実行する（確認用。`--snapshot` は
    /// 開いたシートを撮る）。`,` で区切れば順に（前のタブのアクションが効く）。
    action: Option<String>,
    /// Working Copy の一覧の見せ方（`list`・`tree`・`flat`。確認用）。
    layout: Option<String>,
    /// Working Copy の差分で、この行の印を一度クリックしたことにする（確認用）。
    toggle_row: Option<u32>,
    scroll_to: Option<u32>,
    /// 最初に ref を読んだら、Stashes の画面を開く（確認用）。
    stashes: bool,
    /// `--stashes` で、選んだ stash の帯のボタン（`apply`・`pop`・`drop`・`branch`）を一度押す（確認用。
    /// `--snapshot` は開いたシートを撮る）。
    stash_button: Option<usize>,
    /// Range Diff を開いておく（確認用）。`Some(None)` は今のブランチを書き換える前の版と、`Some(Some(範囲))` は
    /// その範囲（空白で区切る）で比べる。
    range_diff: Option<Option<String>>,
    /// Range Diff でこの組を選んでおく・この組の右クリックのメニューを出す（確認用）。
    select_pair: Option<u32>,
    menu_pair: Option<u32>,
    /// これらのパッチのファイル（`,` で区切る）を当てる前の確認を出す（確認用）。
    apply_patch: Vec<PathBuf>,
    /// History の編集モードをこのコミットから開いておく（確認用）。`edit_range` は範囲を HEAD から n 個にし（境目を
    /// 引いたのと同じ）、`edit_plan` は行ですること（新しい順に `pick,squash,drop` など）、`edit_move` は
    /// `from:above` で行を動かし、`edit_apply` なら Apply Changes を押す。
    edit_commits: Option<String>,
    edit_range: Option<usize>,
    edit_plan: Option<String>,
    edit_move: Option<(usize, usize)>,
    edit_apply: bool,
    /// History の `from` 行目のコミットを運んで落とす（確認用。`--edit-apply` で Apply Changes も）。`to` は `N`（`N`
    /// 行目の上）、`@N`（`N` 行目に重ねる）、`out`（窓の外）。
    drop_commit: Option<(u32, history::Dropped)>,
    /// サイドバーのこの行（ref・リモート・見出しの名前）の右クリックのメニューを出す（確認用。`--menu-item` で
    /// 項目を選ぶ）・右端の印の吹き出しを出す。
    sidebar_menu: Option<String>,
    sidebar_mark: Option<String>,
    /// サイドバーをこの語で絞り込んでおく（確認用）。
    filter_sidebar: Option<String>,
    /// リポジトリの代わりにリポジトリのページ（Repositories）のタブを出す（確認用。`--snapshot` はその窓を撮る）。
    repositories: bool,
    /// Quick Open を、この問い合わせを入れて出す（確認用。`--snapshot` はその窓を撮る）。
    quick_open: Option<String>,
    /// 最初に History を出したら、この worktree を書き込む先にする（確認用）。
    edit_worktree: Option<String>,
    /// GitHub の CI の状態を読んだら、History のこの行の CI の印を押したことにする（確認用）。
    ci_row: Option<u32>,
}

fn parse_args() -> Result<Args, String> {
    let mut args = Args::default();
    let mut it = std::env::args().skip(1);
    while let Some(a) = it.next() {
        match a.as_str() {
            "--snapshot" => args.snapshot = Some(it.next().ok_or("--snapshot <png>")?.into()),
            "--measure-scroll" => args.measure_scroll = true,
            "--measure-diff-scroll" => args.measure_diff_scroll = true,
            "--measure-merge-scroll" => args.measure_merge_scroll = true,
            "--print-menus" => args.print_menus = true,
            "--measure-select" => {
                let n = it.next().ok_or("--measure-select <n>")?;
                args.measure_select = Some(n.parse().map_err(|_| "--measure-select <n>")?);
            }
            "--scroll-rows" => {
                let rows = it.next().ok_or("--scroll-rows <n>")?;
                args.scroll_rows = Some(rows.parse().map_err(|_| "--scroll-rows <n>")?);
            }
            "--working-copy" => args.working_copy = true,
            "--stashes" => args.stashes = true,
            "--stash-button" => {
                let usage = "--stash-button apply|pop|drop|branch";
                let name = it.next().ok_or(usage)?;
                args.stash_button = Some(
                    ["apply", "pop", "drop", "branch"]
                        .iter()
                        .position(|b| *b == name)
                        .ok_or(usage)?,
                );
            }
            "--select-ref" => args.select_ref = Some(it.next().ok_or("--select-ref <name>")?),
            "--select-refs" => {
                args.select_refs = Some(it.next().ok_or("--select-refs <name,name,...>")?)
            }
            "--menu-ref" => args.menu_ref = Some(it.next().ok_or("--menu-ref <name>")?),
            "--sidebar-menu" => args.sidebar_menu = Some(it.next().ok_or("--sidebar-menu <name>")?),
            "--filter-sidebar" => {
                args.filter_sidebar = Some(it.next().ok_or("--filter-sidebar <words>")?)
            }
            "--sidebar-mark" => args.sidebar_mark = Some(it.next().ok_or("--sidebar-mark <name>")?),
            "--select-rows" => {
                let rows = it.next().ok_or("--select-rows <row,row,...>")?;
                args.select_rows = rows
                    .split(',')
                    .map(|r| r.trim().parse().map_err(|_| "--select-rows <row,row,...>"))
                    .collect::<Result<_, _>>()?;
            }
            "--only-matching" => args.only_matching = true,
            "--blame" => args.blame = Some(it.next().ok_or("--blame <path>")?),
            "--activity" => args.activity = Some(it.next().ok_or("--activity <tab>")?),
            "--settings" => args.settings = Some(it.next().ok_or("--settings <tab>")?),
            "--repository-settings" => {
                args.repository_settings = Some(it.next().ok_or("--repository-settings <page>")?)
            }
            "--merge-editor" => args.merge_editor = Some(it.next().ok_or("--merge-editor <path>")?),
            "--accept" => merge::accept_once(&it.next().ok_or("--accept ours|theirs|both|base")?),
            "--ai" => assist::set_auto(&it.next().ok_or("--ai <button,...>")?),
            "--ai-allow" => assist::allow_without_asking(),
            "--keys" => workcopy::press_keys_once(&it.next().ok_or("--keys <place:key,...>")?),
            "--find-diff" => commitfiles::find_once(&it.next().ok_or("--find-diff <text>")?),
            "--find-message" => messagefind::find_once(&it.next().ok_or("--find-message <text>")?),
            "--find-markdown" => {
                markdownfind::find_once(&it.next().ok_or("--find-markdown <text>")?)
            }
            "--signature-popover" => signature::popover_once(),
            "--diff-file-menu" => {
                let file = it.next().ok_or("--diff-file-menu <n>")?;
                commitfiles::file_menu_once(file.parse().map_err(|_| "--diff-file-menu <n>")?);
            }
            "--file-history" => args.file_history = Some(it.next().ok_or("--file-history <path>")?),
            "--search" => args.search = Some(it.next().ok_or("--search <query>")?),
            "--menu-row" => {
                let row = it.next().ok_or("--menu-row <row>")?;
                args.menu_row = Some(row.parse().map_err(|_| "--menu-row <row>")?);
            }
            "--reflog" => args.reflog = true,
            "--conflicts" => args.conflicts = true,
            "--connecting" => args.connecting = true,
            // 次に開くブランチの切り替えに、この問い合わせを入れておく（確認用。`--action switch-branch` と）。
            "--switch-enter" => branchswitcher::enter_once(),
            "--switch-query" => {
                appmenu::set_switcher_query(it.next().ok_or("--switch-query <text>")?)
            }
            // 操作を 1 つ実行しているふりをする（見出しの Activity が回る。確認用）。
            "--busy" => activity::begin(),
            "--repositories" => args.repositories = true,
            "--tab" => args.tabs.push(it.next().ok_or("--tab <location>")?.into()),
            "--quick-open" => args.quick_open = Some(it.next().ok_or("--quick-open <query>")?),
            "--edit-worktree" => {
                args.edit_worktree = Some(it.next().ok_or("--edit-worktree <path>")?)
            }
            "--ci-row" => {
                let row = it.next().ok_or("--ci-row <row>")?;
                args.ci_row = Some(row.parse().map_err(|_| "--ci-row <row>")?);
            }
            "--apply-patch" => {
                let paths = it.next().ok_or("--apply-patch <path,...>")?;
                args.apply_patch = paths.split(',').map(PathBuf::from).collect();
            }
            "--edit-commits" => {
                args.edit_commits = Some(it.next().ok_or("--edit-commits <commit>")?)
            }
            "--edit-plan" => args.edit_plan = Some(it.next().ok_or("--edit-plan <actions>")?),
            "--edit-range" => {
                args.edit_range = Some(
                    it.next()
                        .and_then(|n| n.parse().ok())
                        .ok_or("--edit-range <count>")?,
                )
            }
            "--edit-move" => {
                let spec = it.next().ok_or("--edit-move <from>:<above>")?;
                let (a, b) = spec.split_once(':').ok_or("--edit-move <from>:<above>")?;
                args.edit_move = Some((
                    a.parse().map_err(|_| "--edit-move <from>:<above>")?,
                    b.parse().map_err(|_| "--edit-move <from>:<above>")?,
                ));
            }
            "--edit-apply" => args.edit_apply = true,
            "--drop-commit" => {
                const USAGE: &str = "--drop-commit <from>:<to|@onto|out>";
                let spec = it.next().ok_or(USAGE)?;
                let (a, b) = spec.split_once(':').ok_or(USAGE)?;
                let at = match b {
                    "out" => history::Dropped::Outside,
                    _ => match b.strip_prefix('@') {
                        Some(n) => history::Dropped::Onto(n.parse().map_err(|_| USAGE)?),
                        None => history::Dropped::Above(b.parse().map_err(|_| USAGE)?),
                    },
                };
                args.drop_commit = Some((a.parse().map_err(|_| USAGE)?, at));
            }
            "--menu-item" => args.menu_item = Some(it.next().ok_or("--menu-item <title>")?),
            "--open-menu" => args.open_menu = Some(it.next().ok_or("--open-menu <name>")?),
            "--perform" => args.perform = Some(it.next().ok_or("--perform <json>")?),
            "--action" => args.action = Some(it.next().ok_or("--action <id>")?),
            "--print-file-menu" => {
                args.print_file_menu = Some(it.next().ok_or("--print-file-menu <path>")?)
            }
            "--layout" => args.layout = Some(it.next().ok_or("--layout list|tree|flat")?),
            "--toggle-row" => {
                let row = it.next().ok_or("--toggle-row <row>")?;
                args.toggle_row = Some(row.parse().map_err(|_| "--toggle-row <row>")?);
            }
            "--select-path" => {
                args.select_path = Some(it.next().ok_or("--select-path <path>")?);
            }
            "--scroll-to" => {
                let row = it.next().ok_or("--scroll-to <row>")?;
                args.scroll_to = Some(row.parse().map_err(|_| "--scroll-to <row>")?);
            }
            "--range-diff" => args.range_diff = Some(None),
            _ if a.starts_with("--range-diff=") => {
                args.range_diff = Some(Some(a["--range-diff=".len()..].to_owned()));
            }
            "--select-pair" => {
                let row = it.next().ok_or("--select-pair <n>")?;
                args.select_pair = Some(row.parse().map_err(|_| "--select-pair <n>")?);
            }
            "--menu-pair" => {
                let row = it.next().ok_or("--menu-pair <n>")?;
                args.menu_pair = Some(row.parse().map_err(|_| "--menu-pair <n>")?);
            }
            _ if a.starts_with('-') => return Err(tr!("Unknown option: {option}", option = a)),
            _ => args.path = Some(a.into()),
        }
    }
    Ok(args)
}

fn main() -> glib::ExitCode {
    // git・ssh が資格情報を尋ねてきた（`askpass` のスクリプトから呼ばれた）。
    let raw: Vec<String> = std::env::args().collect();
    if raw.get(1).map(String::as_str) == Some("--askpass") {
        std::process::exit(askpass::run(raw.get(2).map_or("", String::as_str)));
    }
    // 資格情報を尋ねる先を決める（git・daemon を動かす前に）。
    askpass::install();
    // Settings > Git > Environment Variables で足した名前を、git・ssh・共有の daemon に渡す。
    environment::apply_added_names();
    // SSH 先ごとの選択（Settings > SSH Hosts）を、裏の糸でリポジトリを開くときに読めるようにする。
    sshhosts::load();
    // Settings > Performance の fsmonitor を status に効かせる。
    settings::apply_fsmonitor();
    theme::apply_math_time_limit();
    theme::watch_settings();
    backdrop::connect_changed(tabs::apply_backdrops);
    // コアが作る文（エラーなど）の言語。Linux の慣習どおり LC_ALL・LC_MESSAGES・LANG から。
    amonhen_model::i18n::set_default(amonhen_model::i18n::Lang::from_env());
    let mut args = match parse_args() {
        Ok(args) => args,
        Err(e) => {
            eprintln!("{e}");
            return glib::ExitCode::FAILURE;
        }
    };
    // 確認用の起動（オプションを付けたもの: `--snapshot`・`--measure-scroll`・スクリプトで動かすものなど）は、
    // 動いているアプリとは別のプロセスで動かす。今のフォルダのリポジトリを開くのも、これらだけ。
    let scripted = raw.iter().skip(1).any(|a| a.starts_with('-'));
    if scripted
        && args.path.is_none()
        && let Ok(cwd) = std::env::current_dir()
        && repos::inside_repository(&cwd)
    {
        args.path = Some(cwd);
    }
    // ふだんの起動はアプリを 1 つだけにする（macOS 版と同じ）。2 つ目の起動（`amonhen open`・ファイルマネージャー・
    // もう一度の起動）は、渡された場所を動いているアプリに渡して終わる。
    let flags = if scripted {
        gio::ApplicationFlags::NON_UNIQUE
    } else {
        gio::ApplicationFlags::HANDLES_COMMAND_LINE
    };
    let app = gtk::Application::builder()
        .application_id(APP_ID)
        .flags(flags)
        .build();
    // 窓のアイコン（配るときに hicolor のテーマに置く。.desktop の Icon と同じ名前）。GTK を初期化した後に。
    app.connect_startup(|app| {
        // 一緒に配ったエンジンを置き、共有の daemon に使うエンジンを決める（動いているアプリのプロセスだけで）。
        prepare_engine();
        // 開発用: メインスレッドが止まった瞬間を記録する（`AMONHEN_HANG_LOG`）。
        hangwatch::start_if_requested();
        gtk::Window::set_default_icon_name(APP_ID);
        // libadwaita（タブの帯と、その見た目）。
        if let Err(e) = adw::init() {
            eprintln!("libadwaita を初期化できない: {e}");
        }
        // ショートカットと Quit は、リポジトリのページしかない起動でも効くように最初に。
        appmenu::install_app(app);
        // 窓を閉じて終えるときも、待っている下書きを書く。
        app.connect_shutdown(|_| {
            commitmsg::flush_all();
            preview::clean_up();
        });
        menu::install_css();
        // スキャンするフォルダを起動したときから見張る（macOS 版と同じ。確認用の起動では見張らない）。
        glib::idle_add_local_once(|| {
            if !tabs::is_check_run() {
                bookmarks::watch_scan_roots();
            }
        });
    });
    if scripted {
        app.connect_activate(move |app| launch(app, &args));
        // 引数は自分で読んだので、GTK には渡さない。
        return app.run_with_args::<&str>(&[]);
    }
    app.connect_command_line(|app, line| {
        let location = line
            .arguments()
            .get(1)
            .map(|a| outside_location(a, line.cwd().as_deref()));
        if line.is_remote() {
            open_from_outside(app, location);
        } else {
            launch(
                app,
                &Args {
                    path: location,
                    ..Args::default()
                },
            );
        }
        glib::ExitCode::SUCCESS
    });
    app.run_with_args(&raw)
}

/// 外から渡された場所: SSH 先・daemon 越しはそのまま、手元の相対パスは起動したフォルダから。
fn outside_location(arg: &std::ffi::OsStr, cwd: Option<&Path>) -> PathBuf {
    let path = PathBuf::from(arg);
    if amonhen_remote::location::is_remote(&arg.to_string_lossy()) || path.is_absolute() {
        return path;
    }
    cwd.map_or(path.clone(), |cwd| cwd.join(&path))
}

/// 動いているアプリに、ほかの起動から場所が渡された（macOS 版の `application(_:open:)`）: 前にある窓のタブで開く
/// （開いていれば前に出す）。場所がなければ（もう一度の起動）、前の窓を出し、窓がなければリポジトリのページを出す。
fn open_from_outside(app: &gtk::Application, location: Option<PathBuf>) {
    match location {
        Some(location) => tabs::open(app, repos::top_of(&location), tabs::Place::Tab),
        None => match tabs::front_window() {
            Some(host) => host.window.present(),
            None => {
                tabs::show_home(app, None);
            }
        },
    }
}

/// リポジトリを開く。`location` は手元のパス、`daemon:/path`（手元の共有の daemon。いなければ起動する）、
/// `ssh://[user@]host[:port]/path`（SSH 先の daemon。なければエンジンを送り込む）のどれか。History は CLI・アプリと
/// 同じ永続キャッシュに置く（手元の共有の daemon なら、daemon が用意したものを読む）。
fn open(location: &Path) -> Result<Repository, String> {
    let text = location.to_string_lossy();
    // Settings > Advanced で共有の daemon 越しに開くなら、SSH 先も `daemon:ssh://…` に（macOS 版と同じ）。
    if text.starts_with("ssh://") && settings::bool(settings::OPEN_THROUGH_DAEMON) {
        return open_remote(&format!("daemon:{text}")).map_err(|e| e.to_string());
    }
    if amonhen_remote::location::is_remote(&text) {
        return open_remote(&text).map_err(|e| e.to_string());
    }
    let path = location;
    // Settings > Advanced: 手元のリポジトリも共有の daemon 越しに開く。
    if settings::bool(settings::OPEN_THROUGH_DAEMON) {
        let path = amonhen_remote::local::canonical_path(&text).map_err(|e| e.to_string())?;
        return open_remote(&format!("daemon:{path}")).map_err(|e| e.to_string());
    }
    let backend = GixBackend::open(path).map_err(|e| e.to_string())?;
    let key = std::fs::canonicalize(path)
        .map_or_else(|_| path.display().to_string(), |p| p.display().to_string());
    Ok(match amonhen_remote::local::cache_dir() {
        Some(dir) => Repository::with_cache(backend, cache::path_for(&dir, &key)),
        None => Repository::new(backend),
    })
}

/// リポジトリの名前のボタンの文字とツールチップ。`worktree` は書き込む先の worktree（開いたものでなければ）。
fn repository_title(name: &str, worktree: Option<&str>) -> (String, String) {
    match worktree {
        Some(w) => (
            format!("{name} ✎ {w}"),
            tr!(
                "{name} — editing the worktree {worktree}. Click to switch repository",
                name = name,
                worktree = w
            ),
        ),
        None => (
            name.to_owned(),
            tr!("{name} — click to switch repository", name = name),
        ),
    }
}

/// daemon 越しに開く（macOS 版の `amonhen_repo_open_location` と同じ）。
fn open_remote(location: &str) -> amonhen_model::Result<Repository> {
    use amonhen_remote::ssh;
    let daemon = engine();
    // SSH 先ごとの選択（Settings > SSH Hosts のエンジンとログインシェル。macOS 版の `hostOptions`）は
    // `sshhosts::connecting` が読む。
    // エンジンを送るなら、先に利用者に聞く。
    let backend = sshhosts::connecting(location, |options| {
        let conn = if location.starts_with("ssh://") {
            // SSH 先が手元と同じ OS と CPU なら、手元のエンジンを送る。
            let daemons =
                ssh::Daemons::new(engines_dir(), Some((ssh::local_platform(), daemon.clone())));
            let program = std::env::var("AMONHEN_SSH").unwrap_or_else(|_| "ssh".into());
            ssh::connect(&program, &ssh::Target::parse(location)?, &daemons, options)?
        } else {
            // `daemon:ssh://…` なら、共有の daemon がエンジンを起動するときに SSH 先ごとの選択を使う。
            let path = amonhen_remote::location::local_path(location)?;
            amonhen_remote::local::connect_with(path, &daemon.to_string_lossy(), options)?
        };
        // 共有の daemon が開けなかった理由（承認が要る、も）は、最初の要求の答えで来る。
        amonhen_remote::RemoteBackend::connect(conn)
    })?;
    // SSH 先の History は手元にキャッシュする（つなぎ直したら新しいコミットだけを受け取る）。手元の共有の daemon
    // なら、daemon が用意したファイルを直接読むので持たない。
    let repo = match amonhen_remote::local::cache_dir() {
        Some(dir) if location.starts_with("ssh://") => {
            Repository::with_cache(backend, cache::path_for(&dir, location))
        }
        _ => Repository::new(backend),
    };
    // 署名を、手元の鍵と SSH 先の git と鍵のどちらで検証するか（Settings > SSH Hosts の「接続」）。
    sshhosts::apply_signature_check(&repo, location);
    Ok(repo)
}

/// SSH 先に送るエンジン（`amonhen-<os>-<arch>`）の置き場所: `AMONHEN_ENGINES`、なければ実行ファイルの隣の
/// `engines`（配るときに同梱する。macOS 版の Resources/engines と同じ）、開発中はチェックアウトの `dist/engine`
/// （macOS 版の `Engines.bundledDirectory` と同じ決め方）。
fn engines_dir() -> PathBuf {
    std::env::current_exe()
        .map(|exe| amonhen_remote::engines::bundled_dir(&exe))
        .unwrap_or_default()
}

/// 一緒に配った、この機械の OS と CPU のエンジン（`engines/amonhen-<os>-<arch>`。macOS 版の Contents/Helpers の
/// エンジン）。配った形でなければ（開発中）None。
fn bundled_engine() -> Option<PathBuf> {
    let exe = std::env::current_exe().ok()?.canonicalize().ok()?;
    let name = format!(
        "amonhen-{}{}",
        amonhen_remote::ssh::local_platform(),
        std::env::consts::EXE_SUFFIX
    );
    let engine = exe.parent()?.join("engines").join(name);
    engine.is_file().then_some(engine)
}

/// 起動時に `amonhen engine` が選んだエンジン。
static RESOLVED_ENGINE: std::sync::OnceLock<PathBuf> = std::sync::OnceLock::new();

/// 一緒に配ったエンジンを置き場所（`~/.local/share/amonhen`）に置き（`amonhen install`）、共有の daemon に使う
/// エンジンを決める（`amonhen engine`。置き場所の current が同じビルドならそれ）。起動時に裏で（macOS 版の
/// `Daemon.prepare`）。どの FE が先に起動しても同じ daemon になる。`AMONHEN_DAEMON` で差し替えているときと、
/// 開発中（同梱のエンジンがない）は何もしない。
fn prepare_engine() {
    if std::env::var_os("AMONHEN_DAEMON").is_some() {
        return;
    }
    let Some(helper) = bundled_engine() else {
        return;
    };
    std::thread::spawn(move || {
        let run = |args: &[&str]| {
            let out = amonhen_model::process::command(&helper)
                .args(args)
                .stdin(std::process::Stdio::null())
                .stderr(std::process::Stdio::null())
                .output()
                .ok()?;
            out.status
                .success()
                .then(|| String::from_utf8_lossy(&out.stdout).trim().to_owned())
        };
        let _ = run(&["install", "--quiet"]);
        if let Some(engine) = run(&["engine"]).filter(|e| !e.is_empty()) {
            let _ = RESOLVED_ENGINE.set(PathBuf::from(engine));
            // fsmonitor の hook も、選んだエンジンに。
            amonhen_backend_cli::set_fsmonitor_engine(fsmonitor_engine());
        }
    });
}

/// 共有の daemon として起動するエンジン（macOS 版の `Daemon.path`）: `AMONHEN_DAEMON`、起動時に `amonhen engine`
/// が選んだもの、一緒に配ったエンジン、開発中はチェックアウトの `target/release/amonhen`、置き場所の `current`
/// （`amonhen install` が置く）、PATH の `amonhen` の順。
fn engine() -> PathBuf {
    if let Some(path) = std::env::var_os("AMONHEN_DAEMON") {
        return PathBuf::from(path);
    }
    if let Some(engine) = RESOLVED_ENGINE.get() {
        return engine.clone();
    }
    if let Some(engine) = bundled_engine() {
        return engine;
    }
    if let Some(engine) = std::env::current_exe()
        .ok()
        .and_then(|exe| amonhen_remote::engines::development_engine(&exe))
    {
        return engine;
    }
    let data = std::env::var_os("XDG_DATA_HOME")
        .filter(|d| !d.is_empty())
        .map(PathBuf::from)
        .or_else(|| std::env::var_os("HOME").map(|h| PathBuf::from(h).join(".local/share")));
    if let Some(current) = data.map(|d| d.join("amonhen/current/amonhen"))
        && current.is_file()
    {
        return current;
    }
    PathBuf::from("amonhen")
}

/// Linux・BSD の fsmonitor で、Watchman に聞く hook として git に起動させるエンジン（共有の daemon と同じもの）。
/// 見つからなければ（PATH の `amonhen` しかないときも）None で、fsmonitor を使わない。
fn fsmonitor_engine() -> Option<PathBuf> {
    if cfg!(any(target_os = "macos", target_os = "windows")) {
        return None;
    }
    let engine = engine();
    (engine.is_absolute() && engine.is_file()).then_some(engine)
}

/// Repositories・Quick Open からリポジトリを開く（前の窓のタブか、新しい窓に）。
fn opener(app: &gtk::Application) -> repobrowser::Open {
    let app = app.clone();
    Rc::new(move |path, place| tabs::open(&app, path, place))
}

/// 起動したとき: 引数のリポジトリを開く。なければ前回の終わりに開いていた窓とタブを同じ並びで開き直し、それも
/// なければリポジトリのページを出す（macOS 版と同じ。確認用の起動だけは、今のフォルダのリポジトリを引数にする）。
fn launch(app: &gtk::Application, args: &Args) {
    // メニューの中身を出すだけ（窓を作らないので、そのまま終わる）。
    if args.print_menus {
        appmenu::print_menus(app);
        return;
    }
    let check = args.snapshot.is_some()
        || args.measure_scroll
        || args.measure_diff_scroll
        || args.measure_merge_scroll
        || args.measure_select.is_some();
    if check {
        tabs::set_check_run();
    }
    let window = if args.repositories {
        Some(
            tabs::show_home(app, None)
                .window
                .clone()
                .upcast::<gtk::Window>(),
        )
    } else if let Some(query) = &args.quick_open {
        let window = quickopen::show_with(None, opener(app), query);
        window.set_application(Some(app));
        Some(window)
    } else if args.path.is_none() {
        let restore = if check {
            Vec::new()
        } else {
            repos::restorable()
        };
        if restore.is_empty() {
            Some(
                tabs::show_home(app, None)
                    .window
                    .clone()
                    .upcast::<gtk::Window>(),
            )
        } else {
            tabs::restore(app, restore);
            None
        }
    } else {
        // 場所を渡して起動しても、前回の窓とタブを開き直してから、そのタブを足す（macOS 版と同じ。開き直さないと、
        // 前回の並びをこの 1 つで上書きしてしまう）。
        // 確認用のフラグつきの起動は、そのタブだけ。
        let restore = if check || std::env::args().skip(1).any(|a| a.starts_with("--")) {
            Vec::new()
        } else {
            repos::restorable()
        };
        match args.path.clone() {
            Some(location) if !restore.is_empty() => {
                tabs::restore(app, restore);
                tabs::open(app, repos::top_of(&location), tabs::Place::Tab);
            }
            _ => build_window(app, args.clone()),
        }
        None
    };
    // 確認用: リポジトリのページで、窓のアクションを（`--action`）。
    if args.repositories
        && let Some(id) = args.action.clone()
    {
        glib::timeout_add_local_once(std::time::Duration::from_millis(100), move || {
            if let Some(tab) = tabs::front_window().and_then(|h| h.current()) {
                let _ = WidgetExt::activate_action(&tab.root, &format!("win.{id}"), None);
            }
        });
    }
    if args.repositories
        && let Some(row) = args.menu_row
    {
        let item = args.menu_item.clone();
        glib::timeout_add_local_once(std::time::Duration::from_millis(500), move || {
            repobrowser::debug_menu(row, item)
        });
    }
    if let (Some(window), Some(png)) = (window, args.snapshot.clone()) {
        repobrowser::snapshot_when_ready(&window, png);
    }
}

/// 窓を作り、`args` のリポジトリを開いたタブ（と `--tab` のタブ）を置く。
fn build_window(app: &gtk::Application, args: Args) {
    let host = tabs::RepoWindow::new(app);
    let extra = args.tabs.clone();
    build_tab(app, &host, args, true, None);
    for location in extra {
        tabs::add_background(app, &host, location);
    }
    host.window.present();
}

/// `host` の窓に、リポジトリを開いたタブを足す（`position` がなければ前のタブの右。`select` なら前に出す）。
fn build_tab(
    app: &gtk::Application,
    host: &Rc<tabs::RepoWindow>,
    args: Args,
    select: bool,
    position: Option<u32>,
) -> Rc<tabs::Tab> {
    let mut args = args;
    let mut path = args
        .path
        .clone()
        .unwrap_or_else(|| std::env::current_dir().unwrap_or_default());
    // リポジトリの中のフォルダーは、その一番上として開く（覚えるのも一番上）。
    path = repos::top_of(&path);
    args.path = Some(path.clone());
    // 追加した worktree のフォルダーは、メインのリポジトリを開いて、その worktree を書き込む先にする（別の
    // リポジトリにしない。macOS 版と同じく docs/ux.md の「Worktrees」）。
    if args.edit_worktree.is_none()
        && let Some(main) = repos::main_of_worktree(&path)
    {
        args.edit_worktree = Some(path.to_string_lossy().into_owned());
        path = main;
        args.path = Some(path.clone());
    }
    // 共有の daemon 越しに開く設定なら、場所を `daemon:` の形に（タブの場所・名前・記録もこの形。macOS 版と同じ）。
    path = repos::through_daemon(&path);
    args.path = Some(path.clone());
    // 窓の名前: Repositories で付けた名前（Rename…）があればそれ、なければリポジトリのフォルダーの名前（daemon・
    // SSH 越しなら、場所の最後の部分と接続先。macOS 版の `displayName`）。
    let text = path.to_string_lossy().into_owned();
    let renamed = bookmarks::bookmark(&text)
        .and_then(|b| b.name)
        .filter(|n| !n.is_empty());
    let name = if let Some(renamed) = renamed {
        renamed
    } else if amonhen_remote::location::is_remote(&text) {
        // 場所の最後の部分と接続先（`daemon:` は「· daemon」を添える。macOS 版の `displayName`）。
        bookmarks::display_name(&text)
    } else {
        // フォルダーがなければ（開けないタブ）、パスの最後の部分。
        std::fs::canonicalize(&path)
            .unwrap_or_else(|_| path.clone())
            .file_name()
            .map_or_else(|| text.clone(), |n| n.to_string_lossy().into_owned())
    };

    let title = gtk::Label::new(Some(&name));
    title.add_css_class("title");
    let subtitle = gtk::Label::new(None);
    subtitle.add_css_class("subtitle");
    subtitle.set_visible(false);
    let titles = gtk::Box::new(gtk::Orientation::Vertical, 0);
    titles.set_valign(gtk::Align::Center);
    titles.append(&title);
    titles.append(&subtitle);
    // ツールバーのブランチのボタンを出し入れしたら、名前の下のブランチ名を合わせる（読んだ後だけ出す）。
    {
        let weak = subtitle.downgrade();
        settings::connect_changed_while(&subtitle, move |key| {
            if key == toolbar::ITEMS_KEY
                && let Some(subtitle) = weak.upgrade()
            {
                subtitle.set_visible(!subtitle.text().is_empty() && !toolbar::shows("branch"));
            }
        });
    }
    // 裏で読んでいる詳細と差分の数（`--snapshot` はなくなるまで待つ）。
    let pending = Rc::new(Cell::new(0u32));
    // タブの場所は開いた形（覚える・戻す形。同じリポジトリか比べるときは `repos::normalize` で）。
    let tab = tabs::Tab::new(
        &name,
        &repos::standardize(&path).to_string_lossy(),
        pending.clone(),
    );
    let header = tab.header.clone();
    // リポジトリ名: 押すとリポジトリの一覧を出し、選んだものにこのタブを切り替える。
    let repository_name = {
        let (t, a) = (Rc::downgrade(&tab), app.clone());
        let open: repobrowser::Open = Rc::new(move |location, place| match (place, t.upgrade()) {
            (tabs::Place::Tab, Some(tab)) => tabs::switch(&tab, location),
            _ => tabs::open(&a, location, place),
        });
        let (t, a) = (Rc::downgrade(&tab), app.clone());
        let show_all: Rc<dyn Fn()> = Rc::new(move || {
            let host = t
                .upgrade()
                .and_then(|t| t.window())
                .and_then(|w| tabs::host_of(&w));
            tabs::show_home(&a, host);
        });
        let a = app.clone();
        let beside: repobrowser::Open =
            Rc::new(move |location, place| tabs::open(&a, location, place));
        repolist::button(&titles, &name, open, beside, show_all)
    };
    header.set_title_widget(Some(&repository_name));
    // タブのある窓（タブは窓を移れるので、使うときに辿る）。
    let win_of = {
        let t = Rc::downgrade(&tab);
        move || t.upgrade().and_then(|t| t.window())
    };

    let view = HistoryView::default();
    let scrolled = gtk::ScrolledWindow::builder()
        .child(&view)
        .hscrollbar_policy(gtk::PolicyType::Never)
        .vexpand(true)
        .build();
    // 手元で初めて読むときは何も出さない。daemon・SSH 越しのときだけ、受け取った量を出す（macOS 版と同じ）。
    let status = gtk::Label::new(None);
    status.add_css_class("dim-label");
    status.set_visible(false);
    // daemon・SSH 越しに初めて読むときは、受け取った量と回る印を添える（印が上、量がその下。macOS 版と同じ）。
    let spinner = gtk::Spinner::new();
    spinner.set_visible(false);
    let loading = gtk::Box::new(gtk::Orientation::Vertical, 6);
    loading.set_halign(gtk::Align::Center);
    loading.set_valign(gtk::Align::Center);
    loading.append(&spinner);
    loading.append(&status);
    // 右端に密度の帯（コミットの頻度とブランチの活動量。押すとそこへ飛ぶ。macOS 版と同じ）。
    let table = gtk::Box::new(gtk::Orientation::Horizontal, 0);
    scrolled.set_hexpand(true);
    table.append(&scrolled);
    let strip = density::strip(&view);
    // 右の仕切り（Paned）のつかむ所は線の両側 6 px まで広がり、帯の上の押す・ドラッグを先に取ってしまう。帯を
    // その外に置く（帯の 8 px がそのまま押せる）。
    strip.set_margin_end(6);
    table.append(&strip);
    let overlay = gtk::Overlay::new();
    overlay.set_child(Some(&table));
    overlay.add_overlay(&loading);
    // History の検索の欄（History の上に出す）。
    let search = Rc::new(search::Search::new(&view));
    let history_column = gtk::Box::new(gtk::Orientation::Vertical, 0);
    let (history_bar, display_button) = historydisplay::bar(&tab.group);
    menu::buttons_keep_focus(&history_bar);
    history_column.append(&history_bar);
    history_column.append(&search.bar);
    history_column.append(&historydisplay::header(&view));
    history_column.append(&overlay);

    // 右の列: 選んだコミットの詳細と差分。
    let details = Rc::new(Details::new());
    details.set_location(&text);
    details.show_style_switch();
    // 上の帯と差分（macOS 版の詳細の下の部分）。
    let commit_diff = {
        let v = view.downgrade();
        Rc::new(commitfiles::CommitDiff::new(
            pending.clone(),
            Rc::new(move || v.upgrade().and_then(|v| v.current()).map(|(r, _)| r)),
        ))
    };
    let diff = commit_diff.diff().clone();
    let right = gtk::Paned::new(gtk::Orientation::Vertical);
    right.set_start_child(Some(&details.root));
    right.set_end_child(Some(&commit_diff.root));
    right.set_resize_start_child(false);
    right.set_position(170);
    keep_details_divider(&right);
    let columns = gtk::Paned::new(gtk::Orientation::Horizontal);
    columns.set_start_child(Some(&history_column));
    columns.set_end_child(Some(&right));
    columns.set_position(560);
    // 一覧は 280、詳細は 420 より狭くしない（macOS 版の minimumThickness。詳細の見出しのボタンが切れない）。窓の
    // 大きさを変えたときは一覧の幅を保ち、詳細の側を伸び縮みさせる（macOS 版の holdingPriority）。
    history_column.set_size_request(280, -1);
    right.set_size_request(420, -1);
    columns.set_shrink_start_child(false);
    columns.set_shrink_end_child(false);
    columns.set_resize_start_child(false);
    // History で選び直したら呼ぶ（メニューの項目を使えるか。操作のアクションを作ってから入れる）。
    let selection_changed: Hook = Rc::default();
    connect_selection(
        &view,
        &details,
        &commit_diff,
        &right,
        &pending,
        selection_changed.clone(),
    );
    // 詳細の作者・コミッターの名前を押す: History をその人のコミットで探す（macOS 版と同じ）。
    let (s, p) = (search.clone(), pending.clone());
    details.connect_person(move |name| {
        s.search(
            &format!("author:\"{}\"", name.replace('"', "")),
            false,
            p.clone(),
        );
    });
    // History の検索の語を、詳細の件名・本文で強調する（macOS 版と同じ）。
    let d = Rc::downgrade(&details);
    search.connect_query(move |query| {
        if let Some(d) = d.upgrade() {
            d.set_search(query);
        }
    });
    // AI の翻訳・解説（詳細の右上）。
    let current_repo: aiactions::CurrentRepo = {
        let v = view.downgrade();
        Rc::new(move || v.upgrade().and_then(|v| v.current()).map(|(r, _)| r))
    };
    // 帯の表示の設定: 詳細の見せ方・詳細を広げる・AI（macOS 版と同じ）。
    let ai = aiactions::details(&details, &diff, current_repo.clone());
    let d = Rc::downgrade(&details);
    commit_diff.connect_view_options(move || {
        let styles = d.upgrade().map(|d| d.style_items()).unwrap_or_default();
        (styles, ai())
    });
    details.tools.append(&commit_diff.expand_button());
    aiactions::connect_history_explain(&diff, &details, current_repo.clone());
    aiactions::auto_history_hunk(&diff, &details, current_repo);
    // 並び順・折りたたみ（View の History の表示）に合わせて History を作る。
    let shaper = historydisplay::Shaper::new(&view, search.clone(), pending.clone());

    // History と Working Copy は、サイドバーで行き来する。
    let working = Rc::new(WorkingCopy::new(pending.clone()));
    // マージエディタの Result を保存していなければ、タブ・窓を閉じる前と終える前に確かめる（macOS 版と同じ）。
    let w = Rc::downgrade(&working);
    tab.connect_unsaved(move || w.upgrade().is_some_and(|w| w.has_unsaved_merge_edits()));
    if let Some(path) = &args.select_path {
        working.select_path(path);
    }
    if let Some(row) = args.toggle_row {
        working.toggle_row_once(row);
    }
    if let Some(layout) = &args.layout {
        working.set_layout(layout);
    }
    let pages = gtk::Stack::new();
    pages.set_transition_type(gtk::StackTransitionType::None);
    pages.add_named(&columns, Some("history"));
    pages.add_named(&working.root, Some("working"));
    // Stashes の画面（stash の一覧と、選んだ stash の中身）。
    let stashes = Rc::new(Stashes::new(pending.clone()));
    pages.add_named(&stashes.root, Some("stashes"));
    // Range Diff（開いている間だけサイドバーに出す）。
    let range_diff = rangediff::RangeDiff::new(&view, pending.clone());
    // 署名の吹き出しの「検証した場所」は、Stashes・Range Diff の詳細も History と同じ（macOS 版と同じ）。
    stashes.set_location(&text);
    range_diff.set_location(&text);
    pages.add_named(&range_diff.root, Some(rangediff::PAGE));
    let sidebar = Rc::new(Sidebar::new());
    sidebar.set_location(&text);
    // コアと画面が覚えていた署名の検証の結果を捨て、見えているものを検証し直す（macOS 版の
    // `verifySignaturesAgain`）。検証の設定を変えたときと、Verify Signatures Again で。
    let reverify_signatures: Rc<dyn Fn()> = {
        let (v, d, s) = (
            view.downgrade(),
            Rc::downgrade(&details),
            Rc::downgrade(&sidebar),
        );
        Rc::new(move || {
            let (Some(view), Some(details), Some(sidebar)) =
                (v.upgrade(), d.upgrade(), s.upgrade())
            else {
                return;
            };
            let Some((repo, _)) = view.current() else {
                return;
            };
            repo.forget_signatures();
            view.forget_signatures();
            sidebar.forget_signatures();
            // 詳細の署名は、時間のかかる分を読み直して出し直す。
            let Some(oid) = details.oid() else { return };
            let Some(id) = amonhen_model::Oid::from_hex(&oid) else {
                return;
            };
            glib::spawn_future_local(async move {
                let extras = gio::spawn_blocking(move || repo.commit_extras(&id)).await;
                if let Ok(Ok(extras)) = extras
                    && details.oid().as_deref() == Some(oid.as_str())
                {
                    details.show_extras(&extras);
                }
            });
        })
    };
    // 署名を検証する側（Settings > SSH Hosts）か、検証の設定（`gpg.*`）が変わった: 検証し直す（macOS 版の
    // `signatureCheckChanged`）。
    {
        let (v, d, s, location) = (
            view.downgrade(),
            Rc::downgrade(&details),
            Rc::downgrade(&sidebar),
            text.clone(),
        );
        let (st, rd) = (Rc::downgrade(&stashes), Rc::downgrade(&range_diff));
        let reverify = reverify_signatures.clone();
        // History の表がある間だけ見る（閉じたタブの分を残さない）。
        settings::connect_changed_while(&view, move |key| {
            if key != sshhosts::SIGNATURE_BY_HOST && key != settings::SIGNATURE_CONFIG {
                return;
            }
            let (v, d, s, location) = (v.clone(), d.clone(), s.clone(), location.clone());
            let (st, rd, reverify) = (st.clone(), rd.clone(), reverify.clone());
            // 写し（`sshhosts::load`）は設定を書いた後に作り直すので、それを待つ。
            glib::idle_add_local_once(move || {
                let (Some(view), Some(details), Some(sidebar)) =
                    (v.upgrade(), d.upgrade(), s.upgrade())
                else {
                    return;
                };
                let Some((repo, _)) = view.current() else {
                    return;
                };
                sshhosts::apply_signature_check(&repo, &location);
                details.set_location(&location);
                if let Some(stashes) = st.upgrade() {
                    stashes.set_location(&location);
                }
                if let Some(range_diff) = rd.upgrade() {
                    range_diff.set_location(&location);
                }
                // タグの署名の吹き出しの「Checked on」も（macOS 版の `updateSignaturePlace`）。
                sidebar.set_location(&location);
                // 設定はほかのリポジトリや Settings > Git・SSH Hosts で書いたかもしれない（コアが捨てるのは書いた
                // リポジトリの分だけ）ので、このリポジトリのコアの分もここで捨てる。
                reverify();
            });
        });
    }
    let range_diff_opener = rangediff::Opener::new(&range_diff, &pages, &sidebar);
    let o = range_diff_opener.clone();
    range_diff.connect_close(move || o.close());
    // リポジトリの worktree（サイドバーの Working Copy の下に、変更の数と並べる）。
    let worktrees = worktrees::Worktrees::new(&text, pending.clone());
    let (weak_sidebar, w) = (Rc::downgrade(&sidebar), Rc::downgrade(&worktrees));
    let t = Rc::downgrade(&tab);
    working.connect_count(move |count| {
        // Working Copy の行には数を出さない（macOS 版と同じ。数は worktree の行だけ）。
        if let Some(sidebar) = weak_sidebar.upgrade() {
            // submodule の中の変更は ref を変えないので、ここで読み直す（submodule がなければ読まない）。
            sidebar.reload_submodules();
        }
        // タブの名前の ●。
        if let Some(tab) = t.upgrade() {
            tab.set_changes(count as u32);
        }
        if let Some(worktrees) = w.upgrade() {
            worktrees.set_editing_count(count);
        }
    });
    for list in [true, false] {
        let (s, w, v) = (
            Rc::downgrade(&sidebar),
            Rc::downgrade(&worktrees),
            view.downgrade(),
        );
        let show = move || {
            let (Some(sidebar), Some(worktrees), Some(view)) =
                (s.upgrade(), w.upgrade(), v.upgrade())
            else {
                return;
            };
            sidebar.set_worktrees(worktrees.view());
            // History に各 worktree の HEAD の札と、追加した worktree が checkout しているブランチの緑。
            let elsewhere = worktrees
                .branches_elsewhere()
                .into_iter()
                .filter(|(_, w)| !w.main)
                .map(|(b, _)| b)
                .collect();
            view.set_worktrees(worktrees.heads(), elsewhere);
        };
        if list {
            worktrees.connect_list(show);
        } else {
            worktrees.connect_counts(show);
        }
    }
    // 最後に届いた status（Conflicts を選んだら、そこから最初のコンフリクトのファイルを選ぶ）。
    let last_status: Rc<std::cell::RefCell<Option<Arc<amonhen_core::StatusSnapshot>>>> =
        Rc::default();
    let open_conflict: Rc<dyn Fn()> = {
        let (w, l) = (Rc::downgrade(&working), last_status.clone());
        Rc::new(move || {
            let (Some(working), Some(status)) = (w.upgrade(), l.borrow().clone()) else {
                return;
            };
            let first = status
                .status
                .entries
                .iter()
                .filter(|e| e.kind == amonhen_model::StatusKind::Unmerged)
                .map(|e| e.path.clone())
                .min();
            if let Some(path) = first {
                // 同じ中身を別のスナップショットとして渡し直すと、選んだファイルを選び直す。
                working.select_path(&path);
                working.show(Arc::new(amonhen_core::StatusSnapshot {
                    generation: status.generation,
                    status: status.status.clone(),
                }));
            }
        })
    };
    connect_sidebar(&sidebar, &pages, &view, &worktrees, open_conflict, &shaper);
    historydisplay::connect_select_many(&shaper, &sidebar, &pages);
    history_bar.prepend(&shaper.scope_bar);
    if let Some(words) = &args.filter_sidebar {
        sidebar.filter(words);
    }
    sidebar.debug_once(
        args.sidebar_menu.clone(),
        args.sidebar_mark.clone(),
        args.menu_item.clone(),
        pending.clone(),
    );
    if args.working_copy || args.page == Some(Page::WorkingCopy) {
        pages.set_visible_child_name("working");
        sidebar.select_page(Page::WorkingCopy);
    }
    // 右側（ページ）の下のステータスバー（途中の操作・失敗・終わった操作の一言）。サイドバーの下には伸ばさない
    // （macOS 版と同じ）。
    let statusbar = statusbar::StatusBar::new();
    let right_side = gtk::Box::new(gtk::Orientation::Vertical, 0);
    // 窓の背景の型で、読む面として塗る・塗らない（`backdrop.rs`）。
    right_side.add_css_class("amonhen-pages");
    sidebar.root.add_css_class("amonhen-sidebar");
    pages.set_vexpand(true);
    right_side.append(&pages);
    right_side.append(&statusbar.root);
    let body = gtk::Paned::new(gtk::Orientation::Horizontal);
    body.set_start_child(Some(&sidebar.root));
    body.set_end_child(Some(&right_side));
    body.set_resize_start_child(false);
    body.set_shrink_start_child(false);
    body.set_position(240);
    body.set_vexpand(true);
    // サイドバーの上の見出しにボタンが乗るので、macOS 版と同じく 240 より狭くしない。
    sidebar.root.set_width_request(240);
    // 窓の上の段を、このサイドバーの幅で分ける（`tabs.rs`）。仕切りの位置ではなく、サイドバーに割り当てた幅を
    // 見る（仕切りを最小の幅より狭い所までドラッグすると、位置だけが小さくなる）。高さのない描く部品を置き、その幅が
    // 変わったら知らせを受ける。
    let width_probe = gtk::DrawingArea::new();
    width_probe.set_content_height(0);
    width_probe.set_can_target(false);
    sidebar.root.append(&width_probe);
    tab.sidebar
        .replace(Some((sidebar.root.clone().upcast(), width_probe)));
    // daemon 越し・SSH 先は、つながるまで「つないでいます」を出す（開けなかったら、エラーと Try Again）。
    let content = gtk::Stack::new();
    content.set_vexpand(true);
    content.add_named(&body, Some("repository"));
    let connecting = {
        let (t, location, page) = (Rc::downgrade(&tab), path.clone(), args.page);
        let t2 = t.clone();
        Rc::new(connecting::Connecting::new(
            &text,
            &name,
            move || {
                if let Some(tab) = t.upgrade() {
                    tabs::close_tab(&tab);
                }
            },
            move || {
                if let Some(tab) = t2.upgrade() {
                    tabs::retry(&tab, location.clone(), page);
                }
            },
        ))
    };
    content.add_named(&connecting.root, Some("connecting"));
    if amonhen_remote::location::is_remote(&text) {
        connecting.show_connecting();
        content.set_visible_child_name("connecting");
    } else {
        content.set_visible_child_name("repository");
    }
    tab.root.append(&content);
    if args.connecting
        && let Some(png) = args.snapshot.clone()
    {
        let w = win_of.clone();
        glib::timeout_add_local_once(std::time::Duration::from_millis(1500), move || {
            if let Some(window) = w() {
                match snapshot(window.upcast_ref(), &png) {
                    Ok(()) => eprintln!("{}", png.display()),
                    Err(e) => eprintln!("撮れない: {e}"),
                }
                window.close();
            }
        });
    }
    // 最初の status が届くまでは、撮るのを待つ。
    pending.set(pending.get() + 1);
    let mut waiting_status = true;
    let mut select_ref = args.select_ref.clone();
    let mut select_refs = args.select_refs.clone();
    let mut menu_ref = args.menu_ref.clone();
    let mut perform = args.perform.clone();
    if perform.is_some() {
        pending.set(pending.get() + 1);
    }
    if select_ref.is_some() {
        pending.set(pending.get() + 1);
    }
    let mut open_stashes = args.stashes || args.page == Some(Page::Stashes);
    if open_stashes {
        pending.set(pending.get() + 1);
    }
    let mut open_settings = args.page == Some(Page::Settings);

    historydisplay::install_actions(&tab.group);
    // merge の取り込んだ側を、すべてたたむ・すべて表示する（タブの History に）。
    for (name, folded) in [("fold-all-merges", true), ("show-all-merges", false)] {
        let action = gio::SimpleAction::new(name, None);
        let sh = shaper.clone();
        action.connect_activate(move |_, _| sh.set_all_merges(folded));
        tab.group.add_action(&action);
    }
    // 「+N」を押した・←/→ を押したら、その merge を開く・たたむ。
    let (sh, v) = (shaper.clone(), view.downgrade());
    view.connect_fold(move |id, open| {
        let Some(history) = v.upgrade().and_then(|v| v.current()).map(|(_, h)| h) else {
            return false;
        };
        sh.fold_merge(&history, id, open)
    });
    tabs::add(host, &tab, select, position);
    worktrees.install_timer(&tab);
    if select {
        view.grab_focus();
    }

    let (tx, rx) = async_channel::unbounded::<Event>();
    // 操作は裏で実行し、終わったら History・ref・status を読み直す（ファイルの変化の知らせも来るが、
    // 待たずに出す）。
    let actions = Actions::new(&tab.root, &tab.group);
    // Reflog の画面（後で作る。書き込む先を変えたらその worktree の HEAD の reflog にする）。
    let reflog_slot: Rc<std::cell::RefCell<Option<Rc<reflog::ReflogView>>>> = Rc::default();
    // パッチのファイルを窓に落としたら当てる。
    patches::install_drop(&tab.root, &actions);
    working.set_actions(actions.clone());
    stashes.set_actions(actions.clone());
    // 出している画面と History で選んだコミットで、Commit・Stage All・Save as Patch… を使えるか決める。
    let page_facts: Rc<dyn Fn()> = {
        let (a, p, v) = (Rc::downgrade(&actions), pages.downgrade(), view.downgrade());
        Rc::new(move || {
            let (Some(actions), Some(pages), Some(view)) = (a.upgrade(), p.upgrade(), v.upgrade())
            else {
                return;
            };
            let working = pages.visible_child_name().as_deref() == Some("working");
            let patch = appmenu::patch_commits(&pages, &view).is_some();
            actions.update_facts(|f| {
                f.working_copy = working;
                f.patch = patch;
            });
        })
    };
    let f = page_facts.clone();
    pages.connect_visible_child_name_notify(move |_| f());
    selection_changed.replace(Some(page_facts.clone()));
    page_facts();
    let reload_tx = tx.clone();
    let weak_view = view.downgrade();
    let w = Rc::downgrade(&worktrees);
    let reload: Rc<dyn Fn()> = Rc::new(move || {
        let Some((repo, _)) = weak_view.upgrade().and_then(|v| v.current()) else {
            return;
        };
        // status は書き込む先の worktree のもの。
        let editing = w
            .upgrade()
            .and_then(|w| w.editing_repo())
            .unwrap_or_else(|| repo.clone());
        let tx = reload_tx.clone();
        std::thread::spawn(move || {
            reload_history(&repo, &tx, false);
            reload_status(&editing, &tx);
        });
    });
    let r = reload.clone();
    actions.connect_change(move || r());
    // shallow clone の History の最後の行の下の帯。取り足す操作は、Fetch と同じく窓の操作で（進み具合はツールバーと
    // Activity、失敗はステータスバー。macOS 版と同じ）。
    {
        let a = Rc::downgrade(&actions);
        let fetch: shallow::Fetch = Rc::new(move |command, done| match a.upgrade() {
            Some(actions) => actions.perform_with(vec![command], move |_| done()),
            None => done(),
        });
        let v = view.downgrade();
        let band = shallow::band(
            fetch,
            Rc::new(move || v.upgrade().and_then(|v| v.oldest_boundary_time())),
        );
        view.set_footer(Some(band.upcast_ref()));
    }
    // 書き込む先にする worktree を開けなかった: ステータスバーの失敗の帯に（macOS 版の showFailure）。
    let a = Rc::downgrade(&actions);
    worktrees.connect_open_failure(move |heading, message| {
        let Some(actions) = a.upgrade() else { return };
        glib::spawn_future_local(async move {
            actions
                .fail(crate::statusbar::Failure {
                    message,
                    kind: None,
                    path: None,
                    command: None,
                    heading: Some(heading),
                })
                .await;
        });
    });
    // 書き込む先にした worktree の見張りの知らせ（裏のスレッドから）。
    let note_tx = tx.clone();
    worktrees.set_notify(Arc::new(move |note| {
        let _ = note_tx.send_blocking(match note {
            worktrees::Note::Status(repo, snapshot) => Event::Status(repo, snapshot),
            worktrees::Note::Refs => Event::Reload,
        });
    }));
    // リポジトリの形（書き込む先の worktree の。sparse checkout は worktree ごと）を読み、サイドバーの印などに渡す
    // （macOS 版の `loadForm`。shallow の境界は fetch で、partial clone と sparse checkout は設定で変わるので、
    // History を読み直すたびと、書き込む先を変えたとき）。
    let load_form: Rc<dyn Fn()> = {
        let (sb, a, wc, cd, se) = (
            sidebar.clone(),
            Rc::downgrade(&actions),
            working.clone(),
            commit_diff.clone(),
            search.clone(),
        );
        let generation = Rc::new(Cell::new(0u64));
        Rc::new(move || {
            let Some(repo) = a.upgrade().and_then(|a| a.repo()) else {
                return;
            };
            let request = generation.get() + 1;
            generation.set(request);
            let (sb, wc, cd, se, generation) = (
                sb.clone(),
                wc.clone(),
                cd.clone(),
                se.clone(),
                generation.clone(),
            );
            glib::spawn_future_local(async move {
                let Some(form) = repoform::load(&repo).await else {
                    return;
                };
                if generation.get() == request {
                    se.set_partial(form.partial.is_some());
                    sb.set_repository_form(&form);
                    wc.set_sparse(form.sparse.as_ref());
                    cd.set_sparse(form.sparse.clone());
                    cd.set_partial(form.partial.is_some());
                }
            });
        })
    };
    // 書き込む先を変えた: Working Copy・操作・Reflog をその worktree に向ける。
    let lf = load_form.clone();
    let (wc, st, rf, a, edit_tx) = (
        working.clone(),
        stashes.clone(),
        reflog_slot.clone(),
        actions.clone(),
        tx.clone(),
    );
    let rd = Rc::downgrade(&range_diff);
    let pg = pages.downgrade();
    worktrees.connect_edit(move |repo| {
        wc.set_repo(repo.clone());
        st.set_repo(repo.clone());
        if let Some(rd) = rd.upgrade() {
            rd.set_tools_repo(repo.clone());
        }
        a.set_repo(repo.clone());
        if let Some(reflog) = rf.borrow().as_ref() {
            reflog.set_repo(repo.clone());
            reflog.reload();
        }
        a.refresh_undo();
        lf();
        // 設定のページを出していれば、すぐその worktree のものに作り直す（同じページのまま。macOS 版と同じ）。
        // サイドバーのメニューから替えたときは、そのメニューを行から外し終えてから（`menu::popup` の外す処理は
        // ふつうの idle なので、それより後の LOW で。先にサイドバーを作り直すと、メニューが付いたままの行が消えて落ちる）。
        if let Some(pages) = pg.upgrade()
            && pages.visible_child_name().as_deref() == Some("settings")
        {
            glib::idle_add_local_full(glib::Priority::LOW, move || {
                let _ = WidgetExt::activate_action(&pages, "win.repository-settings", None);
                glib::ControlFlow::Break
            });
        }
        let tx = edit_tx.clone();
        std::thread::spawn(move || reload_status(&repo, &tx));
    });
    // Blame・File History（History の差分のファイルの見出しと、Working Copy のファイルの右クリック）。
    let on_commit: filetools::OnCommit = {
        let (pages, view, sidebar) = (pages.clone(), view.clone(), sidebar.clone());
        let shaper = Rc::downgrade(&shaper);
        Rc::new(move |id| {
            sidebar.select_page(Page::History);
            jump_to(&pages, &view, id, &Rc::new(Cell::new(0)), &shaper);
        })
    };
    // Reflog の画面（HEAD の reflog と、選んだ行のコミットの中身）。
    let reflog = Rc::new(reflog::ReflogView::new(
        actions.clone(),
        pending.clone(),
        on_commit.clone(),
    ));
    pages.add_named(&reflog.root, Some("reflog"));
    // 署名の吹き出しの「検証した場所」は History と同じ（SSH Hosts の設定を変えたら合わせる）。
    reflog.set_location(&text);
    {
        let (r, location) = (Rc::downgrade(&reflog), text.clone());
        settings::connect_changed_while(&reflog.root, move |key| {
            if key != sshhosts::SIGNATURE_BY_HOST {
                return;
            }
            let (r, location) = (r.clone(), location.clone());
            glib::idle_add_local_once(move || {
                if let Some(reflog) = r.upgrade() {
                    reflog.set_location(&location);
                }
            });
        });
    }
    // つなぎ直したタブ: それまでのページを出す（Reflog はページを足してから。Stashes は stash を読んでから、
    // Settings は ref を読んでから）。
    if args.page == Some(Page::Reflog) {
        pages.set_visible_child_name("reflog");
        sidebar.select_page(Page::Reflog);
    }
    let settings_slot = reposettings::page_slot();
    pages.add_named(&settings_slot, Some("settings"));
    // Working Copy の sparse checkout の知らせを押すと、リポジトリの設定の「取得とフォルダ」を開く。
    {
        let (p, slot) = (pages.downgrade(), settings_slot.downgrade());
        working.connect_show_folders(move || {
            let (Some(pages), Some(slot)) = (p.upgrade(), slot.upgrade()) else {
                return;
            };
            let _ = WidgetExt::activate_action(&pages, "win.repository-settings", None);
            reposettings::select(&slot, "fetching");
        });
        // 中身の検索に要る中身が多すぎるときも同じページを開く（macOS 版と同じ）。
        let (p, slot) = (pages.downgrade(), settings_slot.downgrade());
        search.connect_show_fetching(move || {
            let (Some(pages), Some(slot)) = (p.upgrade(), slot.upgrade()) else {
                return;
            };
            let _ = WidgetExt::activate_action(&pages, "win.repository-settings", None);
            reposettings::select(&slot, "fetching");
        });
    }
    reflog_slot.replace(Some(reflog.clone()));
    reflog.set_range_diff(range_diff_opener.clone());
    reflog.set_restore(restorer(&Rc::downgrade(&actions)));
    stashes.set_restore(restorer(&Rc::downgrade(&actions)));
    range_diff.set_restore(restorer(&Rc::downgrade(&actions)));
    let (v, w, oc) = (view.downgrade(), win_of.clone(), on_commit.clone());
    let (dw, dt) = (diff.downgrade(), details.clone());
    // 作業ツリーのファイルを、選んでいる 1 つのコミットの版（その前の版）に戻す（macOS 版と同じ）。
    let (rv, ra) = (view.downgrade(), Rc::downgrade(&actions));
    commit_diff.connect_restore_items(move |change| {
        let (Some(view), Some(actions)) = (rv.upgrade(), ra.upgrade()) else {
            return Vec::new();
        };
        let Some((_, history)) = view.current() else {
            return Vec::new();
        };
        match view.selection()[..] {
            [row] => history
                .graph
                .ids()
                .get(row as usize)
                .map(|id| restoresheet::items(&actions, &id.to_string(), change))
                .unwrap_or_default(),
            _ => Vec::new(),
        }
    });
    let ra = Rc::downgrade(&actions);
    let wt = Rc::downgrade(&worktrees);
    commit_diff.connect_file_items(move |path, y, can_blame, hunk_only| {
        let (Some(view), Some(window)) = (v.upgrade(), w()) else {
            return Vec::new();
        };
        let Some((repo, history)) = view.current() else {
            return Vec::new();
        };
        let mut items = Vec::new();
        // AI でこの hunk を解説（hunk の中を右クリックしたとき）。
        if let Some(y) = y
            && let Some(item) = dw
                .upgrade()
                .and_then(|d| aiactions::history_hunk_item(&d, &dt, &repo, y))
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
        let repo = wt.upgrade().and_then(|w| w.editing_repo()).unwrap_or(repo);
        // 1 つのコミットを選んでいるときだけ、そのコミットでの blame（一覧の消したファイルにはない）。
        if can_blame
            && let [row] = view.selection()[..]
            && let Some(id) = history.graph.ids().get(row as usize)
        {
            let hex = id.to_string();
            let (repo, window, path, oc) =
                (repo.clone(), window.clone(), path.to_owned(), oc.clone());
            items.push(menu::action(
                tr!("Blame at {commit}", commit = &hex[..8]),
                move || {
                    filetools::blame(&window, repo.clone(), &path, Some(&hex), oc.clone());
                },
            ));
        }
        let (window, path, oc, ra) = (window.clone(), path.to_owned(), oc.clone(), ra.clone());
        items.push(menu::action("File History", move || {
            filetools::file_history(&window, repo.clone(), &path, oc.clone(), restorer(&ra));
        }));
        items
    });
    let (a, oc) = (Rc::downgrade(&actions), on_commit.clone());
    working.connect_file_menu(move |path, can_blame, can_history| {
        let Some(actions) = a.upgrade() else {
            return Vec::new();
        };
        let Some(window) = actions.window() else {
            return Vec::new();
        };
        // 作業ツリーのファイルは、書き込む先の worktree のもの。
        let Some(repo) = actions.repo() else {
            return Vec::new();
        };
        let mut items = Vec::new();
        if can_blame {
            let (repo, window, path, oc) =
                (repo.clone(), window.clone(), path.to_owned(), oc.clone());
            items.push(menu::action("Blame", move || {
                filetools::blame(&window, repo.clone(), &path, None, oc.clone());
            }));
        }
        if can_history {
            let (window, path, oc) = (window.clone(), path.to_owned(), oc.clone());
            let restore = restorer(&Rc::downgrade(&actions));
            items.push(menu::action("File History", move || {
                filetools::file_history(&window, repo.clone(), &path, oc.clone(), restore.clone());
            }));
        }
        items
    });
    range_diff.connect_show_in_history({
        let on_commit = on_commit.clone();
        move |id| on_commit(id)
    });
    stashes.connect_select_commit({
        let on_commit = on_commit.clone();
        move |id| on_commit(id)
    });
    // 詳細の親・子・取り込んだコミット・メッセージの中の ID は、そのコミットを選ぶ（今の範囲になければ全ブランチ
    // にして）。ref の名前は、その ref の履歴に絞り込む（macOS 版の `onSelectCommit`・`selectRef(named:)`）。
    {
        let (v, focus) = (view.downgrade(), view.downgrade());
        let (pages, view, sh) = (pages.clone(), view.clone(), Rc::downgrade(&shaper));
        let s = Rc::downgrade(&shaper);
        details.connect_links(
            Rc::new(move || v.upgrade().and_then(|v| v.current()).map(|(r, _)| r)),
            Rc::new(move |id| jump_to(&pages, &view, id, &Rc::new(Cell::new(0)), &sh)),
            Some(Rc::new(move |name: &str| {
                if s.upgrade().is_some_and(|s| s.scope_to_ref_named(name)) {
                    // 押したリンクは詳細の作り直しで消えるので、History に移す（そのままだと詳細の最初の
                    // 文字が選ばれた状態でフォーカスを受ける）。
                    if let Some(view) = focus.upgrade() {
                        view.grab_focus();
                    }
                } else if let Some(display) = gtk::gdk::Display::default() {
                    display.beep();
                }
            })),
        );
    }
    // History の編集モード（History の上でそのまま編集する）。
    let edit_opener = historyedit::Opener::new(
        actions.clone(),
        &view,
        shaper.clone(),
        sidebar.clone(),
        statusbar.clone(),
        vec![
            tab.side_header.clone().upcast(),
            tab.header.clone().upcast(),
        ],
        pending.clone(),
    );
    // 詳細の右クリックの Edit Message…: その場で書き直したメッセージで reword する（macOS 版と同じ）。
    let a = actions.clone();
    details.connect_edit_message(move |oid, message| {
        a.rewrite(
            &format!("Reword {}", &oid[..oid.len().min(8)]),
            serde_json::json!({ "kind": "reword", "oid": oid, "message": message }),
        );
    });
    // 運び始めたら、編集できるコミットを読んでおく（並びの外には落とせないようにする。macOS 版と同じ）。
    let (a, v) = (actions.clone(), view.downgrade());
    view.connect_drag_start(move || {
        let (Some(repo), v) = (a.repo(), v.clone()) else {
            return;
        };
        glib::spawn_future_local(async move {
            let reply = sheets::run(&repo, serde_json::json!({ "op": "editableCommits" })).await;
            let chain = reply["text"]
                .as_str()
                .unwrap_or_default()
                .lines()
                .filter_map(|l| l.split(' ').next().and_then(amonhen_model::Oid::from_hex))
                .collect();
            if let Some(view) = v.upgrade() {
                view.set_drag_chain(chain);
            }
        });
    });
    // History でコミットを運んで落とす: 編集モードで並べ替える（macOS 版と同じ）。
    let (a, v, eo) = (actions.clone(), view.downgrade(), edit_opener.clone());
    view.connect_drop_commit(move |id, at| {
        if let Some(view) = v.upgrade() {
            commitops::move_by_drop(&a, &view, &eo, id, at);
        }
    });
    // History のコミットの右クリック。
    let (a, v, rd) = (actions.clone(), view.downgrade(), range_diff_opener.clone());
    let (sh, eo) = (shaper.clone(), edit_opener.clone());
    view.connect_menu(move |row, x, y| {
        let Some(view) = v.upgrade() else { return };
        // History の上で編集している間は、範囲の行のすることとコピーだけ（macOS 版と同じ）。
        if eo.is_open() {
            eo.context_menu(row, x, y);
            return;
        }
        if let Some((_, history)) = view.current() {
            let rows = view.selection();
            let items = if rows.len() > 1 && rows.contains(&row) {
                commitops::menu_many(&a, &history, &rows, view.upcast_ref(), &rd, &eo)
            } else {
                // 折りたたんだ merge なら、取り込んだ側を開く・たたむ項目を最後に（macOS 版と同じ）。
                let mut items = commitops::menu(&a, &history, row, view.upcast_ref(), &eo);
                items.extend(sh.merge_items(&history, row));
                items
            };
            if let Some(popover) = menu::popup_returning(&view, x, y, items) {
                view.mark_menu_row(row, &popover);
            }
        }
    });
    // 最後に読んだ ref（メニューにはチェックアウト中のブランチや最新の stash が要る）。
    let refs: Rc<std::cell::RefCell<Option<Arc<amonhen_core::RefsSnapshot>>>> = Rc::default();
    let head = {
        let refs = refs.clone();
        move || {
            refs.borrow()
                .as_ref()
                .and_then(|r| r.refs.head_branch.clone())
        }
    };
    // 別のリポジトリを開く（ふつうはこの窓のタブに。macOS 版と同じ）。
    let app_for_open = app.clone();
    let open_at: repobrowser::Open =
        Rc::new(move |path, place| tabs::open(&app_for_open, path, place));
    let open: Rc<dyn Fn(PathBuf)> = {
        let o = open_at.clone();
        Rc::new(move |path| o(path, tabs::Place::Tab))
    };
    // 失敗はステータスバーに、終わった操作の一言も（前の失敗は消す）。
    let (bar, a) = (statusbar.clone(), actions.clone());
    actions.connect_failure(move |failure| bar.show_failure(failure, &a));
    let (bar, h) = (statusbar.clone(), head.clone());
    actions.connect_done(move |command| {
        bar.hide(statusbar::Row::Failure);
        if let Some(text) = statusbar::done_text(command, h().as_deref()) {
            bar.flash(&text);
        }
    });
    // daemon・SSH 越しのつながりが切れたら、ステータスバーで知らせ、同じ場所につなぎ直せるようにする
    // （同じ場所のタブで開き直し、このタブを閉じる）。macOS 版と同じく 0.25 秒ごとに見て、切れたら見るのをやめる。
    if let Some(location) = args.path.clone() {
        let (v, bar, t, p) = (
            view.downgrade(),
            statusbar.clone(),
            Rc::downgrade(&tab),
            pages.downgrade(),
        );
        glib::timeout_add_local(std::time::Duration::from_millis(250), move || {
            let (Some(view), Some(tab)) = (v.upgrade(), t.upgrade()) else {
                return glib::ControlFlow::Break;
            };
            if tab.closed() {
                return glib::ControlFlow::Break;
            }
            let Some((repo, _)) = view.current() else {
                return glib::ControlFlow::Continue;
            };
            // 手元のリポジトリ（daemon 越しでない）なら見ない。
            let Some(state) = repo.connection_state() else {
                return glib::ControlFlow::Break;
            };
            let closed = state.closed;
            if let Some(reason) = closed {
                // 接続先の名前はつないでいる間のタブと同じ（`host · daemon` など）。
                // 手元のパスを共有の daemon 越しに開いたものは `daemon`。
                let host = connecting::host(&location.to_string_lossy())
                    .unwrap_or_else(|| "daemon".to_owned());
                let (location, t, p) = (location.clone(), Rc::downgrade(&tab), p.clone());
                bar.show_disconnected(&host, &reason, move || {
                    // つなぎ直したタブでも、出していたページを出す（macOS 版と同じ）。
                    let page = p
                        .upgrade()
                        .and_then(|p| p.visible_child_name())
                        .and_then(|name| page_of(&name));
                    if let Some(tab) = t.upgrade() {
                        tabs::reopen(&tab, location.clone(), page);
                    }
                });
                return glib::ControlFlow::Break;
            }
            glib::ControlFlow::Continue
        });
    }
    // 後ろのタブになったら、History のメモリを絞る（macOS 版と同じ）。
    let v = view.downgrade();
    tab.connect_back(move || {
        let Some(view) = v.upgrade() else { return };
        let dropped = view.shrink_for_background();
        if dropped > 0
            && let Some((repo, _)) = view.current()
        {
            activity::event(
                &repo_name(&repo),
                tr!(
                    "Background tab: dropped {count} History chunks",
                    count = dropped
                ),
            );
        }
    });
    // fetch・pull の後は commit-graph に増えた分を書き足す（macOS 版の `onFetch`）。
    let commit_graph = Rc::new(CommitGraph::default());
    let (v, cg) = (view.downgrade(), commit_graph.clone());
    actions.connect_fetch(move || {
        if let Some((repo, _)) = v.upgrade().and_then(|v| v.current()) {
            cg.update(repo);
        }
    });
    // 自動の fetch（Settings > General で決めた間隔。聞かずにすべてのリモートから。失敗はステータスバーに）。
    // 間隔を変えたら、そこから数え直す（macOS 版と同じく Timer を作り直す）。
    let auto_fetch: Rc<RefCell<Option<glib::SourceId>>> = Rc::default();
    let schedule: Rc<dyn Fn()> = {
        let (v, bar, a, r, t, cg, timer, sb) = (
            view.downgrade(),
            statusbar.clone(),
            Rc::downgrade(&actions),
            reload.clone(),
            Rc::downgrade(&tab),
            commit_graph.clone(),
            auto_fetch.clone(),
            Rc::downgrade(&sidebar),
        );
        Rc::new(move || {
            if let Some(id) = timer.borrow_mut().take() {
                id.remove();
            }
            let minutes = settings::auto_fetch_minutes();
            if minutes == 0 {
                return;
            }
            let (v, bar, a, r, t, cg, own, sb) = (
                v.clone(),
                bar.clone(),
                a.clone(),
                r.clone(),
                t.clone(),
                cg.clone(),
                timer.clone(),
                sb.clone(),
            );
            let id = glib::timeout_add_seconds_local(minutes * 60, move || {
                let (Some(view), Some(a), Some(tab)) = (v.upgrade(), a.upgrade(), t.upgrade())
                else {
                    // 止めた印を消す（glib が外すので、後で remove しない）。
                    own.borrow_mut().take();
                    return glib::ControlFlow::Break;
                };
                if tab.closed() {
                    own.borrow_mut().take();
                    return glib::ControlFlow::Break;
                }
                let Some((repo, _)) = view.current() else {
                    return glib::ControlFlow::Continue;
                };
                let (bar, a, r, cg, sb) =
                    (bar.clone(), a.clone(), r.clone(), cg.clone(), sb.clone());
                let name = repo_name(&repo);
                glib::spawn_future_local(async move {
                    let command = serde_json::json!({ "op": "fetch" });
                    let reply = sheets::run(&repo, command.clone()).await;
                    if reply["error"].is_string() {
                        let mut failure = statusbar::Failure::from_reply(&reply, Some(command));
                        failure.heading = Some(amonhen_model::tr!("Couldn’t Fetch Automatically"));
                        activity::event(
                            &name,
                            amonhen_model::tr!(
                                "Automatic fetch failed: {error}",
                                error = failure.message
                            ),
                        );
                        bar.show_failure(failure, &a);
                    } else {
                        activity::event(&name, amonhen_model::tr!("Automatic fetch"));
                        // ref が変わらなくても、リモートのタグは読み直している（macOS 版と同じ）。
                        if let Some(sidebar) = sb.upgrade() {
                            sidebar.reload_tag_remotes();
                        }
                        cg.update(repo.clone());
                    }
                    r();
                });
                glib::ControlFlow::Continue
            });
            timer.replace(Some(id));
        })
    };
    schedule();
    settings::connect_changed_while(&view, move |key| {
        if key == settings::AUTO_FETCH_MINUTES {
            schedule();
        }
    });
    // サブモジュールは、作業ツリーからのパスで開く（daemon・SSH 越しなら、同じ接続先の上のパスとして）。
    let open_submodule: refops::OpenSubmodule = {
        let (open, a) = (open.clone(), Rc::downgrade(&actions));
        let location = path.to_string_lossy().into_owned();
        Rc::new(move |name: &str| {
            // submodule は worktree ごとに取り出すので、書き込む先の worktree の中のものを開く（サイドバーの印も
            // その worktree のもの。macOS 版と同じ）。
            let workdir = a
                .upgrade()
                .and_then(|a| a.repo())
                .and_then(|repo| repo.paths().workdir);
            if let Some(dir) = workdir {
                open(appmenu::same_place(&location, &dir.join(name)));
            }
        })
    };
    let (a, h, o) = (actions.clone(), head.clone(), open_submodule.clone());
    let rdo = range_diff_opener.clone();
    let w = Rc::downgrade(&worktrees);
    // worktree を新しい窓で開く（手元のものだけ。macOS 版と同じ）。
    let open_worktree: Rc<dyn Fn(&str)> = {
        let open = open.clone();
        Rc::new(move |path: &str| open(PathBuf::from(path)))
    };
    sidebar.set_actions(actions.clone());
    sidebar.connect_menu(move |data, known| match &data.item {
        sidebar::Item::Worktree(info) => match w.upgrade() {
            Some(worktrees) => worktrees::menu(&a, &worktrees, info, &open_worktree),
            None => Vec::new(),
        },
        sidebar::Item::Page(sidebar::Page::WorkingCopy) => match w.upgrade() {
            Some(worktrees) => worktrees::working_copy_menu(&a, &worktrees),
            None => Vec::new(),
        },
        _ => refops::menu(
            &a,
            data,
            known,
            h().as_deref(),
            &o,
            &rdo,
            w.upgrade().as_ref(),
        ),
    });
    let (a, h) = (actions.clone(), head.clone());
    sidebar.connect_drop(move |dragged, data, widget, x, y| {
        menu::popup(
            widget,
            x,
            y,
            refops::drop_menu(&a, dragged, data, h().as_deref()),
        );
    });
    // 見出しのメニュー（主メニューが右端、その左に Undo）。
    let go_to: Rc<dyn Fn(amonhen_model::Oid)> = {
        // Go to Parent・Child は History で選ぶだけで、ほかのページを出していても切り替えない（macOS 版と同じ。
        // Go to HEAD は先に History を出す）。
        let (view, shaper) = (view.clone(), Rc::downgrade(&shaper));
        Rc::new(move |id| select_in_history(&view, id, &Rc::new(Cell::new(0)), &shaper))
    };
    // 見張りからの変化の知らせ（裏の糸が受ける）。
    let (changed_tx, changed_rx) = std::sync::mpsc::channel();
    let refreshed: Rc<dyn Fn()> = {
        let tx = changed_tx.clone();
        Rc::new(move || {
            let _ = tx.send(REFRESH);
        })
    };
    let buttons = appmenu::install(appmenu::Parts {
        app: app.clone(),
        anchor: tab.root.clone(),
        group: tab.group.clone(),
        side_header: tab.side_header.clone(),
        header: header.clone(),
        actions: actions.clone(),
        pages: pages.clone(),
        sidebar: sidebar.clone(),
        working: working.clone(),
        view: view.clone(),
        refs: refs.clone(),
        reload: reload.clone(),
        refreshed,
        reverify_signatures,
        open: open_at,
        go_to,
        range_diff: range_diff_opener.clone(),
        location: text.clone(),
        worktrees: worktrees.clone(),
        details: Rc::downgrade(&details),
        search: search.toggle.clone().upcast(),
    });
    // File History・Blame のタブの見出しに、このタブと同じツールバーを作る（macOS 版の `MainToolbar.mirror()`）。
    {
        let b = buttons.clone();
        tab.set_mirror(move |tool| b.mirror(tool));
    }
    // つながるまでは、ブランチを「—」にして押せなくする（macOS 版と同じ）。
    if amonhen_remote::location::is_remote(&text) {
        buttons.show_unopened();
    }
    let latest_refs = refs;
    // `--edit-worktree` の worktree を書き込む先にし終えたか（`--perform`・`--action` はそれから）。
    let edited: Rc<dyn Fn() -> bool> = {
        let (w, path) = (worktrees.clone(), args.edit_worktree.clone());
        Rc::new(move || {
            // 一覧も読み終えてから（確認のシートに worktree の名前を出す）。
            path.as_ref().is_none_or(|p| {
                w.editing_key() == worktrees::canonical(p, false) && w.editing_name().is_some()
            })
        })
    };
    // 最後に読んだ、開いたリポジトリの ref（書き込む先を変えたら、その worktree から見たものに出し直す）。
    let raw_refs: Rc<std::cell::RefCell<Option<Arc<amonhen_core::RefsSnapshot>>>> = Rc::default();
    let (w, a, t, r, refs_tx) = (
        Rc::downgrade(&worktrees),
        actions.clone(),
        Rc::downgrade(&tab),
        raw_refs.clone(),
        tx.clone(),
    );
    let (st, rl) = (Rc::downgrade(&stashes), reflog_slot.clone());
    let (title_weak, name_button) = (title.downgrade(), repository_name.downgrade());
    let shown_name = name.clone();
    worktrees.connect_list(move || {
        let (Some(worktrees), Some(tab)) = (w.upgrade(), t.upgrade()) else {
            return;
        };
        // 書き込む先の worktree（開いたものでないとき）は、リポジトリの名前に ✎ で添える（macOS 版と同じ）。
        if let (Some(title), Some(button)) = (title_weak.upgrade(), name_button.upgrade()) {
            let (text, tip) = repository_title(&shown_name, worktrees.toolbar_name().as_deref());
            title.set_text(&text);
            button.set_tooltip_text(Some(&tip));
        }
        let elsewhere = worktrees.branches_elsewhere();
        let main = elsewhere
            .iter()
            .find(|(_, w)| w.main)
            .map(|(b, _)| b.clone());
        a.set_worktree_branches(
            elsewhere
                .into_iter()
                .map(|(b, w)| (b, (w.name, w.path)))
                .collect(),
            main,
        );
        tab.set_worktree_name(worktrees.editing_name());
        let name = worktrees.editing_name();
        if let Some(stashes) = st.upgrade() {
            stashes.set_worktree(name.as_deref());
        }
        if let Some(reflog) = rl.borrow().as_ref() {
            reflog.set_worktree(name.as_deref());
        }
        if let Some(refs) = r.borrow().clone() {
            let _ = refs_tx.try_send(Event::Refs(refs));
        }
    });
    // ほかの場所（ブランチのメニュー、ステータスバー）から worktree を書き込む先にする。
    let w = Rc::downgrade(&working);
    statusbar.connect_mark_without(move |paths| {
        if let Some(working) = w.upgrade() {
            working.mark_without_markers(paths);
        }
    });
    let edit_action = gio::SimpleAction::new("edit-worktree", Some(glib::VariantTy::STRING));
    let w = Rc::downgrade(&worktrees);
    edit_action.connect_activate(move |_, value| {
        let (Some(worktrees), Some(path)) = (w.upgrade(), value.and_then(|v| v.get::<String>()))
        else {
            return;
        };
        // 今の画面のまま（macOS 版と同じ）。
        worktrees.edit(&path);
    });
    tab.group.add_action(&edit_action);
    // GitHub（プルリクエスト・CI の状態・アバター）。ref を読むたびに読み直す（30 秒は空ける）。
    let github_loader = github::Loader::new(&actions, &view, &sidebar);
    let mut github_started = false;
    search.install(&tab.group);
    // 足した検索のアクションにも、使えるか（開けていないタブでは使えない）を入れる。
    actions.update_facts(|_| {});
    // Find Next・Find Previous は、History を探したか、フォーカスが差分・History にあるときだけ使える（macOS 版で
    // ⌘G を受ける部品があるときと同じ）。
    {
        let a = actions.clone();
        search.track_focus(tab.root.upcast_ref(), move |available| {
            a.update_facts(|f| f.find_next = available);
        });
    }
    let order = settings::history_order();
    // タブを閉じたら、見張りの知らせを受ける糸と下の受け手を止める。
    {
        let (stop, rx) = (changed_tx.clone(), rx.clone());
        tab.connect_close(move || {
            rx.close();
            let _ = stop.send(STOP);
        });
    }
    // 後ろのタブは、作業ツリーが変わっても status を読み直さず、前に出たときに読む（docs/ux.md の 1）。
    let stale = Rc::new(Cell::new(false));
    let status_tx = tx.clone();
    {
        let (s, v, w, tx) = (
            stale.clone(),
            view.downgrade(),
            Rc::downgrade(&worktrees),
            tx.clone(),
        );
        tab.connect_front(move || {
            if !s.replace(false) {
                return;
            }
            let Some((repo, _)) = v.upgrade().and_then(|v| v.current()) else {
                return;
            };
            let repo = w.upgrade().and_then(|w| w.editing_repo()).unwrap_or(repo);
            let tx = tx.clone();
            std::thread::spawn(move || reload_status(&repo, &tx));
        });
    }
    // Activity の一覧に入れる（History のタブでリポジトリを選び、Undo はこのタブの操作で。macOS 版と同じ）。
    {
        let v = view.downgrade();
        activity::register(
            &tab,
            Rc::new(move || v.upgrade().and_then(|v| v.current()).map(|(r, _)| r)),
            &actions,
        );
    }
    // 操作がコンフリクトや途中で止まった: Working Copy に移り、読み直した status で最初のコンフリクトのファイルを
    // 選ぶ（右にマージエディタが出る。macOS 版と同じ）。その status を覚えておき、届いたら選ぶ。
    let first_conflict: Rc<std::cell::RefCell<Option<Arc<amonhen_core::StatusSnapshot>>>> =
        Rc::default();
    {
        let (p, a, wanted, tx) = (
            pages.downgrade(),
            Rc::downgrade(&actions),
            first_conflict.clone(),
            tx.clone(),
        );
        actions.connect_stop(move || {
            let (Some(pages), Some(actions)) = (p.upgrade(), a.upgrade()) else {
                return;
            };
            let _ = WidgetExt::activate_action(&pages, "win.show-working-copy", None);
            let Some(repo) = actions.repo() else {
                return;
            };
            let (wanted, tx) = (wanted.clone(), tx.clone());
            glib::spawn_future_local(async move {
                let r = repo.clone();
                let Ok(Ok(snapshot)) = gio::spawn_blocking(move || r.load_status()).await else {
                    return;
                };
                wanted.replace(Some(snapshot.clone()));
                let _ = tx.send(Event::Status(repo, snapshot)).await;
            });
        });
    }
    let tab_weak = Rc::downgrade(&tab);
    let details_weak = Rc::downgrade(&details);
    let pages_weak = pages.downgrade();
    // 開けたら File > Open Recent に出す（開けなかったものは覚えない。確認用の起動では、`--tab` のタブも覚え
    // ない。macOS 版と同じ）。
    let opened_path = path.clone();
    // 手元のリポジトリを（daemon 越しでなく）開けなかったら、タブを残さずに知らせる（macOS 版の NSAlert）。起動時に
    // 前回のものを開き直しているとき・確認用の起動では、エラーのタブを残す（macOS 版と同じく、閉じるまで次の起動
    // でも開き直す）。
    let alert_on_failure = !amonhen_remote::location::is_remote(&text)
        && !settings::bool(settings::OPEN_THROUGH_DAEMON)
        && !tabs::keeps_error_tab()
        && !tabs::is_check_run();
    std::thread::spawn(move || load(path, order, tx, changed_tx, changed_rx));
    glib::spawn_future_local(glib::clone!(
        #[weak]
        view,
        #[weak]
        status,
        #[weak]
        spinner,
        #[weak]
        subtitle,
        async move {
            let mut first = true;
            // 途中の行を読んだ回（後から来た古い答えで、新しい行を戻さないように）。
            let sequence_generation = Rc::new(Cell::new(0u64));
            while let Ok(event) = rx.recv().await {
                match event {
                    Event::History(repo, history) => {
                        status.set_visible(false);
                        spinner.stop();
                        spinner.set_visible(false);
                        worktrees.set_opened(repo.clone());
                        // Working Copy・操作・Reflog は書き込む先の worktree のもの。
                        let editing = worktrees.editing_repo().unwrap_or_else(|| repo.clone());
                        working.set_repo(editing.clone());
                        stashes.set_repo(editing.clone());
                        reflog.set_repo(editing.clone());
                        range_diff.set_tools_repo(editing.clone());
                        actions.set_repo(editing);
                        load_form();
                        // ref を先に読んでいたら、ここで GitHub から読み始める。
                        if !github_started && latest_refs.borrow().is_some() {
                            github_started = true;
                            github_loader.load(true);
                        }
                        shaper.present(repo, history);
                        if first && let Some(path) = &args.edit_worktree {
                            worktrees.edit(path);
                        }
                        if let Some(command) = perform.take() {
                            match serde_json::from_str::<serde_json::Value>(&command) {
                                Ok(command) => {
                                    let (p, a, ready) =
                                        (pending.clone(), actions.clone(), edited.clone());
                                    // `--edit-worktree` なら、その worktree を開いてから。
                                    glib::timeout_add_local(
                                        std::time::Duration::from_millis(50),
                                        move || {
                                            if !ready() {
                                                return glib::ControlFlow::Continue;
                                            }
                                            let p = p.clone();
                                            a.perform_then(vec![command.clone()], move || {
                                                // 読み直しの知らせが届くまで、少し待ってから撮る。
                                                glib::timeout_add_local_once(
                                                    std::time::Duration::from_millis(500),
                                                    move || p.set(p.get() - 1),
                                                );
                                            });
                                            glib::ControlFlow::Break
                                        },
                                    );
                                }
                                Err(e) => {
                                    eprintln!("--perform の JSON を読めない: {e}");
                                    pending.set(pending.get() - 1);
                                }
                            }
                        }
                        if first {
                            first = false;
                            let Some(window) = win_of() else { continue };
                            // 窓が出てから開く（出る前に開くと、出ないことがある）。
                            let button = match args.open_menu.as_deref() {
                                Some("repository") => Some(buttons.repository.clone()),
                                Some("primary") => Some(buttons.primary.clone()),
                                Some("history-display") => Some(display_button.clone()),
                                Some("repository-name") => Some(repository_name.clone()),
                                _ => None,
                            };
                            if args.reflog {
                                // 読み終えてから行を選ぶ・メニューを出す。
                                pending.set(pending.get() + 1);
                                let (r, p) = (reflog.clone(), pending.clone());
                                let (select, menu_row, item) = (
                                    args.select_rows.first().copied(),
                                    args.menu_row,
                                    args.menu_item.clone(),
                                );
                                reflog.after_load(move || {
                                    if let Some(row) = select.or(menu_row) {
                                        r.select(row);
                                    }
                                    if let Some(row) = menu_row {
                                        let items = r.menu(row);
                                        eprintln!("{}", menu::titles(&items).join("\n"));
                                        match &item {
                                            Some(path) => {
                                                if !menu::activate(&items, path) {
                                                    eprintln!("メニューの項目がない: {path}");
                                                }
                                            }
                                            None => r.popup_menu(row),
                                        }
                                    }
                                    // 選んだ行の詳細と差分を読み始めてから減らす。
                                    glib::idle_add_local_once(move || p.set(p.get() - 1));
                                });
                                sidebar.select_page(Page::Reflog);
                                pages.set_visible_child_name("reflog");
                            } else if let Some((&first, rest)) = args.select_rows.split_first() {
                                view.select(first);
                                for &row in rest {
                                    view.select_with(row, false, true);
                                }
                            }
                            if let Some(path) = &args.merge_editor {
                                let (repo, _) = view.current().expect("history");
                                merge::open(
                                    window.upcast_ref(),
                                    repo,
                                    actions.clone(),
                                    path,
                                    || {},
                                );
                                pending.set(pending.get() + 1);
                                let p = pending.clone();
                                glib::timeout_add_local_once(
                                    std::time::Duration::from_millis(1500),
                                    move || p.set(p.get() - 1),
                                );
                            }
                            if let Some(id) = args.action.clone() {
                                // ref を読むまで待ってから（Merge・Rebase・Pop などは ref から候補を作る）。
                                pending.set(pending.get() + 1);
                                let (p, w, r, ready) = (
                                    pending.clone(),
                                    window.downgrade(),
                                    latest_refs.clone(),
                                    edited.clone(),
                                );
                                glib::timeout_add_local(
                                    std::time::Duration::from_millis(100),
                                    move || {
                                        let Some(window) = w.upgrade() else {
                                            return glib::ControlFlow::Break;
                                        };
                                        if r.borrow().is_none() || !ready() {
                                            return glib::ControlFlow::Continue;
                                        }
                                        // `,` で区切って続けて（`next-tab,stage-all` なら前に出したタブで）。
                                        let ids: Vec<String> =
                                            id.split(',').map(str::to_owned).collect();
                                        let count = ids.len() as u64;
                                        for (i, id) in ids.into_iter().enumerate() {
                                            let w = window.downgrade();
                                            glib::timeout_add_local_once(
                                                std::time::Duration::from_millis(700 * i as u64),
                                                move || {
                                                    // タブの操作は前のタブの root にある（窓の win にはない）。
                                                    let front = w
                                                        .upgrade()
                                                        .and_then(|w| tabs::host_of(&w))
                                                        .and_then(|h| h.current());
                                                    if let Some(tab) = front {
                                                        let _ = WidgetExt::activate_action(
                                                            &tab.root,
                                                            &format!("win.{id}"),
                                                            None,
                                                        );
                                                    } else if let Some(window) = w.upgrade() {
                                                        let _ = WidgetExt::activate_action(
                                                            &window,
                                                            &format!("win.{id}"),
                                                            None,
                                                        );
                                                    }
                                                },
                                            );
                                        }
                                        let p = p.clone();
                                        glib::timeout_add_local_once(
                                            std::time::Duration::from_millis(
                                                2000 + 700 * (count - 1),
                                            ),
                                            move || p.set(p.get() - 1),
                                        );
                                        glib::ControlFlow::Break
                                    },
                                );
                            }
                            if let Some(tab) = &args.settings {
                                settings::show(&window);
                                settings::select(tab);
                                pending.set(pending.get() + 1);
                                let p = pending.clone();
                                glib::timeout_add_local_once(
                                    std::time::Duration::from_millis(
                                        2000 + reposettings::script_millis(),
                                    ),
                                    move || p.set(p.get() - 1),
                                );
                            }
                            if !args.apply_patch.is_empty() {
                                patches::apply(&actions, args.apply_patch.clone());
                                pending.set(pending.get() + 1);
                                let p = pending.clone();
                                glib::timeout_add_local_once(
                                    std::time::Duration::from_millis(1500),
                                    move || p.set(p.get() - 1),
                                );
                            }
                            if let Some(page) = &args.repository_settings {
                                // タブの操作は前のタブの root にある（窓の win にはない）。
                                if let Some(tab) = tab_weak.upgrade() {
                                    let _ = WidgetExt::activate_action(
                                        &tab.root,
                                        "win.repository-settings",
                                        None,
                                    );
                                }
                                reposettings::select(&settings_slot, page);
                                pending.set(pending.get() + 1);
                                let p = pending.clone();
                                glib::timeout_add_local_once(
                                    std::time::Duration::from_millis(
                                        1500 + reposettings::script_millis(),
                                    ),
                                    move || p.set(p.get() - 1),
                                );
                            }
                            if let Some(tab) = &args.activity {
                                activity::Activity::show(&window, engine());
                                activity::Activity::select(tab);
                                pending.set(pending.get() + 1);
                                let p = pending.clone();
                                glib::timeout_add_local_once(
                                    std::time::Duration::from_millis(1500),
                                    move || p.set(p.get() - 1),
                                );
                            }
                            if args.blame.is_some() || args.file_history.is_some() {
                                let (repo, _) = view.current().expect("history");
                                let oc: filetools::OnCommit = Rc::new(|_| {});
                                match (&args.blame, &args.file_history) {
                                    (Some(path), _) => {
                                        filetools::blame(&window, repo, path, None, oc)
                                    }
                                    (_, Some(path)) => {
                                        filetools::file_history(&window, repo, path, oc, None)
                                    }
                                    _ => {}
                                }
                                // 窓が開いて中身が読めるまで待つ（裏で読むので少しかかる）。
                                pending.set(pending.get() + 1);
                                let p = pending.clone();
                                glib::timeout_add_local_once(
                                    std::time::Duration::from_millis(1500),
                                    move || p.set(p.get() - 1),
                                );
                            }
                            if let Some(query) = &args.search {
                                search.search(query, args.only_matching, pending.clone());
                            }
                            if let Some(row) = args.menu_row.filter(|_| !args.reflog) {
                                // 右クリックと同じく、行は選ばない。複数選んだ行の上なら、まとめての操作のメニュー。
                                let many =
                                    args.select_rows.len() > 1 && args.select_rows.contains(&row);
                                let rd = range_diff_opener.clone();
                                pending.set(pending.get() + 1);
                                let (p, v, a) = (pending.clone(), view.clone(), actions.clone());
                                let (sh, eo) = (shaper.clone(), edit_opener.clone());
                                let item = args.menu_item.clone();
                                glib::timeout_add_local_once(
                                    std::time::Duration::from_millis(300),
                                    move || {
                                        if let Some((_, history)) = v.current() {
                                            let y = (row as f32 + 0.5) * v.row_height();
                                            let items = if many {
                                                let rows = v.selection();
                                                commitops::menu_many(
                                                    &a,
                                                    &history,
                                                    &rows,
                                                    v.upcast_ref(),
                                                    &rd,
                                                    &eo,
                                                )
                                            } else {
                                                let mut items = commitops::menu(
                                                    &a,
                                                    &history,
                                                    row,
                                                    v.upcast_ref(),
                                                    &eo,
                                                );
                                                items.extend(sh.merge_items(&history, row));
                                                items
                                            };
                                            eprintln!("{}", menu::titles(&items).join("\n"));
                                            match &item {
                                                Some(path) => {
                                                    if !menu::activate(&items, path) {
                                                        eprintln!("メニューの項目がない: {path}");
                                                    }
                                                }
                                                None => {
                                                    if let Some(popover) = menu::popup_returning(
                                                        &v, 380.0, y as f64, items,
                                                    ) {
                                                        v.mark_menu_row(row, &popover);
                                                    }
                                                }
                                            }
                                        }
                                        // 項目が開いたシートが出て、中身を調べ終えるまで待つ。
                                        let wait = if item.is_some() { 1500 } else { 0 };
                                        glib::timeout_add_local_once(
                                            std::time::Duration::from_millis(wait),
                                            move || p.set(p.get() - 1),
                                        );
                                    },
                                );
                            }
                            if let Some(start) = &args.edit_commits {
                                edit_opener.open(start, None);
                                pending.set(pending.get() + 1);
                                let (p, eo) = (pending.clone(), edit_opener.clone());
                                let (range, plan, moved, apply) = (
                                    args.edit_range,
                                    args.edit_plan.clone(),
                                    args.edit_move,
                                    args.edit_apply,
                                );
                                glib::spawn_future_local(async move {
                                    glib::timeout_future(std::time::Duration::from_millis(800))
                                        .await;
                                    // 範囲を変えてから（読み足し終えてから）、することを入れる。
                                    if let Some(count) = range {
                                        eo.resize(count).await;
                                    }
                                    if let Some(plan) = &plan {
                                        eo.set_plan(plan);
                                    }
                                    if let Some((from, above)) = moved {
                                        eo.move_row(from, above);
                                    }
                                    if apply {
                                        eo.apply();
                                    }
                                    // 見通し（rewritePreview）が届くのを待ってから撮る。
                                    glib::timeout_future(std::time::Duration::from_millis(1500))
                                        .await;
                                    p.set(p.get() - 1);
                                });
                            }
                            if let Some((from, to)) = args.drop_commit
                                && let Some(id) = view
                                    .current()
                                    .and_then(|(_, h)| h.graph.ids().get(from as usize).copied())
                            {
                                commitops::move_by_drop(&actions, &view, &edit_opener, id, to);
                                pending.set(pending.get() + 1);
                                let (p, eo, apply) =
                                    (pending.clone(), edit_opener.clone(), args.edit_apply);
                                glib::timeout_add_local_once(
                                    std::time::Duration::from_millis(3000),
                                    move || {
                                        if apply {
                                            eo.apply();
                                        }
                                        glib::timeout_add_local_once(
                                            std::time::Duration::from_millis(1500),
                                            move || p.set(p.get() - 1),
                                        );
                                    },
                                );
                            }
                            if let Some(button) = button {
                                pending.set(pending.get() + 1);
                                let p = pending.clone();
                                glib::timeout_add_local_once(
                                    std::time::Duration::from_millis(300),
                                    move || {
                                        button.popup();
                                        p.set(p.get() - 1);
                                    },
                                );
                            }
                            if let Some(row) = args.scroll_to {
                                view.select(row);
                            }
                            if let Some(ranges) = &args.range_diff {
                                range_diff.debug_once(args.select_pair, args.menu_pair);
                                match ranges {
                                    Some(r) => range_diff_opener
                                        .ranges(r.split_whitespace().map(str::to_owned).collect()),
                                    None => range_diff_opener.previous(None),
                                }
                            }
                            if let Some(row) = args.ci_row {
                                // CI の状態が届くまで待ってから印を押し、チェックを読み終えるまで待つ。
                                pending.set(pending.get() + 1);
                                let (p, v) = (pending.clone(), view.downgrade());
                                let tries = Cell::new(0u32);
                                glib::timeout_add_local(
                                    std::time::Duration::from_millis(200),
                                    move || {
                                        let Some(view) = v.upgrade() else {
                                            return glib::ControlFlow::Break;
                                        };
                                        tries.set(tries.get() + 1);
                                        let clicked = view.click_ci_row(row);
                                        if !clicked && tries.get() < 100 {
                                            return glib::ControlFlow::Continue;
                                        }
                                        if !clicked {
                                            eprintln!("CI の印がない: {row}");
                                        }
                                        let p = p.clone();
                                        glib::timeout_add_local_once(
                                            std::time::Duration::from_millis(4000),
                                            move || p.set(p.get() - 1),
                                        );
                                        glib::ControlFlow::Break
                                    },
                                );
                            }
                            after_first_show(&window, &view, &pending, &args);
                        }
                    }
                    Event::Refs(refs) => {
                        // 今のブランチと HEAD は、書き込む先の worktree のもの。
                        raw_refs.replace(Some(refs.clone()));
                        let refs = worktrees.adjust(&refs);
                        // タブの名前の ↑↓（今のブランチの上流との差）。
                        if let Some(tab) = tab_weak.upgrade() {
                            let head = refs.refs.head_branch.as_deref();
                            let (ahead, behind) = refs
                                .refs
                                .entries
                                .iter()
                                .find(|e| {
                                    e.kind == amonhen_model::RefKind::Local
                                        && Some(e.name.as_str()) == head
                                })
                                .map_or((0, 0), |e| (e.ahead, e.behind));
                            tab.set_tracking(ahead, behind);
                            // ブランチの切り替えで上に出す（最近切り替えたもの）。
                            if let Some(branch) = &refs.refs.head_branch {
                                branchswitcher::remember(
                                    &repos::normalize(std::path::Path::new(&tab.location)),
                                    branch,
                                );
                            }
                        }
                        match &refs.refs.head_branch {
                            Some(branch) => subtitle.set_text(branch),
                            None => subtitle.set_text("detached HEAD"),
                        }
                        // ツールバーにブランチのボタンがあれば、同じ名前を 2 か所に出さない（macOS 版と同じ）。
                        subtitle.set_visible(!toolbar::shows("branch"));
                        view.show_refs(&refs);
                        shaper.show_refs(&refs.refs);
                        sidebar.show(&refs);
                        // worktree を足した・消した・ブランチを変えたかもしれない。
                        worktrees.reload_list();
                        stashes.show(&refs);
                        // 最後の stash を戻した・消したら、空の Stashes の画面から History に移る。
                        if stashes.is_empty()
                            && pages.visible_child_name().as_deref() == Some("stashes")
                        {
                            pages.set_visible_child_name("history");
                            sidebar.select_page(Page::History);
                        }
                        if open_stashes && view.current().is_some() {
                            open_stashes = false;
                            if !stashes.is_empty() {
                                pages.set_visible_child_name("stashes");
                                sidebar.select_page(Page::Stashes);
                                if let Some(button) = args.stash_button {
                                    stashes.click(button);
                                    // シートが出るまで待つ。
                                    pending.set(pending.get() + 1);
                                    let p = pending.clone();
                                    glib::timeout_add_local_once(
                                        std::time::Duration::from_millis(2000),
                                        move || p.set(p.get() - 1),
                                    );
                                }
                            }
                            pending.set(pending.get() - 1);
                        }
                        latest_refs.replace(Some(refs.clone()));
                        // 選んでいるコミットに付く ref（タグを付けた・fetch で動いた）を詳細にも出し直す（macOS 版の
                        // `reloadInfo`）。
                        if let (Some(details), Some((repo, _))) =
                            (details_weak.upgrade(), view.current())
                        {
                            reload_details_info(&details, repo);
                        }
                        actions.set_head(refs.refs.head_branch.clone());
                        // HEAD・ref が動いた: 右クリックの編集の項目を決める並びを読み直す。
                        actions.refresh_first_parent_line();
                        // push・fetch の後はプルリクエストや CI も変わりうる（読みすぎないよう、間を空ける）。
                        if github_started {
                            github_loader.load(false);
                        } else if actions.repo().is_some() {
                            github_started = true;
                            github_loader.load(true);
                        }
                        // HEAD が動いたら Reflog も読み直す（見えていなければ、次に出すときに）。
                        reflog.reload();
                        buttons.show_refs(&refs);
                        // つなぎ直したタブ: Settings を出していたら、ref を読んでから出す（SSH・daemon 越しの
                        // タブは、それまでリポジトリの操作を使えない。`Buttons::show_unopened`）。
                        if open_settings && let Some(tab) = tab_weak.upgrade() {
                            open_settings = false;
                            let _ = WidgetExt::activate_action(
                                &tab.root,
                                "win.repository-settings",
                                None,
                            );
                        }
                        if let Some(name) = menu_ref.take()
                            && let Some(entry) = refs.refs.entries.iter().find(|e| e.name == name)
                        {
                            let data = sidebar::Data {
                                title: entry.name.clone(),
                                item: sidebar::Item::Ref(entry.clone()),
                                ..sidebar::Data::default()
                            };
                            let items = refops::menu(
                                &actions,
                                &data,
                                &sidebar.known(),
                                refs.refs.head_branch.as_deref(),
                                &open_submodule,
                                &range_diff_opener,
                                Some(&worktrees),
                            );
                            eprintln!("{}", menu::titles(&items).join("\n"));
                            menu::popup(&sidebar.root, 24.0, 120.0, items);
                        }
                        actions.refresh_undo();
                        if let Some(names) = select_refs.take() {
                            let names: Vec<String> =
                                names.split(',').map(|n| n.trim().to_string()).collect();
                            sidebar.select_refs(&names);
                        }
                        if let Some(name) = select_ref.take() {
                            pending.set(pending.get() - 1);
                            // stash は Stashes の画面で選ぶ。
                            if name.starts_with("stash@{") {
                                stashes.select(&name);
                                pages.set_visible_child_name("stashes");
                                sidebar.select_page(Page::Stashes);
                                continue;
                            }
                            let target = refs
                                .refs
                                .entries
                                .iter()
                                .find(|e| e.name == name)
                                .and_then(|e| e.target);
                            match target {
                                Some(target) => {
                                    jump_to(&pages, &view, target, &pending, &Weak::new())
                                }
                                None => eprintln!("ref がない: {name}"),
                            }
                        }
                    }
                    Event::Status(source, snapshot) => {
                        // 書き込む先でなくなった worktree の status は出さない。
                        if !worktrees.is_editing(&source) {
                            continue;
                        }
                        // merge・rebase などの途中なら、ステータスバーに行を出す。
                        let conflicts = snapshot
                            .status
                            .entries
                            .iter()
                            .filter(|e| e.kind == amonhen_model::StatusKind::Unmerged)
                            .count();
                        {
                            let (repo, bar, a) = (source, statusbar.clone(), actions.clone());
                            let generation = sequence_generation.get() + 1;
                            sequence_generation.set(generation);
                            let latest = sequence_generation.clone();
                            glib::spawn_future_local(async move {
                                let sequence =
                                    sheets::run(&repo, serde_json::json!({ "op": "sequence" }))
                                        .await;
                                let without = if conflicts > 0 {
                                    sheets::run(&repo, serde_json::json!({ "op": "conflictFiles" }))
                                        .await["info"]["files"]
                                        .as_array()
                                        .into_iter()
                                        .flatten()
                                        .filter(|f| f["markers"].as_u64() == Some(0))
                                        .filter_map(|f| f["path"].as_str().map(str::to_owned))
                                        .collect()
                                } else {
                                    Vec::new()
                                };
                                // もっと新しい status の答えを待っている（または出した）なら、捨てる。
                                if latest.get() != generation {
                                    return;
                                }
                                let info =
                                    sequence["info"].is_object().then_some(&sequence["info"]);
                                a.update_facts(|f| {
                                    f.sequence = info
                                        .map(|i| i["kind"].as_str().unwrap_or_default().to_owned())
                                });
                                bar.show_sequence(info, conflicts, without, &a);
                            });
                        }
                        sidebar.set_conflict_count(conflicts);
                        last_status.replace(Some(snapshot.clone()));
                        // 止まった操作の後に読んだ status: 最初のコンフリクトのファイルを選ぶ（一覧ではコンフリクトが先）。
                        let stopped = first_conflict
                            .borrow()
                            .as_ref()
                            .is_some_and(|s| Arc::ptr_eq(s, &snapshot));
                        if stopped {
                            first_conflict.replace(None);
                            let first = snapshot
                                .status
                                .entries
                                .iter()
                                .filter(|e| e.kind == amonhen_model::StatusKind::Unmerged)
                                .map(|e| e.path.clone())
                                .min();
                            if let Some(path) = first {
                                working.select_path(&path);
                                // 同じ中身を別のスナップショットとして渡す（見張りが先に同じものを届けていても、
                                // 選んだファイルを選び直す）。
                                working.show(Arc::new(amonhen_core::StatusSnapshot {
                                    generation: snapshot.generation,
                                    status: snapshot.status.clone(),
                                }));
                            } else {
                                working.show(snapshot);
                            }
                        } else {
                            working.show(snapshot);
                        }
                        if let Some(path) = &args.print_file_menu
                            && let Some(titles) = working.file_menu_titles(path)
                        {
                            println!("{}", titles.join("\n"));
                        }
                        // Working Copy の操作（破棄・コミット）も Undo の記録を書く。
                        actions.refresh_undo();
                        if waiting_status {
                            waiting_status = false;
                            if args.conflicts {
                                sidebar.select_conflicts();
                            }
                            pending.set(pending.get() - 1);
                        }
                    }
                    Event::Note(repo, text) => activity::event(&repo, text),
                    Event::Changed(repo, mut text, worktree) => {
                        // 裏のタブでは、作業ツリーの変化は前に出るまで読まない（macOS 版と同じく、そう添える）。
                        if worktree && !tab_weak.upgrade().is_some_and(|t| t.is_shown()) {
                            text.push_str(&tr!(
                                " (background tab: the working tree waits until the tab comes to the front)"
                            ));
                        }
                        activity::event(&repo, text);
                    }
                    Event::Timing(metric, ms) => {
                        activity::record(&amonhen_model::i18n::translate(metric), ms)
                    }
                    Event::Reload => reload(),
                    // まだ何も出せていない間だけ（キャッシュがあれば差分だけで済み、すぐ終わる）。
                    Event::Received(bytes) => {
                        if view.current().is_none() {
                            status.set_text(&tr!(
                                "Loading History… {size} received",
                                size = glib::format_size(bytes)
                            ));
                            status.set_visible(true);
                            spinner.set_visible(true);
                            spinner.start();
                        }
                    }
                    Event::ConfigChanged => {
                        load_form();
                        // 出しているリポジトリの設定も（端末などで変えた設定・ブランチ・リモート。macOS 版と同じ）。
                        if let Some(pages) = pages_weak.upgrade() {
                            reposettings::reload_if_shown(&pages);
                        }
                    }
                    // History は作り直さず、行と詳細を読み直す（macOS 版の `checkMailmap`）。
                    Event::MailmapChanged => {
                        view.reload_rows();
                        if let (Some(details), Some((repo, _))) =
                            (details_weak.upgrade(), view.current())
                        {
                            reload_details_info(&details, repo);
                        }
                    }
                    Event::StatusDirty(repo) => {
                        // 後ろのタブなら、前に出たときに読む。
                        if tab_weak.upgrade().is_some_and(|t| t.is_shown()) {
                            let tx = status_tx.clone();
                            std::thread::spawn(move || reload_status(&repo, &tx));
                        } else {
                            stale.set(true);
                        }
                    }
                    Event::Opened => {
                        content.set_visible_child_name("repository");
                        if !tabs::is_check_run() {
                            repos::record(&opened_path);
                        }
                    }
                    Event::OpenFailed(e) if alert_on_failure => {
                        if let Some(tab) = tab_weak.upgrade() {
                            tabs::close_tab(&tab);
                        }
                        // 閉じた後に前にある窓（最後のタブなら、新しく出したリポジトリのページの窓）に出す。
                        let window = tabs::front_window().map(|h| h.window.clone());
                        // 題を付けて、何を開けなかったかを言う（エラーの文だけだと、git・gix の英語が題になる。
                        // macOS 版と同じ）。
                        let name = opened_path.file_name().map_or_else(
                            || opened_path.display().to_string(),
                            |n| n.to_string_lossy().into_owned(),
                        );
                        gtk::AlertDialog::builder()
                            .message(tr!("Couldn’t open {name}", name = name))
                            .detail(format!("{}\n\n{e}", opened_path.display()))
                            .modal(true)
                            .build()
                            .show(window.as_ref());
                    }
                    Event::OpenFailed(e) => {
                        buttons.show_unopened();
                        connecting.show_error(&e);
                        content.set_visible_child_name("connecting");
                        // 確認用の起動では、エラーの画面を撮ってから閉じる。
                        if (args.snapshot.is_some()
                            || args.measure_scroll
                            || args.measure_select.is_some())
                            && let Some(window) = win_of()
                        {
                            eprintln!("{e}");
                            let png = args.snapshot.clone();
                            glib::timeout_add_local_once(
                                std::time::Duration::from_millis(500),
                                move || {
                                    if let Some(png) = png {
                                        match snapshot(window.upcast_ref(), &png) {
                                            Ok(()) => eprintln!("{}", png.display()),
                                            Err(e) => eprintln!("撮れない: {e}"),
                                        }
                                    }
                                    window.close();
                                },
                            );
                        }
                    }
                    // 読めなかったら、読んでいる途中の一言を消して、エラーを窓の前に出す（開いて最初の読み込みだけ。
                    // 後の読み直しの失敗と、つながりが切れたとき（ステータスバーが知らせる）は出さない。macOS 版と同じ）。
                    Event::Failed(repo, e, first) => {
                        spinner.stop();
                        spinner.set_visible(false);
                        status.set_visible(false);
                        if args.snapshot.is_some()
                            || args.measure_scroll
                            || args.measure_select.is_some()
                        {
                            eprintln!("{e}");
                            if let Some(window) = win_of() {
                                window.close();
                            }
                        } else if first
                            && !repo.connection_state().is_some_and(|s| s.closed.is_some())
                        {
                            gtk::AlertDialog::builder()
                                .message(tr!("Couldn’t read History"))
                                .detail(&e)
                                .modal(true)
                                .build()
                                .show(win_of().as_ref());
                        }
                    }
                }
            }
        }
    ));
    tab
}

/// 見張りの知らせの糸を止める知らせ（タブを閉じたとき）。
const STOP: u32 = u32::MAX;

/// View > Refresh の知らせ: 変化をすべて Events に書き、mailmap を確かめる（読み直しは Refresh がする。macOS 版の
/// `refreshRepository` と同じ）。
const REFRESH: u32 = 1 << 31;

/// 利用者が動かした、詳細とファイルの間の仕切りの位置（詳細の欄の高さ）を覚える設定の鍵。0 かなければ、
/// メッセージに合わせる（macOS 版の `historyDetailsHeight`）。
pub const DETAILS_HEIGHT: &str = "historyDetailsHeight";

thread_local! {
    /// 詳細の仕切りをアプリが動かしている間（利用者が動かしたのと見分ける）。
    static PLACING_DETAILS: Cell<bool> = const { Cell::new(false) };
}

/// 利用者が動かした詳細の欄の高さ（なければ None）。
fn kept_details_height() -> Option<i32> {
    settings::string(DETAILS_HEIGHT)
        .and_then(|s| s.parse::<i32>().ok())
        .filter(|h| *h > 0)
}

/// 詳細の欄をメッセージの高さに合わせる（40 から右の列の半分まで。残りは欄の中でスクロール。macOS 版と同じ）。
/// 仕切りを手で動かしていたら、代わりにその位置を保つ（表示の設定の「詳細をメッセージに合わせる」で戻す）。
/// 窓が開いた直後は大きさがまだ決まっていないので、決まったフレームで合わせる。
fn fit_details(right: &gtk::Paned, details: Rc<Details>) {
    right.add_tick_callback(move |right, _| {
        if right.width() <= 0 {
            return glib::ControlFlow::Continue;
        }
        let height = match kept_details_height() {
            Some(kept) => kept,
            None => {
                let height = details.natural_height(right.width());
                height.min(right.height() / 2).max(40)
            }
        };
        if right.position() != height {
            PLACING_DETAILS.with(|p| p.set(true));
            right.set_position(height);
            PLACING_DETAILS.with(|p| p.set(false));
        }
        glib::ControlFlow::Break
    });
}

/// 詳細とファイルの間の仕切りを利用者がドラッグしたら、その位置を覚える（どのコミットでも、開き直しても保つ。
/// macOS 版と同じ）。アプリが合わせたとき・窓の大きさで動いたときは覚えない: 仕切りの上でボタンを押してから
/// 離すまでに動いたときだけ。
fn keep_details_divider(right: &gtk::Paned) {
    let dragging = Rc::new(Cell::new(false));
    // 押した・離したを、仕切り自身のドラッグより先に見る（捕まえない。捕まえた後の離すも届く）。
    let events = gtk::EventControllerLegacy::new();
    events.set_propagation_phase(gtk::PropagationPhase::Capture);
    {
        let (dragging, weak) = (dragging.clone(), right.downgrade());
        events.connect_event(move |_, event| {
            let Some(right) = weak.upgrade() else {
                return glib::Propagation::Proceed;
            };
            match event.event_type() {
                gtk::gdk::EventType::ButtonPress => {
                    // 窓の面の位置を、仕切りの部品の中の位置に。
                    let y = right
                        .native()
                        .zip(event.position())
                        .and_then(|(native, (x, y))| {
                            let (sx, sy) = native.surface_transform();
                            native
                                .compute_point(
                                    &right,
                                    &gtk::graphene::Point::new((x - sx) as f32, (y - sy) as f32),
                                )
                                .map(|p| p.y() as f64)
                        });
                    let position = right.position() as f64;
                    dragging
                        .set(y.is_some_and(|y| (position - 4.0..=position + 12.0).contains(&y)));
                }
                gtk::gdk::EventType::ButtonRelease => dragging.set(false),
                _ => {}
            }
            glib::Propagation::Proceed
        });
    }
    right.add_controller(events);
    let pending: Rc<RefCell<Option<glib::SourceId>>> = Rc::default();
    right.connect_position_notify(move |right| {
        if PLACING_DETAILS.with(Cell::get) || !right.is_mapped() || !dragging.get() {
            return;
        }
        // ドラッグの間は書かず、止まってから。
        if let Some(id) = pending.borrow_mut().take() {
            id.remove();
        }
        let (weak, slot) = (right.downgrade(), pending.clone());
        let id = glib::timeout_add_local_once(std::time::Duration::from_millis(400), move || {
            slot.borrow_mut().take();
            if let Some(right) = weak.upgrade()
                && right.position() > 0
            {
                settings::set_string(DETAILS_HEIGHT, &right.position().to_string());
            }
        });
        pending.borrow_mut().replace(id);
    });
}

/// サイドバーで選んだ項目: ページなら切り替え、ref なら History でそのコミットを選ぶ。
fn connect_sidebar(
    sidebar: &Sidebar,
    pages: &gtk::Stack,
    view: &HistoryView,
    worktrees: &Rc<worktrees::Worktrees>,
    open_conflict: Rc<dyn Fn()>,
    shaper: &Rc<historydisplay::Shaper>,
) {
    let (pages, view) = (pages.downgrade(), view.downgrade());
    let shaper = Rc::downgrade(shaper);
    let worktrees = Rc::downgrade(worktrees);
    sidebar.connect_select(move |data| {
        let (Some(pages), Some(view)) = (pages.upgrade(), view.upgrade()) else {
            return;
        };
        // Conflicts: Working Copy で最初のコンフリクトのファイルを開く（macOS 版と同じ）。
        if data.key == sidebar::CONFLICTS_KEY {
            pages.set_visible_child_name("working");
            open_conflict();
            return;
        }
        match &data.item {
            sidebar::Item::Page(Page::WorkingCopy) => pages.set_visible_child_name("working"),
            sidebar::Item::Page(Page::History) => pages.set_visible_child_name("history"),
            sidebar::Item::Page(Page::Stashes) => pages.set_visible_child_name("stashes"),
            sidebar::Item::Page(Page::RangeDiff) => pages.set_visible_child_name(rangediff::PAGE),
            sidebar::Item::Page(Page::Reflog) => pages.set_visible_child_name("reflog"),
            // 中身は Repository > Repository Settings と同じく作る（読み直してから出す）。
            sidebar::Item::Page(Page::Settings) => {
                let _ = WidgetExt::activate_action(&pages, "win.repository-settings", None);
            }
            // 選んだ worktree を書き込む先にして、その変更を見せる（フォルダがなければ何もしない）。
            sidebar::Item::Worktree(w) if w.prunable.is_none() => {
                pages.set_visible_child_name("working");
                if let Some(worktrees) = worktrees.upgrade() {
                    worktrees.edit(&w.path);
                }
            }
            _ => {}
        }
        // ブランチ・タグを選ぶと、その履歴に絞り込む（上流と分かれていれば上流も一緒に辿り、先にある・
        // 遅れているコミットを両方出す。macOS 版の `sidebar.onSelect`）。プルリクエストは、そのブランチが
        // 手元にあればその履歴に。
        let entry = match &data.item {
            sidebar::Item::Ref(e) => Some(e),
            sidebar::Item::PullRequest(_, branch) => branch.as_deref(),
            _ => None,
        };
        if let Some(e) = entry
            && let Some(shaper) = shaper.upgrade()
            && shaper.scope_to_ref(e, true)
        {
            pages.set_visible_child_name("history");
            return;
        }
        // 絞り込めなかったもの（History の準備ができていない）は、今の History にあればそのコミットを選ぶ。
        if let Some(target) = sidebar::target(data) {
            jump_to(&pages, &view, target, &Rc::new(Cell::new(0)), &Weak::new());
        }
    });
}

/// History に切り替えて、`target` のコミットを選ぶ。`pending` は終わるまで 1 つ増やしておく。今の範囲に
/// なければ、`shaper` があれば全ブランチに戻して選ぶ（macOS 版の `goTo(id:)`）。
fn jump_to(
    pages: &gtk::Stack,
    view: &HistoryView,
    target: amonhen_model::Oid,
    pending: &Rc<Cell<u32>>,
    shaper: &Weak<historydisplay::Shaper>,
) {
    pages.set_visible_child_name("history");
    select_in_history(view, target, pending, shaper);
}

/// History で `target` のコミットを選ぶ（ページは切り替えない）。今の範囲になければ、`shaper` があれば全ブランチに
/// 戻して選ぶ（macOS 版の `goTo(id:)`）。
fn select_in_history(
    view: &HistoryView,
    target: amonhen_model::Oid,
    pending: &Rc<Cell<u32>>,
    shaper: &Weak<historydisplay::Shaper>,
) {
    let Some((_, history)) = view.current() else {
        return;
    };
    // 行の索引は初回に作る（150 万コミットで 80 ms ほど）ので、裏で引く。
    let weak = view.downgrade();
    let pending = pending.clone();
    let shaper = shaper.clone();
    pending.set(pending.get() + 1);
    glib::spawn_future_local(async move {
        let generation = history.generation;
        let row = gio::spawn_blocking(move || history.row_of(&target)).await;
        pending.set(pending.get() - 1);
        let (Some(view), Ok(row)) = (weak.upgrade(), row) else {
            return;
        };
        if view.current().map(|(_, h)| h.generation) != Some(generation) {
            return;
        }
        match row {
            // 選んで中ほどに置くだけで、キーボードのフォーカスは動かさない（macOS 版と同じ）。
            Some(row) => view.select(row),
            None => {
                if let Some(shaper) = shaper.upgrade() {
                    shaper.show_all_selecting(target);
                }
            }
        }
    });
}

/// 後から入れる知らせ先（作る順の都合で、先に渡しておく）。
type Hook = Rc<std::cell::RefCell<Option<Rc<dyn Fn()>>>>;

/// History で選んだコミットの詳細と差分を、裏で読んで出す。選び直したら古い結果は捨てる。
fn connect_selection(
    view: &HistoryView,
    details: &Rc<Details>,
    files: &Rc<commitfiles::CommitDiff>,
    right: &gtk::Paned,
    pending: &Rc<Cell<u32>>,
    changed: Hook,
) {
    // History の差分は、merge なら最初の親との差分（詳細にそう書き添える）。
    details.set_first_parent_note(true);
    let loader = Rc::new(Loader {
        details: details.clone(),
        files: files.clone(),
        right: right.downgrade(),
        pending: pending.clone(),
        generation: Cell::new(0),
        shown: RefCell::default(),
    });
    // 帯で無視する空白を選び直した: 出しているコミット・選び方を読み直す（macOS 版の `setWhitespace`）。
    let weak = Rc::downgrade(&loader);
    files.connect_whitespace_changed(move || {
        if let Some(loader) = weak.upgrade() {
            loader.reload();
        }
    });
    let weak_view = view.downgrade();
    view.connect_selected(move |rows| {
        let Some(view) = weak_view.upgrade() else {
            return;
        };
        let f = changed.borrow().clone();
        if let Some(f) = f {
            f();
        }
        let Some((repo, history)) = view.current() else {
            return;
        };
        match rows {
            // 選んだ行を外して何も選んでいない（Ctrl で外した）: 詳細を消して「コミットを選ぶと…」（macOS 版と同じ）。
            [] => {
                loader.start();
                loader.shown.replace(None);
                loader
                    .files
                    .show_message(&tr!("Select a commit to see its changes."));
            }
            [row] => loader.one(repo, history, *row),
            _ => loader.many(repo, history, rows.to_vec(), PairMode::Forward),
        }
    });
}

/// 選んだコミットの詳細と差分を読む。
struct Loader {
    details: Rc<Details>,
    /// 上の帯と差分（変更ファイルは差分の見出し）。
    files: Rc<commitfiles::CommitDiff>,
    right: glib::WeakRef<gtk::Paned>,
    /// 裏で読んでいる数（`--snapshot` はなくなるまで待つ）。
    pending: Rc<Cell<u32>>,
    /// 選び直したら増やし、古い結果を捨てる。
    generation: Cell<u64>,
    /// 出しているもの（選んだ行と選び方。空白の扱いを変えて読み直すため）。
    shown: RefCell<Option<ShownRows>>,
}

/// 出しているもの（リポジトリ、History、選んだ行、選び方）。
type ShownRows = (
    Arc<Repository>,
    Arc<amonhen_core::HistorySnapshot>,
    Vec<u32>,
    PairMode,
);

impl Loader {
    /// 出しているものを、帯で選んだ空白の扱いで読み直す。
    fn reload(self: &Rc<Self>) {
        let shown = self.shown.borrow().clone();
        match shown {
            Some((repo, history, rows, _)) if rows.len() == 1 => self.one(repo, history, rows[0]),
            Some((repo, history, rows, pair)) => self.many(repo, history, rows, pair),
            None => {}
        }
    }

    fn start(&self) -> u64 {
        let g = self.next();
        self.details.clear();
        self.files.clear();
        g
    }

    /// 選び直した（古い結果は捨てる）。出している詳細と差分は、新しいものが届くまでそのまま（1 つのコミットを
    /// 選んだとき。macOS 版と同じ）。
    fn next(&self) -> u64 {
        let g = self.generation.get() + 1;
        self.generation.set(g);
        self.details.next();
        self.files.reset_stats();
        g
    }

    /// 1 つのコミット: 詳細はすぐ読めるので先に出し、時間のかかる分と差分はその後に。
    fn one(
        self: &Rc<Self>,
        repo: Arc<Repository>,
        history: Arc<amonhen_core::HistorySnapshot>,
        row: u32,
    ) {
        let Some(&id) = history.graph.ids().get(row as usize) else {
            return;
        };
        self.shown.replace(Some((
            repo.clone(),
            history.clone(),
            vec![row],
            PairMode::Forward,
        )));
        let g = self.next();
        self.pending.set(self.pending.get() + 1);
        let (this, repo_i) = (self.clone(), repo.clone());
        glib::spawn_future_local(async move {
            let info =
                gio::spawn_blocking(move || repo_i.commit_info(&id).map_err(|e| e.to_string()))
                    .await;
            this.pending.set(this.pending.get() - 1);
            if this.generation.get() != g {
                return;
            }
            measure::select_mark("select: commit info");
            match info {
                Ok(Ok(info)) => {
                    this.details.show(&info);
                    this.fit();
                    measure::select_mark("select: → header shown");
                }
                Ok(Err(e)) => eprintln!("コミットの詳細を読めない: {e}"),
                Err(_) => {}
            }
        });
        // 時間のかかる分（署名の検証・子・含むブランチとタグなど）。
        self.pending.set(self.pending.get() + 1);
        let (this, repo_e) = (self.clone(), repo.clone());
        glib::spawn_future_local(async move {
            let extras =
                gio::spawn_blocking(move || repo_e.commit_extras(&id).map_err(|e| e.to_string()))
                    .await;
            this.pending.set(this.pending.get() - 1);
            if this.generation.get() != g {
                return;
            }
            match extras {
                Ok(Ok(extras)) => {
                    // 詳細より先に届いたら、詳細が出たときに足す。
                    this.details.show_extras(&extras);
                    this.files.set_stats(&extras);
                    this.fit();
                }
                Ok(Err(e)) => eprintln!("コミットの詳細を読めない: {e}"),
                Err(_) => {}
            }
        });
        self.diff(repo, history, vec![row], PairMode::Forward, g, |_| {});
    }

    /// 複数のコミット: 選び方の見出しを出し、`selection_diff` の差分を読む。
    fn many(
        self: &Rc<Self>,
        repo: Arc<Repository>,
        history: Arc<amonhen_core::HistorySnapshot>,
        rows: Vec<u32>,
        pair: PairMode,
    ) {
        let g = self.start();
        self.shown
            .replace(Some((repo.clone(), history.clone(), rows.clone(), pair)));
        self.files.show_message(&tr!("Loading the diff…"));
        let weak = Rc::downgrade(self);
        let (r, h, rs) = (repo.clone(), history.clone(), rows.clone());
        let on_pair: Rc<dyn Fn(PairMode)> = Rc::new(move |mode| {
            if let Some(this) = weak.upgrade() {
                this.many(r.clone(), h.clone(), rs.clone(), mode);
            }
        });
        self.details
            .show_selection(rows.len(), None, pair, &[], on_pair.clone());
        // 各コミットの 1 行（短い ID・件名・作者）は、差分を待たずに出す（差分の取り方の説明は、差分を読んでから。
        // macOS 版と同じ）。
        let ids: Vec<amonhen_model::Oid> = rows
            .iter()
            .filter_map(|&r| history.graph.ids().get(r as usize).copied())
            .collect();
        let count = rows.len();
        // 届いたもの（差分の取り方、各コミットの 1 行）。どちらが先に届いても、届いた分で見出しを出し直す。
        type Shown = (Option<String>, Vec<(String, String, String)>);
        let shown: Rc<std::cell::RefCell<Shown>> = Rc::default();
        let render = {
            let (this, shown, on_pair) = (self.clone(), shown.clone(), on_pair.clone());
            Rc::new(move || {
                if this.generation.get() != g {
                    return;
                }
                let (kind, texts) = shown.borrow().clone();
                this.details
                    .show_selection(count, kind.as_deref(), pair, &texts, on_pair.clone());
                this.fit();
            })
        };
        self.pending.set(self.pending.get() + 1);
        let (this, repo_t, shown_t, render_t) =
            (self.clone(), repo.clone(), shown.clone(), render.clone());
        glib::spawn_future_local(async move {
            let texts = gio::spawn_blocking(move || {
                let texts = repo_t.commit_texts(&ids).unwrap_or_default();
                let mailmap = repo_t.mailmap();
                ids.iter()
                    .zip(&texts)
                    .map(|(id, t)| {
                        (
                            id.to_string()[..8].to_owned(),
                            String::from_utf8_lossy(t.subject()).into_owned(),
                            String::from_utf8_lossy(&t.author(mailmap.as_deref()).name)
                                .into_owned(),
                        )
                    })
                    .collect::<Vec<_>>()
            })
            .await
            .unwrap_or_default();
            this.pending.set(this.pending.get() - 1);
            shown_t.borrow_mut().1 = texts;
            render_t();
        });
        self.diff(repo, history, rows, pair, g, move |kind| {
            shown.borrow_mut().0 = Some(kind.to_owned());
            render();
        });
    }

    /// 選んだ行の差分を読んで出す。読めたら `then(選び方)` を呼ぶ（`range`・`pair`・`each`。読めなければ
    /// `failed`）。
    fn diff(
        self: &Rc<Self>,
        repo: Arc<Repository>,
        history: Arc<amonhen_core::HistorySnapshot>,
        rows: Vec<u32>,
        pair: PairMode,
        g: u64,
        then: impl FnOnce(&str) + 'static,
    ) {
        self.pending.set(self.pending.get() + 1);
        let this = self.clone();
        // 「すべてのファイル」で木を読むコミット（1 つのコミットを選んだときだけ）。
        let commit = match rows[..] {
            [row] => history.graph.ids().get(row as usize).copied(),
            _ => None,
        };
        let whitespace = self.files.whitespace();
        glib::spawn_future_local(async move {
            let started = std::time::Instant::now();
            let result = gio::spawn_blocking(move || {
                // 1 つのコミット（ファイルの多いコミットは、開いたファイルの差分をそのときに取る）。
                if let [row] = rows[..] {
                    return commitfiles::Prepared::commit(&repo, &history, row, whitespace)
                        .map(|prepared| ("range", prepared));
                }
                let (selection, stacked) = repo
                    .selection_diff_ws(&history, &rows, pair, whitespace)
                    .map_err(|e| e.to_string())?;
                let kind = match selection {
                    amonhen_core::Selection::Range { .. } => "range",
                    amonhen_core::Selection::Pair { .. } => "pair",
                    amonhen_core::Selection::Each(_) => "each",
                };
                // プレビューの画像と VectorDrawable の資源を読む、差分の前と後のコミット（とびとびならファイルごと）。
                let sides = match selection {
                    amonhen_core::Selection::Range { base, tip, .. } => Some((base, tip)),
                    amonhen_core::Selection::Pair { from, to } => Some(match pair {
                        PairMode::Reverse => (Some(to), from),
                        PairMode::MergeBase => (None, to),
                        _ => (Some(from), to),
                    }),
                    amonhen_core::Selection::Each(_) => None,
                };
                let prepared = commitfiles::Prepared::new(stacked, Some(repo), None);
                let prepared = match sides {
                    Some(sides) => prepared.with_sides(sides),
                    None => prepared,
                };
                Ok::<_, String>((kind, prepared))
            })
            .await;
            this.pending.set(this.pending.get() - 1);
            if this.generation.get() != g {
                return;
            }
            let loaded = started.elapsed().as_secs_f64() * 1000.0;
            measure::select_add("select: changed files and diff (core)", loaded);
            match result {
                Ok(Ok((kind, prepared))) => {
                    activity::record(&tr!("Load diff"), loaded);
                    this.files.show(prepared, commit);
                    then(kind);
                }
                Ok(Err(e)) => {
                    eprintln!("差分を読めない: {e}");
                    this.files.show_message(&tr!("Couldn’t load the diff"));
                    // 複数のコミットの見出しも「読めない」にする（macOS 版と同じ）。
                    then("failed");
                }
                Err(_) => {}
            }
            measure::select_shown();
        });
    }

    fn fit(&self) {
        if let Some(right) = self.right.upgrade() {
            fit_details(&right, self.details.clone());
        }
    }
}

enum Event {
    History(Arc<Repository>, Arc<amonhen_core::HistorySnapshot>),
    Refs(Arc<amonhen_core::RefsSnapshot>),
    /// status を読み直した（どの worktree のものか、中身）。
    Status(Arc<Repository>, Arc<amonhen_core::StatusSnapshot>),
    /// 書き込む先の worktree で ref か HEAD が動いた（History・ref・status を読み直す）。
    Reload,
    /// 開いたリポジトリの index か作業ツリーが変わった（前のタブなら status を読み直す）。
    StatusDirty(Arc<Repository>),
    /// Activity の Events に出す出来事（リポジトリの名前、内容）。
    Note(String, String),
    /// リポジトリの変化の知らせ（リポジトリの名前、内容、作業ツリーか index が変わったか）。Events に出す。
    Changed(String, String, bool),
    /// Activity の Performance に出す時間（項目、ms）。
    Timing(&'static str, f64),
    /// History を読めなかった（読んだリポジトリ、エラー、開いて最初の読み込みか）。
    Failed(Arc<Repository>, String, bool),
    /// リポジトリを開けた（つながった）。
    Opened,
    /// リポジトリを開けなかった（つなげなかった）。
    OpenFailed(String),
    /// mailmap（`.mailmap`・`log.mailmap`・`mailmap.file`）が変わった（作者名を出し直す）。
    MailmapChanged,
    /// 設定だけが変わった（外での `git sparse-checkout`・`git maintenance` など。ref の読み直しとは別に、
    /// リポジトリの形を読み直す）。
    ConfigChanged,
    /// daemon・SSH 越しに初めて読んでいる間の、受け取ったバイト数。
    Received(u64),
}

/// ページの切り替え（`pages`）の名前のページ。Range Diff は開いたときの範囲を持たないので、出し直さない（None）。
fn page_of(name: &str) -> Option<Page> {
    match name {
        "history" => Some(Page::History),
        "working" => Some(Page::WorkingCopy),
        "stashes" => Some(Page::Stashes),
        "reflog" => Some(Page::Reflog),
        "settings" => Some(Page::Settings),
        _ => None,
    }
}

fn repo_name(repo: &Repository) -> String {
    repo.paths()
        .workdir
        .as_deref()
        .and_then(|p| p.file_name())
        .map(|n| n.to_string_lossy().into_owned())
        .unwrap_or_default()
}

/// 詳細に出しているコミットの、すぐ読める分（作者名など）を読み直して出し直す。
fn reload_details_info(details: &Rc<Details>, repo: Arc<Repository>) {
    let Some(oid) = details.oid() else { return };
    let Some(id) = amonhen_model::Oid::from_hex(&oid) else {
        return;
    };
    let details = details.clone();
    glib::spawn_future_local(async move {
        let info = gio::spawn_blocking(move || repo.commit_info(&id)).await;
        if let Ok(Ok(info)) = info
            && details.oid().as_deref() == Some(oid.as_str())
            && !details.shows_info(&info)
        {
            details.show(&info);
            // Refs の行が増えた・減ったなら、欄の高さも中身に合わせ直す（macOS 版の `renderHeader`）。
            if let Some(paned) = details.root.parent().and_downcast::<gtk::Paned>() {
                fit_details(&paned, details.clone());
            }
        }
    });
}

/// History と ref を読み直して知らせる（裏のスレッドで呼ぶ）。`first` は開いて最初の読み込み（読めなければ
/// 知らせを出す。後の読み直しの失敗は出さない。macOS 版と同じ）。
fn reload_history(repo: &Arc<Repository>, tx: &async_channel::Sender<Event>, first: bool) {
    let started = std::time::Instant::now();
    let loaded = repo.load_history();
    let _ = tx.send_blocking(Event::Timing(
        "Reload History",
        started.elapsed().as_secs_f64() * 1000.0,
    ));
    match loaded {
        Ok(history) => {
            let _ = tx.send_blocking(Event::History(repo.clone(), history));
        }
        Err(e) => {
            let _ = tx.send_blocking(Event::Failed(repo.clone(), e.to_string(), first));
        }
    }
    if let Ok(refs) = repo.load_refs() {
        let _ = tx.send_blocking(Event::Refs(refs));
    }
}

/// commit-graph を裏で最新にする（Settings > Performance で選んでいれば。fetch・pull の後。macOS 版の
/// `updateCommitGraph`）。書き足しは増えたコミットの数に比例する。書いている間に呼ばれたら、終わってからもう一度。
#[derive(Default)]
struct CommitGraph {
    running: Cell<bool>,
    again: Cell<bool>,
}

impl CommitGraph {
    fn update(self: &Rc<Self>, repo: Arc<Repository>) {
        if !settings::bool(settings::WRITE_COMMIT_GRAPH) {
            return;
        }
        if self.running.get() {
            self.again.set(true);
            return;
        }
        self.running.set(true);
        let this = self.clone();
        glib::spawn_future_local(async move {
            let r = repo.clone();
            match gio::spawn_blocking(move || r.update_commit_graph()).await {
                Ok(Ok(true)) => eprintln!("commit-graph を書き出した"),
                Ok(Ok(false)) | Err(_) => {}
                Ok(Err(e)) => eprintln!("commit-graph を書き出せない: {e}"),
            }
            this.running.set(false);
            if this.again.replace(false) {
                this.update(repo);
            }
        });
    }
}

/// status を読み直して知らせる（裏のスレッドで呼ぶ）。
fn reload_status(repo: &Arc<Repository>, tx: &async_channel::Sender<Event>) {
    let started = std::time::Instant::now();
    let loaded = repo.load_status();
    let _ = tx.send_blocking(Event::Timing(
        "Reload status",
        started.elapsed().as_secs_f64() * 1000.0,
    ));
    match loaded {
        Ok(snapshot) => {
            let _ = tx.send_blocking(Event::Status(repo.clone(), snapshot));
        }
        Err(e) => eprintln!("status を読めない: {e}"),
    }
}

/// 裏のスレッドで開いて読み、変化を見張って読み直す。`changed` は見張りの知らせ（[`STOP`] で終わる）。
fn load(
    path: PathBuf,
    order: amonhen_model::HistoryOrder,
    tx: async_channel::Sender<Event>,
    changed_tx: std::sync::mpsc::Sender<u32>,
    changed_rx: std::sync::mpsc::Receiver<u32>,
) {
    let repo = match open(&path) {
        Ok(repo) => Arc::new(repo),
        Err(e) => {
            let _ = tx.send_blocking(Event::OpenFailed(e));
            return;
        }
    };
    let _ = tx.send_blocking(Event::Opened);
    // Settings > Performance: commit-graph がなければ書き出し、あれば増えた分を書き足す（daemon・SSH 越しなら
    // 向こうで。macOS 版と同じ）。fetch・pull の後は `CommitGraph` が書き足す。
    if settings::bool(settings::WRITE_COMMIT_GRAPH) {
        let repo = repo.clone();
        std::thread::spawn(move || match repo.update_commit_graph() {
            Ok(true) => eprintln!("commit-graph を書き出した"),
            Ok(false) => {}
            Err(e) => eprintln!("commit-graph を書き出せない: {e}"),
        });
    }
    // 並び順は読む前にコアへ（既定の日付順なら何もしない）。
    if order != amonhen_model::HistoryOrder::Date
        && let Err(e) = repo.set_history_order(order)
    {
        eprintln!("History の並び順を変えられない: {e}");
    }
    // 前回の History をすぐ出してから、最新にする。
    let cached = repo.load_cached_history();
    let has_cache = cached.is_some();
    if let Some(cached) = cached {
        let _ = tx.send_blocking(Event::History(repo.clone(), cached));
    }
    // daemon・SSH 越しでキャッシュがなければ、読み終えるまで受け取った量を知らせる（数十 MB で数秒かかる）。
    let receiving = Arc::new(std::sync::atomic::AtomicBool::new(
        !has_cache && repo.connection_state().is_some(),
    ));
    if receiving.load(std::sync::atomic::Ordering::Relaxed) {
        let (repo, tx, receiving) = (repo.clone(), tx.clone(), receiving.clone());
        std::thread::spawn(move || {
            while receiving.load(std::sync::atomic::Ordering::Relaxed) {
                std::thread::sleep(std::time::Duration::from_millis(250));
                let Some(state) = repo.connection_state() else {
                    return;
                };
                if !receiving.load(std::sync::atomic::Ordering::Relaxed)
                    || tx.send_blocking(Event::Received(state.received)).is_err()
                {
                    return;
                }
            }
        });
    }
    let status = |repo: &Arc<Repository>| reload_status(repo, &tx);
    let reload = |repo: &Arc<Repository>| reload_history(repo, &tx, false);
    reload_history(&repo, &tx, true);
    receiving.store(false, std::sync::atomic::Ordering::Relaxed);
    status(&repo);
    // 最後に見た mailmap の指紋（変わったら作者名を出し直す）。
    let mut mailmap = repo.mailmap_fingerprint();

    // ref が変わったら History を、index か作業ツリーが変わったら status を読み直す。知らせは監視の
    // スレッド（daemon 越しなら daemon の知らせ）から来るので、このスレッドで受けて読む。
    let remote_tx = changed_tx.clone();
    let remote = repo.subscribe_changes(Box::new(move |bits| {
        let _ = remote_tx.send(bits);
    }));
    let _watcher = if remote {
        None
    } else {
        match amonhen_watch::Watcher::new(repo.paths(), move |changes| {
            let _ = changed_tx.send(changes.0);
        }) {
            Ok(w) => Some(w),
            Err(e) => {
                eprintln!("リポジトリを見張れない: {e}");
                return;
            }
        }
    };
    use amonhen_watch::Changes;
    while let Ok(mut bits) = changed_rx.recv() {
        // まとめて来た知らせは 1 回の読み直しにする。
        while let Ok(more) = changed_rx.try_recv() {
            bits |= more;
        }
        if bits & STOP == STOP || tx.is_closed() {
            return;
        }
        let changes = Changes(bits & !REFRESH);
        let logged = if bits & REFRESH != 0 {
            Changes(Changes::REFS.0 | Changes::INDEX.0 | Changes::WORKTREE.0 | Changes::CONFIG.0)
        } else {
            changes
        };
        let mut what = Vec::new();
        for (bit, name) in [
            (Changes::REFS, "ref".to_owned()),
            (Changes::INDEX, "index".to_owned()),
            (Changes::WORKTREE, tr!("working tree")),
            (Changes::CONFIG, tr!("config")),
        ] {
            if logged.contains(bit) {
                what.push(name);
            }
        }
        if !what.is_empty() {
            // 裏のタブかは受け手が見る（作業ツリーの読み直しは前に出るまで待つ）。
            let worktree = logged.contains(Changes::INDEX) || logged.contains(Changes::WORKTREE);
            let text = tr!("Changed: {what}", what = what.join(&tr!(", ")));
            let _ = tx.send_blocking(Event::Changed(repo_name(&repo), text, worktree));
        }
        // `.mailmap`（作業ツリー・HEAD の）や `log.mailmap`・`mailmap.file` が変わったかもしれない（macOS 版と同じく、
        // 変化のたびに指紋を比べる）。
        let now = repo.mailmap_fingerprint();
        if now != mailmap {
            mailmap = now;
            let text = tr!("The mailmap changed. Showing the names again.");
            let _ = tx.send_blocking(Event::Note(repo_name(&repo), text));
            let _ = tx.send_blocking(Event::MailmapChanged);
        }
        if changes.contains(Changes::REFS) {
            reload(&repo);
        } else if changes.contains(Changes::CONFIG)
            && let Ok(refs) = repo.load_refs()
        {
            // 設定が変わった（外での `git remote add`・上流の付け替えなど）: ref を読み直す（リモートと上流、
            // GitHub も。macOS 版と同じ）。
            let _ = tx.send_blocking(Event::Refs(refs));
        }
        if changes.contains(Changes::REFS) || changes.contains(Changes::CONFIG) {
            // partial clone と sparse checkout は設定で、リポジトリの設定のページのブランチ・リモートは ref でも
            // 変わる（macOS 版と同じ）。
            let _ = tx.send_blocking(Event::ConfigChanged);
        }
        if changes.contains(Changes::REFS)
            || changes.contains(Changes::INDEX)
            || changes.contains(Changes::WORKTREE)
        {
            let _ = tx.send_blocking(Event::StatusDirty(repo.clone()));
        }
    }
}

fn after_first_show(
    window: &gtk::ApplicationWindow,
    view: &HistoryView,
    pending: &Rc<Cell<u32>>,
    args: &Args,
) {
    let pending = pending.clone();
    let settings_shown = args.settings.is_some();
    let activity_shown = args.activity.is_some();
    let merge_shown = args.merge_editor.is_some();
    // 並べ直しを待って撮るのを延ばした回数（50 ms ごと。5 秒で諦めて撮る）。
    let waits = Rc::new(Cell::new(0u32));
    if let Some(png) = args.snapshot.clone() {
        // 見えている行が読めて、レーンが落ち着くまで待ってから撮る。
        glib::timeout_add_local(
            std::time::Duration::from_millis(50),
            glib::clone!(
                #[weak]
                window,
                #[weak]
                view,
                #[upgrade_or]
                glib::ControlFlow::Break,
                move || {
                    // 後ろのタブ（`--tab`）も読み終えるまで待つ（タブの名前の ●↑↓）。
                    if (view.is_mapped() && !view.is_settled())
                        || pending.get() > 0
                        || assist::is_busy()
                        || markdownview::diagrams_pending()
                        || tabs::host_of(&window).is_some_and(|h| !h.idle())
                    {
                        return glib::ControlFlow::Continue;
                    }
                    // 別の窓（Blame など）を開いていれば、そちらを撮る。
                    // その窓にさらにシートが付いていれば、いちばん前のものを撮る。
                    let on = |parent: &gtk::Window| {
                        gtk::Window::list_toplevels()
                            .into_iter()
                            .filter_map(|w| w.downcast::<gtk::Window>().ok())
                            .find(|w| w.is_visible() && w.transient_for().as_ref() == Some(parent))
                    };
                    // `--settings`・`--activity` なら、その窓（どの窓のものでもない）から。
                    // `--merge-editor` なら、別の窓に開いたマージエディタ（開くまで待つ）。
                    if merge_shown && merge::any_window().is_none() && waits.get() < 100 {
                        waits.set(waits.get() + 1);
                        return glib::ControlFlow::Continue;
                    }
                    let mut target: gtk::Window = settings::window()
                        .filter(|_| settings_shown)
                        .or_else(|| activity::Activity::window().filter(|_| activity_shown))
                        .or_else(|| merge::any_window().filter(|_| merge_shown))
                        .unwrap_or_else(|| window.clone().upcast());
                    while let Some(front) = on(&target) {
                        target = front;
                    }
                    // 読み終えた直後は、まだ並べ直しを待っている部品がある（Markdown の表・画像を埋め込んだ
                    // 文字の欄など）。そのまま撮ると、その部品から上が描けずに窓の地だけになるので、並べ終えるまで待つ。
                    if !laid_out(&target) && waits.get() < 100 {
                        waits.set(waits.get() + 1);
                        return glib::ControlFlow::Continue;
                    }
                    match snapshot(&target, &png) {
                        Ok(()) => eprintln!("{}", png.display()),
                        Err(e) => eprintln!("撮れない: {e}"),
                    }
                    window.close();
                    // Settings・Activity・マージエディタの窓はどの窓のものでもないので、残すとアプリが終わらない。
                    // マージエディタは、開いたときの自動の解決で Result が変わっていても確かめずに閉じる。
                    for other in [settings::window(), activity::Activity::window()]
                        .into_iter()
                        .flatten()
                    {
                        other.close();
                    }
                    if let Some(merge) = merge::any_window() {
                        merge.destroy();
                    }
                    glib::ControlFlow::Break
                }
            ),
        );
    } else if args.measure_scroll {
        let rows = args.scroll_rows.unwrap_or(measure::ROWS_PER_FRAME);
        measure::scroll(window, view, rows);
    } else if args.measure_merge_scroll {
        // マージエディタを開いて読み終えてから（`--merge-editor` は開いた後しばらく待つ）。
        let rows = args.scroll_rows.unwrap_or(3.0);
        let (w, v) = (window.downgrade(), view.downgrade());
        glib::timeout_add_local(std::time::Duration::from_millis(50), move || {
            let (Some(window), Some(view)) = (w.upgrade(), v.upgrade()) else {
                return glib::ControlFlow::Break;
            };
            if (view.is_mapped() && !view.is_settled())
                || pending.get() > 0
                || merge::any_window().is_none()
            {
                return glib::ControlFlow::Continue;
            }
            measure::merge_scroll(&window, rows);
            glib::ControlFlow::Break
        });
    } else if args.measure_diff_scroll {
        // 差分を読み終えてから（`--snapshot` と同じく、読んでいるものがなくなるまで待つ）。
        let rows = args.scroll_rows.unwrap_or(3.0);
        let (w, v) = (window.downgrade(), view.downgrade());
        glib::timeout_add_local(std::time::Duration::from_millis(50), move || {
            let (Some(window), Some(view)) = (w.upgrade(), v.upgrade()) else {
                return glib::ControlFlow::Break;
            };
            if (view.is_mapped() && !view.is_settled()) || pending.get() > 0 {
                return glib::ControlFlow::Continue;
            }
            measure::diff_scroll(&window, rows);
            glib::ControlFlow::Break
        });
    } else if let Some(count) = args.measure_select {
        // 先頭の行を選び終えてから（macOS 版は 1 秒待つ）。
        let (w, v) = (window.downgrade(), view.downgrade());
        glib::timeout_add_local_once(std::time::Duration::from_secs(1), move || {
            if let (Some(w), Some(v)) = (w.upgrade(), v.upgrade()) {
                measure::select(&w, &v, count);
            }
        });
    }
}

/// 窓の背景の色（テーマの色の名前はテーマによって違う。どれもなければ白）。
#[allow(deprecated)]
fn window_background(window: &gtk::Window) -> gtk::gdk::RGBA {
    let style = window.style_context();
    ["window_bg_color", "theme_bg_color", "bg_color"]
        .iter()
        .find_map(|name| style.lookup_color(name))
        .unwrap_or(gtk::gdk::RGBA::WHITE)
}

/// `font` を `base` の大きさの `factor` 倍にする。大きさがピクセルで決まっている（Ubuntu など）なら、
/// ポイントに読み替えずにピクセルのまま縮める。
pub fn scale_font(
    font: &mut gtk::pango::FontDescription,
    base: &gtk::pango::FontDescription,
    factor: f64,
) {
    let size = base.size() as f64 * factor;
    if base.is_size_absolute() {
        font.set_absolute_size(size);
    } else {
        font.set_size(size as i32);
    }
}

/// 一覧の行を 1 行おきに薄く塗る（macOS 版の表の交互の背景）。セルを結ぶとき（bind）に呼ぶと、`item` の
/// セルを入れた行（`row`）に、奇数の位置なら `zebra-odd` を付ける（行が足されたり畳まれたりして位置が変わった
/// ときも付け直す）。一覧には `zebra` を付けておく（色は `menu::install_css`）。
///
/// 行を触るのは後で。bind のときの行はまだ一覧に入っておらず（floating）、そこで親をたどると参照を取って
/// 行を壊す（GTK 4.14 で落ちた）。
pub fn stripe_rows(item: &gtk::ListItem) {
    const WATCHED: &str = "amonhen-zebra";
    // SAFETY: この鍵には `bool` だけを入れる。
    if unsafe { item.data::<bool>(WATCHED) }.is_none() {
        unsafe { item.set_data(WATCHED, true) };
        item.connect_position_notify(stripe_later);
    }
    stripe_later(item);
}

fn stripe_later(item: &gtk::ListItem) {
    let item = item.downgrade();
    glib::idle_add_local_once(move || {
        let Some(item) = item.upgrade() else {
            return;
        };
        let odd = item.position() != gtk::INVALID_LIST_POSITION && item.position() % 2 == 1;
        let mut widget = item.child();
        while let Some(w) = widget {
            if w.css_name() == "row" {
                if odd {
                    w.add_css_class("zebra-odd");
                } else {
                    w.remove_css_class("zebra-odd");
                }
                return;
            }
            widget = w.parent();
        }
    });
}

/// `widget` の下の、見えている popover。
fn collect_popovers(widget: &gtk::Widget, out: &mut Vec<gtk::Popover>) {
    let mut child = widget.first_child();
    while let Some(c) = child {
        match c.downcast_ref::<gtk::Popover>() {
            Some(p) if p.is_visible() && p.is_mapped() => out.push(p.clone()),
            _ => collect_popovers(&c, out),
        }
        child = c.next_sibling();
    }
}

/// 窓の部品を描けるか（大きさが決まっているか）。並べ直しを待っている部品を描いても何も出ない（GTK はその部品から
/// 下を飛ばす）ので、撮る前に確かめる。見えていて大きさのある部品が、何も描かなければ false。
pub fn laid_out(window: &gtk::Window) -> bool {
    let mut child = window.first_child();
    while let Some(widget) = child {
        if widget.is_mapped() && widget.width() > 0 && widget.height() > 0 {
            let probe = gtk::Snapshot::new();
            gtk::WidgetPaintable::new(Some(&widget)).snapshot(
                &probe,
                widget.width() as f64,
                widget.height() as f64,
            );
            if probe.to_node().is_none() {
                return false;
            }
        }
        child = widget.next_sibling();
    }
    true
}

/// 窓の中身を PNG にする。
fn snapshot(window: &gtk::Window, png: &Path) -> Result<(), String> {
    let (w, h) = (window.width() as f32, window.height() as f32);
    let scale = window.scale_factor() as f32;
    // 窓そのものの paintable は空になるので、窓の部品（見出しと中身）を順に描く。
    let snap = gtk::Snapshot::new();
    snap.scale(scale, scale);
    // 窓の背景（CSS で窓そのものに描く色・画像・1 枚の地。部品を順に描くだけでは入らない）。
    if !backdrop::snapshot_background(window, &snap, w, h) {
        snap.append_color(
            &window_background(window),
            &graphene::Rect::new(0.0, 0.0, w, h),
        );
    }
    let mut child = window.first_child();
    while let Some(widget) = child {
        if let Some(bounds) = widget.compute_bounds(window) {
            let paintable = gtk::WidgetPaintable::new(Some(&widget));
            snap.save();
            snap.translate(&bounds.top_left());
            paintable.snapshot(&snap, bounds.width() as f64, bounds.height() as f64);
            snap.restore();
        }
        child = widget.next_sibling();
    }
    // 開いているメニュー（popover）は別の面に描かれるので、上に重ねる。
    let mut popovers = Vec::new();
    collect_popovers(window.upcast_ref(), &mut popovers);
    for popover in popovers {
        if let Some(bounds) = popover.compute_bounds(window) {
            let paintable = gtk::WidgetPaintable::new(Some(&popover));
            snap.save();
            snap.translate(&bounds.top_left());
            paintable.snapshot(&snap, bounds.width() as f64, bounds.height() as f64);
            snap.restore();
        }
    }
    let node = snap.to_node().ok_or("描くものがない")?;
    let renderer = window.renderer().ok_or("renderer がない")?;
    let texture = renderer.render_texture(
        node,
        Some(&graphene::Rect::new(0.0, 0.0, w * scale, h * scale)),
    );
    texture.save_to_png(png).map_err(|e| e.to_string())
}

/// File History の「この版に戻す…」: 作業ツリーのファイルを、そのコミットの版に戻す（macOS 版と同じ）。
fn restorer(actions: &std::rc::Weak<Actions>) -> Option<filetools::Restore> {
    let a = actions.clone();
    Some(Rc::new(move |path: &str, commit: &str| {
        if let Some(actions) = a.upgrade() {
            restoresheet::ask(&actions, path, vec![path.to_owned()], commit, false);
        }
    }))
}

#[cfg(test)]
mod tests {
    use std::ffi::OsStr;
    use std::path::{Path, PathBuf};

    #[test]
    fn resolves_outside_locations() {
        let cwd = Some(Path::new("/work"));
        let at = |a: &str| super::outside_location(OsStr::new(a), cwd);
        assert_eq!(at("repo"), PathBuf::from("/work/repo"));
        assert_eq!(at("/abs/repo"), PathBuf::from("/abs/repo"));
        assert_eq!(at("ssh://host/~/x"), PathBuf::from("ssh://host/~/x"));
        assert_eq!(at("daemon:/x"), PathBuf::from("daemon:/x"));
    }

    #[test]
    fn reconnecting_keeps_the_shown_page() {
        use super::{Page, page_of};
        // ページの切り替えの名前は、ページを足したときのもの。
        assert_eq!(page_of("working"), Some(Page::WorkingCopy));
        assert_eq!(page_of("reflog"), Some(Page::Reflog));
        assert_eq!(page_of("stashes"), Some(Page::Stashes));
        assert_eq!(page_of("settings"), Some(Page::Settings));
        assert_eq!(page_of("history"), Some(Page::History));
        assert_eq!(page_of(crate::rangediff::PAGE), None);
    }
}
