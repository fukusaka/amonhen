# FE 向けの窓口（`amonhen-front`）

[English](../front.md)

コアのすべての働きを、言語を問わず使える形で出す取り決め。VSCode 拡張（TypeScript）と CLI が使う。

- **コアは手元の共有の daemon で動き**（`amonhen --serve`）、FE は持たない。SSH 先のリポジトリも daemon が開き、FE からは手元と同じに見える。
- **CLI** は、手元のリポジトリを同じプロセスのコア（`amonhen_front::InProcess`）でも開き、同じ命令を通す。
- **macOS のアプリ**は、この窓口を使わない。同じプロセスのコアを C ABI（`crates/ffi-c`）で使う。コピーしない、いちばん速い道。

## つなぐ

### 1. ソケットを探してつなぐ

Unix ドメインソケット。Windows では名前付きパイプ `\\.\pipe\amonhen-<利用者の SID のハッシュ>` で、Node は `net.connect` でつなげる。

- **場所は、毎回エンジンに聞く**。自分で組み立てない。`amonhen --socket` が出す。リポジトリを開くときは `amonhen --socket --take-over` で聞く。古い版の daemon に交代も頼む。
- **つながらなければ**、`amonhen --serve <socket>` を親から切り離して起動し、つながるまで待つ。その間、ときどき場所を聞き直す。Windows では、daemon が別のパイプで待つことがある。
- **置き場所**: macOS は `$TMPDIR/amonhend.sock`、ほかは `$XDG_RUNTIME_DIR` か `/tmp/amonhen-<uid>` の中。`AMONHEN_DAEMON_DIR` で変えられる。開発中のビルドか、動いている daemon を使えないビルドでは、名前の終わりにビルドの指紋が付く。

### 2. 開く場所を送る

長さ（u32、LE）と UTF-8 の文字列を送る。`"\u0001" + 場所` に続けて、`"\u0000"` と FE の環境（`NAME=value` を `"\u0000"` で区切ったもの）を送ってもよい。場所は、手元のリポジトリの絶対パスか `ssh://host/path`。

daemon は、このつながりの git と ssh を、`ssh://` を開くときも含めて、自分の環境ではなくこの環境で動かす（`amonhen_model::process::ClientEnv`）。

- **受け取るもの**は、git と ssh がいつも使うものと、`AMONHEN_PASS_ENV`（`NAME1,NAME2`）に並べた名前。
  - `PATH`・`SSH_AUTH_SOCK`・`SSH_AGENT_PID`・`XDG_CONFIG_HOME`・`XDG_DATA_HOME`・`GIT_*`
  - `AMONHEN_ASKPASS`・`AMONHEN_GIT`・`AMONHEN_FALLBACK_GIT`・`AMONHEN_PASS_ENV`
- **受け取らないもの**は、リポジトリを指すもの（`GIT_DIR` など）・`GIT_ASKPASS`・ほかの `AMONHEN_*`。残りは捨てる。`AMONHEN_HOST_OPTIONS`（JSON）は別に読む。SSH 先ごとに選んだエンジンで、環境には入れない。
- **環境が変わったら**、同じつながりで送り直せ、次の要求から効く。この窓口の FE は `environment`（VSCode 拡張は `git.path` を変えたとき）、アプリは `Request::Environment` で送る。

### 3. 挨拶する

その後はフレームでやりとりする。最初の要求は `{"op":"hello","language":"ja"}` にする。リポジトリを開けなければ、その答えが理由つきの失敗になる。

`language` は FE の表示の言語（`en`・`ja`・`ja-JP` など）。daemon は、この接続のエラーの文をその言語で作る。訳がないときと、渡さないときは英語。

## フレーム

| バイト | 中身 |
|---|---|
| 0..4 | 長さ（u32、LE）: 種類から中身の終わりまで（9 + 中身の長さ） |
| 4 | 種類: 1 要求、2 成功、3 失敗、4 知らせ、5 取り消し（最上位ビットは圧縮の印。この窓口では使わない） |
| 5..13 | 番号（u64、LE）。答えは要求と同じ番号。知らせは 0 |
| 13.. | 中身 |

- 要求の中身: 命令の JSON（UTF-8）。
- 成功の中身: JSON の長さ（u32、LE）、JSON、8 バイト境界までの詰め物、レコード（下）。
- 失敗の中身: 理由の文（UTF-8）。
- 知らせの中身: `{"changes": <ビット>}`。1 refs、2 index、4 作業ツリー、8 config。
- 取り消し: 走っている要求（検索など）の番号を送る。その要求は失敗で終わる。

