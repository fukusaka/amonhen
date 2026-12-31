# Development

[日本語](ja/development.md)

Building, testing, and launch options for checking. For the design see [design.md](design.md), and for working rules see [AGENTS.md](../AGENTS.md). Setting up and driving a real Windows machine is in [windows.md](windows.md).

## Build and test

```sh
cargo test --workspace
cargo clippy --workspace --all-targets -- -D warnings
scripts/build-core.sh && (cd apps/macos && swift test)
scripts/build-engine.sh          # engines into dist/engine and the VSCode drawing helper into dist/render (macOS, Linux; the Linux engines need zig, or musl-tools on Linux)
scripts/build-app.sh snapshot   # build the .app and zip into dist/ (compile-app.sh, Linux engines, package-app.sh)
scripts/check-engine.sh dist/engine/amonhen-darwin-aarch64   # run a built engine and its drawing helper in dist/render once (version, reads this repository, draws)
scripts/third-party-notices.sh   # dist/THIRD-PARTY-NOTICES.md (cargo install --locked cargo-about --features cli)
cargo deny check licenses advisories   # dependencies use only the licenses allowed in deny.toml and have no known vulnerabilities (cargo install --locked cargo-deny)
cargo build -p amonhen-cli && cargo build -p amonhen-render && (cd apps/vscode && npm ci && npm test)   # VSCode extension
(cd apps/vscode && npm run test:e2e)   # VSCode extension in a real VSCode (after the line above)
(cd apps/gtk4 && cargo clippy --all-targets -- -D warnings && cargo run --release -- <repo>)   # GTK4 app (needs GTK 4.14 or later and libadwaita: libgtk-4-dev libadwaita-1-dev, or brew install gtk4 libadwaita pkgconf)
scripts/package-gtk4.sh          # GTK4 app into dist/amonhen-gtk-<version>-linux-<arch>.tar.gz, .deb and .rpm (on Linux, needs dpkg-dev and rpm; includes dist/engine's Linux engines if built)
```

