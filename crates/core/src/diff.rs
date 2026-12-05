//! ファイル 1 つの行単位の差分。各行は変更前・変更後の blob の中を位置で指す（コピーしない）。

use std::ops::Range;
use std::sync::Arc;

use amonhen_layout::{Blob, DiffRow, Highlight, SyntaxSpan};
use amonhen_projection::{FrontendProfile, StringEncoding, StringTable, StringTableBuilder};
use imara_diff::{Algorithm, Diff, InternedInput};

use crate::funcname::FuncName;

/// 差分の 1 行が指す文字列の場所。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Source {
    Old = 0,
    New = 1,
    /// `FileDiff::headers` の中（hunk の見出し）。
    Header,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Line {
    pub kind: u8,
    pub old_no: u32,
    pub new_no: u32,
    pub source: Source,
    /// 改行（`\n`・`\r\n`）を除いたバイト範囲。
    pub range: Range<u32>,
}

#[derive(Clone, Debug)]
pub struct FileDiff {
    pub old: Blob,
    pub new: Blob,
    /// hunk の見出しを並べた文字列。
    pub headers: String,
    pub lines: Vec<Line>,
    /// NUL を含むファイル。行の差分は出さない。
    pub binary: bool,
    pub added: u32,
    pub removed: u32,
    /// `.gitattributes` の `linguist-generated`（生成物）。`None` は指定なし。
    pub generated: Option<bool>,
    /// まだ差分を取っていない（ファイルの多いコミットでは、開いたときに取る）。そのファイルの変更。
    pub pending: Option<Box<amonhen_model::FileChange>>,
    /// partial clone で手元にない中身（blob）。空でなければ差分を取っていない（取りには行かない。利用者が頼んだら
    /// 取って取り直す、`Repository::fetch_stacked_missing`）。行数は 0。
    pub missing: Vec<amonhen_model::Oid>,
    /// 行を比べるときに無視した空白。無視していれば、行の差分は中身をそのまま表していないので、行ごとの stage・
    /// 取り消しには使えない。
    pub whitespace: Whitespace,
}

/// 行を比べるときに無視する空白（git diff の `--ignore-space-at-eol`・`-b`・`-w`）。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
#[repr(u8)]
pub enum Whitespace {
    /// 無視しない。
    #[default]
    Exact = 0,
    /// 行末の空白（`--ignore-space-at-eol`）。
    AtEol = 1,
    /// 空白の量の違いと行末の空白（`-b`、`--ignore-space-change`）。
    Change = 2,
    /// すべての空白（`-w`、`--ignore-all-space`）。
    All = 3,
}

impl Whitespace {
    pub fn from_u8(n: u8) -> Self {
        match n {
            1 => Self::AtEol,
            2 => Self::Change,
            3 => Self::All,
            _ => Self::Exact,
        }
    }

    /// FE 向けの窓口・CLI の名前（`exact`・`at-eol`・`change`・`all`）。
    pub fn from_name(name: &str) -> Option<Self> {
        Some(match name {
            "exact" => Self::Exact,
            "at-eol" => Self::AtEol,
            "change" => Self::Change,
            "all" => Self::All,
            _ => return None,
        })
    }

    /// 比べるための行の形（改行を除いた行）。git と同じく、空白は ASCII の空白（スペース・タブ・CR・LF・
    /// VT・FF）。
    fn key(self, line: &[u8]) -> Vec<u8> {
        let space = |b: &u8| matches!(b, b' ' | b'\t' | b'\r' | b'\n' | 0x0b | 0x0c);
        match self {
            Self::Exact => line.to_vec(),
            Self::AtEol => {
                let end = line.iter().rposition(|b| !space(b)).map_or(0, |i| i + 1);
                line[..end].to_vec()
            }
            Self::Change => {
                let end = line.iter().rposition(|b| !space(b)).map_or(0, |i| i + 1);
                let mut out = Vec::with_capacity(end);
                let mut gap = false;
                for b in &line[..end] {
                    if space(b) {
                        gap = true;
                    } else {
                        if gap {
                            out.push(b' ');
                            gap = false;
                        }
                        out.push(*b);
                    }
                }
                out
            }
            Self::All => line.iter().filter(|b| !space(b)).copied().collect(),
        }
    }
}

/// 空白を無視して比べる行（`Whitespace::key` の形で比べる）。
struct KeyedLines<'a> {
    data: &'a [u8],
    lines: &'a [Range<u32>],
    whitespace: Whitespace,
}

impl imara_diff::TokenSource for KeyedLines<'_> {
    type Token = Vec<u8>;
    type Tokenizer = std::vec::IntoIter<Vec<u8>>;

    fn tokenize(&self) -> Self::Tokenizer {
        self.lines
            .iter()
            .map(|r| {
                self.whitespace
                    .key(&self.data[r.start as usize..r.end as usize])
            })
            .collect::<Vec<_>>()
            .into_iter()
    }

    fn estimate_tokens(&self) -> u32 {
        self.lines.len() as u32
    }
}

/// ファイル全体を変更のない行として並べたもの（変わっていないファイルの、その時点の中身を見せる）。
pub fn whole_file(data: impl Into<Blob>) -> FileDiff {
    let data = data.into();
    let binary = is_binary(&data);
    let lines = if binary {
        Vec::new()
    } else {
        line_ranges(&data)
            .into_iter()
            .enumerate()
            .map(|(i, range)| Line {
                kind: DiffRow::CONTEXT,
                old_no: i as u32 + 1,
                new_no: i as u32 + 1,
                source: Source::New,
                range,
            })
            .collect()
    };
    FileDiff {
        old: data.clone(),
        new: data,
        headers: String::new(),
        lines,
        binary,
        added: 0,
        removed: 0,
        generated: None,
        pending: None,
        missing: Vec::new(),
        whitespace: Whitespace::Exact,
    }
}

/// 先頭 8000 バイトに NUL があればバイナリとみなす（git と同じ）。
fn is_binary(data: &[u8]) -> bool {
    data[..data.len().min(8000)].contains(&0)
}

/// 行ごとの、改行を除いたバイト範囲。imara-diff の行の区切り（`\n` まで含めて 1 行）と同じ数になる。
fn line_ranges(data: &[u8]) -> Vec<Range<u32>> {
    let mut lines = Vec::new();
    let mut start = 0;
    while start < data.len() {
        let end = data[start..]
            .iter()
            .position(|&b| b == b'\n')
            .map_or(data.len(), |i| start + i + 1);
        let mut text_end = end;
        if text_end > start && data[text_end - 1] == b'\n' {
            text_end -= 1;
        }
        if text_end > start && data[text_end - 1] == b'\r' {
            text_end -= 1;
        }
        lines.push(start as u32..text_end as u32);
        start = end;
    }
    lines
}

/// 前後に `context` 行の文脈をつけた差分。hunk の見出しには git の既定の規則で関数名を添える。
pub fn file_diff(old: impl Into<Blob>, new: impl Into<Blob>, context: u32) -> FileDiff {
    file_diff_with(old, new, context, &FuncName::Default)
}

/// `file_diff` の、hunk の見出しの関数名を `funcname` の規則で探すもの。
pub fn file_diff_with(
    old: impl Into<Blob>,
    new: impl Into<Blob>,
    context: u32,
    funcname: &FuncName,
) -> FileDiff {
    file_diff_ws(old, new, context, funcname, Whitespace::Exact)
}

