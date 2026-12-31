# Journal

[日本語](../ja/journal/README.md)

Why things are the way they are: what was chosen, what was turned down, what was built and later taken out, and what is on hold. The other documents say how things are now.

## Adopted

- [Fisheye lanes in the graph](2026-10-15-fisheye-lanes.md) (2026-10-15)
- [gix for reading, git for writing](2026-10-15-gix-reads-git-writes.md) (2026-10-15)
- [Unix domain sockets for the shared daemon, not XPC](2026-10-16-daemon-unix-socket.md) (2026-10-16)
- [The VSCode extension talks to the shared daemon directly](2026-10-17-vscode-front-api.md) (2026-10-17)
- [WinUI 3 from Rust for the Windows app](2026-11-16-windows-winui3.md) (2026-11-16)
- [Drawing kept out of the engine](2026-11-25-drawing-helper.md) (2026-11-25)

## Not adopted

- [A render thread of its own in the GTK4 app](2026-11-14-gtk4-render-thread.md) (2026-11-14)

## Built, then taken out

- [Every worktree's changes inside Working Copy](2026-10-18-worktree-changes.md) (2026-10-18)
- [Placeholders in commit templates](2026-10-25-template-placeholders.md) (2026-10-25)
- [Menus for choosing how to pull](2026-10-31-pull-menus.md) (2026-10-31)

## On hold

- [Editing and syncing git notes](2026-10-28-git-notes.md) (2026-10-28)
- [The history of a range of lines](2026-10-30-line-history.md) (2026-10-30)
- [Bisect](2026-11-05-bisect.md) (2026-11-05)
- [PlantUML diagrams in Markdown](2026-11-24-plantuml.md) (2026-11-24)

## Writing an entry

- One decision per file, named `YYYY-MM-DD-<topic>.md` after the day it was decided. Add it to the list above.
- Say what was needed, the options, what was chosen and why, why the others were not, and what would reopen the question.
- Keep measurements with the conditions they were taken under, and link the pull requests or name the commits.
- When a reason was not recorded, say so rather than guess.
- When a decision changes, write a new entry and link the two.
