# Placeholders in commit templates

[日本語](../ja/journal/2026-10-25-template-placeholders.md)

**Built, then taken out** the same day, 2026-10-25. No release had them.

## What was built

Commit message templates could contain placeholders, filled in when the commit box opened:

- `{branch}`, `{branch-name}` and `{base}` for branches
- `{issue}` and `{ticket}`, taken from the branch's name
- `{name}`, `{email}`, `{repo}`, `{date}`, `{time}` and `{datetime}`

## Why it was taken out

The reason was not recorded. The commit and the pull request only say that a template now goes into the commit box as written.

## What replaced it

Nothing. The templates themselves stayed: shared ones, one of the repository's own, or a file.

## What would reopen it

Not recorded. The code that filled them in is in the commits below.

## Sources

- [#69](https://github.com/fukusaka/amonhen/pull/69)
- Commits `f812b96a9` and `c086d5f81` (built), `39daf55a5` (taken out)
