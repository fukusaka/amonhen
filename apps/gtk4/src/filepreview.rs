//! Working Copy と History の変更のファイルのプレビュー（macOS 版の `WorkingPreview`）。History の「すべての
//! ファイル」と同じ見せ方（整形した Markdown・SVG の絵とモバイル・VectorDrawable の絵）に、変えたファイルの差分の
//! プレビューを足したもの。変えた Markdown は後を整形して変わったブロックに印を付け（`markdownview::diff_view`）、
//! 変えた SVG・VectorDrawable・Markdown の中の図は、前後の絵を画像と同じ 4 つの比べ方で比べる。
//!
//! 見せ方の切り替え（Diff と Preview など）の選びは種類ごとに覚える（アプリの設定。Working Copy と History の変更で
//! 同じもの）。

use std::cell::Cell;
use std::collections::HashMap;
use std::rc::Rc;
use std::sync::Arc;

use amonhen_core::markdown::Block;
use amonhen_core::markdown::diff::Marked;
use amonhen_model::tr;
use gtk::prelude::*;
use gtk::{gdk, glib};

use crate::imagediff::{self, Mode};

/// プレビューのある種類。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Kind {
    Markdown,
    Svg,
    /// Android の VectorDrawable（`.xml` で、中身の根が `<vector>` のときだけ。中身を見て確かめる）。
    Drawable,
}

/// `path` のプレビューの種類（`.xml` はまだ中身を見ていないので VectorDrawable の候補）。
pub fn kind(path: &str) -> Option<Kind> {
    if amonhen_core::markdown::is_markdown(path) {
        Some(Kind::Markdown)
    } else if imagediff::is_svg(path) {
        Some(Kind::Svg)
    } else if amonhen_core::vectordrawable::is_xml(path) {
        Some(Kind::Drawable)
    } else {
        None
    }
}

/// 選びを覚える設定の鍵（macOS 版と同じ名前）と、その値。
const MARKDOWN_VIEW: &str = "workingCopyMarkdownView";
const DRAWABLE_VIEW: &str = "workingCopyDrawableView";
const SVG_VIEW: &str = "workingCopySVGView";

impl Kind {
    fn key(self) -> &'static str {
        match self {
            Kind::Markdown => MARKDOWN_VIEW,
            Kind::Drawable => DRAWABLE_VIEW,
            Kind::Svg => SVG_VIEW,
        }
    }

    /// 選びの値（切り替えの項目の順）。
    fn values(self) -> &'static [&'static str] {
        match self {
            Kind::Markdown => &["diff", "preview"],
            Kind::Drawable => &["diff", "picture"],
            Kind::Svg => &["text", "picture", "mobile"],
        }
    }

    /// 切り替えの項目（名前とツールチップ）。`changed` なら最初の項目は「Diff」（変えていないファイルは「Text」）。
    fn items(self, changed: bool) -> Vec<(String, String)> {
        let text = if changed { tr!("Diff") } else { tr!("Text") };
        match self {
            Kind::Markdown => vec![
                (text, tr!("Show the Markdown source")),
                (tr!("Preview"), tr!("Show the Markdown formatted")),
            ],
            Kind::Drawable => vec![
                (text, tr!("Show the XML source")),
                (tr!("Picture"), tr!("Draw the VectorDrawable")),
            ],
            Kind::Svg => vec![
                (text, tr!("Show the SVG source")),
                (tr!("Picture"), tr!("Draw the SVG")),
                (
                    tr!("Mobile"),
                    tr!(
                        "Check for mobile: list what breaks on Android, iOS, Flutter and React Native"
                    ),
                ),
            ],
        }
    }
}

/// 選びを覚える設定の鍵か（変わったら出しているプレビューを作り直す）。
pub fn is_choice_key(key: &str) -> bool {
    [MARKDOWN_VIEW, DRAWABLE_VIEW, SVG_VIEW].contains(&key)
}

/// 覚えている選び（項目の番号。既定はプレビュー＝1）。
pub fn choice(kind: Kind) -> usize {
    let values = kind.values();
    crate::settings::string(kind.key())
        .and_then(|v| values.iter().position(|x| *x == v))
        .unwrap_or(1)
}

