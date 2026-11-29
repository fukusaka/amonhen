//! tree-sitter による構文の色付け。ファイル全体を解析し、重ならないトークン（バイト範囲と種類）を返す。
//!
//! 差分の断片ではなくファイル全体を解析するので、hunk の途中から始まるコメントや文字列も正しく色が付く。
//! 種類は `amonhen_layout::SyntaxSpan` の定数で、色は FE が決める。

use std::cell::RefCell;
use std::sync::OnceLock;

use amonhen_layout::SyntaxSpan as S;
use tree_sitter_highlight::{HighlightConfiguration, HighlightEvent, Highlighter};

/// 色付けするトークン。`start..end` はソースのバイト範囲。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Token {
    pub start: u32,
    pub end: u32,
    pub kind: u8,
}

/// これより大きいファイルは色付けしない（解析に時間がかかり、差分を見る役には立たない）。
const MAX_SOURCE: usize = 4 << 20;

/// tree-sitter のキャプチャ名と種類。キャプチャ名は、ここの名前の部分をすべて含むもののうち、
/// 部分の数がいちばん多いものに割り当てられる（`function.method` は `function`）。
const NAMES: &[(&str, u8)] = &[
    ("keyword", S::KEYWORD),
    ("include", S::KEYWORD),
    ("conditional", S::KEYWORD),
    ("repeat", S::KEYWORD),
    ("string", S::STRING),
    ("character", S::STRING),
    ("string.escape", S::ESCAPE),
    ("string.special", S::ESCAPE),
    ("string.regex", S::ESCAPE),
    ("escape", S::ESCAPE),
    ("comment", S::COMMENT),
    ("number", S::NUMBER),
    ("float", S::NUMBER),
    ("boolean", S::CONSTANT),
    ("constant", S::CONSTANT),
    ("function", S::FUNCTION),
    ("method", S::FUNCTION),
    ("constructor", S::TYPE),
    ("type", S::TYPE),
    ("property", S::PROPERTY),
    ("field", S::PROPERTY),
    ("attribute", S::ATTRIBUTE),
    ("label", S::ATTRIBUTE),
    ("tag", S::TAG),
    ("operator", S::OPERATOR),
    ("variable.builtin", S::VARIABLE),
    ("variable.parameter", S::VARIABLE),
    ("module", S::MODULE),
    ("namespace", S::MODULE),
];

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Language {
    Bash,
    C,
    CSharp,
    Cpp,
    Css,
    Go,
    Html,
    Java,
    JavaScript,
    Json,
    Kotlin,
    Lua,
    Make,
    Python,
    Ruby,
    Rust,
    Swift,
    Toml,
    Tsx,
    TypeScript,
    Yaml,
}

const LANGUAGES: usize = 21;

