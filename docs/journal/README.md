# Journal

[日本語](../ja/journal/README.md)

Why things are the way they are: what was chosen, what was turned down, what was built and later taken out, and what is on hold. The other documents say how things are now.

## Adopted

- [A Rust core with a native UI on each OS](2026-10-15-native-ui-rust-core.md) (2026-10-15)
- [Fisheye lanes in the graph](2026-10-15-fisheye-lanes.md) (2026-10-15)
- [gix for reading, git for writing](2026-10-15-gix-reads-git-writes.md) (2026-10-15)
- [Unix domain sockets for the shared daemon, not XPC](2026-10-16-daemon-unix-socket.md) (2026-10-16)
- [The VSCode extension talks to the shared daemon directly](2026-10-17-vscode-front-api.md) (2026-10-17)
- [File History without `git log --follow`](2026-10-23-file-history-without-follow.md) (2026-10-23)
- [VSCode's confirmations in a sheet over the main view](2026-11-11-vscode-confirm-sheet.md) (2026-11-11)
- [A History cache that writes only what changed](2026-11-12-history-cache-append.md) (2026-11-12)
- [History drawn on one render thread](2026-11-12-history-render-thread.md) (2026-11-12)
- [WinUI 3 from Rust for the Windows app](2026-11-16-windows-winui3.md) (2026-11-16)
- [Diagrams and math drawn without WebKit or JavaScript](2026-11-23-diagrams-without-webkit.md) (2026-11-23)
- [Drawing kept out of the engine](2026-11-25-drawing-helper.md) (2026-11-25)
- [A partial clone fetches contents only when asked](2026-11-27-partial-clone-ask.md) (2026-11-27)
- [A paired iPhone or iPad can start only the engine](2026-12-24-pairing-limits.md) (2026-12-24)
- [Engines matched by what they can do](2026-12-31-feature-matched-engines.md) (2026-12-31)
- [A repository's own programs are held until allowed](2026-12-31-hold-repository-programs.md) (2026-12-31)

## Not adopted

- [A render thread of its own in the GTK4 app](2026-11-14-gtk4-render-thread.md) (2026-11-14)

## Built, then taken out

- [Every worktree's changes inside Working Copy](2026-10-18-worktree-changes.md) (2026-10-18)
- [Placeholders in commit templates](2026-10-25-template-placeholders.md) (2026-10-25)
- [Menus for choosing how to pull](2026-10-31-pull-menus.md) (2026-10-31)
- [A panel of its own for AI answers](2026-12-03-ai-panel.md) (2026-12-03)
- [Conflict markers and Accept buttons in the merge editor](2026-12-04-merge-editor-markers.md) (2026-12-04)
- [Opening a Mac's SSH hosts through the Mac](2026-12-25-ssh-relay-through-mac.md) (2026-12-25)

## On hold

- [Editing and syncing git notes](2026-10-28-git-notes.md) (2026-10-28)
- [The history of a range of lines](2026-10-30-line-history.md) (2026-10-30)
- [Bisect](2026-11-05-bisect.md) (2026-11-05)
- [One screen for a file: diff, whole file, tree and search](2026-11-05-one-content-view.md) (2026-11-05)
- [PlantUML diagrams in Markdown](2026-11-24-plantuml.md) (2026-11-24)

## Writing an entry

- One decision per file, named `YYYY-MM-DD-<topic>.md` after the day it was decided. Add it to the list above.
- Say what was needed, the options, what was chosen and why, why the others were not, and what would reopen the question.
- Keep measurements with the conditions they were taken under, and link the pull requests or name the commits.
- When a reason was not recorded, say so rather than guess.
- When a decision changes, write a new entry and link the two.