要求は並べて送ってよい。答えは終わった順に返る。

## レコード

成功の JSON の `data` に、区画ごとの `[始め, 長さ]`（バイト。レコードの先頭から）がある。区画は 8 バイト境界から始まる。数値はすべて LE。TS では、中身から区画を `ArrayBuffer` に切り出し（`slice` で 0 始まりにする）、型付き配列で読む。

| 型 | 大きさ | 並び |
|---|---|---|
| 点 `Node` | 12 | row u32・lane u16・color u16・flags u16（1 merge、2 HEAD、4 stash、8 未コミット、16 まだレイアウトしていないので描かない）・空き u16 |
| 線 `Edge` | 24 | rowStart u32・rowEnd u32・laneStart u16・laneEnd u16・color u16・kind u16（1 first-parent、2 合流の始まり）・child u32・parent u32 |
| ID | 20 | SHA-1 のバイト列 |
| 差分の行 | 16 | kind u8（0 文脈・1 追加・2 削除・3 hunk・4 ours・5 theirs・6 base・7 マーカー・8 ファイルの見出し）・flags u8（1 stage 済み。ファイルの見出しでは、2 畳んでいる、4 バイナリ、8 まだ読んでいない、16 中身が手元にない）・空き u16・old u32・new u32・`text` の中の始め u32 |

## 命令

History と差分は番号（`history`・`diff`）で持つ。FE がスクロールしている間に History が新しくなっても、同じ番号なら同じ行が返る。各 FE で新しいものから 16 個まで覚える。古いものは「もうありません」になるので、読み直す。

`?` は、省ける引数の印。説明の要る命令は、下に見出しを付けて書く。

### つながり

| 命令 | 引数 | 答え（JSON） |
|---|---|---|
| `hello` | language・asksPrograms? | version・features・workdir・gitDir |
| `environment` | env（FE の環境。開くときと同じ形） | |
| `activity` | | records・remote（下） |
| `connection` | | sent・received・closed・engine: SSH 先のつながりと、そこで使っているエンジンとその用意のしかた（手元なら null） |
| `setSignatureCheck` | local（SSH 先のコミットの署名を、true ならこの機械の鍵、false なら SSH 先の git と鍵で確かめる） | remote（効いたか。手元のリポジトリはいつも手元で確かめる） |
| `run` | command: `crates/core/src/command.rs` の命令。checkout・merge・rebase・fetch・push・stash・undo・blame・設定など | その命令の答え（ok・error ほか） |

- **`hello` の asksPrograms** は、リポジトリ自身のプログラムを動かす前に、FE が確認を出せることを伝える。許可されるまで止める（[design.md](design.md) の「リポジトリが設定するプログラム」）。
- **`activity`** は、git を動かしている側の操作を返す。それぞれ seq・kind・repo・label・started（ミリ秒）・duration・ok・error・progress・cancellable・output を持つ。SSH 先のものなら remote が true で、取り消しは `cancelActivity` の remote で行う。

### History

| 命令 | 引数 | 答え（JSON） | レコード |
|---|---|---|---|
| `history` | rebuild?・fold?・expanded?・collapsed?・tips? | 下 | |
| `historyMatching` | history・rows | `history` と同じ。一致した行だけの History | |
| `historyRelease` | history | | |
| `historyRows` | history。start と count、または rows。recorded? | count・edges・recorded | 下 |
| `historyGraph` | history | rows・edges | nodes・edges・ids・folded（全行） |
| `historySearch` | history・query（`crates/core/src/query.rs` の書き方） | count | rows u32（昇順） |
| `historySearchPartial` | history・query（このつながりで走っている `historySearch` のもの） | count・done（探し終えた割合、0〜1） | rows u32（昇順） |
| `historyContentsToFetch` | history・query | count・more | |
| `historyDensity` | history・buckets | buckets | density（f32 × 2: 頻度・活動量、0〜1） |
| `historyLineage` | history・row | | rows（u64 のビット列）・edgeFrom u32 |
| `historyLanes` | history・start・end・metrics（full・thin・minFull・minThin・available） | width（レーン全体の幅） | positions f32 |
| `historyRowOf` | history・id | row（なければ null） | |
| `historyOrder` | order（`date` か、枝のコミットを merge の下にまとめる `topo`） | order | |