After changing a workflow in `.github/workflows` (or an action in `.github/actions`), check it with [actionlint](https://github.com/rhysd/actionlint) and [zizmor](https://docs.zizmor.sh) (`brew install actionlint zizmor`):

```sh
actionlint && zizmor --persona=pedantic .
```

A development build (the app run from `apps/macos/.build`, or `target/*/amonhen`) looks for the engines only inside its own checkout: `dist/engine` for the engines to send to SSH hosts, and `target/release/amonhen` for the shared daemon. In a worktree, build them there. It never picks up the main checkout's, which may be another build.

## Launch options for checking

### macOS

`AmonHen <repo>` takes these. `--snapshot out.png` writes the screen to a PNG and exits.

| Option | What it does |
| --- | --- |
| `--select-first`, `--select-row N` | Select that row of History. They also work without `--snapshot` |
| `--working-copy` | Show the Working Copy |
| `--find TEXT`, `--search TEXT` | Find in the diff, or search History |
| `--merge-editor PATH` | Open that file in the merge editor |
| `--blame PATH`, `--file-history PATH` | Open that tab |
| `--app-settings` | Capture the Settings window. `--app-settings-tab NAME` picks the tab, named in English, and `--settings-page NAME` a page of Git or SSH Hosts |
| `--snapshot-after SECONDS` | Wait that long first, for example for an SSH host to connect |
| `--measure-scroll [--scroll-rows N]` | Scroll History for 600 frames, and show the speed and a per-stage breakdown |
| `--measure-select N` | Select N commits, and show the time per stage until the details appear |
| `--log-scroll` | Record trackpad scroll deceleration |
| `--show-latency` | Show the time from input to display below the title |

**The README's screenshot** is the real window, as `--snapshot` leaves the toolbar blank.

1. Set the window size in the debug build's defaults domain, with `NSWindow Frame Repository <path>`. The README uses 1200×720: `"1300 500 1200 720 0 0 <screen width> <screen height> "`.
2. To hide avatars, set `defaults write AmonHen showAvatars -bool NO`, and delete it afterwards.
3. Launch the debug build on a repository with `--select-row N`.
4. Capture the window with `screencapture -o -l<window id>`.

### GTK4

`amonhen-gtk <repo> --snapshot out.png` writes the window to a PNG once the visible rows are read, and exits. On macOS, set `GSK_RENDERER=cairo` if it comes out blank. The flags below set up what the snapshot shows.

**History**

| Flag | What it does |
| --- | --- |
| `--scroll-to N`, `--select-rows N,N,...` | Scroll to or select those rows |
| `--select-ref NAME`, `--select-refs NAME,NAME,...` | Show the History of those refs |
| `--find-message TEXT`, `--find-diff TEXT` | Find in the details, or in the diff |
| `--find-markdown TEXT` | Find in the first formatted Markdown shown in All Files |
| `--search QUERY [--only-matching]` | Search History |
| `--menu-ref NAME`, `--menu-row N` | Open that ref's or row's right-click menu. `--menu-item TITLE` picks an item instead, with ` > ` joining submenu titles |
| `--open-menu repository\|primary\|history-display\|repository-name` | Open that menu. With `repository-name`, `AMONHEN_CHOOSE_REPOSITORY=NAME` opens the row with that display name |
| `--ci-row N` | Click that row's CI mark once the CI status is read |
| `--drop-commit FROM:TO` | Drag that commit above row TO, onto it (`@N`) or out of the list (`out`) |
| `--diff-file-menu N`, `--signature-popover` | Act on the shown commit's file or signature |
| `--edit-commits ID` | Open the edit mode, with `--edit-range N`, `--edit-plan pick,squash,drop,...`, `--edit-move FROM:ABOVE` and `--edit-apply` |

**Sidebar**

| Flag | What it does |
| --- | --- |
| `--sidebar-menu SPEC` | Open the menu of a ref, remote, group, worktree or `pr/<number>`. `a,b` is a multi-selection. It works with `--menu-item` |
| `--sidebar-mark SPEC` | Open that row's mark popover. `signature:TAG` is a tag's signature |
| `--filter-sidebar WORDS` | Filter the sidebar |
| `--conflicts` | Choose the Conflicts row |

**Pages and tabs**

| Flag | What it does |
| --- | --- |
| `--working-copy` | With `--select-path PATH` and `--layout list\|tree\|flat`. `--toggle-row N` clicks that diff line's mark once |
| `--keys list:space,diff:j,...` | Press those keys one at a time: `list:space`, `list:delete`, `diff:space`, `diff:j`, `diff:k`, `diff:alt+j`, `diff:alt+k`, `commit` |
| `--stashes` | With `--stash-button apply\|pop\|drop\|branch` |
| `--reflog` | Show the Reflog |
| `--range-diff[=RANGES]` | With `--select-pair N` and `--menu-pair N` |
| `--repository-settings PAGE` | Show that page |
| `--edit-worktree PATH` | Make that worktree the one the window writes to |
| `--tab LOCATION` | Add a background tab to the first window. It can be repeated, and the other flags act on the first tab |
| `--blame PATH`, `--file-history PATH` | Open that tab next to the repository's |
| `--connecting` | Capture the Connecting page after 1.5 s, with a slow `AMONHEN_SSH` |

**Windows and sheets**

| Flag | What it does |
| --- | --- |
| `--activity operations\|history\|performance\|events\|daemon` | Open Activity on that page |
| `--settings general\|git[/PAGE]\|ssh-hosts[/HOST/PAGE]\|accounts\|appearance\|diff-merge\|ai\|performance` | Open Settings on that page |
| `--merge-editor PATH` | With `--accept ours\|theirs\|both\|base` |
| `--apply-patch PATH,...` | Open the patch sheet |
| `--repositories` | With `--menu-row N` and `--menu-item TITLE` |
| `--quick-open QUERY` | Open Quick Open |
| `AMONHEN_PICKER_SNAPSHOT=PNG` | Capture a path picker sheet 1.5 s after it opens, and cancel it. With `AMONHEN_PICKER_CHOOSE` set, choose instead |
| `AMONHEN_SCAN_ADD` | Press + once under an SSH host's folders to scan, with `--settings ssh-hosts/HOST/connection` |

**Running things**

| Flag | What it does |
| --- | --- |
| `--perform JSON` | Run one core command the way the menus run it |
| `--action ID,...` | Run commands from the commands table, 700 ms apart |
| `--print-file-menu PATH` | Print a Working Copy file's menu |
| `--print-menus` | Print the Repository menu and the main menu (≡), one item per line, and exit without a window |
| `--switch-query TEXT [--switch-enter]` | With `--action switch-branch`: fill the branch switcher, and choose the selected row |
| `--busy` | Spin Activity as if an operation ran |
| `--ai translate,explain,hunk,working-hunk,suggest,use,resolve,explain-conflict` | Press those AI buttons once they can be pressed. `--ai-allow` skips the per-repository question. The `assistantPath.<cli>` key in `gtk.ini` points at a CLI, such as a fake one for tests |
| `AMONHEN_SETTINGS_SCRIPT` | Run steps on a settings page (`--settings git/PAGE`, `--repository-settings`, an SSH host's page): `switch:NAME=on\|off`, `git=PATH`, `revert:git` and the others in `reposettings.rs` |
| `AMONHEN_DAEMON=PATH` | Run that engine as the shared daemon, instead of the bundled or installed one |

**Measuring**

| Flag | What it does |
| --- | --- |
| `--measure-scroll [--scroll-rows N]` | Scroll History 40 (or N) rows per frame for 600 frames. It shows the main thread's time per frame, the History snapshot's time, dropped frames, and the time from a frame's start to its presentation. `GSK_RENDERER=cairo\|gl\|vulkan` picks the renderer |
| `--measure-select N` | Select N History rows one after another, and print p50 and p95 per stage until the diff is shown |
| `AMONHEN_HANG_LOG=DIR` | Whenever the main loop doesn't answer for 0.15 s, write a stack to `DIR/hang-<time>.txt` and a line to `DIR/hangs.log` (`sample` on macOS, `gdb` elsewhere) |

## VSCode extension

The design is in [vscode.md](vscode.md).

### Building it

Build the engine and the drawing helper at the repository root. The tests find them there. The two are separate runs, so that the helper's diagram and math features stay out of the engine.

```sh
cargo build -p amonhen-cli
cargo build -p amonhen-render
```

Then the extension:

```sh
cd apps/vscode
npm install
npm run build      # generate dist/extension.js
npm run typecheck
npm test
npm run test:e2e   # in a real VSCode (downloads VSCode 1.120.0 into .vscode-test/)
```

- **To bundle the engines and helpers into `bin/`**, run `scripts/build-engine.sh` and `scripts/third-party-notices.sh` at the root, then `scripts/bundle-engine.sh` in `apps/vscode`. It also copies the licenses and `dist/THIRD-PARTY-NOTICES.md` into the extension's folder.
- **To try it**, press F5 in VSCode. It opens a window with the extension loaded.
- **To see the time each git command takes**, set the log level of "Amon Hen" in Output to Trace.

### Tests in a real VSCode

`npm run test:e2e` (`e2e/run.mjs`) takes about 10 seconds once VSCode is downloaded. On Linux without a display, use `xvfb-run -a npm run test:e2e`, as CI does.

- **What it sets up**: it builds the extension and lays it out like the `.vsix` in a temporary directory, with the engine built at the root in `bin/`. A repository is cloned there with `core.autocrlf=true`, so its files are CRLF. VSCode opens it with the extension (`@vscode/test-cli`, settings in `.vscode-test.mjs`).
- **A daemon or app already running is left alone**: the engine's data directory, the shared daemon's socket and cache, and `HOME` point into the temporary directory.
- **How the tests work** (`e2e/*.test.ts`, mocha): they run in the extension host. They hand it the messages the main view's Webview would send (`activate` returns the panel), and check the messages sent back, and the repository with git.

What they cover, among others:

- activation with the bundled engine, and History through the shared daemon
- line staging, discarding lines, Undo and commit on a CRLF file, both through the daemon and with `amonhen.daemon.enabled` off
- one daemon shared with another client and the CLI
- that every process the extension starts has `windowsHide`, and that its git processes end when the repositories are closed

**To run them with another git**, pass it in `AMONHEN_E2E_GIT`. The repository is made with it, and VSCode's `git.path` is set to it. CI's `git-minimum` job runs the supported minimum this way. Without it VSCode picks its own git: on Windows it looks in Program Files before the `PATH`, and elsewhere it uses the `PATH` it was started with.

### Directories

Under `apps/vscode`:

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
