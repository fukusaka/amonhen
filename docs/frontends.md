# Front-end features

[日本語](ja/frontends.md)

Which user-visible features each front end has. [ux.md](ux.md) describes the features, mostly as the macOS app has them, and the chapters here follow it.

- **macOS**: `apps/macos`
- **GTK4**: `apps/gtk4`, for Linux and the BSDs
- **Windows**: `apps/windows`, WinUI 3, not released yet
- **VSCode**: the extension, `apps/vscode`
- **CLI**: `crates/cli`
- **TUI**: the terminal front end, `amonhen tui`, `crates/tui`
- **iOS**: `apps/ios`, a prototype

**On this page**: [What is missing](#what-is-missing), [How each front end differs](#how-each-front-end-differs), then a table per chapter.

## Reading the tables

- ✓ there, possibly in that front end's own form.
- △ partly there. The note under the table says what is missing.
- — not there.
- n/a doesn't apply, or is left to the platform on purpose, such as VSCode's own settings and keybindings.

In the CLI column, △ means the CLI reaches it only as JSON, with `amonhen run '{"op":…}'`, unless a note says otherwise.

The notes list only what a front end can't do or does in another way than the macOS app. Where a control is, or how it looks, is not noted.

## Changing this page

- Change it together with the feature, in both languages.
- Then run `scripts/frontend-gaps.py`, which writes "What is missing" from the tables. With `--check` it only reports what is out of date.
- For the Windows and iOS apps, a form that differs from the macOS app is △, unless the platform rules out the macOS form.
- Menu commands are not listed: every front end takes them from `crates/commands`. `PENDING` in `apps/gtk4/src/appmenu.rs` names the ones GTK4 lacks (now `show-assistant`).

## What is missing

Written from the tables below. △ is partly there.

<!-- gaps: written by scripts/frontend-gaps.py -->

**No app has these yet**

- [2. Bookmarks (the repository list)](#2-bookmarks-the-repository-list): Init a new repository
- [3. Settings](#3-settings)
  - General: reopen at launch, tab or window by default
  - General: terminal and diff tool
  - Appearance: fonts, graph colors
  - Diff & Merge: unified/split, whitespace, context, wrap, tab width
  - △ Undo / Redo of settings changes
- [6. Working Copy](#6-working-copy): △ Diff options
- [History](#history): Go to Ref
- [Blame / File History](#blame--file-history): Line history
- [8. Merge editor](#8-merge-editor): Open in an external merge tool
- [9. AI](#9-ai): Resolve every file with AI

**macOS** (besides the above)

- [2. Bookmarks (the repository list)](#2-bookmarks-the-repository-list): △ Folders to scan on this machine / △ Manual groups; rows dragged onto Favorites or a group

**GTK4** (besides the above)

- [2. Bookmarks (the repository list)](#2-bookmarks-the-repository-list): △ Folders to scan on this machine / △ Manual groups; rows dragged onto Favorites or a group
- [4. Repository settings](#4-repository-settings): Programs a repository sets, held until allowed
- [7. History's right column](#7-historys-right-column): Table of contents of formatted Markdown
- [8. Merge editor](#8-merge-editor): Sides taken with round buttons or by dragging, without markers
- [9. AI](#9-ai)
  - AI conversations beside the main view
  - New AI conversations with free questions about the repository
  - AI reads the repository's files
  - Attach the selected commit, changes or files to an AI question
  - AI conversations kept per repository after quitting
- [12. GitHub](#12-github): △ Create Pull Request

**Windows** (besides the above)

- [2. Bookmarks (the repository list)](#2-bookmarks-the-repository-list): △ Folders to scan on this machine
- [3. Settings](#3-settings): AI: backend, CLI location and version, model, language, per-repository permission / AI prompts per purpose
- [4. Repository settings](#4-repository-settings): Programs a repository sets, held until allowed
- [7. History's right column](#7-historys-right-column): Table of contents of formatted Markdown
- [8. Merge editor](#8-merge-editor): Sides taken with round buttons or by dragging, without markers
- [9. AI](#9-ai): everything
- [11. Menus](#11-menus): Keyboard shortcuts window
- [12. GitHub](#12-github): △ Create Pull Request

**VSCode** (besides the above)

- [Overall layout](#overall-layout): △ Pull Requests and Worktrees shown only when not empty
- [Sidebar](#sidebar): Pull Requests group
- [3. Settings](#3-settings)
  - Git: machine-wide pages
  - Git > Commits: shared message template library
  - Accounts: GitHub
  - AI: backend, CLI location and version, model, language, per-repository permission
  - AI prompts per purpose
  - Performance: persistent cache location, size, clearing
- [4. Repository settings](#4-repository-settings): △ Commits: message template
- [6. Working Copy](#6-working-copy): `#issue` completion
- [History](#history): Avatars / CI status per commit with a checks popover
- [7. History's right column](#7-historys-right-column): △ All Files previews / Table of contents of formatted Markdown
- [9. AI](#9-ai): everything
- [10. Activity](#10-activity): △ Operations / △ History / History cache writes
- [12. GitHub](#12-github): everything
- [13. Language](#13-language): English UI with a Japanese translation
- [14. Worktrees](#14-worktrees): △ A worktree's details

**CLI** (besides the above)

- [Sidebar](#sidebar): Favorite branches / Archived branches / Pull Requests group
- [3. Settings](#3-settings): Git > Commits: shared message template library
- [History](#history): CI status per commit with a checks popover / Worktree HEAD labels
- [9. AI](#9-ai): everything
- [12. GitHub](#12-github): everything

**TUI** (besides the above)

- [Overall layout](#overall-layout): △ Pull Requests and Worktrees shown only when not empty
- [Sidebar](#sidebar)
  - △ Clean Up Branches
  - Merged-by-pull-request mark on a branch
  - Pull Requests group
  - △ Worktrees under Working Copy with change counts
- [2. Bookmarks (the repository list)](#2-bookmarks-the-repository-list)
  - △ Folders to scan on this machine
  - △ Manual groups; rows dragged onto Favorites or a group
  - △ Status columns
  - △ Clone from your own GitHub repositories
- [3. Settings](#3-settings): Accounts: GitHub / AI: backend, CLI location and version, model, language, per-repository permission / AI prompts per purpose
- [4. Repository settings](#4-repository-settings): Programs a repository sets, held until allowed
- [5. Toolbar](#5-toolbar): △ Pull sheet / △ Push sheet / △ Octopus merge of several
- [5d. Range Diff](#5d-range-diff): △ Range Diff view
- [6. Working Copy](#6-working-copy)
  - Staged and Unstaged sections in the list, switched with one list
  - Changes or every file of the working tree
  - `#issue` completion
  - △ Unstaged, Staged and All, one side for the Working Copy
  - Unchanged lines folded, opened 20 lines at a time or all
  - Stage Hunk and Discard Hunk on the hunk header
  - Several selected files stacked in the diff
  - Previews in Working Copy
- [History](#history): △ Display: order, one line, row items, fold merged, highlight ancestors / Avatars / CI status per commit with a checks popover
- [7. History's right column](#7-historys-right-column)
  - △ Full message, draggable panes, ⤢ to expand
  - △ Changed files as the diff's own file headers
  - A commit's first files open
  - Compare images
  - Previews in a commit's diff
  - Light or dark checkerboard behind transparent pictures
  - All Files previews
  - Find in the formatted Markdown
  - Table of contents of formatted Markdown
  - All Files: Android VectorDrawable pictures
- [8. Merge editor](#8-merge-editor): △ Magic Merge
- [9. AI](#9-ai): everything
- [12. GitHub](#12-github): everything
- [14. Worktrees](#14-worktrees): △ A worktree's details
- [SSH hosts, shared daemon, askpass](#ssh-hosts-shared-daemon-askpass): △ askpass dialog for passwords and passphrases

**iOS** (besides the above)

- [2. Bookmarks (the repository list)](#2-bookmarks-the-repository-list): △ Manual groups; rows dragged onto Favorites or a group
- [4. Repository settings](#4-repository-settings): Programs a repository sets, held until allowed
- [7. History's right column](#7-historys-right-column): Table of contents of formatted Markdown
- [8. Merge editor](#8-merge-editor): Sides taken with round buttons or by dragging, without markers
- [11. Menus](#11-menus): Keyboard shortcuts window
- [12. GitHub](#12-github): △ Create Pull Request

<!-- /gaps -->

## How each front end differs

### GTK4

The GTK4 app aims to behave like the macOS app. It differs only where the platform does, mostly by the [GNOME HIG](https://developer.gnome.org/hig/).

- **Closing the last window** quits the app.
- **History search** is GNOME's search bar, opened with Ctrl+F or by typing in History. With a Japanese input method, press Ctrl+F first, or the first key stays Latin.
- **Popovers**: a click outside only closes one. On macOS the same click also reaches what was clicked.
- **Destructive confirmations**: Cancel comes first and takes Return and Esc. The destructive button is red.
- **The header bar** shows icons only.
- **Keyboard shortcuts** that GNOME takes are moved or left out, and a window lists them all.
- **AI** is Claude Code and Codex only.
- **fsmonitor** uses Watchman, when it is installed.
- **Names**: Files, "This Computer", the package manager and systemd or cron, in place of Finder, "This Mac", Homebrew and launchd.

### VSCode

- **The main view** shows sheets as the app does. When it is closed, the same choices are dialogs and pick lists.
- **Left to VSCode**: settings, keybindings, themes, the merge editor and the output channel.
- **GitHub and AI** are left out. Only merged pull requests are read, with `gh`, to mark and clean up branches.
- **Without the engine**, the extension runs git itself and has less:
  - **Pages**: no Repository Settings, Reflog, Blame, File History or All Files.
  - **Branches**: in folders only, with no favorites, archive or orphan branches, and no Clean Up Branches.
  - **Tags, remotes, worktrees and subtrees**: they are listed and new tags can be made, but the ones there can't be changed. Submodules can only be updated and opened.
  - **Working Copy**: always the Staged and Unstaged sections, each with its own diff. No line counts or Add to .gitignore.
  - **History**: no search, folding, highlighted ancestors, signature marks or selection of several commits.
  - **Diffs**: no folding or widening, ignored whitespace, stacked files, Markdown previews or syntax colors.
  - **Operations**: no Reset, Restore, archives or bundles, except cloning from a bundle. Commits are edited one at a time, up to the first merge.

### TUI

[tui.md](tui.md) has the details and what is left.

- **Operations are keys**. The command list (`:`) has them by the menus' names.
- **Questions** are asked on the bottom line in place of sheets. The before and after drawings lie over the screen.
- **No tabs or windows**: Enter on another worktree, and Quick Open, start the TUI again there.

### iOS

The iOS app aims to do what the macOS app does, for repositories on SSH hosts only, a paired Mac included.

- **No repositories on the device**, so nothing about local repositories, the shared daemon, Finder, a terminal or an editor.
- **SSH runs inside the app** (`crates/ssh`), with the app's own keys and known hosts.
- **git, `gh`, Claude Code and Codex** run on the SSH host.
- **A long press** opens the menus a right-click does.

## Overall layout

| Feature | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Workspace rows switch the main view (Working Copy, History, Stashes, Reflog…) | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Conflicts row with a count while there are conflicts | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Stashes row with a count only when there are stashes | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Range Diff row while a range diff is open | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Filter field over Branches, Remotes and Tags | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Several branches or tags selected at once | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Pull Requests and Worktrees shown only when not empty | ✓ | ✓ | ✓ | △ | n/a | △ | ✓ |

### Notes

**Workspace rows switch the main view**

- VSCode: Stashes is a section of the sidebar, not a page.
- TUI: Stashes are listed in the sidebar.

**Range Diff row while a range diff is open**

- TUI: Only until another file's Blame or File History takes its place.

**Filter field over Branches, Remotes and Tags**

- VSCode: A button asks for the words; matches are listed flat, with full names.

**Pull Requests and Worktrees shown only when not empty**

- VSCode, TUI: △ Worktrees only; there is no GitHub part.
- Windows, iOS: Worktrees are listed under Working Copy.

## Sidebar

| Feature | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Branches arranged (current, active, inactive, merged, archived, stacked) | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Favorite branches | ✓ | ✓ | ✓ | ✓ | — | ✓ | ✓ |
| Archived branches | ✓ | ✓ | ✓ | ✓ | — | ✓ | ✓ |
| Clean Up Branches (merged, merged by a pull request, upstream gone; one Undo) | ✓ | ✓ | ✓ | ✓ | △ | △ | ✓ |
| Merged-by-pull-request mark on a branch (squash or rebase on GitHub) | ✓ | ✓ | ✓ | ✓ | △ | — | ✓ |
| Favorites reordered by dragging | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Branch menu: checkout, rename, delete (Delete Anyway when unmerged) | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Sync a branch that is not checked out (Fast-Forward, Push, Publish) | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Tags listed | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Tag marks for remotes (missing, different) with a popover | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Tag signature marks | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Tag menu: Push to, Replace on, Delete, Delete from a remote | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Remotes with their branches | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Remote menu: Add, Rename, Edit URL, Remove, Prune | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Pull Requests group | ✓ | ✓ | ✓ | — | — | — | ✓ |
| Submodules group (Update, Open in New Window) | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Submodule marks and menus (update, URL, branch to follow, add, remove, sync) | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Submodules: move repository data into .git/modules, run a command in each | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Worktrees under Working Copy with change counts (✎ ⌂ ⑂) | ✓ | ✓ | ✓ | ✓ | △ | △ | ✓ |
| Marks for a shallow or partial clone (History) and a sparse checkout (Working Copy) | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |

### Notes

**Branches arranged**

- TUI: No folders for names with `/`.

**Clean Up Branches**

- TUI: △ Branches merged by a pull request aren't looked for.

**Favorites reordered by dragging**

- VSCode, TUI, iOS: Moved up and down by a menu or keys, not dragged.

**Branch menu: checkout, rename, delete**

- VSCode: Rename Branch… in the Command Palette renames the current branch.
- iOS: Deletes one branch at a time from its menu.

**Tag marks for remotes**

- VSCode, TUI: No popover: the tooltip, or the bottom line, has each remote's state.

**Tag signature marks**

- iOS: Checked with the SSH host's keys.

**Remote menu: Add, Rename, Edit URL, Remove, Prune**

- VSCode: Rename, Edit URL and Check Connection are separate items, not one sheet.

**Submodules group**

- TUI, iOS: A submodule opens in place of this repository (on iPad, also in a new window).

**Worktrees under Working Copy with change counts**

- VSCode: A branch another worktree uses has Open Worktree in place of Checkout.
- CLI: `worktree list --changes`.
- TUI: △ Folder, branch and change count, in a section of their own.

## 1. Tabs and windows

| Feature | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Repository tabs in a window | ✓ | ✓ | ✓ | n/a | n/a | n/a | n/a |
| Separate windows (New Window) | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| Open windows and tabs restored at launch | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| Connecting tab for SSH and daemon repositories (Cancel, Try Again) | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| Title shows uncommitted ● and ahead/behind | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| App keeps running after its last window closes | ✓ | n/a | n/a | n/a | n/a | n/a | n/a |

### Notes

**Repository tabs in a window**

- TUI, iOS: No tabs: Enter on a worktree reopens the TUI there, and each iPad window has one repository.

**Separate windows**

- iOS: iPad only.

**App keeps running after its last window closes**

- GTK4, Windows: The app quits, as others do on these platforms.

## 2. Bookmarks (the repository list)

| Feature | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Repository page with All, Favorites, Places and groups | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ |
| Add a local or an SSH repository | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ |
| Folders to scan on this machine (depth, watched) | △ | △ | △ | n/a | n/a | △ | n/a |
| Folders to scan on SSH hosts | ✓ | ✓ | ✓ | n/a | △ | ✓ | ✓ |
| Folder tree of the repositories under a place | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ |
| Manual groups; rows dragged onto Favorites or a group | △ | △ | ✓ | n/a | n/a | △ | △ |
| Status columns (branch, changes, ahead/behind, last commit, opened), sortable and reorderable | ✓ | ✓ | ✓ | n/a | n/a | △ | ✓ |
| Favorites, display name, color label | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ |
| Open in a tab or window; Finder / Files, Terminal, Editor | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ |
| Fetch the selected repositories | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ |
| Quick Open (fuzzy search) | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ |
| Repository name in the toolbar switches the repository | ✓ | ✓ | ✓ | ✓ | n/a | n/a | ✓ |
| Clone from your own GitHub repositories | ✓ | ✓ | ✓ | n/a | △ | △ | ✓ |
| Clone: what to download (everything, contents when needed, recent history) and only some folders | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | ✓ |
| Subtrees (add, pull, push, split) | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Clone: check out submodules too | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | ✓ |
| Init a new repository | — | — | — | n/a | — | — | — |

### Notes

**Repository page with All, Favorites, Places and groups**

- iOS: The lists are this device's own.

**Folders to scan on this machine**

- macOS, GTK4, Windows, TUI: △ The folders left out are a fixed list.
- Windows, TUI: Watched only while the repository page is open.

**Folders to scan on SSH hosts**

- CLI: `find-repositories` finds them for the apps.

**Manual groups; rows dragged onto Favorites or a group**

- macOS, GTK4, iOS: △ Groups themselves can't be reordered.
- TUI: △ The group's name is typed; nothing is dragged.

**Status columns**

- TUI: △ Columns can't be reordered.
- iOS: Only the last opened time, as for repositories on SSH hosts on macOS.

**Open in a tab or window; Finder / Files, Terminal, Editor**

- iOS: A new window on iPad only; iOS has no app to open the files in.

**Fetch the selected repositories**

- iOS: One after another; failures are listed at the end.

**Quick Open**

- TUI: Folders to scan on SSH hosts aren't searched.

**Clone from your own GitHub repositories**

- VSCode: VSCode's own Git: Clone.
- CLI, TUI: △ Only by URL; no list of your repositories.
- iOS: Clones on the SSH host of an open repository.

**Init a new repository**

- macOS: In the design of the File menu, but not built.

## 3. Settings

| Feature | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Window height follows the selected tab's content | ✓ | ✓ | n/a | n/a | n/a | n/a | n/a |
| General: bookmark opened repositories | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| General: reopen at launch, tab or window by default | — | — | — | n/a | n/a | n/a | — |
| General: fetch automatically | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| General: external editor | ✓ | ✓ | ✓ | n/a | n/a | n/a | n/a |
| General: terminal and diff tool | — | — | — | n/a | n/a | n/a | — |
| Git: machine-wide pages (Author and Signing, Commits, Operations, Working Copy, Keys and Values) | ✓ | ✓ | ✓ | — | △ | n/a | n/a |
| Git > Commits: shared message template library | ✓ | ✓ | ✓ | — | — | n/a | ✓ |
| Git > Programs: git, gpg, ssh-keygen, gpgsm | ✓ | ✓ | ✓ | n/a | △ | n/a | n/a |
| Git > Environment Variables of this machine (pass, masked secrets) | ✓ | ✓ | ✓ | n/a | n/a | n/a | n/a |
| Environment Variables: use the login shell's (Read Again, SSH agent) | ✓ | n/a | n/a | n/a | n/a | n/a | n/a |
| Git: Local (this machine) and the SSH hosts in one tab | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| SSH Hosts: hosts with + / −, unreachable dimmed | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| SSH Hosts > Connection: state, Check Connection, engine | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| SSH Hosts > Connection: signature verification | ✓ | ✓ | ✓ | n/a | n/a | n/a | n/a |
| SSH Hosts > Connection: folders to scan | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| SSH Hosts: git pages for every repository on the host | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| SSH Hosts: the host's Environment Variables (login shell switch) | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| Path picker in columns for a host or this machine | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| Accounts: GitHub (CI status, avatars) | ✓ | ✓ | ✓ | — | n/a | — | ✓ |
| Appearance: History order, one line, row items, avatars | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| Appearance: fonts, graph colors | — | — | — | n/a | n/a | n/a | — |
| Theme: window background (transparency and blur, image, toolbar tint, per repository) | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| Theme: syntax and diff colors (built-in themes, VSCode themes, standard diff colors) | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| Diff & Merge: resolve unambiguous conflicts on open | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| Diff & Merge: unified/split, whitespace, context, wrap, tab width | — | — | — | — | n/a | n/a | — |
| AI: backend, CLI location and version, model, language, per-repository permission | ✓ | ✓ | — | — | n/a | — | ✓ |
| AI prompts per purpose (a tab each, edited in place, Restore Default, Try) | ✓ | ✓ | — | — | n/a | — | ✓ |
| Performance: commit-graph, shared daemon | ✓ | ✓ | ✓ | ✓ | n/a | n/a | ✓ |
| Performance: fsmonitor | ✓ | ✓ | ✓ | ✓ | n/a | n/a | n/a |
| Performance: persistent cache location, size, clearing | ✓ | ✓ | ✓ | — | △ | n/a | ✓ |
| Undo / Redo of settings changes | △ | △ | △ | n/a | n/a | n/a | △ |

### Notes

**Window height follows the selected tab's content**

- macOS: From macOS 15; on 14 the window is resizable.
- Windows: Settings is a page in the main window.

**General: bookmark opened repositories**

- TUI: No settings pages; it reads what the apps set.

**General: reopen at launch, tab or window by default**

- macOS, GTK4: Windows are always reopened; there is no switch.

**General: fetch automatically**

- VSCode: VSCode's own `git.autofetch`.
- iOS: Only while the app is in front.

**General: external editor**

- Windows: Falls back to Notepad, which can't open folders.

**Git: machine-wide pages**

- iOS: The SSH host's pages take this role.

**Git > Commits: shared message template library**

- iOS: A list of this app's own.

**Git > Programs: git, gpg, ssh-keygen, gpgsm**

- VSCode: Runs the git chosen here, and `git.path` only without one.

**Environment Variables: use the login shell's**

- GTK4, Windows: Left out: apps get the user's environment anyway.

**SSH Hosts: hosts with + / −, unreachable dimmed**

- VSCode: Remote-SSH takes this role.

**Path picker in columns for a host or this machine**

- Windows: File > Open… and Clone use the system's dialog.
- iOS: For SSH hosts only; on iPhone one folder at a time.

**Appearance: History order, one line, row items, avatars**

- TUI: Order and folding are chosen by keys.

**Theme: window background**

- GTK4: No blur.
- Windows: The strength of the blur is fixed.
- iOS: Background image and toolbar color only; a window can't show what is behind it.

**Theme: syntax and diff colors**

- VSCode, TUI: Follow VSCode's theme and the terminal's colors.

**AI: backend, CLI location and version, model, language, per-repository permission**

- iOS: Claude Code and Codex run on the SSH host.

**Performance: commit-graph, shared daemon**

- iOS: No shared daemon; windows share one connection per host.

**Performance: fsmonitor**

- GTK4: Needs Watchman, and git 2.26 or later.

**Performance: persistent cache location, size, clearing**

- Windows: History only, as there is no AI.
- CLI: `log --rebuild` and `daemon rebuild` make it again.

**Undo / Redo of settings changes**

- macOS, GTK4, Windows, iOS: △ Only git settings and repository settings.

## 4. Repository settings

| Feature | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Settings page (pages, git line, source / ↩︎ / ⓘ per row) | ✓ | ✓ | ✓ | ✓ | n/a | n/a | ✓ |
| Author and Signing (signing choice, collected keys, mailmap) | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ |
| Commits: message template (none, shared, own, file) | ✓ | ✓ | ✓ | △ | △ | n/a | ✓ |
| Branches: default branch override | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ |
| Operations: upstream of new branches, pull, fetch.prune, autostash, updateRefs, conflict style, rerere | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ |
| rerere: forget one resolution (merge editor), forget all (Repository Settings) | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ |
| Working Copy: line endings, file mode, `.git/info/exclude` editor | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ |
| Remotes: table and sheet with a connection check | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ |
| Hooks: table, Enabled switch, script, Create Hook… | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ |
| Programs a repository sets, held until allowed | ✓ | — | — | n/a | ✓ | — | — |
| LFS: installed, patterns, Track Pattern…, file count | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ |
| Keys and Values (git config table, Basic / Customized / All, Combined / Levels) | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ |
| Rows disabled with the git version needed | ✓ | ✓ | ✓ | ✓ | n/a | n/a | ✓ |
| Repository's form on the git line (shallow, partial, sparse, maintenance) | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ |
| Fetching and Folders: fetch more of a shallow clone (a count, up to a date, all) | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Fetching and Folders: fetch all contents of a partial clone (git 2.36) | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Fetching and Folders: folders of a sparse checkout picked from HEAD's tree (git 2.25) | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Fetching and Folders: git maintenance switch (git 2.31) | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ |

### Notes

**Settings page**

- VSCode: This repository only.
- TUI: No settings pages.

**Author and Signing**

- VSCode: Keys are collected for the chosen format only.
- iOS: Keys are the SSH host's.

**Commits: message template**

- VSCode: △ No shared templates.
- iOS: Shared templates are the app's own; a name chosen on a Mac may be missing.

**Remotes: table and sheet with a connection check**

- VSCode: Values are asked in input boxes, not a sheet.

**Hooks: table, Enabled switch, script, Create Hook…**

- Windows: Hooks can't be turned off: git runs them whatever their permissions.

**Programs a repository sets, held until allowed**

- GTK4, Windows, TUI, iOS: The programs run as before.
- VSCode: Left to VSCode's Workspace Trust.
- CLI: `amonhen programs`; no band or sheet.

**Keys and Values**

- iOS: Levels are lines under a key, not columns.

**Repository's form on the git line**

- CLI: `status` says when a repository is shallow, partial or sparse.

**Fetching and Folders: folders of a sparse checkout picked from HEAD's tree**

- TUI: Folders are typed, with Tab to complete.

## 5. Toolbar

| Feature | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| New Orphan Branch (empty, or keeping the files) | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Branch switcher (fuzzy search, recent, tracking or new branch) | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Fetch sheet (all or one remote, prune shown) | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Pull sheet (commits, merge / rebase / ff-only, upstream when missing) | ✓ | ✓ | ✓ | ✓ | △ | △ | ✓ |
| Push sheet (warnings, commits and diff, Force Push with lease) | ✓ | ✓ | ✓ | ✓ | △ | △ | ✓ |
| Publish (choose the remote and name) | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Merge (fast-forward only / no-ff / squash options) | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Octopus merge of several (order, expected conflicts) | ✓ | ✓ | ✓ | ✓ | △ | △ | ✓ |
| Rebase sheet drawing before and after | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Stash (message, include untracked) | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Stash: only the staged changes, keep the index, selected files | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Delete ignored files (listed first) | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Pop the latest stash (asks first) | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Activity spinner and count | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Refresh, Rebuild History and Verify Signatures Again | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Undo the last operation (asks, names what it puts back) | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| History search with scopes (subject, author, ID, path, contents) | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Ahead/behind badges | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Toolbar customization | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| Network git stopped after 120 s of silence | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |

### Notes

**Branch switcher**

- VSCode: No shortcut: ⌘⇧B is VSCode's build.

**Pull sheet**

- VSCode: No forecast of conflicts.
- TUI: △ Commits only on this side are counted, not listed.

**Push sheet**

- Windows: The sheet can't be moved or resized.
- VSCode: Diffs open in VSCode's diff editor.
- TUI: △ No diff.

**Octopus merge of several**

- VSCode: Reordering means picking the branches again in order.
- CLI: `merge-check` tells the conflicts beforehand.
- TUI: △ The order is the order of marking; only the conflicting one can be put last.

**Rebase sheet drawing before and after**

- CLI: `rewrite-preview` prints the drawing.

**Activity spinner and count**

- VSCode: VSCode's progress notifications.
- TUI: The operation's name on the top line, without a count.

**Refresh, Rebuild History and Verify Signatures Again**

- CLI: `log --rebuild`, `daemon rebuild`.

**Undo the last operation**

- VSCode: Undo on a notification doesn't ask.

**Ahead/behind badges**

- CLI: In `status`.

**Toolbar customization**

- GTK4: Icons only; the two menus can't be moved.
- Windows, iOS: Edited in a row inside the sheet, as the bar takes no drags.
- iOS: Icons or text, not both; no Terminal, Editor or Finder.

## 5a. Stashes

| Feature | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Stashes view (list and contents) | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Stash row details (branch, base against HEAD, untracked) | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Apply, Pop, Drop… (undoable), Branch… | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |

### Notes

**Stashes view**

- VSCode: Listed in the sidebar; one stash opens in the main view.
- CLI: `refs` lists them, and `show stash@{n}` shows one.

## 5b. Reflog

| Feature | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Reflog view with "not on any branch" | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Reflog actions (New Branch, Checkout, New Tag, Reset, Show in History, Copy) | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |

## 5c. Reset

| Feature | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Reset to a commit (Soft / Mixed / Hard, Hard stashes first, undoable) | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |

## 5d. Range Diff

| Feature | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Range Diff view (= ! < >, Changes Only, diff of diffs) | ✓ | ✓ | ✓ | ✓ | ✓ | △ | ✓ |
| Compare with Previous Version | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Two History commits or a Reflog entry compared as two versions | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Editable ranges | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |

### Notes

**Range Diff view**

- TUI: △ Not a page of its own.

## 6. Working Copy

| Feature | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| One checkbox list (☑ ▣ ☐, header and folder checks) | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| List / Tree / File Name | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Staged and Unstaged sections in the list, switched with one list | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ |
| Changes or every file of the working tree (All Files) | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ |
| Filter on paths | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Per-row +/− counts and Discard on hover | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Space toggles, ⌫ discards | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Commit box on top with 50/72 counter and body guide | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Draft per repository, starting from the template | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Recent messages (⌥↑ / ⌥↓, list) | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Insert Conventional types, Co-authored-by, Signed-off-by | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| `#issue` completion | ✓ | ✓ | ✓ | — | n/a | — | ✓ |
| Commit and Push, Amend | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Fixup / Squash Commit For | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Hooks output sheet | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Reason shown when Commit is disabled | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Combined HEAD → working tree diff with line and hunk checks | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Unstaged, Staged and All, one side for the Working Copy | ✓ | ✓ | ✓ | ✓ | ✓ | △ | ✓ |
| Unchanged lines folded, opened 20 lines at a time or all | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ |
| Stage Hunk and Discard Hunk on the hunk header (Lines when selected), or the change bar, by a setting | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ |
| Several selected files stacked in the diff | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ |
| Range selection in the gutter, J/K and ⌥J/⌥K | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Unstaged / Staged switch for files that can't be overlaid | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Diff options (unified/split, context, wrap) | △ | △ | △ | △ | n/a | △ | △ |
| Ignore whitespace (lines aren't staged or discarded meanwhile) | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Discard lines, hunks and files (undoable) | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Add to .gitignore | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Conflicted files open the merge editor | ✓ | ✓ | ✓ | ✓ | n/a | n/a | ✓ |
| Previews in Working Copy (Markdown, SVG, VectorDrawable, diagrams, before and after) | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ |
| Note above the list when only some folders are checked out | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |

### Notes

**Staged and Unstaged sections in the list, switched with one list**

- TUI: One list only.

**Per-row +/− counts and Discard on hover**

- CLI: `diff --stat`.
- iOS: Discard is a swipe, as there is no hover.

**Space toggles, ⌫ discards**

- VSCode: ⌫ acts on one row, Space on all selected.

**Commit box on top with 50/72 counter and body guide**

- macOS, GTK4, Windows, VSCode: Above the diff, and can be folded to the subject.
- VSCode, TUI, iOS: Lines past 72 are counted or tinted; there is no guide line.

**Draft per repository, starting from the template**

- VSCode, TUI: Git's `commit.template` only, not the shared templates.

**Commit and Push, Amend**

- CLI: `commit --amend`; no Commit and Push.

**Unstaged, Staged and All, one side for the Working Copy**

- TUI: △ Always All; `s` switches sides only for a file that can't be shown in one diff.

**Range selection in the gutter, J/K and ⌥J/⌥K**

- iOS: J and K need a hardware keyboard.

**Diff options**

- macOS, GTK4, Windows, VSCode, TUI, iOS: △ Wrapping long lines only: no side-by-side view, and the number of context lines isn't a setting.

**Ignore whitespace**

- CLI: Not with `--combined`.

**Conflicted files open the merge editor**

- macOS, GTK4, Windows, iOS: Files that aren't UTF-8 don't open; take one side.
- VSCode: Opens VSCode's merge editor.
- TUI: The diff shows the markers, resolved by keys.

**Note above the list when only some folders are checked out**

- CLI: `status` says so.

## History

| Feature | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Graph with branch and tag labels | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Huge histories in chunks with the persistent cache | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Search with match count, next / previous, matching only | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Display: order, one line, row items, fold merged, highlight ancestors | ✓ | ✓ | ✓ | ✓ | △ | △ | ✓ |
| Avatars | ✓ | ✓ | ✓ | — | n/a | — | ✓ |
| Signature marks on commits | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| CI status per commit with a checks popover | ✓ | ✓ | ✓ | — | — | — | ✓ |
| Worktree HEAD labels (✎ ⌂ ⑂, change counts) | ✓ | ✓ | ✓ | ✓ | — | ✓ | ✓ |
| Go to HEAD, Parent, Child | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Go to Ref | — | — | — | — | n/a | — | — |
| Several commits selected (range, two, scattered) | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| History of several selected refs | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Commit menu: checkout, new branch or tag, cherry-pick, revert, copy ID | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Edit mode (pick, reword, squash, fixup, drop, edit; drag to reorder) | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Rewrite preview (stacked and pushed branches, expected conflicts) | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Shortcuts: Edit Message…, Squash into Previous…, Drop…, Combine N…, drag a commit | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Split a commit | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Merges kept when editing (`--rebase-merges`) | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Shallow clone: band at the end to fetch more, boundary commits marked | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |

### Notes

**Graph with branch and tag labels**

- TUI: One line per commit.

**Search with match count, next / previous, matching only**

- CLI: `log <query>` lists the matches.

**Display: order, one line, row items, fold merged, highlight ancestors**

- CLI: △ Order and folding only.
- TUI: △ Always one line.

**Avatars**

- iOS: In the commit's details, not in the list.

**Signature marks on commits**

- CLI: In `show`.

**CI status per commit with a checks popover**

- iOS: Only for recent commits of the current and default branches.

**Several commits selected**

- CLI: Two commits, with `diff`.

**Commit menu: checkout, new branch or tag, cherry-pick, revert, copy ID**

- VSCode: New Tag… can write a message (an annotated tag); the app's can't.

**Edit mode**

- VSCode, TUI, iOS: A list in place of History, or over it.

**Rewrite preview**

- iOS: Edit Message, Squash and Drop don't estimate conflicts; Interactive Rebase does.

**Shortcuts: Edit Message…, Squash into Previous…, Drop…, Combine N…, drag a commit**

- VSCode, iOS: Dragging out of the window doesn't drop a commit.
- iOS: Edit Message, Squash and Drop rewrite at once, after a sheet.
- TUI: Squash is a fixup into the parent.

**Shallow clone: band at the end to fetch more, boundary commits marked**

- CLI: `log` says where the history stops.

## 7. History's right column

| Feature | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Full message, draggable panes, ⤢ to expand | ✓ | ✓ | ✓ | ✓ | n/a | △ | ✓ |
| Find inside the details | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Changed files as the diff's own file headers (folded at first, sticky, one bar of controls) | ✓ | ✓ | ✓ | ✓ | ✓ | △ | ✓ |
| A commit's first files open (Files to open together, a setting) | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ |
| Changed files as a list or a tree whose folders fold | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Widen a hunk's context, show a whole file | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Ignore whitespace (at line ends, changes in amount, all) | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Compare images (side by side, swipe, onion skin, differing pixels) | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ |
| Previews in a commit's diff (Markdown, SVG, VectorDrawable) | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ |
| Light or dark checkerboard behind transparent pictures (default from the picture's colors) | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ |
| All Files: the tree at the commit and a file's contents with the commit's lines marked | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| All Files previews (images, SVG, Markdown, other binaries) | ✓ | ✓ | ✓ | △ | n/a | — | ✓ |
| Find in the formatted Markdown (key caps and table cells included) | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ |
| Table of contents of formatted Markdown (and links to its headings) | ✓ | — | — | — | n/a | — | — |
| All Files: Android VectorDrawable pictures | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ |
| File header menu (Blame, File History, copy path, open) | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Diff of a selection (range squashed, A..B / A...B, scattered) | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Actions on a selection (cherry-pick, revert, squash, copy IDs) | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Signature popover | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Word highlights and syntax colors | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |

### Notes

**Full message, draggable panes, ⤢ to expand**

- TUI: △ No ⤢.
- iOS: On iPhone, a page of its own.

**Find inside the details**

- VSCode: Searches the whole main view, but not diffs still to be loaded.
- iOS: Diffs are searched on their own page.

**Changed files as the diff's own file headers**

- TUI: △ Generated and large files only are folded at first.
- iOS: A list in the details; the diffs open on a page.

**Widen a hunk's context, show a whole file**

- iOS: 20 more lines are shown around every hunk at once.

**Compare images**

- VSCode: Not for images over 20 MB.

**Previews in a commit's diff**

- iOS: Opens on a page of its own.

**All Files: the tree at the commit and a file's contents with the commit's lines marked**

- TUI: Contents as text only.

**All Files previews**

- GTK4: GNOME's previewer or the default app in place of Quick Look.
- Windows: The default app in place of Quick Look.
- VSCode: △ Other binaries open in VSCode's editor, and an imported Mermaid theme is one file.

**Find in the formatted Markdown**

- VSCode: ⌘F after a click in the Markdown; elsewhere it is VSCode's own.

**Table of contents of formatted Markdown**

- macOS: A strip marks the heading being read, for files with two or more. Pointing at it lists them, and Pin keeps the list open.

**File header menu**

- iOS: No Open, as the files are on the SSH host.

**Diff of a selection**

- CLI: `diff <rev> <rev>`.

**Actions on a selection**

- TUI: No merge of the selected commits; mark refs in the sidebar instead.

**Signature popover**

- VSCode, TUI: Shown in the details; no popover.

## Blame / File History

| Feature | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Blame | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Restore a file from a commit (this version, the version before; staged if chosen) | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| File History | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Opened as a tab beside the repository tab, with the repository toolbar | ✓ | ✓ | ✓ | n/a | n/a | n/a | n/a |
| Line history | — | — | — | — | — | — | — |

### Notes

**Opened as a tab beside the repository tab, with the repository toolbar**

- TUI, iOS: Opens in place of the main view, or as a page.

## 7a. Patches

| Feature | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Save as Patch (per commit or mbox, cover letter, -v) | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Apply Patch (am / apply, preview, 3-way, --index) | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Drop patch files on the window | ✓ | ✓ | ✓ | ✓ | n/a | n/a | ✓ |
| Export Archive (zip / tar.gz / tar, top folder, one folder) | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Save as Bundle (all, some refs, after a base) | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Clone from a bundle file (branch when no HEAD) | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Fetch from Bundle (under a name, prerequisites checked) | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Stopped `am` with Retry with 3-Way, Skip, Abort, Continue | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |

### Notes

**Drop patch files on the window**

- VSCode: From the Explorer's menu.
- TUI: Asks for the path.
- iOS: iPad only.

## 8. Merge editor

| Feature | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Three columns (Current, Result, Incoming) | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| Sides taken with round buttons or by dragging, without markers | ✓ | — | — | n/a | n/a | n/a | — |
| Show Base | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| Magic Merge (and the safe rules when a file opens) | ✓ | ✓ | ✓ | n/a | ✓ | △ | ✓ |
| Editable Result with undo per conflict | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| Resolve a file with Current / Incoming | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Open in an external merge tool | — | — | — | n/a | n/a | — | — |
| Pop out the editor into a window | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| Continue / Skip / Abort | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |

### Notes

**Three columns**

- VSCode: VSCode's own 3-way merge editor.
- TUI: The file's diff with its markers.
- iOS: No bands; one column at a time on iPhone.

**Sides taken with round buttons or by dragging, without markers**

- GTK4, Windows, iOS: The earlier form: Accept Current, Incoming or Both, as buttons or a menu. Result shows the conflict markers.

**Show Base**

- TUI, iOS: Needs `merge.conflictStyle` `diff3` or `zdiff3`.

**Magic Merge**

- CLI: `merge-file`, also as git's mergetool.
- TUI: △ Not when a file opens, as that would rewrite the file.

**Editable Result with undo per conflict**

- TUI: git's editor.

**Pop out the editor into a window**

- iOS: iPad only.

## 9. AI

| Feature | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Claude Code and Codex | ✓ | ✓ | — | — | — | — | ✓ |
| Apple Intelligence (on-device) | ✓ | n/a | — | n/a | n/a | — | ✓ |
| Translate a commit message | ✓ | ✓ | — | — | — | — | ✓ |
| Translate in one click (Translate at the end of the subject, a shortcut) | ✓ | ✓ | — | — | — | — | ✓ |
| Apple Translation (on-device) | ✓ | n/a | n/a | n/a | n/a | n/a | ✓ |
| Translation shown in place of the message, with Show Original | ✓ | ✓ | — | — | — | — | ✓ |
| Explain a commit or a selection | ✓ | ✓ | — | — | — | — | ✓ |
| Suggest a commit message | ✓ | ✓ | — | — | — | — | ✓ |
| Explain a diff hunk | ✓ | ✓ | — | — | — | — | ✓ |
| Explain a hunk from ✨ on its header | ✓ | ✓ | — | — | — | — | ✓ |
| Ask follow-up questions in the AI panel | ✓ | ✓ | — | — | — | — | ✓ |
| AI conversations beside the main view (right column or floating card) | ✓ | — | — | — | — | — | ✓ |
| New AI conversations with free questions about the repository | ✓ | — | — | — | — | — | ✓ |
| AI reads the repository's files (whole file of an explained hunk, read-only tools) | ✓ | — | — | — | — | — | ✓ |
| Attach the selected commit, changes or files to an AI question | ✓ | — | — | — | — | — | ✓ |
| AI conversations kept per repository after quitting | ✓ | — | — | — | — | — | ✓ |
| Continue an AI conversation in Claude Code | ✓ | ✓ | — | — | — | — | n/a |
| Resolve a conflict with AI | ✓ | ✓ | — | — | — | — | ✓ |
| Resolve every file with AI | — | — | — | — | — | — | — |
| Explain a conflict | ✓ | ✓ | — | — | — | — | ✓ |
| First-time confirmation per repository and for repository prompts | ✓ | ✓ | — | — | — | — | ✓ |
| Streamed and cached results | ✓ | ✓ | — | — | — | — | ✓ |

### Notes

**Claude Code and Codex**

- iOS: They run on the SSH host, signed in there. On a macOS host, export `CLAUDE_CODE_OAUTH_TOKEN` in `~/.zshenv`, as the keychain can't be read over SSH.

**Apple Translation**

- iOS: iOS 18 and later.

**AI conversations beside the main view**

- iOS: On iPhone, a sheet.

**Continue an AI conversation in Claude Code**

- iOS: No terminal to continue in.

**Resolve every file with AI**

- macOS: Designed, but not built: one conflict at a time.

## 10. Activity

| Feature | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Operations (git commands, output, progress, cancel) | ✓ | ✓ | ✓ | △ | △ | ✓ | ✓ |
| History (operation log, Undo to Here) | ✓ | ✓ | ✓ | △ | △ | ✓ | ✓ |
| Performance | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ |
| History cache writes (size, count, bytes, last write per repository) | ✓ | ✓ | ✓ | — | △ | ✓ | ✓ |
| Events | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ |
| Export as JSON | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ |
| Daemon tab (start, stop, connections) | ✓ | ✓ | ✓ | ✓ | △ | ✓ | n/a |

### Notes

**Operations**

- VSCode: △ A log in an Output channel only.

**History**

- VSCode: △ The Undo log only.
- CLI: `undo --list` shows the log.

**Performance**

- VSCode: VSCode's Output channel, also for Events and Export.

**History cache writes**

- TUI, iOS: The open repository only.

**Daemon tab**

- CLI: `daemon status`, `start`, `stop`.

## 11. Menus

| Feature | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Menus from the shared command table (`crates/commands`) | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ |
| Every command reachable without a menu bar (≡) | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Keyboard shortcuts | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ |
| Context menus with the menu's names | ✓ | ✓ | ✓ | ✓ | n/a | n/a | ✓ |
| Keyboard shortcuts window | n/a | ✓ | — | n/a | n/a | ✓ | — |

### Notes

**Menus from the shared command table**

- VSCode: VSCode's Command Palette and menus.
- TUI: The command list (`:`) takes its names from the table.
- iOS: The iPad menu bar, with only what iOS can do.

**Keyboard shortcuts**

- GTK4: Show Sidebar is F9. Filter Branches, Go to Parent / Child and New Tag have none. The merge editor's previous and next are Alt+Up and Alt+Down.
- VSCode: Only Alt+Z, and Go to Parent and Go to Child (Ctrl+Alt+↓ ↑, ⌘⌥↓ ↑ on macOS). Bind the others in VSCode.
- TUI: Single keys of its own.
- iOS: iPad with a hardware keyboard.

**Context menus with the menu's names**

- VSCode: Without names (Checkout…, not Checkout main…), as VSCode's items are fixed.

**Keyboard shortcuts window**

- macOS: macOS's App Shortcuts change them instead.
- TUI: `?` lists the pane's keys.

## Status bar

| Feature | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Operation in progress with Continue / Skip / Abort | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Failure with its cause and Details | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Lost connection with Reconnect | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ |
| What a finished operation did, for a few seconds | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |

### Notes

**Failure with its cause and Details**

- iOS: No Open in Terminal among the next steps.

## Confirmations and Undo

| Feature | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| A sheet before remote, HEAD-moving and deleting operations | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Undo of git operations (`undo.json`) | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Disabled controls say why in their tooltip | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |

### Notes

**A sheet before remote, HEAD-moving and deleting operations**

- VSCode: A dialog or pick list when the main view is closed.
- TUI: Asked on the bottom line.

**Disabled controls say why in their tooltip**

- Windows: Push looks faded but stays enabled, and beeps.
- VSCode, TUI: A command that can't run is hidden, or says why.
- iOS: The reason is under the button or shown on a tap.

## 12. GitHub

| Feature | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| GitHub through `gh` | ✓ | ✓ | ✓ | — | — | — | ✓ |
| Pull Requests (CI, draft, review; check out, open, copy URL) | ✓ | ✓ | ✓ | — | — | — | ✓ |
| Create Pull Request (commits, base picker, template, preview, kept draft, ✨) | ✓ | △ | △ | — | — | — | △ |
| Branch status popover (CI, pull request) | ✓ | ✓ | ✓ | — | — | — | ✓ |
| Open on GitHub | ✓ | ✓ | ✓ | — | — | — | ✓ |
| `#123` links in messages | ✓ | ✓ | ✓ | — | — | — | ✓ |
| GitHub avatars | ✓ | ✓ | ✓ | — | — | — | ✓ |

### Notes

**GitHub through `gh`**

- iOS: `gh` runs on the SSH host, signed in there.

**Create Pull Request**

- GTK4, Windows, iOS: △ The earlier small sheet: title, body, a typed base and Create as Draft. No commit list, base picker, templates, preview, ✨ or kept draft.

## 13. Language

| Feature | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| English UI with a Japanese translation | ✓ | ✓ | ✓ | — | ✓ | ✓ | ✓ |

### Notes

**English UI with a Japanese translation**

- VSCode: English only, except the engine's messages.

## 14. Worktrees

| Feature | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Worktrees with change counts | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| A worktree's details (branch, folder) in a popover, with the branch shown in the sidebar | ✓ | ✗ | ✗ | △ | n/a | △ | ✗ |
| The edited worktree (✎) and switching it | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| New Worktree… (from a branch or commit) | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Remove Worktree (asks, `--force` with changes) | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Lock and unlock, move, locate a moved folder (repair) | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Prune worktrees | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| A worktree's folder opens its repository with it edited | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |

### Notes

**The edited worktree**

- CLI: Works on the worktree it runs in.
- TUI, iOS: The other worktree opens in place of this one.

**A worktree's details**

- VSCode: △ The branch is shown after the worktree's name; there is no popover.
- TUI: △ The Worktrees section lists each worktree's branch; there is no popover.

**Lock and unlock, move, locate a moved folder**

- VSCode: The worktree being edited can't be moved.

## SSH hosts, shared daemon, askpass

| Feature | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Repositories on SSH hosts (engine over ssh) | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | ✓ |
| Through the shared daemon | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | n/a |
| Engine sent to a host when none fits | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Windows SSH hosts | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| askpass dialog for passwords and passphrases | ✓ | ✓ | ✓ | ✓ | n/a | △ | n/a |
| Signature verification (this machine's keys or the host's) | ✓ | ✓ | ✓ | n/a | △ | ✓ | ✓ |

### Notes

**Repositories on SSH hosts**

- VSCode: Through Remote-SSH, which runs the extension on the host.
- iOS: SSH built into the app, with its own key.

**Through the shared daemon**

- iOS: iOS can't run a daemon.

**Engine sent to a host when none fits**

- VSCode: Uses the engine bundled for the host it runs on.

**askpass dialog for passwords and passphrases**

- TUI: △ On the bottom line, on Unix only.
- iOS: The host's git can't ask through the app.

**Signature verification**

- VSCode: Verified where the extension runs.
- CLI: In `show` and `refs --verify`; no choice of keys.
- iOS: With the SSH host's keys only.
