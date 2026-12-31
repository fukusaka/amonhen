# Fisheye lanes in the graph

[日本語](../ja/journal/2026-10-15-fisheye-lanes.md)

**Adopted**, 2026-10-15.

## What was needed

A graph that stays readable in a repository with many branches. In the linux repository (1.48M commits), a row is crossed by 365 lines at the median, and the largest lane number is 452 at the median. Drawn at full width, the graph leaves no room for the text.

## Options

- **Another order of commits.** Topological order, as in `git log --topo-order`, still gives 303 lines and lane 637. Ordering does not solve it.
- **Fisheye lanes.** Give width only to the lanes that matter on screen.
- **A fisheye around the pointer.** The first idea in the design.

## Decision

A fisheye that follows the rows on screen:

- Lanes with a commit in sight get their full width.
- Lanes with only lines passing through are packed into a thin, faint band.
- Empty lanes get no width.

When the rows on screen change, the lanes move over about 0.15 seconds.

## Not adopted

- **Another order**: measured, and not enough.
- **Around the pointer**: the reason was not recorded.

## What would reopen it

Not recorded.

## Sources

- [design.md](../design.md), "Presentation refinements" and "Many lanes"
- [Measurements](../measurements.md#lanes-in-real-repositories), "Lanes in real repositories"
- Commits `b1af51c0c` (built) and `423a74fbc` (the reason)
- `crates/core/examples/layout.rs` takes the measurements