impl Language {
    /// ファイル名（拡張子か、よく知られた名前）から言語を決める。わからなければ `None`。
    pub fn from_path(path: &str) -> Option<Self> {
        let name = path.rsplit(['/', '\\']).next().unwrap_or(path);
        match name {
            "Makefile" | "makefile" | "GNUmakefile" => return Some(Self::Make),
            "Gemfile" | "Rakefile" | "Podfile" | "Fastfile" | "Vagrantfile" | "Brewfile"
            | "Guardfile" => {
                return Some(Self::Ruby);
            }
            ".bashrc" | ".zshrc" | ".profile" | ".bash_profile" | ".zprofile" | ".zshenv"
            | ".bash_aliases" => {
                return Some(Self::Bash);
            }
            "Cargo.lock" => return Some(Self::Toml),
            "Package.resolved" | ".babelrc" | ".eslintrc" => return Some(Self::Json),
            // Bazel の Starlark は Python の文法でほぼ読める。
            "BUILD" | "BUILD.bazel" | "WORKSPACE" | "SConstruct" => return Some(Self::Python),
            _ => {}
        }
        let ext = name.rsplit_once('.')?.1.to_ascii_lowercase();
        Some(match ext.as_str() {
            "sh" | "bash" | "zsh" | "zsh-theme" => Self::Bash,
            "c" | "h" => Self::C,
            "cs" => Self::CSharp,
            "cc" | "cpp" | "cxx" | "c++" | "hh" | "hpp" | "hxx" | "h++" | "ipp" | "inl" | "mm" => {
                Self::Cpp
            }
            "css" => Self::Css,
            "go" => Self::Go,
            "html" | "htm" | "xhtml" => Self::Html,
            "java" => Self::Java,
            "js" | "mjs" | "cjs" | "jsx" => Self::JavaScript,
            "json" | "jsonc" | "webmanifest" | "geojson" => Self::Json,
            "kt" | "kts" => Self::Kotlin,
            "lua" => Self::Lua,
            "mk" | "mak" => Self::Make,
            "py" | "pyi" | "pyw" | "bzl" => Self::Python,
            "rb" | "rake" | "gemspec" => Self::Ruby,
            "rs" => Self::Rust,
            "swift" => Self::Swift,
            "toml" => Self::Toml,
            "tsx" => Self::Tsx,
            "ts" | "mts" | "cts" => Self::TypeScript,
            "yml" | "yaml" => Self::Yaml,
            _ => return None,
        })
    }

    /// ファイル名と中身から言語を決める。名前でわからなければ 1 行目の shebang（`#!/usr/bin/env python3` など）で、
    /// `.h` は中身が C++ らしければ C++ にする（C++ のクエリは C のクエリも含むので、C のヘッダでも困らない）。
    pub fn detect(path: &str, source: &[u8]) -> Option<Self> {
        if let Some(language) = Self::from_path(path) {
            let is_h = path
                .rsplit_once('.')
                .is_some_and(|(_, e)| e.eq_ignore_ascii_case("h"));
            if language == Self::C && is_h && looks_like_cpp(source) {
                return Some(Self::Cpp);
            }
            return Some(language);
        }
        Self::from_shebang(source)
    }

    /// 1 行目の `#!` からインタープリタを読む（`#!/bin/bash`、`#!/usr/bin/env -S python3 -u` など）。
    fn from_shebang(source: &[u8]) -> Option<Self> {
        let first = source.strip_prefix(b"#!")?;
        let line = first.split(|&b| b == b'\n').next()?;
        let line = std::str::from_utf8(line).ok()?;
        // env の引数（`-S` など）は飛ばし、最初のプログラム名を取る（パスは最後の部分だけ）。
        let program = line
            .split_whitespace()
            .map(|w| w.rsplit('/').next().unwrap_or(w))
            .find(|w| *w != "env" && !w.starts_with('-'))?;
        let program = program.trim_end_matches(|c: char| c.is_ascii_digit() || c == '.');
        Some(match program {
            "sh" | "bash" | "zsh" | "dash" | "ksh" => Self::Bash,
            "python" => Self::Python,
            "node" | "deno" | "bun" => Self::JavaScript,
            "ruby" => Self::Ruby,
            "lua" | "luajit" => Self::Lua,
            _ => return None,
        })
    }

