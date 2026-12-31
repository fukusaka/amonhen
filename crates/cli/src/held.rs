//! リポジトリ自身の設定とフックが git に動かさせるプログラムの確認（`amonhen programs`）。許可するまで、見るだけの命令は
//! それらを止めて動き、書き込む命令は断られる（`amonhen_model::repo_programs`）。

use std::path::PathBuf;
use std::process::ExitCode;

use amonhen_front::Front;
use amonhen_model::{RepositoryPrograms, tr};
use serde_json::json;

use crate::{Args, Result, command, open_repository, usage};

/// `amonhen programs [allow | revoke] [-C <path>] [--json]`
pub fn programs(args: &[String]) -> Result<ExitCode> {
    let mut dir = PathBuf::from(".");
    let (mut as_json, mut allow) = (false, None);
    let mut a = Args::new(args);
    while let Some(arg) = a.rest.next() {
        match arg.as_str() {
            "-C" => dir = PathBuf::from(a.value("-C")?),
            "--json" => as_json = true,
            "allow" if allow.is_none() => allow = Some(true),
            "revoke" if allow.is_none() => allow = Some(false),
            s => {
                return Err(format!(
                    "{}\n\n{}",
                    tr!("Unknown argument: {argument}", argument = s),
                    usage()
                )
                .into());
            }
        }
    }
    let front = open_repository(&dir)?;
    if let Some(allow) = allow {
        command(
            &*front,
            json!({"op": "allowRepositoryPrograms", "allow": allow}),
        )?;
    }
    let reply = command(&*front, json!({"op": "repositoryPrograms"}))?;
    if as_json {
        println!("{}", reply["info"]);
        return Ok(ExitCode::SUCCESS);
    }
    let state: RepositoryPrograms = serde_json::from_value(reply["info"].clone())?;
    for p in &state.programs {
        // 値に端末の制御文字があっても、そのまま出さない（見せたいものを隠せてしまう）。
        let shown = |text: &str| {
            let text = text.escape_debug().to_string();
            text.replace("\\\"", "\"").replace("\\'", "'")
        };
        let inside = p
            .submodule
            .as_deref()
            .map(|s| format!("{}: ", shown(s)))
            .unwrap_or_default();
        println!("{inside}{} ({})", shown(&p.name), when(&p.when));
        if !p.hook {
            println!("    {}", shown(&p.command));
        }
        println!("    {}", shown(&p.file));
    }
    println!(
        "{}",
        if state.programs.is_empty() {
            tr!("This repository’s own settings and hooks run no programs")
        } else if state.allowed {
            tr!("Allowed on this machine")
        } else {
            tr!("Held. To let git run them: amonhen programs allow")
        }
    );
    Ok(ExitCode::SUCCESS)
}

/// いつ動くか。
fn when(code: &str) -> String {
    match code {
        "view" => tr!("runs when looking at changes"),
        "commit" => tr!("runs when committing"),
        "checkout" => tr!("runs when checking out files"),
        "merge" => tr!("runs when merging or rebasing"),
        "network" => tr!("runs when fetching or pushing"),
        _ => tr!("runs in other operations"),
    }
}

/// 止めて見せているなら、標準エラーにそう言う（変換を止めているので、変わっていないファイルが変更に見えることがある）。
pub(crate) fn note(front: &dyn Front) {
    let held = command(front, json!({"op": "repositoryPrograms"}))
        .is_ok_and(|reply| reply["info"]["held"] == true);
    if held {
        eprintln!(
            "amonhen: {}",
            tr!(
                "programs set by this repository are held, so files may look changed when they aren’t (see amonhen programs)"
            )
        );
    }
}