/// `file_diff_with` の、`whitespace` の空白を無視して行を比べるもの（git diff の `-w` など）。空白だけが違う行は
/// 変わっていない行として、変更後の形で見せる。
pub fn file_diff_ws(
    old: impl Into<Blob>,
    new: impl Into<Blob>,
    context: u32,
    funcname: &FuncName,
    whitespace: Whitespace,
) -> FileDiff {
    file_diff_folded(old, new, context, None, funcname, whitespace)
}

/// 変更のない所（隙間）の開き方: `gap` 番目の隙間を、上（前の変更に続く所）から `top` 行、下（次の変更の手前）
/// から `bottom` 行だけ見せる。足して隙間の行数以上なら、すべて見せる。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct GapOpen {
    pub gap: u32,
    pub top: u32,
    pub bottom: u32,
}

/// `file_diff_ws` の、変更のない所（隙間）を少しずつ開いたり閉じたりできるもの（Working Copy）。隙間はファイルの
/// 頭・hunk の間・ファイルの末尾の変わっていない行で、1 行以上あるものを頭から 0, 1, … と数える（隙間の行の順）。
/// ファイルの頭から変わっているときも、最初の hunk の見出しとして 0 行の隙間の行を置く（隙間 0）。`open` が `Some` なら、hunk の見出しの行は置かず、1 行以上ある隙間ごとに隙間の行（`HUNK`）を
/// 1 つ置く。隙間の行の `old_no` は隠している行数、`new_no` は見せている行数、文字は次の hunk の関数名（なければ
/// 空）。`open` で開いた分は、上の分を隙間の行の前に、下の分を後に、変わっていない行として並べる。`open` が
/// `None` なら `file_diff_ws` と同じ。
pub fn file_diff_folded(
    old: impl Into<Blob>,
    new: impl Into<Blob>,
    context: u32,
    open: Option<&[GapOpen]>,
    funcname: &FuncName,
    whitespace: Whitespace,
) -> FileDiff {
    let (old, new) = (old.into(), new.into());
    let mut diff = FileDiff {
        old: old.clone(),
        new: new.clone(),
        headers: String::new(),
        lines: Vec::new(),
        binary: is_binary(&old) || is_binary(&new),
        added: 0,
        removed: 0,
        generated: None,
        pending: None,
        missing: Vec::new(),
        whitespace,
    };
    if diff.binary {
        return diff;
    }
    let old_lines = line_ranges(&old);
    let new_lines = line_ranges(&new);
    let d = if whitespace == Whitespace::Exact {
        let input = InternedInput::new(&old[..], &new[..]);
        debug_assert_eq!(input.before.len(), old_lines.len());
        debug_assert_eq!(input.after.len(), new_lines.len());
        let mut d = Diff::compute(Algorithm::Histogram, &input);
        d.postprocess_lines(&input);
        d
    } else {
        let input = InternedInput::new(
            KeyedLines {
                data: &old,
                lines: &old_lines,
                whitespace,
            },
            KeyedLines {
                data: &new,
                lines: &new_lines,
                whitespace,
            },
        );
        let mut d = Diff::compute(Algorithm::Histogram, &input);
        d.postprocess_lines(&input);
        d
    };
    diff.added = d.count_additions();
    diff.removed = d.count_removals();

    // 間が 2 * context 行以下の変更は 1 つの hunk にまとめる。
    let hunks: Vec<_> = d.hunks().collect();
    let mut groups: Vec<Vec<imara_diff::Hunk>> = Vec::new();
    for h in hunks {
        match groups.last_mut() {
            Some(g)
                if h.before.start - g.last().unwrap().before.end <= context.saturating_mul(2) =>
            {
                g.push(h)
            }
            _ => groups.push(vec![h]),
        }
    }

    let n_old = old_lines.len() as u32;
    let mut searched_down_to = 0u32;
    let mut last_func: Option<String> = None;
    let folded = open.is_some();
    let open = open.unwrap_or(&[]);
    // 前の hunk の終わり（変更前・変更後の行）。隙間はそこから次の hunk の始まりまで。
    let (mut prev_old, mut prev_new) = (0u32, 0u32);
    let groups_count = groups.len();
    // 変わっていない行を、変更前の `o` 行目（変更後は `n` 行目）から `count` 行並べる。
    let context_lines = |diff: &mut FileDiff, o: u32, n: u32, count: u32| {
        for i in 0..count {
            diff.lines.push(Line {
                kind: DiffRow::CONTEXT,
                old_no: o + i + 1,
                new_no: n + i + 1,
                source: Source::New,
                range: new_lines[(n + i) as usize].clone(),
            });
        }
    };
    // 隙間の行（変更前の `o` 行目から `len` 行の隙間。開いた分は前後に並べる）。
    let mut gap = 0u32;
    // `header` なら、0 行でも置く（ファイルの頭から変わっている hunk の見出し）。
    let mut gap_row =
        |diff: &mut FileDiff, o: u32, n: u32, len: u32, func: Option<&str>, header: bool| {
            if len == 0 && !header {
                return;
            }
            let (top, bottom) = open
                .iter()
                .find(|g| g.gap == gap)
                .map_or((0, 0), |g| (g.top, g.bottom));
            let top = top.min(len);
            let bottom = bottom.min(len - top);
            context_lines(diff, o, n, top);
            let text_start = diff.headers.len() as u32;
            diff.headers += func.unwrap_or("");
            diff.lines.push(Line {
                kind: DiffRow::HUNK,
                old_no: len - top - bottom,
                new_no: top + bottom,
                source: Source::Header,
                range: text_start..diff.headers.len() as u32,
            });
            context_lines(diff, o + len - bottom, n + len - bottom, bottom);
            gap += 1;
        };
    for (index, group) in groups.into_iter().enumerate() {
        let first = &group[0];
        let last = group.last().unwrap();
        let start_old = first.before.start.saturating_sub(context);
        let end_old = last.before.end.saturating_add(context).min(n_old);
        // 変更前と変更後の行は、変更のない所では同じ差だけずれている。
        let start_new = first.after.start - (first.before.start - start_old);
        let end_new = last.after.end + (end_old - last.before.end);

        // 関数名: hunk の手前の行を上へたどる（git と同じく変更前の側）。前の hunk でたどった所より上は、前の
        // 答えをそのまま使う。
        let mut at = start_old;
        let found = loop {
            if at <= searched_down_to {
                break last_func.clone();
            }
            at -= 1;
            if let Some(f) = funcname.matches(
                &old[old_lines[at as usize].start as usize..old_lines[at as usize].end as usize],
            ) {
                break Some(f);
            }
        };
        searched_down_to = start_old;
        last_func = found.clone();

        if folded {
            gap_row(
                &mut diff,
                prev_old,
                prev_new,
                start_old - prev_old,
                found.as_deref(),
                index == 0,
            );
        } else {
            let header_start = diff.headers.len() as u32;
            let count = |start: u32, end: u32| match end - start {
                1 => format!("{}", start + 1),
                0 => format!("{start},0"),
                n => format!("{},{n}", start + 1),
            };
            diff.headers += &format!(
                "@@ -{} +{} @@",
                count(start_old, end_old),
                count(start_new, end_new)
            );
            if let Some(f) = found {
                diff.headers.push(' ');
                diff.headers += &f;
            }
            diff.lines.push(Line {
                kind: DiffRow::HUNK,
                old_no: 0,
                new_no: 0,
                source: Source::Header,
                range: header_start..diff.headers.len() as u32,
            });
        }

        let (mut o, mut n) = (start_old, start_new);
        for h in &group {
            context_lines(&mut diff, o, n, h.before.start - o);
            for r in h.before.clone() {
                diff.lines.push(Line {
                    kind: DiffRow::REMOVED,
                    old_no: r + 1,
                    new_no: 0,
                    source: Source::Old,
                    range: old_lines[r as usize].clone(),
                });
            }
            for a in h.after.clone() {
                diff.lines.push(Line {
                    kind: DiffRow::ADDED,
                    old_no: 0,
                    new_no: a + 1,
                    source: Source::New,
                    range: new_lines[a as usize].clone(),
                });
            }
            o = h.before.end;
            n = h.after.end;
        }
        context_lines(&mut diff, o, n, end_old - o);
        debug_assert_eq!(n + end_old - o, end_new);
        (prev_old, prev_new) = (end_old, end_new);
        // 末尾の隙間（変わっていない残りの行）。
        if folded && index + 1 == groups_count {
            gap_row(&mut diff, end_old, end_new, n_old - end_old, None, false);
        }
    }
    diff
}

