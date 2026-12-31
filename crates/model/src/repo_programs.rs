//! リポジトリ自身の設定（`.git/config`）とフックが git に動かさせるプログラムと、それを許可したかの記録。
//!
//! `.git` ごと受け取ったリポジトリ（zip・共有フォルダなど）は、状態や差分を見るだけで、設定に書かれたプログラムを
//! 動かせる。確認の画面を持つ FE（[`asks`]）のためには、利用者が許可するまでそれらを止めて git を動かす。
//!
//! 許可は、git を動かす機械の設定のフォルダの `allowed-programs.json` に、リポジトリの git のフォルダ（worktree なら
//! 共通のほう）で覚える。リポジトリの中には書かない（受け取ったものに、許可まで入っていることになる）。

use std::cell::Cell;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};

use crate::Result;

/// リポジトリが git に動かさせるプログラムの 1 つ。
#[derive(Clone, Debug, PartialEq, Eq)]
#[cfg_attr(feature = "serde", derive(serde::Serialize, serde::Deserialize))]
pub struct RepositoryProgram {
    /// 設定のキー（`filter.x.clean`）か、フックの名前（`pre-commit`）。
    pub name: String,
    pub hook: bool,
    /// 設定の値か、フックのファイルの場所。
    pub command: String,
    /// 書いてあるファイル（設定のファイルか、フック）。
    pub file: String,
    /// submodule のものなら、その場所。
    pub submodule: Option<String>,
    /// いつ動くか: `view`（見るとき）・`commit`・`checkout`（ファイルを取り出すとき）・`merge`・`network`・`other`。
    pub when: String,
}

/// リポジトリのプログラムと、今の扱い。
#[derive(Clone, Debug, Default, PartialEq, Eq)]
#[cfg_attr(feature = "serde", derive(serde::Serialize, serde::Deserialize))]
pub struct RepositoryPrograms {
    pub programs: Vec<RepositoryProgram>,
    /// 利用者が許可した。
    pub allowed: bool,
    /// 今は止めている（確認する FE で、プログラムがあり、許可していない）。
    pub held: bool,
}

/// 止めている間に、書き込みやネットワークの操作を頼まれた。FE は確認を出し、許可されたらやり直す。
pub struct ProgramsHeld;

fn message() -> String {
    crate::tr!(
        "This repository sets programs for git to run, and they haven’t been allowed on this machine"
    )
}

impl ProgramsHeld {
    /// このエラー（文は、頼んだ FE の言語で、断ったその場で作る）。
    pub fn error() -> crate::Error {
        message().into()
    }

    /// エラーの文がこれか（SSH 先・共有の daemon の先の失敗は、文で届く。どちらの言語でも見分ける）。
    pub fn is(text: &str) -> bool {
        [crate::i18n::Lang::En, crate::i18n::Lang::Ja]
            .into_iter()
            .any(|lang| text.contains(&crate::i18n::with(lang, message)))
    }
}

static ASKS: AtomicBool = AtomicBool::new(false);

thread_local! {
    static REQUEST_ASKS: Cell<Option<bool>> = const { Cell::new(None) };
}

/// このプロセスの FE は、プログラムを動かす前に利用者に確かめる（確認の画面を持つアプリと CLI が、始めに呼ぶ）。
/// 呼ばないプロセス（確認の画面のない FE と、共有の daemon 自身）では、これまでどおり止めない。
pub fn set_asks(asks: bool) {
    ASKS.store(asks, Ordering::Relaxed);
}

/// 今の要求を頼んだ FE が、プログラムを動かす前に確かめるか。
pub fn asks() -> bool {
    REQUEST_ASKS
        .get()
        .unwrap_or_else(|| ASKS.load(Ordering::Relaxed))
}

/// 今の要求だけの決まり（分けたスレッドへ写すため。`process::carry`）。
pub(crate) fn request_asks() -> Option<bool> {
    REQUEST_ASKS.get()
}

/// `f` の間、このスレッドの git を、`asks`（要求を頼んだ FE が確かめるか）で動かす。
pub fn with_asks<R>(asks: bool, f: impl FnOnce() -> R) -> R {
    with_request_asks(Some(asks), f)
}

pub(crate) fn with_request_asks<R>(asks: Option<bool>, f: impl FnOnce() -> R) -> R {
    struct Restore(Option<bool>);
    impl Drop for Restore {
        fn drop(&mut self) {
            REQUEST_ASKS.set(self.0);
        }
    }
    let _restore = Restore(REQUEST_ASKS.replace(asks));
    f()
}

