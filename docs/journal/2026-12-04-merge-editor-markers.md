# Conflict markers and Accept buttons in the merge editor

[日本語](../ja/journal/2026-12-04-merge-editor-markers.md)

**Built, then taken out** on macOS, 2026-12-04.

## What was built

In October 2026, a merge editor with three columns: Current, Result and Incoming. Result showed git's conflict markers. A row of buttons above resolved the selected conflict: Accept Current, Accept Incoming, Accept Both and Accept Base.

## Why it was taken out

It was hard to use at its root:

- The names Current and Incoming meant little. During a rebase they are also easy to mix up, because git's "ours" is then the branch being rebased onto.
- When both sides are kept, it should be possible to choose which comes first.

## Options

Three mock-ups were compared:

- **Three columns, without markers**
- **One conflict at a time**, with a list on the left
- **Three columns for choosing, details in a panel below**

## What replaced it

The first one:

- An unresolved conflict is a dashed box in Result.
- Round buttons between the columns put a side in or take it out. The order of pressing is the order in Result. Sides can also be dragged.
- The columns are named after the branches or commits.

Saving with conflicts left still writes the markers to the file.

## Not done yet

- GTK4 and Windows still have the old form.
- Folding what didn't change, and showing what git merged by itself, were in the mock-up but are not built.

## What would reopen it

Not recorded.

## Sources

- Commit `fb4c69125` (the three columns), [#1036](https://github.com/fukusaka/amonhen/pull/1036)
- Notes from the discussion