/// 行ごとの、改行まで含めたバイト範囲。
fn full_line_ranges(data: &[u8]) -> Vec<Range<usize>> {
    let mut lines = Vec::new();
    let mut start = 0;
    while start < data.len() {
        let end = data[start..]
            .iter()
            .position(|&b| b == b'\n')
            .map_or(data.len(), |i| start + i + 1);
        lines.push(start..end);
        start = end;
    }
    lines
}

/// 変更前の中身に、`apply` が真を返す行の変更（追加・削除）だけを反映した中身。
/// stage では選んだ行を、unstage では選ばなかった行を反映する（stage 済みの差分に対して）。
pub fn apply_selection(diff: &FileDiff, apply: impl Fn(usize) -> bool) -> Vec<u8> {
    let old = full_line_ranges(&diff.old);
    let new = full_line_ranges(&diff.new);
    let mut out = Vec::with_capacity(diff.old.len().max(diff.new.len()));
    let push = |out: &mut Vec<u8>, bytes: &[u8]| {
        // 改行のない最後の行の後ろに行を足すときは、改行を補う。
        if out.last().is_some_and(|&b| b != b'\n') {
            out.push(b'\n');
        }
        out.extend_from_slice(bytes);
    };
    // 次に写す変更前の行（0 始まり）。
    let mut next_old = 0usize;
    for (row, line) in diff.lines.iter().enumerate() {
        match line.kind {
            DiffRow::CONTEXT | DiffRow::REMOVED => {
                let at = line.old_no as usize - 1;
                for r in &old[next_old..at] {
                    push(&mut out, &diff.old[r.clone()]);
                }
                next_old = at + 1;
                if line.kind == DiffRow::CONTEXT || !apply(row) {
                    push(&mut out, &diff.old[old[at].clone()]);
                }
            }
            DiffRow::ADDED if apply(row) => {
                push(&mut out, &diff.new[new[line.new_no as usize - 1].clone()])
            }
            _ => {}
        }
    }
    for r in &old[next_old..] {
        push(&mut out, &diff.old[r.clone()]);
    }
    out
}

/// `diff`（index から作業ツリーへ。どちらも git に入れる形）の `discard` が真を返す行の変更を、作業ツリーから
/// 取り除いた中身（作業ツリーに書く形）。
///
/// 残す行は `worktree`（作業ツリーのファイルの生のバイト）の行を、改行も含めてそのまま使う。戻す行（index の行）は
/// `index_worktree`（index の blob を作業ツリーの形にしたもの。checkout と同じ改行）の行を使う。こうして、選んだ行の
/// ほかは 1 バイトも変えない（改行が混ざったファイルや、設定と違う改行のファイルでも）。
///
/// 作業ツリーの形と git に入れる形が行ごとに対応しない（改行のほかも変わる・行の数が変わる。
/// `working-tree-encoding` など）ときは None。
pub fn discard_selection(
    diff: &FileDiff,
    discard: impl Fn(usize) -> bool,
    worktree: &[u8],
    index_worktree: &[u8],
) -> Option<Vec<u8>> {
    let raw = same_lines(worktree, &diff.new)?;
    let restored = same_lines(index_worktree, &diff.old)?;
    // 改行のない最後の行の後ろに行を足すときに補う改行。
    let eol: &[u8] = if worktree.windows(2).any(|w| w == b"\r\n") {
        b"\r\n"
    } else {
        b"\n"
    };
    let mut out = Vec::with_capacity(worktree.len());
    let push = |out: &mut Vec<u8>, bytes: &[u8]| {
        if out.last().is_some_and(|&b| b != b'\n') {
            out.extend_from_slice(eol);
        }
        out.extend_from_slice(bytes);
    };
    // 次に写す行（0 始まり）。差分に出ない行は両方で同じなので、作業ツリーの側から写す。
    let (mut next_old, mut next_new) = (0usize, 0usize);
    let copy_until = |out: &mut Vec<u8>, next_new: &mut usize, end: usize| {
        for r in &raw[*next_new..end] {
            push(out, &worktree[r.clone()]);
        }
        *next_new = end;
    };
    for (row, line) in diff.lines.iter().enumerate() {
        match line.kind {
            DiffRow::CONTEXT => {
                let (at_old, at_new) = (line.old_no as usize - 1, line.new_no as usize - 1);
                copy_until(&mut out, &mut next_new, at_new + 1);
                next_old = at_old + 1;
            }
            DiffRow::REMOVED => {
                let at = line.old_no as usize - 1;
                let end = next_new + (at - next_old);
                copy_until(&mut out, &mut next_new, end);
                next_old = at + 1;
                if discard(row) {
                    push(&mut out, &index_worktree[restored[at].clone()]);
                }
            }
            DiffRow::ADDED => {
                let at = line.new_no as usize - 1;
                next_old += at - next_new;
                copy_until(&mut out, &mut next_new, at);
                next_new = at + 1;
                if !discard(row) {
                    push(&mut out, &worktree[raw[at].clone()]);
                }
            }
            _ => {}
        }
    }
    copy_until(&mut out, &mut next_new, raw.len());
    Some(out)
}

/// `form`（作業ツリーの形）と `git`（git に入れる形）が、改行のほかは同じ行の並びなら、`form` の行の範囲（改行を含む）。
fn same_lines(form: &[u8], git: &[u8]) -> Option<Vec<Range<usize>>> {
    let a = full_line_ranges(form);
    let b = full_line_ranges(git);
    let same = a.len() == b.len()
        && a.iter()
            .zip(&b)
            .all(|(x, y)| line_body(&form[x.clone()]) == line_body(&git[y.clone()]));
    same.then_some(a)
}

/// 行の末尾の改行（`\n`・`\r\n`）を除いたもの。
fn line_body(line: &[u8]) -> &[u8] {
    let line = line.strip_suffix(b"\n").unwrap_or(line);
    line.strip_suffix(b"\r").unwrap_or(line)
}

