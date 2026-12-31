# A Rust core with a native UI on each OS

[日本語](../ja/journal/2026-10-15-native-ui-rust-core.md)

**Adopted**, 2026-10-15, before the first line of the app.

## What was needed

A Git client that answers as fast as possible, first on macOS.

## Options

- **The OS's own UI** (AppKit on macOS): starts fast and uses the OS's lists, scrolling and Japanese input. It has to be written again for each OS.
- **GPUI** (Rust, from the Zed editor): draws on the GPU on several OSes. Japanese input would have had to be checked first.
- **Qt**: quick with large lists, but on macOS it draws its own copies of the controls. Scrolling feels less smooth than AppKit, and Japanese input has a history of bugs.
- **GTK4**: native on Linux only.
- **Flutter**: still rough on the desktop.
- **Tauri and Electron**: Japanese input is solid and the look is free. The speed depends on the WebView, and Electron starts slowly and uses a lot of memory.

The comparison came from what is generally known about each. Nothing was measured.

## Decision

The logic is one Rust core, used on every OS. The UI is written for each OS with its own toolkit, starting with AppKit. The heavy screens, History and the diff, draw themselves.

## Not adopted

- **Qt** was dropped first, right after the comparison. It is not purely open source: it is sold under a commercial license beside the LGPL and GPL. Its look was not to our taste either. (Added from memory on 2026-12-31.)
- **Electron, Tauri and Flutter** were ruled out in the plan written right after. The plan gives no reason for each, but it puts low latency above everything else and keeps WebViews out of the heavy screens.

## What followed

- The plan had UniFFI for commands and a C ABI for row data. Only the C ABI was built.
- The other apps followed the same rule: GTK4 for Linux and the BSDs, WinUI 3 for Windows, where [GPUI was tried again](2026-11-16-windows-winui3.md).

## What would reopen it

Not recorded.

## Sources

- Notes from the discussion
- Commit `0c986acf4` (the plan)
- [design.md](../design.md), "Non-goals" and "Technology choices"
