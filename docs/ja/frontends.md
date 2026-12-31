# FE ごとの機能

[English](../frontends.md)

利用者に見える機能が、どの FE にあるか: macOS のアプリ（`apps/macos`）、GTK4 のアプリ（`apps/gtk4`）、Windows のアプリ（`apps/windows`、WinUI 3、まだ配っていない）、VSCode 拡張（`apps/vscode`）、CLI（`crates/cli`）、端末の FE（`amonhen tui`、`crates/tui`）、iOS のアプリ（`apps/ios`、UIKit、試作）。行は機能を説明する [docs/ux.md](ux.md)（おもに macOS のアプリの形）の章の順で、History・サイドバー・Blame / File History・ステータスバー・確認・SSH を足した。設計ではなくコードで確かめた。

印:

- ✓ できている。その FE の形のこともある（ポップオーバーの代わりにツールチップ、シートの代わりに入力欄）。どう違うかは Notes の列。
- △ 一部だけ。何が足りないかは Notes の列。 Windows と iOS のアプリは、macOS のアプリと形が違えば、プラットフォームがその形を許さない場合を除いて △ にする。その形は Notes の列。
- — ない。
- n/a その FE には当てはまらない（CLI にサイドバーはない）か、わざと土台に任せている（VSCode 本体の設定・キー割り当て・出力・マージエディター）。何が代わりかは Notes の列。

CLI の △「`amonhen run` から」は、コアの命令はあるが、CLI からは JSON（`amonhen run '{"op":…}'`）でしか届かず、専用のサブコマンドがないこと。

メニューの操作そのものは 1 つずつ並べない: どの FE も共有の表 `crates/commands` から取り、GTK4 のアプリでまだないものは `apps/gtk4/src/appmenu.rs` の `PENDING` に並べる（今はない）。

この表は手で保つ。どの FE でも、機能を足す・外す・変えるときは、同じ変更でここも直す。

## macOS と GTK4 のアプリのプラットフォームによる違い

