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

### The sidebar

- **Workspace** switches the main view. Its rows, from the top:
  - Working Copy and History.
  - Conflicts, only while there are conflicts, with a count.
  - Stashes, only while there are stashes, with a count. It opens the Stashes view (5a), which lists them.
  - Range Diff, only while one is open (5d).
  - Reflog (5b).
  - Pull Requests, only while some are open. The row unfolds to list them.
  - Settings, always last.
- **The groups below** are Tags, Branches, Remotes, Subtrees and Submodules, in that order. Worktrees appear only when there are some.
- **The filter field** at the top (Navigate > Filter Branches…, ⌥⌘F) keeps the branches, remotes and tags whose names contain every word typed. Matches are listed flat with their full names. Esc clears it.
- **Several branches or tags** can be selected (⌘-click, ⇧-click). History then shows the commits reachable from any of them. The context menu works on all of them:
  - Copy Names.
  - For local branches: Favorites, Archive, and Delete, which asks first and lists the names.
  - For tags: the tag items below.

### Which remote has a tag

git keeps no record of it: fetched tags join your own `refs/tags`. So Amon Hen reads it.

- **When**: each Fetch, automatic ones too, also runs `git ls-remote --tags` and keeps the result in `<common git dir>/amonhen/remote-tags.json`. Pushing or deleting a tag updates it at once.
- **How tags are compared**: by the object their refs point to. An annotated tag made again on the same commit is a different tag, and its push would be refused.
- **A mark at the right of the row**: a cloud with a slash when no remote has the tag, an orange one when a remote has a different tag with the name.
- **The tooltip** lists every remote: has it, a different tag, doesn't have it, not checked yet. Clicking the mark shows the same with the time each remote was read, and Push to / Replace on.
- **Signed tags** also show their signature's mark, as commits do. Only visible tags are checked, after scrolling stops.

### Context menus in the sidebar

Branches, remote branches and tags have menus of the same shape: copy, move, rewrite, sync, create, export, manage, delete. Section headers and submenus keep them short. An item is missing only where git can't do it.

- **Copy** the name.
- **Checkout.** A remote branch whose local branch exists checks out that one. A tag checks out detached. A branch checked out in another worktree opens that worktree.
- **Current Branch (<name>)**: Merge <ref> into <current>…, Rebase <current> onto <ref>… and Reset <current> to <ref>….
- **Rewrite <branch>** (local branches): the other direction, as dragging does. Merge <current> into <branch>… and Rebase <branch> onto <current>….
- **Upstream** (local branches): Pull when it is behind, Push when it is ahead (Publish without an upstream), Set Upstream of <branch>…, and the pull request.
- **New** (branch, tag, worktree) and **Export** (archive, bundle).
- **Manage**: Compare with Previous Version, Favorites, Archive and Rename….
- **Delete**, always last. On a remote branch it is Delete <branch> from <remote>…. It asks first and can't be undone, and deletes only while the remote branch is where it was shown (`--force-with-lease`).

Several branches that are only ahead can be pushed at once (Push N Branches…). One confirmation lists each branch, its upstream and the number of commits.

A tag's menu follows what is known about the remotes:

- **Push <tag> to <remote>…** for remotes that lack it.
- **Replace <tag> on <remote>…**, a forced push, where the remote has a different tag with the name.
- **Delete…** removes your own copy only and can be undone. An annotated tag comes back with its message.
- **Delete <tag> from <remote>…** for remotes that have it. It is gone for everyone and can't be undone.
- A remote not read yet gets Push and Delete from, and the sheet says it wasn't checked. All of these ask first, naming the tags.

The other rows:

- **A worktree**: Copy Path, Switch to This Worktree, Open in New Window, Finder, Terminal, Editor, Lock… or Unlock, Move… and Remove Worktree….
- **Working Copy**: Copy Path, Finder, Terminal, Editor, Stash Changes…, New Worktree… and Prune Worktrees.
- **A remote**: Copy URL, Fetch <remote>, Edit…, Prune… and Remove….
- **A subtree or submodule**: Copy Path and Copy URL first.
- **Headings**:
  - Branches: New Branch… and Clean Up Branches….
  - Remotes: Fetch All Remotes and Add Remote….
  - Tags: New Tag….
  - Pull Requests: Reload and Open in Browser.
- **A folder of branches**: Expand All and Collapse All.

