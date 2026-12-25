//! `amonhen devices`: ペアリングした端末に開かせるリポジトリ（`paired.json`）。アプリの設定もこれで変える。
//! `--host <ssh://…>` なら、SSH 先に置いた門番のエンジンで同じことをする（`amonhen_remote::ssh::paired_host`）。

use std::process::ExitCode;

use amonhen_model::{Result, paired, tr};
use amonhen_remote::ssh::{self, Daemons, HostOptions, OpenSsh, Target, paired_host};

use crate::{SEND_ENGINE, usage};

pub fn devices(args: &[String]) -> Result<ExitCode> {
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    match args[..] {
        ["--host", host, ref rest @ ..] => on_host(host, rest)?,
        ["host", "add", id, host] if paired::is_fingerprint(id) => add_host(id, host)?,
        ["host", "remove", id, host] => {
            paired::remove_host(id, &Target::parse(host)?.authority())?;
        }
        [] | ["list"] => {
            for d in paired::read()? {
                println!("{}  {}", d.id, d.name);
                for r in d.repositories {
                    let scripts = if r.scripts {
                        tr!(" (scripts allowed)")
                    } else {
                        String::new()
                    };
                    println!("  {}{scripts}", r.path);
                }
                for h in d.hosts {
                    println!("  ssh://{}", h.name);
                }
            }
        }
        ["list", "--json"] => {
            let devices: Vec<_> = paired::read()?
                .into_iter()
                .map(|d| {
                    let repositories: Vec<_> = d
                        .repositories
                        .into_iter()
                        .map(|r| serde_json::json!({"path": r.path, "scripts": r.scripts}))
                        .collect();
                    let hosts: Vec<_> = d.hosts.iter().map(paired::Host::to_json).collect();
                    serde_json::json!({
                        "id": d.id, "name": d.name, "repositories": repositories, "hosts": hosts,
                    })
                })
                .collect();
            println!("{}", serde_json::Value::from(devices));
        }
        ["name", id, name] if paired::is_fingerprint(id) => paired::set_name(id, name)?,
        ["allow", id, path] => println!("{}", amonhen_daemon::paired::allow(id, path, false)?),
        ["allow", "--scripts", id, path] => {
            println!("{}", amonhen_daemon::paired::allow(id, path, true)?);
        }
        ["revoke", id] => paired::revoke(id, None)?,
        ["revoke", id, path] => paired::revoke(id, Some(path))?,
        _ => return Err(usage().into()),
    }
    Ok(ExitCode::SUCCESS)
}

fn ssh_program() -> String {
    std::env::var("AMONHEN_SSH").unwrap_or_else(|_| "ssh".into())
}

fn on_host(host: &str, args: &[&str]) -> Result<()> {
    let target = Target::parse(host)?;
    let ssh = OpenSsh(ssh_program());
    // アプリは、SSH 先ごとの選択（エンジンを送ってよいか）を JSON で渡す。
    let (mut options, args) = match args {
        ["--options", json, rest @ ..] => (HostOptions::from_json(json), rest),
        _ => (HostOptions::default(), args),
    };
    if SEND_ENGINE.load(std::sync::atomic::Ordering::Relaxed) {
        options.push = Some(true);
    }
    match args {
        ["status"] => {
            let status = paired_host::status(&ssh, &target)?;
            // 端末から直接つなげない（踏み台を通す）なら、その理由を添える。
            let problem = paired_host::address(&ssh.0, &target, &status)
                .err()
                .map(|e| e.to_string());
            let mut json = serde_json::to_value(&status)?;
            json["problem"] = problem.into();
            println!("{json}");
        }
        ["install"] => {
            let exe = std::env::current_exe()?;
            let daemons = Daemons::new(
                amonhen_remote::engines::bundled_dir(&exe),
                Some((ssh::local_platform(), exe)),
            );
            paired_host::install(&ssh, &target, &daemons, &options)?;
        }
        ["list" | "name" | "allow" | "revoke", ..] => {
            print!("{}", paired_host::devices(&ssh, &target, args)?);
        }
        _ => return Err(usage().into()),
    }
    Ok(())
}

/// 端末に、SSH 先へ直接つながせる（つなぐ相手とホストの鍵を、端末に伝えるために覚える）。
fn add_host(id: &str, host: &str) -> Result<()> {
    let target = Target::parse(host)?;
    let program = ssh_program();
    let status = paired_host::status(&OpenSsh(program.clone()), &target)?;
    let address = paired_host::address(&program, &target, &status)?;
    paired::set_host(
        id,
        &paired::Host {
            name: target.authority(),
            user: address.user,
            host: address.host,
            port: address.port,
            host_keys: address.host_keys,
        },
    )
}