GTK4 のアプリは macOS のアプリと同じふるまいをめざす。わざと違えるのは次だけで、どれもプラットフォーム（おもに [GNOME HIG](https://developer.gnome.org/hig/)）に従う:

- 最後の窓を閉じるとアプリが終わる。
- ログインシェルの環境変数を読み込まない（Linux のセッションはもう持っている）。
- Linux と BSD では、Watchman が入っていて git が 2.26 以降なら fsmonitor に使う（BSD の git には fsmonitor--daemon がない。Linux では git 2.55 からあるが、Amon Hen はまだ使わない）。
- Apple Intelligence と Apple の翻訳はない。Claude Code と Codex だけ。
- Finder の代わりにデスクトップのファイルマネージャー。外部エディターはデスクトップ項目から探す。
- ヘッダーバーはアイコンだけ（ツールチップつき）。ツールバーのカスタマイズにアイコン・文字の選択はない。
- History の検索は GNOME の検索バー: ヘッダーバーの切り替えと Ctrl+F で、History の上にバーを出す。History で文字を打っても、打った文字でバーを開く（type-to-search。スペース・矢印・Ctrl や Alt との組み合わせでは開かない）。日本語入力のときは最初の一打が英字のまま入る（日本語入力は欄にフォーカスが移ってから働くため）。日本語で探すときは先に Ctrl+F を押す。
- 開いている吹き出し（CI の吹き出し・メニュー）の外を押すと、閉じるだけ（GTK の吹き出しはどれもそう）。macOS はその押しも押した先に届くので、別の吹き出しを開くのが macOS は 1 回、GTK4 は 2 回。
- 取り消せない操作の確認: キャンセルが先で Return と Esc はキャンセル、壊すボタンは赤。キャンセルは強調しない。
- GNOME が使うキーの近道は、ずらすか割り当てない（下の「キーボードの近道」）。
- キーの近道を一覧する窓がある（GNOME のアプリの流儀。macOS はメニューに出る）。
- 「この Mac」・Homebrew・launchd の代わりに「このコンピューター」・パッケージマネージャー・systemd や cron。

## iOS のアプリ

iOS のアプリ（iPhone と iPad）は、SSH 先のリポジトリに限って、macOS のアプリと同じことをめざす。意図した違いは次のとおり。

- 端末の中にリポジトリを置かない。手元のリポジトリ・この機械の共有の daemon・Finder・ターミナル・外部のエディタの行は n/a。
- iOS は `ssh` を起動できないので、SSH はアプリの中で動かす（`crates/ssh`）。秘密鍵と known hosts はアプリが持つ。
- Claude Code・Codex の AI はない（手元のプロセスとして動くため）。

## 全体の配置

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS | Notes |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: | --- |
| Workspace の行でメインの表示を切り替える（Working Copy・History・Stashes・Reflog…） | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | VSCode: Working Copy・History。エンジンがあれば Reflog・Repository Settings、開いている間は Range Diff。Conflicts はコンフリクトがあるときだけで、押すと最初のファイルをマージエディタで開く。Stashes はサイドバーの欄。<br>TUI: Changes・History・Reflog（`1` `2` `3` でも）。stash はサイドバーに並べる。<br>iOS: Working Copy・History、コンフリクトがあれば Conflicts、stash があれば Stashes（数つき）、開いている間は Range Diff、Reflog・Settings。macOS と同じ（GitHub は対象外なので Pull Requests はない）。 |
| コンフリクトがあるあいだ Conflicts の行と数 | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | VSCode: Working Copy の中の Conflicts のグループ。<br>TUI: サイドバーの Workspace の下。選ぶと Working Copy。<br>iOS: サイドバーの History の下。最初のコンフリクトのファイルを開く。 |
| stash があるときだけ Stashes の行と数 | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | VSCode: Stashes の節。<br>TUI: stash があるあいだサイドバーに Stashes の節。見出しに数。 |
| Range Diff を開いているあいだの Range Diff の行 | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | TUI: ほかのファイルの Blame・File History に替わるまで。<br>iOS: Range Diff は真ん中の列の画面で、⋯ のメニューから閉じる。 |
| Branches・Remotes・Tags を絞り込む欄 | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | VSCode: サイドバーの上の絞り込みのボタンで言葉を入れ、合うブランチ・リモートのブランチ・タグを名前のまま平らに並べる。<br>TUI: サイドバーで `/`。<br>iOS: サイドバーの検索の欄。 |
| ブランチ・タグをいくつも選ぶ | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | VSCode: Copy Names・Merge into Current Branch・Delete Branch・お気に入り・Archive が選んだものすべてに効き、タグだけなら Push・Replace・削除・リモートから削除も。<br>TUI: サイドバーの `v` で ref に印をつけ、`m` で 1 つのコミットで取り込み、`D` で印をつけたブランチを消し、`*` `z` でお気に入りにする・アーカイブする。<br>iOS: ブランチ・リモートブランチ・タグの長押しの Select から行を押して選ぶ。下の ⋯ に名前のコピー、今のブランチへの merge、bundle に保存、ブランチだけならお気に入り・アーカイブ・Push・削除、タグだけなら Push・Replace・削除・リモートからの削除。 |
| Pull Requests・Worktrees は中身があるときだけ出す | ✓ | ✓ | ✓ | △ | n/a | △ | ✓ | VSCode: Worktrees だけ（GitHub は入れない）。<br>Windows: Worktrees は Working Copy の下に出す。<br>TUI: Worktrees だけ（2 つ以上あるとき）。<br>iOS: worktree は 2 つ以上のとき Working Copy の下に並ぶ。Pull Requests は SSH 先の gh で読む（gh があるときだけ）。 |

## サイドバー

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS | Notes |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: | --- |
| Branches の並び（今のもの・活発・止まった・マージ済み・アーカイブ・積み重ね） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: エンジンがあるとき。なければ `/` で分けたフォルダーの木。<br>CLI: `amonhen run`（`branchGroups`）から。<br>TUI: お気に入り（★）、今のブランチと既定のブランチ、動いているもの（新しい順）、積んだものは土台の下（↳）、取り込み済みに印、Inactive・Archived は畳む（Enter で開く）。`/` のフォルダーはない。<br>iOS: ほかの worktree が checkout しているブランチも Inactive に入る（iOS はまだ worktree を出さない）。 |
| お気に入りのブランチ | ✓ | ✓ | ✓ | ✓ | — | ✓ | ✓ | TUI: サイドバーのブランチで `*`。<br>iOS: サイドバーのブランチのメニューの Add to Favorites。 |
| ブランチのアーカイブ | ✓ | ✓ | ✓ | ✓ | — | ✓ | ✓ | TUI: サイドバーのブランチで `z`。<br>iOS: サイドバーのブランチのメニューの Archive。 |
| ブランチを片付ける（取り込み済み・PR でマージ済み・上流が消えた。Undo 1 回） | ✓ | ✓ | ✓ | ✓ | △ | △ | ✓ | VSCode: エンジンがあるとき、理由ごとの見出しを付けた複数選択の一覧（コマンドパレット、Branches の見出しの右クリック）。CLI: `amonhen run`（`branchCleanup`・`deleteBranches`）から。マージ済みの PR はアプリと VSCode が gh で読む。<br>TUI: 命令の一覧の Clean Up Branches。`a` で上流の消えたブランチも含める。PR でマージされたブランチは探さない（GitHub はない）。<br>iOS: Branches の見出しの長押しのメニューに。プルリクエストでマージしたブランチは SSH 先の gh で探す。 |
| PR でマージ済みのブランチの印（GitHub で squash・rebase） | ✓ | ✓ | ✓ | ✓ | △ | — | ✓ | VSCode: エンジンがあるとき。番号は行のツールチップに出る。CLI: `amonhen run`（`pullRequests` を渡した `branchGroups`）から。マージ済みの PR はアプリと VSCode が gh で読む。<br>iOS: SSH 先の gh で読む。印を押すとブランチの状態のポップオーバー。 |
| お気に入りをドラッグで並べ替える | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | VSCode: メニューの Move Up・Move Down in Favorites（ブランチに落とすと Merge・Rebase）。<br>TUI: お気に入りで `<` `>`。<br>iOS: お気に入りのメニューの Move Up・Move Down。 |
| ブランチのメニュー: checkout・名前の変更・削除（未マージは Delete Anyway） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: コマンドパレットの Rename Branch… で今のブランチの名前を変え、Undo で前の名前に戻る。いくつも消すときは、それぞれのほかのどこにもないコミットの数を添えて 1 度だけ尋ね、Delete Anyway で消す。<br>CLI: `amonhen run` から。<br>TUI: `c` で checkout、`n` で名前の変更、`D` で削除。ほかのどこにもないコミットがあれば、その数と絵を出して Delete Anyway。<br>iOS: サイドバーの長押し。ブランチ・リモートのブランチ（それを追うブランチを作るか、同じ名前の手元のブランチへ）・タグ（detached）に Checkout、ブランチに Rename… と Delete…。Delete はほかのどこにもないコミットと前と後の絵を出して Delete Anyway。1 本ずつ。 |
| checkout していないブランチの同期（Fast-Forward・Push・Publish） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: Fast-Forward は先に尋ねる。メインビューが開いていれば前と後の絵のシート、なければ modal。<br>CLI: `amonhen run` から。<br>TUI: サイドバーのそのブランチで `p`・`P`。<br>iOS: サイドバーのブランチのメニューの Upstream（Pull・Push・Publish）。 |
| タグの一覧 | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |  |
| タグのリモートの印（ない・違う）とポップオーバー | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: 行の説明に出し、リモートごとの様子はツールチップに（ポップオーバーはない）。<br>CLI: `amonhen run`（`tagRemotes`）から。<br>Windows: 名前の後ろに ⚠（リモートに別のタグ）か ∅（どのリモートにもない）。押すとポップオーバー。<br>TUI: 行の右端に ⚠ か ∅。ポップオーバーの代わりに `i` で一番下の行にリモートごとの様子を出し、`t` で push・置き換え。 |
| タグの署名の印 | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | VSCode: 行のアイコンで、説明はツールチップに。<br>CLI: `refs --verify`。<br>TUI: 行の右端に ✓（正しい署名。鍵を信用していなければ黄色）・!（期限切れ・失効）・✗（正しくない）・?（確かめられない）。`i` で署名の詳細を枠に出す。<br>iOS: SSH 先の鍵で確かめる。印を押すと署名の吹き出し。 |
| タグのメニュー: Push to・Replace on・削除・リモートから削除 | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: リモートがいくつもあれば一覧で選ぶ。Push はタグを並べて先に聞く。<br>CLI: `amonhen run` から。<br>TUI: `D` で手元のタグを消し、`t` でリモートへ push か置き換え、`X` でリモートから消す。リモートは数字で選ぶ。<br>iOS: タグの長押し、または Select で選んだいくつものタグで。同じ項目を、最後の fetch で読んだ様子で出し分ける。 |
| リモートとそのブランチ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |  |
| リモートのメニュー: 追加・名前の変更・URL の変更・削除・Prune | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: Add Remote… はメインビューのアプリと同じシート（Name・Fetch URL・Push URL・指す先・Check Connection）。アプリの 1 つの Edit… のシートの代わりに Rename…・Edit URL…・Edit Push URL…・Check Connection。<br>CLI: `amonhen run` から。<br>TUI: 命令の一覧の Add Remote。サイドバーのリモートのブランチの上で `e` で名前と URL を直し、`X` で Prune、`x` で消す。<br>iOS: サイドバーの Remotes は Mac と同じくリモートごとにブランチをまとめる。見出しの長押しで Fetch All・Add Remote…、リモートの長押しで Copy URL・Fetch・Edit…・Prune…・Remove…。 |
| Pull Requests のグループ | ✓ | ✓ | ✓ | — | — | — | ✓ | iOS: SSH 先の gh で読む。プルリクエストの長押しに Checkout・Open in Browser・Show Checks。 |
| Submodules のグループ（Update・新しい窓で開く） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | CLI: `submodule`・`submodule update`。<br>TUI: サイドバーの Submodules の節。Enter でその submodule で TUI を開き直す。命令の一覧に Update Submodules。<br>iOS: submodule を押すとこのリポジトリと替えて開く。iPad ではメニューの Open in New Window で新しい窓に開ける（iPhone は窓が 1 つ）。 |
| submodule の印（取り出していない・違うコミット・中の変更・コンフリクト）とメニュー: オプションを付けて Update…（中の submodule も・追うブランチの最新）・URL の編集・追うブランチ・外す（.git/modules も消せる）・追加・Sync URLs | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | VSCode: Remove は 2 つのボタンで、.git/modules を残すか一緒に消すかを聞く。<br>CLI: `submodule`（`add`・`remove`・`set-url`・`set-branch`・`sync`）。<br>TUI: 行の右端に印。コマンドの一覧に Update Submodules・Add Submodule、submodule の行で `e` URL、`B` 追うブランチ、`x` 外す（`d` で .git/modules も消す）、`y` Sync URLs。<br>iOS: Update… はサブメニュー（--recursive・--remote・両方）。Remove は `.git/modules` を残すか消すかの 2 つのボタンで聞く。 |
| submodule: リポジトリのデータを .git/modules に移す・それぞれで命令を動かす | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | VSCode: Run in Each Submodule… の出力は出力パネルに出る（アプリの Activity にあたる）。<br>CLI: `submodule absorb`・`submodule foreach`。<br>TUI: submodule の行で `a`・`F`。命令の出力は `!` で出す。<br>iOS: Run in Each Submodule… の出力は終わってから見せる。 |
| Working Copy の下の worktree と変更の数（✎ ⌂ ⑂） | ✓ | ✓ | ✓ | ✓ | △ | △ | ✓ | VSCode: 印は行のアイコン。ほかの worktree が checkout しているブランチは ⌂ か ⑂ だけ（worktree の名前はツールチップ）で、Checkout の代わりに Open Worktree。<br>CLI: `worktree list --changes`。<br>TUI: 2 つ以上あればサイドバーに（フォルダ・ブランチ・変更の数）。Working Copy の下ではない。<br>iOS: 2 つ以上あるとき、Working Copy の下に。 |
| shallow clone・partial clone（History）と sparse checkout（Working Copy）の印 | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | VSCode: History の上の Shallow・Partial（Partial は押すと中身をすべて取る）。sparse checkout なら Working Copy の行に「· some folders」。<br>TUI: 一番上の行のブランチの後ろに [shallow]・[partial]。sparse checkout は Working Copy の一覧の上に知らせ。<br>iOS: History の行（shallow・partial）と Working Copy の行（sparse）の右端にアイコン。Mac と同じ。 |

## 1. タブと窓

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS | Notes |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: | --- |
| 窓の中のリポジトリのタブ | ✓ | ✓ | ✓ | n/a | n/a | n/a | n/a | Windows: 後ろのタブもリポジトリを開いたまま。戻ると、離れたときの画面を描き直す。<br>TUI: タブも窓もない。ほかの worktree で Enter、Quick Open で、TUI をそこで開き直す。<br>iOS: iPadOS の窓にタブはない。リポジトリごとに窓で開く |
| 別の窓（New Window） | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ | Windows: New Window は今のリポジトリの窓を開き、Repositories を出す。タブは引いてほかの窓へ移すか、外へ引き出して新しい窓にする。Window のメニューに窓が並ぶ。<br>iOS: iPad で、リポジトリ名のメニューと Repositories の + の New Window が Repositories の画面の窓を開く。リポジトリの行は Open in New Window |
| 起動時に窓とタブを戻す | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ | iOS: 窓ごとに開いていたリポジトリをその窓で開き直す（iPad は窓ごと。リポジトリを閉じると忘れる）。 |
| SSH・daemon のリポジトリのつなぎ中のタブ（Cancel・Try Again） | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ | iOS: 接続の画面（タブはない）。つないでいる間は Cancel、失敗・取り消しの後は Try Again。 |
| 題に未コミットの ● と ahead/behind | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ | GTK4: タブの名前に出る。<br>Windows: 窓のタイトルとそれぞれのタブの名前に。<br>TUI: 一番上の行にブランチと ahead/behind。<br>iOS: サイドバーの題と scene の題（リポジトリの名前）に。 |
| 最後の窓を閉じてもアプリは終わらない | ✓ | — | — | n/a | n/a | n/a | n/a | GTK4: GTK のアプリの既定と同じく終わる。<br>Windows: Windows のアプリと同じく終わる。<br>iOS: アプリの終了はシステムが決める。窓を閉じても終わらない |

## 2. ブックマーク（リポジトリの一覧）

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS | Notes |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: | --- |
| All・Favorites・Places・グループのあるリポジトリのページ | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ | TUI: Ctrl-o かコマンドの一覧の Repositories で、画面に重ねる。Quick Open にも並ぶ。<br>iOS: 最初の画面に Favorites・グループ・Bookmarks・Recent・探すフォルダを並べ、Quick Open で絞る。Show で All・Favorites・場所（SSH のホストかペアリングした Mac）・グループに絞る。一覧はこの端末のもの。 |
| 手元・SSH のリポジトリを足す | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ | TUI: リポジトリのページの `a`。この機械のパスか `ssh://host/path` を打つ。<br>iOS: + で SSH 先のリポジトリ（`ssh://user@host/path`）を開かずに足す。手元のリポジトリは当てはまらない。 |
| この機械の探すフォルダー（深さ・見張り） | △ | △ | △ | n/a | n/a | △ | n/a | macOS: 除くものは決まった一覧。<br>GTK4: 除くものは決まった一覧。<br>Windows: 除外は決まったもの。フォルダは Repositories を出している間だけ見張る。<br>TUI: 除外は決まった並び。リポジトリのページの `a` で足し、🔍 の上で `d` 深さ、`r` 探し直し、`x` やめる。ページを開いている間は見張る。<br>iOS: リポジトリは SSH 先だけで、端末では git を動かさない。 |
| SSH 先の探すフォルダー | ✓ | ✓ | ✓ | n/a | △ | ✓ | ✓ | CLI: `find-repositories` がアプリのために探す。<br>TUI: SSH 先のエンジンが探す（要れば、送ってよいか聞いてから）。<br>iOS: Repositories の画面の + の Add a Folder to Scan。フォルダごとの節に Scan Again・Depth・Remove Folder、下に引くと探し直す。エンジンのない SSH 先は、リポジトリを開くときと同じく送ってよいか聞く。 |
| 場所の下のリポジトリのフォルダーの木 | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ | TUI: リポジトリのページの、場所ごとの下。<br>iOS: Repositories の画面の探すフォルダの下。フォルダを押すとたたむ。 |
| 手で作るグループ・行を Favorites やグループへドラッグ | △ | △ | ✓ | n/a | n/a | △ | △ | macOS: グループそのものはドラッグで並べ替えられない。<br>GTK4: グループそのものはドラッグで並べ替えられない。<br>TUI: `g` でグループを打つ。ドラッグはない。<br>iOS: リポジトリのメニューの Group（なし・グループ・New Group…）と、グループごとの節（Rename Group…・Delete Group）。行を Favorites やグループへドラッグできる。グループそのものは、macOS と同じくドラッグで並べ替えられない。 |
| 状態の列（ブランチ・変更・ahead/behind・最後のコミット・開いた時）、並べ替え、列の順の入れ替え | ✓ | ✓ | ✓ | n/a | n/a | △ | ✓ | TUI: `s` で並べる列を替える。列は並べ替えられない。<br>iOS: 行に場所と最後に開いた時を出す。Sort By（Manual・Name・Last Opened）でお気に入り・グループ・ブックマークを並べる。リポジトリはどれも SSH 先で、macOS も SSH 先のブランチ・変更・最後のコミットは開くまで — なので、その列は空になる。UIKit の一覧には入れ替える列がない。 |
| お気に入り・表示名・色のラベル | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ | TUI: リポジトリのページの `*`・`n`・`c`。<br>iOS: リポジトリの長押しで Add to Favorites・Rename…・Color Label。 |
| タブ・窓で開く、Finder（ファイル）・Terminal・エディタ | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ | GTK4: 知っているコードエディタと「その他…」で選んだプログラム以外は、inode/directory を宣言しているアプリだけがフォルダを開く。<br>Windows: エクスプローラー・Windows Terminal（なければ cmd）・Settings で選んだエディタ。<br>TUI: Enter でそこで開き直す。`t` でそのフォルダのシェル（端末を渡す）、`e` で git のエディタ、`o` でファイルの窓。<br>iOS: iPad の Open in New Window（Repositories とリポジトリの切り替え）。ファイル・端末・エディタはない（リポジトリは SSH 先にあり、iOS のアプリはそこを開けない） |
| 選んだリポジトリを Fetch | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ | Windows: Ctrl・Shift で行を選び、選んだ行のメニューの Fetch で、選んだものすべてを fetch する。<br>TUI: `v` で行に印をつけ、`f` で裏で Fetch。SSH 先のリポジトリは共有の daemon 越しに（要れば、エンジンを送ってよいか聞いてから）。<br>iOS: Repositories の画面の Select で行を選び、Fetch で 1 つずつ fetch する。失敗したものは理由とまとめて知らせる。 |
| Quick Open（あいまい検索） | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ | TUI: 命令の一覧の Quick Open が、アプリと同じものを並べる: 共有のブックマーク（`bookmarks.json`。お気に入りを先に）、最近開いたもの（`recent.json`）、手元の探すフォルダの下で見つけたもの（裏で探す。SSH 先のフォルダは探さない）。Enter で TUI をそこで開き直す。<br>iOS: Repositories の画面の検索で、ブックマークと最近のリポジトリの名前・場所をアプリの Quick Open と同じ付け方で絞る。 |
| ツールバーのリポジトリ名で切り替える | ✓ | ✓ | ✓ | ✓ | n/a | n/a | ✓ | VSCode: Select Repository でワークスペースのリポジトリから選ぶ。<br>TUI: Quick Open が代わり。<br>iOS: サイドバーの上のリポジトリの名前（iPad では History の上も）で、Favorites・Bookmarks・Recent から切り替える。All Repositories… もある。 |
| Clone（自分の GitHub のリポジトリから選ぶ） | ✓ | ✓ | ✓ | n/a | △ | △ | ✓ | VSCode: VSCode 自身の Git: Clone。<br>CLI: `clone <url>` だけ。<br>Windows: clone したものは新しいタブで開く。<br>TUI: Quick Open に URL を打つ。GitHub はない。<br>iOS: Clone… は開いているリポジトリの Fetch のボタンのメニューにある（メニューバーがない）。その SSH 先に clone し、clone したものを開く（iPad は新しい窓）。 |
| Clone: 取得する範囲（すべて・中身は必要なときに・最近の履歴）と、一部のフォルダだけ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | ✓ | VSCode: VSCode の Git: Clone が代わり。<br>CLI: `clone --filter`・`--depth`・`--sparse`。<br>TUI: 場所の次に聞く。 |
| Subtrees のグループ（git に git subtree があるとき）: 追加・Pull・Push・Split、相手と squash を覚える | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | VSCode: 値は入力欄、squash は一覧で聞く（シートではない）。<br>CLI: `subtree`。<br>TUI: コマンドの一覧の Add Subtree、subtree の行の `p` `P` `t`。相手は一番下の行に打ち、squash もそこで選ぶ。<br>iOS: Add Subtree… は Working Copy の行のメニューにもある（メニューバーがない）。squash はボタンで選び、前の選び方を先に出す。 |
| Clone: submodule も取り出す | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | ✓ | VSCode: VSCode の Git: Clone が代わり。<br>CLI: `clone --recurse-submodules`。<br>TUI: clone の前に聞く。 |
| 新しいリポジトリの Init | — | — | — | n/a | — | — | — | macOS: docs/ux.md の File メニューにあるが、作っていない。 |

## 3. Settings

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS | Notes |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: | --- |
| 窓の高さを選んだタブの中身に合わせる | ✓ | ✓ | n/a | n/a | n/a | n/a | n/a | macOS: macOS 15 以降。14 は手で大きさを変える。<br>GTK4: タブを選んだときと、窓を出している間は 0.4 秒ごとに測る。<br>Windows: 設定は本体の窓の中の 1 ページ（Ctrl+,）で、WinUI のアプリの設定ページと同じく独立した窓ではない。<br>iOS: Settings はシートで、大きさはシステムが決める |
| General: 開いたリポジトリをブックマークする | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ | TUI: 設定のページはない。設定はアプリと `amonhen run` が変え、TUI は読む。マウスの既定は `settings.json` の `tui.mouse`。<br>iOS: Settings（Repositories の画面の ⚙︎）で。 |
| General: 起動時に開き直す・既定はタブか窓か | — | — | — | n/a | n/a | n/a | — | macOS: いつも開き直し、切り替えはない。<br>GTK4: いつも開き直し、切り替えはない。 |
| General: 自動で fetch | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ | VSCode: VSCode の `git.autofetch` が代わり。<br>Windows: Windows: 失敗はステータスバーに添える。<br>iOS: リポジトリの Settings の This App に Fetch automatically。アプリが前にある間だけ取る。 |
| General: 外のエディター | ✓ | ✓ | ✓ | n/a | n/a | n/a | n/a | GTK4: コードエディターは desktop のエントリーで macOS 版と同じ順に探す。なければテキストエディター（オフィスのアプリは選ばない）。Other… ではプログラムを選ぶ。<br>Windows: 知っているコードエディタはインストール先か PATH の起動用のスクリプトから、macOS 版の順に探す。なければメモ帳（フォルダは開けない）。その他… で実行ファイルを選べる。<br>TUI: git のエディタ。<br>iOS: リポジトリは SSH 先にあり、iOS のエディタではそこを開けない |
| General: 端末と diff のツール | — | — | — | n/a | n/a | n/a | — |  |
| Git: 機械全体のページ（Author and Signing・Commits・Operations・Working Copy・Keys and Values） | ✓ | ✓ | ✓ | — | △ | n/a | n/a | CLI: `amonhen run` から。<br>iOS: 端末では git が動かない。SSH 先のページは下の行。 |
| Git > Commits: 共有のメッセージのテンプレート | ✓ | ✓ | ✓ | — | — | n/a | ✓ | iOS: リポジトリの Commits のページの Shared Templates（機械全体のページがない）。アプリに置き、どのリポジトリでも使う。 |
| Git > Programs: git・gpg・ssh-keygen・gpgsm | ✓ | ✓ | ✓ | n/a | △ | n/a | n/a | VSCode: 拡張は、ここで機械に選んだ git を動かし、選んでいなければ VSCode の `git.path`。gpg・ssh-keygen は git の設定で決まる。<br>CLI: `amonhen run`（`programs`・`setMachineGit`）から。<br>Windows: Settings の Git に。<br>iOS: 端末では git・gpg・ssh-keygen を動かさない。SSH 先のものが動く。 |
| Git > この機械の Environment Variables（渡す・秘密を隠す） | ✓ | ✓ | ✓ | n/a | n/a | n/a | n/a | VSCode: VSCode の環境が代わり（拡張はそれを daemon に渡す）。<br>iOS: 端末ではプロセスを起動しない。SSH 先の環境変数はそのページにある。 |
| Environment Variables: ログインシェルのものを使う（Read Again・SSH agent） | ✓ | — | — | n/a | n/a | n/a | n/a | GTK4: 外した。Linux のセッションはすでに持っている。<br>Windows: 外した。Windows はログインシェルを経ずに利用者の環境をアプリに渡す。<br>VSCode: VSCode の環境が代わり（拡張はそれを daemon に渡す）。<br>iOS: 端末にログインシェルはない。SSH 先の切り替えはその環境変数のページにある。 |
| Git: ローカル（この機械）と SSH 先を 1 つのタブに | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ | Windows: 設定の 1 ページ。ローカルのページは Git と環境変数。<br>iOS: Settings > SSH Hosts のホストに、接続・環境変数と、そのホストのすべてのリポジトリの git のページ。ローカルはない（iOS に git はない） |
| SSH Hosts: + / − の付いたホスト、届かないものは薄く | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ | VSCode: Remote-SSH が受け持つ。<br>iOS: アプリの Settings の SSH Hosts。Add an SSH Host…、スワイプで Forget（リポジトリがあれば聞く）、つながらないものは薄く。SSH 先を開くと接続・環境変数・すべてのリポジトリの git のページ |
| SSH Hosts > Connection: 状態・Check Connection・エンジン | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ | iOS: Settings の All Repositories on（ホスト名）の Connection に、状態・Check Connection・使うエンジン（SSH 先のファイルはパスを選ぶシートで）・使っているエンジン・When none fits。 |
| SSH Hosts > Connection: 署名の確かめ方 | ✓ | ✓ | ✓ | n/a | n/a | n/a | n/a | iOS: 端末に gpg・ssh-keygen がない。署名は SSH 先の git と鍵で検証する。 |
| SSH Hosts > Connection: 探すフォルダー | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ | iOS: Repositories の画面と同じフォルダ。深さを選び、スワイプで消す。 |
| SSH Hosts: ホストのすべてのリポジトリの git のページ | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ | iOS: Settings の All Repositories on（ホスト名）に、Author and Signing・Commits・Operations・Working Copy・Keys and Values。SSH 先の ~/.gitconfig に書く。 |
| SSH Hosts: ホストの Environment Variables（ログインシェルの切り替え） | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ | iOS: Settings の All Repositories on（ホスト名）の Environment Variables に、ログインシェルの切り替えとエンジンの環境変数（検索できる。秘密の値は触れるまで伏せる）。 |
| ホスト・この機械の列で選ぶパスのシート | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ | Windows: Repositories の「リポジトリを追加」「スキャンするフォルダを追加」と SSH 先のフォルダ。ファイル > 開く… と Clone は Windows 標準のダイアログ。<br>iOS: SSH 先のフォルダとファイル。iPad は macOS と同じ列で（プログラムとエンジンは実行できるものだけ、よく使う場所、矢印のキー）、iPhone は画面が狭くて列が並ばないので 1 段ずつ。この端末にはリポジトリを置かないので、この端末のパスを選ぶものはない |
| Accounts: GitHub（CI の状態・アバター） | ✓ | ✓ | ✓ | — | n/a | — | ✓ | iOS: アプリの Settings の GitHub の節。SSH 先の gh で読む |
| Appearance: History の順・1 行・行の項目・アバター | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ | TUI: `o`・`z` で、その回だけ順と畳み方を変える。<br>iOS: Settings の History で、並び順・1 行の表示・アバター・行の項目。 |
| Appearance: フォント・グラフの色 | — | — | — | n/a | n/a | n/a | — |  |
| Theme: ウインドウの背景（透過とぼかし・背景画像・ツールバーの色・リポジトリごと） | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ | GTK4: ぼかしはない（GNOME で窓の後ろをぼかせるのは GNOME 51 と GTK 4.24 から。`ext-background-effect-v1` を使うが、アプリはまだ使っていない）。透かすにはコンポジタが要る。<br>Windows: ぼかしの強さは Acrylic で決まっている。<br>iOS: 背景画像（置き方・透過率）とツールバーの色・その濃さ。リポジトリごとにも変えられる（リポジトリの一覧の「ウインドウの背景…」）。iOS の窓は後ろを透かせないので透過とぼかしはない。 |
| Theme: 構文と差分の色（内蔵のテーマ・VSCode のテーマ・差分は標準の色） | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ | VSCode: VSCode 自身のテーマに従う。<br>Windows: Windows のアプリ モード（明るい・暗い）に合わせ、外観ごとにテーマを選ぶ。<br>TUI: 端末の色に従う。<br>iOS: 明るい・暗い外観それぞれに同じ内蔵のテーマ、ファイルから読み込む VSCode のテーマ、差分の標準の色。Settings > Theme で |
| Diff & Merge: 開いたときに迷わないコンフリクトを解く | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ | iOS: ファイルを開くと確かな規則をかける（Settings の This App で切れる）。いくつ解いたかと Undo で戻せることを知らせる。 |
| Diff & Merge: unified/split・空白・前後の行・折り返し・タブの幅 | — | — | — | — | n/a | n/a | — |  |
| AI: 使う AI・CLI の場所と版・モデル・言語・リポジトリごとの許可 | ✓ | ✓ | — | — | n/a | — | ✓ | どちらのアプリも CLI のログインの状態は読まない。CLI がなければ、入れてサインインするよう案内する。<br>iOS: 端末の Apple Intelligence か、リポジトリの SSH 先の Claude Code・Codex。モデル・言語・リポジトリごとの許可。SSH 先の CLI の場所と版は、リポジトリの窓から開いた Settings と SSH 先の「接続」のページに出る。 |
| 目的ごとの AI のプロンプト（編集・既定に戻す・試す） | ✓ | ✓ | — | — | n/a | — | ✓ |  |
| AI のプロンプト: 目的ごとのタブ、その場で編集 | ✓ | ✓ | — | — | n/a | — | ✓ |  |
| Performance: commit-graph・共有の daemon | ✓ | ✓ | ✓ | ✓ | n/a | n/a | ✓ | VSCode: VSCode の設定の `amonhen.writeCommitGraph`・`amonhen.daemon.enabled`・`amonhen.daemon.path`。<br>iOS: Settings に Write commit-graph automatically（開いたときと Fetch・Pull の後に SSH 先で書く）。iOS はほかのプロセスを動かさないので共有の daemon はない。窓どうしは SSH 先ごとに 1 本の SSH の接続を使い回す。 |
| Performance: fsmonitor | ✓ | ✓ | ✓ | ✓ | n/a | n/a | n/a | GTK4: Linux・BSD では、エンジンを git の fsmonitor の hook（`amonhen fsmonitor-watchman`）にして Watchman を使う。Watchman がないか、git が 2.26 より古い（hook の版 2 がない）と押せない。<br>VSCode: VSCode の設定の `amonhen.fsmonitor`（既定はオン）。<br>iOS: リポジトリは SSH 先だけで、端末では git を動かさない。 |
| Performance: 永続キャッシュの場所・大きさ・消去 | ✓ | ✓ | ✓ | — | △ | n/a | ✓ | History と AI の結果を 1 行ずつ、大きさと「消去」。CLI: `log --rebuild`・`daemon rebuild`。<br>Windows: History だけ（AI はない）。<br>iOS: Settings の Caches に History と AI の結果を、それぞれ何に使うかと大きさ、Clear つきで。 |
| 設定の変更の Undo・Redo | △ | △ | △ | n/a | n/a | n/a | △ | macOS: Git のページとリポジトリの設定だけ。<br>GTK4: Git のページとリポジトリの設定だけ。<br>Windows: Git のページとリポジトリの設定だけ（文字の欄の外で Ctrl+Z・Ctrl+Shift+Z）。<br>iOS: macOS と同じ範囲。リポジトリの設定、SSH 先のすべてのリポジトリ（リポジトリからも SSH Hosts からも）、プログラム、SSH 先のログインシェルの切り替え。ページの上の Undo（長押しで Redo）、⌘Z・3 本指 |

## 4. リポジトリの設定

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS | Notes |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: | --- |
| 設定のページ（ページの一覧・git の行・行ごとの出どころ・↩︎・ⓘ） | ✓ | ✓ | ✓ | ✓ | n/a | n/a | ✓ | VSCode: メインビューの Repository Settings（エンジンがあるとき）で、このリポジトリの設定だけ。<br>Windows: ページを左に並べる（一般・Git・表示・差分とマージ・パフォーマンス）。設定の行には設定元・↩︎・ⓘ（段ごとの値をツールチップで）。<br>TUI: 設定のページはない。アプリと `amonhen run` が変える。<br>iOS: サイドバーの Workspace の Settings にページを並べ、ページは右に開く（iPhone では進む）。行の下に出どころ、このリポジトリで上書きしている間は ↩︎、ⓘ は吹き出し。git の行は SSH 先の Programs のページを開く（SSH 先の git・gpg・ssh-keygen・gpgsm。その他… は SSH 先の中を見て選ぶ）。 |
| Author and Signing（署名の選択・集めた鍵・mailmap） | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ | VSCode: 鍵は今の形式のものだけを集める。<br>CLI: `amonhen run`（`signingKeys`・`configSet`）から。<br>iOS: 鍵は SSH 先で集める。Allowed signers と mailmap のファイルは SSH 先のフォルダをたどって選ぶ（パスを打つこともできる）。 |
| Commits: メッセージのテンプレート（なし・共有・独自・ファイル） | ✓ | ✓ | ✓ | △ | △ | n/a | ✓ | VSCode: なし・このリポジトリ専用（その場で書く）・ファイル（行の下に最初の数行を出す）。共有のテンプレートはない。<br>CLI: `amonhen run` から。<br>iOS: なし・このリポジトリ専用（その場で書き、コミットのメッセージに入る）・ファイル（SSH 先のフォルダをたどって選ぶか、パスを打つ）。共有のテンプレートはこのアプリの一覧で、同じページの Shared Templates で作って編集し、選んだものがコミットのメッセージに入る。Mac で選んだ名前が一覧になければ、出して外せる。 |
| Branches: 既定のブランチを選ぶ | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ | CLI: `amonhen run` から。 |
| Operations: pull・fetch.prune・autostash・updateRefs・コンフリクトの書き方・rerere | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ | CLI: `amonhen run` から。 |
| rerere: 1 つの解決を忘れる（マージエディタ）・すべて忘れる（リポジトリの設定） | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ | VSCode: rerere が解決したコンフリクトの Working Copy の右クリックに Forget Resolution（マージエディタは VSCode のもの）、Repository Settings > Operations に Forget All…。<br>CLI: `amonhen run`（`forgetResolution`・`forgetAllResolutions`）から。<br>iOS: rerere が当てたときはマージエディタの ⋯ の Forget This Resolution、Settings の Operations に Forget All…。 |
| Working Copy: 改行・実行ビット・`.git/info/exclude` の編集 | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ | CLI: `amonhen run` から。 |
| Remotes: 表と、つながるか確かめるシート | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ | VSCode: 表と行ごとのボタン（Edit URL…・Push URL…・Check・Prune・Rename…・Remove…）と Add…。値はシートでなく入力欄で聞く。<br>CLI: `amonhen run` から。<br>iOS: 一覧で、リモートを押すとシート（名前・URL・指す先・Check Connection）。スワイプかコンテキストメニューで Prune・Remove。 |
| Hooks: 表・Enabled・スクリプト・Create Hook… | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ | VSCode: Open で VSCode のエディターにスクリプトを開く。<br>CLI: `amonhen run` から。<br>Windows: Windows ではフックを止められない（git が実行の許可にかかわらず動かす）。Edit With はない<br>iOS: フックを押すとスクリプトを編集できる。Save しても Enabled はそのまま。 |
| リポジトリが設定するプログラム（フック・`.git/config`）を許可するまで止める: 帯・確認のシート・Hooks・LFS のスイッチ | ✓ | — | — | n/a | ✓ | — | — | VSCode: VSCode の Workspace Trust に任せる。<br>CLI: `amonhen programs [allow \| revoke]`。`status`・`diff` は、止めているときにそう言う。 |
| LFS: 入っているか・パターン・Track Pattern…・ファイルの数 | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ | CLI: `amonhen run` から。<br>iOS: パターンはスワイプで外す。 |
| Keys and Values（git config の表、Basic / Customized / All、Combined / Levels） | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ | VSCode: Basic / Customized / All、Combined / Levels と検索。section ごとの組、列での並べ替え、いくつもある値はすべて出す。値は入力欄で変える。<br>CLI: `amonhen run`（`configList`・`configSet`）から。<br>iOS: Basic / Customized / All と検索、Combined（効いている値と出どころ）か Levels（段ごとの列の代わりに段ごとの行と値、効いている値は太字）。行を押してこのリポジトリの値を書き、スワイプで消し、+ でキーを足す。 |
| 要る git の版を添えて行を無効にする | ✓ | ✓ | ✓ | ✓ | n/a | n/a | ✓ | Windows: 取得とフォルダの行（partial clone・sparse checkout・maintenance） |
| git の行にリポジトリの形（shallow・partial・sparse・maintenance） | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ | CLI: `status` が shallow・partial・sparse を添える。 |
| 取得とフォルダ: shallow clone の履歴を取り足す（数・日付まで・すべて） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | CLI: `amonhen run`（`deepen`・`unshallow`）から。<br>TUI: History の `+`。 |
| 取得とフォルダ: partial clone の中身をすべて取る（git 2.36） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | CLI: `amonhen run`（`fetchAllContents`）から。<br>TUI: History の `+` から `c`。 |
| 取得とフォルダ: sparse checkout のフォルダを HEAD の木から選ぶ（git 2.25） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: フォルダは HEAD の木を一覧でたどって選ぶ。<br>CLI: `amonhen run`（`sparseCheckout`・`treeFolders`）から。<br>TUI: Working Copy の `W`。フォルダを打ち、Tab で HEAD の木から補う。空ならすべて取り出す。<br>iOS: フォルダは HEAD の木をシートでたどって選ぶ。外すのはスワイプ。 |
| 取得とフォルダ: git maintenance の切り替え（git 2.31） | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ | CLI: `amonhen run`（`maintenance`）から。 |

## 5. ツールバー

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS | Notes |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: | --- |
| 履歴のない新しいブランチ（空から・ファイルを残して） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: コマンドパレットと Branches のグループの右クリックから。<br>CLI: `amonhen run`（`createOrphanBranch`）から。<br>TUI: 命令の一覧から。<br>iOS: Branches の見出しの長押しのメニューに。 |
| ブランチの切り替え（あいまい検索・最近・追跡・新しいブランチ） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: Switch Branch…（QuickPick）。サイドバーの ⋯・Branches の見出し・コマンドパレットから。⌘⇧B は VSCode のビルドのタスクなので近道はない。<br>CLI: `amonhen run` から。<br>TUI: `Ctrl-b`（HEAD の reflog から最近のものを先に、打った語で絞る。リモートのものは追跡するブランチを作り、合うものがなければ新しいブランチ）か、サイドバーのブランチで `c`。<br>iOS: 左上のブランチ名で、手元とリモートのブランチの一覧と探す欄を出す。あいまいな一致、最近切り替えたものを先に印つきで、リモートのものは追跡するブランチを作り、ない名前なら作る行を出す。 |
| Fetch のシート（すべてか 1 つのリモート、prune を示す） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: リモートが 1 つならモーダル、いくつもならすべてか 1 つを QuickPick で。<br>CLI: `amonhen run` から。<br>TUI: `f` で一番下の行で尋ねる。`a` ですべてのリモート、数字で 1 つ。prune の設定を示す。<br>iOS: リモートが 1 つなら確認、いくつもあればすべてか 1 つを選ぶシート。効いている prune の設定を名指す。 |
| Pull のシート（コミット・merge / rebase / ff-only・なければ上流） | ✓ | ✓ | ✓ | ✓ | △ | △ | ✓ | VSCode: メインビューが開いていればシート（取り込み方ごとの前と後の絵、コミット）。なければ QuickPick。コンフリクトの見込みはない。<br>CLI: `amonhen run` から。<br>TUI: `p`。分かれているときだけ、コンフリクトしそうなファイルを言ってから、git の設定のほかに merge か rebase を選ばせる。そうでなく上流が進んでいれば、数と 3 つまでの件名を添えて尋ねる。上流がなければ、取り込むリモートのブランチを選ばせて上流にする。上流だけが進んでいれば fast-forward only も選べる。手元だけのコミットは数だけで、一覧はない。<br>iOS: git の設定・merge・rebase・ff-only を選ぶシートに、取り込むコミットとこちらだけのコミット、上流がなければ取り込むリモートのブランチ、選んだ取り込み方の前と後の絵（幅があれば左右、なければ上下）と、両方に新しいコミットがあればコンフリクトの見込み（rebase では目安）。 |
| Push のシート（注意・コミットと差分・lease 付きの Force Push） | ✓ | ✓ | ✓ | ✓ | △ | △ | ✓ | VSCode: メインビューが開いていればシート（push・force push の後の絵、注意、送るコミット、上流から消えるコミット、Pull… か lease 付きの Force Push）。なければ同じ中身の QuickPick。送る変更すべてとそれぞれのコミットは、選ぶと差分を複数ファイルの diff エディタで開く（シートは閉じない）。上流のないブランチの Force Push は、Push と同じく Publish になる。<br>CLI: `amonhen run` から。<br>Windows: 窓の 85% の ContentDialog（窓の大きさを変えると合わせ直す）。左に送るコミット、右に選んだものの差分。ContentDialog なので、窓の外に出したり、動かしたり、大きさを変えたりはできない。<br>TUI: `P` はコミットの数と 3 つまでの件名を添えて尋ね、上流が進んでいれば lease 付きの Force Push とその絵も出す。差分はない。<br>iOS: 送るコミットと push の後の絵のシート。上流が先にあれば、上流から消えるコミット・Pull…・lease 付きの Force Push も。注意（既定のブランチへ直接・整理し忘れのコミット・秘密らしきファイル・バイナリ）を上に橙で出す。「送る変更すべて」でファイルとその差分、コミットを押すとその詳細を、シートの中のページで開く。 |
| Publish（リモートと名前を選ぶ） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | CLI: `amonhen run` から。<br>TUI: 上流のないブランチで `P`。<br>iOS: リモートと向こうの名前を選ぶシート。そのブランチがもうあれば Set Upstream。 |
| Merge（fast-forward だけ・no-ff・squash の選択） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: メインビューが開いていれば、取り込み方ごとの絵の付いたシート。なければ一覧。選ぶことが確認を兼ねる。<br>CLI: `amonhen run` から（`mode`）。<br>TUI: サイドバーで `m`。<br>iOS: サイドバーのブランチ・タグの長押しの Current Branch から。シートで取り込み方を選び、その説明、コンフリクトの見込み、git の設定のとおりなら前と後の絵。 |
| いくつもを 1 つにマージ（順番・コンフリクトの見込み） | ✓ | ✓ | ✓ | ✓ | △ | △ | ✓ | VSCode: 選んだ順。Change the Order… で merge する順に 1 つずつ選び直す（QuickPick ではドラッグできない）。最後より前のものがぶつかりそうなら、それを最後に回す項目も出す。<br>CLI: `merge-check` で確かめ、マージは `amonhen run` から。<br>Windows: History の選択から。順（ドラッグ）、ぶつかる見込みと最後に回す、取り込み方、1 つずつ、メッセージ、前と後の絵、git が断ったら 1 つずつ Merge。<br>TUI: サイドバーの `v` で印をつけた ref で `m`。印をつけた順に、それぞれが持ち込むコミットの数とコンフリクトの見込みを添える。`l` でコンフリクトしそうな最初のものを最後に回す。ほかの並べ替えはない。<br>iOS: History で選んだコミットの Merge N into …。順は選んだ順（上から）で、Change the Order… の一覧でドラッグして並べ替えると調べ直す。最後より前で 1 つぶつかるなら Put … Last も選べる。 |
| 前と後を描く Rebase のシート | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: メインビューが開いていれば絵の付いたシート。なければダイアログに、今と rebase の後のコミットを文で並べる。<br>CLI: `rewrite-preview` が出し、rebase は `amonhen run` から。<br>TUI: サイドバーで `r`。絵は画面に重ねる。<br>iOS: サイドバーのブランチ・タグの長押しの Current Branch から。シートに絵、コミットごとの見込み、積み重ねたブランチも動かすかの選択。 |
| Stash（メッセージ・未追跡を含める） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | CLI: `amonhen run` から。<br>TUI: `s`。<br>iOS: サイドバーの Working Copy・Stashes の行の長押しのメニューの Stash Changes…（メニューバーがない）。シートで選ぶ。 |
| Stash: stage した変更だけ・index を残す・選んだファイルだけ | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: アプリのシートと同じく、Stash はすべての変更か stage した変更だけかを聞き、続けて stage した変更を残す・untracked を含めるを組み合わせて選ぶ（前の 2 つはエンジンがあるとき）。Working Copy のファイルの右クリックに、そのファイルか選んだファイルの Stash…（選び方は同じ）。<br>CLI: `amonhen run`（`stashPush` の `staged`・`keepIndex`・`paths`）から。<br>TUI: `s` で `k` index を残す、`s` stage したものだけ、Working Copy では `f` 選んでいるファイルだけ。<br>iOS: アプリのシートと同じ。Working Copy の行の長押しの Stash… はそのファイルだけ、Select でいくつも選べば Stash N Files… で選んだファイルだけ。 |
| ignore されたファイルを消す（先に一覧） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: コマンドパレットと、サイドバーの Working Copy の行の右クリックから。一覧は選ぶもので、はじめはすべて選んである。<br>CLI: `amonhen run`（`ignoredFiles`・`deleteIgnored`）から。<br>TUI: 命令の一覧から。<br>iOS: Working Copy の行の長押しのメニューに。 |
| 最新の stash を Pop（先に尋ねる） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: Stashes の見出しとコマンドパレットの Pop Latest Stash…。行の Pop も尋ねる。<br>CLI: `amonhen run` から。<br>TUI: `S`。stash の名前とメッセージを出して尋ねる。サイドバーの stash の `a`・`o` も同じ。<br>iOS: サイドバーの Stashes の行の長押しのメニューの Pop Latest Stash…（メニューバーがない）。 |
| Activity のくるくると数 | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | VSCode: VSCode の進み具合の知らせ。<br>TUI: 一番上の行に動いている操作の名前。<br>iOS: 操作の間はツールバーで回り、2 つ以上なら横に数を出す（VoiceOver も数を読む）。 |
| Refresh・Rebuild History・Verify Signatures Again | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: Rebuild History はサイドバーの ⋯ とコマンドパレットから。エンジンがあれば。Verify Signatures Again も同じ所から。エンジンがなくても。<br>CLI: `log --rebuild`・`daemon rebuild`。<br>TUI: `Ctrl-r` で Refresh、命令の一覧に Rebuild History と Verify Signatures Again。`Ctrl-l` は読み直さずに画面を描き直す。<br>iOS: History を下に引くと Refresh。3 つとも Fetch の長押しのメニューに。 |
| 直前の操作の Undo（尋ね、何を戻すか示す） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | VSCode: 上の Undo とコマンドパレットは尋ねる。操作の直後に押す知らせの Undo は尋ねない。<br>CLI: `undo`（先に見るなら `--peek`）。<br>TUI: `u`。<br>iOS: ツールバーの Undo。ブランチが動くときは絵つきのシートで。 |
| 範囲付きの History の検索（件名・作者・ID・パス・中身） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | VSCode: エンジンがあるとき。欄の前の ▾ に、アプリと同じ 9 つの探し方。<br>CLI: `log <query>`。<br>TUI: History で `/`。<br>iOS: History の下の検索バー。9 つの絞り方は欄の候補に出る。 |
| ahead/behind のバッジ | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: サイドバーのブランチの行に出る。<br>CLI: `status` に出る。<br>TUI: サイドバーのブランチと一番上の行に出る。<br>iOS: Push と Pull のボタンに出る。 |
| ツールバーのカスタマイズ | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ | GTK4: パレットは NSToolbar と同じ使い方で、シートと同じく見出しの下に中身に重ねて出し、窓の大きさは変えない。見出しはアイコンだけなので、表示（アイコンと文字）は選ばない。Repository のメニューと主メニューはメニューバーの代わりなので動かない。<br>Windows: パレットは NSToolbar のシートと同じく中身の上に出す。窓の見出しはドラッグを受けないので、ツールバーはシートの一番上の並びで編集する（見出しのツールバーは薄くなり、変えるたびに映る）。項目・スペース・フレキシブルスペース・既定のセットをその並びに引いて足し、並びの中で引いて並べ替え、パレットへ引くかほかの所に落として外す。表示でアイコンとテキスト・アイコンのみ・テキストのみを選ぶ。<br>TUI: ツールバーはない。操作はキー。<br>iOS: Customize Toolbar…（Fetch の長押し、iPad のメニューバーの表示）は Windows 版と同じパレットのシート。窓のバーはシートからのドラッグを受けないので、シートの上の段でツールバーを編集し、バーも変えるたびに同じになる（どの窓でも同じ）。項目・スペース・フレキシブルスペース・デフォルトセットをその段にドラッグして置き、段の中のドラッグで並べ替え、パレットやほかの場所にドラッグすると外す（長押しでも足し外しできる）。置けるのは macOS の項目のうち iOS にあるもの（Repository・Branch・Repositories・検索・Undo・Fetch・Pull・Push・Merge・Rebase・Stash・Pop・Branch（新しいブランチ）・Activity・再読み込み・AI・その他）と、スペース・フレキシブルスペース（いくつでも）。フレキシブルスペースでバーを分け、前の項目は左に、後の項目は右に寄せる。Merge・Rebase で選べるのはブランチ・タグ・選んだコミット。表示はアイコンのみ・テキストのみ（バーのボタンはどちらか一方しか出せない）。Sidebar は分割の画面のボタン、Terminal・Editor・Finder は開くアプリが iOS にないので置かない（その他には iOS にあるものを置く）。 |
| 120 秒黙った network の git を止める | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | VSCode: エンジンのものと、エンジンを使わないときの拡張自身の fetch・push。<br>Windows: エンジンのもの。<br>TUI: エンジンのもの。<br>iOS: SSH 先のエンジンが止める。 |

## 5a. Stashes

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS | Notes |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: | --- |
| Stashes の表示（一覧と中身） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: サイドバーの一覧で、Show Stash はメインビューに Apply・Pop・Drop・Branch… と一緒に出し、Open Changes は VSCode の複数ファイルの差分。<br>CLI: `refs` が並べ、`show stash@{n}`。<br>TUI: サイドバーに並べ、Enter で stash の差分を詳細に出す。<br>iOS: Workspace のページ。行を押すと中身（ファイルの差分も）。 |
| stash の行の詳細（ブランチ・HEAD に対する元・未追跡） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: アプリの行と同じく、行の説明にブランチ・HEAD に対する元・いつ・未追跡・元の短い ID（元と未追跡はエンジンがあるとき）。行の右クリックに Copy Name。<br>CLI: `amonhen run`（`stashBases`）から。<br>TUI: Enter で stash を出したとき、一番下の行に。<br>iOS: アプリの行と同じく、行の副題に。 |
| Apply・Pop・Drop…（Undo できる）・Branch… | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: Branch… はエンジンがあるとき。Apply・Pop はできれば index も戻す（`--index`）。<br>CLI: `amonhen run` から。<br>TUI: サイドバーで `a`・`o`・`x`・`b`。<br>iOS: 行のスワイプ（Pop・Apply、Drop）と長押し。 |

## 5b. Reflog

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS | Notes |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: | --- |
| 「どのブランチにもない」の付いた Reflog の表示 | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: エンジンがあるときだけ。<br>CLI: `amonhen run` から。<br>TUI: `3`。コミットが History にない行は薄くする。ブランチで `L` を押すとそのブランチの reflog。<br>iOS: Workspace のページ。行を押すとそのコミット。 |
| Reflog の操作（New Branch・Checkout・New Tag・Reset・Show in History・Copy） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | CLI: `amonhen run` から。<br>TUI: `b` で新しいブランチ、`c` で checkout、`T` で新しいタグ、`R` で reset、`H` で Show in History、`Y` でコピー。<br>iOS: 行の長押し。Reset は絵つきのシートで聞く。 |

## 5c. Reset

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS | Notes |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: | --- |
| コミットへ Reset（Soft / Mixed / Hard、Hard は先に stash、Undo できる） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: エンジンがあるときだけ。<br>CLI: `amonhen run` から。<br>TUI: History か Reflog で `R`。<br>iOS: History か Reflog の行の長押しから、絵つきのシートで。 |

## 5d. Range Diff

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS | Notes |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: | --- |
| Range Diff の表示（= ! < >・Changes Only・差分の差分） | ✓ | ✓ | ✓ | ✓ | ✓ | △ | ✓ | CLI: `range-diff`。<br>TUI: 独立したページではなく、Blame・File History と同じ画面に出す。Changes Only は `c`。<br>iOS: 真ん中の列の画面（開いている間は Workspace に行）。Changes Only と Edit Ranges… は ⋯ のメニュー。変わった組は差分の差分、ほかはコミットを開く。 |
| Compare with Previous Version | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | CLI: `range-diff --previous`。<br>TUI: 命令の一覧から。<br>iOS: サイドバーのブランチのメニュー。 |
| History の 2 つのコミット・Reflog の行を 2 つの版として比べる | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | CLI: どの範囲でも。<br>TUI: History で 2 つ選んで `=`、Reflog の行で `=`（今の HEAD と）。<br>iOS: History で 2 つ選んだときの Actions と、Reflog の行のメニュー。 |
| 範囲を直して比べ直す | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | TUI: range diff で `r`。git range-diff と同じ書き方で打つ。<br>iOS: ⋯ のメニューの Edit Ranges…。git range-diff と同じ書き方で打つ。 |

## 6. Working Copy

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS | Notes |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: | --- |
| 1 つのチェックボックスの一覧（☑ ▣ ☐、見出し・フォルダーのチェック） | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | VSCode: エンジンがあれば。なければ Staged と Unstaged の節で、節の行とフォルダにもチェック。<br>TUI: ファイルごとに `[x]` `[-]` `[ ]`。`+` ですべて stage（フォルダはない）。<br>iOS: 行・フォルダ（Tree）・見出しの左のチェックを押すと、その下のすべてを含める・外す。変わり方の印は行の右に出す。 |
| List / Tree / File Name | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | TUI: 一覧の `v` で順に切り替える。フォルダの行で中をまとめて stage し、Enter で畳む。<br>iOS: ファイルの最初の節の見出しの ☰ で選ぶ。フォルダは押すと畳み、長押しで下のファイルを stage・unstage する。 |
| 一覧の Staged と Unstaged の節（1 つの一覧と切り替え） | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ | VSCode: エンジンがあれば ⊟ で切り替える。なければいつも節。<br>iOS: View As の隣のボタンで切り替える。節では行のスワイプで stage・unstage し、節の見出しに Stage All・Unstage All がある。コンフリクトのファイルはどちらでも上の Unmerged の節に出す。 |
| 変更のあるファイルか、作業ツリーのすべてのファイルか | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ | VSCode: エンジンがあるとき。変えたファイルは HEAD → 作業ツリーのファイル全体の差分（行も stage できる）、変えていないファイルは構文の色つきの中身、画像は 1 枚の絵。<br>iOS: コミットの欄の下に Changes と All Files。All Files は HEAD の木に status を重ねたもの（変更を含むフォルダは ●、消したファイルは赤の取り消し線）で、見せ方は 3 つとも同じ。変えたファイルはファイル全体の差分、変えていないファイルは中身を開く。 |
| パスで絞り込む | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | TUI: 一覧の `/`。<br>iOS: Working Copy のページの検索欄。Stage All・Unstage All は出ているファイルだけ。 |
| 行ごとの +/− の数と、ホバーで Discard | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: 行数はエンジンがあるときだけ。<br>CLI: `diff --stat`。<br>TUI: 数は各行の右の端に。ホバーの ↶ か `d` で捨てる。<br>iOS: 数は行の右に節ごとに出す。Discard は行のスワイプ（ホバーはない）。 |
| Space で切り替え、⌫ で捨てる | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | VSCode: Space は選んだファイルすべてに効く（⌘・Ctrl クリック、Shift クリック、Shift+↑↓ でいくつも選べ、Stash… も選んだものに効く）。⌫ と行のチェック・↺ はその行だけ。行の右クリックには、その行の Stage か Unstage（チェックと同じ方）・Discard…、選んだ中の行なら選んだものすべての Stash… がある。untracked の Delete… は Delete File… という名前（VSCode のメニューの名前は固定）。<br>TUI: Space と `d`。<br>iOS: ハードウェアキーボードで。Select で選んだすべてのファイルか、開いている 1 つに効く。⌫ は stage していない 1 ファイルだけで、先に確かめる。Space で節を移ったファイルは選んだまま。 |
| 上のコミットの欄、50/72 の数と本文の目安の線 | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | macOS, GTK4, Windows, VSCode: 右上、差分の上。件名の 1 行に畳める。<br>VSCode: 列が 72 文字より狭いので、目安の線の代わりに、72 を超える本文の行の長さを出す。<br>TUI: 見出しに件名の行の文字数（50 を超えると黄色）。件名の 50 文字・本文の行の 72 文字を超えた分は黄色。<br>iOS: Working Copy の一番上。Message の見出しに 1 行目の長さ（50 を超えたら黄、72 を超えたら橙）、本文の行の 72 文字を超えた分に色を敷く（iPhone の幅に 72 桁は収まらない）。 |
| リポジトリごとの下書き、テンプレートから始める | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | VSCode: `commit.template` だけで、共有のテンプレートは使わない。<br>TUI: 下書きは `<git dir>/amonhen/commit-draft` に置く。テンプレートは `commit.template`（リポジトリ専用のものは SSH 先でも）で、共有のテンプレートは使わない。<br>iOS: SSH の場所ごとに残す。 |
| 最近のメッセージ（⌥↑ / ⌥↓・一覧） | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | TUI: メッセージの欄の Alt-↑ / Alt-↓。一覧は Working Copy の `R`。<br>iOS: 一覧（Message の見出しの時計）と、ハードウェアキーボードでカーソルが 1 行目にあるときの ⌥↑ / ⌥↓。 |
| Conventional の種類・Co-authored-by・Signed-off-by を入れる | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | TUI: Working Copy の `I`。<br>iOS: Message の見出しの ⊕。 |
| `#issue` の補完 | ✓ | ✓ | ✓ | — | n/a | — | ✓ | iOS: メッセージで `#`（`＃` も）を打つと、開いている Issue とプルリクエストのポップオーバー。 |
| Commit and Push・Amend | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | CLI: `commit -m … --amend`。<br>TUI: `Ctrl-p` でコミットしてから push を尋ねる。`a` で amend。<br>iOS: Commit の横の ▾。Amend は直前のメッセージを入れる。 |
| Fixup / Squash Commit For | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | TUI: Working Copy の `F`。Tab で squash! に切り替える。<br>iOS: Message の見出しの ⊕ のメニュー。 |
| hooks の出力のシート | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | TUI: 1 行目を一番下の行に出し、`!` で全部を枠に出す。<br>iOS: SSH 先の活動の記録から、git が書いた出力を読む。コミットの失敗も同じシートで。 |
| Commit が押せない理由を出す | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | ボタンのツールチップに。<br>TUI: 一番下の行に。<br>iOS: ボタンの題の下に。 |
| HEAD → 作業ツリーの 1 つの差分と、行・hunk のチェック | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | macOS: All の側。stage 済みの行はチェックの代わりに塗った帯。<br>VSCode: All の側、エンジンがあれば（同じ帯）。なければ別々の未ステージ・ステージ済みの差分で行をステージ。<br>CLI: `diff --combined`・`stage --rows`。<br>iOS: All の側。変わった行と hunk の頭のチェックは、stage してあれば塗りつぶす。 |
| Unstaged・Staged・All（見る側は Working Copy で 1 つ） | ✓ | ✓ | ✓ | ✓ | ✓ | △ | ✓ | VSCode: エンジンがあれば。なければ Staged と Unstaged の節が、それぞれの側を出す。<br>CLI: `diff`・`diff --staged`・`diff --combined`。<br>TUI: 差分の `s` で側を切り替える。<br>iOS: 差分の上の切り替え。All では変更の行と hunk の頭にチェック（押すか、長押しの Stage・Unstage で hunk・その行）。All を選んだことは覚える。 |
| 変更のない行を畳み、20 行ずつ・すべて開く | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ | VSCode: エンジンがあれば。メニューは VSCode の右クリックのメニュー、Show Whole File は差分の帯のボタン。<br>iOS: Working Copy の差分で。隙間の行のボタンから上・下へ 20 行、すべて、畳む。Show Whole File はすべての隙間を開く。 |
| hunk の見出しの Stage Hunk・Discard Hunk（選ぶと Lines）か変更の帯を、設定で選ぶ | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ | VSCode: エンジンがあれば。設定は `amonhen.diff.lineStaging`。VSCode のメニューの名前は決まっているので、右クリックの項目は数を言わない（Stage Selected Lines）。エンジンがなければ `@@` の見出しに Stage Hunk・Discard Hunk。<br>iOS: Settings の This App の Staging lines で選ぶ。hunk の見出しに Stage Hunk・Discard Hunk（行を選ぶと Lines）、または変更のかたまりの左のバーを押すとそのかたまりを、行の番号を押すとその行を stage する。行の長押しにもある。 |
| 選んだいくつかのファイルの差分を並べる | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ | macOS, GTK4, Windows: 一度に開いて並べるファイル（Settings > 差分とマージ）の数まで。<br>VSCode: エンジンがあるとき、`amonhen.diff.filesToOpenTogether` の数まで。見出しの ⋯ と右クリックに Stage（Unstage）・Discard…。<br>iOS: Working Copy で選んだときのメニューの Show Diff of N Files。一度に開いて並べるファイルの数まで。見出しの長押しでそのファイルの差分を開く。 |
| 行の範囲の選択、J/K・⌥J/⌥K | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | TUI: `v` で範囲を始め、`[` `]` で hunk の見出しへ。<br>iOS: 行の番号をなぞるとその行を stage・unstage する。行を押して選ぶと、Space と長押しがその行に効く。J・K と ⌥J・⌥K はハードウェアキーボードで。 |
| 重ねられないファイルの Unstaged / Staged の切り替え | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | macOS, GTK4, VSCode: いつもあり、All もある（VSCode: エンジンがあれば。なければいつも別々に出す）。<br>CLI: `diff --staged`。<br>TUI: 初めは stage していない側。差分の `s` で替える。<br>iOS: いつも出す。All もある。 |
| 差分の表示の選択（unified/split・前後の行・折り返し） | △ | △ | △ | △ | n/a | △ | △ | macOS・GTK4: 長い行の折り返しだけ（「長い行を折り返す」、すべての差分・ファイルの中身・マージエディタで）。左右に並べる表示はない。<br>Windows: 同じ。<br>VSCode: 長い行の折り返しだけ（`amonhen.wrapLongLines`、Alt+Z か差分の上の ↩︎。マージエディタは VSCode のもの）。<br>TUI: 長い行の折り返しだけ（Alt-z かコマンドの一覧の Wrap Long Lines。その回だけ）。左右に並べる表示はない。<br>iOS: 長い行の折り返しだけ（差分の上の前後の行のメニューの「Wrap Long Lines」、そのメニューがない差分では ↩︎ のボタン。マージエディタは ⋯ の中）。すべての差分・ファイルの中身・マージエディタで共通で、端末に覚える。既定は折り返す。切ると行の番号はそのままで行を横に動かせ、探すと一致まで横に動く。左右に並べる表示はない。 |
| 空白を無視する（その間は行ごとの stage・破棄はしない） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | VSCode: エンジンがあれば。その間 All は出せないと言い、Unstaged と Staged へ案内する。<br>CLI: `diff -w`・`-b`・`--ignore-space-at-eol`（`--combined` とは使えない）。<br>TUI: 差分の `w` で順に替える。その間は片方の側だけ（`s` で替える）。<br>iOS: 差分のページの ␣ のボタン。その間は長押しで行を stage・破棄しない。 |
| 行・hunk・ファイルを捨てる（Undo できる） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | CLI: `discard --rows`。<br>iOS: ファイルは行の右へのスワイプか長押しで（untracked のファイルは尋ねてから消す）。hunk・行は差分の長押しで、尋ねずに。<br>Windows: Working Copy の差分で行を押して選び（Shift で範囲、Ctrl で足す・外す、hunk の見出しでその hunk）、右クリックの Discard Lines。選んでいない行・hunk の見出しを右クリックすれば、そこだけ。 |
| Add to .gitignore | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | VSCode: エンジンがあれば。<br>TUI: untracked のファイルで `i`、続けて `p` でそのパス、`e` で拡張子。<br>iOS: untracked のファイルの長押しで、そのパスか拡張子を。 |
| コンフリクトのファイルからマージエディターを開く | ✓ | ✓ | ✓ | ✓ | n/a | n/a | ✓ | macOS, GTK4: UTF-8 でないファイルは開かない。片側を選ぶ。<br>VSCode: VSCode のマージエディターを開く。操作がコンフリクトで止まると、メインビューを Working Copy に切り替えて最初のファイルを開く。<br>TUI: ファイルの差分にマーカーを出し、`o` `t` `b` `a` で選んでいる行のコンフリクトを解く。<br>iOS: ファイルの行とサイドバーの Conflicts から全画面で開く。UTF-8 でないファイルは開かない。片側を選ぶ。 |
| プレビュー: 変えた Markdown を整形して足した・変えた・消したブロックに印・SVG と VectorDrawable の前後・SVG のモバイル向けの確認・変えた図の前後の比較。すべてのファイルの変えていないファイルは History と同じ | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ | 差分とプレビューは差分の帯で切り替え、種類ごとに覚える。Staged では index の中身。<br>VSCode: エンジンがあるとき。<br>Windows: 消したブロックの取り消し線は文字の色（WinUI は線だけに色を付けられない）。<br>iOS: 整形した Markdown と足した・変えた・消したブロックの印（帯の Diff・Preview、選びは覚える）、SVG と VectorDrawable の前後の絵、モバイル向けの確認。変えた図は前後を比べる（図の下のボタンで画像の比較をシートに出す。macOS は絵を押す） |
| 一部のフォルダだけを取り出しているとき、一覧の上に知らせる | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | CLI: `status` が sparse checkout を添える。<br>iOS: メッセージの欄の下。押すと Settings の Fetching and Folders。 |

## History

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS | Notes |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: | --- |
| ブランチ・タグのラベル付きのグラフ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | VSCode: 札は 3 つまで、残りは +N、長い名前は真ん中を切り、押すとすべての名前を出す。一覧の横にコミットの頻度とブランチの動きの帯（エンジンがあれば。アプリと同じ）。<br>CLI: `log`。<br>TUI: 1 コミット 1 行。<br>iOS: macOS のアプリの描き手で描く。札は 3 つまでで残りは +N、長い名前は中ほどを切る。札を押すと、すべての名前を切らずに札の色の印つきで吹き出しに並べる。 |
| 大きな履歴をかたまりで読み、永続キャッシュを使う | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |  |
| 一致の数・次 / 前・一致だけの検索 | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: エンジンがあるとき。<br>CLI: `log <query>` が一致を並べる。<br>TUI: `/`・`n` `N`、一致だけは `&`。<br>iOS: Search の後の、History の下のバーに。 |
| 表示: 順・1 行・行の項目・マージ済みを畳む・祖先を目立たせる | ✓ | ✓ | ✓ | ✓ | △ | △ | ✓ | macOS・GTK4: merge を 1 つずつたたむ（+N の札・右クリック・←/→）。リポジトリごとに覚える。<br>VSCode: 順・畳む・目立たせるはエンジンで。merge を 1 つずつたたむ（右クリック・←/→）。リポジトリごとに覚え、アプリと共有。<br>CLI: `--topo-order`・`--fold`。<br>Windows: View に。<br>TUI: `o` で順（その回だけ）、`z` ですべて畳み `Z` で 1 つずつ（リポジトリごとに覚え、アプリと共有）。`I` で行の項目（その回だけ）。いつも 1 行。<br>iOS: ブランチの名前の長押しのメニューの Display で、日付順かトポロジカル順、1 行の表示（One Line per Commit）、祖先の強調（Highlight Ancestors）、行の項目（Branches and Tags・Author・Date・Commit ID・Signature・CI Status）。merge は長押しか「+N」の札で 1 つずつ、Display ですべてたたむ・開く。 |
| アバター | ✓ | ✓ | ✓ | — | n/a | — | ✓ | iOS: コミットの詳細の作者のアバター（GitHub のもの、なければ Gravatar）。 |
| コミットの署名の印 | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: エンジンがあるとき。<br>CLI: `show` に出る。<br>TUI: 件名の前の印。吹き出しはない。<br>iOS: SSH 先の鍵で確かめる。印は作者・日時の右。 |
| コミットごとの CI の状態とポップオーバー | ✓ | ✓ | ✓ | — | — | — | ✓ | iOS: 今のブランチと既定のブランチの直近のコミットに印。押すとチェックのポップオーバー。 |
| worktree の HEAD のラベル（✎ ⌂ ⑂・変更の数） | ✓ | ✓ | ✓ | ✓ | — | ✓ | ✓ | TUI: worktree が 2 つ以上あるとき。<br>iOS: worktree が 2 つ以上のとき。開いているリポジトリの worktree には変更の数を出さない。 |
| Go to HEAD・Parent・Child | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | VSCode: History の上の HEAD のボタン、コミットのメニューの Go to Parent・Go to Child、詳細の親と子へのリンク（エンジンがあるとき）。<br>TUI: `@`・`]`・`[`。<br>iOS: Go to HEAD はブランチの名前の長押しに。詳細の Parent・Child の行を押すとそのコミットへ。 |
| Go to Ref | — | — | — | — | n/a | — | — |  |
| いくつものコミットを選ぶ（範囲・2 つ・飛び飛び） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: エンジンがあるとき。<br>CLI: 2 つは `diff <rev> <rev>`。<br>TUI: `m`・Shift-↑↓・Ctrl か Alt のクリック。<br>iOS: History の行の長押しの Select か、行を 2 本指で縦になぞってから、行を押して選ぶ。Show Diff（2 つ以上のとき、下の帯と選んだものの操作に）で、macOS と同じくコアが決めた差分を開く。続いていれば一番古いものの親から、つながらない 2 つなら古いほうから新しいほうまで（⇄ で逆向き・共通の祖先から）、とびとびならコミットごとの差分をパス順に。上に選んだコミットと取り方、下にファイル。ファイルを押すと、全ファイルを並べてそのファイルから見せる。 |
| 選んだいくつもの ref の History | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | CLI: `log --branch` を重ねる。<br>Windows: サイドバーで ref を選ぶとその History、Ctrl+クリックで ref を足す・外す。View に All Branches と Current Branch。<br>TUI: サイドバーの `v` で ref に印をつけると、History はそれらから辿れるものだけ。Esc で印を外す。ref を開くとそのコミットを選ぶ。<br>iOS: サイドバーの ref の長押しに Show Only This in History と Add to / Remove from History、ブランチのボタンの長押しに All Branches と Current Branch Only。History の上の帯に何を出しているかと Show All。 |
| コミットのメニュー: checkout・新しいブランチやタグ・cherry-pick・revert・ID のコピー | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: コミットに付いた ref の Copy Branch or Tag Name…。Cherry-pick はどのコミットにも、Split は古い編集できるコミットがあるときだけ。Go to Parent / Child は ⌘⌥↓・⌘⌥↑（ほかは Ctrl+Alt）でも。New Tag… はメッセージも尋ね、注釈付きのタグを作る（空なら軽量のタグ。アプリが作るのはこちらだけ）。<br>CLI: `amonhen run` から。<br>TUI: `c`・`b`・`T`・`y`・`v`・`Y`（OSC 52 で端末のクリップボードへ）。<br>iOS: History の行の長押しで、Copy Commit ID と付いた名前のコピー、New Branch・New Tag・Checkout (Detached)・Reset、絵つきのシートで Cherry-pick・Revert。Edit Message・Squash・Drop・Split は次の行に。Go to Parent・Go to Child（最初の親・子へ。キーボードでは ⌥⌘↓・⌥⌘↑）。 |
| 編集モード（pick・reword・squash・fixup・drop・edit、ドラッグで並べ替え） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: エンジンがあるとき。ないときは 1 つずつ。p・r・s・f・d・e で行のすることを決め、行の下の線を引いて古いコミットを取り込む・手を付けていないものを外す。編集モードは History の代わりに出す一覧。<br>CLI: `amonhen run` から。<br>TUI: `E` で画面に重ねる。`J` `K` で行を動かす。<br>iOS: History の行の長押しの Interactive Rebase from Here… で、History の上でなく、重ねた一覧で編集する。行を押してすることを選び、つまみを引いて並べ替え、Include an Older Commit・Leave Out the Oldest Commit で範囲を変える。Apply で前と後の絵を見せる。積み重ねたブランチが動くときは、シートで Move Them Too・Leave Them を選べ（はじめは rebase.updateRefs のとおり）、絵も変わる。書き換えに失敗しても一覧は閉じない。 |
| 書き換えの見込み（積み重ね・push 済みのブランチ、コンフリクトの見込み） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | VSCode: daemon 越し。ほかのブランチの rebase では、アプリと同じく代わりにコンフリクトの見込みを出す。<br>CLI: `rewrite-preview`。<br>iOS: Rebase・Interactive Rebase・Pull のシート。History からの編集は、動くブランチと push 済みを出し、コンフリクトの見込みは出さない。 |
| 近道: Edit Message…・Squash into Previous…・Drop…・Combine N…・コミットのドラッグ | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: エンジンがあれば編集モードを開く。ないときはすぐ書き換え、Combine N Commits はない。コミットを行の間に落とすと動かし、行に重ねて落とすとそのコミットにまとめる（エンジンがあれば。History と編集モードで）。Webview は外への落としを知れないので、外へ出して drop はない。<br>CLI: `amonhen run` から。<br>TUI: `e` でメッセージ、`F` で親にまとめる、`X` で Drop、選んだコミットの `E` で Combine N。merge と rebase はサイドバーの `m` `r`。コミットを別のコミットへドラッグすると、動かすかまとめるかを聞く。<br>iOS: History の行の長押しの Edit Message…・Squash into Previous…・Drop… は、メッセージ（Edit Message と Squash）と前と後の絵のシートの後、すぐ書き換える。Combine N Commits… は選んだ行から（選んだものの操作）。コミットを行の間へ運ぶと動かし、行に重ねるとまとめる（その変えた並びで Interactive Rebase の一覧を開く）。窓の外がないので、運んで Drop にはできない（Drop… は長押しにある）。 |
| コミットを分ける | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | CLI: `amonhen run` から。<br>TUI: History の `\|`（先に確かめる）。Working Copy で止まる。<br>iOS: History の行の長押しの Split…（先に確かめる）。止まったら、帯の Working Copy で変更を開き、分けてコミットする。 |
| 編集でマージを保つ（`--rebase-merges`） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: エンジンがあるとき。ないときは最初のマージで止まる。<br>CLI: `amonhen run` から。<br>iOS: マージは「merge, rebuilt」と出し、またいで動かせない。 |
| shallow clone: 終わりの帯で取り足す、境界のコミットの印 | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: エンジンがあるとき。<br>CLI: `log` が履歴の止まる所を添える。取り足すのは `amonhen run` から。<br>TUI: 最後の行の下に 1 行、境界のコミットの件名の前に ┄。History の `+` で取り足す（数・日付まで・すべて）。<br>iOS: 帯の Fetch More・Fetch All は Fetching and Folders と同じもの。 |

## 7. History の右の列

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS | Notes |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: | --- |
| メッセージ全体・ドラッグできる境・⤢ で広げる | ✓ | ✓ | ✓ | ✓ | n/a | △ | ✓ | VSCode: メッセージの URL とコミット ID はリンク。トレーラーは分けて並べ、git notes は後に（エンジンがあれば）、History の検索の語に印。見出しの右クリックで ID・短い ID・件名・メッセージ・git show のコマンドをコピーし、編集できるコミットなら Edit Message…。作者とコミッターの名前を押すと History をその人で探す。帯の ⚙︎（表示の設定）に、表示項目（簡潔・標準・詳細。詳細は子・含むブランチとタグ・push 済みか・取り込んだコミット・関係するコミットも）、高さを自動で決める、コミット情報だけを表示（コミットを替えても保つ）、長い行を折り返す。<br>TUI: 境はマウスでドラッグでき、幅はリポジトリの `amonhen/tui.json` に覚える。⤢ はなく、狭い端末では詳細は History の代わりに開く。<br>iOS: メッセージ全体は右の列に（iPhone では別のページ）。メッセージの URL・コミット ID・#123（origin のホストの）はリンクで、トレーラーはその下に分けて並べる。iPad では列は UIKit の split view で、境目をドラッグでき、⤢ で詳細をほかの列の上に広げる（iPhone は 1 ページずつ）。 |
| 詳細の中を探す | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | VSCode: ⌘F でメインビュー全体を探す。まだ読んでいない差分は探さない。<br>TUI: 詳細で `/`、`n` `N` で次と前。<br>iOS: コミットの画面の Find in Details で、件名・作者・本文・ファイル名の一致に色を付ける。帯の ⌃ ⌄（と Return）で前・次の一致の行へ移り、今の一致は橙で「2 of 4」と出す。差分は別の画面で開き、そこの Find in Diff で開いているすべてのファイルを探す（詳細で探している語を引き継ぐ。色と ⌃ ⌄ は同じ。畳んだファイルは探さない）。 |
| 変更ファイルを差分のファイルの見出しで兼ねる（最初は畳む・貼り付く・操作は帯 1 本） | ✓ | ✓ | ✓ | ✓ | ✓ | △ | ✓ | macOS, GTK4, VSCode: 畳むのは、一度に開いて並べるファイルの数を超えた分だけ（次の行）。<br>CLI: `show`。<br>VSCode: 見出しの ⋯ で右クリックのメニューを開く。Open は VSCode の差分エディタで開く。<br>TUI: 見ているファイルの見出しが一番上に貼り付き、`o` か見出しのクリックでファイルを畳む。`[` `]` でファイルを移る。生成物と大きなファイルは最初から畳む。変更ファイルは差分の上の一覧にもある。<br>iOS: 詳細にはリストを残し、ファイルを押すと全ファイルの差分を見出しごとに並べた 1 ページをそのファイルから出す。見ているファイルの見出しが上に貼り付き、見出しを押すと畳む（生成物は最初から畳む）。見出しの長押しで Blame・File History・戻す・パスのコピー。 |
| コミットの先頭のファイルを開いて見せる（一度に開いて並べるファイル、設定） | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ | VSCode: `amonhen.diff.filesToOpenTogether`。エンジンがなくても。<br>iOS: ファイルを押すとコミットのファイルを縦に並べ、先頭から開く。数は差分の ↕ のメニューの Files to Open Together。 |
| 変更ファイルをリストか、フォルダを畳めるツリーで | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | TUI: 差分の上に。`t` で木に替え、クリックでフォルダを畳む（`z` ですべて）かファイルの差分へ。<br>iOS: ファイルの上の List / Tree で切り替え（覚える）。フォルダの行は押すと畳み、ファイルを押すと別のページに差分を出す。 |
| hunk の前後を広げる・ファイル全体を出す | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | VSCode: エンジンがあれば。hunk の見出しの ⇕ でそのファイルを 20 行広げ、ファイル全体は ⋯ の Show Whole File。<br>TUI: `+` で今見ているファイルの前後を 20 行広げ、`F` で全体を出す。<br>iOS: 差分のページの前後の行のボタン。Show 20 More Lines ですべての hunk を 20 行ずつ広げ、Show Whole File でファイル全体を出す。 |
| 空白を無視する（行末・量の違い・すべて） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | VSCode: エンジンがあれば。<br>CLI: `show -w`・`-b`・`--ignore-space-at-eol`。<br>TUI: 詳細の `w` で順に替える。<br>iOS: ファイルの差分のページの ␣ のボタン。 |
| 画像を比べる（並べる・スワイプ・オニオンスキン・違うピクセル） | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ | VSCode: 20 MB を超える画像は比べない。拡大縮小（−・倍率・+・合わせる・⌘ スクロール）と違うピクセルの割合はアプリと同じ。SVG は絵で出し、Show as Text で文字に。Working Copy の変えた画像も、見ている側で比べる（エンジンがあるとき）。<br>iOS: コミットのファイルと Working Copy で。スワイプの境とオニオンスキンは絵のドラッグでも動く。ピンチで拡大縮小、ダブルタップか倍率のボタンで実寸と合わせるを替え、ボタンの長押しで拡大・縮小。拡大した絵は 1 本指（スワイプとオニオンスキンは 2 本指）で動かす。 |
| 差分の中のプレビュー: 変えた Markdown を整形して変わったブロックに印・SVG と VectorDrawable の前後・SVG のモバイル向けの確認（コミット・stash・選んだコミット・Push・Reflog・Range Diff） | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ | 差分とプレビューの選びは Working Copy と共通。<br>VSCode: エンジンがあるとき（SVG の絵はなくても出る）。<br>iOS: コミット（History・Stashes・Reflog・Range Diff・Push から）、Push のまとめた変更、選んだコミットのまとめた差分の、変えた Markdown・SVG・VectorDrawable・画像は、プレビュー付きの 1 つのファイルの画面で開く（縦に並べた差分には出せないので）。Range Diff のパッチの差分にはない（macOS と同じ） |
| 透けた絵の下の市松模様を明るく・暗く（既定は絵の色から） | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ |  |
| すべてのファイル: その時点の木と、コミットの行に印を付けたファイルの中身 | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | VSCode: エンジンがあれば。リストか木（帯の List・Tree）、変えたフォルダは最初から開く、消したファイルは前の版を出す、パスの後に @ とコミット、Show This Change でその差分へ、Markdown の相対リンクでそのファイルを開く。<br>TUI: History の `a`。画面に重ねる。プレビューはない（中身は文字で出す）。<br>iOS: 詳細の Changed Files の見出しの All Files でコミットのフォルダをたどる。変えたものに点、変えたファイルは全体に変更の行の色。 |
| すべてのファイルのプレビュー: 拡大縮小できる画像・SVG の絵とモバイル向けの確認・整形した Markdown・バイナリの Quick Look | ✓ | ✓ | ✓ | △ | n/a | — | ✓ | VSCode: どのファイルも Quick Look の代わりに VSCode のエディタで開ける。モバイル向けの確認は部品を切り替え（覚える）、SVG・Markdown・VectorDrawable の見方も覚える。Mermaid・DOT の図と数式は、エンジンと一緒に同梱した絵の手伝い（`amonhen-render`。エンジンそのものは描かない）が描く。図は既定で Mermaid の色で描き（図の中で指定したテーマが先）、アプリと同じ配色の選択・数式の大きさ・数式の時間の上限・gantt の時間帯を VSCode の設定（`amonhen.diagrams.*`・`amonhen.math.*`）に持つ。取り込む Mermaid のテーマは一覧ではなく、設定で指す 1 つのファイル。モバイル向けの確認はアプリと同じ絵・注意・比べ方を出す。<br>GTK4: Quick Look の代わりに GNOME のプレビュー（か既定のアプリ）。SVG の絵は librsvg で描く。<br>Windows: 拡大縮小できる画像・SVG の絵とモバイル向けの確認・整形した Markdown とその中の Mermaid・DOT の図（Direct2D の SVG は文字を描かないので resvg で描く）。部品の切り替えはパスの帯にある。数式はほかのアプリと同じく描く（文中の式は基線にそろえる）。バイナリはその時点の中身を既定のアプリで開く（Windows には Quick Look がない）。コミットの中の画像・`<picture>`・`align`・画像の大きさ（幅の割合は、窓の幅に合わせて変わる本文の欄の幅に対して決める）・`<details>` を描き、DOT の画像ノードも絵を出す。文の途中の画像は行の中に置き、`<kbd>` はキーの札、`<sub>`・`<sup>` は下付き・上付き。<br>iOS: 拡大縮小できる画像（ピンチ・実寸）と、ほかのバイナリのその時点の中身の Quick Look。SVG の絵とモバイル向けの確認（帯の Text・Picture・Mobile、選びは覚える）。整形した Markdown とその中の図・数式・コミットの中の画像（帯の Diff・Preview、差分と共有） |
| 整形した Markdown の中を探す（キーの札・表のマスも） | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ | 絵と閉じた `<details>` の中は探さない。<br>VSCode: Markdown を押して入ってから ⌘F（Ctrl+F）。ビューのほかの所の ⌘F は VSCode の検索。<br>iOS: 帯の Find in Preview（何件目か・前・次）。閉じた `<details>` と絵は探さない（macOS と同じ） |
| 整形した Markdown の目次（Working Copy・History）と、見出しへのリンク（`#install`） | ✓ | — | — | — | n/a | — | — | macOS: 右上の帯に、目次のアイコンと、見出し 1 つにつき 1 本の目盛りを出し（深いほど短い。見出しが 2 つ以上あるとき）、読んでいる見出しを示す。マウスを乗せると見出しの一覧が本文の上に開き（離れるまで出ている）、線を押すとその見出しへ飛ぶ。「固定」で、本文に重ねたままにするか、本文の横の列にする（欄が狭いときは閉じる）かを選べる（覚える）。アイコンを押すと固定する・外す。重ねているときは後ろの本文が透け、透過率とぼかしは Settings > Theme で選ぶ。閉じた `<details>` の中の見出しへは開いて飛ぶ。消した見出しは出さない。 |
| すべてのファイル: Android の VectorDrawable の絵（色はコミットの `res` から、animated-vector は動く前の絵） | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ | iOS: 帯の Picture（Diff・Picture、選びは覚える）。色はコミットの `res` から、Working Copy は作業ツリーから |
| ファイルの見出しのメニュー（Blame・File History・パスのコピー・開く） | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | VSCode: 先頭に Expand・Collapse、Open File at This Commit（差分の行でもその行で開く。エンジンがあればすべてのファイルで）、Show Whole File の後は Show Changes Only。いくつも選んだときの見出しにも File History・Copy Path。 右クリックと ⋯ の Show Whole File・Blame・File History・この版／前の版に戻す・Copy Path（Copy Path 以外はエンジンがあれば）と、VSCode の差分のエディターで開く。この時点のファイルを開くはない。<br>TUI: 見ているファイルの `B`・`L`・`Y`（パスのコピー）・`e`（git のエディタで開く）。<br>iOS: 差分の画面の帯の ⋯ と、コミットの詳細の変わったファイルの長押しに、Blame・File History・戻す・パスのコピー（Working Copy では Blame・File History・パスのコピー）。ファイルは SSH 先にあるので Open はない。 |
| 選んだものの差分（範囲をまとめる・A..B / A...B・飛び飛び） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: エンジンがあるとき。<br>CLI: `diff <rev> <rev>`。<br>TUI: `m` と Shift-↑↓（か Ctrl・Alt を押しながらクリック）で選ぶ。`x` で向きを入れ替え、`.` で merge-base から。<br>iOS: 選んだものの Show Diff（「いくつものコミットを選ぶ」を参照）。⇄ で逆向き・共通の祖先から。 |
| 選んだものの操作（cherry-pick・revert・squash・ID のコピー） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: Copy Short IDs も。merge を選んでいれば Save Patches は出さず、Merge は HEAD 以外が 2 つ以上のとき。 エンジンがあるとき。<br>CLI: `amonhen run` から。<br>TUI: 印をつけたコミットに `y` `v`、`E` でまとめた形の編集モード、`Y` で ID のコピー、Save as Patch で保存。<br>iOS: 選んでいる間の下の ⋯ か、選んだ行の長押し: Copy Commit IDs・Copy Short IDs・Combine N Commits…（続いていて、HEAD からの並びにあり、merge がないとき）・Cherry-pick N（古い順）・Revert N（新しい順）。 |
| 署名のポップオーバー | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | VSCode: 詳細の Signature の行（様子・説明・署名した人・形式・鍵。指紋はツールチップ）と、タガー・件名・署名を添えた Tag・Merged Tag の行（エンジンがあれば）。ポップオーバーはない。<br>TUI: 確かめた結果を詳細に出す。ポップオーバーはない。<br>iOS: History のコミットの印を押すと出る。 |
| 単語の強調と構文の色 | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | VSCode: 構文の色はエンジンがあれば、差分を出した後に付く。長い差分もすべて描く。<br>iOS: 構文の色は差分を出した後に付ける。色は System のテーマのもの。 |

## Blame・File History

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS | Notes |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: | --- |
| Blame | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: メインビューのページ。<br>CLI: `amonhen run`（`blame`）から。<br>Windows: 行のメニューからそのコミットを History に出す。<br>TUI: Working Copy のファイルかコミットの詳細で `B`。`H` で行のコミットを History で選ぶ。<br>iOS: ファイルの長押し（Working Copy・コミットの詳細・File History）から開くページ。行を押すとそのコミット。構文の色は差分と同じ。 |
| ファイルをコミットの版に戻す（この版・その前の版。選べば stage も） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | VSCode: エンジンがあるとき、詳細（History・Reflog・File History）のファイルの右クリックと、File History の今の名前の行の Restore This Version… から。Restore and Stage は 2 つめのボタン。<br>CLI: `restore --source <rev> [--staged]`。<br>TUI: File History の `V`。`y` この版、`b` その前の版、`s`・`B` で stage も。<br>iOS: Restore と Restore and Stage の 2 つのボタン。 |
| File History | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: メインビューのページ。エクスプローラー・エディターのタブ・コマンドパレット・メインビューのファイルから開く。行の右クリックにアプリと同じ項目（Copy Short ID も）。Merge Commits はメニューではなく帯のチェックボックス。右にはそのコミットでのそのファイルの差分を出す。<br>CLI: `amonhen run`（`fileHistory`）から。<br>Windows: Working Copy のファイルから。<br>TUI: 同じく `L`。変更のないファイルは `O` でパスを聞く。<br>iOS: ページ。Show Merge Commits はその ⋯ のメニューに。 |
| リポジトリのタブの隣のタブに、リポジトリのツールバー付きで開く | ✓ | ✓ | ✓ | n/a | n/a | n/a | n/a | GTK4: リポジトリのタブがほかの窓で前に出ているときは、ツールバーのない題だけの帯になる。<br>TUI: メインの画面の代わりに開き、Esc で戻る。<br>iOS: 右の列のページとして開く。 |
| 行の履歴 | — | — | — | — | — | — | — |  |

## 7a. パッチ

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS | Notes |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: | --- |
| Save as Patch（コミットごとか mbox・カバーレター・-v） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | VSCode: 形とカバーレターを組み合わせられ、前に選んだものが先頭。merge には出さない（VSCode は無効の項目に理由を出せない）。<br>CLI: `format-patch`。<br>TUI: 命令の一覧から、選んでいるコミットか、印をつけたコミットを古い順に。`.mbox` で終わる名前なら 1 つのファイル、`c` でカバーレター、`v` で版を聞く。<br>iOS: History の行の長押しと、選んだ行の Actions の Save as Patch…。形・送り状・版を選ぶシートの後、ファイル App の保存のシート。 |
| Apply Patch（am / apply・下見・3-way・--index） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | CLI: `am`・`apply`（`--check`）。<br>TUI: 命令の一覧から。下見は確かめる文の件名かファイル、当たらなければ 3-way を勧め、`i` で index にも。<br>iOS: Fetch のボタンの長押しから、ファイル App で選ぶ。シートに git am の前と後の絵、パッチごとのファイル、当たるか、3-way と --index。 |
| パッチのファイルを窓に落とす | ✓ | ✓ | ✓ | ✓ | n/a | n/a | ✓ | VSCode: エクスプローラーのメニューから。<br>TUI: Apply Patch がファイルのパスを聞く。<br>iOS: iPad でファイル App やほかのアプリから。 |
| Export Archive（zip・tar.gz・tar、先頭のフォルダ、1 つのフォルダ） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | VSCode: エンジンがあれば。ブランチ・タグの右クリック、History のコミットの右クリック、HEAD はコマンドパレットから。先頭のフォルダは入力する（空ならなし）。<br>CLI: `archive`。<br>TUI: 命令の一覧から、選んでいるコミット。形は拡張子で決まり、`y` で先頭のフォルダ、`t` でなし、`o` で 1 つのフォルダ（パスを書く）。<br>iOS: History の行と ref の長押しの Export Archive…。形・先頭のフォルダ・1 つのフォルダを選ぶシートの後、ファイル App の保存のシート。 |
| Save as Bundle（すべて・一部の ref・基点より後） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | VSCode: エンジンがあれば。選んだブランチ・タグの右クリック、リポジトリ全体はサイドバーの ⋯ から。<br>CLI: `bundle create`。<br>TUI: 命令の一覧から。すべて、`b` で今のブランチだけ、`a` で今のブランチの基点より後。<br>iOS: ref の長押しの Save as Bundle…、Fetch のボタンの長押しの Save Repository as Bundle…。保存のパネルの代わりにファイル App の保存のシート。 |
| bundle のファイルから clone（HEAD がなければブランチを選ぶ） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | VSCode: サイドバーの ⋯ と最初の画面から。clone したものを開く・新しい窓で開く・ワークスペースに足す。<br>CLI: `clone <file> [-b <branch>]`。<br>TUI: Quick Open に `.bundle` のパスを打つ。ブランチは `1`〜`9` で選ぶ。<br>iOS: Clone のシートの「Choose Bundle…」で SSH 先の bundle のファイルを選ぶ。 |
| Fetch from Bundle（名前の下に、前提のコミットを確かめて） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | VSCode: エンジンがあれば。サイドバーの ⋯ から。<br>CLI: `bundle fetch`。<br>TUI: 命令の一覧から。<br>iOS: Fetch のボタンの長押しの Fetch from Bundle…。ファイルはファイル App で選ぶ。 |
| 止まった `am` と Retry with 3-Way・Skip・Abort・Continue | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | VSCode: サイドバーの行に出る。<br>CLI: `am --continue / --skip / --abort / --retry-3way`。<br>Windows: Windows: Working Copy の上の帯に。<br>TUI: `C` `K` `A`、Retry with 3-Way は `R`。<br>iOS: 下の帯で。3-way なしで当たらなかったときは Retry 3-Way も。 |

## 8. マージエディター

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS | Notes |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: | --- |
| 帯でつないだ 3 つの列（Current / Result / Incoming） | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ | VSCode: VSCode 自身の 3-way のマージエディター。<br>Windows: 3 つの列。左右の欄はコンフリクトごとに色を付け（Current は青、Incoming は緑、Base は灰色、選んでいるものは濃く、解いたものは薄く）、≫・≪ でその側を取る。選んだコンフリクトへ 3 つの列ともスクロールする。<br>TUI: マーカーつきのファイルの差分で、`o` `t` `b` `a` でコンフリクトごとに解く。<br>iOS: iPad では列を並べ、iPhone では切り替えのボタンで 1 列ずつ。どの列もコンフリクトに色を付ける（選んだものは濃く、解いたものは薄く）。列のあいだの帯はない。 |
| Show Base | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ | TUI: `merge.conflictStyle` が `diff3` か `zdiff3` なら、マーカーの中に共通の祖先が出る。<br>iOS: ⋯ のメニューの Show Base Column（diff3 か zdiff3 のとき）。 |
| Magic Merge（ファイルを開いたときの確かな規則も） | ✓ | ✓ | ✓ | n/a | ✓ | △ | ✓ | VSCode: コンフリクトは VSCode 標準の 3-way マージエディターで開く。<br>CLI: `merge-file`（git の mergetool にも）。<br>TUI: コンフリクトのファイルで `m`。開いたときには当てない（決めたこと: TUI には後で保存するマージエディタがなく、開いただけでファイルを書き換えることになるため）。<br>iOS: 下のバーの ✨ でファイル全体、Resolve の Magic Merge This Conflict で 1 つ。 |
| 直せる Result とコンフリクトごとの Undo | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ | TUI: `e` でファイルを git のエディタで開く。<br>iOS: Result はコンフリクトのマーカーごと見せる。Resolve の選択は 1 つずつ Undo できる（Undo の長押しで Redo）。 |
| ファイルを Current / Incoming で解く | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | CLI: `amonhen run` から。<br>TUI: 一覧で `o` `t`。<br>iOS: コンフリクトのファイルの長押し（Open in Merge Editor・Mark Resolved も）と、マージエディタの ⋯。マーカーが残っていなければ先に確かめる。 |
| 外のマージツールで開く | — | — | — | n/a | n/a | — | — |  |
| エディターを別の窓に出す | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ | Windows: 新しい窓で同じファイルを開く。保存していない編集も持って行く。<br>iOS: iPad だけ。エディタの ⋯ の Open in New Window で、編集の途中のまま別の窓に移す。エディタを閉じるとその窓も閉じる |
| Continue / Skip / Abort | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ | VSCode: サイドバーの進行中の行に出る。Skip と Abort は、アプリと同じく先に尋ねない。<br>CLI: `amonhen run` から。<br>TUI: `C` `K` `A`。<br>iOS: 窓の下の帯に出る。Skip と Abort は、アプリと同じく先に尋ねない。 |

## 9. AI

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS | Notes |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: | --- |
| Claude Code と Codex | ✓ | ✓ | — | — | — | — | ✓ | iOS: リポジトリの SSH 先で、読むだけのツールで動かす（Claude Code には Read・Grep・Glob、Codex は読むだけのサンドボックス）。Claude Code が動いている間は、読んでいるファイルを欄に出す（macOS と同じ）。CLI は SSH 先でサインインしておく。macOS の SSH 先はサインインをキーチェーンに置き、SSH からは読めないので、`claude setup-token` のトークンを `~/.zshenv` で `CLAUDE_CODE_OAUTH_TOKEN` として export する。 |
| Apple Intelligence（端末の中） | ✓ | n/a | — | n/a | n/a | — | ✓ |  |
| コミットのメッセージを翻訳 | ✓ | ✓ | — | — | — | — | ✓ | iOS: Apple の翻訳か、設定 > AI で選んだ AI（メッセージの翻訳に使うもの）で、翻訳・解説の言語に訳す。外に送る AI は macOS と同じく先に確かめる |
| 1 回で訳す（件名の行末の「訳す」、ショートカット） | ✓ | ✓ | — | — | — | — | ✓ | iOS: 件名の行末の「訳す」（マウスを乗せることがないのでいつも出す）、表示とメッセージの長押しのメニューの「メッセージを訳して表示」、⌃⌘T |
| Apple の翻訳（端末の中） | ✓ | n/a | n/a | n/a | n/a | n/a | ✓ | iOS: iOS 18 から。iPad で訳せるのを確かめた（シミュレーターには翻訳の言語のデータがなく、訳せないと答える） |
| 訳をメッセージの箇所に出し、「原文に戻す」で戻す | ✓ | ✓ | — | — | — | — | ✓ | iOS: 件名の下に「翻訳しています…」、訳した後は「訳: Apple の翻訳」か AI の名前。件名の行末に「原文に戻す」 |
| コミット・選んだものを解説 | ✓ | ✓ | — | — | — | — | ✓ |  |
| コミットのメッセージを提案 | ✓ | ✓ | — | — | — | — | ✓ |  |
| 差分の hunk を解説 | ✓ | ✓ | — | — | — | — | ✓ |  |
| hunk の見出しの ✨ で解説 | ✓ | ✓ | — | — | — | — | ✓ |  |
| AI のパネルで続けて聞く | ✓ | ✓ | — | — | — | — | ✓ |  |
| AI の会話をメインの横に（右の列か浮くカード） | ✓ | — | — | — | — | — | ✓ | iOS: iPhone ではシートで出す。 |
| 新しい会話でリポジトリについて自由に聞く | ✓ | — | — | — | — | — | ✓ |  |
| AI がリポジトリのファイルを読む（解説する hunk のファイル全体、読むだけのツール） | ✓ | — | — | — | — | — | ✓ |  |
| AI の問いに選んだコミット・変更・ファイルを添える | ✓ | — | — | — | — | — | ✓ |  |
| AI の会話をリポジトリごとに残す（アプリを閉じても） | ✓ | — | — | — | — | — | ✓ |  |
| AI の問答を Claude Code で続ける | ✓ | ✓ | — | — | — | — | n/a | iOS: 続ける端末がない。 |
| AI でコンフリクトを解く | ✓ | ✓ | — | — | — | — | ✓ |  |
| すべてのファイルを AI で解く | — | — | — | — | — | — | — | docs/ux.md（9 章）に設計はあるが、まだない。マージエディタはコンフリクトを 1 つずつ解く。 |
| コンフリクトを解説 | ✓ | ✓ | — | — | — | — | ✓ |  |
| リポジトリごと・リポジトリのプロンプトの初回の確認 | ✓ | ✓ | — | — | — | — | ✓ |  |
| 流れてくる結果とキャッシュ | ✓ | ✓ | — | — | — | — | ✓ | iOS: Apple Intelligence と Claude Code は流れてくる（Claude Code は SSH 先の出力を届いた分から読む）。Codex の答えは macOS と同じくまとめて届く。結果はキャッシュする。 |

## 10. Activity

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS | Notes |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: | --- |
| Operations（git の命令・出力・進み具合・取り消し） | ✓ | ✓ | ✓ | △ | △ | ✓ | ✓ | VSCode: Output のチャンネルの記録だけ。<br>CLI: `amonhen run`（`remoteActivity`・`cancelActivity`）から。<br>TUI: Activity の操作ログで `Tab`。git を動かす側（daemon 越しならその側）の git の命令とコアの命令、下に選んだものの出力か失敗の理由。`x` で動いているものを取り消し、`r` で読み直す。<br>iOS: サイドバーの Activity（Window のメニューがない）。開いているリポジトリの分で、アプリのコマンドと SSH 先で動いた git。行を押すと命令・エラー・出力を右に出す。 |
| History（操作ログ・ここまで戻す） | ✓ | ✓ | ✓ | △ | △ | ✓ | ✓ | VSCode: Undo History… が Undo の記録を並べ、選んだところまで戻す。ほかの Activity はない。<br>CLI: `undo --list` が記録を出す。<br>TUI: 命令の一覧の Activity。Enter で、選んだところまで戻す。<br>iOS: Activity の History のタブ。開いているリポジトリの分。 |
| Performance | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ | VSCode: VSCode の出力（Amon Hen のログ）が代わり。<br>Windows: 差分の読み込みと、History・status の読み直し。<br>TUI: History・status の読み直しと差分の読み込み（回数・p50・p95・最大・最後）。Activity の History Cache の次。<br>iOS: Activity の Performance。History と状態の読み直し、差分の読み込み（回数・p50・p95・最大・最後）。 |
| History のキャッシュの書き込み（リポジトリごとの大きさ・回数・量・最後の書き込み） | ✓ | ✓ | ✓ | — | △ | ✓ | ✓ | CLI: `amonhen run`（`historyCache`）。<br>TUI: 開いているリポジトリのもの。Activity の Operations の次（`Tab`）。<br>iOS: Activity の Cache のタブ。開いているリポジトリの分。 |
| Events | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ | VSCode: VSCode の出力（Amon Hen のログ）が代わり。<br>TUI: Activity の History Cache の次（`Tab`）。変化の知らせと、それで読み直したもの。<br>iOS: Activity の Events。SSH 先からの変化の知らせと、それで読み直したもの、自動の fetch、切れたこと。 |
| JSON で書き出す | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ | VSCode: VSCode の出力（Amon Hen のログ）が代わり。<br>TUI: Activity の Operations で `s`。この機械のファイルに。<br>iOS: Operations のメニューの Export JSON…。共有のシートで渡す。 |
| Daemon のタブ（起動・停止・つながり） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | n/a | VSCode: メインビューのページ（サイドバーの ⋯ とコマンドパレットの Show Daemon）。窓のつながりは手元の daemon だけ。<br>CLI: `daemon status / start / stop`。<br>TUI: Activity の History Cache の次（`Tab`）。`S` で起動、`X` で止める。<br>iOS: 端末に共有の daemon はない。内蔵の SSH が SSH 先のエンジンとつなぐ。 |

## 11. メニュー

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS | Notes |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: | --- |
| 共有の操作の表（`crates/commands`）から作るメニュー | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ | VSCode: VSCode のコマンドパレットと右クリックのメニューが代わり。<br>TUI: 命令の一覧（`:`）の名前をここから取る。<br>iOS: iPad のメニューバーを表から作る（`apps/ios/Sources/CommandTable.swift` に生成）。View・Navigate・Repository・Commit・Window を macOS と同じ名前・ショートカット・並びで、Find in History は Edit の終わり、Quick Open は File、Amon Hen について と Settings… はアプリのメニュー（Settings… は Repositories の画面でも押せる）に置き、iOS にある操作だけを出す。Continue・Skip・Abort は merge・rebase の途中だけ押せる。システムのフォーマットのメニューと、表と重なるサイドバー・ツールバー・検索と置換の項目は外す。シミュレーターの画面で確かめた（メニューバーは、ウインドウ表示アプリで窓を縮め、画面の上の端から少し引き下ろすと出る）。Open in Terminal・Open in Editor・Reveal in Files は置かない（iOS には開く先がない） |
| メニューバーなしで全部の操作に届く（≡） | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | GTK4: ≡ のメニューに、メニューバーの File・Edit・View・Navigate・Commit・Window を macOS と同じ項目と並びで置き（Edit の取り消す・カット・コピーなどはフォーカスのある欄に効く）、その後に設定…・Amon Hen について・終了。<br>Windows: タイトルバーの右の ≡ に、メニューバーのメニューをすべて同じ項目と並びで入れ子で置く。設定…（Ctrl+,）は Windows のアプリの習いどおり File の終わりの方に置く。窓にメニューバーの段はない。<br>VSCode: コマンドパレットとコンテキストメニュー。メニューの Commit・Commit and Push・Stage All・Rename Branch…・Set Upstream…・Rebase…・Go to HEAD・Find in History… もコマンドにある。Merge Branches… と Rebase… では History で選んでいるコミットも選べる。<br>TUI: `:` が TUI にあるすべての操作をキーと一緒に並べる。<br>iOS: iPad のメニューバーの操作は画面にもある。サイドバーの行とその長押しのメニュー、ブランチ名（長押しで Go to HEAD）、Fetch の長押しのメニュー（Refresh・Rebuild History・Verify Signatures Again・bundle・Clone…・Apply Patch…）、ツールバーの Undo。Settings… は Repositories の画面 |
| キーボードの近道 | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ | GTK4: Linux のデスクトップやほかの操作が使うキーは違う: サイドバーを表示は F9（GNOME のユーティリティの欄のキー）。ブランチを絞り込む・親へ・子へ・New Tag にはない（GNOME が Ctrl+Alt+矢印を、Ubuntu が Ctrl+Alt+T を使い、HIG では Alt+Up が別の意味）。マージエディターの前・次のコンフリクトは Alt+Up・Down。<br>VSCode: VSCode のキー割り当てが代わり。拡張が持つのは Alt+Z（長い行を折り返す）だけで、拡張のコマンドならどれにも割り当てられる。<br>TUI: 独自の 1 文字のキー（表の近道は端末では打てない）。<br>iOS: iPad でハードウェアキーボードがあるとき。メニューバー（Show Sidebar・Wrap Long Lines・Filter Branches…・Find in History…・New Tag…・Settings… など）とコミットの欄・差分に macOS と同じキー、Show AI（⌥⌘0）。キーは共有の表から取るので、Merge…・Rebase…・Quick Open… も macOS と同じキー（iPad で ⌘1・⌘2・⌘R・⇧⌘H を試した） |
| メニューと同じ名前のコンテキストメニュー | ✓ | ✓ | ✓ | ✓ | n/a | n/a | ✓ | VSCode: VSCode のメニューの項目は決まった文なので、アプリが入れる名前を除いた同じ言葉（Checkout main… は Checkout…、Delete main… は Delete…）。<br>Windows: History とその変更ファイル・サイドバー・Working Copy・Stashes・File History・Blame。<br>TUI: 操作は選んでいる行へのキー。<br>iOS: 長押しのメニューに名前を入れる（New Branch from …・Checkout … (Detached)…・Push main to origin/main…） |
| キーボードの近道の窓 | — | ✓ | — | n/a | n/a | ✓ | — | macOS: 代わりに macOS の App Shortcuts で変える。<br>TUI: `?` でフォーカスのある所のキーを並べる。 |

## ステータスバー

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS | Notes |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: | --- |
| 進行中の操作と Continue / Skip / Abort | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | VSCode: サイドバーの行。エンジンがあれば、アプリの帯と同じく何をどこへしている途中か（何手目か）と、なぜ止まったか（コミット・コンフリクト・exec・編集で止まった）と次にすることを言う。revert には Skip を出さない（アプリと同じ）。マーカーの残っていないコンフリクトがあれば、その数を添え、まとめて解決済みにするボタンを出す。<br>TUI: 一番下の行に出し、`C` `K` `A`。<br>iOS: 窓の下の帯で、どの画面の下にも出る。アプリと同じ言葉（何をどこへしている途中か、なぜ止まったかと次にすること）と、コンフリクトが残っている間と編集で止まったとき（Split。iPhone ではサイドバーがいつも見えるわけではない）は Working Copy、それに Continue（解決したら強調する）・Skip・Abort。マーカーの残っていないコンフリクトのファイルがあれば、その数を書き、Mark N Without Markers Resolved でまとめて stage する。アプリの操作や stage の後と、外での変化を SSH 先のエンジンが知らせたときに読み直す。 |
| 失敗とその原因・Details | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | VSCode: 見分けられる失敗（認証・ホスト鍵・つながらない・断られた・分かれた・作業中の変更・ロック・上流なし・worktree）は知らせを分かる言葉にし、アプリと同じ次の一手（Pull…・Open Working Copy・Set Upstream…・Open Worktree・Open in Terminal・Try Again）を添える。そうでなければ git の fatal:・error: の行。Details で助言と全文と git の命令を出力パネルに出す。<br>TUI: 原因は一番下の行に。`!` で git のコマンドと答えの全部を出す。<br>iOS: 原因・次の一手（Pull…・Open Working Copy・Set Upstream…・Open Worktree・Try Again）・Details（どうすればよいかと git の全文）のアラート。端末はない。 |
| 切れたつながりと Reconnect | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ | TUI: 一番下の行に出し、`R` で同じ場所を開き直す。<br>iOS: 窓の下の帯。Reconnect で同じ場所を開き直す。 |
| 終わった操作が何をしたか、数秒 | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | VSCode: ステータスバーの文か、Undo 付きの知らせ。<br>TUI: 一番下の行に。<br>iOS: 下のバーの上に小さな札で出す。 |

## 確認と Undo

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS | Notes |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: | --- |
| リモート・HEAD を動かす・消す操作の前のシート | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | GTK4: 名前を入れるものもすべての確認も同じシート。macOS と同じく、入力がどこにあっても（ドロップダウンやラジオでも）Return で既定のボタンを押す。<br>VSCode: modal と、Fetch・Pull・Push は QuickPick。Switch Branch… はアプリの切り替えと同じくすぐ切り替える。<br>TUI: 一番下の行で尋ねる。前と後の絵は画面に重ねる。<br>iOS: Fetch・Pull・Push はシート（Pull と Push は前と後の絵つき）、ほかはアラート。 |
| git の操作の Undo（`undo.json`） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |  |
| 押せない部品はツールチップで理由を言う | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ | VSCode: 使えないコマンドは出さない（when 句）。サイドバーの見出しの Pull・Push はツールチップ付きで押せなくできないので押せるまま（上流のないブランチでは Push が Publish になる）、することがなければ押したときにメッセージでわけを言う。<br>Windows: WinUI は押せない部品にツールチップを出さないので、押せないボタンや欄は包む部品に付ける。包めないツールバーの Push は押せるまま薄く描く（押すとベルが鳴る）。Commit はわけを言う。<br>TUI: 動けないキーは一番下の行で理由を言う。<br>iOS: タッチでは押せない部品の理由を読めないので、Commit はタイトルの下に、押せないメニューの項目は下の行に理由を出し、Pull・Push・Undo は薄く描いたまま押せて、押すと理由を言う |

## 12. GitHub

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS | Notes |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: | --- |
| `gh` を通す GitHub | ✓ | ✓ | ✓ | — | — | — | ✓ | iOS: エンジンが SSH 先の gh を動かす。ログインはその gh に任せる。gh がなければ GitHub の機能は出ない。 |
| Pull Requests（CI・draft・レビュー、checkout・開く・URL のコピー） | ✓ | ✓ | ✓ | — | — | — | ✓ | iOS: サイドバーの Workspace の下に、draft と CI の印、2 行目に作者・ブランチ・レビュー。押すと History でそのブランチを選び、長押しのメニューでブランチ名・URL のコピー、checkout（SSH 先で gh pr checkout）、ブラウザで開く。 |
| Create Pull Request（コミット・base を選ぶ・テンプレート・Preview・下書きを残す・✨） | ✓ | △ | △ | — | — | — | △ | macOS: 大きさを変えられるシート。base の初期値はこのブランチを積んだ先。fork からは元のリポジトリへ。<br>GTK4: 前の小さなシート: タイトルと本文はブランチの先頭のコミットから、base は打ち込む（最初は既定のブランチ）、Create as Draft。コミットの一覧・base を選ぶ・テンプレート・Preview・✨・下書きを残すはない。fork からは元のリポジトリへ。<br>Windows: 前の小さなシート（GTK4 と同じ）。fork からは元のリポジトリへ。<br>iOS: タイトル・打ち込む base・本文・Create as Draft のシート。先にブランチを publish か push する。コミットの一覧・base を選ぶ・テンプレート・Preview・✨・下書きを残すはない。fork からは元のリポジトリへ。 |
| ブランチの状態のポップオーバー（CI・プルリクエスト） | ✓ | ✓ | ✓ | — | — | — | ✓ | Windows: 行の右端の印（取り込み済み・gone・上流との差）と、右クリックのメニューの先頭から開く。キーボードで開いたメニューからはダイアログ。<br>iOS: 行の右端の印と、長押しのメニューの Show Status から開く。 |
| Open on GitHub | ✓ | ✓ | ✓ | — | — | — | ✓ | iOS: ブランチと GitHub のリモートの長押しのメニューに。 |
| メッセージの `#123` のリンク | ✓ | ✓ | ✓ | — | — | — | ✓ |  |
| GitHub のアバター | ✓ | ✓ | ✓ | — | — | — | ✓ |  |

## 13. 言語

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS | Notes |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: | --- |
| 英語の UI と日本語の訳 | ✓ | ✓ | ✓ | — | ✓ | ✓ | ✓ | VSCode: 拡張そのものの文は英語だけで、訳していない。エンジンのメッセージは VSCode の表示言語に従う。<br>iOS: macOS のアプリの日本語訳を使う。名前や数を含む文も訳す。 |

## 14. Worktree

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS | Notes |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: | --- |
| worktree と変更の数 | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | CLI: `worktree list --changes`。<br>TUI: 2 つ以上あればサイドバーに。<br>iOS: サイドバーの Working Copy の下に。 |
| 書き込む先の worktree（✎）と切り替え | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | VSCode: 拡張が働くリポジトリを切り替える。ワークスペースの外のものはソース管理のビューには足さない。<br>CLI: 動かした worktree で働く。<br>TUI: ほかの worktree で Enter を押すと、TUI をそこで開き直す。<br>iOS: ほかの worktree を選ぶと、このリポジトリと替えて開く（✎ が付く）。iPad ではメニューの Open in New Window で新しい窓に開き、両方を並べられる。 |
| New Worktree…（ブランチ・コミットから） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | TUI: 手元のブランチで `w`。History の `w` で、選んでいるコミットに新しいブランチを作って。<br>iOS: Branches の見出し、ブランチ（Check Out in New Worktree…）、History のコミットから。フォルダは文字で入れる。 |
| Remove Worktree（尋ね、変更があれば `--force`） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | TUI: `x` で尋ねてから消す。変更があればその数を書き、`--force` で消す。 |
| ロックと解除・移動・移したフォルダを探す（repair） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | VSCode: worktree の右クリックから。書き込む先の worktree は、ほかに切り替えてから移す。<br>CLI: `worktree lock`・`unlock`・`move`・`repair`。<br>TUI: サイドバーの worktree で `L`・`n`。<br>iOS: worktree の行の長押し。フォルダは文字で入れる。 |
| worktree の Prune | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | TUI: 命令の一覧から。<br>iOS: Branches の見出しか worktree の行から。 |
| worktree のフォルダーを開くと、そのリポジトリでそれを書き込む先にする | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | VSCode: フォルダーを開くとその worktree で働き、ほかの worktree も並ぶ。<br>Windows: フォルダはタブで開き、その worktree が ✎、ほかも並ぶ。<br>iOS: worktree の場所を開くと、それが ✎ でほかも並ぶ。 |

## SSH 先・共有の daemon・askpass

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS | Notes |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: | --- |
| SSH 先のリポジトリ（ssh 越しのエンジン） | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | ✓ | VSCode: Remote-SSH が拡張をホストで動かす。<br>CLI: `-C ssh://host/path`。<br>TUI: `amonhen tui ssh://host/path`。<br>iOS: 内蔵の SSH で（ssh のコマンドはない）。秘密鍵はアプリが持つ。 |
| 共有の daemon を通す | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | n/a | CLI: `-C daemon:<path>`。<br>TUI: `amonhen tui daemon:<path>`。<br>iOS: iOS では daemon を動かせない。アプリが自分の接続で SSH 先のエンジンと話す |
| 合うものがなければホストにエンジンを送る | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | VSCode: 拡張が動くホストで、同梱したエンジンを使う。<br>Windows: 他のアプリと同じく、先に聞く。<br>iOS: ほかのアプリと同じく先に聞く。Send、Always Send to This Host（覚える）、Don’t Send（SSH Hosts の設定がなく戻せないので、この 1 回だけ）。 |
| Windows の SSH 先 | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | iOS: 内蔵の SSH は、scp の取り決めで SSH 先の `scp -t` にエンジンを送る。 |
| パスワード・パスフレーズを尋ねる askpass のダイアログ | ✓ | ✓ | ✓ | ✓ | n/a | △ | n/a | VSCode: VSCode の入力欄。拡張が git・ssh・共有の daemon に渡すスクリプトから尋ねる。<br>CLI: ダイアログはアプリのもの。<br>TUI: 一番下の行で。Unix だけ。Windows では git の credential helper・ssh-agent・pinentry に任せ、止まったらそう言う。<br>iOS: git は SSH 先でしか動かず、アプリのダイアログは届かない。内蔵の SSH はアプリの鍵でつなぐ |
| 署名の確かめ（この機械か、ホストの鍵） | ✓ | ✓ | ✓ | n/a | △ | ✓ | ✓ | VSCode: 拡張は `ssh://` のリポジトリを開かない。Remote-SSH では拡張がホストで動くので、開くほかのリポジトリと同じく、git がホストの鍵で確かめる。<br>CLI: `show`・`refs --verify` で確かめ、選択はない。<br>TUI: 詳細の `S` で、リポジトリごとに（`amonhen/tui.json` に覚える）。署名の行に、どこで確かめたかを添える。<br>iOS: SSH 先の git と鍵で（端末に gpg・ssh-keygen はない）。History の印とポップオーバーで |

## 端末の FE（TUI）

`amonhen tui`（`crates/tui`）の列は上の表にある。詳しいことと残りは [tui.md](tui.md)。端末でアプリと同じことができないところは、TUI の形にしている: 操作はキーで、メニューと右クリックのメニューの代わりに、命令の一覧（`:`）がメニューと同じ名前で並べる。確認・名前・選択は、シートの代わりに一番下の行で聞き、前と後の絵は画面に重ねる。タブと窓の代わりに、ほかの worktree で Enter、Quick Open で、TUI を閉じてそこで開き直す。
