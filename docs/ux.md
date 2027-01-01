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
- **The groups below** are Tags, Branches, Remotes, Subtrees and Submodules, in that order, each only when it has something. Worktrees aren't a group: they are listed under Working Copy when there are two or more.
- **The filter field** at the top (Navigate > Filter Branches…, ⌥⌘F) keeps the branches, remotes and tags whose names contain every word typed. Matches are listed flat with their full names. Esc clears it.
- **Several branches or tags** can be selected (⌘-click, ⇧-click). History then shows the commits reachable from any of them. The context menu works on all of them:
  - Copy Names.
  - Merge <n> into <current>…, and Save <n> as Bundle…, for branches and tags.
  - For local branches: Favorites, Archive, Push <n> Branches… (when all are only ahead of their upstream), and Delete, which asks first and lists the names.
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
- **Upstream** (local branches): Pull when it is behind, Push when it is ahead (Publish without an upstream), Set Upstream of <branch>… (its list starts with None to remove the upstream, and opens on the current one), and the pull request.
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

- **A worktree**: Copy Path, Switch to This Worktree, Open in New Window, Finder, Terminal, Editor, Lock… or Unlock, Move… and Remove Worktree…. One whose folder is gone has Locate Moved Folder… and Prune Worktrees instead.
- **Working Copy**: Copy Path, Finder, Terminal, Editor, Stash Changes…, New Worktree…, and Prune Worktrees when a worktree's folder is gone.
- For a repository on an SSH host, these have no Finder, Terminal, Editor or Open in New Window.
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
| Picking up from folders | Register several "folders to scan" (e.g. `~/prj`). The depth can be set (default 3). Folders of builds and dependencies (`node_modules`, `target` and so on) are always skipped. Repositories found are listed under that folder in Places. Folders are watched with FSEvents, and additions and removals are reflected. Repositories that disappear stay, greyed out, until removed by hand |
| Groups | Manual groups, one level deep. Repositories are dragged into them |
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

- Places: a local repository, a clone, an SSH connection, or a folder to scan on this Mac or any SSH host.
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

Dragging rows onto Favorites or a group puts them there. Double-click or ⏎ opens the repository in a new tab beside the page, and ⌘⏎ in a new window.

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
- **Updates**: check automatically, and download and install automatically. Only in the apps we distribute.

### Accounts

- **GitHub**: CI status and avatars in History, which branches and commits to read, and reading avatar URLs once.
- Later: accounts for GitHub, GitLab and others, with tokens in the keychain.

### Appearance

- **Commit Details**: Show the message in a monospaced font, Show avatars, Show changed files as a tree.
- **File History**: Show merge commits.
- How History looks (order, one-line rows, ancestor emphasis, row items) is set only from the display button above it and the View menu.

### Theme

- **Window Transparency**: where to see through (Nowhere, Sidebar and Toolbar, or Whole Window), Transparency and Blur.
- **Background Image**: the image, its position and transparency.
- **Toolbar**: a tint, with its color and strength.
- **Color Theme**: a theme for the light appearance and one for the dark, with a preview, and Import VSCode Theme…. Use standard colors for diffs keeps the theme out of the diff's own colors.
- **Diagrams**, **Math** and **Markdown Table of Contents**: how the previews look.

A repository can have a background of its own, with Window Background… on its context menu in the repository list.

### Diff & Merge

- **Files to open together**, and **Staging lines** (chapter 4).
- **Resolve unambiguous conflicts when the merge editor opens.**

### AI

- **AI to use**: Don't Use, Apple Intelligence (On-Device), Claude Code or Codex. At first it is Apple Intelligence where available, otherwise Don't Use. A CLI is never chosen on its own.
- **For a CLI**: its path and version, or what to install, and the model (the CLI's default, the ones listed, or Other…).
- **Translate messages with**: Apple Translation (the default, from macOS 15) or the AI above. When the chosen one can't be used, the other is.
- **Language for translations and explanations**: a name or a code for Apple Translation, otherwise the app's language.
- **Show conversations in**: the column beside the view, or a floating card.
- **Prompts by Purpose** (chapter 9), Forget Per-Repository Permissions, and Delete Saved Conversations….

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
- **The pages** (middle) are those of a repository (4.5) at the "all repositories" level, writing that machine's `--global`. The rows, sources, ↩︎ and ⓘ are the same. Branches, Remotes and Hooks · LFS belong to a repository only and are not listed. A host has Connection first, and Local has iPhone & iPad last. Programs and Environment Variables are only here.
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

- **Upstream of a new branch** (`branch.autoSetupMerge`): git's own values, true (git's default), simple, false, inherit and always. Below the row, one sentence says what the chosen value does when a branch is made:
  - true: from a remote branch, it becomes the upstream even under another name; from a local branch, none.
  - simple: only from a remote branch under the same name.
  - false: none.
  - inherit: the upstream of the start branch is copied; from a remote branch, none.
  - always: the start branch, local or remote, becomes the upstream.

  A value the git is too old for is greyed out, with the reason (simple needs git 2.37, inherit 2.35). It applies to branches made from now on, by Amon Hen and in a terminal alike.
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
  - The selected hook's script is shown below in syntax colors, with Edit in <editor> and a menu of the other editors. The row's context menu has the same, and Show in Finder.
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

### The items

| Group | Item | Click |
| --- | --- | --- |
| Location | Branch, in the title's place | The branch switcher: fuzzy search, recent branches on top |
| Sync | Fetch, Pull, Push | A sheet that confirms (below) |
| Integrate | Merge, Rebase | A sheet that confirms (below) |
| Stash | Stash, Pop | A sheet that confirms (below) |
| Place | Repositories, Repository (the name) | The Repositories page, and the repository's menu |
| Status | Activity | The running operations and a spinner. Opens Activity |
| | Refresh | Reads History, branches and Working Copy again (⌘R) |
| | Undo | A sheet that says what comes back |
| Search | The search field (`NSSearchToolbarItem`) | Searches History (Edit > Find in History…, ⌘⇧F) |
| Others | More (≡), AI | The other commands, and the AI pane |

The toolbar can be customized (`allowsUserCustomization = true`). New Branch from HEAD (⌥⌘B), Terminal, Editor, Finder and spaces can be added.

### Rules

- **One click never sends or rewrites anything.** What talks to a remote, or moves HEAD, a branch or the working tree, opens a sheet that says what will happen. ↩ runs it, so the keyboard costs one extra key. Only Refresh and automatic fetching run at once.
- **No ▾ menus**, for the same reason. Only Refresh and the search field have one.
- **The menu shortcuts** (⌃⌘L, ⌃⌘P) open the same sheets. Commit and Push asks only when there is no upstream or it has moved on.
- **One operation, one sheet.** What used to be a second dialog is in the first one or right after it: Pull from a diverged Push, the upstream for a Pull, the pull request after its push.
- **When it can't be used**, an item is disabled and its tooltip says why ("No remote to publish to. Add one in Repository > Add Remote….").
- **One name in one place.** While the toolbar shows the search field, History hides its own, and keeps only the match count, previous, next and "matching only". While it shows Branch, the window's subtitle leaves the branch out.
- **Ahead and behind** are badges on Push and Pull (macOS 26) and next to the branch's name.
- **Network git that prints nothing for 120 seconds** is stopped with an error that says so. It is usually a credential prompt nobody sees. Activity can cancel it too.

### Fetch

All remotes (`git fetch --all`), or one chosen from a popup when there are several. The sheet says which of them prune (`remote.<name>.prune`, `fetch.prune`). Automatic fetching takes all remotes without asking. Fetch never moves local branches.

### Pull

- **The sheet** lists the commits to bring in and the local-only ones, and warns about uncommitted changes.
- **How to integrate**: Merge, Rebase or Fast-Forward Only, starting from git's settings. One line says what it does here, such as a merge commit or rewritten IDs. Pull is disabled when Fast-Forward Only can't bring the commits in.
- **When git's settings say nothing** (`branch.<name>.rebase`, `pull.rebase`, `pull.ff`) and the branches have diverged, git 2.33.1 and later refuse to pull. The sheet says so, and Pull waits until Merge or Rebase is chosen. The choice is for this pull only.
  - git 2.33.1 to 2.34.0 refuse whenever they can't fast-forward. Older git merges.
- **With no upstream**, the sheet asks for the remote branch to pull from and makes it the upstream.

### Push

- **The sheet** shows where it goes and what is sent. The commits are on the left. On the right are the message, files and diff of the selected commit, or of all changes together.
- **It warns** about pushing straight to the default branch, fixup! and WIP commits, files that may hold secrets, and binaries added.
- **When the upstream has commits we lack**, the sheet lists the commits it would lose and offers Pull… or Force Push. Force Push replaces the remote branch only if it is still at the commit shown (`--force-with-lease=<ref>:<commit>`).
- **Nothing to send**: disabled, with the reason in the tooltip.

### Publish

Push reads Publish when the branch has no upstream, or its remote branch is gone: in the toolbar, the Repository menu, and Commit and Publish.

- It asks for the remote and the name there. What it sends becomes the upstream.
- The remote starts from `branch.<name>.pushRemote`, `remote.pushDefault`, the only remote, then origin.
- If that remote branch already exists, it says so and makes it the upstream instead. When that has commits the branch lacks, it asks to Pull first.

