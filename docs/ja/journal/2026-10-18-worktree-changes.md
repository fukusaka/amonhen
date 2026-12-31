# すべての worktree の変更を Working Copy に並べる

[English](../../journal/2026-10-18-worktree-changes.md)

**入れたけれど外した**。どちらも 2026-10-18。

## 入れたもの

worktree がいくつもあるリポジトリで、すべての worktree の変更を Working Copy に並べた。

- 編集中の worktree を、名前を付けて先頭に出す。
- ほかの worktree にはそれぞれ見出しを付け、変更がなければ閉じておく。
- ほかの worktree のファイルを選ぶと、差分を読むだけで出し、その worktree の編集に移るボタンを付ける。

## 外した理由

worktree が多いと、一覧から目当てのものを見つけにくかった。

## 代わりのもの

サイドバーの Working Copy の下に、worktree を変更の数と一緒に並べる。選ぶと、その worktree の編集に移る。Working Copy には、編集中の worktree の変更だけを出す。

「見るのは全部まとめて、編集するのは 1 つ」という考えは残した。

## どうなったら考え直すか

記録なし。

## 出典

- [ux.md](../ux.md) の 14 章
- コミット `d8ad5cf5b`（追加）、`b74711b43`（サイドバーに移した）
