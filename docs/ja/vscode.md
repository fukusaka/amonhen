# VSCode 拡張の設計メモ

[English](../vscode.md)

## 概要

VSCode 上で快適に Git を操作するための自分用の拡張。Amon Hen のリポジトリの `apps/vscode` で作り（以下のパスはそこからの相対）、Amon Hen のエンジン
（アプリ・CLI と同じもの）を同梱する。Marketplace には公開せず、GitHub Releases で `.vsix` を配布する。

| 要件 | 区分 |
| --- | --- |
| サイドバー（Branches / Remotes / Tags / Stashes / Submodules / Subtrees） | 必須 |
| ブランチのドラッグ＆ドロップで merge / rebase / push | 必須 |
| コミットを柔軟に編集できる（reword / squash / fixup / drop / reorder / split） | 必須 |
| 差分ビューから hunk・行単位で細かくコミットを作れる | 必須 |
| コンフリクト解決 | 必須 |
| 充実した差分表示 | 希望 |
| Remote-SSH 越しで動く | 希望 |
| 大きなリポジトリでも速い | 希望 |

VSCode の UI 部品は自由度が低いため、専用 Git クライアントの画面を丸ごと作り込むのではなく、操作の核を VSCode の部品に割り当てて作る。今はナビをサイドバーの TreeView に、中身をエディタ領域の Webview（メインビュー）に置き、コンフリクトの解決は標準の 3-way マージエディタを使う（「UI を 1 つの Webview にまとめる」を参照）。

## 全体構成

`extensionKind: ["workspace"]` にすると、Remote-SSH 接続時に拡張ホストが SSH 先で動き、git とエンジンもそこで動く。
over SSH 対応はこれでほぼ済む。

```
ローカル（VSCode の UI）              リモート（拡張ホスト、Remote-SSH の接続先）
┌──────────────────────┐            ┌──────────────────────────────────────────────┐
│ TreeView（ナビ）      │            │ UI 層: Provider 群・Webview との通信          │
│ Webview（メインビュー）│──postMessage──▶      ▼                                   │
│ 3-way マージエディタ   │  (SSH 経由)  │ 状態管理層 ◀── vscode.git API（変更通知）     │
└──────────────────────┘            │        ▼                         ▼           │
                                    │ src/daemon/（既定）       git 実行層（代わり） │
                                    │ FE 向けの窓口のクライアント                    │
                                    │        ▼                         ▼           │
                                    │ 共有の daemon             git CLI             │
                                    │ (amonhen --serve)                            │
                                    │        ▼                         ▼           │
                                    │ リポジトリ                                   │
                                    └──────────────────────────────────────────────┘
```

Webview はローカルで描画され、拡張ホストとの通信だけが SSH を経由する。差分は 1 ファイルずつ、ログは 200 行ずつ送る。

## エンジン（共有の daemon）

既定の経路。`src/daemon/` が、ホスト向けに同梱したエンジン（`bin/amonhen-<OS>-<CPU>`）を探して `amonhen install` で置き、共有の daemon（`amonhen --serve`）と FE 向けの窓口で話す。取り決めは [front.md](front.md)、このつなぎ方を選んだ理由は [ジャーナル](journal/2026-10-17-vscode-front-api.md) にある。

- **通すもの**: History・差分・Working Copy・書き込み。daemon は History・検索の索引・SSH のつながりを持ち続け、アプリ・CLI と分け合う。
- **使わないとき**は、拡張の git 実行層で動く。合うエンジンがないときと、`amonhen.daemon.enabled` を切ったとき。下の git の起動・`cat-file`・rebase の組み立て・行単位の stage の話は、この経路のこと。
- **エンジンのあとに足した機能**は、`run` でコアの命令を使い、エンジンだけで作る。なければ、その行とコマンドは出さない（コンテキストキー `amonhen.engine`）。

### History と検索

- **行**: 数が分かっているので、Webview は画面に入る行だけを頼む（`historyRows` で 200 行ずつ）。離れた一致へも、手前を読まずに移れる。
- **検索**はコアのもので、書き方はアプリと同じ（`historySearch`）。この経路だけにある。
  - `contents:` の検索は、`historySearchPartial` を 300 ms ごとに読み、分かった一致から色を付ける。
  - partial clone では、`historyContentsToFetch` の数を出して先に確かめる。上限を超えれば、絞るよう頼む。
