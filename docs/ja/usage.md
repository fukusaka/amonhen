# 使い方

[English](../usage.md)

macOS のアプリ、SSH 先のリポジトリ、共有の daemon、コマンドの使い方。GTK4 と Windows のアプリもほぼ同じように使える。それぞれにある機能は [frontends.md](frontends.md) にまとめてある。

インストールは [install.md](install.md)、VSCode 拡張は [apps/vscode](../../apps/vscode/README.ja.md) を参照。

- **アプリ**: [リポジトリ](#リポジトリ)、[サイドバーとツールバー](#サイドバーとツールバー)、[Working Copy](#working-copy)、
  [コンフリクトの解決](#コンフリクトの解決)、[History](#history)、[History の検索](#history-の検索)、
  [コミットの編集](#コミットの編集)、[コミットの詳細と変更ファイル](#コミットの詳細と変更ファイル)、
  [Blame と File History](#blame-と-file-history)
- **プレビュー**: [画像と SVG](#画像と-svg)、[Markdown](#markdown)、[図](#図)、[数式](#数式)
- **そのほかの操作**: [Range Diff](#range-diff)、[パッチ](#パッチ)、[アーカイブと bundle](#アーカイブと-bundle)、
  [submodule と subtree](#submodule-と-subtree)、[大きなリポジトリ](#大きなリポジトリ)、
  [プルリクエスト](#プルリクエスト)、[AI](#ai)
- **機械と git**: [SSH 先のリポジトリ](#ssh-先のリポジトリ)、[iPhone と iPad](#iphone-と-ipad)、
  [使う git](#使う-git)、[リポジトリが設定するプログラム](#リポジトリが設定するプログラム)、
  [共有の daemon](#共有の-daemon)
- **端末で使う**: [CLI](#cli)、[端末（TUI）](#端末tui)

## リポジトリ

起動すると、リポジトリのページが出る。Window > Repositories（⇧⌘R）と File > 開く…（⌘O）でも出る。

- **一覧**: 左に「すべて」「お気に入り」「場所」と自分のグループ、右にリポジトリが並ぶ。名前・ブランチ・状態・最後のコミット・開いた日時の列で並べ替えられる。
- **追加**: 「追加」（＋）か「場所」の見出しの右クリックから、「手元のリポジトリを追加…」か「SSH 接続を追加…」。
- **外す**: 「一覧から外す」。フォルダには触れない。
- **名前で探す**: File > Quick Open…（⇧⌘O）。

終了したときに開いていたリポジトリは、次の起動で開き直す。最後のウインドウを閉じてもアプリは残り、Dock のアイコンを押すと一覧が出る。

## サイドバーとツールバー

サイドバーには、Working Copy と History、ブランチ（フォルダに分ける）、リモート、タグ、stash、submodule が並ぶ。ブランチには、上流との差（↑↓）か、上流がなくなったことを出す。

- **右クリック**で、checkout・merge・rebase・作成・名前の変更・削除と、stash や submodule の操作ができる。
- **チェックアウトしていないブランチを上流に合わせる**のも、同じメニューから。後ろにだけあれば Fast-Forward、先にだけあれば Push、上流がなければ Publish が出る。
- **ブランチを別のブランチにドロップ**すると、merge か rebase。fast-forward で済めば checkout しない。リモートにドロップすると push。

ツールバーには Fetch・Pull・Push・Stash・Undo がある。Undo は、履歴の書き換え・変更の破棄・stash の削除などを戻す。記録は CLI・VSCode 拡張と共有する。

## Working Copy

ファイルの並べ方は、「リスト」（パス）・「ツリー」（フォルダ）・「ファイル名」から、一覧の上で選ぶ。

- **「変更」と「すべてのファイル」**: 「すべてのファイル」は作業ツリーの全体を出し、変えたファイルに印を付ける。変えたファイルでは、差分の上の Unstaged・Staged・All で、どの変更を見るかを選ぶ。
- **ファイルを stage**: Space か Enter で stage と unstage。
- **行を stage**: 差分の行をクリックで選び、Stage Lines か Discard Lines。hunk の見出しで hunk 全体、Shift で範囲を選び、⌘ で足す。
- **コミット**: Summary と Description を書いて ⌘↩。
- **空白を無視**: 差分の上の ␣ のボタン。無視している間はアクセントの色になる。stage 済みとまだのものを分けて出し、行ごとの stage と破棄はできない。
- **コピーと検索**: ドラッグで文字を選んで ⌘C、検索は ⌘F。どの差分でも使える。
- **プレビュー**: 変えた Markdown・SVG・Android の VectorDrawable は、テキストの代わりに[プレビュー](#プレビュー)で見せる。

## コンフリクトの解決

コンフリクトしたファイルを選ぶと、3 列のマージエディタが開く。真ん中が Result で、左右の列はブランチやコミットの名前で呼ぶ。

- **片側を入れる**: 列の間の帯にある丸いボタンを押すか、その側を Result へドラッグする。まだ解決していないコンフリクトは、破線の枠で出る。
- **両方を入れる**: 両方のボタンを押す。押した順に Result に並び、ドラッグで並べ替えられる。
- **外す**: その側のボタンをもう一度押す。
- **Result を直接書き換える**: ふつうの文章と同じように編集できる。
- **✨ Magic Merge**: 機械的に決まるものを片づける。
- **… のメニュー**: 「AI で解消」「AI で解説」と、base があればその操作。
- **終える**: 「保存して解決済みにする」。

ファイル全体なら、上の帯に「手元のファイルを使う」「取り込む側のファイルを使う」「解決済みにする」がある。エディタの帯の右端の表示の設定には「長い行を折り返す」がある。

GTK4 と Windows のアプリは、まだ前のエディタのまま。コンフリクトごとに「Current を採用」「Incoming を採用」「両方を採用」のボタンで解き、base があれば「Base を採用」も出る。

## History

History は、コミットをグラフ付きで並べる。行には、件名とブランチ・タグのラベル、その下に作者・日時・ID が出る。View > 「コミットを 1 行で表示」で、1 行にできる。

- **出す範囲**: 上で「すべてのブランチ」「現在のブランチ」と、選んだ ref を切り替える。
- **merge をたたむ**: 右クリックか ←。取り込んだコミットを隠して「+N」の札を出す。札を押すか → で戻る。表示のメニューでは、すべての merge をたたむ・出す。たたみはリポジトリごとに覚える。
- **コミットの右クリック**: ID と名前のコピー、cherry-pick、revert、パッチとして保存、ブランチ・タグの作成。

人は、リポジトリの mailmap（`.mailmap`・`mailmap.file`）の名前とメールで出す。`git log` と同じ。記録と違えば、詳細に記録された名前とメールも添える。

- 切るのは git の `log.mailmap`。リポジトリの設定の「作者と署名」か、すべてのリポジトリなら Settings > Git にある。mailmap のファイルもそこで決める。変えると、History を作り直さずに名前がすぐ変わる。
- Blame は git と同じく、いつも mailmap で置き換える。

## History の検索

⌘F でコミットを検索する。Enter か ⌘G で次へ、⇧Enter か ⇧⌘G で前へ。一致したコミットだけを出すこともできる。

語は、件名・作者・ID から探す。空白で区切ると AND、`or` で OR、括弧でまとめる（例: `path:fs/ (author:linus or author:greg)`）。

- `subject:` は件名。
- `message:` は、本文とトレーラーも含むメッセージ全体。
- `author:` と `committer:` は、名前かメール。mailmap で置き換えた名前でも合う。
- `commit:` は、ID の先頭。
- `path:` は、そのパスを変えたコミット。
- `contents:"..."` は、差分にその文字列を含む行があるコミット。`path:` と一緒なら、そのパスの差分だけを探す。
- `after:` と `before:` は、日付か `after:"1 year ago"` のような書き方。

## コミットの編集

HEAD の first-parent の並びにあるコミットは、History の上で編集できる。ほかのコミットのメニューには、この項目が出ない。

- **メニューから始める**: 「メッセージを編集…」「前のコミットに Squash…」「Drop…」は、その変更の印を付けて編集を始める。「ここから Interactive Rebase…」は、そのコミットから始める。
- **コミットをドラッグして始める**: 行の間に落とすと並べ替え、ほかのコミットに重ねると squash、ウインドウの外に落とすと drop。落とせない行は薄くなる。

編集の間は、範囲の行の右端に印が出る。

- **扱いを選ぶ**: 印を押すか、p（pick）・r（reword）・s（squash）・f（fixup）・d（drop）・e（edit）のキー。
- **並べ替える**: 行をドラッグ。編集の間は、ほかのコミットやウインドウの外に落としても、行の印が変わるだけ。
- **古いコミットも入れる**: 範囲の下の線をドラッグ。
- **実行する**: 「変更を実行」で、全部を 1 回の rebase として行う。merge はそのまま作り直す。

Split… はそのコミットで止まり、変更を分けてコミットできる。

## コミットの詳細と変更ファイル

右の列は、上にコミットの詳細を固定し、その下に変更ファイルを 1 つの差分として並べる。最初はすべて畳んである。ファイルの見出しを押すと、その場で開く。

- **ファイルの見出し**: 種類（A・D・M・R）を色で、パス（名前の変更は `src/{old.rs → new.rs}`）と行数を出す。
- **hunk の見出し**: `git diff` と同じく、囲む関数の名前を出す（ファイルの `diff=` 属性の `diff.<名前>.xfuncname`）。左の印で、前後を 20 行広げる。
- **ファイルの見出しの ⋯** か右クリック: 「ファイル全体を表示」「この時点のファイルを開く」、Blame、File History、戻す、パスのコピー。
- **メッセージの中**の `#123` とコミット ID は、トレーラーでもリンクになる。merge では、変更が最初の親との差分だと添える。
- 変更ファイルが 200 を超えるコミットは、ファイルを開いたときにその差分を読む。

### ファイルの上の帯

ファイルの数と行数の合計を出し、次のものがある。

- **「変更」と「すべてのファイル」**: 「すべてのファイル」は、その時点の木の全体を出す。変えたファイルに印を付け、消したファイルは取り消し線にする。ファイルの中では、足した行を緑、変えた行を青にし、消したところに印を付ける。
- **リストとツリー**: ツリーのフォルダは畳める。
- **すべて開く・畳む**: フォルダか差分をまとめて。「差分をすべて開く」でも、とても大きな変更と、lock ファイルや `linguist-generated` などの生成物は畳んだまま。
- **↩︎**: すべての差分で長い行を折り返す（表示 > 長い行を折り返す、⌥Z、GTK4 は Alt+Z でも）。
- **␣**: 無視する空白を、行末・量の違い・すべてから選ぶ。`git diff --ignore-space-at-eol`・`-b`・`-w` と同じ。選んだものは覚えない。

### 表示の設定

- **コミット情報の表示項目**: 簡潔・標準・詳細。
- **高さを自動で決める**: 詳細の下の仕切りを動かすと、これを選び直すまで、どのコミットでもその高さを保つ。
- **コミット情報だけを表示**: macOS では詳細の右上のボタンでも。もう一度押すと戻る。
- **長い行を折り返す**と、AI の項目。

### ファイルを前の内容に戻す

History か Reflog で、コミットの変更ファイルを右クリックし、「この版に戻す…」か「このコミットの前の版に戻す…」を選ぶ。File History のコミットにも「この版に戻す…」がある。

- 作業ツリーのファイルを置き換える（`git restore --source`）。シートで stage もできる。Undo で元のファイルに戻る。
- その版にないファイルは消す。名前を変える前の版に戻すと、名前も元に戻る。
- CLI では `amonhen restore --source <rev> [--staged] <path>…`。

## Blame と File History

Working Copy のファイルか、History の変更ファイルを右クリックして開く。どちらも名前の変更を追い、リポジトリの隣のタブに出る。

- **行やコミットをダブルクリック**すると、History で選ぶ。
- **ツールバー**はリポジトリと同じ。ボタンを押すと、リポジトリのタブに戻ってそこで操作する。
- **同じものを開き直す**と、読み直した新しいタブに入れ替わる。

File History は、新しい方の 100 コミットをすぐに出し、残りは読めたら足す。

- 名前を変えていれば、名前ごとに、その時点の名前の見出しを上に出す。
- merge のコミットは、「マージのコミットを表示」を入れたときだけ出す。一覧の右クリックか、Settings > 表示 > File History にある。
- コミットの右クリックで、「History で見る」（Return）、そのコミットでの Blame、ID（⌘C）やパスのコピー。

タブを動かすには:

- 引き出すと、別のウインドウになる。
- 戻すのは Window > Move Tab to Window ▸。前に出ているタブを、選んだウインドウへ移す。リポジトリのウインドウが先頭に出る。
- ほかのウインドウのタブバーに落としてもよい。タブが 1 つのウインドウでは、View > Show Tab Bar（⇧⌘T）でタブバーを出す。

## プレビュー

Working Copy と History は、次のファイルをプレビューする。差分の上の帯の「差分 / プレビュー」でテキストに戻せ、種類ごとに覚える。外からは何も読まない。

- **Markdown の変わったところ**は、ブロックごとに印を付ける。足したものは緑、変えたものは青、消したものは赤の取り消し線。変えた図は、押すと前後を比べられる。
- **変えた画像**は、大きさを添えて並べるほか、スワイプ・オニオンスキン・違うピクセルでも比べられる。SVG と VectorDrawable も同じ。
- **そのほかのバイナリ**は Quick Look で開く（GTK4 は GNOME のプレビューか既定のアプリ）。

### 画像と SVG

macOS が読める形式は、どれも画像として出す（GTK4 は gdk-pixbuf が読める形式）。ボタン・ピンチ・⌘＋スクロールで拡大縮小する。その横のボタンで、透けた絵の下の市松模様を明るく・暗く切り替える。模様はファイルごとに決まり、白いアイコンのような明るい絵は暗い模様から始まる。

**SVG** は、絵・テキスト・モバイルで見る。モバイルは、Android VectorDrawable・iOS（CoreSVG）・flutter_svg・react-native-svg で崩れる機能を挙げ、元の絵とそれぞれでの見え方を並べる。Android Studio と flutter_svg は本物の変換を移して入れてあり、iOS と React Native は近似。

**Android の VectorDrawable** は、絵かテキストで見る。対象は、いちばん外が `<vector>` か `<animated-vector>` の `.xml`。フォルダは問わない。

- `@color/…` は、同じコミットの、いちばん近い `res` フォルダの `values*/` と `color*/` から引く。暗い外観では、Android と同じく `values-night*/` が先。
- テーマ属性（`?attr/…`）と見つからない色は、文字の色で描き、絵の下にそのことを添える。
- animated-vector は、動く前の絵を出す。絵は同じように `drawable*/` から探す。

### Markdown

Markdown は、整形（プレビュー）かテキストで見る。整形はアプリが自分で組み立て、GitHub に合わせる。

- **GitHub の書き方**: 表・タスクリスト・脚注・囲み・構文の色つきのコード。
- **GitHub が描く HTML**
  - 配置: `align`、マスをまたぐ表、開け閉めできる `<details>`。
  - 画像: 画素か割合で決めた大きさ、外観で選ぶ `<picture>`。
  - 文字: `<kbd>`・`<sub>`・`<sup>`・`<ins>`・`<del>`。
  - コメントは出さない。スタイル・スクリプト・フォームは描かない。
- **画像**: 同じコミットのもの。
- **リンク**: URL（Markdown の文の中だけで、HTML の中は除く）・#123・@user・コミットの ID。
- **目次**（macOS）: 右上の細い帯にマウスを乗せると、見出しが並ぶ。「固定」で出したままにできる。
- **検索**: ⌘F（GTK4 は Ctrl+F）。キーの札と表のマスも探し、絵と閉じた `<details>` の中は探さない。

### 図

**Mermaid** の図は、pele を移したもので描く。34 種類を描き、ZenUML などほかの種類はコードのまま。

- **色**: Settings > テーマ > 図の「色」。既定は、外観に合わせた Mermaid の default か dark。名前つきのテーマ・構文の色・Obsidian 風・mermaid-cli の設定ファイルから読み込んだテーマも選べる。
- 図の中の `%%{init}%%` や、front matter の `theme`・`themeVariables` が先。
- gantt の日付は、OS の時間帯か、図の「時間帯」で選んだもので数える。

**Graphviz の DOT** の図は、` ```dot `・` ```graphviz `・` ```gv ` のフェンスを描く。` ```neato ` のような配置の名前のフェンスは、GitHub と同じくコードのまま。配置はアプリの自前なので、Graphviz の絵とは違う。

- **配置**（`layout` で選ぶ）:
  - dot: 層
  - neato: stress majorization。`pos`/`pin`・`len`・`overlap`・`sep` が効く
  - fdp・sfdp: 力。fdp はクラスタを箱として配置する
  - twopi: 同心円
  - circo: 円
  - osage: クラスタの詰め
  - patchwork: treemap
- **ほかに描けるもの**: HTML の表（グラデーションの塗りも）・`splines=ortho`・`samehead`/`sametail`・ColorBrewer の配色。図が決めない色は、上の「色」に従う。
- **画像**（ノードの `image`・表の `<IMG>`）は、同じコミットの中のものだけを、Markdown のファイルのフォルダからの相対パスで読む。
- **近いもので描き、絵の下にそのことを添えるもの**:
  - 読めない画像と、知らない形・配色・配置
  - `overlap=compress`・`mode=hier` など、一部の配置の属性
  - 手間の上限で配置や線を打ち切った大きな図と、長い線を直線にした図

### 数式

数式の書き方は GitHub と同じで、` ```math ` のフェンス、`$$…$$` のブロック、文中の `$…$` と `` $`…`$ ``。KaTeX を移した RaTeX が、文字の色で描く。`\color` の色はそのまま。

- **数式とみなす決まり**: 開きの `$` は、頭・空白・`(` の後だけ。閉じの `$` の後には、英数字と `_` が続かない。だから `$5 and $6`・`$5/$10`・`a$x$b` は文字のまま。斜体・リンク・脚注の中も数式にしない。
- **Settings > テーマ > 数式**で、式の大きさと、1 つのファイルの式を描く時間の上限（既定は 2 秒）を選ぶ。超えた式は TeX のまま見せる。
- 描けない式は、原文と理由を見せる。

## Range Diff

ブランチを、最後の rebase・コミットの編集・amend の前の版と比べる。`git range-diff` と同じ。ローカルブランチの右クリックか Repository のメニューの「前の版と比べる」で開く。

- `=` 同じ、`!` 変わった（2 つのパッチの差分つき）、`<` 消えた、`>` 足された。
- History で選んだ 2 つのコミットや、Reflog の行とも比べられる。

## パッチ

- **保存**: History でコミットを右クリックし、Save as Patch…。いくつか選べば、ひと続きのパッチになる。
- **当てる**: Repository > Apply Patch…、または .patch・.diff・.mbox・.eml をウインドウにドロップする。何を変えるかと、そのまま当たるかを先に見せる。
  - メールの形のパッチは、コミットになる（`git am`）。
  - diff は、作業ツリーに当てる（`git apply`）。
- **当たらないとき**: `git am` が止まり、ツールバーの下の帯に理由が出る。3-way merge での当て直し・続ける・Skip・Abort を選べる。

どちらも Undo で戻せる。CLI では `amonhen format-patch`・`amonhen am`・`amonhen apply`。

## アーカイブと bundle

**アーカイブ**は、1 つのコミットのファイルを書き出した zip・tar.gz・tar（`git archive`）。何を外すかは `.gitattributes` に従う。

- Commit > Export Archive…、または History のコミットやサイドバーのブランチ・タグの右クリックから。1 つのフォルダだけにもできる。
- CLI では `amonhen archive`。

**bundle** は、git が clone や fetch できる、コミットの入った 1 つのファイル（`git bundle`）。

- **保存**: Repository > Save Repository as Bundle…、またはサイドバーのブランチ・タグの Save as Bundle…。履歴の全体か、受け取る側が持っているコミットより後だけかを選べる。
- **clone**: Clone のシートの URL にファイルを入れるか、「bundle を選ぶ…」。
- **fetch**: Repository > Fetch from Bundle…。bundle のブランチを、リモートのブランチのように、それ用の名前の下に取り込む。
- CLI では `amonhen bundle create`・`amonhen clone`・`amonhen bundle fetch`。

## submodule と subtree

サイドバーは、取り出していない、記録と違うコミットにいる、中に変更がある、のどれかに当たる **submodule** に印を付ける。メニューには次のものがある。

- **Update**: git と同じく、記録したコミットを取り出す。
- **オプションを付けて Update…**: 中の submodule も、または追うブランチの最新のコミットを。
- **URL の編集…** と **追うブランチ…**
- **取り除く…**: `.git/modules` のリポジトリのデータは、消すと選ばなければ残す。
- 別のウインドウで開く。

「submodule を追加…」と Update Submodules… は、Submodules の見出しと Repository のメニューにある。Clone のシートで submodule も取り出せる。CLI では `amonhen submodule` と `amonhen clone --recurse-submodules`。

**subtree** は、別のリポジトリのブランチをフォルダに取り込む。この機械の git に `git subtree` が要る。Repository のメニューの「subtree を追加…」で始める。サイドバーの Subtrees に Pull…・Push…・Split… が出て、前に使ったリポジトリ・ブランチ・squash から始まる。CLI では `amonhen subtree`。

## 大きなリポジトリ

clone のとき、「取得する範囲」を選ぶ。

- **すべて**
- **ファイルの中身は必要なときに取る**: partial clone（`--filter=blob:none`）
- **最近の履歴だけ**: 1・100・1,000・10,000 か、好きな数のコミットの shallow clone

「一部のフォルダだけ取り出す」で、sparse checkout にできる。

後からは、Repository Settings の「取得とフォルダ」で、持っているものを見て変えられる。履歴やファイルの中身をさらに取る、取り出すフォルダを選ぶ、git maintenance を入れる・切る。shallow clone の History の終わりには、古いコミットを取り足す帯が出る。こうしたリポジトリでは、サイドバーの History と Working Copy に印が付く。

partial clone で、差分の中身がまだこの機械にないときは、それを取るボタンの付いた帯が出る。

## プルリクエスト

「プルリクエストを作成…」は、Repository のメニューとローカルブランチの右クリックにある。GitHub の `gh` を使う。

macOS のシートは、コミットを並べ、タイトルと本文をコミットとリポジトリのテンプレートから始め、Markdown をプレビューする。書いたものは下書きとして残る。

## AI

使う AI は Settings > AI で、Apple Intelligence・Claude Code・Codex から選ぶ。選ばなければ、AI のボタンは出ない。Claude Code と Codex は、リポジトリで初めて使う前に確かめる。

- **コミットメッセージ**: Commit の隣の ✨。stage した変更から書き、欄に直接入れる。
- **解説**: hunk・コミット・コンフリクト。コンフリクトは**解消**も頼める。
- **翻訳**: コミットメッセージの件名の終わりの「訳す」か ⌃⌘T。Apple の翻訳なら、AI がなくても使える。
- **質問**（macOS）: 表示 > AI を表示（⌥⌘0）で、メインの横に会話を開く。

プロンプトは、Settings > AI で用途ごとに書き換えられる。

## SSH 先のリポジトリ

リポジトリのページの「SSH 接続を追加…」で接続先とパスを入れるか、`AmonHen ssh://[user@]host[:port]/path/to/repo` を実行する。ホームからのパスは `/~/src/repo`。鍵か ssh-agent で、パスワードなしにつながること。

### SSH 先のエンジン

SSH 先では、`amonhen --stdio` が git の処理だけを行う。次の順で探す。

1. 同じビルドのもの。SSH 先の `PATH` にあるか、前に置かれたもの。
2. この版に要るものがそろった中で、いちばん新しいもの。
3. 同梱のエンジン。`~/.local/share/amonhen/engine/<中身のハッシュ>/` に送り、中身を確かめる。Linux x86_64・aarch64、macOS arm64、Windows x86_64・arm64 がある。

`AMONHEN_PUSH=0` で送らなくなり、`AMONHEN_REMOTE_ENGINE` でエンジンの場所を指定できる。

### Settings > SSH ホスト

「場所」にある SSH 先と、＋ で加えたものが並ぶ。「場所」の SSH 先の「設定…」と、リポジトリの Settings の一覧の下の git の行からも開ける。SSH 先ごとに、次のものを決める。

- **接続**: 状態と「接続を確認」。
- **エンジン**: 使っているもの、どれを動かすか、合うものがなければ送るか。
- **署名**: この Mac の鍵で検証するか、SSH 先の鍵でか。
- **探すフォルダ**: 「場所」と同じ一覧。
- **Settings > Git のページ**: その SSH 先のすべてのリポジトリに効く。SSH 先の `--global` を読み書きする。
- **プログラム**: [そこで動かす git](#使う-git)。
- **環境変数**: エンジンの環境。SSH 先のログインシェルの環境で起動することもできる。

「この Mac」の「設定…」は、Settings > Git を開く。

### Windows の SSH 先

Windows とその OpenSSH サーバーにもつながる。既定のシェルは、cmd.exe・PowerShell・pwsh のどれでもよい。

- ドライブの上のパスは `ssh://host/C:/src/repo`、ホームからなら `/~/src/repo`。
- エンジンは scp で `%LOCALAPPDATA%\amonhen\engine\<中身のハッシュ>\` に送り、既定のシェルが起動する。
- SSH 先のことは、Windows 10・11 にいつもある Windows PowerShell で読む。
- 環境変数のページのログインシェルのスイッチは、当てはまらない。

## iPhone と iPad

File > 「iPhone・iPad とペアリング…」で QR コードを出すと、iPhone・iPad の Amon Hen から、この Mac のリポジトリを SSH で開けるようになる。リモートログインを入れておく。`~/.ssh/authorized_keys` に足す行が出るので、自分で足す。

端末が開けるのは、許可したリポジトリだけ。Settings > Git > ローカル > iPhone・iPad か、`amonhen devices` で許可する。端末でできることは [ios.md](ios.md) を参照。

## 使う git

Amon Hen は、Settings > Git > プログラムで選んだ git を動かす。選んだものは機械ごとの設定で、その機械の `~/.config/amonhen/settings.json` に置く。

```json
{"git": "/opt/homebrew/bin/git"}
```

フォルダは、`$XDG_CONFIG_HOME` があれば `$XDG_CONFIG_HOME/amonhen/`、Windows では `%APPDATA%\amonhen\`。

- **従うもの**: その機械のアプリ・CLI・共有の daemon・VSCode 拡張。
- **SSH 先では**、SSH 先のファイルに従う。Settings > SSH ホストの、その SSH 先のプログラムのページが書く。
- **選んでいなければ**、PATH で最初に見つかる `git`。VSCode 拡張は、その前に VSCode の `git.path` を見る。
- **環境変数 `AMONHEN_GIT`** は、そのプロセスだけ、ファイルより優先する。
- **選んだ git がなければ**、操作はそう書いたエラーで止まる。別の git で代わりに動かすことはない。

## リポジトリが設定するプログラム

リポジトリのフックと、それ自身の `.git/config` は、git にプログラムを動かさせることができる。clone では付いてこないが、アーカイブを展開したときのように、丸ごと受け取ったリポジトリには付いてくる。macOS のアプリと CLI は、許可するまで止めておく。

- その間も、リポジトリを見ることはできる。コミットなどの書き込みとネットワークの操作は、アプリでは先に確かめ、CLI ではエラーで止まる。
- **アプリ**: ツールバーの下の帯の「確認…」で、プログラムの一覧を見て許可する。取り消すのは、リポジトリの設定の「Hooks · LFS」のスイッチ。
- **CLI**: `amonhen programs` で一覧、`amonhen programs allow` で許可、`amonhen programs revoke` で取り消し。フックのあるリポジトリでコミットするスクリプトには、一度 `allow` が要る。
- 止めている間は、フィルターを使うファイルが、変えていなくても変更に見えることがある。

## 共有の daemon

共有の daemon を使うと、アプリ・CLI・VSCode 拡張が、History・検索の索引・SSH のつながりを共有する。リポジトリを daemon 越しに開くには:

- **すべて**: Settings > パフォーマンスの「リポジトリを共有の daemon 越しに開く（SSH 先も）」。
- **1 つだけ**: リポジトリのページの右クリックの「共有の daemon 越しに開く」。
- **場所で指定**: `daemon:/path` か `daemon:ssh://host/path`。

様子は、Window > Activity の Daemon のタブか `amonhen daemon status` で見る。

## CLI

`amonhen --help` に全部の命令がある。主なもの:

```sh
amonhen .                      # アプリで開く
amonhen log -n 20 fix          # グラフ付きの履歴（検索の構文も使える。--json は mailmap で変えた行に recordedAuthor を足す）
amonhen status / diff / show   # Working Copy とコミットの中身（--json で FE が読む形）
amonhen stage --rows 3,5-9 f   # 差分の行ごとに stage（amonhen diff --combined --rows で番号を見る）
amonhen diff -w HEAD           # git diff と同じく空白を無視（-w・-b・--ignore-space-at-eol。diff と show）
amonhen undo [--list]          # 操作を戻す（アプリ・VSCode 拡張と記録を共有）
amonhen range-diff --previous  # ブランチを、最後の rebase・amend の前の版と比べる（git range-diff）
amonhen log -C ssh://host/path # SSH 先（共有の daemon が SSH のつながりを持ち続ける）
                               # SSH 先にエンジンを送る前に聞く（--send-engine なら聞かずに送る）
amonhen daemon status          # 共有の daemon の様子
```

## 端末（TUI）

`amonhen tui [<path> | ssh://host/path | daemon:<path>]` は、端末の中でリポジトリを見せる。SSH のセッションや、エディタの横の端末のためのもの。まだ最初の段階で、作ったものと作っていないものは [tui.md](tui.md) にある。

`?` でフォーカスのある枠のキーの一覧、`:` で名前から選べる命令の一覧が出る。

**枠**

- `1` Changes、`2` History、`3` Reflog。コミットの詳細かファイルの差分は、その横に出るか、Enter で開く。
- `0` でサイドバー。100 桁からは、いつも出ている。
- Tab で枠を順に回り、Esc で戻り、`q` で終わる。

**History**

- `j` `k` などで動く。`/` で[同じ書き方](#history-の検索)の検索、`n` `N` で次と前の合った行へ。
- 選んでいるコミットを、`c` でチェックアウト、`y` で cherry-pick、`v` で revert、`R` でそこへ reset。
- 書き換えるなら、`e` でメッセージ、`F` で親にまとめ、`X` で消す。
- `|` で分ける。変更を作業ツリーに戻すので、分けてコミットしてから Continue。

**Working Copy**

- Space でファイルを stage / unstage。差分では行（hunk の見出しではその hunk）。`v` で行の範囲を選び始める。`d` は確かめてから捨てる。
- `c` でメッセージを書く（そこで `Ctrl-e` を押すと git のエディタ）。`Ctrl-s` でコミット、`Ctrl-p` でコミットしてから push、`a` で amend。
- `B` でそのファイルの Blame、`L` で File History。
- コンフリクトのあるファイルは、`o` `t` で Current か Incoming の側を取る。その差分では、`o` `t` `b` で 1 つずつ解決する。

**サイドバー**

- ref の上: Enter でそのコミットを選ぶ、`c` でチェックアウト、`m` で merge、`r` でその上に rebase、`n` でブランチの名前を変える、`D` でブランチかタグを消す。
- stash の上: `a` で戻す、`o` で pop、`x` で消す。

**どこからでも**

- `f` fetch、`p` pull、`P` push、`b` 新しいブランチ、`s` stash、`S` pop、`u` undo。
- `T` で、選んでいるコミットか ref にタグを作る。
- merge や rebase が止まっている間は、`C` で続ける、`K` で飛ばす、`A` でやめる。
- `Ctrl-z` で一時停止。

**マウスとパスワード**

- TUI はマウスを取り込む。`M` で切り替え、切れば端末で文字を選べる。始めから取り込まないなら、その機械の `settings.json` に `{"tui": {"mouse": false}}` と書く。
- git や ssh が尋ねるパスワードとパスフレーズは、一番下の行で聞く（Unix）。
