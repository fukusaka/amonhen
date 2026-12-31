# TUI measurements

[日本語](ja/tui-measurements.md)

The log of what was measured in the terminal front end, oldest first. The targets, how to measure and the short conclusions are in [tui.md](tui.md#speed). For the core and the apps, see [measurements.md](measurements.md).

A table with before and after columns compares two builds run in turn. The others measure one build. Numbers from different tables don't compare, as the machine's load moves them.

## First version (T1)

T1, a release build on an Apple Silicon Mac, the linux repository (1,485,021 commits), `--measure-scroll` (600 frames, one wheel notch of 3 rows every 8.3 ms):

| Size | Frame time (median / 95% / max) | Bytes per frame (mean / max) | Frames with rows missing |
| --- | --- | --- | --- |
| 200 × 60 | 1.48 ms / 3.49 ms / 12.3 ms | 25,974 / 52,601 | 0 |
| 120 × 40 | 0.81 ms / 2.18 ms / 13.2 ms | 12,828 / 23,813 | 0 |

- Within 8.3 ms except for the slowest frames, but the 1 ms target at 200 × 60 is not met, and the slowest frames (12 to 13 ms) are over. Where the time goes has not been profiled.
- A scroll step repaints almost every cell, because every row moves. Sending the terminal a scroll of the History region and only the rows that come into view would cut both the bytes and the time. ratatui's `Terminal` keeps the previous frame to itself, so this needs our own frame output over `ratatui-core`'s buffers (T1b).
- `--snapshot` of the first screen takes 0.34 s on linux with the cache warm (the whole process, most of it opening the repository), not yet compared with `amonhen log`.

## With the details beside History (T2)

T2, the same Mac, this repository (3,438 commits), with the details beside History at 200 × 60:

| Size | Frame time (median / 95% / max) | Bytes per frame (mean / max) | Frames with rows missing |
| --- | --- | --- | --- |
| 200 × 60 | 1.62 ms / 2.93 ms / 19.3 ms | 5,786 / 8,743 | 0 |
| 100 × 40 | 0.90 ms / 1.38 ms / 17.5 ms | 4,741 / 7,978 | 0 |

- Not comparable with the T1 rows (a different repository, and at 200 × 60 History is now 80 columns wide). The slowest frames are still over 8.3 ms and still unprofiled. Scrolling the diff itself is not measured yet.

## Where the time goes

Where the time goes (the same Mac, this repository, 200 × 60 with the sidebar, History and the details; `--measure-scroll` now prints the parts):

- Building the cells takes a median of 1.1 to 1.2 ms and diffing and writing the frame 0.5 ms; handling the wheel event is a few µs. Of the build, History's 58 rows take about 0.6 ms (10 µs a row), the details 0.4 ms and the sidebar 0.16 ms, though only History changes on a scroll step. Packing the graph into columns is 6 to 8 µs of it.
- Keeping the sidebar's and the details' cells from the last frame and copying them when nothing in them changed was tried: the build fell to about 0.8 ms and the whole frame from 1.6 to 1.5 ms. That is too little for a second copy of the state to keep in step, so it was not kept.
- Within a History row, writing the labels, subject, author and date is nearly all of the time (about 0.45 ms a frame). Building the graph line and its cells is under 0.05 ms.
  - Writing ASCII strings straight into the cells instead of through `set_stringn` changed nothing measurable (1.5 to 1.8 ms a frame, the same spread as before), so it was not kept either.
  - The measurement sleeps 8 ms between frames, so each frame starts with cold caches, as real scrolling does.
- The slowest frames (8 to 24 ms) are not one part: in some runs the time is in the build, in others in the diff and write, with no worker reply handled in that frame. That looks like the thread being descheduled, but it is not confirmed.
- So the 1 ms target still needs T1b: not rebuilding and not diffing what did not move.

## Leaving the other panes alone (T1b)

T1b, the same Mac, this repository (3,541 commits), `--measure-scroll` with the build before and the build after run in turn, five times each (the machine was not idle, and one build's medians spread by 20% from run to run, so only a difference seen in every pair counts):

| Size | Before (median of a run) | After | Build / diff and write, before | After |
| --- | --- | --- | --- | --- |
| 200 × 60 (sidebar, History, details) | 1.45 to 1.74 ms | 0.85 to 1.00 ms | 0.93 to 1.08 / 0.43 to 0.57 ms | 0.56 to 0.63 / 0.30 to 0.35 ms |
| 120 × 40 (sidebar, History) | 0.61 to 0.82 ms | 0.43 to 0.63 ms | 0.40 to 0.54 / 0.19 to 0.27 ms | 0.29 to 0.40 / 0.15 to 0.22 ms |
| 80 × 60 (History alone) | 0.93 to 1.46 ms | 0.93 to 1.39 ms | 0.63 to 0.93 / 0.29 to 0.51 ms | 0.63 to 0.89 / 0.31 to 0.46 ms |

- With the panes that did not move left alone, a scroll step at 200 × 60 costs what History alone costs: about 0.9 ms a frame in these runs, and 0.70 to 0.80 ms in runs taken while the machine was quieter (1.29 ms before, then). That is under the 1 ms target, but without room; the 95% frame is 1.7 to 1.9 ms (2.8 to 3.2 ms before).
- Where History has the whole width nothing was skipped before either, and the time is the same. What is left is History itself: 58 rows rebuilt and compared on every step, since every row moves.
- The bytes per step are the same (about 5,000 at 200 × 60), since they were already only the cells that changed.
- The slowest frames are the thread being descheduled: a frame that took 6 to 33 ms used 1.0 to 1.2 ms of CPU time (`CLOCK_THREAD_CPUTIME_ID`), in three runs out of three. Nothing in the TUI is slow in those frames.
- Terminal scroll regions were not built at this point. They are now, for a pane that has the full width: see [Terminal scroll regions](#terminal-scroll-regions).
  - A region scrolls whole lines (`DECSTBM`), so it fits only when History has the full width. Beside the sidebar or the details it needs left and right margins (`DECSLRM`), which many terminals lack.
  - It would cut the bytes of a step (what an SSH session carries), not the time. The graph's columns are packed from the visible rows, so the rows that stay can change, and are rebuilt and compared anyway.
- Checked in a real terminal emulator: the TUI run in tmux at 200 × 60, with keys that move the History selection and scroll the details, ends on the same screen as `--snapshot` with the same keys.

## Keeping History's rows

History's rows kept from the last frame, the same Mac and repository, the build before and the build after run in turn, five times each (the machine not idle, as above). `--measure-move` presses `j` where `--measure-scroll` turns the wheel:

| Size | Scroll, before (median of a run) | After | Move, before | After |
| --- | --- | --- | --- | --- |
| 200 × 60 (sidebar, History, details) | 0.65 to 0.99 ms | 0.30 to 0.56 ms | 0.56 to 0.59 ms | 0.40 to 0.45 ms |
| 80 × 60 (History alone) | 0.32 to 0.36 ms | 0.16 to 0.35 ms | 0.32 to 0.45 ms | 0.16 to 0.25 ms |
| 120 × 40 (sidebar, History) | 0.29 to 0.84 ms | 0.24 to 0.60 ms | 0.52 to 0.67 ms | 0.34 to 0.61 ms |

- A scroll step rebuilt every visible row, though all but the rows coming into view only moved. History now keeps the cells to the right of the graph (labels, subject, author, date) of the rows it built, for twice the visible rows.
  - It copies them while the width, the graph's width and the content stay the same. The graph, the selection and the ancestor dimming are drawn every frame, as they change from frame to frame.
  - The check against a full redraw (`--snapshot`, the measurements) rebuilds every row, so a stale row fails it.
- Building a frame fell in every pair (at 200 × 60 from 0.44 to 0.62 ms to 0.11 to 0.19 ms a scroll step). Diffing and writing did not, and at 120 × 40 it rose (0.10 to 0.31 ms to 0.14 to 0.40 ms), so part of what the build no longer pays shows up there; the whole frame was still faster in 29 of the 30 pairs and 3% slower in the other (at 120 × 40, scrolling).
- What is left of a scroll step is mostly comparing the cells and writing them (0.2 to 0.3 ms at 200 × 60), and the bytes are the same.
- Moving the selection with `j` costs about what a scroll step does. Redrawing only the two rows the selection touches was not built: the ancestor dimming arrives a moment later and changes rows all over the pane.
- The numbers of this table are lower than the T1b table's for the same build because the machine was quieter; only the pairs compare.

## Scrolling a commit's diff

Scrolling a commit's diff a line at a time (`--measure-diff`, which goes into the details of the commit that `--keys` selected and presses `j`, `k` at the end), the same Mac and repository, a commit whose details are 943 lines, five runs each:

| Size | Frame time (median of a run) | 95% | Build / diff and write | Bytes per frame (mean / max) |
| --- | --- | --- | --- | --- |
| 200 × 60 (the details beside the sidebar and History) | 0.44 to 0.74 ms | 1.6 to 2.0 ms | 0.26 to 0.38 / 0.18 to 0.36 ms | 9,997 / 12,226 |
| 80 × 60 (the details alone) | 0.40 to 0.57 ms | 1.3 to 1.5 ms | 0.25 to 0.34 / 0.15 to 0.23 ms | 8,880 / 10,354 |
| 120 × 40 (the details alone, beside the sidebar) | 0.22 to 0.40 ms | 0.6 to 1.5 ms | 0.13 to 0.22 / 0.09 to 0.18 ms | 6,186 / 7,784 |

- Under the 1 ms target in the median at every size, with only the details pane rebuilt and compared. The slowest frames (2 to 36 ms) used 0.2 to 1.5 ms of CPU time, so they are the thread descheduled again.
- A step sends about twice the bytes of a History step (10,000 against 5,000 at 200 × 60): every line of the diff moves and its colors go with it. This is where a scroll region saves the most, for an SSH session.

## Moving through the Working Copy diff

Moving through the Working Copy diff (`--measure-changes`, which goes into the selected file's diff and presses `j`, `k` at the end; the diff scrolls once the selected line leaves the pane, which is all but the first screenful of steps), the same Mac, a copy of this repository with one file changed (a diff of 2,804 lines), the build before and the build after run in turn, five times each:

| Size | Before (median of a run) | After | Bytes per frame (mean / max) |
| --- | --- | --- | --- |
| 200 × 60 (sidebar, the list, the diff) | 0.66 to 1.52 ms | 0.84 to 1.18 ms | 10,343 / 15,016 |
| 80 × 60 (the diff alone) | 0.74 to 1.02 ms | 0.72 to 0.98 ms | 9,101 / 12,920 |
| 120 × 40 (sidebar, the diff) | 0.80 to 1.01 ms | 0.61 to 0.72 ms | 6,601 / 9,223 |

- Before, a move of the selected line redrew the whole screen; after, the moving keys (`j` `k`, the page keys, `g` `G`, `[` `]`) mark only the diff pane. That was faster in 4 of 5 pairs at 200 × 60 and in all 5 at 120 × 40; at 80 × 60 the diff is the whole screen and nothing changed.
- At 200 × 60 this is about the 1 ms target, not under it, and slower than a commit's diff: the Working Copy diff has the pane to itself beside the list (more cells), and every line carries two line numbers and the staging mark. Building it takes 0.41 to 0.60 ms and diffing and writing 0.40 to 0.56 ms. The 95% frame is 2.1 to 2.4 ms.
- What would cut it is what History got: keeping the lines that only moved.

## Keeping the diff's lines

The diff's lines kept from the last frame, in the Working Copy diff and in a commit's details (the same Mac, repository and diffs as the two tables above), the build before and the build after run in turn, five times each:

| Size | Working Copy diff, before (median of a run) | After | Commit's diff, before | After |
| --- | --- | --- | --- | --- |
| 200 × 60 | 0.76 to 0.87 ms | 0.45 to 0.62 ms | 0.73 to 1.08 ms | 0.44 to 0.66 ms |
| 80 × 60 | 0.63 to 0.75 ms | 0.37 to 0.50 ms | 0.66 to 1.09 ms | 0.37 to 0.63 ms |
| 120 × 40 | 0.63 to 0.72 ms | 0.36 to 0.43 ms | 0.59 to 0.74 ms | 0.32 to 0.47 ms |

- Both panes keep the cells of the diff lines they built, for twice the visible lines, and copy them while the diff (its content and syntax colors) and the sideways position stay the same. The mark of the selected line is drawn every frame. Faster in all 30 pairs.
- Building a frame of the Working Copy diff at 200 × 60 fell from 0.35 to 0.40 ms to 0.07 to 0.08 ms. Diffing and writing stayed at 0.38 to 0.50 ms, and is now most of the frame, as in History; the bytes are the same.
- The 95% frame of the Working Copy diff at 200 × 60 is 0.9 to 2.4 ms (1.8 to 3.6 ms before).

## Panning a diff

Panning a diff sideways, 8 cells a step (`--measure-diff-pan` and `--measure-changes-pan`, which press `l` and turn back with `h` after 20 steps), the same Mac, diffs of `tui.md`, whose lines then ran to 3,000 characters (a commit's, 119 lines, and an uncommitted one of 355 lines in a copy of the repository), five runs each:

| Size | Commit's diff, machine busy (median of a run) | Machine quieter | Bytes per frame (mean) |
| --- | --- | --- | --- |
| 200 × 60 | 0.97 to 1.17 ms | 0.33 to 0.53 ms | 8,477 |
| 80 × 60 | 0.32 to 0.88 ms | not run | 6,282 |
| 120 × 40 | 0.42 to 0.54 ms | 0.20 to 0.37 ms | 4,211 |

- A pan rebuilds every line, since the kept lines are for one sideways position. Building is about three fifths of the frame (0.20 to 0.31 ms of 0.33 to 0.53 ms at 200 × 60).
- The machine's load moves these numbers by a factor of three: the same build, minutes apart, took 0.97 to 1.17 ms and then 0.33 to 0.53 ms a step at 200 × 60. So the first column is at the 1 ms target and the second well under it, and neither is the number; only runs taken in turn compare.
- In the Working Copy diff a pan redrew the whole screen. `l` and `h` now mark only the diff pane. The build before and the build after ran in turn, five times each:
  - 200 × 60: 0.45 to 1.04 ms before and 0.33 to 0.72 ms after, faster in all 5 pairs
  - 120 × 40: 0.24 to 0.30 ms before and 0.20 to 0.27 ms after, faster in 4 of 5
  - Before that change, with the machine busy: 1.17 to 1.49 ms at 200 × 60, 0.69 to 0.93 ms at 80 × 60 and 0.52 to 0.65 ms at 120 × 40

## Terminal scroll regions

Terminal scroll regions, the same Mac, repository and diffs, the build before and the build after run in turn, five times each. Mean bytes a step, and the median frame time of a run:

| Size and step | Bytes, before | After | Time, before | After |
| --- | --- | --- | --- | --- |
| 80 × 60, History, wheel | 6,180 | 1,261 | 0.16 to 0.27 ms | 0.14 to 0.21 ms |
| 80 × 60, History, `j` | 5,695 | 1,122 | 0.15 to 0.35 ms | 0.14 to 0.52 ms |
| 80 × 60, a commit's diff | 8,880 | 248 | 0.26 to 0.51 ms | 0.28 to 0.41 ms |
| 80 × 60, the Working Copy diff | 9,093 | 242 | 0.13 to 0.29 ms | 0.10 to 0.30 ms |
| 80 × 24, History, wheel | 2,425 | 1,052 | 0.08 to 0.21 ms | 0.07 to 0.09 ms |
| 80 × 24, a commit's diff | 3,342 | 247 | 0.06 to 0.09 ms | 0.05 to 0.07 ms |
| 80 × 24, the Working Copy diff | 3,678 | 254 | 0.07 ms | 0.05 to 0.06 ms |

- When a pane that has the full width of the terminal scrolled, the frame output does this:
  - It sets the scrolling region to the pane's lines (`DECSTBM`), scrolls it (`SU`, `SD`) and resets the region, and does the same to its own copy of the screen.
  - It then writes the cells that still differ: the lines that came into view, and whatever else changed.
  - A pane says how far it moved since it was last drawn. If that is wrong, the cells differ and are written, so the screen is right either way.
- A step of a diff falls to about 250 bytes, whatever the height: one new line and the position at the bottom. History falls less (to about 1,100 to 1,300 bytes), because the graph's columns are packed from the visible rows and the selection and the ancestor dimming move, so rows that stay still change.
- The time is a little lower where the bytes fell (the History wheel step in all 5 pairs at 80 × 60, the diffs at 80 × 24 in all 5); it was never what a region was for.
- Only a pane with the full width qualifies: under 100 columns, where there is no sidebar. At 200 × 60 the bytes and the time are the same as before (0.31 to 0.37 ms against 0.32 to 0.39 ms for `j` in History, six pairs). Scrolling a pane that has other panes beside it needs left and right margins (`DECSLRM`), which many terminals lack; see below.
- Checked against a small terminal model in the tests (the bytes written, replayed, give the same screen as the frame output's copy, through scrolls up and down, a scroll of more than the height, and a wrong count), and in tmux at 80 × 30: scrolling History and a commit's diff ends on the same screens as `--snapshot` with the same keys. Not checked in other terminal emulators.

## Left and right margins

Left and right margins, for a pane with others beside it:

- When it takes the terminal, the TUI asks whether the terminal knows mode 69 (`DECLRMM`, by `DECRQM`) and then sends the question every terminal answers (`DA1`); the mode's answer has to come before that one. It waits 300 ms at most, on Unix only (elsewhere it does not ask, and only full-width panes scroll in the terminal).
- If the terminal knows the mode, a pane that scrolled is scrolled there too: the mode on, the region's lines (`DECSTBM`) and its left and right margins (`DECSLRM`), the scroll, and everything reset, with the mode on only for that long because it changes what `CSI s` means.
- **Not checked in any terminal that has margins**, and not measured. `Ctrl-l` redraws if a terminal gets it wrong.
  - Where it can be checked: GNOME Terminal on Ubuntu 24.04 (VTE 0.76), iTerm2 3.7.9 and WezTerm 20240203 have them. Each answers that it knows the mode, and text wraps at the margins. Terminal.app has none.
  - Checked against the terminal model in the tests: the pane's cells move, the cells beside it do not, and the margins and the mode end reset.
  - Checked in tmux, which answers that it does not know the mode: the question at startup leaves nothing on the screen or in the input, and nothing is scrolled with margins.

## Lighting the graph along the ancestry

Lighting the graph's lines along the ancestry, the same Mac, this repository (3,748 commits), 200 × 60, the build before and the build after run in turn, five times each (median and 95% frame time, the range over the five runs):

| | Before | After |
| --- | --- | --- |
| `--measure-scroll` | 467 to 657 µs / 1,272 to 1,461 µs | 431 to 686 µs / 1,352 to 1,613 µs |
| `--measure-move` | 399 to 428 µs / 724 to 984 µs | 388 to 428 µs / 680 to 952 µs |

The runs overlap, so no difference shows at this size of repository. The TUI now also keeps the engine's number for every line of History (4 bytes each), copied on the loader's thread for each selected commit; that was not measured in a large repository.
