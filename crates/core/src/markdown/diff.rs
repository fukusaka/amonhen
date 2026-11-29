//! 整形した Markdown の差分（Working Copy の差分のプレビュー）。前と後のブロックの並びを比べ、後のブロックに
//! 「足した・変えた」の印を付け、消したブロックは消した場所に「消した」の印で残す。比べるのは一番外のブロック
//! （見出し・段落・リスト・表・図など）ごと。

use imara_diff::{Algorithm, Diff, InternedInput, TokenSource};
use serde::Serialize;

use super::Block;

/// ブロックの変わり方。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Change {
    Same,
    Added,
    Removed,
    Changed,
}

/// 差分のプレビューのブロック 1 つ。`block` は見せるもの（消したものなら前のブロック）、`before` は変えた
/// ブロックの前のもの（図を前後で比べる）。
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct Marked {
    pub change: Change,
    pub block: Block,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub before: Option<Block>,
}

/// ブロックを比べる鍵（JSON にした中身）の並び。
#[derive(Clone, Copy)]
struct Keys<'a>(&'a [String]);

impl<'a> TokenSource for Keys<'a> {
    type Token = &'a str;
    type Tokenizer = std::iter::Map<std::slice::Iter<'a, String>, fn(&'a String) -> &'a str>;

    fn tokenize(&self) -> Self::Tokenizer {
        self.0.iter().map(String::as_str)
    }

    fn estimate_tokens(&self) -> u32 {
        self.0.len() as u32
    }
}

fn key(block: &Block) -> String {
    serde_json::to_string(block).unwrap_or_default()
}

/// 種類が同じか（変えたブロックとして組にする）。
fn same_kind(a: &Block, b: &Block) -> bool {
    std::mem::discriminant(a) == std::mem::discriminant(b)
}

/// `before` から `after` への差分。変わらないブロックは `Same`、変わった所では、同じ種類のブロックを前から順に
/// 組にして `Changed`（`before` 付き）、組にならない後のブロックは `Added`、前のブロックは `Removed` にする。
pub fn diff(before: Vec<Block>, after: Vec<Block>) -> Vec<Marked> {
    let (bk, ak): (Vec<String>, Vec<String>) = (
        before.iter().map(key).collect(),
        after.iter().map(key).collect(),
    );
    let input = InternedInput::new(Keys(&bk), Keys(&ak));
    let mut found = Diff::compute(Algorithm::Histogram, &input);
    found.postprocess_lines(&input);
    let mut before: Vec<Option<Block>> = before.into_iter().map(Some).collect();
    let mut after: Vec<Option<Block>> = after.into_iter().map(Some).collect();
    let mut out = Vec::with_capacity(after.len());
    let mut a = 0usize;
    for hunk in found.hunks() {
        let (bs, be) = (hunk.before.start as usize, hunk.before.end as usize);
        let (as_, ae) = (hunk.after.start as usize, hunk.after.end as usize);
        while a < as_ {
            out.push(Marked {
                change: Change::Same,
                block: after[a].take().unwrap(),
                before: None,
            });
            a += 1;
        }
        let mut b = bs;
        for slot in after.iter_mut().take(ae).skip(as_) {
            let added = slot.take().unwrap();
            // 同じ種類の前のブロックを探す（それより前の前のブロックは、消したものとして先に出す）。
            let pair = (b..be).find(|&i| before[i].as_ref().is_some_and(|x| same_kind(x, &added)));
            match pair {
                Some(i) => {
                    for gone in before.iter_mut().take(i).skip(b) {
                        out.push(Marked {
                            change: Change::Removed,
                            block: gone.take().unwrap(),
                            before: None,
                        });
                    }
                    out.push(Marked {
                        change: Change::Changed,
                        block: added,
                        before: before[i].take(),
                    });
                    b = i + 1;
                }
                None => out.push(Marked {
                    change: Change::Added,
                    block: added,
                    before: None,
                }),
            }
        }
        for gone in before.iter_mut().take(be).skip(b) {
            out.push(Marked {
                change: Change::Removed,
                block: gone.take().unwrap(),
                before: None,
            });
        }
        a = ae;
    }
    for slot in after.iter_mut().skip(a) {
        out.push(Marked {
            change: Change::Same,
            block: slot.take().unwrap(),
            before: None,
        });
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::markdown::parse;

    fn changes(before: &str, after: &str) -> Vec<(Change, String)> {
        diff(parse(before), parse(after))
            .into_iter()
            .map(|m| {
                let text = match &m.block {
                    Block::Heading { runs, .. } | Block::Paragraph { runs, .. } => {
                        runs.iter().map(|r| r.text.as_str()).collect()
                    }
                    Block::Code { text, .. } | Block::Diagram { text, .. } => {
                        text.trim().to_owned()
                    }
                    other => format!("{other:?}").chars().take(8).collect(),
                };
                (m.change, text)
            })
            .collect()
    }

    #[test]
    fn unchanged_blocks_are_same() {
        assert_eq!(
            changes("# A\n\nb\n", "# A\n\nb\n"),
            vec![(Change::Same, "A".into()), (Change::Same, "b".into())]
        );
    }

    #[test]
    fn an_edited_paragraph_is_changed_with_its_old_text() {
        let out = diff(parse("# A\n\nold\n\nc\n"), parse("# A\n\nnew\n\nc\n"));
        assert_eq!(out[1].change, Change::Changed);
        let Some(Block::Paragraph { runs, .. }) = &out[1].before else {
            panic!("{:?}", out[1])
        };
        assert_eq!(runs[0].text, "old");
        assert_eq!(out[2].change, Change::Same);
    }

    #[test]
    fn added_and_removed_blocks_keep_their_places() {
        assert_eq!(
            changes("a\n\nb\n\nc\n", "a\n\nc\n\nd\n"),
            vec![
                (Change::Same, "a".into()),
                (Change::Removed, "b".into()),
                (Change::Same, "c".into()),
                (Change::Added, "d".into()),
            ]
        );
    }

    #[test]
    fn a_block_of_another_kind_is_removed_and_added() {
        assert_eq!(
            changes("a\n\n```\ncode\n```\n", "a\n\n# head\n"),
            vec![
                (Change::Same, "a".into()),
                (Change::Added, "head".into()),
                (Change::Removed, "code".into()),
            ]
        );
    }

    #[test]
    fn a_new_file_is_all_added() {
        assert_eq!(
            changes("", "# A\n\nb\n"),
            vec![(Change::Added, "A".into()), (Change::Added, "b".into())]
        );
    }
}
