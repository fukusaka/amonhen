# Every worktree's changes inside Working Copy

[日本語](../ja/journal/2026-10-18-worktree-changes.md)

**Built, then taken out** the same day, 2026-10-18.

## What was built

In a repository with several worktrees, Working Copy listed the changes of all of them:

- The worktree being edited came first, under its name.
- Every other worktree had a heading of its own, closed when it had no changes.
- A file of another worktree showed its diff read-only, with a button to edit that worktree.

## Why it was taken out

With many worktrees, the list was hard to scan.

## What replaced it

The sidebar lists the worktrees under Working Copy, each with its number of changes. Picking one edits it. Working Copy shows only the changes of the worktree being edited.

The idea behind it stayed: see every worktree together, edit one.

## What would reopen it

Not recorded.

## Sources

- [ux.md](../ux.md), section 14
- Commits `d8ad5cf5b` (built) and `b74711b43` (moved to the sidebar)
