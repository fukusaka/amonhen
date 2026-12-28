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
are sent in chunks.

## Engine (shared daemon)

The default path. `src/daemon/` finds the bundled engine for the host (`bin/amonhen-<os>-<cpu>`), installs it with
`amonhen install`, and talks to the shared daemon (`amonhen --serve`; a Unix domain socket, or a named pipe on Windows)
through the front API: commands and answers in JSON, large data (History rows, graph, diffs) as records. The protocol
is in [front.md](front.md), and the design in item 18 of
[design.md](design.md).

- History, diffs, the Working Copy and writes go through the daemon. The daemon keeps the History, the search index and
  SSH connections, and shares them with the app and the CLI.
- Knowing the History's row count, the webview asks only for the rows coming into view (`historyRows` by 200), so it
  can jump to a match far down without loading what lies before it. History search is the core's (`historySearch`,
  the app's syntax) and exists only on this path. A `contents:` search polls `historySearchPartial` every 300 ms to
  color the matches found so far, and in a partial clone asks first with the count from `historyContentsToFetch`
  (over the limit, it asks to narrow the search). Matching Only swaps in the core's History of the matches
  (`historyMatching`), keeping the selected commit.
- The Undo log is the same file in the same format as the core's (`<git dir>/amonhen/undo.json`). `delegation.ts` keeps
  operations the core already records from being recorded again by the extension. Both replace the file as a whole and
  treat it the same way when it can't be read or is broken (`docs/ux.md`).
- Without a matching engine, or with `amonhen.daemon.enabled` off, everything runs on the extension's own git execution
  layer. The sections below on spawning git, `cat-file`, rebase plans and line-level staging describe that path; the
  engine does the same work in Rust.
- People are shown by their mailmap names on both paths. The engine maps them in the core (the details also carry the
  recorded name and email, shown under the name when they differ). The git execution layer reads `log.mailmap` and
  takes `%aN`/`%aE` for History rows (`%aN` maps even when `log.mailmap` is false), and maps the details with
  `git check-mailmap`. When `.mailmap`, a config file or the file `mailmap.file` names changes (their modification
  times, read on each refresh; where `mailmap.file` points is asked of git only after a config file changes), History
  and the details it keeps are read again.
- Range Diff (Compare with Previous Version on a local branch, Range Diff in the palette, two commits selected in
  History, and Compare with Current HEAD on a Reflog row) is a page of the main view, as in the app: the ranges on
  top (editable), the pairs (= ! < >, Changes Only) on the left, and on the right the diff of diffs of a changed pair
  or the commit of any other pair in the details pane. A Range Diff row shows in the sidebar while it is open. The
  engine runs the core's `previousVersion` and `rangeDiff`; the git execution layer reads the branch's reflog
  (`git log -g`) and runs `git range-diff` itself.
