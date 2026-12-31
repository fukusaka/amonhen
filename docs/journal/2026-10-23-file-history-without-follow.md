# File History without `git log --follow`

[日本語](../ja/journal/2026-10-23-file-history-without-follow.md)

**Adopted**, 2026-10-23.

## What was needed

File History should follow a file through its renames, and stay quick in a repository the size of linux.

## Why not `git log --follow`

`--follow` turns off history simplification and the commit-graph's Bloom filters for paths, so git walks every commit. On linux that took 9.5 to 86 seconds a file.

## Decision

- Walk with `git log --no-merges -- <path>`.
- When the oldest commit found created the path by a rename or a copy (`git diff-tree -C`), go on from its parent with the old name.

The same files take 0.6 to 3.7 seconds, or 0.25 to 1.4 with Bloom filters. The table is in [Measurements](../measurements.md#file-history).

## What it costs

A few commits that `--follow` shows are missing: 15 of 2,924 for `kernel/sched/core.c`, 51 of 12,808 for `MAINTAINERS`. They are:

- changes on side branches that a merge dropped
- files of the same name in a history merged from another root
- changes to the old name on a branch that was merged after the rename

Copies are followed only from files that the same commit changed. `--follow` also looks at the others.

## What followed

Merges can be included since 2026-10-24 ([#59](https://github.com/fukusaka/amonhen/pull/59)). git prints no file name for a merge, so the path at that point is added.

## What would reopen it

Not recorded.

## Sources

- [design.md](../design.md#file-history), "File History"
- Commits `8edd1b8f7` and `e8d89f988`, merged with [#54](https://github.com/fukusaka/amonhen/pull/54)
