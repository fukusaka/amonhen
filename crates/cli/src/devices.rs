//! `amonhen devices`: ペアリングした端末に開かせるリポジトリ（`paired.json`）。アプリの設定もこれで変える。

use std::process::ExitCode;

use amonhen_model::{Result, paired, tr};

use crate::usage;

pub fn devices(args: &[String]) -> Result<ExitCode> {
    let args: Vec<&str> = args.iter().map(String::as_str).collect();
    match args[..] {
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
