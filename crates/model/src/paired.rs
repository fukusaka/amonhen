//! ペアリングした端末に許したリポジトリ（`paired.json`）。リポジトリのある機械の、Amon Hen の設定のフォルダに置く。
//!
//! 端末は `authorized_keys` の `command=` で `amonhen paired <端末の鍵の指紋>` だけを起動でき、そこから開けるのは
//! ここに書いたリポジトリだけ（docs/ios.md の「Pairing with a Mac」）。書くのは利用者の側（アプリ・
//! `amonhen devices`）だけで、端末からは書けない。読めない・形が違うときは、空とみなさず失敗にする（通さない）。
//!
//! 形: `{"devices": {"SHA256:…": {"name": "iPhone", "repositories": [{"path": "/…", "scripts": true}]}}}`
//!
//! ペアリングした機械（Mac）では、その端末が直接つなぐ SSH 先（`hosts`）も覚え、端末に伝える。SSH 先で開いてよい
//! リポジトリは、SSH 先の `paired.json` にある。

use std::path::{Path, PathBuf};

use serde_json::{Map, Value, json};

use crate::{Result, tr};

/// 端末に許したリポジトリ 1 つ。
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Allowed {
    /// 作業ツリー（bare なら git dir）の、リンクをたどった絶対パス。
    pub path: String,
    /// フック・フィルタなど、端末が書き換えられるスクリプトが動きうるものも許す。
    pub scripts: bool,
}

