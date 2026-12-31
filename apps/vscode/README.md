# Amon Hen

[Website](https://fukusaka.github.io/amonhen/) · [日本語](https://github.com/fukusaka/amonhen/blob/main/apps/vscode/README.ja.md)

A personal extension for working with Git comfortably in VSCode. It is not published on the Marketplace; the `.vsix` is distributed through this repository's GitHub Releases. See the "VSCode extension" section of the repository's [CHANGELOG.md](https://github.com/fukusaka/amonhen/blob/main/CHANGELOG.md) for the change history, and [Development](https://github.com/fukusaka/amonhen/blob/main/docs/development.md#vscode-extension) and the [design notes](https://github.com/fukusaka/amonhen/blob/main/docs/vscode.md) for working on it.

> [!WARNING]
> Work in progress. Features, file formats and commands may change without notice. It is provided as is, without
> warranty of any kind (see the license in the repository root); keep backups of repositories that matter to you.

## Features

Clicking the Amon Hen icon in the activity bar opens the nav in the sidebar and the main view in the editor area (the main view can also be opened with "Amon Hen: Open Amon Hen" in the command palette). Whatever you select in the nav is shown in the main view.

### Nav (sidebar)

| Item | Description |
| --- | --- |
| Title buttons | Fetch… (fetch from all remotes), Pull… (bring the upstream into the current branch), Push… (to the upstream; when the current branch has none, the button is Publish Branch… instead: choose the remote and the name there, and it becomes the upstream), Undo… (says what it puts back and asks first), Select Repository (when several are open) and the filter (Filter Branches, Remotes and Tags…; Clear Filter while filtered). Under `⋯`: Switch Branch…, New Branch…, Open Amon Hen, Refresh, Rebuild History (with the engine), Verify Signatures Again (after adding a key or changing its trust outside VSCode), Show Daemon, Stash Changes…, Force Push…, Undo History… (the operations you can undo, newest first; choosing one undoes it and those after it), Save Repository as Bundle… and Fetch from Bundle… (with the engine), and Clone from Bundle… |
| Working Copy | The number of changes. Selecting it shows the Working Copy in the main view. With two or more worktrees, they are listed under it |
| History | The current branch. Selecting it shows the History in the main view |
| Conflicts | While there are conflicts, with their count. Selecting it opens the first in the merge editor |
| Merge / rebase in progress | A row like "Rebase in progress (2/5)". Continue / Skip / Abort. With conflicted files that have no markers left, it says how many and a button marks them all resolved |
| Branches | `feature/x` is grouped into folders. ✓ on the current branch, the difference from the upstream (↑↓), and gone if the upstream has been deleted |
| Remotes / Tags / Stashes / Submodules / Subtrees | Fetched when expanded. Stashes only while there are stashes; Subtrees with the engine and a git that has `git subtree` |
| Range Diff | While a range diff is open. Selecting it shows it in the main view |
| Reflog | With the engine. Selecting it shows every place HEAD has been in the main view |
| Repository Settings | With the engine. Selecting it shows this repository's git settings in the main view |

- When git or ssh asks for a user name, password or passphrase (fetch, pull, push), Amon Hen asks in VSCode's input box, as the app does in a dialog; passwords and passphrases are hidden. Cancel fails the operation.
- Selecting a branch, remote branch or tag shows its history in the History of the main view.
- Right-clicking a branch, remote branch or tag gives the app's menu, in its order and separated into groups (a VSCode context menu can't show the app's section headers): Copy Branch Name or Copy Tag Name; Checkout… (Checkout as Local Branch… for a remote branch: creates a local branch that tracks it and switches to it; a tag is checked out detached); Merge into Current Branch… (choose how: following git's settings, fast-forward only, always with a merge commit, or squashed into one commit), Rebase Current Branch onto This… and Reset Current Branch to This… (with the engine; choose soft, mixed or hard); for a local branch that isn't checked out, a Rewrite This Branch submenu with Merge Current Branch into This… and Rebase This onto Current Branch… (as dragging does); for a local branch, Pull… when it is behind its upstream (on another branch it fetches first, then moves the branch forward without a checkout, or offers to check it out and Pull when both sides have new commits), Push… when it is ahead, Publish… without an upstream (when there is a remote to publish to) and Set Upstream…; a New submenu (New Branch…, New Tag… except on tags, and New Worktree… with the engine) and an Export submenu (Export Archive…, Save as Bundle…, with the engine); then Compare with Previous Version, favorites, Archive and Rename… on local branches, and Delete… last. A remote branch ends with Delete from Remote…, which says everyone who fetches from the remote loses it, can't be undone, and deletes only while the remote branch is still where it was shown. Several selected branches that are only ahead of their upstreams can be pushed together with Push Branches… (one confirmation listing each). Creation and deletion of local branches and tags can be reverted with Undo.
- With the engine, New Orphan Branch… (Command Palette, or the Branches group's right-click) switches to a branch with no history: Start Empty (`git switch --orphan`) or Keep the Files staged for its first commit (`git checkout --orphan`).
- Right-click a local branch and choose Compare with Previous Version to compare it with its version before the last rebase or amend (from its reflog), as `git range-diff` does, in a page of the main view; a Range Diff row stays in the sidebar while it is open. "Amon Hen: Range Diff" in the command palette starts from the current branch's previous version, and the ranges at the top of the page can be changed to compare any two.
- With the engine, Repository Settings (at the bottom of the sidebar) shows this repository's git settings in pages, as the app does. Each row has the value in effect, ↩︎ while this repository overrides it, where the value comes from, and ⓘ (the key, the file and the value without the override); the git line names the git that runs the repository and its form (shallow, partial, sparse, maintenance). Author and Signing has the name, the email, signing (OpenPGP, SSH or X.509) with a key chosen from those found, and the mailmap; Commits sets the message template (none, this repository's own, written there, or a file, whose first lines are shown); Operations has how Pull brings changes in, fetch.prune, rebase.autoStash, rebase.updateRefs (git 2.38), the conflict style and rerere; Branches chooses the default branch the others are measured against; Working Copy has line endings, the executable bit and `.git/info/exclude`; Fetching and Folders fetches more of a shallow clone or all of a partial clone, checks out only some folders (picked from HEAD's tree; sparse checkout, git 2.25) or all of them again, and turns git maintenance on or off (git 2.31); Remotes lists the remotes with their URLs and where they point, and edits, prunes, checks the connection to, renames, removes and adds them, with a push URL apart from the fetch URL; Hooks and LFS lists the hooks with when they run and whether they are enabled (opened in the editor, or created from a skeleton) and Git LFS's patterns and file count; Keys and Values is git's config as a table (the keys the pages ask about, those set in this repository, or every key git reads; searchable), grouped by section and subsection and sorted by any column, with each value in effect (every value of a multi-valued key) and its source, to edit, remove or add keys in this repository.
- With the engine, a shallow clone's History is labelled Shallow, marks the commits where it stops with ⋯ and ends with a band to Fetch More… (100, 1,000 or 10,000 commits, another count, or up to a date) or Fetch All; a partial clone is labelled Partial, which fetches all the contents it left out (git 2.36 and later) after asking. The same are in the Command Palette. In a partial clone, History's diffs and All Files don't fetch missing file contents by themselves: a band says how many files' contents aren't here yet (marked Not here yet), and Fetch Contents gets just those.
- With the engine, signed commits in History have a mark for their signature (as in the app: green for Verified, yellow when the key's trust isn't set or the signer isn't the committer, red for a bad signature or revoked key), and the details show the signature with its explanation, signer and key, and the commit's children. The HEAD button above History, and Go to Parent / Go to Child on a commit's menu, move to those commits.
- With the engine, Branches are arranged as in the app: favorites (★, in the order you set with Move Up / Move Down in Favorites), the current branch with the branches it is stacked on and the default branch, then the others newest first (`/` names in folders, "merged" when the default branch has them), and folded Inactive (no commit for 90 days) and Archived groups. A branch stacked on another is nested under it. Add to Favorites and Archive are on a branch's menu and kept in git's config, shared with the app. The filter button on the sidebar's title shows only the branches, remote branches and tags whose names contain all the words you type (Clear Filter puts everything back). Select several branches or tags (⇧ / ⌘-click) to copy their names, merge them into the current branch in one commit, delete them, or add them to favorites or archive them together. A branch's or tag's right-click has Copy Branch Name or Copy Tag Name; a remote branch's name keeps its remote.
- With the engine, File History (right-click a file in the Explorer, an editor tab or the main view, or the Command Palette for the active editor) lists the commits that changed the file, following renames (a heading for each earlier name), with that file's diff at the selected commit beside it ("No commits changed this file." when there are none). Merge Commits shows merges too. Double-click or Enter shows the commit in History; right-click for Show in History, Copy Commit ID and Copy Path.
- With the engine, Blame (from the same menus) shows which commit last changed each line, grouping the lines of one commit with its ID, author, date and subject; uncommitted lines say so. From a commit's file (History's details, File History) it blames the file as of that commit, otherwise the working tree, read again as you edit. Double-click a line to show its commit in History.
- With the engine, right-clicking a file in History's details also offers Restore This Version… and Restore Version Before This Commit…: the working tree's file becomes that version (deleted if the version has none), and Restore and Stage puts it in the index too. Undo takes the working tree's file back.
- With the engine and two or more worktrees, they are listed under Working Copy with their change counts: the one being edited (the repository the extension works on) has a pencil, the main one a house, and clean ones are folded into No changes. Selecting one edits it. Right-click for Copy Path, Switch to This Worktree, Open in New Window, Reveal in File Manager, Open in Terminal and Remove Worktree… (asks first, and says when changes would be lost). Working Copy's right-click has Copy Path, Reveal in File Manager, Open in Terminal, Stash Changes…, New Worktree… and, when a worktree's folder is gone, Prune Worktrees. New Worktree… (on Working Copy, a branch or tag, or a commit in History) creates a branch and a folder next to the main one and edits it; from a local branch that isn't checked out anywhere, it checks out that branch. A branch checked out in another worktree is marked ⌂ or ⑂ (the worktree's name is in the tooltip), and its right-click has Open Worktree instead of Checkout; dropping a branch on it offers to open that worktree.
- With the engine, a worktree's right-click also has Lock… (with an optional reason, so git won't prune, remove or move it) and Unlock, Move… (`git worktree move`, not for the one being edited), and for a worktree whose folder is gone, Locate Moved Folder… (`git worktree repair`, git 2.29 and later).
- With the engine, tags are marked with what the remotes have (as of the last Fetch: "not on any remote", or "different on" a remote that has another tag with that name) and with their signature (the icon, explained in the tooltip). Tags named like `release/1.0` are in folders. Right-click a tag for Push Tag (to a remote that doesn't have it; asks first), Replace on Remote…, Delete… (revertible with Undo) and Delete from Remote…, or several selected tags for the same as Push Tags…, Replace Tags on Remote…, Delete Tags… and Delete Tags from Remote…. Remotes lists the remotes that have branches (all of them are in Repository Settings); right-click one for Copy URL, Fetch, Rename…, Edit URL…, Edit Push URL…, Check Connection, Prune… (asks first) and Remove…; the Remotes header has Fetch All and Add Remote… (also the `+`), Branches has New Branch… and Clean Up Branches…, and Tags has New Tag…. A submodule's and a subtree's right-click start with Copy Path and Copy URL. Dragging a branch onto a remote pushes it after asking; dropped on the remote's heading, the push also sets the upstream.
- The Stashes section is shown while there are stashes. The `+` on its header stashes your working changes (you can choose whether to include untracked files). Selecting a stash opens it in the main view with Apply / Pop / Drop / Branch… (Open Changes on its right-click opens it as a multi-file diff instead); right-click for Apply / Pop / Drop (revertible with Undo). Apply and Pop also restore what was staged. With the engine, a stash row says whether it has untracked files, its tooltip names the branch it was made on and how far HEAD has moved from its base, Branch… makes a branch at that base and applies the stash there, and Pop Latest Stash… on the header pops the newest after asking.
- With the engine, Stash also offers Stash Only the Staged Changes (git 2.35 and later) and Stash, Keeping the Staged Changes (`--keep-index`), and right-clicking a file in Working Copy offers Stash… for that file alone.
- Reflog lists HEAD's reflog, newest first, with each entry's commit on the right, and marks commits no branch reaches any more "not on any branch" (left behind by a reset, rebase or amend). New Branch… and Checkout above the list, and the context menu (New Tag, Reset Current Branch to Here…, Show in History, Copy Commit ID, Copy Name), bring them back.
- Show Daemon in the sidebar's ⋯ shows the shared daemon as the app's Activity > Daemon does: whether it runs, with Start or Stop, the repositories it has open and this window's connections to it with what each sent and received.
- History's commit menu also has Checkout (Detached)… and, with the engine, Reset Current Branch to Here…: Mixed, Soft or Hard, as `git reset` does. A hard reset first saves uncommitted changes as a stash, and Undo puts the branch back.
- Right-clicking a submodule offers Update (initialize it and match it to the recorded commit) and opening it in another window. With the engine, the rows show the app's marks (not checked out, another commit, changes inside, in conflict) and the URL and branch they follow; the menu also has Update with Options… (nested submodules, the latest commit of the branch followed), Edit URL…, Branch to Follow… and Remove…, and the group has Update All Submodules, Update Submodules with Options…, Sync URLs and Add Submodule….
- With the engine, Clean Up Branches… (Command Palette, or the Branches heading's right-click) lists the branches merged into the default branch, merged by a pull request on GitHub (read with `gh` when it's installed) or whose upstream is gone, under a heading per reason, and deletes the ones you keep checked; the last are left unchecked. One Undo brings them all back with their settings.
- With the engine, a branch whose tip was merged by a pull request on GitHub (squash or rebase; read with `gh`) shows `merged` like any merged branch, with the pull request's number in its tooltip. Deleting it asks once, naming the pull request, and Undo brings it back.
- With the engine, Delete Ignored Files… (Command Palette, or Working Copy's right-click) lists what `git clean -X` would delete, folders as one entry, and deletes the ones you keep chosen after asking; Undo can't bring them back.
- A submodule that keeps its repository data in its own folder (cloned by hand, then added) has Move Repository Data into .git/modules (`git submodule absorbgitdirs`), and the Submodules group has Run in Each Submodule… (a shell command in each one's folder, optionally in nested ones too; its output goes to the Amon Hen Submodules Output channel).
- With the engine and a git that has `git subtree`, a Subtrees group lists the folders added with `git subtree`. Add Subtree… imports a repository's branch into a folder; a subtree's menu has Pull… (merge the branch into the folder), Push… (send the folder's commits to a branch) and Split… (a branch with only the folder's history). They start from the repository, branch and squash used last.
- When multiple repositories are open, switch between them with a title button.

### Drag and drop

Dropping a branch, remote branch or tag from the nav onto another item in the nav shows the candidate operations. Every operation rewrites the drop target.

| What you drag | Drop target | Available operations |
| --- | --- | --- |
| Branch, remote branch, tag | Local branch | Merge (merge the dragged item into the drop target), Rebase (rebase the drop target onto the dragged item) |
| Local branch | Remote, remote branch | Push, Force Push (`--force-with-lease`) |

- When the drop target is not checked out and a fast-forward is enough, the branch is just moved forward without a checkout. Otherwise it is checked out before the operation runs.
- Merge Branches… in the Command Palette merges several branches or tags into the current branch in one commit, as `git merge a b c` does. It shows the conflicts expected for each first, and offers to merge them one by one when git can't put them in one commit. One Undo puts it back.
- Pushing a branch with no upstream by dropping it sets the push destination as its upstream.

### Working Copy

The changed files take the left column, and on the right the commit form sits above the diff of the selected file. ▾ next to the Summary collapses the form to the Summary line (with the count and Commit), and the divider between the form and the diff can be dragged (double-click to fit it again); both are remembered. The diff is laid out hunk by hunk, with changed parts highlighted word by word.

- With the engine, the files are one list at first, each with a check for whether it goes into the next commit (☑ all of it, ▣ some lines, ☐ none; clicking includes or excludes the whole file), with a check for all of them and "included / changed" at the top, and a check on each folder in the Tree. ⊟ splits the list into Staged and Unstaged sections like `git status` (a partly staged file is in both, each with its own side's line counts) and is remembered. In the sections, a Staged row is checked and an Unstaged row isn't, and clicking the check unstages or stages the file (folders too). Without the engine, the list is always the Conflicts / Staged / Unstaged sections.
- With the engine, the band above the diff chooses Unstaged (index → working tree), Staged (HEAD → index) or All (HEAD → working tree). The side is one for the Working Copy and stays when another file is chosen (Unstaged at first); choosing a row in a section switches to that section's side. All marks each changed line with a bar, filled when it's staged and outlined when it isn't; clicking the bar stages or unstages the line. A file with nothing on the chosen side says so, and a file whose staged and unstaged changes can't be one diff, or All while whitespace is ignored, says so and points to Unstaged and Staged. Without the engine, each section's file shows its own side.
- With the engine, unchanged lines fold into a dashed row with the function name and "⋯ 56 unchanged lines"; pointing at it offers ↓ 20 lines, ↑ 20 lines, All and Collapse, clicking the label opens it all (or, when the buttons don't fit, a menu of them), and a right-click always offers them. Which parts are open is kept per file and side while the extension runs; ⇳ in the band shows the whole file. The row also has Stage Hunk and Discard Hunk (Unstage Hunk on Staged); select lines in the hunk (click, drag, Shift+click for a range, ⌘ / Ctrl+click to add) and they become Stage Lines and Discard Lines. With `amonhen.diff.lineStaging` set to `bar`, the bar left of each block of changes stages the block, a line number that line, and dragging over line numbers the range; the band has Stage Lines. J / K select the next / previous block, Space stages the selected lines, and a line's right-click has the selected lines, its hunk and that line.
- With the engine, selecting several files (⌘ / Ctrl+click, Shift+click) stacks their diffs on the chosen side, up to `amonhen.diff.filesToOpenTogether` (20 at first; the band says "N files (showing the first M)" past it), leaving out files with nothing on that side. Each file's header sticks while its diff scrolls by and folds it when clicked; its ⋯ and right-click have Stage (Unstage when it's only staged) and Discard…. The folded lines and hunk-row staging work in each file. Lines are selected across the whole stack (dragging, Shift+click and ⌘ / Ctrl+click reach into the next file), Stage Lines, Discard Lines and the right-click apply them file by file, and J / K go on to the next file's blocks. The files stay stacked on the same side when the status changes.
- With the engine, Changes / All Files above the list switches to every file of the working tree (HEAD's tree with the status laid over it; ignored files are left out), as a List, a Tree or by File Name, with changed folders open at first. Changed files have the list's marks (⚠ for a conflict), folders with changes have ●, and deleted files and the old names of renamed files are struck through in red. A changed file shows its diff over the whole file, with the same Unstaged, Staged and All switch (All at first, kept apart from the side of Changes) and line staging; an unchanged one shows its contents with syntax colors (an image as one picture); a conflicted one is resolved as in the list. Back on Changes, the diff of the file chosen there comes back. Not remembered (Changes at first).
- With the engine, Markdown, SVG and Android VectorDrawable files are previewed in Working Copy and in History's diffs (commits, selections, stashes, Reflog, Range Diff): a changed Markdown file is formatted with its added, changed and removed blocks marked, and changed SVG, VectorDrawable and diagrams are compared before and after. Diff / Preview above the file switches back to the text, remembered per kind.
- With the engine, a changed image is compared as in History (2-Up, Swipe, Onion Skin, Difference, zoom) on the side in view: Unstaged compares the index with the working tree, Staged HEAD with the index, All HEAD with the working tree. An SVG has Show as Text for its text diff.
- Without the engine, click diff lines to select them (Shift+click for a range), and Stage N Lines stages only the selected lines. On the Staged side, the same operation unstages.
- Above the list, filter the files by path and show them as a List (paths), a Tree (folders) or by File Name (the file name first, its folder dimmed); List at first.
- You can also use Stage Hunk per hunk, Stage File, the checks in the list, and Stage All. A check acts on its own row (a folder's on what's in it) even when several are selected. In the list, select with the up and down keys and stage / unstage every selected file with Space or Enter; ⌫ discards the changes of the file in the diff. A row's right-click has Stage or Unstage (as its check would) and Discard… for that row, and Stash… for every selected file when the row is one of them.
- For a file's unstaged changes, you can discard changes with ↺ in the list, Discard File, Discard Hunk, and Discard N Lines. Untracked files are deleted (Delete File…). A whole file is discarded after asking; selected lines and hunks right away. Discarded content can be restored with Undo.
- The commit form has a Summary and a Description (multiple lines); either alone is enough. Turning on Amend fills in the message of the previous commit. You can also commit with `⌘Enter` / `Ctrl+Enter`. Recent… inserts the message of a recent commit (⌥↑ / ⌥↓ in the Summary), and Insert… a Conventional Commits type, Co-authored-by or Signed-off-by. The ▾ next to Commit has Commit and Push (`⌘⇧Enter`), Fixup Commit For… and Squash Commit For….
- For a conflicted file, you can choose Open in Merge Editor (the standard 3-way merge editor), Take Current File, Take Incoming File, and Mark as Resolved. A file deleted on one side can also be resolved by taking one side's file. When marking as resolved, unsaved changes to the file in an editor (the merge editor's Result too) are saved first, and you are asked to confirm if markers remain. A conflicted file with no markers left (git's rerere applied an earlier resolution, or another editor resolved it) shows ✓ with "no markers" or "rerere", leads with Mark as Resolved, and the Conflicts heading can mark all of them resolved at once; taking a side asks before replacing such a resolution, and also when the file has unsaved changes in an editor.
- With the engine, right-clicking a conflicted file that rerere resolved offers Forget Resolution, which puts the conflict markers back (Undo takes the file back), and Repository Settings > Operations has Forget All… to forget every remembered resolution.

### History

The commit list and graph are on the left, and the details of the selected commit on the right. The divider can be dragged, and its width is remembered. At the top, switch between Current Branch / All Branches / the ref selected in the nav.

- Select in the list by clicking, or with the up and down keys and PageUp / PageDown. The history is loaded 200 entries at a time as you scroll.
- With the engine, the search field finds commits with the app's syntax: words, `author:`, `committer:`, `subject:`, `message:`, `commit:`, `path:`, `contents:`, `after:`, `before:`, AND, OR and parentheses. Matches are highlighted; Enter and Shift+Enter (or ∧ ∨, F3 in the list) move between them, and Matching Only shows only the matching commits. A `contents:` search shows the matches found so far and how far it has got. In a partial clone it first says how many file contents it will fetch, and asks you to narrow the search with `path:`, `after:` or `before:` when they are too many.
- With the engine, several commits can be selected: ⌘-click (Ctrl-click on Windows and Linux), ⇧-click or ⇧+arrows. The details show consecutive commits as one diff, two apart as A..B (Reverse and from the merge-base too), and more as each commit's changes file by file. Right-click for Cherry-pick, Revert, Combine (consecutive ones), Merge into the current branch, Save as Patches, Compare as Two Versions and Copy Commit IDs.
- The details show the full message, branches and tags, author and date, commit ID, parent commits (click to move to that commit), the changed files, and the diff of each file. The first files open, up to `amonhen.diff.filesToOpenTogether` (20 at first), except generated files and very large changes; the rest show their headers only. Diffs are loaded for the open files that come into view. A merge commit shows the diff against its first parent.
- Each file's Open, Open All, and double-click / Enter in the list also open it in the standard diff editor.

Commits reachable from HEAD by first-parent can be edited by right-clicking. With the engine, Edit Commits from Here… opens History's edit mode: choose Keep, Edit Message, Combine with Older, Combine with Older, Keep Its Message, Drop or Stop to Change Files for each commit and drag rows to reorder them, then Apply Changes runs it all as one rebase; it reaches past merges, which are recreated as they were (git's `--rebase-merges`), and Edit Message…, Combine with Older Commit…, Fixup into Parent, Edit (Stop Here) and Drop… open it with that change marked. Without the engine, only the range up to just before the first merge commit can be edited, one change at a time. Each is done with a non-interactive rebase and can be reverted with Undo. Working changes are stashed and restored automatically. Each edit, like a rebase, asks first; with the engine the question says which stacked branches (branches whose tip is among the rewritten commits) move or stay, which pushed branches will need Force Push, and which commits are expected to conflict, and a second button moves or keeps the stacked branches this time only.

| Menu | Description |
| --- | --- |
| Edit Commits from Here… | With the engine. Open the edit mode from that commit to HEAD |
| Edit Message… | Rewrite the message. In the edit field, save with `⌘Enter` / `Ctrl+Enter` and cancel with `Esc` |
| Combine with Older Commit… | Combine into the parent commit. Edit the two messages joined together, then run it |
| Fixup into Parent | Combine into the parent commit, keeping the parent's message |
| Edit (Stop Here) | Stop at that commit. Fix and commit (amend), then Continue |
| Split… | Undo that commit, put its changes back in the Working Copy, and stop. Commit them in pieces, then Continue |
| Drop… | Remove it from the history |
| Move Up / Move Down | Move it one step to the newer / older side. You can also reorder by dragging rows |
| Copy Commit ID | Copy the commit ID |

On any commit, right-click for New Branch / New Tag (create from that commit) and Revert (create a commit that cancels it). A commit not on the current branch can be applied to the current branch with Cherry-pick. All of these can be reverted with Undo.

### Patches

Right-click a commit in History for Save as Patch… (that commit) or Save Patches from Here to HEAD… (the series up to
HEAD), as one file per commit (`git format-patch`) or one mbox. Apply Patch… in the Command Palette, or on a .patch /
.diff / .mbox / .eml file in the Explorer, shows what the patches change and whether they apply, then applies mail
patches as commits (`git am`) or a diff to the working tree (`git apply`). If a patch doesn't apply, the nav shows
"Applying patches (1/3)" with Retry with 3-Way Merge, Continue, Skip and Abort. Both can be undone.

### Stopped merge / rebase

When stopped by a conflict or by Edit / Split, a row like "Rebase in progress (2/5)" appears in the nav, and the main view switches to Working Copy with the first conflicted file selected and opened in the merge editor. After resolving and staging, continue with Continue. In a rebase, Skip skips the current commit. Abort returns to the state before it started.

### Undo

Undo in the nav reverts the last operation. It covers commits (including amend), Merge, Rebase, fast-forward, Pull, creating and deleting branches and tags, Cherry-pick, Revert, applying patches, discarding changes, dropping stashes, and editing commits in the History.

- Undoing a commit puts its changes back as staged.
- Undoing a Merge or Rebase returns the branch and the checked-out branch to their state before the operation, keeping your working changes.
- If a branch has moved after the operation, Undo is not done, so as not to break anything. Likewise, discarding changes is not undone if the files were modified after discarding.
- An operation stopped by Edit or Split becomes undoable once it finishes with Continue.
- The record is kept in `.git/amonhen/undo.json`, so you can still undo after restarting VSCode.

### Current limitations

- Without the engine, only the range from HEAD up to the first merge commit can be edited in the History.
- Push cannot be undone.
- Without the engine, diffs have no syntax highlighting.
- External changes take about 1 second to show up (because it waits for notifications from the built-in Git extension).

## Engine and settings

By default the extension runs History, diffs and operations through the Amon Hen engine (the same engine as the app and
the CLI), via the shared daemon. The `.vsix` bundles the engine for macOS arm64, Linux x86_64 / aarch64 and Windows
x86_64 / aarch64, and nothing needs to be set up: on first use it is placed in `~/.local/share/amonhen` (Windows:
`%LOCALAPPDATA%\amonhen`). The app, the CLI and the extension share the same daemon, History, search index and Undo
log. On a Remote-SSH host, the engine for that host is used there.

Without an engine for the host's OS and CPU, or with `amonhen.daemon.enabled` off, the extension runs on its own git
execution layer (the features above work the same, but without sharing with the app and CLI).

Either way the extension runs the git chosen for the machine in Amon Hen's settings
(`~/.config/amonhen/settings.json`, set in the app's Settings > Git > Programs), and VSCode's `git.path` only when none
is chosen; if the chosen git isn't there, commands that run git stop with an error.

| Setting | Default | Description |
| --- | --- | --- |
| `amonhen.daemon.enabled` | `true` | Use the engine's shared daemon. Off: the git execution layer only |
| `amonhen.daemon.path` | `""` | An engine (`amonhen`) to use instead of the bundled one |
| `amonhen.writeCommitGraph` | `false` | Write the commit-graph when a repository is opened and after fetch and pull (not where `git maintenance` looks after it) |
| `amonhen.fsmonitor` | `true` | Speed up status with git's fsmonitor (macOS and Windows: `git fsmonitor--daemon`; Linux and the BSDs: Watchman through the engine, with git 2.26 or newer) |
| `amonhen.diagrams.colors` | `"mermaid"` | The colors of Markdown diagrams in All Files: Mermaid's theme for the appearance, a named Mermaid theme, the syntax colors, the Obsidian style, or an imported Mermaid theme (as in the app) |
| `amonhen.diagrams.mermaidTheme` | `""` | The mermaid-cli config file used when the colors are the imported Mermaid theme |
| `amonhen.diagrams.timeZone` | `""` | The time zone of gantt dates: empty for the window's, `UTC` or an IANA name such as `Asia/Tokyo` |
| `amonhen.math.formulaSize` | `1.21` | The size of math against the text (100–150%; 121% is KaTeX's) |
| `amonhen.math.timeLimit` | `2` | Seconds one Markdown file's formulas may take to draw (0: no limit); later ones show their TeX |

## Install / update

Download `amonhen-<version>.vsix` from [Releases](https://github.com/fukusaka/amonhen/releases) (stable:
`vscode-v<version>`; latest main: `snapshot`, where it is `amonhen-vscode-<version>.vsix`) and install it, then reload the window:

```sh
code --install-extension amonhen-<version>.vsix
```

For a Remote-SSH host, run it in the integrated terminal of the connected window.

The root `scripts/install-vscode.sh [stable|snapshot]` finds the latest one, downloads it and installs it in one step (only `curl` is
needed). Without a clone:

```sh
curl -fsSL https://raw.githubusercontent.com/fukusaka/amonhen/main/scripts/install-vscode.sh | sh -s -- stable
```
