//! ファイルのプレビュー（History の「すべてのファイル」と、Working Copy・History の変更の差分の代わりに出すもの。
//! macOS 版の `WorkingPreview`）: 整形した Markdown（図・数式も）・SVG の絵とモバイル・Android の VectorDrawable
//! の絵。変えた Markdown は後の版を整形して、変わったブロックに印を付ける（`amonhen_core::markdown::diff`）。
//! 中身を読む所（`Source`）を替えて、コミットの木からも作業ツリーからも同じように作る。
//!
//! Working Copy と History の変更での見せ方の選び（Diff と Preview など）は、種類ごとに覚える（`prefs`。鍵は
//! macOS 版の名前を頭だけ小さくしたもの、値も同じ）。

use std::collections::HashMap;
use std::sync::Arc;

use amonhen_core::markdown::Block;
use amonhen_core::markdown::diff::Change;

use crate::data::{Drawable, MobileCheck, SvgView};
use crate::markdownview::{DiagramPicture, Marked, MdImages};

/// プレビューのある種類（`.xml` は中身を見て、VectorDrawable のときだけ）。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Kind {
    Markdown,
    Svg,
    Drawable,
}

/// `path` のプレビューの種類（`.xml` は VectorDrawable かもしれないもの）。
pub fn kind(path: &str) -> Option<Kind> {
    if amonhen_core::markdown::is_markdown(path) {
        Some(Kind::Markdown)
    } else if crate::imagediff::is_svg(path) {
        Some(Kind::Svg)
    } else if amonhen_core::vectordrawable::is_xml(path) {
        Some(Kind::Drawable)
    } else {
        None
    }
}

/// 覚えている選びの鍵（macOS 版の `WorkingCopyMarkdownView` などと同じ値）。
const MARKDOWN_VIEW: &str = "workingCopyMarkdownView";
const DRAWABLE_VIEW: &str = "workingCopyDrawableView";
const SVG_VIEW: &str = "workingCopySVGView";

/// Working Copy・History の変更での、種類ごとの見せ方（UI のスレッドで読み、裏へ渡す）。既定はプレビュー。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Choices {
    /// Markdown を整形して見せる（でなければ差分）。
    pub markdown: bool,
    /// VectorDrawable を絵で見せる（でなければ差分）。
    pub drawable: bool,
    pub svg: SvgView,
}

impl Choices {
    /// 覚えている選び。
    pub fn remembered() -> Self {
        Self {
            markdown: crate::prefs::string(MARKDOWN_VIEW).as_deref() != Some("diff"),
            drawable: crate::prefs::string(DRAWABLE_VIEW).as_deref() != Some("diff"),
            svg: match crate::prefs::string(SVG_VIEW).as_deref() {
                Some("text") => SvgView::Text,
                Some("mobile") => SvgView::Mobile,
                _ => SvgView::Picture,
            },
        }
    }

    /// `kind` を差分（中身のテキスト）で見るか。
    pub fn wants_text(&self, kind: Kind) -> bool {
        match kind {
            Kind::Markdown => !self.markdown,
            Kind::Drawable => !self.drawable,
            Kind::Svg => self.svg == SvgView::Text,
        }
    }

    /// `kind` の今の選び（切り替えの何番目か。`switch_items` の並び）。
    pub fn index(&self, kind: Kind) -> usize {
        match kind {
            Kind::Markdown => usize::from(self.markdown),
            Kind::Drawable => usize::from(self.drawable),
            Kind::Svg => match self.svg {
                SvgView::Text => 0,
                SvgView::Picture => 1,
                SvgView::Mobile => 2,
            },
        }
    }

