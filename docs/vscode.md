# VSCode extension design notes

[日本語](ja/vscode.md)

## Overview

A personal extension for working with Git comfortably in VSCode. It lives in `apps/vscode` (paths below are relative to it) and
bundles the Amon Hen engine (the same as the app and the CLI). It is not published on the Marketplace; the `.vsix` is
distributed through GitHub Releases.

| Requirement | Category |
| --- | --- |
| Sidebar (Branches / Remotes / Tags / Stashes / Submodules / Subtrees) | Required |
| Merge / rebase / push by dragging and dropping branches | Required |
| Flexible commit editing (reword / squash / fixup / drop / reorder / split) | Required |
| Building commits finely, by hunk and by line, from the diff view | Required |
| Conflict resolution | Required |
| Rich diff display | Desired |
| Works over Remote-SSH | Desired |
| Fast even on large repositories | Desired |

VSCode's UI components offer little freedom, so instead of building a dedicated Git client's screens wholesale, the core operations are mapped onto VSCode's components. Currently the nav is in a sidebar TreeView, the contents in a Webview in the editor area (the main view), and conflicts are resolved in the standard 3-way merge editor (see "Bringing the UI into one Webview").

## Overall structure

With `extensionKind: ["workspace"]`, the extension host runs on the SSH host during a Remote-SSH connection, and git and
the engine run there too. That takes care of most of the over-SSH support.

```
Local (VSCode UI)                    Remote (extension host, the Remote-SSH host)
┌──────────────────────┐            ┌──────────────────────────────────────────────┐
│ TreeView (nav)       │            │ UI layer: providers, Webview communication   │
│ Webview (main view)  │──postMessage──▶      ▼                                   │
│ 3-way merge editor   │   (via SSH)  │ State management ◀── vscode.git API          │
└──────────────────────┘            │ (change events)                              │
                                    │        ▼                         ▼           │
                                    │ src/daemon/ (default)    git execution layer │
                                    │ front API client         (fallback)          │
                                    │        ▼                         ▼           │
                                    │ shared daemon            git CLI             │
                                    │ (amonhen --serve)                            │
                                    │        ▼                         ▼           │
                                    │ repository                                   │
                                    └──────────────────────────────────────────────┘
```

The Webview is rendered locally, and only its communication with the extension host goes over SSH. Large diffs and logs
are sent in parts: one file, or 200 rows, at a time.

## Engine (shared daemon)

The default path. `src/daemon/` finds the bundled engine for the host (`bin/amonhen-<os>-<cpu>`), installs it with `amonhen install`, and talks to the shared daemon (`amonhen --serve`) through the front API. The protocol is in [front.md](front.md), and why it connects this way in [the journal](journal/2026-10-17-vscode-front-api.md).

- **What goes through it**: History, diffs, the Working Copy and writes. The daemon keeps the History, the search index and SSH connections, and shares them with the app and the CLI.
- **Without it**, everything runs on the extension's own git execution layer. This is when there is no matching engine, or `amonhen.daemon.enabled` is off. The parts below on spawning git, `cat-file`, rebase plans and line-level staging describe that path.
- **Features that came after the engine** are built on it only, with the core's commands through `run`. Without it, their sidebar rows and commands are hidden (the `amonhen.engine` context key).

### History and its search

- **Rows**: the row count is known, so the webview asks only for the rows coming into view (`historyRows` by 200). It can jump to a match far down without loading what lies before it.
- **Search** is the core's, with the app's syntax (`historySearch`), and exists only on this path.
  - A `contents:` search polls `historySearchPartial` every 300 ms to color the matches found so far.
  - In a partial clone it asks first, with the count from `historyContentsToFetch`. Over the limit, it asks to narrow the search.
- **Matching Only** swaps in the core's History of the matches (`historyMatching`), keeping the selected commit.

### Undo

The log is the same file in the same format as the core's (`<git dir>/amonhen/undo.json`). Both replace it as a whole, and treat it the same way when it can't be read or is broken (`docs/ux.md`). `delegation.ts` keeps operations the core already records from being recorded again.

### Names from the mailmap

People are shown by their mailmap names on both paths.

