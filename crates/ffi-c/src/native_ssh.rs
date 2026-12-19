//! プロセスの中の SSH（`amonhen-ssh`）で SSH 先のリポジトリを開く入口。`ssh` のコマンドを起動できない FE（iOS）が
//! 使う。

use std::ffi::{CString, c_char};
use std::path::Path;
use std::sync::Arc;

use amonhen_core::{Repository, cache};
use amonhen_remote::ssh;
use amonhen_ssh::{Auth, KeyKind, NativeSsh};

use crate::{AmonhenRepo, host_options_arg, set_error, str_arg};

/// プロセスの中の SSH。開いたリポジトリより長く持っておくこと（つながりはこの中の非同期の実行環境で動く）。
pub struct AmonhenNativeSsh {
    _private: [u8; 0],
}

fn native<'a>(ptr: *const AmonhenNativeSsh) -> Option<&'a Arc<NativeSsh>> {
    unsafe { ptr.cast::<Arc<NativeSsh>>().as_ref() }
}

/// 秘密鍵 `key`（OpenSSH の形の文字列。いくつか続けて書けば、その順に試す。NULL なら ssh-agent。agent は試しの用で、iOS のシミュレータに手元の
/// `SSH_AUTH_SOCK` を渡して使う）、パスフレーズ `passphrase`（NULL ならなし）、SSH 先の鍵を確かめる
/// known_hosts の形のファイル `known_hosts`、場所に利用者名がないときの利用者名 `user` で、SSH を用意する。
///
/// # Safety
/// `known_hosts`・`user` は NUL 終端の UTF-8、`key`・`passphrase` は NULL か NUL 終端の UTF-8 であること。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn amonhen_native_ssh_new(
    key: *const c_char,
    passphrase: *const c_char,
    known_hosts: *const c_char,
    user: *const c_char,
) -> *mut AmonhenNativeSsh {
    let result = (|| -> amonhen_model::Result<NativeSsh> {
        let passphrase = (!passphrase.is_null())
            .then(|| str_arg(passphrase))
            .transpose()?;
        let auth = if key.is_null() {
            agent()?
        } else {
            Auth::key_text(str_arg(key)?, passphrase)?
        };
        NativeSsh::new(
            auth,
            str_arg(known_hosts)?.into(),
            str_arg(user)?.to_owned(),
        )
    })();
    match result {
        Ok(native) => Box::into_raw(Box::new(Arc::new(native))).cast(),
        Err(e) => {
            set_error(e);
            std::ptr::null_mut()
        }
    }
}

/// 端末の鍵を作る。`kind` は `ssh-mldsa44-ed25519` か `ssh-ed25519`、`comment` は公開鍵の行の終わりに付ける
/// 名前。`{"private": "…", "public": "…", "fingerprint": "SHA256:…"}` の JSON を返す（`amonhen_string_free` で
/// 解放）。失敗したら NULL（`amonhen_last_error`）。
///
/// # Safety
/// `kind`・`comment` は NUL 終端の UTF-8 であること。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn amonhen_ssh_generate_key(
    kind: *const c_char,
    comment: *const c_char,
) -> *mut c_char {
    let result = (|| -> amonhen_model::Result<String> {
        let name = str_arg(kind)?;
        let kind = KeyKind::parse(name)
            .ok_or_else(|| amonhen_model::tr!("Unknown SSH key type: {name}", name = name))?;
        let key = amonhen_ssh::generate_key(kind, str_arg(comment)?)?;
        Ok(serde_json::json!({
            "private": key.private,
            "public": key.public,
            "fingerprint": key.fingerprint,
        })
        .to_string())
    })();
    match result {
        Ok(text) => CString::new(text).unwrap_or_default().into_raw(),
        Err(e) => {
            set_error(e);
            std::ptr::null_mut()
        }
    }
}

#[cfg(unix)]
fn agent() -> amonhen_model::Result<Auth> {
    Ok(Auth::Agent)
}

#[cfg(not(unix))]
fn agent() -> amonhen_model::Result<Auth> {
    Err(amonhen_model::tr!("No SSH key"))
}