    /// `kind` を `index` 番目（`switch_items` の並び）にして覚える。
    pub fn choose(kind: Kind, index: usize) {
        let (key, value) = match kind {
            Kind::Markdown => (MARKDOWN_VIEW, if index == 1 { "preview" } else { "diff" }),
            Kind::Drawable => (DRAWABLE_VIEW, if index == 1 { "picture" } else { "diff" }),
            Kind::Svg => (SVG_VIEW, ["text", "picture", "mobile"][index.min(2)]),
        };
        if let Err(e) = crate::prefs::set_string(key, value) {
            eprintln!("プレビューの選びを覚えられない: {e}");
        }
    }

    /// プレビュー（`build`）の見せ方。
    pub fn views(&self) -> Views {
        Views {
            svg: self.svg,
            drawable: self.drawable,
        }
    }
}

/// 切り替えの項目（名前と説明）。`changed` は変えたファイル（テキストの項目を Diff と呼ぶ。変えていなければ
/// Text）。並びは macOS 版と同じく、テキストが先。
pub fn switch_items(kind: Kind, changed: bool) -> Vec<(String, String)> {
    use amonhen_model::tr;
    let text = if changed { tr!("Diff") } else { tr!("Text") };
    match kind {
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
                tr!("Check for mobile: list what breaks on Android, iOS, Flutter and React Native"),
            ),
        ],
    }
}

/// リポジトリの根からのパスの中身を読む所。
pub type Read = Arc<dyn Fn(&str) -> Option<Arc<Vec<u8>>> + Send + Sync>;

/// 前と後の絵（PNG・SVG。どちらかがないこともある）。
pub type Pair = (Option<Vec<u8>>, Option<Vec<u8>>);

/// 変えた図の前と後の絵（差分のプレビューの印の番号ごと）。
pub type Compare = HashMap<usize, Pair>;

/// プレビューを作る元（History はコミットの木、Working Copy は作業ツリー）: リポジトリの根からのパスの中身を
/// 読む所と、Android の VectorDrawable を SVG にするもの（色の参照は、その元の res から引く）。
pub struct Source {
    pub read: Read,
    pub draw: Draw,
}

/// VectorDrawable（パスと中身）を SVG にするもの。
pub type Draw =
    Box<dyn Fn(&str, &[u8]) -> Result<amonhen_core::vectordrawable::Picture, String> + Send>;

/// プレビューの見せ方（SVG は絵・モバイル・テキスト、VectorDrawable は絵にするか）。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Views {
    pub svg: SvgView,
    pub drawable: bool,
}

/// UI のスレッドで取っておく、プレビューを作るための外観（Markdown の図に当てる色の元・gantt の日付を数える
/// 時間帯・モバイルで見る部品・暗い外観か）。
pub struct Looks {
    diagram_theme: Option<crate::markdownview::DiagramColors>,
    zone: Arc<dyn amonhen_core::diagram::TimeZone>,
    renderer: amonhen_core::svglint::Target,
    dark: bool,
}

impl Looks {
    /// 今の外観（`path` が Markdown なら図の色の元も）。UI のスレッドで呼ぶ。
    pub fn now(path: &str, renderer: amonhen_core::svglint::Target) -> Self {
        Self {
            diagram_theme: amonhen_core::markdown::is_markdown(path)
                .then(crate::markdownview::diagram_theme),
            zone: crate::timezone::gantt_zone(),
            renderer,
            // VectorDrawable の色は、暗い外観なら values-night などを先に引く。
            dark: crate::palette::dark(),
        }
    }

    pub fn dark(&self) -> bool {
        self.dark
    }

    pub fn renderer(&self) -> amonhen_core::svglint::Target {
        self.renderer
    }
}

/// プレビューの部品（`FileShown` の絵・Markdown・モバイル・VectorDrawable）。
#[derive(Default)]
pub struct Parts {
    /// 絵で見せる中身（画像、絵にした VectorDrawable）。
    pub picture: Option<Arc<Vec<u8>>>,
    /// Markdown なら、整形して見せるブロックと、その中の図の絵・画像。
    pub markdown: Option<Vec<Block>>,
    pub diagrams: Vec<Option<DiagramPicture>>,
    pub images: MdImages,
    /// 差分のプレビューなら、ブロックごとの印（`markdown` と同じ並び）と、変えた図の前と後の絵（PNG。印の番号ごと）。
    pub marks: Option<Vec<Marked>>,
    pub compare: Compare,
    pub mobile: Option<Arc<MobileCheck>>,
    pub drawable: Option<Drawable>,
}