- **`historySearchPartial`** は、そこまでに分かった一致を返す。最後の答えの一部で、最後に始めた検索でなければ空。内容の条件がなければ、done は 0 のまま。
- **`historyContentsToFetch`** は、partial clone で `contents:` を探す前に取る中身の数を返す。なければ 0。more は上限を超えたことで、`historySearch` は失敗する。
- **`historyOrder`** はリポジトリに効くので、daemon 越しに同じリポジトリを開いている FE すべてに効く。今の History は、git を読み直さずに並べ直す。`setSignatureCheck` も同じく分け合う。

### `history`

**引数**。後の 3 つは、どれも ID の配列。

- fold: merge をすべてたたむ。
- expanded: fold のときに、開いておく merge。
- collapsed: fold でないときに、たたむ merge。
- tips: そこから辿れるものだけにする。

**答え**: history・generation・rows・head・headRow・folded・shallow・boundaryRows。shallow は、shallow clone の History なら true。boundaryRows は、その境界の、親を取得していないコミットの行。

### `historyRows`

行は、start と count か、rows（配列）で選ぶ。recorded を true にすると、mailmap で作者を変えた行を挙げる。行の何番目かと、記録された名前とメール。

| レコード | 中身 |
|---|---|
| rowNumbers u32・nodes・ids・times i64・signatures u8 | 1 行に 1 つ |
| spans | 件名と作者の `text` の中の始めと長さ（u32 × 4）。作者は mailmap で置き換えたもの |
| text | UTF-8 |
| folded u32 | 折りたたんだ History のとき |
| parentStarts u32・parents u32・parentIds | 親の行と ID。parentStarts は行の数 + 1 |
| edges・edgeIds u32 | start と count のときだけ。その範囲に重なる線 |

### ref・状態・変更

| 命令 | 引数 | 答え（JSON） | レコード |
|---|---|---|---|
| `refs` | | headBranch・head・entries（kind・name・target・detail・ahead・behind・gone） | |
| `status` | | generation・branch・upstream・ahead・behind・entries | |
| `stage`・`unstage` | paths | | |
| `stageRows` | diff・rows・stage?（combined の差分のとき。false で外す） | | |
| `discardRows` | diff・rows（unstaged の差分の行） | | |
| `commit` | message・amend? | output（hooks が書いたもの） | |
| `commitDiff` | 下 | 下 | 差分の行 |
| `workingDiff` | 下 | 下 | 差分の行 |
| `treeFile` | oid（40 桁）・path・plain? | path・changed・binary | 差分の行 |
| `conflict` | path | path・rows | 差分の行 |
| `diffSyntax` | diff（`workingDiff` の）か view（`commitDiff` の） | spans | spans |
| `textSyntax` | path（言語を決める）・text | spans | spans |

- **`status` の entries** は、kind・path・origPath・index・worktree・staged・unstaged・submodule を持つ。内容のコンフリクト（UU・AA）には、ファイルに残っているマーカーの数 markers と、git の rerere が前の解決を当てたか rerere も付く。
- **`treeFile`** は、そのコミットの時点のファイルを返す（History のすべてのファイル）。そのコミットで変わったファイルなら、先頭に見出しの行、前後の行をすべて出した差分で、変わった行に印が付く。plain が true なら中身だけ。Working Copy で、HEAD から変えていないファイルを開くのに使う。
- **`diffSyntax` の spans** は、row・start・end・kind（u32 × 4）。row は差分の行、位置は highlights と同じく、その行の文字列での位置。kind は、キーワード 1・文字列 2・コメント 3・数 4 ほか `SyntaxSpan` の種類。時間がかかることがあるので、差分を出してから頼む。
- **`textSyntax` の spans** も同じ形で、row は 0、位置は文の先頭からの UTF-16。

### `commitDiff`

**引数**: id か stash（ID）、または history・rows・pair?（forward・reverse・mergeBase）。

- whitespace?: 行を比べるときに無視する空白。exact は無視しない。at-eol・change・all は、`git diff` の `--ignore-space-at-eol`・`-b`・`-w`。
- contexts?: ファイルの番号の文字列から、前後の行数か、ファイル全体なら "all" へ。ほかのファイルは 3 行。

**答え**: files・changes・missing・selection・rows・view（`diffSyntax` 用）。files は path・oldPath・kind・added・removed・binary・generated・missing を持つ。generated は `linguist-generated`、なければ lock ファイルや縮めたファイルで、アプリは最初は畳む。

partial clone で missing が true のファイルは、まだ差分がない。答えの missing（ID の並び）を `run` の `fetchContents` に渡してから、差分を取り直す。

### `workingDiff`

**引数**: path と mode（unstaged・staged・combined）。