fn path() -> Option<PathBuf> {
    crate::settings::dir().map(|d| d.join("allowed-programs.json"))
}

fn key(git_dir: &Path) -> String {
    git_dir
        .canonicalize()
        .unwrap_or_else(|_| git_dir.to_path_buf())
        .to_string_lossy()
        .into_owned()
}

fn entries(object: &serde_json::Map<String, serde_json::Value>) -> Vec<String> {
    object
        .get("repositories")
        .and_then(serde_json::Value::as_array)
        .into_iter()
        .flatten()
        .filter_map(|v| v.as_str().map(str::to_owned))
        .collect()
}

/// `git_dir`（共通の git のフォルダ）のプログラムを許可してあるか。取り込まれた submodule（`<git dir>/modules/…`）は、
/// 親を許可してあれば許可したことになる。記録が読めなければ、許可していないとみなす。
pub fn allowed(git_dir: &Path) -> bool {
    let Some(object) = path()
        .filter(|p| p.exists())
        .and_then(|p| crate::settings::read(&p).ok())
    else {
        return false;
    };
    let key = PathBuf::from(key(git_dir));
    entries(&object)
        .iter()
        .any(|e| key == Path::new(e) || key.starts_with(Path::new(e).join("modules")))
}

/// 許可したか（取り消したか）を覚える。隣の `allowed-programs.lock` を取ってから読み直して書く（同時に動くほかの
/// Amon Hen の変更を消さない）。
pub fn set_allowed(git_dir: &Path, allow: bool) -> Result<()> {
    let path = path()
        .ok_or_else(|| crate::tr!("Can’t tell where Amon Hen’s settings go (HOME isn’t set)"))?;
    let dir = path.parent().expect("allowed-programs.json is in a folder");
    std::fs::create_dir_all(dir)?;
    let lock = std::fs::OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .open(dir.join("allowed-programs.lock"))?;
    // 閉じれば外れる。
    lock.lock()?;
    let mut object = if path.exists() {
        crate::settings::read(&path).map_err(|e| -> crate::Error { e.into() })?
    } else {
        serde_json::Map::new()
    };
    let key = key(git_dir);
    let mut list = entries(&object);
    list.retain(|e| *e != key);
    if allow {
        list.push(key);
    }
    object.insert("repositories".into(), list.into());
    let mut text = serde_json::to_string_pretty(&object)?;
    text.push('\n');
    // 途中で読まれても半端な中身を見せないよう、隣に書いてから置き換える。
    let temp = dir.join(format!("allowed-programs.json.tmp.{}", std::process::id()));
    std::fs::write(&temp, text)?;
    std::fs::rename(&temp, &path)?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn remembers_what_was_allowed_per_repository() {
        let dir = tempfile::tempdir().unwrap();
        let env = crate::process::ClientEnv::from_vars(crate::settings::config_vars(
            dir.path().to_str().unwrap(),
        ));
        crate::process::with_client_env(&env, || {
            let (a, b) = (dir.path().join("a/.git"), dir.path().join("b/.git"));
            std::fs::create_dir_all(a.join("modules/lib")).unwrap();
            std::fs::create_dir_all(&b).unwrap();
            assert!(!allowed(&a));
            set_allowed(&a, true).unwrap();
            set_allowed(&a, true).unwrap();
            assert!(allowed(&a) && allowed(&a.join("modules/lib")) && !allowed(&b));
            set_allowed(&b, true).unwrap();
            set_allowed(&a, false).unwrap();
            assert!(!allowed(&a) && allowed(&b));
            // 壊れた記録は、許可していないとみなし、書き直して消すこともしない。
            std::fs::write(path().unwrap(), "[").unwrap();
            assert!(!allowed(&b));
            assert!(set_allowed(&b, true).is_err());
        });
    }

    #[test]
    fn asks_only_for_the_request_that_said_so() {
        assert!(!asks());
        with_asks(true, || {
            assert!(asks());
            let carried = crate::process::carry();
            std::thread::scope(|s| {
                s.spawn(|| assert!(!asks()));
                s.spawn(|| carried.run(|| assert!(asks())));
            });
            with_asks(false, || assert!(!asks()));
            assert!(asks());
        });
        assert!(!asks());
        assert!(ProgramsHeld::is(&crate::i18n::with(
            crate::i18n::Lang::Ja,
            || ProgramsHeld::error().to_string()
        )));
    }
}