### Syncing another branch

Any local branch has the same Pull and Push on its context menu, going by the last Fetch.

- **Pull** fetches first.
  - Only behind: the branch moves forward without a checkout, recorded for Undo.
  - New commits on both sides: it says the branch must be checked out, checks it out, and opens the Pull sheet.
- **Push** when it is ahead, **Publish** when it has no upstream.
- A branch checked out in another worktree offers to open that worktree instead.

### Merge and Rebase

- **Merge** takes the selected commit or branch into the current branch. The choice starts from Follow git's settings (`merge.ff`) every time:
  - Fast-Forward Only, when merging one.
  - Always Create a Merge Commit (`--no-ff`).
  - Squash into One Commit (`--squash`), committed right away with git's message. The branch doesn't count as merged.
- **A squash that conflicts** stops as "Squash in progress". Continue commits what was resolved, and Abort goes back (`git reset --merge`).
- **Several selected**, in the sidebar or History, merge in one commit (octopus). The sheet lists their order and the conflicts expected for each.
- **Rebase** moves the current branch onto a branch, a tag or the selected commit. Editing single commits is Interactive Rebase from Here… in History (7a).

### Stash, Pop, Undo and Refresh

- **Stash**: a message, all changes or only the staged ones (git 2.35), Keep the staged changes in the working tree (`--keep-index`), and Include untracked files. Stash… on files in Working Copy takes only those.
- **Pop** takes the latest, naming it and its message. A chosen one is applied in Stashes.
- **Undo** names the operation and what it puts back: HEAD and branches, files, a stash, or a branch name. A deleted branch comes back with its upstream, archived and favorite state.
- **Refresh** stays although changes are detected. Detection can miss on network file systems, on SSH hosts, or when a tool rewrites `.git` directly. Its menu has:
  - Rebuild History, which discards the History cache, the shared daemon's too.
  - Verify Signatures Again, for after a key was added or its trust changed outside the app.
