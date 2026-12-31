# File History は `git log --follow` を使わない

[English](../../journal/2026-10-23-file-history-without-follow.md)

**採用した**。2026-10-23。

## 何が要ったか

File History は、改名をまたいでファイルを辿る。linux ほどの大きさのリポジトリでも、すぐに出したい。

## `git log --follow` を選ばなかった理由

`--follow` を付けると、履歴の単純化も、commit-graph のパスの Bloom フィルタも効かず、git は全コミットを歩く。linux では、1 ファイルに 9.5〜86 秒かかった。

## 決めたこと

- `git log --no-merges -- <path>` で辿る。
- 見つかった中でいちばん古いコミットが、改名かコピーでそのパスを作っていたら（`git diff-tree -C`）、その親から元の名前で続ける。

同じファイルが 0.6〜3.7 秒、Bloom フィルタがあれば 0.25〜1.4 秒になった。表は [計測の記録](../measurements.md#file-history) にある。

## 引き換えにしたもの

`--follow` が出すコミットのうち、少しだけ出ないものがある。`kernel/sched/core.c` で 2,924 のうち 15、`MAINTAINERS` で 12,808 のうち 51。出ないのは次のもの。

- マージで捨てられた枝の変更
- 別の根からマージした履歴の、同じ名前のファイル
- 改名の後にマージした枝で、元の名前のファイルに加えた変更

コピーは、同じコミットで変えたファイルからのものだけを辿る。`--follow` はほかのファイルも調べる。

## その後

2026-10-24 から、マージも含められる（[#59](https://github.com/fukusaka/amonhen/pull/59)）。git はマージにファイル名を出さないので、その時点のパスを添える。

## どうなったら考え直すか

記録なし。

## 出典

- [design.md](../design.md#file-history) の「File History」
- コミット `8edd1b8f7`・`e8d89f988`。[#54](https://github.com/fukusaka/amonhen/pull/54) でマージした