- **Matching Only** は、コアの一致だけの History（`historyMatching`）に替える。選んでいるコミットは選んだままにする。

### Undo

記録は、コアと同じファイル・同じ形（`<git dir>/amonhen/undo.json`）。どちらもまるごと置き換えて書き、読めない・壊れているときの扱いも同じ（`docs/ja/ux.md`）。コアが記録する操作を拡張がもう一度記録しないよう、`delegation.ts` で分ける。

### mailmap の名前

人は、どちらの経路でも mailmap の名前で出す。

- **エンジン**は、コアで置き換える。詳細には記録された名前とメールも付き、違えば名前の下に出す。
- **git 実行層**は `log.mailmap` を読み、History の行に `%aN` と `%aE` を使う。`%aN` は、`log.mailmap` が false でも置き換える。詳細は `git check-mailmap` で置き換える。
- **読み直すとき**: `.mailmap`・設定ファイル・`mailmap.file` の指すファイルが変わったとき。読み直すたびに更新時刻を見る。`mailmap.file` の場所は、設定ファイルが変わったときだけ git に聞く。

### 絵と数式

エンジンは絵を描かない。すべてのファイルと、変えたファイルのプレビューの Mermaid・DOT の図、数式、Android の VectorDrawable の絵、SVG のモバイル向けの確認は、絵の手伝い `amonhen-render` が作る（[取り決め](front.md#絵の手伝いamonhen-render)）。

- **エンジンの隣に同梱し**（`bin/amonhen-render-<os>-<cpu>`。`amonhen.daemon.path` でエンジンを指していればその隣）、見せるファイルごとに起動する（`src/daemon/render.ts`）。
- **Markdown**: エンジンの `markdownBlocks` は読むだけ。拡張が、図のフェンスと式を Webview のテーマの色で手伝いに送り、手伝いが求める DOT の画像と VectorDrawable の資源に、同じコミットから答える。Working Copy なら、作業ツリーから答える。
- **手伝いがない・失敗したとき**は、コードとテキストのまま。
- **設定** `amonhen.diagrams.*` と `amonhen.math.*` は、アプリと同じ選択肢と既定。読み込んだ Mermaid のテーマはファイルのパス、OS の時間帯は Webview のもの。変えると、開いているファイルを描き直す。
- **SVG のモバイル向けの確認**は、元の絵と、選んだ部品での見え方を、画像の差分と同じ欄で比べる。Android と flutter_svg は本物の取り込みを移したもの、iOS と react-native-svg は近似。

### メインビューのページ

- **Range Diff** は、上に比べる範囲（直せる）、左に組の一覧（= ! < >、Changes Only）、右に変わった組の差分の差分か、ほかの組のコミットを出す。開いている間は、サイドバーに行を出す。
  - ローカルブランチの Compare with Previous Version、パレット、History で選んだ 2 つのコミット、Reflog の行の Compare with Current HEAD から開く。
  - エンジンでは、コアの `previousVersion` と `rangeDiff` を使う。git 実行層では、ブランチの reflog（`git log -g`）を読み、`git range-diff` を自分で動かす。
- **Reflog** は、左に HEAD の reflog（コアの `reflog`）、右に選んだ行のコミットを出す。HEAD が動いたら読み直す。
  - どの ref からも辿れない行には「not on any branch」と付ける。
  - ボタンと右クリックから、ブランチ・タグを作る、checkout する（detached）、reset する、History で見せる、ID・名前をコピーする。今の範囲になければ、History を All Branches にする（`historyRowOf`）。
- **Show Daemon**（サイドバーの ⋯ とパレット）は、アプリの Activity の Daemon と同じページ。出している間、`amonhen daemon status` を 2 秒ごとに読む。
  - daemon が動いているか（pid・版・動いている時間・つながりの数・ソケット）と、Start・Stop。Stop で窓のリポジトリのつながりは切れ、Start でつなぎ直す。
  - daemon が開いているリポジトリ（SSH の送受信量・つながり・History・監視・検索の索引）と、この窓とのつながり。

### Reset と Checkout

- **Reset Current Branch to Here…**（History のコミットのメニューと Reflog）は、Mixed・Soft・Hard を、メインビューに重ねたシート（なければモーダル）で選んでもらい、コアの `reset` を使う。コアは hard の前に作業中の変更を stash に残し、Undo を記録する。
- **Checkout (Detached)** は、どちらの経路でも動く。

## 必須要素の実装方針

### サイドバー

独自の View Container に置いた TreeView。節はアプリと同じ順で、Stashes は Workspace の行に並べる。

1. Working Copy。worktree が 2 つ以上あれば、その下に worktree
2. History
3. Conflicts。コンフリクトがある間
4. 途中の merge・rebase
5. Stashes。stash があるとき
6. Tags・Branches・Remotes
7. Subtrees（エンジンが `git subtree` を見つけたとき）と Submodules
8. Range Diff。開いている間
9. Reflog と Repository Settings。エンジンがあるとき

状態変化の検知は `vscode.git` の `onDidChange` に任せる。例外は 2 つ。ワークスペースの外の worktree は `vscode.git` に開かせないので、共有の daemon の知らせを使う。作業ツリーの Blame は、そのファイルを自分で見張る。

### ドラッグ＆ドロップによる merge / rebase / push

`TreeDragAndDropController` で実装する。

- **ブランチをブランチにドロップしたら**、「Merge A into B」「Rebase B onto A」を QuickPick で選ばせる。リモートにドロップしたら push。
- **ドロップ先が今のブランチでなければ**、先に checkout する。fast-forward で済むときは checkout せず、`update-ref` で処理する。
- **TreeView と Webview の間**では、ドラッグ＆ドロップできない。History 内の並べ替えは、Webview の中で完結させる。

**絵を添えた確認。** コミットグラフが変わる操作は、メインビューの Webview の上に重ねたシートで、アプリと同じ前と後の絵を添えて確かめる（[design.md](design.md#コミットグラフの変化を見せる)）。

- **対象**: Push・Force Push・Pull・Merge・Rebase・Reset・Cherry-pick・Revert・Fast-Forward、ほかのブランチにないコミットのあるブランチの削除、Undo、パッチをコミットにする取り込み、History の編集の Apply Changes。
- **作り方**: 拡張が、コアの `movePreview`・`deletePreview`・`mergePreview`・`pickPreview`・`octopusPreview`・`rewritePreview` から絵を組む（`src/history/drawing.ts`）。Webview は描くだけ。
- **シートに載せるほかのもの**: 取り込み方・Reset の動かし方（選ぶと絵が替わる）と、送る・取り込むコミットの一覧（押すと、シートを閉じずに差分を開く）。
- **メインビューかエンジンがなければ**、モーダルか QuickPick で確かめる。絵を描けないときに確かめないのは、Apply Changes だけ。ネイティブのモーダルには画像を出せず、VSCode のモーダルエディタは拡張から開けない。

**rebase と History の編集**は、コミットを書き換えるので、いつも先に確かめる（[design.md](design.md#書き換える操作と積み重ねたブランチ)、`src/ui/rewriteConfirm.ts`）。

- **出すもの**は、コアの `rewritePreview`。一緒に動く・残る積み重ねたブランチとその理由、あとの push に Force Push が要るブランチ、コンフリクトの見込み（git 2.40 以降）。シートか、モーダルの詳しい欄に出す。
- **積み重ねたブランチに関わり**、git が 2.38 以降なら、2 つ目のボタンで、その操作だけ `rebase.updateRefs` と逆にできる（コアの `rebase` と `rewrite` の `updateRefs`）。
- **ほかのブランチの rebase** は、代わりに merge したときのコンフリクトの見込み（`predictMerge`、git 2.38 以降、どちらの経路でも）を添えて、モーダルで確かめる。
- **git 実行層**では、今のブランチの rebase は見通しなしで確かめる。

**Merge Branches…**（コマンドパレット）は、いくつものブランチ・リモートブランチ・タグを、`git merge a b c` と同じく 1 つのコミットで merge する（octopus）。

- **QuickPick は 2 つ**。1 つ目で、一覧の順に選ぶ。2 つ目に、前のものまでの結果に重ねて調べた、それぞれのコンフリクトの見込みを出す（`predictMerge`、git 2.38 以降）。
- **2 つ目で選べるもの**は、1 つのコミットにまとめる、最後より前でぶつかるものを最後に回す、1 つずつ merge する、順番を変える（Change the Order…）。
- **最後より前のものがコンフリクトすると**、git はコンフリクトを残さずに止まる。そのときは、改めて 1 つずつを勧める。
- **1 つずつ**は、コンフリクトで止まり、残りを知らせる。
- **Undo 1 回で全部戻る**。共有の daemon ではコアが記録し（配列を渡す `merge`、`oneByOne`）、git 実行層では拡張が記録する。git 2.37 より前が途中まで合わせた変更を残したときは、`reset --merge` で戻す。

### コミットの柔軟な編集

共有の daemon では、History の編集はコアの `rewrite` で行う。積み重ねたブランチを動かすときは git の `update-ref` の行を残し、Undo も記録する。この節の残りは git 実行層のこと。

**どれも非対話の rebase で行う**: reword・squash・fixup・drop・並べ替え・edit・split。todo は拡張が丸ごと作り（`src/history/rebasePlan.ts`）、`GIT_SEQUENCE_EDITOR="cp <todo>"` で git のものに上書きする。

- **reword と squash** は git そのもので行う。git が開くエディタに、`GIT_EDITOR="cp <file>"` でメッセージを書かせる。
  - todo に入るのは 1 つだけで、git がエディタを開くのも 1 回（`squash` では最後の 1 つ）。どのコミットのメッセージかを、エディタの側で判別しなくて済む。
  - notes は git が設定のとおりに写し（`notes.rewriteRef`・`notes.rewrite.*`）、フックも走る（`reword` では pre-commit と commit-msg）。
  - `commit.cleanup` を設定していなければ `commit.cleanup=whitespace` で動かし、`#` で始まる行を残す。
- **squash** は親の `pick` と `squash`、**fixup** は `fixup` だけ。
- **edit** は git の `edit`。Continue のとき、stage した変更はそのコミットに amend され、git が notes を最後のコミットへ写す。
- **split** は `edit` で止め、`git reset HEAD^` で変更を作業ツリーに戻す。Working Copy で分割してコミットし、Continue する。
- **編集できるもの**は、HEAD から first-parent で辿り、最初の merge コミットの手前まで。
- **`--autostash`** で作業中の変更を退避し、**`--no-autosquash`** で利用者の設定に todo を並べ替えさせない。

merge や rebase が止まっている間は、サイドバーの途中の行に Continue と Abort を出す。

**Undo。** 操作の前後の `HEAD` と関係する ref を、`<gitDir>/amonhen/undo.json` に最大 50 件残す。

- **Undo するときは**、今の状態が「操作後」と一致することを確かめ、違えば何もしない。
- **checkout 中のブランチ**は `reset` で戻す。commit は `--soft`、merge や rebase は `--keep`。操作の中でブランチを切り替えていたら、元のブランチに戻る。
- **ほかのブランチ**は、`update-ref` に旧値を条件として渡して戻す。
- **edit や split で止まった操作と、止まった `git am`** の記録は、終わるまで保留しておく（`undo-pending.json`）。
- **記録しないもの**: コンフリクトで止まった操作（戻すのは abort の役目）と、push。いくつかを 1 つずつ merge したときは、コンフリクトの前に済んだ分を記録する。

### 差分ビューから細かくコミットを作る

stage はメインビューの Working Copy で行う。差分の行を選ぶ（Shift+クリックで範囲）か、hunk・ファイルのボタンを使う。標準の diff エディタは読むためだけに使う。

- **エンジンがあれば**、選んだ行の stage・unstage・破棄は daemon が行う（`stageRows`・`discardRows`）。
- **git 実行層では**、拡張が index と作業ツリーの行の差分を計算する（Myers 法、`src/diff/lineDiff.ts`）。
  - 選んだ変更だけを当てた新しい index の内容を作り、`hash-object -w` → `update-index --cacheinfo` で書き込む。unstage は、HEAD との差分で同じことをする。
  - 部分パッチを `git apply` に渡すのと違い、文脈の行や改行の扱いでつまずかない。

### パッチ

- **書き出す**: History のコミットのメニューに、Save as Patch… と Save Patches from Here to HEAD…（first-parent で辿る）。QuickPick で、1 コミット 1 ファイルか 1 つの mbox かと、送り状を付けるかを選ぶ。続けて版（`-v`）を聞く。
- **取り込む**: Apply Patch… は、パッチの中身と当たるかを見せる。コミットになるメールの形は絵を添えたシートで、ほかはモーダルのダイアログで確かめる。コマンドパレットと、エクスプローラーの .patch・.diff・.mbox・.eml のメニューにある。
  - 最初のボタンは git の既定のまま。メールの形は `am.threeWay`、diff は作業ツリー。
  - ほかは 3-way merge と、diff なら Apply and Stage。
- **`git am` の途中**は、ナビに「Applying patches (1/3)」と止まった理由、Skip、Retry with 3-Way Merge を出す。
- **共有の daemon があれば**、コアの命令を使う。git 実行層では、拡張がパッチを読んで（`src/git/patch.ts`。読み方はコアと同じ）git を動かす。

### コンフリクト解決

標準の 3-way マージエディタを流用する。拡張は、コンフリクト中のファイルの一覧、ファイル単位の ours / theirs の採用（`checkout --ours/--theirs`）、途中の表示と continue・abort・skip を受け持つ。

- **開き方**: 公開 API は無いので、組み込みの Git 拡張と同じく内部コマンド `_open.mergeEditor` を使う。base・input1・input2（index の stage 1・2・3 を `amonhen:` で返す）と、output（実ファイル）を渡す。
- **失敗したときと、片側で削除されたとき**は、ファイルを開く。あとは標準 UI の「Resolve in Merge Editor」と、Working Copy の Take Current File・Take Incoming File に任せる。
- **解決済みにするとき**、コンフリクトのマーカーが残っていれば確認する。
- **rebase 中**は、進み具合（`rebase-merge/msgnum`・`end`）を出す。Skip は、rebase・cherry-pick・`git am` でできる。

## UI を 1 つの Webview にまとめる

中身は、エディタ領域の 1 つの Webview（メインビュー）に置く。ナビはサイドバーの TreeView。サイドバーは「選ぶ」、メインビューは「見る・操作する」ところ。

**ここまでの経緯。** ステップ 1〜5 では、Working Copy をサイドバーの TreeView と標準の diff エディタで、History を Webview で作った。見た目のまったく違う部品に分かれ、切り替えても同じ画面の中という感じがしなかった。そこで UI 層を 1 つの Webview に作り直し、ナビもその左に置いた。ステップ 11 で、ナビを TreeView に移した。

- テーマや操作が、ほかのサイドバーと揃う
- ドラッグ＆ドロップと右クリックのメニューが、標準の仕組みで扱える
- メインビューの幅を、中身だけに使える

**メインビューでは:**

- **切り替え**は Webview の中だけで行い、拡張ホストを待たない。アクティビティバーのアイコンでサイドバーを出すと、メインビューも開く。
- **差分**は Webview の中に描き、単語単位で強調し、hunk・行を選んで stage できる。History の詳細も同じ部品なので、コミットのすべてのファイルをスクロールで読める。
- **構文の色**は、差分と Blame に、コアの tree-sitter で付ける（`diffSyntax`・`textSyntax`）。差分を出したあとに頼む。git 実行層では付かない。
- **コミット欄**は、複数行のメッセージと amend を扱う。
- **stage はここだけ**。標準の diff エディタから行単位で stage する経路は、なくした。
- **コンフリクトの解決**は、標準の 3-way マージエディタで行う。
- **拡張ホストの側**で、差分の計算と index への書き込みを行うのは、git 実行層のとき。エンジンがあれば、どちらも daemon が行う。Remote-SSH では postMessage が SSH を通るので、差分は求められたときにファイル単位で送る。

## 速度対策

git 実行層では、小さな git コマンドの時間は、ほぼプロセスの起動だけ（macOS で約 6 ms）。常駐の `cat-file` への問い合わせは約 0.08 ms。そのため、言語より spawn の回数と更新の範囲が効く。エンジンがあれば、History と差分は、git を起動せずに daemon からレコードで受け取る。

目安は、ふつうのリポジトリでサイドバーの更新を 30 ms 以内。git コマンドと再描画の時間は、Output に記録する。

**spawn を減らす:**

- **`git cat-file --batch` を常駐させる**。`--batch-command` は git 2.36 からで、サポートする最低の版より新しい。cat-file は index を 1 回しか読まないので、`:path` を問い合わせる前に index の更新時刻を確かめ、変わっていれば起動し直す。
- **ref・config・stash の変化**は、`.git` の中の更新時刻で検知し、spawn しない。git は ref を lock ファイルの rename で更新するので、ディレクトリの更新時刻で足りる。
  - `HEAD`、`refs/` 以下のディレクトリ、`packed-refs`、`reftable/tables.list`、`config`、`logs/refs/stash`
- **ref** は、ahead/behind も含めて `for-each-ref` 1 回で取る。

**要るものだけを取る:**

- **変わった部分だけ取り直す**。作業ツリーの変化は検知できないので、status は毎回取る。独立したコマンドは並列で動かす。
- **Tags** は、展開されるまで取らない。Stashes と Submodules はあるときだけ出すので、stash の一覧と `.gitmodules` は先に読む。
- **TreeView** は、変わったノードだけを更新する。
- **log** は 200 件ほどずつ取る。レーンの計算は拡張ホストで少しずつ進め、最小限の配列だけを送る。

**git のオプション:**

- **status** は `git status --porcelain=v2 -z`。`amonhen.fsmonitor` を切らなければ、git の fsmonitor（Linux・BSD では Watchman）を使う。
- **読み取りのコマンド**には `--no-optional-locks` を付け、利用者の git とロックを奪い合わない。
- **commit-graph** は、`amonhen.writeCommitGraph` が入なら、裏で最新に保つ（既定は切）。グラフの表示と ancestry の判定が速くなる。

**Webview:**

- **stage などの操作**は、先に UI へ反映し、git の結果で確定させる（楽観的更新）。
- **軽くする**: esbuild で 1 ファイルにまとめ、実行時の依存パッケージも React も使わない。仮想スクロールを使い、グラフは canvas に描く。
- **グラフのレーン**は、アプリと同じ決め方で並べる（`crates/core/src/lanes.rs`）。見えている範囲に点があるレーンは広く、線だけのレーンは細い束に詰める。列は 120px までなので、文字が一覧の外に押し出されない。
- **Remote-SSH** では、差分を 1 ファイルずつ、ログを 200 行ずつ送る。

## 配布

- **正式版**（ルートの `.github/workflows/vscode-release.yml`）: `vscode-v*` タグの push で動く。アプリ・エンジンのタグは `v*`。
  - エンジンを Windows も含めて作り、macOS のものは Developer ID で署名して公証に出す。
  - `scripts/bundle-engine.sh` で同梱して `vsce package` を動かし、ビルドの由来の証明を付けて、Release を作る。
- **snapshot**（ルートの `.github/workflows/ci.yml` の snapshot のジョブ）: main の先頭の CI が通るたびに作り、アプリ・エンジンと同じ `snapshot` という pre-release に載せる。
  - 版は `scripts/snapshot-version.mjs` が作る `<次の patch>-snapshot.<前回リリースからの apps/vscode のコミット数>+<sha>`。SemVer では正式版より古いので、正式版を入れると上書きされる。
- **導入と更新**: `.vsix` を取ってきて `code --install-extension` を動かす。またはルートの `scripts/install-vscode.sh [stable|snapshot]` が、`curl` で探して `--force` で入れる。`curl … | sh` でも動く。

## 実装順序

毎日使う Working Copy と差分ビューからの stage を早めに作り、手応えを確かめる。

1 ステップを 1 行で書く。各ステップで作ったものの詳しい記録は、2026-12-31 までここにあった。[そのときの版](https://github.com/fukusaka/amonhen/blob/ba7dd70c86f98840d6228edc52cbe2388238e9e2/docs/ja/vscode.md#実装順序)で読める。選んだ理由は [ジャーナル](journal/README.md) にある。

- [x] 1. git 実行レイヤーと状態の管理、サイドバーの TreeView
- [x] 2. Working Copy と diff の表示、hunk・行単位の stage
- [x] 3. ドラッグ＆ドロップによる merge / rebase / push と Undo の基盤
- [x] 4. History の Webview とコミット編集（rebase 操作）
- [x] 5. コンフリクト解決の UI

UI を 1 つの Webview にまとめる（「UI を 1 つの Webview にまとめる」を参照）:

- [x] 6. メインビューの土台（左ナビと右の領域）。History をその中に移す
- [x] 7. Working Copy: ファイル一覧、差分、ファイル・hunk・行単位の stage、複数行のコミット欄
- [x] 8. History の詳細に差分を表示する
- [x] 9. ナビのブランチ類とドラッグ＆ドロップ、ツールバー（Undo・Fetch など）
- [x] 10. サイドバーの TreeView の整理とドキュメント
- [x] 11. ナビをサイドバーの TreeView に移し、メインビューは中身だけにする

エンジンを使う:

- [x] 12. History・差分・Working Copy・書き込みを共有の daemon で行う。[design.md](design.md) の 18 で進める

macOS アプリに追いつく（1 つの機能を 1 つの pull request で、エンジンを使って。まだ足りないものは
[frontends.md](frontends.md) にある）。GitHub・AI・Undo の記録のほかの Activity・機械全体の git の設定・日本語化は、
今は入れない。VSCode にそのための拡張と設定がある。

- [x] 13. Reflog、コミットへの Reset、コミットの Checkout (Detached)
- [x] 14. タグとリモートのメニュー、タグのリモートの印と署名の印
- [x] 15. Worktrees
- [x] 16. File History
- [x] 17. Blame
- [x] 18. アプリと同じブランチの並べ方、お気に入り、アーカイブ、複数選択、絞り込み
- [x] 19. History の署名の印、Go to HEAD・Parent・Child
- [x] 20. shallow clone の取り足し、partial clone の中身をすべて取る
- [x] 21. Stashes の残り（Branch…・`--index`・行の詳しい情報・Pop の前の確認）
- [x] 22. Undo の前の確認と、Undo の記録の一覧
- [x] 23. リポジトリの設定
- [x] 24. submodule: 印・Update with Options…・URL の編集・追うブランチ・外す・Update All・Sync URLs・Add Submodule…
- [x] 25. subtree: Add・Pull・Push・Split
- [x] 26. ファイルをコミットの版・その前の版に戻す
- [x] 27. stage した変更だけ・stage した変更を残して・1 つのファイルだけ stash する
- [x] 28. worktree のロックと解除・移動・移したフォルダを探す
- [x] 29. submodule のデータを .git/modules に移す・それぞれの submodule で命令を動かす
- [x] 30. rerere の解決を忘れる・すべて忘れる
- [x] 31. 履歴のない新しいブランチ（空から・ファイルを残して）
- [x] 32. ignore されたファイルを一覧してから消す
- [x] 33. Working Copy: パスでの絞り込み、パス・木・ファイル名の見せ方
- [x] 34. コミット欄: 件名の長さ、下書きとテンプレート、過去のメッセージ、型とトレーラー
- [x] 35. Commit and Push、Fixup・Squash Commit For、hooks の出力
- [x] 36. Working Copy: ファイルごとの行数、⌫、J/K、.gitignore に足す、sparse checkout の知らせ
- [x] 37. History: いくつもの ref、worktree の札、順、行の項目、merge を畳む、祖先を目立たせる
- [x] 38. History の詳細: ⌘F で探す、ファイルを畳む・Viewed、変更したファイルの木、1 ファイルずつ
- [x] 39. History の編集モード: いくつものコミットを 1 回の rebase で、近道から開く、マージを保つ（`--rebase-merges`）
- [x] 40. Export Archive、Save as Bundle、Fetch from Bundle、Clone from Bundle
- [x] 41. Switch Branch: 最近のブランチを上に、リモートのブランチは追跡するブランチを作って、打った名前は新しいブランチで
- [x] 42. Fetch の前に確かめる: すべてのリモートか 1 つか、どれが prune するか
- [x] 43. Pull の前に聞く: コミット、取り込み方、上流がなければ上流
- [x] 44. Push の前に確かめる: 注意、コミット、上流が進んでいれば Pull… か見せたものの上だけの Force Push
- [x] 45. Rebase の確認に、今と後のコミットをブランチの札と一緒に出す
- [x] 46. Rebuild History
- [x] 47. 拡張自身の fetch・push も、120 秒何も出さなければ止める
- [x] 48. Working Copy: HEAD → 作業ツリーの 1 つの差分、変わった行と hunk ごとのチェック
- [x] 49. Working Copy: コミットの欄を一覧の上に
- [x] 50. Save as Patch で版（-v）を尋ねる
- [x] 51. 一部のフォルダだけのとき、Working Copy の行に出す
- [x] 52. Checkout・Merge・Cherry-pick・Revert・Apply・Pop の前に確かめる
- [x] 53. History と Working Copy の差分・Blame の構文の色（エンジンの tree-sitter）
- [x] 54. コンフリクトがあるときのサイドバーの Workspace の Conflicts
- [x] 55. 失敗は原因を出し、Details で全文を
- [x] 56. History: 2 行の行（One Line per Commit）と、グラフの線ごとの祖先の強調
- [x] 57. History の詳細: メッセージをファイルの上の別の欄に、ドラッグできる境と ⤢ で広げる
- [x] 58. Range Diff をメインビューのページに（組の一覧・差分の差分・直せる範囲）。History と Reflog からも開く
- [x] 59. Push のシートから、送る変更すべてやコミットひとつの差分を開く
- [x] 60. Keys and Values の列を Combined / Levels で切り替える
- [x] 61. 右クリックのメニューの名前をアプリに合わせる
- [x] 62. パスワード・パスフレーズを VSCode の入力欄で尋ねる（askpass）
- [x] 63. Run in Each Submodule… の命令の出力を出す
- [x] 64. ほかのブランチの rebase でコンフリクトの見込みを出す
- [x] 65. status で git の fsmonitor を使う（`amonhen.fsmonitor`）
- [x] 66. commit-graph を自動で書く（`amonhen.writeCommitGraph`）
- [x] 67. Merge の取り込み方を選ぶ（fast-forward だけ・いつも merge コミット・squash）
- [x] 68. Daemon のページ（様子・Start と Stop・つながり）。アプリの Activity の Daemon と同じ
- [x] 69. History の詳細をアプリと同じ形に: ファイルの見出しが変更ファイルを兼ね、リストか畳める木
- [x] 70. History の詳細: ファイルの前後の行を広げる・ファイル全体を出す、空白を無視する
- [x] 71. History の詳細で画像と SVG を比べる: 大きさを添えて並べる・スワイプ・オニオンスキン・違うピクセル
- [x] 72. History の詳細の「すべてのファイル」（その時点の木と、各ファイルの中身とプレビュー）
- [x] 73. 長い行の折り返し、コミット情報の高さを保つ、GitHub 独自の絵文字を札に
- [x] 74. Working Copy の差分で空白を無視する（エンジンがあれば。その間は行・hunk を stage・破棄しない）
- [x] 75. アプリのメニューのコミット・ブランチ・History の項目をコマンドに
- [x] 76. コミット情報の右クリックと、名前を押してその人で History を探す
- [x] 77. コミットのメッセージのリンク・トレーラー・git notes・検索の語の印
- [x] 78. コミット情報の Tag・Merged Tag の行、取り込んだコミットの数、署名の詳しい情報
- [x] 79. merge を 1 つずつ、またはすべて畳む・開く。リポジトリごとに覚える
- [x] 80. History と編集モードで、コミットを別のコミットに重ねて落とすとそれにまとめる
- [x] 81. Working Copy でいくつものファイルを選び、すべてに効かせる
- [x] 82. 途中の操作の行で、何をしているか、どこで止まり次に何をするかを言う（アプリの帯と同じ）
- [x] 83. 見分けられる失敗を分かる言葉で知らせ、アプリと同じ次の一手を出す
- [x] 84. 詳細の帯の表示の設定（アプリと同じ）
- [x] 85. 編集モードで行のすることをキーで決め、行の下の線を引いて範囲を変える
- [x] 86. History をアプリと同じに: 出すブランチ、件数、検索の ▾、祖先を目立たせる
- [x] 87. History のメニューをアプリと同じに
- [x] 88. History の札をアプリと同じに、コミットの頻度とブランチの動きの帯
- [x] 89. 画像の比べ方をアプリと同じに: 2-Up、拡大縮小、違うピクセルの割合、SVG は絵で
- [x] 90. すべてのファイルをアプリと同じに
- [x] 91. 詳細のアプリとの小さな差
- [x] 92. Working Copy のアプリとの小さな差
- [x] 93. Stashes・Restore・File History・進行中の操作のアプリとの小さな差
- [x] 94. サイドバーのアプリとの小さな差
- [x] 95. 同期とブランチの操作のアプリとの小さな差
- [x] 96. すべてのファイルで図・数式・VectorDrawable の絵を描く（同梱した `amonhen-render` で）
- [x] 97. 絵の下の市松模様と、整形した Markdown の検索
- [x] 98. Working Copy をアプリの並べ方に（左に一覧、右上にコミットの欄、Mixed か Staged・Unstaged）
- [x] 99. Working Copy の差分をアプリと同じくたたみ、たたんだ行や変更の帯から stage する
- [x] 100. Working Copy でいくつか選んだファイルの差分を並べ、History ではコミットの先頭のファイルを開く
- [x] 101. Working Copy の All Files: 作業ツリーのすべてのファイルを status・中身・差分つきで
