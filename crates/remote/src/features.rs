//! 相手が受け取れる要求の一覧（Feature リスト）と、相手の番号への読み替え。
//!
//! 要求（`wire::Request`・`wire::Op`）は postcard で「enum の何番目か」として送るので、並びの違う版どうしでは別の
//! 要求に化ける。つないだときに、互いの要求の名前を並びの順に伝え、送るときに同じ名前の相手の番号に書き換える。
//! 相手にない名前は送らない。
//!
//! 名前は enum の項目の名前そのもの（`Op` の項目は `Op.` を付ける）。引数か答えの形・意味を変えるときは、
//! `#[serde(rename = "Merge.2")]` のように名前も変える（前の形しか知らない相手には、ない要求になる）。

use serde::de::value::Error as Stop;
use serde::de::{DeserializeOwned, Deserializer, Error, Visitor};
use std::cell::Cell;
use std::sync::OnceLock;

use crate::wire::{Op, Request};

#[cfg(any(test, debug_assertions))]
pub(crate) mod replies;
#[cfg(test)]
mod shape;

/// `Op` の項目の名前に付ける印。
const OP: &str = "Op.";

/// SSH 越しに起動するエンジンの命令（`--stdio`・`relay`・`find-repositories`・`places`・`devices`）の引数と出力の形。
/// 前の形で頼む相手が困る変更をしたら、番号を上げる。
const CLI: &str = "Cli.1";

/// これがない相手とは、つないでも画面を出せない（リポジトリを開く・History・差分・Working Copy）。ほかは、ないものだけを
/// 使えないことにする。直しを必ず行き渡らせたいときは、名前を変えたうえでここに入れる。
pub const REQUIRED: &[&str] = &[
    "Hello",
    "Head",
    "Tips",
    "Shallow",
    "NewCommits",
    "CommitGraph",
    "Paths",
    "Refs",
    "CommitChanges",
    "StashChanges",
    "ChangesBetween",
    "Blob",
    "Status",
    "WorktreeFile",
    "Stage",
    "Unstage",
    "SetIndexContent",
    "Commit",
    "CommitTexts",
    "CommitSummaries",
    "CommitExtras",
    "FileRead",
    "FileWrite",
    "FileRemove",
    "FileMode",
    "FileSetMode",
    "Op",
    "Op.HeadState",
    "Op.Resolve",
    "Op.ConfigList",
    "Op.GitVersion",
    CLI,
];

/// enum の項目の名前を、番号の順に取り出すだけの読み手（値は作らない）。
struct Names<'a>(&'a Cell<&'static [&'static str]>);

impl<'de> Deserializer<'de> for Names<'_> {
    type Error = Stop;

    fn deserialize_any<V: Visitor<'de>>(self, _: V) -> Result<V::Value, Stop> {
        Err(Stop::custom("enum ではない"))
    }

    fn deserialize_enum<V: Visitor<'de>>(
        self,
        _: &'static str,
        variants: &'static [&'static str],
        _: V,
    ) -> Result<V::Value, Stop> {
        self.0.set(variants);
        Err(Stop::custom("名前だけを読む"))
    }

    serde::forward_to_deserialize_any! {
        bool i8 i16 i32 i64 i128 u8 u16 u32 u64 u128 f32 f64 char str string bytes byte_buf option unit
        unit_struct newtype_struct seq tuple tuple_struct map struct identifier ignored_any
    }
}

/// `T`（enum）の項目の名前。並びは postcard の番号の順。
pub fn variants<T: DeserializeOwned>() -> &'static [&'static str] {
    let names = Cell::new(&[][..]);
    let _ = T::deserialize(Names(&names));
    names.get()
}

/// このビルドの Feature リスト。それぞれの enum の中では番号の順。
pub fn own() -> &'static [String] {
    static OWN: OnceLock<Vec<String>> = OnceLock::new();
    OWN.get_or_init(|| {
        let requests = variants::<Request>().iter().map(|n| (*n).to_owned());
        let ops = variants::<Op>().iter().map(|n| format!("{OP}{n}"));
        let cli = std::iter::once(CLI.to_owned());
        // `CLI` は要求ではない。要求の番号をずらさないよう、最後に置く。
        requests.chain(ops).chain(cli).collect()
    })
}

