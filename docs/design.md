# Amon Hen Standalone plan

[日本語](ja/design.md)

## Overview

A native Git client with the same feel as the Amon Hen VSCode extension, built without the constraints of VSCode's UI components. Thoroughly low latency comes first. The core is written in Rust and reused on each OS; the first FE (frontend) is built for macOS. Like the extension, it is for my own use and is distributed through GitHub Releases.

| Principle | Details |
| --- | --- |
| Speed | Within 1 frame from input to display (8.3 ms at 120Hz). The UI thread never waits on git |
| Structure | Core logic in Rust, UI native to each OS. macOS (AppKit) first; a GTK4 app (`apps/gtk4`) and the VSCode extension (`apps/vscode`) followed |
| Reuse | The core runs on macOS / iOS / Windows / Linux / Android. Each FE can choose the data format best for it |
| No compromises | No SwiftUI, Qt or WebView for heavy screens. History and diffs are drawn by our own code |
| Expand step by step | The core is shaped to run in the same process, as a local daemon, or over SSH. At first only the same-process form was built; the local shared daemon (`amonhen --serve`) and the SSH host's engine (`amonhen --stdio`) now exist too |

### Requirements

Inherit all of the extension's requirements ("Overview" in vscode-amonhen's `docs/design.md`, now [vscode.md](vscode.md)) and add the following.

| Requirement | Category |
| --- | --- |
| Scroll History at 120fps in repositories with 100k–1M commits | Required |
| Show the previous History immediately after launch (persistent cache) | Required |
| Japanese input and accessibility behave as the OS standard | Required |
| The core can be reused on macOS / iOS / Windows / Linux / Android | Required |
| Each FE can choose the best data format (string encoding, columns, GPU vertex format), with no wasted copies in conversion | Required |
| Refinements to the History graph (emphasized trunk, ancestor highlighting, folding, animation) | Required |
| The same core can be used from a CLI (`amonhen`) | Desired |
| Repositories on an SSH host can be operated as fast as local ones | Desired |
| The VSCode extension's git execution layer and state management layer can be replaced by the core's daemon | Desired |

### Non-goals

- FEs other than macOS (the core and abstractions support them from the start, and CI builds all targets, but no FE for now). Since then a GTK4 app (`apps/gtk4`, aimed at Linux and the BSDs) and the VSCode extension (`apps/vscode`) were built; iOS, Android and a native Windows FE are still not made
- Implementing with Qt, Electron, Tauri or Flutter (considered and ruled out)
- Drawing the whole screen with Metal (input fields, settings and dialogs use standard components)

## Technology choices

| Layer | Choice | Reason |
| --- | --- | --- |
| Core | Rust | No GC pauses, and memory layout can be controlled |
| Reading git | gix (gitoxide) in the same process | Removes the spawn cost (about 6 ms each) and pipe copies. Can read commit-graph directly |
| Writing git | Spawn `git` on desktop, gix and libgit2 on iOS / Android | Leave rebase, merge, push etc. to upstream git to keep correctness and compatibility. git cannot be launched on mobile. Swapped via `GitBackend`. Needs git 2.23 or later (`git switch`); features of newer git are used only when present, with a fallback (`MIN_GIT_VERSION`, `git_version` in `amonhen-backend-cli`) |
| Async | Planned: tokio (I/O, processes) + rayon (CPU). Built: plain threads (`std::thread`) for background work and processes, and rayon only in `backend-gix` to read commits in parallel (tokio is not used) | Stale requests are cancelled immediately (searches with `Repository::search_history_until`, numbered requests to the daemon) |
| Diff | imara-diff, highlighting with tree-sitter | Highlighting comes later; show without colors first, immediately |
| Bridge | A C ABI (`crates/ffi-c`, header `include/amonhen.h` generated with cbindgen); operations go through it as JSON commands (`amonhen_command`). GTK4 uses the core directly from Rust; the CLI and the VSCode extension use the front API (`crates/front`). (Not built: UniFFI.) | Zero-copy for row data; commands stay one shape for every FE |
| OS features | Planned: injected from the FE via the `Platform` trait (not built as such; see "Platform"). File watching with notify (`crates/watch`) | Swap how the main thread is woken, credentials, SSH and storage locations per OS |
| UI skeleton, heavy screens | AppKit | Direct control over row reuse, draw regions and layers |
| UI periphery | SwiftUI (embedded with `NSHostingView`) | Build settings, dialogs and Welcome quickly |
| GPU | Draw History and diffs with Metal (sharing the glyph atlas). Everything else with Core Animation and standard components | Metal text drawing has to be built anyway for History labels, so reuse it for diffs |
| First FE | macOS 14.4 or later, Apple Silicon | Uses `NSView.displayLink` (`os_sync_wait_on_address` was for the shared-memory rings, which were not built) |
| Core build targets | `aarch64-apple-darwin`, `aarch64-apple-ios`, `x86_64` / `aarch64-pc-windows-msvc`, `x86_64` / `aarch64-unknown-linux-gnu`, `aarch64-linux-android` | CI keeps OS-specific code from slipping into the core |

## Overall structure

```
┌──────────────────────── macOS app (Swift / AppKit) ───────────────────────────┐
│ Sidebar          History               Diff view            Commit input     │
│ NSOutlineView   NSTableView           Custom NSView        NSTextView        │
│                 + Metal graph          Metal (shared text)  (IME by the OS)  │
│ 3-way merge (custom NSView) · Settings, dialogs (SwiftUI)                    │
│ ──────────────────────────────────────────────────────────────────────────── │
│ Thin Swift layer: read only visible rows → draw / send operations as Intents │
└──────────────▲───────────────────────────────────────────────┬───────────────┘
               │ Change notices (changed row ranges) / row data (zero-copy) │ Intent
┌──────────────┴────── Transport (RemoteBackend, amonhen-front) ───▼───────────────┐
│ ① Same process: C ABI ② Local daemon: socket + shared memory ③ SSH: stdio    │
└──────────────▲───────────────────────────────────────────────┬───────────────┘
┌──────────────┴──────────────────── Rust core ─────────────────▼───────────────┐
│ model      Internal model (knows no FE. UTF-8, references into decoded buffers) │
│ core       State, snapshots, Intent handling (one-way data flow)              │
│ projection Conversion to each FE's shape (only changed chunks, only once)     │
│ backend    GitBackend: gix / git CLI / libgit2                               │
│ platform   Platform: waking, credentials, SSH, storage (injected from the FE) │
│ index   Persistent cache of commit info (columns, oldest first, appended)     │
│ graph   Incremental lane computation, recomputing only the difference        │
│ diff    imara-diff, word diff, tree-sitter highlighting                       │
│ watch   Watching with notify (FSEvents / inotify / ReadDirectoryChangesW)    │
│ oplog   Operation log for Undo (records HEAD before the operation and related refs) │
│ search  log and pickaxe search (parallel with rayon)                         │
└──────────────────────────────────────────────────────────────────────────────┘
```