/// 選びを覚える。
pub fn set_choice(kind: Kind, index: usize) {
    if let Some(value) = kind.values().get(index) {
        crate::settings::set_string(kind.key(), value);
    }
}

/// 今の選びでは、プレビューでなくテキスト（差分・中身）を見せるか。
pub fn wants_text(kind: Kind) -> bool {
    choice(kind) == 0
}

/// SVG をモバイルで見るか。
pub fn svg_mobile() -> bool {
    choice(Kind::Svg) == 2
}

/// 見せ方の切り替え（小さなつないだボタン）。選び直すと覚えて `on_change`。
pub fn switch(kind: Kind, changed: bool, on_change: Rc<dyn Fn()>) -> gtk::Widget {
    let group = gtk::Box::new(gtk::Orientation::Horizontal, 0);
    group.add_css_class("linked");
    group.add_css_class("small-pushes");
    group.set_valign(gtk::Align::Center);
    let current = choice(kind);
    let mut first: Option<gtk::ToggleButton> = None;
    for (i, (title, tip)) in kind.items(changed).into_iter().enumerate() {
        let button = gtk::ToggleButton::with_label(&title);
        button.set_tooltip_text(Some(&tip));
        button.set_focus_on_click(false);
        if let Some(first) = &first {
            button.set_group(Some(first));
        }
        button.set_active(i == current);
        let on_change = on_change.clone();
        button.connect_toggled(move |b| {
            if b.is_active() && choice(kind) != i {
                set_choice(kind, i);
                on_change();
            }
        });
        group.append(&button);
        first.get_or_insert(button);
    }
    group.upcast()
}

/// モバイルで見る部品の並び（切り替えのボタンの順）と、ボタンの名前。
pub const RENDERERS: [(amonhen_core::svglint::Target, &str); 4] = [
    (amonhen_core::svglint::Target::Android, "Android"),
    (amonhen_core::svglint::Target::Ios, "iOS"),
    (amonhen_core::svglint::Target::Flutter, "Flutter"),
    (amonhen_core::svglint::Target::ReactNative, "React Native"),
];

/// 最初にモバイルで見る部品。ふだんは Android で、確かめる用（`--snapshot`）に
/// `AMH_MOBILE_RENDERER=android|ios|flutter|reactNative` で変えられる（macOS 版の `AMHMobileRenderer`）。
pub fn initial_renderer() -> amonhen_core::svglint::Target {
    let key = std::env::var("AMH_MOBILE_RENDERER").unwrap_or_default();
    RENDERERS
        .iter()
        .map(|(t, _)| *t)
        .find(|t| t.key() == key)
        .unwrap_or(amonhen_core::svglint::Target::Android)
}

thread_local! {
    /// Working Copy と History の変更で、モバイルで見ている部品（覚えない）。
    static RENDERER: Cell<Option<amonhen_core::svglint::Target>> = const { Cell::new(None) };
    /// Markdown の図を比べるシートの比べ方（シートを替えても保つ）。
    static COMPARE_MODE: Cell<Mode> = Cell::new(Mode::default());
}

/// Working Copy と History の変更で、モバイルで見ている部品。
pub fn renderer() -> amonhen_core::svglint::Target {
    RENDERER.with(|r| r.get()).unwrap_or_else(initial_renderer)
}

/// モバイルで見る部品の切り替え（比べる欄の帯の左端に置く）。選び直すと `on_pick`。
pub fn renderer_switch(
    current: amonhen_core::svglint::Target,
    on_pick: Rc<dyn Fn(amonhen_core::svglint::Target)>,
) -> gtk::Widget {
    let switch = gtk::Box::new(gtk::Orientation::Horizontal, 0);
    switch.add_css_class("linked");
    switch.add_css_class("small-pushes");
    switch.set_valign(gtk::Align::Center);
    let mut first: Option<gtk::ToggleButton> = None;
    for (target, title) in RENDERERS {
        let button = gtk::ToggleButton::with_label(title);
        button.set_tooltip_text(Some(&tr!(
            "How the SVG looks on {name}",
            name = target.name()
        )));
        if let Some(first) = &first {
            button.set_group(Some(first));
        }
        button.set_active(target == current);
        let on_pick = on_pick.clone();
        button.connect_toggled(move |b| {
            if b.is_active() && target != current {
                on_pick(target);
            }
        });
        switch.append(&button);
        first.get_or_insert(button);
    }
    switch.upcast()
}

