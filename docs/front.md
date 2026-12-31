# Front API (`amonhen-front`)

[日本語](ja/front.md)

The contract that exposes every function of the core in a language-independent form. The VSCode extension (TypeScript) and the CLI use it.

- **The core runs in the local shared daemon** (`amonhen --serve`), and FEs do not hold one. The daemon opens repositories on SSH hosts too, and to FEs they look the same as local ones.
- **The CLI** can also open local repositories with an in-process core (`amonhen_front::InProcess`), passing the same commands.
- **The macOS app** doesn't use this API. It has an in-process core through the C ABI (`crates/ffi-c`), the fastest path, with no copies.

## Connecting

### 1. Find the socket and connect

It is a Unix domain socket. On Windows it is a named pipe, `\\.\pipe\amonhen-<hash of the user's SID>`, which Node can connect to with `net.connect`.

- **Ask the engine for the location each time**, instead of building the path: `amonhen --socket` prints it. When opening a repository, use `amonhen --socket --take-over`, which also asks a daemon of an older version to retire.
- **If it cannot connect**, launch `amonhen --serve <socket>` detached from the parent, and wait until it can. Ask for the location again now and then: on Windows the daemon may have to wait at another pipe.
- **Where it is**: `$TMPDIR/amonhend.sock` on macOS, and in `$XDG_RUNTIME_DIR` or `/tmp/amonhen-<uid>` elsewhere. `AMONHEN_DAEMON_DIR` changes it. A development build, or one that can't use the running daemon, gets a name that ends in its build fingerprint.

### 2. Send the location to open

Send a length (u32, LE) and a UTF-8 string: `"\u0001" + location`, optionally followed by `"\u0000"` and the front-end's environment, as `NAME=value` pairs separated by `"\u0000"`. The location is the absolute path of a local repository, or `ssh://host/path`.

The daemon runs git and ssh for this connection with that environment instead of its own, opening an `ssh://` location included (`amonhen_model::process::ClientEnv`).

- **It takes** what git and ssh always use, and the names listed in `AMONHEN_PASS_ENV` (`NAME1,NAME2`):
  - `PATH`, `SSH_AUTH_SOCK`, `SSH_AGENT_PID`, `XDG_CONFIG_HOME`, `XDG_DATA_HOME`, `GIT_*`
  - `AMONHEN_ASKPASS`, `AMONHEN_GIT`, `AMONHEN_FALLBACK_GIT`, `AMONHEN_PASS_ENV`
- **It never takes** those that point to a repository (such as `GIT_DIR`), `GIT_ASKPASS`, or other `AMONHEN_*`. It ignores the rest. `AMONHEN_HOST_OPTIONS` (JSON) is read apart: it is the engine chosen for each SSH host, not part of the environment.
- **When the environment changes**, it can be sent again over the same connection, from the next request on. A front-end on this API uses `environment` (the VSCode extension does when `git.path` changes), and the app `Request::Environment`.

### 3. Say hello

After that, communicate in frames. Make the first request `{"op":"hello","language":"ja"}`. If the repository cannot be opened, its reply is a failure with the reason.

`language` is the front-end's display language (`en`, `ja`, `ja-JP` …). The daemon writes this connection's error messages in it, or in English when it has no translation or `language` is left out.

## Frames

| Bytes | Contents |
|---|---|
| 0..4 | Length (u32, LE): from the kind to the end of the payload (9 + payload length) |
| 4 | Kind: 1 request, 2 success, 3 failure, 4 notification, 5 cancel (the top bit marks compression; not used by this API) |
| 5..13 | Number (u64, LE). A reply has the same number as its request. 0 for notifications |
| 13.. | Payload |

- Request payload: the command JSON (UTF-8).
- Success payload: JSON length (u32, LE), JSON, padding to an 8-byte boundary, records (below).
- Failure payload: the reason text (UTF-8).
- Notification payload: `{"changes": <bits>}`. 1 refs, 2 index, 4 working tree, 8 config.
- Cancel: send the number of a running request (such as a search). That request ends in failure.

