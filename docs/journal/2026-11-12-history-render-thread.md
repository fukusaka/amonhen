# History drawn on one render thread

[日本語](../ja/journal/2026-11-12-history-render-thread.md)

**Adopted**, 2026-11-12, for the macOS app.

## What was needed

The graph and the text were presented together with the table, in Core Animation's transaction (`presentsWithTransaction`). They always moved in step, but each frame took 3.9 ms of the main thread on linux at 40 rows per frame, and reached the screen after 32.8 ms.

## Options

- **Together with the table**, as before.
- **At once, from the main thread.** The main thread then waited for drawables: 13.3 ms per frame, over the 8.3 ms budget.
- **Queued for the display's refresh.** Frames piled up while scrolling and took 4 frames to reach the screen.
- **At once, from a thread of its own**, the way Chrome's compositor and Flutter's raster thread split the work.

## Decision

The last one. The main thread builds what to draw and hands it over. Only `HistoryRenderThread` takes drawables, encodes and presents, so an older frame can't land after a newer one.

Measured on an M1 Max Mac with a 60Hz display, medians:

- The main thread takes 2.3–2.5 ms per frame.
- A frame reaches WindowServer after 10–11 ms.
- From a key to the ancestor emphasis: 52 ms → about 31 ms.

## What it costs

- **The graph can be one frame ahead of the table**, in 18–27% of frames while scrolling, and never behind. By hand, the difference wasn't noticeable.
- **The times are less exact.** They say when WindowServer takes the frame, not when it lights up. The emphasis likely shows after about 40 ms.

## What would reopen it

Not recorded.

## Sources

- [#356](https://github.com/fukusaka/amonhen/pull/356)
- [A render thread of its own in the GTK4 app](2026-11-14-gtk4-render-thread.md), which was not adopted