/// 手元の共有の daemon に要るもの（要求の名前のほかに）。
///
/// つなぐ側の版が daemon より新しいことはない（新しいほうが交代させる。`crate::local`）ので、足すだけの変更なら
/// 名前はそのままでよい（前の版が、新しい daemon をそのまま使える）。前の形で読めなくする変更なら、番号を上げて前の名前を
/// 除く。形は `crates/front/tests/shared.rs` が記録と比べる。
/// - `Delegate`: daemon のコアに任せる処理（`amonhen_core` の `delegate`）と、その命令の JSON（`command`）
/// - `Front`: FE 向けの窓口（`amonhen-front`。番号は `amonhen_front::VERSION`）
pub const SHARED: &[&str] = &["Delegate.1", "Front.6"];

/// 手元の共有の daemon の Feature リスト。
pub fn shared() -> Vec<String> {
    let mut all = own().to_vec();
    all.extend(SHARED.iter().map(|s| (*s).to_owned()));
    all.push(history());
    all
}

/// daemon が用意した History を、そのまま mmap して読める（形式の指紋が同じ）ことを表す名前。なければ、History は
/// つないだ側で作る。
pub(crate) fn history() -> String {
    format!("History.{}", env!("AMONHEN_CACHE_FORMAT"))
}

/// 手元の共有の daemon の Feature リスト `features` が、このビルドに足りるか。`needs` は、番号の付いた取り決めの
/// うち要るもの（ふつうは `SHARED` のそれぞれ）。
pub(crate) fn shareable(features: &[String], needs: &[&str]) -> bool {
    missing_required(features).is_empty() && needs.iter().all(|n| features.iter().any(|f| f == n))
}

/// 版と Feature リストを 1 行にしたもの（`amonhen --features`。エンジンの隣にも置く: `ssh::FEATURES_FILE`）。
pub fn line() -> String {
    format!("{} {}", crate::VERSION, own().join(" "))
}

/// `line` の 1 行を（版, Feature リスト）に。
pub fn parse_line(line: &str) -> Option<(String, Vec<String>)> {
    let mut words = line.split_whitespace().map(str::to_owned);
    let version = words.next()?;
    Some((version, words.collect()))
}

/// `features` に欠けている、必須の名前。
pub fn missing_required(features: &[String]) -> Vec<&'static str> {
    let has = |name: &str| features.iter().any(|f| f == name);
    REQUIRED.iter().copied().filter(|n| !has(n)).collect()
}

/// 相手の番号。添字は自分の番号で、相手にないものは `None`。
#[derive(Debug, PartialEq, Eq)]
pub struct Peer {
    requests: Vec<Option<u32>>,
    ops: Vec<Option<u32>>,
    asks: bool,
}

impl Peer {
    /// 相手が挨拶で伝えた Feature リストから。
    pub fn new(features: &[String]) -> Self {
        let (ops, requests): (Vec<&str>, Vec<&str>) = features
            .iter()
            .map(String::as_str)
            .partition(|f| f.starts_with(OP));
        let find = |names: &[&str], name: &str| {
            let at = names.iter().position(|n| *n == name)?;
            u32::try_from(at).ok()
        };
        Self {
            requests: variants::<Request>()
                .iter()
                .map(|n| find(&requests, n))
                .collect(),
            ops: variants::<Op>()
                .iter()
                .map(|n| find(&ops, &format!("{OP}{n}")))
                .collect(),
            asks: ops.contains(&"Op.RepositoryPrograms"),
        }
    }

    /// リポジトリのプログラムを止めて動かせる相手か（`wire::ASKS` を読む）。
    pub fn asks(&self) -> bool {
        self.asks
    }

    /// 自分の番号で書いた要求を、相手の番号に書き換える。相手にない要求なら、その名前を返す。
    pub fn translate(&self, body: &[u8]) -> Result<Vec<u8>, String> {
        let broken = || "?".to_owned();
        let (request, mut rest) = read_index(body).ok_or_else(broken)?;
        let name = *variants::<Request>().get(request).ok_or_else(broken)?;
        let mut out = Vec::with_capacity(body.len() + 2);
        write_index(&mut out, self.requests[request].ok_or(name)?);
        if name == "Op" {
            let (op, after) = read_index(rest).ok_or_else(broken)?;
            let name = variants::<Op>().get(op).ok_or_else(broken)?;
            write_index(&mut out, self.ops[op].ok_or_else(|| format!("{OP}{name}"))?);
            rest = after;
        }
        out.extend_from_slice(rest);
        Ok(out)
    }
}