- **Deleting a branch and dropping a stash** ask first, and both can be undone. A branch whose commits are in neither the current branch nor its upstream lists them, and needs Delete Anyway (git's `-D`).

### Searching History

The field's menu puts in a prefix:

- `author:`, `committer:`, `commit:`, `subject:` and `message:`.
- `path:`, and `contents:` for a text in the lines a commit adds or removes (pickaxe).
- `after:` and `before:`, as git's `--after` and `--before`: `2025-01-01`, or `"1 year ago"`.

A `contents:` search is slow: all of linux's history takes about ten minutes, even with every content at hand.

- It goes from the newest commits, a few thousand at a time, coloring the matches as they come and showing how far it has got (`12 found · 34%`).
- With `path:` in the same AND, it reads only that path's changes (`git log -G<text> -- <path>`).

## 5a. Stashes

A stash is a commit kept in `refs/stash` and its reflog. It holds the working tree, with its base (the HEAD it was made on) and the index as parents, plus the untracked files with `-u`. All worktrees share the list, and applying goes to the worktree being edited.

- **Opening**: Stashes in the sidebar, or View > Stashes (⌘4). The stashes are on the left, newest first. The selected one is on the right, in the same column as History's detail.
- **Each row** shows:
  - `stash@{n}` and the message, or WIP and its base's subject.
  - The branch it was made on, dimmed when it isn't the current one.
  - Where its base stands: at HEAD, N behind HEAD, or in orange, not in HEAD's history. The last is likelier to conflict.
  - When, whether it holds untracked files, and the base's short ID.
- **Apply and Pop** restore what was staged as staged when they can (`--index`).
- **Drop…** asks first and can be undone.
- **Branch…** (`git stash branch`) creates a branch at the base, switches to it and applies the stash there. So it doesn't conflict, however far HEAD has moved.
- These are above the list and on each row's context menu. With two or more worktrees, the bar says which one it applies to (✎).
- After the last stash is gone, the view switches to History.

## 5b. Reflog

Every place the edited worktree's HEAD has been, newest first. Commits that a reset, rebase or amend left behind are found and brought back here.

- **Opening**: Reflog in the sidebar, or View > Reflog (⌘5). The entries are on the left, and the selected one's commit on the right, in the same column as History's detail.
- **Each row** shows:
  - `HEAD@{n}` and git's message, such as `checkout: moving from a to b` or `reset: moving to …`.
  - In orange, "not on any branch", when no ref reaches the commit.
  - When, the short ID and the commit's subject.
- **New Branch… and Checkout** (detached) are above the list. The context menu adds New Tag, Reset… (5c), Show in History (for commits History has), Copy Commit ID and Copy Name.
- With two or more worktrees, the bar says whose HEAD it is (✎). It reloads when HEAD moves or the edited worktree changes.

## 5c. Reset

"Reset <branch> to <commit>…", on a row of History or Reflog, moves the edited worktree's current branch to that commit, like `git reset`. When detached, it moves HEAD. The sheet names both and chooses how:

- **Soft** keeps the changes of the commits taken off staged.
- **Mixed**, the default, keeps them in the working tree, unstaged.
- **Hard** makes the index and the working tree match the commit. Uncommitted changes are stashed first ("Before reset --hard to …"), so nothing is lost. Untracked files are left alone, as in git.

All three can be undone (⌥⌘Z): Soft and Mixed with the same kind of reset, Hard with `--keep`. Commits taken off stay reachable from Reflog. The core refuses it during a merge, rebase, cherry-pick or revert.

## 5d. Range Diff

Two versions of the same series of commits side by side, as `git range-diff` compares them: a branch before and after a rebase, a History edit or an amend. It is mainly for checking a rebuilt stacked branch.

- **Opening**:
  - Compare with Previous Version, on a local branch or in the Repository menu for the current one.
  - Compare with Current HEAD, on a Reflog row.
  - Compare as Two Versions, with two commits selected in History.
  - While it is open, it has a row in the sidebar's Workspace. × closes it.
- **The previous version** comes from the branch's reflog: the last move after which the old tip is no longer an ancestor of the new one, wherever it was done.
- **The ranges** are at the top, written as for `git range-diff`, and can be edited and compared again. They are `<base> <old> <new>` after a rebase, whose reflog line names its base, and `<old>...<new>` otherwise.
- **On the left**, the pairs in git's order with git's marks, old → new numbers and short IDs:
  - = the same, and ! changed (orange).
  - < only in the old version (red, struck through), and > only in the new one (green).
  - Changes Only hides the same ones. It is off by default, as git shows them all. Merge commits are left out, as in git.
- **On the right**, a changed pair's diff of diffs. The row's color is what changed between the versions, and the text is each version's patch line with its own − or +. Other pairs show the commit itself, the old one for <.
- **A pair's context menu** shows either commit in History, or copies its ID.
- **In the core**, `rangeDiff` runs git and `previousVersion` finds the previous version. The CLI's `amonhen range-diff` and the VSCode extension use the same.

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

- **The changed files** take the left column from top to bottom.
- **The commit input** is at the top right, above the diff, so "what to write" is next to "what goes in". ⌄ collapses it to the subject line, which then holds the count and Commit. The divider's position is remembered.
- **Changes and All Files** switch the list. All Files lists every file of the working tree, in the same three layouts.
  - Changed files are marked, and folders that contain changes have ●. Deleted files, and the old names of renamed ones, are struck through in red.
  - A changed file shows its diff over the whole file, with a side of its own (All at first). An unchanged one shows its contents.
- **The band above the diff** has the side (Unstaged, Staged, All), Show Whole File, whitespace, wrapping, find, and the view options.
- **Images** are compared as in History: 2-up, swipe, onion skin and difference. SVG can switch to its text.

### The list: one list, or Staged and Unstaged

The ⊟ button above the list switches between Mixed (one list) and the sections of `git status`.

- **Mixed**: all changed files in one list. A row's checkbox shows whether the file goes into the next commit. It is the index itself, so a `git add` in a terminal shows up as is.
- **Sections**: Unmerged (when there are conflicts), Staged and Unstaged.
  - A partly staged file is in both, and each row counts only its own side's lines.
  - The headers have Unstage All or Stage All. Choosing a row switches the diff to its side.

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
| Character count | Show the subject's length, in yellow over 50 and orange over 72. A guide line at column 72 for the body |
| Draft | Saved automatically per repository. Not lost until committed. Starts from `commit.template` if there is one |
| Past messages | ⌥↑ / ⌥↓ in the subject field recalls recent messages. The clock button lists them |
| Completion | `#` lists the open issues and pull requests on GitHub. The ⊕ button puts in a Conventional Commits type (`feat:` and so on), `Co-authored-by:` (from recent authors) or `Signed-off-by:` |
| Commit ▾ | Commit and Push (⌘⇧↩; Commit and Publish… when the branch has no upstream), Amend Last Commit, Fixup Commit For ▸ and Squash Commit For ▸ (choosing a recent commit fills in a fixup! or squash! subject) |
| Amend | When turned on, fill in the previous message and show "the difference from HEAD" above the diff |
| hooks | When the commit ends, show what pre-commit and the others printed in a sheet. On failure, do not clear the message |
| AI | "Suggest a message" (from the staged diff). See below |
| Reason when disabled | When Commit cannot be clicked, its tooltip says why ("No files are checked", "Write a commit message", "Committing…") |

### The diff on the right: Unstaged, Staged and All

The diff shows one of git's three diffs. The side is one for the whole of Changes (Unstaged at first), and stays when another file is chosen.

- **Unstaged**: `git diff` (index → working tree), what isn't going in yet.
- **Staged**: `git diff --cached` (HEAD → index), the next commit as it is. With Show Whole File, a partly staged file can be read as it will be committed.
- **All**: HEAD → working tree. The bar left of a changed line is filled when it is staged, and outlined when it isn't.
  - The core overlays the other two diffs (`working_diff_combined`, `STAGED` in the line's `flags`).
  - Some files have an index that isn't "HEAD with part of the changes applied", such as a staged change reverted in the working tree. They say so and point to Unstaged and Staged. Ignoring whitespace does too.
- **Nothing on the chosen side**: the diff says so ("No staged changes in this file").

### Unchanged lines

```
 ƒ fn parse ┄┄┄┄┄┄ ⋯ 56 unchanged lines ┄┄┄┄┄┄ Stage Hunk  Discard Hunk
     57   let a = 1;
 −   58   let b = 2;
 +   58   let b = 20;
 +   59   log(b);
 ┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄ ⋯ 17 unchanged lines ┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄┄
```

- **Folded into one row** between hunks: a dashed line with the count, and at the left the function of the hunk below, as git finds it. There are no other hunk header rows. A hunk that starts at the first line gets a row without the label.
- **Opening**: on hover, ↓ 20 lines, ↑ 20 lines, All, and Collapse once something is open. Clicking the label opens it all, and Show Whole File opens or closes every part. An opened part keeps its row, to fold it again.
- **When it is narrow**:
  - The label moves left rather than touch the hunk actions, shrinks to "⋯ 56", and then goes.
  - When the buttons don't fit, clicking the label opens a menu with all of them. A right-click always does.
- **Remembered** per file and side while the app runs.
- **In the core**, `file_diff_folded` takes how much is open per part (`GapOpen`: the part's number, and the lines shown from its top and bottom). It returns the part as a `HUNK` row: `old_no` is the hidden count, `new_no` the shown one, and the text the function's name.

### Staging lines

There are two ways, chosen in Settings > Diff & Merge > Staging lines.

- **Select lines, then use the hunk header** (the default).
  - The row above each hunk has Stage Hunk and Discard Hunk. On Staged it has only Unstage Hunk, and on All the one that fits the hunk's state.
  - With lines selected (click, drag, Shift for a range, ⌘ to add), the label reads "2 lines selected" and the actions become Stage Lines and Discard Lines.
- **Click the change bar or line numbers.**
  - A thin bar marks each block of changes (consecutive − and +). Clicking it stages or unstages the block.
  - Clicking a line number does that line, and dragging over them does the range.
  - For selected lines, the band has Stage Lines and Discard Lines.

Either way:

- **Space** stages or unstages the selected lines. On All it then selects the next block of changes, in the next file too when several are stacked. After the last one, and after any other way of staging, nothing is selected.
- **J / K** select the next or previous block of changes. ⌥J / ⌥K go to the next or previous file.
- **The right-click menu** has the selected lines, their hunk and that line, each with Stage (Unstage) and Discard.
- **One side of a replaced line** works as in `git add -p`. Staging only the added line puts both the old and the new one in the index. Staging only the removed line takes the old one out.
- **While ignoring whitespace**, lines can't be staged or discarded, as they don't show the contents as they are.
- **Discarding** lines and hunks doesn't ask, and can be undone. Discarding a file asks first.
- **In the core**, including everything is `git add` and excluding everything `git reset`, for new and deleted files. Anything between rebuilds the index from "which changes applied to HEAD" (`set_rows_staged`, and `stage_rows` for Unstaged and Staged).

### Several files at once

Selecting two or more files stacks their diffs on the side chosen, as History does with a commit's files.

- **Each file has a header** with its path, status mark and +/− counts, which sticks to the top while its lines scroll by. Clicking it folds the file. Its ⋯ has Stage (Unstage) and Discard…. Files with nothing on the chosen side are left out.
- **Everything above works in each file**: unchanged parts, the hunk actions, the bars and the right-click menu. The core joins the diffs into one view (`WorkingDiff::stacked_view`), and the front end maps a row back to its file and line before staging.
- **How many**: Settings > Diff & Merge > Files to open together (5, 10, 20, 50, 100; 20 by default). Past it, the band says "(showing the first 20)". History uses the same setting for a commit's files.

## 7. History's right column

### Reading the whole message

- Stop collapsing at 16 lines; show the whole message by default. The boundaries between the top (details), middle (changed files) and bottom (diff) of the right column can be dragged, and their positions are remembered.
- A "⤢" at the top right of the details pane: click it to expand only the details to fill the right column (click again to restore).
- The body can be selected, copied and searched (when the right column has focus, ⌘F searches inside it).

### A diff view like a GitHub PR

In addition to today's "choose a file to show only its diff", offer a view that "stacks all files vertically".

```
┌ Changed files (tree) ┬ Diff (all files stacked) ──────────────────────────────┐
│ ▾ src                │ ▾ src/lib.rs                       +12 −3            ⋯ │ ← headers stick to the top
│    lib.rs   +12 −3   │   @@ fn main @@                                        │
│    main.rs  +1  −0   │   …                                                    │
│ ▾ docs               │ ▾ src/main.rs                      +1 −0             ⋯ │
│    design.md +40     │   …                                                    │
│ 3 files +53 −3       │ ▸ Cargo.lock (collapsed: generated file)  +210 −180    │
└──────────────────────┴────────────────────────────────────────────────────────┘
```

- Clicking a file in the tree jumps to it, and the tree's selection follows scrolling.
- Each file can be collapsed. A commit's first files are open, as many as Settings > Diff & Merge > Files to open together (20 by default). A file with more than 1000 changed lines stays collapsed.
- The header's ⋯ has blame, file history, Open File at This Commit, and Open in Editor.

How it works:

- The core takes the diffs of all files once and holds them (`StackedDiff`), in parallel when there are many.
- It joins them into one view: a header row per file (`DiffRow::FILE`), then the file's rows. The strings share the file contents, and collapsing only rebuilds the view, so the Metal diff view works as is.
- On linux, the diff appears as fast as with one file at a time (p50 15–16 ms).

### When several commits are selected

| Selection | What is shown |
| --- | --- |
| A contiguous range (⇧-click, on a single first-parent line) | The diff from the parent of the oldest to the newest (the same as the squashed result). On top, "5 commits selected", what the diff compares, and the list of the commits |
| Two (⌘-click) | The diff between the two (A..B). Reverse swaps the direction, and From the merge-base (A...B) can also be chosen |
| Three or more, scattered | Group each commit's diff by file (under the file header, a subheading says which commit the change is from) |

- Right-click while selected: cherry-pick (keeping the order), revert, squash (when contiguous), copy the IDs together, save as a patch.
- When the ends of the range span a merge, treat it as a first-parent range.
- How it works: the core's `Selection::of` follows the first-parent chain in the History graph, and `selection_diff` builds the diffs of all files with the backend's `changes_between` (the tree diff between two commits). When scattered, each commit's diff is laid out under a "path — short ID" header, ordered by path and then oldest first.

## 7a. Patches

### Saving

History's context menu (one commit, or the selected ones, oldest first) and Commit > Save as Patch….

- **The sheet** chooses one file per commit (`0001-subject.patch`, git's default) or one mbox file, a cover letter, and the version (`-v`). The rest follows git's `format.*`.
- **Where**: a folder for one file per commit, replacing files with the same names, or a file name for an mbox. Finder then shows them.
- **Merges** can't be saved, as git skips them, so the item is disabled.

### Applying

Repository > Apply Patch…, or dropping .patch, .diff, .mbox or .eml files on the window.

- **The sheet** shows each patch's subject, author and files with their line counts, and whether it applies as is.
- **Mail** becomes commits on the current branch (`git am`). 3-way merge starts from `am.threeWay`, off as in git.
- **A plain diff** goes into the working tree (`git apply`), with staging (`--index`) and 3-way merge as options.
- **When am stops**, the status bar shows "Applying patches to main · step 1 of 3", the patch's subject, and why. Skip and Abort work as in a rebase.
  - It doesn't apply: Retry with 3-Way Merge, when that wasn't tried.
  - It has no changes, as a cover letter: Skip.
  - It has conflicts: resolve them in Working Copy, then Continue.
- **Undo**: applying mail is one operation, recorded once it finishes. A diff is undone by putting back the files it changed.

### Folding merges

Any merge in History can be folded: the commits it brought in are hidden, and its dot gets a "+N" badge with their number. A merge whose commits are all shown through another branch has nothing to fold.

- **One merge.** Clicking the badge shows its commits again. The context menu has Fold Merged Commits or Show N Merged Commits, and ← and → do the same, as in a tree. Merges inside it stay folded until they are opened too.
- **All merges.** The display menu's Fold All Merged Commits and Show All Merged Commits set every merge at once, and forget the ones set one by one. It is a command, not a mode.
- **Kept per repository** in `.git/amonhen/fold.json` (`foldState` and `setFoldState` in the core), so it is the same in every front end and over SSH.

### History's edit mode

Editing commits happens in one mode instead of a menu item per git command, so what will change is visible before anything does. It works on History itself: the graph, labels and details are there while deciding.

#### Starting it

- **From the context menu**: Interactive Rebase from Here… edits from that commit up to HEAD. Edit Message…, Squash into Previous…, Drop… and Combine N Commits… start with that change already made.
- **By dragging a commit**:
  - Between rows, it is moved there. A line shows where it goes.
  - Onto a commit, it is moved right above it and marked squash. The row is highlighted.
  - Outside the window, it is marked drop. Esc cancels.
- **While dragging**, the commit is carried as its own row and its place is left empty. Rows it can't be dropped among are dimmed.
- **Which commits**: those on HEAD's first-parent line that aren't merges.
  - Squash into Previous… also needs the older commit to be one of them, and Split… must be before the first merge.
  - These items are left out elsewhere. Others that can't be used are grayed out, with the reason in a tooltip.
- **The menu's order**: copy, create, move, rewrite, pick, export, then fold, like the sidebar's.

#### While editing

- **History** shows the current branch with every row, not folded and not limited to matches. It goes back to how it was at the end, with the folds kept. Rows outside the range are dimmed, the commits a merge brought in too.
- **What moves HEAD or the working tree** is grayed out until Apply Changes or Cancel: Pull, Merge, Rebase, Pop, Switch Branch, Commit, Apply Patch and Undo.
- **Each row in the range** has a mark at the right end with git's word:
  - pick.
  - reword. The row then shows its new subject.
  - squash. The message can be edited, starting from both.
  - fixup. The older message stays.
  - drop. The subject is struck through.
  - edit. It stops to change files.
- **Choosing**: click the mark, right-click, or press p, r, s, f, d or e. The menus say what each does. Double-click edits the message.
- **Order**: rows are dragged within the range and drawn in place.
- **The range**: a line with a grip under the oldest row is dragged down to take in older commits, or up to leave them out. Only rows still picked in their place can leave.

#### Applying

- **The status bar** sums it up ("Changes: reordered, 1 combined, 1 dropped") with Cancel and Apply Changes. Nothing changes until Apply Changes, and it can't be pressed while there is nothing to change.
- **It runs one rebase** from the core's `plan`: every commit in its new order with its action, and the messages in the order git opens its editor. One Undo puts it all back.
- **Under the summary**, the core's `rewritePreview` says:
  - Which stacked branches move with it, and which stay and why.
  - Which branches are already pushed, and will need Force Push.
  - Which commits are expected to conflict. Their marks turn orange.
- **"Also move the stacked branches"** is shown when there are some. It is for this edit only, and starts from `rebase.updateRefs`.
- **A conflict** is resolved in Working Copy and continued, as in any rebase.

The Rebase sheets have the same checkbox, and draw the branch now and after the rebase as History does. The replayed commits are A′, the labels that move with it are green, and switching the checkbox redraws it. `amonhen rewrite-preview` prints the same.

#### Merges in the range

- The range can go past merges. The rebase then uses git's `--rebase-merges`: git writes the todo, and only the commands of the edited commits are changed. So merges and the commits they brought in are recreated as they were.
- A merge's row has no mark. Rows can't be dragged across it, and the commit right above it can't be combined with it.
- Split stays on the context menu, as it stops so the changes can be committed in parts.

## 7b. Shallow clones

A clone made with `--depth` or `--shallow-since` has only the newest part of the history. In the Clone sheet it is Recent history only (7c). Only shallow clones show the following.

- **After History's last row**, a band says "Older history isn’t fetched (shallow clone)". It is hidden while only a search's matches are shown. It has:
  - Fetch More: 100, 1,000 or 10,000 more commits, or Other… for any number (`git fetch --deepen=<n>`).
  - Up to a Date…: the commits made after it (`--shallow-since`).
  - Fetch All (`--unshallow`).
- **They run like Fetch**, with progress in the toolbar and Activity, a spinner in the band, and failures in the status bar. Nothing is recorded for Undo, as they only add history.
- **In the graph**, a commit at the boundary ends with a short dotted line: it has parents that aren't fetched. In the right column their IDs are dimmed, with "(not fetched)", and Go to Parent has nowhere to go.
- **The sidebar's History row** has a small ✂ mark. Repository Settings > Fetching and Folders has the same Fetch More and Fetch All (4.5).
- **In the CLI**, `amonhen log` ends with a line saying so, and `amonhen run` has the core's `deepen` (`commits` or `since`) and `unshallow`.

## 7c. Partial clones and sparse checkouts

A large repository may be cloned without file contents (a partial clone, `--filter=blob:none`) or have only some folders checked out (a sparse checkout). Except for the Clone sheet, only such repositories show the following. They are changed on Repository Settings > Fetching and Folders (4.5).

The sidebar's marks for them are left out while they would truncate a row's title, and stay in its tooltip.

### Clone

File > Clone… has Download, each choice with one sentence of help:

- **Everything**, the default: a plain `git clone`.
- **File contents when needed** (`--filter=blob:none`), for large repositories. A server that doesn't support filters makes an ordinary clone, and git's warning stays in Activity's output.
- **Recent history only** (`--depth`): 1, 100, 1,000 or 10,000 commits, or Other…. Older history can be fetched later (7b).

Treeless clones (`--filter=tree:0`) aren't offered.

**Check out only some folders** clones with `--sparse`, which takes only the top-level files, then asks for a folder with the picker of Fetching and Folders. Canceling leaves only the top-level files, and folders can be added later. Below git 2.27 it is disabled, with ⚠ and the version found.

`amonhen clone` takes `--filter=<spec>`, `--depth <n>` and `--sparse`.

### Partial clones

- **The sidebar's History row** has a small cloud mark, with the filter in its tooltip.
- **A diff** fetches the contents it needs in one go.
- **A History search with `contents:`** first counts the contents it needs that aren't fetched. They are the files changed by the commits within the search's `path:` and dates, and only trees are read to count them.
  - A sheet asks with that number: "This search fetches 8,249 file contents not fetched yet". They are then fetched in one go, where git alone would fetch them one at a time.
  - Past 50,000 it stops counting and fetches nothing. The sheet asks to narrow the search with `path:`, `after:` or `before:`, or to fetch all contents.
- **Why there is a limit**: git's handling of a list of IDs grows with its square. On linux, 640,000 took 128 seconds before anything was sent, while Fetch All Contents fetched all of linux again in 204 seconds.
- **Fetching in one go needs git 2.29**, which can fetch without telling the server what is already here. Otherwise servers such as GitHub send nothing. Older git fetches the contents one at a time as it reads them.
- **Once all contents are fetched**, the filter is gone. Nothing is counted, and fetching a content later doesn't write it back.

### Sparse checkouts

- **The sidebar's Working Copy row** has a small folder mark. Above the list of changes, Working Copy says "Only some folders are checked out (2)", and clicking it opens Fetching and Folders.
- **In a commit's diff**, a file in a folder that isn't checked out has Show in Finder, Open in Editor and Open with Default App disabled, with "This folder isn’t checked out".

### Maintenance and the CLI

- **`git maintenance`** is a switch on Fetching and Folders. git then prefetches every hour into `refs/prefetch/`, which History doesn't show, and writes the commit-graph. So the app's own writing (Settings > Performance) leaves such a repository alone.
- **`amonhen status`** adds one line for all of these: `shallow clone · partial clone (blob:none) · sparse checkout (2 folders) · git maintenance`.
- **`amonhen run`** has the core's `repositoryForm`, `fetchAllContents`, `sparseCheckout`, `disableSparseCheckout`, `treeFolders` and `maintenance` (`on`).

## 7d. Archives

`git archive` for the selected commit or HEAD: Commit > Export Archive…, History's commit menu, and the menus of branches, remote branches and tags.

- **The sheet** chooses:
  - The format: zip, tar.gz or tar. At first zip on macOS and tar.gz on Linux, then the last one used.
  - The top folder inside: `<repository>-<tag, branch or short ID>`, or none.
  - If wanted, one folder from that commit's tree.
- `.gitattributes` decides what is left out.
- **In a partial clone**, it says how many contents are fetched first, and asks.
- A save panel then chooses the file, and Finder (the file manager) shows it.

## 7e. Bundles

- **Saving**: Repository > Save Repository as Bundle… takes HEAD and every branch and tag. Save as Bundle… on branches, remote branches or tags in the sidebar takes those. git can clone or fetch from the file.
  - The sheet chooses all history, or only the commits after a tag, branch or commit the receiver has.
  - It refuses when there is nothing to save, or a shallow clone lacks the history. It asks when a partial clone must fetch contents first.
- **Cloning**: the Clone sheet's URL takes a bundle file, typed or with Choose Bundle….
  - Download is off for a bundle. One without HEAD shows Branch: to choose what to check out.
  - A bundle of only the commits after others is marked as one that can't be cloned.
- **Fetching**: Repository > Fetch from Bundle… lists the bundle's branches and asks the name to fetch them under (`refs/remotes/<name>/*`). It starts from the file's name and can't be an existing remote's. Tags aren't fetched. If the repository lacks the commits the bundle builds on, it stops with the reason.

## 7f. Submodules

- **The sidebar's Submodules group** lists them, with the URL and the branch followed in the tooltip. Marks at the right say: not checked out (the name dimmed), at another commit than the one recorded, changes inside, in conflict.
- **A submodule's menu**:
  - Update, git's default: the recorded commit, leaving nested submodules alone.
  - Update with Options…: the ones inside it too, or the latest commit of the branch it follows.
  - Open in New Window, Edit URL…, Branch to Follow… and Remove….
  - Remove asks whether to delete the data in `.git/modules` too. As in git it is kept by default, so adding the submodule again brings back commits not pushed.
  - Move Repository Data into .git/modules (`git submodule absorbgitdirs`), for one that keeps its data in its own folder: cloned by hand, then added.
- **The group's menu**:
  - Update All, Update with Options… and Sync URLs.
  - Add Submodule…: URL, folder (from the URL by default) and the branch to follow.
  - Run in Each Submodule…: a shell command in each folder, `--recursive` if chosen. The output is in Activity.
- **The Repository menu** has Add Submodule… and Update Submodules… too. **The Clone sheet** has "Check out submodules too", off as in git.

## 7g. Subtrees

Shown only when this machine's git has `git subtree`, as some builds leave it out.

- **The sidebar's Subtrees group** lists the folders added with it. The tooltip has the repository and branch used last, and whether the last import was squashed.
- **A subtree's menu**: Pull and Push start from the repository and branch used last, and Pull from the squash chosen last.
  - Pull… merges the branch into the folder. Conflicts stop like a merge's.
  - Push… sends the folder's commits to a branch.
  - Split… makes a new branch with only the folder's history.
- **The group's menu and the Repository menu** have Add Subtree…: repository, branch or tag, folder (from the URL by default) and Squash, off as in git.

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

- **The column headings** name each side by the operation in progress (the core's `mergeSides`). The left side is blue and the right side purple everywhere.
  - Merge: the current branch, and the branch being merged in.
  - Rebase: the branch being rebased onto (git's ours), and your commit being rebased.
  - Cherry-pick or revert: the current branch, and that commit.
- **Result shows no markers.** An unresolved conflict is a dashed box in its place. Saving with conflicts left writes the markers back.
- **The bands** connect each conflict with its place in Result, with a round button in the middle.
  - Before a side is taken, the arrow points at Result, and pressing it puts that side in. It goes below what is already there, so pressing both decides the order.
  - A taken side's circle is filled and its arrow points back. Pressing it takes the side out, and with nothing left the box comes back.
  - ⌥⌘← and ⌥⌘→ do the same for the selected conflict.
- **Dragging** a side into Result works too, with a line and a label that show whether it goes above or below. Dragging a taken group within Result reorders it, and dragging it back takes it out.
- **Lines put in Result** carry a mark in the color of where they came from (grey for Magic Merge and AI), numbered when a conflict has two.
- **Result can be edited** directly (`NSTextView`, with the OS's Japanese input). Undo also undoes taking and removing sides.
- **The … menu** has Resolve with AI, Explain with AI and Save. When the file has a common ancestor, it also has Use Base for This Conflict and Show Base Column. ⧉ is Open in a Separate Window.
- **Scrolling** is kept in sync, with the conflicts aligned. The bands absorb the differences in line counts.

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

### What it does, and from where

#### Translate Commit Message

- **From**: Translate at the end of the subject, shown while the pointer is over the details. Also View > Show the Message Translated (⌃⌘T; Alt+T in GTK4), the details' context menu and View Options.
- **What it does**: translates the subject and body, not the trailers, and shows the result where the message is. An AI's answer streams in place.
- **A line above the subject** says what translated it, or Translating…, or the error. Show Original there goes back, as does ⌃⌘T. Moving to another commit does too.
- **Done with** Apple Translation or the AI, as Settings > AI says.

#### Suggest Commit Message and Suggest Title and Body

✨ next to Commit writes the message, and ✨ next to a pull request's title writes its title and body (macOS only for now). Only when pressed.

- **From what**:
  - A commit message: the staged diff, and how the repository has written messages before.
  - A pull request: the commits' messages, the diff from where the branch forked, the chosen template (its headings are kept), and the last merged pull requests as examples.
- **It goes straight into the fields** as it streams, with no window. Description opens if it was folded.
- **Meanwhile** the fields are read-only, the count shows Suggesting…, and Commit or Create can't be pressed. ✨ becomes Stop, which brings back the text before. Closing the sheet does too.
- **Afterwards** one ⌘Z brings the text before back. ✨ again on the same suggestion asks without the cache.

#### Explanations, resolutions and questions

- **Explain Commit** (AI: Explain This Commit in View Options): what changed and why, and the places likely affected. With several commits selected, the whole range.
- **Explain Hunk**: ✨ Explain on the hunk's header while the pointer is on it, or the hunk's context menu.
- **Resolve with AI** and **Explain with AI** in the merge editor, for the selected conflict (below).
- **New Conversation** in the AI pane (macOS): a free question about the repository.

These open as conversations in the AI pane.

### The AI pane

#### Where it is

Settings > AI > Show conversations in chooses, and so does the Conversations menu.

- **Right Column**, the default: an inspector. The toolbar splits at its edge like Xcode's, and the main toolbar's items that no longer fit go into its » menu. Its width is remembered. When the window is see-through, the column is too.
- **Floating Card**: a card in front of the window, at its bottom right at first.
  - It is dragged by its header and resized from its edges. − collapses it to a small AI pill, which can be dragged too and opens it again.
  - It can go past the window's edges, moves with the window, and stays in front of it, but not of other apps.
  - Its place is kept per window, and its size across windows.
- **View > Show AI** (⌥⌘0, or AI in the toolbar) shows and hides the pane. Over the column, or on the card's header, are the conversation's name, Conversations and New.
- **Outside a repository window** (Try in Settings > AI, the merge editor, File History and Blame), a conversation opens in a small window.

#### Conversations

- **Each window has its own pane** with the repository's last twenty conversations, newest first. An explanation starts a new one. So does opening the pane with none.
- **They are kept on the Mac** per repository, local ones only, in `~/Library/Application Support/Amon Hen/conversations`. They come back even after the app is quit.
- **Close Conversation** deletes one. Delete Saved Conversations… in Settings > AI deletes all, after asking, as it can’t be undone. When none is left, the pane hides.
- **Use** also closes the conversation it was in. It isn't offered on a conversation opened again.

#### Questions and answers

- **It looks like common AI chats.** Questions are bubbles on the right. An explanation's first bubble is what was asked for and the files sent with it, such as Hunk Explanation · load.rs. Answers are drawn as Markdown, redrawn about four times a second while streaming.
- **The question's box** has +, the model (for Claude Code and Codex) and Send, which becomes Stop while an answer is coming. A line says what the AI is doing: Thinking…, or Reading load.rs….
- **+ attaches** to the next question the selected commit, Working Copy Changes, or Files… (text files). They show as chips (✕ removes one), and stay with every later question of the conversation.
- **Under an answer**: Copy, and on the last one Regenerate, Continue in Claude Code, and Use where there is something to use. An earlier answer's show while the pointer is on it.
- **Keys**: Return sends, and ⌥Return or ⇧Return adds a line. Use is ⌘Return (Ctrl+Return in GTK4).

#### What is sent

- **Every question** carries the original prompt, its files and the conversation so far. The CLIs are started without a session, and Apple Intelligence has none. So it works the same with every AI, and the cache works per question.
- **A follow-up to a resolution** keeps the JSON format, so Put in Result takes the revised one. A follow-up that fails is left out of the conversation and put back in the field.
- **An explanation of a hunk** sends the whole file it is in: after the change in History, the working tree's in Working Copy. Apple Intelligence gets it when it fits.
- **Claude Code and Codex can read other files**, as they run in the repository with only reading allowed: Read, Grep and Glob for Claude Code, a read-only sandbox for Codex.

#### Continue in Claude Code

Opens an interactive Claude Code in Terminal, at the repository. It is offered when Claude Code is found and the repository is local.

- Its first message is the last prompt, the last answer, and a note to summarize and wait.
- It runs a `.command` file, which needs no Automation permission and removes itself and the context file when it starts. GTK4 runs the same script with `sh` in the desktop's terminal.
- That Claude Code uses its own permission settings and the CLI's default model, unlike the pane.

### Conflict resolution

- **Magic Merge goes first**, and AI gets only what is left. What can be decided mechanically is faster and brings no errors.
- **What is sent**: the selected conflict's Current, Incoming and Base text and the file's path (`{{ours}}`, `{{theirs}}`, `{{base}}`, `{{path}}`), not the whole file. Claude Code and Codex can read the repository's files.
- **The response's format is fixed**: the resolved text per conflict and a short reason, as JSON. One with the wrong shape or number of conflicts, or with conflict markers left (`<<<<<<<`), is discarded with an error.
- **Result doesn't change until Put in Result**, which replaces that conflict. ⌘Z puts it back. Nothing is marked resolved by it.

### Which AI

One is chosen in Settings > AI for every purpose.

- **It starts as** Apple Intelligence where that is available, otherwise Don't Use. A CLI that is found is never used on its own.
- **When the chosen one can't be used**, or none is chosen, the AI buttons don't appear. Settings > AI says why: not found, with what to install, or why Apple Intelligence can't be used.

#### Claude Code and Codex

- **Started as child processes**, with the prompt and diff on standard input, and the streamed JSON read back. The CLI's login handles the keys. On an SSH host's repository too, the CLI runs locally.
- **The commands**:
  - Claude Code: `claude -p --output-format stream-json --verbose --include-partial-messages --tools "" --no-session-persistence --setting-sources user`, in an empty temporary directory, so it doesn't read the repository's CLAUDE.md.
  - Codex: `codex exec --json --sandbox read-only --skip-git-repo-check -`.
  - In the AI pane they run in the repository, with reading allowed (above). Nothing else here needs to write files or run commands.
- **The model** is remembered per CLI and passed with `--model` (`-m` for Codex).
  - Claude Code: Haiku 5.5, Sonnet 5.5, Opus 5.5 or Fable 5.1. It starts from the fast `claude-haiku-5-5`.
  - Codex: the ones in `~/.codex/models_cache.json`.
  - Both: CLI default, and Other… for any name.
- **In the code**, the calls are behind the `Assistant` trait in `amonhen-assist`, a small crate outside the core, with one implementation per CLI. Each reads its own output and checks the version, as the shape of Codex's events changes easily. GTK4 and Windows use that crate. macOS has its own implementation in Swift (`Assistant.swift`).

#### Apple Intelligence

On the device, through the Foundation Models framework, from macOS 26.

- Nothing leaves the Mac, so there is no question per repository.
- It reads only about 4,000 tokens, so the longest variable, usually the diff, is cut to fit. It is good for translations and short explanations. Claude Code or Codex is better for large commits and conflicts.

#### Apple Translation

Translates commit messages without an AI and without leaving the Mac, from macOS 15.

- Its session comes only from SwiftUI's `translationTask`, which also asks to download a language the first time. So a small invisible SwiftUI view sits in the commit details.
- The message is split into the subject, paragraphs and list items. Wrapped lines are joined, as translating line by line breaks sentences.
- Indented and fenced code is left as it is. From macOS 26.4, inline code, paths, commit IDs and URLs are marked not to be translated.
- A message already in the target language isn't translated. It follows no instructions, so the prompts don't apply, and the translation arrives all at once.

### Prompts (Settings > AI > Prompts by Purpose)

- **Purposes**: Translate Commit Message, Explain Commit, Explain Hunk, Suggest Commit Message, Suggest Pull Request (macOS), Resolve Conflict, Explain Conflict and Question. They are tabs with short names.
- **Editing** is in place, in a monospaced text area, saved as it is typed. Under it are the variables, Customized (while it is edited), Restore Default and Try. Text equal to the built-in prompt removes the file.
- **Try** sends the prompt with a sample diff and message, without the cache.
- **Variables**: `{{diff}}`, `{{message}}`, `{{files}}`, `{{language}}`, `{{path}}`, `{{hunk}}`, `{{base}}`, `{{ours}}`, `{{theirs}}`, `{{recent_messages}}`, `{{branch}}`, `{{commits}}`, `{{template}}`, `{{recent_pull_requests}}` and `{{question}}`. Each purpose lists its own, and an unknown one is an error.
- **The response's format** is the app's. It is added at the end, and editing can't change it.
- **Saved in** `~/Library/Application Support/Amon Hen/prompts/<purpose>.md`, so it can be edited by hand and kept with dotfiles.
- **A repository's own** `.amonhen/prompts/<purpose>.md` comes first. As it arrives with a clone, its contents are shown for confirmation the first time and whenever they change.

### Asking first, and the cache

- **Before sending**, the app shows what will be sent (the diff's size, the number of files), and offers Don't Use in This Repository. It also says that the AI can read the repository's files.
- **Forget Per-Repository Permissions** clears these answers. It doesn't ask, since the next use only asks again.
- **Large diffs** are cut at 60,000 bytes, with a note that the rest is left out.
- **Results** are kept in the persistent cache by commit ID, kind, language, CLI, model and the prompt's hash. The second time is instant, and editing a prompt fetches again.

## 10. Activity (internal operations, history, performance)

Window > Activity (⌥⌘A). Also opens from the toolbar spinner. One for the whole app, not per repository.

| Tab | Details |
| --- | --- |
| Operations | Running and finished operations. The git command line, start time, duration, exit code, standard output and error. Running ones show progress (bytes received for fetch and clone) and can be cancelled. Failed ones are red, and the bar notification jumps here. All, git or Commands, Failures Only and a filter field narrow the list, which keeps up to 1,000 |
| History | The operation log (oplog). Operation name, HEAD before and after, changed refs. Choose a row and Undo to Here |
| Performance | A table of times: the count, p50, p95, the longest and the last, over the last 500 of each. p95 is orange past two frames (16.7 ms). Below it, what each repository's History cache wrote |
| Events | File change notices and the reloads they cause, up to 500 |
| Daemon | The shared daemon's repositories, and this app's connections to daemons with the bytes sent and received |

- The core records operations and measurements in a ring buffer (with a size limit), and the FE reads it only while Activity is open (no drawing cost when closed).
- Export JSON… on Operations writes them to a file (for bug reports and comparing measurements).

## 11. Menus

Make every operation available from the menus. Shortcuts do not follow other clients; they follow our own consistent rules.

| Modifier | Operations assigned |
| --- | --- |
| ⌘ + key | macOS standard (⌘N, ⌘T, ⌘O, ⌘W, ⌘F, ⌘G, ⌘Z, ⌘,), plus switching views (⌘1 Working Copy, ⌘2 History, ⌘4 Stashes, ⌘5 Reflog; ⌘3 is unused), Refresh (⌘R), Commit (⌘↩), Repository Settings (⌘;) |
| ⌃⌘ + letter | Syncing with remotes (Fetch, Pull, Push) and Clone (⌃⌘C); Show Sidebar (⌃⌘S) is macOS's |
| ⌥⌘ + letter | Local writes (Stash, Pop ⌥⌘⇧S, New Branch, New Tag, Merge, Rebase, Undo ⌥⌘Z), plus Filter Branches (⌥⌘F), Activity (⌥⌘A) and Go to Parent / Child (⌥⌘↓ / ⌥⌘↑) |
| ⌘⇧ + letter | Opening and finding (Quick Open, Find in History, Switch Branch, Go to HEAD, Repositories), plus Commit and Push (⌘⇧↩) |
| Exceptions | Show AI (⌥⌘0), Wrap Long Lines (⌥Z) and Show the Message Translated (⌃⌘T) fit none of the rows above |
| No modifier | Only when a list or diff has focus (Space, `D`, `J`, `K` and so on) |

- Use the initial letter (F for Fetch, P for Push). When initials collide, the more frequently used one gets it.
- macOS's "Keyboard > Keyboard Shortcuts > App Shortcuts" can change shortcuts by menu name, so the app has no screen for editing them.

### The macOS menu bar

Items from `crates/commands` keep its sections. The rest are the standard ones.

**Amon Hen**

- About Amon Hen; Check for Updates… (only in the apps we distribute); Settings… ⌘,; Services ▸.
- Hide Amon Hen ⌘H, Hide Others ⌥⌘H, Show All; Quit Amon Hen ⌘Q.

**File**

- New Tab ⌘T, New Window ⌘N, Open… ⌘O, Quick Open… ⌘⇧O, Clone… ⌃⌘C, Open Recent ▸.
- Pair iPhone or iPad…; Close ⌘W.

**Edit**

- Undo ⌘Z, Redo ⌘⇧Z: text edits and settings pages, not git operations.
- Cut, Copy, Paste, Select All.
- Find… ⌘F, Find Next ⌘G, Find Previous ⌘⇧G, Find in History… ⌘⇧F.

**View**

- Working Copy ⌘1, History ⌘2, Stashes ⌘4, Reflog ⌘5.
- Refresh ⌘R, Rebuild History, Verify Signatures Again.
- Show Sidebar ⌃⌘S, Show Tab Bar ⌘⇧T, Wrap Long Lines ⌥Z, Show AI ⌥⌘0, Show the Message Translated ⌃⌘T.
- History's display menu, the same as on its bar and header:
  - Order: Date Order, Topological Order.
  - Items: Branches and Tags, Author, Date, Commit ID, Signature, CI Status.
  - One Line per Commit, Highlight Ancestors, Fold All Merged Commits, Show All Merged Commits.
  - Commit Details: Monospaced Commit Message, Show Avatars, Changed Files as Tree.

**Navigate**

- Switch Branch… ⌘⇧B, Filter Branches… ⌥⌘F.
- Go to HEAD ⌘⇧H, Go to Parent ⌥⌘↓, Go to Child ⌥⌘↑.

**Repository**

- Fetch… ⌃⌘F, Pull… ⌃⌘L, Push… ⌃⌘P (Publish… without an upstream), Force Push….
- New Branch… ⌥⌘B, New Orphan Branch…, Rename Branch…, Set Upstream…, Clean Up Branches…, New Tag… ⌥⌘T.
- New Worktree…, Prune Worktrees, Add Remote…, Add Submodule…, Update Submodules…, Add Subtree….
- Merge… ⌥⌘M, Rebase… ⌥⌘R, Compare with Previous Version, Apply Patch…, Save Repository as Bundle…, Fetch from Bundle….
- Continue, Skip, Abort.
- Stash… ⌥⌘S, Pop… ⌥⌘⇧S, Delete Ignored Files….
- Undo… ⌥⌘Z (Undo <operation>… when there is one).
- Repository Settings ⌘;.
- Create Pull Request…, Open on GitHub.
- Open in Terminal, Open in Editor, Show in Finder.

**Commit**

- Commit ⌘↩, Commit and Push ⌘⇧↩ (Commit and Publish… without an upstream), Stage All.
- Save as Patch…, Export Archive….

**Window**

- Minimize ⌘M, Zoom.
- Show Next Tab ⌘⇧], Show Previous Tab ⌘⇧[, Move Tab to New Window, Merge All Windows, Move Tab to Window ▸.
- Repositories ⌘⇧R, Activity ⌥⌘A; Bring All to Front.

**Help** has only the standard search field.

What three of the Repository items do:

- **New Orphan Branch…** starts without history: empty (`git switch --orphan`), or keeping the current files staged (`git checkout --orphan`).
- **Clean Up Branches…**, also on the Branches heading's menu, lists branches in one sheet under a heading per reason. One Undo brings them back.
  - Merged into the default branch, or by a pull request on GitHub.
  - Whose upstream is gone. These are left unchecked.
- **Delete Ignored Files…** lists what `git clean -X` would remove, with folders as one entry, and deletes them behind a red button.

### GTK4's shortcuts

The same table with Ctrl for ⌘, and Alt for both ⌃ and ⌥. Where keys collide or the desktop uses one, GTK4 changes it:

- None for New Tag, as Ctrl+Alt+T opens a terminal on Ubuntu and the like.
- None for Filter Branches, which would be Fetch's Ctrl+Alt+F, and for Go to Parent and Child.
- F9 for Show Sidebar.

GTK4 calls Show in Finder "Show in Files".

### Where commands are defined

Once for every front end, in `crates/commands` (amonhen-commands).

- **Each command** has its id, English title (also the translation key), tooltip, menu section, and a shortcut for every platform: `Primary+Shift+B` is ⌘ on macOS and Ctrl elsewhere.
- **Tests** check that ids are unique, that shortcuts don't collide on either platform, and that every translated title has both translations.
- **GTK4** uses the crate directly, and the id is its action name (`win.<id>`).
- **macOS** gets a generated `CommandTable.swift`, committed and kept in step by a test. `Commands.swift` only binds the selectors.
- **Each front end decides** where the sections go, and which commands are enabled. On GTK4 they are in the Repository button and the primary menu.
- **Context menus** use the same names as the menu bar. Titles with a target come from `Commands.swift`: "New Branch from …", or "Copy Short ID", with 8 characters everywhere.

### Everything is in the window too

So that GTK4 can have the same window without a menu bar:

- **≡ (More)** in the toolbar, the same list as GTK4's primary menu:
  - Quick Open, New Worktree, Prune Worktrees.
  - Create Pull Request, Open on GitHub.
  - Open in Terminal, Open in Editor, Show in Finder.
  - Rebuild History, Verify Signatures Again.
  - Repository Settings, Activity, Settings.
- **Refresh ▾**: Rebuild History and Verify Signatures Again.
- **History's bar**: Go to HEAD and the display menu.
- The sidebar toggle in the toolbar, and the find button above a commit's diff.

Other rules:

- **Unavailable items** are disabled, not removed, so their place can be remembered.
- **Undo for git** is Repository > Undo (⌥⌘Z), apart from Edit's ⌘Z, so that ⌘Z never unexpectedly reverts a git operation.

### The status bar

One bar at the bottom of the window holds what is going on. GTK4 uses an action bar for the same.

- A merge, rebase or cherry-pick in progress: Continue, Skip, Abort.
- A failure: the cause, the next step, and Details. It goes away once a later operation succeeds.
- A lost connection.
- For a few seconds, what a finished operation did ("Pushed main to origin/main").

### What asks first

It goes by experience, not by whether it can be undone.

- **These ask**:
  - What talks to a remote: Fetch, Push, tags on a remote.
  - What moves HEAD, a branch or the working tree: Checkout, Pull, Merge, Rebase, Reset, Cherry-pick, Revert, Apply, Pop, Undo, Fast-Forward.
  - What deletes: branches, tags, stashes, commits, file changes, a worktree.
- **What stays inside the window doesn't**: Refresh, Stage, Unstage, discarding selected lines, Favorites, Archive.
- **Two exceptions** run at once. Fetch on rows of the Repositories list is a quick way to refresh many repositories, and moves no branch of yours. Choosing a branch in the branch switcher checks it out.
- **The same operation asks the same way** from the toolbar, the menu bar, a context menu, a drag or a page's own button. A sidebar Merge or Rebase shows the toolbar's sheet without the choice of what to merge.
- **One sheet per operation**, attached to the window, never an app-modal alert. Anything to choose first is in it: the upstream, Soft / Mixed / Hard, the message.
- **No dialog to say no.** For "Nothing to push", "No branch is checked out" and "No remote to publish to", the control is disabled and its tooltip says why. What is known only after looking, such as no branches to clean up, is said in the sheet that looked.

### Wording of confirmations

- **The title** is one question that starts with the verb and names the target ("Delete feature?"). A failure is titled "Couldn't <operation>".
- **The message** is at most two sentences. It ends with "You can Undo this (⌥⌘Z)." or "This can't be undone.".
- **The button** repeats the title's verb, never "OK". "…" is only on items that open a sheet.
- **Red** is for everything that can't be undone, and Return doesn't press it:
  - Every confirmation that ends with "This can't be undone.": Force Push, pushing, deleting or replacing tags on a remote, and Prune.
  - Also removing a remote, a submodule or a worktree, deleting untracked or ignored files, and forgetting rerere's resolutions.
  - Closing the merge editor without saving.
- **Fields** have a label on the left without a colon, and show the default faintly while empty. The button stays disabled until the required ones are filled.
- **Names in menus** longer than 40 characters are cut in the middle ("feature/a-rather-lo…graph-cope-with-it"). What is copied or acted on is the whole name.

In Japanese:

- **git's verbs stay in English**: capitalized in titles, menus and buttons ("feature を Merge しますか？"), and lower case when a text explains git itself. A title reads target, then verb ("vendor/tree を Pull").
- **One word for each**:
  - Deleting is 削除, removing a remote, a worktree and the like is 取り除く (above), and clearing a cache is 消去. Adding is 追加, and Rename is 名前を変更.
  - A window is ウインドウ, as in macOS.
  - Getting contents or history is 取得, while the remote operation stays Fetch.
  - 片付ける is only Clean Up Branches. An optional field says （任意）.
- **Explanations** that end in a full stop are polite (です・ます).

## 12. Integration with GitHub and others

| Feature | Details |
| --- | --- |
| Remote detection | From the URL of origin and others |
| Pull Requests | A list of the open ones in the sidebar, newest first, up to 50. In a fork, those sent from it. Each has its state (draft, review, CI), and can be checked out or opened in the browser |
| CI status | ✓ / ✗ / ● on branch heads and each commit in History |
| Avatars | GitHub's with a GitHub account, otherwise Gravatar |
| Clone | Choose from the list of your own repositories |

- **Accounts are left to `gh`**, the GitHub CLI. The app never touches tokens (log in with `gh auth login`). Without gh, these features are not shown. `AMONHEN_GH` names the gh to run before those in the usual places. GitLab and Gitea come later.
- **gh runs in the background** and never makes the UI thread wait. What can't be read goes to Activity's Events, and nothing else is affected.
- **CI status** is read only for the visible range, conditionally with an ETag, and kept in the persistent cache.
- **In the code**, this is inside the macOS app now. When GitLab and others are added, it moves to a crate outside the core, swappable through `HostingProvider`.

### Creating a pull request

- **From** the Repository menu, a local branch's context menu, and the branch's status popover. The popover offers it once the branch is pushed and has no open pull request, and otherwise shows the open one.
- **A branch not pushed yet**, or ahead of its upstream, gets the Push confirmation first. The pull request can then wait for its CI.
- **Not from the default branch**, unless origin is a fork on GitHub.
- **From a fork**, pull requests go to its parent as `owner:branch`, from any branch.
  - A branch the fork doesn't have at the same commit is first pushed to the fork's branch of the same name. Its upstream is left as it is.
  - Pull Requests lists the ones the fork's owner opened from it.

The sheet can be resized. On the left are the commits it brings in, with the selected one's full message below. On the right:

- **Title**, with its length. It starts as the only commit's subject, or the branch's name in words when there are several.
- **Base**, from the target repository's branches with a search field.
  - It starts at the branch this one is stacked on, the nearest of those among its ancestors, else the default branch.
  - Changing it reads the commits again, and the title and body too while they are untouched.
- **Template**, from the target's default branch.
  - GitHub's: `pull_request_template.md` in `.github/`, the root or `docs/`, and the files in `PULL_REQUEST_TEMPLATE/`.
  - Those of GitLab, Gitea, Forgejo and Azure DevOps in the same repository, used only when chosen.
  - Switching swaps the template at the end of the body, and asks first when its text was edited.
- **Body**, with Write and Preview and a 72-column guide. It starts as the only commit's body, or the subjects as a list, oldest first, above the template.
- **✨** has the AI write the title and body in place (chapter 9).
- **Create** is ⌘↩, and there is Create as Draft.

What is typed is kept as a draft per branch. Cancelling and a failed create keep it, and after a failure the sheet comes back as it was. Start Over drops it.

## 13. Language

- The app is written in English and localized; Japanese is the first translation (`apps/macos/Localization/ja.lproj/Localizable.strings`, used through `L()` in `Localization.swift`). The language follows the system's preferred languages.
- git's operations and the app's screens keep their English names in every language, because those are the words people search for and see in git's own output. A button or menu item that is only such a phrase ("New Branch…", "Stage Lines") is not translated.
  - Screens and their parts: Working Copy, History, Activity, Repositories, Branches, Remotes, Tags, Stashes, Pull Requests, Summary, Description, Diff, Blame.
  - Operations: Commit, Amend, Push, Pull, Fetch, Merge, Rebase, Stash, Pop, Cherry-pick, Revert, Reset, Squash, Fixup, Reword, Stage, Unstage, Discard, Clone, Undo, Continue, Skip, Abort, Force Push, Fast-Forward.
  - HEAD.
- Everything else is translated: standard macOS menus and items (with Apple's wording), explanations, confirmations, placeholders and tool tips. In Japanese prose ブランチ, タグ, リモート, 上流, コミット, 作業ツリー and コンフリクト are used as nouns, and a commit's author and committer are 作者 and コミッター.
- The core (Rust) is localized the same way (`tr!` in `amonhen_model::i18n`, Japanese in `crates/model/src/i18n/ja.strings`). The language comes from the side that shows the text:
  - The app passes its UI language over FFI.
  - The CLI reads `LC_ALL`, `LC_MESSAGES` and `LANG`.
  - The shared daemon and SSH hosts answer each connection in the language its hello named. The daemon's own work uses `AMONHEN_LANG` from whoever started it.
- git's own messages stay English, as it runs with `LC_ALL=C`.
- The VSCode extension's UI is not localized yet.

## 14. Worktrees

Tools such as Claude Code create worktrees all the time, for example under `.claude/worktrees/`. Opening each one as another repository is tedious, so a repository's worktrees live in its tab. The design follows git's own model.

### What git says, and what the app keeps

- **Worktrees are peers.** Each is a working tree with its own HEAD and index, and the main one only holds `.git`. The app lists them like `git worktree list`, the main one first.
- **Shared by all**: branches, tags, remotes, objects, the stash list and config.
- **Each one's own**: HEAD, the index, the working tree's files, and an operation in progress.
- **The worktree it edits.** git commands act on the worktree they run in, so the app keeps one.
  - What touches HEAD, the index or the working tree goes there: checkout, commit, amend, stage, discard, merge, rebase, pull, reset, cherry-pick, revert, stash and Undo.
  - Repository-wide commands work the same from any: fetch, remotes, and creating, renaming or deleting branches and tags.
- **A branch can be checked out in only one worktree**, and the app never forces it (`--ignore-other-worktrees`).
  - Choosing a branch that another worktree has checked out moves the edited worktree there. If that folder is gone, it offers Locate Moved Folder….
  - Such a branch can't be deleted, so Delete isn't offered.
- **The Undo log** is per worktree, like HEAD (`<git dir>/amonhen/undo.json`). Undoing something that moved a shared branch is seen from every worktree.
  - The app, the engine and the VSCode extension all write it, so it is replaced as a whole and never read half-written.
  - One that can't be read is an error, not an empty log, so it is never overwritten. A broken one is set aside as `undo.json.broken-<time>`, and Undo says so.

### Marks

- **✎** is the edited worktree, **⌂** the main one, and **⑂** a linked one. They are the same everywhere.
- **"The current branch"** is the edited worktree's: bold with an accent icon in Branches, the filled label in History, and Branch in the toolbar.
- **In Branches**, a branch checked out in a linked worktree has ⑂ with a green icon, and the worktree in its tooltip. The main working tree's branch has ⌂, and the current branch has ✎ when there are two or more worktrees.
- **The worktree mark comes last**: such a branch still shows its upstream counts and its merged and gone marks, and ⌂ or ⑂ follows them (`↑28 ⑂`). Its status names the worktree too. The branch switcher says "in the worktree …".
- **In History**, each worktree's HEAD has a label with its mark and the number of changed files, before the branch labels. A linked worktree's branch label is green.
- **On a detached HEAD** there is no branch, so the worktree shows only in the list of worktrees and in History.

### Viewing them all

Under Working Copy in the sidebar, every worktree is listed with its number of changes. Picking one edits it and shows its changes.

- **Order**: the main worktree, then the rest by name (w2 before w10).
- **"No changes N"** folds the ones without changes, closed at first. The main worktree, the edited one, and a missing or locked one always show.
- **Folders with the same name** show enough parent folders to tell them apart (`aslr/src`, `ssp/src`).
- **Working Copy** shows only the edited worktree's changes. An earlier version listed every worktree's there, which was hard to scan with many.

### Editing one

- **The toolbar** shows the edited worktree (✎ name) next to its branch. It is changed there or in the sidebar.
- **Confirmation sheets** name the worktree ("Pull into gui-gtk4").

### Elsewhere

- **The repository page and lists** show worktrees under their repository, not as repositories of their own, also when a scan finds them.
- **Opening a worktree's folder**, from the CLI or the Finder, opens its repository's tab with that worktree edited.
- **The CLI** works on the worktree it runs in, as git does. `amonhen worktree` mirrors `git worktree` (list, add, remove, prune).

### Creating, moving and removing

It is done with git (`git worktree add`, `remove`, `prune`, and `list --porcelain`), never by editing `.git/worktrees`.

- **New Worktree…** starts from a branch or commit, with the folder chosen.
- **Remove Worktree…** asks when there are changes, then uses `--force`. For a locked one it is Unlock and Remove Worktree…, and the sheet gives the lock's reason.
- **Lock…**, with a reason, keeps git from pruning, removing or moving it. **Move…** is `git worktree move`.
- **When its folder is gone**, a worktree is shown as prunable, with Locate Moved Folder… (`git worktree repair`, git 2.29). Prune never takes locked ones.
- Show in Finder, Open in Terminal and Open in Editor are there too.

### Counting the changes

The other worktrees are not opened to count their changes. Only the edited one and the two edited before it stay open.

- **The opened repository's engine** runs `git status` in each, eight at a time, and answers for all in one request (`worktreeChanges`). Over SSH one connection serves them all.
- **It counts again only what changed.**
  - It watches every worktree's HEAD and index under `<git dir>/worktrees`, so staging, commits and checkouts show within 10 seconds.
  - It counts the worktrees with changes again every 30 seconds.
- **The window asks** every 10 seconds while in front, which runs no git when nothing changed. Every 5 minutes it counts everything, to see a clean worktree whose files were edited without staging.
- **The worktrees' files aren't watched.** Linux's inotify uses a watch per folder, at 1 to 2 KB of kernel memory each.
  - A large tree like minix has 17,000 folders, so a few would reach the per-user limit. That is 1% of memory: about 100,000 on a 16 GB machine, and never more than about a million.
  - Even a few cost tens of megabytes, for numbers that may lag a little.

## Implementation order

Starting with what has the biggest felt effect and fewest dependencies. At each step, update the checkboxes, as with "Implementation order" in `docs/design.md`.

One line per step. What each step built was recorded here until 2026-12-31 and is in [that version of this page](https://github.com/fukusaka/amonhen/blob/ba7dd70c86f98840d6228edc52cbe2388238e9e2/docs/ux.md#implementation-order). The reasons behind choices are in [the journal](journal/README.md).

- [x] U1. Complete menus and tidy shortcuts, the Settings window, File > Clone…
- [x] U2. Reorganize the toolbar (buttons with menus, Merge, Rebase, Pop, the Activity spinner, search field, customization)
- [x] U3. Rearrange Working Copy's left column (commit input on top, List / Tree / Flat, filter) and strengthen the commit input
- [x] U4. A single HEAD → working tree diff with per-line checks, line selection in the gutter, and key operations
- [x] U5. Show History details in full, and drag the boundaries
- [x] U6. A PR-style diff in History (all files stacked vertically; Viewed isn't there)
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
- [x] U22. Settings… > SSH Hosts, now in Settings… > Git (chapter 3)
- [x] U23. Range Diff (section 5d)

## Decisions

| Question | Decision |
| --- | --- |
| Working Copy list | A single checkbox list (shows the index state as is; ▣ when partial). Staged and Unstaged sections can be chosen instead (chapter 4) |
| Default History diff | All files stacked vertically. Huge commits (over 200 files or so) automatically switch to the single-file view (going ahead with the proposal and revisiting after use). Now always stacked, with files over 1000 changed lines collapsed |
| Merge editor layout | Only the three columns Current, Result, Incoming (Base can be added on the left) |
| AI backend | A local CLI (Claude Code or Codex) or Apple Intelligence on the Mac, chosen in settings (by default Apple Intelligence where it is available, otherwise none; a CLI is never chosen on its own; not split per purpose) |
| Shortcuts | Decided by our own rules (not matching other clients) |
| Refresh | Stays in the toolbar (⌘R) |