/// `path` の中身 `data`（None なら `source` から読む）のプレビューの部品（History の「すべてのファイル」の
/// 見せ方）。画像はその中身を絵で、SVG はテキストでも見られる。`.xml` は中身の頭を見て、Android の VectorDrawable
/// なら SVG にして絵で見せる（テキストで見るなら絵にしない。描けなければテキスト。GTK4 版の `show_drawable`）。
/// Markdown は整形して見せるブロックも読む。裏のスレッドで呼ぶ。
pub fn build(
    path: &str,
    data: Option<Arc<Vec<u8>>>,
    source: &Source,
    views: Views,
    looks: &Looks,
) -> Parts {
    let svg = crate::imagediff::is_svg(path);
    let wanted = crate::imagediff::is_picture(path)
        || amonhen_core::vectordrawable::is_xml(path)
        || amonhen_core::markdown::is_markdown(path);
    let data = match data {
        Some(data) => Some(data),
        None if wanted => (source.read)(path),
        None => None,
    };
    let mut parts = Parts {
        picture: (crate::imagediff::is_picture(path) && !(svg && views.svg == SvgView::Text))
            .then(|| data.clone())
            .flatten(),
        ..Default::default()
    };
    if amonhen_core::vectordrawable::is_xml(path)
        && let Some(data) = &data
        && amonhen_core::vectordrawable::is_vector_drawable(path, data)
    {
        match views.drawable.then(|| (source.draw)(path, data)) {
            Some(Ok(drawn)) => {
                let (w, h) = crate::imagediff::svg_size(drawn.svg.as_bytes());
                parts.drawable = Some(Drawable {
                    caption: format!(
                        "{w} × {h} dp · {}",
                        crate::imagediff::format_size(data.len())
                    ),
                    notes: drawn.notes,
                });
                parts.picture = Some(Arc::new(drawn.svg.into_bytes()));
            }
            Some(Err(e)) => eprintln!("VectorDrawable を描けない（{path}）: {e}"),
            None => {
                parts.drawable = Some(Drawable {
                    caption: String::new(),
                    notes: Vec::new(),
                })
            }
        }
    }
    // モバイルで見る SVG は、崩れる機能と、その部品での見え方も（Android と flutter_svg は本物の取り込みを
    // 移したもの、ほかは近似。GTK4 版と同じ）。
    parts.mobile = parts
        .picture
        .as_deref()
        .filter(|_| svg && views.svg == SvgView::Mobile)
        .map(|data| mobile(data, looks.renderer));
    if amonhen_core::markdown::is_markdown(path)
        && let Some(bytes) = &data
    {
        let blocks = parse(path, bytes, source, looks);
        parts.images = crate::markdownview::load_images(&blocks, path, &*source.read);
        parts.diagrams = diagrams(&blocks, looks);
        parts.markdown = Some(blocks);
    }
    parts
}

/// SVG のモバイル向けの確認。
pub fn mobile(data: &[u8], renderer: amonhen_core::svglint::Target) -> Arc<MobileCheck> {
    Arc::new(MobileCheck {
        issues: amonhen_core::svglint::lint(data),
        preview: amonhen_core::svgmobile::preview(data, renderer),
    })
}

/// Markdown を読む（図（DOT）の中の画像も `source` から）。
fn parse(path: &str, bytes: &[u8], source: &Source, looks: &Looks) -> Vec<Block> {
    let images = amonhen_core::diagram::ImageSource {
        from: path.to_owned(),
        read: {
            let read = source.read.clone();
            Arc::new(move |p: &str| read(p).map(|b| b.to_vec()))
        },
    };
    amonhen_core::markdown::parse_with_images(
        &String::from_utf8_lossy(bytes),
        None,
        Some(looks.zone.clone()),
        Some(images),
    )
}