/// 自分の番号で書いた要求の名前。
#[cfg(any(test, debug_assertions))]
fn name_of(body: &[u8]) -> Option<String> {
    let (request, rest) = read_index(body)?;
    let name = *variants::<Request>().get(request)?;
    if name != "Op" {
        return Some(name.to_owned());
    }
    let (op, _) = read_index(rest)?;
    Some(format!("{OP}{}", variants::<Op>().get(op)?))
}

/// postcard の enum の番号（7 ビットずつ、下の桁から）と、その後ろ。
fn read_index(bytes: &[u8]) -> Option<(usize, &[u8])> {
    let mut value = 0u32;
    for (i, &b) in bytes.iter().take(5).enumerate() {
        value |= u32::from(b & 0x7f).checked_shl(7 * i as u32)?;
        if b & 0x80 == 0 {
            return Some((value as usize, &bytes[i + 1..]));
        }
    }
    None
}

fn write_index(out: &mut Vec<u8>, mut value: u32) {
    while value >= 0x80 {
        out.push(value as u8 | 0x80);
        value >>= 7;
    }
    out.push(value as u8);
}

/// 形の記録（`features.txt`）との照合。
#[cfg(test)]
mod record;

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn names_the_format_of_the_history_cache() {
        assert_eq!(
            history(),
            format!("History.{}", amonhen_core::cache::FORMAT)
        );
    }
    use crate::wire::Bytes;

    fn body(request: &Request) -> Vec<u8> {
        postcard::to_allocvec(request).unwrap()
    }

    #[test]
    fn lists_every_request_in_wire_order() {
        let own = own();
        assert_eq!(own[0], "Hello");
        assert_eq!(own[1], "Head");
        assert!(own.iter().any(|f| f == "Op.LogMatching"));
        let mut unique = own.to_vec();
        unique.sort();
        unique.dedup();
        assert_eq!(unique.len(), own.len());
        assert_eq!(missing_required(own), Vec::<&str>::new());
    }

    #[test]
    fn the_same_list_changes_nothing() {
        let peer = Peer::new(own());
        for request in [
            Request::Head,
            Request::Blob(amonhen_model::Oid::default()),
            Request::Op(Op::WriteBlob(Bytes(vec![1, 2, 3]))),
            // 番号が 2 バイトになる、後ろのほうの項目。
            Request::Op(Op::AssistantCli("claude".into())),
        ] {
            let body = body(&request);
            assert_eq!(peer.translate(&body).unwrap(), body);
        }
    }

    /// 並びの違う相手には、同じ名前の番号で送る（番号の桁が変わっても、引数はそのまま）。
    #[test]
    fn follows_the_order_of_the_other_side() {
        let mut theirs = own().to_vec();
        theirs.reverse();
        let peer = Peer::new(&theirs);
        let request = Request::Op(Op::SwitchBranch("main".into()));
        let sent = peer.translate(&body(&request)).unwrap();
        let (at, rest) = read_index(&sent).unwrap();
        let requests: Vec<_> = theirs.iter().filter(|f| !f.starts_with(OP)).collect();
        assert_eq!(requests[at], "Op");
        let (at, rest) = read_index(rest).unwrap();
        let ops: Vec<_> = theirs.iter().filter(|f| f.starts_with(OP)).collect();
        assert_eq!(ops[at], "Op.SwitchBranch");
        assert_eq!(rest, postcard::to_allocvec("main").unwrap());
    }

    #[test]
    fn does_not_send_what_the_other_side_lacks() {
        let old: Vec<String> = own()
            .iter()
            .filter(|f| !["TreePaths", "Op.Gh", "Blob"].contains(&f.as_str()))
            .cloned()
            .collect();
        let peer = Peer::new(&old);
        let oid = amonhen_model::Oid::default();
        assert_eq!(
            peer.translate(&body(&Request::TreePaths(oid))),
            Err("TreePaths".to_owned())
        );
        assert_eq!(
            peer.translate(&body(&Request::Op(Op::Gh(vec![])))),
            Err("Op.Gh".to_owned())
        );
        assert!(peer.translate(&body(&Request::Status)).is_ok());
        assert_eq!(missing_required(&old), ["Blob"]);
    }
}
