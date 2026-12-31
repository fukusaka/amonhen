//! ペアリングした端末に、SSH 先のリポジトリを直接開かせる用意（docs/ios.md の「Pairing with a Mac」）。
//!
//! 端末をペアリングした機械（Mac）が、利用者の SSH で、門番のエンジンを SSH 先の決まった場所に置く
//! （`~/.local/share/amonhen/paired/amonhen`。`authorized_keys` の行に書くので、版が変わっても場所は同じ）。許した
//! リポジトリの一覧も SSH 先に置き、`amonhen devices` をそのエンジンで動かして変える。端末は、門番だけを起動する行で
//! SSH 先に直接つなぐ。`authorized_keys` は読むだけで、行は利用者が足す・消す。

use super::*;

/// 門番の置き場所（`sh` の中で二重引用符に入れる）。
const GATE_DIR: &str = "${XDG_DATA_HOME:-$HOME/.local/share}/amonhen/paired";

/// SSH 先の、門番と `authorized_keys` の様子。
#[derive(Clone, Debug, Default, PartialEq, Eq, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Status {
    /// 門番の絶対パス（まだ置いていなくても、置く場所）。
    pub engine: String,
    pub installed: bool,
    /// 置いてある門番がこのビルドのもの。
    pub current: bool,
    /// SSH 先の ssh が知っている鍵の種類（分からなければ空）。
    pub key_types: Vec<String>,
    /// `~/.ssh/authorized_keys` の行。
    pub lines: Vec<String>,
    /// SSH のホストの鍵（`<種類> <本体>`）。
    #[serde(skip)]
    host_keys: Vec<String>,
}

/// 端末が直接つなぐ相手（手元の ssh の設定の別名は、端末にはない）。
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Address {
    pub user: String,
    pub host: String,
    pub port: u16,
    /// 端末が known_hosts に足すホストの鍵。
    pub host_keys: Vec<String>,
}

fn check_target(target: &Target) -> Result<()> {
    if target.via.is_some() || !target.path.is_empty() {
        return Err(tr!(
            "Give an SSH host without a path: {host}",
            host = target.authority()
        )
        .into());
    }
    Ok(())
}

fn no_windows(target: &Target) -> amonhen_model::Error {
    tr!(
        "{host} is a Windows host. Paired devices can’t open repositories on Windows hosts yet",
        host = target.authority()
    )
    .into()
}

/// SSH 先の様子を読む（何も変えない）。`authorized_keys` があるのに読めなければ失敗（空とは分ける）。
pub fn status(ssh: &dyn Transport, target: &Target) -> Result<Status> {
    check_target(target)?;
    if known_windows(&destination_key(target)) {
        return Err(no_windows(target));
    }
    let script = format!(
        r#"G="{GATE_DIR}"; printf 'engine %s\n' "$G/amonhen"; if [ -x "$G/amonhen" ]; then printf 'build %s\n' "$(cat "$G/{BUILD_FILE}" 2>/dev/null)"; fi; ssh -Q key 2>/dev/null | sed 's/^/type /'; cat /etc/ssh/ssh_host_*_key.pub 2>/dev/null | sed 's/^/hostkey /'; [ ! -e "$HOME/.ssh/authorized_keys" ] || sed 's/^/line /' "$HOME/.ssh/authorized_keys""#
    );
    let out = run_command(
        ssh,
        target,
        &in_sh(&script),
        None,
        Some(SHORT_COMMAND_LIMIT),
    )?;
    let status = parse_status(&out);
    if !status.engine.starts_with('/') {
        return Err(no_windows(target));
    }
    Ok(status)
}

fn parse_status(out: &str) -> Status {
    let mut status = Status::default();
    for line in out.lines() {
        let Some((kind, rest)) = line.split_once(' ') else {
            continue;
        };
        match kind {
            "engine" => status.engine = rest.to_owned(),
            "build" => {
                status.installed = true;
                status.current = rest == crate::BUILD_ID;
            }
            "type" => status.key_types.push(rest.to_owned()),
            "hostkey" => status.host_keys.extend(key_of(rest)),
            "line" => status.lines.push(rest.to_owned()),
            _ => {}
        }
    }
    status
}

/// `<種類> <本体> [<コメント>]` の `<種類> <本体>`。
fn key_of(line: &str) -> Option<String> {
    let mut words = line.split_whitespace();
    let (kind, body) = (words.next()?, words.next()?);
    (kind.contains('-') && !body.is_empty()).then(|| format!("{kind} {body}"))
}

