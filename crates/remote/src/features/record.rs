//! 要求の形の記録（`crates/remote/features.txt`）と今の形を比べる。名前を変えずに形を変えると、前の版の相手と
//! 読み違えるので、ここで落とす。
//!
//! 要求を足したら `AMONHEN_WRITE_FEATURES=1 cargo test -p amonhen-remote --lib features` で書き足す。形を変えたら、
//! 名前も変える（`#[serde(rename = "Merge.2")]`）。まだどこにも配っていない形なら、記録の行を消して書き直す。

use std::collections::{BTreeMap, BTreeSet};
use std::path::Path;

use super::replies::reply;
use super::shape::{Shapes, names_in, trace};
use super::{OP, own};
use crate::wire::{Notification, Op, Request};

/// 名前（型は `@` で始まる）と形。
type Record = BTreeMap<String, String>;

/// JSON で送る型（`wire::Tagged`）。serde の形ではたどれないので、定義の文を形とする。
const JSON: &[(&str, &str)] = &[
    ("ChangeRemote", "RemoteChange"),
    ("ChangeSubmodule", "SubmoduleChange"),
    ("Subtree", "SubtreeOp"),
];

/// `enum name` の定義から、コメントと空白を除いたもの。
fn definition(source: &str, name: &str) -> String {
    let start = source.find(&format!("pub enum {name} {{")).unwrap();
    let end = start + source[start..].find("\n}").unwrap();
    source[start..end]
        .lines()
        .skip(1)
        .map(str::trim)
        .filter(|l| !l.starts_with("//"))
        .collect::<Vec<_>>()
        .join(" ")
}

fn current() -> Record {
    let mut shapes = Shapes::default();
    trace::<Request>(&mut shapes);
    trace::<Op>(&mut shapes);
    let mut out = Record::new();
    let requests = shapes.variants("Request").into_iter();
    let ops = shapes.variants("Op").into_iter();
    let named = requests
        .map(|(n, s)| (n.to_owned(), s))
        .chain(ops.map(|(n, s)| (format!("{OP}{n}"), s)));
    let named: Vec<(String, String)> = named.collect();
    for (name, args) in named {
        let json = JSON
            .iter()
            .find(|(op, _)| name.strip_prefix(OP) == Some(*op));
        let args = match json {
            Some((_, ty)) => format!("(json @{ty})"),
            // 中身は `Op.…` のそれぞれに書く。
            None if name == "Op" => String::new(),
            None => args,
        };
        let answer = match reply(&name) {
            Some(r) => (r.trace)(&mut shapes),
            None if name == "Op" => String::new(),
            None => panic!("{name} の答えの型が features/replies.rs にない"),
        };
        out.insert(name, format!("{args} -> {answer}").trim().to_owned());
    }
    let notice = trace::<Notification>(&mut shapes);
    out.insert("(notification)".into(), notice);
    let mut failed = shapes.failed.clone();
    failed.retain(|f| !JSON.iter().any(|(op, _)| *f == format!("{OP}{op}")) && f != "Request.Op");
    assert_eq!(failed, Vec::<String>::new(), "形をたどれない要求");
    let source =
        std::fs::read_to_string(Path::new(env!("CARGO_MANIFEST_DIR")).join("../model/src/ops.rs"))
            .unwrap();
    for (_, ty) in JSON {
        out.insert(format!("@{ty}"), definition(&source, ty));
    }
    for (name, shape) in shapes.types() {
        if name != "Request" && name != "Op" {
            out.insert(format!("@{name}"), shape);
        }
    }
    out
}

/// `name` の形と、そこからたどれる型の形のすべて。
fn closure(record: &Record, name: &str) -> BTreeSet<(String, String)> {
    let mut found = BTreeSet::new();
    let mut todo = vec![name.to_owned()];
    while let Some(name) = todo.pop() {
        let shape = record.get(&name).cloned().unwrap_or_default();
        todo.extend(names_in(&shape).iter().map(|n| format!("@{n}")));
        if !found.insert((name, shape)) {
            continue;
        }
        todo.retain(|n| !found.iter().any(|(f, _)| f == n));
    }
    found
}

#[test]
fn a_changed_shape_gets_a_new_name() {
    let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("features.txt");
    let recorded: Record = std::fs::read_to_string(&path)
        .unwrap_or_default()
        .lines()
        .filter(|l| !l.starts_with('#'))
        .filter_map(|l| l.split_once('\t'))
        .map(|(n, s)| (n.to_owned(), s.to_owned()))
        .collect();
    let current = current();
    let requests =
        |r: &Record| -> Vec<String> { r.keys().filter(|n| !n.starts_with('@')).cloned().collect() };
    let changed: Vec<String> = requests(&current)
        .into_iter()
        .filter(|n| recorded.contains_key(n) && closure(&recorded, n) != closure(&current, n))
        .collect();
    assert!(
        changed.is_empty(),
        "名前を変えずに形が変わった: {changed:?}\n直し方は {} の先頭",
        file!()
    );
    if std::env::var_os("AMONHEN_WRITE_FEATURES").is_some() {
        let mut text = String::from("# 要求の形の記録。書き方と直し方は src/features/record.rs\n");
        for (name, shape) in &current {
            text.push_str(&format!("{name}\t{shape}\n"));
        }
        std::fs::write(&path, text).unwrap();
        return;
    }
    assert_eq!(
        requests(&recorded),
        requests(&current),
        "足した・消した要求が記録と違う。直し方は {} の先頭",
        file!()
    );
    // 記録には知らせの形があり、`Cli.1` がない。
    assert_eq!(own().len(), requests(&current).len());
}

/// 引数の型の奥の変更も、それを使う要求の変更として見つける。
#[test]
fn a_change_inside_a_type_reaches_its_requests() {
    let record = |mode: &str| -> Record {
        [
            ("Op.Merge", "(@Mode) -> @Outcome"),
            ("Op.Fetch", "() -> ()"),
            ("@Mode", mode),
            ("@Outcome", "enum [Done | Stopped]"),
        ]
        .map(|(n, s)| (n.to_owned(), s.to_owned()))
        .into()
    };
    let (old, new) = (record("enum [Commit]"), record("enum [Commit | Squash]"));
    assert_ne!(closure(&old, "Op.Merge"), closure(&new, "Op.Merge"));
    assert_eq!(closure(&old, "Op.Fetch"), closure(&new, "Op.Fetch"));
}
