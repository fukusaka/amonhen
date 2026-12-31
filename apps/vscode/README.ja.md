# Amon Hen

[Web サイト](https://fukusaka.github.io/amonhen/ja/) · [English](https://github.com/fukusaka/amonhen/blob/main/apps/vscode/README.md)

VSCode 上で快適に Git を操作するための自分用の拡張。Marketplace には公開せず、このリポジトリの GitHub Releases で `.vsix` を配布する。変更履歴はリポジトリの [CHANGELOG.md](https://github.com/fukusaka/amonhen/blob/main/CHANGELOG.md) の「VSCode extension」の節、手を入れるときは [開発](https://github.com/fukusaka/amonhen/blob/main/docs/ja/development.md#vscode-拡張) と [設計](https://github.com/fukusaka/amonhen/blob/main/docs/ja/vscode.md) を参照。

> [!WARNING]
> 開発の途中。機能・ファイルの形・コマンドは、予告なく変わることがある。無保証で、そのままの形で提供する
> （リポジトリのルートのライセンスを参照）。大事なリポジトリは、バックアップを取っておくこと。

## 機能

アクティビティバーの Amon Hen アイコンを押すと、サイドバーにナビが、エディタ領域にメインビューが開く（コマンドパレットの「Amon Hen: Open Amon Hen」でもメインビューを開ける）。ナビで選んだものをメインビューに出す。

### ナビ（サイドバー）

| 項目 | 内容 |
| --- | --- |
| タイトルのボタン | Fetch…（すべてのリモートから取得）、Pull…（現在のブランチに upstream を取り込む）、Push…（upstream へ。現在のブランチに upstream が無ければ、ボタンは Publish Branch… になり、リモートとそこでの名前を選んで送り、upstream にする）、Undo…（何を戻すかを見せて確かめる）、Select Repository（いくつも開いているとき）、絞り込み（Filter Branches, Remotes and Tags…。絞り込んでいる間は Clear Filter）。`⋯` の中に Switch Branch…、New Branch…、Open Amon Hen、Refresh、Rebuild History（エンジンがあるとき）、Verify Signatures Again（VSCode の外で鍵を足したり信用度を変えたりした後に）、Show Daemon、Stash Changes…、Force Push…、Undo History…（Undo できる操作を新しい順に並べ、選んだものとその後のものを戻す）、Save Repository as Bundle… と Fetch from Bundle…（エンジンがあるとき）、Clone from Bundle… |
| Working Copy | 変更の数。選ぶとメインビューに Working Copy を出す。worktree が 2 つ以上あれば、その下に並べる |
| History | 現在のブランチ。選ぶとメインビューに History を出す |
| Conflicts | コンフリクトがある間だけ、数を添えて出す。選ぶと最初のファイルをマージエディタで開く |
| merge / rebase の途中 | 「Rebase in progress (2/5)」のような行。Continue / Skip / Abort。マーカーの残っていないコンフリクトがあれば、その数とまとめて解決済みにするボタンを出す |
| Branches | `feature/x` はフォルダにまとめる。現在のブランチに ✓、upstream との差（↑↓）、upstream が消えていれば gone |
| Remotes / Tags / Stashes / Submodules / Subtrees | 開いたときに取得する。Stashes は stash がある間だけ、Subtrees はエンジンがあり git に `git subtree` があるとき |
| Range Diff | Range Diff を開いている間だけ。選ぶとメインビューに出す |
| Reflog | エンジンがあるとき。選ぶと、HEAD が指してきたところをメインビューに出す |
| Repository Settings | エンジンがあるとき。選ぶと、このリポジトリの git の設定をメインビューに出す |

- git や ssh がユーザー名・パスワード・パスフレーズを尋ねたら（fetch・pull・push）、アプリのダイアログと同じく VSCode の入力欄で尋ねる。パスワードとパスフレーズは伏せる。キャンセルすると操作は失敗する。
- ブランチ・リモートブランチ・タグを選ぶと、メインビューの History にその履歴が出る。
- ブランチ・リモートブランチ・タグの右クリックは、アプリと同じ項目を同じ並びで、群に分けて出す（VSCode の右クリックのメニューにはアプリの節の見出しを出せない）。Copy Branch Name か Copy Tag Name、Checkout…（リモートブランチは Checkout as Local Branch…。追跡するローカルブランチを作って切り替える。タグは detached で）、Merge into Current Branch…（取り込み方を選ぶ: git の設定のとおり・fast-forward だけ・いつも merge コミット・1 つのコミットにまとめる）・Rebase Current Branch onto This…・Reset Current Branch to This…（エンジンがあるとき。soft・mixed・hard を選ぶ）、チェックアウトしていないローカルブランチには Rewrite This Branch のサブメニュー（Merge Current Branch into This…・Rebase This onto Current Branch…。ドラッグと同じ）、ローカルブランチには、upstream より後ろにあれば Pull…（ほかのブランチは先に fetch し、進めるだけで済めば checkout せずに進める。両方に新しいコミットがあれば checkout して Pull するかを聞く）、先にあれば Push…、upstream がなければ Publish…（送り先のリモートがあるとき）、それと Set Upstream…、New のサブメニュー（New Branch…・New Tag…（タグにはない）・New Worktree…（エンジンがあるとき））と Export のサブメニュー（Export Archive…・Save as Bundle…。エンジンがあるとき）、続けてローカルブランチには Compare with Previous Version・お気に入り・Archive・Rename…、最後に Delete…。リモートブランチの最後は Delete from Remote…（そのリモートから fetch する人みんなから消え、戻せないと言い、見せたときのコミットのときだけ消す）。upstream より先にだけあるブランチをいくつも選ぶと、Push Branches… でまとめて送れる（1 度の確認でそれぞれを並べる）。ローカルブランチとタグの作成と削除は Undo で戻せる。
- エンジンがあるとき、New Orphan Branch…（コマンドパレット、Branches のグループの右クリック）で履歴のないブランチに切り替える。Start Empty（`git switch --orphan`）か、今のファイルを最初のコミットのために stage して残す Keep the Files（`git checkout --orphan`）。
- ローカルブランチの右クリックの Compare with Previous Version で、最後の rebase・amend の前の版（reflog から）と比べ、`git range-diff` と同じ形でメインビューのページに出す。開いている間、サイドバーに Range Diff の行が残る。パレットの「Amon Hen: Range Diff」は今のブランチの前の版との比較から始まり、ページの上の範囲を直せば好きな 2 つの範囲を比べられる。
- エンジンがあるとき、Repository Settings（サイドバーの下）にこのリポジトリの git の設定がアプリと同じページで出る。行には効いている値、このリポジトリが上書きしている間の ↩︎、設定元、ⓘ（キー・ファイル・上書きしなければ効く値）があり、git の行にリポジトリを動かす git と形（shallow・partial・sparse・maintenance）が出る。Author and Signing に名前・メール・署名（OpenPGP・SSH・X.509。見つかった鍵から選ぶ）・mailmap、Commits にメッセージのテンプレート（なし・このリポジトリ専用（その場で書く）・ファイル（中身の初めの行を出す））、Operations に Pull の取り込み方・fetch.prune・rebase.autoStash・rebase.updateRefs（git 2.38）・コンフリクトの書き方・rerere、Branches にほかのブランチを測る既定のブランチ、Working Copy に改行・実行ビット・`.git/info/exclude`、Fetching and Folders に shallow clone の取り足し・partial clone の全取得、一部のフォルダだけを取り出す（HEAD の木から選ぶ。sparse checkout、git 2.25）・すべてに戻す、git maintenance の切り替え（git 2.31）、Remotes にリモートの一覧（URL と指す先）と、URL の変更・fetch と別の push の URL・prune・つながるかの確かめ・名前の変更・削除・追加、Hooks and LFS にフックの一覧（いつ動くか・有効か。エディターで開く・雛形から作る）と Git LFS のパターン・ファイルの数、Keys and Values に git の設定の表（ページ群が尋ねるキー・このリポジトリで決めているキー・git が読むキーすべて。検索できる。section・subsection ごとに開閉でき、どの列でも並べ替えられる）と、効いている値（いくつも値を持つキーはすべて）・設定元、このリポジトリでのキーの変更・削除・追加がある。
- エンジンがあるとき、shallow clone の History には Shallow の札が付き、履歴が止まるコミットに ⋯ の印、最後に Fetch More…（100・1,000・10,000 コミット、ほかの数、日付まで）・Fetch All の帯が出る。partial clone には Partial の札が付き、押すと確かめてから取らずにおいた中身をすべて取る（git 2.36 から）。同じものはコマンドパレットにもある。partial clone では、History の差分と All Files は手元にない中身を勝手に取りに行かず、中身がまだないファイルの数を帯に出し（ファイルには Not here yet）、Fetch Contents でそれだけを取る。
- エンジンがあるとき、History の署名したコミットに署名の印が付き（アプリと同じく、Verified は緑、鍵の信用度が決まっていない・署名者がコミッターと違うときは黄、不正な署名・失効した鍵は赤）、詳細に署名（説明・署名した人・鍵）と子のコミットが出る。History の上の HEAD のボタンと、コミットのメニューの Go to Parent・Go to Child で、そのコミットに移る。
- エンジンがあるとき、Branches はアプリと同じ並びになる。お気に入り（★。Move Up・Move Down in Favorites で決めた順）、今のブランチ（その積み重ねの根元ごと）と既定のブランチ、ほかは新しい順（`/` の名前はフォルダー、既定のブランチに取り込み済みなら「merged」）、畳んだ Inactive（90 日コミットがない）と Archived。ほかのブランチの上に積んだブランチは、その下に入れ子で出る。Add to Favorites・Archive はブランチのメニューにあり、git の設定に書くのでアプリと共有する。サイドバーの上の絞り込みのボタンで言葉を入れると、名前にどれも含むブランチ・リモートブランチ・タグだけを出す（Clear Filter で戻る）。ブランチ・タグをいくつも選ぶ（⇧・⌘ を押してクリック）と、名前をコピーする、今のブランチに 1 つのコミットで merge する、まとめて消す、まとめてお気に入り・アーカイブにする、ができる。ブランチ・タグの右クリックに Copy Branch Name・Copy Tag Name がある（リモートブランチはリモートの名前を付けたまま）。
- エンジンがあるとき、File History（エクスプローラー・エディターのタブ・メインビューのファイルの右クリック、コマンドパレットなら今のエディターのファイル）は、ファイルを変えたコミットを名前の変更も追って並べ（前の名前ごとに見出しを挟む）、選んだコミットでのそのファイルの差分を横に出す（なければ「No commits changed this file.」）。Merge Commits でマージも出す。ダブルクリックか Enter でそのコミットを History で選び、右クリックで Show in History・Copy Commit ID・Copy Path。
- エンジンがあるとき、Blame（同じメニューから）は各行を最後に変えたコミットを出し、同じコミットの行をまとめて ID・作者・日時・件名を付ける。まだコミットしていない行はそう出す。コミットのファイル（History の詳細・File History）からならそのコミットの内容を、ほかは作業ツリーの内容を出し、書き換えると読み直す。行をダブルクリックすると、そのコミットを History で選ぶ。
- エンジンがあるとき、History の詳細のファイルの右クリックに Restore This Version…・Restore Version Before This Commit… も並ぶ。作業ツリーのファイルをその版にし（その版になければ消す）、Restore and Stage なら index にも入れる。作業ツリーのファイルは Undo で戻る。
- エンジンがあり worktree が 2 つ以上あるとき、Working Copy の下に変更の数と並ぶ。書き込む先（拡張が働くリポジトリ）は鉛筆、メインは家のアイコンで、変更のないものは No changes にまとまる。選ぶとそれを書き込む先にする。右クリックで Copy Path・Switch to This Worktree・Open in New Window・Reveal in File Manager・Open in Terminal・Remove Worktree…（先に尋ね、変更が消えるならそう言う）。Working Copy の右クリックには Copy Path・Reveal in File Manager・Open in Terminal・Stash Changes…・New Worktree…、フォルダーの消えた worktree があれば Prune Worktrees（それを片付ける）。New Worktree…（Working Copy・ブランチ・タグ、History のコミットから）はブランチと、メインの隣のフォルダーを作って書き込む先にする。どこにも checkout していないローカルブランチからなら、そのブランチをそのまま checkout する。ほかの worktree が checkout しているブランチには ⌂ か ⑂ が付き（worktree の名前はツールチップ）、右クリックには Checkout の代わりに Open Worktree がある。そこにブランチを落とすと、その worktree を開くかを聞く。
- エンジンがあるとき、worktree の右クリックに Lock…（理由は任意。git が prune・remove・move で消さない）・Unlock・Move…（`git worktree move`。書き込む先のものは除く）も並び、フォルダのなくなった worktree には Locate Moved Folder…（`git worktree repair`。git 2.29 から）がある。
- エンジンがあるとき、タグにリモートでの様子（最後の Fetch の時点で、どのリモートにもない「not on any remote」、同じ名前の別のタグがある「different on」）と署名の印（アイコン。説明はツールチップ）が付く。`release/1.0` のような名前のタグはフォルダーに入る。タグの右クリックで Push Tag（まだないリモートへ。先に尋ねる）・Replace on Remote…・Delete…（Undo で戻せる）・Delete from Remote…、いくつも選んだタグでは同じことを Push Tags…・Replace Tags on Remote…・Delete Tags…・Delete Tags from Remote… でできる。Remotes にはブランチのあるリモートが並ぶ（すべては Repository Settings に）。リモートの右クリックで Copy URL・Fetch・Rename…・Edit URL…・Edit Push URL…・Check Connection・Prune…（先に尋ねる）・Remove…。見出しの右クリックは、Remotes に Fetch All・Add Remote…（`+` でも）、Branches に New Branch…・Clean Up Branches…、Tags に New Tag…。submodule・subtree の右クリックは Copy Path・Copy URL から始まる。ブランチをリモートにドラッグすると、尋ねてから push する。リモートの見出しに落とせば upstream にもする。
- Stashes の節は stash があるときだけ出る。その見出しの `+` で、作業中の変更を stash する（untracked のファイルを含めるかを選べる）。stash を選ぶとメインビューに Apply / Pop / Drop / Branch… と一緒に開き（右クリックの Open Changes なら複数ファイル diff で開く）、右クリックで Apply / Pop / Drop（Undo で戻せる）。Apply と Pop は stage していた状態も戻す。エンジンがあるとき、stash の行には untracked のファイルを含むかが付き、ツールチップに作ったときのブランチと、土台から HEAD がどれだけ動いたかが出る。Branch… はその土台にブランチを作って stash を当て、見出しの Pop Latest Stash… は確かめてから最新の stash を pop する。
- エンジンがあるとき、Stash には Stash Only the Staged Changes（git 2.35 から）と Stash, Keeping the Staged Changes（`--keep-index`）も並び、Working Copy のファイルの右クリックにそのファイルだけの Stash… がある。
- Reflog は HEAD の reflog を新しい順に並べ、右に選んだ行のコミットを出す。どのブランチからも辿れなくなったコミット（reset・rebase・amend で外れたもの）には「not on any branch」と付く。一覧の上の New Branch…・Checkout と、右クリック（New Tag・Reset Current Branch to Here…・Show in History・Copy Commit ID・Copy Name）で取り戻せる。
- サイドバーの ⋯ の Show Daemon は、アプリの Activity の Daemon と同じく共有の daemon の様子を出す。動いているかと Start・Stop、daemon が開いているリポジトリ、この窓の daemon とのつながり（それぞれの送受信量つき）。
- History のコミットの右クリックにも Checkout (Detached)… と、エンジンがあれば Reset Current Branch to Here… がある。`git reset` と同じに Mixed・Soft・Hard を選ぶ。Hard は先に作業中の変更を stash に残し、Undo でブランチを戻せる。
- Submodules は右クリックで Update（初期化して記録されているコミットに合わせる）と、別のウィンドウで開く。エンジンがあれば、行にアプリと同じ印（取り出していない・違うコミット・中の変更・コンフリクト）と URL・追うブランチが出て、メニューに Update with Options…（中の submodule も・追うブランチの最新）・Edit URL…・Branch to Follow…・Remove… も並ぶ。グループには Update All Submodules・Update Submodules with Options…・Sync URLs・Add Submodule…。
- エンジンがあるとき、Clean Up Branches…（コマンドパレット、Branches の見出しの右クリック）は、既定のブランチに取り込んだもの、GitHub のプルリクエストでマージしたもの（`gh` があれば読む）、上流が消えたものを理由ごとの見出しの下に並べ、チェックしたままのものを消す。上流が消えたものは最初はチェックしない。Undo 1 回で設定ごと全部戻る。
- エンジンがあるとき、GitHub のプルリクエストで（squash・rebase で）先端をマージしたブランチ（`gh` で読む）には、ふつうの取り込み済みと同じ `merged` が出て、ツールチップにプルリクエストの番号が出る。消すときの確認はプルリクエストの番号を添えた 1 回で、Undo で戻る。
- エンジンがあるとき、Delete Ignored Files…（コマンドパレット、Working Copy の右クリック）は `git clean -X` が消すもの（フォルダは 1 つ）を一覧し、選んだままのものを確かめてから消す。Undo では戻せない。
- 自分のフォルダにデータを持つ submodule（手で clone してから足したもの）には Move Repository Data into .git/modules（`git submodule absorbgitdirs`）があり、Submodules のグループには Run in Each Submodule…（それぞれのフォルダでシェルの命令を動かす。中の submodule でも選べる。出力は出力パネルの Amon Hen Submodules に出る）がある。
- エンジンがあり、git に `git subtree` があれば、`git subtree` で取り込んだフォルダが Subtrees に並ぶ。Add Subtree… でリポジトリのブランチをフォルダに取り込み、subtree の右クリックで Pull…（ブランチをフォルダに merge）・Push…（フォルダのコミットをブランチに送る）・Split…（フォルダの履歴だけのブランチ）。相手・ブランチ・squash は前に使ったものから始まる。
- 複数のリポジトリを開いているときは、タイトルのボタンで切り替える。

### ドラッグ＆ドロップ

ナビのブランチ・リモートブランチ・タグを、ナビのほかの項目にドロップすると操作の候補が出る。どの操作もドロップ先を書き換える。

| ドラッグするもの | ドロップ先 | 選べる操作 |
| --- | --- | --- |
| ブランチ・リモートブランチ・タグ | ローカルブランチ | Merge（ドラッグしたものをドロップ先に merge）、Rebase（ドロップ先をドラッグしたものの上に rebase） |
| ローカルブランチ | リモート、リモートブランチ | Push、Force Push（`--force-with-lease`） |

- ドロップ先が checkout されていないとき、fast-forward で済むなら checkout せずにブランチだけ進める。そうでなければ checkout してから実行する。
- コマンドパレットの Merge Branches… で、いくつものブランチ・タグを `git merge a b c` と同じく 1 つのコミットで今のブランチに merge する。先にそれぞれのコンフリクトの見込みを出し、git が 1 つのコミットにまとめられないときは 1 つずつ merge することを勧める。Undo 1 回で戻せる。
- upstream が無いブランチをドロップで push すると、push 先を upstream に設定する。

### Working Copy

左の列いっぱいに変わったファイル、右の上にコミット欄、その下に選んだファイルの差分が出る。Summary の横の ▾ でコミット欄を Summary の行だけ（文字数と Commit も）に畳め、欄と差分の境目はドラッグで動かせる（ダブルクリックで中身に合わせ直す）。どちらも覚えておく。差分は hunk ごとに並び、変わった部分は単語単位で強調する。

- エンジンがあるとき、ファイルは初めは 1 つの一覧で、行ごとに次のコミットに入れるかのチェックが付く（☑ すべて、▣ 一部の行、☐ 入れない。押すとファイルごと入れる・外す）。上にすべてのチェックと「入れる数 / 変わった数」、Tree ではフォルダにもチェックがある。⊟ で `git status` のような Staged と Unstaged の節に分け（一部だけ stage したファイルは両方にあり、それぞれの側の行数を出す）、それを覚える。節では Staged の行はチェックが入り、Unstaged の行は入っておらず、チェックを押すとファイルを unstage・stage する（フォルダも）。エンジンがなければ、一覧はいつも Conflicts / Staged / Unstaged の節。
- エンジンがあるとき、差分の上の帯で Unstaged（index → 作業ツリー）・Staged（HEAD → index）・All（HEAD → 作業ツリー）を選ぶ。見る側は Working Copy で 1 つで、ほかのファイルを選んでも変わらない（初めは Unstaged）。節の行を選ぶと、その節の側になる。All では変わった行の左に帯があり、stage した行は塗り、していない行は枠だけ。帯を押すとその行を stage・unstage する。選んだ側に変更がないファイルはそう言い、stage した変更としていない変更を 1 つの差分にできないファイルと、空白を無視している間の All は、そう言って Unstaged と Staged へ案内する。エンジンがなければ、節のファイルはその節の側を出す。
- エンジンがあるとき、変更のない行は関数名と「⋯ 56 unchanged lines」のある破線の行にたたむ。マウスを乗せると ↓ 20 lines・↑ 20 lines・All・Collapse が出て、札を押すとすべて開く（ボタンが入りきらなければ、そのメニュー）。右クリックでもいつも出る。どこを開いたかはファイルと側ごとに、拡張が動いている間覚える。帯の ⇳ でファイル全体を見せる。その行には Stage Hunk・Discard Hunk（Staged では Unstage Hunk）もあり、hunk の行を選ぶ（クリック・ドラッグ・Shift+クリックで範囲・⌘ / Ctrl+クリックで足す）と Stage Lines・Discard Lines になる。`amonhen.diff.lineStaging` を `bar` にすると、変更のかたまりの左の帯でかたまりを、行番号でその行を、行番号のドラッグで範囲を stage し、帯に Stage Lines が出る。J・K で次・前の変更のかたまりを選び、Space で選んだ行を stage する。行の右クリックに、選んだ行・その hunk・その行がある。
- エンジンがあるとき、ファイルをいくつか選ぶ（⌘ / Ctrl+クリック、Shift+クリック）と、選んだ側の差分を並べる。数は `amonhen.diff.filesToOpenTogether`（既定 20）まで（超えたら帯に「N files (showing the first M)」）、その側に変更のないファイルは除く。ファイルの見出しは差分を送る間も上に貼り付き、押すと畳む。⋯ と右クリックに Stage（stage 済みだけなら Unstage）・Discard…。たたみ・hunk の行の Stage はファイルごとに効く。行は並べた差分全体で選べ（ドラッグ・Shift+クリック・⌘ / Ctrl+クリックで次のファイルにもまたがる）、Stage Lines・Discard Lines と右クリックはそれをファイルごとに当て、J・K は次のファイルのかたまりへ進む。status が変わっても同じ側で並べたまま。
- エンジンがあるとき、一覧の上の Changes / All Files で、作業ツリーのすべてのファイル（HEAD の木に status を重ねたもの。無視したファイルは出さない）に替えられる。見せ方は List・Tree・File Name で、変更を含むフォルダは初めから開く。変えたファイルには一覧と同じ印（コンフリクトは ⚠）、変更を含むフォルダには ●、消したファイルと名前を変える前の名前は赤の取り消し線。変えたファイルはファイル全体の差分で、見る側（Unstaged・Staged・All）を同じように選べ（初めは All。Changes の側とは別に持つ）、行も stage できる。変えていないファイルは構文の色つきの中身（画像は 1 枚の絵）、コンフリクトのファイルは一覧と同じく解決する。Changes に戻ると、そこで選んでいたファイルの差分に戻る。覚えない（初めは Changes）。
- エンジンがあるとき、Working Copy と History の差分（コミット・選んだコミット・stash・Reflog・Range Diff）で、Markdown・SVG・Android の VectorDrawable をプレビューする。変えた Markdown は整形して足した・変えた・消したブロックに印を付け、変えた SVG・VectorDrawable・図は前後を比べる。ファイルの上の Diff / Preview でテキストに戻せ、種類ごとに覚える。
- エンジンがあるとき、変えた画像は History と同じく比べる（2-Up・Swipe・Onion Skin・Difference・拡大縮小）。見ている側で、Unstaged は index と作業ツリー、Staged は HEAD と index、All は HEAD と作業ツリーを比べる。SVG は Show as Text でテキストの差分にできる。
- エンジンがなければ、差分の行をクリックで選び（Shift+クリックで範囲）、Stage N Lines で選んだ行だけを stage する。Staged の側では同じ操作で unstage になる。
- 一覧の上で、パスでファイルを絞り込み、List（パス）・Tree（フォルダ）・File Name（ファイル名を先に、フォルダは薄く）で見せ方を切り替える。最初は List。
- hunk ごとの Stage Hunk、Stage File、一覧のチェック、Stage All でもできる。チェックは、いくつも選んでいても押した行（フォルダならその中身）だけに効く。一覧では上下キーで選び、Space か Enter で選んだファイルすべてを stage / unstage する。⌫ は差分に出しているファイルの変更を捨てる。行の右クリックには、その行の Stage か Unstage（チェックと同じ方）・Discard… があり、選んだ中の行なら Stash… は選んだものすべてに効く。
- stage していない変更は、一覧の ↺、Discard File、Discard Hunk、Discard N Lines で変更を破棄できる。untracked のファイルは消す（Delete File…）。ファイルごとのときは確かめてから、選んだ行・hunk はすぐに破棄する。破棄した内容は Undo で戻せる。
- コミット欄は Summary と Description（複数行）。どちらかだけでもコミットできる。Amend にすると直前のコミットのメッセージが入る。`⌘Enter` / `Ctrl+Enter` でもコミットできる。Recent… で最近のコミットのメッセージを（Summary では ⌥↑ / ⌥↓）、Insert… で Conventional Commits の種類・Co-authored-by・Signed-off-by を入れる。Commit の隣の ▾ に Commit and Push（`⌘⇧Enter`）、Fixup Commit For…、Squash Commit For… がある。
- コンフリクトしたファイルでは、Open in Merge Editor（標準の 3-way マージエディタ）、Take Current File、Take Incoming File、Mark as Resolved を選べる。片側で削除されたファイルも片側のファイルを取って解決できる。解決済みにするとき、エディタ（マージエディタの Result も）に保存していない変更があれば先に保存し、マーカーが残っていれば確認する。マーカーの残っていないファイル（git の rerere が前の解決を当てた、ほかのエディタで直した）は ✓ と「マーカーなし」か「rerere」を出して Mark as Resolved を先に勧め、Conflicts の見出しからまとめて解決済みにできる。そうしたファイルで片側を取るときと、エディタに保存していない変更があるときは、置き換える前に確認する。
- エンジンがあるとき、rerere が解決したコンフリクトのファイルの右クリックに Forget Resolution があり、コンフリクトのマーカーに戻す（Undo でファイルは戻る）。Repository Settings > Operations の Forget All… で、覚えた解決をすべて忘れる。

### History

左にコミットの一覧とグラフ、右に選んだコミットの詳細が出る。境目はドラッグで動かせて、幅は覚えておく。上部で Current Branch / All Branches / ナビで選んだ ref を切り替える。

- 一覧はクリックか、上下キーと PageUp / PageDown で選ぶ。履歴は 200 件ずつ、スクロールに合わせて読み込む。
- エンジンを使っていれば、検索の欄でアプリと同じ書き方でコミットを探せる（語、`author:`・`committer:`・`subject:`・`message:`・`commit:`・`path:`・`contents:`・`after:`・`before:`、AND・OR・括弧）。一致には色が付き、Enter・Shift+Enter（∧ ∨、一覧では F3）で一致の間を移る。Matching Only で一致したコミットだけを出す。`contents:` の検索は、分かった一致と進み具合を途中から出す。partial clone では、先に取る中身の数を出して確かめ、多すぎれば `path:`・`after:`・`before:` で絞るよう頼む。
- エンジンを使っていれば、コミットをいくつも選べる（⌘-クリック、Windows・Linux は Ctrl-クリック、⇧-クリック、⇧+矢印）。詳細には、続いたコミットは 1 つにまとめた差分、離れた 2 つは A..B（逆向きと merge-base からも）、それより多ければコミットごとの変更をファイルごとに出す。右クリックで Cherry-pick、Revert、Combine（続いたものだけ）、今のブランチへの Merge、パッチの保存、2 つの版としての比較、ID のコピーができる。
- 詳細には、メッセージ全体、ブランチやタグ、作者と日時、コミット ID、親コミット（クリックでそのコミットへ移る）、変更ファイルと、ファイルごとの差分が並ぶ。先頭から `amonhen.diff.filesToOpenTogether`（既定 20）の数だけ開き（生成物と変更の多いファイルは畳んだまま）、残りは見出しだけ。差分は開いたファイルのうち画面に入ったものから読み込む。merge コミットは最初の親との差分。
- 各ファイルの Open、Open All、一覧のダブルクリック・Enter で、標準の diff エディタでも開ける。

HEAD から first-parent で辿れるコミットは、右クリックで編集できる。エンジンがあるとき、Edit Commits from Here… で History の編集モードを開く。コミットごとに Keep・Edit Message・Combine with Older・Combine with Older, Keep Its Message・Drop・Stop to Change Files を選び、行をドラッグして並べ替え、Apply Changes で 1 回の rebase としてまとめて行う。merge も越え、merge はそのまま作り直す（git の `--rebase-merges`）。Edit Message…・Combine with Older Commit…・Fixup into Parent・Edit (Stop Here)・Drop… も、その変更を付けて編集モードを開く。エンジンがなければ、編集できるのは最初の merge コミットの手前までで、1 つずつ行う。どれも非対話の rebase で行い、Undo で戻せる。作業中の変更は自動で退避して戻す。編集は rebase と同じく先に確かめる。エンジンを使っていれば、積み重ねたブランチ（書き換えるコミットに先頭があるブランチ）のうち一緒に動くもの・残るもの、あとの push に Force Push が要る push 済みのブランチ、コンフリクトしそうなコミットを確認に出し、2 つ目のボタンでその回だけ積み重ねたブランチを動かす・動かさないを選べる。

| メニュー | 内容 |
| --- | --- |
| Edit Commits from Here… | エンジンがあるとき。そのコミットから HEAD までの編集モードを開く |
| Edit Message… | メッセージを書き換える。編集欄は `⌘Enter` / `Ctrl+Enter` で保存、`Esc` で取り消し |
| Combine with Older Commit… | 親コミットにまとめる。2 つのメッセージをつないだものを編集してから実行する |
| Fixup into Parent | 親コミットにまとめ、親のメッセージを残す |
| Edit (Stop Here) | そのコミットで止める。直してコミット（amend）してから Continue |
| Split… | そのコミットを取り消して変更を Working Copy に戻し、止める。分けてコミットしてから Continue |
| Drop… | 履歴から取り除く |
| Move Up / Move Down | 1 つ新しい側 / 古い側へ動かす。行をドラッグしても並べ替えられる |
| Copy Commit ID | コミット ID をコピーする |

どのコミットでも、右クリックで New Branch / New Tag（そのコミットから作る）、Revert（打ち消すコミットを作る）ができる。現在のブランチに無いコミットは Cherry-pick で現在のブランチに当てられる。どれも Undo で戻せる。

### パッチ

History のコミットを右クリックして Save as Patch…（そのコミット）か Save Patches from Here to HEAD…（HEAD までの
ひと続き）で、1 コミット 1 ファイル（`git format-patch`）か 1 つの mbox に書き出せる。コマンドパレットの
Apply Patch…、またはエクスプローラーで .patch・.diff・.mbox・.eml のファイルから、パッチが何を変えるかとそのまま
当たるかを見てから、メールの形のパッチはコミットとして（`git am`）、diff は作業ツリーに（`git apply`）当てる。当たら
ないパッチがあると、ナビに「Applying patches (1/3)」と、Retry with 3-Way Merge・Continue・Skip・Abort が出る。
どちらも Undo で戻せる。

### 途中で止まった merge / rebase

コンフリクトや Edit・Split で止まると、ナビに「Rebase in progress (2/5)」のような行が出て、メインビューは Working Copy に切り替わり、最初のコンフリクトのファイルを選んでマージエディタで開く。解決して stage したら Continue で続ける。rebase では Skip で今のコミットを飛ばせる。Abort で始める前の状態に戻る。

### Undo

ナビの Undo で、直前の操作を戻す。対象はコミット（amend を含む）、Merge、Rebase、fast-forward、Pull、ブランチ・タグの作成と削除、Cherry-pick、Revert、パッチを当てる操作、変更の破棄、stash の削除、History でのコミットの編集。

- コミットを戻すと、その変更は stage された状態に戻る。
- Merge や Rebase を戻すと、作業中の変更は残したまま、ブランチと checkout していたブランチを操作の前に戻す。
- 操作のあとでブランチが動いていたら、壊さないように Undo しない。変更の破棄も、破棄したあとでファイルを書き換えていたら Undo しない。
- Edit や Split で止めた操作は、Continue で終わった時点で Undo の対象になる。
- 記録は `.git/amonhen/undo.json` に残るので、VSCode を再起動しても戻せる。

### 今の制限

- エンジンがなければ、History で編集できるのは HEAD から最初の merge コミットまでの範囲だけ。
- Push は Undo できない。
- エンジンがなければ、差分にシンタックスハイライトは付かない。
- 外部での変更が反映されるまで約 1 秒かかる（組み込みの Git 拡張の通知を待っているため）。

## エンジンと設定

既定では、History・差分・操作を Amon Hen のエンジン（アプリ・CLI と同じもの）の共有の daemon で行う。`.vsix` に
macOS arm64・Linux x86_64 / aarch64・Windows x86_64 / aarch64 向けのエンジンを同梱していて、設定はいらない（初めて
使うときに `~/.local/share/amonhen`、Windows は `%LOCALAPPDATA%\amonhen` に置く）。アプリ・CLI・拡張で、同じ daemon・
History・検索の索引・Undo の記録を分け合う。Remote-SSH では、接続先でその OS 向けのエンジンを使う。

ホストの OS と CPU に合うエンジンがないとき、または `amonhen.daemon.enabled` を切ったときは、拡張の git 実行層で動く
（上の機能は同じように使えるが、アプリ・CLI とは分け合わない）。

どちらでも、拡張はその機械の Amon Hen の設定（`~/.config/amonhen/settings.json`。アプリの設定 > Git > プログラムで
選ぶ）の git を動かし、選んでいないときだけ VSCode の `git.path` を使う。選んだ git がなければ、git を動かすコマンドは
エラーで止まる。

| 設定 | 既定 | 内容 |
| --- | --- | --- |
| `amonhen.daemon.enabled` | `true` | エンジンの共有の daemon を使う。切ると git 実行層だけで動く |
| `amonhen.daemon.path` | `""` | 同梱のものの代わりに使うエンジン（`amonhen`）の場所 |
| `amonhen.writeCommitGraph` | `false` | リポジトリを開いたときと fetch・pull の後に commit-graph を書く（`git maintenance` に任せたリポジトリでは書かない） |
| `amonhen.fsmonitor` | `true` | git の fsmonitor で status を速くする（macOS と Windows は `git fsmonitor--daemon`、Linux と BSD はエンジンを通して Watchman を。git 2.26 以降） |
| `amonhen.diagrams.colors` | `"mermaid"` | すべてのファイルの Markdown の図の配色: 外観に合わせた Mermaid のテーマ・名前つきの Mermaid のテーマ・構文の色・Obsidian 風・読み込んだ Mermaid のテーマ（アプリと同じ） |
| `amonhen.diagrams.mermaidTheme` | `""` | 配色が読み込んだ Mermaid のテーマのときの、mermaid-cli の設定ファイル |
| `amonhen.diagrams.timeZone` | `""` | gantt の日付の時間帯: 空は窓の時間帯、`UTC`、`Asia/Tokyo` などの IANA の名前 |
| `amonhen.math.formulaSize` | `1.21` | 本文の字に対する数式の大きさ（100〜150%。121% は KaTeX と同じ） |
| `amonhen.math.timeLimit` | `2` | 1 つの Markdown のファイルで式を描く時間の上限の秒（0 は上限なし）。超えた式は TeX のまま |

## インストール・更新

[Releases](https://github.com/fukusaka/amonhen/releases) から `amonhen-<版>.vsix` を取ってきて（正式版は
`vscode-v<版>`、main の最新は `snapshot` で、そこでは `amonhen-vscode-<版>.vsix`）入れ、ウィンドウを再読み込みする:

```sh
code --install-extension amonhen-<版>.vsix
```

Remote-SSH の接続先に入れるときは、つないだウィンドウの統合ターミナルで実行する。

ルートの `scripts/install-vscode.sh [stable|snapshot]` で、最新のものを探して取ってきて入れるまでを 1 回でできる（`curl` だけあれば
よい）。clone していない端末では:

```sh
curl -fsSL https://raw.githubusercontent.com/fukusaka/amonhen/main/scripts/install-vscode.sh | sh -s -- stable
```
