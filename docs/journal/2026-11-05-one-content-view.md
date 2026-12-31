# One screen for a file: diff, whole file, tree and search

[日本語](../ja/journal/2026-11-05-one-content-view.md)

**On hold** since 2026-11-05.

## What was considered

Searching a commit's files (`git grep`), browsing its tree, Blame and [line history](2026-10-30-line-history.md) all need the same thing: a place that opens one version of a file at a given line. The diff showed only what changed. Built one by one, each would get a screen of its own.

## The design so far

The diff becomes a screen for a file's contents, with three ways to look at it:

- **Diff**: only what changed, as now
- **Whole file**: one version of the file, with the changed lines marked
- **File tree**: only the changed files, or all of them

The rest sits on top. Search looks through the tree and opens its results in the whole file. Blame is a column beside it. Line history starts from its context menu.

Search is for what an editor can't do: reading an old version, looking across branches, looking on an SSH host, and a last check before a release. Searching the working tree is left to the editor.

## Why it is on hold

Other work came first. The idea was not turned down.

## What has been built since

History's All Files, on 2026-11-23, shows the whole tree of a commit and whole files. Searching the contents of a commit's files is still missing, and Blame still has a tab of its own.

## Open questions

- Does "improving the diff" also mean the diff itself, such as telling moved lines apart?
- What else belongs on this screen?

## When it is taken up again

Start from the open questions, and from what All Files already does.

## Sources

Notes taken during the discussion. The design is written down only here.
