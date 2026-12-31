# TUI design notes

[日本語](ja/tui.md)

A front end that runs in a terminal: `amonhen tui`. It is for the places the apps don't reach (an SSH session, a machine without a desktop, a terminal pane beside an editor) and it keeps the same aim as the apps: nothing on screen waits for git.

Status: what is built and what is left is in [Implementation order](#implementation-order).

## Overview

- **Rust, with ratatui and crossterm.** ratatui gives the cell buffer, and crossterm the input, colors and alternate screen on Unix and Windows. Only `ratatui-core` and `ratatui-crossterm` are used, as every screen is drawn by hand.
- **Part of the engine**: `amonhen tui [<path> | ssh://host/path | daemon:<path>]`. A host that has the engine has the TUI.
- **It reaches the core only through the front API** (`amonhen-front`, [front.md](front.md)), as the CLI does. A local path is in-process, and `daemon:` and `ssh://` go through the shared daemon. History uses the same persistent cache as the apps.
- **When the daemon's connection is lost**, the bottom line says so and keeps saying it. `R` opens the same location again, as the apps' Reconnect does, and `q` quits.
- **Keyboard first.** The mouse is an addition: the wheel, clicking to select, and dragging the dividers. Their widths are kept per repository in `amonhen/tui.json`.
- **Screens, names and wording follow [ux.md](ux.md).** Where a terminal can't do what the apps do, the TUI has its own form, and the TUI column of [frontends.md](frontends.md) says so.

Not planned:

- Avatars, window backdrops and themes with images, the GitHub and AI features, and the settings pages (the apps and `amonhen run` change settings; the TUI reads them).
- Dragging branches. Merge and rebase are commands on the selection. In History, a commit can be dragged onto another to move or combine it.
- Terminals without Unicode box drawing or with fewer than 256 colors.

## Where it lives

| Piece | Place | Notes |
| --- | --- | --- |
| The TUI | `crates/tui` (`amonhen-tui`, a library) | Takes an `Arc<dyn Front>`; knows nothing about how the repository was opened. Depends on `amonhen-front`, `amonhen-layout`, `amonhen-model`, `amonhen-projection`, ratatui and crossterm (`amonhen-commands` from T4) |
| The entry | `crates/cli`, the `tui` subcommand | Opens the repository as every other subcommand does (`open_repository`) and hands the front to `amonhen_tui::run` |
| The switch | The `tui` feature of `amonhen-cli`, on by default | Cross-target checks that build with `--no-default-features` leave it out, like `syntax` |
| The graph in cells | `amonhen-projection::terminal` | The lane-to-column packing and the box-drawing grid, so `amonhen log` and the TUI draw the same graph. The CLI keeps turning the grid into ANSI text; the TUI writes it into ratatui's buffer |

The core gets no terminal code, and `amonhen-front` gets no new commands for the first stages (what the TUI needs is already there for the VSCode extension and the CLI).

## Structure

```
 crossterm events ─┐
 front.subscribe ──┼─▶ one channel ─▶ main thread: update the state ─▶ draw if dirty ─▶ terminal
 worker replies ───┘                         │
                                             └─▶ workers: front.call (blocking), cancelled when stale
```

- **One main thread** owns the state and the terminal. It blocks on one channel, and wakes for input, a worker's reply, a change notification, or a timer. The timer runs only while something animates or a search reports progress. No frame is drawn when nothing changed.
- **`Front::call` blocks**, so every call runs on a worker thread, and its reply comes back through the channel. Each kind of request has a generation, and a reply older than the current one is dropped. A running search is cancelled through `call_until`.
- **The state is plain data**: the view, the selection, the scroll position, and the caches below. Drawing is a function of it, as ratatui expects. There is no retained widget tree.

### Drawing a frame

- **A frame is written inside a synchronized update** (`CSI ? 2026`), so a terminal that supports it shows the frame whole. Only the cells that changed are sent.
- **The frame output is our own** (`canvas`), over ratatui's buffers and crossterm backend. ratatui's `Terminal` clears, rebuilds and compares every cell on every frame.
- **An event marks what it changed**: everything, or one pane (the sidebar, the main view, or the details and diff). Only the marked panes are rebuilt and compared. These mark one pane:
  - The wheel over a pane, and moving the selection in History.
  - Scrolling the details, and moving or panning in the Working Copy diff.
  - Replies that fill History rows, ancestors, a commit or syntax colors.
- **Anything else marks everything**, so no pane is left stale by an event nobody classified. The top and bottom lines are redrawn with any pane, and the key help, which lies over the panes, redraws everything.
- **A pane that scrolled is scrolled in the terminal** with a scrolling region, so only the lines that came into view are sent. With other panes beside it, the terminal must have left and right margins.

### History

- **Numbered.** `history` gives a numbered History and its row count. The number stays valid while the user scrolls, even if a refresh arrives.
- **Rows are fetched by range** (`historyRows`).
  - The TUI keeps a few screens of rows each way, and asks for more before the edge is reached, so a scroll step draws from memory.
  - Rows not there yet, after a jump to the far end, stay blank. One request is in flight at a time.
- **One terminal line per commit, always.** A row is found by subtraction, and scrolling never has to measure rows.
- **Curves are on a commit's own line**, where `amonhen log` has a connector line between commits.
  - A curve leaving a commit turns on that commit's line, and one arriving at a parent on the parent's.
  - One straight to the next row turns on the parent's line for a first parent, and on the child's for a merge.
  - A line crossing other lanes shows as `┼`.
- **The graph column** takes what it needs, up to a third of the width by default. Lanes that only pass through are packed into one thin column, as in `amonhen log`.
- **Ref labels** come from `refs`, joined to rows by commit ID.
- **The selected commit's ancestors** are emphasized with `historyLineage`, dimming the rest. It answers for the whole History, a bit per row (185 KB on linux), where the apps compute only as far as they draw. One request is in flight at a time. The cost over SSH is not measured.
- **Search** uses the History search syntax with `historySearch`, on a worker of its own. Matches show as they come (`historySearchPartial`), and a reload of History searches again.

### Diffs

- **`commitDiff` and `workingDiff`** return line records and a text table. The TUI keeps the reply and draws the visible lines from it, without building a string per line.
- **Changed words** use the `highlights` section. **Syntax colors** are asked for after the diff is shown (`diffSyntax`), and painted when they arrive. Positions in both are UTF-16 units within the line.
- **The details load on their own worker**, so a large commit doesn't hold up scrolling. One request is in flight. If the selection has moved on when it returns, it is dropped and the selected commit is asked for.
- **Long lines** are cut at the pane's edge, and the diff pans sideways or wraps. Tabs advance to multiples of 8, as `git diff` shows them.
- **Colors follow the terminal**, not the theme chosen in the apps, which is the apps' own setting. A terminal already has a palette its user picked.
  - Syntax kinds and the `+` `-` signs use its 16 colors.
  - Added and removed lines and changed words have fixed 256-color tints, a dark or a light set chosen from `COLORFGBG` (dark when the terminal doesn't say).
- **Unified view only.** Side by side needs about 160 columns and comes later.

### Changes

`front.subscribe` delivers what changed: refs, index, working tree or config.

- **Bits arriving close together are merged**, and only what they name is reloaded: `status` for index and working tree, `refs` and `history` for refs.
- **History is reloaded in place**, and the same commit is selected again (`historyRowOf`). Its rows are blank until they arrive.
- **After the TUI's own staging**, it reloads the status without waiting for the notification.

## Screen

```
 amonhen-standalone  main ↑2 ↓0                                   ⟳ Fetching origin…
┌ Workspace ─┬ History ───────────────────────────────┬ a1b2c3d4 ──────────────────────┐
│ Changes  5 │ ● ─╮  (HEAD → main) Fix the graph  Ann │ Fix the graph                  │
│ History    │ │  ●  Add a test               Bob  2d │ Ann <ann@example.com>  2d ago  │
│ Stashes  2 │ ●─╯  Merge branch 'topic'      Ann  3d │                                │
│ Branches   │ ●    Bump the version          Ann  5d │ M src/graph.rs         +12 -3  │
│  ★ main    │ ┆                                      │ A tests/graph.rs       +40     │
│    topic   │                                        ├────────────────────────────────┤
│ Remotes    │                                        │ @@ -10,7 +10,9 @@ fn layout()   │
│ Tags       │                                        │ -    let lane = 0;             │
│            │                                        │ +    let lane = trunk();       │
└────────────┴────────────────────────────────────────┴────────────────────────────────┘
 Rebase 3/7 · 2 conflicts   c continue  s skip  a abort                    ? help  : commands
```

- **The columns depend on the width.**
  - From about 142 columns: the sidebar, the main view and the details. The main view takes two fifths, 60 columns at least.
  - From 100: the sidebar (26 columns) and the main view. The details open in place of the main view, with Enter or Space, and Esc comes back.
  - Below 100: one at a time. `0` opens the sidebar.
- **The sidebar** has the apps' sections and the filter field. The Workspace rows switch the main view, with the stashes as a group that Enter folds. Then come Tags, Branches, Remotes, Worktrees, Subtrees and Submodules.
- **The top line** is the repository, the current branch with ahead and behind, and what is running. [shallow] or [partial] after the branch marks such a clone. Without the sidebar, it lists the main views with their keys and the number of changed files.
- **The bottom line** is a merge, rebase or cherry-pick in progress with its actions, and otherwise hints for the focused pane.
- **Working Copy** is the apps' single list, with the message field above it and the diff on the right.
  - A check per file: `[x]` staged, `[-]` partly, `[ ]` not. At the right, the lines added and removed since HEAD, read in the background (`workingStats`).
  - The row under the mouse pointer shows ↶ at its right edge, which discards that file's changes after asking.
  - In a sparse checkout, a note above it says how many folders are checked out.
- **Confirmations and names** are asked on the bottom line, and the before and after drawing is a box over the view. Sheets with the apps' fields and wording are still to come (T5). Destructive operations ask first, and say whether Undo can bring it back.

## Keys

`?` lists the keys of the focused pane. The choices kept per repository are in `<common dir>/amonhen/tui.json` (`tuiState`): the order, the row items, the panes' widths, and where signatures are checked. The apps keep these in their own settings.

### Everywhere

| Key | What it does |
| --- | --- |
| arrows, `j` `k`, `g` `G`, PageUp, PageDown, `Ctrl-d` `Ctrl-u` | Move |
| `Tab`, `Shift-Tab` | Go round the panes |
| `1` `2` `3` | Changes, History, Reflog |
| `0`, or `h` and ← from a list | The sidebar. Enter or Space opens a row: a branch or tag selects its commit in History |
| `/`, then `n` `N` | Search in History, or filter in the sidebar and the Working Copy list. Next and previous match |
| `:` | The command list: every shared operation the TUI has, filtered as you type, with its key |
| `f` `p` `P` `b` `s` `u` | Fetch, pull, push, branch, stash, undo |
| `m` `r` on a ref in the sidebar | Merge it, rebase onto it |
| `Alt-z` | Wrap the long lines of every diff, for this run |
| `Ctrl-r` | Read the working copy, refs and History again (Refresh) |
| `Ctrl-l` | Clear the terminal and write the screen again, for when something else wrote over it |
| `!` | All of a hook's output or of a failure, with the git command, when the bottom line says `! shows all` |

### History

| Key | What it does |
| --- | --- |
| `@`, `]`, `[` | HEAD, the first parent, the nearest child |
| `&` | Only the matching commits, then all of them again. Esc shows all too |
| `o` | Date order or topological order, kept per repository |
| `I`, then `r` `a` `d` `i` `s` | Show or hide a row's items: labels, author, date, commit ID (hidden at first), signature. Kept per repository |
| `z` | Fold merged branches: only the first parents, with the number of commits each merge brought in |
| `Z` | On a merge, open or close what it brought in |
| `a` | All Files at the selected commit, over the screen |
| `m`, Shift-↑↓, Ctrl- or Alt-click | Mark commits. Esc clears the marks |
| `Y` | Copy the ID, or the marked ones, with OSC 52 (tmux needs `set-clipboard`) |
| `+` | In a shallow clone, fetch more history. In a partial clone, `+` then `c` fetches all contents (git 2.36) |

- **Folding** is kept in `<git dir>/amonhen/fold.json`, the same as the apps'.
- **All Files** has the tree on the left, with folders read as they are opened and changed files marked. The file's contents are on the right, with the commit's changes marked (`treeFile`). Tab moves between them, and Esc closes it.
- **A shallow clone** has a line below the last row that says older history isn't fetched, and ┄ before the subject of a boundary commit. `+` offers 100, 1,000 or 10,000 commits, a date (`d`), or all.
- **With commits marked**, the details show their `commitDiff`, which the core reads as a range, a pair or scattered commits. Above it are the counts, how the diff is taken, and the marked commits.
  - With two: `x` swaps the direction, and `.` diffs from where they diverged.
  - `y` cherry-picks them oldest first, and `v` reverts them newest first, after the before-and-after drawing. Each is one command, so a stop at conflicts goes on with Continue and Skip.
  - `E` opens edit mode with the newer ones combined into the oldest, when they follow each other on the first-parent line.
  - Save as Patch in the command list saves them oldest first.
  - Keys that work on one commit say to clear the marks first. A reload of History marks the same commits again.
- **Shift-click** (Option-click in iTerm2) is left to the terminal, for selecting text.

### The details

| Key | What it does |
| --- | --- |
| `[` `]` | The previous and next file |
| `o`, or a click on a header | Fold or open the file in view |
| `t`, `z` | The changed files as a tree or a list. Fold or open the top folders |
| `w` | The whitespace ignored: at line ends, its amount, all, none |
| `+`, `F` | 20 more lines of context, or the whole file |
| `h` `l`, ← → | Pan the diff |
| `S` | On an SSH host, check signatures with this machine's keys (the default) or the host's. Kept per repository |
| Esc | Back to History |

The header of the file in view stays at the top. Generated files and those with over 1,000 changed lines are folded at first, as in the apps.

### Working Copy

In the list:

| Key | What it does |
| --- | --- |
| Space | Stage or unstage the file, or everything under a folder |
| `+` | Stage every file with unstaged changes, except conflicted ones |
| `d` | Discard the file's changes |
| `v` | Paths, a folder tree, or file names first |
| `i`, then `p` or `e` | On an untracked file, add its path or its extension to the top `.gitignore` |
| `W` | In a sparse checkout, choose the folders (git 2.25). Tab completes one, and an empty line checks out all |
| `c` | Go into the message field |
| `a` | Amend on and off. An empty field gets the last commit's message |
| `F`, `R`, `I` | Fill the message (below) |

In the diff, a line is selected. `[` `]` go to the hunk headers. Space stages or unstages the line and `d` discards it, and on a header both act on the whole hunk. Discarding asks first on the bottom line, where `y` goes on and any other key cancels, and says that Undo brings it back.

### The commit message

- **In the field**, every plain key is text. Esc or Tab comes back. `Ctrl-s` commits, from the list too, as a terminal can't tell Ctrl-Enter from Enter. Alt-Enter does too, where the terminal sends it.
- **Its length** is in the heading. What goes past 50 characters in the summary or 72 in a body line is yellow.
- **`F`** lists the current branch's recent subjects, and Enter puts `fixup! <subject>` in. Tab switches to `squash! <subject>`, which keeps the body. Subjects already `fixup!` or `squash!` aren't offered.
- **`R`** lists recent commits' messages. In the field, Alt-↑ and Alt-↓ recall them one by one, and going back past the newest restores what was written.
- **`I`** is the apps' Insert ▾:
  - A Conventional Commits type, which replaces the one at the start.
  - Co-authored-by for recent authors, and Signed-off-by. They go at the end of the body, never twice.
- **A draft** is kept in `<git dir>/amonhen/commit-draft` when focus leaves the field and when the TUI ends. A commit removes it. Being in the repository, it works on SSH hosts too.
- **With no draft**, the field starts with `commit.template`, without its `#` lines. The repository's own is read through the core, on SSH hosts too, and another file only on this machine. The apps' shared templates aren't used.
- **A commit that can't be made** says why on the bottom line: no message, or nothing staged.

### In the code

- The command table's shortcuts are for windowed apps (`Primary+Shift+B`), and mostly can't be typed in a terminal. So it has a column for the TUI's keys, as it has one for GTK.
- The kitty keyboard protocol isn't used yet. It will be turned on when the terminal answers for it, and nothing will depend on it.

## What a terminal makes different

- **Passwords and passphrases.** git and ssh run without the terminal, as the TUI owns it.
  - The TUI sets `AMONHEN_ASKPASS` to a small script that runs `amonhen tui --askpass`. That connects to the running TUI's socket, which asks on the bottom line and sends the answer back.
  - The socket's path is in the script, as the daemon passes on `AMONHEN_ASKPASS` but no other `AMONHEN_*`. So it also works when the shared daemon runs git.
  - On Windows this is left to git's credential helpers, ssh-agent and pinentry. When git or ssh stops for lack of an answer, the failure says so.
- **The commit message in an editor.** `Ctrl-e` leaves the alternate screen, runs git's editor (`GIT_EDITOR`, `core.editor`, `VISUAL`, `EDITOR`) and comes back.
- **The mouse.** Capturing it stops the terminal's own text selection. It is on by default, with a key and a setting to turn it off. To select text while it is on:
  - Hold Shift in most terminals, and Option in iTerm2.
  - VSCode on macOS uses Option, only when `terminal.integrated.macOptionClickForcesSelection` is on.
  - Terminal.app turns the capture off with ⌘R.
- **Conflicts.** The TUI lists them, shows each file's (`conflict`), and offers the apps' choices per conflict and per file (`resolveConflict`, `takeSide`). `e` opens the file in the editor. The three-pane editor is not planned.
- **The before and after drawings** of the sheets use the same graph cells, without animation.
- **Suspending** (`Ctrl-z`) and resizing restore and redraw the screen. A panic restores the terminal before printing.
- **In the command list only**: Rebuild History discards the History cache and builds it again. Verify Signatures Again forgets the results, after adding a key or changing its trust elsewhere.

## Speed

The targets of [design.md](design.md) apply up to the point the TUI controls: the bytes handed to the terminal. What the terminal emulator does after that is outside the TUI's reach and is not measured.

| Item | Target |
| --- | --- |
| From a key event to the frame's bytes flushed, History scrolling by a line | Within 8.3 ms, with room: under 1 ms on a local repository at 200 × 60 |
| The same over `ssh://` and `daemon:` | The same, when the rows are in the window; never blocked on a reply |
| Bytes per scroll step | Measured and kept from growing (it is what an SSH session carries) |
| Launch to the first screen of History | A few ms more than `amonhen log` (same persistent cache) |

How to measure:

- **`amonhen tui --measure-scroll`** scrolls History through the real event path, with the output going to a counter. It prints the time and bytes per frame, and the CPU time of the slowest one, and checks its last screen against one drawn whole. `--keys` are pressed first, to select the commit. The others press keys the same way:
  - `--measure-move` moves the selection with `j`.
  - `--measure-diff` scrolls the selected commit's diff.
  - `--measure-changes` moves through the selected file's diff in the Working Copy.
  - `--measure-diff-pan` and `--measure-changes-pan` pan those two with `l`.
- **`amonhen tui --snapshot <file>`** draws through the same frame output as the real screen, a frame after each key, and writes the last one as text.
  - It fails if that screen differs from one drawn whole, so every screen test also checks that no pane was left stale. CI needs no terminal.
  - `--size <cols>x<rows>` sets the size. `--keys <keys>` reaches another screen first: one key per character, where a newline is Enter, a tab is Tab, and other control characters are Ctrl with the letter.
- **`cargo bench -p amonhen-tui --bench frames`** takes the same steps without waiting between frames, on a repository of 5,000 commits with a 3,000-line diff at 200 × 60.
- **Compare only runs made at the same time.**

What was measured is in [TUI measurements](tui-measurements.md). In short, at 200 × 60 on this repository:

- A scroll step takes 0.3 to 0.6 ms in the median, under the 1 ms target. The slowest frames are the thread being descheduled.
- What led there: rebuilding only the panes that changed, and keeping the rows and lines that only moved.
- Terminal scroll regions cut the bytes, not the time: a diff's step from about 9,000 to 250 at 80 × 60.
- Left and right margins, for a pane with others beside it, are not yet checked in a terminal that has them.

## Distribution

- The TUI ships inside the engine for every target the engine is built for. crossterm talks to the Windows console directly, so the Windows engines get it too.
- It adds about 0.77 MB to the engine (40.28 MB to 41.05 MB for the darwin-aarch64 release build, 1.9%; 0.36 MB when only History was built), so every engine carries it, the ones copied to SSH hosts included.
- No terminfo and no C library are needed, so the static musl engines stay static.

## Implementation order

One line per step. What each step built was recorded here until 2026-12-31 and is in [that version of this page](https://github.com/fukusaka/amonhen/blob/ba7dd70c86f98840d6228edc52cbe2388238e9e2/docs/tui.md#implementation-order). The reasons behind choices are in [the journal](journal/README.md).

- [x] T1. `crates/tui`, the event loop, `amonhen tui`, History with scrolling, `--snapshot` and `--measure-scroll`
- [ ] T1b. Faster frames: our own frame output with terminal scroll regions, the slowest frames, criterion benches
  - Run the left and right margins (`DECSLRM`) in a terminal that has them and measure it.
- [x] T2. Commit details and the diff (file list, unified diff, changed words, syntax colors), the narrow layouts
- [x] T3. Working Copy: the list, staging by file, hunk and line, discard, the message, commit and amend
- [x] T4. The sidebar (Branches, Remotes, Tags, the filter), History by ref, search, ancestor emphasis, commands and help
- [ ] T5. Operations with their sheets, askpass, what is running, mouse capture, suspend (`Ctrl-z`)
  - Ask confirmations and the branch name in sheets instead of on the bottom line.
  - Support the kitty keyboard protocol.
  - Try askpass with a real fetch or push, and through the shared daemon.
  - Check stopping with `Ctrl-z` and `fg` in a job-control shell.
- [x] T6. Conflicts, Stashes, Reflog, Worktrees, History's edit mode as commands, the before and after drawings
- [x] T7. The TUI column of frontends.md, usage.md, the CHANGELOG entry

## Decisions

Settled on 2026-11-17:

1. The TUI is part of the engine, `amonhen tui`, not a separate program.
2. `amonhen` with no arguments never starts the TUI; it keeps opening the app.
3. Mouse capture is on by default, with a key and a setting to turn it off.
4. The commit message is a field in the TUI, with git's editor on a key.

Open:

5. How far the first release goes: through T3 (read and commit), or through T5 (the everyday operations).
