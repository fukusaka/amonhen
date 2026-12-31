# A History cache that writes only what changed

[日本語](../ja/journal/2026-11-12-history-cache-append.md)

**Adopted**, 2026-11-12. It replaced the first cache, of 2026-10-15.

## What was needed

History opens at once because its commits are kept in a cache. The first cache was one file with the commits and the graph's layout, and rows were numbered from the newest. A new commit moved every number, so any change rewrote the whole file.

On linux (1.49 million commits) that was 117 MB each time. This repository's own reflog showed 40–150 such changes on a usual day. At linux's size that is 5–18 GB a day.

## Options for the layout

- **Keep it, and rewrite the part that changed**: changes further back, such as a branch from 100 commits ago or checking out an old tag, still wrote 6–37 MB.
- **Keep only checkpoints**: nearly all of them change when a long branch appears.
- **Don't keep it**: compute it after opening. All of linux takes about 0.2 seconds, and the first screen 0.7 ms.

## Options for the topological order

- **A full second table**: 60 MB more on linux.
- **Sort again on every open**: the first screen comes 120 ms later on linux.
- **One table of commits, and a small table of row numbers for each order**: 6 MB on linux.

## Decision

- The commits are only added to, never rewritten. Each order has its own table of row numbers.
- The layout is not kept. The first rows are laid out at once and the rest in the background.

## Result

On linux, a commit, a fetch, a rebase or a checkout writes 19–38 KB instead of 117 MB. Opening takes about 10 ms.

## What it costs

The layout is computed on every open. Until it is done, rows further down have no graph.

## What would reopen it

Not recorded.

## Sources

- [#359](https://github.com/fukusaka/amonhen/pull/359)
- [design.md](../design.md), "History persistent cache", which has the format and the measurements