/// # Safety
/// `ssh` は `amonhen_native_ssh_new` が返したもので、まだ解放していないこと。これで開いたリポジトリを先に解放すること。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn amonhen_native_ssh_free(ssh: *mut AmonhenNativeSsh) {
    if !ssh.is_null() {
        drop(unsafe { Box::from_raw(ssh.cast::<Arc<NativeSsh>>()) });
    }
}

/// `location`（`ssh://…`）の SSH 先の今の鍵を known_hosts に足し、その指紋（`SHA256:…`）を返す
/// （`amonhen_string_free` で解放）。利用者が指紋を確かめた後に呼ぶ。
///
/// # Safety
/// `ssh` は有効なもの、`location` は NUL 終端の UTF-8 であること。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn amonhen_native_ssh_trust_host(
    ssh: *const AmonhenNativeSsh,
    location: *const c_char,
) -> *mut c_char {
    let result = (|| -> amonhen_model::Result<String> {
        let native = native(ssh).ok_or_else(|| amonhen_model::tr!("No SSH"))?;
        native.trust_host(&ssh::Target::parse(str_arg(location)?)?)
    })();
    match result {
        Ok(text) => CString::new(text).unwrap_or_default().into_raw(),
        Err(e) => {
            set_error(e);
            std::ptr::null_mut()
        }
    }
}

/// `location`（`ssh://[user@]host[:port]/path`）のリポジトリを、プロセスの中の SSH で開く。SSH 先に送るエンジンは
/// `daemons_dir` の `amonhen-<os>-<arch>`。`cache_dir`・`host_options` は `amonhen_repo_open_location` と同じ。
/// 知らない SSH 先なら、指紋を添えた失敗を返す。
///
/// # Safety
/// `ssh` は有効なもの、`location`・`daemons_dir` は NUL 終端の UTF-8、`cache_dir`・`host_options` は NULL か
/// NUL 終端の UTF-8 であること。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn amonhen_repo_open_native_ssh(
    ssh: *const AmonhenNativeSsh,
    location: *const c_char,
    daemons_dir: *const c_char,
    cache_dir: *const c_char,
    host_options: *const c_char,
) -> *mut AmonhenRepo {
    let result = (|| -> amonhen_model::Result<Repository> {
        let native = native(ssh).ok_or_else(|| amonhen_model::tr!("No SSH"))?;
        let location = str_arg(location)?;
        let options = unsafe { host_options_arg(host_options) }?;
        let daemons = ssh::Daemons::new(str_arg(daemons_dir)?.into(), None);
        let conn = ssh::connect_with(
            native.as_ref(),
            &ssh::Target::parse(location)?,
            &daemons,
            &options,
        )?;
        let backend = amonhen_remote::RemoteBackend::connect(conn)?;
        Ok(if cache_dir.is_null() {
            Repository::new(backend)
        } else {
            Repository::with_cache(
                backend,
                cache::path_for(Path::new(str_arg(cache_dir)?), location),
            )
        })
    })();
    match result {
        Ok(repo) => Box::into_raw(Box::new(repo)).cast(),
        Err(e) => {
            set_error(e);
            std::ptr::null_mut()
        }
    }
}