/// `before` から `after` への行の差分で、`before` の消された行と `after` の足された行の印。
fn changed_lines(before: &[u8], after: &[u8]) -> (Vec<bool>, Vec<bool>) {
    let input = InternedInput::new(before, after);
    let mut removed = vec![false; input.before.len()];
    let mut added = vec![false; input.after.len()];
    let mut d = Diff::compute(Algorithm::Histogram, &input);
    d.postprocess_lines(&input);
    for h in d.hunks() {
        for r in h.before {
            removed[r as usize] = true;
        }
        for a in h.after {
            added[a as usize] = true;
        }
    }
    (removed, added)
}

/// HEAD と作業ツリーの差分 `diff` の各行について、その変更が `index` に入っているか（変更の行以外は false）。
/// 消した行は「HEAD と index の差分でも消えている」、足した行は「index と作業ツリーの差分で足されていない」
/// なら入っているとみなす。index が「HEAD に `diff` の変更の一部を当てたもの」として表せなければ
/// （作業ツリーで書き戻した変更が index にだけあるなど）None。
pub fn staged_lines(diff: &FileDiff, index: &[u8]) -> Option<Vec<bool>> {
    if diff.binary || is_binary(index) {
        return None;
    }
    let (removed_in_index, _) = changed_lines(&diff.old, index);
    let (_, added_after_index) = changed_lines(index, &diff.new);
    let staged: Vec<bool> = diff
        .lines
        .iter()
        .map(|l| match l.kind {
            DiffRow::REMOVED => removed_in_index[l.old_no as usize - 1],
            DiffRow::ADDED => !added_after_index[l.new_no as usize - 1],
            _ => false,
        })
        .collect();
    (apply_selection(diff, |r| staged[r]) == index).then_some(staged)
}

/// 行の中のバイトの位置 `at` を、FE の符号単位の位置に直す。
fn units(encoding: StringEncoding, text: &[u8], at: usize) -> u32 {
    if encoding == StringEncoding::Utf8 || text[..at].is_ascii() {
        at as u32
    } else {
        String::from_utf8_lossy(&text[..at]).encode_utf16().count() as u32
    }
}

/// 続けて並ぶ削除行と追加行を 1 行ずつ組にして、変わった単語を FE の符号単位で返す。
fn word_highlights(diff: &FileDiff, encoding: StringEncoding) -> Vec<Highlight> {
    let units = |text: &[u8], at: usize| units(encoding, text, at);
    let mut out = Vec::new();
    let lines = &diff.lines;
    let mut i = 0;
    while i < lines.len() {
        if lines[i].kind != DiffRow::REMOVED {
            i += 1;
            continue;
        }
        let removed_start = i;
        while i < lines.len() && lines[i].kind == DiffRow::REMOVED {
            i += 1;
        }
        let added_start = i;
        while i < lines.len() && lines[i].kind == DiffRow::ADDED {
            i += 1;
        }
        for (r, a) in (removed_start..added_start).zip(added_start..i) {
            let (old, new) = (diff.text(&lines[r]), diff.text(&lines[a]));
            let Some((removed, added)) = crate::words::changed_words(old, new) else {
                continue;
            };
            for (row, text, ranges) in [(r, old, removed), (a, new, added)] {
                out.extend(ranges.into_iter().map(|x| Highlight {
                    row: row as u32,
                    start: units(text, x.start),
                    end: units(text, x.end),
                }));
            }
        }
    }
    out
}

impl FileDiff {
    pub fn text(&self, line: &Line) -> &[u8] {
        let r = line.range.start as usize..line.range.end as usize;
        match line.source {
            Source::Old => &self.old[r],
            Source::New => &self.new[r],
            Source::Header => &self.headers.as_bytes()[r],
        }
    }
}

/// FE 向けの差分。行の文字列は、変更前・変更後の blob（文字列置き場の 1 番以降）を直接指す。
/// 1 ファイルの差分のほか、コミットの全ファイルを見出しの行（`DiffRow::FILE`）でつないだもの（`StackedDiff`）もある。
pub struct DiffView {
    pub rows: Vec<DiffRow>,
    /// 削除行と追加行の組の中で、変わった単語の範囲。
    pub highlights: Vec<Highlight>,
    pub strings: StringTable,
    pub binary: bool,
    pub added: u32,
    pub removed: u32,
    /// 後から色付けするための、ファイルごとの中身と各行が指す場所。
    #[cfg_attr(not(feature = "syntax"), allow(dead_code))]
    pub(crate) parts: Vec<Part>,
    #[cfg_attr(not(feature = "syntax"), allow(dead_code))]
    pub(crate) encoding: StringEncoding,
}

/// 差分の表示の中の、1 ファイル分の行。
#[cfg_attr(not(feature = "syntax"), allow(dead_code))]
pub(crate) struct Part {
    /// ファイルのパス（色付けの言語を決める）。
    pub(crate) path: String,
    pub(crate) old: Blob,
    pub(crate) new: Blob,
    /// この部分の最初の行（表示の中の番号）。
    pub(crate) first_row: u32,
    /// 各行が指す場所（`first_row` からの順）。
    pub(crate) sources: Vec<(Source, Range<u32>)>,
}

/// `DiffView` を組み立てる。ファイルの中身は共有したまま、行が指す場所だけを作る。
struct ViewBuilder {
    strings: StringTableBuilder,
    rows: Vec<DiffRow>,
    highlights: Vec<Highlight>,
    parts: Vec<Part>,
    encoding: StringEncoding,
}

impl ViewBuilder {
    fn new(profile: &FrontendProfile) -> Self {
        Self {
            strings: StringTableBuilder::new(profile.string),
            rows: Vec::new(),
            highlights: Vec::new(),
            parts: Vec::new(),
            encoding: profile.string,
        }
    }

    /// `diff` の行を足す。
    fn push_file(&mut self, path: &str, diff: &FileDiff) {
        let headers = Blob::from(diff.headers.clone().into_bytes());
        let sources = [
            (self.strings.share(diff.old.clone()), &diff.old),
            (self.strings.share(diff.new.clone()), &diff.new),
            (self.strings.share(headers.clone()), &headers),
        ];
        let first_row = self.rows.len() as u32;
        for l in &diff.lines {
            let (buf, data) = sources[l.source as usize];
            let text = self
                .strings
                .add(buf, &data[l.range.start as usize..l.range.end as usize]);
            self.rows.push(DiffRow {
                kind: l.kind,
                flags: 0,
                _pad: [0; 2],
                old_no: l.old_no,
                new_no: l.new_no,
                text,
            });
        }
        self.highlights
            .extend(
                word_highlights(diff, self.encoding)
                    .into_iter()
                    .map(|h| Highlight {
                        row: h.row + first_row,
                        ..h
                    }),
            );
        self.parts.push(Part {
            path: path.to_owned(),
            old: diff.old.clone(),
            new: diff.new.clone(),
            first_row,
            sources: diff
                .lines
                .iter()
                .map(|l| (l.source, l.range.clone()))
                .collect(),
        });
    }

    fn finish(self, binary: bool, added: u32, removed: u32) -> DiffView {
        DiffView {
            rows: self.rows,
            highlights: self.highlights,
            strings: self.strings.finish(),
            binary,
            added,
            removed,
            parts: self.parts,
            encoding: self.encoding,
        }
    }
}

impl DiffView {
    pub fn new(diff: &FileDiff, profile: &FrontendProfile) -> Self {
        let mut builder = ViewBuilder::new(profile);
        builder.push_file("", diff);
        builder.finish(diff.binary, diff.added, diff.removed)
    }