- Features that came after the engine are built on the engine only (the core's commands through `run`); without it
  their sidebar rows and commands are hidden (the `amonhen.engine` context key).
- The engine draws nothing: All Files' Mermaid and DOT diagrams, math, Android VectorDrawable pictures and the SVG
  mobile check come from the drawing helper `amonhen-render`, bundled next to the engine
  (`bin/amonhen-render-<os>-<cpu>`, or next to `amonhen.daemon.path`'s engine) and started for each file shown
  (`src/daemon/render.ts`; the protocol is in [front.md](front.md#the-drawing-helper-amonhen-render)). The engine's
  `markdownBlocks` only parses the Markdown; the extension sends its diagram fences and formulas to the helper with
  the webview's theme colors and answers the helper's requests for DOT images and VectorDrawable resources from the
  same commit. Without the helper, or when it fails, they stay as code and text. The diagram colors, the gantt time
  zone and the math size and time limit are the settings `amonhen.diagrams.*` and `amonhen.math.*` (the app's
  Settings > Theme > Diagrams and Math, with the same choices and defaults; an imported Mermaid theme is a file path,
  and the system time zone is the webview's); changing them redraws the open file. The SVG mobile check compares the
  original with the chosen renderer's picture (Android and flutter_svg ported importers, iOS and react-native-svg
  approximations) in the same comparison as image diffs.
- Reflog, a sidebar row below the sections, opens a page of the main view with HEAD's reflog (the core's `reflog`) on the left
  and the selected entry's commit on the right, in the same details pane as History. Entries no ref reaches are marked
  "not on any branch". Its buttons and context menu create a branch or tag there, check it out (detached), reset to
  it, show it in History (switching to All Branches when the current scope lacks it, `historyRowOf`) and copy its ID
  or name. It reloads when HEAD moves.
- Show Daemon (the sidebar's ⋯ and the command palette) opens a page of the main view like the app's Activity > Daemon:
  whether the shared daemon is running (pid, version, uptime, connections, socket) with Start or Stop, the
  repositories it has open (SSH traffic, connections, History, watching, search index) and this window's
  connections to it. It reads `amonhen daemon status` every 2 seconds while shown. Stop disconnects the window's
  repositories, and Start connects them again, as the app's Reconnect does.
- Reset Current Branch to Here… (History's commit menu and Reflog) asks Mixed, Soft or Hard in a modal and runs the
  core's `reset`, which stashes uncommitted changes before a hard reset and records the Undo. Checkout (Detached)
  works on both paths.

## Implementation approach for the required features

### Sidebar

- Put a TreeView in a custom View Container. The items are Working Copy (with the worktrees under it when there are
  two or more) / History / Conflicts (while there are conflicts) / the merge or rebase in progress / Stashes (when there
  are stashes) / Tags / Branches / Remotes / Subtrees (when the engine finds `git subtree`) / Submodules, then Range Diff
  (while it is open), Reflog and Repository Settings (with the engine). The sections follow the apps' order, with
  Stashes among the Workspace rows.
- Leave detection of state changes to `vscode.git`'s `onDidChange`, and do not keep our own file watcher.

### Merge / rebase / push by drag and drop

- Implemented with `TreeDragAndDropController`. When a branch is dropped onto a branch, the user picks "Merge A into B" or "Rebase B onto A" in a QuickPick. Dropping onto a remote pushes.
- If the drop target is not the current branch, check it out before running. If a fast-forward is enough, handle it with just `update-ref`, without a checkout.
- Constraint: drag and drop does not work between a TreeView and a Webview. Reordering within the History is done entirely inside the Webview.
- Confirmations that change the commit graph (Push, Force Push, Pull, Merge, Rebase, Reset, Cherry-pick, Revert, Fast-Forward, deleting a branch with commits no other branch has, Undo, applying patches as commits, and Apply Changes of a History edit) appear, while the main view is open, as a sheet over its Webview with the app's before-and-after drawing (docs/design.md, "Previewing graph changes"). The extension builds the drawing from the core's `movePreview`, `deletePreview`, `mergePreview`, `pickPreview`, `octopusPreview` and `rewritePreview` (`src/history/drawing.ts`), and the Webview only renders it. The sheet also holds what the app's sheet does: the way to integrate or reset as a choice (the drawing follows it), and the commits to send or pull, whose diff opens without closing it. Native modals can't show images and the extension can't open VSCode's modal editor, so without the main view (or the engine) these ask as before, in a modal or QuickPick, and Fast-Forward and Apply Changes don't ask.
- A rebase (dropped, or from a branch's context menu) and every History edit are confirmed first, since they rewrite commits (docs/design.md, "Rewriting operations and stacked branches"). Through the shared daemon the confirmation shows the core's `rewritePreview`: the stacked branches that move or stay and why, the pushed branches that will need Force Push, and the conflicts expected (git 2.40 or newer). While the main view is open it is a sheet over it with the before-and-after drawing, as above (`src/ui/rewriteConfirm.ts`); otherwise the preview goes in a modal's detail. When a stacked branch is affected and git is 2.38 or newer, a second button moves or keeps them this once, against `rebase.updateRefs` (`updateRefs` on the core's `rebase` and `rewrite`). The preview is for the current branch; rebasing another branch confirms in a modal with the conflicts expected if it were merged instead (`predictMerge`, git 2.38 or newer, on both paths), and on the git execution layer the current branch's rebase confirms without a preview.
- Merge Branches… in the Command Palette merges several branches, remote branches or tags into the current branch in one commit, as `git merge a b c` does (an octopus merge). They are picked in one QuickPick, in list order; a second QuickPick shows the conflicts expected for each, checked on top of the ones before (`predictMerge`; git 2.38 or newer), and offers to merge them in one commit, to put the one that conflicts before the last last, or to merge them one by one. git stops without recording conflicts when one before the last conflicts, so when it gives up the extension offers one by one again. One by one stops at a conflict and names the rest. Either way one Undo puts everything back: through the shared daemon the core records it (`merge` with an array, `oneByOne`); on the git execution layer the extension does, and puts the worktree back with `reset --merge` when git older than 2.37 leaves the part merged so far.

### Flexible commit editing

- Through the shared daemon, History edits are done by the core's `rewrite`, which keeps git's `update-ref` lines when the stacked branches move and records the Undo. The rest of this section is the git execution layer.
- reword / squash / fixup / drop / reorder / edit / split are all done with a non-interactive rebase. We build the whole todo ourselves (`src/history/rebasePlan.ts`) and overwrite git's todo with it via `GIT_SEQUENCE_EDITOR="cp <todo>"`.
  - Messages are rewritten with git's own `reword` and `squash`: `GIT_EDITOR="cp <file>"` has the editor git opens copy the message in. A todo has at most one of them, and git opens the editor once (for `squash`, at the last one), so the editor needs no way to tell which commit it is for. git then copies notes as its settings say (`notes.rewriteRef`, `notes.rewrite.*`), and runs the hooks git runs for them (pre-commit and commit-msg for `reword`). Unless `commit.cleanup` is set, the rebase runs with `commit.cleanup=whitespace` so lines starting with `#` are kept, as with `git commit -F`.
  - squash is `pick` of the parent + `squash`, fixup is just `fixup`, and edit is git's `edit`: on Continue, staged changes are amended into the commit, and git copies its notes to the last commit (`notes.rewriteRef`).
  - Only commits reachable from HEAD by first-parent, up to just before the first merge commit, can be edited. Rebases that cross merges are not handled.
  - `--autostash` stashes working changes, and `--no-autosquash` keeps the user's settings from reordering the todo.
- split follows git's own steps: it stops at `edit`, then `git reset HEAD^` puts the changes back into the working tree; the flow is to split and commit in the Working Copy, then Continue. Continuing from `edit` lets git copy the commit's notes to the last of the new commits (`notes.rewriteRef`).
- While a merge or rebase is stopped, Continue / Abort are shown at the top of the Working Copy. The Undo record of an operation stopped by edit or split is held pending (`undo-pending.json`) and finalized when it finishes.
- Record `HEAD` and the related refs before an operation, so that each operation can be undone as a unit.
  - Records are taken both before and after the operation, and up to 50 are kept in `<gitDir>/amonhen/undo.json`. On Undo, check that the current state matches "after the operation", and do nothing if it differs.
  - The checked-out branch is restored with `reset` (`--soft` for a commit, `--keep` for a merge or rebase), and other branches are restored with `update-ref`, passing the old value as a condition. If the operation switched branches, it returns to the original branch.
  - Operations stopped by a conflict are not recorded; reverting them is abort's job. push is not undoable.

### Building commits finely from the diff view

- Staging happens in the Working Copy of the main view: select diff lines (Shift+click for a range) or use the hunk and
  file buttons. The standard diff editor is only for reading.
- With the engine, the daemon stages, unstages and discards the selected rows (`stageRows` / `discardRows`).
- On the git execution layer, the extension computes the line diff between the index and the working tree itself
  (Myers' algorithm, `src/diff/lineDiff.ts`), builds new index content with only the selected changes applied, and
  writes it with `hash-object -w` → `update-index --cacheinfo`. Unstaging does the same with the diff against HEAD.
  Compared with passing a partial patch to `git apply`, this does not stumble over context lines or line endings.

### Patches

- History's commit menu has Save as Patch… and Save Patches from Here to HEAD… (the webview selects one commit at a
  time, so a series is the commits from that one up to HEAD along first parents). A quick pick chooses one file per
  commit, the same with a cover letter, or one mbox.
- Apply Patch… (Command Palette, and the Explorer's menu on .patch, .diff, .mbox and .eml files) shows the patches and
  whether they apply in a modal dialog. Its first button keeps git's defaults (`am.threeWay` for mail, the working
  tree for a diff); the others are 3-way merge and, for a diff, Apply and Stage.
- A `git am` in progress shows "Applying patches (1/3)" in the nav with why it stopped, Skip, and Retry with 3-Way
  Merge. Through the shared daemon these are the core's commands; on the git execution layer the extension reads the
  patch itself (`src/git/patch.ts`, the same reading as the core's) and runs git.

### Conflict resolution

- Reuse the standard 3-way merge editor. The extension is responsible for the list of conflicted files, taking ours / theirs per file (`checkout --ours/--theirs`), and the in-progress display and continue / abort / skip buttons during a merge / rebase.
- There is no public API to open the merge editor, so open it with the internal command `_open.mergeEditor`, which the built-in Git extension also uses, passing base, input1 and input2 (index stages 1, 2 and 3 returned via `amonhen:`) and output (the real file). If that fails, or for a conflict where one side was deleted, open the file and leave it to the standard UI's "Resolve in Merge Editor" and the Working Copy's Take Current File / Take Incoming File.
- When marking as resolved, ask for confirmation if conflict markers remain. During a rebase, show the progress (`rebase-merge/msgnum`, `end`) and allow Skip as well.

## Bringing the UI into one Webview

In steps 1–5, the Working Copy was built with a sidebar TreeView and the standard diff editor, and the History with a Webview in the editor area. Because they were split across components with completely different presentations, switching between Working Copy and History did not feel like moving within one screen. So the UI layer is rebuilt and brought into a single Webview in the editor area (the main view). The git execution layer, the state management layer, Undo and the rebase machinery are used as they are.

- The main view shows the nav (Working Copy / History / Branches / Remotes / Tags / Stashes) on the left and the contents on the right. Switching happens entirely inside the Webview, without waiting for a round trip to the extension host.
- Diffs are drawn inside the Webview, with word-level diff highlighting and stage / unstage by selecting hunks and lines. With the engine, diffs and Blame get syntax colors from the core's tree-sitter (`diffSyntax`, `textSyntax`), asked for after the diff is shown; there are none on the git execution layer. Computing diffs and writing to the index are done on the extension host side (`src/diff/lineDiff.ts`).
- The commit form handles multi-line messages and amend.
- The History details use the same diff component, so the diffs of the changed files can be read continuously by scrolling.
- Drag and drop of branches (merge / rebase / push) is done within the nav.
- Conflicts are still resolved by opening the standard 3-way merge editor.
- With Remote-SSH, postMessage goes over SSH, so diffs are sent per file when requested, and large files are split.
- Later, the nav (the entries for Working Copy / History, the in-progress merge / rebase, the branches and the like) moved to a sidebar TreeView (step 11). The main view uses its full width for the contents only, splitting the roles with the sidebar into "choosing" and "viewing and operating". Since the sidebar is a TreeView, its theme and interaction match the other sidebars, and drag and drop and the context menus are handled by the standard mechanisms.
- Staging is consolidated into the main view, and the path for staging by line from the standard diff editor has been removed. When the sidebar is shown via the activity bar icon, the main view opens too.

## Performance

On the git execution layer, the time taken by a small git command is almost entirely the process spawn cost (about 6 ms each on macOS). A query to the resident `cat-file` takes about 0.08 ms. "The number of spawns" and "the scope of updates" matter more than the language, so the following are applied thoroughly.

- Keep `git cat-file --batch` resident, rather than spawning for each object fetch (`--batch-command` needs git 2.36, newer than the supported minimum). cat-file reads the index only once, at the start, so before querying `:path`, check the index's modification time and restart it if it has changed.
- Detect changes to refs, config and stashes by the modification times of files in `.git` (`HEAD`, the directories under `refs/`, `packed-refs`, `reftable/tables.list`, `config`, `logs/refs/stash`), without spawning. git updates refs by renaming lock files, so directory modification times are enough.
- Re-fetch only what changed. Refs, including ahead/behind, are fetched with a single `for-each-ref`. Worktree changes cannot be detected, so status is fetched every time. Independent commands run in parallel.
- Tags / Submodules are not fetched until expanded. The stash list is read anyway (`git stash list` is light), since Stashes shows only when there are stashes. The TreeView diffs against the previous result and updates only the nodes that changed.
- Operations such as stage / unstage are reflected in the UI first and confirmed by git's result (optimistic updates).
- Bundle into a single file with esbuild, with no runtime dependency packages. The Webview does not use React, and stays light with virtual scrolling and canvas rendering of the graph.
- Record the time taken by git commands and redraws in Output, and build while measuring against the target of "sidebar updates within 30 ms on a typical repository".
- The git execution layer is behind an interface, so the Rust engine (gix) replaces it where it is available (see "Engine
  (shared daemon)"). History and diffs then come from the daemon as records, without spawning git.
- Get status with `git status --porcelain=v2 -z`. For large repositories, suggest enabling `core.untrackedCache` and fsmonitor.
- Pass `--no-optional-locks` to read commands, so as not to contend for locks with the user's own git operations.
- Fetch the log about 200 entries at a time. The graph's lane computation advances bit by bit on the extension host side, and only minimal arrays are sent to the Webview. The Webview side renders with virtual scrolling.
- The Webview places the graph's lanes as the app does (`crates/core/src/lanes.rs`): lanes with a commit in view are wide, lanes with only lines are squeezed into a thin bundle, and the column stays within 120px, so the text is never pushed out of the list.
- Suggesting `git commit-graph write --reachable` speeds up the graph display and ancestry checks.
- With Remote-SSH, postMessage goes over SSH, so large diffs and logs are sent in chunks.

## Distribution

- Stable release: the root `.github/workflows/vscode-release.yml`. On pushing a `vscode-v*` tag (the app and engine use
  `v*`), build the engines (including Windows), sign the macOS one with Developer ID and
  submit it for notarization, bundle them with `scripts/bundle-engine.sh`, `vsce package`, attach a
  build provenance attestation, and create the Release.
- snapshot: the snapshot jobs of the root `.github/workflows/ci.yml`. Whenever CI passes on main's tip, `scripts/snapshot-version.mjs` produces
  `<next patch>-snapshot.<number of apps/vscode commits since the last release>+<sha>`, and the `.vsix` with the
  engines bundled goes on the same `snapshot` pre-release as the app and the engine. Under SemVer comparison it is older
  than the stable release, so installing the stable release overwrites it.
- Installing and updating on each machine: download the `.vsix` and `code --install-extension`, or
  the root `scripts/install-vscode.sh [stable|snapshot]` (finds the `.vsix` through the Releases API with `curl` → `code --install-extension --force`; also runnable as `curl … | sh`).

## Implementation order

Build the Working Copy and staging from the diff view, which are used every day, early on, to check how it feels.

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

- [x] 12. History, diffs, the Working Copy and writes through the shared daemon. Tracked as item 18 of
  [design.md](design.md)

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
- [x] 43. Pull asks first: the commits, how to integrate (git's settings, merge, rebase, fast-forward only), the upstream when missing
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
- [x] 69. History's details as the app's: the file headers are the changed files (folded at first, a ⋯ for their menu), a list or a tree whose folders fold, one bar to switch and to expand or collapse all; Viewed and one file at a time are gone
- [x] 70. History's details: widen a file's context (⇕ on a hunk header) or show the whole file, and ignore whitespace (with the engine)
- [x] 71. History's details compare images and SVGs: side by side with their sizes, swipe, onion skin and differing pixels
- [x] 72. History's details: All Files (the tree at the commit and a file's contents with the commit's lines marked; zoomable images, SVG picture and mobile check, formatted Markdown, other binaries in the editor), with the engine
- [x] 73. Wrap long lines (`amonhen.wrapLongLines`, Alt+Z, the ↩︎ above the diff), keep the dragged height of the commit details, and GitHub's image-only emoji as dim chips in Markdown
- [x] 74. Ignore whitespace in the Working Copy diff (with the engine; lines and hunks aren't staged or discarded meanwhile)
- [x] 75. The app menus' Commit, Commit and Push, Stage All, Set Upstream…, Rebase…, Go to HEAD and Find in History… as commands; Merge Branches… and Rebase… offer the commit selected in History
- [x] 76. The commit details' right-click (copy the ID, short ID, subject, message or git show command; Edit Message…) and names that search History by that person
- [x] 77. The commit message's URLs and commit IDs as links, trailers listed apart, git notes (with the engine) and History's search terms marked
- [x] 78. Tag and Merged Tag rows in the commit details (tagger, subject and signature), the merged commits' count, and the signature's format and fingerprint
- [x] 79. Fold or show any merge on its own (context menu, ←/→), Fold All / Show All Merged Commits, kept per repository in the file the apps and the TUI use
- [x] 80. Drop a commit on another in History or the edit mode to squash it into that one (the edit mode opens with it moved above and marked squash)
- [x] 81. Select several files in the Working Copy (⌘- or Ctrl-click, Shift-click, Shift+↑↓); Space, ⌫, the row buttons and Stash… act on all of them
- [x] 82. The in-progress row says what is being done where and the step, and why it stopped with what to do next (with the engine), as the app's band; no Skip for a revert
- [x] 83. Known failures said in plain words with the app's next steps (Pull…, Open Working Copy, Set Upstream…, Open Worktree, Open in Terminal, Try Again) and advice in Details
- [x] 84. The details bar's View Options: Details Shown (Brief, Standard, Full), Fit Height Automatically, Show Only Commit Details and Wrap Long Lines, as in the app
- [x] 85. In the edit mode, p, r, s, f, d and e choose a row's action, and the line under the rows is dragged to take in older commits or leave out the unchanged oldest ones
- [x] 86. History as the app's: All Branches first, a branch's History with its upstream, "N branches", the search ▾, "3 / 10" counts, ancestors highlighted at first, and Open Fetching and Folders from a too-large contents search
- [x] 87. History's menus as the app's: Copy Branch or Tag Name…, Copy Short IDs, Squash into Previous… and Interactive Rebase from Here…, Cherry-pick on every commit, Split and the selection's Merge and Save Patches only where they work, Go to Parent / Child keys, the edit mode's "drop — Remove", patch form and cover letter combined, and the Reflog's worktree
- [x] 88. History's labels as the app's (three, +N, middle-cut names, the names on a click) and the commit frequency and branch activity strip beside the list
- [x] 89. Image comparison as the app's: 2-Up, zoom (−, %, +, Fit, ⌘-scroll), the differing pixels' share, and an SVG as a picture with Show as Text
- [x] 90. All Files as the app's: a list or a tree, changed folders open, a deleted file's version before, "@ commit", Show This Change, Open in Editor for any file, remembered views, the mobile check's renderer switch, and relative Markdown links
- [x] 91. The details' small differences: a file header's Expand / Collapse, Open File at This Commit and Show Changes Only, the selection's file menu, parents not fetched, the bar's "All Folders" / "All Diffs", the empty text, and the display menu's Monospaced Commit Message and Changed Files as Tree
- [x] 92. Working Copy's small differences: List and "File Name" for the file layouts, the file menu's items and order, "Delete …" for an untracked file, discarding lines without asking, a commit with only a description, "Amend Commit", the diff's read error in the pane, and Take Current / Incoming File asking only when something is lost
- [x] 93. Stashes, Restore, File History and sequence banners' small differences: Stash's combinable choices, a stash row's time, base ID and Copy Name, File History's Restore This Version… and Copy Short ID, and Skip / Abort without asking (no Skip for a revert)
- [x] 94. The sidebar's small differences: Copy Branch / Tag Name and Copy Names, Push / Replace / Delete for several tags, tags in folders, groups only when not empty and built like the app's (Remotes from remote branches), flat filter results, Open Worktree for a branch checked out elsewhere, the branch marks, Prune asking first, Edit Push URL… and Check Connection on a remote, a submodule's Open in New Window only when checked out, and a push by dragging confirmed with the upstream set as in the app
- [x] 95. Sync and branch operations' small differences: Fast-Forward asks without the main view, deleting several asks once with the unmerged commits, Force Push publishes a branch without an upstream, Rename Branch… for the current branch, and Change the Order… for an octopus merge
- [x] 96. All Files draws Mermaid and DOT diagrams, math and Android VectorDrawable pictures, with the drawing helper `amonhen-render` bundled next to the engine (the engine has no drawing features)
- [x] 97. The checkerboard behind pictures and Find in the formatted Markdown: a light or dark checkerboard chosen from the picture's colors with a button to switch it, and ⌘F in All Files' Markdown preview with key caps and table cells included
- [x] 98. Working Copy laid out as the app's (with the engine where noted): the list takes the left column and the commit box sits at the top right, above the diff, collapsible to the subject line with its height remembered; ⊟ switches the list between Mixed (one list with ☑ ▣ ☐) and the Staged and Unstaged sections (with each side's line counts); the diff's band chooses Unstaged, Staged or All, one side for the Working Copy, and says when the chosen side has nothing or All can't be shown
- [x] 99. Working Copy's diff folded as the app's (with the engine): unchanged lines fold into a dashed row with the function name and a centered label, opened 20 lines at a time, all, or collapsed again from its buttons or the context menu (kept per file and side while the extension runs), Show Whole File; the row carries Stage Hunk and Discard Hunk (Stage Lines and Discard Lines for lines selected in it, by click, drag, Shift and ⌘); or, with `amonhen.diff.lineStaging` set to `bar`, the change bar and line numbers stage; All shows filled and outlined bars; J / K select blocks of changes; a line's right-click has the selected lines, its hunk and that line
- [x] 100. Several selected files stacked in the Working Copy diff (with the engine) and a commit's first files opened in History, up to `amonhen.diff.filesToOpenTogether` (5, 10, 20, 50 or 100; 20 at first): the stack shows the chosen side's changed files with sticky headers that fold and unfold, ⋯ and right-click with Stage (Unstage when only staged) and Discard…, "N files (showing the first M)" past the limit, the folded lines, hunk-row staging and line selection per file, and stays stacked with the same side when the status changes; History leaves generated files and very large changes folded
- [x] 101. Working Copy's All Files (with the engine): Changes / All Files above the list, every file of the working tree as HEAD's tree with the status laid over it (the list's marks, ⚠ for a conflict, ● on folders with changes, deleted files and old names struck through in red), as a List, a Tree or by File Name with changed folders open at first; a changed file's whole HEAD → working tree diff with line staging, an unchanged file's contents (`treeFile` with `plain`) with syntax colors or one picture, the conflict as in the list, and the list's diff back on Changes; changed images compared as in History on the side in view, an SVG with Show as Text