Remove (a remote, a submodule, a worktree, a paired device, an SSH host) is never translated as Delete.

## 1. Multiple repositories: tabs and separate windows

Reference: Fork (a tab per repository), Tower (window tabs).

- **Standard macOS window tabs** (`NSWindow.tabbingMode = .preferred`), with no tab bar of our own. Dragging a tab out makes a window, and Merge All Windows works.
- **A new tab** (⌘T or "+") shows the repository page (chapter 2). A repository chosen there opens in a tab beside it, and the page stays. ⌘N does the same in a new window.
- **Other ways to open**: Quick Open (⌘⇧O) finds a repository by name. Open… and the list also use a tab of the front window.
- **Switching tabs**: ⌃Tab and ⌃⇧Tab, ⌘⇧] and ⌘⇧[.
- **At launch**, the windows and tabs that were open at quitting come back in the same order.
  - A repository given as an argument, or opened from the Finder or `amonhen`, opens after them, in a tab of the front window.
  - Windows closed before quitting stay closed, so quitting with nothing open shows the repository page next time.
  - Repositories whose folder is gone are left out.
- **The Dock icon**, with no window showing, brings back minimized windows. With none, it shows the repository page in a new window. The app keeps running after its last window closes; ⌘Q quits.
- **Background tabs** keep only the History chunks near what is visible. Files are still watched, but status waits until the tab comes to the front. The title shows uncommitted changes (●) and ahead/behind.

### Repositories that need connecting

For a repository on an SSH host or through the daemon, the tab appears at once where the repository will go, says it is connecting, and has Cancel.

- **Connected**: the repository takes the tab's place. It comes to the front only if the tab was there.
- **Failed**: the tab stays and shows the error, with Try Again and Close Tab. A local repository that fails to open at launch does the same.

Restoring at launch, opening from the list and Reconnect all work this way. So the order of tabs doesn't depend on which connects first, and one that couldn't connect is tried again at the next launch until its tab is closed.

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

The list appears in two places, with the same contents and operations (`RepositoryBrowser`): the repository page, and the repository name in the toolbar.

### The repository page

A tab with no repository open (`RepositoryHome.swift`). ⌘T, ⌘N, ⌘O and ⌘⇧R show it, and so do Repositories at the left of the toolbar, launching with nothing open, and the Dock icon with no window showing. It isn't a window of its own.

**On the left, the categories**, each with a count: All, Favorites, Places (This Mac and each SSH host), and the manual groups once there is one. Under each place are:

- **Its folders to scan** (🔍). Only these are searched, on that machine: on an SSH host, the engine there runs `amonhen find-repositories`.
- **The folders of its other repositories**, opened or added by hand, as a tree. Folders with a single child and no repository are folded into one, like `~/prj/oss`, with the full path in the tooltip. Nothing under a 🔍 folder is listed here, so nothing is counted twice.

**Adding things**, from the "+" below or by right-clicking:

- Places: a local repository, an SSH connection, or a folder to scan on this Mac or any SSH host.
- This Mac or a host: a repository or a folder to scan there.
- Groups: a group.
- A 🔍 folder: set its depth, rescan, or stop scanning.

For an SSH host, the dialog suggests hosts from `~/.ssh/config` and `~/.ssh/known_hosts`, and lists the folders there. Double-click goes in, and repositories are green. A host that asks for a password can't be listed, so its path is typed.

**On the right, the repositories** of the category, once each, in five sortable columns:

- Name and path.
- Branch.
- Status: "changes n", ↑↓ for ahead and behind, ✓ when clean. Remote ones say "SSH", as they are read only when opened.
- The last commit: when, and its subject.
- When it was last opened. This is the order at first.

Dragging rows onto Favorites or a group puts them there. Double-click or ⏎ turns this tab into the repository, and ⌘⏎ opens a new window.

The right side is only the filter and the list, with no buttons. A person takes in about five or six things at once, so each part stays within that. The toolbar is the same as a repository's, with its actions disabled, so the tab bar doesn't move when switching.

### The repository name in the toolbar

As in GitHub Desktop, it opens the list in a popover with names and status only: favorites first, then by when they were last opened. Choosing one switches the current tab to it.

### Where it is saved

In `~/.config/amonhen/`, with Amon Hen's other settings, so it can be edited by hand. The GTK4 app and the TUI read the same files.

- **`bookmarks.json`**: the bookmarks. If only the old place has it (`~/Library/Application Support/Amon Hen/`), the app copies it once and leaves the old file.
- **`recent.json`**: recently opened repositories, newest first with the time, for Open Recent and the Opened column. The app copies its old list from UserDefaults once.
- Scan results aren't saved. They are collected again in the background at launch.

### Settings per SSH host

They are in Settings… > Git, under the host ([Git: machines](#git-machines)). Two places lead there: Settings… on the host's context menu in Places, and the line under a repository's Settings list (`git 2.34 · build-1`), which opens the host's Programs page. The folders to scan there and under the host in Places are one setting.

## 3. Settings (Settings…, ⌘,)

Settings… holds what Amon Hen itself decides, and each machine's git settings (the Git tab). git's settings for one repository are on that repository's page (chapter 4). The Git tab is the "all repositories" level of those rows.

Rules for every tab:

- It fits on one screen without scrolling, and nothing folds away.
- Help appears only where the question can't stand alone, in a few words. The rest is behind ⓘ.
- No editor is embedded: a template's text opens in a sheet. The AI prompts are the one exception.
- A program is chosen from a list, never typed.

The window is the standard macOS one, with a row of icons at the top (`NSTabViewController`, `.toolbar` style, SwiftUI `Form` inside).

- **Height** follows the selected tab and can't be dragged. Content taller than the screen scrolls inside. A page of tables is 560 points.
- **Width** can be changed, from 960 points.
- On macOS 14 the window is resizable and keeps its size, as `Form` can't report its content's height there (`onScrollGeometryChange` needs macOS 15).

### General

- **Bookmark repositories you open.**
- **Fetch automatically**: never, or every 5, 15, 30 or 60 minutes. One interval for every open repository.
- **External Editor**: Automatic, one of the editors installed, or Other… for any app. Automatic is the first code editor installed, or else the default text editor. Open in Editor and Edit in … use it. An editor that can't open folders is named instead of handed one.

### Accounts

- **GitHub**: CI status and avatars in History, which branches and commits to read, and reading avatar URLs once.
- Later: accounts for GitHub, GitLab and others, with tokens in the keychain.

### Appearance

- **Commit Details**: Show the message in a monospaced font, Show avatars, Stack the diffs of all files, Show changed files as a tree left of the diff.
- **File History**: Show merge commits.
- How History looks (order, one-line rows, ancestor emphasis, row items) is set only from the display button above it and the View menu.

### Theme

- **Window Transparency**: where to see through (Nowhere, Sidebar and Toolbar, or Whole Window), Transparency and Blur.
- **Background Image**: the image, its position and transparency.
- **Toolbar**: a tint, with its color and strength.
- **Syntax Colors**: a theme for the light appearance and one for the dark, with a preview, and Import VSCode Theme….

A repository can have a background of its own, with Window Background… on its context menu in the repository list.

### Diff & Merge

- **Resolve unambiguous conflicts when the merge editor opens.**

### AI

- **AI to use**: Don't Use, Apple Intelligence (On-Device), Claude Code or Codex. At first it is Apple Intelligence where available, otherwise Don't Use. A CLI is never chosen on its own.
- **For a CLI**: its path and version, or what to install, and the model (the CLI's default, the ones listed, or Other…).
- **Translate messages with**: Apple Translation (the default, from macOS 15) or the AI above. When the chosen one can't be used, the other is.
- **Language for translations and explanations**: a name or a code for Apple Translation, otherwise the app's language.
- **Prompts by Purpose** (chapter 9), and Forget Per-Repository Permissions.

### Performance

- **Write commit-graph automatically.** Not in repositories registered with `git maintenance`, which writes it every hour.
- **Speed up status with fsmonitor.**
- **Open repositories through the shared daemon**, SSH hosts too.
- **Caches**: History and AI Results, each with its size and Clear.

### What has no tab

- **Commit** comes when it has rows: the subject length guide, Sign-off, Conventional Commits completion, push after commit. The message templates are on Git > Commits.
- **Advanced** doesn't exist. Its items are in Performance, and in Git (the environment variables, and signature verification per SSH host).
- **The pull default** went away. The Pull sheet starts from Follow git's settings, and how to pull is git's setting on Operations. So did a separate switch for `rebase.updateRefs`: it is the same row on Operations.

### Git: machines

One tab for the git settings of every machine: Local (this Mac) first, then the SSH hosts. It has three columns: the machines, the selected machine's pages, and the page.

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

- **It is about a machine.** What is decided here applies to every repository on it, and nothing of it is on a repository's page.
- **The machines** (left). Local comes first and can't be removed. Then every host Amon Hen knows, from Places and from repositories opened.
  - \+ adds a host, from `~/.ssh/config` and known_hosts or by name.
  - − forgets one, with its folders to scan and bookmarks, after asking.
  - A host that can't be reached stays, dimmed, with "unreachable".
- **The pages** (middle) are those of a repository (4.5) at the "all repositories" level, writing that machine's `--global`. The rows, sources, ↩︎ and ⓘ are the same. Branches, Remotes and Hooks · LFS belong to a repository only and are not listed. A host has Connection first. Programs and Environment Variables are only here.
- **Under the list**: the machine's git, such as `git 2.34 · build-1`.
- **How it works inside**: the level is an empty repository of the app's own whose local values are ignored. On a host, the engine runs without a repository.

#### Commits and Working Copy

- **Commits** also has the library of shared templates under the choice: the names with + and −, and Edit… for the text in a sheet.
- **Working Copy** has Ignore everywhere (`core.excludesFile`) in place of the repository's exclude.

#### Programs

git, gpg, ssh-keygen and gpgsm are chosen the same way:

- Automatic: the first on the `PATH`, with where it comes from and its version.
- The ones found, such as Homebrew 2.56.0 or Apple 2.54.0.
- Other… for a file.

Where the choice is kept:

- **git**: the machine's `~/.config/amonhen/settings.json`. The CLI, the shared daemon and the VSCode extension there follow it too. It applies from the next operation, without reconnecting.
- **The others**: `gpg.program`, `gpg.ssh.program` and `gpg.x509.program`.

If the chosen git isn't there, the row says so, and what needs git stops. Another git never runs in its place. On a host, Connection also offers Use the git on the PATH. A git that an earlier version of the app kept for a host moves to the host's file on connecting, unless the file already has one.

#### Environment Variables on this Mac

What git and ssh are given. It is Amon Hen's setting, not git's, and a change applies at once, to the shared daemon too.

- **Use the login shell's**, read as a terminal opens one, with when it was read, Read Again, and whether the SSH agent is there.
- **A table of the variables.** The ones git and ssh always use are checked and locked. Others can be checked to pass them too (`AMONHEN_PASS_ENV`). Those that can't be passed say why.
- **Below it**, the selected value in full. PATH-like ones are listed place by place, with the git in use.
- **Secrets are masked** until Show, and search looks only at their names. A name is split into words at anything but letters and digits. It counts as secret when a word:
  - contains TOKEN, SECRET, PASSWORD, PASSWD, CREDENTIAL or PRIVATE
  - is AUTH or PASS
  - ends in KEY

  `SSH_AUTH_SOCK` and `AMONHEN_PASS_ENV` are never secret.

#### Connection (hosts)

- **State**: the host as ssh knows it, whether it can be reached, and the engine and git found there. Check Connection tries again and says what failed.
- **Engine**: which `amonhen` runs there.
  - Automatic: the first that fits ([the order](design.md#where-the-engine-is-and-which-one-an-ssh-host-runs)).
  - The one on the host's `PATH` only, the one Amon Hen sends, or a path on the host.
- **When none fits**: ask before sending one (the default, and again for each new version), send without asking, or don't send.
  - The question offers Send, with "Send without asking to this host from now on", and Don't Send.
  - Don't Send sets the host to "Don't send one". Its repositories can't be opened until this is changed.
- **In use**: the engine and how it was prepared. `AMONHEN_REMOTE_ENGINE` and `AMONHEN_PUSH` win over these settings, and the page says so when they are set.
- **Signature verification**: with this Mac's keys (the default), or the host's git and keys.
- **Folders to scan**: the same list as under the host in Places.

A change reconnects this tab. Repositories already open on the host keep their engine until they are opened again.

#### The git pages on a host

They read and write the host's `--global`, and a line at the top says so: "Applies to every repository on build-1 (its ~/.gitconfig). git in a terminal there follows these too." Keys are collected on the host.

#### Environment Variables on a host

The engine is started over ssh, in a shell that isn't a login shell. So the `PATH` and `GIT_*` set in `~/.profile` may be missing, as they are for an app opened from the Finder.

- **Use the login shell's environment variables** (per host, off by default) starts the engine with them, and looks for `amonhen` on that `PATH` too. tcsh, csh and fish work as well. What the profile prints can't break the connection. Changing it reconnects.
- **Below it**, the engine's environment as read from the host, which git there gets as it is. There is no column to choose what to pass. Values are masked as on this Mac.

#### Choosing a path

One sheet chooses paths, on a host and on this Mac. It shows folders in columns, like the Finder's, down to the current value or the home folder, with repositories in green.

- **Keys** are the Finder's: ↑↓ move, → goes in, ← goes back, typing selects a name, and ⏎ chooses. ⏎ on a folder goes in when a program is asked for.
- **The path field** above takes a typed path (`~` is the home there).
- **Hidden files** show with a switch (⇧⌘.). What can't be chosen is dimmed.
- **For a program**, a menu beside the home button goes to the usual folders, such as `/opt/homebrew/bin` and `/usr/local/bin`.
- **On a host**, the engine reads the folders (`listDirectory`), so the sheet connects first. If it can't, a typed path can still be chosen. For a folder to scan added from Places, the host is chosen in the sheet too.
- **On a Windows host**, the columns start at the drive and paths use `\`. Another drive is reached by typing it.

On this Mac it takes the place of the standard Open panel, which hid folders like `/usr/local/bin` and didn't tell repositories apart. It chooses programs, the external editor (apps with their icons), local repositories (several with ⌘-click), folders to scan, the clone location (with New Folder…) and a template file.

#### From elsewhere

Settings… on a machine's context menu in Places opens this tab at that machine. The line under a repository's Settings list opens it at the machine's Programs page. They are shortcuts, not other screens.

## 4. Repository settings (Settings in the sidebar's Workspace, ⌘;)

A page for one repository, the last row of the sidebar's Workspace (Repository > Repository Settings, ⌘;, opens it). It holds only what belongs to this repository and is a setting: git's own settings for the repository, and the few things Amon Hen keeps per repository.

Nothing on it reaches other repositories, and nothing on it is really a file of the repository or an attribute of the repository list; those live where they belong (4.7).

The first version (a sheet with tabs, U11) showed git's configuration as git stores it. The second (the first page) kept too much of that shape: rows under a "More" fold, a chevron that had to be hit exactly, settings that only a terminal honors, and attributes of the list. This design starts from the person using it and from what each row does.

### 4.1 Principles

1. **Ask in terms of what happens.** A row is a question in plain words ("When pulling, how are the changes brought in?") and its answers are plain words ("Merge", "Rebase", "Fast-forward"). git's key and raw value are shown only on request (ⓘ) and in Keys and Values.
2. **Always show what happens now, as one value.** The control shows the value in effect. When nothing is set anywhere, it shows git's default behavior, not "Not set". Its source is written next to it (git's default, all repositories, this repository).
3. **Changing and reverting are two different things.** Picking a value writes it for this repository. ↩︎, shown only while this repository overrides, removes the override. There is no "Inherited" entry in a menu.
4. **One choice per decision.** When two git keys make one decision (sign or not and in which format; the pull method), the row is one choice and writes both keys.
5. **Choose, don't type.** When the answers can be listed (signing keys, templates, git executables, remotes), the row lists them; typing is the "Other…" entry, not the row.
6. **Only what Amon Hen follows.** A git setting that Amon Hen's own operations ignore (because they pass an explicit flag) is not on the page; it stays in Keys and Values. Where Amon Hen's behavior differs from a terminal's with the same value, the help says so.
7. **Shared things are shared.** What applies to every repository on a machine (the user's name, email and signing key, the git executable, the gpg programs, the global excludes) is set for that machine in Settings… > Git. What applies to the app (auto-fetch) is in Settings… > General, and the template library is on Settings… > Git > Commits.

   This page shows "all repositories" as the source when such a value is in effect, and writes only this repository's own values.
8. **No "More".** A row is either worth a place on the page or it is not. Nothing is folded away.
9. **What is not a setting does not look like one.** The git in use, the default branch, hooks, LFS and the worktrees are information with actions, on pages of their own or under the list. Files of the repository (`.gitignore`) are edited as files, in Working Copy.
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
- Nothing on this page writes `--global`. A value for every repository on a machine is set in Settings… > Git (under Local for this Mac, or under that host), and both say that git in a terminal follows those settings too.
  - Here the source only says when such a value is in effect, and the all-repositories column in Keys and Values is read-only.
  - Set for All Repositories on a row, and editing that column here, were tried and dropped. They put the same thing in a second place, and nobody looks for a context menu on a settings row.

### 4.5 Pages

A list on the left and the chosen page on the right, like System Settings.

- **The list** has no groups. Pages people change often come first, and the two they look at now and then last.
- **Names** say what is on the page. None is called "about" or "all", as every page is a setting of this repository.
- **Under the list**, one small line says which git runs this repository (`git 2.54.0 · This Mac`, `git 2.34 · build-1`). It opens that machine's Programs page.
- **Under that**, a repository that isn't an ordinary clone says what it is, each opening Fetching and Folders: shallow clone, Contents fetched when asked (blob:none), Some folders only, or maintenance.

#### Author and Signing

- **Name** and **Email** (`user.name`, `user.email`) are typed.
- **Signing**: No signing, OpenPGP, SSH or X.509. It writes `commit.gpgsign` and `gpg.format` together.
- **Key** (`user.signingkey`): the keys found for the chosen format, plus Other….
  - OpenPGP: `gpg --list-secret-keys`, the ones for the email first.
  - SSH: `~/.ssh/*.pub` and `ssh-add -L`.
  - X.509: `gpgsm --list-secret-keys`.
  - The core collects them, so on the SSH host for a repository there.
- **Allowed signers** (`gpg.ssh.allowedSignersFile`): the public keys trusted when verifying SSH signatures. None, the file, or A file….
  - It is shown whatever the format, since it verifies other people's signatures too.
  - When the host's signatures are verified with this Mac's keys, the row says it isn't used there and offers Open Git Settings for the Host.
- **Use the mailmap** (`log.mailmap`, on by default): History, the details, File History and search show the mailmap's names and emails, as `git log` does. Blame always does.
- **Mailmap file** (`mailmap.file`), read after the repository's `.mailmap`. Amon Hen has no setting of its own for this, so a terminal shows the same names.

The same rows for all repositories, and the gpg programs, are in Settings… > Git.

#### Commits

**Message template** is the only row. `commit.cleanup` stays in Keys and Values. The choices, and what shows under the row:

- **None**: start empty.
- **A shared template** from Settings… > Git > Commits (`amonhen.commitTemplate`). It is shown read-only, with Edit Shared Template… and Edit for This Repository, which copies it.
- **This repository's own**, edited in place. It is kept in `<git dir>/amonhen/commit-template` with `commit.template` pointing there, so git in a terminal uses it too.
- **A file…** (`commit.template`), with a preview.

When a shared template and a file are both set:

- The one set closer to the repository wins. At the same level, the shared one.
- None here cancels a shared template chosen for all repositories, by writing an empty `amonhen.commitTemplate`. It can't cancel a `commit.template` file, as git refuses to commit with an empty one.

The commit box takes the template as written. There are no placeholders ([why](journal/2026-10-25-template-placeholders.md)).

#### Branches

**Default branch**: the one detected (`origin/HEAD`, then `main` or `master`), or a local branch chosen here. It decides what counts as merged, and the trunk. The key is Amon Hen's own (`amonhen.defaultBranch` in `.git/config`), so the CLI and the extension see it too. The source reads "detected" while nothing is chosen.

#### Operations

- **When pulling, how are the changes brought in?** Merge, Rebase or Fast-forward. It writes `pull.rebase`, and for Fast-forward `pull.ff=only` with `pull.rebase=false`.
- **Remove remote-tracking branches deleted on the remote** (`fetch.prune`). Fetch passes `--prune` only when it is on, as git does.
- **Stash changes before rebasing** (`rebase.autoStash`). History edits always stash.
- **Move stacked branches along** when rebasing or editing History (`rebase.updateRefs`, git 2.38).
- **How conflicts are written in files** (`merge.conflictStyle`): both sides, both sides and the base, or the shortened form of that. Amon Hen recommends the last, zdiff3. With the base, the merge editor resolves one-sided and word-level conflicts by itself.
- **Reuse how conflicts were resolved before** (`rerere.enabled`). Unset, it shows on when `rr-cache` exists, as git then uses it.
- **Stage files resolved that way** (`rerere.autoUpdate`).
- **Forget All Recorded Resolutions…**, while there are some. It can't be undone. A single wrong one is forgotten in the merge editor, which brings the conflict back.

There are no Push rows. Amon Hen's Push names its target and passes `--set-upstream`, so `push.default` and `push.autoSetupRemote` only affect a terminal. Publish starts from `branch.<name>.pushRemote` and `remote.pushDefault`, as git does.

#### Working Copy

- **Line endings** (`core.autocrlf`): keep as committed; CRLF in the working tree and LF in commits; or LF in commits.
- **Track changes to the executable bit** (`core.fileMode`).
- **Ignore in this repository only**: an editor for `.git/info/exclude` that fills the window's height.

`status.showUntrackedFiles` isn't here, as Amon Hen always lists every untracked file. Nor is `.gitignore`, a file of the repository (4.7).

#### Fetching and Folders

Only the sections this repository needs. A switch or button that needs a newer git is disabled.

- **History** (a shallow clone): Fetch More and Fetch All, as at the end of History (7b).
- **Contents** (a partial clone, git 2.36): the filter, and Fetch All Contents…, which asks first as it can be large. It removes the filter and runs `git fetch --refetch <remote>`. If that fails, the filter comes back.
- **Folders** (git 2.25):
  - In a sparse checkout, the folders checked out, with − on each and +, and Check Out All Folders…, which asks first. Otherwise, Check Out Only Some Folders….
  - Folders are picked in columns from HEAD's tree, or typed.
  - A change that would leave out uncommitted changes is refused with their paths.
  - Patterns that aren't in cone mode are listed but not changed. git deprecated them in 2.37.
- **Maintenance** (always, git 2.31): Keep this repository maintained in the background. The help says what git then does every hour, and that it is set in the global config and in launchd, or the host's scheduler.

Which git commands these run is in [design.md](design.md#shallow-partial-and-sparse-repositories).

#### Remotes

A table: name, fetch URL, push URL when different, and whether it is on GitHub or the like.

- **Add and Edit** open one sheet: the name, both URLs (an empty push URL means the same), what the URL points to, and a connection check (`git ls-remote`) before saving.
- **Prune** asks first, as it talks to the remote. **Remove** asks the same question wherever it starts.
- The same actions are on the sidebar's context menus, and Repository > Add Remote… opens the same sheet.

#### Hooks · LFS

- **Run the programs this repository sets**, at the top: the switch for the choice made in the review sheet ([Programs a repository sets](design.md#programs-a-repository-sets)).
- **Hooks**: a table with each name, when git runs it, and Enabled (the executable bit). When `core.hooksPath` is set, it says where they are.
  - The selected hook's script is shown below in syntax colors, with Edit in <editor> and a menu of the other editors. The row's context menu has the same, and Reveal in Finder.
  - Create Hook… offers the hooks that aren't there yet, and starts one with `#!/bin/sh`.
- **LFS**: whether git-lfs is installed, or how to install it. The patterns tracked in `.gitattributes`, with Track Pattern… and Remove. How many files are in LFS.

#### Keys and Values

git's settings as keys and values, for what the other pages don't ask. The table works like Xcode's Build Settings.

- **Columns**: the key, the value in effect in bold, then one per source with the value set there.
- **Groups** follow the key's dots: a section (`core`), then a subsection (`remote.origin`). All are open at first. A key shows its last part, spelled as git documents it (`core.fileMode`), with the whole in the tooltip.
- **Editing**: only the column of this level can be written (this repository; all repositories in Settings… > Git). One click edits, and emptying a value removes the key there. "+" adds a row, "−" and ⌫ remove the selected ones.
- **Undo**: ⌘Z and ⇧⌘Z, any number of steps while the page is open. The last removal also shows under the table with Restore.
- **Finding and copying**: search by key or value, sort by any column, and ⌘C copies the rows as `key = value`.
- **Two switches above it**, with Xcode's words untranslated, remembered for the whole app:
  - Basic, Customized or All: the keys the pages here ask about, the ones set at this level (at first), or every variable git knows (`git help --config-for-completion`).
  - Combined or Levels: the value in effect with its source, or a column per source (at first).

### 4.6 Older git and SSH hosts

- A row whose setting the git in use does not understand is shown disabled, with the version needed and the version found (and the host). It is not hidden, so the user learns why the behavior is missing.
- On an SSH host, every row reads and writes the host's git, and lists (signing keys, remotes' reachability) are collected there. The source reads "all repositories on <host>" for `--global` values there.

### 4.7 What is not on this page, and where it is

| Was here | Now | Why |
| --- | --- | --- |
| Display name, color label | The Repositories screen (rename and Color Label on a repository's context menu) | Attributes of the list, already there |
| Fetch automatically | Settings… > General, one interval for all open repositories | Shared |
| gpg program and the like | Settings… > Git (the machine), found by Amon Hen, overridable | Shared |
| Message cleanup (`commit.cleanup`) | Keys and Values | Not a decision anyone needs to make from here |
| `push.default`, `push.autoSetupRemote`, `status.showUntrackedFiles` | Keys and Values | Amon Hen's own operations pass explicit flags, so they only affect a terminal |
| `.gitignore` | Working Copy, opened as a file; Add to .gitignore on an ignored file's context menu | A file of the repository, shared through commits |
| Global excludes (`core.excludesFile`) | Settings… > Git (the machine) | Shared |
| The git version | The line under the list, which opens the Programs page of that machine's settings | It belongs to the machine (this Mac, or the SSH host), not to the repository; it is the same for every repository there |
| Worktrees | The sidebar, under Working Copy | Already listed there |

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
- Changes and All Files at the top of the list. All Files lists every file of the working tree (HEAD's tree with the status laid over it: changed files are marked, folders that contain changes have ●, deleted files and the old names of renamed files are struck through in red), in the same three layouts. A changed file shows its diff over the whole file, with the same Unstaged, Staged and All switch (All at first, kept apart from the side of Changes); an unchanged one shows its contents.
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

One line per step. What each step built was recorded here until 2026-12-31 and is in [that version of this page](https://github.com/fukusaka/amonhen/blob/ba7dd70c86f98840d6228edc52cbe2388238e9e2/docs/ux.md#implementation-order). The reasons behind choices are in [the journal](journal/README.md).

- [x] U1. Complete menus and tidy shortcuts, the Settings window, File > Clone…
- [x] U2. Reorganize the toolbar (buttons with menus, Merge, Rebase, Pop, the Activity spinner, search field, customization)
- [x] U3. Rearrange Working Copy's left column (commit input on top, List / Tree / Flat, filter) and strengthen the commit input
- [x] U4. A single HEAD → working tree diff with per-line checks, line selection in the gutter, and key operations
- [x] U5. Show History details in full, and drag the boundaries
- [x] U6. A PR-style diff in History (all files stacked vertically, Viewed)
- [x] U7. Multiple selection in History (range, two, scattered)
- [x] U8. Embedding the merge editor, the three-column layout and bands, Magic Merge (the core's word-level merge)
- [x] U9. Window tabs, and restoring the open tabs
- [x] U10. Bookmarks (groups, folder scanning, status display, Quick Open)
- [x] U11. Repository settings (git settings and their origin, Remotes, Ignore)
- [x] U12. Activity (the core's ring buffer, Operations, History, Performance, Events)
- [x] U13. GitHub integration (accounts, listing and creating PRs, CI status), left to gh
- [x] U14. AI (translation, explanation, message suggestions, conflict resolution, per-purpose prompts)
- [x] U15. Worktrees in the core and the CLI (list, add, remove, prune, over SSH too; `amonhen worktree`)
- [x] U16. Viewing worktrees in the sidebar and on the repository page
- [x] U17. Editing one worktree (the edited worktree ✎, commands sent there, New, Remove, Prune)
- [x] U18. Worktrees under Working Copy in the sidebar with their change counts
- [x] U19. History's labels at each worktree's HEAD, kept up to date
- [x] U20. Repository settings redone from the person using it (chapter 4)
- [x] U21. The Settings window in the shape of chapter 3
- [x] U22. Settings… > SSH Hosts (chapter 3)
- [x] U23. Range Diff (section 5d)

## Decisions

| Question | Decision |
| --- | --- |
| Working Copy list | A single checkbox list (shows the index state as is; ▣ when partial) |
| Default History diff | All files stacked vertically. Huge commits (over 200 files or so) automatically switch to the single-file view (going ahead with the proposal and revisiting after use) |
| Merge editor layout | Only the three columns Current, Result, Incoming (Base can be added on the left) |
| AI backend | A local CLI (Claude Code or Codex) or Apple Intelligence on the Mac, chosen in settings (by default Apple Intelligence where it is available, otherwise none; a CLI is never chosen on its own; not split per purpose) |
| Shortcuts | Decided by our own rules (not matching other clients) |
| Refresh | Stays in the toolbar (⌘R) |
