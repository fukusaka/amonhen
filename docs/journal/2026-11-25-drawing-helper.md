# Drawing kept out of the engine

[日本語](../ja/journal/2026-11-25-drawing-helper.md)

**Adopted**, 2026-11-25.

## What was needed

The apps draw diagrams, math and Android pictures in their previews. The VSCode extension should too, but it reaches the core only through the engine (`amonhen`).

## Options

- **Drawing in the engine.** Built first, on the pull request's branch. The engine grew by about 7 MB on macOS.
- **A separate executable** that only the extension uses.

## Decision

A separate executable, `amonhen-render`. The extension carries it beside the engine and starts it when there is something to draw. It is 9.0 MB on macOS.

It never reads the repository. When a picture needs another file, it asks the extension for it.

## Not adopted

- **Drawing in the engine**: taken out again before the pull request was merged. The engine is also the CLI and what is sent to SSH hosts, so it keeps only what reads and writes repositories.

## What followed

The helper is built in a run of its own. Built together, its features would end up in the engine as well.

## What would reopen it

This is a rule rather than a trade-off: no drawing features in the engine.

## Sources

- [#816](https://github.com/fukusaka/amonhen/pull/816)
- [design.md](../design.md), "Repository layout", and [front.md](../front.md), "The drawing helper"
