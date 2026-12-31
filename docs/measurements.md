# Measurements

[日本語](ja/measurements.md)

What was measured, under which conditions, and what the numbers led to. The targets and how to measure are in [design.md](design.md#speed-targets-and-measurement). The terminal front end has [a log of its own](tui-measurements.md).

Taken by hand, on release builds and an Apple Silicon Mac unless a section says otherwise. CI doesn't run them.

**On this page**: [History of a large repository](#history-of-a-large-repository), [Reading History](#reading-history), [Adding to the commit-graph](#adding-to-the-commit-graph), [File History](#file-history), [Graph layout](#graph-layout), [Lanes in real repositories](#lanes-in-real-repositories), [Scrolling](#scrolling), [Selecting a commit](#selecting-a-commit), [Ancestor emphasis](#ancestor-emphasis), [Memory for row text](#memory-for-row-text), [Working Copy status](#working-copy-status), [Syntax colors](#syntax-colors), [Over the daemon](#over-the-daemon), [The first cache format](#the-first-cache-format)

## History of a large repository

linux: 1,485,021 commits, 952 refs.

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

Four fixes led to these numbers:

- **Each commit is read once.** gix's topological walk read every commit twice and decoded it again the second time (28 s).
- **Fewer hash lookups when sorting.** Three lookups per commit in a table of 1.5M entries missed the cache (0.91 s). The first 8 bytes of the object ID are now the hash (`OidMap`), and parents become indices once (0.22 s).
- **Layout looks up lanes by index.** It scanned every lane on every row (1.0 s with 821 lanes, now 0.18–0.23 s).
- **Only new commits are added** when the starting points change, instead of reading everything again.

## Reading History

Collecting the starting points and walking in topological order, with `crates/backend-gix/examples/walk.rs`.

| Repository | Commits | gix | `git rev-list --all --topo-order` |
| --- | --- | --- | --- |
| android/development (without commit-graph) | 34,261 | 267 ms | 286 ms |
| Same (with commit-graph) | 34,261 | 31 ms | 111 ms |
| coreutils (without commit-graph) | 30,176 | 157 ms | 225 ms |

- A commit-graph makes it almost nine times as fast.
- Without gix's object cache, android/development without a commit-graph takes 1.3 seconds. It is set to 64 MB (`object_cache_size_if_unset`).

## Adding to the commit-graph

linux, on a copy made with `git clone --shared`, with a commit-graph written that many commits before the tip. Times are before → after adding them.

| Commits not in commit-graph | Adding them | Loading History | File History, first 100 (`kernel/sched/core.c` / `MAINTAINERS`) | `git rev-list --count` of those commits |
| --- | --- | --- | --- | --- |
| 17,180 (a merge window) | 1.7 s | 542 → 521 ms | 0.09 → 0.08 s / 0.12 → 0.06 s | 0.24 → 0.06 s |
| 98,901 (a year) | 13 s | 771 → 548 ms | 0.15 → 0.09 s / 0.13 → 0.07 s | 1.23 → 0.11 s |

Adding takes time in proportion to the new commits: 0.05 s for 1, 0.3 s for 1,526 and 0.7 s for 5,212. Writing the whole graph again takes 141 s, so there is no threshold on the count. With nothing new, git writes nothing (30 ms).

## File History

`amonhen run` on linux, on the same kind of copy, against `git log --follow`.

| File | `--follow` | Now | Now, with Bloom filters | Commits (`--follow` / now) |
| --- | --- | --- | --- | --- |
| `kernel/sched/core.c` (renamed) | 86 s | 1.6 s | 0.74 s | 2,924 / 2,909 |
| `drivers/net/ethernet/intel/e1000/e1000_param.c` (renamed) | 28 s | 1.7 s | 0.48 s | 38 / 38 |
| `mm/page_alloc.c` | 13 s | 1.2 s | 0.52 s | 2,285 / 2,279 |
| `MAINTAINERS` | 10 s | 3.7 s | 1.4 s | 12,808 / 12,757 |
| `COPYING` | 9.5 s | 0.56 s | 0.25 s | 6 / 4 |

Which commits only `--follow` shows, and why it isn't used: [File History without `git log --follow`](journal/2026-10-23-file-history-without-follow.md).

## Graph layout

A synthetic history, with criterion (`crates/core/benches/graph.rs`).

| Item | Time |
| --- | --- |
| Full layout of 100k commits | 9.4 ms |
| Full layout of 1M commits | 90 ms |
| First 60 rows of 1M commits | 1.3 ms |
| Recompute after adding 10 commits to 1M commits | 6.9 ms |
| Searching lines overlapping the visible 60 rows | 0.9 µs |

## Lanes in real repositories

With `crates/core/examples/layout.rs`.

- **coreutils** (30,176 commits): 1.2 ms.
- **android/development** (34,261 commits, 318 starting points): 17 ms. Many release branches spread it to 673 lanes.
- **linux** (1.48M commits): a row is crossed by 365 lines at the median, and the largest lane number is 452 at the median. In topological order they are 303 and 637, so the order of the commits doesn't solve it.

That is why lanes are packed: see [Many lanes](design.md#many-lanes).

## Scrolling

`AmonHen <repo> --measure-scroll`: 600 frames, 1.5 rows each, a 60Hz display.

| Repository | Main-thread work p50 / p95 | Until the GPU finishes drawing p50 / p95 | Until display | Dropped frames |
| --- | --- | --- | --- | --- |
| coreutils | 1.9 / 2.5 ms | 2.2 / 2.8 ms | 33.3 ms | 0 |
| android/development | 2.2 / 4.2 ms | 2.3 / 4.2 ms | 33.3 ms | 0 |

- **Display takes 2 frames.** In a window, WindowServer composites at the next refresh and shows it at the one after. The app can't shorten that. This is with the graph presented together with the table; the render thread below came later.
- **The slowest frames** (8–12 ms) were reading the subjects of a new chunk. Reading them in the background, with the neighboring chunks, brought it to p95 2.0 ms and at most 2.6 ms.

linux with a 120Hz display, 40 rows per frame:

- **Text cells** drawn on the CPU took about 60% of the Core Animation commit: 532 of 600 frames were shown. Drawing the text with Metal and using 3 drawables brought it to 599, with p50 2.1 and p95 2.5 ms on the main thread.
- **Laying out row text** when its chunk is read, not when it is drawn, brought the main thread from p50 3.35 / p95 3.93 ms to 1.09 / 1.72 ms.
- **Calls into the core** (lines, lanes, commit IDs) take 0.03 ms or less per frame in all.

The render thread and what it was compared with: [History drawn on one render thread](journal/2026-11-12-history-render-thread.md).

## Selecting a commit

`--measure-select N` on linux, going to distant rows.

| Until it appears | Before p50 / p95 | After p50 / p95 |
| --- | --- | --- |
| The diff | 24.4 / 46.9 ms | 8.1 / 15.4 ms |
| The message | 12.4 / 39.2 ms | 6.9 / 11.1 ms |

Reading is quick: 1.1 ms for the changed files and 0.7 ms for a diff. The delay was waiting, and four changes removed it:

- Refs are no longer read from disk for every commit shown (15–30 ms).
- Prefetching and syntax colors have a lower priority than the details.
- Reading starts without waiting for the main thread to draw.
- The first file's diff is read together with the changed files.

## Ancestor emphasis

With `crates/core/examples/lineage.rs` on linux, 1.74M lines.

- The whole History takes 9–25 ms, too much for every hover.
- Extending by 150,000 rows takes about 2 ms, at most 4 ms. Reaching the end of linux at once takes 20 ms.
- A hash table for the lines that light up took 11–31 ms for 200,000 rows, as nearly every line lights up. An array is used instead.
- Fast scrolling is unchanged (p50 1.07 ms on the main thread).

From the key to the emphasis, 3 runs of 20 keys, median, on 60Hz displays:

| App | Whole History in the background | Only the rows drawn |
| --- | --- | --- |
| macOS (M1 Max), a small repository and linux | 83–86 ms | 52 ms |
| GTK4 (Ubuntu 24.04, GNOME on Wayland), 60,000 commits | 32.5 ms | 15.5 ms |
| GTK4, 600,000 commits | 32.9 ms | 16.1 ms |

Most of the time on macOS was waiting for the main thread's next frame twice: on macOS 26, work queued while a key is handled runs only at the next frame. The render thread then brought 52 ms to about 31 ms.

## Memory for row text

Scrolling linux quickly from top to bottom, physical memory (`footprint`):

- Keeping every chunk: 4 GB after 8 seconds, and still growing.
- Keeping the 24 nearest: 300–380 MB. Scrolling is as fast (p50 1.14 ms on the main thread).

## Working Copy status

`crates/core/examples/status.rs`, from the second run on.

| Repository | Plain git status | untracked cache | + fsmonitor |
| --- | --- | --- | --- |
| linux (96,080 files, local macOS) | About 500 ms | 125 ms | 45 ms |
| A repository with 73,545 files (Linux on an SSH host, over the daemon) | 115 ms | 32 ms | Not available |

Most of the time goes to finding untracked files (373 ms on linux).

## Syntax colors

`cargo run --release -p amonhen-syntax --example highlight -- <file>`, on files from linux.

| File | Size | Time |
| --- | --- | --- |
| kernel/fork.c | 3,431 lines, 84 KB | 16 ms |
| kernel/workqueue.c | 8,644 lines, 245 KB | 29 ms |
| drivers/gpu/drm/amd/amdgpu/gfx_v10_0.c | 10,253 lines, 451 KB | 58 ms |

The first file of each language takes 8–14 ms more, to load its queries.

## Over the daemon

`cargo run --release -p amonhen-remote --example daemon_cost -- <amonhend> <repo>`, on linux, with the daemon as a child process on the same machine. SSH's delay and bandwidth are not included. The last column is after the transfer was cut and compressed with LZ4.

| Item | Time | Received at first | Received now |
| --- | --- | --- | --- |
| First load of History | 2.4 s | 54 MB | 47 MB |
| Reloading History, no change | 29 ms | 19 KB | not measured again |
| 256 rows of subjects and so on | 3 ms | 502 KB | 13 KB |
| Changed files and the first diff | 3 ms | 127 KB | 56 KB |
| Subject search | 1.4 s | 1.37 GB | 5 MB |

Commit IDs barely shrink, so the first load stays large. After it, only what is new is sent.

## The first cache format

One file with the commit table and the layout. The current format and its numbers are in [History persistent cache](design.md#history-persistent-cache).

| Item | Time |
| --- | --- |
| Writing 1M commits | 19 ms |
| Reading 1M commits (mmap + integrity check + building the line index) | 8.1 ms |
| Open android/development and show History (with cache) | 3–4 ms |
| Same (without cache, read and shown in the background) | About 400 ms |

- Most of the reading was the integrity check and building the line index. mmap itself was nearly 0.
- Lines grew from 16 to 24 bytes when they began to hold the child's and parent's rows, and linux's cache from 103 to 117 MB. The times barely changed.
