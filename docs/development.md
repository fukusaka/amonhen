# Development

[日本語](ja/development.md)

Building, testing, and launch options for checking. For the design see [design.md](design.md), and for working rules see [CLAUDE.md](../CLAUDE.md). Setting up and driving a real Windows machine is in [windows.md](windows.md).

## Build and test

```sh
cargo test --workspace
cargo clippy --workspace --all-targets -- -D warnings
scripts/build-core.sh && (cd apps/macos && swift test)
scripts/build-engine.sh          # engines into dist/engine and the VSCode drawing helper into dist/render (macOS, Linux; Linux needs brew install zig)
scripts/build-app.sh snapshot   # build the .app and zip into dist/ (compile-app.sh, Linux engines, package-app.sh)
scripts/check-engine.sh dist/engine/amonhen-darwin-aarch64   # run a built engine and its drawing helper in dist/render once (version, reads this repository, draws)
scripts/third-party-notices.sh   # dist/THIRD-PARTY-NOTICES.md (cargo install --locked cargo-about --features cli)
cargo deny check licenses advisories   # dependencies use only the licenses allowed in deny.toml and have no known vulnerabilities (cargo install --locked cargo-deny)
cargo build -p amonhen-cli && cargo build -p amonhen-render && (cd apps/vscode && npm ci && npm test)   # VSCode extension
(cd apps/vscode && npm run test:e2e)   # VSCode extension in a real VSCode (after the line above)
(cd apps/gtk4 && cargo clippy --all-targets -- -D warnings && cargo run --release -- <repo>)   # GTK4 app (needs GTK 4.14 or later and libadwaita: libgtk-4-dev libadwaita-1-dev, or brew install gtk4 libadwaita pkgconf)
scripts/package-gtk4.sh          # GTK4 app into dist/amonhen-gtk-<version>-linux-<arch>.tar.gz, .deb and .rpm (on Linux, needs dpkg-dev and rpm; includes dist/engine's Linux engines if built)
```

