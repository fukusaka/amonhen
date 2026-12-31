# A render thread of its own in the GTK4 app

[日本語](../ja/journal/2026-11-14-gtk4-render-thread.md)

**Not adopted**, 2026-11-14.

## What was considered

The macOS app draws History on one render thread ([#356](https://github.com/fukusaka/amonhen/pull/356)). There, that cut the time from a key to the ancestor emphasis from 52 ms to about 31 ms (to when the system takes the frame; to the screen it is likely about 40 ms). Could the GTK4 app do the same?

## Why not

GTK presents only from the main thread, when its frame clock says so. The emphasis already appears in the next frame, about 16 ms after the key ([#360](https://github.com/fukusaka/amonhen/pull/360)), so there is little left to gain.

## Options

- **Draw into a texture on another thread.** The main thread gets lighter, but the picture still appears in the next frame.
- **`GtkGraphicsOffload`** (GTK 4.14). It skips GTK's compositing, but the picture is still handed over in the main thread's frame.
- **A Wayland subsurface of our own**, drawn with EGL or Vulkan on another thread. This is the only way to get what macOS has, at a cost:
  - It works on Wayland only. X11 would need its own.
  - Differences between compositors would be ours to handle.
  - So would keeping the graph in step with the text and the selection.

These come from how GTK works. No prototype was built, so the gain was not measured.

## What would reopen it

First build a small prototype of the subsurface on Wayland and measure how many milliseconds it saves.

## Sources

- [design.md](../design.md), the ancestor emphasis part of "Speed targets and measurement"
- [#369](https://github.com/fukusaka/amonhen/pull/369), which wrote it down