/// モバイル向けの描画部品ごとの、崩れる機能の一覧（macOS 版の `mobileNotes`）。
/// 上に、見ている部品の取り込みが読めなかった理由・警告（`preview`）を置く。
pub fn mobile_notes(
    issues: &[amonhen_core::svglint::Issue],
    preview: &amonhen_core::svgmobile::Preview,
) -> gtk::Widget {
    use amonhen_core::svglint::Target;
    let label = gtk::Label::new(None);
    label.set_xalign(0.0);
    label.set_yalign(0.0);
    label.set_wrap(true);
    label.set_selectable(true);
    label.set_margin_top(4);
    let esc = |s: &str| glib::markup_escape_text(s).to_string();
    let mut head = String::new();
    if let Some(error) = &preview.error {
        head += &format!("<b><span foreground=\"#d33\">{}</span></b>\n", esc(error));
    }
    if !preview.messages.is_empty() {
        head += &format!(
            "<b>{}</b>\n",
            esc(&tr!("What {name} reports", name = preview.title))
        );
        for message in &preview.messages {
            head += &format!(
                "    <span font_family=\"monospace\" size=\"small\" alpha=\"60%\">{}</span>\n",
                esc(message)
            );
        }
    }
    if !head.is_empty() {
        head.push('\n');
    }
    let mut out = String::new();
    if issues.is_empty() {
        out += &esc(&tr!(
            "Nothing known to break on Android VectorDrawable, iOS (CoreSVG), flutter_svg or react-native-svg."
        ));
    } else {
        for target in [
            Target::Android,
            Target::Ios,
            Target::Flutter,
            Target::ReactNative,
        ] {
            if !out.is_empty() {
                out.push('\n');
            }
            out += &format!("<b>{}</b>", esc(target.name()));
            let own: Vec<_> = issues
                .iter()
                .filter(|i| i.targets.contains(&target))
                .collect();
            if own.is_empty() {
                out += &format!("\n    {}", esc(&tr!("Nothing known to break")));
            }
            for issue in own {
                let count = if issue.count > 1 {
                    format!(" ×{}", issue.count)
                } else {
                    String::new()
                };
                out += &format!(
                    "\n    <span font_family=\"monospace\" size=\"small\" alpha=\"60%\">{}{count}</span>  {}",
                    esc(&issue.feature),
                    esc(&issue.message)
                );
            }
        }
    }
    label.set_markup(&(head + &out));
    label.upcast()
}

/// SVG のモバイル向けの確認の材料（崩れる機能と、その部品での見え方）。裏のスレッドで呼ぶ。
pub type Mobile = (
    Vec<amonhen_core::svglint::Issue>,
    amonhen_core::svgmobile::Preview,
);

/// `data` の SVG のモバイル向けの確認（`mobile_data`）。裏のスレッドで呼ぶ。
pub fn mobile_data(data: &[u8], renderer: amonhen_core::svglint::Target) -> Mobile {
    (
        amonhen_core::svglint::lint(data),
        amonhen_core::svgmobile::preview(data, renderer),
    )
}

/// SVG のモバイル向けの確認の欄: 元の絵とその部品での絵を並べ、崩れる機能の一覧を下に（History のすべての
/// ファイルと同じ）。部品を選び直すと `on_renderer`。読めない SVG なら None。
pub fn mobile_panel(
    data: &[u8],
    mobile: &Mobile,
    on_renderer: Rc<dyn Fn()>,
    leading: Option<gtk::Widget>,
) -> Option<gtk::Widget> {
    imagediff::texture(Some(data))?;
    let (issues, preview) = mobile;
    let caption = format!("{}    {}", imagediff::size_caption(data), preview.caption);
    let pick: Rc<dyn Fn(amonhen_core::svglint::Target)> = Rc::new(move |target| {
        RENDERER.with(|r| r.set(Some(target)));
        on_renderer();
    });
    let renderers = renderer_switch(renderer(), pick);
    let band = match leading {
        Some(leading) => {
            let band = gtk::Box::new(gtk::Orientation::Horizontal, 10);
            band.append(&leading);
            band.append(&renderers);
            band.upcast()
        }
        None => renderers,
    };
    Some(imagediff::compare(
        data,
        preview.svg.as_deref().unwrap_or_default(),
        (tr!("Original"), preview.title.clone()),
        caption,
        Some(mobile_notes(issues, preview)),
        Some(band),
    ))
}

