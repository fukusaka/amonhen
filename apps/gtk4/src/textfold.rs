//! 訳したコミットメッセージの本文を 72 桁で折り返す（macOS 版の `Translator.fold`）。訳す前に段落の中の
//! 72 桁の改行をつなぐので、訳は段落ごとに 1 行で返り、広い欄では 1 行がとても長くなる。原文と同じ git の
//! 慣習の幅に戻す。

/// git の慣習の 1 行の幅。
pub const WIDTH: usize = 72;

/// 本文（件名は含まない）の段落と箇条書きの項目を `width` 桁で折り返す（全角は 2 桁）。段落の中の改行は
/// つないでから折り返し、項目の続きの行は印の後ろにそろえる。字下げしたコードと ``` で囲んだ部分は
/// そのまま。
pub fn fold_body(text: &str, width: usize) -> String {
    let mut out: Vec<String> = Vec::new();
    for piece in pieces(text) {
        if !piece.folds {
            out.push(piece.lead);
            continue;
        }
        let lead_width = display_width(&piece.lead);
        let indent = " ".repeat(lead_width);
        let text = drop_spaces_between_wide(&piece.text);
        for (i, line) in fold_line(&text, width.saturating_sub(lead_width).max(20))
            .into_iter()
            .enumerate()
        {
            out.push(format!(
                "{}{line}",
                if i == 0 { &piece.lead } else { &indent }
            ));
        }
    }
    out.join("\n")
}

/// 折り返す単位。`lead`（箇条書きの印・字下げ）はそのまま残し、`text` だけを折り返す。`folds` が偽の
/// もの（空行・コードの行）は `lead` に行をそのまま持つ。
struct Piece {
    lead: String,
    text: String,
    folds: bool,
}

/// 箇条書きの印（`- `・`* `・`1. `・`2) ` など、後ろの空白まで）の長さ（バイト）。
fn bullet_len(line: &str) -> Option<usize> {
    let rest = line.trim_start();
    let start = line.len() - rest.len();
    let mut chars = rest.char_indices();
    let (_, first) = chars.next()?;
    let after_marker = if "-*+•".contains(first) {
        first.len_utf8()
    } else if first.is_ascii_digit() {
        let digits = rest.chars().take_while(char::is_ascii_digit).count();
        match rest[digits..].chars().next() {
            Some('.' | ')') => digits + 1,
            _ => return None,
        }
    } else {
        return None;
    };
    let spaces = rest[after_marker..]
        .chars()
        .take_while(|c| c.is_whitespace())
        .map(char::len_utf8)
        .sum::<usize>();
    (spaces > 0 && after_marker + spaces < rest.len()).then_some(start + after_marker + spaces)
}

fn indent_width(line: &str) -> usize {
    line.chars()
        .take_while(|c| *c == ' ' || *c == '\t')
        .map(|c| if c == '\t' { 4 } else { 1 })
        .sum()
}

fn pieces(text: &str) -> Vec<Piece> {
    let mut pieces: Vec<Piece> = Vec::new();
    let mut fenced = false;
    // 今つないでいる段落か項目（None なら次の行から新しく始める）。
    let mut open: Option<usize> = None;
    let mut open_indent = 0;
    let verbatim = |line: &str| Piece {
        lead: line.to_owned(),
        text: String::new(),
        folds: false,
    };
    for line in text.split('\n') {
        let trimmed = line.trim();
        if trimmed.starts_with("```") {
            fenced = !fenced;
            pieces.push(verbatim(line));
            open = None;
            continue;
        }
        if fenced || trimmed.is_empty() {
            pieces.push(verbatim(line));
            open = None;
            continue;
        }
        let indent = indent_width(line);
        if let Some(len) = bullet_len(line) {
            pieces.push(Piece {
                lead: line[..len].to_owned(),
                text: line[len..].to_owned(),
                folds: true,
            });
            open_indent = display_width(&line[..len]);
            open = Some(pieces.len() - 1);
            continue;
        }
        // 項目の続きの行（項目の印より深く字下げしたもの）。
        if let Some(i) = open
            && !pieces[i].lead.is_empty()
            && indent > 0
            && indent + 1 >= open_indent
        {
            pieces[i].text.push(' ');
            pieces[i].text.push_str(trimmed);
            continue;
        }
        // 字下げしたコード（段落の続きでも、項目の続きでもないもの）。
        if indent >= 4 {
            pieces.push(verbatim(line));
            open = None;
            continue;
        }
        if let Some(i) = open
            && pieces[i].lead.is_empty()
        {
            pieces[i].text.push(' ');
            pieces[i].text.push_str(trimmed);
            continue;
        }
        pieces.push(Piece {
            lead: String::new(),
            text: trimmed.to_owned(),
            folds: true,
        });
        open = Some(pieces.len() - 1);
        open_indent = 0;
    }
    pieces
}