Requests may be pipelined. Replies come back in the order they finish.

## Records

The success JSON's `data` holds `[start, length]` (in bytes, from the start of the records) for each section. Sections start on an 8-byte boundary. All numbers are LE. In TS, slice a section out of the payload into an `ArrayBuffer` (use `slice` to make it start at 0) and read it with typed arrays.

| Type | Size | Layout |
|---|---|---|
| Node `Node` | 12 | row u32, lane u16, color u16, flags u16 (1 merge, 2 HEAD, 4 stash, 8 uncommitted, 16 not laid out yet, so don't draw it), unused u16 |
| Edge `Edge` | 24 | rowStart u32, rowEnd u32, laneStart u16, laneEnd u16, color u16, kind u16 (1 first-parent, 2 start of a merge), child u32, parent u32 |
| ID | 20 | SHA-1 bytes |
| Diff line | 16 | kind u8 (0 context, 1 added, 2 removed, 3 hunk, 4 ours, 5 theirs, 6 base, 7 marker, 8 file header), flags u8 (1 staged; on a file header, 2 folded, 4 binary, 8 not read yet, 16 contents missing), unused u16, old u32, new u32, start in `text` u32 |

## Commands

History and diffs are held by number (`history`, `diff`). Even if History is refreshed while an FE is scrolling, the same number returns the same rows. Up to 16 of the newest are kept per FE. Older ones become "no longer available", and are read again.

`?` marks an argument that can be left out. The commands with more to say have a heading below.

### Session

| Command | Arguments | Reply (JSON) |
|---|---|---|
| `hello` | language, asksPrograms? | version, features, workdir, gitDir |
| `environment` | env (the front-end's environment, as at opening) | |
| `activity` | | records, remote (below) |
| `connection` | | sent, received, closed, engine: the SSH host connection, and the engine used there and how it was set up (null if local) |
| `setSignatureCheck` | local (true: check an SSH host's commit signatures with this machine's keys; false: with the host's git and keys) | remote (whether it applies: a local repository is always checked locally) |
| `run` | command: one of `crates/core/src/command.rs`, such as checkout, merge, rebase, fetch, push, stash, undo, blame and settings | that command's reply (ok, error and others) |

- **`hello`'s asksPrograms** says that the front-end can ask before a repository's own programs run. They are then held until allowed (see "Programs a repository sets" in [design.md](design.md)).
- **`activity`** returns the operations where git runs. Each has seq, kind, repo, label, started (ms), duration, ok, error, progress, cancellable and output. remote is true when they come from the SSH host. Cancel those with `cancelActivity`'s remote.

### History

| Command | Arguments | Reply (JSON) | Records |
|---|---|---|---|
| `history` | rebuild?, fold?, expanded?, collapsed?, tips? | below | |
| `historyMatching` | history, rows | same as `history`: a History of only the matching rows | |
| `historyRelease` | history | | |
| `historyRows` | history; start and count, or rows; recorded? | count, edges, recorded | below |
| `historyGraph` | history | rows, edges | nodes, edges, ids, folded (all rows) |
| `historySearch` | history, query (syntax of `crates/core/src/query.rs`) | count | rows u32 (ascending) |
| `historySearchPartial` | history, query (of the `historySearch` running on this connection) | count, done (how much is searched, 0–1) | rows u32 (ascending) |
| `historyContentsToFetch` | history, query | count, more | |
| `historyDensity` | history, buckets | buckets | density (f32 × 2: frequency, activity, 0 to 1) |
| `historyLineage` | history, row | | rows (u64 bit set), edgeFrom u32 |
| `historyLanes` | history, start, end, metrics (full, thin, minFull, minThin, available) | width (of all lanes) | positions f32 |
| `historyRowOf` | history, id | row (null if absent) | |
| `historyOrder` | order (`date`, or `topo` to keep a branch's commits together under its merge) | order | |

- **`historySearchPartial`** gives the matches found so far, part of the final answer. They are empty unless that search is the latest one started. done stays 0 without a contents term.
- **`historyContentsToFetch`** counts the contents a partial clone must fetch before searching `contents:`, 0 when nothing. more means over the limit, and `historySearch` then fails.
- **`historyOrder`** applies to the repository, so to every front end that shares it through the daemon. The current History is reordered without rereading git. `setSignatureCheck` is shared the same way.

### `history`

**Arguments**, each of the last three an array of IDs:

- fold: fold every merge.
- expanded: with fold, the merges left open.
- collapsed: without fold, fold only these merges.
- tips: only what is reachable from them.

**Reply**: history, generation, rows, head, headRow, folded, shallow and boundaryRows. shallow is true for a shallow clone's History. boundaryRows are the rows of the commits at its boundary, whose parents aren't fetched.

### `historyRows`

Rows are chosen by start and count, or by rows (an array). With recorded true, the reply lists the rows whose author the mailmap changed: the index into the rows, and the name and email as recorded.

| Record | Contents |
|---|---|
| rowNumbers u32, nodes, ids, times i64, signatures u8 | One for each row |
| spans | Start and length of the subject and author in `text` (u32 × 4). The author is by the mailmap |
| text | UTF-8 |
| folded u32 | For a folded History |
| parentStarts u32, parents u32, parentIds | The parents' rows and IDs. parentStarts has the number of rows + 1 |
| edges, edgeIds u32 | Only with start and count: the edges overlapping that range |

### Refs, status and changes

| Command | Arguments | Reply (JSON) | Records |
|---|---|---|---|
| `refs` | | headBranch, head, entries (kind, name, target, detail, ahead, behind, gone) | |
| `status` | | generation, branch, upstream, ahead, behind, entries | |
| `stage`, `unstage` | paths | | |
| `stageRows` | diff, rows, stage? (for a combined diff; false to unstage) | | |
| `discardRows` | diff, rows (lines of an unstaged diff) | | |
| `commit` | message, amend? | output (what hooks wrote) | |
| `commitDiff` | below | below | diff lines |
| `workingDiff` | below | below | diff lines |
| `treeFile` | oid (40 hex digits), path, plain? | path, changed, binary | diff lines |
| `conflict` | path | path, rows | diff lines |
| `diffSyntax` | diff (of `workingDiff`) or view (of `commitDiff`) | spans | spans |
| `textSyntax` | path (picks the language), text | spans | spans |

- **`status`'s entries** have kind, path, origPath, index, worktree, staged, unstaged and submodule. Content conflicts (UU and AA) also have markers, the number of conflict markers left in the file, and rerere, whether git's rerere applied an earlier resolution.
- **`treeFile`** gives the file as it is at that commit, for History's All Files. When the commit changed it, it is the commit's diff with every line around the changes and a header line first, so the changed lines are marked. plain true gives just the file, as Working Copy's All Files does for files unchanged since HEAD.
- **`diffSyntax`'s spans** are row, start, end and kind (u32 × 4). row is the diff line, and the positions are in that line's text, as in highlights. The kinds are keyword 1, string 2, comment 3, number 4 and the rest of `SyntaxSpan`'s. Ask after showing the diff, since it can take a while.
- **`textSyntax`'s spans** are the same, with row 0 and UTF-16 positions from the start of the text.

### `commitDiff`

**Arguments**: id or stash (an ID), or history, rows and pair? (forward, reverse, mergeBase).

- whitespace?: what to ignore when comparing lines. exact, at-eol, change and all are nothing and `git diff`'s `--ignore-space-at-eol`, `-b` and `-w`.
- contexts?: from a file's number, as a string, to its lines of context, or "all" for the whole file. The others keep 3.

**Reply**: files, changes, missing, selection, rows and view (for `diffSyntax`). Each file has path, oldPath, kind, added, removed, binary, generated and missing. generated means `linguist-generated`, or else a lock file or minified file, which the apps fold at first.

In a partial clone, a file with missing true has no diff yet. Pass the reply's missing (a list of IDs) to `run`'s `fetchContents`, then ask for the diff again.

### `workingDiff`

**Arguments**: path and mode (unstaged, staged, combined).

- whitespace?: as `commitDiff`, but not with combined. A diff that ignores whitespace can't be used with `stageRows` or `discardRows`.
- context?: lines of context, or "all" for the whole file. 3 if omitted.
- open?: `[{gap, top, bottom}]`, to fold the unchanged stretches into gap lines (below). Even an empty list folds them.

**Reply**: diff, path, mode, binary, added, removed, rows and lineEndings (below).

**Gap lines.** With `open` there are no `@@` header lines. Each unchanged stretch of one line or more (the top of the file, between hunks, the end) becomes one gap line instead.

- **Its fields**: kind `HUNK` (3), old the number of lines hidden, new the number shown. The text is the next hunk's function name, empty if none and for the gap at the end.
- **Its number** counts 0, 1, … in the order of the gap lines. When the file changes from its first line, the first hunk still gets a gap line, with 0 hidden lines.
- **`{gap, top, bottom}`** shows `top` lines just after the previous change, before the gap line, and `bottom` lines just before the next change, after it. When they add up to the gap's length or more, the whole gap shows, and the gap line stays with 0 hidden lines.
- **`stageRows` and `discardRows`** take the rows of a folded or whole-file diff too.

**lineEndings** is null for staged diffs, submodules and deleted files. Diffs compare what git stores on both sides, so these differences don't show as changed lines. Front-ends show them beside the diff when notable.

- index, worktree, checkout: what git stores, the working tree file, and what checkout would write. Each is `none`, `lf`, `crlf` or `mixed`.
- rule: the conversion in effect, written like `git check-attr` (`text=auto eol=crlf`, `-text`, `core.autocrlf=true`). Empty if none or not notable.
- warning: true when line endings are mixed, or the working tree has CRLF where checkout would write LF.
- notable: true when the working tree and git differ in line endings, or warning is true.

### Diff line records

- **Sections**: rows (diff line × number of rows), textLengths u32, text (UTF-8), and highlights (row, start, end as u32 × 3: byte positions of changed words).
- **`commitDiff`** starts each file with a header line: kind 8, the path as text, and the numbers of removed and added lines as old and new.
- **`workingDiff`'s line numbers**, from 0, are what the rows of `stageRows` and `discardRows` refer to.

### Two commands of `run`

- **`markdownDiff`** takes before? and after?, the two texts of a Markdown file, which the front-end reads itself. before is empty for an added file, and after for a deleted one. github? is as in `markdownBlocks`.
  - info.blocks is the top-level blocks of the new version, marked `same`, `added` or `changed` (with the old block as before). Removed blocks are marked `removed` where they were.
  - As in `markdownBlocks`, a heading's `anchor` is its name as a link target, made the way GitHub makes it. Removed headings have none.
  - Working Copy and History's Changes show it as the diff preview.
- **`repositoryPrograms`** returns info: programs, allowed and held. Each program has name, hook, command, file, submodule and when (`view`, `commit`, `checkout`, `merge`, `network` or `other`).
  - An operation refused because they are held fails with `errorKind` `programsHeld`. After the user agrees, send `allowRepositoryPrograms` (allow) and repeat it.

## The drawing helper (`amonhen-render`)

The engine has no drawing features (see "Repository layout" in [design.md](design.md)). For All Files and the previews of changed files, the VSCode extension draws Mermaid and DOT diagrams, math and Android VectorDrawable pictures, and checks SVGs for mobile renderers, with `amonhen-render` (`crates/render`).

- **It is a separate executable**, bundled next to the engine as `bin/amonhen-render-<os>-<arch>`. Under Remote-SSH it runs on the SSH host, like the engine.
- **The extension starts it for each file it shows**, with no arguments and `AMONHEN_LANG` set to its language. It writes requests to standard input, reads replies from standard output, then closes the input. The helper answers what is left and exits.
- **`amonhen-render --version`** prints `amonhen-render <version>`.

### Messages

Every message is one line of JSON (UTF-8). Requests carry an `id` (any JSON value, returned as is) and an `op`. They may be sent all at once, and are answered in order.

- **A reply** is `{"id": …, "ok": true, …}` with the fields below.
- **When the request itself fails**, it is `{"id": …, "ok": false, "message": …}`. A line that isn't JSON gets `"id": null`.

### `diagram`

| Field | Contents |
|---|---|
| language | The fence's word: `mermaid`, `dot`, `graphviz` or `gv` |
| text | The diagram |
| from? | The Markdown file's path from the repository root. DOT images are read relative to its folder |
| colors | dark, text, background and kinds: the screen's `#rrggbb` colors. kinds are syntax kinds such as `keyword` |
| scheme? | The apps' Diagrams > Colors key: `syntax`, `pele`, `mermaid`, `mermaid-default` and the other named themes, or `mermaid-import:<name>`. `mermaid` without it |
| importedTheme? | For `mermaid-import:`, the mermaid-cli config file's text |
| timeZone? | For gantt dates: `""` for the helper's own time zone, `UTC`, or an IANA name, following daylight saving. A name it can't read means its own time zone |
| utcOffset? | The older fixed offset, in minutes, local time − UTC. Used only without timeZone. UTC without either |

The reply is one of these:

- svg, colored by the scheme with the screen's colors, or by the diagram's own Mermaid theme. note? says that it is an approximation.
- error: why it can't be drawn.
- Neither: not a diagram it draws, so show the code.

themeError? means that the imported theme can't be read, and the syntax colors are used.

### `math`

- formulas: one Markdown file's formulas, in order, each with tex and display?. The limits per file are the apps'.
- color: `#rrggbb`.
- timeLimit?: the seconds one file's formulas may take. 0 for no limit, and 2 without it.

The reply's formulas have, for each, svg, width, height and depth, or error, or neither (show the TeX). The sizes are in em of the text size × the formula size, 1.21 by default.

### `vectorDrawable`

- path: from the repository root.
- data: the XML, base64.
- fallback?: the color for what can't be resolved.
- dark?: look up the dark appearance's resources, such as `values-night`, first.

The reply is svg, sized in dp, and notes.

### `svgCheck`

It takes data, the SVG in base64. The reply has two parts:

- issues: targets, feature, message and count.
- previews for android, ios, flutter and reactNative: svg? (missing when the renderer can't read it), title, caption, messages, error? and exact. Android and flutter_svg are their real importers ported, and iOS and react-native-svg approximations, as in the apps.

### Questions from the helper

The helper never reads the repository. When a diagram's image or a VectorDrawable's resources are needed, it writes a question and waits for the answer. Questions come one at a time while a request is drawn. Paths are from the repository root, `""`, at the same commit.

| Question | Answer |
|---|---|
| `{"ask": n, "read": "path"}` | `{"answer": n, "data": "<base64>"}`, with `null` when there is no such file |
| `{"ask": n, "list": "folder"}` | `{"answer": n, "entries": [{"name": …, "folder": true\|false}]}` |

- **The extension** reads the files from git and the folders with the engine's `treeEntries`. It answers images over 1 MB as missing.
- **For a working-tree version** (Working Copy), it answers with the working tree's files, or HEAD's when not there, and HEAD's folders.

## Version

The daemon may be a newer version than the front-end, never an older one, as an older one is replaced (see "Which builds work together" in [design.md](design.md)).

- **In a front-end**: check that `features` in the `hello` reply contains `Front.<version>` for the version it was written for.
- **When adding** commands, optional fields or parts of replies, the version stays.
- **When a change would break older front-ends**, raise `amonhen_front::VERSION`, and `Front.<version>` in `amonhen_remote::features::SHARED`. The test in `crates/front/tests/shared.rs` finds names that went away.

**Language.** A front-end that starts the shared daemon itself passes its language as `AMONHEN_LANG`, which the daemon uses for what it does on its own. Errors from an SSH host follow the language of the front-end that asked, even when several share the connection to that host.