/// 前後の絵（SVG）の比べる欄。`changed` でなければ（変えていないファイル）1 枚だけ。`mode`・`on_mode` は比べ方。
#[allow(clippy::too_many_arguments)]
pub fn picture_panel(
    before: Option<&[u8]>,
    after: Option<&[u8]>,
    changed: bool,
    mode: Mode,
    on_mode: Rc<dyn Fn(Mode)>,
    fill: bool,
    leading: Option<gtk::Widget>,
) -> Option<gtk::Widget> {
    if !changed {
        return imagediff::single_with(after?, None, leading);
    }
    if imagediff::texture(before).is_none() && imagediff::texture(after).is_none() {
        return None;
    }
    Some(imagediff::preview_panel(
        before,
        after,
        None,
        mode,
        on_mode,
        fill,
        leading,
        &[],
    ))
}

/// VectorDrawable の前後の絵の比べる欄（`before`・`after` は描いた絵）。`changed` でなければ 1 枚だけ。描いた絵が
/// どちらもなければ None。`bytes` は今の中身の大きさ（変えていないファイルの説明）。
#[allow(clippy::too_many_arguments)]
pub fn drawable_panel(
    before: Option<&amonhen_core::vectordrawable::Picture>,
    after: Option<&amonhen_core::vectordrawable::Picture>,
    changed: bool,
    bytes: usize,
    mode: Mode,
    on_mode: Rc<dyn Fn(Mode)>,
    fill: bool,
    leading: Option<gtk::Widget>,
) -> Option<gtk::Widget> {
    let size = |p: Option<&amonhen_core::vectordrawable::Picture>| {
        p.and_then(|p| imagediff::svg_size(&p.svg))
            .map(|(w, h)| format!("{w} × {h} dp"))
    };
    let notes = after
        .or(before)
        .map(|p| p.notes.clone())
        .unwrap_or_default();
    if !changed {
        let after = after?;
        let bytes = glib::format_size(bytes as u64).to_string();
        let caption = match size(Some(after)) {
            Some(size) => format!("{size} · {bytes}"),
            None => bytes,
        };
        return imagediff::drawable_with(after.svg.as_bytes(), caption, &notes, leading);
    }
    let (old, new) = (
        before.map(|p| p.svg.as_bytes()),
        after.map(|p| p.svg.as_bytes()),
    );
    if imagediff::texture(old).is_none() && imagediff::texture(new).is_none() {
        return None;
    }
    let none = || "—".to_owned();
    let caption = format!(
        "{}: {}    →    {}: {}",
        tr!("Before"),
        size(before).unwrap_or_else(none),
        tr!("After"),
        size(after).unwrap_or_else(none)
    );
    Some(imagediff::preview_panel(
        old,
        new,
        Some(caption),
        mode,
        on_mode,
        fill,
        leading,
        &notes,
    ))
}

/// 引けない色（Android のテーマ属性など）を描く色と、暗い外観か（今の外観の文字の色。History のすべてのファイルと
/// 同じ）。
pub fn drawable_colors() -> (&'static str, bool) {
    let dark = adw::StyleManager::default().is_dark();
    (if dark { "#ffffff" } else { "#000000" }, dark)
}

/// ファイルの中身を読む（リポジトリの根からのパス。整形した Markdown の画像と図の中の画像）。
pub type Read = Arc<dyn Fn(&str) -> Option<Arc<Vec<u8>>> + Send + Sync>;

/// 整形した Markdown の材料（裏で読んだもの）。
pub struct MarkdownDoc {
    /// 差分のプレビューなら、ブロックごとの印。
    marked: Option<Vec<Marked>>,
    /// 変えていないファイルなら、ブロック。
    blocks: Vec<Block>,
    /// 画像の場所と中身。
    images: Vec<(String, Arc<Vec<u8>>)>,
}