/// 門番をこのビルドのものにする。エンジンを送るのに承認が要れば、つなぐときと同じ `EngineConsent` のエラー。
/// 動いている門番は、つながりが切れるまで前のもののまま。
pub fn install(
    ssh: &dyn Transport,
    target: &Target,
    daemons: &Daemons,
    options: &HostOptions,
) -> Result<()> {
    if status(ssh, target)?.current {
        return Ok(());
    }
    // PATH のものや指定したものは、後で別のものに替わりうるので使わない。
    let daemons = Daemons {
        dir: daemons.dir.clone(),
        local: daemons.local.clone(),
        remote_engine: None,
        push: daemons.push,
    };
    let options = HostOptions {
        engine: Some("sent".into()),
        push: options.push,
        send_engine: options.send_engine.clone(),
        ..Default::default()
    };
    let engine = prepare(ssh, target, &daemons, &options, true)?;
    if engine.windows.is_some() {
        return Err(no_windows(target));
    }
    // 指紋は置き換えた後に書く（途中で切れても、古いものを新しいとみなさない）。
    let script = format!(
        r#"G="{GATE_DIR}"; T="$G/amonhen.tmp.$$"; mkdir -p "$G" && chmod 700 "$G" && cp {engine} "$T" && chmod 755 "$T" && rm -f "$G/{BUILD_FILE}" && mv "$T" "$G/amonhen" && printf '%s' {build} > "$G/{BUILD_FILE}""#,
        engine = shell_quote(&engine.path),
        build = crate::BUILD_ID,
    );
    run(ssh, target, &script, None)?;
    Ok(())
}

/// SSH 先の門番で `amonhen devices <args>` を動かし、標準出力を返す。
pub fn devices(ssh: &dyn Transport, target: &Target, args: &[&str]) -> Result<String> {
    check_target(target)?;
    let args: Vec<String> = args.iter().map(|a| shell_quote(a)).collect();
    let script = format!(
        r#"export AMONHEN_LANG={lang}; exec "{GATE_DIR}/amonhen" devices {args}"#,
        lang = shell_quote(amonhen_model::i18n::current().code()),
        args = args.join(" ")
    );
    run_command(
        ssh,
        target,
        &in_sh(&script),
        None,
        Some(SHORT_COMMAND_LIMIT),
    )
}

/// 端末が直接つなぐ相手を、手元の ssh の設定（`ssh -G`）と known_hosts、SSH 先の公開鍵のファイルから決める。
/// 踏み台などを通す SSH 先には端末から直接つなげないので、失敗にする。
pub fn address(program: &str, target: &Target, status: &Status) -> Result<Address> {
    check_target(target)?;
    let mut command = amonhen_model::process::command(program);
    command.arg("-G");
    if let Some(port) = &target.port {
        command.args(["-p", port]);
    }
    let out = command
        .arg(&target.destination)
        .stdin(Stdio::null())
        .output()
        .map_err(|e| tr!("Can’t start {program}: {e}", program = program, e = e))?;
    if !out.status.success() {
        return Err(tr!(
            "Error on the SSH host ({host}): {message}",
            host = target.destination,
            message = String::from_utf8_lossy(&out.stderr).trim()
        )
        .into());
    }
    let config = String::from_utf8_lossy(&out.stdout).into_owned();
    let (mut address, files) = parse_config(&config).ok_or_else(|| {
        tr!(
            "This machine reaches {host} through another host or command, and a device can’t do that. Paired devices can open only SSH hosts they reach directly",
            host = target.authority()
        )
    })?;
    let name = match address.port {
        22 => address.host.clone(),
        port => format!("[{}]:{port}", address.host),
    };
    for file in files {
        let out = amonhen_model::process::command("ssh-keygen")
            .args(["-F", &name, "-f"])
            .arg(crate::guard::expand_home(&file))
            .stdin(Stdio::null())
            .output();
        let Ok(out) = out else { continue };
        for key in known_keys(&String::from_utf8_lossy(&out.stdout)) {
            if !address.host_keys.contains(&key) {
                address.host_keys.push(key);
            }
        }
    }
    add_other_kinds(&mut address.host_keys, &status.host_keys);
    Ok(address)
}