    fn config(self) -> Option<&'static HighlightConfiguration> {
        static CONFIGS: [OnceLock<Option<HighlightConfiguration>>; LANGUAGES] =
            [const { OnceLock::new() }; LANGUAGES];
        CONFIGS[self as usize]
            .get_or_init(|| {
                let (language, query) = self.grammar();
                let mut config = HighlightConfiguration::new(
                    language.into(),
                    format!("{self:?}"),
                    &without_colorless_captures(&query),
                    "",
                    "",
                )
                .ok()?;
                let names: Vec<&str> = NAMES.iter().map(|(n, _)| *n).collect();
                config.configure(&names);
                Some(config)
            })
            .as_ref()
    }

    fn grammar(self) -> (tree_sitter_language::LanguageFn, String) {
        let one = |l, q: &str| (l, q.to_owned());
        match self {
            Self::Bash => one(
                tree_sitter_bash::LANGUAGE,
                tree_sitter_bash::HIGHLIGHT_QUERY,
            ),
            Self::C => one(tree_sitter_c::LANGUAGE, tree_sitter_c::HIGHLIGHT_QUERY),
            Self::CSharp => one(
                tree_sitter_c_sharp::LANGUAGE,
                tree_sitter_c_sharp::HIGHLIGHTS_QUERY,
            ),
            // C++ のクエリは C のクエリに足す形で書かれている。
            Self::Cpp => (
                tree_sitter_cpp::LANGUAGE,
                [
                    tree_sitter_cpp::HIGHLIGHT_QUERY,
                    tree_sitter_c::HIGHLIGHT_QUERY,
                ]
                .join("\n"),
            ),
            Self::Css => one(tree_sitter_css::LANGUAGE, tree_sitter_css::HIGHLIGHTS_QUERY),
            Self::Go => one(tree_sitter_go::LANGUAGE, tree_sitter_go::HIGHLIGHTS_QUERY),
            Self::Html => one(
                tree_sitter_html::LANGUAGE,
                tree_sitter_html::HIGHLIGHTS_QUERY,
            ),
            Self::Java => one(
                tree_sitter_java::LANGUAGE,
                tree_sitter_java::HIGHLIGHTS_QUERY,
            ),
            Self::JavaScript => (
                tree_sitter_javascript::LANGUAGE,
                [
                    tree_sitter_javascript::JSX_HIGHLIGHT_QUERY,
                    tree_sitter_javascript::HIGHLIGHT_QUERY,
                ]
                .join("\n"),
            ),
            Self::Json => one(
                tree_sitter_json::LANGUAGE,
                tree_sitter_json::HIGHLIGHTS_QUERY,
            ),
            // この文法はクエリを同梱しないので、自前のもの（queries/kotlin.scm）。
            Self::Kotlin => one(
                tree_sitter_kotlin_ng::LANGUAGE,
                include_str!("../queries/kotlin.scm"),
            ),
            Self::Lua => one(tree_sitter_lua::LANGUAGE, tree_sitter_lua::HIGHLIGHTS_QUERY),
            Self::Make => one(
                tree_sitter_make::LANGUAGE,
                tree_sitter_make::HIGHLIGHTS_QUERY,
            ),
            Self::Python => one(
                tree_sitter_python::LANGUAGE,
                tree_sitter_python::HIGHLIGHTS_QUERY,
            ),
            Self::Ruby => one(
                tree_sitter_ruby::LANGUAGE,
                tree_sitter_ruby::HIGHLIGHTS_QUERY,
            ),
            Self::Rust => one(
                tree_sitter_rust::LANGUAGE,
                tree_sitter_rust::HIGHLIGHTS_QUERY,
            ),
            Self::Swift => one(
                tree_sitter_swift::LANGUAGE,
                tree_sitter_swift::HIGHLIGHTS_QUERY,
            ),
            Self::Toml => one(
                tree_sitter_toml_ng::LANGUAGE,
                tree_sitter_toml_ng::HIGHLIGHTS_QUERY,
            ),
            // TypeScript のクエリは JavaScript のクエリに足す形で書かれている（先に書いた方が優先）。
            Self::TypeScript => (
                tree_sitter_typescript::LANGUAGE_TYPESCRIPT,
                [
                    tree_sitter_typescript::HIGHLIGHTS_QUERY,
                    tree_sitter_javascript::HIGHLIGHT_QUERY,
                ]
                .join("\n"),
            ),
            Self::Tsx => (
                tree_sitter_typescript::LANGUAGE_TSX,
                [
                    tree_sitter_typescript::HIGHLIGHTS_QUERY,
                    tree_sitter_javascript::JSX_HIGHLIGHT_QUERY,
                    tree_sitter_javascript::HIGHLIGHT_QUERY,
                ]
                .join("\n"),
            ),
            Self::Yaml => one(
                tree_sitter_yaml::LANGUAGE,
                tree_sitter_yaml::HIGHLIGHTS_QUERY,
            ),
        }
    }
}