    pub fn with_path(mut self, path: &str) -> Self {
        if let Some(part) = self.parts.first_mut() {
            part.path = path.to_owned();
        }
        self
    }

    /// 構文の色付け。変更前・変更後のファイル全体を解析して、各行に割り当てる。時間がかかることがあるので、
    /// FE は差分を色なしで先に表示し、これを裏で呼ぶ。言語がわからなければ空。
    #[cfg(feature = "syntax")]
    pub fn syntax(&self) -> Vec<SyntaxSpan> {
        let mut out = Vec::new();
        for part in &self.parts {
            self.part_syntax(part, &mut out);
        }
        out
    }

    #[cfg(feature = "syntax")]
    fn part_syntax(&self, part: &Part, out: &mut Vec<SyntaxSpan>) {
        // 言語は名前と中身（shebang、`.h` の C++ らしさ）で決める。消したファイルは古い側の中身で。とびとびに選んだ
        // コミットでは、見出しが「パス — 短い ID」なので、パスだけを見る。
        let path = part.path.split(" — ").next().unwrap_or(&part.path);
        let sample = if part.new.is_empty() {
            &part.old
        } else {
            &part.new
        };
        if amonhen_syntax::Language::detect(path, sample).is_none()
            || is_binary(&part.old)
            || is_binary(&part.new)
        {
            return;
        }
        let uses = |side: Source| part.sources.iter().any(|(s, _)| *s == side);
        let tokens = |side: Source, data: &[u8]| {
            if uses(side) {
                amonhen_syntax::highlight(path, data)
            } else {
                Vec::new()
            }
        };
        let (old, new) = (
            tokens(Source::Old, &part.old),
            tokens(Source::New, &part.new),
        );
        for (i, (source, range)) in part.sources.iter().enumerate() {
            let (data, tokens) = match source {
                Source::Old => (&part.old, &old),
                Source::New => (&part.new, &new),
                Source::Header => continue,
            };
            let text = &data[range.start as usize..range.end as usize];
            // 行の先頭より後ろで終わる最初のトークンから、行の終わりまで。
            let first = tokens.partition_point(|t| t.end <= range.start);
            for t in tokens[first..].iter().take_while(|t| t.start < range.end) {
                let start = t.start.max(range.start) - range.start;
                let end = t.end.min(range.end) - range.start;
                out.push(SyntaxSpan {
                    row: part.first_row + i as u32,
                    start: units(self.encoding, text, start as usize),
                    end: units(self.encoding, text, end as usize),
                    kind: t.kind,
                    _pad: [0; 3],
                });
            }
        }
    }

    #[cfg(not(feature = "syntax"))]
    pub fn syntax(&self) -> Vec<SyntaxSpan> {
        Vec::new()
    }
}

/// コミットの全ファイルの差分。一度計算しておき、畳むファイルを変えるたびに `view` で表示を作り直す。
pub struct StackedDiff {
    /// パスと差分（コミットの変更ファイルの順）。
    pub files: Vec<(String, FileDiff)>,
}

impl StackedDiff {
    /// partial clone で中身が手元になく、差分を取っていないファイルの数（FE は「取ってくる」の帯に出す）。
    pub fn missing_files(&self) -> usize {
        self.files
            .iter()
            .filter(|(_, d)| !d.missing.is_empty())
            .count()
    }

    /// 手元にない中身（重なりは 1 つ）。
    pub fn missing_ids(&self) -> Vec<amonhen_model::Oid> {
        let mut seen = amonhen_model::OidSet::default();
        self.files
            .iter()
            .flat_map(|(_, d)| d.missing.iter().copied())
            .filter(|id| seen.insert(*id))
            .collect()
    }

    /// `file` 番目のファイルが生成物か（最初は畳む）。`.gitattributes` の `linguist-generated` があればそれに従い、
    /// なければ lock ファイルと縮めたファイル（`.min.js`・`.min.css`）。
    pub fn generated(&self, file: usize) -> bool {
        let Some((path, diff)) = self.files.get(file) else {
            return false;
        };
        diff.generated.unwrap_or_else(|| {
            const LOCKFILES: [&str; 12] = [
                "Cargo.lock",
                "package-lock.json",
                "yarn.lock",
                "pnpm-lock.yaml",
                "Gemfile.lock",
                "poetry.lock",
                "composer.lock",
                "go.sum",
                "Package.resolved",
                "Podfile.lock",
                "bun.lockb",
                "uv.lock",
            ];
            // とびとびに選んだコミットでは、見出しが「パス — 短い ID」。
            let path = path.split(" — ").next().unwrap_or(path);
            let name = path.rsplit('/').next().unwrap_or(path);
            LOCKFILES.contains(&name) || name.ends_with(".min.js") || name.ends_with(".min.css")
        })
    }

    /// `files` のうち、まだ差分を取っていないファイルの番号とその変更、空白の扱い（`Repository::pending_diffs` に
    /// 渡す。並べた差分から写すので、取っている間に並べた差分を使っても構わない）。
    pub fn pending(
        &self,
        files: &[usize],
    ) -> (Vec<usize>, Vec<amonhen_model::FileChange>, Whitespace) {
        let mut out = (Vec::new(), Vec::new(), Whitespace::Exact);
        for &i in files {
            let Some((_, d)) = self.files.get(i) else {
                continue;
            };
            if let (Some(change), true) = (&d.pending, d.missing.is_empty()) {
                out.0.push(i);
                out.1.push((**change).clone());
                out.2 = d.whitespace;
            }
        }
        out
    }

    /// `Repository::pending_diffs` で取った差分を入れる（`files[i]` 番目に `diffs[i]`）。その間にほかで取った
    /// ファイル（もう `pending` でない）はそのまま。
    pub fn fill(&mut self, files: &[usize], diffs: Vec<FileDiff>) {
        for (&i, d) in files.iter().zip(diffs) {
            if let Some((_, slot)) = self.files.get_mut(i)
                && slot.pending.is_some()
                && slot.missing.is_empty()
            {
                *slot = d;
            }
        }
    }

    /// 各ファイルの見出しの行（`DiffRow::FILE`。文字列はパス、`old_no` は削除の行数、`new_no` は追加の行数）に、
    /// 畳まないファイルの差分の行を続けた表示。`collapsed[i]` が true のファイルは見出しだけ。
    pub fn view(&self, collapsed: &[bool], profile: &FrontendProfile) -> DiffView {
        let mut builder = ViewBuilder::new(profile);
        // 見出しのパスは 1 つのバッファに並べて共有する。
        let names: Vec<u8> = self.files.iter().flat_map(|(p, _)| p.bytes()).collect();
        let names = Arc::new(names);
        let names_buf = builder.strings.share(names.clone());
        let (mut at, mut added, mut removed) = (0usize, 0, 0);
        for (i, (path, diff)) in self.files.iter().enumerate() {
            let hidden = collapsed.get(i).copied().unwrap_or(false);
            let mut flags = 0;
            if hidden {
                flags |= DiffRow::COLLAPSED;
            }
            if diff.binary {
                flags |= DiffRow::BINARY;
            }
            if !diff.missing.is_empty() {
                flags |= DiffRow::MISSING;
            } else if diff.pending.is_some() {
                flags |= DiffRow::PENDING;
            }
            let text = builder.strings.add(names_buf, &names[at..at + path.len()]);
            at += path.len();
            builder.rows.push(DiffRow {
                kind: DiffRow::FILE,
                flags,
                _pad: [0; 2],
                old_no: diff.removed,
                new_no: diff.added,
                text,
            });
            added += diff.added;
            removed += diff.removed;
            if !hidden && !diff.binary && diff.pending.is_none() {
                builder.push_file(path, diff);
            }
        }
        builder.finish(false, added, removed)
    }
}

