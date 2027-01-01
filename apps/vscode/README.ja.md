# Amon Hen

[Web サイト](https://fukusaka.github.io/amonhen/ja/) · [English](https://github.com/fukusaka/amonhen/blob/main/apps/vscode/README.md)

VSCode 上で快適に Git を操作するための自分用の拡張。Marketplace には公開していない。このリポジトリの GitHub Releases から [入れる](#インストール更新)。

- **変更履歴**: [CHANGELOG.md](https://github.com/fukusaka/amonhen/blob/main/CHANGELOG.md) の「VSCode extension」の節
- **手を入れるとき**: [開発](https://github.com/fukusaka/amonhen/blob/main/docs/ja/development.md#vscode-拡張) と [設計](https://github.com/fukusaka/amonhen/blob/main/docs/ja/vscode.md)

> [!WARNING]
> 開発の途中。機能・ファイルの形・コマンドは、予告なく変わることがある。無保証で、そのままの形で提供する（リポジトリのルートのライセンスを参照）。大事なリポジトリは、バックアップを取っておくこと。

## 機能

アクティビティバーの Amon Hen アイコンを押すと、サイドバーにナビが、エディタ領域にメインビューが開く。コマンドパレットの「Amon Hen: Open Amon Hen」でも、メインビューを開ける。ナビで選んだものを、メインビューに出す。

**(E)** は、[エンジン](#エンジンと設定) が要るもの。エンジンは同梱していて、既定で使う。気にするのは、その機械に合うエンジンがないときと、エンジンを切ったときだけ。

### ナビ（サイドバー）

| 項目 | 内容 |
| --- | --- |
| Working Copy | 変更の数。worktree が 2 つ以上あれば、その下に並べる (E) |
| History | 現在のブランチ |
| Conflicts | コンフリクトがある間だけ、数を添えて出す。選ぶと最初のファイルをマージエディタで開く |
| merge / rebase の途中 | 「Rebase in progress (2/5)」のような行に、Continue・Skip・Abort。マーカーの残っていないコンフリクトがあれば、その数と、まとめて解決済みにするボタンを出す |
| Branches | `feature/x` はフォルダにまとめる。現在のブランチに ✓、upstream との差（↑↓）、upstream が消えていれば gone |
| Remotes / Tags / Submodules | あるときだけ出す。タグは、開いたときに読む |
| Stashes | stash がある間だけ |
| Subtrees (E) | git に `git subtree` があるとき |
| Range Diff | Range Diff を開いている間だけ |
| Reflog (E) | HEAD が指してきたところ |
| Repository Settings (E) | このリポジトリの git の設定 |

git や ssh がユーザー名・パスワード・パスフレーズを尋ねたら、VSCode の入力欄で尋ねる。パスワードとパスフレーズは伏せる。キャンセルすると、操作は失敗する。

#### タイトルのボタン

- **Fetch…** は、どのリモートか、すべてかを尋ね、どれを prune するかを添える。**Pull…** は現在のブランチに upstream を取り込む。
- **Push…** は upstream へ送る。現在のブランチに upstream が無ければ、ボタンは **Publish Branch…** になる。リモートとそこでの名前を選んで送り、upstream にする。
- **Undo…** は、何を戻すかを見せて確かめる。
- **Select Repository** は、いくつも開いているときに、リポジトリを切り替える。
- **Filter Branches, Remotes and Tags…** は、入れた言葉をどれも名前に含むものだけを出す。**Clear Filter** で戻る。

`⋯` の中:

- Switch Branch…・New Branch…・Stash Changes…・Force Push…
- Open Amon Hen・Refresh・Show Daemon
- **Undo History…**: Undo できる操作を新しい順に並べる。選ぶと、それとその後のものを戻す。
- **Rebuild History** (E)
- **Verify Signatures Again**: VSCode の外で、鍵を足したり信用度を変えたりした後に使う。
- **Save Repository as Bundle…** と **Fetch from Bundle…** (E)、**Clone from Bundle…**

#### ブランチ・リモートブランチ・タグ

選ぶと、メインビューにその履歴が出る。右クリックは、アプリと同じ項目を同じ並びで出す。

- **Copy Branch Name** か **Copy Tag Name**。リモートブランチは、リモートの名前を付けたまま。
- **Checkout…**。リモートブランチは Checkout as Local Branch… で、追跡するローカルブランチを作って切り替える。タグは detached で checkout する。
- **Merge into Current Branch…**: git の設定のとおり・fast-forward だけ・いつも merge コミット・1 つのコミットにまとめる、から選ぶ。
- **Rebase Current Branch onto This…** と **Reset Current Branch to This…**（E。soft・mixed・hard）。
- **Rewrite This Branch**（checkout していないローカルブランチ）: Merge Current Branch into This… と Rebase This onto Current Branch…。ドラッグと同じ。
- **Pull…**（upstream より後ろにあるとき）。checkout していないブランチは、fetch して、checkout せずに進める。両方に新しいコミットがあれば、checkout して Pull するかを聞く。
- **Push…**（先にあるとき）、**Publish…**（upstream がなく、リモートがあるとき）、**Set Upstream…**（先頭の None で upstream を外す）。
- **New**: New Branch…・New Tag…（タグにはない）・New Worktree… (E)。**Export** (E): Export Archive…・Save as Bundle…。
- **Compare with Previous Version**・お気に入り (E)・**Archive** (E)・**Rename…**（ローカルブランチ）。
- **Delete…**。リモートブランチは、代わりに **Delete from Remote…**。そのリモートから fetch する人みんなから消え、戻せない。見せたときのコミットのままのときだけ消す。

ローカルブランチとタグの作成と削除は、Undo で戻せる。

**いくつも選ぶとき。** ⇧・⌘ を押してクリックする。

- **ブランチ・タグ**: 名前をコピーする、今のブランチに 1 つのコミットで merge する、まとめて消す（タグは E）。ブランチは、お気に入り・アーカイブにもできる (E)。
- **upstream より先にだけあるブランチ**: Push Branches… でまとめて送る。確認は 1 度で、それぞれを並べる。

**コマンドパレットから。**

- **Merge Branches…** は、いくつものブランチ・タグを、`git merge a b c` と同じく 1 つのコミットで今のブランチに merge する。先にそれぞれのコンフリクトの見込みを出し、git が 1 つのコミットにまとめられないときは、1 つずつを勧める。Undo 1 回で戻せる。
- **New Orphan Branch…**（E。Branches の見出しにもある）は、履歴のないブランチに切り替える。Start Empty は `git switch --orphan`。Keep the Files は `git checkout --orphan` と同じく、今のファイルを最初のコミットのために stage して残す。

#### ブランチの並び (E)

アプリと同じ順に並べる。

1. お気に入り（★）。Move Up・Move Down in Favorites で決めた順
2. 今のブランチ（積み重ねの土台のブランチごと）と、既定のブランチ
3. ほかのブランチを新しい順に。`/` のある名前はフォルダに入る
4. 畳んだ Inactive（90 日コミットがない）と Archived

- **ほかのブランチの上に積んだブランチ**は、その下に入れ子で出る。
- **`merged`** は、既定のブランチに取り込んだブランチと、GitHub のプルリクエストで先端をマージしたブランチに付く（squash・rebase でも。`gh` で読む）。番号はツールチップに出る。消すときの確認は 1 回で、Undo で戻る。
- **お気に入りと Archived** は git の設定に書き、アプリと共有する。

**Clean Up Branches…**（E。コマンドパレット、Branches の見出しの右クリック）で、まとめて消せる。

- 理由ごとの見出しの下に並べる。既定のブランチに取り込んだもの、プルリクエストでマージしたもの（`gh` があれば）、upstream が消えたもの。
- チェックしたままのものを消す。upstream が消えたものは、最初はチェックしない。
- Undo 1 回で、設定ごと全部戻る。

#### タグ

Copy Tag Name と New Tag… のほかは、エンジンが要る。

- **リモートでの様子**（最後の Fetch の時点）: どのリモートにもない「not on any remote」、同じ名前の別のタグがある「different on」。
- **署名**はアイコンで示し、説明はツールチップに出す。
- **`release/1.0` のような名前**は、フォルダに入る。
- **右クリック**: Push Tag（まだないリモートへ。先に尋ねる）・Replace on Remote…・Delete…（Undo で戻せる）・Delete from Remote…。いくつも選んだタグでも、同じことができる。
- **Tags の見出し**に New Tag… がある。

#### リモート

Remotes には、ブランチのあるリモートが並ぶ。すべてのリモートは Repository Settings にある。

- **リモートの右クリック**: Copy URL・Fetch。(E) Rename…・Edit URL…・Edit Push URL…・Check Connection・Prune…（先に尋ねる）・Remove…。
- **見出し**: Fetch All と、Add Remote…（E。`+` でも）。

#### Worktree (E)

2 つ以上あると、Working Copy の下に、変更の数と並ぶ。書き込む先（拡張が働くリポジトリ）は鉛筆、メインは家のアイコン。変更のないものは No changes にまとまる。選ぶと、それを書き込む先にする。

- **worktree の右クリック**:
  - Copy Path・Switch to This Worktree・Open in New Window・Reveal in File Manager・Open in Terminal
  - Remove Worktree…。先に尋ね、変更が消えるならそう言う
  - Lock…（理由は任意。git が prune・remove・move しなくなる）と Unlock
  - Move…（`git worktree move`）。書き込む先のものは除く
  - Locate Moved Folder…（`git worktree repair`、git 2.29 から）。フォルダがなくなったとき
- **New Worktree…** は、ブランチと、メインの隣のフォルダを作り、書き込む先にする。Working Copy・ブランチ・タグ・History のコミットにある。どこにも checkout していないローカルブランチからなら、そのブランチを checkout する。
- **ほかの worktree が checkout しているブランチ**には、上流との差やほかの印の後ろに ⌂ か ⑂ が付く。worktree の名前はツールチップに出る。Checkout の代わりに Open Worktree があり、ブランチを落とすと、その worktree を開くかを聞く。
- **Working Copy の右クリック**: Copy Path・Reveal in File Manager・Open in Terminal・Stash Changes…・New Worktree…。フォルダの消えた worktree があれば Prune Worktrees。

#### Stash

- **見出しの `+`** で、作業中の変更を stash する。追跡していないファイルを含めるかを選べる。
  - (E) stage した変更だけ（git 2.35 から）にするか、stage した変更を作業ツリーに残す（`--keep-index`）か
  - (E) Working Copy のファイルの Stash… で、そのファイルだけ
- **stash を選ぶ**と、メインビューに Apply・Pop・Drop・Branch… と一緒に開く。右クリックの Open Changes なら、複数ファイル diff で開く。
- **Apply と Pop** は、stage していた状態も戻す。**Drop** は Undo で戻せる。
- **Branch…** (E) は、stash の土台にブランチを作って当てる。見出しの **Pop Latest Stash…** は、確かめてから最新の stash を pop する。
- **行** (E) に、追跡していないファイルを含むかを出す。ツールチップには、作ったときのブランチと、土台から HEAD がどれだけ動いたかが出る。

#### Submodule

- **右クリック**: Copy Path・Copy URL・Update（初期化して、記録されているコミットに合わせる）・別のウインドウで開く。
  - (E) Update with Options…（中の submodule も、または追うブランチの最新）・Edit URL…・Branch to Follow…・Remove…
- **行** (E) に、アプリと同じ印（取り出していない・違うコミット・中の変更・コンフリクト）と、URL・追うブランチが出る。
- **見出し**に、(E) Update All Submodules・Update Submodules with Options…・Sync Submodule URLs・Add Submodule… がある。
- **Run in Each Submodule…** (E)（見出し）は、それぞれのフォルダでシェルの命令を動かす。中の submodule でも選べる。出力は、出力パネルの Amon Hen Submodules に出る。
- **Move Repository Data into .git/modules**（E。`git submodule absorbgitdirs`）は、自分のフォルダにデータを持つ submodule のためのもの。手で clone してから足すと、そうなる。

#### Subtree (E)

`git subtree` で取り込んだフォルダを並べる。`git subtree` のある git が要る。

- **Add Subtree…** で、リポジトリのブランチをフォルダに取り込む。
- **右クリック**: Copy Path・Copy URL と、次のもの。
  - Pull…: ブランチをフォルダに merge する
  - Push…: フォルダのコミットをブランチに送る
  - Split…: フォルダの履歴だけのブランチを作る
- 相手・ブランチ・squash は、前に使ったものから始まる。

#### Range Diff

ひと続きのコミットの 2 つの版を、`git range-diff` と同じ形で、メインビューのページに出して比べる。

- **Compare with Previous Version**（ローカルブランチ）は、最後の rebase・amend の前の版と比べる。前の版は reflog から取る。
- **パレットの「Amon Hen: Range Diff」**は、今のブランチの前の版との比較から始まる。
- **ページの上の範囲**を直せば、好きな 2 つを比べられる。

#### Reflog (E)

HEAD の reflog を新しい順に並べ、右に選んだ行のコミットを出す。

- **「not on any branch」**は、どのブランチからも辿れなくなったコミットに付く。reset・rebase・amend で外れたもの。
- **取り戻す**には、一覧の上の New Branch…・Checkout と、右クリックの New Tag・Reset Current Branch to Here…・Show in History・Copy Commit ID・Copy Name を使う。

#### Repository Settings (E)

このリポジトリの git の設定が、アプリと同じページで出る。行には、効いている値・設定元と、このリポジトリが上書きしている間の ↩︎ がある。ⓘ には、キー・ファイル・上書きしなければ効く値がある。git の行に、リポジトリを動かす git と、形（shallow・partial・sparse・maintenance）が出る。

- **Author and Signing**: 名前・メール・署名（OpenPGP・SSH・X.509。見つかった鍵から選ぶ）・mailmap。
- **Commits**: メッセージのテンプレート。なし・このリポジトリ専用（その場で書く）・ファイル（中身の初めの行を出す）。
- **Operations**: 新しいブランチに git が付ける上流（`branch.autoSetupMerge`）・Pull の取り込み方・`fetch.prune`・`rebase.autoStash`・`rebase.updateRefs`（git 2.38）・コンフリクトの書き方・rerere。
- **Branches**: ほかのブランチを測る、既定のブランチ。
- **Working Copy**: 改行・実行ビット・`.git/info/exclude`。
- **Fetching and Folders**:
  - shallow clone の取り足し、partial clone の全取得
  - 一部のフォルダだけを取り出す（HEAD の木から選ぶ。sparse checkout、git 2.25）・すべてに戻す
  - git maintenance の切り替え（git 2.31）
- **Remotes**: リモートの一覧（URL と指す先）。変更・prune・名前の変更・削除・追加・つながるかの確かめと、fetch と別の push の URL。
- **Hooks and LFS**: フックの一覧と、いつ動くか・有効か。エディタで開くか、雛形から作る。Git LFS のパターンとファイルの数。
- **Keys and Values**: git の設定の表。このリポジトリでのキーを変更・削除・追加できる。
  - 出すのは、ページ群が尋ねるキー・このリポジトリで決めているキー・git が読むキーすべて、のどれか。検索もできる。
  - section・subsection ごとにまとめ、どの列でも並べ替えられる。効いている値には設定元が付き、いくつも値を持つキーはすべての値を出す。

#### Show Daemon

アプリの Activity の Daemon と同じく、共有の daemon の様子を出す。動いているかと Start・Stop、daemon が開いているリポジトリ、この窓とのつながり。それぞれの送受信量も出る。

#### File History と Blame (E)

どちらも、エクスプローラー・エディタのタブ・メインビューのファイルの右クリックにある。コマンドパレットからは、今のエディタのファイルを開く。

- **File History** は、ファイルを変えたコミットを並べ、選んだコミットでのそのファイルの差分を横に出す。
  - 名前の変更も追い、前の名前ごとに見出しを挟む。Merge Commits で、マージも出す。
  - ダブルクリックか Enter で、そのコミットを History で選ぶ。右クリックに Show in History・Copy Commit ID・Copy Path。
- **Blame** は、各行を最後に変えたコミットを出す。同じコミットの行をまとめ、ID・作者・日時・件名を付ける。まだコミットしていない行は、そう出す。
  - コミットのファイル（History の詳細・File History）からなら、そのコミットの内容を出す。ほかは作業ツリーの内容で、書き換えると読み直す。
  - 行をダブルクリックすると、そのコミットを History で選ぶ。

#### Delete Ignored Files… (E)

コマンドパレットと、Working Copy の右クリックにある。`git clean -X` が消すもの（フォルダは 1 つと数える）を一覧し、選んだままのものを、確かめてから消す。Undo では戻せない。

### ドラッグ＆ドロップ

ナビのブランチ・リモートブランチ・タグを、ナビのほかの項目にドロップすると、操作の候補が出る。どの操作も、ドロップ先を書き換える。

| ドラッグするもの | ドロップ先 | 選べる操作 |
| --- | --- | --- |
| ブランチ・リモートブランチ・タグ | ローカルブランチ | Merge（ドラッグしたものをドロップ先に merge）、Rebase（ドロップ先をドラッグしたものの上に rebase） |
| ローカルブランチ | リモート、リモートブランチ | Push、Force Push（`--force-with-lease`） |

- **ドロップ先が checkout されていないとき**、fast-forward で済み、選んだ merge の仕方もそれを許すなら、checkout せずにブランチだけ進める。そうでなければ、checkout してから実行する。
- **push** は、先に尋ねる。リモートの見出しに落とした Push は、push 先を upstream にする。リモートブランチに落としたときと Force Push では、upstream を変えない。

### Working Copy

左の列いっぱいに変わったファイル、右の上にコミット欄、その下に選んだファイルの差分が出る。

- **Summary の横の ▾** で、コミット欄を Summary の行だけ（文字数と Commit も）に畳める。
- **欄と差分の境目**は、ドラッグで動かせる。ダブルクリックで中身に合わせ直す。どちらも覚えておく。
- **差分**は hunk ごとに並び、変わった部分は単語単位で強調する。

#### ファイルの一覧

- **チェックの付いた 1 つの一覧** (E) が、初めの形。チェックは、次のコミットに入れるかを示す。☑ すべて、▣ 一部の行、☐ 入れない。押すと、ファイルごと入れる・外す。
  - 上に、すべてのチェックと「入れる数 / 変わった数」がある。Tree ではフォルダにもチェックがある。
- **⊟** (E) で、`git status` のような Staged と Unstaged の節に分ける。これは覚える。一部だけ stage したファイルは両方にあり、それぞれの側の行数を出す。チェックは、ファイル・フォルダを stage・unstage する。
- **エンジンがなければ**、いつも Conflicts・Staged・Unstaged の節に分かれる。
- **一覧の上**で、パスでファイルを絞り込み、List（パス。最初はこれ）・Tree（フォルダ）・File Name（ファイル名を先に、フォルダは薄く）を切り替える。
- **チェックは、押した行だけに効く**。フォルダならその中身。いくつも選んでいても同じ。
- **行の右クリック**に、その行の Stage か Unstage（チェックと同じ方）と Discard… がある。選んだ中の行なら、Stash… は選んだものすべてに効く。

| 一覧でのキー | すること |
| --- | --- |
| ↑ ↓ | 選ぶ |
| Space・Enter | 選んだファイルすべてを stage・unstage する |
| ⌫ | 差分に出しているファイルの変更を捨てる |

#### Unstaged・Staged・All (E)

差分の上の帯で、見る側を選ぶ。

| 側 | 比べるもの |
| --- | --- |
| Unstaged | index → 作業ツリー |
| Staged | HEAD → index |
| All | HEAD → 作業ツリー |

- **見る側は Working Copy で 1 つ**で、初めは Unstaged。ほかのファイルを選んでも変わらない。節の行を選ぶと、その節の側になる。
- **All** では、変わった行の左に帯がある。stage した行は塗り、していない行は枠だけ。帯を押すと、その行を stage・unstage する。
- **選んだ側に変更がないファイル**は、そう言う。All も、2 つを 1 つの差分にできないときと、空白を無視している間は、そう言って Unstaged と Staged へ案内する。
- **エンジンがなければ**、節のファイルは、その節の側を出す。

#### たたんだ行 (E)

変更のない行は、関数名と「⋯ 56 unchanged lines」のある、破線の行にたたむ。

- **マウスを乗せる**と、↓ 20 lines・↑ 20 lines・All・Collapse が出る。右クリックなら、いつもある。
- **札を押す**と、すべて開く。ボタンが入りきらなければ、そのメニューが開く。
- **どこを開いたか**は、ファイルと側ごとに、拡張が動いている間覚える。
- **帯の ⇳** で、ファイル全体を見せる。

#### 行・hunk の stage

- **たたんだ行** (E) に、Stage Hunk・Discard Hunk（Staged では Unstage Hunk）がある。hunk の行を選ぶと、Stage Lines・Discard Lines になる。
- **行を選ぶ** (E) には、クリック・ドラッグ・Shift+クリック（範囲）・⌘ / Ctrl+クリック（足す）。J・K で次・前の変更のかたまりを選び、Space で選んだ行を stage する。
- **行の右クリック** (E) に、選んだ行・その hunk・その行がある。
- **`amonhen.diff.lineStaging` を `bar` にする** (E) と、変更のかたまりの左の帯でかたまりを、行番号でその行を、行番号のドラッグで範囲を stage する。帯に Stage Lines が出る。
- **エンジンがなければ**、行をクリックで選び（Shift+クリックで範囲）、Stage N Lines で、その行だけを stage する。Staged の側では unstage になる。
- **ファイルごと**なら Stage File、一覧に Stage All がある。

#### いくつものファイルを一度に (E)

ファイルをいくつか選ぶ（⌘ / Ctrl+クリック、Shift+クリック）と、選んだ側の差分を並べる。

- **並べる数**は `amonhen.diff.filesToOpenTogether`（既定 20）まで。超えたら、帯に「N files (showing the first M)」と出る。その側に変更のないファイルは除く。
- **ファイルの見出し**は、差分を送る間も上に貼り付き、押すと畳む。⋯ と右クリックに、Stage（stage 済みだけなら Unstage）・Discard… がある。
- **行**は、並べた差分全体で選べる。Stage Lines・Discard Lines は、それをファイルごとに当てる。J・K は、次のファイルへ進む。
- **status が変わっても**、同じ側で並べたまま。

#### すべてのファイル (E)

一覧の上の Changes / All Files で、無視したものを除く、作業ツリーのすべてのファイルに替えられる。毎回 Changes から始まる。

- **一覧**の見せ方は List・Tree・File Name で、変更を含むフォルダは初めから開く。変えたファイルには一覧と同じ印（コンフリクトは ⚠）、変更を含むフォルダには ● が付く。消したファイルと、名前を変える前の名前は、赤の取り消し線。
- **変えたファイル**は、ファイル全体の差分で出し、行も stage できる。見る側も同じように選べる。初めは All で、Changes の側とは別に持つ。
- **変えていないファイル**は、構文の色つきの中身か、1 枚の絵で出す。**コンフリクトのファイル**は、一覧と同じく解決する。
- **Changes に戻る**と、そこで選んでいたファイルの差分に戻る。

#### プレビューと画像 (E)

- **Markdown・SVG・Android の VectorDrawable** を、ここと、コミット・stash・Reflog・Range Diff の差分でプレビューする。ファイルの上の Diff / Preview でテキストに替えられ、種類ごとに覚える。
  - 変えた Markdown は整形して、足した・変えた・消したブロックに印を付ける。
  - 変えた SVG・VectorDrawable・図は、前後を比べる。
- **変えた画像**は、見ている側の両端を、2-Up・Swipe・Onion Skin・Difference で比べ、拡大縮小もできる。SVG は、Show as Text でテキストの差分にできる。コミットの画像は、エンジンがなくても比べられる。

#### 変更を捨てる

一覧の ↺・Discard File・Discard Hunk・Discard N Lines で、stage していない変更を破棄する。追跡していないファイルは消す（Delete File…）。

- **ファイルごと**のときは確かめてから、行・hunk はすぐに破棄する。
- **破棄した内容**は、Undo で戻せる。

#### コミット

- **Summary と Description** は、どちらかだけでもよい。
- **Amend** にすると、直前のコミットのメッセージが入る。
- **Recent…** で、最近のコミットのメッセージを入れる。Summary では ⌥↑・⌥↓ でも。
- **Insert…** で、Conventional Commits の種類・Co-authored-by・Signed-off-by を入れる。
- **`⌘Enter` / `Ctrl+Enter`** でコミットする。
- **Commit の隣の ▾** に、Commit and Push（`⌘⇧Enter`）・Fixup Commit For…・Squash Commit For… がある。

#### コンフリクトしたファイル

- **Open in Merge Editor** は、標準の 3-way マージエディタを開く。**Take Current File**・**Take Incoming File** は、片側で削除されたファイルにも使える。
- **Mark as Resolved** は、エディタ（マージエディタの Result も）に保存していない変更があれば、先に保存する。マーカーが残っていれば確認する。
- **マーカーの残っていないファイル**は、✓ と「no markers」か「rerere」を出す。git の rerere が前の解決を当てたか、ほかのエディタで直したもの。
  - Mark as Resolved を先に勧め、Conflicts の見出しから、まとめて解決済みにできる。
- **片側を取るとき**、そうした解決を置き換えるか、エディタに保存していない変更があれば、先に確認する。
- **Forget Resolution**（E。rerere が解決したファイルの右クリック）は、コンフリクトのマーカーに戻す。Undo でファイルは戻る。Repository Settings > Operations の Forget All… で、覚えた解決をすべて忘れる。

### History

左にコミットの一覧とグラフ、右に選んだコミットの詳細が出る。境目はドラッグで動かせて、幅は覚えておく。上部で Current Branch・All Branches・ナビで選んだ ref を切り替える。

**一覧**

- **選ぶ**には、クリックか、↑ ↓ と PageUp / PageDown。履歴は 200 件ずつ、スクロールに合わせて読み込む。
- **署名したコミット** (E) に印が付き、詳細に、署名の説明・署名した人・鍵が出る。
  - 緑は Verified。黄は、鍵の信用度が決まっていないか、署名者がコミッターと違うとき。赤は、不正な署名か失効した鍵。
- **HEAD のボタン** (E) と、コミットのメニューの Go to Parent・Go to Child で、そのコミットに移る。

**詳細**

- **出すもの**: メッセージ全体・ブランチやタグ・作者と日時・コミット ID・親コミット（クリックで移る）・子のコミット (E)・変更ファイルと、ファイルごとの差分。merge コミットは、最初の親との差分。
- **先頭のファイルから開く**。数は `amonhen.diff.filesToOpenTogether`（既定 20）で、生成物と変更の多いファイルは畳んだまま。残りは見出しだけ。差分は、画面に入ったものから読み込む。
- **標準の diff エディタ**でも、各ファイルの Open、Open All、一覧のダブルクリック・Enter で開ける。
- **ファイルの右クリック** (E) に、Restore This Version… と Restore Version Before This Commit… がある。
  - 作業ツリーのファイルをその版にし、その版になければ消す。Restore and Stage なら index にも入れる。作業ツリーのファイルは Undo で戻る。

#### 検索 (E)

検索の欄で、アプリと同じ書き方で探せる。一致には色が付く。

- **語**。AND・OR・括弧でつなげる
- **項目**: `author:`・`committer:`・`subject:`・`message:`・`commit:`・`path:`・`contents:`・`after:`・`before:`
- **一致の間を移る**: Enter・Shift+Enter、∧ ∨、一覧では F3。**Matching Only** で、一致したコミットだけを出す。
- **`contents:` の検索**は、分かった一致と進み具合を途中から出す。partial clone では、先に取る中身の数を出して確かめる。多すぎれば、`path:`・`after:`・`before:` で絞るよう頼む。

#### コミットをいくつも選ぶ (E)

⌘-クリック（Windows・Linux は Ctrl-クリック）、⇧-クリック、⇧+矢印。

- **続いたコミット**は、1 つにまとめた差分。**離れた 2 つ**は A..B で、逆向きと merge-base からも選べる。**それより多ければ**、コミットごとの変更をファイルごとに出す。
- **右クリック**: Cherry-pick・Revert・Combine（続いたものだけ）・今のブランチへの Merge・パッチの保存・2 つの版としての比較・ID のコピー。

#### Shallow clone と partial clone (E)

- **shallow clone** には Shallow の札が付き、履歴が止まるコミットに ⋯ の印が付く。最後の帯に、Fetch All と Fetch More…（100・1,000・10,000 コミット、ほかの数、日付まで）がある。
- **partial clone** には Partial の札が付く。押すと、確かめてから、取らずにおいた中身をすべて取る（git 2.36 から）。
- **partial clone では**、差分とすべてのファイルは、手元にない中身を勝手に取りに行かない。まだないファイルの数を帯に出し、Fetch Contents でそれだけを取る。
- **コマンドパレット**にも、同じものがある。

#### コミットの編集

HEAD から first-parent で辿れるコミットを、右クリックで編集する。どれも非対話の rebase で行い、Undo で戻せる。作業中の変更は、自動で退避して戻す。

**エンジンがあるとき**、Interactive Rebase from Here… で History の編集モードを開く。

- **コミットごとに**、Keep・Edit Message・Combine with Older・Combine with Older, Keep Its Message・Drop・Stop to Change Files を選ぶ。行をドラッグすると、並べ替えられる。
- **Apply Changes** で、1 回の rebase としてまとめて行う。
- **merge も越え**、merge はそのまま作り直す（git の `--rebase-merges`）。
- **Edit Message…・Squash into Previous…・Fixup into Parent・Edit (Stop Here)・Drop…** は、その変更を付けて編集モードを開く。

**エンジンがなければ**、編集できるのは最初の merge コミットの手前までで、1 つずつ行う。

**編集は、rebase と同じく先に確かめる。** Apply Changes は、メインビューで絵を見せられるときだけ確かめる。 エンジンがあれば、次のことも出す。

- 一緒に動く・残る、積み重ねたブランチ。書き換えるコミットに先頭があるブランチのこと。2 つ目のボタンで、その回だけ動かす・動かさないを選べる
- あとの push に Force Push が要る、push 済みのブランチ
- コンフリクトしそうなコミット

| メニュー | 内容 |
| --- | --- |
| Interactive Rebase from Here… (E) | そのコミットから HEAD までの編集モードを開く |
| Edit Message… | メッセージを書き換える。編集欄は `⌘Enter` / `Ctrl+Enter` で保存、`Esc` で取り消し |
| Squash into Previous… | 親コミットにまとめる。2 つのメッセージをつないだものを編集してから実行する |
| Fixup into Parent | 親コミットにまとめ、親のメッセージを残す |
| Edit (Stop Here) | そのコミットで止める。直してコミット（amend）してから Continue |
| Split… | そのコミットを取り消して変更を Working Copy に戻し、止める。分けてコミットしてから Continue |
| Drop… | 履歴から取り除く |
| Move Up / Move Down | 1 つ新しい側 / 古い側へ動かす。行をドラッグしても並べ替えられる |

#### どのコミットでも

Checkout とコピーのほかは、Undo で戻せる。

- **New Branch**・**New Tag** は、そのコミットから作る。
- **Revert** は、打ち消すコミットを作る。
- **Cherry-pick** は、そのコミットを現在のブランチに当てる。
- **Reset Current Branch to Here…** (E) は、`git reset` と同じに Mixed・Soft・Hard を選ぶ。Hard は、先に作業中の変更を stash に残す。
- **Checkout (Detached)…** と **Copy Commit ID**

### パッチ

- **書き出す**: History のコミットの右クリックの、Save as Patch…（そのコミット）か Save Patches from Here to HEAD…（HEAD までのひと続き）。1 コミット 1 ファイル（`git format-patch`）か、1 つの mbox にする。送り状を付けるかと、版（`-v`）も選ぶ。
- **取り込む**: Apply Patch… は、コマンドパレットと、エクスプローラーの .patch・.diff・.mbox・.eml のファイルにある。パッチが何を変えるかと、そのまま当たるかを見せる。
  - メールの形のパッチはコミットに（`git am`）、diff は作業ツリーに（`git apply`）当てる。どちらも Undo で戻せる。
- **当たらないパッチがあると**、ナビに「Applying patches (1/3)」と、Retry with 3-Way Merge・Continue・Skip・Abort が出る。

### 途中で止まった merge / rebase

コンフリクトや Edit・Split で止まると、ナビに「Rebase in progress (2/5)」のような行が出る。メインビューは Working Copy に切り替わり、最初のコンフリクトのファイルを選んで、マージエディタで開く。

- **Continue**: 解決して stage したら、続ける
- **Skip**: rebase・cherry-pick・パッチで、今のコミットかパッチを飛ばす
- **Abort**: 始める前の状態に戻る

### Undo

ナビの Undo で、直前の操作を戻す。対象は次のもの。

- コミット（amend を含む）と、History でのコミットの編集
- Merge・Rebase・fast-forward・Pull・Cherry-pick・Revert・パッチを当てる操作
- ブランチ・タグの作成と削除、ブランチの名前の変更
- Reset・ファイルを元に戻す操作・Forget Resolution (E)
- 変更の破棄と、stash の削除

戻し方:

- **コミット**: その変更は、stage された状態に戻る。
- **Merge・Rebase**: 作業中の変更は残したまま、ブランチと checkout していたブランチを、操作の前に戻す。
- **操作のあとでブランチが動いていたら**、壊さないように Undo しない。変更の破棄も、そのあとでファイルを書き換えていたら Undo しない。
- **Edit・Split・パッチで止まった操作**は、Continue で終わった時点で Undo の対象になる。
- **記録**は `.git/amonhen/undo.json` に残るので、VSCode を再起動しても戻せる。

### 今の制限

- エンジンがなければ、History で編集できるのは HEAD から最初の merge コミットまでの範囲だけ。
- Push は Undo できない。
- エンジンがなければ、差分にシンタックスハイライトは付かない。
- 外部での変更が反映されるまで約 1 秒かかる（組み込みの Git 拡張の通知を待っているため）。

## エンジンと設定

既定では、History・差分・操作を、Amon Hen のエンジン（アプリ・CLI と同じもの）の共有の daemon で行う。

- **`.vsix` に同梱している**。macOS arm64・Linux x86_64 / aarch64・Windows x86_64 / aarch64 向けで、設定はいらない。
- **初めて使うときに**、`~/.local/share/amonhen`（Windows は `%LOCALAPPDATA%\amonhen`）に置く。
- **分け合う**: アプリ・CLI・拡張で、同じ daemon・History・検索の索引・Undo の記録を使う。
- **Remote-SSH では**、接続先でその OS 向けのエンジンを使う。
- **合うエンジンがないとき**と、`amonhen.daemon.enabled` を切ったときは、拡張の git 実行層で動く。(E) の付いた機能は使えず、アプリ・CLI と分け合うのは Undo の記録だけ。

**動かす git** は、その機械の Amon Hen の設定で選んだもの（`~/.config/amonhen/settings.json`。アプリの設定 > Git > プログラムで選ぶ）。選んでいないときだけ、VSCode の `git.path` を使う。選んだ git がなければ、git を動かすコマンドはエラーで止まる。

| 設定 | 既定 | 内容 |
| --- | --- | --- |
| `amonhen.daemon.enabled` | `true` | エンジンの共有の daemon を使う。切ると git 実行層だけで動く |
| `amonhen.daemon.path` | `""` | 同梱のものの代わりに使うエンジン（`amonhen`）の場所 |
| `amonhen.writeCommitGraph` | `false` | リポジトリを開いたときと fetch・pull の後に commit-graph を書く（`git maintenance` に任せたリポジトリでは書かない） |
| `amonhen.fsmonitor` | `true` | git の fsmonitor で status を速くする（macOS と Windows は `git fsmonitor--daemon`、Linux と BSD はエンジンを通して Watchman を。git 2.26 以降） |
| `amonhen.diagrams.colors` | `"mermaid"` | Markdown の図の配色: 外観に合わせた Mermaid のテーマ・名前つきの Mermaid のテーマ・構文の色・Obsidian 風・読み込んだ Mermaid のテーマ（アプリと同じ） |
| `amonhen.diagrams.mermaidTheme` | `""` | 配色が読み込んだ Mermaid のテーマのときの、mermaid-cli の設定ファイル |
| `amonhen.diagrams.timeZone` | `""` | gantt の日付の時間帯: 空は窓の時間帯、`UTC`、`Asia/Tokyo` などの IANA の名前 |
| `amonhen.math.formulaSize` | `1.21` | 本文の字に対する数式の大きさ（100〜150%。121% は KaTeX と同じ） |
| `amonhen.math.timeLimit` | `2` | 1 つの Markdown のファイルで式を描く時間の上限の秒（0 は上限なし）。超えた式は TeX のまま |

## インストール・更新

[Releases](https://github.com/fukusaka/amonhen/releases) から `.vsix` を取ってきて入れ、ウインドウを再読み込みする。

- **正式版**: `vscode-v<版>` の `amonhen-<版>.vsix`
- **main の最新**: `snapshot` の `amonhen-vscode-<版>.vsix`

```sh
code --install-extension amonhen-<版>.vsix
```

Remote-SSH の接続先に入れるときは、つないだウインドウの統合ターミナルで実行する。

ルートの `scripts/install-vscode.sh [stable|snapshot]` で、最新のものを探して取ってきて入れるまでを 1 回でできる。要るのは `curl` だけ。clone していない端末では:

```sh
curl -fsSL https://raw.githubusercontent.com/fukusaka/amonhen/main/scripts/install-vscode.sh | sh -s -- stable
```
