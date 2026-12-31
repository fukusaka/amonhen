# Rethinking the UI / UX

[日本語](ja/ux.md)

A review, built on "Screen layout" in `docs/design.md`, aimed at making everyday operations as easy as in SourceTree, Fork, Tower and JetBrains (the IDE's Git), or easier. The speed policy (never wait on git on the UI thread, stay within one frame) does not change.

Which of these features each front end (macOS, GTK4, VSCode, CLI) has is in [Front-end features](frontends.md).

## Principles

| Principle | Details |
| --- | --- |
| Do not give up speed | New screens also "compute and draw only what is visible". Heavy things (diffs across several commits, AI, GitHub) are added afterwards; whatever can be shown first is shown first |
| Follow macOS conventions | Do not break window tabs, Settings (⌘,), toolbar customization, complete menus, or the standard macOS shortcuts. Custom conventions only inside our own views, such as History and diffs |
| One operation completes in one place | Choose → check → run on the same screen. Separate windows and sheets only for operations that need confirmation |
| Everything can be undone | Writes go into the operation log (oplog) and can be reverted from the toolbar and Activity |
| Everything can be done from the keyboard | Every operation has a menu item, and shortcuts are looked up from the menu |
| External communication is explicit | AI and GitHub only when enabled in settings. Show what will be sent before sending it |

## Overall layout

```
┌ Tabs: amonhen-standalone │ linux │ vscode-amonhen │ + ─────────────────────────────────────────┐
│ [◧] main ↑2↓0 │ Fetch Pull Push │ Branch Merge Rebase │ Stash Pop │  ⟳ 2 ops  ↶  🔍____ │
├────────────┬──────────────────────────────────────────────────────────────────────────────┤
│ WORKSPACE  │ (one of Working Copy / History / Conflicts / Stashes / Reflog)               │
│  Changes 5 │                                                                              │
│  History   │                                                                              │
│  Conflicts │                                                                              │
│  Stashes 2 │                                                                              │
│  Reflog    │                                                                              │
│ BRANCHES   │                                                                              │
│ REMOTES    │                                                                              │
│ PULL REQS  │                                                                              │
│ TAGS       │                                                                              │
│ SUBMODULES │                                                                              │
│ WORKTREES  │                                                                              │
└────────────┴──────────────────────────────────────────────────────────────────────────────┘
 During a merge, rebase or cherry-pick, a row in the status bar at the bottom of the window: "Rebase 3/7 · 2 conflicts  [Continue] [Skip] [Abort]"
```

- Conflicts appears in the sidebar only when there are conflicts, with a count.
- A filter field at the top of the sidebar (Navigate > Filter Branches…, ⌥⌘F) narrows Branches, Remotes and Tags to
  the names containing every word typed; matches are listed flat with their full names. Esc clears it.
- Several branches or tags can be selected (⌘-click, ⇧-click). History then shows the commits reachable from any
  of them, and the context menu offers Copy Names and, for local branches, Favorites, Archive and Delete together (Delete asks
  first and lists the names), and for tags, the tag items below together.
- Unlike branches, tags have no remote copies in the repository (fetched tags join your own `refs/tags`), so which
  remote has which tag cannot be told from local refs. Each Fetch (automatic ones too) also reads every remote's tags
  (`git ls-remote --tags`) into `<common git dir>/amonhen/remote-tags.json`; pushing or deleting tags updates it at
  once. Tags are compared by the object their refs point to, so an annotated tag made again on the same commit is a
  different tag (Push would be refused). A tag row then shows a mark at its right when no remote has the tag (☁ with
  a slash) or when a remote has a different tag with the name (orange). Its tooltip lists every remote (has it, a
  different tag, doesn't have it, not checked yet), and clicking the mark opens a popover with the same, when each
  remote was read, and Push to / Replace on.
- A signed tag's row also shows its signature's mark (the icons and colors of commit signatures, before the mark for
  remotes, with the wording in the tooltip). Only visible tags are checked, after scrolling stops.
- A branch's, a remote branch's and a tag's context menus have the same shape, in the order copy, move, rewrite,
  sync, create, export, manage, delete, with section headers and submenus so they are not one long list; an item is
  missing only where git can't do it. Copy the name. Checkout (a remote branch whose local branch exists checks out
  that one, a tag checks out detached, a branch checked out in another worktree opens it). Under "Current Branch
  (<name>)": Merge <ref> into <current>…, Rebase <current> onto <ref>… and Reset <current> to <ref>…. For a local
  branch, a "Rewrite <branch>" submenu has the other direction (Merge <current> into <branch>…, Rebase <branch> onto
  <current>…, as dragging does). Under "Upstream" (local branches): Pull <branch> from <upstream>… when it is
  behind, Push… when it is ahead (Publish… without an upstream), Set Upstream of <branch>…, and the pull request. A
  "New" submenu (branch, tag, worktree) and an "Export" one (archive, bundle). Then Compare with Previous Version,
  Favorites, Archive, Rename…, and Delete last. A remote branch ends with Delete <branch> from <remote>…, which asks
  first, can't be undone, and deletes only while the remote branch is still where it was shown
  (`--force-with-lease`). Several selected branches that are only ahead can be pushed at once (Push N Branches…, one
  confirmation listing each branch, its upstream and the number of commits).
- The other rows: a worktree has Copy Path, Switch to This Worktree, Open in New Window, Finder, Terminal and Editor,
  Lock…/Unlock, Move… and Remove Worktree…; Working Copy has Copy Path, Finder, Terminal, Editor, Stash Changes…, New
  Worktree… and Prune Worktrees; a remote has Copy URL, Fetch <remote>, Edit…, Prune… and Remove…; a subtree and a
  submodule have Copy Path and Copy URL first. The headings: Branches has New Branch… and Clean Up Branches…, Remotes
  Fetch All Remotes and Add Remote…, Tags New Tag…, Pull Requests Reload and Open in Browser; a folder of branches has
  Expand All and Collapse All. Remove (a remote, a submodule, a worktree, a
  paired device, an SSH host) is never translated as Delete.
- A tag's context menu follows what is known: Push <tag> to <remote>… for remotes that lack it, Replace <tag> on
  <remote>… (a forced push) where the remote has a different tag with the name, Delete…, which deletes your own copy only and can
  be undone (an annotated tag comes back with its message), and Delete <tag> from <remote>… for remotes that have it,
  which removes it for everyone and cannot be undone. A remote not read yet gets Push and Delete from, and the sheet
  says it was not checked. Pushing, deleting and replacing ask first, naming the tags.
- Workspace holds the rows that switch the main view. Stashes, after History (and Conflicts), appears only when there
  are stashes, with a count, and opens the Stashes view (section 5a); the stashes themselves are listed there, not in
  the sidebar. Range Diff appears after it only while a range diff is open (section 5d). Reflog opens the Reflog view (section 5b).
  Pull Requests comes next, only while there are open pull requests, as a row that opens to list them, and Settings is
  always last.
- After Workspace, the groups are Tags, Branches, Remotes, Subtrees and Submodules, in that order.
- Pull Requests and Worktrees appear only when there is something to show.

## 1. Multiple repositories: tabs and separate windows

Reference: Fork (a tab per repository), Tower (window tabs).

- Use standard macOS window tabs with `NSWindow.tabbingMode = .preferred`. Dragging a tab makes it a separate window, and "Merge All Windows" in the Window menu works out of the box. No custom tab bar.
- ⌘T and the tab bar's "+": a new tab of the front window showing the repository page (chapter 2); the repository chosen there opens in a new tab beside it, and the page stays. ⌘N does the same in a new window, and Quick Open (⌘⇧O) finds a repository by name. Repositories opened with Open… or from the list also go into a tab of the front window. Switch tabs with ⌃Tab / ⌃⇧Tab and ⌘⇧] ⌘⇧[.
- **At launch**, reopen the windows and tabs that were open when the app quit, in the same order. A repository given as an argument or opened from the Finder or `amonhen` opens after them, in a tab of the front window. Windows closed before quitting are not reopened (the usual macOS behavior), so quitting with nothing open shows the repository page next time. Repositories whose folder is gone are left out.
- **Clicking the Dock icon** with no window showing brings back the minimized windows if there are any, and otherwise shows the repository page in a new window (the app keeps running after its last window closes; ⌘Q quits).
- **Repositories that need connecting** (on an SSH host, or through the daemon): opening one puts its tab in place at once (where the repository goes: a tab of the front window, a new window, or the tab it replaces), showing that it is connecting, with Cancel. When connected, the repository takes that tab's place, and comes to the front only if the tab was in front (a tab that finishes in the background does not take the focus). If connecting fails, the tab stays and shows the error with Try Again and Close Tab, instead of an alert. Restoring at launch, opening from the list and Reconnect all work this way, so the order of tabs and windows does not depend on which connects first, and a repository that could not connect is still reopened at the next launch until its tab is closed. A local repository that fails to open at launch also keeps its tab, with the error.
- Background tabs keep their memory down: keep only the History chunks near what is visible (using the existing mechanism), and keep watching files but delay recomputing status until the tab comes to the front. The tab title shows whether there are uncommitted changes (●) and ahead/behind.

## 2. Bookmarks (the repository list)

Extend today's "Repositories…" (a list in the order opened) into the equivalent of Fork's Repository Manager and SourceTree's bookmarks.

| Element | Details |
| --- | --- |
| Adding one by one | Choose a folder with "Add…", drop from the Finder, or add repositories automatically when opened (can be turned off in settings). SSH hosts (`ssh://`) go here too |
| Picking up from folders | Register several "folders to scan" (e.g. `~/prj`). Specify depth (default 3) and exclude patterns (`node_modules` and so on). Repositories found go into a group named after the folder. Folders are watched with FSEvents, and additions and removals are reflected. Repositories that disappear stay, greyed out, until removed by hand |
| Groups | Manual groups (nested like folders) and scan groups. Reorder and move by dragging |
| Status | Each row shows the current branch, ahead/behind and the number of changed files. Only `.git/HEAD` is read right away; for the rest, only visible rows run `git status --porcelain=v2 --branch --untracked-files=all` (with `GIT_OPTIONAL_LOCKS=0`, so it takes no lock) in the background, 4 at a time. Untracked files are counted one by one, as in Working Copy |
| Extra information | Color labels, favorites (★), display name override, last opened time |
| Operations | Open (⏎ in a new tab beside the page, ⌘⏎ in a new window), Show in Finder, Open in Terminal, Open in Editor, Fetch (all selected ones at once) |
| Quick Open | ⌘⇧O opens a panel (Spotlight-style) that fuzzy-searches all bookmarks |

The list appears in two places, with the same contents and operations (`RepositoryBrowser`):

- **The repository page**, a tab with no repository open (`RepositoryHome.swift`). ⌘T, ⌘N, ⌘O and ⌘⇧R show it, and so
  does launching with nothing open, or clicking the Dock icon with no window showing. On the left are categories: All, Favorites, Places
  (This Mac and one entry per SSH host) and the manual groups (shown once one exists), each with a count. Under each place are its folders to
  scan (🔍; only these are searched, on that machine: SSH hosts are searched by the engine there with
  `amonhen find-repositories`) and the folders of the other repositories (opened or added by hand), as a tree of the
  folders that hold repositories (folders with a single child and no repository of their own are folded into one,
  like `~/prj/oss`); choosing a folder lists the repositories under it (folders under a place hold only repositories
  outside its 🔍 folders, so nothing is counted twice; a shortened name shows the full path as a tooltip). Things are added from the "+" under the left
  side or by right-clicking: Places adds a local repository, an SSH connection, a folder to scan on this Mac or one on an SSH host (any host, not only ones already listed), This Mac a local repository or a
  folder to scan, a host a repository or a folder to scan on that host, Groups a group (for an SSH host the dialog suggests
  hosts from `~/.ssh/config` and `~/.ssh/known_hosts`, and lists the folders on the host to pick from: double-click to go
  in, repositories in green; hosts that ask for a password can't be listed, so the path is typed); a 🔍 folder sets its depth,
  rescans or stops scanning. On the right,
  the repositories in the chosen category appear once each, in five sortable columns: name and path, branch, status
  ("changes n", ahead/behind ↑↓, ✓ when clean, explained in the column header's tooltip; "SSH" for remote
  ones, which are read only when opened), the last commit (when and its
  subject) and when it was last opened (the default order; — if never). Dragging rows onto Favorites or a group puts them there.
  Choosing a repository (double-click or ⏎) turns this tab into that repository (⌘⏎ for a new window). The right side
  is just the filter and the list; there are no buttons under it. A person takes in about five or six things at once, so each part of the page stays within that. The page has
  the same toolbar as a repository tab (the repository actions are disabled), so the tab bar does not move when
  switching between them. There is no separate window.
- **Repositories** at the left of the toolbar switches to the repository page (⌘⇧R).
- **The repository name next to it** (like GitHub Desktop). It opens the list in a popover with names
  and status only, favorites first and then by when they were last opened; choosing one switches the current tab to it.

Saved not in UserDefaults but in `bookmarks.json` in the folder of Amon Hen's settings on this Mac, `~/.config/amonhen/` (structured, and editable by hand); the GTK4 app and the TUI read the same file. When only the old place, `~/Library/Application Support/Amon Hen/bookmarks.json`, has it, the app copies it there once and leaves the old file. Scan results are not saved; they are collected again in the background at launch. Recently opened repositories (File > Open Recent, the Opened column) sit beside it in `recent.json`, newest first with when each was last opened, shared the same way; the app copies its old list from UserDefaults there once.

### Settings per SSH host

An SSH host's settings are on Settings… > Git (chapter 3), under the host in its list of machines: the hosts with + / −, and for each its connection, engine, signature verification, folders to scan and git settings for every repository there. The host's entry in Places opens that tab with the host selected (Settings… on its context menu), and the line under a repository's Settings list (`git 2.34 · build-1`) opens it at the host's Programs page. The folders to scan under a host in Places and those on the tab are one setting.

## 3. Settings (Settings…, ⌘,)

The standard macOS layout with a row of tabs with icons at the top (`NSTabViewController` with the `.toolbar` style, contents in SwiftUI `Form`). As in the system's settings windows, the height follows the selected tab's content, growing or shrinking when the tab or its content changes, and can't be dragged; content taller than the screen scrolls inside, and a page of tables, whose height its content doesn't decide, is 560 points. The width can be changed, 960 points at least. (Each `Form` reports its content height with `onScrollGeometryChange`, macOS 15 and later; on macOS 14 the window is resizable and keeps its size.)

Settings… holds what Amon Hen itself decides, and the git settings of each machine (the Git tab). git's settings for one repository are on that repository's page (chapter 4); the Git tab is the "all repositories" level of those rows, for this Mac and for each SSH host. Rules for every tab: it fits on one screen without scrolling; nothing folds away (no Details); help only where the question can't stand alone, a few words, the rest behind ⓘ; no editor is embedded (a template's text opens in a sheet; the AI prompts are the one exception, edited in place on the AI tab); a program is chosen like the others, never typed.

| Tab | Items |
| --- | --- |
| General | Bookmark repositories you open; Fetch automatically (Never, or every 5, 15, 30 or 60 minutes; one interval for every open repository); External Editor (Automatic, the first code editor installed or else the default text editor; the editors installed; Other… for any application; Open in Editor and Edit in … use it, and an editor that can't open folders is named instead of handed one) |
| Git | The machines' git settings, in three columns: the machines (Local, this Mac, first; then the SSH hosts with + / −, which act on hosts only), the selected machine's pages, and the page; see "Git: machines" below. Local is the Repository Settings screen (chapter 4) opened at the "all repositories" level, so it has the same list of pages and the same rows, and writes `--global` on that machine. Pages: Author and Signing; Commits (the template choice, and under it the shared template library: the names with + / − and Edit… for the text in a sheet); Operations; Working Copy (Ignore everywhere, `core.excludesFile`, in place of the repository's exclude); Programs (git, gpg, ssh-keygen and gpgsm, each chosen the same way: Automatic, the first on the PATH, shown with where it comes from and its version; the ones found, as Homebrew 2.56.0 or Apple 2.54.0; Other… for a path. git is kept in the machine's Amon Hen settings, `~/.config/amonhen/settings.json`, which the CLI, the shared daemon and the VSCode extension there follow too, and a chosen git that isn't there is shown under the row and stops what runs git rather than another git running; an SSH host's Programs page writes the host's own file; the others go to `gpg.program`, `gpg.ssh.program` and `gpg.x509.program`); Environment Variables (this Mac's, for git and ssh: whether to use the login shell's, read as a terminal opens one, with when it was read, Read Again and whether the SSH agent is there; a table of the variables with their values, where those git and ssh always use are checked and locked, others can be checked to pass them too (`AMONHEN_PASS_ENV`), and those that can't be passed say why; under it the selected value in full, PATH-like ones place by place with the git in use. The value of a variable whose name looks secret is masked, in the table and below it until Show, and search looks only at its name: the name is split into words at anything but letters and digits, and a word that contains TOKEN, SECRET, PASSWORD, PASSWD, CREDENTIAL or PRIVATE, is AUTH or PASS, or ends in KEY (APIKEY too) makes it secret, except `SSH_AUTH_SOCK` and `AMONHEN_PASS_ENV`. A change applies at once, to the shared daemon too. Amon Hen's own setting, not git's); Keys and Values. Pages that only a repository has (Branches, Remotes, Hooks · LFS) are not listed. Each row's source reads git's default or all repositories, with ↩︎ and ⓘ as on a repository's page. Under the hood the level holds an empty repository of the app's own and ignores its local values |
| Accounts | GitHub: CI status and avatars in History, the branches and commits to read, and reading avatar URLs once. Later, accounts for GitHub, GitLab and others (see below), tokens in the keychain |
| Appearance | Commit Details: Show the message in a monospaced font, Show avatars, Stack the diffs of all files, Show changed files as a tree left of the diff. File History: Show merge commits. History's order, one-line rows, ancestor emphasis and row items are set from the display button above History (and the View menu) only |
| Theme | Window Transparency: See through in (Nowhere (Standard) / Sidebar and Toolbar / Whole Window), with Transparency and Blur. Background Image: an image (Choose…, Remove) with its Position and Transparency. Toolbar: Tint the toolbar, with its color and tint. Syntax Colors: a theme for the light appearance and one for the dark, with a preview, and Import VSCode Theme…. A repository can have a background of its own: Window Background… on its context menu in the repository list ("Use a different background for …"; otherwise the window follows this tab) |
| Diff & Merge | Merge Editor: Resolve unambiguous conflicts when the merge editor opens |
| Commit | Subject length guide (50 / 72), add Sign-off, Conventional Commits completion, push after commit. Not shown until it has rows; the message template library is on Git > Commits |
| AI | AI to use (Don't Use / Apple Intelligence (On-Device) / Claude Code / Codex; by default Apple Intelligence where it is available, otherwise Don't Use; a CLI is never chosen on its own), for a CLI its path and version (or Not found, with what to install), Model (CLI default, the models listed, Other…). Translation: Translate messages with (Apple Translation, the default, on macOS 15 and later / The AI Above; when the chosen one can't be used, the other one is), Language for translations and explanations (Apple Translation reads it as a language name or code, otherwise the app's language). Prompts by Purpose (chapter 9), and Forget Per-Repository Permissions |
| Performance | Write commit-graph automatically (not in repositories registered with git maintenance, which writes it every hour), Speed up status with fsmonitor, Open repositories through the shared daemon (SSH hosts too), and Caches: History and AI Results, each with its size and Clear |

There is no Advanced tab: its items are in Performance (the daemon) and Git (the shell's environment variables) and the Git tab's SSH hosts (signature verification, per host). Two rows of the first Git tab go rather than move: the pull default (the Pull sheet always preselects Follow git's settings; how to pull is git's setting on the repository's Operations page, for this repository or for all) and the user-wide `rebase.updateRefs` (the same row on Operations, set for all repositories).

### Git: machines

One tab for the git settings of every machine: Local (this Mac) first, then the SSH hosts. One place for everything about an SSH host. A host is a machine, so what is decided here applies to every repository on it; nothing of this is on a repository's page (chapter 4). Three columns: the machines, the selected machine's pages, and the selected page, so that each page holds as much as a page of Settings… > Git and nothing is cramped:

```
Settings… > Git                                (960 wide: 150 / 170 / 640)

┌───────────┬──────────────┬──────────────────────────────────────────────┐
│ Local     │ Connection   │ Connection                                   │
│ build-1   │ Author and   │   Host     build-1   from ~/.ssh/config      │
│ dev-2     │   Signing    │   State    ● connected                       │
│ old-box · │ Commits      │            amonhen 0.2.7 (sent) · git 2.34   │
│   unreach.│ Operations   │            [Check Connection]                │
│           │ Working Copy │                                              │
│           │ Programs     │ Engine                                       │
│           │ Keys and     │   Use      ( Automatic                    ⌄) │
│           │   Values     │   When none fits  [Ask before sending one ▾] │
│           │              │   In use   ~/.local/share/amonhen/engine/…   │
│           │              │ Signature verification                       │
│           │              │   Verify with  ( This Mac’s keys          ⌄) │
│           │              │                                              │
│           │              │ Folders to scan                              │
│           │              │   ~/src    3 levels                          │
│ [+] [−]   │ git 2.34 ·   │   ~/work   3 levels                 [+] [−]  │
│           │   build-1    │                                              │
└───────────┴──────────────┴──────────────────────────────────────────────┘
```

- **The machines** (left). Local first: this Mac, whose pages are the git pages without Connection (the Git tab's pages before the hosts joined it); it can't be removed. Then every host Amon Hen knows: those in Places on the Repositories screen (a repository or a folder to scan there) and those a repository was opened on. + adds a host, choosing from `~/.ssh/config` and known_hosts or typing a name; − forgets one, which also removes its folders to scan and the bookmarks of its repositories, after a confirmation. A host that cannot be reached stays in the list, dimmed, with "unreachable" after its name.
- **The pages** (middle). For a host, Connection first, then the same pages as for Local: Author and Signing, Commits, Operations, Working Copy, Programs, Environment Variables, Keys and Values. Under the list, the git of this host (`git 2.34 · build-1`), as under a repository's Settings list.
- **Connection.** The host as ssh knows it, whether Amon Hen can reach it, and what it found there (the engine and the git). Check Connection tries again and reports what failed (ssh, the engine, git). Engine: which `amonhen` to run there (Automatic, the one on the host's PATH if it is this build, else one sent earlier, else send one; the one on the host's PATH only; the one Amon Hen sends; or a path on the host), what to do when none fits (ask before sending one, the default, which asks again for each new version; send one without asking; or don't send one), and the one in use with how it was prepared. `AMONHEN_REMOTE_ENGINE` and `AMONHEN_PUSH` in the environment still decide over these, and the page says so when they are set. Before sending an engine (the first time, and again when a new version replaces it) Amon Hen asks: Send, with "Send without asking to this host from now on", or Don't Send, which sets the host to "Don't send one" so the repository can't be opened until it is changed here. A change reconnects the tab; repositories already open on the host keep their engine until they are opened again. Signature verification: with this Mac's keys (the default; this replaces the one switch for every host that Settings… had) or with the host's git and keys. Folders to scan: the same list as under the host in Places; the two are one setting.
- **The git pages.** The pages of Settings… > Git, opened for this host: the same rows, reading and writing the host's `--global`; a line at the top says so ("Applies to every repository on build-1 (its ~/.gitconfig). git in a terminal there follows these too."). The user's name, email, signing and key, with the keys collected on the host; the template file; pull, fetch, rebase and merge; line endings, the executable bit and the global excludes; the programs on the host; Keys and Values. This needs the engine to run on the host without a repository, so that Settings… reaches the host as soon as it opens, with no repository of the host open; until then the pages say which repository they are reading through.
- **Programs on a host.** git is chosen the same way as on this Mac (Automatic, the ones found on the host with their versions, Other… for a file chosen on the host, see Paths on a host); it is written to the host's Amon Hen settings (`~/.config/amonhen/settings.json` there), which the host's engine, CLI and VSCode extension follow, and applies from the next operation without reconnecting. A chosen git that isn't there is shown under the row, and on the Connection page with Use the git on the PATH. A git chosen for the host by an earlier build, which the app kept, is moved to the host's file when Settings > Git connects to the host, unless the file already has one. gpg, ssh-keygen and gpgsm write the host's `gpg.*.program`.
- **Paths on a host.** Wherever a path on the host is asked for (Other… for a program or the engine, + for a folder to scan, Choose… when adding a repository over SSH), a sheet shows the host's folders in columns, like the Finder's column view, from `/` to the current folder (the current value, else the home folder), with git repositories marked in green. The keys are the Finder's: ↑↓ move in a column, → goes into the selected folder, ← back to the column above, typing a name selects it, and ⏎ chooses (or goes into a folder when a program is asked for); while the path field is being typed in, the keys stay there. On a Windows host the columns start at the drive (`C:\`, or `\\server\share\`) and paths use `\`; another drive is reached by typing it. The path field above it takes a typed path (`~` is the host's home), hidden files show with a switch (⇧⌘.), and what can't be chosen (a file when a folder is asked for, a file that isn't executable when a program is) is dimmed. The engine on the host reads the folders (`listDirectory`), so the sheet connects to the host first when nothing is connected yet; if it can't connect, a typed path can still be chosen. Adding a folder to scan from Places also lets the host be chosen in the sheet. For a program, a menu beside the home button goes to the folders programs usually are in (`/usr/local/bin`, `~/.local/bin` and the like).
- **Paths on this Mac.** The same sheet chooses paths on this Mac, in place of the standard Open panel, which hid folders like `/usr/local/bin` and didn't tell repositories apart: Other… for a program (the menu beside the home button has `/opt/homebrew/bin`, `/usr/local/bin` and the like) or the external editor (apps with their icons), + > Local Repository… in the repository list (repositories are chosen without opening them, several with ⌘-click; the menu has the folders to scan), + > Folder to Scan…, the clone location (with New Folder…), and a message template file (on the host, for a repository on an SSH host). The core reads this Mac's folders the same way the engine reads a host's.
- **Environment Variables on a host.** The engine there is started by a command over ssh, which runs in a shell that is not a login shell, so the PATH and `GIT_*` set in `~/.profile` and the like may be missing, as they are for an app opened from the Finder on this Mac. Use the login shell's environment variables (per host, off by default) starts the engine with the environment of the host's login shell (tcsh, csh and fish included, reading the files their login shells read), and looks for the amonhen on the PATH in that PATH too; what the profile prints cannot break the connection. Below it, the engine's environment read from the host, which git there gets as it is (no column to choose what to pass), with the selected value in full and PATH place by place, marking the git in use; values are masked as on this Mac's page. Changing the switch reconnects.
- **From elsewhere.** The host's entry in Places (Settings… on its context menu) opens this tab with the host selected, and the line under a repository's Settings list (`git 2.34 · build-1`) opens it at the host's Programs page; they are shortcuts, not other screens. This Mac's entry in Places has Settings… too, which opens Settings… > Git.

## 4. Repository settings (Settings in the sidebar's Workspace, ⌘;)

A page for one repository, the last row of the sidebar's Workspace (Repository > Repository Settings, ⌘;, opens it). It holds only what belongs to this repository and is a setting: git's own settings for the repository, and the few things Amon Hen keeps per repository. Nothing on it reaches other repositories, and nothing on it is really a file of the repository or an attribute of the repository list; those live where they belong (4.7).

The first version (a sheet with tabs, U11) showed git's configuration as git stores it. The second (the first page) kept too much of that shape: rows under a "More" fold, a chevron that had to be hit exactly, settings that only a terminal honors, and attributes of the list. This design starts from the person using it and from what each row does.

### 4.1 Principles

1. **Ask in terms of what happens.** A row is a question in plain words ("When pulling, how are the changes brought in?") and its answers are plain words ("Merge", "Rebase", "Fast-forward"). git's key and raw value are shown only on request (ⓘ) and in All settings.
2. **Always show what happens now, as one value.** The control shows the value in effect. When nothing is set anywhere, it shows git's default behavior, not "Not set". Its source is written next to it (git's default, all repositories, this repository).
3. **Changing and reverting are two different things.** Picking a value writes it for this repository. ↩︎, shown only while this repository overrides, removes the override. There is no "Inherited" entry in a menu.
4. **One choice per decision.** When two git keys make one decision (sign or not and in which format; the pull method), the row is one choice and writes both keys.
5. **Choose, don't type.** When the answers can be listed (signing keys, templates, git executables, remotes), the row lists them; typing is the "Other…" entry, not the row.
6. **Only what Amon Hen follows.** A git setting that Amon Hen's own operations ignore (because they pass an explicit flag) is not on the page; it stays in All settings. Where Amon Hen's behavior differs from a terminal's with the same value, the help says so.
7. **Shared things are shared.** What applies to every repository on a machine (the user's name, email and signing key, the git executable, the gpg programs, the global excludes) is set for that machine: Settings… > Git, under Local for this Mac and under the host for a host; what applies to the app (auto-fetch) is in Settings… > General, and the template library is on Settings… > Git > Commits. This page shows "all repositories" as the source when such a value is in effect, and writes only this repository's own values.
8. **No "More".** A row is either worth a place on the page or it is not. Nothing is folded away.
9. **What is not a setting does not look like one.** The git in use, the default branch, hooks, LFS and the worktrees are information with actions, on About this repository. Files of the repository (`.gitignore`) are edited as files, in Working Copy.
10. **Help is readable.** One sentence under each question, in body size and secondary color, set in from the question. Nothing in caption size.
11. **One language.** Every label is in the UI language, including page names. Keys, values and file names stay as git spells them.

### 4.2 The shape of a row

A choice, with nothing set in this repository (the user-wide value, or git's default, is in effect):

```
When pulling, how are the changes brought in?        ( Merge            ⌄ )   git's default  ⓘ
    Merge records a merge commit when both sides have new commits. Rebase replays
    your commits on top of the fetched ones. Fast-forward refuses when they have diverged.
```

The same row after choosing Rebase here:

```
When pulling, how are the changes brought in?        ( Rebase           ⌄ ) ↩︎  this repository  ⓘ
    Merge records a merge commit when both sides have new commits. …
```

ⓘ opens a popover with where the value is set; no row expands:

```
  pull.rebase = true
  this repository (.git/config)
  Without the override here: Merge (all repositories, ~/.gitconfig)
```

A yes/no setting is a switch with the same source:

```
Stash changes before rebasing                                     (  ●)   this repository  ↩︎  ⓘ
    Uncommitted changes are stashed before a rebase or a pull with rebase and restored
    after it. History edits always stash.
```

A choice whose answers are collected (the signing key; the list depends on the format chosen above it):

```
Key                               ( 0F8A 1B2C … Ada Lovelace <ada@example.com>  ⌄ )   all repositories  ⓘ
                                    ├ 0F8A 1B2C … Ada Lovelace <ada@example.com>
                                    ├ 7D3E 9A10 … Ada Lovelace (work) <ada@work.example>
                                    └ Other…
```

A row the git in use cannot honor (here, stacked branches below git 2.38):

```
Move stacked branches along when rebasing              ( Leave them   ⌄ )   git's default  ⓘ
    ⚠ Needs git 2.38 or later. This repository's git is 2.34 (build-1).
```

The parts, left to right: the question with its help under it; the control showing the value in effect; ↩︎ while this repository overrides; the source; ⓘ.

### 4.3 The source: where the value comes from

| Source | Meaning | In git |
| --- | --- | --- |
| git's default | Nothing is set anywhere; git's own default behavior is shown | — |
| all repositories | The user running git set it for every repository (Settings… > Git, under Local for this Mac or under the host) | `--global` (`~/.gitconfig`) |
| this repository | Set here; ↩︎ removes it | `--local` (`.git/config`) |
| this worktree | Set for the current worktree only | `--worktree` |
| system-wide | Set for every user of the machine (read-only here) | `--system` |

For a repository on an SSH host, "all repositories" means those of the user on that host, and the source says so ("all repositories on build-1"). Its tooltip shows the file. These words are the only names for git's scopes in the app: git config's Source column uses the same ones, and "global", "local" and "system" appear only in that column's tooltips.

### 4.4 Writing and reverting

- Choosing a value writes it to this repository at once (`git config --local`), with no confirmation. ↩︎ is the way back, and the source changes as soon as the write lands.
- Every change on these pages can be undone and redone with Edit > Undo (⌘Z) and Redo (⇧⌘Z), any number of steps while the page is shown (Settings… > Git too). Undo puts back the previous value (↩︎ instead takes the value of the level above). It is a record of its own, apart from the repository's Undo (⌥⌘Z, the core's operation log): neither undoes the other.
- A failed write shows its error under the row, in red, and the control goes back to the previous value.
- Nothing on this page writes `--global`. A value for every repository on a machine is set in Settings… > Git (under Local for this Mac, or under that host), and both say that git in a terminal follows those settings too. Here the source only says when such a value is in effect, and git config's Levels view shows the all-repositories column read-only. (Set for All Repositories on a row, and editing that column here, were tried and dropped: they put the same thing in a second place, and a context menu on a settings row is not something anyone looks for.)

### 4.5 Pages

A list on the left and the chosen page on the right, like System Settings. The list has no groups: the pages people change often come first, the two they look at now and then last, and under the list one small line says which git runs this repository (`git 2.54.0 · This Mac`, or `git 2.34 · build-1`); clicking it opens that machine's Programs page (Settings… > Git > Local or the host > Programs; chapter 3). Under it, a repository that isn't an ordinary clone lists what it is in short items, each opening Fetching and Folders: shallow clone, Contents fetched when asked (blob:none) for a partial clone, Some folders only for a sparse checkout, and maintenance when it is registered with `git maintenance` (its path is in the user's `maintenance.repo`). Pages are named by their contents; no page is called "about" or "all", because every page here is a setting of this repository.

| Page | Rows |
| --- | --- |
| Author and signing | **Name**, **Email** (`user.name`, `user.email`; typed, since they are not a list). **Signing**: one choice, No signing / OpenPGP / SSH / X.509 (writes `commit.gpgsign` and `gpg.format` together). **Key**: a list collected for the chosen format (OpenPGP: `gpg --list-secret-keys`, the keys for the email first; SSH: `~/.ssh/*.pub` and `ssh-add -L`; X.509: `gpgsm --list-secret-keys`), plus Other… for a value not in the list; collected by the core, so on the SSH host for a repository there (`user.signingkey`). **Allowed signers**: the public keys trusted to verify SSH signatures, shown whatever the format since it verifies others' signatures too (`gpg.ssh.allowedSignersFile`: None / the file / A file…, chosen on the SSH host for a repository there; when that host's signatures are verified with this Mac's keys, the row notes that it isn't used there and offers Open Git Settings for the Host). Name, Email, Signing and Key have the same rows for all repositories in Settings… > Git, where the gpg / ssh-keygen / gpgsm programs are also found and can be overridden. **mailmap**: **Use the mailmap** (`log.mailmap`, on by default; History, the details, File History and search show people by the mailmap's names and emails, as `git log` does, and Blame always does) and **Mailmap file** (`mailmap.file`, read after the repository's `.mailmap`: None / the file / A file…, chosen on the SSH host for a repository there), at both levels. Amon Hen keeps no setting of its own for it, so a terminal's `git log` shows the same names. |
| Commits | **Message template**: None (start empty) / a shared template from the library on Settings… > Git > Commits / This repository's own / A file… (git's `commit.template`, with a file chooser). Under the row: a shared template is shown read-only with Edit Shared Template… (opens Settings… > Git > Commits) and Edit for This Repository (copies it as the repository's own and edits it in place); the repository's own is edited there (Save); a file is previewed. The repository's own lives in `<git dir>/amonhen/commit-template` with `commit.template` pointing at it, so git in a terminal uses it too; a shared one is Amon Hen's (`amonhen.commitTemplate`). When a shared template and a file are set at different levels, the one set closer to the repository wins (a file chosen for this repository over a shared template chosen for all repositories); at the same level, the shared one. None for a repository cancels a shared template chosen for all repositories (it writes an empty `amonhen.commitTemplate` there); it can't cancel a `commit.template` file chosen for all repositories, since git stops committing with an empty one. The commit box takes the template as written; there are no placeholders. Nothing else: `commit.cleanup` stays in All settings. |
| Branches | **Default branch**: the one detected (`origin/HEAD`, then `main`, `master`), or a local branch chosen here for repositories without one. Amon Hen's own key, `amonhen.defaultBranch` in `.git/config`, so the CLI and the extension see it too; it decides "merged" and the trunk in Branches. The source reads "detected" while nothing is chosen. |
| Operations | **Pull**: When pulling, how are the changes brought in? (Merge / Rebase / Fast-forward; `pull.rebase`, and `pull.ff=only` with `pull.rebase=false` for the last). **Fetch**: Remove remote-tracking branches deleted on the remote (`fetch.prune`; Amon Hen's Fetch passes `--prune` only when it is on, as `git fetch` does, so the switch needs no explanation). **Rebase**: Stash changes before rebasing (`rebase.autoStash`; History edits always stash); Move stacked branches along when rebasing or editing History (`rebase.updateRefs`; disabled below git 2.38 with the version found). **Merge**: How conflicts are written in files (Both sides / Both sides and the base / Both sides and the base, shortened; `merge.conflictStyle`; the help says the merge editor works with all three, and that with the base it resolves one-sided and word-level conflicts by itself, so zdiff3 is what Amon Hen recommends); Reuse how conflicts were resolved before (`rerere.enabled`; unset, it shows on when the repository has `rr-cache`, as git then uses rerere); Stage files resolved that way (`rerere.autoUpdate`). While rerere has recorded resolutions, Forget All Recorded Resolutions… removes them (`rr-cache`; can't be undone); one wrong resolution is forgotten from the merge editor's note instead (Forget This Resolution, which brings the conflict back; Undo brings the file back). No Push rows: Amon Hen's Push sends the branch to the target chosen in its sheet with an explicit refspec and `--set-upstream`, so `push.default` and `push.autoSetupRemote` only affect a terminal (All settings); Publish starts from `branch.<name>.pushRemote` and `remote.pushDefault`, as git does. |
| Working Copy | **Line endings** (`core.autocrlf`: Keep as committed / CRLF in the working tree, LF in commits / LF in commits). **Track changes to the executable bit** (`core.fileMode`). **Ignore in this repository only**: an editor for `.git/info/exclude` that fills the window's height. Not `status.showUntrackedFiles` (Amon Hen's status always lists every untracked file) and not `.gitignore`, which is a file of the repository (4.7). |
| Fetching and Folders | Only the sections the repository needs. **History** (a shallow clone): older history isn't fetched, with the same Fetch More and Fetch All as the band at the end of History (7b). **Contents** (a partial clone): file contents are fetched when needed, with the filter (`blob:none`), and Fetch All Contents…, which asks first since it can be large, removes the filter (`remote.<name>.partialclonefilter`) and runs `git fetch --refetch <remote>` like Fetch, putting the filter back if that fails; disabled below git 2.36. **Folders** (a repository with a working tree): in a sparse checkout (cone mode), the folders checked out, − on each, + to add one, and Check Out All Folders… (`git sparse-checkout disable`, asked first); otherwise Check Out Only Some Folders…. Folders are picked from HEAD's tree (folders not checked out are there too) with the column picker used for paths, where a path can also be typed; the change is `git sparse-checkout set --cone` (`init --cone` first below git 2.35); disabled below git 2.25. A change that would leave out a folder with uncommitted changes is refused with their paths. Patterns not in cone mode are listed but not changed (deprecated since git 2.37). **Maintenance** (always, last): one switch, Keep this repository maintained in the background, whose help says that git then prefetches and writes the commit-graph every hour and that it is set in the global git config and launchd (on an SSH host, its scheduler). On runs `git maintenance start` (registering the repository and making the schedule if there is none), off runs `git maintenance unregister` (the schedule stays for other registered repositories) and removes `maintenance.auto=false`, so git's automatic maintenance after commands runs again; disabled below git 2.31. |
| Remotes | A table of the remotes (name, fetch URL, push URL when different, whether it is on GitHub or similar). Add, Edit and Remove open one sheet: name, fetch URL, push URL (empty means the same), what the URL points to (GitHub, GitLab, a path, an SSH host) and a connection check (`git ls-remote`) before saving. Prune per remote. The same actions are in the sidebar: Add Remote… on the Remotes group's context menu; Edit…, Prune… and Remove… on a remote's, as on the page's rows (Prune asks first, since it talks to the remote). Repository > Add Remote… opens the same sheet, and removing a remote asks the same question wherever it starts. |
| Hooks · LFS | At the top, **Run the programs this repository sets**: the switch for the choice made in the review sheet ("Programs a repository sets" in [design.md](design.md)). **Hooks**: a table with each hook's name, when git runs it (before a commit, before a push, …), and an Enabled switch (the executable bit); the selected hook's script is shown under the table with syntax colors (the language from its `#!` line, the diff's colors), with Edit in <editor> (the external editor from Settings > General) and a menu of the other installed editors, and the same on the row's context menu with Reveal in Finder; Create Hook… picks one of the hooks git knows that isn't there yet and puts a `#!/bin/sh` skeleton in place; where they live when `core.hooksPath` is set. **LFS**: whether git-lfs is installed (with how to install it if not), the tracked patterns from `.gitattributes` with Track Pattern… (`git lfs track`) and Remove, and how many files are in LFS. Named by its contents: no single word covers both, and the worktrees are already listed under Working Copy in the sidebar. |
| Keys and Values | git's settings as keys and values, for what the other pages don't ask about. A table like Xcode's Build Settings: Key, Value in effect, then one column per source (system-wide, all repositories, this repository, this worktree) with the value set there. The value in effect is bold. Rows are grouped by the key's dots as Xcode groups build settings: a section (`core`, `remote`, …) and, under it, a subsection (`remote.origin`), each a bold header with a disclosure triangle, every group open at first; a key reads as its last part under its group, and the full key is in its tooltip. Keys are spelled as git documents them (`core.fileMode`). The column that can be written (this repository; all repositories in Settings… > Git; the value in effect in Combined) shows plain text with a field outline on hover (and for the one selected row), and one click on it edits; emptying it removes the key there; the other columns are read-only. "+" adds a row for a key and its value (left without both, the row goes away); "−" and ⌫ remove the selected keys. Every change made from the table (edit, add, remove) can be undone and redone with ⌘Z / ⇧⌘Z, any number of steps while the page is open; the last removal also shows in a line under the table with Restore, which is one ⌘Z. Search by key or value, sorting by any column, ⌘C copies the selected rows as `key = value`. Above the table, Xcode's two switches with Xcode's words, not translated, remembered app-wide, Customized and Levels at first: the rows (Basic: the keys the pages here ask about, set or not; Customized: the keys set at this level; All: every variable git knows, from `git help --config-for-completion`, a blank value and "git's default" for one set nowhere, without the `remote.<name>.…` forms) and the columns (Combined: the value in effect and its source; Levels: a column per source). |

### 4.6 Older git and SSH hosts

- A row whose setting the git in use does not understand is shown disabled, with the version needed and the version found (and the host). It is not hidden, so the user learns why the behavior is missing.
- On an SSH host, every row reads and writes the host's git, and lists (signing keys, remotes' reachability) are collected there. The source reads "all repositories on <host>" for `--global` values there.

### 4.7 What is not on this page, and where it is

| Was here | Now | Why |
| --- | --- | --- |
| Display name, color label | The Repositories screen (rename and Color Label on a repository's context menu) | Attributes of the list, already there |
| Fetch automatically | Settings… > General, one interval for all open repositories | Shared |
| gpg program and the like | Settings… > Git (the machine), found by Amon Hen, overridable | Shared |
| Message cleanup (`commit.cleanup`) | All settings | Not a decision anyone needs to make from here |
| `push.default`, `push.autoSetupRemote`, `status.showUntrackedFiles` | All settings | Amon Hen's own operations pass explicit flags, so they only affect a terminal |
| `.gitignore` | Working Copy, opened as a file; Add to .gitignore on an ignored file's context menu | A file of the repository, shared through commits |
| Global excludes (`core.excludesFile`) | Settings… > Git (the machine) | Shared |
| The git version | The line under the list, which opens the Programs page of that machine's settings | It belongs to the machine (this Mac, or the SSH host), not to the repository; it is the same for every repository there |
| Worktrees | The sidebar, under Working Copy | Already listed there |

### 4.8 Stages

Each stage is its own pull request after the page's framework (the list, the rows, the source and ↩︎, Pull and Fetch following git's settings):

1. Author and signing as one choice, and the key collected by the core.
2. The template library in Settings… (on Git > Commits after U21), and the Commits page choosing from it or making the repository's own.
3. Operations as one page; Working Copy with the exclude editor; `.gitignore` out of the page, with Add to .gitignore in Working Copy.
4. Remotes: the sheet with the connection check, and the sidebar's context menus.
5. Hooks · LFS as tables with actions.
6. Keys and Values, git config as the Xcode-style table.
7. The SSH hosts' settings: Settings… > SSH Hosts (chapter 3, U22; now the hosts in Settings… > Git), after the engine can run on a host without a repository. This Mac's settings are done (Settings… > Git).

## 5. Toolbar

Reference: Fork (the Fetch, Pull, Push, Stash, Pop row), Tower (buttons with a menu per operation).

| Group | Item | Click | ▾ menu |
| --- | --- | --- | --- |
| Location | Branch (in the title position) | Branch switcher panel (fuzzy search, recent branches on top) | — (rename and upstream are in the Repository menu) |
| Sync | Fetch | Confirmation sheet: all remotes (`git fetch --all`) or, with several, one chosen from a popup; says which of them prune (`remote.<name>.prune`, `fetch.prune`). Automatic fetching fetches all without asking | — |
| | Pull | Confirmation sheet: the commits to bring in and the local-only ones, how to integrate (merge / rebase / ff-only, starting from git's settings; what each way does is its tooltip) with one line on what it does here (a merge commit, rewritten IDs), a warning about uncommitted changes. Pull is disabled when ff-only can't bring the commits in. When nothing sets how to pull (`branch.<name>.rebase`, `pull.rebase`, `pull.ff`) and the branches have diverged, git 2.33.1 and later refuse to pull, so Follow git's settings reads "not set", the sheet says git won't pull, and Pull is disabled until Merge or Rebase is chosen for this pull; nothing is written to the settings (git 2.33.1 to 2.34.0 refuse whenever they can't fast-forward; older git merges). With no upstream, the same sheet asks for the remote branch to pull from and makes it the upstream | — |
| | Push | Confirmation sheet (attached to the window, resizable): where it goes, warnings worth a look (straight to the default branch, fixup!/WIP commits, files that may hold secrets, binaries added), the commits to send on the left and, on the right, the same message, files and diff as the detail column for the selected commit or for all changes together (read-only). ↩ pushes. If upstream has commits we lack, the same sheet lists the commits it would lose and offers Pull… or Force Push. Force Push replaces the remote branch only if it is still at the commit the sheet showed (`--force-with-lease=<ref>:<commit>`). Disabled, with the reason in its tooltip, when there is nothing to send; if there is no upstream, the button is Publish instead (see below) | — |
| Integrate | Merge | Merge the selected commit or branch into the current branch. The confirmation sheet chooses how to integrate, starting from Follow git's settings every time (`merge.ff`): Fast-Forward Only (when merging one), Always Create a Merge Commit (`--no-ff`) or Squash into One Commit (`--squash`, then a commit with git's message right away; the branch isn't marked as merged). A squash that conflicts stops as "Squash in progress": Continue commits what was resolved, Abort goes back (`git reset --merge`). Several selected in the sidebar or History merge in one commit (octopus), from a sheet with their order and the conflicts expected for each | — |
| | Rebase | Rebase the current branch onto a branch, tag or the selected commit | — (History's edit mode is Interactive Rebase from Here… on a commit, 7a) |
| Stash | Stash | The Stash sheet: a message (optional), All changes or Only the staged changes (git 2.35), Keep the staged changes in the working tree (`--keep-index`), Include untracked files. Stash… on Working Copy files stashes only those | — |
| | Pop | Confirm, naming the stash and its message, then pop the latest | — (apply or pop a chosen one in Stashes) |
| Status | Activity | Number of running operations and a spinner. Click to open Activity | — |
| | Refresh | Reload History, branches and Working Copy (⌘R) | Rebuild History (discard the History cache and build it again; over the shared daemon, the daemon's too), Verify Signatures Again (forget the signature results and verify the visible ones again, after adding a key or changing its trust outside the app) |
| | Undo | Confirm, naming the operation and what it puts back (HEAD and branches, files, a stash or a branch name), then revert it; a deleted branch comes back with its settings (upstream, archived, favorite) | — (the operation log in Activity) |
| Search | Search field (`NSSearchToolbarItem`) | Search History (Edit > Find in History…, ⌘⇧F) | Puts in a prefix: Search by Author (`author:`), Search by Committer (`committer:`), Search by Commit ID (`commit:`), Search by Subject (`subject:`), Search by Message (`message:`), Search by Path (`path:`), Search by Contents (`contents:`, pickaxe), Committed After (`after:`), Committed Before (`before:`) |

- When the current branch has no upstream (or its remote branch is gone), Push reads Publish (in the toolbar, the Repository menu and Commit and Publish) and asks for the remote, starting from `branch.<name>.pushRemote`, `remote.pushDefault`, the only remote, then origin, and the name there; what it sends becomes the upstream. If that remote branch already exists, it says so and makes it the upstream instead, asking to Pull first when it has commits the branch lacks.
- Any local branch is synced from its context menu, as of the last Fetch, with the same Pull and Push as the current branch. Pull on a branch that is not checked out fetches first; when it is then only behind, it moves forward without a checkout (recorded for Undo); when both sides have new commits, it says the branch must be checked out, checks it out and opens the Pull sheet to choose Merge or Rebase. Not for one checked out in another worktree, which offers to open that worktree. Push when it is ahead, Publish when it has no upstream. Fetch never fast-forwards branches by itself.
- Keep Refresh. Changes are detected automatically, but this makes sure things line up when detection misses, such as on network file systems, SSH hosts, or when other tools rewrite `.git` directly. While reloading after a click, the button spins.
- Set `allowsUserCustomization = true`. The items that can be added and removed: Toggle Sidebar, More (≡), Repositories, Repository (the name), Branch (the switcher), Search, Fetch, Pull, Push, Merge, Rebase, Stash, Pop, Branch (New Branch from HEAD, ⌥⌘B), Activity, Refresh, Undo, Terminal, Editor, Finder, and spaces.
- Show ahead/behind both as badges on Push and Pull (macOS 26 and later) and next to the branch name.
- When unavailable, disable the item and give the reason in the tooltip ("No upstream", "Resolving conflicts").
- Deleting branches and dropping a stash ask first (both can be undone). Branches with commits that are in
  neither the current branch nor their upstream list them in the sheet and need Delete Anyway (git's `-D`), one
  branch or several.
- No ▾ menus on the operations (only Refresh has one, for Rebuild History and Verify Signatures Again): one click on an icon must never send or rewrite anything. Operations that talk to a remote or move HEAD, a branch or the working tree (Fetch, Pull, Push, Checkout, Merge, Rebase, Cherry-pick, Revert, Pop, Undo) open a sheet that says what will happen; ↩ runs it, so the keyboard costs one extra key. Refresh and automatic fetching run at once. The menu shortcuts (⌃⌘L, ⌃⌘P) open the same sheets; Commit and Push does not ask again, unless there is no upstream or the upstream has moved on. One operation shows one sheet: what used to be a second dialog (Pull from a diverged Push, the upstream for a Pull, the pull request after its push) happens in or right after that sheet.
- One name in one place: while the toolbar shows the search field, History hides its own (the match count, previous,
  next and "matching only" stay in History); while it shows Branch, the window subtitle leaves the branch out.
- The History search: `after:` and `before:` keep the commits made after or before a date (git's `--after` and
  `--before`: a date such as `2025-01-01`, or `"1 year ago"`). `contents:` with `path:` in the same AND looks only at
  that path's changes (`git log -G<text> -- <path>`), so only that part of the history is read. A `contents:` search
  goes through the commits newest first a few thousand at a time, coloring the matches found so far and showing how
  many and how far it has got (`12 found · 34%`): searching all of linux's history takes about ten minutes even with
  every content at hand, so the results that come first are worth seeing.
- Network git that prints nothing for 120 seconds (usually a credential prompt nobody sees) is stopped with an error saying so. It can also be cancelled from Activity.

## 5a. Stashes

A stash is a commit kept in `refs/stash` and its reflog: the working tree, with the HEAD it was made on (its base) and
the index as parents, plus the untracked files with `-u`. The list is shared by all worktrees; applying goes to the
worktree being edited.

- Selecting Stashes in the sidebar (View > Stashes ⌘4) opens this view: the stashes on the left, newest first, and the
  selected one's contents on the right, in the same column as History's detail (its base is the first parent link).
- Each row shows `stash@{n}` and the message (for a stash made without one, WIP and the subject of its base), then
  the branch it was made on (dimmed when it is not the current branch), where its base stands against the edited
  worktree's HEAD (at HEAD, N behind HEAD, or, in orange, not in HEAD's history, where applying is likelier to
  conflict), when, whether it holds untracked files, and the base's short ID.
- Apply, Pop, Drop… and Branch… sit above the list and in each row's context menu. Apply and Pop restore what was
  staged as staged when they can (`--index`). Drop asks first and can be undone. Branch… is `git stash branch`: it
  creates a branch at the base, switches to it and applies the stash there, so it does not conflict however far HEAD
  has moved. With two or more worktrees, the bar says which worktree it applies to (✎).
- After the last stash is popped or dropped, the view switches to History.

## 5b. Reflog

The reflog of the edited worktree's HEAD: every place HEAD has been, newest first, including commits that a reset,
rebase or amend left behind and that no branch reaches any more. It is where those are found and brought back.

- Selecting Reflog in the sidebar (View > Reflog ⌘5) opens this view: the entries on the left and the selected
  entry's commit on the right, in the same column as History's detail.
- Each row shows `HEAD@{n}` and what was done (git's message: `commit: …`, `checkout: moving from a to b`,
  `reset: moving to …`), then, in orange, "not on any branch" when no ref reaches the commit, when, the short ID and
  the commit's subject.
- New Branch… and Checkout (detached) sit above the list. Each row's context menu also has New Tag, Reset… (section
  5c), Show in History (for commits History has), Copy Commit ID and Copy Name. With two or more worktrees, the bar says whose HEAD it is
  (✎).
- It reloads when HEAD moves and when the edited worktree changes.

## 5c. Reset

"Reset <branch> to <commit>…" in the context menu of a History row and of a Reflog row moves the edited worktree's
current branch (HEAD when detached) to that commit, like `git reset`. It asks first, naming the branch and the commit,
and the sheet chooses how (Soft, Mixed or Hard; Mixed by default).

- Soft keeps the changes of the commits taken off staged; Mixed keeps them in the working tree, unstaged; Hard makes
  the index and the working tree match the commit.
- Hard keeps uncommitted changes (untracked files are left alone, as git does) as a stash first ("Before reset --hard
  to …"), so nothing is lost.
- All three can be undone (⌥⌘Z): Soft and Mixed with the same kind of reset, Hard with `--keep`. Commits taken off
  stay reachable from Reflog. During a merge, rebase, cherry-pick or revert, the core refuses it.

## 5d. Range Diff

Two versions of the same series of commits side by side, as `git range-diff` compares them: a branch before and after
a rebase, a History edit or an amend. Its main use is checking a rebuilt stacked branch.

- It opens from a local branch's Compare with Previous Version (sidebar), Repository > Compare with Previous Version
  (the current branch), a Reflog row's Compare with Current HEAD, and History's Compare as Two Versions when two
  commits are selected. While it is open, Range Diff appears in the sidebar's Workspace (after Stashes); × closes it.
- The previous version comes from the branch's reflog: the last move after which the old tip is no longer an ancestor
  of the new one (a rebase, History edit, amend, reset, or `branch -f`), wherever it was done. A rebase's reflog line
  names its base, so the ranges are `<base> <old> <new>`; otherwise `<old>...<new>`. The ranges are shown at the top
  and can be edited and compared again, written as for `git range-diff`.
- On the left, the pairs in git's order, with git's marks: = the same, ! changed (orange), < only in the old version
  (red, struck through), > only in the new one (green), each with old → new numbers and short IDs. Changes Only
  hides the same ones; it is off by default, as git shows them all. Merge commits are left out, as in git.
- On the right, a changed pair's diff of diffs in the usual diff view: the row's color is what changed between the
  versions (outer − / +), the text is each version's patch line with its own − / +, and changed words are
  highlighted. For the other pairs, the commit itself (the old one for < and the new one otherwise), in the same
  column as History's detail. A pair's context menu shows either commit in History or copies its ID.
- The core runs `git range-diff` (`rangeDiff`) and finds the previous version (`previousVersion`); the CLI's
  `amonhen range-diff` and the VSCode extension use the same.

## 6. Working Copy

Reference: Tower and JetBrains (one list of changed files), git status and Fork (Staged and Unstaged apart), Fork and Sublime Merge (actions on the hunk header), GitHub (unchanged lines opened a part at a time).

### Layout

```
┌ Changes|All Files  [⊟][≡|🌲|📄] ┬ [Subject                   ] 42/50   ⌄ ┐
│ ☐ 4 / 13                        │ ┌ Body (grows with the text) ─────────┐ │
│ 🔍 Filter                       │ └─────────────────────────────────────┘ │
│ ☑ M  src/lib.rs        +12 −3   │ ☐ Amend                  [Commit ▾] ⌘↩ │
│ ▣ M  src/main.rs       +5  −1   ├ src/main.rs  [Unstaged|Staged|All]  … ─┤
│ ☐ M  README.md         +1  −1   │ ƒ fn parse ┄┄ ⋯ 56 unchanged lines ┄┄ Stage Hunk  Discard Hunk
│ ☐ ?  notes.txt                  │   57   let a = 1;                       │
│                                 │ − 58   let b = 2;                       │
│   (the full height)             │ + 58   let b = 20;                      │
└─────────────────────────────────┴─────────────────────────────────────────┘
```

- The list of changed files takes the left column from top to bottom. The commit input sits at the top right, above the diff, so "what to write" is next to "what goes in". ⌄ collapses it to the subject line (the count and Commit move onto that line), and the divider between it and the diff is remembered.
- Changes and All Files at the top of the list. All Files lists every file of the working tree (HEAD's tree with the status laid over it: changed files are marked, folders that contain changes have ●, deleted files and the old names of renamed files are struck through in red), in the same three layouts. A changed file shows its diff over the whole file; an unchanged one shows its contents.
- The band above the diff: the side (Unstaged, Staged, All), Show Whole File, whitespace, wrapping, find, and the view options (Show Whole File, Wrap, and the commit message's Summary Only). Images are compared as in History (2-up, swipe, onion skin, difference); SVG can switch to its text.

### The list: one list, or Staged and Unstaged

The ⊟ button above the list switches between Mixed (one list) and the sections of `git status`.

- Mixed: all changed files in one list, where each row's checkbox shows whether it goes into the next commit. The checkbox is the index (stage) state itself; the FE keeps no selection state of its own (a `git add` in the terminal shows up as is).
- Sections: Unmerged (when there are conflicts), Staged and Unstaged. A partly staged file is in both. Each section's header has Unstage All or Stage All, and its rows count only their own side's lines (HEAD → index, index → working tree). Choosing a row switches the diff to that row's side.

| State (Mixed) | Meaning | On click |
| --- | --- | --- |
| ☑ | All working tree changes are staged | Unstage the whole file |
| ▣ | Only partly staged (lines or hunks included) | Stage everything |
| ☐ | Not staged | Stage everything |

- The header row and directory rows also have three-state checkboxes that toggle everything below them.
- The header shows "included / total". Commit cannot be clicked when nothing is included (except with Amend).
- New files (?), deletions and renames are treated the same way. Conflicted files show ⚠ instead of a checkbox, and clicking it opens the merge editor.
- Choose from three ways to show the list: List (paths in one column), Tree (a directory tree, collapsing levels with a single child), File Name (the file name, with the parent directory in faint text).
- A filter field on paths. Helps when hundreds of files change.
- Each row shows +/− line counts and a status mark (M / A / D / R / U), and a Discard button on hover. Space toggles the check of the selected files (several allowed), ⌫ discards (with confirmation).
- Selecting two or more files stacks their diffs on the right (see below).

### Making commits easier to write

| Feature | Details |
| --- | --- |
| Character count | Show how much of the subject is left, with a caution color at 50 and a warning color at 72. A guide line at column 72 for the body |
| Draft | Saved automatically per repository. Not lost until committed. Starts from `commit.template` if there is one |
| Past messages | ⌥↑ / ⌥↓ in the subject field recalls recent messages. ▾ for a list |
| Completion | `Co-authored-by:` (from past authors), `#123` (GitHub issues), Conventional Commits types (`feat:` and so on), the issue number in the branch name |
| Commit ▾ | Commit and Push (⌘⇧↩; Commit and Publish… when the branch has no upstream), Amend Last Commit, Fixup Commit For ▸ and Squash Commit For ▸ (choosing a recent commit fills in a fixup! or squash! subject) |
| Amend | When turned on, fill in the previous message and show "the difference from HEAD" above the diff. Warn if already pushed |
| hooks | Show the progress of pre-commit and other output in a sheet; on failure, keep the output and do not clear the message |
| AI | "Suggest a message" (from the staged diff). See below |
| Reason when disabled | When Commit cannot be clicked, its tooltip says why ("No files are checked", "Write a commit message", "Committing…") |

### The diff on the right: Unstaged, Staged and All

The diff shows one of git's three diffs. The side is one for the whole Working Copy (Unstaged at first) and stays when another file is chosen.

- Unstaged: `git diff` (index → working tree), what isn't going in yet.
- Staged: `git diff --cached` (HEAD → index), the next commit as it is. With Show Whole File, a partly staged file can be read through as it will be committed.
- All: HEAD → working tree. A bar left of each changed line is filled when the line is staged and outlined when it isn't. The core overlays HEAD → index and index → working tree (`working_diff_combined`, `STAGED` in the line's `flags`). A file whose index can't be expressed as "HEAD with part of the changes applied" (a change only in the index that was reverted in the working tree, for example) says so and points to Unstaged and Staged. So does ignoring whitespace.
- A file with nothing on the chosen side says so ("No staged changes in this file").

```
 ƒ fn parse ┄┄┄┄┄┄ ⋯ 56 unchanged lines ┄┄┄┄┄┄ Stage Hunk  Discard Hunk
     57   let a = 1;
 −   58   let b = 2;
 +   58   let b = 20;
 +   59   log(b);
 ┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄ ⋯ 17 unchanged lines ┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄
```

- Unchanged lines between hunks are folded into one row: a dashed line with "⋯ 56 unchanged lines" in the middle and, at the left, the function of the hunk below (as git finds it for the hunk header). There are no other hunk header rows. A hunk that starts at the first line gets such a row of its own, without the label.
- On hover the row offers ↓ 20 lines (below the change above), ↑ 20 lines (above the change below), All, and Collapse once something is open. Clicking the label opens it all. The label stays centered but moves left rather than touch the hunk actions, shrinks to "⋯ 56" and then goes when even that does not fit. When the row is too narrow for all the buttons, clicking the label opens a menu with all of them instead. A right-click on the row always offers them. An opened part keeps its row ("56 unchanged lines shown") to fold it again. Show Whole File opens or closes every part. Which parts are open is kept per file and side while the app runs.
- How it works: `file_diff_folded` takes the opened amounts per part (`GapOpen`: the part's number and how many lines to show from its top and bottom) and returns the part's row as a `HUNK` row whose `old_no` is the hidden line count, `new_no` the shown one, and text the function name.

### Staging lines

Two ways, chosen in Settings > Diff & Merge > Staging lines.

- Select lines, then use the hunk header (the default). The row above each hunk has Stage Hunk and Discard Hunk (only Unstage Hunk on Staged; Stage Hunk or Unstage Hunk by the hunk's state on All). Selecting lines in the hunk (click, drag, Shift for a range, ⌘ to add) turns the label into "2 lines selected" and the actions into Stage Lines and Discard Lines.
- Click the change bar or line numbers. A thin bar left of each block of changes (consecutive − and +) marks it; pointing at it highlights the block and clicking it stages or unstages the whole block. Clicking a line number does that line, and dragging over line numbers does the range when the mouse is released. The band has Stage Lines and Discard Lines for selected lines.

Either way:

- Space stages or unstages the selected lines. On All it then selects the next block of changes (in the next file when several are stacked), and nothing after the last one; the buttons, the change bar, line numbers, the checks and the right-click menu select nothing afterwards. J / K select the next / previous block of changes, ⌥J / ⌥K go to the next / previous file.
- The right-click menu on a line has the selected lines, its hunk and that line, each with Stage (Unstage) and Discard.
- Staging one side of a replaced line works as in `git add -p`: only the added line puts both the old and the new line in the index; only the removed line takes the old line out.
- Ignoring whitespace stops staging and discarding lines (the lines don't show the contents as they are).
- Discarding lines and hunks needs no confirmation and can be undone, as Discard Lines did; discarding a file asks first.
- Including everything is the same as `git add`, and excluding everything the same as `git reset` (for new and deleted files). Other states are written by rebuilding "which changes applied to HEAD make up the index" (`set_rows_staged`, and `stage_rows` for Unstaged and Staged).

### Several files at once

Selecting two or more files in the list stacks their diffs on the side chosen, as History does with a commit's files.

- Each file has a header row (path, status mark, +/− counts) that sticks to the top while its lines scroll by. Clicking it folds the file; its ⋯ has Stage (Unstage) and Discard…. Files with nothing on the chosen side are left out.
- Unchanged parts, the hunk header actions, the bars and the right-click menu work in every file; the core joins the files' diffs into one view (`WorkingDiff::stacked_view`), and the FE maps a row back to its file and line before staging.
- Settings > Diff & Merge > Files to open together (5, 10, 20, 50, 100; 20 by default) caps how many are shown; past it, the band says "(showing the first 20)". The same setting decides how many of a commit's files History shows open.

## 7. History's right column

### Reading the whole message

- Stop collapsing at 16 lines; show the whole message by default. The boundaries between the top (details), middle (changed files) and bottom (diff) of the right column can be dragged, and their positions are remembered.
- A "⤢" at the top right of the details pane: click it to expand only the details to fill the right column (click again to restore).
- The body can be selected, copied and searched (when the right column has focus, ⌘F searches inside it).

### A diff view like a GitHub PR

In addition to today's "choose a file to show only its diff", offer a view that "stacks all files vertically".

```
┌ Changed files (tree) ┬ Diff (all files stacked) ──────────────────────────────┐
│ ▾ src                │ ▾ src/lib.rs                       +12 −3  ☐ Viewed  ⋯ │ ← headers stick to the top
│    lib.rs   +12 −3   │   @@ fn main @@                                        │
│    main.rs  +1  −0   │   …                                                    │
│ ▾ docs               │ ▾ src/main.rs                      +1 −0   ☐ Viewed  ⋯ │
│    design.md +40     │   …                                                    │
│ 3 files +53 −3       │ ▸ Cargo.lock (collapsed: generated file)  +210 −180    │
└──────────────────────┴────────────────────────────────────────────────────────┘
```

- Clicking a file in the tree on the left jumps to it. The tree's selection follows scrolling.
- Each file can be collapsed. Selecting a commit shows its first files open, as many as Settings > Diff & Merge > Files to open together (20 by default); a file with more than 1000 changed lines stays collapsed.
- Marking a file "Viewed" collapses it and puts a ✓ in the tree. Remembered per commit (for reviews that span several commits).
- The header's ⋯: blame, file history, open the contents as of this commit, open in the editor.
- How it works: the core takes the diffs of all files once and holds them (`StackedDiff`; taken in parallel when there are many files), and builds a view that joins "a file header row (`DiffRow::FILE`) + each file's rows" into one. The strings keep sharing the file contents. Collapsing and expanding only rebuild the view. The Metal machinery of the diff view works as is. On linux, the time from choosing a commit to the diff appearing is the same as with one file at a time (p50 15–16 ms).
- The single-file view (today's) stays, chosen with a switch in the header.

### When several commits are selected

| Selection | What is shown |
| --- | --- |
| A contiguous range (⇧-click, on a single first-parent line) | The diff from the parent of the oldest to the newest (the same as the squashed result). On top, "5 commits · 2 authors · 3 days · +120 −40" and the list of included commits (click one to show it alone) |
| Two (⌘-click) | The diff between the two (A..B). ⇄ swaps the direction, and "from merge-base" (A...B) can also be chosen |
| Three or more, scattered | Group each commit's diff by file (under the file header, a subheading says which commit the change is from) |

- Right-click while selected: cherry-pick (keeping the order), revert, squash (when contiguous), copy the IDs together, save as a patch.
- When the ends of the range span a merge, treat it as a first-parent range and say so.
- How it works: the core's `Selection::of` follows the first-parent chain in the History graph, and `selection_diff` builds the diffs of all files with the backend's `changes_between` (the tree diff between two commits). When scattered, each commit's diff is laid out under a "path — short ID" header, ordered by path and then oldest first.

## 7a. Patches

- Saving: History's context menu (one commit, or the selected commits, oldest first) and Commit > Save as Patch….
  A sheet chooses the format, one file per commit (`0001-subject.patch`, git's default) or one mbox file, a cover
  letter and the version (`-v`); the rest follows git's `format.*`. One file per commit asks for a folder (files with
  the same names are replaced), one mbox for a file name. Finder then shows the files. Merges can't be saved (git
  skips them), so the item is disabled for them.
- Applying: Repository > Apply Patch…, or dropping .patch, .diff, .mbox or .eml files on the window. A sheet shows
  each patch's subject, author and files with their line counts, whether it applies as is, and the options: for mail,
  3-way merge (starting from `am.threeWay`, off as in git); for a plain diff, staging (`--index`) and 3-way merge.
  Mail becomes commits on the current branch (`git am`); a diff goes into the working tree (`git apply`).
- When am stops, the status bar shows "Applying patches to main · step 1 of 3", the patch's subject and
  why: it doesn't apply (with Retry with 3-Way Merge when 3-way wasn't tried), it has no changes (a cover letter:
  Skip it), or it has conflicts (resolve them in Working Copy, then Continue). Skip and Abort work as in a rebase.
- Undo: applying mail is one operation, recorded once it finishes; a diff is undone by putting back the files it
  changed.

### Folding merges

Any merge in History can be folded: the commits it brought in are hidden, and the merge's dot gets a "+N" badge with
their number. A merge whose commits are all shown through another branch has nothing to fold.

- **One merge.** Click the badge to show its commits again; a merge's context menu always has Fold Merged Commits or
  Show N Merged Commits; with the merge selected, ← folds it and → opens it, as in a tree. Opening a merge keeps the
  merges inside it folded until they are opened too.
- **All merges.** The display menu's Fold All Merged Commits and Show All Merged Commits set every merge at once and
  forget the ones folded or opened one by one. It is a command, not a mode that the single merges sit on.
- **Kept per repository.** The fold is kept in `.git/amonhen/fold.json` (beside `undo.json`; the core reads and writes
  it with `foldState` and `setFoldState`), so it comes back the next time and is the same in every front end and
  over SSH. History's edit mode shows every row and leaves the fold as it was.

### History's edit mode

Editing commits happens in one mode instead of one menu item per git command, so what will change is visible before
anything does. The mode works on History itself: the rows stay as they are, so the graph, labels and details pane are
there while deciding.

- **Entry.** "Interactive Rebase from Here…" on a commit's context menu starts editing from that commit up to HEAD. The
  shortcuts Edit Message…, Squash into Previous…, Drop… and Combine N Commits… (several selected) start it with that
  change already made. Dragging a commit in History starts it with the commit moved when dropped between rows,
  squashed into a commit when dropped onto it (moved right above it and marked squash), or marked drop when dropped
  outside the window (not when the drag is cancelled with Esc); inside the edit, the same drags change the range in
  place. Dropping onto a row highlights it; between rows, a line shows where it goes. The dragged commit is
  carried as its own row (graph, labels, subject and author), its place is left empty, and rows it can't be dropped
  among (off the editable line, or every row when the commit isn't on it) are dimmed. These items are shown only
  for commits the mode can edit (on HEAD's first-parent line, not merges; Squash into Previous… when the older commit
  is one, Split… before the first merge); other items that can't be used are grayed out with the reason in a tooltip.
  The menu runs copy, create, move, rewrite, pick, export, then fold, like the sidebar's.
- **History while editing.** History shows the current branch with every row (not folded, not limited to search
  matches; the scope menu can't be changed) and goes back to how it was when editing ends. Rows outside the range,
  including the commits a merge brought in, are dimmed with their graph. Actions that move HEAD or the working tree
  (Pull, Merge, Rebase, Pop, Switch Branch, Commit, Apply Patch, Undo) are grayed out until Apply Changes or Cancel.
- **Rows.** Each row in the range has an operation mark at the right end with git's word: pick, reword, squash (the
  message can be edited, starting from both messages), fixup (keeps the older message), drop (the subject is struck
  through) or edit (stops to change files). Clicking the mark lists the choices with what each does; with a row
  selected, the keys p, r, s, f, d and e choose one; double-click edits the message, and a reworded row shows its new
  subject. The right-click menu has the same choices. Rows are dragged within the range into a new order, drawn in
  place.
- **Range.** A line with a grip under the oldest row in the range is dragged down to take in older commits on the
  first-parent line, or up to leave them out again (only rows still picked in their place can leave).
- **Apply.** The status bar shows a summary ("Changes: reordered, 1 combined, 1 dropped") with Cancel and Apply
  Changes, which can’t be pressed while there is nothing to change. Nothing changes until Apply Changes, which runs
  one rebase from the core's `plan` (every commit in its new
  order with its action, the messages fed to git's editor in the order git opens it). One Undo puts it all back.
  Under the summary, the core's `rewritePreview` says which stacked branches move with it or stay and why, which
  branches are already pushed (and will need Force Push), and which commits are expected to conflict; those rows'
  marks turn orange. When a rebase stops on a conflict, it's resolved in Working Copy (with the merge editor) and
  continued as any rebase. "Also move the stacked branches", shown when there are stacked branches, decides for this
  edit only (it starts from `rebase.updateRefs`). The Rebase sheets draw the branch now and after the rebase like
  History (the replayed commits as A′, the labels that move with it in green, the ones that stay on the old commits)
  with the same checkbox; switching it redraws the picture. `amonhen rewrite-preview` prints the same.
- **Merges.** The mode takes the first-parent line past merges too. When the range has a merge, the rebase uses git's
  `--rebase-merges`: git writes the todo with its merges, and only the commands of the edited commits are changed, so
  merges and the commits they brought in are recreated as they were. A merge's row has no mark (it's kept), rows can't
  be dragged across a merge, and the commit right above a merge can't be combined with it. Split stays a separate item
  on the context menu (it stops so the changes can be committed in parts).


## 7b. Shallow clones

A clone made with `--depth` or `--shallow-since` (in the Clone sheet, Recent history only, 7c) has only the newest
part of the history. Only shallow clones show any of the following.

- After History's last row, a band says "Older history isn’t fetched (shallow clone)" with Fetch More, a pull-down
  of 100, 1,000 or 10,000 more commits and Other…, which asks for any number (`git fetch --deepen=<n>`), and Up to a Date…, which asks for a date and fetches
  the commits made after it (`--shallow-since`), and Fetch All (`--unshallow`). They run like Fetch: progress in the
  toolbar and Activity, a spinner in the band, failures in the status bar. History then reads the older
  commits. Nothing is recorded for Undo: they only add history. The band is hidden while only the commits matching a
  search are shown.
- In the graph, a commit at the boundary ends with a short dotted line going down: it has parents that aren't
  fetched.
- In the right column, such a commit's Parent row shows the parents' IDs dimmed (they can't be selected) with "(not
  fetched)", and Go to Parent has nowhere to go.
- `amonhen log` ends with a line saying older history isn't fetched, and the core's `deepen` (`commits` or `since`)
  and `unshallow` commands are there for `amonhen run`.
- The sidebar's History row has a small ✂ mark (its tooltip says older history isn't fetched), and Repository
  Settings > Fetching and Folders has the same Fetch More and Fetch All (4.5).

## 7c. Partial clones and sparse checkouts

A large repository may be cloned without file contents (a partial clone, `--filter=blob:none`) or have only some
folders checked out (a sparse checkout); File > Clone… can make both (the Clone item below). Only such repositories
show the rest of the following; changing them is on Repository Settings > Fetching and Folders (4.5). The sidebar's
marks for them are left out of a row whose title they would truncate (they stay in its tooltip), and come back when
the sidebar is wider.

- Clone: File > Clone… has Download: Everything (the default, a plain `git clone`), File contents when needed
  (`--filter=blob:none`; good for large repositories, contents are fetched when a diff or file needs them) or Recent
  history only (`--depth`, with 1, 100, 1,000 or 10,000 commits beside it, or Other… for any number; older history can be fetched later, 7b), each
  with one sentence of help. Treeless clones (`--filter=tree:0`) aren't offered. Check out only some folders clones
  with `--sparse` (only the top-level files) and right after the clone asks for a folder from HEAD's tree with the
  picker of Fetching and Folders; canceling leaves only the top-level files, and folders can be added there later. It
  is disabled with ⚠ and the version found below git 2.27. A server that doesn't support filters makes an ordinary
  clone (git's warning stays in Activity's output). `amonhen clone` takes `--filter=<spec>`, `--depth <n>` and
  `--sparse`.
- Partial clone: the sidebar's History row has a small cloud mark with the filter in its tooltip. Diffs fetch the
  contents they need in one go. Before a History search with `contents:`, the app counts the contents it needs that
  aren't fetched yet (the files each commit within the search's `path:` and dates changed, before and after; only
  trees are read), and a sheet asks first with that number ("This search fetches 8,249 file contents not fetched
  yet", Search / Cancel); they are then fetched in one go (git alone would fetch them one at a time). Past 50,000 it
  stops counting and fetches nothing: the sheet asks to narrow the search with `path:`, `after:` or `before:`, or to
  fetch all contents (Open Fetching and Folders / Cancel). Fetching that many by ID doesn't finish: git's own
  handling of the list grows with its square (on linux, 640,000 took 128 seconds before anything was sent), while
  Fetch All Contents fetched all of linux again in 204 seconds. Fetching in one go needs git 2.29, to fetch them
  without telling the server what is already here (servers such as GitHub send nothing otherwise); with older git,
  git fetches them one at a time as it reads them. Once all contents are fetched (the filter removed), nothing is
  counted, and fetching a content later doesn't write the filter back.
- Sparse checkout: the sidebar's Working Copy row has a small folder mark, and Working Copy says "Only some folders
  are checked out (2)" above the list of changes; clicking it opens Fetching and Folders. In a commit's diff, a file
  in a folder that isn't checked out has Show in Finder, Open in Editor and Open with Default App disabled, with "This folder isn’t
  checked out".
- git maintenance: Fetching and Folders' switch registers the repository (`git maintenance start`) or unregisters it.
  git then prefetches (into `refs/prefetch/`, which History doesn't show) and writes the commit-graph every hour, so
  the app's own commit-graph writing (Settings > Performance) leaves a registered repository alone. Unregistering
  also removes the `maintenance.auto=false` that start wrote, so git's automatic maintenance after commands runs
  again.
- `amonhen status` adds one line for them (`shallow clone · partial clone (blob:none) · sparse checkout (2
  folders) · git maintenance`), and the core's `repositoryForm`, `fetchAllContents`, `sparseCheckout`,
  `disableSparseCheckout`, `treeFolders` and `maintenance` (`on`) commands are there for `amonhen run`.

## 7d. Archives

- Commit > Export Archive… exports the selected commit (or HEAD), and so do History's commit menu and the menus of
  branches, remote branches and tags in the sidebar (`git archive`).
- A sheet chooses the format (zip, tar.gz or tar; zip by default on macOS, tar.gz on Linux, then the last one used), the
  top folder inside the archive (`<repository>-<tag, branch or short ID>`, or none) and, if wanted, one folder picked
  from that commit's tree. `.gitattributes` decides what is left out. In a partial clone it says how many contents
  are fetched first and asks. Then a save panel chooses the file, and Finder (the file manager) shows it.

## 7e. Bundles

- Repository > Save Repository as Bundle… saves HEAD and every branch and tag; Save as Bundle… on a branch, remote
  branch or tag in the sidebar (or on several selected) saves those. git can clone or fetch from the file.
- A sheet chooses all history or only the commits after a tag, branch or commit the receiver already has. Then the
  app checks: nothing to save, a shallow clone that lacks the history (refused), or contents a partial clone fetches
  first (asked). A save panel chooses the `.bundle` file, and Finder (the file manager) shows it.
- Cloning: the Clone sheet's URL takes a bundle file (typed, or Choose Bundle…). The Download choice is off for a
  bundle, a bundle without HEAD shows Branch: to choose what to check out, and a bundle of only the commits after
  others is marked as one that can't be cloned.
- Fetching: Repository > Fetch from Bundle… picks a bundle file, lists its branches and asks the name to fetch them
  under (`refs/remotes/<name>/*`, from the file name by default; not an existing remote's). Tags aren't fetched. A
  repository that lacks the commits the bundle builds on stops with the reason.

## 7f. Submodules

- The sidebar's Submodules group lists them with marks at the right: not checked out (the name dimmed), at another
  commit than the one recorded, changes inside, in conflict. The tooltip has the URL and the branch it follows.
- A submodule's menu: Update (git's default: the recorded commit, nested submodules left alone), Update with Options… (a sheet to
  also update the submodules inside it, or use the latest commit of the branch it follows), Open in New Window,
  Edit URL…, Branch to Follow… and Remove…. Remove asks whether to delete the repository data in `.git/modules` too
  (off: kept, as git does, so adding it again brings back commits not pushed).
- The group's menu: Update All, Update with Options…, Sync URLs and Add Submodule… (URL, folder from the URL by default,
  branch to follow if any). The Repository menu has Add Submodule… and Update Submodules… too.
- A submodule that keeps its repository data in its own folder (cloned by hand, then added) has Move Repository Data
  into .git/modules (`git submodule absorbgitdirs`). The group's menu has Run in Each Submodule… (a shell command in
  each one's folder, `--recursive` if chosen; the output is in Activity).
- The Clone sheet has "Check out submodules too" (off by default, as in git).

## 7g. Subtrees

- Shown only when this machine's git has `git subtree` (some builds leave it out). The sidebar's Subtrees group lists
  the folders added with it; the tooltip has the repository and branch used last and whether the last import was
  squashed.
- A subtree's menu: Pull… (merge the branch into the folder; conflicts stop like a merge), Push… (send the folder's
  commits to a branch) and Split… (a new branch with only the folder's history). Pull and Push start from the
  repository and branch used last, and Pull from the squash chosen last.
- The group's menu and the Repository menu have Add Subtree… (repository, branch or tag, folder from the URL by
  default, and Squash, off as in git).

## 8. Resolving conflicts (the embedded merge editor)

### Flow

1. When a merge, rebase, cherry-pick or stash pop produces conflicts, show the row in the status bar, switch to Working Copy and select the first conflicted file, which opens the merge editor. No alert.
2. Working Copy lists the conflicted files (⚠) on the left and shows the selected one's merge editor on the right. Not a separate window; it can only be popped out with Open in a Separate Window (the button at the right of the editor's bar).
3. When everything is resolved, Continue on the bar is highlighted. For a rebase, Continue moves on to the next commit, and if there are new conflicts it goes straight on to open the next file.
4. Abort from the bar at any time (it stays in the oplog, so Undo can also revert it).

### Editor layout

```
 2 of 3 left  ∧ ∨  ✨ Magic Merge                              …  ⧉  ⚙  [Save & Mark Resolved]
┌ ■ main  current branch ─┬───┬ Result  saved to the file ───┬───┬ ■ topic  being merged in ┐
│                         │   │                              │   │                          │
│  ours lines             │ › │ ⚠ Press a circle on the      │ ‹ │  theirs lines            │
│                         │   │   bands, or drag a side here │   │                          │
│  ours lines (taken)     │ ‹ │ 1▌ours lines                 │ ‹ │  theirs lines (taken)    │
│                         │   │ 2▌theirs lines               │   │                          │
└─────────────────────────┴───┴──────────────────────────────┴───┴──────────────────────────┘
```

- The column headings name each side by the operation in progress: during a merge the current branch and the branch being merged in; during a rebase the branch being rebased onto (git's ours) and your commit being rebased; during a cherry-pick or revert the current branch and that commit (the core's `mergeSides` gives the names and roles). The left side is blue and the right side purple everywhere.
- Result shows no conflict markers. An unresolved conflict is a dashed box in its place; saving with conflicts left writes the markers back.
- The bands between the columns connect each conflict with its place in Result, with a round button in the middle. Before a side is taken, its arrow points at Result and pressing it puts that side in. Taken sides are added below what is already there, so pressing both decides the order. A taken side's circle is filled and its arrow points back at its column; pressing it takes that side back out (with nothing left, the box comes back). ⌥⌘← and ⌥⌘→ do the same for the selected conflict.
- A side can also be dragged from its column into Result. A line and a label show whether it goes above or below what is already there. Dragging a taken group within Result reorders it, and dragging it back to its column takes it out.
- Lines put in Result carry a mark in the colour of where they came from (grey for Magic Merge and AI), numbered when a conflict has two.
- Result can be edited directly (`NSTextView`, with the OS's standard Japanese input). Undo also undoes taking and removing sides.
- The … menu holds Resolve with AI, Explain with AI, Use Base for This Conflict and Show Base Column (when the file has a common ancestor), and Save. ⧉ is Open in a Separate Window.
- Vertical scrolling of the three columns is kept in sync, aligning the conflicts (differences in line counts are absorbed by the bands).

### Magic Merge (clean up automatically)

The equivalent of JetBrains' "Apply non-conflicting changes" and "Resolve simple conflicts". Pressing ✨ applies the following in order; what was applied stays, with its band in a fainter color (each can be reverted one at a time).

1. Take all non-conflicting changes (places only one side changed).
2. Where both sides made the same change, keep one.
3. Conflicts that differ only in whitespace or line endings keep Current's side.
4. Conflicts that changed different words within the same line get a word-level 3-way merge (word boundaries are the same as the diff view's word diff).
5. Where both sides only added lines such as imports at the same place (`import`, `use`, `#include`, `require(` and the like) and the ordering conflicts, put both (Current's first, a line both added only once).

- Only 1 and 2 are applied automatically when a file is opened (can be turned off in settings). The number of remaining conflicts is shown in the list and the tab.
- The rules are computed in the core (`magicMerge`, one conflict at a time). Word-level merging and the checks are pinned down with tests.
- For the whole file, Working Copy's bar above the editor has Take Current File, Take Incoming File and Mark Resolved.
- Conflicts left after Magic Merge can get a resolution suggested by AI (chapter 9), from Resolve with AI and Explain with AI in the editor's … menu.

## 9. AI (translation, explanation, message suggestions, conflict resolution)

| Where | Purpose (control) | What it does |
| --- | --- | --- |
| History details | Translate Commit Message (Translate at the end of the subject, shown while the pointer is over the details; View > Show the Message Translated, ⌃⌘T, Alt+T in GTK4; the details' context menu or View Options) | Translates the subject and body (not the trailers) into the language from settings and shows the translation where the message is. A line above the subject says what translated it (or Translating…, or the error) with Show Original, which goes back, as does ⌃⌘T (in GTK4 the button at the end of the subject also becomes Show Original; macOS hides it while translated); an AI's answer streams in place. Moving to another commit goes back to the original. Nothing is added to the top right of the details. Done with Apple Translation or the AI, as Settings > AI says |
| History details | Explain Commit (AI: Explain This Commit in View Options) | Summarizes "what changed and why" and "places likely affected" from the commit's diff and message. With several selected, the whole range |
| Working Copy | Suggest Commit Message (✨ next to Commit) | Suggests a message from the staged diff (matching how the repository has written them before) and puts it straight into Summary (the first line) and Description (the rest) as it streams, with no window; Description opens if it was folded. The fields are read-only meanwhile, the count shows Suggesting…, Commit can't be pressed, and ✨ becomes Stop, which goes back to the message before. The message before comes back with one ⌘Z (Ctrl+Z in GTK4). ✨ again on the same suggestion asks again without the cache |
| Create Pull Request | Suggest Title and Body (✨ next to the title) | Writes the title and body from the commits' messages, the diff from where the branch forked, the chosen template (keeping its headings) and the last merged pull requests (as examples of how the repository writes them), and puts them straight into the fields as they stream. Only when pressed. The fields are read-only meanwhile, the count shows Suggesting…, Create can't be pressed, and ✨ becomes Stop, which goes back to the text before (so does closing the sheet). The text before comes back with one ⌘Z. ✨ again on the same suggestion asks again without the cache. macOS only for now |
| A diff hunk | Explain Hunk (✨ Explain on the hunk's header while the pointer is on it, next to Stage Hunk and Discard Hunk; or Explain This Hunk with AI on the hunk's context menu) | Just that hunk |
| Merge editor | Resolve Conflict (Resolve with AI) | Suggests a resolution for the selected conflict (see "Conflict resolution" below) |
| Merge editor | Explain Conflict (Explain with AI) | Explains what each side of the selected conflict is trying to do |
| AI pane (macOS) | Question (New Conversation, then a question) | Answers a free question about the repository, reading its files as needed (the Question prompt) |

### The AI panel: follow-up questions and Claude Code

Explanations (of a hunk, a commit or a conflict) and conflict resolutions open as a conversation in the window's
AI pane, beside the main view, not in a window of their own.

- Settings > AI (Show conversations in) chooses where the pane goes: Right Column (the default) or Floating Card (a
  card in front of the window, at its bottom right at first; dragged by its header, resized from its edges, and
  collapsed with − to a small AI pill that can also be dragged and opens the card again). The card and the pill are
  child windows of the repository window: they can go past its edges, move with it, and stay in front of it (not of
  other apps). The card's place is kept per window, as an offset from the window, and its size across windows. The
  Conversations menu switches between the two too (the same setting).
- The right column is an inspector: the toolbar splits at its edge like Xcode's, the main toolbar's items that no
  longer fit go into its » menu, and over the column sit the conversation's name, Conversations (the menu), New (a new
  conversation) and AI (show or hide), which stays at the toolbar's right end while the column is hidden. The column's
  width is remembered. When the window is see-through (Settings > Appearance), the column is too (on macOS 26 its glass
  is made clear).
- View > Show AI (⌥⌘0, also the AI toolbar item) shows and hides the pane. Each window (tab) has its own pane and
  keeps its last twenty conversations, listed newest first in the Conversations menu with how long ago they started; a
  new explanation starts a new conversation and shows it. Close Conversation in the menu, or Use, removes one, and
  the pane hides when none is left. On a floating card the same controls are on its header.
- Conversations are kept on the Mac per repository (local repositories only), the latest twenty, in
  `~/Library/Application Support/Amon Hen/conversations`, and come back when the pane is opened again, even after the
  app is quit. A follow-up to a kept conversation is sent with the prompt it started with, its attached files and the
  questions and answers so far. Close Conversation deletes one, and Delete Saved Conversations… in Settings > AI
  deletes all, after a confirmation since it can’t be undone. Use isn't offered on a conversation opened again.
- New Conversation starts an empty one: its first question goes as a free question about the repository (the
  Question prompt in Settings > AI). Opening the pane with no conversation starts one too.
- It is laid out like common AI chats: questions are right-aligned bubbles (for an explanation the first is what was
  asked for and the files sent with it, such as Hunk Explanation · load.rs), answers are drawn as Markdown under them
  (redrawn about four times a second while streaming), and the question goes in a rounded box at the bottom with +,
  the model (Claude Code and Codex can switch it there) and Send, which becomes Stop while an answer is coming. While
  waiting, a line says what the AI is doing (Thinking…, or Reading load.rs… when Claude Code reads a file). Each
  answer has Copy; the last one also has Regenerate, Continue in Claude Code and Use where the request has one. These
  buttons show under the last answer and under an earlier one while the pointer is on it.
- + in the question box attaches things to the next question: the selected commit (its message and diff, while
  History is shown), Working Copy Changes (the staged and unstaged diff) and Files… (text files of the repository).
  They show as chips above the question (✕ removes one) and under the question once it is sent, and stay with every
  later question of that conversation.
- The AI sees the source: an explanation of a hunk sends the whole file it is in (after the change in History, the
  working tree's in Working Copy) with every question of that conversation, and Claude Code and Codex run in the
  repository with only reading allowed (Claude Code's Read, Grep and Glob; Codex's read-only sandbox), so follow-ups
  can look at other files. Apple Intelligence gets the file when it fits and can't read others. Because files are
  sent now, the first use in a repository is asked again, with a note that the AI can read its files.
- Outside a repository window (Try in Settings > AI, the merge editor and the File History and Blame tabs), the
  conversation opens in a small window.

- A field under the answer asks a follow-up. The earlier questions and answers are sent with the original prompt
  (the CLIs are started without a session, and Apple Intelligence has none), so it works the same with every AI, and
  the cache keeps working per question. Return sends, ⌥Return or ⇧Return adds a line, and Use (Put in Result)
  moves to ⌘Return (Ctrl+Return in GTK4). Regenerate asks the last question again without the cache, and Use takes
  the last answer. A follow-up to a resolution keeps the JSON format, so Put in Result
  takes the revised suggestion. A follow-up that fails is left out of the conversation and put back in the field.
- Continue in Claude Code (when Claude Code is found and the repository is local) opens Terminal at the repository
  with an interactive Claude Code, its first message being the last prompt, the last answer and a note to
  summarize and wait. It runs a `.command` file (no Automation permission needed) that removes itself and the
  context file when it starts; GTK4 runs the same script with `sh` in the desktop's terminal (the ones Open in
  Terminal tries). That Claude Code reads the repository and uses tools under its own permission
  settings, unlike the panel, and uses the CLI's default model.

### Conflict resolution

- Magic Merge goes first; AI gets only the remaining conflicts. Do not hand AI what can be decided mechanically (faster, and no errors creep in).
- What is sent: the selected conflict's Current, Incoming and Base text and the file's path (the variables `{{ours}}`, `{{theirs}}`, `{{base}}` and `{{path}}`); not the whole file, though Claude Code and Codex can read the repository's files.
- The response format is fixed (resolved text per conflict and a short reason, as JSON). A response with the wrong shape or the wrong number of conflicts is discarded and reported as an error.
- The suggestion and its reason are shown in a panel over the window (Regenerate asks again, Copy). Result doesn't change until Put in Result, which replaces that conflict; ⌘Z puts it back. Nothing is marked resolved by it.
- If a suggestion still contains conflict markers (`<<<<<<<` and so on), it is discarded with an error and can't be put in.

- The backend is a local CLI: either Claude Code (`claude -p --output-format stream-json --verbose --include-partial-messages --tools "" --no-session-persistence`, started in an empty temporary directory so it does not read the repository's CLAUDE.md) or Codex (`codex exec --json --sandbox read-only --skip-git-repo-check -`), chosen in Settings > AI. A CLI that is found is never used on its own: the AI to use starts as Apple Intelligence where it is available (nothing leaves the Mac), otherwise Don't Use, and the AI buttons don't appear until one that is available is chosen. Not split per purpose; one for everything.
- Both are started as child processes; the prompt and diff are passed on standard input, and the streamed JSON is read. The app does not manage keys; that is left to the CLI's login.
- Apple Intelligence (on-device, macOS 26 with Apple Intelligence on) uses the Foundation Models framework directly: nothing leaves the Mac, so there is no per-repository question, but it reads only about 4,000 tokens, so the longest variable (usually the diff) is cut to fit. Good for translations and short explanations; Claude Code or Codex for large commits and resolving conflicts.
- Apple Translation (the Translation framework, macOS 15 and later) translates commit messages without an AI and without leaving the Mac. Its session comes only from SwiftUI's `translationTask`, which also asks to download a language the first time, so a small invisible SwiftUI view sits in the commit details. The message is split into the subject, paragraphs and list items (wrapped lines joined into one, since translating line by line breaks sentences); indented and fenced code is left as it is; on macOS 26.4 and later, inline code, paths, commit IDs and URLs are marked not to be translated. The source language is detected; a message already in the target language is not translated. It follows no instructions, so Prompts by Purpose doesn't apply, and the whole translation arrives at once.
- The model is remembered per CLI, chosen from a pop-up (CLI default; Claude Code: Haiku 5.5, Sonnet 5.5, Opus 5.5, Fable 5.1; Codex: the models listed in `~/.codex/models_cache.json`; Other… for any name), and passed with `--model` (`-m` for Codex). Claude Code starts from the fast `claude-haiku-5-5`.
- Started with tools disabled (no available tools for Claude Code, a read-only sandbox for Codex), because explanation and translation never need to write files or run commands. Check the exact flag names against `--help` of the local version at implementation time.
- Calls are confined to the `Assistant` trait in a small crate outside the core (`amonhen-assist`), with one implementation per CLI. Output parsing is kept small and separate per CLI, and checks the version (the shape of Codex's `exec` events changes easily). Process spawning is injected from `Platform` (even for repositories on an SSH host, the CLI runs locally).
- When the chosen AI isn't available (the CLI isn't found, Apple Intelligence is off), the buttons are hidden; Settings > AI says why (Not found, with what to install, or the reason Apple Intelligence can't be used).

### Prompt settings (Settings > AI > Prompts by Purpose)

The prompt can be edited per purpose (Translate Commit Message, Explain Commit, Explain Hunk, Suggest Commit Message, Suggest Pull Request (macOS), Resolve Conflict, Explain Conflict).

- Each purpose has a built-in default prompt, and only edited ones are saved. The purposes are tabs (a segmented control with short names: Translate Message, Explain Commit, Explain Hunk, Suggest Message, Suggest PR, Resolve Conflict, Explain Conflict), and the selected one's prompt is edited in place in a monospaced text area under them, saved as it is typed; text equal to the built-in prompt removes the file. Under it: the variables, Customized (while it is edited), Restore Default and Try.
- A prompt is a template with substitution variables. The available variables are listed per purpose, and unknown variables are an error (`{{diff}}`, `{{message}}`, `{{files}}`, `{{language}}`, `{{path}}`, `{{hunk}}`, `{{base}}`, `{{ours}}`, `{{theirs}}`, `{{recent_messages}}`).
- The response format (the JSON shape) is decided by the app and cannot be changed by editing the prompt. It is appended to the end of the prompt automatically.
- Try sends the current prompt (the edited one if any) with a sample diff and message and shows the reply (without the cache).
- Saved in `~/Library/Application Support/Amon Hen/prompts/<purpose>.md` (editable by hand, portable with dotfiles). If the repository has `.amonhen/prompts/<purpose>.md`, that takes precedence (to match how a team or repository writes things). Which one is in use is shown in Settings and in the button's tooltip. Since repository prompts also come along with clones, show their contents for confirmation the first time they are used and whenever they change (the permission is remembered by repository and prompt hash).
- The cache key also includes a hash of the prompt contents (edits trigger a refetch).
- Before sending, show what will be sent (diff size, number of files), and allow Don't Use in This Repository per repository. Disabled by default. Forget Per-Repository Permissions in Settings > AI clears these answers without a confirmation, since the next use only asks again, and says so next to the button.
- Results are shown as they stream, and stored in the persistent cache keyed by commit ID + kind + language + CLI + model + prompt hash (shown instantly the second time).
- Large diffs are trimmed to the list of files and line counts + the diffs of the visible files.

## 10. Activity (internal operations, history, performance)

Window > Activity (⌥⌘A). Also opens from the toolbar spinner. One for the whole app, not per repository (repositories can be filtered on the left).

| Tab | Details |
| --- | --- |
| Operations | Running and finished operations. The git command line, start time, duration, exit code, standard output and error. Running ones show progress (bytes received for fetch and clone) and can be cancelled. Failed ones are red, and the bar notification jumps here |
| History | The operation log (oplog). Operation name, HEAD before and after, changed refs. Choose a row and Undo to Here |
| Performance | Histograms and latest values of input-to-display time (History scrolling and selection, showing diffs), dropped frames, time per core Intent, memory of History chunks, persistent cache hit rate. Shows the same values as `FrameProfile` and os_signpost |
| Events | FSEvents notifications, status recomputation, traffic with the daemon (over SSH) |

- The core records operations and measurements in a ring buffer (with a size limit), and the FE reads it only while Activity is open (no drawing cost when closed).
- Right-click to export as JSON (for bug reports and comparing measurements).

## 11. Menus

Make every operation available from the menus. Shortcuts do not follow other clients; they follow our own consistent rules.

| Modifier | Operations assigned |
| --- | --- |
| ⌘ + key | macOS standard (⌘N, ⌘T, ⌘O, ⌘W, ⌘F, ⌘G, ⌘Z, ⌘,), plus switching views (⌘1 Working Copy, ⌘2 History, ⌘4 Stashes, ⌘5 Reflog; ⌘3 is unused), Refresh (⌘R), Commit (⌘↩), Repository Settings (⌘;) |
| ⌃⌘ + letter | Syncing with remotes (Fetch, Pull, Push) and Clone (⌃⌘C); Show Sidebar (⌃⌘S) is macOS's |
| ⌥⌘ + letter | Local writes (Stash, Pop ⌥⌘⇧S, New Branch, New Tag, Merge, Rebase, Undo ⌥⌘Z), plus Filter Branches (⌥⌘F), Activity (⌥⌘A) and Go to Parent / Child (⌥⌘↓ / ⌥⌘↑) |
| ⌘⇧ + letter | Opening and finding (Quick Open, Find in History, Switch Branch, Go to HEAD, Repositories), plus Commit and Push (⌘⇧↩) |
| No modifier | Only when a list or diff has focus (Space, `D`, `J`, `K` and so on) |

- Use the initial letter (F for Fetch, P for Push). When initials collide, the more frequently used one gets it.
- macOS's "Keyboard > Keyboard Shortcuts > App Shortcuts" can change shortcuts by menu name, so the app has no screen for editing them.
- The menu bar of the macOS app (items from `crates/commands` keep its sections; the rest are the standard ones):

| Menu | Items |
| --- | --- |
| Amon Hen | About Amon Hen; Settings… ⌘,; Services ▸; Hide Amon Hen ⌘H, Hide Others ⌥⌘H, Show All; Quit Amon Hen ⌘Q |
| File | New Tab ⌘T, New Window ⌘N, Open… ⌘O, Quick Open… ⌘⇧O, Clone… ⌃⌘C, Open Recent ▸; Close ⌘W |
| Edit | Undo ⌘Z, Redo ⌘⇧Z (text edits and settings pages, not git operations); Cut, Copy, Paste, Select All; Find… ⌘F, Find Next ⌘G, Find Previous ⌘⇧G, Find in History… ⌘⇧F |
| View | Working Copy ⌘1, History ⌘2, Stashes ⌘4, Reflog ⌘5; Refresh ⌘R, Rebuild History, Verify Signatures Again; Show Sidebar ⌃⌘S, Show Tab Bar ⌘⇧T; History's display menu: Order (Date Order, Topological Order), Items (Branches and Tags, Author, Date, Commit ID, Signature, CI Status), One Line per Commit, Highlight Ancestors, Fold All Merged Commits, Show All Merged Commits, and Commit Details (Monospaced Commit Message, Show Avatars, All Files in One Diff, Changed Files as Tree) |
| Navigate | Switch Branch… ⌘⇧B, Filter Branches… ⌥⌘F, Go to HEAD ⌘⇧H, Go to Parent ⌥⌘↓, Go to Child ⌥⌘↑ |
| Repository | Fetch… ⌃⌘F, Pull… ⌃⌘L, Push… ⌃⌘P (Publish… when the branch has no upstream), Force Push…; New Branch… ⌥⌘B, New Orphan Branch… (no history: empty as `git switch --orphan`, or keeping the current files staged as `git checkout --orphan`), Rename Branch…, Set Upstream…, Clean Up Branches… (one sheet with the branches merged into the default branch, merged by a pull request on GitHub, or whose upstream is gone, under a heading per reason; the last are left unchecked; also from the Branches heading's menu; one Undo), New Tag… ⌥⌘T; New Worktree…, Prune Worktrees, Add Remote…, Add Submodule…, Update Submodules…, Add Subtree…; Merge… ⌥⌘M, Rebase… ⌥⌘R, Compare with Previous Version, Apply Patch…, Save Repository as Bundle…, Fetch from Bundle…; Continue, Skip, Abort; Stash… ⌥⌘S, Pop… ⌥⌘⇧S, Delete Ignored Files… (lists what `git clean -X` would remove, folders as one entry, and deletes them behind a red button); Undo… ⌥⌘Z (Undo <operation>… when there is one); Repository Settings ⌘;; Create Pull Request…, Open on GitHub; Open in Terminal, Open in Editor, Show in Finder |
| Commit | Commit ⌘↩, Commit and Push ⌘⇧↩ (Commit and Publish… without an upstream), Stage All; Save as Patch…, Export Archive… |
| Window | Minimize ⌘M, Zoom; Show Next Tab ⌘⇧], Show Previous Tab ⌘⇧[, Move Tab to New Window, Merge All Windows, Move Tab to Window ▸ (another window's tabs); Repositories ⌘⇧R, Activity ⌥⌘A; Bring All to Front |
| Help | The standard search field only |

- On GTK4 the same table gives the shortcuts with Ctrl for ⌘, and both ⌃ and ⌥ become Alt. Where that collides or
  the desktop uses the key, GTK4 leaves it out or changes it: New Tag (Ctrl+Alt+T opens a terminal on Ubuntu and the
  like), Filter Branches (it would be Fetch's Ctrl+Alt+F) and Go to Parent / Child have none, and Show Sidebar is F9.
  GTK4 calls Show in Finder "Show in Files".

- Context menus show the same operations under the same names as the menu bar (one name to remember). Every
  command is defined once, for every front end, in `crates/commands` (amonhen-commands): its id, English title (also
  the translation key), tooltip, a platform-neutral shortcut (`Primary+Shift+B`: ⌘ on macOS, Ctrl elsewhere) and the
  menu section it belongs to. Tests check that ids are unique, shortcuts don't collide on either platform and every
  translated title has both translations. The id is also the GTK4 front end's action name (`win.<id>`), and GTK4 uses
  the crate directly; macOS gets a generated `CommandTable.swift` (committed, kept in step by a test) and binds only
  the selectors in `Commands.swift`. Each front end decides where the sections go (the macOS menu bar; on GTK4 the
  Repository button and the primary menu) and which commands are enabled. Context menus take their titles with a
  target from `Commands.swift` ("New Branch from …", "Copy Short ID" with 8 characters everywhere).
- The View menu is History's display menu (order, items, one line, ancestors, folding all merges, and the commit details: monospaced
  message, avatars, all files in one diff, files as a tree); History's bar button and header show the same menu.
- Unavailable items are disabled, not removed (so their place can be remembered).
- **Status bar.** One bar at the bottom of the window, under the page, holds what is going on: a merge, rebase or
  cherry-pick in progress (Continue, Skip, Abort), a failure (the cause, the next step, Details), a lost connection,
  and for a few seconds what a finished operation did ("Pushed main to origin/main"). A failure goes away once a later
  operation succeeds. GTK4 uses an action bar for the same.
- Everything the menu bar has can also be reached inside the window, so the GTK4 front end can have the same
  window without a menu bar: the toolbar's sidebar toggle, ≡ (More: Quick Open, New Worktree, Prune Worktrees,
  Create Pull Request, Open on GitHub, Open in Terminal, Open in Editor, Show in Finder, Rebuild History, Verify Signatures Again, Repository Settings,
  Activity, Settings; the same list as GTK4's primary menu), Refresh ▾ (Rebuild History, Verify Signatures Again), History's bar (Go to
  HEAD, the display menu) and the find button above a commit's diff.
- Undo for git operations lives in Repository > Undo (⌥⌘Z), separate from Edit's ⌘Z (undoing text). So that ⌘Z never unexpectedly reverts a git operation.

### Confirmations and wording

- **What asks first** is a judgement of experience, not of whether it can be undone: anything that talks to a remote
  (Fetch, Push, tags on a remote), moves HEAD, a branch or the working tree (Checkout, Pull, Merge, Rebase, Reset,
  Cherry-pick, Revert, Apply, Pop, Undo, Fast-Forward), or deletes (branches, tags, stashes, commits, file changes, a
  worktree). Staying inside the window (Refresh, Stage, Unstage, discarding selected lines, Favorites, Archive) does
  not ask. One exception: Fetch on rows of the Repositories list runs at once, as a quick way to refresh many
  repositories (it moves no branch of yours).
- **The same operation asks the same way** from the toolbar, the menu bar, a context menu, a drag or a page's own
  button. A sidebar Merge or Rebase shows the same sheet as the toolbar's, without the choice of what to merge.
- **One sheet per operation**, attached to the window; never an app-modal alert. Anything to choose before running
  (the upstream, Soft / Mixed / Hard, the message) is in that sheet. "Nothing to push", "No branch is checked
  out" and "No remote to publish to" are not dialogs: the control is disabled and its tooltip says why. What is
  known only after looking (no branches to clean up, no ignored files) is said in the sheet that looked.
- **Words.** The title is one question starting with the verb and naming the target ("Delete feature?"). The
  message is at most two sentences and ends with either "You can Undo this (⌥⌘Z)." or "This can't be undone.". The
  button repeats the title's verb, never "OK". A failure is titled "Couldn't <operation>".
  In Japanese, git's verbs stay in English, capitalized in titles, menus and buttons ("feature を Merge しますか？") and
  lower case when a description talks about git itself; a title reads target, then verb ("vendor/tree を Pull"), removing
  is 削除 (clearing a cache is 消去), adding is 追加, and an optional field says （任意）. Rename is 名前を変更, a window is
  ウインドウ (as in macOS), getting contents or history is 取得 (the remote operation stays Fetch), and 片付ける is only
  Clean Up Branches. Explanations that end in a full stop are polite (です・ます).
- **Names in menus** longer than 40 characters are cut in the middle ("feature/a-rather-lo…graph-cope-with-it"), so a
  long branch name doesn't widen the menu; what is copied or acted on is the whole name.
- **Fields** in a sheet are labeled on the left without a colon, as in the remote and SSH sheets, with the default
  shown faintly in an empty field, and the button stays disabled until the required fields are filled.
- **Red** is for what can't be undone, and for all of it: every confirmation whose message ends with "This can't be
  undone." (Force Push, pushing, deleting or replacing tags on a remote, Prune, removing a remote, a submodule or a
  worktree, deleting untracked or ignored files, forgetting rerere's resolutions), and closing the merge editor
  without saving; Return doesn't press it. "…" is only on items that open a sheet.

## 12. Integration with GitHub and others

| Feature | Details |
| --- | --- |
| Accounts | Left to the local `gh` (GitHub CLI). The app never touches tokens; it spawns `gh` to read and write (log in with `gh auth login`). Without gh, the integration features are not shown. `AMONHEN_GH` in the environment names the gh to run before those in the usual places. GitLab and Gitea later |
| Remote detection | Detect the GitHub repository from the URL of origin and others (the same as today's `#123` links) |
| Pull Requests | A list in the sidebar (mine, review requests, all). Status (draft, review, CI). Check out, open in the browser |
| Creating a PR | "Create Pull Request…" from Repository, from a local branch's context menu, and from the branch's status popover once the branch is pushed and has no open pull request (the popover shows the open one instead). A branch not pushed yet, or ahead of its upstream, gets the Push confirmation window first; create the pull request after its CI has run. Not offered on the default branch, unless origin is a fork on GitHub: then pull requests go to its parent, from any branch (the default one too), as `owner:branch`; a branch the fork doesn't have at the same commit is first pushed to the fork's branch of the same name (its upstream is left as it is), and Pull Requests lists the ones opened from the fork by its owner. The sheet can be resized. Left: the commits the pull request brings in, with the selected one's full message below. Right: the title (with its length), the base, the template and the body (Write and Preview, a 72-column guide). The title starts as the only commit's subject, or the branch name in words when there are several commits; the body as that commit's body (or the subjects as a list, oldest first) above the template. The base is picked from the target repository's branches with a search field. It starts at the branch this one is stacked on (the nearest of those branches among its ancestors), else the default branch; changing it reloads the commits, and the title and body too while they are untouched. Template lists the templates on the target's default branch: GitHub's (`pull_request_template.md` in `.github/`, the root or `docs/`, and the files in `PULL_REQUEST_TEMPLATE/`) and the ones other hostings keep in the same repository (GitLab, Gitea, Forgejo, Azure DevOps), which are used only when chosen. Switching swaps the template at the end of the body, and asks first when the template's text was edited. ✨ has the AI write the title and body in place (chapter 9). What is typed is kept as a draft per branch: cancelling and a failed create keep it, Start Over drops it, and after a failure the sheet comes back as it was. ⌘↩ creates; Create as Draft |
| CI status | Show ✓ / ✗ / ● on branch heads and each commit in History (only the visible range, fetched conditionally with ETag and stored in the persistent cache) |
| Avatars | GitHub avatars if there is a GitHub account, otherwise today's Gravatar |
| Clone | Choose from the list of your own repositories and clone |

- Communication runs gh in the background and never makes the UI thread wait (currently inside the macOS FE; when GitLab and others are added, move it to a crate outside the core in a form swappable via `HostingProvider`). When something cannot be read, it goes to Activity's Events and does not affect other operations.

## 13. Language

- The app is written in English and localized; Japanese is the first translation
  (`apps/macos/Localization/ja.lproj/Localizable.strings`, used through `L()` in `Localization.swift`). The language
  follows the system's preferred languages.
- git's operations and the app's screens keep their English names in every language, because those are the words
  people search for and see in git's own output: Working Copy, History, Activity, Repositories, Branches, Remotes,
  Tags, Stashes, Pull Requests, Summary, Description, Diff, Blame, Commit, Amend, Push, Pull, Fetch, Merge, Rebase,
  Stash, Pop, Cherry-pick, Revert, Reset, Squash, Fixup, Reword, Stage, Unstage, Discard, Clone, Undo, Continue,
  Skip, Abort, Force Push, Fast-Forward, HEAD. A button or menu item that is only such a phrase ("New Branch…",
  "Stage Lines") is not translated.
- Everything else is translated: standard macOS menus and items (with Apple's wording), explanations, confirmations,
  placeholders and tool tips. In Japanese prose ブランチ, タグ, リモート, 上流, コミット, 作業ツリー and コンフリクト are
  used as nouns, and a commit's author and committer are 作者 and コミッター.
- The core (Rust) is localized the same way (`tr!` in `amonhen_model::i18n`, Japanese in
  `crates/model/src/i18n/ja.strings`). The language comes from the side that shows the text: the app passes its UI
  language over FFI, the CLI reads `LC_ALL` / `LC_MESSAGES` / `LANG`, and the shared daemon and SSH hosts answer
  each connection in the language its hello named (the daemon's own work uses `AMONHEN_LANG` from whoever started it).
  git's own messages stay English (it runs with `LC_ALL=C`).
- The VSCode extension's UI is not localized yet.

## 14. Worktrees

Tools such as Claude Code create worktrees all the time (for example under `.claude/worktrees/`). Opening each one as
another repository is tedious, so a repository's worktrees live in its tab. The design follows git's own model.

What git says, and what the app keeps:

- Worktrees are peers. Each is a working tree with its own HEAD and index; the main one only holds `.git`. The app
  lists them like `git worktree list`: the main one first, all the same otherwise.
- Branches, tags, remotes, objects, the stash list and config are shared by all worktrees. HEAD, the index, the
  working tree files and an operation in progress (rebase, merge…) belong to one worktree.
- git commands act on the worktree they run in. The app keeps one **worktree it edits** (git's "the worktree you are
  in"), and only commands that touch HEAD, the index or the working tree go there: checkout, commit, amend, stage,
  discard, merge, rebase, pull, reset, cherry-pick, revert, stash (push and pop) and Undo. Repository-wide commands
  (fetch, creating, renaming or deleting branches and tags, remotes) work the same from any worktree.
- A branch can be checked out in only one worktree. The app never forces it (`--ignore-other-worktrees`): choosing a
  branch that another worktree has checked out moves the edited worktree there instead (if that worktree's folder is
  gone, it offers Locate Moved Folder… instead). Such a branch can't be deleted, so Delete isn't offered for it, and
  checking out a remote branch whose local branch already exists moves to that local branch.
- "The current branch" is the edited worktree's branch: bold with an accent icon in Branches, the filled label in
  History, the toolbar's Branch. Three marks tell worktrees apart everywhere: ✎ the edited worktree, ⌂ the main
  worktree (the one holding `.git`), ⑂ a linked worktree. In Branches, the current branch gets ✎, the main worktree's
  branch ⌂, and a branch checked out in a linked worktree ⑂ with a green icon (its worktree in the tooltip); History
  labels each worktree's HEAD with the same mark, and a linked worktree's branch label is green; the branch switcher
  says "in the worktree …". Worktrees on a detached HEAD have no branch, so they show only under Worktrees and in
  History.
- Worktrees are created and removed with git (`git worktree add`, `remove`, `prune`; listed with
  `git worktree list --porcelain`), never by editing `.git/worktrees`. Removing one with changes asks, then uses
  `--force`; locked worktrees are shown as locked and never pruned; removing a locked one is named Unlock and Remove
  Worktree…, and its sheet gives the lock's reason; a worktree whose folder is gone is shown as prunable. Edit This
  Worktree isn't offered on the worktree already being edited.
- The other worktrees are not opened just to count their changes: the opened repository's engine runs `git status`
  in each of them (eight at a time) and answers for all of them in one request (`worktreeChanges`; over SSH one
  connection serves every worktree). The engine remembers the counts and counts again only the worktrees that changed:
  it watches every worktree's HEAD and index under `<git dir>/worktrees` (a few files, so staging, commits and
  checkouts show anywhere within 10 seconds), and counts the worktrees with changes again every 30 seconds. It does
  not watch the worktrees' files: Linux's inotify uses one watch per folder (1 to 2 KB of kernel memory each, counting the folder it holds), and a
  large tree like minix has 17,000 folders, so a few would reach the per-user limit (1% of memory: about 100,000 on a
  16 GB machine, and never more than about a million), and even a few cost tens of megabytes for numbers that may lag a little. The window asks every 10 seconds while in front, which
  runs no git when nothing changed, and counts everything again every 5 minutes, to see a clean worktree whose files
  were edited without staging. Only the worktree being
  edited and the two edited before it stay open.
- The Undo log is per worktree (`<git dir>/amonhen/undo.json`, and a linked worktree has its own git dir), like
  HEAD; undoing something that moved a shared branch is seen from every worktree.
- The app, the engine and the VSCode extension all write that log, so it is replaced as a whole (written to a
  temporary file, then renamed) and never read half-written. A log that can't be read is an error rather than an
  empty log, so it is never overwritten; a broken one is set aside as `undo.json.broken-<time>`, and Undo says so.

Viewing mixes them, editing names one:

- **View (all worktrees together).** Under Working Copy in the sidebar, every worktree is listed with its number of changes (✎ the edited one); picking
  one edits it and shows its changes. The main worktree comes first, then the rest by name (w2 before w10); worktrees with no changes are
  folded into "No changes N" (closed at first) so the ones being worked on stand out; worktrees whose folders share a name show
  enough parent folders to tell them apart (`aslr/src`, `ssp/src`); the main worktree, the edited one, a missing or a locked one always shows. History labels each worktree's HEAD commit (green, before the branch labels: ✎ for the edited one, ⌂ for the
  main worktree, ⑂ for linked ones, with the number of changed files), so where every worktree is and how much it has changed shows on one
  screen. Working Copy itself shows only the edited worktree's changes (an earlier version listed every worktree's changes there; with many worktrees that was hard to scan, so the list moved to the sidebar).
- **Edit (one worktree, always shown).** The toolbar shows the edited worktree (✎ name) next to its branch. Picking a
  worktree in the sidebar or from ✎ makes it the edited one. Confirmation sheets name the worktree ("Pull into
  gui-gtk4").
- **Elsewhere.** The repository page and lists show worktrees under their repository, not as repositories of their
  own (also when a scan finds them). Opening a worktree's folder (the CLI, Finder) opens its repository's tab with that
  worktree edited. The CLI works on the worktree it runs in, as git does; `amonhen worktree` mirrors `git worktree`
  (list, add, remove, prune).
- New Worktree… (from a branch or commit, folder chosen), Remove Worktree, Prune, Reveal in Finder, Open in Terminal, Open in Editor.
- Lock… (with a reason, so git won't prune, remove or move it) and Unlock, Move… (`git worktree move`), and for a worktree whose folder is missing, Locate Moved Folder… (`git worktree repair` with where it is now, git 2.29).

## Implementation order

Starting with what has the biggest felt effect and fewest dependencies. At each step, update the checkboxes, as with "Implementation order" in `docs/design.md`.

- [x] U1. Complete menus and tidy shortcuts, the Settings window (move today's toggles there). Menus, shortcuts following the rules, Settings, File > Clone… (⌃⌘C; with gh, choose from your own GitHub repositories; once cloned, add to bookmarks and open in a tab) are done
- [x] U2. Reorganize the toolbar (buttons with menus, Merge, Rebase, Pop, the Activity spinner, search field, customization). Pull ▾, Push ▾, Merge, Rebase, Stash, Pop, Activity, Refresh, Undo, branch (click for the switcher panel ⌘⇧B: fuzzy search, recently switched on top, remote branches create a tracking branch, a new branch if nothing matches; ▾ for New, Rename, Set Upstream), the History search field (⌘⇧F, ▾ for author:, path:, contents:), customization are done. Later the ▾ menus on Pull, Push and Branch were replaced by confirmation sheets (section 5)
- [x] U3. Rearrange Working Copy's left column (commit input on top, a single checkbox list, List / Tree / Flat, filter) and strengthen the commit input. List / Tree / Flat, per-row +/− (the core's `workingStats`), Discard Changes on hover, per-repository drafts, starting from `commit.template`, recent messages with ⌥↑ / ⌥↓ and the 🕘 list, Conventional Commits types, Co-authored-by (recent authors) and Signed-off-by from ⊕, Commit ▾ (Commit and Push ⌘⇧↩, Amend), the column-72 guide line in the body, typing `#` lists open issues and PRs (gh, remembered for 5 minutes; when typed with an IME, after the text is committed), Fixup Commit For and Squash Commit For in Commit ▾ (choosing from recent commits fills in a fixup! or squash! subject), and the hooks output sheet (shown even on success if the hooks wrote anything; readable in a monospaced font even when they stop) are also done
- [x] U4. A single HEAD → working tree diff with per-line checks (the core overlays two diffs), line selection in the gutter, and key operations. Line and hunk checks, Space, and the Unstaged / Staged switch for files that cannot be overlaid are done. J / K for the next / previous hunk, ⌥J / ⌥K for the next / previous file, and selecting the next hunk after including or excluding with Space are also done
- [x] U5. Show History details in full, and drag the boundaries. The body is shown in full without collapsing, boundary positions are remembered, ⤢ expands only the details. ⌘F while the details pane has focus (search inside the pane) is also done
- [x] U6. A PR-style diff in History (all files stacked vertically, Viewed). File headers (collapse and expand, line counts, Viewed), headers that stick to the top, linking list selection and scrolling, lockfiles and files over 1000 lines collapsed at first, one file at a time beyond 200 files, switching from the View menu and Settings are done. Remembering Viewed until the next launch (up to 500 commits), right-click on headers (collapse, Viewed, Blame, File History, copy path, Finder, default app), and showing the changed files as a tree to the left of the diff (switch with View > Changed Files as Tree and Settings; folders with a single child are joined) are also done
- [x] U7. Multiple selection in History (range, two, scattered). Select with ⇧- and ⌘-click; the core decides how to present it (`Selection`) and it is shown as a diff with all files laid out. The upper pane shows the list of selected commits and how the diff is taken. Switching how the diff of two is taken (A..B, swap direction, from merge-base A...B; via links in the upper pane) and right-click on a multiple selection (cherry-pick oldest first, revert newest first, squash a contiguous range (the message is edited from the messages laid out oldest first), copy IDs) are also done
- [x] U8. Embedding the merge editor, the three-column layout and bands, Magic Merge (the core's word-level merge). Embedded on the right of Working Copy (Open in a Separate Window pops it out), the three columns Current, Result and Incoming (Base can be toggled), bands connecting conflicts and ≫, ≪, scrolling aligned at conflict positions, Magic Merge rules 1–5 (including detecting import ordering), the window bar (operation in progress, number of conflicts, Continue / Skip / Abort), Conflicts in the sidebar (a count badge; click to open the first file), applying only the unmistakable rules automatically when opened (can be turned off in settings), and undoing Magic Merge one conflict at a time with ⌘Z are done
- [x] U9. Window tabs, and restoring the open tabs. Opened repositories go into a tab of the front window, only ⌘N makes a new window. The tab bar's "+" and ⌘T, tab operations in the Window menu, recording and restoring the tab order per window, background tabs waiting to reload the working tree until they come to the front, ● and ↑↓ in tab names, and background tabs keeping only the History chunks near what is visible (putting linux in the background after reading about 6,000 rows: 397 → 356 MB) are done
- [x] U10. Bookmarks (groups, folder scanning, status display, Quick Open). Headings for Favorites, Recent, Bookmarks, manual groups and scanned folders, right-click (favorite, name, group, Finder, terminal), scanning (depth, excludes, rescanned each time the list opens), row status, Quick Open (⌘⇧O, ⌘T, ⌘N, fuzzy search), watching scanned folders with FSEvents (rescan when repositories appear or disappear; changes inside found repositories are not watched), reordering by drag (bookmarks, groups, favorites), color labels, bulk Fetch of the selection or everything under a heading (4 at a time, failures in red on the row), and automatically registering opened repositories (except under scanned folders; can be turned off in Settings) are also done
- [x] U11. Repository settings (git settings and their origin, Remotes, Ignore). A page in the sidebar's Workspace (Repository > Repository Settings, ⌘;; it was a sheet until step 21 of the design) with Identity, Branches, Remotes, Ignore and All Settings. Each item with the value in effect and where it is set, overriding and clearing in this repository (local), adding, renaming, URL, removing and pruning remotes, editing `.gitignore` and `.git/info/exclude`, General (display name, color label, auto-fetch while open; app-only settings stored in the bookmark), Hooks and LFS (hooks in .git/hooks or core.hooksPath and whether they are executable, whether git lfs is installed, LFS patterns in .gitattributes), and examples and counts of matching files for each Ignore line (using the unsaved contents, asking git ls-files -i) are also done
- [x] U12. Activity (the core's ring buffer, Operations, History, Performance, Events). Window > Activity (⌥⌘A) and Activity in the toolbar (spins during operations). Operations has git invocations and core commands (repository, contents, time, success or failure, error, filtering, JSON export), History has the operation log and Undo to Here, Performance has p50 / p95 / max of History input → display, selection → diff and Working Copy reloads, Events has file change notifications. Records of git invoked by the daemon on an SSH host (read from the daemon every 2 seconds), progress of fetch, pull, push and clone (picking up `--progress` lines as they stream) and cancellation (stopping the whole process group; on SSH hosts, asking the daemon), and reporting failed operations on the window bar (fatal: and error: lines, details, Activity, close; also when cancelled) are also done
- [x] U13. GitHub integration (accounts, listing and creating PRs, CI status). Left to gh. Detect the GitHub repository from the origin URL; Pull Requests in the sidebar shows open PRs (CI ✓, ✗, ●, draft, review state; clicking the CI mark opens the same checks popover as in History); right-click to check out, open in the browser, copy the URL; selecting one shows that branch's history. Repository > Create Pull Request… (from the current commit's message, base is the default branch) and Open on GitHub, per-commit CI status in History (the last 100 commits of the current branch and the default branch read in one GraphQL query, ✓, ✗ or a clock to the right of the signature mark; clicking the mark opens a popover that lists the commit's checks with their result and duration, each linking to its log, and a button to the checks page; re-runs are collapsed to one row per check, and a check that ended cancelled shows as cancelled rather than failed), GitHub avatars (the author's avatarUrl from the same query, preferred over Gravatar), and Clone from your own repositories (U1) are also done
- [x] U14. AI (translation, explanation and message suggestions through the Claude Code / Codex CLI, conflict resolution, per-purpose prompt settings). Choose the AI (by default Apple Intelligence where it is available, otherwise none), model and language in Settings > AI, and edit per-purpose prompts as files or restore the default. Translation and explanation in History details (the combined diff for a multiple selection), ✨ suggestions in Working Copy (put straight into Summary and Description), Resolve with AI in the merge editor (received as JSON, discarded if markers remain; Put in Result replaces, ⌘Z reverts) and Explain with AI, results shown as they stream and cached. The first-time confirmation per repository, confirmation of repository prompts, explanation from right-clicking a diff hunk (purpose "hunk explanation", in History and Working Copy), and Try for prompts in Settings (sends the current prompt with a sample diff and message) are also done. Reading Codex's output has not been verified with the Codex CLI
- [x] U15. Worktrees in the core and the CLI: listing (`git worktree list --porcelain`), add, remove, prune, over SSH
  too; `amonhen worktree` (`list --changes` adds each worktree's number of changed files).
- [x] U16. Viewing worktrees: the sidebar's Worktrees with branches and change counts, kept up to date as worktrees
  come and go; worktrees grouped under their repository on the repository page; opening a worktree's folder opens its
  repository's tab.
- [x] U17. Editing one worktree: the edited worktree (✎ in the toolbar), commands that touch HEAD, the index or the
  working tree sent there, the worktree named in confirmation sheets, branches checked out elsewhere moving the edited
  worktree, New Worktree… / Remove Worktree / Prune.
- [x] U18. Worktrees under Working Copy in the sidebar with their change counts (first built as every worktree's changes inside Working Copy, then moved to the sidebar).
- [x] U19. History's labels at each worktree's HEAD (name and number of changed files; ✎ for the edited one), kept up
  to date when a worktree commits or changes files.
- [x] U20. Repository settings redone from the person using it (chapter 4). Done: the page in the sidebar's Workspace with its list of pages (Author and Signing, Commits, Operations, Branches, Working Copy, Remotes, Hooks · LFS, git config) and the git line under it, the rows with the value in effect, its source, ↩︎ and ⓘ, the default branch override (`amonhen.defaultBranch`), Pull and Fetch following git's settings, rows that only a terminal honors taken off the page, and Keys and Values, git config as the Xcode-style table (one row per key, a column per source, the local column editable, the Basic / Customized / All and Combined / Levels switches), and signing as one choice (No signing / OpenPGP / SSH / X.509) with the key chosen from those the core collects, and the template library in Settings… (on Git > Commits after U21), chosen on the Commits page (`amonhen.commitTemplate`) next to the repository's own template (`.git/amonhen/commit-template`, pointed to by `commit.template`, edited under the row) and a file, and Add to .gitignore on an untracked file's context menu in Working Copy, and the remotes sheet (name, fetch and push URLs, what the URL points to, a connection check) with the same actions on the sidebar's Remotes, and Hooks · LFS as tables with actions (an Enabled switch per hook, the selected hook's script under the table with Edit in <editor>, Create Hook…; Track Pattern… and Remove for LFS, with the count of files in LFS). This Mac's settings for all repositories are Settings… > Git (U21). What stage 7 still had, the SSH hosts' settings, is U22; Set for All Repositories on a row and editing the all-repositories column from a repository's page were dropped (4.4).
- [x] U21. The Settings window in the shape of chapter 3: resizable, 960 points wide by default, every tab on one screen; the tabs General, Git (the machines), Accounts, Appearance, Diff & Merge, AI and Performance, no Advanced tab (Commit comes when it has rows). The message template library moves from Git to Commit, auto-fetch and bookmarking to General, GitHub to Accounts, the merge editor's auto-resolve to Diff & Merge, the daemon and the shell environment to Performance; the pull default and the user-wide `rebase.updateRefs` rows go (chapter 3). Done, with the Git tab as the Repository Settings screen at the all-repositories level (Author and Signing, Commits with the template library, Operations, Working Copy with Ignore everywhere, Programs, Keys and Values with its all-repositories column editable); the SSH hosts are U22.
- [x] U22. Settings… > SSH Hosts (chapter 3), three columns: the hosts with + / −; the selected host's pages, Connection (state and Check Connection, the engine, signature verification, which moves here from the one switch for every host, and the folders to scan, one setting with Places) and the pages of Settings… > Git for all repositories there (against the host's `--global`); the selected page. Needs the engine to run on a host without a repository (`amonhen --stdio` with no path, serving config, version, programs and keys) and the shared daemon to connect with `ssh://host` alone. The host's choices (git, the engine, sending one) go to the core when it connects, directly or through the shared daemon, which keeps a separate connection per choice.
- [x] U23. Range Diff (section 5d): the core's `rangeDiff` and `previousVersion` (over SSH too), `amonhen range-diff`
  (`--previous`, `--json`), the Range Diff page with its entries (a branch's menu, the Repository menu, Reflog,
  two commits in History), and the VSCode extension's Compare with Previous Version and Range Diff….

## Decisions

| Question | Decision |
| --- | --- |
| Working Copy list | A single checkbox list (shows the index state as is; ▣ when partial) |
| Default History diff | All files stacked vertically. Huge commits (over 200 files or so) automatically switch to the single-file view (going ahead with the proposal and revisiting after use) |
| Merge editor layout | Only the three columns Current, Result, Incoming (Base can be added on the left) |
| AI backend | A local CLI (Claude Code or Codex) or Apple Intelligence on the Mac, chosen in settings (by default Apple Intelligence where it is available, otherwise none; a CLI is never chosen on its own; not split per purpose) |
| Shortcuts | Decided by our own rules (not matching other clients) |
| Refresh | Stays in the toolbar (⌘R) |
