//! 見出しの名前（`#install` のようなリンクの先）。GitHub と同じ決め方で、目次と文書の中のリンクが使う。

use std::collections::HashMap;
use std::sync::LazyLock;

use regex::Regex;

use super::diff::{Change, Marked};
use super::{Block, Run};

/// 文書の順に、見出しへ名前を付ける。
#[derive(Default)]
struct Names {
    /// 使った名前（値は、その名前に最後に付けた番号）。
    used: HashMap<String, u32>,
}

/// 見出しの文字から名前を作る: 小文字にし、文字・数字・`_`・`-`・空白のほかを落とし、空白を `-` にする。
fn slug(runs: &[Run]) -> String {
    static DROPPED: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"[^\w\- ]").unwrap());
    let text: String = runs
        .iter()
        .filter(|r| r.image.is_none() && r.footnote.is_none())
        .map(|r| r.text.as_str())
        .collect();
    DROPPED
        .replace_all(&text.trim().to_lowercase(), "")
        .replace(' ', "-")
}

impl Names {
    /// 同じ名前が前にあれば `-1`・`-2` … を付ける。
    fn unique(&mut self, base: String) -> String {
        let mut name = base.clone();
        while self.used.contains_key(&name) {
            let count = self.used.entry(base.clone()).or_default();
            *count += 1;
            name = format!("{base}-{count}");
        }
        self.used.insert(name.clone(), 0);
        name
    }

    fn visit(&mut self, block: &mut Block) {
        match block {
            Block::Heading { runs, anchor, .. } => *anchor = Some(self.unique(slug(runs))),
            Block::Quote { blocks, .. }
            | Block::Footnote { blocks, .. }
            | Block::Details { blocks, .. } => blocks.iter_mut().for_each(|b| self.visit(b)),
            Block::List { items, .. } => {
                for item in items {
                    item.blocks.iter_mut().for_each(|b| self.visit(b));
                }
            }
            _ => {}
        }
    }
}

/// `blocks` の見出しに名前を付ける。
pub fn assign(blocks: &mut [Block]) {
    let mut names = Names::default();
    blocks.iter_mut().for_each(|b| names.visit(b));
}

/// 差分のプレビューの見出しに名前を付ける。消した見出しは今の文書にないので、名前を付けない。
pub fn assign_marked(blocks: &mut [Marked]) {
    let mut names = Names::default();
    for marked in blocks.iter_mut().filter(|m| m.change != Change::Removed) {
        names.visit(&mut marked.block);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::markdown::{diff, parse};

    fn anchors(blocks: &[Block], out: &mut Vec<String>) {
        for block in blocks {
            match block {
                Block::Heading { anchor, .. } => out.extend(anchor.clone()),
                Block::Quote { blocks, .. } | Block::Details { blocks, .. } => anchors(blocks, out),
                Block::List { items, .. } => items.iter().for_each(|i| anchors(&i.blocks, out)),
                _ => {}
            }
        }
    }

    fn named(text: &str) -> Vec<String> {
        let mut blocks = parse(text);
        assign(&mut blocks);
        let mut out = Vec::new();
        anchors(&blocks, &mut out);
        out
    }

    #[test]
    fn names_headings_like_github() {
        assert_eq!(
            named(
                "# Hello, World!\n\n## `amonhen run` & more\n\n## インストール（macOS）\n\n### snake_case-name\n\n\
                 ## ![logo](a.png) With **bold** [link](https://x.org)\n"
            ),
            [
                "hello-world",
                "amonhen-run--more",
                "インストールmacos",
                "snake_case-name",
                "with-bold-link",
            ]
        );
    }

    #[test]
    fn numbers_repeated_names_across_nesting() {
        assert_eq!(
            named(
                "# A\n\n> ## A\n\n<details><summary>s</summary>\n\n## A\n\n</details>\n\n- # A-1\n\n## A\n"
            ),
            ["a", "a-1", "a-2", "a-1-1", "a-3"]
        );
    }

    #[test]
    fn a_removed_heading_takes_no_name() {
        let mut marked = diff::diff(parse("# A\n\ntext\n\n# A\n"), parse("text\n\n# A\n"));
        assign_marked(&mut marked);
        let names: Vec<_> = marked
            .iter()
            .filter_map(|m| match &m.block {
                Block::Heading { anchor, .. } => Some((m.change, anchor.as_deref())),
                _ => None,
            })
            .collect();
        assert_eq!(names, [(Change::Removed, None), (Change::Same, Some("a"))]);
    }
}
