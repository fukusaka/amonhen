# The history of a range of lines

[日本語](../ja/journal/2026-10-30-line-history.md)

**On hold** since 2026-10-30.

## What was considered

Showing which commits changed a range of lines, as `git log -L` does.

## The design so far

- **Where it starts**: select lines in Blame, a file or a diff, and choose it from the context menu. Inside a function, the whole function can be followed.
- **The screen**: two columns, as in File History. The commits that changed the range are on the left, and only the hunks inside it on the right.
- **While it runs**: results appear as they are found, and it can be stopped.
- The CLI and the VSCode extension get it too.

## Why it is on hold

Improving the diff view comes first. The idea itself was not turned down.

On 2026-11-05 [a wider idea](2026-11-05-one-content-view.md) was put on hold as well: one screen for a file's contents that switches between the diff, the whole file and the file tree, with search, Blame and line history on top. If that is built, line history belongs in it.

## Open questions

- Can the range be changed after the screen is open?
- Can it be followed across a rename? git's limits here were not checked.

## When it is taken up again

After the diff view's improvements, starting from the design above.

## Sources

Notes taken during the discussion. The design is written down only here.