/// 図は、ここ（裏）で色を当てて絵にしておく（大きな図は数十 ms かかる）。
fn diagrams(blocks: &[Block], looks: &Looks) -> Vec<Option<DiagramPicture>> {
    match &looks.diagram_theme {
        Some(colors) => crate::markdownview::render_diagrams(blocks, colors),
        None => Vec::new(),
    }
}

/// 変えた Markdown の差分のプレビューの部品（macOS 版の `MarkdownBlock.diff`）: `before`（足したファイルなら
/// None）から `after`（消したファイルなら None）へのブロックの差分。見せるのは後の版で、消したブロックは消した
/// 場所に残す。変えた図（前も図）は、比べるための前と後の絵も描いておく。画像は `source`（作業ツリー）から読む。
/// 裏のスレッドで呼ぶ。
pub fn markdown_diff(
    path: &str,
    before: Option<&[u8]>,
    after: Option<&[u8]>,
    source: &Source,
    looks: &Looks,
) -> Parts {
    let old = parse(path, before.unwrap_or_default(), source, looks);
    let new = parse(path, after.unwrap_or_default(), source, looks);
    let marked = amonhen_core::markdown::diff::diff(old, new);
    let mut compare = HashMap::new();
    let mut marks = Vec::with_capacity(marked.len());
    let mut blocks = Vec::with_capacity(marked.len());
    for (i, m) in marked.into_iter().enumerate() {
        let diagram_changed = m.change == Change::Changed
            && matches!(m.block, Block::Diagram { .. })
            && matches!(m.before, Some(Block::Diagram { .. }));
        if diagram_changed {
            let png = |b: &Block| {
                diagrams(std::slice::from_ref(b), looks)
                    .into_iter()
                    .next()
                    .flatten()
                    .map(|p| p.png().to_vec())
            };
            compare.insert(i, (m.before.as_ref().and_then(png), png(&m.block)));
        }
        marks.push(match m.change {
            Change::Same => Marked::Same,
            Change::Added => Marked::Added,
            Change::Removed => Marked::Removed,
            Change::Changed if diagram_changed => Marked::ChangedDiagram,
            Change::Changed => Marked::Changed,
        });
        blocks.push(m.block);
    }
    Parts {
        images: crate::markdownview::load_images(&blocks, path, &*source.read),
        diagrams: diagrams(&blocks, looks),
        markdown: Some(blocks),
        marks: Some(marks),
        compare,
        ..Default::default()
    }
}

/// 変えた VectorDrawable の前と後の絵（SVG）と、絵の下の添え書き（後の版の、なければ前の版の）。どちらも描け
/// なければ None（テキストの差分で見せる）。`before` は前の元の資源で、`after` は今の元の資源で描く。
pub fn drawable_pair(
    path: &str,
    before: Option<&[u8]>,
    after: Option<&[u8]>,
    draw_before: &Draw,
    draw_after: &Draw,
) -> Option<(Pair, Vec<String>)> {
    let shown = after.or(before)?;
    if !amonhen_core::vectordrawable::is_vector_drawable(path, shown) {
        return None;
    }
    let draw = |draw: &Draw, data: Option<&[u8]>| {
        data.and_then(|d| match draw(path, d) {
            Ok(p) => Some(p),
            Err(e) => {
                eprintln!("VectorDrawable を描けない（{path}）: {e}");
                None
            }
        })
    };
    let (old, new) = (draw(draw_before, before), draw(draw_after, after));
    if old.is_none() && new.is_none() {
        return None;
    }
    let notes = new
        .as_ref()
        .or(old.as_ref())
        .map(|p| p.notes.clone())
        .unwrap_or_default();
    Some((
        (
            old.map(|p| p.svg.into_bytes()),
            new.map(|p| p.svg.into_bytes()),
        ),
        notes,
    ))
}
