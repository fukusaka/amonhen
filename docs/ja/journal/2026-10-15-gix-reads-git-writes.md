# 読み取りは gix、書き込みは git

[English](../../journal/2026-10-15-gix-reads-git-writes.md)

**採用した**。2026-10-15、最初の計画で。

## 何が要ったか

History を待たせずに読むことと、操作の結果が git とまったく同じになること。

## 決めたこと

- **読み取り**: アプリと同じプロセスの中で gix を使う。`git` は起動だけで毎回約 6 ms かかり、出力もパイプ越しにコピーすることになる。gix なら commit-graph も直接読める。
- **書き込み**: `git` を起動する。rebase・merge・push は git 本体に任せ、正しさと互換性を保つ。

Working Copy の status や File History など、一部の読み取りは今も `git` を使う。

## 採用しなかったもの

- **すべて `git`**: 読むたびに起動のコストがかかる。
- **すべて gix**: 書き込みと特殊なリポジトリ（reftable・sparse checkout・partial clone）に、gix が追いつかないおそれがあると計画で見ていた。

## 計測

History の読み込み。Apple Silicon、release ビルド。比べた相手は `git rev-list --all --topo-order`。

- android/development（34,261 コミット）、commit-graph あり: gix 31 ms、git 111 ms
- 同じリポジトリ、commit-graph なし: gix 267 ms、git 286 ms
- coreutils（30,176 コミット）、commit-graph なし: gix 157 ms、git 225 ms

## その後

トポロジー順にたどる gix の処理は、どのコミットも 2 回読んでいて、linux のリポジトリで 28 秒かかった。今は、たどる所と並べる所を自前にして、1 回だけ読む。

## どうなったら考え直すか

デスクトップについては記録なし。

スマートフォンやタブレットでは `git` を起動できない。計画では gix と libgit2 で書き込むことにしていたが、作っていない。iPhone・iPad のアプリは、つないだ先のマシンに git を任せている（[ios.md](../ios.md)）。端末の中に置いたリポジトリを開くことになれば、改めて決める必要がある。

## 出典

- [design.md](../design.md) の「技術選定」「リスクと検証」
- [計測の記録](../measurements.md#history-の読み込み) の「History の読み込み」
- コミット `0c986acf4`（最初の計画）
