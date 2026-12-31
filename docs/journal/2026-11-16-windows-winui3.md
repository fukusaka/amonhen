# WinUI 3 from Rust for the Windows app

[日本語](../ja/journal/2026-11-16-windows-winui3.md)

**Adopted**, 2026-11-16.

## What was needed

The base of a native Windows app: low latency in History, and as few hand-made controls as possible.

## Options

All of these can draw History with the same Direct2D and DirectWrite code, except GPUI, which has its own drawing.

- **WinUI 3 from Rust** (windows-reactor), with History in a SwapChainPanel
- **WinUI 3 from C#**: considered, but not built for the comparison
- **Plain Win32**: the fastest to control, but every control is ours to make
- **GPUI 0.2.2**: built for comparison

## Measurements

The linux repository (1.48M commits), an x64 Windows 11 machine, 1920×1080 at 59 Hz. Click times are p50, from when the OS took the click to the screen.

- **Win32**
  - click: 30.9 ms, or 24.1 ms when it presents every frame
  - first History: about 200 ms
- **WinUI 3**
  - click: 31.9 ms, and about 32 ms when it presents every frame
  - first History: about 290 ms
- **GPUI**
  - click: 39.0 ms, or 23.4 ms with an HWND swap chain
  - first History: 320–370 ms

Scrolling was equal for Win32 and WinUI 3: a frame reached the screen one refresh after it started.

## Decision

WinUI 3 from Rust. It can be about half a frame slower than Win32 on a click. That was accepted in exchange for the platform's own controls.

## Not adopted

- **Win32**: up to about 8 ms faster on a click, but the controls would have to be made by hand.
- **GPUI**: the slowest to start. By default Windows always composes its window, which adds about a frame. With an HWND swap chain clicks are fast, but about 2 frames queue up while scrolling.
- **WinUI 3 from C#**: the reason was not recorded.

## Not known

Clicks made by a program reach the app about 9.6 ms late while a WinUI 3 window is in front, and nothing tried inside the app avoided it. Whether a real mouse is affected was not measured.

## What would reopen it

No condition was recorded. The drawing and History handling were kept independent of the window so that the base can be changed.

## Sources

- [#396](https://github.com/fukusaka/amonhen/pull/396)
- Step 19 of "Implementation order" in [design.md as of 2026-12-31](https://github.com/fukusaka/amonhen/blob/ba7dd70c86f98840d6228edc52cbe2388238e9e2/docs/design.md#implementation-order)
- `apps/windows/measure.ps1` and `measure-input.ps1` take the measurements