/// `location`（`ssh://[user@]host[:port]/path`）の下を `depth` 段まで探し、見つけたリポジトリの場所を改行でつないで
/// 返す（`amonhen_find_remote_repositories` の、プロセスの中の SSH を使う形。`amonhen_string_free` で解放）。
/// `excludes` は入らないフォルダの名前を改行でつないだもの。失敗したら NULL（`amonhen_last_error`）。
///
/// # Safety
/// `ssh` は有効なもの、`location`・`excludes`・`daemons_dir` は NUL 終端の UTF-8、`host_options` は NULL か
/// NUL 終端の UTF-8 であること。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn amonhen_find_remote_repositories_native_ssh(
    ssh: *const AmonhenNativeSsh,
    location: *const c_char,
    depth: u32,
    excludes: *const c_char,
    daemons_dir: *const c_char,
    host_options: *const c_char,
) -> *mut c_char {
    let result = (|| -> amonhen_model::Result<String> {
        let native = native(ssh).ok_or_else(|| amonhen_model::tr!("No SSH"))?;
        let location = str_arg(location)?;
        let options = unsafe { host_options_arg(host_options) }?;
        let target = ssh::Target::parse(location)?;
        let daemons = ssh::Daemons::new(str_arg(daemons_dir)?.into(), None);
        let excludes: Vec<String> = str_arg(excludes)?
            .lines()
            .filter(|l| !l.is_empty())
            .map(str::to_owned)
            .collect();
        let found = ssh::find_repositories_with(
            native.as_ref(),
            &target,
            &daemons,
            &options,
            depth,
            &excludes,
        )?;
        // 場所の形に戻す（`ssh://` と接続先、中継の `?via=` はそのまま、パスだけ見つけたものに）。
        let (base, via) = match location.split_once("?via=") {
            Some((base, via)) => (base, format!("?via={via}")),
            None => (location, String::new()),
        };
        let prefix = &base[..base.len() - target.path.len()];
        Ok(found
            .iter()
            .map(|path| format!("{prefix}{path}{via}"))
            .collect::<Vec<_>>()
            .join("\n"))
    })();
    match result {
        Ok(text) => CString::new(text).unwrap_or_default().into_raw(),
        Err(e) => {
            set_error(e);
            std::ptr::null_mut()
        }
    }
}

/// `location`（`ssh://[user@]host[:port]/…`。パスは使わない）の SSH 先の探すフォルダ `folder`（その機械から見た場所。
/// `amonhen places` の `scanRoots` の `path`）の深さを `depth` に変える。ペアリングした Mac のフォルダの深さを変える
/// のに使う。できたら 0、失敗したら -1（`amonhen_last_error`）。
///
/// # Safety
/// `ssh` は有効なもの、`location`・`folder`・`daemons_dir` は NUL 終端の UTF-8、`host_options` は NULL か NUL 終端の
/// UTF-8 であること。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn amonhen_host_set_scan_depth_native_ssh(
    ssh: *const AmonhenNativeSsh,
    location: *const c_char,
    folder: *const c_char,
    depth: u32,
    daemons_dir: *const c_char,
    host_options: *const c_char,
) -> i32 {
    let result = (|| -> amonhen_model::Result<()> {
        let native = native(ssh).ok_or_else(|| amonhen_model::tr!("No SSH"))?;
        let options = unsafe { host_options_arg(host_options) }?;
        let target = ssh::Target::parse(str_arg(location)?)?;
        let daemons = ssh::Daemons::new(str_arg(daemons_dir)?.into(), None);
        ssh::set_scan_depth_with(
            native.as_ref(),
            &target,
            &daemons,
            &options,
            str_arg(folder)?,
            depth,
        )
    })();
    match result {
        Ok(()) => 0,
        Err(e) => {
            set_error(e);
            -1
        }
    }
}

/// `location`（`ssh://[user@]host[:port]/…`。パスは使わない）の SSH 先の、アプリ・TUI のブックマーク・探すフォルダ・
/// 最近開いたもの（`amonhen places` の JSON）を返す（`amonhen_string_free` で解放）。ペアリングした Mac を開くときの
/// 候補。失敗したら NULL（`amonhen_last_error`）。
///
/// # Safety
/// `ssh` は有効なもの、`location`・`daemons_dir` は NUL 終端の UTF-8、`host_options` は NULL か NUL 終端の UTF-8 で
/// あること。
#[unsafe(no_mangle)]
pub unsafe extern "C" fn amonhen_host_places_native_ssh(
    ssh: *const AmonhenNativeSsh,
    location: *const c_char,
    daemons_dir: *const c_char,
    host_options: *const c_char,
) -> *mut c_char {
    let result = (|| -> amonhen_model::Result<String> {
        let native = native(ssh).ok_or_else(|| amonhen_model::tr!("No SSH"))?;
        let options = unsafe { host_options_arg(host_options) }?;
        let target = ssh::Target::parse(str_arg(location)?)?;
        let daemons = ssh::Daemons::new(str_arg(daemons_dir)?.into(), None);
        ssh::places_with(native.as_ref(), &target, &daemons, &options)
    })();
    match result {
        Ok(text) => CString::new(text.trim()).unwrap_or_default().into_raw(),
        Err(e) => {
            set_error(e);
            std::ptr::null_mut()
        }
    }
}