- **The engine** maps them in the core. The details also carry the recorded name and email, shown under the name when they differ.
- **The git execution layer** reads `log.mailmap`, and takes `%aN` and `%aE` for History rows, as `%aN` maps even when `log.mailmap` is false. It maps the details with `git check-mailmap`.
- **When they are read again**: when `.mailmap`, a config file or the file `mailmap.file` names changes. Their modification times are read on each refresh. git is asked where `mailmap.file` points only after a config file changes.

### Pictures and formulas

The engine draws nothing. In All Files and in the previews of changed files, Mermaid and DOT diagrams, math, Android VectorDrawable pictures and the SVG mobile check come from the drawing helper `amonhen-render` ([its protocol](front.md#the-drawing-helper-amonhen-render)).

- **It is bundled next to the engine** (`bin/amonhen-render-<os>-<cpu>`, or next to `amonhen.daemon.path`'s engine), and started for each file shown (`src/daemon/render.ts`).
- **Markdown**: the engine's `markdownBlocks` only parses it. The extension sends the diagram fences and formulas to the helper with the webview's theme colors, and answers its requests for DOT images and VectorDrawable resources from the same commit, or from the working tree for the Working Copy.
- **Without the helper**, or when it fails, they stay as code and text.
- **The settings** `amonhen.diagrams.*` and `amonhen.math.*` have the same choices and defaults as the app's. An imported Mermaid theme is a file path, and the system time zone is the webview's. Changing them redraws the open file.
- **The SVG mobile check** compares the original with the chosen renderer's picture, in the same comparison as image diffs. Android and flutter_svg are ported importers, and iOS and react-native-svg approximations.

### Pages of the main view

- **Range Diff** has the ranges on top (editable), the pairs (= ! < >, Changes Only) on the left, and on the right the diff of diffs of a changed pair, or the commit of any other. The sidebar has a row for it while it is open.
  - It opens from Compare with Previous Version on a local branch, the palette, two commits selected in History, and Compare with Current HEAD on a Reflog row.
  - The engine runs the core's `previousVersion` and `rangeDiff`. The git execution layer reads the branch's reflog (`git log -g`) and runs `git range-diff` itself.
- **Reflog** has HEAD's reflog (the core's `reflog`) on the left, and the selected entry's commit on the right. It reloads when HEAD moves.
  - Entries no ref reaches are marked "not on any branch".
  - Its buttons and context menu create a branch or tag there, check it out (detached), reset to it, show it in History, and copy its ID or name. Show in History switches to All Branches when the current scope lacks it (`historyRowOf`).
- **Show Daemon** (the sidebar's ⋯ and the palette) is like the app's Activity > Daemon. It reads `amonhen daemon status` every 2 seconds while shown.
  - Whether the daemon is running (pid, version, uptime, connections, socket), with Start or Stop. Stop disconnects the window's repositories, and Start connects them again.
  - The repositories it has open (SSH traffic, connections, History, watching, search index), and this window's connections to it.

### Reset and Checkout

- **Reset Current Branch to Here…** (History's commit menu and Reflog) asks Mixed, Soft or Hard in a sheet over the main view, or in a modal without it, and runs the core's `reset`. The core stashes uncommitted changes before a hard reset, and records the Undo.
- **Checkout (Detached)** works on both paths.

## Implementation approach for the required features

### Sidebar

A TreeView in a custom View Container. The sections follow the apps' order, with Stashes among the Workspace rows:

1. Working Copy, with the worktrees under it when there are two or more
2. History
3. Conflicts, while there are conflicts
4. The merge or rebase in progress
5. Stashes, when there are stashes
6. Tags, Branches and Remotes
7. Subtrees, when the engine finds `git subtree`, and Submodules
8. Range Diff, while it is open
9. Reflog and Repository Settings, with the engine

Detecting state changes is left to `vscode.git`'s `onDidChange`, with two exceptions. A worktree outside the workspace isn't opened in `vscode.git`, so the shared daemon's notifications are used. Blame of the working tree watches its own file.

### Merge / rebase / push by drag and drop

`TreeDragAndDropController` handles them.

- **A branch dropped onto a branch** asks "Merge A into B" or "Rebase B onto A" in a QuickPick. Dropping onto a remote pushes.
- **When the drop target is not the current branch**, it is checked out first. A fast-forward needs no checkout, and is done with `update-ref`.
- **Between a TreeView and a Webview**, drag and drop does not work. So reordering in History is done entirely inside the Webview.

**Confirmations with a drawing.** Operations that change the commit graph are confirmed in a sheet over the main view's Webview, with the app's before-and-after drawing ([design.md](design.md#previewing-graph-changes)).

- **Which**: Push, Force Push, Pull, Merge, Rebase, Reset, Cherry-pick, Revert, Fast-Forward, deleting a branch with commits no other branch has, Undo, applying patches as commits, and Apply Changes of a History edit.
- **How**: the extension builds the drawing from the core's `movePreview`, `deletePreview`, `mergePreview`, `pickPreview`, `octopusPreview` and `rewritePreview` (`src/history/drawing.ts`). The Webview only renders it.
- **What else is in the sheet**: the way to integrate or reset, which the drawing follows, and the commits to send or pull, whose diff opens without closing it.
- **Without the main view or the engine**, they ask in a modal or QuickPick. Only Apply Changes doesn't ask when no drawing can be made. Native modals can't show images, and an extension can't open VSCode's modal editor.

**Rebase and History edits** are always confirmed first, since they rewrite commits ([design.md](design.md#rewriting-operations-and-stacked-branches), `src/ui/rewriteConfirm.ts`).

- **What it shows** is the core's `rewritePreview`: the stacked branches that move or stay and why, the pushed branches that will need Force Push, and the conflicts expected (git 2.40 or newer). It is in the sheet, or in a modal's detail.
- **When a stacked branch is affected** and git is 2.38 or newer, a second button moves or keeps them this once, against `rebase.updateRefs` (`updateRefs` on the core's `rebase` and `rewrite`).
- **Rebasing another branch** confirms in a modal, with the conflicts expected if it were merged instead (`predictMerge`, git 2.38 or newer, on both paths).
- **On the git execution layer**, the current branch's rebase confirms without a preview.

**Merge Branches…** in the Command Palette merges several branches, remote branches or tags in one commit, as `git merge a b c` does (an octopus merge).

- **Two QuickPicks**: the first picks them, in list order. The second shows the conflicts expected for each, checked on top of the ones before (`predictMerge`, git 2.38 or newer).
- **The second offers** to merge them in one commit, to put the one that conflicts before the last last, to merge them one by one, or to change the order (Change the Order…).
- **When one before the last conflicts**, git stops without recording conflicts. So the extension then offers one by one again.
- **One by one** stops at a conflict, and names the rest.
- **One Undo puts everything back.** Through the shared daemon the core records it (`merge` with an array, `oneByOne`). On the git execution layer the extension does. When git older than 2.37 leaves the part merged so far, it puts the worktree back with `reset --merge`.

### Flexible commit editing

Through the shared daemon, the core's `rewrite` does History edits. It keeps git's `update-ref` lines when the stacked branches move, and records the Undo. The rest of this section is the git execution layer.

**A non-interactive rebase does them all**: reword, squash, fixup, drop, reorder, edit and split. The extension builds the whole todo (`src/history/rebasePlan.ts`), and overwrites git's with `GIT_SEQUENCE_EDITOR="cp <todo>"`.

- **reword and squash** are git's own. `GIT_EDITOR="cp <file>"` has the editor git opens copy the message in.
  - A todo has at most one of them, and git opens the editor once (for `squash`, at the last one). So the editor needn't tell which commit it is for.
  - git copies notes as its settings say (`notes.rewriteRef`, `notes.rewrite.*`), and runs its hooks (pre-commit and commit-msg for `reword`).
  - Unless `commit.cleanup` is set, it runs with `commit.cleanup=whitespace`, so lines starting with `#` are kept.
- **squash** is `pick` of the parent and `squash`, and **fixup** just `fixup`.
- **edit** is git's `edit`. On Continue, staged changes are amended into the commit, and git copies its notes to the last commit.
- **split** stops at `edit`, and `git reset HEAD^` puts the changes back into the working tree. The user splits and commits in the Working Copy, then continues.
- **What can be edited**: commits reachable from HEAD by first-parent, up to just before the first merge commit.
- **`--autostash`** stashes working changes, and **`--no-autosquash`** keeps the user's settings from reordering the todo.

While a merge or rebase is stopped, Continue and Abort are on its row in the sidebar.

**Undo.** `HEAD` and the related refs are recorded before and after each operation, up to 50 of them, in `<gitDir>/amonhen/undo.json`.

- **Undo checks** that the current state matches "after the operation", and does nothing if it differs.
- **The checked-out branch** is restored with `reset`: `--soft` for a commit, `--keep` for a merge or rebase. If the operation switched branches, it returns to the original one.
- **Other branches** are restored with `update-ref`, with the old value as a condition.
- **An operation stopped by edit or split**, or a stopped `git am`, has its record held (`undo-pending.json`) until it finishes.
- **Not recorded**: operations stopped by a conflict, which abort reverts, and push. A merge of several one by one does record what merged before the conflict.

### Building commits finely from the diff view

Staging happens in the Working Copy of the main view: select diff lines (Shift+click for a range), or use the hunk and file buttons. The standard diff editor is only for reading.

- **With the engine**, the daemon stages, unstages and discards the selected rows (`stageRows`, `discardRows`).
- **On the git execution layer**, the extension computes the line diff between the index and the working tree (Myers' algorithm, `src/diff/lineDiff.ts`).
  - It builds new index content with only the selected changes applied, and writes it with `hash-object -w` → `update-index --cacheinfo`. Unstaging does the same with the diff against HEAD.
  - Unlike passing a partial patch to `git apply`, this does not stumble over context lines or line endings.

### Patches

- **Saving**: History's commit menu has Save as Patch… and Save Patches from Here to HEAD…, which follows first parents. A QuickPick chooses one file per commit or one mbox, each with or without a cover letter. Then it asks for the version (`-v`).
- **Applying**: Apply Patch… shows the patches, and whether they apply. Mail, which becomes commits, is asked in the sheet with the drawing, and the rest in a modal dialog. It is in the Command Palette, and in the Explorer's menu on .patch, .diff, .mbox and .eml files.
  - The first button keeps git's defaults: `am.threeWay` for mail, the working tree for a diff.
  - The others are 3-way merge and, for a diff, Apply and Stage.
- **A `git am` in progress** shows "Applying patches (1/3)" in the nav with why it stopped, Skip, and Retry with 3-Way Merge.
- **Through the shared daemon** these are the core's commands. The git execution layer reads the patch itself (`src/git/patch.ts`, the same reading as the core's) and runs git.

### Conflict resolution

The standard 3-way merge editor is reused. The extension has the list of conflicted files, taking ours or theirs per file (`checkout --ours/--theirs`), and the in-progress display with continue, abort and skip.

- **Opening it**: there is no public API, so the extension uses the internal command `_open.mergeEditor`, as the built-in Git extension does. It passes base, input1 and input2 (index stages 1, 2 and 3, returned via `amonhen:`) and output (the real file).
- **If that fails**, or one side was deleted, it opens the file. The standard "Resolve in Merge Editor" and the Working Copy's Take Current File and Take Incoming File take it from there.
- **Marking as resolved** asks when conflict markers remain.
- **During a rebase**, the progress is shown (`rebase-merge/msgnum`, `end`). Skip is allowed in a rebase, a cherry-pick and `git am`.

## Bringing the UI into one Webview

The contents are in one Webview in the editor area, the main view. The nav is a TreeView in the sidebar. The sidebar is for choosing, and the main view for viewing and operating.

**How it came to this.** In steps 1–5, the Working Copy was a sidebar TreeView and the standard diff editor, and the History a Webview. Split across components that look completely different, switching between them did not feel like one screen. So the UI layer was rebuilt into one Webview, with the nav on its left. In step 11 the nav moved to a TreeView:

- its theme and interaction match the other sidebars
- drag and drop and context menus are the standard mechanisms
- the main view has its full width for the contents

**In the main view:**

- **Switching** between pages happens inside the Webview, without waiting for the extension host. It opens too when the sidebar is shown with the activity bar icon.
- **Diffs** are drawn inside it, with word-level highlighting, and staging by selecting hunks and lines. History's details use the same component, so all of a commit's files can be read by scrolling.
- **Syntax colors** in diffs and Blame come from the core's tree-sitter (`diffSyntax`, `textSyntax`), and are asked for after the diff is shown. There are none on the git execution layer.
- **The commit form** handles multi-line messages and amend.
- **Staging is only here.** The path for staging by line from the standard diff editor was removed.
- **Conflicts** are resolved in the standard 3-way merge editor.
- **On the extension host**: on the git execution layer, computing diffs and writing to the index. With the engine, the daemon does both. With Remote-SSH, postMessage goes over SSH, so diffs are sent per file when requested.

## Performance

On the git execution layer, a small git command takes almost only the time to spawn it, about 6 ms on macOS. A query to a resident `cat-file` takes about 0.08 ms. So the number of spawns and the scope of updates matter more than the language. With the engine, History and diffs come from the daemon as records, without spawning git.

The target is a sidebar update within 30 ms on a typical repository. The times of git commands and redraws are recorded in Output.

**Fewer spawns:**

- **`git cat-file --batch` stays resident.** `--batch-command` needs git 2.36, newer than the supported minimum. cat-file reads the index only once, so before querying `:path`, the index's modification time is checked, and cat-file restarted if it changed.
- **Changes to refs, config and stashes** are detected by modification times in `.git`, without spawning. git updates refs by renaming lock files, so those of directories are enough.
  - `HEAD`, the directories under `refs/`, `packed-refs`, `reftable/tables.list`, `config`, `logs/refs/stash`
- **Refs**, including ahead/behind, take a single `for-each-ref`.

**Only what is needed:**

- **Only what changed is fetched again.** Worktree changes can't be detected, so status is fetched every time. Independent commands run in parallel.
- **Tags** are not fetched until expanded. The stash list and `.gitmodules` are read anyway, as Stashes and Submodules show only when there are some.
- **The TreeView** updates only the nodes that changed.
- **The log** is fetched about 200 entries at a time. The extension host computes the lanes bit by bit, and sends only minimal arrays.

**git's options:**

- **Status** is `git status --porcelain=v2 -z`. It uses git's fsmonitor (Watchman on Linux and BSD) unless `amonhen.fsmonitor` is off.
- **Read commands** have `--no-optional-locks`, so as not to contend for locks with the user's own git.
- **The commit-graph** is kept up to date in the background when `amonhen.writeCommitGraph` is on. It is off at first. It speeds up the graph and ancestry checks.

**The Webview:**

- **Operations** such as staging show in the UI first, and git's result confirms them (optimistic updates).
- **It is light**: one file bundled with esbuild, no runtime dependencies, no React, virtual scrolling, and the graph on a canvas.
- **The graph's lanes** are placed as the app does (`crates/core/src/lanes.rs`). Lanes with a commit in view are wide, and lanes with only lines are squeezed into a thin bundle. The column stays within 120px, so the text is never pushed out of the list.
- **With Remote-SSH**, diffs are sent one file at a time and the log 200 rows at a time.

## Distribution

- **Stable release** (the root `.github/workflows/vscode-release.yml`): pushing a `vscode-v*` tag starts it. The app and engine use `v*`.
  - It builds the engines, Windows included, signs the macOS one with Developer ID and submits it for notarization.
  - It bundles them with `scripts/bundle-engine.sh`, runs `vsce package`, attaches a build provenance attestation, and creates the Release.
- **Snapshot** (the snapshot jobs of the root `.github/workflows/ci.yml`): it is made whenever CI passes on main's tip, and goes on the same `snapshot` pre-release as the app and the engine.
  - `scripts/snapshot-version.mjs` makes the version, `<next patch>-snapshot.<number of apps/vscode commits since the last release>+<sha>`. It is older than the stable release under SemVer, so installing that overwrites it.
- **Installing and updating**: download the `.vsix` and run `code --install-extension`. Or run the root `scripts/install-vscode.sh [stable|snapshot]`, which finds it with `curl` and installs it with `--force`. It also runs as `curl … | sh`.

## Implementation order

Build the Working Copy and staging from the diff view, which are used every day, early on, to check how it feels.

One line per step. What each step built was recorded here until 2026-12-31 and is in [that version of this page](https://github.com/fukusaka/amonhen/blob/ba7dd70c86f98840d6228edc52cbe2388238e9e2/docs/vscode.md#implementation-order). The reasons behind choices are in [the journal](journal/README.md).

- [x] 1. The git execution layer, state management, and the sidebar TreeView
- [x] 2. Working Copy and diff display, hunk- and line-level staging
- [x] 3. Merge / rebase / push by drag and drop, and the Undo foundation
- [x] 4. The History Webview and commit editing (rebase operations)
- [x] 5. The conflict resolution UI

Bringing the UI into one Webview (see "Bringing the UI into one Webview"):

- [x] 6. The main view's foundation (left nav and right area). Move the History into it
- [x] 7. Working Copy: file list, diffs, file-, hunk- and line-level staging, multi-line commit form
- [x] 8. Show diffs in the History details
- [x] 9. Branches and the like in the nav, drag and drop, the toolbar (Undo, Fetch, etc.)
- [x] 10. Tidying up the sidebar TreeView, and documentation
- [x] 11. Move the nav to a sidebar TreeView, and make the main view contents only

Using the engine:

- [x] 12. History, diffs, the Working Copy and writes through the shared daemon. Tracked as item 18 of [design.md](design.md)

Catching up with the macOS app (one feature per pull request, through the engine; [frontends.md](frontends.md) tracks
what is still missing). GitHub, AI, Activity beyond the Undo log, the machine-wide git settings and localization are
left out for now: VSCode has its own extensions and settings for them.

- [x] 13. Reflog, Reset to a commit, and Checkout (Detached) of a commit
- [x] 14. Tag and remote menus, tag marks for remotes and signatures
- [x] 15. Worktrees
- [x] 16. File History
- [x] 17. Blame
- [x] 18. Branches arranged as in the app, favorites, archived, several selected, filtering
- [x] 19. Signature marks in History; Go to HEAD, Parent, Child
- [x] 20. Fetching more of a shallow clone, all contents of a partial clone
- [x] 21. The rest of Stashes (Branch…, `--index`, row details, Pop asking first)
- [x] 22. Undo asking first, and the Undo log
- [x] 23. Repository settings
- [x] 24. Submodules: marks, Update with Options…, Edit URL…, Branch to Follow…, Remove…, Update All, Sync URLs, Add Submodule…
- [x] 25. Subtrees: Add, Pull, Push, Split
- [x] 26. Restoring a file to a commit's version, or the one before
- [x] 27. Stashing only the staged changes, keeping them, or one file
- [x] 28. Locking, unlocking, moving and locating a moved worktree
- [x] 29. Moving a submodule's repository data into .git/modules, running a command in each submodule
- [x] 30. Forgetting a rerere resolution, or all of them
- [x] 31. A new orphan branch, empty or keeping the files
- [x] 32. Deleting ignored files, listed first
- [x] 33. Working Copy: filtering on paths, list, tree or file name
- [x] 34. Commit box: summary length, drafts and the template, recent messages, types and trailers
- [x] 35. Commit and Push, Fixup and Squash Commit For, the hooks' output
- [x] 36. Working Copy: line counts per file, ⌫, J/K, Add to .gitignore, the note for a sparse checkout
- [x] 37. History: several refs, worktree labels, order, row items, folding merges, highlighting ancestors
- [x] 38. History's details: find with ⌘F, collapsing files and Viewed, the changed files as a tree, one file at a time
- [x] 39. History's edit mode: several commits in one rebase, shortcuts opening it, merges kept (`--rebase-merges`)
- [x] 40. Export Archive, Save as Bundle, Fetch from Bundle, Clone from Bundle
- [x] 41. Switch Branch: recent branches first, a remote branch gets a tracking branch, a typed name a new one
- [x] 42. Fetch asks first: all remotes or one, saying which prune
- [x] 43. Pull asks first: the commits, how to integrate, the upstream when missing
- [x] 44. Push asks first: warnings, the commits, Pull… or Force Push over what it showed when the upstream moved on
- [x] 45. Rebase's confirmation shows the commits now and after, with the branches
- [x] 46. Rebuild History
- [x] 47. The extension's own fetch and push stop after 120 seconds without output
- [x] 48. Working Copy: one HEAD → working tree diff with a check on each changed line and hunk
- [x] 49. Working Copy: the commit box above the list
- [x] 50. Save as Patch asks for the version (-v)
- [x] 51. The Working Copy row says when only some folders are checked out
- [x] 52. Checkout, Merge, Cherry-pick, Revert, Apply and Pop ask first
- [x] 53. Syntax colors in History's and Working Copy's diffs and in Blame (the engine's tree-sitter)
- [x] 54. Conflicts in the sidebar's Workspace while there are conflicts
- [x] 55. Failures give the cause, with Details for the whole output
- [x] 56. History: two-line rows (One Line per Commit), and Highlight Ancestors per line of the graph
- [x] 57. History's details: the message in its own pane above the files, a divider to drag, and ⤢ to expand it
- [x] 58. Range Diff as a page of the main view (pairs, diff of diffs, editable ranges), also from History and Reflog
- [x] 59. The Push sheet opens the diff of all the changes to send, or of one commit
- [x] 60. Keys and Values: Combined / Levels columns
- [x] 61. Context menu items use the app's names
- [x] 62. Ask for passwords and passphrases in VSCode's input box (askpass)
- [x] 63. Run in Each Submodule… shows the command's output
- [x] 64. Rebasing another branch shows the conflict estimate
- [x] 65. Status with git's fsmonitor (`amonhen.fsmonitor`)
- [x] 66. Write the commit-graph automatically (`amonhen.writeCommitGraph`)
- [x] 67. Choose how to merge (fast-forward only, always a merge commit, squash)
- [x] 68. The Daemon page (status, Start and Stop, connections), as the app's Activity > Daemon
- [x] 69. History's details as the app's: file headers as the changed files, a list or a foldable tree
- [x] 70. History's details: widen a file's context or show the whole file, and ignore whitespace
- [x] 71. History's details compare images and SVGs: side by side with their sizes, swipe, onion skin and differing pixels
- [x] 72. History's details: All Files (the tree at the commit and each file's contents and previews)
- [x] 73. Wrap long lines, keep the dragged height of the commit details, GitHub's image-only emoji as chips
- [x] 74. Ignore whitespace in the Working Copy diff (with the engine; lines and hunks aren't staged or discarded meanwhile)
- [x] 75. The app menus' commit, branch and History items as commands
- [x] 76. The commit details' right-click, and names that search History by that person
- [x] 77. Links, trailers, git notes and search terms marked in the commit message
- [x] 78. Tag and Merged Tag rows, the merged commits' count, and signature details in the commit details
- [x] 79. Fold or show any merge on its own, or all of them, kept per repository
- [x] 80. Drop a commit on another in History or the edit mode to squash it into that one
- [x] 81. Select several files in the Working Copy and act on all of them
- [x] 82. The in-progress row says what is being done, where it stopped and what to do next, as the app's band
- [x] 83. Known failures said in plain words with the app's next steps
- [x] 84. The details bar's View Options, as in the app
- [x] 85. Edit mode keys for a row's action, and dragging the line under the rows to change the range
- [x] 86. History as the app's: the branches shown, counts, the search ▾ and ancestors highlighted
- [x] 87. History's menus as the app's
- [x] 88. History's labels as the app's, and the commit frequency and branch activity strip
- [x] 89. Image comparison as the app's: 2-Up, zoom, the differing pixels' share, SVG as a picture
- [x] 90. All Files as the app's
- [x] 91. The details' small differences from the app
- [x] 92. Working Copy's small differences from the app
- [x] 93. Stashes, Restore, File History and sequence banners' small differences from the app
- [x] 94. The sidebar's small differences from the app
- [x] 95. Sync and branch operations' small differences from the app
- [x] 96. All Files draws diagrams, math and VectorDrawable pictures with the bundled `amonhen-render`
- [x] 97. The checkerboard behind pictures, and Find in the formatted Markdown
- [x] 98. Working Copy laid out as the app's (list on the left, commit box top right, Mixed or Staged / Unstaged)
- [x] 99. Working Copy's diff folded as the app's, with staging from the fold rows or the change bar
- [x] 100. Several selected files stacked in the Working Copy diff, and a commit's first files opened in History
- [x] 101. Working Copy's All Files: every file of the working tree with its status, contents and diff
