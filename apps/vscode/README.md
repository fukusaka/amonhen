# Amon Hen

[Website](https://fukusaka.github.io/amonhen/) · [日本語](https://github.com/fukusaka/amonhen/blob/main/apps/vscode/README.ja.md)

A personal extension for working with Git comfortably in VSCode. It is not published on the Marketplace. [Install it](#install--update) from this repository's GitHub Releases.

- **What changed**: the "VSCode extension" section of [CHANGELOG.md](https://github.com/fukusaka/amonhen/blob/main/CHANGELOG.md)
- **Working on it**: [Development](https://github.com/fukusaka/amonhen/blob/main/docs/development.md#vscode-extension) and the [design notes](https://github.com/fukusaka/amonhen/blob/main/docs/vscode.md)

> [!WARNING]
> Work in progress. Features, file formats and commands may change without notice. It is provided as is, without warranty of any kind (see the license in the repository root); keep backups of repositories that matter to you.

## Features

Clicking the Amon Hen icon in the activity bar opens the nav in the sidebar and the main view in the editor area. "Amon Hen: Open Amon Hen" in the command palette opens the main view too. Whatever you select in the nav is shown in the main view.

**(E)** marks what needs the [engine](#engine-and-settings). It is bundled and used by default, so this matters only where there is none for the machine, or when it is turned off.

### Nav (sidebar)

| Item | Description |
| --- | --- |
| Working Copy | The number of changes. With two or more worktrees, they are listed under it (E) |
| History | The current branch |
| Conflicts | While there are conflicts, with their count. Selecting it opens the first in the merge editor |
| Merge / rebase in progress | A row like "Rebase in progress (2/5)", with Continue, Skip and Abort. When conflicted files have no markers left, it says how many, and a button marks them all resolved |
| Branches | `feature/x` is grouped into folders. ✓ on the current branch, the difference from the upstream (↑↓), and gone if the upstream has been deleted |
| Remotes / Tags / Submodules | While there are some. The tags are read when expanded |
| Stashes | While there are stashes |
| Subtrees (E) | When git has `git subtree` |
| Range Diff | While a range diff is open |
| Reflog (E) | Every place HEAD has been |
| Repository Settings (E) | This repository's git settings |

When git or ssh asks for a user name, password or passphrase, Amon Hen asks in VSCode's input box. Passwords and passphrases are hidden. Cancel fails the operation.

#### Title buttons

- **Fetch…** asks which remote, or all, and says which prune. **Pull…** brings the upstream into the current branch.
- **Push…** sends to the upstream. When the current branch has none, the button is **Publish Branch…**: choose the remote and the name there, and it becomes the upstream.
- **Undo…** says what it puts back, and asks first.
- **Select Repository** switches between repositories, when several are open.
- **Filter Branches, Remotes and Tags…** shows only the names that contain all the words you type. **Clear Filter** puts everything back.

Under `⋯`:

- Switch Branch…, New Branch…, Stash Changes…, Force Push…
- Open Amon Hen, Refresh, Show Daemon
- **Undo History…**: the operations you can undo, newest first. Choosing one undoes it and those after it.
- **Rebuild History** (E)
- **Verify Signatures Again**: after adding a key or changing its trust outside VSCode.
- **Save Repository as Bundle…** and **Fetch from Bundle…** (E), and **Clone from Bundle…**

#### Branches, remote branches and tags

Selecting one shows its history in the main view. Its right-click has the app's menu, in the app's order:

- **Copy Branch Name** or **Copy Tag Name**. A remote branch's name keeps its remote.
- **Checkout…**. For a remote branch, Checkout as Local Branch… creates a local branch that tracks it. A tag is checked out detached.
- **Merge into Current Branch…**: following git's settings, fast-forward only, always with a merge commit, or squashed into one commit.
- **Rebase Current Branch onto This…**, and **Reset Current Branch to This…** (E; soft, mixed or hard).
- **Rewrite This Branch**, for a local branch that isn't checked out: Merge Current Branch into This… and Rebase This onto Current Branch…, as dragging does.
- **Pull…**, when it is behind its upstream. A branch that isn't checked out is fetched and moved forward without a checkout. When both sides have new commits, it offers to check it out and pull.
- **Push…**, when it is ahead. **Publish…**, when it has no upstream and there is a remote. **Set Upstream…** (None at the top removes the upstream).
- **New**: New Branch…, New Tag… (not on tags), New Worktree… (E). **Export** (E): Export Archive…, Save as Bundle….
- **Compare with Previous Version**, favorites (E), **Archive** (E) and **Rename…**, on local branches.
- **Delete…**. A remote branch has **Delete from Remote…** instead. Everyone who fetches from the remote loses the branch, and it can't be undone. It deletes only while the remote branch is still where it was shown.

Creating and deleting local branches and tags can be reverted with Undo.

**Several at once.** Select them with ⇧ / ⌘-click.

- **Branches or tags**: copy their names, merge them into the current branch in one commit, or delete them (tags: E). Branches can also be added to favorites or archived (E).
- **Branches only ahead of their upstreams**: Push Branches… pushes them together, with one confirmation that lists each.

**From the Command Palette.**

- **Merge Branches…** merges several branches or tags into the current branch in one commit, as `git merge a b c` does. It first shows the conflicts expected for each, and offers to merge one by one when git can't put them in one commit. One Undo puts it back.
- **New Orphan Branch…** (E; also on the Branches heading) switches to a branch with no history. Start Empty is `git switch --orphan`. Keep the Files leaves them staged for its first commit, as `git checkout --orphan` does.

#### How branches are arranged (E)

The order is the app's:

1. Favorites (★), in the order set with Move Up / Move Down in Favorites
2. The current branch, with the branches it is stacked on, and the default branch
3. The others, newest first. Names with `/` are in folders
4. Inactive (no commit for 90 days) and Archived, folded

- **A branch stacked on another** is nested under it.
- **`merged`** marks a branch the default branch has, or whose tip a pull request on GitHub merged (squash or rebase too; read with `gh`). The pull request's number is in the tooltip. Deleting it asks once, and Undo brings it back.
- **Favorites and Archived** are kept in git's config, and shared with the app.

**Clean Up Branches…** (E; Command Palette, or the Branches heading's right-click) deletes several at once.

- It lists the branches under a heading per reason: merged into the default branch, merged by a pull request on GitHub (when `gh` is installed), or the upstream is gone.
- It deletes the ones you keep checked. Those whose upstream is gone start unchecked.
- One Undo brings them all back, with their settings.

#### Tags

All but Copy Tag Name and New Tag… needs the engine.

- **What the remotes have**, as of the last Fetch: "not on any remote", or "different on" a remote that has another tag with that name.
- **The signature** is the icon, explained in the tooltip.
- **Names like `release/1.0`** are in folders.
- **Right-click**: Push Tag (to a remote that doesn't have it; asks first), Replace on Remote…, Delete… (revertible with Undo) and Delete from Remote…. The same works on several selected tags.
- **The Tags heading** has New Tag….

#### Remotes

Remotes lists the remotes that have branches. All of them are in Repository Settings.

- **Right-click a remote** for Copy URL and Fetch, and (E) Rename…, Edit URL…, Edit Push URL…, Check Connection, Prune… (asks first) and Remove….
- **The heading** has Fetch All, and Add Remote… (E; also the `+`).

#### Worktrees (E)

With two or more, they are listed under Working Copy with their change counts. The one being edited, which the extension works on, has a pencil, and the main one a house. Clean ones are folded into No changes. Selecting one edits it.

- **Right-click a worktree** for:
  - Copy Path, Switch to This Worktree, Open in New Window, Reveal in File Manager, Open in Terminal
  - Remove Worktree…, which asks first and says when changes would be lost
  - Lock…, with an optional reason, so git won't prune, remove or move it, and Unlock
  - Move… (`git worktree move`), except for the one being edited
  - Locate Moved Folder… (`git worktree repair`, git 2.29 and later), when its folder is gone
- **New Worktree…** creates a branch and a folder next to the main one, and edits it. It is on Working Copy, a branch or tag, and a commit in History. From a local branch that isn't checked out anywhere, it checks out that branch.
- **A branch checked out in another worktree** is marked ⌂ or ⑂ after its upstream counts and other marks, with the worktree's name in the tooltip. It has Open Worktree instead of Checkout, and dropping a branch on it offers to open that worktree.
- **Working Copy's right-click** has Copy Path, Reveal in File Manager, Open in Terminal, Stash Changes…, New Worktree… and, when a worktree's folder is gone, Prune Worktrees.

#### Stashes

- **The `+` on the heading** stashes your working changes. You choose whether to include untracked files.
  - (E) Only the staged changes (git 2.35 and later), or keeping the staged changes in the working tree (`--keep-index`)
  - (E) Stash… on a file in Working Copy, for that file alone
- **Selecting a stash** opens it in the main view, with Apply, Pop, Drop and Branch…. Open Changes on its right-click opens it as a multi-file diff.
- **Apply and Pop** also restore what was staged. **Drop** can be reverted with Undo.
- **Branch…** (E) makes a branch at the stash's base, and applies it there. **Pop Latest Stash…** on the heading pops the newest, after asking.
- **The row** (E) says whether it has untracked files. Its tooltip names the branch it was made on, and how far HEAD has moved from its base.

#### Submodules

- **Right-click** for Copy Path, Copy URL, Update (initialize it and match it to the recorded commit), and opening it in another window.
  - (E) Update with Options… (nested submodules, or the latest commit of the branch followed), Edit URL…, Branch to Follow… and Remove…
- **The row** (E) has the app's marks (not checked out, another commit, changes inside, in conflict), and the URL and branch it follows.
- **The heading** has (E) Update All Submodules, Update Submodules with Options…, Sync Submodule URLs and Add Submodule….
- **Run in Each Submodule…** (E) on the heading runs a shell command in each one's folder, optionally in nested ones too. The output goes to the Amon Hen Submodules Output channel.
- **Move Repository Data into .git/modules** (E; `git submodule absorbgitdirs`) is for a submodule that keeps its data in its own folder, as one cloned by hand and then added does.

#### Subtrees (E)

They are the folders added with `git subtree`. The section needs a git that has it.

- **Add Subtree…** imports a repository's branch into a folder.
- **Right-click** for Copy Path, Copy URL, and:
  - Pull…: merge the branch into the folder
  - Push…: send the folder's commits to a branch
  - Split…: make a branch with only the folder's history
- They start from the repository, branch and squash used last.

#### Range Diff

It compares two versions of a series of commits, as `git range-diff` does, in a page of the main view.

- **Compare with Previous Version** on a local branch compares it with its version before the last rebase or amend, from its reflog.
- **"Amon Hen: Range Diff"** in the command palette starts from the current branch's previous version.
- **The ranges at the top of the page** can be changed, to compare any two.

#### Reflog (E)

It lists HEAD's reflog, newest first, with each entry's commit on the right.

- **"not on any branch"** marks commits no branch reaches any more, left behind by a reset, rebase or amend.
- **To bring them back**: New Branch… and Checkout above the list, and in the context menu New Tag, Reset Current Branch to Here…, Show in History, Copy Commit ID and Copy Name.

#### Repository Settings (E)

It shows this repository's git settings in pages, as the app does. Each row has the value in effect, where it comes from, and ↩︎ while this repository overrides it. ⓘ has the key, the file, and the value without the override. The git line names the git that runs the repository, and the repository's form (shallow, partial, sparse, maintenance).

- **Author and Signing**: the name, the email, signing (OpenPGP, SSH or X.509) with a key chosen from those found, and the mailmap.
- **Commits**: the message template. None, this repository's own, written there, or a file, whose first lines are shown.
- **Operations**: the upstream git gives a new branch (`branch.autoSetupMerge`), how Pull brings changes in, `fetch.prune`, `rebase.autoStash`, `rebase.updateRefs` (git 2.38), the conflict style, and rerere.
- **Branches**: the default branch the others are measured against.
- **Working Copy**: line endings, the executable bit, and `.git/info/exclude`.
- **Fetching and Folders**:
  - fetch more of a shallow clone, or all of a partial clone
  - check out only some folders, picked from HEAD's tree (sparse checkout, git 2.25), or all of them again
  - turn git maintenance on or off (git 2.31)
- **Remotes**: the remotes with their URLs and where they point. Edit, prune, rename, remove and add them, check the connection, and set a push URL apart from the fetch URL.
- **Hooks and LFS**: the hooks, when they run and whether they are enabled, opened in the editor or created from a skeleton. Git LFS's patterns and file count.
- **Keys and Values**: git's config as a table, to edit, remove or add this repository's keys.
  - It shows the keys the pages ask about, those set in this repository, or every key git reads, and can be searched.
  - It is grouped by section and subsection, and sorted by any column. Each value in effect has its source, and a multi-valued key has all its values.

#### Show Daemon

It shows the shared daemon, as the app's Activity > Daemon does: whether it runs, with Start or Stop, the repositories it has open, and this window's connections to it. Each has what it sent and received.

#### File History and Blame (E)

Both are on the right-click of a file in the Explorer, an editor tab or the main view. The Command Palette has them for the active editor.

- **File History** lists the commits that changed the file, with that file's diff at the selected commit beside it.
  - It follows renames, with a heading for each earlier name. Merge Commits shows merges too.
  - Double-click or Enter shows the commit in History. Right-click for Show in History, Copy Commit ID and Copy Path.
- **Blame** shows which commit last changed each line, grouping the lines of one commit with its ID, author, date and subject. Uncommitted lines say so.
  - From a commit's file (in History's details or File History), it blames the file as of that commit. Otherwise it is the working tree, read again as you edit.
  - Double-click a line to show its commit in History.

#### Delete Ignored Files… (E)

In the Command Palette, and on Working Copy's right-click. It lists what `git clean -X` would delete, with folders as one entry, and deletes the ones you keep chosen after asking. Undo can't bring them back.

### Drag and drop

Dropping a branch, remote branch or tag from the nav onto another item in the nav shows the candidate operations. Every operation rewrites the drop target.

| What you drag | Drop target | Available operations |
| --- | --- | --- |
| Branch, remote branch, tag | Local branch | Merge (merge the dragged item into the drop target), Rebase (rebase the drop target onto the dragged item) |
| Local branch | Remote, remote branch | Push, Force Push (`--force-with-lease`) |

- **When the drop target is not checked out** and a fast-forward is enough and allowed by the way to merge, the branch is just moved forward without a checkout. Otherwise it is checked out before the operation runs.
- **Pushing** asks first. A Push dropped on the remote's heading makes the destination the upstream. One dropped on a remote branch, and a Force Push, leave the upstream alone.

### Working Copy

The changed files take the left column. On the right, the commit form is above the diff of the selected file.

- **▾ next to the Summary** collapses the form to the Summary line, with the count and Commit.
- **The divider** between the form and the diff can be dragged. Double-click fits it again. Both are remembered.
- **The diff** is laid out hunk by hunk, with changed parts highlighted word by word.

#### The list of files

- **One list with checks** (E), at first. The check says whether the file goes into the next commit: ☑ all of it, ▣ some lines, ☐ none. Clicking includes or excludes the whole file.
  - At the top are a check for all of them and "included / changed". Folders in the Tree have checks too.
- **⊟** (E) splits the list into Staged and Unstaged sections, like `git status`, and is remembered. A partly staged file is in both, each with its own side's line counts. The check stages or unstages the file or folder.
- **Without the engine**, the list is always in Conflicts, Staged and Unstaged sections.
- **Above the list**, filter the files by path, and show them as a List (paths; at first), a Tree (folders) or by File Name (the file name first, its folder dimmed).
- **A check acts on its own row**, or on what's in its folder, even when several are selected.
- **A row's right-click** has Stage or Unstage, as its check would, and Discard…, for that row. Stash… is for every selected file, when the row is one of them.

| Key in the list | What it does |
| --- | --- |
| ↑ ↓ | Select |
| Space, Enter | Stage or unstage every selected file |
| ⌫ | Discard the changes of the file in the diff |

#### Unstaged, Staged and All (E)

The band above the diff chooses the side:

| Side | From → to |
| --- | --- |
| Unstaged | index → working tree |
| Staged | HEAD → index |
| All | HEAD → working tree |

- **The side is one for the Working Copy**, Unstaged at first, and stays when another file is chosen. Choosing a row in a section switches to that section's side.
- **All** marks each changed line with a bar, filled when it's staged and outlined when it isn't. Clicking the bar stages or unstages the line.
- **A file with nothing on that side** says so. So does All, pointing to Unstaged and Staged, when the two can't be one diff or whitespace is ignored.
- **Without the engine**, each section's file shows its own side.

#### Folded lines (E)

Unchanged lines fold into a dashed row with the function name and "⋯ 56 unchanged lines".

- **Pointing at it** offers ↓ 20 lines, ↑ 20 lines, All and Collapse. Its right-click always has them.
- **Clicking the label** opens it all, or a menu of them when the buttons don't fit.
- **What is open** is kept per file and side while the extension runs.
- **⇳ in the band** shows the whole file.

#### Staging lines and hunks

- **The folded row** (E) has Stage Hunk and Discard Hunk, or Unstage Hunk on Staged. Select lines in the hunk, and they become Stage Lines and Discard Lines.
- **To select lines** (E): click, drag, Shift+click for a range, or ⌘ / Ctrl+click to add. J and K select the next and previous block of changes, and Space stages the selected lines.
- **A line's right-click** (E) has the selected lines, its hunk, and that line.
- **`amonhen.diff.lineStaging` set to `bar`** (E): the bar left of each block of changes stages the block, a line number that line, and dragging over line numbers the range. The band has Stage Lines.
- **Without the engine**, click lines to select them (Shift+click for a range). Stage N Lines stages only those, and unstages on the Staged side.
- **Whole files** have Stage File, and the list has Stage All.

#### Several files at once (E)

Selecting several files (⌘ / Ctrl+click, Shift+click) stacks their diffs on the chosen side.

- **Up to `amonhen.diff.filesToOpenTogether`** are shown, 20 at first. Past it, the band says "N files (showing the first M)". Files with nothing on that side are left out.
- **Each file's header** sticks while its diff scrolls by, and folds it when clicked. Its ⋯ and right-click have Stage (Unstage when it's only staged) and Discard….
- **Lines** are selected across the whole stack, and Stage Lines and Discard Lines apply them file by file. J and K go on to the next file.
- **When the status changes**, the files stay stacked on the same side.

#### All Files (E)

Changes / All Files above the list switches to every file of the working tree, except the ignored ones. It starts on Changes each time.

- **The list** is a List, a Tree or by File Name, with changed folders open at first. Changed files have the list's marks (⚠ for a conflict), and folders with changes have ●. Deleted files and the old names of renamed files are struck through in red.
- **A changed file** shows its diff over the whole file, with line staging and the same Unstaged, Staged and All. It is All at first, and kept apart from the side of Changes.
- **An unchanged file** shows its contents with syntax colors, or as one picture. **A conflicted one** is resolved as in the list.
- **Back on Changes**, the diff of the file chosen there comes back.

#### Previews and images (E)

- **Markdown, SVG and Android VectorDrawable** files are previewed, here and in the diffs of commits, stashes, Reflog and Range Diff. Diff / Preview above the file switches to the text, and is remembered per kind.
  - A changed Markdown file is formatted, with its added, changed and removed blocks marked.
  - Changed SVG, VectorDrawable and diagrams are compared before and after.
- **A changed image** is compared as 2-Up, Swipe, Onion Skin or Difference, with zoom, between the two ends of the side in view. An SVG has Show as Text for its text diff. Images in a commit are compared without the engine too.

#### Discarding

↺ in the list, Discard File, Discard Hunk and Discard N Lines discard unstaged changes. Untracked files are deleted (Delete File…).

- **A whole file** is discarded after asking, and lines and hunks right away.
- **Undo** restores what was discarded.

#### Committing

- **Summary and Description**: either alone is enough.
- **Amend** fills in the message of the previous commit.
- **Recent…** inserts the message of a recent commit. ⌥↑ and ⌥↓ in the Summary do too.
- **Insert…** adds a Conventional Commits type, Co-authored-by or Signed-off-by.
- **`⌘Enter` / `Ctrl+Enter`** commits.
- **▾ next to Commit** has Commit and Push (`⌘⇧Enter`), Fixup Commit For… and Squash Commit For….

#### Conflicted files

- **Open in Merge Editor** opens the standard 3-way merge editor. **Take Current File** and **Take Incoming File** also work for a file deleted on one side.
- **Mark as Resolved** first saves unsaved changes to the file in an editor, the merge editor's Result too. It asks if markers remain.
- **A file with no markers left** shows ✓ with "no markers" or "rerere". git's rerere applied an earlier resolution, or another editor resolved it.
  - It leads with Mark as Resolved, and the Conflicts heading can mark all of them at once.
- **Taking a side asks first** when it would replace such a resolution, or the file has unsaved changes in an editor.
- **Forget Resolution** (E), on the right-click of a file rerere resolved, puts the conflict markers back. Undo takes the file back. Repository Settings > Operations has Forget All… for every remembered resolution.

### History

The commit list and graph are on the left, and the details of the selected commit on the right. The divider can be dragged, and its width is remembered. At the top, switch between Current Branch, All Branches and the ref selected in the nav.

**The list**

- **Select** by clicking, or with ↑ ↓ and PageUp / PageDown. The history is loaded 200 entries at a time as you scroll.
- **Signed commits** (E) have a mark, and the details show the signature with its explanation, signer and key.
  - Green is Verified. Yellow is a key whose trust isn't set, or a signer who isn't the committer. Red is a bad signature or a revoked key.
- **The HEAD button** (E), and Go to Parent and Go to Child on a commit's menu, move to those commits.

**The details**

- **What they show**: the full message, branches and tags, author and date, commit ID, parents (click to move there), children (E), the changed files, and each file's diff. A merge commit shows the diff against its first parent.
- **The first files open**, up to `amonhen.diff.filesToOpenTogether` (20 at first), except generated files and very large changes. The rest show their headers only. Diffs are loaded as they come into view.
- **The standard diff editor** opens with each file's Open, Open All, and double-click or Enter in the list.
- **Right-click a file** (E) for Restore This Version… and Restore Version Before This Commit….
  - The working tree's file becomes that version, or is deleted if the version has none. Restore and Stage puts it in the index too. Undo takes the working tree's file back.

#### Searching (E)

The search field takes the app's syntax. Matches are highlighted.

- **Words**, joined with AND, OR and parentheses
- **Fields**: `author:`, `committer:`, `subject:`, `message:`, `commit:`, `path:`, `contents:`, `after:`, `before:`
- **To move between matches**: Enter and Shift+Enter, ∧ ∨, or F3 in the list. **Matching Only** shows only the matching commits.
- **A `contents:` search** shows the matches found so far, and how far it has got. In a partial clone it first says how many file contents it will fetch. When they are too many, it asks you to narrow the search with `path:`, `after:` or `before:`.

#### Selecting several commits (E)

⌘-click (Ctrl-click on Windows and Linux), ⇧-click or ⇧+arrows.

- **Consecutive commits** show as one diff. **Two apart** show as A..B, with Reverse and from the merge-base too. **More** show each commit's changes, file by file.
- **Right-click** for Cherry-pick, Revert, Combine (consecutive ones), Merge into the current branch, Save as Patches, Compare as Two Versions and Copy Commit IDs.

#### Shallow and partial clones (E)

- **A shallow clone** is labelled Shallow. ⋯ marks the commits where it stops. The band at the end has Fetch All, and Fetch More… for 100, 1,000 or 10,000 commits, another count, or up to a date.
- **A partial clone** is labelled Partial. Clicking it fetches all the contents left out, after asking (git 2.36 and later).
- **In a partial clone**, diffs and All Files don't fetch missing contents by themselves. A band says how many files aren't here yet, and Fetch Contents gets just those.
- **The Command Palette** has the same commands.

#### Editing commits

Right-click a commit reachable from HEAD by first-parent. Edits run as a non-interactive rebase, and can be reverted with Undo. Working changes are stashed and restored automatically.

**With the engine**, Interactive Rebase from Here… opens History's edit mode.

- **For each commit**, choose Keep, Edit Message, Combine with Older, Combine with Older, Keep Its Message, Drop, or Stop to Change Files. Drag rows to reorder them.
- **Apply Changes** runs it all as one rebase.
- **It reaches past merges**, which are recreated as they were (git's `--rebase-merges`).
- **Edit Message…, Squash into Previous…, Fixup into Parent, Edit (Stop Here) and Drop…** open it with that change marked.

**Without the engine**, only the range up to just before the first merge commit can be edited, one change at a time.

**Each edit asks first**, as a rebase does. Apply Changes asks only when the main view can show the drawing. With the engine the question also says:

- which stacked branches move or stay. Those are the branches whose tip is among the rewritten commits. A second button moves or keeps them this time only
- which pushed branches will need Force Push
- which commits are expected to conflict

| Menu | Description |
| --- | --- |
| Interactive Rebase from Here… (E) | Open the edit mode from that commit to HEAD |
| Edit Message… | Rewrite the message. In the edit field, save with `⌘Enter` / `Ctrl+Enter` and cancel with `Esc` |
| Squash into Previous… | Combine into the parent commit. Edit the two messages joined together, then run it |
| Fixup into Parent | Combine into the parent commit, keeping the parent's message |
| Edit (Stop Here) | Stop at that commit. Fix and commit (amend), then Continue |
| Split… | Undo that commit, put its changes back in the Working Copy, and stop. Commit them in pieces, then Continue |
| Drop… | Remove it from the history |
| Move Up / Move Down | Move it one step to the newer / older side. You can also reorder by dragging rows |

#### On any commit

All but Checkout and Copy can be reverted with Undo.

- **New Branch** and **New Tag** create from that commit.
- **Revert** creates a commit that cancels it.
- **Cherry-pick** applies the commit to the current branch.
- **Reset Current Branch to Here…** (E) is Mixed, Soft or Hard, as `git reset` does. A hard reset first saves uncommitted changes as a stash.
- **Checkout (Detached)…** and **Copy Commit ID**

### Patches

- **Saving**: right-click a commit in History for Save as Patch… (that commit) or Save Patches from Here to HEAD… (the series up to HEAD). It is one file per commit (`git format-patch`) or one mbox, each with or without a cover letter, and then the version (`-v`).
- **Applying**: Apply Patch… is in the Command Palette, and on a .patch, .diff, .mbox or .eml file in the Explorer. It shows what the patches change and whether they apply.
  - Mail patches become commits (`git am`). A diff goes to the working tree (`git apply`). Both can be undone.
- **When a patch doesn't apply**, the nav shows "Applying patches (1/3)" with Retry with 3-Way Merge, Continue, Skip and Abort.

### Stopped merge / rebase

When stopped by a conflict or by Edit / Split, a row like "Rebase in progress (2/5)" appears in the nav. The main view switches to Working Copy, with the first conflicted file selected and opened in the merge editor.

- **Continue**, after resolving and staging
- **Skip**, in a rebase, a cherry-pick or patches, skips the current commit or patch
- **Abort** returns to the state before it started

### Undo

Undo in the nav reverts the last operation. It covers:

- commits (including amend), and editing commits in the History
- Merge, Rebase, fast-forward, Pull, Cherry-pick, Revert, and applying patches
- creating and deleting branches and tags, and renaming a branch
- Reset, restoring files, and Forget Resolution (E)
- discarding changes, and dropping stashes

How it behaves:

- **A commit**: its changes go back to being staged.
- **A Merge or Rebase**: the branch and the checked-out branch return to their state before the operation, keeping your working changes.
- **If a branch has moved after the operation**, Undo is not done, so as not to break anything. Discarding changes is likewise not undone if the files were modified after it.
- **An operation stopped by Edit, Split or a patch** becomes undoable once it finishes with Continue.
- **The record** is kept in `.git/amonhen/undo.json`, so you can still undo after restarting VSCode.

### Current limitations

- Without the engine, only the range from HEAD up to the first merge commit can be edited in the History.
- Push cannot be undone.
- Without the engine, diffs have no syntax highlighting.
- External changes take about 1 second to show up (because it waits for notifications from the built-in Git extension).

## Engine and settings

By default the extension runs History, diffs and operations through the Amon Hen engine, the same one as the app and the CLI, via the shared daemon.

- **It is bundled** in the `.vsix`, for macOS arm64, Linux x86_64 / aarch64 and Windows x86_64 / aarch64. Nothing needs to be set up.
- **On first use** it is placed in `~/.local/share/amonhen` (Windows: `%LOCALAPPDATA%\amonhen`).
- **It is shared**: the app, the CLI and the extension use the same daemon, History, search index and Undo log.
- **On a Remote-SSH host**, the engine for that host is used there.
- **Without an engine** for the host's OS and CPU, or with `amonhen.daemon.enabled` off, the extension runs on its own git execution layer. The features marked (E) are not available, and only the Undo record is shared with the app and the CLI.

**Which git runs**: the one chosen for the machine in Amon Hen's settings (`~/.config/amonhen/settings.json`, set in the app's Settings > Git > Programs). VSCode's `git.path` is used only when none is chosen. If the chosen git isn't there, commands that run git stop with an error.

| Setting | Default | Description |
| --- | --- | --- |
| `amonhen.daemon.enabled` | `true` | Use the engine's shared daemon. Off: the git execution layer only |
| `amonhen.daemon.path` | `""` | An engine (`amonhen`) to use instead of the bundled one |
| `amonhen.writeCommitGraph` | `false` | Write the commit-graph when a repository is opened and after fetch and pull (not where `git maintenance` looks after it) |
| `amonhen.fsmonitor` | `true` | Speed up status with git's fsmonitor (macOS and Windows: `git fsmonitor--daemon`; Linux and the BSDs: Watchman through the engine, with git 2.26 or newer) |
| `amonhen.diagrams.colors` | `"mermaid"` | The colors of Markdown diagrams: Mermaid's theme for the appearance, a named Mermaid theme, the syntax colors, the Obsidian style, or an imported Mermaid theme (as in the app) |
| `amonhen.diagrams.mermaidTheme` | `""` | The mermaid-cli config file used when the colors are the imported Mermaid theme |
| `amonhen.diagrams.timeZone` | `""` | The time zone of gantt dates: empty for the window's, `UTC` or an IANA name such as `Asia/Tokyo` |
| `amonhen.math.formulaSize` | `1.21` | The size of math against the text (100–150%; 121% is KaTeX's) |
| `amonhen.math.timeLimit` | `2` | Seconds one Markdown file's formulas may take to draw (0: no limit); later ones show their TeX |

## Install / update

Download the `.vsix` from [Releases](https://github.com/fukusaka/amonhen/releases), install it, and reload the window.

- **Stable**: `amonhen-<version>.vsix` in `vscode-v<version>`
- **Latest main**: `amonhen-vscode-<version>.vsix` in `snapshot`

```sh
code --install-extension amonhen-<version>.vsix
```

For a Remote-SSH host, run it in the integrated terminal of the connected window.

The root `scripts/install-vscode.sh [stable|snapshot]` finds the latest one, downloads it and installs it in one step. It needs only `curl`. Without a clone:

```sh
curl -fsSL https://raw.githubusercontent.com/fukusaka/amonhen/main/scripts/install-vscode.sh | sh -s -- stable
```
