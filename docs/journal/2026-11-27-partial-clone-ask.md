# A partial clone fetches contents only when asked

[日本語](../ja/journal/2026-11-27-partial-clone-ask.md)

**Adopted**, 2026-11-27. It replaced fetching without asking, of 2026-10-30.

## What was needed

A partial clone leaves the contents of files on the remote until they are needed. History failed on such a clone at first, so the missing contents were fetched before a diff was shown.

That went too far. Opening History with the newest commit selected was enough to fetch the earlier version of every file in it. People make a partial clone to avoid exactly that.

## Options

- **How to ask**: a sheet that stops everything, or a band in the screen with a button
- **When to ask**: always, or only above some amount
- **Where**: the screens that read, or also the operations that write

## Decision

- A band says how many contents are missing. Only its button fetches them.
- It always asks, for each commit. There is no setting.
- Only the screens that read are covered.

## Not adopted

- **Remembering the answer**: the next commit asks again. What was fetched stays, so the same commit doesn't ask twice.
- **Covering operations such as rebase and merge**: git fetches what they need.
- **Covering the extension without the engine**: git runs there by itself, and it is only the fallback.

## What followed

A day later, VSCode's own diff editor was covered too. It asks in a notification before it opens.

## What would reopen it

Not recorded.

## Sources

- [#918](https://github.com/fukusaka/amonhen/pull/918), and [#930](https://github.com/fukusaka/amonhen/pull/930) for VSCode's editor
- Commit `251bd1538` (fetching without asking)
- [design.md](../design.md), "Diff view"