/// partial clone で中身が手元にないファイルの、差分を取っていない形（`missing` が手元にない中身、`pending` が
/// その変更。利用者が頼んだら取って取り直す）。行も行数もない。
pub fn missing_file(
    change: amonhen_model::FileChange,
    missing: Vec<amonhen_model::Oid>,
    whitespace: Whitespace,
) -> FileDiff {
    let mut d = whole_file(Vec::new());
    d.pending = Some(Box::new(change));
    d.missing = missing;
    d.whitespace = whitespace;
    d
}

/// `git range-diff` の差分の差分（`RangePair::diff` の行）を、ほかの差分と同じ形にする。外側の記号で行の種類を
/// 決め、残り（それぞれの版のパッチの行。内側の記号を含む）を文字列にする。行番号はそれぞれの版のパッチの中の
/// 番号。変わった単語の強調も、ふつうの差分と同じにかかる。
pub fn range_diff_file<S: AsRef<str>>(lines: &[S]) -> FileDiff {
    let (mut old, mut new, mut headers) = (Vec::new(), Vec::new(), String::new());
    let (mut old_no, mut new_no) = (0, 0);
    let mut out = Vec::with_capacity(lines.len());
    let (mut added, mut removed) = (0, 0);
    let push = |buf: &mut Vec<u8>, text: &str| {
        let start = buf.len() as u32;
        buf.extend_from_slice(text.as_bytes());
        let range = start..buf.len() as u32;
        buf.push(b'\n');
        range
    };
    for line in lines {
        let line = line.as_ref();
        let (kind, text) = match line.as_bytes().first() {
            Some(b'@') => (DiffRow::HUNK, line),
            Some(b'-') => (DiffRow::REMOVED, &line[1..]),
            Some(b'+') => (DiffRow::ADDED, &line[1..]),
            Some(_) => (DiffRow::CONTEXT, &line[1..]),
            None => (DiffRow::CONTEXT, ""),
        };
        let l = match kind {
            DiffRow::HUNK => {
                let start = headers.len() as u32;
                headers.push_str(text);
                let range = start..headers.len() as u32;
                headers.push('\n');
                Line {
                    kind,
                    old_no: 0,
                    new_no: 0,
                    source: Source::Header,
                    range,
                }
            }
            DiffRow::REMOVED => {
                old_no += 1;
                removed += 1;
                let range = push(&mut old, text);
                Line {
                    kind,
                    old_no,
                    new_no: 0,
                    source: Source::Old,
                    range,
                }
            }
            DiffRow::ADDED => {
                new_no += 1;
                added += 1;
                let range = push(&mut new, text);
                Line {
                    kind,
                    old_no: 0,
                    new_no,
                    source: Source::New,
                    range,
                }
            }
            _ => {
                old_no += 1;
                new_no += 1;
                let range = push(&mut old, text);
                Line {
                    kind,
                    old_no,
                    new_no,
                    source: Source::Old,
                    range,
                }
            }
        };
        out.push(l);
    }
    FileDiff {
        old: Arc::new(old).into(),
        new: Arc::new(new).into(),
        headers,
        lines: out,
        binary: false,
        added,
        removed,
        generated: None,
        pending: None,
        missing: Vec::new(),
        whitespace: Whitespace::Exact,
    }
}

/// テキスト全体の構文の色付け（マージエディタなど、行に分けずに表示するもの）。`start..end` はテキストの
/// 先頭からの UTF-16 の位置で、`row` は 0。言語がわからなければ空。
#[cfg(feature = "syntax")]
pub fn text_syntax(path: &str, text: &[u8]) -> Vec<SyntaxSpan> {
    if amonhen_syntax::Language::detect(path, text).is_none() {
        return Vec::new();
    }
    let tokens = amonhen_syntax::highlight(path, text);
    // トークンは位置の順なので、バイト位置から UTF-16 の位置へは前から順に数えて進める。
    let (mut byte, mut unit) = (0usize, 0u32);
    let mut to_units = |at: usize| {
        let chunk = &text[byte..at];
        unit += if chunk.is_ascii() {
            chunk.len() as u32
        } else {
            String::from_utf8_lossy(chunk).encode_utf16().count() as u32
        };
        byte = at;
        unit
    };
    tokens
        .iter()
        .map(|t| SyntaxSpan {
            row: 0,
            start: to_units(t.start as usize),
            end: to_units(t.end as usize),
            kind: t.kind,
            _pad: [0; 3],
        })
        .collect()
}