/// Markdown の `before`・`after` を読む（`changed` なら差分のプレビュー、でなければ `after` だけ）。画像と図の中の
/// 画像は `read` で読む。裏のスレッドで呼ぶ。
pub fn load_markdown(
    path: &str,
    before: Option<&[u8]>,
    after: Option<&[u8]>,
    changed: bool,
    github: Option<&str>,
    read: Read,
) -> MarkdownDoc {
    let zone = crate::theme::gantt_zone();
    let source = amonhen_core::diagram::ImageSource {
        from: path.to_owned(),
        read: {
            let read = read.clone();
            Arc::new(move |p: &str| read(p).map(|b| b.to_vec()))
        },
    };
    let parse = |data: Option<&[u8]>| {
        amonhen_core::markdown::parse_with_images(
            &String::from_utf8_lossy(data.unwrap_or_default()),
            github,
            Some(zone.clone()),
            Some(source.clone()),
        )
    };
    let new = parse(after);
    let (marked, blocks) = if changed {
        let marked = amonhen_core::markdown::diff::diff(parse(before), new);
        (Some(marked), Vec::new())
    } else {
        (None, new)
    };
    let all: Vec<Block> = match &marked {
        Some(marked) => marked.iter().map(|m| m.block.clone()).collect(),
        None => blocks.clone(),
    };
    let images = crate::markdownview::image_sources(&all)
        .into_iter()
        .filter_map(|src| {
            let target = crate::markdownview::resolve(&src, path)?;
            Some((src, read(&target)?))
        })
        .collect();
    MarkdownDoc {
        marked,
        blocks,
        images,
    }
}

/// 読んだ Markdown の整形表示（差分のプレビューなら印付き）。リポジトリの中のファイルへのリンクを押したら
/// `on_open`。`fit` なら中でスクロールせず、中身の高さで場所を取る。
pub fn markdown_view(
    doc: MarkdownDoc,
    path: &str,
    on_open: crate::markdownview::OnOpenPath,
    fit: bool,
) -> gtk::Widget {
    let images: HashMap<String, gdk::Texture> = doc
        .images
        .into_iter()
        .filter_map(|(src, data)| Some((src, imagediff::texture(Some(&data))?)))
        .collect();
    match doc.marked {
        Some(marked) => {
            let holder: Rc<glib::WeakRef<gtk::Widget>> = Rc::default();
            let h = holder.clone();
            let on_compare: crate::markdownview::OnCompare = Rc::new(move |before, after| {
                if let Some(widget) = h.upgrade() {
                    compare_diagrams(&widget, before, after);
                }
            });
            let view =
                crate::markdownview::diff_view(&marked, path, &images, on_open, on_compare, fit);
            holder.set(Some(&view));
            view
        }
        None => crate::markdownview::view(&doc.blocks, path, &images, on_open),
    }
}

/// 図のブロックの絵（色を当てた SVG）。描けない図は None。
fn diagram_svg(block: &Block) -> Option<String> {
    let Block::Diagram { svg, config, .. } = block else {
        return None;
    };
    let dark = adw::StyleManager::default().is_dark();
    let (vars, backdrop) = crate::theme::diagram_palette(dark, config.as_ref());
    amonhen_core::diagram::colorize(svg.as_ref()?, &vars, backdrop)
}

/// Markdown の中の変えた図の、前後の絵をシートで比べる（画像と同じ 4 つの比べ方）。
pub fn compare_diagrams(near: &gtk::Widget, before: &Block, after: &Block) {
    let (old, new) = (diagram_svg(before), diagram_svg(after));
    if old.is_none() && new.is_none() {
        near.error_bell();
        return;
    }
    let parent = near.root().and_downcast::<gtk::Window>();
    let sheet = crate::sheets::Sheet::unnamed(parent.as_ref(), "", "");
    sheet.wide(1000, 720);
    let on_mode: Rc<dyn Fn(Mode)> = Rc::new(|mode| COMPARE_MODE.with(|m| m.set(mode)));
    let panel = imagediff::preview_panel(
        old.as_ref().map(|s| s.as_bytes()),
        new.as_ref().map(|s| s.as_bytes()),
        None,
        COMPARE_MODE.with(|m| m.get()),
        on_mode,
        true,
        None,
        &[],
    );
    panel.set_vexpand(true);
    sheet.add(&panel);
    sheet.button(
        &tr!("Done"),
        crate::sheets::Response::Ok,
        Some(crate::sheets::Style::Suggested),
    );
    glib::spawn_future_local(sheet.run());
}