/// `name` のキャプチャに色があるか（`NAMES` のどれかの部分をすべて含むか。tree-sitter-highlight の割り当てと同じ）。
fn has_color(name: &str) -> bool {
    let parts: Vec<&str> = name.split('.').collect();
    NAMES
        .iter()
        .any(|(n, _)| n.split('.').all(|p| parts.contains(&p)))
}

/// 色のないキャプチャ（`@variable`・`@spell`・`@punctuation.bracket` など）を外したクエリ。tree-sitter-highlight は、
/// 同じノードに付いたキャプチャのうち最後のもの（後のパターン、同じパターンなら後の印）を採るので、色のない印が
/// 後にあると、前のパターンが付けた色が消える（Swift の `(comment) @comment @spell`、C++ の後ろにつないだ C の
/// `(identifier) @variable`）。述語（`#match?` など）で使う印は、外すとクエリが読めないので残す。
fn without_colorless_captures(query: &str) -> String {
    // 文字列（`"..."`）と行コメント（`;` から行末）を飛ばしながら、`@name` を順に渡す。
    fn scan(query: &str, mut on_capture: impl FnMut(usize, &str, bool)) {
        let bytes = query.as_bytes();
        let (mut i, mut depth, mut predicate_depth) = (0, 0usize, None::<usize>);
        while i < bytes.len() {
            match bytes[i] {
                b';' => {
                    while i < bytes.len() && bytes[i] != b'\n' {
                        i += 1;
                    }
                }
                b'"' => {
                    i += 1;
                    while i < bytes.len() && bytes[i] != b'"' {
                        i += if bytes[i] == b'\\' { 2 } else { 1 };
                    }
                    i += 1;
                }
                b'(' => {
                    depth += 1;
                    if predicate_depth.is_none() && bytes.get(i + 1) == Some(&b'#') {
                        predicate_depth = Some(depth);
                    }
                    i += 1;
                }
                b')' => {
                    if predicate_depth == Some(depth) {
                        predicate_depth = None;
                    }
                    depth = depth.saturating_sub(1);
                    i += 1;
                }
                b'@' => {
                    let start = i;
                    i += 1;
                    while i < bytes.len()
                        && (bytes[i].is_ascii_alphanumeric()
                            || matches!(bytes[i], b'_' | b'.' | b'-'))
                    {
                        i += 1;
                    }
                    on_capture(start, &query[start + 1..i], predicate_depth.is_some());
                }
                _ => i += 1,
            }
        }
    }
    let mut in_predicates = std::collections::HashSet::new();
    scan(query, |_, name, predicate| {
        if predicate {
            in_predicates.insert(name.to_owned());
        }
    });
    let mut removed = Vec::new();
    scan(query, |at, name, predicate| {
        if !predicate && !has_color(name) && !in_predicates.contains(name) {
            removed.push(at..at + 1 + name.len());
        }
    });
    let mut out = String::with_capacity(query.len());
    let mut last = 0;
    for r in removed {
        out.push_str(&query[last..r.start]);
        last = r.end;
    }
    out.push_str(&query[last..]);
    out
}

/// `.h` の中身が C++ らしいか（C にはない書き方が、先頭の 64 KB にあるか）。
fn looks_like_cpp(source: &[u8]) -> bool {
    let head = &source[..source.len().min(64 << 10)];
    [
        &b"class "[..],
        b"template",
        b"namespace ",
        b"public:",
        b"private:",
        b"std::",
        b"extern \"C\"",
    ]
    .iter()
    .any(|needle| head.windows(needle.len()).any(|w| w == *needle))
}