#[cfg(not(feature = "syntax"))]
pub fn text_syntax(_path: &str, _text: &[u8]) -> Vec<SyntaxSpan> {
    Vec::new()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn shows_a_range_diff_like_a_diff() {
        let diff = range_diff_file(&[
            "@@ f: one",
            "  2",
            "-+let x = 1;",
            "++let x = 2;",
            "     msg",
            "",
        ]);
        let kinds: Vec<u8> = diff.lines.iter().map(|l| l.kind).collect();
        assert_eq!(
            kinds,
            [
                DiffRow::HUNK,
                DiffRow::CONTEXT,
                DiffRow::REMOVED,
                DiffRow::ADDED,
                DiffRow::CONTEXT,
                DiffRow::CONTEXT
            ]
        );
        let texts: Vec<&[u8]> = diff.lines.iter().map(|l| diff.text(l)).collect();
        assert_eq!(
            texts,
            [
                &b"@@ f: one"[..],
                b" 2",
                b"+let x = 1;",
                b"+let x = 2;",
                b"    msg",
                b""
            ]
        );
        assert_eq!((diff.lines[2].old_no, diff.lines[3].new_no), (2, 2));
        assert_eq!((diff.added, diff.removed), (1, 1));
        let view = DiffView::new(&diff, &FrontendProfile::MACOS);
        assert_eq!(view.rows.len(), 6);
        assert!(!view.highlights.is_empty(), "変わった単語を強調する");
    }

    #[test]
    fn stacks_files_under_headers_and_collapses_them() {
        let a = file_diff(
            Arc::new(b"1\n2\n".to_vec()),
            Arc::new(b"1\nx\n".to_vec()),
            3,
        );
        let b = file_diff(Arc::new(b"".to_vec()), Arc::new(b"new\n".to_vec()), 3);
        let stacked = StackedDiff {
            files: vec![("a.txt".into(), a), ("dir/b.rs".into(), b)],
        };
        let profile = FrontendProfile::MACOS;
        let view = stacked.view(&[false, false], &profile);
        let kinds: Vec<u8> = view.rows.iter().map(|r| r.kind).collect();
        // a.txt: 見出し、@@、1、-2、+x。dir/b.rs: 見出し、@@、+new。
        assert_eq!(
            kinds,
            [
                DiffRow::FILE,
                DiffRow::HUNK,
                DiffRow::CONTEXT,
                DiffRow::REMOVED,
                DiffRow::ADDED,
                DiffRow::FILE,
                DiffRow::HUNK,
                DiffRow::ADDED
            ]
        );
        assert_eq!(view.strings.bytes(view.rows[5].text), b"dir/b.rs");
        assert_eq!((view.rows[0].old_no, view.rows[0].new_no), (1, 1));
        assert_eq!((view.added, view.removed), (2, 1));
        // 単語の強調は、つないだ後の行の番号になる。
        assert!(view.highlights.iter().all(|h| h.row == 3 || h.row == 4));
        // 畳んだファイルは見出しだけ。
        let view = stacked.view(&[true, false], &profile);
        assert_eq!(view.rows.len(), 4);
        assert_eq!(view.rows[0].flags & DiffRow::COLLAPSED, DiffRow::COLLAPSED);
        assert_eq!(view.rows[1].kind, DiffRow::FILE);
    }

    #[cfg(feature = "syntax")]
    #[test]
    fn colors_whole_text_in_utf16_units() {
        let text = "// é\nfn main() {}\n";
        let spans = text_syntax("a.rs", text.as_bytes());
        let comment = spans
            .iter()
            .find(|s| s.kind == SyntaxSpan::COMMENT)
            .unwrap();
        assert_eq!((comment.start, comment.end), (0, 4), "é は UTF-16 で 1 つ");
        let keyword = spans
            .iter()
            .find(|s| s.kind == SyntaxSpan::KEYWORD)
            .unwrap();
        let utf16: Vec<u16> = text.encode_utf16().collect();
        assert_eq!(
            String::from_utf16(&utf16[keyword.start as usize..keyword.end as usize]).unwrap(),
            "fn"
        );
        assert!(text_syntax("a.unknown", text.as_bytes()).is_empty());
    }

    fn render(d: &FileDiff) -> String {
        d.lines
            .iter()
            .map(|l| {
                let prefix = match l.kind {
                    DiffRow::ADDED => "+",
                    DiffRow::REMOVED => "-",
                    DiffRow::HUNK => "",
                    _ => " ",
                };
                format!("{prefix}{}\n", String::from_utf8_lossy(d.text(l)))
            })
            .collect()
    }

    fn diff(old: &str, new: &str, context: u32) -> FileDiff {
        file_diff(
            Arc::new(old.as_bytes().to_vec()),
            Arc::new(new.as_bytes().to_vec()),
            context,
        )
    }

    fn folded(old: &str, new: &str, context: u32, open: &[GapOpen]) -> FileDiff {
        file_diff_folded(
            Arc::new(old.as_bytes().to_vec()),
            Arc::new(new.as_bytes().to_vec()),
            context,
            Some(open),
            &FuncName::Default,
            Whitespace::Exact,
        )
    }

    /// 行を短く: 変わっていない行は変更後の行番号、`+`・`-` は追加・削除、`~隠す/見せる:関数名` は隙間の行。
    fn tokens(d: &FileDiff) -> String {
        d.lines
            .iter()
            .map(|l| match l.kind {
                DiffRow::HUNK => format!(
                    "~{}/{}:{}",
                    l.old_no,
                    l.new_no,
                    String::from_utf8_lossy(d.text(l))
                ),
                DiffRow::ADDED => format!("+{}", l.new_no),
                DiffRow::REMOVED => format!("-{}", l.old_no),
                _ => format!("{}", l.new_no),
            })
            .collect::<Vec<_>>()
            .join(" ")
    }

    #[test]
    fn folds_unchanged_gaps_and_opens_them_a_part_at_a_time() {
        let line = |i: u32, changed: bool| match (i, changed) {
            (9, _) => "nine:\n".to_string(),
            (5, true) => " five\n".to_string(),
            (15, true) => " fifteen\n".to_string(),
            _ => format!(" {i}\n"),
        };
        let old: String = (1..=20).map(|i| line(i, false)).collect();
        let new: String = (1..=20).map(|i| line(i, true)).collect();
        let gap = |gap, top, bottom| GapOpen { gap, top, bottom };
        // 閉じたまま: 頭の隙間 1 行（1）、間の隙間 3 行（9..11、関数名は 9 行目）、末尾の隙間 2 行（19・20）。
        // hunk の見出しの行は置かない。
        let closed = folded(&old, &new, 3, &[]);
        assert_eq!(
            tokens(&closed),
            "~1/0: 2 3 4 -5 +5 6 7 8 ~3/0:nine: 12 13 14 -15 +15 16 17 18 ~2/0:"
        );
        // 間の隙間を上下 1 行ずつ、末尾を上から 1 行、頭をすべて開く。
        let opened = folded(
            &old,
            &new,
            3,
            &[gap(1, 1, 1), gap(2, 1, 0), gap(0, 0, u32::MAX)],
        );
        assert_eq!(
            tokens(&opened),
            "~0/1: 1 2 3 4 -5 +5 6 7 8 9 ~1/2:nine: 11 12 13 14 -15 +15 16 17 18 19 ~1/1:"
        );
        // 開いた差分の行でも、選んだ変更だけを当てられる。
        let row = opened
            .lines
            .iter()
            .position(|l| l.kind == DiffRow::ADDED && l.new_no == 15)
            .unwrap();
        let removed = row - 1;
        let applied = apply_selection(&opened, |r| r == row || r == removed);
        let expected: String = (1..=20).map(|i| line(i, i == 15)).collect();
        assert_eq!(applied, expected.as_bytes());
        // ファイルの頭から変わっていれば、最初の hunk の見出しとして 0 行の隙間の行を置く。
        let top = new.replacen(" 1\n", " one\n", 1);
        let at_top = folded(&old, &top, 3, &[]);
        assert!(
            tokens(&at_top).starts_with("~0/0: -1 +1 2 3 4 -5 +5"),
            "{}",
            tokens(&at_top)
        );
        // 開かないときは、今までの差分と同じ（見出しの行があり、隙間の行はない）。
        let plain = diff(&old, &new, 3);
        assert!(render(&plain).starts_with("@@ -2,7 +2,7 @@\n"));
        assert!(
            plain
                .lines
                .iter()
                .all(|l| l.kind != DiffRow::HUNK || (l.old_no, l.new_no) == (0, 0))
        );
    }

    #[test]
    fn matches_git_unified_output() {
        let old = "1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n";
        let new = "1\n2\nthree\n4\n5\n6\n7\n8\n9\n10\neleven\n";
        let d = diff(old, new, 2);
        assert_eq!(
            render(&d),
            "@@ -1,5 +1,5 @@\n 1\n 2\n-3\n+three\n 4\n 5\n@@ -9,2 +9,3 @@\n 9\n 10\n+eleven\n"
        );
        assert_eq!((d.added, d.removed), (2, 1));
        // 変更のない行は変更後の blob を直接指す。
        let ctx = &d.lines[1];
        assert_eq!((ctx.old_no, ctx.new_no, ctx.source), (1, 1, Source::New));
    }

    #[test]
    fn ignoring_whitespace_matches_git() {
        let old = "fn a() {\n  x = 1;\n  y = 2; \n  z=3;\n}\nend\n";
        let new = "fn a() {\n    x = 1;\n  y = 2;\n  z = 3;\n}\nfin\n";
        let ws = |w| {
            let d = file_diff_ws(
                Arc::new(old.as_bytes().to_vec()),
                Arc::new(new.as_bytes().to_vec()),
                1,
                &FuncName::Default,
                w,
            );
            assert_eq!(d.whitespace, w);
            render(&d)
        };
        // 期待は `git diff --no-index -U1`（`--ignore-space-at-eol`・`-b`・`-w`）の出力。
        assert_eq!(
            ws(Whitespace::AtEol),
            "@@ -1,6 +1,6 @@\n fn a() {\n-  x = 1;\n+    x = 1;\n   y = 2;\n-  z=3;\n+  z = 3;\n }\n-end\n+fin\n"
        );
        assert_eq!(
            ws(Whitespace::Change),
            "@@ -3,4 +3,4 @@ fn a() {\n   y = 2;\n-  z=3;\n+  z = 3;\n }\n-end\n+fin\n"
        );
        assert_eq!(
            ws(Whitespace::All),
            "@@ -5,2 +5,2 @@ fn a() {\n }\n-end\n+fin\n"
        );
        assert_eq!(ws(Whitespace::Exact), render(&diff(old, new, 1)));
    }

    #[test]
    fn close_changes_share_a_hunk_and_crlf_is_not_shown() {
        let d = diff("a\r\nb\r\nc\r\n", "A\r\nb\r\nC\r\n", 1);
        assert_eq!(render(&d), "@@ -1,3 +1,3 @@\n-a\n+A\n b\n-c\n+C\n");
    }

    #[test]
    fn the_view_points_ascii_lines_into_the_blobs() {
        let d = diff("a\nb\n", "a\n日本\n", 3);
        let v = DiffView::new(&d, &FrontendProfile::MACOS);
        assert_eq!(v.rows.len(), 4);
        let ctx = v.rows[1];
        assert_eq!(v.strings.bytes(ctx.text).as_ptr(), d.new.as_ptr());
        let added = v.rows[3];
        assert!(!added.text.is_ascii());
        assert_eq!(v.strings.bytes(v.rows[0].text), b"@@ -1,2 +1,2 @@");
    }

    #[test]
    fn applies_only_the_selected_lines() {
        let old = "1\n2\n3\n4\n5\n6\n7\n8\n9\n";
        let new = "1\nTWO\n3\n4\n5\n6\n7\n8\nNINE\nten\n";
        let d = diff(old, new, 1);
        // 行: @@, 1, -2, +TWO, 3, @@, 8, -9, +NINE, +ten
        let rows: Vec<&[u8]> = d.lines.iter().map(|l| d.text(l)).collect();
        assert_eq!(rows[2], b"2");
        assert_eq!(rows[9], b"ten");

        let all = apply_selection(&d, |_| true);
        assert_eq!(all, new.as_bytes());
        let none = apply_selection(&d, |_| false);
        assert_eq!(none, old.as_bytes());
        // 2 → TWO だけ（hunk 1 つ分）。
        let first = apply_selection(&d, |r| (2..=3).contains(&r));
        assert_eq!(first, b"1\nTWO\n3\n4\n5\n6\n7\n8\n9\n");
        // ten の追加だけ。
        let ten = apply_selection(&d, |r| r == 9);
        assert_eq!(ten, b"1\n2\n3\n4\n5\n6\n7\n8\n9\nten\n");
    }

    #[test]
    fn appending_after_a_last_line_without_newline() {
        let d = diff("a", "a\nb\n", 3);
        let added_b = d.lines.iter().position(|l| d.text(l) == b"b").unwrap();
        assert_eq!(apply_selection(&d, |r| r == added_b), b"a\nb\n");
    }

    #[test]
    fn highlights_changed_words_in_paired_lines() {
        let d = diff("let x = foo(1);\nkeep\n", "let x = bar(1);\nkeep\n", 1);
        let v = DiffView::new(&d, &FrontendProfile::MACOS);
        // @@, -let x = foo(1);, +let x = bar(1);, keep
        assert_eq!(
            v.highlights,
            [
                Highlight {
                    row: 1,
                    start: 8,
                    end: 11
                },
                Highlight {
                    row: 2,
                    start: 8,
                    end: 11
                }
            ]
        );
        // UTF-16 の FE では、日本語の後ろの位置は UTF-16 の符号単位で数える。
        let d = diff("名前 = foo\n", "名前 = bar\n", 1);
        let v = DiffView::new(&d, &FrontendProfile::MACOS);
        assert_eq!(
            v.highlights[0],
            Highlight {
                row: 1,
                start: 5,
                end: 8
            }
        );
    }

    #[cfg(feature = "syntax")]
    #[test]
    fn syntax_spans_are_mapped_onto_rows_in_frontend_units() {
        // 変更前の 2 行目は、1 行目から続くコメントの中。差分の断片だけ見ても色はわからない。
        let old = "/* start\n still comment */\nint a;\n";
        let new = "/* start\n still comment */\nint \u{3042} = \"\u{3044}\";\n";
        let d = diff(old, new, 3);
        let v = DiffView::new(&d, &FrontendProfile::MACOS).with_path("x.c");
        let spans = v.syntax();
        let on = |row: usize| -> Vec<(u32, u32, u8)> {
            spans
                .iter()
                .filter(|s| s.row as usize == row)
                .map(|s| (s.start, s.end, s.kind))
                .collect()
        };
        // 変更後の行番号で探す（ASCII でない行は UTF-16 に変換されている）。
        let row = |kind: u8, no: u32| {
            v.rows
                .iter()
                .position(|r| r.kind == kind && r.new_no == no)
                .unwrap()
        };
        assert_eq!(on(row(DiffRow::CONTEXT, 2)), [(0, 17, SyntaxSpan::COMMENT)]);
        // 「あ」は UTF-16 で 1 単位なので、文字列は 8..11。
        let added = on(row(DiffRow::ADDED, 3));
        assert!(added.contains(&(0, 3, SyntaxSpan::TYPE)), "{added:?}");
        assert!(added.contains(&(8, 11, SyntaxSpan::STRING)), "{added:?}");
        // とびとびに選んだコミットの見出し（「パス — 短い ID」）でも、パスの拡張子で色を付ける。
        let each = DiffView::new(&d, &FrontendProfile::MACOS).with_path("x.c — 0123abcd");
        assert_eq!(each.syntax().len(), spans.len());
        let plain = DiffView::new(&d, &FrontendProfile::MACOS).with_path("notes.txt");
        assert!(
            plain.syntax().is_empty(),
            "言語がわからなければ色を付けない"
        );
    }

    #[test]
    fn additions_to_empty_files_and_binaries() {
        assert_eq!(render(&diff("", "x\n", 3)), "@@ -0,0 +1 @@\n+x\n");
        assert!(diff("a\0b", "a\0c", 3).binary);
    }

    #[test]
    fn refuses_to_discard_when_the_forms_differ_beyond_line_endings() {
        let diff = file_diff(b"a\nb\n".to_vec(), b"a\nc\n".to_vec(), 3);
        // 行ごとに改行だけが違うなら、作業ツリーの行をそのまま使う。
        assert_eq!(
            discard_selection(&diff, |_| true, b"a\r\nc\r\n", b"a\r\nb\r\n").unwrap(),
            b"a\r\nb\r\n"
        );
        // 行の数や中身が違う（working-tree-encoding など）なら組み立てない。
        assert!(discard_selection(&diff, |_| true, b"a\nc\nd\n", b"a\nb\n").is_none());
        assert!(discard_selection(&diff, |_| true, b"a\nC\n", b"a\nb\n").is_none());
    }
}