/// 端末が直接つなぐ SSH 先。
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Host {
    /// この機械から見た名前（`user@host:port`。ssh の設定の別名のこともある）。
    pub name: String,
    /// 端末がつなぐ相手。
    pub user: String,
    pub host: String,
    pub port: u16,
    /// ホストの鍵（`<種類> <本体>`）。
    pub host_keys: Vec<String>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Device {
    /// 鍵の指紋（`SHA256:…`）。
    pub id: String,
    pub name: String,
    pub repositories: Vec<Allowed>,
    pub hosts: Vec<Host>,
}

pub fn path() -> Option<PathBuf> {
    crate::settings::dir().map(|d| d.join("paired.json"))
}

/// 鍵の指紋の形（`SHA256:` と、パディングのない base64 の 43 文字）か。
pub fn is_fingerprint(id: &str) -> bool {
    id.strip_prefix("SHA256:").is_some_and(|b| {
        b.len() == 43
            && b.bytes()
                .all(|c| c.is_ascii_alphanumeric() || matches!(c, b'+' | b'/'))
    })
}

pub fn read() -> Result<Vec<Device>> {
    match path() {
        Some(path) => read_file(&path),
        None => Ok(Vec::new()),
    }
}

fn read_file(path: &Path) -> Result<Vec<Device>> {
    if !path.exists() {
        return Ok(Vec::new());
    }
    let object = crate::settings::read(path)?;
    let broken = || -> crate::Error {
        tr!(
            "The list of paired devices ({path}) is broken",
            path = crate::settings::shown(path)
        )
        .into()
    };
    let Some(devices) = object.get("devices") else {
        return Ok(Vec::new());
    };
    let devices = devices.as_object().ok_or_else(broken)?;
    devices
        .iter()
        .map(|(id, device)| {
            let repositories = match device.get("repositories") {
                None => Vec::new(),
                Some(list) => list
                    .as_array()
                    .ok_or_else(broken)?
                    .iter()
                    .map(|r| {
                        Ok(Allowed {
                            path: r
                                .get("path")
                                .and_then(Value::as_str)
                                .ok_or_else(broken)?
                                .to_owned(),
                            scripts: r.get("scripts").and_then(Value::as_bool) == Some(true),
                        })
                    })
                    .collect::<Result<_>>()?,
            };
            let hosts = match device.get("hosts") {
                None => Vec::new(),
                Some(list) => list
                    .as_array()
                    .ok_or_else(broken)?
                    .iter()
                    .map(|h| parse_host(h).ok_or_else(broken))
                    .collect::<Result<_>>()?,
            };
            Ok(Device {
                id: id.clone(),
                name: device
                    .get("name")
                    .and_then(Value::as_str)
                    .unwrap_or_default()
                    .to_owned(),
                repositories,
                hosts,
            })
        })
        .collect()
}

fn parse_host(value: &Value) -> Option<Host> {
    let text = |key: &str| Some(value.get(key)?.as_str()?.to_owned());
    Some(Host {
        name: text("name")?,
        user: text("user")?,
        host: text("host")?,
        port: value.get("port")?.as_u64()?.try_into().ok()?,
        host_keys: value
            .get("hostKeys")?
            .as_array()?
            .iter()
            .map(|k| k.as_str().map(str::to_owned))
            .collect::<Option<_>>()?,
    })
}

impl Host {
    pub fn to_json(&self) -> Value {
        json!({
            "name": self.name,
            "user": self.user,
            "host": self.host,
            "port": self.port,
            "hostKeys": self.host_keys,
        })
    }
}

/// `id` の端末（なければ None。何も許していない）。
pub fn device(id: &str) -> Result<Option<Device>> {
    Ok(read()?.into_iter().find(|d| d.id == id))
}

/// `id` の端末に `path`（リンクをたどったもの）を許す（もうあれば `scripts` を変える）。
pub fn allow(id: &str, path: &str, scripts: bool) -> Result<()> {
    edit(|devices| {
        let device = entry(devices, id);
        let list = device
            .entry("repositories")
            .or_insert_with(|| Value::Array(Vec::new()));
        if let Some(list) = list.as_array_mut() {
            list.retain(|r| r.get("path").and_then(Value::as_str) != Some(path));
            list.push(json!({"path": path, "scripts": scripts}));
        }
    })
}

/// `id` の端末の名前を決める（なければ、何も許していない端末として足す）。
pub fn set_name(id: &str, name: &str) -> Result<()> {
    edit(|devices| {
        entry(devices, id).insert("name".into(), name.into());
    })
}

/// `id` の端末が直接つなぐ SSH 先を足す（同じ名前のものは置き換える）。
pub fn set_host(id: &str, host: &Host) -> Result<()> {
    edit(|devices| {
        let device = entry(devices, id);
        let list = device
            .entry("hosts")
            .or_insert_with(|| Value::Array(Vec::new()));
        if let Some(list) = list.as_array_mut() {
            list.retain(|h| h.get("name").and_then(Value::as_str) != Some(&host.name));
            list.push(host.to_json());
        }
    })
}

/// `id` の端末の SSH 先 `name` を外す（SSH 先の許可は、そこで取り消す）。
pub fn remove_host(id: &str, name: &str) -> Result<()> {
    edit(|devices| {
        if let Some(list) = devices
            .get_mut(id)
            .and_then(|d| d.get_mut("hosts"))
            .and_then(Value::as_array_mut)
        {
            list.retain(|h| h.get("name").and_then(Value::as_str) != Some(name));
        }
    })
}

/// `path` を許すのをやめる。`path` が None ならすべて。そのとき SSH 先もなければ端末ごと消す（SSH 先の許可は
/// まだ残っているので、取り消すまで覚えておく）。
pub fn revoke(id: &str, path: Option<&str>) -> Result<()> {
    edit(|devices| match path {
        None => {
            let hosts = devices
                .get(id)
                .and_then(|d| d.get("hosts"))
                .and_then(Value::as_array)
                .is_some_and(|h| !h.is_empty());
            if hosts {
                entry(devices, id).insert("repositories".into(), json!([]));
            } else {
                devices.remove(id);
            }
        }
        Some(path) => {
            if let Some(list) = devices
                .get_mut(id)
                .and_then(|d| d.get_mut("repositories"))
                .and_then(Value::as_array_mut)
            {
                list.retain(|r| r.get("path").and_then(Value::as_str) != Some(path));
            }
        }
    })
}

fn entry<'a>(devices: &'a mut Map<String, Value>, id: &str) -> &'a mut Map<String, Value> {
    devices
        .entry(id)
        .or_insert_with(|| json!({"name": "", "repositories": []}))
        .as_object_mut()
        .expect("read_file が形を確かめた")
}

