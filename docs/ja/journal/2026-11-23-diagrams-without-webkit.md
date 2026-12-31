# 図と数式は WebKit も JavaScript も使わずに描く

[English](../../journal/2026-11-23-diagrams-without-webkit.md)

**採用した**。2026-11-23。同じ日に一度決めたことを覆した。

## 何が要ったか

Markdown と、その中の Mermaid・DOT の図のプレビュー。アプリの中で描き、外へは何も送らない。数式は少し後に加わった。

## 最初に決めた形

WebKit に JavaScript のライブラリを載せる形だった。mermaid・viz.js・markdown-it で、合わせて約 7 MB。次の 2 つの理由で取りやめた。

- **ライセンス**: mermaid には ELK（EPL-2.0）、viz.js には Graphviz（EPL-1.0）が入っている。配ってもよいが、ライセンスの全文とソースの入手先を添える義務がある。使わないことにした。
- **WebKit**: この 2 つを外しても、WebKit の中で JavaScript を動かすことは変わらない。M1 Max で、最初の 1 枚に 250〜290 ms、2 枚目からは 7〜10 ms かかった。

次に、手元に入っている `mmdc`・`dot`・`plantuml` を使う案も考えた。ただ、手元の機械にもほとんど入っていなかった。

## JavaScript を使わない案

- **Mermaid**
  - merman（Rust）: 見た目は本家と同じだが、アプリが 16〜22 MB 大きくなる。
  - mermaid-rs-renderer（Rust）: 試した 10 図のうち 2 つを読めず、遅かった。
  - pele（TypeScript、MIT）: Obsidian の描き手。小さく、配置も自前で持っている。
- **DOT**
  - layout-rs（Rust）: クラスタと HTML のラベルに対応していない。
- **数式**
  - RaTeX（Rust）: 試した 63 式をすべて描けた。
  - latex-rust（Rust）: 描けたのは 60 式で、崩れるものもあった。

## 決めたこと

- **Markdown**: pulldown-cmark で読み、各アプリが並べる。
- **Mermaid**: pele を Rust に移植した。最初に移した flowchart までで、アプリは約 0.8 MB 大きくなった。
- **DOT**: 公開の論文をもとに自分で書いた。Graphviz のコードは読んでいない。
- **数式**: 読み取りと組版は RaTeX、SVG を書くところは自前。

## 引き換えになるもの

- 図は、Mermaid や Graphviz の絵とまったく同じにはならない。
- 移植したコードと DOT の配置は、自分たちで手入れしていく。

## その後

- [VSCode 拡張は、別の実行ファイルで描く](2026-11-25-drawing-helper.md)。
- [PlantUML](2026-11-24-plantuml.md) は保留。

## どうなったら考え直すか

記録なし。

## 出典

- [#677](https://github.com/fukusaka/amonhen/pull/677)（Markdown）、[#701](https://github.com/fukusaka/amonhen/pull/701)（Mermaid）、[#728](https://github.com/fukusaka/amonhen/pull/728)（DOT）、[#792](https://github.com/fukusaka/amonhen/pull/792)（数式）
- コミット `c8f79ce9a`（WebKit の時間）
- 相談のときのメモ