- whitespace?: `commitDiff` と同じ。combined とは使えない。空白を無視した差分は、`stageRows` と `discardRows` に使えない。
- context?: 前後の行数か、ファイル全体なら "all"。省けば 3 行。
- open?: `[{gap, top, bottom}]`。変更のない所を隙間の行にたたむ（下）。空の配列でもたたむ。

**答え**: diff・path・mode・binary・added・removed・rows・lineEndings（下）。

**隙間の行。** `open` があると、`@@` の見出しの行はない。代わりに、1 行以上ある変更のない所（ファイルの頭・hunk の間・末尾）ごとに、隙間の行を 1 つ置く。

- **中身**: kind は `HUNK`（3）、old は隠している行数、new は見せている行数。文字は次の hunk の関数名で、ないときと末尾の隙間では空。
- **番号**は、隙間の行の順に 0, 1, … と数える。ファイルの最初の行から変わっているときも、最初の hunk に、隠した行が 0 の隙間の行を置く。
- **`{gap, top, bottom}`** は、前の変更のすぐ後から `top` 行を隙間の行の前に、次の変更のすぐ前から `bottom` 行を後に見せる。和が隙間の行数以上ならすべて見せ、隙間の行は隠した行 0 で残る。
- **`stageRows` と `discardRows`** には、たたんだ差分とファイル全体の差分の行も使える。

**lineEndings** は、stage 済みの差分・サブモジュール・消したファイルでは null。差分は両側を git に入れる形で比べるので、改行の違いは変わった行として出ない。FE は、notable のとき差分のそばに見せる。

- index・worktree・checkout: git に入っている形、作業ツリーのファイル、checkout したときの形。それぞれ `none`・`lf`・`crlf`・`mixed` のどれか。
- rule: かかっている変換。`git check-attr` と同じ書き方（`text=auto eol=crlf`・`-text`・`core.autocrlf=true`）。ないときと、見せないときは空。
- warning: 改行が混ざっているか、作業ツリーが CRLF なのに checkout すると LF になるとき true。
- notable: 作業ツリーと git で改行が違うか、warning のとき true。

### 差分の行のレコード

- **区画**: rows（差分の行 × 行の数）・textLengths u32・text（UTF-8）・highlights（行・始め・終わりの u32 × 3。変わった単語のバイト位置）。
- **`commitDiff`** は、ファイルごとに見出しの行から始まる。kind は 8、文字はパス、old と new は削除と追加の行数。
- **`workingDiff` の行の番号**（0 始まり）が、`stageRows` と `discardRows` の rows で指す番号。

### `run` の 2 つの命令

- **`markdownDiff`** には、Markdown のファイルの 2 つの中身を before? と after? で渡す。中身は FE が読む。足したファイルの before と、消したファイルの after は空。github? は `markdownBlocks` と同じ。
  - info.blocks は、新しい版の一番外のブロックに `same`・`added`・`changed`（前のブロックを before に）の印を付けたもの。消したブロックは、消した場所に `removed` の印で残す。
  - `markdownBlocks` と同じく、見出しの `anchor` は、リンクの先としての名前。GitHub と同じ決め方で、消した見出しにはない。
  - Working Copy と History の変更が、差分のプレビューに使う。
- **`repositoryPrograms`** の info は programs・allowed・held。programs は name・hook・command・file・submodule・when（`view`・`commit`・`checkout`・`merge`・`network`・`other`）を持つ。
  - 止めているために断った操作は、`errorKind` が `programsHeld` で失敗する。利用者が許可したら、`allowRepositoryPrograms`（allow）を送ってからやり直す。

## 絵の手伝い（`amonhen-render`）

エンジンは絵の機能を持たない（[design.md](design.md) の「リポジトリ構成」）。VSCode 拡張は、すべてのファイルと、変えたファイルのプレビューの Mermaid・DOT の図・数式・Android の VectorDrawable の絵と、SVG のモバイル向けの確認を、`amonhen-render`（`crates/render`）で作る。

- **別の実行ファイル**で、エンジンの隣に `bin/amonhen-render-<os>-<arch>` として同梱する。Remote-SSH では、エンジンと同じく SSH 先で動く。
- **拡張は、見せるファイルごとに起動する**。引数はなく、`AMONHEN_LANG` に言語を入れる。標準入力に求めを書き、標準出力から答えを読み、最後に入力を閉じる。手伝いは残りに答えて終わる。
- **`amonhen-render --version`** は `amonhen-render <版>` を書く。

### やりとり

どれも JSON の 1 行（UTF-8）。求めには `id`（どんな JSON の値でもよく、そのまま返る）と `op` がある。まとめて送ってよく、答えは求めた順に返る。

