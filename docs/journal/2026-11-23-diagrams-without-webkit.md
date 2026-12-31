# Diagrams and math drawn without WebKit or JavaScript

[日本語](../ja/journal/2026-11-23-diagrams-without-webkit.md)

**Adopted**, 2026-11-23. It reversed a choice made earlier the same day.

## What was needed

Previews of Markdown, with its Mermaid and DOT diagrams, inside the app and without sending anything out. Math was added soon after.

## The first choice

WebKit with JavaScript libraries inside the app: mermaid, viz.js and markdown-it, about 7 MB together. It was undone for two reasons:

- **Licenses.** mermaid contains ELK (EPL-2.0) and viz.js contains Graphviz (EPL-1.0). Shipping them is allowed, but needs the license text and a way to get the source. The decision was not to use them.
- **WebKit.** Even without those two, everything would still have been JavaScript in WebKit. The first picture took 250–290 ms on an M1 Max, and later ones 7–10 ms.

Using the `mmdc`, `dot` or `plantuml` installed on the machine was considered next, but the machines at hand had almost none of them.

## Options without JavaScript

- **Mermaid**
  - merman (Rust): looks like Mermaid itself, but adds 16–22 MB to the app.
  - mermaid-rs-renderer (Rust): could not read 2 of 10 test diagrams, and was slow.
  - pele (TypeScript, MIT), Obsidian's renderer: small, with a layout of its own.
- **DOT**
  - layout-rs (Rust): no clusters and no HTML labels.
- **Math**
  - RaTeX (Rust): drew all 63 test formulas.
  - latex-rust (Rust): drew 60, some of them wrongly.

## Decision

- **Markdown**: read by pulldown-cmark, laid out by each app
- **Mermaid**: pele, ported to Rust. Flowcharts came first and added about 0.8 MB.
- **DOT**: written here, from published papers. No Graphviz code was read.
- **Math**: RaTeX reads and lays out, and the SVG is written here.

## What it costs

- Diagrams don't look exactly like Mermaid's or Graphviz's.
- The port and the DOT layouts are ours to maintain.

## What followed

- [The VSCode extension draws with a separate executable](2026-11-25-drawing-helper.md).
- [PlantUML](2026-11-24-plantuml.md) is on hold.

## What would reopen it

Not recorded.

## Sources

- [#677](https://github.com/fukusaka/amonhen/pull/677) (Markdown), [#701](https://github.com/fukusaka/amonhen/pull/701) (Mermaid), [#728](https://github.com/fukusaka/amonhen/pull/728) (DOT), [#792](https://github.com/fukusaka/amonhen/pull/792) (math)
- Commit `c8f79ce9a` (WebKit's times)
- Notes from the discussion