/// この機械が確かめた鍵（`known`）を優先し、SSH 先のファイルの鍵は、そこにない種類だけ足す。端末は、同じ種類の違う鍵を
/// 「鍵が変わった」とみなしてつながない（sshd が既定の場所でない鍵を使っていると、ファイルの鍵とは違う）。
fn add_other_kinds(known: &mut Vec<String>, from_files: &[String]) {
    let kind = |key: &str| key.split(' ').next().unwrap_or_default().to_owned();
    let kinds: Vec<String> = known.iter().map(|k| kind(k)).collect();
    known.extend(
        from_files
            .iter()
            .filter(|k| !kinds.contains(&kind(k)))
            .cloned(),
    );
}

/// `ssh -G` の答えから、つなぐ相手と known_hosts のファイル。踏み台・コマンドを通すなら None。
fn parse_config(config: &str) -> Option<(Address, Vec<String>)> {
    let value = |key: &str| {
        config
            .lines()
            .filter_map(|l| l.split_once(' '))
            .find(|(k, _)| k.eq_ignore_ascii_case(key))
            .map(|(_, v)| v.trim().to_owned())
    };
    if ["proxyjump", "proxycommand"]
        .iter()
        .any(|k| value(k).is_some_and(|v| v != "none"))
    {
        return None;
    }
    let address = Address {
        user: value("user")?,
        host: value("hostname")?,
        port: value("port")?.parse().ok()?,
        host_keys: Vec::new(),
    };
    let files = ["userknownhostsfile", "globalknownhostsfile"]
        .iter()
        .filter_map(|k| value(k))
        .flat_map(|v| v.split_whitespace().map(str::to_owned).collect::<Vec<_>>())
        .collect();
    Some((address, files))
}

/// `ssh-keygen -F` の答え（known_hosts の行）の鍵。取り消した鍵・認証局の行（`@…`）は除く。
fn known_keys(out: &str) -> Vec<String> {
    out.lines()
        .filter(|l| !l.starts_with(['#', '@']))
        .filter_map(|l| key_of(l.split_once(' ')?.1))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reads_the_status_of_a_host() {
        let out = format!(
            "engine /home/a/.local/share/amonhen/paired/amonhen\nbuild {}\ntype ssh-ed25519\nhostkey ssh-ed25519 AAAA root@x\nline # note\nline ssh-ed25519 BBBB a b\n",
            crate::BUILD_ID
        );
        let status = parse_status(&out);
        assert!(status.installed && status.current);
        assert_eq!(status.host_keys, ["ssh-ed25519 AAAA"]);
        assert_eq!(status.lines, ["# note", "ssh-ed25519 BBBB a b"]);
        let old = parse_status("engine /x\nbuild old\n");
        assert!(old.installed && !old.current);
        assert!(!parse_status("engine /x\n").installed);
    }

    #[test]
    fn a_host_behind_another_one_has_no_direct_address() {
        let plain = "user a\nhostname x.example.com\nport 2222\nuserknownhostsfile ~/.ssh/known_hosts ~/.ssh/known_hosts2\n";
        let (address, files) = parse_config(plain).unwrap();
        assert_eq!(
            (address.user.as_str(), address.host.as_str(), address.port),
            ("a", "x.example.com", 2222)
        );
        assert_eq!(files, ["~/.ssh/known_hosts", "~/.ssh/known_hosts2"]);
        assert!(parse_config(&format!("{plain}proxyjump none\n")).is_some());
        assert!(parse_config(&format!("{plain}proxyjump gate\n")).is_none());
        assert!(parse_config(&format!("{plain}proxycommand nc %h %p\n")).is_none());
    }

    #[test]
    fn takes_only_plain_keys_from_known_hosts() {
        let out = "# Host x found: line 1\nx ssh-ed25519 AAAA\n|1|a=|b= ssh-rsa BBBB c\n@revoked x ssh-rsa CCCC\n";
        assert_eq!(known_keys(out), ["ssh-ed25519 AAAA", "ssh-rsa BBBB"]);
        let mut keys = vec!["ssh-ed25519 AAAA".to_owned()];
        add_other_kinds(
            &mut keys,
            &["ssh-ed25519 OTHER".into(), "ssh-rsa BBBB".into()],
        );
        assert_eq!(keys, ["ssh-ed25519 AAAA", "ssh-rsa BBBB"]);
    }
}