- **答え**は `{"id": …, "ok": true, …}` に、下の中身を付けたもの。
- **求めそのものが失敗したとき**は `{"id": …, "ok": false, "message": …}`。JSON でない行には `"id": null`。

### `diagram`

| 中身 | 意味 |
|---|---|
| language | フェンスの言葉: `mermaid`・`dot`・`graphviz`・`gv` |
| text | 図 |
| from? | Markdown のファイルの、リポジトリの根からのパス。DOT の図の画像は、そのフォルダから読む |
| colors | dark・text・background・kinds: 画面の `#rrggbb` の色。kinds は `keyword` などの構文の種類 |
| scheme? | アプリの「図の配色」の鍵: `syntax`・`pele`・`mermaid`・`mermaid-default` などの名前つきのテーマか、`mermaid-import:<名前>`。なければ `mermaid` |
| importedTheme? | `mermaid-import:` のときの、mermaid-cli の設定ファイルの中身 |
| timeZone? | gantt の日付の時間帯: `""` は手伝いの OS の時間帯、`UTC`、IANA の名前。夏時間も数える。読めない名前は OS の時間帯 |
| utcOffset? | 前の取り決めの決まった時差。分で、地方時 − UTC。timeZone がないときだけ使う。どちらもなければ UTC |

答えは次のどれか。

- svg: 配色と画面の色か、図の中で指定した Mermaid のテーマで色を当てたもの。近いもので描いたときは note? を添える。
- error: 描けないわけ。
- どちらもない: 描く図でない。コードとして見せる。

themeError? は、読み込んだテーマが読めず、構文の色で描いたこと。

### `math`

- formulas: 1 つの Markdown のファイルの式を、出てくる順に。それぞれ tex と display? を持つ。ファイルごとの上限はアプリと同じ。
- color: `#rrggbb`。
- timeLimit?: 1 つのファイルで式を描く時間の上限の秒。0 は上限なし。なければ 2。

答えの formulas は、それぞれ svg・width・height・depth か、error か、どちらもない（TeX を見せる）。大きさは、本文の字の大きさ × 数式の大きさ（既定 1.21）を 1 とする em。

### `vectorDrawable`

- path: リポジトリの根から。
- data: XML の base64。
- fallback?: 引けない色を描く色。
- dark?: 暗い外観の資源（`values-night` など）を先に引く。

答えは、大きさが dp の svg と、notes。

### `svgCheck`

data に SVG の base64 を渡す。答えは 2 つの部分からなる。

- issues: targets・feature・message・count。
- previews: android・ios・flutter・reactNative ごとに、svg?（部品が読めなければない）・title・caption・messages・error?・exact。アプリと同じく、Android と flutter_svg は本物の取り込みを移したもの、iOS と react-native-svg は近似。

### 手伝いからの問い

手伝いはリポジトリを読まない。図の画像や VectorDrawable の資源が要るときは、問いを書いて答えを待つ。問いは、1 つの求めを描く間に 1 つずつ来る。パスは、同じコミットのリポジトリの根（`""`）から。

| 問い | 答え |
|---|---|
| `{"ask": n, "read": "path"}` | `{"answer": n, "data": "<base64>"}`。ないファイルは `null` |
| `{"ask": n, "list": "folder"}` | `{"answer": n, "entries": [{"name": …, "folder": true\|false}]}` |

- **拡張**は、ファイルを git から、フォルダをエンジンの `treeEntries` で読む。1 MB を超える画像は、ないものとして答える。
- **Working Copy の作業ツリーの版**には、作業ツリーのファイル（なければ HEAD のもの）と、HEAD のフォルダで答える。

## 版

daemon は FE より新しい版のことがあるが、古いことはない。古ければ交代する（[design.md](design.md) の「一緒に動くビルド」）。

- **FE では**、`hello` の答えの `features` に、その FE が使う版の `Front.<版>` があることを確かめる。
- **足すだけなら**（命令・省ける欄・答えの項目）、版は変えない。
- **前の版の FE が使えなくなる変更**では、`amonhen_front::VERSION` と、`amonhen_remote::features::SHARED` の `Front.<版>` を上げる。なくなった名前は、`crates/front/tests/shared.rs` のテストが見つける。

**言語。** FE が共有の daemon を自分で起動するときは、言語を `AMONHEN_LANG` で渡す。daemon が、自分で行うことに使う。SSH 先からのエラーの文は、つながりをいくつの FE で使っていても、頼んだ FE の言語になる。