/// 鍵（`paired.lock`）を取ってから読み直し、`change` を当てて置き換える。壊れたファイルは上書きしない。
fn edit(change: impl FnOnce(&mut Map<String, Value>)) -> Result<()> {
    let path =
        path().ok_or_else(|| tr!("Can’t tell where Amon Hen’s settings go (HOME isn’t set)"))?;
    let dir = path.parent().expect("paired.json is in a folder");
    std::fs::create_dir_all(dir)?;
    let lock = std::fs::OpenOptions::new()
        .create(true)
        .truncate(false)
        .write(true)
        .open(dir.join("paired.lock"))?;
    // 閉じれば外れる。
    lock.lock()?;
    for device in read_file(&path)? {
        if !is_fingerprint(&device.id) {
            return Err(tr!("Not the fingerprint of a key: {id}", id = device.id).into());
        }
    }
    let mut object = match path.exists() {
        true => crate::settings::read(&path)?,
        false => Map::new(),
    };
    let devices = object
        .entry("devices")
        .or_insert_with(|| Value::Object(Map::new()))
        .as_object_mut()
        .expect("read_file が形を確かめた");
    if devices.values().any(|d| !d.is_object()) {
        return Err(tr!(
            "The list of paired devices ({path}) is broken",
            path = crate::settings::shown(&path)
        )
        .into());
    }
    change(devices);
    let mut text = serde_json::to_string_pretty(&object)?;
    text.push('\n');
    Ok(crate::files::replace_file(&path, text.as_bytes())?)
}

#[cfg(test)]
mod tests {
    use super::*;

    const ID: &str = "SHA256:0123456789012345678901234567890123456789+/a";

    #[test]
    fn allows_and_revokes_and_never_treats_a_broken_file_as_empty() {
        let dir = tempfile::tempdir().unwrap();
        let env = crate::process::ClientEnv::from_vars(crate::settings::config_vars(
            dir.path().to_str().unwrap(),
        ));
        crate::process::with_client_env(&env, || {
            assert!(is_fingerprint(ID));
            assert!(!is_fingerprint("SHA256:'; rm"));
            assert_eq!(device(ID).unwrap(), None);
            set_name(ID, "iPhone").unwrap();
            allow(ID, "/a", false).unwrap();
            allow(ID, "/b", false).unwrap();
            allow(ID, "/a", true).unwrap();
            let d = device(ID).unwrap().unwrap();
            assert_eq!(d.name, "iPhone");
            assert_eq!(d.repositories.len(), 2);
            assert!(d.repositories.iter().any(|r| r.path == "/a" && r.scripts));
            revoke(ID, Some("/a")).unwrap();
            assert_eq!(device(ID).unwrap().unwrap().repositories.len(), 1);
            let host = Host {
                name: "box".into(),
                user: "a".into(),
                host: "box.example.com".into(),
                port: 22,
                host_keys: vec!["ssh-ed25519 AAAA".into()],
            };
            set_host(ID, &host).unwrap();
            set_host(ID, &host).unwrap();
            // SSH 先の許可を取り消すまでは、端末を忘れない。
            revoke(ID, None).unwrap();
            let d = device(ID).unwrap().unwrap();
            assert_eq!((d.repositories.len(), d.hosts), (0, vec![host]));
            remove_host(ID, "box").unwrap();
            revoke(ID, None).unwrap();
            assert_eq!(device(ID).unwrap(), None);

            for text in [
                "{",
                r#"{"devices": []}"#,
                r#"{"devices": {"x": {"repositories": 1}}}"#,
                r#"{"devices": {"x": {"hosts": [{"name": "a"}]}}}"#,
            ] {
                std::fs::write(path().unwrap(), text).unwrap();
                assert!(read().is_err(), "{text}");
                assert!(allow(ID, "/a", false).is_err(), "{text}");
                assert_eq!(std::fs::read_to_string(path().unwrap()).unwrap(), text);
            }
        });
    }
}