/// 全角（日本語・中国語・韓国語の文字と全角の記号）か。
fn is_wide(c: char) -> bool {
    matches!(c as u32,
        0x1100..=0x115F | 0x2E80..=0x303E | 0x3041..=0x33FF | 0x3400..=0x4DBF | 0x4E00..=0x9FFF
        | 0xA000..=0xA4CF | 0xAC00..=0xD7A3 | 0xF900..=0xFAFF | 0xFE30..=0xFE4F | 0xFF00..=0xFF60
        | 0xFFE0..=0xFFE6 | 0x20000..=0x3FFFD)
}

fn char_width(c: char) -> usize {
    if is_wide(c) { 2 } else { 1 }
}

pub fn display_width(s: &str) -> usize {
    s.chars().map(char_width).sum()
}

/// 段落の行をつないだときに全角の文字の間に入った空白を除く（AI が折り返して返した日本語の段落）。
fn drop_spaces_between_wide(text: &str) -> String {
    let chars: Vec<char> = text.chars().collect();
    chars
        .iter()
        .enumerate()
        .filter(|&(i, &c)| {
            !(c == ' '
                && i > 0
                && i + 1 < chars.len()
                && is_wide(chars[i - 1])
                && is_wide(chars[i + 1]))
        })
        .map(|(_, &c)| c)
        .collect()
}

/// 行頭に来てはいけない文字・行末に来てはいけない文字（禁則）。
const NO_LINE_START: &str = "、。，．,.：；:;！？!?）」』】〕〉》］｝)]}・ーぁぃぅぇぉっゃゅょゎァィゥェォッャュョヮヵヶ々〜…";
const NO_LINE_END: &str = "（「『【〔〈《［｛([{";

fn can_break_before(i: usize, chars: &[char]) -> bool {
    let (prev, next) = (chars[i - 1], chars[i]);
    if next == ' ' {
        return false;
    }
    if prev == ' ' {
        return true;
    }
    (is_wide(prev) || is_wide(next)) && !NO_LINE_START.contains(next) && !NO_LINE_END.contains(prev)
}

/// 1 行を `width` 桁までの行に分ける。英語などは空白で、全角の文字はその前後で切る（禁則は守る）。
/// 切れる所がなければ桁で切る。
fn fold_line(text: &str, width: usize) -> Vec<String> {
    let chars: Vec<char> = text.chars().collect();
    let mut lines = Vec::new();
    let mut start = 0;
    while start < chars.len() {
        let (mut used, mut end, mut last_break) = (0, start, None);
        while end < chars.len() {
            let w = char_width(chars[end]);
            if used + w > width && end > start {
                break;
            }
            used += w;
            end += 1;
            if end < chars.len() && can_break_before(end, &chars) {
                last_break = Some(end);
            }
        }
        if end < chars.len()
            && let Some(b) = last_break
            && b > start
        {
            end = b;
        }
        lines.push(
            chars[start..end]
                .iter()
                .collect::<String>()
                .trim()
                .to_owned(),
        );
        start = end;
        while start < chars.len() && chars[start] == ' ' {
            start += 1;
        }
    }
    if lines.is_empty() {
        lines.push(String::new());
    }
    lines
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn folds_japanese_paragraphs_at_72_columns() {
        let paragraph = "キャッシュの当たりの割合を数える。".repeat(6);
        let folded = fold_body(&paragraph, WIDTH);
        let lines: Vec<&str> = folded.split('\n').collect();
        assert!(lines.len() > 2);
        assert!(lines.iter().all(|l| display_width(l) <= WIDTH));
        assert!(lines.iter().all(|l| !l.starts_with('。')));
        assert_eq!(lines.concat(), paragraph);
    }

    #[test]
    fn folds_bullets_with_a_hanging_indent_and_keeps_code() {
        let code = format!("    let x = 1 // {}", "x".repeat(80));
        let folded = fold_body(&format!("- {}\n\n{code}", "項目の説明".repeat(20)), WIDTH);
        let lines: Vec<&str> = folded.split('\n').collect();
        assert!(lines[0].starts_with("- "));
        assert!(lines[1].starts_with("  ") && !lines[1].starts_with("   "));
        assert!(lines.contains(&code.as_str()));
    }

    #[test]
    fn folds_english_at_spaces() {
        let words = ["translation"; 20].join(" ");
        let lines = fold_line(&words, WIDTH);
        assert!(lines.iter().all(|l| l.len() <= WIDTH && l.trim() == l));
        assert_eq!(lines.join(" "), words);
    }

    #[test]
    fn joins_rewrapped_japanese_lines_without_a_space() {
        assert_eq!(fold_body("一行目の\n続き", WIDTH), "一行目の続き");
    }

    #[test]
    fn keeps_fenced_code() {
        let text = format!("```\n{}\n```", "y ".repeat(60));
        assert_eq!(fold_body(&text, WIDTH), text);
    }
}
