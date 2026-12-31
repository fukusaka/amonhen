//! 手元の共有の daemon の取り決め（`amonhen_remote::features::SHARED`）の形を、記録（`crates/front/shared.txt`）と比べる。
//! 前の版のアプリ・VSCode 拡張は、名前が同じなら新しい daemon をそのまま使うので、前の形で読めなくする変更をここで落とす。
//!
//! 足しただけなら `AMONHEN_WRITE_FEATURES=1 cargo test -p amonhen-front --test shared` で書き足す。前の形で読めなくするなら、
//! 先に `SHARED` の番号を上げて前の名前を除く（`Front` なら `amonhen_front::VERSION` と拡張の `FRONT_VERSION` も）。
//! 意味だけが変わる変更は、ここでは分からない。

use std::collections::BTreeSet;
use std::path::Path;

use amonhen_remote::features::SHARED;

/// `head` で始まる型の定義の、項目 1 つずつ（`型.項目.欄: 型`）。コメントは除き、属性は次の項目に付ける。
fn items(source: &str, head: &str) -> Vec<String> {
    let name = head.split_whitespace().last().unwrap();
    let start = source
        .find(&format!("{head} {{\n"))
        .unwrap_or_else(|| panic!("{head} がない"));
    let body = &source[start..start + source[start..].find("\n}").unwrap()];
    let mut out = Vec::new();
    let mut variant = String::new();
    let mut pending = String::new();
    for line in body.lines().skip(1).map(str::trim) {
        if line.is_empty() || line.starts_with("//") {
            continue;
        }
        if line.starts_with('}') && pending.is_empty() {
            variant.clear();
            continue;
        }
        if !pending.is_empty() {
            pending.push(' ');
        }
        pending.push_str(line);
        if line.ends_with(" {") {
            variant = format!("{}.", line.trim_end_matches(" {"));
            out.push(format!("{name}.{}", pending.trim_end_matches(" {")));
            pending.clear();
        } else if line.ends_with(',') {
            out.push(format!("{name}.{variant}{}", pending.trim_end_matches(',')));
            pending.clear();
        }
    }
    assert!(pending.is_empty() && !out.is_empty(), "{head}: {pending}");
    out
}

/// 窓口の命令・引数・答えの名前（`session.rs` の中の `"…" =>`・`"…":` と、`request` から読むもの）。
fn front(source: &str) -> BTreeSet<String> {
    let source = source.split("#[cfg(test)]").next().unwrap();
    let mut out = BTreeSet::new();
    let mut rest = source;
    while let Some(i) = rest.find('"') {
        let before = rest[..i].trim_end();
        let Some(len) = rest[i + 1..].find('"') else {
            break;
        };
        let word = &rest[i + 1..i + 1 + len];
        let after = rest[i + len + 2..].trim_start();
        if word.chars().all(|c| c.is_ascii_alphanumeric()) && !word.is_empty() {
            let argument = before.ends_with("request[") || before.ends_with("request,");
            for (yes, kind) in [
                (after.starts_with("=>") || after.starts_with('|'), "op"),
                (argument, "argument"),
                (after.starts_with(':'), "reply"),
            ] {
                if yes {
                    out.insert(format!("{kind} {word}"));
                }
            }
        }
        rest = &rest[i + len + 2..];
    }
    out
}

fn current() -> Vec<String> {
    let crates = Path::new(env!("CARGO_MANIFEST_DIR")).join("..");
    let read = |path: &str| {
        std::fs::read_to_string(crates.join(path))
            .unwrap()
            .replace('\r', "")
    };
    let mut out = Vec::new();
    // postcard は並びで読むので、enum の終わりに足すことだけができる。
    let delegate = read("core/src/delegate.rs");
    let change = read("model/src/change.rs");
    for (source, head) in [
        (&delegate, "pub(crate) enum Request"),
        (&delegate, "pub(crate) enum Reply"),
        (&delegate, "pub(crate) struct DiffMeta"),
        (&change, "pub struct FileChange"),
        (&change, "pub enum ChangeKind"),
    ] {
        let name = head.split_whitespace().last().unwrap();
        out.push(format!(
            "postcard\t{name}\t{}",
            items(source, head).join("; ")
        ));
    }
    let command = read("core/src/command.rs");
    for head in [
        "pub enum Command",
        "pub enum ResetKind",
        "pub enum Revs",
        "pub struct MergedPullRequest",
        "pub struct BranchToDelete",
        "pub struct Response",
    ] {
        out.extend(items(&command, head).iter().map(|i| format!("json\t{i}")));
    }
    let front = front(&read("front/src/session.rs"));
    out.extend(front.iter().map(|i| format!("front\t{i}")));
    out
}