As built, the boxes map onto the code this way. There is no `CoreClient`: the macOS app (through the C ABI) and the GTK4 app (from Rust) hold the core in their process, and for `daemon:` and `ssh://` locations the core reaches the shared daemon or the SSH host's engine through `RemoteBackend` behind `GitBackend`, and hands its commands to the daemon's core (`GitBackend::delegate`). The CLI and the VSCode extension go through `amonhen-front` (`InProcess` in the same process, or the shared daemon's front API). The `platform` row was not built (see "Platform"). index is the History cache (`crates/core/src/cache.rs`), graph is `graph.rs` and `lanes.rs`, oplog is `undo.rs`, and search is the text index (`amonhen_model::search::TextIndex`) plus `git log -G` for contents, without rayon.

### Screen layout

| Screen | Left | Right |
| --- | --- | --- |
| Working Copy | The list of changed files, or of every file (the full height; checkboxes, or Staged and Unstaged sections) | Commit input (top, collapsible) and the diff (Unstaged, Staged or All) |
| History | List of commits (graph and subject) | From the top: message and metadata (refs, author, date, ID, parents), changed files, diff |

Selecting a conflicted file in Working Copy shows a merge editor on the right (it can also be moved to a separate window). The left side (git's ours) is on the left, Result in the middle and the right side (git's theirs) on the right; left and right are the contents with every conflict taken from that side, and with diff3 Base can be shown too. The column headings name the sides by the operation in progress (during a rebase the left side is the branch being rebased onto). Result shows no conflict markers: an unresolved conflict is a box in its place, and the round buttons on the bands between the columns, or dragging a side into Result, put that side in, in the order they are put (pressing a taken side's button takes it back out). Result can also be edited by hand, then saved and marked resolved. ✨ Magic Merge resolves in one go the conflicts that fall into one of these: both sides are the same, only one side changed, only whitespace differs, or different words on the same line were changed. The core computes the rules and the names of the sides (`mergeSides`, `magicMerge`, `saveMerge`). During a merge, rebase etc., a band is shown under the window's toolbar (the number of conflicts and Continue, Skip, Abort).

A conflicted file may have no conflict markers left: git's rerere applied an earlier resolution (with `rerere.autoUpdate` off), or it was resolved in another editor without staging. The core tells these apart by reading only the working tree file and `.git/MERGE_RR`, where rerere keeps the paths it has not resolved (`conflictFiles`; the shared daemon's `status` adds `markers` and `rerere` to content conflicts, UU and AA). Conflicts that markers cannot show, such as a file deleted on one side, are left out. It costs nothing when there are no conflicts and about 0.5 ms per MB of conflicted file. Working Copy marks such files with an orange ✓ and "no markers" or "rerere", the band counts them and offers to mark them all resolved, and Take Current File / Take Incoming File asks before replacing the resolution. Their merge editor shows the two sides kept in the index (stages 2 and 3, and 1 as Base) instead of sides built from markers, with a line saying what happened and Mark Resolved. `amonhen status` notes them, and the VSCode extension does the same in its list and conflict panel.

The top pane of History's right column (commit details) lists the metadata, the subject, then the rest of the body. There are three presentations to choose from (top right of the pane; the choice is remembered).

- Compact: one line with a small avatar, author, author date, refs and parents, plus the subject. The pane shrinks to the height of the text.
- Standard: a top band with author and committer side by side (Gravatar avatar, name, email, date), below it a two-column table with right-aligned headings (ID, parents, signature, refs, a line per tag pointing at the commit, merged tags, number of commits brought in), then the subject and body.
- Detailed: the same shape as Standard, with the table adding children, the position in `HEAD~2^2~1` form (can be passed to git as is), containing branches and tags, the preceding tag, whether it is pushed, 20 of the commits brought in, commits the message refers to (cherry-pick and revert sources, Fixes:), and notes.

The signature is one line (result, signer, key, trust level); parents and children can be selected and copied as 40 hex digits. Dates are absolute date and time with time zone, not relative. Line counts (+/−) are shown on each row of the changed file list. Message trailers are shown within the message and not copied into the table. Avatars are fetched from gravatar.com by the SHA-256 of the email address and remembered only while the app is running (can be turned off with View > Show Avatars).

What can be shown right away (what can be read from the header and message; `commitInfo`) is drawn first, and the slow parts (signature verification, notes and line counts from git; children, containing branches and tags, preceding and following tags, position relative to HEAD and commits brought in from the History graph; the tags pointing at the commit and the verification of signed tags; `commitExtras`, 30–55 ms on linux, about 30 ms more for a merge of a signed tag not verified yet) are read in the background and then added. The body can be monospaced or proportional (View menu) and is shown in full without folding, however long. Each time a commit is selected, the details pane fits the height of the message (up to half of the right column; the rest scrolls within the pane), and ⤢ at the top right expands it to the full right column. Fitting the height relays out the whole right column (about 5 ms on linux), so it is done only once, together, after display is finished. While searching in History, matches in the subject and body are highlighted.

Operations: URLs, commit IDs and `#123` (to the issue if origin is GitHub or GitLab) are links. Clicking the author filters to that person's commits; clicking a ref or branch filters to its history. Right-click copies the ID, subject, message or `git show`. ⌥⌘↓ and ⌥⌘↑ move to the first parent and the first child. Non-merge commits contained in HEAD can be reworded in place with "Reword Message…" on the right-click menu (save with ⌘↩; confirms if already pushed; can be reverted with Undo).

The review of UI and operations (tabs, bookmarks, settings, toolbar, refining Working Copy, History and the merge editor, Activity, integration with GitHub and AI) is collected in `docs/ux.md`.

### Repository layout

Built in this repository. The VSCode extension, once its own repository (vscode-amonhen), was brought in with its history as `apps/vscode`.

```
crates/
  layout/            #[repr(C)] records shared by all FEs (numeric columns, graph Node / Edge), Slab, Blob
  model/             Internal model (knows nothing of FEs), GitBackend, Operations, search index, Activity
  core/              State, snapshots, command (JSON) handling, layout, diff, folding
  projection/        Conversion to each FE's shape (string encoding, column selection, alignment)
  platform/          Platform trait
  backend-gix/       GixBackend (reading)
  backend-cli/       git CLI (writing, network, signature verification)
  watch/             Detecting repository changes (notify)
  syntax/            Highlighting with tree-sitter
  remote/            Communication with the daemon (frames, request shapes), RemoteBackend, Server, connecting to the shared daemon,
                     shared memory (local, shm), pushing over SSH (ssh)
  daemon/            daemon (engine amonhen's --stdio: SSH host, --serve: local shared daemon)
  front/             The FE API (JSON commands, records for large data; docs/front.md), in the same process or through the daemon
  ffi-c/             C ABI + cbindgen header
  cli/               CLI (amonhen)
  commands/          The command table shared by the FEs (menus, toolbar, shortcuts)
  assist/            AI calls through a local CLI (Claude Code, Codex), prompts and the result cache
  render/            The VSCode extension's drawing helper (amonhen-render: diagrams, math, VectorDrawables, SVG mobile check)
apps/
  macos/             SwiftPM package (AmonhenKit and the AppKit app)
  gtk4/              GTK4 app (gtk4-rs, a Cargo workspace of its own)
  vscode/            VSCode extension (TypeScript)
```
To add later: `backend-git2/` (for mobile), bindings for Swift / Kotlin (not built: the C ABI and JSON commands are used instead).

UI drawing features live in the apps and in the VSCode helper `amonhen-render`, not in the engine. Mermaid and DOT diagrams, math, Android VectorDrawable pictures and the SVG mobile check are built into the apps (the core's `diagrams` and `math` features, through the C ABI and in GTK4) and into `crates/render`, a separate executable the VSCode extension bundles next to the engine and starts for each file it shows (the contract is in [front.md](front.md#the-drawing-helper-amonhen-render)). The engine (`amonhen`: the CLI, the shared daemon and the SSH host's `--stdio`) keeps only what reads and writes repositories, such as parsing Markdown into blocks, so what is pushed to SSH hosts stays small.
## Data design

### Immutable snapshots

- Each time the state changes, the core builds a new snapshot and publishes it with `arc-swap`. Published snapshots are never modified. The UI needs no locks to read.
- Row data is split into chunks of 4096 rows, and only changed chunks are rebuilt (the rest are shared with the previous generation). (Not built: a History snapshot holds the whole commit table and layout, and a change makes a new one from the previous History's work: the walk stops at known commits and the layout converges at the checkpoints every 4096 rows. Row text is not in the snapshot; FEs ask for it 256 rows at a time.)
- Each snapshot has a `generation`. The UI uses the generation number to detect drawing with stale data.

### Internal model and projection

- The internal model holds only shapes convenient for git processing and computation, and knows no FE. Strings reference the `Arc<[u8]>` decoded by gix by offset and length, without copying.
- At connection time, the FE declares a `FrontendProfile` (string encoding, required columns, GPU vertex format, alignment). The projection layer converts to that shape chunk by chunk. As built, a profile holds the string encoding, the columns and page alignment (no GPU vertex format), and there are three: `MACOS` (UTF-16), `GTK` and `WEB` (UTF-8, for the front API). The page alignment is declared but nothing acts on it yet.
- Only the visible range and the prefetch range are converted. Results are cached by "generation + chunk + format", and unchanged chunks are shared with the previous generation. Multiple FEs with the same format share them. (Not built: the core builds a `HistoryChunk` for any start and count on request (`Repository::history_chunk`), and each FE keeps its own chunks: the macOS and GTK4 apps the 24 nearest the visible area.)
- Conversion results are also written to the persistent cache per format, so the next launch only needs to mmap them. The internal persistent cache (things closed inside Rust, such as checkpoints and the ref index) may use rkyv, but the shape handed to FEs is defined by us (rkyv's layout is not documented across languages, and its strings are fixed to UTF-8). (Not built: the persistent cache holds only the commit table (ids, commit times, parents) and the per-order tables as plain column files, not conversion results, layout or checkpoints; rkyv is not used.)
- The History cache (`crates/core/src/cache.rs`, a folder) is named by the repository and by a fingerprint of its format: a hash of the sources that decide what it holds (`cache.rs`, `graph.rs`, `CommitGraph` and the `amonhen-layout` records), made by `crates/core/build.rs`. Builds of different formats that run side by side (a development build's daemon next to a release's) use different folders instead of rewriting one another's, and a cache of another format is never read. Caches of the same repository in other formats (and files of the earlier single-file format) are removed once they have not been written for 7 days.

### History persistent cache

The cache must not cost more than the change it records. The first version held the commit table and the layout in one file, with rows numbered from the newest. A new commit at the top moved every row number, so each change of the starting points or HEAD rewrote the whole file. On linux (1,485,025 commits) that is 117 MB per change, and this repository's reflogs show 40–150 ref changes on a typical day (up to 520). At linux's size, that is 6–61 GB a day written to the SSD for a cache.

Rules:

- Writes are proportional to the change. A commit, amend, reset, fetch or push writes what it adds or removes, not the rest of History.
- The UI never waits (within 8.3 ms from input to display). The first screen right after opening comes from the cache, as before.

Layout on disk (one folder per repository, named as before by the repository and the format's fingerprint):

- The commit table (ids, commit times, parents) holds each commit once, whatever the order. Rows are only appended and never move, so stored rows are never rewritten; parents are stored as row numbers. A small `table` file holds its length and is replaced atomically.
- Each order (date and topological) has its own table: the commit table's row numbers in that order, oldest first (4 bytes a row). When commits disappear or move, the order's table is cut from the oldest row that differs and the rest is appended again; the commit table gets only commits it does not have yet. A change moves only the top few rows in either order (0–9 rows in every case measured).
- Switching the order writes only that order's table (6 MB on linux, the first time; afterwards only what changed since that order was last written), and the commit table not at all. In memory, History is held in the order shown only.
- Rows no order points at (amended or rebased-away commits) are left in the commit table. When they pass a fifth of it, the cache is written again from scratch in the current order, dropping the other order's table. A stored commit whose parents differ from History's (the shallow boundary moved) also makes it start from scratch.
- A small state file per order holds the starting points, HEAD, the shallow boundary, the number of rows and the id of the last row (19 KB for linux's 952 refs). It is replaced atomically and is what makes a write count. The tables may be longer than `table` or the state says (a crash between appending and writing them); the extra is cut on the next write. If a table is shorter, a row number is out of range, or the last id does not match, that order is not used and History is read from scratch. Before cutting an order's rows, its state with the smaller count is written first.
- Writes are gathered: the cache is written after 2 seconds without another change, and when the repository is closed. A rebase, or a fetch that moves many refs, becomes one write.
- The daemon, the app and the CLI may read and write the same cache. A `lock` file is held exclusively while writing and shared while reading, and reading copies the tables out of the mapped files before letting go (a mapping left in place would fault once another process cut the file).
- The layout is not stored. A full layout of linux takes 209–230 ms. Storing it, or only its checkpoints, would break the first rule: when a long branch appears or disappears, the lanes of nearly every checkpoint below it move (355–360 of 364 on linux, 1.8 MB), whatever the size of the branch.

Measured writes on linux (`crates/core/examples/cache_writes.rs`): a commit, an amend, a rebase of 5 commits, a reset, a fetch, a new or deleted branch, a tag or a checkout writes 19–38 KB (the state file once or twice, and 0–6 rows of 36 bytes and their parents), against 117 MB before. A write takes 7–17 ms in the background, most of it comparing the ids on disk. Switching the order the first time writes 6.0 MB in 0.18 seconds in the background (finding the stored row of each commit), and switching back writes 19 KB. A branch of 200 commits from 50,000 commits back, rebuilt after 2,000 newer commits arrived, cuts and appends 2,200 rows (0.08 MB). A tombstone bitmap would be no smaller until the removal is deeper than about 5,000 rows, so cutting is used.

In memory, History stays newest first: the core and the FEs number rows from the top, and FEs receive the arrays as pointers. Reading gathers the commit table's rows in the order's table, newest first, copying the columns on separate threads: 8.4 ms for linux in date order, 10.4 ms in topological order (median of 30). Laying out the first rows and marking the rest pending takes 1.2 ms more, so opening linux from the cache takes 9.8–11.6 ms, about what the first version took to read (8.1 ms for 1M commits).

Layout after opening:

- After reading the table, the core lays out the first rows (60 rows in 0.7 ms, 10,000 in 1.8 ms) and publishes History. The rest is laid out in the background and published again when it is done (about 0.2 seconds for linux, 12.5 ms for git).
- Until then, rows below the laid-out part show their text with an empty graph column. The density display and the ancestor emphasis cover the laid-out part, and are drawn again when the rest arrives. A snapshot carries the number of laid-out rows next to the number of rows (the C ABI, GTK4 and the front's `historyGraph`).
- Later changes are laid out incrementally as before, converging at the checkpoints held in memory.

Through the shared daemon, the daemon writes the commit table and passes the layout in POSIX shared memory, as it does for diff contents. The app reads the table and maps the layout without computing it again, and nothing of the layout reaches the SSD. On linux, the CLI's `log` through the daemon takes 0.04 seconds, process start included.

The bytes written are visible: Activity's Performance shows what the History cache wrote per repository (the last write and the total since launch), and Settings > Performance shows the size of the History cache and of the saved AI results, each with a button to clear it.

### Zero-copy rules

- If the shape is the same, do not convert. Numeric columns (dates, indices, lanes, flags) and graph `Node` / `Edge` share the same `#[repr(C)]` records across all FEs, and on the GPU side the vertex descriptor adapts how they are read.
- Data is held as per-column arrays (SoA). An FE choosing columns just chooses pointers, with no repacking.
- Strings are unified as "a common byte sequence if ASCII, the FE's preferred encoding only otherwise". ASCII is both UTF-8 and Latin-1 as is, so most strings (hashes, paths, English messages, branch names) are copy-free for every FE. Conversion is needed only when passing non-ASCII strings to UTF-16-based FEs, and it is written once, directly from the decoded buffer into the FE's region.
- References are held as offsets from the start of a region rather than pointers (so they work as is across shared memory, files and the network). In other processes and remotely, gathering into a contiguous region and converting the encoding are done at the same time, so there is a single write.
- Chunk regions are allocated aligned to page boundaries for all FEs (so they can be shown to the GPU as is with `MTLBuffer(bytesNoCopy:)`, `VK_EXT_external_memory_host`). With a discrete GPU, a single transfer over PCIe cannot be avoided. (Not built: no FE hands the core's arrays to the GPU; the macOS app writes the visible rows' instances each frame, see "Drawing (Metal)".)
- The only work that remains in principle is "decoding git objects" and "drawing". Both are done only once and cached.

| FE | Strings | Copy-free handoff | Drawing |
| --- | --- | --- | --- |
| macOS / iOS | ASCII + UTF-16 | Read directly with `UnsafeBufferPointer` (raw pointers never leave `withSnapshot { }`). `CFStringCreateWithBytesNoCopy` (ASCII) / `CFStringCreateWithCharactersNoCopy` (UTF-16) | Metal + Core Text |
| Windows | ASCII + UTF-16 | UTF-16 as `PCWSTR` as is. ASCII is widened on the stack at draw time, only for visible rows | Direct2D / D3D + DirectWrite |
| Linux | UTF-8 | The UI is also written in Rust (gtk-rs) and references the data without FFI | GTK4 (GSK) / Vulkan |
| Android | ASCII (Latin-1) + UTF-16 | JNI's `NewDirectByteBuffer`. No Java `String` is created; a `CharSequence` referencing the buffer is passed to the drawing API | Compose / Canvas, Vulkan if needed |
| VSCode / Web | UTF-16 or UTF-8 | `ArrayBuffer` via the daemon, or referencing WASM memory directly (WASM not built; the extension reads UTF-8 records from the front API) | Canvas / WebGL |

In the same process, the number of writes is 0 for numeric columns, the graph and ASCII strings on every FE, and for non-ASCII strings 0 on UTF-8 FEs and 1 on UTF-16-based FEs (only when they change).

### Change notifications

- The core's worker threads push events onto an SPSC ring buffer (`rtrb`) and wake the FE's main thread with the waker received from `Platform`. On macOS / iOS this is `DispatchSource` (`.data_add`), which coalesces signals automatically, so the UI updates only once per frame. Other OSes use `PostMessage` (Windows), the GLib main loop (Linux), and Looper / Handler (Android). (Not built: neither the ring nor the waker.)
- As built: the watcher (`amonhen-watch`, notify) gathers changes over a short time and calls the FE's callback on its own thread with the kinds that changed (refs, index, working tree, config). Through a daemon the daemon's notices take its place (`subscribe_changes`; in the front API a notification frame `{"changes": <bits>}`).
  - macOS: `amonhen_repo_watch` in the C ABI, wrapped by `RepositoryWatch` (AmonhenKit), whose callback hops to the main actor (`Task { @MainActor }`) to reload.
  - GTK4: the callback sends the bits on a channel to the repository's loader thread, which merges what has piled up, rereads, and passes the result to the main loop.

### When moving to another process or remote

- ② Local shared daemon (`amonhen --serve`): one per user, listening on a Unix domain socket. The daemon writes History's commit table to the persistent cache and passes the layout in shared memory, and the connecting side maps both ("History persistent cache"). Diff file contents are passed in POSIX shared memory. Commands, and Working Copy operations that write Undo records, run in the daemon's core.
  - SSH hosts can be opened too (`daemon:ssh://host/path`; the CLI's `-C ssh://…` always uses this). The local daemon prepares and connects to the engine (`amonhen --stdio`) on the SSH host, and shares that connection and the core (History, search index, diffs) among the clients that opened the same SSH host. Only work that touches git is requested from the SSH host (the same split as `ssh://…`, where the app opens the SSH host directly). If the connection has dropped, it reconnects the next time it is opened. In the CLI, the first connection takes 1.6 seconds, and 0.01 seconds from the second time (measured with a fake ssh treating the local machine as the SSH host).
  - Unix domain sockets rather than XPC: the same thing runs on Linux (also used by the VSCode extension and the CLI), and the round-trip delay is small enough, p50 0.08 ms for small requests (0.04 ms in the same process). Large data is not put on the socket but passed via file mmap and shared memory, so XPC's region handoff offers no advantage either.
  - The original plan (send requests and notifications over shared-memory rings too, waking with `os_sync_wake_by_address_any` only when asleep) was not built, because the measured socket delay turned out not to be a problem.
- ③ SSH: the daemon (`amonhen --stdio <repo>`, `crates/daemon`; with no path it opens an empty repository under the host's data directory and serves only that machine's settings, for Settings > SSH Hosts) only executes `GitBackend`, `Operations` and `RepoFiles` on request on the SSH host, while layout, persistent cache, diffs and highlighting are done in the local core (`RemoteBackend` in `crates/remote`). The C ABI and FE can be used as is. The UI reads only local memory, and only the parts that touch git go over the wire. History keeps its persistent cache locally, and after reconnecting it receives only the new commits since the previous starting points (the daemon finds them with `git rev-list`). Requests are numbered and sent concurrently, and path and content searches can be cancelled.
- In every mode, the UI reads only local memory. Communication is used only for background synchronization.

### SSH hosts running Windows

Windows' OpenSSH server runs the command it is sent with the shell in `HKLM\SOFTWARE\OpenSSH\DefaultShell`. That is cmd.exe when unset, and often PowerShell. So nothing `crates/remote/src/ssh.rs` sends today (`exec /bin/sh -c '…'`) runs there. The engine itself already runs on Windows (the VSCode extension uses it), so only the way it is reached changes. The VSCode extension's Remote-SSH is not affected.

- **Telling a Windows host apart.** The sh probe goes first, as now. When it fails, a second probe goes as `powershell -NoProfile -NonInteractive -EncodedCommand <base64>`. That command line means the same to cmd.exe, Windows PowerShell and pwsh, and `powershell.exe` is on every Windows 10 and 11.
  - The second probe prints the same lines as the sh probe:
    - the OS and CPU (`windows` and `PROCESSOR_ARCHITECTURE`)
    - the engine folder, `%LOCALAPPDATA%\amonhen\engine` (where `amonhen install` puts it on Windows)
    - the `amonhen` on the PATH and its version
    - the engines already there, with their builds
  - It also prints `DefaultShell`, and does the cleanup the sh side does before starting the engine (an engine of this build is marked as used; engines unused for 30 days are removed, skipping a running one, which Windows can't delete).
  - It sets `$ProgressPreference` off: otherwise loading a module writes progress records (CLIXML) to the output.
  - The process that connects remembers that a destination (host and port) is Windows, so later connections send the PowerShell probe first.
- **Sending the engine.** It is `amonhen-windows-x86_64.exe` or `-aarch64.exe` from the engines folder; the .app bundles them as it does the Linux ones.
  - It goes by scp (`scp -S <the ssh in use>`, over the same shared connection) to a temporary name. Windows' OpenSSH serves sftp by default, and scp takes `C:/…` there.
  - Standard input can't carry it: Windows PowerShell 5.1 over ssh reads up to 64 KB reliably; beyond that it stops partway or never sees the end of the input. pwsh 7 reads it whole, but isn't on every machine.
  - A PowerShell script then renames it, writes the build file and the used mark, and prints the SHA-1, computed with .NET.
  - Every script first sets `PSModulePath` back to Windows PowerShell's own. Started from pwsh with cmd.exe in between, Windows PowerShell inherits pwsh's, and commands such as `Get-FileHash` aren't found.
- **Starting the engine.** The engine talks over the ssh session's standard input and output, so the default shell starts it directly. A PowerShell script in between might capture its output. The command line is written for the shell the probe reported:
  - cmd.exe: `""C:\…\amonhen.exe" --stdio "C:\src\repo""`. `cmd /c` strips the outer pair of quotes; `%` can't be escaped there, so a path with `%` is refused.
  - PowerShell: `& 'C:\…\amonhen.exe' --stdio 'C:\src\repo'`.

- **Paths.**
  - `ssh://host/C:/src/repo`, a drive right after the host, is `C:/src/repo` on the host.
  - `ssh://host/~/src/repo` is passed to the engine as `~/src/repo`, since there is no `$HOME` to expand. The engine reads `~` as the home folder in `--stdio` and `find-repositories`, as `listDirectory` already does.
  - `find-repositories` prints `/` separators, so the locations it returns stay `ssh://host/C:/…`.
  - `RepositoryLocation.ssh` turns a chosen `C:\src\repo` into `ssh://host/C:/src/repo`.
- **Settings > SSH Hosts.**
  - An engine path may be a Windows path (`C:\…\amonhen.exe`).
  - The login shell switch does not apply to a Windows host, so it is hidden there.
  - Check Connection asks the engine, instead of running `git --version; command -v amonhen` in sh.
- **Tried on a Windows 11 machine (OpenSSH, pwsh 7.6 as the default shell).**
  - A program the default shell starts gets the session's standard input and output untouched: a small write came back before end of input, 2 MB of random bytes came back unchanged, and it ended at end of input.
  - Through the raw `cmd.exe /c` command line, `""C:\Program Files\…\x.exe" "a b" "C:\x y\z""` runs with those arguments, and `"C:\…\x.exe" "a b"` fails.
  - The PowerShell probe takes 1.3–1.9 s on a new connection; the failed sh probe before it, about as long on a new connection and little on a shared one.
  - A shared connection (ControlMaster) left behind by a hung session stops working; later sessions over it hang.
  - The app and the CLI open a repository there (`ssh://host/C:/src/repo`): the engine is sent, started by pwsh, and reached again through the remembered PowerShell probe in about 1.4 s.
  - cmd.exe as the default shell, imitated without changing the host's setting. An `AMONHEN_SSH` wrapper hands every command to cmd.exe verbatim (`cmd --% /c <command>`) and makes the probe report cmd.exe. Through it the engine was sent, checked and started, and `status` and `log` worked. This found that Windows PowerShell started under cmd.exe from pwsh inherits pwsh's `PSModulePath` (see Sending the engine).
  - Not tried: Windows on ARM (`PROCESSOR_ARCHITECTURE` is `ARM64`).

### Commit signature verification

- Whether there is a signature and which kind (GPG, SSH, X.509) can be told from `gpgsig` in the commit header, so it is taken together when reading History rows (`CommitText::signature`, the chunk's `signatures` column). gpg is not used.
- The verification result (the single character of `git log --format=%G?`) is left to git. It launches gpg once per commit, so each takes about 15 ms.
  - SSH signatures need git 2.34 or later. Older git stops with `BUG:` when asked for `%G?` on an SSH-signed commit (and the other commits asked with it get no result), so with git older than 2.34 the commits are read first (`git cat-file --batch`), SSH-signed ones are not passed to git, and their result is V (Amon Hen's own character, not one of git's).
- Verification does not let gpg go fetch keys. With gpg's `auto-key-retrieve` enabled, every time a signature from an unknown key is verified it queries key servers and WKD and adds the key to the keyring (verifying hundreds in the background, going out to the network and growing the user's keyring without asking). git has no setting to add arguments to gpg, so a script that calls the configured gpg with `--no-auto-key-retrieve` is placed in a temporary folder, and only for verification `-c gpg.program=` points to it. Signatures from unknown keys become "No key".
  - History: only visible signed rows are verified, 0.15 seconds after scrolling stops, 8 at a time in a single git call (`git log --no-walk=unsorted --format=%H%x00%G?%x00%GS%x00%GK%x00%GF%x00%GT --stdin`; valid signatures are returned with the committer's email attached). Icons are replaced as results come in. Drawing only reads remembered results and never waits for gpg. Icons are drawn by putting SF Symbols into Metal's text atlas.
  - Details pane: the signer, key and trust level are read in the background after the header is shown (`commitExtras`).
- Where to verify:
  - Local repositories: the local git and keys (`~/.gnupg`, `gpg.ssh.allowedSignersFile`, `gpg.minTrustLevel`, etc.).
  - Repositories on an SSH host: chosen in settings (local by default).
    - Local (default): receive the commit object (a few KB), write it to a local scratch bare repository (`$TMPDIR/amonhen-verify.git`), and have the local git verify it with `%G?`. Trees and other objects are not needed. The rules, keys and trust levels are the same as for local repositories. If the written object's ID differs from the original ID, it is rejected.
    - SSH host: send a request to the daemon and verify with the SSH host's git and keys. If the SSH host has no public key, the result is "cannot verify".
  - The trust level is "how much I trust that key", so judging by the local keyring is the default.
- Results are remembered (by the core and by each frontend). Writing a verification setting (`gpg.*`, such as `gpg.ssh.allowedSignersFile` or `gpg.minTrustLevel`) from the settings forgets them in every open repository (the settings may be another repository's, or all repositories' in Settings > Git or SSH Hosts, so each window also asks its core to forget, `forgetSignatures`), and the visible rows, tags and details are verified again.
- The presentation (`SignatureStatus`) is decided from `%G?` plus the trust level (`%GT`) and "whether the signer's email address matches the committer". `%GT` is from git 2.26; with older git the trust level is the signing key's validity, read with gpg along with its email addresses. Wording is English, matching GitHub.

  | State | Icon (SF Symbols) | Color | Wording | Trust scale |
  | --- | --- | --- | --- | --- |
  | G, trust ultimate / full (for SSH, if in allowed signers) | checkmark.seal.fill | Green | Verified | 3 |
  | G, trust marginal | checkmark.seal | Green | Verified | 2 |
  | U, or trust undefined / never | checkmark.shield | Yellow | Untrusted key | 1 |
  | G, but none of the key's email addresses match the committer | person.crop.circle.badge.questionmark | Yellow | Unverified signer | — |
  | X, Y | clock.badge.exclamationmark | Orange | Expired | — |
  | R | exclamationmark.shield.fill | Red | Revoked key | — |
  | B | xmark.seal.fill | Red | Bad signature | — |
  | E | questionmark.circle | Gray | No key | — |
  | V (git older than 2.34, SSH signature) | exclamationmark.circle | Gray | Can’t verify | — |
  | Verifying | seal | Light gray | Checking… | — |

  Whether the signer matches the committer is decided by all the email addresses registered on the signing key, not by git's `%GS` (only the key's primary user ID). For GPG, `gpg --list-keys --with-colons` is looked up by the primary key's fingerprint (`%GP`) (gpg runs once no matter how many keys), and the validity of each user ID is read too. For SSH, the principal git found in allowed signers (`%GS`) is used. The popover's "Committer email" line shows whether the committer's email address is registered on the key: if it is on a valid user ID (u, f, m), "registered on the key"; if only on user IDs of unknown validity, "registered on the key, but that user ID is not verified" (since anyone can write someone else's address into a user ID); if only on revoked or expired ones, or nowhere, "not registered on the key"; if the key's email addresses cannot be read, "cannot be checked".

  The Signature line in the details pane shows the icon, wording, scale, method and signer. Hovering shows a short explanation; clicking shows a popover (explanation, signer, match with the committer, method, key ID, fingerprint split into groups of 4 characters, trust level, where it was verified). History rows show only the icon (the trust level can be told from the icon's shape).
- Results are remembered per commit by the core (the local `Repository`) (since commits do not change). They are discarded when the app quits.
- When the verifying side is changed, all remembered results are discarded. Keys and trust levels differ, so results are not carried over. The core advances a counter and does not remember results of verifications started before the change, even if they arrive later. The History dots and the details pane also discard results and verify again.

### Tag signature verification

- Annotated tags can be signed too (`git tag -s`, OpenPGP, SSH or X.509), and a merge of a signed tag carries the tag in its `mergetag` header (linux merges maintainers' signed tags, so about half of its merges have one). Whether a tag is signed and which kind is told from the tag object (the `-----BEGIN … SIGNATURE-----` line after the message), without gpg.
- git has no `%G?` for tags (`for-each-ref`'s `%(signature:grade)` is for commits only), and `git verify-tag --format` drops the status lines and prints only the tags that pass. So each signed tag is checked with `git verify-tag --raw`, and its output is read the way git reads it for commits: the `[GNUPG:]` status lines for OpenPGP and X.509 (gpgsm), ssh-keygen's sentences for SSH (neither is translated). The result has the same shape as a commit's (`%G?`'s character, signer, key, fingerprint, trust, the key's email addresses), with the same icons and wording, and the signer is compared with the tagger instead of the committer. git prints the tags passed to one `verify-tag` one after another with nothing between them, so git is run once per tag, up to 8 at a time. With git older than 2.34, SSH-signed tags are V (Can't verify) without asking git.
- A `mergetag` is the tag object itself (its ID is the original tag's), but the object is often not in the repository. Tags are written to a temporary object directory (`GIT_OBJECT_DIRECTORY`, `hash-object -t tag -w --literally`) and `verify-tag` runs in the repository with that directory added (`GIT_ALTERNATE_OBJECT_DIRECTORIES`), so the repository's settings apply and its objects don't grow (this works with git 2.23). An object whose content doesn't match its ID is No key.
- Results are remembered with the commits' results, by the tag object's ID (a tag and a merge of it share one), and are discarded at the same times. Through a daemon the tag objects are read from it (`TagObjects`) and checked where the commits' signatures are checked (this Mac's keys with the local scratch repository's git, or the SSH host's git and keys through `VerifyTags`).
- Where they are shown:
  - Details pane: a Tag line for each tag pointing at the commit (an annotated tag's name, tagger, date and subject with the signature; a lightweight tag is named as one) and the signature on each Merged Tag line, both read in the background with the rest of `commitExtras`. Clicking the signature shows the same popover as a commit's, with the tag's name, "Tagger email" and the tag's message.
  - Sidebar: a mark at the right of a signed tag (before the mark for remotes). Only visible tags are checked, 0.15 seconds after scrolling stops, 8 at a time (`tagSignatures`), and they are checked again when refs change (a tag may have been made again; the core's remembered results make this quick). The tooltip gives the wording and explanation.
  - History's ref labels stay as they are. CLI: `amonhen refs --verify` adds the result to each tag (`signed` and `signature` with `--json`), and `amonhen show` prints the commit's signature and the lines of its tags and merged tags with theirs (`signature`, `tags` and `mergedTagSignatures` with `--json`).
- Measured on linux (all 949 annotated tags signed): one tag takes 25–30 ms (git and gpg), so all of them would be about 25 s one at a time and 4 s with 8 at a time; the 8 newest take 0.07 s with the CLI. Reading every tag object to tell whether it is signed takes 0.38 s.

### Mailmap

- People are shown by the names and emails in the mailmap (`.mailmap` in the working tree, `HEAD:.mailmap` in a bare repository, `mailmap.blob`, `mailmap.file`, read in git's order with gix), as `git log` does. git's `log.mailmap` turns it off (on by default); Amon Hen has no setting of its own, and the Author and Signing page has a switch for it and a row for `mailmap.file` at both levels. Blame always maps, as git does (it reads `git blame --porcelain`).
- Commits keep the recorded names (`CommitText` points into the commit, now with the author's email too); the core maps them when it shows them (`Repository::mailmap`, `amonhen_model::Mailmap`). So changing the mailmap rereads only the rows, and the History cache is not rebuilt.
- It is read where the repository is (`GitBackend::mailmap`): locally by gix, which keeps it and checks with a few `stat`s whether its sources (the files and the config files, and the blob's object) changed; through the daemon or on an SSH host, from that side (`Request::Mailmap`, asked again after a change notice or 5 seconds, with the fingerprint so an unchanged mailmap comes back empty). The FE compares `mailmap_fingerprint` when the repository changes, and reloads the rows and details if it changed.
- History rows: the author column points into the commit unless the mailmap changes the name, and then into one buffer of mapped names per chunk. Details (`commitInfo`): the mapped author and committer, plus `recordedAuthor` / `recordedCommitter` when they differ; the details pane shows the recorded one under the name ("Recorded: …"), and signatures are checked against the recorded committer email. File History maps in the core too (`%an`/`%ae` from git, since `%aN` ignores `log.mailmap`).
- Search: `author:` (and words without a field) match the mapped name or the recorded one, wider than git's `--author`, which matches only the mapped name. The search index keeps each recorded person (name and email) once, rows point to them, and a term is matched per person, so the mailmap costs one lookup per person, not per row.
- Measured on linux (1.48M commits, a mailmap of 1008 lines; `crates/core/benches/authors.rs`), before → after: 60 History rows 365 → 382 µs, `author:torvalds` 6.6 → 6.7 ms, `author:"tejun heo"` 5.6 → 6.4 ms, `fix memory leak` 63 → 64 ms, commit details 17 → 24 µs, building the search index 1.37–1.49 → 1.46–1.50 s.

## Multi-platform

### GitBackend

`git` cannot be launched on iOS / Android, so git operations are abstracted behind a trait and swapped.

| Implementation | Use |
| --- | --- |
| `GixBackend` | Reading on all OSes. Writing is also moved over, starting with the operations gix supports |
| `CliBackend` | Writing on desktop (rebase, merge, push). Correctness first |
| `Git2Backend` (libgit2) | Fills in the writes gix does not yet support on mobile (merge, push, etc.) |
| `RemoteBackend` | Through the shared daemon or on an SSH host (`crates/remote/src/client.rs`): asks the other side, which runs its own backends |

As built, reading and writing are two traits. `GitBackend` (`crates/model/src/backend.rs`) reads and is implemented by `GixBackend` (`crates/backend-gix`) and `RemoteBackend`. Writing, the network and what else needs git are `Operations` (`crates/model/src/ops.rs`), implemented by `amonhen_backend_cli::Git`, which spawns `git` (the role planned for `CliBackend`, which does not exist under that name), and by `RemoteOperations` through a daemon. `Git2Backend` was not built.

Non-interactive rebase is also implemented per backend: on desktop by injecting the todo through `GIT_SEQUENCE_EDITOR`, on mobile by re-stacking commits with gix / libgit2.

### Platform

Implemented by the FE and passed to the core. (Not built as planned: the `Platform` trait in `crates/platform` has only `waker` and `cache_dir`, and nothing implements or calls it.)

| Feature | macOS / iOS | Windows | Linux | Android |
| --- | --- | --- | --- | --- |
| Waking the main thread | DispatchSource | `PostMessage` | GLib main loop | Looper / Handler |
| File watching (notify) | FSEvents | `ReadDirectoryChangesW` | inotify | inotify |
| Credentials | Keychain | Credential Manager | libsecret | Android Keystore |
| SSH | The OS's ssh / russh (iOS) | The OS's ssh | The OS's ssh | russh |
| Storage location | `~/Library/Caches/<bundle ID>` etc. | `%LOCALAPPDATA%` | `$XDG_CACHE_HOME` | The app's cache directory |

How these work as built:

- Waking the main thread: callbacks come on the core's or the watcher's threads, and each FE moves to its main thread itself ("Change notifications").
- File watching: `amonhen-watch` (notify), used by the FEs directly.
- Credentials: git's own credential helpers. When git or the ssh it runs asks for a password or passphrase, `amonhen-backend-cli` points `GIT_ASKPASS` and `SSH_ASKPASS` at the FE's dialog passed in `AMONHEN_ASKPASS` (the macOS app's `amonhen-askpass`, the GTK4 app's `--askpass`).
- SSH: the OS's `ssh` (and `scp`), run by `crates/remote` with a shared connection (ControlMaster); `AMONHEN_SSH` replaces it.
- Storage location: chosen by `amonhen_remote::local::cache_dir`, the same for the app, the CLI and the daemon (`~/Library/Caches/io.github.fukusaka.amonhen`, `%LOCALAPPDATA%\amonhen\cache`, `$XDG_CACHE_HOME/amonhen`).

### Bindings

- The C ABI (header generated with `cbindgen`) is the foundation for everything. Paths that need speed (row data, graph, notifications) go through it.
- UniFFI generates typed APIs for Swift (macOS / iOS) and Kotlin (Android). (Not built: operations go through the C ABI as JSON commands (`amonhen_command`, the core's `run_json`), and AmonhenKit wraps the rest in Swift by hand.)
- Linux (gtk-rs) and Windows (if the UI is also Rust with windows-rs) use it directly from Rust.

## History graph

### Layout (Rust)

- Read parents and generation numbers from commit-graph. Messages and authors are fetched later, only for visible rows.
- Lay out incrementally from newest, and display as soon as the first screenful is ready. Every 4096 rows, the lane state is saved as a checkpoint.
- When new commits are added, recompute from the top and stop once the state matches a checkpoint.
- The first-parent trunk is fixed to lane 0. Colors are decided by the branch's origin rather than the lane number, so they do not change with scrolling or recomputation.
- Long lines are not split per row but held as a single span (`row_start..row_end`). Lines in the visible range are looked up in O(log n) with a span index.

### Drawing (Metal)

- Dots, lines, curves and label backgrounds are drawn as quad instances in a single draw call. Shapes are drawn with SDFs in the fragment shader and antialiased analytically.
- Instances for the visible range ± a few screens are kept on the GPU, and scrolling only changes the offset in the constant buffer. (Not built, left for later: each frame the instances are built again for the visible rows only, a few KB, into one of three buffers used in turn so the GPU never reads one being written.)
- The graph and text are drawn and presented on a render thread of their own (`HistoryRenderThread`): the main thread hands over the instances, and only that thread takes drawables, encodes and presents. Presents do not wait for Core Animation (`presentsWithTransaction` off) or queue for the refresh (`displaySyncEnabled` off). `CAMetalLayer.maximumDrawableCount = 3`; with 2, fast scrolling at 120Hz waited for drawables. Measurements are in the measurement log.

### Input

- Receive `scrollWheel` directly, and draw at the position predicted for display time from the event timestamp and velocity. Momentum follows `momentumPhase`. (Not built: scrolling is the standard `NSScrollView` and `NSTableView`'s, momentum included; the Metal layers follow the clip view's bounds and draw at the current position.)
- Hit testing is O(1): row = `y / row height`, lane = `x / lane width`. (As built, rows are found by the table (`row(at:)`, fixed row height); lanes have widths of their own under the fisheye (`GraphRenderer.laneX`), and nothing is hit-tested by lane.)

### Presentation refinements

- Draw the trunk thick and branches thin.
- Emphasize the ancestor path of the hovered commit and fade the rest (ancestry is computed in Rust as a bit set and passed to the GPU as a single texture). As built: on the selected commit, not on hover (too heavy for every hover), computed only as far as the rows drawn (`LineageWindow`, see the measurement log), and applied as an alpha on each instance rather than through a texture.
- A mode that focuses on a branch, folding of merged branches. Built as filtering History to a ref's history (clicking a ref) and folding (`crates/core/src/fold.rs`).
- When there are many lanes, compact unused lanes and widen the area around the hover position with a fisheye. As built, the fisheye follows the visible range rather than the hover position (`crates/core/src/lanes.rs`; see the measurement log).
- Show uncommitted changes as a dotted virtual node at the top, stashes with a dedicated shape, and ahead / behind spans with distinct colors. (Not built.)
- When the layout changes, match old and new by commit ID and animate by interpolating positions in the vertex shader. (Not built as such: the lanes' positions and the graph column's width move over about 0.15 seconds when the visible range changes, interpolated on the CPU.)
- Draw the graph's density (commit frequency, branch activity) on the scroll bar. Built as a band at History's right edge (step 13).

## Diff view

- Do not use `NSTextView`; draw with Metal from the start. The text drawing machinery is shared with History labels.
  1. Leave text layout to Core Text's CTLine (Japanese, ligatures and font fallback at the same quality as the OS).
  2. Extract glyph IDs, positions and fonts from CTRun.
  3. Rasterize only unregistered glyphs with `CTFontDrawGlyphs` and add them to the atlas (the same rendering as the OS, so the look matches). Emoji go into a separate color atlas.
  4. Draw each glyph as one quad instance, in a single draw call. Horizontal positions are rounded to 1/4 pixel.
- CTLines are cached by "generation + line number", and scrolling, as in History, only changes a constant offset. As built, laid-out lines are kept per row of the diff shown (dropped when the diff or the screen's scale changes), and each frame writes the visible rows' glyph instances again, as History does.
- File contents share the `Arc<[u8]>` decoded by gix across diff computation, highlighting and display.
- Text selection, copy, search, the right-click menu and hunk / line-level staging are implemented by our own code.
- **Partial clone: fetch only when asked.** A partial clone exists so that file contents stay on the remote until they
  are wanted, so the screens that read contents never fetch on their own (git itself fetches whatever a command
  touches, which made opening History fetch the parent's version of every file in the selected commit).
  - The core checks what is missing first (`GitBackend::missing_blobs`, which only looks), and nothing is fetched until
    the user asks. In a commit's diff, a file whose contents aren't here is left without a diff: its header carries
    `DiffRow::MISSING` (no lines, no line counts) while the other files show as usual, and the file list and the
    kind of change (M/A/D) come from the trees, which are here. The single-file reads (a file in All Files, its
    preview, an image) refuse with `MissingContents` (`errorKind` `missingContents` with `info.missing` in JSON).
  - The FE shows a band in place of the diff or the file, "The contents of N files aren't here yet", with Fetch; the
    button fetches exactly those contents in one go (`fetch_stacked_missing`, `{"op":"fetchContents"}`) and shows
    the diff again. It asks again for the next commit: fetching is never remembered as a choice, but what was fetched
    stays, so the same commit doesn't ask twice. There is no setting.
  - Only the reading screens are covered. Operations that write (cherry-pick, revert, rebase, merge and so on) need
    the contents and leave fetching to git, as before; so does the VSCode extension's git execution layer (without the
    engine). The CLI's `diff` and `show` fetch first, as `git diff` and `git show` do. Counting, then asking with a
    sheet, stays for what can't be bounded beforehand (`contents:` search, archives, bundles).

## Programs a repository sets

A repository can make git run programs: hooks in `.git/hooks`, and settings in `.git/config` such as
`core.fsmonitor`, `filter.<name>.clean`, `diff.<name>.textconv` or `gpg.program`. git doesn't copy them when cloning,
but a repository received whole (an archive, a shared folder) brings them along, and looking at its status or a diff is
enough to run some. So the macOS app and the CLI hold them until the user allows them.

- **Opening never waits.** The repository opens at once with its programs held. When there are any, a band under the
  toolbar says how many, and Review… lists them: when each runs, what it is and where it's written. The default button
  keeps them held. Repositories opened before are treated the same as new ones.
- **Looking works while they are held; writing asks.** git gets settings that cancel each program (`GIT_CONFIG_COUNT`,
  or `-c` before git 2.31), no hooks, and `--no-ext-diff --no-textconv` for diffs. Operations that write or use the
  network are refused (`errorKind` `programsHeld`), because going on without the programs would skip a hook's checks
  or a file's conversion; the app then shows the same sheet, and allowing there continues the operation. Automatic
  fetching waits silently. As filters are held too, a file can look changed when it isn't.
- **What counts** (`crates/backend-cli/src/held.rs`): settings in the repository's own files, including what they
  include and `config.worktree`, its executable hooks, and the same inside its submodules. The user's global and
  system settings don't count, nor does exactly what `git lfs install` writes. The found settings are kept until one of
  the files changes; listing submodules reads the index only when it can contain one, so a repository of 90,000 files
  takes about 5 ms after a change of its index and under 0.1 ms otherwise.
- **The choice** is one per repository (its common git directory, so its worktrees and submodules share it) and isn't
  asked again when the settings change. It is kept in `~/.config/amonhen/allowed-programs.json` on the machine where git
  runs, never in the repository, and the app and the CLI share it. Repository Settings > Hooks · LFS has the switch to
  take it back, and `amonhen programs` lists, allows and revokes. A paired device can't change it. A repository that had
  no programs is allowed when the user adds one from Amon Hen (Create Hook…, a setting).
- **Only front ends that can ask hold programs.** The front end says so when it starts (`set_asks`,
  `amonhen_set_asks_programs`, `asksPrograms` in `hello`), and each request carries it to the shared daemon and to SSH
  hosts. The GTK4, Windows and iOS apps and the terminal front end don't have the sheet yet and run programs as before.
  The VSCode extension leaves this to VSCode's Workspace Trust.
- `gh` and the AI CLIs, which run git themselves, get the same cancelling settings in their environment.

## Window background and themes

The macOS app's look of the window as a whole is a setting (Settings > Theme), with a per-repository override kept in the
bookmark (the repository list's context menu, Window Background…).

- **Three independent choices.** Showing what is behind the window, a background image and a toolbar tint are set
  separately, since each is a different thing to the user. An earlier version split the setting into "where the
  background shows" and "what it is" (behind the window or an image), which was hard to follow.
  - **Window Transparency.** See through in (`style`): Nowhere (Standard), Sidebar and Toolbar, or Whole Window, with
    Transparency (`transparency`, 10–90%) and Blur (`blur`, 0–100%). The place applies only to this.
  - **Background Image** (`image`): Position (fill, or a corner) and Transparency (`imageTransparency`, 50–95%).
  - **Toolbar**: a tint color and its strength. On macOS 26 the toolbar's glass buttons don't take the band's color
    and look dark on it, so there each item also gets the color through its own glass (`style` prominent with
    `backgroundTintColor`, the same color and strength). macOS 27 shows the band through the glass, so it is left as it
    is.
- **Where.** Nowhere (Standard) is macOS's standard window: the glass sidebar runs to the top of the window with the
  Sidebar and Repositories buttons over it, the toolbar sits over the content in the content's color, and the lists,
  diffs and commit form share one opaque color (`textBackgroundColor`). Before, each pane kept its own color, and the
  window color (tinted by the wallpaper when that setting in Appearance is on) sat next to the neutral diff, so four greys stood side by side.
  Sidebar and Toolbar lets what is behind the window show through the sidebar and toolbar only, and gives the lists and
  diffs one opaque color, so reading areas never show through. Whole Window lays one layer under everything and has the
  panes paint nothing. The layer is `textBackgroundColor` at 1 − Transparency. In every case, the colors of changed
  lines and selections stay opaque, and the layout is the same as Nowhere's.
- **Blur.** WindowServer blurs the window through the private `CGSSetWindowBackgroundBlurRadius` (radius = Blur × 50),
  the way terminal emulators do it. It has no tint, so Transparency is exactly how much shows through. Both functions
  are looked up at run time (present on macOS 26 and 27); if they are missing, the window shows through without blur.
  `NSVisualEffectView` was tried first, but its materials are tinted and nearly opaque, so 90% hardly looked
  transparent, and fading the material weakened the blur.
- **Structure.** `BackdropHostController` holds the window's content: under it the layer, over it the image and a band
  at the toolbar's height for its tint. The content extends under the toolbar (`fullSizeContentView`) in every style,
  the window title is hidden (the repository's name is in the toolbar), and the panes' scroll views, tables and text
  views stop drawing their backgrounds (remembered, and put back for the sidebar in Nowhere). Nowhere keeps the glass
  sidebar item; the toolbar's `sidebarTrackingSeparator` puts the first two buttons over the sidebar, so it is at least
  240 pt wide. The see-through styles use a plain split item instead, because the macOS 26 glass sidebar does not show
  what is behind the window. The pages leave the toolbar's height at their top (the safe area, which also follows the
  tab bar). The diff's Metal layer clears to the layer's color, or to transparent for one layer. The merge editor's own
  window takes the background of the repository window it was opened from. The other windows in the repository tabs'
  group (Blame and File History, a repository being connected, and Repositories) take the same shape through
  `BackdropTab`, so switching tabs does not change the look: Blame and File History follow the repository window they
  were opened from, a connecting tab its repository's setting, and Repositories the app's setting. They keep their
  window titles.
- **Image.** It is laid thinly over the whole window, on top of the lists and diffs, and never takes clicks. It fills
  the window (cropped to keep its aspect) or sits at its natural size in a corner, shrunk to fit.
- **Cost.** A see-through window is composited by WindowServer with what is behind it. From a scroll step to the frame
  being presented (p50 / p95, `--measure-scroll`, release build on macOS 26): Nowhere 2.9 / 14.7 ms, see-through
  without blur 9.9 / 13.8 ms, Blur 40% 12.9 / 18.5 ms, Blur 100% 13.2 / 18.5 ms. Seeing through already exceeds the
  8.3 ms frame and blur adds about 3 ms, so Nowhere is the default and the cost is paid only by choosing it.
- **Syntax colors.** A theme is chosen for the light and the dark appearance separately: System (the system colors
  used so far), seven built-in themes (Solarized, Gruvbox, Tomorrow, Nord) or a VSCode color theme. A VSCode theme is
  read from its JSON (JSONC comments and trailing commas, `include` merged up to 4 levels); each of the core's 14 kinds
  takes the color of the most specific TextMate scope in its list (for example `keyword.control`, then `keyword`), so
  the colors are close but not exact. Imported themes are kept in the app's settings.
- **Diff colors.** The same theme (Settings > Theme > Color Theme) also carries the diff's colors: the added and
  removed lines and words, the hunk header, and a conflict's Current, Incoming, Base and marker lines. The merge
  editor takes its hues from the conflict colors. They sit in the theme's `colors` next to the syntax kinds, as
  `#rrggbbaa` under `diffAdded`, `diffRemoved`, `diffAddedWord`, `diffRemovedWord`, `diffHunk`, `conflictCurrent`,
  `conflictIncoming`, `conflictBase` and `conflictMarker`. The built-in themes give each its own green, red, blue,
  gray and orange at the standard colors' opacity. A VSCode theme gives `diffEditor.inserted*` / `removed*`
  (`LineBackground`, falling back to `TextBackground` as VSCode does) and `merge.*ContentBackground`. A color a theme
  lacks keeps the standard one, and Use standard colors for diffs keeps them all standard while syntax colors still
  follow the theme.
- **GTK4.** The same settings under the same keys (`gtk.ini`, and the bookmark's `backdrop`), applied with CSS: each
  window gets a class of its own, the window itself draws the layer, and the header bar, tab bar, sidebar and pages are
  made transparent or opaque by style. In Nowhere only the pages change: they share `@view_bg_color`. The header is
  split the GNOME way, so the sidebar runs to the top as on macOS: a header bar over the sidebar (window controls on
  the left, the Repository menu, and the toolbar items before the sidebar edge, Sidebar and Repositories by default)
  and one over the content, with the tab bar under the content's header only. The part over the sidebar follows the
  sidebar's width and color (`@sidebar_bg_color`); with the sidebar hidden it is only as wide as its buttons and the
  tab bar spans the window. The sidebar edge is an entry in the toolbar order (macOS's `sidebarTrackingSeparator`),
  added after Sidebar and Repositories to orders saved before it, and Customize Toolbar moves items across it. The
  sidebar is at least 240 px wide, as on macOS. The image is a `GtkPicture` laid over the
  window's content (`backdrop::host`, which takes no clicks; cover, or its natural size in a corner, shrunk to fit).
  The front tab's header bar sits at the top of that content instead of being the window's titlebar, so the image
  covers it too, as it covers the toolbar on macOS.
  A window shows the background of its front tab's repository; the merge editor's own window follows the window it was
  opened from. A see-through window needs a compositor (`gdk::Display::is_composited`; without one it stays opaque).
  GNOME cannot blur what is behind, so Blur is kept only to share the record with the macOS app and is not shown in
  Settings. On GNOME's Wayland session the presentation time did not change with any combination (`--measure-scroll`,
  3000 commits: p50 33.3 ms, two frames, for Nowhere, see-through in either place, the image, and both; the main
  thread 1.4–1.6 ms per frame), since the compositor composites every window either way.

## Rewriting operations and stacked branches

A rebase and the History edits (reword, squash, fixup, drop, edit, split, move) rewrite commits. A branch whose tip is
among those commits (a branch stacked under the current one) either moves with them or stays on the old commits. Amon
Hen leaves that to git's own setting and shows what will happen before anything changes, because both outcomes rewrite
or split history in ways that are hard to see afterwards.

- **Setting.** git's `rebase.updateRefs`, at two levels: the user (`--global`, in Settings) and the repository
  (`--local`, in the repository's Settings page). Unset means git's default (off). Amon Hen has no default of its own
  and no per-branch setting, so a `git rebase` in a terminal behaves the same way. Each field shows the value in
  effect and where it comes from.
- **Older git.** Moving the branches needs git 2.38. With an older git (the SSH host's git for a repository there),
  the fields are disabled and say which version is needed and which one was found, and the preview says the branches
  stay where they are.
- **Preview.** A core command (`rewritePreview`) takes a rebase onto a revision or a History edit, and returns:
  - the commits that are rewritten, from their old place to the new one;
  - the branches that move, and where to;
  - the branches left behind, and why (the setting is off, git is too old, or the branch is checked out here or in
    another worktree);
  - the upstream of each of those branches, and whether it has commits being rewritten (then pushing the branch
    afterwards needs a force push; an upstream that has only older commits does not);
  - the conflict forecast (`predictMerge`; for a rebase, an estimate).

  It does not touch the worktree, the index or any ref. The CLI shows the same (`--json` too).
- **Confirmation sheet.** Always shown before a rebase (from the menu, the sidebar's context menu or a drag) and before
  a History edit, since they rewrite commits. It draws the commits before and after side by side, with History's own
  graph drawing (lanes, dots, labels, subjects):
  - rewritten commits are dimmed before and highlighted after, so A → A′ can be followed;
  - the labels of the branches that move are drawn moving;
  - the labels of the branches left behind stay on the old commits, with the reason;
  - for a pushed branch, `origin/<branch>` stays on the old commit;
  - labels that don't fit on a commit's line wrap onto the lines below it (the subject too, when little room is
    left), up to three lines; the rest are gathered into a "+n" label whose tooltip lists them, and only a single
    label wider than the column is shortened. A drawing taller than 360 pt scrolls inside itself;
  - the conflict forecast goes underneath.

  A checkbox, "Also move the stacked branches", starts from the setting and applies to this operation only
  (`--update-refs` / `--no-update-refs`, or the `update-ref` lines in a History edit's todo). It is disabled when git
  is too old, and the drawing follows it as it is switched.
- **Afterwards.** The result says which branches moved and which stayed, and one Undo puts them all back.
- **Checking the result.** Range Diff (ux.md section 5d) compares a branch with its version before the rewrite, as
  `git range-diff` does, so a rebuilt stack can be checked commit by commit. The core's `previousVersion` finds that
  version in the branch's reflog (rebases done in a terminal too), and `rangeDiff` runs `git range-diff` (2.19 or
  later, below the minimum of 2.23) and reads its output into pairs with full commit IDs.
- **Repository Settings.** It moves from a sheet (⌘;) to a Settings page in the sidebar's Workspace, beside Working
  Copy, History, Stashes and Reflog. ⌘; opens that page.
- **No default of its own.** Amon Hen does not turn `rebase.updateRefs` on by itself: a rebase runs as `git rebase`
  does with the same setting, and a History edit keeps the `update-ref` lines in its todo only when the setting is on
  and git is 2.38 or later.

## Previewing graph changes

Every operation that changes the commit graph shows, in its confirmation sheet, the graph before and after side by
side, drawn as the rebase sheet draws it (History's lanes, dots, labels and subjects). Commit, Amend and Fetch are left
out: they have no confirmation, and adding one only for a drawing would slow them down.

- **Moving a ref.** Push, Force Push and Reset move one ref from one commit to another. A core command
  (`movePreview`, with `from`, `to` and optionally the branch) returns the commits only `to` reaches (gained), the
  commits only `from` reaches (taken off), where they part, the branches on them, the number of files that differ, and
  how many of the taken-off commits the branch's upstream already has. It reads only the History. The CLI has it too
  (`amonhen run`).
- **Drawing.** Gained commits are on the left lane and taken-off ones on the right, joining where they part; with only
  one kind there is one lane. The moving ref's label is filled, at its commit now and at the destination after. After
  the move, gained commits are highlighted and taken-off ones are hollow, with a note: red "removed from
  `origin/<branch>`" for a push that replaces commits, grey "taken off" for Reset (they stay in Reflog).
- **Long runs and old forks.** A run longer than six commits shows its newest three and its oldest two, with "and N
  more" between them, and the lane is dashed across what is left out, so the commits just after the fork still show.
  When both sides have commits, the fork point says how long ago they split off ("split off 3 mo. ago"). The rebase
  drawing does the same for the commits it moves and for those on the new base.
- **Push and Force Push.** The drawing sits at the top of the Push sheet, above the commit list. `origin/<branch>`
  moves to the local tip.
- **Reset.** Under the drawing, Soft, Mixed and Hard say where the difference from now goes (staged, in the working
  tree, or gone with Undo to bring it back). When the upstream has commits the reset takes off, the sheet says that
  pushing afterwards needs Force Push.
- **Merge and Pull.** A core command (`mergePreview`, with `theirs`, optionally `ours` and the fast-forward setting:
  `merge.ff`, or `pull.ff` for Pull) answers that there is nothing to merge, that it is a fast-forward (with the
  `movePreview` answer, drawn as a move), or gives both sides since the fork, the fork point and git's subject for the
  merge commit. The drawing puts the current branch on the left lane and the other side on the right; after, a merge
  commit drawn as a dashed dot sits on top, joined to both tips, and the branch's label moves to it. Pull draws the mode
  chosen in its sheet (a merge, a rebase with the rebase drawing, or a fast-forward), keeping the sheet's height when
  the mode changes; a mode that can't run draws nothing.
- **Cherry-pick and Revert.** A core command (`pickPreview`, with `oids` and `revert`) gives the current tip and its
  parent, and the subjects of the commits it will make. After, those commits are dashed dots above the tip (with ′ for
  a cherry-pick, `Revert "…"` for a revert), and the branch's label moves to the top one.
- **Fast-forward, delete, Undo and patches.** Fast-forwarding a branch that isn't checked out is a move to its
  upstream. Deleting a branch with commits nowhere else uses `deletePreview` (`branch`, `against`: the current branch or
  the upstream it was compared with), a move to where they part: those commits are hollow red "goes with the branch",
  and the branch's label is gone after. Undo draws the move of the current branch (or the first branch it moves) from
  `undoPeek`'s `moves`; a destination that no ref reaches any more is followed through its parents until it joins the
  History, and those commits are drawn hollow "only in Reflog" before. Applying patches with `git am` draws the
  patches' subjects as new commits above the tip (`pickPreview` with `subjects`).
- **Showing the sheet.** The sheet is shown once the drawing is ready, not grown afterwards (on GNOME, a sheet that
  grows while it opens is left enlarged).
- **Octopus merge.** A core command (`octopusPreview`, with `theirs`) gives the current branch's commits since all of
  them part, and for each one merged its tip and how many more commits only it has. The drawing gives each one a lane
  of its own in the sheet's order (up to four, then "and n more branches"), with its tip and its count elided; after,
  the dashed merge commit on top joins every tip. Reordering the list reorders the lanes.
- **History edits.** Apply Changes first shows a confirmation with the drawing (`rewritePreview` with an edit gives
  `editDrawing`: the commits rewritten and the commits that result, both newest first and elided when long, and the
  commit below that stays). Before, dropped commits are hollow red "dropped", and combined, reworded and stopping
  commits say so; after, the resulting commits have ′, a combined one is a single row saying how many it holds, and a
  reworded one shows its new subject. An edit across merges can't be drawn and applies without the confirmation, as
  before.
- **Not drawn.** Subtree pull and split: the commits a pull brings aren't known before it fetches, and split makes a
  new history only when it runs.

## Patches

- Saving commits as patches is `git format-patch`; applying them is `git am` for mail (format-patch's files, an mbox,
  an .eml) and `git apply` for a plain diff. The core reads a patch only to show what it changes and which files it
  touches (`crates/core/src/patch.rs`); git applies it.
- The patch files stay on the machine that runs the core (the Mac for the app, the extension host for VSCode). The
  backend gets their contents on stdin, and for format-patch writes into a temporary folder in the git dir and hands
  back the files, so git still names them (`format.filenameMaxLength` and the like). The same works through the
  daemon and over SSH.
- Defaults follow git: one file per commit (one mbox is a choice), `am.threeWay` for am, the working tree only for
  apply. The rest of format-patch (numbering, recipients, sign-offs) is left to `format.*`.
- A `git am` in progress is its own sequence (`rebase-apply/applying`; it used to be taken for a rebase). When a patch
  doesn't apply without 3-way, Retry with 3-Way Merge applies `rebase-apply/patch` with `git apply --3way` (close
  to `git am -3`, which merges with a fake ancestor tree instead, so renames can come out differently) and continues if it is clean. The core notes the retried patch in `rebase-apply/amonhen-retried`
  (git removes it with the folder when am ends) rather than in git's `rebase-apply/threeway`, which would switch the
  later patches to 3-way too.
- Undo: am is one entry, held while it is stopped and recorded when it finishes (Abort leaves none). An applied diff
  is recorded by the files it touches; the index is not put back.
- format-patch is given the commits with `--no-walk=unsorted` and `--max-count` (in reverse, since it writes them in
  reverse; without a count, one commit would mean `<rev>..HEAD`), all in git 2.23.

## Archives

- Exporting a commit's files is `git archive` (zip, tar or tar.gz, with `--prefix` and paths), so `.gitattributes`
  (`export-ignore`, `export-subst`) and `tar.<format>.command` work as in git. tar.gz uses git's own gzip from git
  2.38 and the `gzip` command before; zip and tar need nothing else. All of it is in git 2.23.
- As with patches, the file is written on the machine that runs the core: the backend returns the bytes of
  `git archive` (its standard output), and the core writes them (`{"op":"archive"}`). Through the daemon and over SSH
  the bytes come back in one frame, so an archive over 1 GB is refused before it is sent, saying to choose a folder or
  run git archive there.
- In a partial clone `git archive` fetches the missing contents itself, and not only those of the chosen folders: to
  read `.gitattributes` it loads the commit's whole tree into an index, which fetches every missing content of the
  tree (from git 2.33 in one go, before that one at a time). From git 2.41 the backend avoids that: with folders
  chosen it runs `git --attr-source=<rev> archive --worktree-attributes`, which builds no index and reads
  `.gitattributes` from the same commit's tree, so the archive is the same as git's default. It then reads only the
  chosen folders and the `.gitattributes` of the folders above them. The backend counts what will be read first
  without fetching (`rev-list --objects --missing=print --no-walk <rev>` gives the missing blobs of that commit's tree;
  `ls-tree -r` narrows them to the chosen folders and those `.gitattributes`, or not at all before git 2.41 or when
  no folder is chosen), the app asks before fetching (`{"op":"archiveContents"}`, up to 50,000), and the backend
  fetches them in one go (`fetch --filter=blob:none --stdin`, as for diffs; from git 2.29, and before that git
  fetches them one by one).
- The folder to export is chosen from the exported commit's tree (`{"op":"treeFolders","rev":…}`, the same chooser as
  sparse checkout).

## Bundles

- Saving commits in one file is `git bundle create - <refs> ^<bases>` (HEAD, `--branches` and `--tags` when no refs
  are given); git can clone or fetch from the file. As with archives, the backend returns the bytes and the core writes
  the file on its own machine (`{"op":"bundle"}`), and over 1 GB is refused before sending through the daemon or SSH.
- `{"op":"bundlePreview"}` counts the commits (`rev-list`), and before writing:
  - In a shallow clone, git writes a bundle whose commits reach the shallow boundary, and `git bundle verify` even
    calls it complete, but the clone made from it is broken ("Failed to traverse parents"). The core refuses when a commit in the
    range is in `.git/shallow` and has parents (a root kept there after deepening to the start doesn't count); a base
    inside the fetched history works.
  - In a partial clone git fetches each missing content one at a time. The missing ones are counted
    (`rev-list --objects --missing=print`), the app asks, and they are fetched in one go first, as for archives.
- Cloning from a bundle file is `git clone <file>` (the Clone sheet and `amonhen clone` take the file as the URL). The
  backend reads the bundle's header itself, without git (`bundle_info`: `# v2`/`# v3 git bundle`, `@` capabilities,
  `-<id>` prerequisites, `<id> <ref>` refs, a blank line, then the pack):
  - a bundle of a few branches has no HEAD and git would clone it without checking anything out, so `-b` picks main,
    master or the first branch unless one is chosen;
  - a bundle with prerequisites can't be cloned (git stops with "remote transport reported error"), so it is refused
    with the reason;
  - `--filter` and `--depth` are ignored by git for a bundle, so the sheet turns the Download choice off.
- Fetching from a bundle (`{"op":"fetchBundle"}`) reads the file on the core's machine and sends its bytes to the
  backend, which writes them to a temporary file in the git dir and runs `git fetch --no-tags <file>
  +refs/heads/*:refs/remotes/<name>/*`; so it works over SSH and through the daemon (over 1 GB is refused before
  sending). `{"op":"bundleCheck"}` reads the header and asks the backend which prerequisites are missing
  (`rev-parse --verify <id>^{commit}`), so the app stops with the reason instead of git's "lacks these prerequisite
  commits". The name must be a valid ref part and not an existing remote's, so a remote's tracking branches are never
  overwritten; tags are left out so no tag is replaced.
- `bundle create -`, `clone -b`, `fetch <file>` and all of the above are in git 2.23.

## Submodules

- What a submodule is like (`{"op":"submodules"}`) is read from `.gitmodules` (`git config -f .gitmodules -z
  --list`; the name, path, URL and branch to follow) and from `git status --porcelain=v2` for the submodule paths:
  the `S<C><M><U>` field (another commit than the one recorded, modified tracked files, untracked files) and `u`
  lines (in conflict). A submodule is checked out when its path has a `.git`. `git submodule status` isn't used: run in
  the background, a `submodule add` running at the same time once failed (status itself only reads the index and takes
  no lock, so the cause is not known).
- `{"op":"changeSubmodule"}` adds (`git submodule add`), removes, sets the URL (`set-url`, git 2.25; before that,
  `.gitmodules` is written and synced), sets the branch to follow (`set-branch`) and syncs URLs. Removing is
  `deinit -f` then `git rm -f`; `.git/modules/<name>` is kept as git does unless `deleteGitDir`, since it holds the
  submodule's commits and stashes, pushed or not. `git rm` refuses when `.gitmodules` has unstaged changes, so the
  core refuses before deinit rather than stop halfway.
- `{"op":"updateSubmodules"}` is `update --init`; git's defaults (the recorded commit, nested submodules left alone)
  stay the default, with `recursive` and `remote` as choices. Clone checks out submodules only when asked
  (`--recurse-submodules`).
- `RemoteChange` and `SubmoduleChange` are internally tagged (`kind`) for the JSON commands, which postcard can't
  read, so they cross the daemon and SSH as JSON strings (`wire::Tagged`).

## Subtrees

- `git subtree` is contrib and some builds of git leave it out, so `{"op":"subtrees"}` first asks whether it is there
  (`git subtree -h` prints its usage; exit codes differ between versions) and the apps offer subtrees only then.
- The list comes from HEAD's history: commits with `git-subtree-dir:` (written by add and by squashed pulls; a plain
  pull's merge has none), newest first, keeping folders HEAD still has (`ls-tree -d`). Reading every commit is slow
  in a large repository, so the backend keeps the HEAD it read and the folders in `<git dir>/amonhen/subtrees` and
  next reads only `<old>..HEAD`, or everything again when HEAD no longer descends from it.
- `{"op":"subtree"}` runs add, pull, push and split. Add and pull are `git subtree add|pull --prefix=<dir>
  [--squash] -- <url> <ref>`; a pull that conflicts stops like a merge. On success the URL, ref, squash and push ref
  are remembered in the repository's config (`amonhen.subtree.<dir>.url`, `.ref`, `.squash`, `.pushRef`), so the
  sheets and `amonhen subtree pull <dir>` start from them; squash is off unless chosen, as in git. Add, pull and
  split (a new branch) are recorded for Undo.

## Speed targets and measurement

| Item | Target |
| --- | --- |
| Launch and show History | A few ms (with persistent cache) |
| Full layout of 1.3M commits (linux) | Around 100 ms in the background |
| Data transfer to the GPU while scrolling | One constant (not reached: the visible rows' instances, a few KB, are written each frame) |
| Draw calls per frame | 1 for History (now 2: the graph and the text are layers of their own, one draw call each) |
| From input until the GPU finishes drawing | Within 8.3 ms (display is a further 2 frames later due to WindowServer compositing) |
| Cost of the Rust–Swift boundary | Under a µs per frame |

- Measurement uses criterion for Rust and `os_signpost` + Instruments for Swift. As built, Rust also has examples under `crates/*/examples`, and the app measures itself: `--measure-scroll` and `--measure-select N`, with the time per step within a frame (`FrameProfile`).
- Always measure from the input event timestamp to the display time from `MTLDrawable.addPresentedHandler`, and show it in the debug display (`--show-latency` shows it under the window's title).
- CI uses linux- and chromium-scale repositories to detect regressions in launch time, dropped frames and input latency. (Not built: CI does not run them; the measurements in the log below are taken by hand.)
- Confirm that `CFString`'s NoCopy really does not copy. `apps/macos/Tests` tests that for UTF-16 `CFStringGetCharactersPtr` returns the original array, and for ASCII that rewriting the original buffer changes the contents too. Short ASCII strings are turned into tagged pointers (characters embedded in the pointer value) by CoreFoundation, so they do not reference the buffer, but there is no heap allocation either, so this is fine.

### Measurement log

linux (1,485,021 commits, 952 refs, Apple Silicon, release build):

| Item | Time |
| --- | --- |
| Loading History (without commit-graph) | 2.5 s (`git rev-list --all --topo-order` takes 11 s) |
| Same (with commit-graph, measured on a copy made with `git clone --shared`) | 0.97 s (git takes 2.1 s) |
| Graph layout (671 lanes) | 0.23 s |
| Reload when starting points are unchanged | 9 ms |
| Reload after adding 1 commit | 139 ms |
| Open in the app and show History (with cache in the first, single-file format, 102 MB) | 18 ms (the current format: 9.8–11.6 ms to read and lay out the first rows in the core, see "History persistent cache") |
| Same (without cache) | 2.4 s |
| Main-thread work while scrolling p50 / p95 | 2.0 / 2.6 ms (0 dropped frames) |

What was fixed to get here:

- gix's topological-order walk read every commit twice, decoding objects again on the second pass (28 s). Now each commit is read only once (using commit-graph if present), commits at the same depth are read in parallel, and sorting is done in memory (`model::topo`).
- Sorting looked up a hash table three times, and with a 1.5M-entry table cache misses were heavy (0.91 s). Now the first 8 bytes of the object ID are used directly as the hash value (`OidMap`), and parents are converted to indices only once (0.22 s).
- Layout scanned all lanes on every row (1.0 s with 821 lanes). Now it keeps an index from awaited rows to lanes and a set of free lanes (0.18–0.23 s).
- When the starting points changed, the whole history was reloaded. Now it stops when it hits the previous History and adds only the new commits (`model::topo::extend`).

The 2.4 s for the first load without cache becomes about 1.2 s with commit-graph. Whether to run `git commit-graph write --reachable` in the background in repositories without commit-graph is chosen in settings (`writeCommitGraph`, off by default, since it writes into the repository's `.git`; a repository registered with `git maintenance` is left alone, since maintenance writes it every hour). It also writes the changed-path Bloom filters (`--changed-paths`) that speed up per-path history; git older than 2.27 does not know the option, so it writes again without it.

When the repository already has commit-graph, it adds only the commits the graph lacks as a new layer (`--split`; git merges small layers as they pile up), when the repository is opened and after a fetch or pull; with nothing new, git writes nothing (30 ms). Otherwise commits added after the graph was written are read from their objects, and searched by path without Bloom filters, until git's auto gc rewrites the graph. git 2.23, the oldest supported, knows `--split`. linux, with the graph written that many commits before the tip (a copy made with `git clone --shared`):

| Commits not in commit-graph | Adding them | Loading History | File History, first 100 (`kernel/sched/core.c` / `MAINTAINERS`) | `git rev-list --count` of those commits |
| --- | --- | --- | --- | --- |
| 17,180 (a merge window) | 1.7 s | 542 → 521 ms | 0.09 → 0.08 s / 0.12 → 0.06 s | 0.24 → 0.06 s |
| 98,901 (a year) | 13 s | 771 → 548 ms | 0.15 → 0.09 s / 0.13 → 0.07 s | 1.23 → 0.11 s |

Adding takes time in proportion to the new commits (1: 0.05 s, 1,526: 0.3 s, 5,212: 0.7 s), against 141 s for writing the whole graph again, so there is no threshold on the count.

File History (`fileHistory`) does not use `git log --follow`: with it, history simplification and the Bloom filters do not apply and every commit is walked. It walks with `git log --no-merges -- <path>` (without `--no-merges` when `merges` is set; git prints no file name for a merge, so the path at that point is added), and when the path was born by a rename or copy in the oldest commit (`git diff-tree -C`), it continues from that commit's parent with the old name. With `limit`, it passes the remaining count to each `git log` and returns `more`; the macOS File History tab first asks for 100 commits, then for all. Time of `amonhen run` for linux (as above, `git clone --shared`), against `git log --follow`:

| File | `--follow` | Now | Now, with Bloom filters | Commits (`--follow` / now) |
| --- | --- | --- | --- | --- |
| `kernel/sched/core.c` (renamed) | 86 s | 1.6 s | 0.74 s | 2,924 / 2,909 |
| `drivers/net/ethernet/intel/e1000/e1000_param.c` (renamed) | 28 s | 1.7 s | 0.48 s | 38 / 38 |
| `mm/page_alloc.c` | 13 s | 1.2 s | 0.52 s | 2,285 / 2,279 |
| `MAINTAINERS` | 10 s | 3.7 s | 1.4 s | 12,808 / 12,757 |
| `COPYING` | 9.5 s | 0.56 s | 0.25 s | 6 / 4 |

- Commits only `--follow` shows: changes on side branches that a merge dropped (reverted, or the same change on both sides), files of the same name in histories merged from another root, and changes made to the old name on branches merged after the rename. `--follow` also follows copies from files the commit did not change; this follows copies only from files the same commit changed.

Loading History (collecting starting points + topological-order walk, `crates/backend-gix/examples/walk.rs`, Apple Silicon, release build):

| Repository | Commits | gix | `git rev-list --all --topo-order` |
| --- | --- | --- | --- |
| android/development (without commit-graph) | 34,261 | 267 ms | 286 ms |
| Same (with commit-graph) | 34,261 | 31 ms | 111 ms |
| coreutils (without commit-graph) | 30,176 | 157 ms | 225 ms |

- Without gix's object cache enabled, it takes 1.3 seconds without commit-graph (64 MB set with `object_cache_size_if_unset`).
- With or without commit-graph differs by an order of magnitude. For repositories without commit-graph, suggest writing it, or make up for it with the core's own persistent cache.

Graph layout (`crates/core/benches/graph.rs`, synthetic history, criterion):

| Item | Time |
| --- | --- |
| Full layout of 100k commits | 9.4 ms |
| Full layout of 1M commits | 90 ms |
| First 60 rows of 1M commits | 1.3 ms |
| Recompute after adding 10 commits to 1M commits | 6.9 ms |
| Searching lines overlapping the visible 60 rows | 0.9 µs |

Scrolling the History screen (`AmonHen <repo> --measure-scroll`, 600 frames, 1.5 rows each, 60Hz display, release build):

| Repository | Main-thread work p50 / p95 | Until the GPU finishes drawing p50 / p95 | Until display | Dropped frames |
| --- | --- | --- | --- | --- |
| coreutils | 1.9 / 2.5 ms | 2.2 / 2.8 ms | 33.3 ms | 0 |
| android/development | 2.2 / 4.2 ms | 2.3 / 4.2 ms | 33.3 ms | 0 |

- Display takes 2 frames. In windowed display, WindowServer composites at the next vsync and it reaches the screen at the vsync after that, so the app side cannot shorten it. It did not change with or without `presentsWithTransaction` either, so the enabled setting was used at first, which lets the table and graph move in the same frame. Now the render thread below presents with it off and with `displaySyncEnabled` off (`presentImmediately`).
- History's graph and text are now drawn on one render thread (`HistoryRenderThread`, the way Chrome's compositor and Flutter's raster thread split the work): the main thread builds the instances and hands them over, and only that thread takes drawables, encodes and presents, without `presentsWithTransaction` and with `displaySyncEnabled` off so presents do not queue for the refresh. On linux at 40 rows per frame the main thread takes p50 2.5 ms (3.9 ms when presenting with the table) and a frame reaches WindowServer in p50 10.7 ms. That time is when WindowServer takes the frame, not when it lights up: only 7–42% fall on the 60Hz grid, against all of them when presenting with the table. Against a marker layer presented with the table, the graph and text appear together with the table, or one frame ahead of it in 18–27% of frames, never behind. Presenting immediately from the main thread instead made it wait for drawables (p50 13.3 ms per frame), and queueing presents for the refresh took 4 frames to reach the screen.
- The maximum (8–12 ms) was the moment of synchronously reading subjects for a new chunk. Reading in the background and prefetching the neighboring chunks brought it to p95 2.0 ms and max 2.6 ms.
- On linux (1.4M commits), with a 120Hz display and fast scrolling of 40 rows per frame, CPU drawing of the table cells (NSTextField) took about 60% of the CA commit, and only 532 of 600 frames were displayed (49 dropped frames). Using 3 drawables and drawing subject, author and date with Metal like the graph (the glyph atlas shared with the diff view, with per-row laid-out glyphs cached) gave 599 frames displayed (1 dropped frame), with main-thread work at p50 2.1 / p95 2.5 ms.
- Graph dots and lines are written into a GPU buffer every frame, only for the visible range (a few KB). Aligning the layout arrays to page boundaries, passing them with `MTLBuffer(bytesNoCopy:)` and changing only a constant while scrolling is for later.

The FE–core boundary (breakdown of `--measure-scroll`, `--measure-select N`, linux, release build):

| Item | Before | After |
| --- | --- | --- |
| Main thread during fast scrolling (40 rows/frame) p50 / p95 | 3.35 / 3.93 ms | 1.09 / 1.72 ms |
| From selecting a commit until the diff appears p50 / p95 (to distant rows of history) | 24.4 / 46.9 ms | 8.1 / 15.4 ms |
| From selecting a commit until the message appears p50 / p95 | 12.4 / 39.2 ms | 6.9 / 11.1 ms |

- Core calls (line search, lane positions, commit IDs) total 0.03 ms or less per frame. What was heavy was laying out rows with Core Text on the FE side; row text is now laid out on the same thread when the chunk is read in the background, and the main thread only looks up the atlas.
- Loading commit details itself (changed files 1.1 ms, diff 0.7 ms) is light; the delay was waiting. It no longer rereads refs from disk for each detail view (15–30 ms), prefetch chunks and highlighting have lower priority than details, loading starts without waiting for the main thread to draw, and the first file's diff is read together with the changed files.

Over the daemon (`cargo run --release -p amonhen-remote --example daemon_cost -- <amonhend> <repo>`, connected to a local linux as a child process; excludes SSH latency and bandwidth):

| Item | Time | Amount received |
| --- | --- | --- |
| First load of History | 2.4 s | 54 MB (local cache afterwards) |
| Reloading History (no change) | 29 ms | 19 KB |
| Chunk of subjects etc. (256 rows) | 3 ms | 502 KB |
| Changed files and the first diff | 3 ms | 127 KB |
| Subject search | 1.4 s | 1.37 GB |

- After reducing transfer (size on the wire): chunk 502 KB → 13 KB, changed files and the first diff 127 KB → 56 KB, subject search 1.37 GB → 5 MB. The first History load is 47 MB (commit IDs barely shrink), and afterwards only the difference from the local cache.
- Compression is LZ4 (`lz4_flex`, written purely in Rust) rather than zstd. zstd contains C code, which would require a C compiler for type-checking all targets and for static linking on Linux.
- The engine's location has the same shape on every machine: `${XDG_DATA_HOME:-~/.local/share}/amonhen/engine/<content hash>/amonhen` (versions can sit side by side, and the neighboring `engines` also holds the ones for other OSes and CPUs to send to SSH hosts), `current` points to the newest version, and `~/.local/bin/amonhen` points to `current/amonhen`. The app (in the background at every launch), `scripts/install-app.sh`, and people who extracted the tar.gz place themselves with `amonhen install`, repointing `current` if they are not older than the current `current` (`0.1.0` < `0.1.1-snapshot.N` < `0.1.1`). The shared daemon is started with the one `amonhen engine` prints (`current` if it is the same build, otherwise itself), so whichever FE starts first, it ends up as the same daemon (`crates/cli/src/install.rs`). Development builds of the app do not place it.
- What runs on the SSH host is the engine (`amonhen`, a single executable serving as both CLI and daemon); for x86_64 and aarch64 Linux it is statically linked with musl (`scripts/build-engine.sh`, linked with zig, 5–6 MB). The order of use is the one specified by `AMONHEN_REMOTE_ENGINE` → `amonhen` on the SSH host's `PATH` (if it is the same build) → one of the same build already there (each engine's folder holds its build fingerprint in `build`, written when it is sent and by `amonhen install`, so one placed by another machine or the VSCode extension is used without reading or sending the local engine) → the newest engine of another build, on the `PATH` or already there, that has the features this side needs (see the next item) → one sent earlier (the same contents) → push one (stopped with `AMONHEN_PUSH=0`). The engine to push is the bundled one for the SSH host's OS and CPU or, for an SSH host like this machine, the running engine, whichever is this build. It is sent to `${XDG_DATA_HOME:-~/.local/share}/amonhen/engine/<content hash>/amonhen` (the same shape as the local location), and after writing, its contents are checked on the SSH host with `sha1sum` or `shasum`. Other versions are not deleted (so different versions of Amon Hen using the same SSH host do not fight), the `used` mark is updated on each use, and only those unused for 30 days are cleaned up. The engine in use and how it was prepared are shown in `amonhen daemon status` and Activity (the same approach as VSCode's Remote-SSH and Zed's remote development).
- Which builds work together: engines on SSH hosts and on paired machines, and the local shared daemon, are matched by features.
  - The build fingerprint (`amonhen_remote::BUILD_ID`) is a hash of the workspace's sources (everything under `crates/*/src`, each crate's `Cargo.toml` and `build.rs`, and the root `Cargo.toml` and `Cargo.lock`, read with LF line endings), made by `crates/remote/build.rs`. It goes into `amonhen --version` (`(build …)`), the name of the daemon socket used by one build only, the mark in the engine that is checked before sending it, and the greeting. The same release's app, VSCode extension and engines are built from the same sources, so they share one daemon.
  - A feature is the name of a request (`amonhen_remote::features`). Requests cross as a position in an enum, so the engine answers the greeting with its names in order, and the connecting side sends each request at the engine's position. A request the engine lacks is refused before it is sent, and only that function is unavailable; without one of `features::REQUIRED` the connection is refused. `Cli.1` stands for the arguments and output of the commands run over SSH (`relay`, `places` and so on).
  - When the shape or meaning of a request or its answer changes, its name changes too (`#[serde(rename = "Merge.2")]`). `crates/remote/features.txt` records the shape of every request, its answer and the types inside, and a test fails when a shape changes under the same name (how to update it is in `crates/remote/src/features/record.rs`). A fix that must reach every host gets a new name in `REQUIRED`; the test can't tell this.
  - Each engine's folder holds its version and features in `features` (`amonhen --features` prints the same line), so whether an engine can be used is known before it is started. Engines up to 0.5.0 have no list and are replaced once. The gate for paired devices on an SSH host is only ever set to this build.
  - Released versions share one local daemon at a common socket. A client first asks it for its version and features (`amonhen_remote::local`), on the connection it goes on to use. It uses a daemon of the same build, or a newer one that offers `features::SHARED` and the required requests. It asks an older one to retire: that daemon frees the socket, keeps serving the clients it has, and ends when the last one leaves, while the client starts its own. In any other case (a newer daemon that dropped something it needs, another build of the same version) it uses a daemon at a socket named after its build. Development builds always do, so trying one never replaces the daemon of the app in use.
  - The client is therefore never newer than the daemon, so additions to what crosses the socket need no new name. A change that older clients can't use raises the number in `SHARED`; `crates/front/shared.txt` records the delegated work, the commands' JSON and the front API, and a test (`crates/front/tests/shared.rs`) fails on such a change under the same name. The History the daemon prepares is read only when the cache format is the same (`History.<format>`); otherwise the client builds its own.
  - On Windows a named pipe can't be created again while the retired daemon still has clients, so until they leave the new daemon waits at its build's pipe.
  - A protocol number raised by hand was used at first, but branches developed side by side took the same number for different shapes (#62 and #63 both took 30), and a missed bump let a different shape through. Then only the same build connected, which was safe but sent a new engine to every host for each release, though most releases don't change the requests.

Syntax highlighting (`cargo run --release -p amonhen-syntax --example highlight -- <file>`, files from linux):

| File | Size | Time |
| --- | --- | --- |
| kernel/fork.c | 3,431 lines, 84 KB | 16 ms |
| kernel/workqueue.c | 8,644 lines, 245 KB | 29 ms |
| drivers/gpu/drm/amd/amdgpu/gfx_v10_0.c | 10,253 lines, 451 KB | 58 ms |

- The first time for each language adds 8–14 ms for loading queries.
- Diffs are shown without colors first, and redrawn after the whole before and after files are parsed in the background. Since the whole file is parsed rather than fragments, comments and strings continuing from outside the hunk are colored correctly too.

Memory for History row text (subject, author, date):

- Read in chunks of 256 rows, and keep only the 24 (about 6,000 rows) closest to the visible area. Distant ones are discarded and reread when scrolled back to (a few ms per chunk, in the background). Chunks point into the contents of commit objects, so holding all of them would be several GB on linux.
- Physical memory (`footprint`) while scrolling linux quickly from top to bottom kept growing to 4 GB in 8 seconds without discarding, but with discarding it settles at 300–380 MB. Scrolling speed does not change (main thread p50 1.14 ms).

Persistent cache (`crates/core/src/cache.rs`), with the first, single-file format, which held the commit table and the layout (the current format and its numbers are in "History persistent cache"):

| Item | Time |
| --- | --- |
| Writing 1M commits | 19 ms |
| Reading 1M commits (mmap + integrity check + building the line index) | 8.1 ms |
| Open android/development and show History (with cache) | 3–4 ms |
| Same (without cache, read and shown in the background) | About 400 ms |

- If the starting points and HEAD are the same as last time, the walk does not run (commits are immutable, so History is the same too). The layout is not stored now: the first rows are laid out on opening and the rest in the background.
- In a shallow clone, the boundary commits (`.git/shallow`) are read as having no parents, as git does. The boundary is kept with History and in its cache, and when it changes (`git fetch --deepen`, `--unshallow`), History is read from scratch: the old boundary commits now have parents, though no starting point moved. A root commit left in `.git/shallow` (git keeps it there once `--deepen` reaches the root) has no parents to fetch, so it is not counted as a boundary. The core's `deepen` (`commits`: `git fetch --deepen=<n>`; `since`: `--shallow-since`) and `unshallow` commands fetch more from the default remote and run like Fetch; they refuse a repository that is not shallow and are not recorded for Undo. Front-ends get `HistorySnapshot::boundary_rows` (FFI `amonhen_history_boundary_rows`, the front API's `boundaryRows`) and `commitInfo`'s `parentsNotFetched`.
- The repository's form is the core's `repositoryForm`: shallow (`GitBackend::shallow`), partial clone (the promisor remote from `extensions.partialClone` or the remote with `remote.<name>.partialclonefilter`, and the filter; git 2.23 wrote `core.partialclonefilter`), sparse checkout (`core.sparseCheckout`, cone mode from `core.sparseCheckoutCone`, the folders read from `info/sparse-checkout`), and whether `git maintenance` has it (the worktree's path among the user's `maintenance.repo`). `Operations::repository_form` reads them on the machine running git, so it works the same through the daemon. `fetchAllContents` removes the filter and runs `git fetch --refetch` (git 2.36), putting the filter back on failure and moving git 2.23's `extensions.partialClone` to `remote.<name>.promisor`; `sparseCheckout` runs `git sparse-checkout set --cone --stdin` (2.35; before that `init --cone` first, from 2.25) after refusing when a changed file would be left out; `treeFolders` lists HEAD's folders (`git ls-tree`) for choosing them. `maintenance` runs `git maintenance start` (on) or `git maintenance unregister` (off, leaving the schedule other registered repositories use, then removing the `maintenance.auto=false` that start wrote so git's automatic maintenance after commands runs again) on the machine running git, from git 2.31 (launchd needs 2.31); unregistering a repository that isn't registered does nothing, since newer git refuses it.
- With the first format, most of the load time was the check and building the index, and mmap itself was nearly 0. The current format copies the columns out of the mapped files instead ("History persistent cache").

Working Copy status (`crates/core/examples/status.rs`, second run onward):

| Repository | Plain git status | untracked cache | + fsmonitor |
| --- | --- | --- | --- |
| linux (96,080 files, local macOS) | About 500 ms | 125 ms | 45 ms |
| A repository with 73,545 files (Linux on an SSH host, over the daemon) | 115 ms | 32 ms | Not available |

- Most of the time goes to finding untracked files (373 ms on linux). From git 2.37 the untracked cache is used for `--untracked-files=all` only when `status.showUntrackedFiles` agrees, so both are passed; older git never uses it for `--untracked-files=all`.
- A normal status does not take the index lock (so it does not fight with the user's git), so the cache is not written back. It is written back the first time, and after that only once every 60 seconds.
- On macOS and Windows, fsmonitor is `git fsmonitor--daemon`, which stays resident per repository. On Linux and the BSDs it is Watchman when installed (git has none on the BSDs, and on Linux only from 2.55, which is
  not used yet): `git status` gets the engine (`amonhen fsmonitor-watchman`, git's hook protocol version 2) as `core.fsmonitor` for that run only, never in the repository's config. It can be turned off in the app's settings (on by default).
- Reloads do not run overlapping. If a change notice arrives midway, it reloads only once after finishing.

Ancestor emphasis (`crates/core/src/lineage.rs`, `crates/core/examples/lineage.rs`):

- On linux (1.48M commits, 1.74M lines), finding the ancestors of the selected commit and the lines to light up for the whole History takes 9–25 ms. It is too heavy to compute on every hover, so it is done only on selection.
- The macOS and GTK4 apps find them only as far as they draw (`LineageWindow`, the way gitk asks per drawn row): rows are in topological order, so the ancestors down to the last drawn row depend only on the rows in between, and the lines overlapping that range only on the merges in it. Selecting a commit computes the visible rows right there and draws them in the same frame, and scrolling continues from where it stopped. A far jump extends at most 150,000 rows per frame (about 2 ms, at most 4 ms) and draws without the emphasis until it reaches the drawn rows, since reaching the end of linux at once takes 20 ms. Which lines light up is kept in an array as long as the lines (zero-filled, so its memory is taken only when touched), since on linux nearly every line lights up and a hash table took 11–31 ms for 200,000 rows.
- Before, the whole History was computed in the background and drawn when found: from the key to the emphasis on screen took 83–86 ms on a 60Hz display (an M1 Max Mac), mostly waiting for the main thread's next frame twice, since work queued on the main queue while handling a key runs only at the next frame on macOS 26. Computing the drawn rows in the handler takes 52 ms (median of 3 runs of 20 keys, both a small repository and linux). GTK4 computed the whole History on a background thread too: on Ubuntu 24.04 (GNOME Wayland, 60Hz) from the key to the frame with the emphasis being presented took 32.5 ms (60,000 commits) and 32.9 ms (600,000) and takes 15.5 and 16.1 ms now (median of 3 runs of 20 keys, `GdkFrameTimings`), with scrolling unchanged (main thread p50 1.46 ms, presented in 33.3 ms).
- GTK4 does not draw on a render thread of its own as macOS does (considered on 2026-11-14 and left out). GTK widgets belong to the main thread, and the frame clock there decides when to draw and when to present; GTK has no way to present from another thread. Drawing the graph into a texture on a background thread only lightens the main thread, since it still appears at the next frame, which is where the emphasis already appears (about 16 ms). `GtkGraphicsOffload` (GTK 4.14) hands a dmabuf to a Wayland subsurface and skips GTK's compositing, but it too is handed over in the main thread's frame. The only way to get the macOS shape is a subsurface of our own made from the `wl_surface`, drawn and presented with EGL or Vulkan on another thread: it is Wayland only (X11 and others would need their own), and differences between compositors and keeping it in step with the text and selection would be ours to handle. Against that, the gain is small. If it is taken up again, first measure how many ms a small prototype of that subsurface saves on Wayland.
- Lines hold the child's and parent's rows (`Edge::child`, `Edge::parent`; merging lines are `Edge::RIDER`). A line grew from 16 bytes to 24 bytes, and the linux cache from 103 MB to 117 MB (format 2 of the earlier single-file cache, which stored the layout; the current cache stores no lines). Read and write times barely changed.
- Lines waiting for the same parent share the vertical line of the lane's owner. If only the merging child is an ancestor, only the part of the vertical line below the merge point lights up (split in two when drawing).
- Only lines in the visible range are drawn, so the main-thread time for fast scrolling does not change (p50 1.07 ms).

On linux (1.48M commits), the median number of lines crossing a row is 365, and the median maximum lane number is 452 (`crates/core/examples/layout.rs`). Even in topological order (the same ordering as `git log --topo-order`) it is 303 and 637, so ordering does not solve it. Instead, only lanes with dots in the visible range get full width, lanes with only lines are packed into thin, faint bands, and empty lanes get width 0 (fisheye). Lane movement when the range changes is bridged with an animation of about 0.15 seconds. Each row's text starts right after that row's graph (the dot and the lines passing the row, from the positions drawn that frame), so the left edge of the text is ragged and never far from the graph. The graph column itself is only as wide as the visible lanes need (up to 120 pt); it widens at the same speed as the lanes and narrows slowly, so the header does not sway while scrolling. HEAD's commit is drawn as a hollow ring, larger than the other dots, and the lines through it stop at the ring; a merge's dot is smaller than the others (radius 3 against 4), since the joining lines already show the merge. HEAD's row is looked for among the rows being drawn only, so no index of all rows is built for it.

In real repositories (`crates/core/examples/layout.rs`), coreutils (30,176 commits) takes 1.2 ms and android/development (34,261 commits, 318 starting points) 17 ms. The latter has many release branches and spreads to 673 lanes, so presentation refinements such as compacting unused lanes and widening with a fisheye were needed; they are done (step 13 of the implementation order, described above).

## Distribution

- Put the arm64 `.app` on GitHub Releases. As with the extension, pushing a `v*` tag makes GitHub Actions build and attach it, and pushing to main recreates the `snapshot` pre-release.
- Signing uses a certificate kept in GitHub Actions secrets: with ad-hoc signing the identity changes with every build, and macOS permissions (folder access, keychain, etc.) are reset on every update. A self-signed code signing certificate was used at first; it is now a Developer ID Application certificate, and stable releases are notarized (below).
- The app name is `Amon Hen` and the bundle ID is `io.github.fukusaka.amonhen`. The bundle ID is what settings, caches and permissions are tied to, so it does not change. The snapshot build is `Amon Hen Snapshot` (`io.github.fukusaka.amonhen.snapshot`), so it can be installed alongside the stable release.
- The `.app` is assembled with `scripts/build-app.sh [stable|snapshot]` (zip in `dist/`). The certificate is imported from the secrets `AMONHEN_CERT_P12`, `AMONHEN_CERT_PASSWORD` and `AMONHEN_CERT_NAME` into a temporary keychain in CI (`scripts/import-signing-certificate.sh`).
- Install and update with `scripts/install-app.sh [--user|--system|--dir <folder>] [stable|snapshot]`. It fetches with `curl` (no `gh` needed; also runnable as `curl … | sh` without a clone) and places it in `/Applications` (`--user` for `~/Applications`, `--dir` for any folder; without any of them, where it is already installed). No quarantine attribute is attached, and the app is notarized anyway.
- Git's environment: an app launched from the Finder or the Dock does not get the terminal's environment (launchd's PATH is `/usr/bin:/bin:/usr/sbin:/sbin`, `SSH_AUTH_SOCK` is the system agent, no `GIT_*`), so Homebrew's git, credential helpers and agents such as 1Password were not found and fetch, pull and push failed where they worked in a terminal. At launch the app runs the login shell once, from a clean environment as a terminal opens one (`$SHELL -ilc 'env -0'`, 3-second limit; `AMONHEN_NO_SHELL_ENV` turns it off) and takes what git and ssh always use (`PATH`, prepended, `SSH_AUTH_SOCK`, `SSH_AGENT_PID`, `XDG_CONFIG_HOME`, `XDG_DATA_HOME`, `GIT_*`) and the names checked in the settings into its own environment, which git, the shared daemon and gh inherit; the result is cached in the defaults so later launches apply it at once and refresh it in the background (`ShellEnvironment`; Settings > Git > Environment Variables shows the variables, when they were read and whether the SSH agent is there, with Read Again and a switch; `AmonHen --print-environment` prints it). Git and ssh still have no terminal to ask for a password or a passphrase, so the app points `GIT_ASKPASS` and `SSH_ASKPASS` (with `SSH_ASKPASS_REQUIRE=prefer`) at `Contents/Resources/amonhen-askpass`, a script that asks in a dialog (passed through `AMONHEN_ASKPASS`, read by `crates/backend-cli` when it runs git).
- Developer ID signing and notarization: if the `release` environment's secrets hold a Developer ID Application certificate (`AMONHEN_CERT_P12`, `AMONHEN_CERT_PASSWORD`, `AMONHEN_CERT_NAME`) and an App Store Connect API key (`AMONHEN_NOTARY_KEY`, `AMONHEN_NOTARY_KEY_ID`, `AMONHEN_NOTARY_ISSUER`), the snapshot and stable release CI sign the app and the engine with the hardened runtime and a timestamp, and submits them for notarization (`scripts/build-app.sh`, `scripts/notarize.sh`). Snapshots were signed only at first, since they are installed with curl, which attaches no quarantine mark; they are notarized too since the app updates itself, so that an update downloaded by the app is never stopped by Gatekeeper, and a broken notarization shows up before a release. The result is stapled to the app; the standalone engine is only submitted for notarization (the Mac checks it the first time it runs). The callers pass them with `secrets: inherit`: without it, the environment's secrets are empty even in the build job that names the environment (from 2026-11-14, v0.2.11 to v0.2.17 and the snapshots of that time were ad-hoc signed and not notarized because of this). CI stops when they are empty instead of building ad-hoc; local builds without them stay ad-hoc (fetching with `gh` or `curl` attaches no quarantine mark, so they run as is with `scripts/install-app.sh`). Since the repository is public, only the signing job reads the `release` environment's secrets, and third-party Actions in the release CI are pinned by commit hash. Secrets are not passed to pull requests from forks. The app updates itself with Sparkle 2 (below).

### Auto-update (Sparkle 2)

The app checks for, downloads and installs its own updates with [Sparkle 2](https://sparkle-project.org/) (step 23). `scripts/install-app.sh` stays for the first install and for installing without launching the app.

- Integration: Sparkle (`https://github.com/sparkle-project/Sparkle`, pinned to an exact version, an xcframework binary target) is a dependency of the `AmonHen` target only (`AmonhenKit` and its tests do not use it). `scripts/compile-app.sh` hands the framework, `sign_update` and Sparkle's license to the packaging job as `dist/bin/Sparkle.zip` (CI artifacts lose the framework's symbolic links and execute bits), and `scripts/package-app.sh` puts the framework in `Contents/Frameworks` (the executable has the rpath `@executable_path/../Frameworks`) and the license in `Contents/Resources/LICENSE-Sparkle`. The app is not sandboxed, so the framework's XPC services (`Downloader.xpc`, `Installer.xpc`) are removed.
- App side: `Updater.swift` makes one `SPUStandardUpdaterController` when the bundle has a feed. "Check for Updates…" in the app menu calls its `checkForUpdates(_:)`, and General in Settings has an Updates section: "Check for updates automatically" (`automaticallyChecksForUpdates`) and "Download and install updates automatically" (`automaticallyDownloadsUpdates`). Sparkle keeps both in the app's defaults (its update alert can also change the second, so the section rereads them when shown). Sparkle's standard UI shows the release notes and asks before installing. Without a feed (`swift build` / `swift run`, ad-hoc builds) and in check runs (`--snapshot`, `--measure-*`), nothing starts and the menu item and the section are not shown. In Japanese the app's update is "アップデート", kept apart from git's Update (submodules), which stays in English.
- `Info.plist` (written by `scripts/package-app.sh`): `SUFeedURL` (per channel, below), `SUPublicEDKey` (from `apps/macos/sparkle-public-key.txt`) and `SUEnableAutomaticChecks` = YES (for my own use, so no first-launch question; the interval stays Sparkle's default of a day). They are written only when the app is signed with Developer ID and the public key file exists: with ad-hoc signing the identity changes with every build, and Sparkle could not tell an update from another app.
- Versions: Sparkle compares `CFBundleVersion`, which `scripts/package-app.sh` already makes numeric (`0.2.1` for stable, `0.2.1.5` for `0.2.1-snapshot.5+…`). Within each channel it keeps increasing (`scripts/version.sh` keeps snapshots below the release that follows them, and the commit count only resets when the patch goes up). Stable and snapshot are different apps (bundle IDs) with separate feeds, so they are never compared with each other. `sparkle:shortVersionString` is `CFBundleShortVersionString`.
- Signing updates: after notarization, `scripts/package-app.sh` signs the app zip with `sign_update` and the EdDSA (ed25519) private key in the `release` environment's secret `AMONHEN_SPARKLE_KEY`, and writes `<zip>.sparkle` next to it (`version`, `short_version`, `length`, `signature`, `minimum_system`, one per line). The file goes to the Release with the zip (`ci.yml`'s snapshot, `release.yml`). Before signing, it derives the public key from the secret (`scripts/sparkle-public-key.swift`, CryptoKit) and stops if it is not the one in `apps/macos/sparkle-public-key.txt`, since the app would refuse every update signed with it. Without the secret the signature is empty and the update is not put in the feed. The key pair is made once with `generate_keys` and kept outside the repository (the private key is backed up: losing it means installed copies can no longer be updated and have to be reinstalled with `scripts/install-app.sh`); only the public key is committed.
- Feeds: one appcast per channel, `appcast.xml` (stable) and `appcast-snapshot.xml`, on GitHub Pages next to the landing page (`https://fukusaka.github.io/amonhen/…`). Not a Release asset: `releases/latest` also points at `vscode-v*` releases, and the `snapshot` release is deleted and recreated on every push to main, so its URL disappears for a moment. `scripts/build-site.sh` writes both from the newest `v*` release and the `snapshot` release: only the newest item (no history, no delta updates), the zip's URL, the fields of `<zip>.sparkle`, the Release's description (the CHANGELOG summary) as Markdown release notes and the Release page as `sparkle:fullReleaseNotesLink`. If a release cannot be read (the snapshot being recreated), the feed that is already published is kept; if there is none, the feed has no item (Sparkle then answers that the app is up to date). `pages.yml` runs after a stable release (`release.yml`), an extension release and a snapshot (`ci.yml`'s `snapshot-site`), and each deployment rebuilds the whole site, so both feeds every time.
- Code signing: `scripts/codesign.sh` signs Sparkle's helpers (`Autoupdate`, `Updater.app`) and then the framework before the app, with Developer ID and the hardened runtime, and stable releases are notarized with them. Sparkle checks both the EdDSA signature and that the new app is signed by the same Developer ID as the running one.
- Notarization: snapshots are notarized like stable releases (see above), so Gatekeeper accepts an update whatever quarantine mark it gets on the way.
- Engine: installing the update replaces `Contents/Helpers/amonhen`, and the relaunched app runs `amonhen install` as it does now, which switches `current` to the newer engine. A shared daemon of the old version keeps running until its clients leave (as with `scripts/install-app.sh`).

## Relationship to the existing extension

- The extension is maintained as is. Standalone is built as a separate product. Since then the extension was brought into this repository with its history (`apps/vscode`, design in [vscode.md](vscode.md)).
- The design ideas (fewer spawns, partial fetching, optimistic updates, the Undo operation log, generating the todo for non-interactive rebase) carry over as is. The non-interactive rebase procedure (now `apps/vscode/src/history/rebasePlan.ts`) is ported to Rust.
- Once the daemon exists, consider replacing the extension's git execution layer and state management layer with a connection to the daemon (with Remote-SSH, launch `amonhend --stdio` on the SSH host). As built (step 18): the extension bundles the engine and by default does History, diffs and operations through the shared daemon's front API (`amonhen --serve`; with Remote-SSH the extension host, the engine and git all run on the SSH host, so no `--stdio` is involved). Without a matching engine, or with `amonhen.daemon.enabled` off, it runs on its own git execution layer. `amonhend` remains only as a daemon-only executable for development and tests (`crates/daemon/src/main.rs`).

## Risks and validation

| Risk | How to validate |
| --- | --- |
| gix cannot keep up with writes and special configurations (reftable, sparse checkout, partial clone, etc.) | Only reading uses gix, writing uses git. Keep a path that falls back to spawning git when something cannot be read |
| Building Japanese input, selection and accessibility into a custom diff view is heavy | Input fields use the standard `NSTextView`. The diff view is read-only, and `NSAccessibility` is provided per line |
| Having both UniFFI and the C ABI makes the boundary complex | Move everything but row data to UniFFI; the C ABI is only for fetching History, diff and status rows. (UniFFI was not adopted: everything but row data goes through the C ABI as JSON commands) |
| More projection formats mean more test combinations | Prepare a test per format that "converts from the internal model → converts back and compares". The prototype implements only the macOS format |
| On mobile, writes with gix and libgit2 diverge from git | Prepare tests comparing the same operations against the git CLI (`amonhen_backend_cli::Git`). Unsupported operations are not offered on mobile |
| Memory safety with shared memory and ring buffers (the rings were not built) | Wrap the Swift side in APIs with limited ranges, and test the boundaries on the Rust side with Miri and AddressSanitizer |
| Machines older than macOS 14.4 | Out of scope |

## Implementation order

Prototype the heaviest part, History, first, and confirm the boundary design and the speed targets can be met before expanding.

Prototype:

- [x] 1. The Rust workspace and the skeleton of `model` / `core` / `layout`, the shapes of `GitBackend` / `Platform` / `FrontendProfile`, reading commit-graph with gix. CI builds all targets
- [x] 2. Graph layout (incremental computation, checkpoints, span representation) and criterion benchmarks
- [x] 3. Projection (macOS format only), publishing snapshots over the C ABI, zero-copy reading from Swift
- [x] 4. AppKit History (`NSTableView`) and Metal graph drawing, measurement from input to display
- [x] 5. Validate the speed targets on the linux repository. If they cannot be met, revisit the design

Main body:

- [x] 6. Persistent cache (mmap) and immediate display right after launch
- [x] 7. Sidebar (Branches / Remotes / Tags / Stashes / Submodules) and change detection with FSEvents
- [x] 8. Diff view (Metal, glyph atlas shared with History, CTLine cache) and deferred highlighting (tree-sitter, `crates/syntax`). History's subject, author and date are also drawn with Metal. Selecting, copying and searching text in diffs
- [x] 9. Working Copy: status, file / hunk / line-level staging, commit input
- [x] 10. Write operations (checkout, merge, rebase, push, fetch) and the Undo operation log
- [x] 11. Commit editing (reword / squash / fixup / drop / reorder / split) and drag and drop
- [x] 12. 3-way merge (resolving per conflict and per file, 3-pane merge editor)
- [x] 13. Graph presentation refinements (ancestor emphasis, folding, fisheye, animation, density display). Fisheye (`crates/core/src/lanes.rs`), animation of lane movement, ancestor emphasis for the selected commit (`crates/core/src/lineage.rs`), folding of merged branches (`crates/core/src/fold.rs`; keeps the trunk followed from each tip through first parents only, and shows the number of commits on the merged side in a "+N" badge by the merge's dot; any merge is folded or opened on its own, with the badge, its context menu or ←/→, and View > Fold All / Show All Merged Commits sets every merge; the fold is kept per repository in `.git/amonhen/fold.json`), and the density band at History's right edge (commit frequency and branch activity per span, a frame for the visible range, clicking jumps there) are also done. On linux (1.48M commits), folding and layout take 47 ms (down to 77k rows) and density 10 ms (`crates/core/examples/fold.rs`)
- [x] 14. Distribution (GitHub Actions, snapshot, self-signing, install.sh). Signing is now Developer ID, with stable releases and snapshots notarized

Extensions:

- [x] 15. CLI (`amonhen`, `crates/cli`). Uses the core without a UI. `amonhen [<path>]` and `amonhen open <path|ssh://…>` open in an app tab (the app accepts folders and `amonhen://open?location=…`), `amonhen log` (a box-drawing graph from the core's layout; only lanes with dots or curves get a column, and lanes that lines merely pass through are collapsed into ┆; `--fold`, `--branch`, search syntax), `amonhen undo` (`--list`, `--peek`; the same operation log as the app), `amonhen merge-file` (Magic Merge; exits with code 1 if anything remains, so it can be used as git's mergetool). History starts from the app's persistent cache, so log takes 85 ms even on linux (1.48M commits). `scripts/install-app.sh` creates a link at `~/.local/bin/amonhen`. Everything the core can do is available from the CLI (the path the VSCode extension and other FEs will take is first tried out with the CLI): `status`, `diff` (unstaged, `--staged`, `--combined` with per-line stage marks, one or two commits), `show`, `stage`/`unstage` (`--rows` for individual diff lines), `discard` (also per line; can be undone), `commit`, `refs`, `watch` (stays connected and receives change notices), `clone`, `run` (`run_json` commands as is; without arguments it answers line by line to one command per line on standard input, a prototype of the extension using the CLI as its front API). All of them output the shape FEs read with `--json`. `crates/cli/tests/cli.rs` runs the same commands through the three ways of opening — directly in-process, `daemon:` and `ssh://` (fake ssh) — and confirms they behave the same
- [x] 16. Local shared daemon (originally planned as XPC + shared memory; went with a Unix domain socket + shared memory, for the reasons in "When moving to another process or remote"). Proceeds in stages: ① A shared daemon resident on the local machine (`amonhend --serve` at first, now the engine's `amonhen --serve`; `crates/daemon/src/serve.rs`). One per user, listening on a Unix domain socket (`$TMPDIR/amonhend-<first 8 characters of the build fingerprint>.sock`, 0600), and opening the repository at the path the client sends first. The `GitBackend` and watching for the same repository are shared among connected clients, and changes are notified to everyone. It exits after 10 minutes with nobody connected, and is started again when needed. Each connection sends the FE's environment that git and ssh use (`PATH`, `AMONHEN_ASKPASS`, the SSH agent, `GIT_*`), and the daemon runs that connection's git and ssh with it, so which FE started the daemon first doesn't change them (`amonhen_model::process::ClientEnv`). Communication uses the same frames as SSH, without compression. The app's `daemon:/path` and the CLI's `-C daemon:/path` use this. Opening local repositories through the daemon: a toggle in Settings > Performance (always), Open via Daemon on the repository list's right-click menu (just one), `amonhen open --daemon`. Checking its state: `amonhen daemon status [--json]`, `start`, `stop` (if the first thing sent on connecting is `\0status` or `\0stop`, it becomes an instruction to the daemon rather than a repository), and the Daemon tab in Window > Activity (the daemon's process, the connections per open repository, History, watching, search index, and the bytes sent and received on this app's connection to the daemon). On linux, `amonhen log` from the second time is 0.09 seconds, the same as in-process (the first time is 1.7 seconds for starting the daemon and handing over all commits) — done. The round-trip delay is p50 0.08 ms for small requests (0.04 ms in-process), and a 256-row chunk is the same 2 ms (`crates/daemon/examples/latency.rs`), so moving logic into the daemon does not make it slower, and it is moved over step by step as designed. ② Building History (loading, layout) in the daemon: the daemon builds only one per repository and writes it to the persistent cache file, returning its location to the connecting side (`Request::PreparedHistory`, `GitBackend::prepared_history`). The connecting side does not compute the layout but mmaps the file, so the contents are shared through the page cache without copying (effectively shared memory). Rewrites are renames, so anything being read is not broken. The FE needs no changes. On linux, `amonhen log` is 0.12 seconds from the second time (0.09 seconds in-process), 0.17 seconds after the daemon restarts, and 2.3 seconds the first time (the daemon builds and writes it) — done. (That was with the first, single-file cache. Now the file holds only the commit table, which is appended to rather than renamed, and the layout comes in POSIX shared memory; see "History persistent cache".) ③ Moving operations into the daemon: `run_json` commands (operations, Undo, settings, Magic Merge, etc.) and Working Copy operations that write Undo records (commit, discarding changes) run in the daemon's core when connected to the local shared daemon (`GitBackend::delegate`, `Request::Delegate`, `crates/core/src/delegate.rs`). Operations and Undo records end up in one place (two cores do not separately rewrite the same record file). Per-line staging writes no record and its git work already runs in the daemon, so it is not delegated. Only the commands that read or undo the daemon's records run locally — done. Opening local repositories through the daemon is currently chosen in Settings (off by default). Diffs are also computed in the daemon and returned in a single round trip, with file contents passed in shared memory (`crates/remote/src/shm.rs`; the daemon lays them out in one POSIX shared memory region, and only the region's name and each part's position are sent over the socket; the receiving side only reads and maps it, using it as `amonhen_layout::Blob` without copying all the way to display). On linux p50 1.6 ms, p95 6.3 ms, max 17 ms (in-process 1.4, 5.3, 15 ms; the earlier form that fetched contents per file 1.7, 8.3, 27 ms; the form that sent contents over the socket 1.6, 9.2, 34 ms) — done. Working Copy status already runs git in the daemon, so there is no difference (124 ms). History search (subject, author name, ID) reads everything into an index (`amonhen_model::search::TextIndex`) the first time subjects and author names are searched, and from then on only searches it (rereading from git every time was most of the slowness). When commits are added, it carries over from the previous index and reads only the added ones. The local core, the SSH host's daemon and the shared daemon use the same thing; in the shared daemon the index and counted commits are shared among clients of the same repository and kept for 10 minutes even after the last client leaves. On linux, a single search went from 1.1 seconds → 6–31 ms (1.4 seconds the first time to build the index; the index is about 100 MB), and `amonhen log -C daemon:… <query>` is 0.1 seconds from the second time (`crates/core/examples/search.rs`). SQLite full-text search (FTS5 trigram) was also compared, but it was faster only for rare terms (0.5 ms), and the index was 950 MB and took 22 seconds to build, so it was not adopted. Moving between matching commits uses ↩ / ⇧↩ (History and the toolbar search field), ⌘G / ⌘⇧G (from any field; when searching within the diff or details pane, there instead), and ∧ ∨ next to the count. A toggle next to the count shows only matching commits (`CommitGraph::retain_linked`; non-matching commits are skipped, and lines follow first parents to connect to the next matching commit; on linux, laying out the 249k matches for fix takes 49 ms). Rebuilding History: Repository > Rebuild History, `amonhen log --rebuild`, `amonhen daemon rebuild [<path>|ssh://…]` (`Repository::rebuild_history`; discards the persistent cache and builds without carrying over from the previous History; through the shared daemon, it has the daemon's core rebuild and rereads that file)
- [x] 17. Daemon over SSH and a local replica. Stages A0 (core file operations into `RepoFiles`), A (`amonhen-remote` and `amonhend`, checked with a local child process), B (opening from the app with `daemon:/path`; amonhend bundled with the app, now the engine `amonhen`), C (with `ssh://host/path`, push an amonhend matching the SSH host's OS and CPU to `~/.cache/amonhen/` and launch it — now the engine `amonhen` goes to `${XDG_DATA_HOME:-~/.local/share}/amonhen/engine/<content hash>`, and the old place is only cleaned up; chunks carry only subjects etc., subject search on the daemon side, large frames compressed with LZ4) and D ("Add Remote…" in the repository list, a connecting window while connecting, the amount received for the first load, a band and "Reconnect" when disconnected) are done. Confirmed it can open a real SSH host (Linux x86_64) too
- [x] 18. Using the daemon from the VSCode extension. To do first: the CLI's `log --json` and `diff --json` turn large data into JSON and do not go the way the extension is meant to (reading `repr(C)` records and string tables without copying through an `ArrayBuffer` or WASM memory). Add an outlet to the CLI that outputs records as is (e.g. `amonhen log --records <file>`, a profile for VSCode), compare with JSON on linux (writing, size, and time and memory to read in Node), and then decide how to connect (via the CLI, napi, WASM). Measurement (linux's 1.48M commits, `crates/core/examples/transport.rs` and Node 26): for one screenful (256 rows of dots, lines, IDs, subjects, authors, dates), JSON takes 0.51 ms to build, 82 KB, 0.18 ms to read in Node; records take 0.013 ms to build, 54 KB, 0.16 ms to read (mostly turning into strings), so either is enough. For all rows (dots, lines, IDs), JSON takes 1.1 seconds to build, 137 MB, 0.53 seconds to read, heap +386 MB; records take 7.8 ms to build, 89 MB, 0.001 ms to read (just viewing through typed arrays). Handing to another thread (the same structured clone as the webview's postMessage) takes, for all rows, 1.1 seconds for JSON objects, 12 ms to clone an ArrayBuffer, and 0.75 ms to transfer it. So large data goes as records (ArrayBuffer), and commands as JSON. As for connecting, move the core entirely into the shared daemon, and have the extension connect directly from TypeScript to the daemon's front API (no napi: with the core in the daemon, the only advantages left for napi would be mmap and shared memory, and getting to the webview is an inter-process copy anyway). ① The front API (`crates/front`, `docs/front.md`) is done: commands and answers are JSON, large data is `repr(C)` records, frames are the same as the daemon's (no compression), and on connecting it first sends `\u0001` + the location. History and Working Copy diffs are held by number, and searches can be cancelled per client (`Repository::search_history_until`). The CLI passes every command through this front API (`InProcess` in the same process locally, the daemon for `daemon:` and `ssh://`). On linux, `amonhen log -n 30` over the daemon is 0.03 seconds from the second time (0.09 seconds when opening in the same process each time), and the `log fix` search is 0.05 seconds from the second time (1.5 seconds likewise). ② The extension's TS connecting side (vscode-amonhen's `src/daemon/`, now `apps/vscode/src/daemon/`; asks `amonhend --socket`, now the engine's `amonhen --socket`, for the socket location and launches it if not running) is done. ③ When the setting `amonhen.daemon.path` is set, History (the graph converts the core's layout into per-row line segments), commit details and diffs, Working Copy diffs, and line-level staging and discarding are done through the daemon — done (confirmed by opening ktor in the Extension Development Host). ④ Undo records were already common (the core and the extension read and write the same `<git_dir>/amonhen/undo.json` in the same shape), and a test confirmed that lines discarded through the daemon can be restored with the extension's Undo. ⑤ Writes (commit, file-level staging, branches and tags, merge, rebase, cherry-pick, revert, stash, fetch, push, continue / abort / skip, submodules) are done with commands to the daemon's core (vscode-amonhen's `src/daemon/writes.ts`, now in `apps/vscode`; replaces the writes in the extension's git execution layer, while reads and the extension's own procedures (discard that deletes untracked files, index writes, rebase todo) stay in the git execution layer) — done. Operations for which the core records Undo are not recorded by the extension (conveyed with `AsyncLocalStorage`). The extension's Undo records kept their contents in memory, missed records written by the app, CLI and daemon, and erased them on the next save, so they are now reread every time (the core already rereads every time). ⑥ Distribution was sorted out: the engine is a single executable `amonhen` serving as both CLI and daemon (darwin-aarch64, musl linux-x86_64 and linux-aarch64; tar.gz attached to releases), its location on every machine is `~/.local/share/amonhen` (`amonhen install`, `amonhen engine`), and it is placed the same way on SSH hosts. The extension is a single common .vsix bundling the three engines (about 8 MB), places the matching one at the location on startup, and uses the shared daemon with no settings (can be turned off with `amonhen.daemon.enabled`; if there is no matching engine it runs on the git execution layer). For the extension's CI to read the standalone releases, a key that can read them (`AMONHEN_STANDALONE_TOKEN`) is needed, since the repository is private. (No longer needed: the extension is now `apps/vscode` in this repository and bundles the engines built from `dist/engine`.) ⑦ Remote-SSH: the extension's daemon-related tests passed when run with the distributed Linux engine on a local Linux machine of the same kind as a Remote-SSH host (x86_64, Node 24) (socket in `$XDG_RUNTIME_DIR`, shared memory in `/dev/shm`). Windows: the shared daemon listens on a named pipe (the same choice as git's fsmonitor, VSCode and Docker; `crates/remote/src/endpoint.rs`, the `interprocess` crate; overlapped I/O allows reading and writing at the same time, the name includes a hash of the user's SID and the build fingerprint, permissions are only the user's own SID, and the first creation uses `FILE_FLAG_FIRST_PIPE_INSTANCE`). Shared memory comes later (Node cannot use it; it pays off with a Rust FE; the protocol already supports both). The engine's location is `%LOCALAPPDATA%\amonhen` (`current` is a file containing the hash, and the CLI is copied to `bin\amonhen.exe`), and the History cache is `%LOCALAPPDATA%\amonhen\cache`. The Windows engines (x86_64, aarch64) are built on CI's Windows machines (then `.github/workflows/windows-engine.yml`, now `build.yml` with every engine on a machine of its OS and CPU), attached to releases as zip, and bundled in the .vsix. CI's Windows tests run the CLI over the shared daemon (`works_through_the_shared_daemon_on_every_platform`). Also confirmed on the Remote-SSH screen (connected the Extension Development Host to a local Linux machine with Remote-SSH; the extension placed the bundled Linux engine at the location on the SSH host, linked `~/.local/bin/amonhen`, and showed toybox's History, commit details and diffs through the shared daemon in `$XDG_RUNTIME_DIR`). On Windows, the CLI test over the shared daemon passed over named pipes on CI's Windows machine. The extension's tests run in CI on macOS, Ubuntu and Windows (on Windows, the `C:/…` paths git reports are turned into the OS form, and temporary directories a just-stopped git still holds are removed with retries). Checked on a real Windows machine (x64, Windows 11 Pro; [windows.md](windows.md)): the extension in VSCode placed the bundled engine in `%LOCALAPPDATA%\amonhen` and showed History, commit details and diffs, Working Copy with line staging, commit and Undo through the shared daemon on a named pipe, shared with the CLI. This found three problems, now fixed: the daemon (which has no console) flashed a console window each time it ran git or ssh (every spawn now sets `CREATE_NO_WINDOW`, `amonhen_model::process::command`); Working Copy diffs ignored git's line ending conversion, so with `core.autocrlf=true` every changed file showed as entirely rewritten and staging lines put CRs into the index (the working tree is now read as git stores it, through gix's filter pipeline with git's built-in filters only, and discarding lines keeps the other lines' bytes; the protocol went up to 18 for the SSH host to convert); and the extension's tests removed a temporary repository before the resident `git cat-file` had exited, which Windows refuses. Next: WASM (run the core as WASM in environments without the engine; it builds for wasm32-wasip1 and ran with Node's `node:wasi`, but gix reads packs with mmap, so they cannot be read under WASI; the main candidate is leaving git reads and writes to the extension's git execution layer)
- [ ] 19. FEs for other OSes (iOS / Linux / Android / Windows). Projection formats and Platform implementations; add Git2Backend for mobile. Linux (GTK4, `apps/gtk4`, gtk4-rs; nothing in it is Linux-specific, so it also runs on the BSDs, and on Windows and macOS where GTK runs, though those get their own native FEs; a separate Cargo workspace so the root workspace needs no GTK): started. Opens a local repository and shows History (the graph drawn with GSK paths, grouped by color and width; ref labels, subject, author, date and ID with Pango; only the visible rows are drawn by one `GtkScrollable` widget; subjects are read 256 rows at a time in the background with `FrontendProfile::GTK`, and only the 24 chunks near the visible area are kept), with selection by click and keys, fisheye lanes with the same animation, the same persistent cache, and rereading when refs change (`amonhen-watch`). Selecting a commit shows its details in the macOS app's detailed layout (author and committer on top, then a table with English headings — Commit, Parent, Child, Rev, Signature, Refs, Branches, Tags, Previous Tag, Pushed, Merged — then the subject, body and notes; `commit_info` first, and `commit_extras` added when it arrives, the pane fitted to its content up to half the right column) and the diff of all its files (`selection_diff`, drawn like History: only the visible rows, word highlights and syntax colors from the core turned into Pango attributes as they are, since the offsets are already UTF-8 bytes; clicking a file's header folds it). The sidebar (`GtkListView` over a `GtkTreeListModel`, so only the visible rows get widgets): Workspace (Working Copy with its number of changed files, History), Branches (names like `feature/x` grouped into folders, the current branch in bold, ↑↓ against the upstream, gone), Remotes (per remote, then folders), Tags (closed at first when there are many), Stashes (by message) and Submodules; the icons are drawn with GSK paths in the text color, since icon themes may lack branch and tag icons. Selecting a ref selects its commit in History (the row index is built in the background on first use). Right-clicking a ref offers the same operations as the macOS app (local branches: checkout, merge, rebase, push to the upstream, new branch or tag, rename, delete; remote branches: check out as a local branch, merge, rebase, new branch; tags: merge, new branch; stashes: apply, pop, drop; submodules: update), and dropping a branch or tag on a local branch offers merge and rebase, and a local branch on a remote or remote branch offers push and force push (asked before). Operations run the core's commands (`run_json`) in the background, report failures and conflicts, and reread History, refs and status; Undo (in the header bar, and Ctrl+Z when no text field takes it) shows the next operation to undo. Menu items have the macOS app's names, order and separators (in English), placed the GNOME way: a Repository menu button at the left of the header bar is the macOS Repository menu (Fetch, Pull, Pull With, Push, Force Push (with Lease)…, New Branch…, Rename Branch…, Set Upstream…, New Tag…, Merge…, Rebase… (chosen from a list like the macOS app), Continue, Skip, Abort, Stash…, Pop Stash, Undo, Rebuild History, Open in Terminal, Reveal in Files), and the primary menu (≡) at the right end has File, View, Navigate and Commit as submenus of the same names, then Settings, Activity, Keyboard Shortcuts and About Amon Hen. Items are window actions; shortcuts map ⌘ to Ctrl and ⌃ and ⌥ to Alt (Ctrl+O, Ctrl+1, Ctrl+2, Ctrl+R, Ctrl+Shift+B, Ctrl+Shift+H, Alt+↑↓, Ctrl+Alt+F, L, P, B, M, R, S, Z, A, Ctrl+Return, Ctrl+,), leaving out keys Ubuntu takes globally (Ctrl+Alt+T for New Tag), and are listed in a `GtkShortcutsWindow`. The header bar also carries the macOS toolbar's default buttons in the same order (Branch with the current branch's name and a menu, Fetch, Pull and Push with their menus and ↓/↑ counts against the upstream, Merge, Rebase, Stash, Pop, and Refresh and Undo at the right, with the same tooltips), drawn as icons in the text color; Repositories open from a path, `daemon:/path` (the local shared daemon, started with the engine at `~/.local/share/amonhen/current` or `amonhen` on PATH) or `ssh://host/path` (the SSH host's daemon; engines to push are taken from `AMONHEN_ENGINES` or an `engines` folder next to the executable, like the macOS app's Resources/engines, and History is cached locally per location), on the command line or with File > Add Remote…; through a daemon, changes come from the daemon's notices instead of watching files. Opened from macOS over SSH, a large repository on a Linux host showed History, details and diffs. Searching History works like the macOS toolbar's search field, shown the GNOME way as a search bar above History (the search button or Ctrl+F): Enter searches with the core's query syntax (`search_history`, in the background), matching rows are tinted, the count shows n / total, and Enter / Shift+Enter (Ctrl+G / Ctrl+Shift+G) move between matches; a newer History is searched again; the toggle next to the arrows shows only the matching commits (`history_matching`, lines following first parents to the next match), as in the macOS app, and searching always runs on the full History. The sidebar's context menu has the macOS items too (Checkout main, Merge X into Y, Rebase Y onto X, New Branch from X…, Open X in New Window for submodules, …), as `GtkPopoverMenu`s built from menu models. Right-clicking a commit in History selects it and offers the macOS app's commit menu (New Branch at, New Tag at, Checkout (Detached); for non-merge commits Edit Message…, Squash into Parent…, Fixup into Parent, Edit (Stop Here), Split…, Drop (asked first); Cherry-pick, Revert; Copy Commit ID), using the core's `rewrite`, `commitMessage` and `squashMessage` with the macOS dialogs. Several commits can be selected (Ctrl+click, Shift+click, Shift+↑↓): the details pane then shows how many are selected, how the diff is taken (consecutive: one diff from the oldest's parent; two apart: A..B with switches to reverse it or take it from the merge base; scattered: each commit's diff by file) and a line per commit, the diff comes from `selection_diff`, and the right-click menu offers Cherry-pick N Commits, Revert N Commits, Squash N Commits… (consecutive, no merges), Copy Commit IDs and Copy Short IDs, as in the macOS app. Working Copy (a page next to History, switched in the sidebar): the commit message (subject, body, amend, which fills in HEAD's message), the changed files with a check for whether each goes into the next commit (the index's state itself, partly staged shown as mixed; conflicts first), and the selected file's diff. The diff is one diff from HEAD to the working tree with a mark per changed line for whether it is in the index (`working_diff_combined`; clicking a mark includes or excludes that line, and lines picked with click, Shift and Ctrl, or a hunk's header, are included, excluded or discarded with the buttons). Files that cannot be shown that way get a switch between the working tree side and the staged side. Status is reread when the index or the working tree changes. The labels follow the macOS app (Summary, Amend, Commit / Amend Commit with Commit and Push and Amend Last Commit, Changes with staged / total, Unstaged / Staged, Stage Lines / Unstage Lines, Discard Lines / Discard File); each file shows its line counts (`workingStats`) and, on hover, a button to discard its changes (asked first; untracked files are deleted, which Undo cannot bring back); the list can be filtered by path and shown, as in the macOS app, as paths, as a directory tree (single-child directories joined into one level, folders folding on click) or by file name with the parent directory dimmed; and a conflicted file shows its content with markers (`conflict_view`, Current and Incoming tinted) with Take Current File, Take Incoming File, Open Merge Editor and Mark Resolved (asked first when conflicts remain). The merge editor opens in its own window like the macOS app's: Current, Result (editable, starting from the working tree's content) and Incoming side by side, with Base at the left when the conflict has a common ancestor (diff3); conflicts are tinted in every pane, those already resolved dimmed in the side panes, and the panes scroll together, aligned at the conflicts. The selected conflict (moved with ∧ ∨ or Ctrl+Alt+↑↓, or by clicking in a pane) is resolved with Accept Current, Accept Incoming, Accept Both or Accept Base, and ✨ Magic Merge resolves what the core's rules can; each replaces only the changed part of Result, so Ctrl+Z undoes them one at a time. On opening, the unmistakable conflicts (both sides the same, one side changed) are resolved (Settings > Git can turn this off). Save (Ctrl+S) and Save & Mark Resolved (Ctrl+Return, asked first when conflicts remain) write with `saveMerge`, and closing with unsaved changes asks first. The conflicts are computed with `amonhen_core::conflict` in the app, since it works on text only, and the sides are read with `mergeSides`, so it works through a daemon too. `--snapshot out.png` and `--measure-scroll`. Measured with GTK on macOS (linux, 1.48M commits, 40 rows per frame): the History snapshot takes p50 3.2 / p95 4.1 ms, of which the graph is about 0.1 ms and most of the rest is Pango shaping the newly visible rows on the main thread. With the cairo renderer the main thread is p50 5.7 / p95 6.8 ms per frame at 60 Hz (11 dropped frames of 600); the GL renderer on macOS runs at half rate regardless of the work, so the GPU renderers still need measuring on real Linux. On Ubuntu 24.04 (GTK 4.14, GNOME on Xorg, NVIDIA RTX 5060 Ti, 60 Hz; a repository with 248k commits, 40 rows per frame) the main thread takes p50 1.6 / p95 2.2 ms per frame (History snapshot p50 1.1 ms) with the default renderer, and about the same with vulkan, ngl and cairo. About 220 of 600 frames are still dropped, but just as many at 1 row per frame (0.8 ms of work), so that is the X11 session's frame pacing rather than the app. In a Wayland session on the same machine, frames are no longer dropped: with the default renderer (ngl) the main thread takes p50 1.5 / p95 2.2 ms per frame at 40 rows per frame with 2 of 600 frames dropped (0.6 / 1.0 ms and none at 1 row per frame), ngl and cairo are about the same, and vulkan is p50 2.5 / p95 3.6 ms with none dropped at 40 rows (19 at 1 row, around a 146 ms stall at the start). At 200% (Xwayland with `GDK_SCALE=2`, since Wayland takes the scale from the compositor; the window fills the 1920×1080 screen, about twice the pixels of the 1280×760 window at 100%) at 40 rows per frame, cairo is p50 1.7 / p95 2.5 ms and vulkan p50 2.3 / p95 3.9 ms, both about the same as at 100%: on this CPU (Ryzen 9 9950X3D) cairo's software rendering does not grow with twice the pixels, and vulkan spends more on the CPU and stalls once at the start (191 ms). With cairo the app does not touch the GPU (it is absent from `nvidia-smi`; it paints on the CPU into shared memory and mutter uploads it), so the main thread's time leaves out the GPU's drawing for ngl and vulkan and the compositor's upload for cairo. From the start of a frame (when the scroll advances) to the presentation time the compositor reports (`GdkFrameTimings`), every renderer takes the same whole frames: on Wayland p50 33.3 ms (2 frames) with p95 33.7 (ngl), 33.9 (vulkan) and 34.4 ms (cairo), and through Xwayland at 200% about 48.6 ms (3 frames) for all three. The delay is set by the compositor's pipeline, not by how the app draws (the macOS app likewise shows 2 frames through WindowServer). The app does not pick a renderer and leaves it to GTK (`GSK_RENDERER` still works). Ubuntu's fonts are larger than macOS's and are given in pixels, so History's row height follows the font and smaller fonts are scaled in the same unit; History and the diff use the theme's `view` background so dark themes work. Blame and File History open in tabs next to the repository's tab, with the same toolbar, as in the macOS app (they stay open when the repository tab closes), from a file header in History's diff (Blame at <commit>, File History) and from a Working Copy file's right-click (Blame, File History): Blame groups lines by commit with the ID, author and date on a group's first line and the subject on the second, shading every other group, and File History lists the commits that changed the file (following renames) with that commit's diff of the file; both are `GtkListView`s, and double-clicking (activating) a row selects its commit in History. Activity (the primary menu or Ctrl+Alt+A) opens a window with the macOS app's tabs, reread every second while open and rebuilt only when their contents change: Operations (the git processes and core commands from `amonhen_model::activity`, plus the daemon's through `remoteActivity` read in the background, newest first, with ✓ / ✗ / ● for running ones with their progress and a cancel button, filtered by kind, failures only or text, and exported as JSON), History (the undo log, with Undo on the newest and Undo Back to Here on the others), Performance (History and status reloads and diff loads: count, p50, p95, max and last), Events (what changed when the watcher reported refs, the index or the working tree) and Daemon (the shared daemon's pid, version, uptime, connections and repositories, with start and stop). Settings (the primary menu or Ctrl+,) has the macOS app's tabs (General, Git — the Repository Settings screen at the all-repositories level, with Programs and Environment Variables —, SSH Hosts, Accounts, Appearance, Theme, Diff & Merge, AI and Performance) under the same keys. They are kept in `~/.config/amonhen/gtk.ini` (a GLib key file; GSettings needs a schema installed, which an unpacked executable does not have), along with the Working Copy's list layout, so the next window uses it too. Packaging: `scripts/package-gtk4.sh` builds `dist/amonhen-gtk-<version>-linux-<arch>.tar.gz` on Linux (the executable, the Linux engines from `dist/engine` to push over SSH, a `.desktop` file, the icon and `install.sh`, which puts them under `~/.local`, adds the app to the desktop's list and installs the bundled engine for the shared daemon); GTK itself is not bundled, so it needs GTK 4.14 or later (Ubuntu 24.04, Debian 13 and later). The same contents also go into a `.deb` and an `.rpm` that install under `/usr` (the executable and engines in `/usr/lib/amonhen-gtk`, linked from `/usr/bin/amonhen-gtk`), depending on the libraries the executable links to (`dpkg-shlibdeps`, rpmbuild's own) and git; a snapshot's version is written with `~` (`0.2.20~snapshot.5+abc1234`) so it sorts before the release. They are not signed: what shows where they came from is the build provenance attached to releases (`gh attestation verify`), and updating is installing the newer package. CI builds the package on Ubuntu 24.04, and releases and snapshots carry it for x86_64 and aarch64 (`build.yml`'s `gtk` job, with the version shown in About). Brought close to the macOS app afterwards: menus and shortcuts from the shared command table (`crates/commands`; every command is wired), confirmations and the status bar, the Push, Pull and Fetch sheets, History's display options and edit mode with the rewrite preview, the sidebar's arrangement (favorites, stacks, archive, filter, tags and remotes), Stashes, Reflog, Range Diff, patches, Repository Settings, Repositories and Quick Open, tabs, worktrees, GitHub (CI marks, avatars, pull requests), AI (`crates/assist`, Claude Code or Codex), and window backgrounds and syntax themes (see "Window background and themes"). What each front end has, feature by feature, is in [frontends.md](frontends.md). Windows: the skeleton was chosen with a prototype (`apps/windows`, a separate Cargo workspace): WinUI 3 from Rust with windows-reactor (windows-rs 0.100), History drawn with Direct2D and DirectWrite into a SwapChainPanel (a composition swap chain, `FLIP_DISCARD` with a waitable object at a frame latency of 1). The same renderer also runs in a plain Win32 window (`--host win32`), and a GPUI version (`apps/windows/gpui`, gpui 0.2.2) was built for comparison. Measured on linux (1.48M commits) on an x64 Windows 11 machine at 1920×1080 and 59 Hz. Scrolling 40 rows per frame, Win32 and WinUI 3 both reach Hardware Composed: Independent Flip and show a frame one refresh after it starts (p50 16.2–16.4 ms), with the main thread at p50 about 3 ms and 2–3 of 600 frames dropped; long straight edges are clipped to the visible area first, since Direct2D builds their outline off screen too (18–73 ms before the fix). The first History paint takes about 200 ms with Win32, 290 ms with WinUI 3 and 320–370 ms with GPUI. A click (one page of scrolling), from when the OS took it (raw input in another process) to the screen, p50: Win32 30.9 ms drawing only when needed (sporadic presents fall back to DWM composition, 2 frames) and 24.1 ms when it keeps presenting every frame (it stays on Independent Flip); WinUI 3 31.9 ms when it draws as soon as the click arrives (waiting for the next `Rendering` adds about 16 ms), and still about 32 ms when it keeps presenting (the SwapChainPanel stays about 2 frames); GPUI 39.0 ms with its default DirectComposition swap chain (always composed; 28.4 ms from present to screen while scrolling, against 13.7 for Win32) and 23.4 ms with an HWND swap chain (`GPUI_DISABLE_DIRECT_COMPOSITION`; it presents every frame, but queues about 2 frames while scrolling). Input injected with `SendInput` reaches every process about 9.6 ms later while a WinUI 3 window is in front (0.4 ms with a Win32 window). WinUI 3 takes pointer presses before window procedures and message hooks, so subclassing its child windows, a `WH_GETMESSAGE` hook, raw input on another thread and a child HWND over the panel all failed to avoid it; whether real mouse input is affected was not measured. Decision: WinUI 3 from Rust, accepting about half a frame more than Win32 on clicks in exchange for the platform's controls. History draws as soon as input arrives, and the renderer and History handling stay independent of the window, so the skeleton can be revisited. Display times come from DXGI frame statistics, and from PresentMon for GPUI (`measure.ps1`, `measure-input.ps1`).
- [x] 20. Branch operations. Done: the sidebar's Branches arranged for getting around (Favorites ★ in the order chosen by dragging, the current branch with the branches it is built on, the default branch, the active branches newest first with `/` folders, then Inactive and Archived folded), branches built on another one nested under it (↳; the base is the upstream's local branch, else the first branch reached walking back along the tip's first parents: one whose tip is there, or a pushed branch one of whose own commits is there — own meaning on its first-parent line and newer than where it was created, read from its reflog, so a base that moved on is not taken for the branch stacked on it; the default branch's history counts for no branch, and a pushed branch is stacked like any other; `crates/core/src/branches.rs`, `{"op":"branchGroups"}`), marks at the right of a row (merged into the default branch, upstream gone, checked out in another worktree, ahead/behind, editing) with a popover explaining each and offering the next step (Delete Branch, Archive, Open Worktree), Archive and Favorites kept in git's config (`branch.<name>.amonhenArchived`, `amonhenPinned`), and History showing a branch together with its upstream when they have diverged, and rebasing or editing History moving the branches stacked under the current one along when git's `rebase.updateRefs` is true (a rebase leaves it to git, and a History edit puts `update-ref` lines in its todo, from git 2.38; branches checked out here or in another worktree stay, as git leaves them; Undo restores them too, writing the refs that are not checked out in one `update-ref --stdin` transaction; renaming a branch is undone by renaming it back, so its config and reflog come back), and showing ahead of time which files a merge, pull or rebase would conflict in (`predictMerge`: `git merge-tree --write-tree --name-only`, which touches neither the worktree nor the index; in the Pull sheet when both sides have new commits, in the Merge… and Rebase… sheets each time the choice changes, and in a branch's popover for a merge into the default branch, checked once when it opens; for rebase it is an estimate from the final result; git older than 2.38 can't do it, so it says it can't tell; also `amonhen merge-check`; 50–90 ms per check on linux), and merging several branches, tags or commits in one commit as `git merge a b c` does (an octopus merge; "Merge N into …" on several rows selected in the sidebar or History opens a sheet with them in merge order, reordered by dragging, the conflicts expected for each checked on top of the ones before (`predictMerge` with an array: merge-tree over the result so far, kept as a temporary commit with no ref) and the message git will write; git stops without recording conflicts when one before the last conflicts, so the sheet offers to put that one last or to merge them one by one (`oneByOne`: a merge commit each, stopping at a conflict with the rest listed; one Undo for all), and offers one by one again if git gives up anyway; git older than 2.38 leaves the part merged so far in the worktree when it gives up, with no MERGE_HEAD for `merge --abort`, so the backend puts it back with `reset --merge`, as newer git does; no-ff and squash are left to git's settings, as for a single merge; `amonhen merge-check a b c`), archiving or deleting several branches selected in the sidebar at once, and a per-repository default branch (`amonhen.defaultBranch`, in Repository Settings > Branches) for repositories without `origin/HEAD`, `main` or `master`, and Clean Up Branches… (Repository menu and the Branches heading's menu; `branchCleanup`, `deleteBranches`): one sheet listing, under a heading per reason, the branches merged into the default branch, those whose pull request was merged on GitHub by squash or rebase (merged PRs read with `gh pr list --state merged` by the app, matched by head branch name and tip, shown with the PR number, deleted with `-D`) and those whose upstream is gone without being merged (unchecked, `-D`); the current branch, favorites, branches checked out in a worktree, the default branch and branches created at its tip with no commit yet (told by the reflog, so a branch merged by fast-forward is still listed) are left out; the checked ones are deleted together, one Undo for all (pruning upstreams itself is git's, through `fetch.prune` or a remote's Prune), and the same pull requests (read with the open ones, at most every 30 seconds) giving such a branch the merged mark in the sidebar, "Merged by pull request #123" in its popover, and a plain confirmation naming the pull request when it is deleted (`branchGroups` with `pullRequests`)
- [x] 21. Rewriting operations and stacked branches (see "Rewriting operations and stacked branches"). Done: Amon Hen
  no longer turns `rebase.updateRefs` on by itself; the setting at the user (this Mac's `--global`, from a repository's row set for all repositories) and
  repository levels (the repository's Settings page, which writes only `--local` and shows in a badge when the user's
  `--global` is in effect; `{"op":"gitVersion"}` and `configSet` with `"scope":"global"`), disabled below git 2.38
  with the version found; Repository Settings moved from a sheet into a Settings page in the sidebar's Workspace and
  redone from the person using it (ux.md chapter 4, U20); the `rewritePreview` command (the branches that move or stay
  and why, their upstreams, and a per-commit conflict forecast replaying each commit with `merge-tree --merge-base`,
  git 2.40), shown in History's edit mode and the Rebase sheets; `amonhen rewrite-preview`; the Rebase sheets drawing
  the before and after like History with "Also move the stacked branches" for that operation only (`updateRefs` on
  `rebase`, `rewrite` and `rewritePreview`, git's `--update-refs` / `--no-update-refs`), and the same checkbox in the
  edit mode's status bar (the edit mode itself is its drawing). The VSCode extension confirms a rebase and a History
  edit with the same preview in a modal's detail, with a second button to move or keep the stacked branches this once;
  through the shared daemon its History edits go to the core's `rewrite`, and on the git execution layer it confirms
  without a preview.
- [x] 22. A History cache whose writes are proportional to the change (see "History persistent cache"): the commit table oldest first with appends and cuts, the topological order as a separate table, an atomic state file, gathered writes, the layout computed after opening and published progressively, the layout passed from the daemon in shared memory, the bytes written in Activity, and the cache's size and clearing in Settings > Performance
- [x] 23. Auto-update with Sparkle 2 (see "Auto-update (Sparkle 2)" under "Distribution"). Done: Sparkle bundled and signed in the `.app`, the feed and public key written to `Info.plist` for Developer ID builds, "Check for Updates…" and the Updates section in General, `<zip>.sparkle` signed with `sign_update` and put on the Release, and both appcasts written by `scripts/build-site.sh` and deployed by `pages.yml` after a stable release and a snapshot. The EdDSA key pair is made (the private key in the `release` environment's `AMONHEN_SPARKLE_KEY`, the public key in `apps/macos/sparkle-public-key.txt`). Checked by updating snapshot to snapshot (0.2.19-snapshot.27 to 33) and stable to stable (0.2.19 to 0.2.20): the notice and notes, the download and EdDSA check, the swap on quit, still notarized afterwards, and the engine's `current` moved on the next launch. A running shared daemon of the same build id keeps serving, as with any engine update