After changing a workflow in `.github/workflows` (or an action in `.github/actions`), check it with
[actionlint](https://github.com/rhysd/actionlint) and [zizmor](https://docs.zizmor.sh)
(`brew install actionlint zizmor`):

```sh
actionlint && zizmor --persona=pedantic .
```

A development build (the app run from `apps/macos/.build`, or `target/*/amonhen`) looks for the engines only inside its
own checkout: `dist/engine` for the engines to send to SSH hosts, and `target/release/amonhen` for the shared daemon. In
a worktree, build them there; it never picks up the main checkout's, which may be another build.

## Launch options for checking

`AmonHen <repo> --snapshot out.png [--select-first | --select-row N] [--working-copy] [--find TEXT] [--search TEXT] [--merge-editor PATH] [--app-settings [--app-settings-tab NAME] [--settings-page NAME]] [--snapshot-after SECONDS]` (`--app-settings` captures the Settings window on the tab named in English, `--settings-page` picks a page of Git or SSH Hosts, `--snapshot-after` waits that long, e.g. for an SSH host to connect), `--blame PATH`, `--file-history PATH` (open that tab) (write the screen to a PNG and exit), `--measure-scroll [--scroll-rows N]` (auto-scroll History for 600 frames and show the speed and a per-stage breakdown), `--measure-select N` (select N commits and show the time per stage until the details appear), `--log-scroll` (record trackpad scroll deceleration), `--show-latency` (show the time from input to display below the title). `--select-first` and `--select-row N` also work
without `--snapshot`.

The README's screenshot is the real window, not a `--snapshot` (which leaves the toolbar blank): launch the debug build
on a repository with `--select-row N`, then capture the window with `screencapture -o -l<window id>`. To hide avatars for
the picture, set `defaults write AmonHen showAvatars -bool NO` beforehand (the debug build's own defaults domain) and
delete it afterwards. The window size comes from `NSWindow Frame Repository <path>` in the same domain (the README uses
1200×720: `"1300 500 1200 720 0 0 <screen width> <screen height> "`).

The GTK4 app (`apps/gtk4`): `amonhen-gtk <repo> --snapshot out.png` writes the window to a PNG once the visible rows are read, and exits (on macOS, set `GSK_RENDERER=cairo` if it comes out blank). These flags set up what the snapshot shows:

- History: `--scroll-to N`, `--select-rows N,N,...`, `--select-ref NAME`, `--select-refs NAME,NAME,...` (History of those refs), `--find-message TEXT` (finds in the details), `--find-markdown TEXT` (finds in the first formatted Markdown shown in All Files), `--search QUERY [--only-matching]`, `--menu-ref NAME` or `--menu-row N` (that ref's or row's right-click menu; `--menu-item TITLE` picks an item instead, ` > ` joining submenu titles), `--open-menu repository|primary|history-display|repository-name` (with `repository-name`, `AMONHEN_CHOOSE_REPOSITORY=NAME` opens the row with that display name), `--ci-row N` (clicks that row's CI mark once the CI status is read), `--drop-commit FROM:TO` (drags that commit above row TO), `--find-diff TEXT`, `--toggle-viewed N`, `--diff-file-menu N`, `--signature-popover`, `--edit-commits ID [--edit-range N] [--edit-plan pick,squash,drop,...] [--edit-move FROM:ABOVE] [--edit-apply]` (History's edit mode).
- Sidebar: `--sidebar-menu SPEC` (a ref, remote, group, worktree or `pr/<number>`; `a,b` is a multi-selection; with `--menu-item`), `--sidebar-mark SPEC` (that row's mark popover), `--filter-sidebar WORDS`, `--sidebar-mark signature:TAG` (a tag's signature popover), `--conflicts` (the Conflicts row).
- Pages: `--working-copy [--select-path PATH] [--toggle-row N] [--layout list|tree|flat]` (`--toggle-row` clicks that diff line's mark once; `--keys list:space,diff:j,...` presses those keys one at a time: `list:space`, `list:delete`, `diff:space`, `diff:j`, `diff:k`, `diff:alt+j`, `diff:alt+k`, `commit`), `--stashes [--stash-button apply|pop|drop|branch]`, `--reflog`, `--range-diff[=RANGES] [--select-pair N] [--menu-pair N]`, `--repository-settings PAGE`, `--edit-worktree PATH` (edits that worktree).
- Tabs: `--tab LOCATION` (repeatable) adds background tabs to the first window; the other flags act on the first tab. `--blame PATH` and `--file-history PATH` open that tab next to the repository's. `--connecting` snapshots the Connecting page after 1.5 s (with a slow `AMONHEN_SSH`).
- Windows: `--activity operations|history|performance|events|daemon`, `--settings general|git[/PAGE]|ssh-hosts[/HOST/PAGE]|accounts|appearance|diff-merge|ai|performance`, `--merge-editor PATH [--accept ours|theirs|both|base]`, `--apply-patch PATH,...`, `--repositories [--menu-row N [--menu-item TITLE]]`, `--quick-open QUERY`.
- Path picker: `AMONHEN_PICKER_SNAPSHOT=PNG` captures a path picker sheet 1.5 s after it opens and cancels it (with `AMONHEN_PICKER_CHOOSE` set, chooses instead); `AMONHEN_SCAN_ADD` presses + under an SSH host's folders to scan once (with `--settings ssh-hosts/HOST/connection`).
- Running things: `--perform JSON` (one core command the way the menus run it), `--action ID,...` (commands from the commands table, 700 ms apart), `--print-file-menu PATH` (prints a Working Copy file's menu), `--switch-query TEXT [--switch-enter]` (with `--action switch-branch`: fills the branch switcher, and chooses the selected row), `--busy` (Activity spins as if an operation ran), `--ai translate,explain,hunk,working-hunk,suggest,use,resolve,explain-conflict [--ai-allow]` (presses those AI buttons once they can be pressed; `--ai-allow` skips the per-repository question; the `assistantPath.<cli>` key in `gtk.ini` points at a CLI, such as a fake one for tests). `AMONHEN_SETTINGS_SCRIPT` runs steps on a settings page (`--settings git/PAGE`, `--repository-settings`, an SSH host's page): `switch:NAME=on|off`, `git=PATH`, `revert:git` and the others in `reposettings.rs`.

`--measure-scroll [--scroll-rows N]` scrolls History 40 (or N) rows per frame for 600 frames and shows the main thread's time per frame, the History snapshot's time, dropped frames and the time from a frame's start to its presentation; `GSK_RENDERER=cairo|gl|vulkan` picks the renderer.

- `--measure-select N` selects N History rows one after another and prints p50 and p95 per stage until the diff is shown.
- `--print-menus` prints the Repository menu and the main menu (≡), one item per line, and exits without a window.
- `AMONHEN_HANG_LOG=DIR` writes a stack to `DIR/hang-<time>.txt` and a line to `DIR/hangs.log` whenever the main loop doesn't answer for 0.15 s (`sample` on macOS, `gdb` elsewhere).
- `AMONHEN_DAEMON=PATH` runs that engine as the shared daemon instead of the bundled or installed one.

## VSCode extension

The design is in [vscode.md](vscode.md).

The engine is built from the repository root (`cargo build -p amonhen-cli`; tests find it there), and so is the drawing
helper (`cargo build -p amonhen-render`, in a separate run so its diagram and math features stay out of the engine).
To bundle the engines and helpers into `bin/`, run `scripts/build-engine.sh` and `scripts/third-party-notices.sh` at
the root, then `scripts/bundle-engine.sh` in `apps/vscode` (it also copies the licenses and
`dist/THIRD-PARTY-NOTICES.md` into the extension's folder).

```sh
cd apps/vscode
npm install
npm run build      # generate dist/extension.js
npm run typecheck
npm test
npm run test:e2e   # in a real VSCode (downloads VSCode 1.120.0 into .vscode-test/)
```

`npm run test:e2e` (`e2e/run.mjs`) builds the extension and lays it out like the `.vsix` in a temporary directory, with
the engine built at the root in `bin/`, clones a repository there with `core.autocrlf=true` (so its files are CRLF), and
opens it in VSCode with the extension (`@vscode/test-cli`, settings in `.vscode-test.mjs`). The engine's data directory,
the shared daemon's socket and cache, and `HOME` point into the temporary directory, so a daemon or app already running
is left alone. The tests (`e2e/*.test.ts`, mocha) run in the extension host. They drive the main view by handing the
messages its Webview would send to the extension host (`activate` returns the panel) and check the messages sent back
and the repository with git. They cover activation with the bundled engine, History through the shared daemon, line
staging, discarding lines, Undo and commit on a CRLF file both through the daemon and with `amonhen.daemon.enabled`
off, one daemon shared with another client and the CLI, that every process the extension starts has `windowsHide`, and that its git processes end when the repositories
are closed. A run takes about 10 seconds once VSCode is downloaded. On Linux
without a display, use `xvfb-run -a npm run test:e2e` (as CI does). VSCode picks its own git (on Windows it looks in
Program Files before the `PATH`; elsewhere it uses the `PATH` VSCode was started with), so to run them with another git (CI's `git-minimum` job uses the supported minimum), pass it in
`AMONHEN_E2E_GIT`: the repository is made with it and VSCode's `git.path` is set to it.

Pressing F5 in VSCode opens a window with the extension loaded. Setting the log level of "Amon Hen" in Output to Trace shows the time taken by each git command.

Directories under `apps/vscode`:

| Directory | Description |
| --- | --- |
| `src/daemon/` | The engine: finding and installing it, the connection to the shared daemon, the front API client, and History, diffs and writes through it |
| `src/git/` | The git execution layer. Process spawning, the resident `cat-file`, output parsing, change detection by the modification times in `.git` |
| `src/diff/` | Line-level diffs, and applying only the selected changes |
| `src/state/` | The state management layer. Per-repository caches and updates |
| `src/history/`, `src/workingCopy/`, `src/view/` | Messages between each screen of the main view and the extension host, the History graph and building rebases |
| `src/blame/`, `src/fileHistory/`, `src/reflog/`, `src/rangeDiff/`, `src/daemonStatus/` | Messages between those pages of the main view and the extension host (Blame, File History, Reflog, Range Diff, Daemon) |
| `src/settings/` | Repository Settings: its pages and rows, the effective values from the config files, and the hooks |
| `src/sync/` | The rules of the Fetch, Pull and Push confirmations (prune, how to integrate, warnings before pushing) |
| `src/branch/` | The rules of Switch Branch (recent branches first, remote branches, a new one from a typed name) |
| `src/bundle/` | The rules of Export Archive and the bundle commands |
| `src/failure/` | Failure notices: the cause from git's output, the whole output in Details |
| `src/ui/` | The sidebar nav, the main view panel and per-screen controllers, commands |
| `src/webview/` | The main view's Webview (Working Copy, History, diff rendering) |
| `test/` | Tests run with `node --test`. The git execution layer is checked against real repositories in temporary directories |
| `e2e/` | Tests run in a real VSCode with the extension loaded (`npm run test:e2e`) |
| `scripts/` | Bundling the engines into `bin/`, the snapshot version calculation, and running `test:e2e` on a Windows desktop over ssh |