/// `recorded` の形で送る・読む相手が困る違い。
fn broken(recorded: &[String], current: &[String]) -> Vec<String> {
    let mut out = Vec::new();
    for line in recorded {
        let kept = match line.strip_prefix("postcard\t") {
            Some(shape) => current.iter().any(|c| {
                c.strip_prefix("postcard\t").is_some_and(|c| {
                    let is_enum = shape.starts_with("Request") || shape.starts_with("Reply");
                    c == shape || (is_enum && c.starts_with(&format!("{shape}; ")))
                })
            }),
            None => current.contains(line),
        };
        if !kept {
            out.push(format!("- {line}"));
        }
    }
    // 前からある命令に足した欄は、なくても読めること。
    for line in current.iter().filter(|c| !recorded.contains(c)) {
        let Some(item) = line.strip_prefix("json\tCommand.") else {
            continue;
        };
        let field = item
            .split_once('.')
            .filter(|(v, _)| recorded.contains(&format!("json\tCommand.{v}")));
        if field.is_some_and(|(_, f)| !f.contains(": Option<") && !f.contains("default")) {
            out.push(format!("+ {line}"));
        }
    }
    out
}

#[test]
fn older_front_ends_can_use_this_daemon() {
    let path = Path::new(env!("CARGO_MANIFEST_DIR")).join("shared.txt");
    let text = std::fs::read_to_string(&path).unwrap_or_default();
    let mut lines = text.lines().map(str::to_owned);
    let names = format!("# {}", SHARED.join(" "));
    let same_names = lines.next().is_some_and(|l| l == names);
    let recorded: Vec<String> = lines.collect();
    let current = current();
    let broken = broken(&recorded, &current);
    assert!(
        broken.is_empty() || !same_names,
        "名前を変えずに、前の版が使えない形になった: {broken:#?}\n直し方は {} の先頭",
        file!()
    );
    if std::env::var_os("AMONHEN_WRITE_FEATURES").is_some() {
        std::fs::write(&path, format!("{names}\n{}\n", current.join("\n"))).unwrap();
        return;
    }
    assert!(
        same_names && recorded == current,
        "記録（{}）が古い。書き足し方は {} の先頭",
        path.display(),
        file!()
    );
}

#[test]
fn tells_additions_from_breaking_changes() {
    let lines = |l: &[&str]| -> Vec<String> { l.iter().map(|s| (*s).to_owned()).collect() };
    let old = lines(&[
        "postcard\tRequest\tRequest.A",
        "json\tCommand.Pull",
        "json\tCommand.Pull.a: bool",
    ]);
    let with = |more: &str| [old.clone(), lines(&[more])].concat();
    assert!(broken(&old, &with("json\tCommand.Pull.b: Option<bool>")).is_empty());
    assert!(broken(&old, &with("json\tCommand.New.b: bool")).is_empty());
    assert_eq!(broken(&old, &with("json\tCommand.Pull.b: bool")).len(), 1);
    assert_eq!(broken(&old, &old[..2]).len(), 1);
    let mut longer = old.clone();
    longer[0].push_str("; Request.B");
    assert!(broken(&old, &longer).is_empty());
    assert_eq!(broken(&longer, &old).len(), 1);
}

#[test]
fn offers_the_front_api_of_this_version() {
    assert!(SHARED.contains(&amonhen_front::feature().as_str()));
}
