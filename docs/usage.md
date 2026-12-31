# Usage

[日本語](ja/usage.md)

How to use the app on macOS, repositories on SSH hosts, the shared daemon and the command line. The GTK4 and Windows apps work much the same; [frontends.md](frontends.md) lists what each has.

To install, see [install.md](install.md). For the VSCode extension, see [apps/vscode](../apps/vscode).

- **The app**: [Repositories](#repositories), [Sidebar and toolbar](#sidebar-and-toolbar), [Working Copy](#working-copy), [Resolving conflicts](#resolving-conflicts), [History](#history), [Searching History](#searching-history), [Changing commits](#changing-commits), [Commit details and changed files](#commit-details-and-changed-files), [Blame and File History](#blame-and-file-history)
- **Previews**: [Images and SVG](#images-and-svg), [Markdown](#markdown), [Diagrams](#diagrams), [Math](#math)
- **More operations**: [Range Diff](#range-diff), [Patches](#patches), [Archives and bundles](#archives-and-bundles), [Submodules and subtrees](#submodules-and-subtrees), [Large repositories](#large-repositories), [Pull requests](#pull-requests), [AI](#ai)
- **Machines and git**: [Repositories on SSH hosts](#repositories-on-ssh-hosts), [iPhone and iPad](#iphone-and-ipad), [Which git runs](#which-git-runs), [Programs a repository sets](#programs-a-repository-sets), [Shared daemon](#shared-daemon)
- **In a terminal**: [CLI](#cli), [Terminal (TUI)](#terminal-tui)

## Repositories

The repository page appears on launch. Window > Repositories (⇧⌘R) and File > Open… (⌘O) show it too.

- **The list**: All, Favorites, Places and your groups are on the left. The repositories are on the right, with columns to sort by: Name, Branch, Status, Last Commit and Opened.
- **Add one**: Add (+), or a right-click on the Places heading, has Add Local Repository… and Add SSH Connection….
- **Take one off**: Remove from List. The folder is left untouched.
- **Find one by name**: File > Quick Open… (⇧⌘O).

Repositories that were open when you quit are reopened on the next launch. Closing the last window leaves the app running; click its Dock icon to bring back the list.

## Sidebar and toolbar

The sidebar has Working Copy and History, then branches (in folders), remotes, tags, stashes and submodules. A branch shows how far it is ahead of or behind its upstream (↑↓), or that the upstream is gone.

- **Select a branch** to show only its history in History. A local branch brings its upstream along, so commits on either side of ↑↓ show, also after a fetch.
- **Right-click** for checkout, merge, rebase, create, rename, delete, and the operations on stashes and submodules.
- **Sync a branch that isn't checked out** with its upstream from the same menu: Fast-Forward when it is only behind, Push when it is only ahead, Publish when it has no upstream.
- **Drop a branch onto another** to merge or rebase. Nothing is checked out if a fast-forward is enough. Drop it onto a remote to push.

The toolbar has Fetch, Pull, Push, Stash and Undo. Undo takes back rewritten history, discarded changes, dropped stashes and the like. Its record is shared with the CLI and the VSCode extension.

## Working Copy

Files are shown as a List of paths, a Tree of folders, or by File Name; switch above the list.

- **Changes / All Files**: All Files lists the whole working tree, with changed files marked. For a changed file, Unstaged, Staged and All above the diff choose which changes to show.
- **Stage files**: Space or Enter stages and unstages.
- **Stage lines**: click lines in the diff to select them, then Stage Lines or Discard Lines. A hunk header selects the whole hunk, Shift a range, and ⌘ adds to the selection.
- **Commit**: write a Summary and Description, then ⌘↩.
- **Ignore whitespace**: the ␣ button above the diff, which turns the accent color while it is on. Staged and unstaged changes are then shown separately, and lines can't be staged or discarded.
- **Copy and search**: drag to select text and press ⌘C, or ⌘F to search. This works in every diff.
- **Previews**: changed Markdown, SVG and Android VectorDrawable files are [previewed](#previews) instead of shown as text.

## Resolving conflicts

Selecting a conflicted file opens the merge editor with three columns. The result is in the middle, and each side is named after its branch or commit.

- **Take a side**: press the round button on the band between the columns, or drag the side into Result. A dashed box marks a conflict not resolved yet.
- **Take both**: press both buttons. The order you press them is their order in Result; drag to change it.
- **Take a side out**: press its button again.
- **Edit Result** directly, as any text.
- **✨ Magic Merge** resolves what can be decided mechanically.
- **… menu**: Resolve with AI, Explain with AI, and the base when there is one.
- **Finish**: Save & Mark Resolved.

For the whole file, the bar above has Take Current File, Take Incoming File and Mark Resolved. The view options at the right of the editor's bar hold Wrap Long Lines.

The GTK4 and Windows apps still have the earlier editor, which resolves each conflict with buttons: Accept Current, Accept Incoming, Accept Both, and Accept Base when there is a base.

## History

History lists commits with a graph. Each row has the subject with its branch and tag labels, then the author, date and ID below. View > One Line per Commit makes each row a single line.

- **What is shown**: switch at the top between All Branches, Current Branch and a chosen ref.
- **Fold a merge**: right-click it, or press ←. Its commits hide behind a "+N" badge; click the badge or press → to show them again. The display menu folds or shows every merge. Folds are kept per repository.
- **Right-click a commit** to copy its ID and names, cherry-pick, revert, save it as a patch, or create a branch or tag there.

People are shown by the names and emails in the repository's mailmap (`.mailmap`, `mailmap.file`), as `git log` does. The details also show the recorded name and email when they differ.

- To turn this off, use git's `log.mailmap`: Repository Settings > Author and Signing, or Settings > Git for all repositories. The mailmap file is set there too. The names change at once, without rebuilding History.
- Blame always uses the mailmap, as git does.

## Searching History

⌘F searches commits. Enter or ⌘G goes to the next match, ⇧Enter or ⇧⌘G to the previous one. You can also show only the matching commits.

Words are searched in the subject, author and ID. A space means AND, `or` means OR, and parentheses group: `path:fs/ (author:linus or author:greg)`.

- `subject:` searches the subject.
- `message:` searches the whole message, with the body and trailers.
- `author:` and `committer:` match the name or email, and the name the mailmap gives.
- `commit:` matches the start of the ID.
- `path:` finds commits that changed a path.
- `contents:"..."` finds commits whose diff has a line with that text. With `path:` it looks only in that path.
- `after:` and `before:` take a date or a phrase such as `after:"1 year ago"`.

## Changing commits

Commits on HEAD's first-parent line can be edited on History. Other commits don't have these items in their menu.

- **Start from the menu**: Edit Message…, Squash into Previous… and Drop… start editing with that change marked. Interactive Rebase from Here… starts from that commit.
- **Start by dragging a commit**: between rows to reorder, onto another commit to squash it into that one, or out of the window to drop it. Rows it can't be dropped among are dimmed.

While editing, each row in the range has a mark at its right end:

- **Choose what happens to a commit**: click the mark, or press p (pick), r (reword), s (squash), f (fixup), d (drop) or e (edit).
- **Reorder**: drag rows. Dropping a commit on another, or outside the window, only changes its mark now.
- **Take in older commits**: drag the line under the range.
- **Run it**: Apply Changes does everything as one rebase. Merges are recreated as they were.

Split… stops at a commit so you can commit its changes in parts.

## Commit details and changed files

On the right, the commit's details stay at the top. The changed files are below as one diff, all folded at first. Click a file's header to open it in place.

- **A file's header** shows its kind in color (A, D, M, R), its path (a rename as `src/{old.rs → new.rs}`) and its line counts.
- **A hunk's header** names the enclosing function, as `git diff` does (`diff.<driver>.xfuncname` for the file's `diff=` attribute). The mark at its left shows 20 more lines around it.
- **⋯ on a file's header**, or a right-click: Show Whole File, Open File at This Commit, Blame, File History, restore, and copy the path.
- **In the message**, `#123` and commit IDs are links, also in trailers. A merge notes that its changes are shown against its first parent.
- A commit with more than 200 files reads each file's diff when you open it.

### The bar above the files

The bar shows the number of files and the line totals, and has:

- **Changes / All Files**: All Files shows the whole tree at the commit, with changed files marked and deleted ones struck through. In a file, added lines are green, changed lines blue, and a mark shows where lines were deleted.
- **List or tree**, whose folders fold.
- **Expand or fold** every folder or every diff. Expand All Diffs leaves very large changes and generated files folded, such as lockfiles and `linguist-generated` files.
- **↩︎** wraps long lines in every diff (also View > Wrap Long Lines, ⌥Z; GTK4: Alt+Z).
- **␣** chooses the whitespace to ignore: at line ends, changes in its amount, or all of it, as `git diff --ignore-space-at-eol`, `-b` and `-w` do. It is not remembered.

### View options

- **Details Shown**: Compact, Standard or Full.
- **Fit Height Automatically**: dragging the divider below the details keeps that height for every commit, until you choose this again.
- **Show Only Commit Details**: also the button at the top right of the details on macOS. Press it again to go back.
- **Wrap Long Lines**, and the AI items.

### Restoring a file

To bring a file back as it was, right-click it among a commit's changed files in History or Reflog. Choose Restore This Version… or Restore Version Before This Commit…. A commit in File History has Restore This Version… too.

- The file in the working tree is replaced (`git restore --source`), and the sheet can stage it too. Undo brings back the file as it was.
- A file that version lacks is deleted. Going back before a rename brings back the old name.
- In the CLI: `amonhen restore --source <rev> [--staged] <path>…`.

## Blame and File History

Right-click a file in Working Copy, or a changed file in History. Both follow renames, and open in a tab next to the repository's.

- **Double-click** a line or commit to select it in History.
- **The toolbar** is the same as the repository's. Its buttons switch back to the repository's tab and act there.
- **Opening the same one again** replaces its tab with a fresh one.

File History shows the newest 100 commits at once and adds the rest as they are read.

- After a rename, a heading with the name the file had then sits above each name's commits.
- Merge commits are left out unless Show Merge Commits is on, in the list's context menu or Settings > Appearance > File History.
- Right-click a commit for Show in History (Return), Blame at that commit, and copying the ID (⌘C) or path.

To move a tab:

- Drag it out for a window of its own.
- Put it back with Window > Move Tab to Window ▸, which moves the front tab into the window you choose. The repository's window is listed first.
- Or drag it onto another window's tab bar. View > Show Tab Bar (⇧⌘T) shows the bar of a window with only one tab.

## Previews

Working Copy and History preview the files below. Diff / Preview in the bar above the diff switches back to the text, and is remembered per kind of file. Nothing is fetched from outside.

- **What changed in Markdown** is marked by block: added (green), changed (blue), removed (red, struck through). Click a changed diagram to compare it before and after.
- **Changed pictures** are compared side by side with their sizes, or by swipe, onion skin or differing pixels. SVG and VectorDrawable are compared the same way.
- **Other binary files** open in Quick Look (GTK4: GNOME's previewer, or the default app).

### Images and SVG

Any format macOS reads counts as an image (GTK4: gdk-pixbuf). Zoom with the buttons, a pinch or ⌘-scroll. The button beside the zoom switches the checkerboard behind transparent pictures between light and dark. It is chosen for each file: light pictures, such as white icons, start on dark.

**SVG** shows as a Picture, as Text, or as Mobile. Mobile lists the features that break on Android VectorDrawable, iOS (CoreSVG), flutter_svg and react-native-svg, and shows the original beside how each draws it. Android Studio's and flutter_svg's own conversions are built in; iOS and React Native are approximations.

**Android VectorDrawable** shows as a Picture or as Text. It is any `.xml` file whose root is `<vector>` or `<animated-vector>`, in any folder.

- `@color/…` is looked up in the nearest `res` folder's `values*/` and `color*/` files at the same commit. In the dark appearance `values-night*/` comes first, as on Android.
- Theme attributes (`?attr/…`) and colors not found are drawn in the text color, with a note under the picture.
- An animated vector shows its still picture, found in `drawable*/` the same way.

### Markdown

Markdown shows formatted (Preview) or as Text. The app lays it out itself, as GitHub does:

- **GitHub's syntax**: tables, task lists, footnotes, alerts, and code with syntax colors.
- **HTML that GitHub renders**
  - Layout: `align`, tables spanning cells, and `<details>` that open and close.
  - Images: sizes in pixels or percent, and `<picture>` choosing by appearance.
  - Text: `<kbd>`, `<sub>`, `<sup>`, `<ins>` and `<del>`.
  - Comments are hidden. Styles, scripts and forms are left out.
- **Images** from the same commit.
- **Links**: URLs (in Markdown text, not in HTML), #123, @user and commit IDs.
- **Table of contents** (macOS): point at the strip at the top right to list the headings. Pin keeps the list open.
- **Search**: ⌘F (GTK4: Ctrl+F) finds text, also in key caps and table cells, but not in pictures or closed `<details>`.

### Diagrams

**Mermaid** diagrams are drawn by a port of pele, which knows 34 kinds. Others, such as ZenUML, stay code.

- **Colors**: Settings > Theme > Diagrams > Colors. The default is Mermaid's default or dark theme, by appearance. You can also pick a named theme, the syntax colors, the Obsidian style, or a theme imported from a mermaid-cli config file.
- A diagram's own `%%{init}%%` or front matter `theme` / `themeVariables` comes first.
- Gantt dates use the system time zone, or the one in Diagrams > Time zone.

**Graphviz DOT** diagrams are drawn from ` ```dot `, ` ```graphviz ` and ` ```gv ` fences. A fence named after an engine, such as ` ```neato `, stays code, as on GitHub. The layouts are the app's own, so the picture differs from Graphviz's.

- **Engines**, chosen by `layout`:
  - dot: layers
  - neato: stress majorization, with `pos` / `pin`, `len`, `overlap` and `sep`
  - fdp and sfdp: forces; fdp lays out clusters as boxes
  - twopi: rings
  - circo: circles
  - osage: packed clusters
  - patchwork: a treemap
- **Also drawn**: HTML-like tables (with gradient fills), `splines=ortho`, `samehead` / `sametail` and ColorBrewer schemes. Colors the diagram doesn't set follow the Colors setting above.
- **Images**, from a node's `image` or a table's `<IMG>`, come only from the same commit, by a path relative to the Markdown file's folder.
- **Drawn approximately, with a note under the picture**:
  - images that can't be read, and unknown shapes, color schemes and engines
  - some layout options, such as `overlap=compress` and `mode=hier`
  - large graphs whose layout or lines are cut short at the work limit, or whose longest lines are drawn straight

### Math

Math is written as on GitHub: ` ```math ` fences, `$$…$$` blocks, and inline `$…$` and `` $`…`$ ``. It is drawn by RaTeX, a port of KaTeX, in the text color; `\color` is kept.

- **What counts as math**: a `$` opens it only at the start, after a space or after `(`. The closing `$` can't be followed by a letter, digit or `_`. So `$5 and $6`, `$5/$10` and `a$x$b` stay text. Italics, links and footnotes hold no math.
- **Settings > Theme > Math** sets the formula size, and how long one file's formulas may take to draw (2 seconds by default). After that, formulas show their TeX.
- A formula that can't be drawn shows its source and why.

## Range Diff

Range Diff compares a branch with its version before the last rebase, History edit or amend, as `git range-diff` does. Right-click a local branch and choose Compare with Previous Version, or use the Repository menu.

- `=` same, `!` changed (with the diff of the two patches), `<` dropped, `>` added.
- Two commits selected in History, or a Reflog row, can be compared too.

## Patches

- **Save**: right-click a commit in History for Save as Patch…. Select several for a series.
- **Apply**: Repository > Apply Patch…, or drop .patch, .diff, .mbox or .eml files on the window. A sheet shows what they change and whether they apply.
  - Mail patches become commits (`git am`).
  - A diff changes the working tree (`git apply`).
- **When a patch doesn't apply**, `git am` stops and the bar under the toolbar says why, with Retry with 3-Way Merge, Continue, Skip and Abort.

Undo takes back both. In the CLI: `amonhen format-patch`, `amonhen am` and `amonhen apply`.

## Archives and bundles

An **archive** is one commit's files as a zip, tar.gz or tar file (`git archive`). `.gitattributes` decides what is left out.

- Use Commit > Export Archive…, or right-click a commit in History or a branch or tag in the sidebar. It can hold only one folder.
- In the CLI: `amonhen archive`.

A **bundle** is one file with commits that git can clone or fetch from (`git bundle`).

- **Save**: Repository > Save Repository as Bundle…, or Save as Bundle… on branches or tags in the sidebar. Save all history, or only what comes after a commit the receiver has.
- **Clone**: put the file in the Clone sheet's URL, or use Choose Bundle….
- **Fetch**: Repository > Fetch from Bundle… puts its branches under a name of their own, like a remote's.
- In the CLI: `amonhen bundle create`, `amonhen clone` and `amonhen bundle fetch`.

## Submodules and subtrees

The sidebar marks a **submodule** that is not checked out, is at another commit than the one recorded, or has changes inside. Its menu has:

- **Update**: checks out the recorded commit, as git does.
- **Update with Options…**: also the submodules inside it, or the latest commit of the branch it follows.
- **Edit URL…** and **Branch to Follow…**
- **Remove…**: the repository data in `.git/modules` is kept unless you choose to delete it.
- Open it in a separate window.

Add Submodule… and Update Submodules… are in the Submodules group and the Repository menu. The Clone sheet can check out submodules too. In the CLI: `amonhen submodule` and `amonhen clone --recurse-submodules`.

A **subtree** brings another repository's branch into a folder. It needs `git subtree` on this machine. Start with Add Subtree… in the Repository menu. The sidebar's Subtrees group then has Pull…, Push… and Split…, starting from the repository, branch and squash used last. In the CLI: `amonhen subtree`.

## Large repositories

When cloning, Download chooses how much to get:

- **Everything**
- **File contents when needed**: a partial clone (`--filter=blob:none`)
- **Recent history only**: a shallow clone of 1, 100, 1,000, 10,000 or any number of commits

Check out only some folders makes a sparse checkout.

Later, Repository Settings > Fetching and Folders shows what the repository has and changes it: fetch more history or all file contents, choose the folders, and turn git maintenance on or off. A shallow clone's History ends with a band that fetches older commits. History and Working Copy in the sidebar carry a mark for such a repository.

In a partial clone, a diff whose contents aren't on this machine yet shows a band with a button that fetches them.

## Pull requests

Create Pull Request… is in the Repository menu and on a local branch's right-click menu. It uses GitHub's `gh`.

On macOS the sheet lists the commits, starts the title and body from them and the repository's template, and previews the Markdown. What you type is kept as a draft.

## AI

Choose the AI in Settings > AI: Apple Intelligence, Claude Code or Codex. Without one, the AI buttons don't appear. Before Claude Code or Codex is first used in a repository, the app asks.

- **Commit message**: ✨ next to Commit writes one from the staged changes, straight into the fields.
- **Explain** a hunk, a commit or a conflict, and **resolve** a conflict.
- **Translate** a commit message: Translate at the end of its subject, or ⌃⌘T. Apple Translation can do this without an AI.
- **Ask** (macOS): View > Show AI (⌥⌘0) opens a conversation beside the main view.

Prompts can be edited per purpose in Settings > AI.

## Repositories on SSH hosts

Use Add SSH Connection… on the repository page and enter the host and path, or run `AmonHen ssh://[user@]host[:port]/path/to/repo`. A path from home is `/~/src/repo`. You must be able to connect without a password, using a key or ssh-agent.

### The engine on the host

On the host, `amonhen --stdio` does the git processing and nothing else. It is looked for in this order:

1. The same build, on the host's `PATH` or placed there earlier.
2. The newest one there that has what this version needs.
3. The bundled engine, sent to `~/.local/share/amonhen/engine/<content hash>/` and verified. It covers Linux x86_64 and aarch64, macOS arm64, and Windows x86_64 and arm64.

`AMONHEN_PUSH=0` turns off sending, and `AMONHEN_REMOTE_ENGINE` says where the engine is.

### An SSH host's settings

They are in Settings > Git. The list on the left has Local, the hosts in Places and any you add with +. Settings… on a host in Places opens it too, as does the git line under a repository's Settings list. A host has these settings:

- **Connection**: its state and Check Connection.
- **Engine**: the one in use, which one to run, and whether to send one when none fits.
- **Signatures**: verified with this Mac's keys or the host's.
- **Folders to scan**: the same list as in Places.
- **The pages of Settings > Git**, for every repository on that host. They read and write the host's `--global`.
- **Programs**: [the git that runs there](#which-git-runs).
- **Environment Variables**: the engine's environment. It can start with the environment of the host's login shell.

Settings… on This Mac opens Local there.

### Windows hosts

A host running Windows and its OpenSSH server works too, whatever its default shell is (cmd.exe, PowerShell or pwsh).

- The path is `ssh://host/C:/src/repo` on a drive, or `/~/src/repo` from home.
- The engine is sent by scp to `%LOCALAPPDATA%\amonhen\engine\<content hash>\` and started by the default shell.
- Windows PowerShell, which every Windows 10 and 11 has, reads what is on the host.
- The login shell switch in Environment Variables doesn't apply.

## iPhone and iPad

File > Pair iPhone or iPad… shows a QR code that lets Amon Hen on an iPhone or iPad open this Mac's repositories over SSH. Remote Login must be on. The window shows the lines to add to `~/.ssh/authorized_keys`; you add them yourself.

A device opens only the repositories you allow, in Settings > Git > Local > iPhone & iPad or with `amonhen devices`. See [ios.md](ios.md) for what a device can do.

## Which git runs

Amon Hen runs the git chosen in Settings > Git > Programs. The choice belongs to the machine and is kept there, in `~/.config/amonhen/settings.json`:

```json
{"git": "/opt/homebrew/bin/git"}
```

The folder is `$XDG_CONFIG_HOME/amonhen/` when that is set, and `%APPDATA%\amonhen\` on Windows.

- **Who follows it**: the app, the CLI, the shared daemon and the VSCode extension on that machine.
- **On an SSH host**, the file on that host counts. The host's Programs page in Settings > Git writes it.
- **Without a choice**, the first `git` on the PATH runs. The VSCode extension tries VSCode's `git.path` before that.
- **`AMONHEN_GIT`** in the environment overrides the file for that process.
- **If the chosen git isn't there**, operations stop with an error saying so. Another git is never run instead.

## Programs a repository sets

A repository's hooks and its own `.git/config` can make git run programs. A clone doesn't bring them, but a repository received whole does, such as an unpacked archive. The macOS app and the CLI hold them until you allow them.

- You can look at the repository meanwhile. Committing, other writes and the network ask first in the app, and stop with an error in the CLI.
- **In the app**: Review… on the band under the toolbar lists the programs and lets you allow them. The switch in Repository Settings > Hooks · LFS takes that back.
- **In the CLI**: `amonhen programs` lists them; `amonhen programs allow` and `amonhen programs revoke` change the choice. Scripts that commit in a repository with hooks need `allow` once.
- While they are held, a file with a filter can look changed when it isn't.

## Shared daemon

The shared daemon lets the app, the CLI and the VSCode extension share History, the search index and SSH connections. To open repositories through it:

- **All of them**: Settings > Performance > Open repositories through the shared daemon (SSH hosts too).
- **One of them**: Open Through the Shared daemon in the repository page's context menu.
- **By location**: `daemon:/path` or `daemon:ssh://host/path`.

Check its state in the Daemon tab of Window > Activity, or with `amonhen daemon status`.

## CLI

`amonhen --help` lists all commands. The main ones:

```sh
amonhen .                      # open in the app
amonhen log -n 20 fix          # history with a graph (search syntax works too; --json adds recordedAuthor where the mailmap changed it)
amonhen status / diff / show   # Working Copy and commit contents (--json for the form FEs read)
amonhen stage --rows 3,5-9 f   # stage diff lines (see the numbers with amonhen diff --combined --rows)
amonhen diff -w HEAD           # ignore whitespace as git diff does (-w, -b, --ignore-space-at-eol; diff and show)
amonhen undo [--list]          # undo operations (record shared with the app and the VSCode extension)
amonhen range-diff --previous  # compare the branch with its version before the last rebase or amend (git range-diff)
amonhen log -C ssh://host/path # SSH host (the shared daemon keeps the SSH connection alive)
                               # asks before sending the engine to the host (--send-engine: without asking)
amonhen daemon status          # state of the shared daemon
```

## Terminal (TUI)

`amonhen tui [<path> | ssh://host/path | daemon:<path>]` shows the repository inside the terminal, for an SSH session or a pane beside an editor. It is in its first stages; [tui.md](tui.md) says what is built and what is not.

`?` lists the keys of the focused pane, and `:` lists the commands by name.

**Panes**

- `1` Changes, `2` History, `3` Reflog. The commit's details or the file's diff are beside them, or open on Enter.
- `0` shows the sidebar. From 100 columns it is always there.
- Tab goes round the panes, Esc goes back, and `q` quits.

**History**

- `j` `k` and the usual keys move. `/` searches with [the same syntax](#searching-history); `n` `N` go to the next and previous match.
- On the selected commit: `c` checks out, `y` cherry-picks, `v` reverts, `R` resets to it.
- To change it: `e` edits its message, `F` fixes it up into its parent, `X` drops it.
- `|` splits it: its changes go back to the working tree to commit in parts, then Continue.

**Working Copy**

- Space stages or unstages a file, or a line in the diff (the whole hunk on its header). `v` starts a range of lines. `d` discards after asking.
- `c` writes the message (`Ctrl-e` there opens git's editor). `Ctrl-s` commits, `Ctrl-p` commits and then pushes, `a` amends.
- `B` opens the file's Blame, and `L` its File History.
- On a conflicted file, `o` `t` take the current or incoming side. In its diff, `o` `t` `b` resolve one conflict.

**Sidebar**

- On a ref: Enter selects its commit, `c` checks it out, `m` merges it, `r` rebases onto it, `n` renames a branch, `D` deletes a branch or tag.
- On a stash: `a` applies, `o` pops, `x` drops.

**Anywhere**

- `f` fetch, `p` pull, `P` push, `b` new branch, `s` stash, `S` pop, `u` undo.
- `T` makes a tag at the selected commit or ref.
- While a merge or rebase is stopped: `C` continues, `K` skips, `A` aborts.
- `Ctrl-z` suspends.

**Mouse and passwords**

- The TUI captures the mouse. `M` turns that off and on, so the terminal can select text. To start without it, put `{"tui": {"mouse": false}}` in the machine's `settings.json`.
- Passwords and passphrases that git or ssh ask for are asked on the bottom line (Unix).
