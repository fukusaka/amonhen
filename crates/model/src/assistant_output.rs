//! 走っている AI の CLI の標準出力（`Operations::assistant` に `stream` の名前を渡したとき）。CLI を動かして
//! いる間に、別の要求（`Operations::assistant_output`）でそこまでの行を読めるようにする（iOS のアプリが SSH 先の
//! Claude Code の答えを流して見せるため）。終わったら捨てる。

use std::collections::HashMap;
use std::sync::Mutex;

static OUTPUTS: Mutex<Option<HashMap<String, Vec<u8>>>> = Mutex::new(None);

fn with<T>(f: impl FnOnce(&mut HashMap<String, Vec<u8>>) -> T) -> T {
    let mut outputs = OUTPUTS.lock().unwrap_or_else(|e| e.into_inner());
    f(outputs.get_or_insert_with(HashMap::new))
}

/// `name` の出力を空で始める。
pub fn begin(name: &str) {
    with(|o| o.insert(name.to_owned(), Vec::new()));
}

/// `name` の出力に足す。
pub fn append(name: &str, bytes: &[u8]) {
    with(|o| {
        if let Some(out) = o.get_mut(name) {
            out.extend_from_slice(bytes);
        }
    });
}

/// `name` の出力を捨てる。
pub fn end(name: &str) {
    with(|o| o.remove(name));
}

/// `name` の出力の、`from` バイト目から最後の改行までの行と、次に読むときの `from`。まだ始まっていない・
/// もう終わった名前なら空（`from` はそのまま）。行で切るので、文字の途中では切れない。
pub fn read(name: &str, from: u64) -> (String, u64) {
    with(|o| {
        let Some(out) = o.get(name) else {
            return (String::new(), from);
        };
        let start = (from as usize).min(out.len());
        let Some(last) = out[start..].iter().rposition(|&b| b == b'\n') else {
            return (String::new(), start as u64);
        };
        let end = start + last + 1;
        (
            String::from_utf8_lossy(&out[start..end]).into_owned(),
            end as u64,
        )
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_whole_lines_from_an_offset() {
        let name = "test-reads-whole-lines";
        begin(name);
        append(name, b"{\"a\":1}\n{\"b\"");
        let (text, next) = read(name, 0);
        assert_eq!(text, "{\"a\":1}\n");
        assert_eq!(read(name, next), (String::new(), next));
        append(name, b":2}\n");
        assert_eq!(read(name, next), ("{\"b\":2}\n".to_owned(), 16));
        end(name);
        assert_eq!(read(name, 16), (String::new(), 16));
    }

    #[test]
    fn unknown_names_are_empty() {
        assert_eq!(read("test-unknown-name", 3), (String::new(), 3));
    }
}
