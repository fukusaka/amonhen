# gix for reading, git for writing

[日本語](../ja/journal/2026-10-15-gix-reads-git-writes.md)

**Adopted**, 2026-10-15, in the first plan.

## What was needed

Reading History without delay, and operations that behave exactly as git does.

## Decision

- **Reading**: gix, inside the app's own process. Starting `git` costs about 6 ms each time, and its output has to be copied through a pipe. gix can also read commit-graph directly.
- **Writing**: start `git`. Rebase, merge and push are left to git itself, so they stay correct and compatible.

Some reading still goes to `git`, such as Working Copy's status and File History.

## Not adopted

- **`git` for everything**: the cost of starting it, for every read.
- **gix for everything**: the plan saw a risk that gix would not keep up with writing and with special repositories (reftable, sparse checkout, partial clone).

## Measurements

Loading History, on Apple Silicon with a release build, against `git rev-list --all --topo-order`:

- android/development (34,261 commits) with commit-graph: gix 31 ms, git 111 ms
- The same without commit-graph: gix 267 ms, git 286 ms
- coreutils (30,176 commits) without commit-graph: gix 157 ms, git 225 ms

## What followed

gix's own walk in topological order read every commit twice, which took 28 s on the linux repository. The walk and the sort are now our own, and read each commit once.

## What would reopen it

Not recorded for the desktop.

`git` can't be started on a phone or tablet. The plan was to write there with gix and libgit2, but that has not been built: the iPhone and iPad app leaves git to the machine it connects to ([ios.md](../ios.md)). Opening repositories kept on the device itself would raise the question again.

## Sources

- [design.md](../design.md), "Technology choices" and "Risks and validation"
- [Measurements](../measurements.md#reading-history), "Reading History"
- Commit `0c986acf4` (the first plan)
