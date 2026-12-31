# VSCode's confirmations in a sheet over the main view

[日本語](../ja/journal/2026-11-11-vscode-confirm-sheet.md)

**Adopted**, 2026-11-11.

## What was needed

The app draws the commit graph before and after an operation, and asks. VSCode's own dialogs can't show pictures, so the extension listed the commits before and after as text.

## Options

- **VSCode's dialog, with text**: what was there.
- **A window of its own** with a Webview. Tried.
- **VSCode's modal editor**, the one its Settings use. Tried.
- **A sheet over the main view**, inside the extension's own Webview. Tried first, for Rebase only.

## Decision

The sheet, for every operation the app draws. Push, Pull and Merge moved there from VSCode's pick lists too.

## Not adopted

- **A window of its own**: its size and place can't be set, and the rest of VSCode can still be used while it asks.
- **The modal editor**: extensions can't open it.

## What followed

VSCode's own dialog still asks when the main view is closed or nothing can be drawn, for example without the engine.

## What would reopen it

Not recorded.

## Sources

- [#304](https://github.com/fukusaka/amonhen/pull/304) (text), [#350](https://github.com/fukusaka/amonhen/pull/350) (the sheet)
- [design.md](../design.md), "Previewing graph changes"