/// `source` を `path`（名前でわからなければ shebang）から決めた言語で解析して色付けする。言語がわからない、
/// 大きすぎる、解析できないときは空。トークンは位置の順に並び、重ならない。
pub fn highlight(path: &str, source: &[u8]) -> Vec<Token> {
    if source.len() > MAX_SOURCE {
        return Vec::new();
    }
    let Some(config) = Language::detect(path, source).and_then(Language::config) else {
        return Vec::new();
    };
    thread_local! {
        static HIGHLIGHTER: RefCell<Highlighter> = RefCell::new(Highlighter::new());
    }
    HIGHLIGHTER.with_borrow_mut(|highlighter| {
        let Ok(events) = highlighter.highlight(config, source, None, None, |_| None) else {
            return Vec::new();
        };
        let mut tokens: Vec<Token> = Vec::new();
        // 入れ子のキャプチャは、いちばん内側の種類を使う。
        let mut stack: Vec<u8> = Vec::new();
        for event in events {
            match event {
                Ok(HighlightEvent::HighlightStart(h)) => stack.push(NAMES[h.0].1),
                Ok(HighlightEvent::HighlightEnd) => {
                    stack.pop();
                }
                Ok(HighlightEvent::Source { start, end }) => {
                    let Some(&kind) = stack.last() else { continue };
                    let (start, end) = (start as u32, end as u32);
                    match tokens.last_mut() {
                        Some(last) if last.kind == kind && last.end == start => last.end = end,
                        _ => tokens.push(Token { start, end, kind }),
                    }
                }
                Err(_) => return Vec::new(),
            }
        }
        tokens
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn kinds(path: &str, source: &str) -> Vec<(&'static str, u8)> {
        let leaked: &'static str = Box::leak(source.to_owned().into_boxed_str());
        highlight(path, leaked.as_bytes())
            .into_iter()
            .map(|t| (&leaked[t.start as usize..t.end as usize], t.kind))
            .collect()
    }

    #[test]
    fn every_language_compiles_its_query() {
        for path in [
            "a.sh", "a.c", "a.cs", "a.cpp", "a.css", "a.go", "a.html", "a.java", "a.js", "a.json",
            "a.kt", "a.lua", "Makefile", "a.py", "a.rb", "a.rs", "a.swift", "a.toml", "a.tsx",
            "a.ts", "a.yaml",
        ] {
            let language = Language::from_path(path).unwrap();
            assert!(
                language.config().is_some(),
                "{language:?} のクエリを読めない"
            );
        }
    }

    #[test]
    fn colors_rust() {
        let k = kinds(
            "src/lib.rs",
            "// note\nfn main() { let s = \"hi\"; let n = 42; }\n",
        );
        assert!(k.contains(&("// note", S::COMMENT)), "{k:?}");
        assert!(k.contains(&("fn", S::KEYWORD)), "{k:?}");
        assert!(k.contains(&("main", S::FUNCTION)), "{k:?}");
        assert!(k.contains(&("\"hi\"", S::STRING)), "{k:?}");
        assert!(
            k.contains(&("42", S::CONSTANT)) || k.contains(&("42", S::NUMBER)),
            "{k:?}"
        );
    }

    #[test]
    fn a_comment_spanning_lines_is_one_token_per_run() {
        let k = kinds("a.c", "/* a\n b */ int x;\n");
        assert_eq!(k[0], ("/* a\n b */", S::COMMENT));
    }

    #[test]
    fn tokens_are_ordered_and_do_not_overlap() {
        let source = "const a = `x${1 + 2}y`; class A { m() { return this.a } }\n";
        let tokens = highlight("a.ts", source.as_bytes());
        assert!(!tokens.is_empty());
        assert!(
            tokens.windows(2).all(|w| w[0].end <= w[1].start),
            "{tokens:?}"
        );
    }

    #[test]
    fn unknown_languages_are_left_plain() {
        assert!(highlight("README", b"fn main() {}").is_empty());
        assert_eq!(Language::from_path("dir/Makefile"), Some(Language::Make));
        assert_eq!(Language::from_path("x/y.H"), Some(Language::C));
        assert_eq!(Language::from_path("ios/Podfile"), Some(Language::Ruby));
        assert_eq!(Language::from_path("Cargo.lock"), Some(Language::Toml));
        assert_eq!(
            Language::from_path("build.gradle.kts"),
            Some(Language::Kotlin)
        );
    }

    #[test]
    fn colors_swift_line_comments() {
        let k = kinds(
            "a.swift",
            "let a = 1 // trailing\n\n// line\n/// doc\nlet b = 2\n",
        );
        assert!(k.contains(&("// trailing", S::COMMENT)), "{k:?}");
        assert!(k.contains(&("// line", S::COMMENT)), "{k:?}");
        assert!(k.contains(&("/// doc", S::COMMENT)), "{k:?}");
    }

    #[test]
    fn colorless_captures_do_not_hide_earlier_colors() {
        // C++ の後ろにつないだ C のクエリの `(identifier) @variable` が、C++ の関数の色を消していた。
        let k = kinds("a.cpp", "int f() { return std::g(1); }\n");
        assert!(k.contains(&("g", S::FUNCTION)), "{k:?}");
        let q = without_colorless_captures(
            "; @spell in a comment\n(a) @comment @spell\n((b) @x @string (#match? @x \"@y\"))\n",
        );
        assert_eq!(
            q,
            "; @spell in a comment\n(a) @comment \n((b) @x @string (#match? @x \"@y\"))\n"
        );
    }

    #[test]
    fn colors_kotlin() {
        let k = kinds(
            "App.kt",
            "// note\nfun main() { val s = \"hi\"; val n = 42 }\n",
        );
        assert!(k.contains(&("// note", S::COMMENT)), "{k:?}");
        assert!(k.contains(&("fun", S::KEYWORD)), "{k:?}");
        assert!(k.contains(&("main", S::FUNCTION)), "{k:?}");
        assert!(k.contains(&("\"hi\"", S::STRING)), "{k:?}");
        assert!(k.contains(&("42", S::NUMBER)), "{k:?}");
        let k = kinds(
            "App.kt",
            "@Suppress(\"x\")\nclass Greeter(val name: String) { fun hi() = name.trim() }\nval ok = true\n",
        );
        assert!(k.contains(&("@Suppress", S::ATTRIBUTE)), "{k:?}");
        assert!(k.contains(&("Greeter", S::TYPE)), "{k:?}");
        assert!(k.contains(&("String", S::TYPE)), "{k:?}");
        assert!(k.contains(&("trim", S::FUNCTION)), "{k:?}");
        assert!(k.contains(&("true", S::CONSTANT)), "{k:?}");
        assert!(k.contains(&("class", S::KEYWORD)), "{k:?}");
    }

    #[test]
    fn scripts_without_an_extension_are_detected_by_their_shebang() {
        assert_eq!(
            Language::detect("bin/run", b"#!/usr/bin/env -S python3 -u\nprint(1)\n"),
            Some(Language::Python)
        );
        assert_eq!(
            Language::detect("bin/run", b"#!/bin/bash\necho\n"),
            Some(Language::Bash)
        );
        assert_eq!(
            Language::detect("bin/run", b"#!/usr/bin/env node\n"),
            Some(Language::JavaScript)
        );
        assert_eq!(Language::detect("bin/run", b"#!/usr/bin/perl\n"), None);
        assert_eq!(Language::detect("bin/run", b"plain text\n"), None);
        assert!(!highlight("bin/run", b"#!/bin/sh\n# a comment\necho hi\n").is_empty());
    }

    #[test]
    fn a_header_that_looks_like_cpp_gets_cpp() {
        assert_eq!(
            Language::detect("a.h", b"int f(void);\n"),
            Some(Language::C)
        );
        assert_eq!(
            Language::detect("a.h", b"namespace x { class A {}; }\n"),
            Some(Language::Cpp)
        );
        assert_eq!(
            Language::detect("a.c", b"namespace x {}\n"),
            Some(Language::C)
        );
    }
}
