# FE ごとの機能

[English](../frontends.md)

利用者に見える機能が、どの FE（フロントエンド）にあるか。機能の説明は [ux.md](ux.md) にあり、おもに macOS のアプリの形で書いてある。ここの章もその順に並べる。

- **macOS**: `apps/macos`
- **GTK4**: `apps/gtk4`。Linux と BSD 向け
- **Windows**: `apps/windows`。WinUI 3、まだ配っていない
- **VSCode**: 拡張、`apps/vscode`
- **CLI**: `crates/cli`
- **TUI**: 端末の FE、`amonhen tui`、`crates/tui`
- **iOS**: `apps/ios`、試作

**このページの中**: [足りないもの](#足りないもの)、[FE ごとの違い](#fe-ごとの違い)、その後に章ごとの表。

## 表の読み方

- ✓ ある。その FE の形のこともある。
- △ 一部だけある。何が足りないかは、表の下に書く。
- — ない。
- n/a 当てはまらないか、わざと土台に任せている。VSCode 本体の設定やキー割り当てなど。

CLI の列の △ は、表の下に断りがなければ、`amonhen run '{"op":…}'` の JSON でだけ使えること。

表の下には、できないことと、macOS のアプリとは違うやり方だけを書く。操作の場所や見た目は書かない。

## 直し方

- 機能を変えるときに、両方の言語を一緒に直す。
- 続けて `scripts/frontend-gaps.py` を動かすと、表から「足りないもの」を書き直す。`--check` なら、古くなった所を知らせるだけ。
- Windows と iOS のアプリは、macOS のアプリと形が違えば △ にする。土台がその形を許さないときは除く。
- メニューの操作は並べない。どの FE も `crates/commands` から取る。GTK4 にないものは `apps/gtk4/src/appmenu.rs` の `PENDING` に並べる（今は `show-assistant`）。

## 足りないもの

下の表から書き出したもの。△ は一部だけある。

<!-- gaps: written by scripts/frontend-gaps.py -->

**どのアプリにもまだない**

- [2. ブックマーク（リポジトリの一覧）](#2-ブックマークリポジトリの一覧): 新しいリポジトリの Init
- [3. Settings](#3-settings)
  - General: 起動時に開き直す・既定はタブかウインドウか
  - General: 端末と diff のツール
  - Appearance: フォント・グラフの色
  - Diff & Merge: unified/split・空白・前後の行・折り返し・タブの幅
  - △ 設定の変更の Undo・Redo
- [6. Working Copy](#6-working-copy): △ 差分の表示の選択
- [History](#history): Go to Ref
- [Blame・File History](#blamefile-history): 行の履歴
- [8. マージエディタ](#8-マージエディタ): 外のマージツールで開く
- [9. AI](#9-ai): すべてのファイルを AI で解く

**macOS**（上のほかに）

- [2. ブックマーク（リポジトリの一覧）](#2-ブックマークリポジトリの一覧): △ この機械の探すフォルダ / △ 手で作るグループ・行を Favorites やグループへドラッグ

**GTK4**（上のほかに）

- [2. ブックマーク（リポジトリの一覧）](#2-ブックマークリポジトリの一覧): △ この機械の探すフォルダ / △ 手で作るグループ・行を Favorites やグループへドラッグ
- [4. リポジトリの設定](#4-リポジトリの設定): リポジトリが設定するプログラムを、許可するまで止める
- [7. History の右の列](#7-history-の右の列): 整形した Markdown の目次
- [8. マージエディタ](#8-マージエディタ): マーカーなしで、丸いボタンかドラッグで片側を入れる
- [9. AI](#9-ai)
  - AI の会話をメインの横に
  - 新しい会話でリポジトリについて自由に聞く
  - AI がリポジトリのファイルを読む
  - AI の問いに選んだコミット・変更・ファイルを添える
  - AI の会話をリポジトリごとに残す
- [12. GitHub](#12-github): △ プルリクエストの作成

**Windows**（上のほかに）

- [2. ブックマーク（リポジトリの一覧）](#2-ブックマークリポジトリの一覧): △ この機械の探すフォルダ
- [3. Settings](#3-settings): AI: 使う AI・CLI の場所と版・モデル・言語・リポジトリごとの許可 / 目的ごとの AI のプロンプト
- [4. リポジトリの設定](#4-リポジトリの設定): リポジトリが設定するプログラムを、許可するまで止める
- [7. History の右の列](#7-history-の右の列): 整形した Markdown の目次
- [8. マージエディタ](#8-マージエディタ): マーカーなしで、丸いボタンかドラッグで片側を入れる
- [9. AI](#9-ai): すべて
- [11. メニュー](#11-メニュー): キーボードの近道のウインドウ
- [12. GitHub](#12-github): △ プルリクエストの作成

**VSCode**（上のほかに）

- [全体の配置](#全体の配置): △ Pull Requests・Worktrees は中身があるときだけ出す
- [サイドバー](#サイドバー): Pull Requests のグループ
- [3. Settings](#3-settings)
  - Git: 機械全体のページ
  - Git > Commits: 共有のメッセージのテンプレート
  - Accounts: GitHub
  - AI: 使う AI・CLI の場所と版・モデル・言語・リポジトリごとの許可
  - 目的ごとの AI のプロンプト
  - Performance: 永続キャッシュの場所・大きさ・消去
- [4. リポジトリの設定](#4-リポジトリの設定): △ Commits: メッセージのテンプレート
- [6. Working Copy](#6-working-copy): `#issue` の補完
- [History](#history): アバター / コミットごとの CI の状態とポップオーバー
- [7. History の右の列](#7-history-の右の列): △ すべてのファイルのプレビュー / 整形した Markdown の目次
- [9. AI](#9-ai): すべて
- [10. Activity](#10-activity): △ Operations / △ History / History のキャッシュの書き込み
- [12. GitHub](#12-github): すべて
- [13. 言語](#13-言語): 英語の UI と日本語の訳
- [14. Worktree](#14-worktree): △ worktree の詳細

**CLI**（上のほかに）

- [サイドバー](#サイドバー): お気に入りのブランチ / ブランチのアーカイブ / Pull Requests のグループ
- [3. Settings](#3-settings): Git > Commits: 共有のメッセージのテンプレート
- [History](#history): コミットごとの CI の状態とポップオーバー / worktree の HEAD のラベル
- [9. AI](#9-ai): すべて
- [12. GitHub](#12-github): すべて

**TUI**（上のほかに）

- [全体の配置](#全体の配置): △ Pull Requests・Worktrees は中身があるときだけ出す
- [サイドバー](#サイドバー)
  - △ ブランチを片付ける
  - PR でマージ済みのブランチの印
  - Pull Requests のグループ
  - △ Working Copy の下の worktree と変更の数
- [2. ブックマーク（リポジトリの一覧）](#2-ブックマークリポジトリの一覧)
  - △ この機械の探すフォルダ
  - △ 手で作るグループ・行を Favorites やグループへドラッグ
  - △ 状態の列
  - △ 自分の GitHub のリポジトリから選ぶ Clone
- [3. Settings](#3-settings): Accounts: GitHub / AI: 使う AI・CLI の場所と版・モデル・言語・リポジトリごとの許可 / 目的ごとの AI のプロンプト
- [4. リポジトリの設定](#4-リポジトリの設定): リポジトリが設定するプログラムを、許可するまで止める
- [5. ツールバー](#5-ツールバー): △ Pull のシート / △ Push のシート / △ いくつもを 1 つにマージ
- [5d. Range Diff](#5d-range-diff): △ Range Diff の表示
- [6. Working Copy](#6-working-copy)
  - 一覧の Staged と Unstaged の節
  - 変更のあるファイルか、作業ツリーのすべてのファイルか
  - `#issue` の補完
  - △ Unstaged・Staged・All
  - 変更のない行を畳み、20 行ずつ・すべて開く
  - hunk の見出しの Stage Hunk・Discard Hunk
  - 選んだいくつかのファイルの差分を並べる
  - Working Copy のプレビュー
- [History](#history): △ 表示: 順・1 行・行の項目・マージ済みを畳む・祖先を目立たせる / アバター / コミットごとの CI の状態とポップオーバー
- [7. History の右の列](#7-history-の右の列)
  - △ メッセージ全体・ドラッグできる境・⤢ で広げる
  - △ 変更ファイルを差分のファイルの見出しで兼ねる
  - コミットの先頭のファイルを開いて見せる
  - 画像を比べる
  - コミットの差分のプレビュー
  - 透けた絵の下の市松模様を明るく・暗く
  - すべてのファイルのプレビュー
  - 整形した Markdown の中を探す
  - 整形した Markdown の目次
  - すべてのファイル: Android の VectorDrawable の絵
- [8. マージエディタ](#8-マージエディタ): △ Magic Merge
- [9. AI](#9-ai): すべて
- [12. GitHub](#12-github): すべて
- [14. Worktree](#14-worktree): △ worktree の詳細
- [SSH 先・共有の daemon・askpass](#ssh-先共有の-daemonaskpass): △ パスワード・パスフレーズを尋ねる askpass のダイアログ

**iOS**（上のほかに）

- [2. ブックマーク（リポジトリの一覧）](#2-ブックマークリポジトリの一覧): △ 手で作るグループ・行を Favorites やグループへドラッグ
- [4. リポジトリの設定](#4-リポジトリの設定): リポジトリが設定するプログラムを、許可するまで止める
- [7. History の右の列](#7-history-の右の列): 整形した Markdown の目次
- [8. マージエディタ](#8-マージエディタ): マーカーなしで、丸いボタンかドラッグで片側を入れる
- [11. メニュー](#11-メニュー): キーボードの近道のウインドウ
- [12. GitHub](#12-github): △ プルリクエストの作成

<!-- /gaps -->

## FE ごとの違い

### GTK4

GTK4 のアプリは、macOS のアプリと同じふるまいをめざす。違えるのはプラットフォームに従う所だけで、おもに [GNOME HIG](https://developer.gnome.org/hig/) による。

- **最後のウインドウを閉じる**と、アプリが終わる。
- **History の検索**は GNOME の検索バー。Ctrl+F か、History で文字を打つと開く。日本語入力では先に Ctrl+F を押す。押さないと、最初の一打が英字のまま入る。
- **ポップオーバー**の外を押すと、閉じるだけ。macOS では、押した先にも届く。
- **取り消せない操作の確認**は、キャンセルが先で、Return と Esc もキャンセル。消すボタンは赤。
- **ヘッダーバー**はアイコンだけ。
- **キーの近道**は、GNOME が使うものをずらすか外す。一覧するウインドウがある。
- **AI** は Claude Code と Codex だけ。
- **fsmonitor** には、入っていれば Watchman を使う。
- **呼び名**: Finder・「この Mac」・Homebrew・launchd の代わりに、ファイルマネージャー・「このコンピューター」・パッケージマネージャー・systemd や cron。

### VSCode

- **メインビュー**では、アプリと同じシートで聞く。閉じているときは、ダイアログと選択の一覧で聞く。
- **VSCode に任せるもの**: 設定・キー割り当て・テーマ・マージエディタ・出力チャンネル。
- **GitHub と AI** は入れない。マージ済みのプルリクエストだけは、ブランチの印と片付けのために `gh` で読む。
- **エンジンがないとき**は、拡張が自分で git を動かし、できることが減る。
  - **ページ**: リポジトリの設定・Reflog・Blame・File History・すべてのファイルがない。
  - **ブランチ**: フォルダに分けるだけ。お気に入り・アーカイブ・履歴のない新しいブランチと、ブランチの片付けはない。
  - **タグ・リモート・worktree・subtree**: 一覧と新しいタグだけで、今あるものは変えられない。submodule は更新と開くだけ。
  - **Working Copy**: いつも Staged と Unstaged の節に分かれ、差分も別々。行数と Add to .gitignore はない。
  - **History**: 検索・畳み・祖先の強調・署名の印・コミットの複数選択がない。
  - **差分**: 畳みと広げ・空白の無視・ファイルを並べる・Markdown のプレビュー・構文の色がない。
  - **操作**: Reset・ファイルを戻す・アーカイブ・bundle がない（bundle からの clone はできる）。コミットの編集は 1 つずつで、最初の merge まで。

### TUI

詳しいことと残りは [tui.md](tui.md) にある。

- **操作はキー**。命令の一覧（`:`）に、メニューと同じ名前で並ぶ。
- **確認**はシートの代わりに、一番下の行で聞く。前と後の絵は画面に重ねる。
- **タブとウインドウはない**。ほかの worktree での Enter と Quick Open は、そこで TUI を開き直す。

### iOS

iOS のアプリは、SSH 先（ペアリングした Mac も含む）のリポジトリに限って、macOS のアプリと同じことをめざす。

- **端末の中にリポジトリを置かない**。手元のリポジトリ・共有の daemon・Finder・ターミナル・エディタに関わるものはない。
- **SSH はアプリの中で動かす**（`crates/ssh`）。鍵と known hosts もアプリが持つ。
- **git・`gh`・Claude Code・Codex** は SSH 先で動く。
- **長押し**で、右クリックと同じメニューを出す。

## 全体の配置

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Workspace の行でメインの表示を切り替える（Working Copy・History・Stashes・Reflog…） | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| コンフリクトがあるあいだ Conflicts の行と数 | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| stash があるときだけ Stashes の行と数 | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Range Diff を開いているあいだの Range Diff の行 | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Branches・Remotes・Tags を絞り込む欄 | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| ブランチ・タグをいくつも選ぶ | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Pull Requests・Worktrees は中身があるときだけ出す | ✓ | ✓ | ✓ | △ | n/a | △ | ✓ |

### 違うところ

**Workspace の行でメインの表示を切り替える**

- VSCode: Stashes はページではなく、サイドバーの節。
- TUI: stash はサイドバーに並ぶ。

**Range Diff を開いているあいだの Range Diff の行**

- TUI: ほかのファイルの Blame か File History を開くまで。

**Branches・Remotes・Tags を絞り込む欄**

- VSCode: ボタンを押して語を入れる。合うものは、フォルダに分けず完全な名前で並ぶ。

**Pull Requests・Worktrees は中身があるときだけ出す**

- VSCode・TUI: △ Worktrees だけ。GitHub の部分はない。
- Windows・iOS: worktree は Working Copy の下に並ぶ。

## サイドバー

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Branches の並び（今のもの・活発・止まった・マージ済み・アーカイブ・積み重ね） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| お気に入りのブランチ | ✓ | ✓ | ✓ | ✓ | — | ✓ | ✓ |
| ブランチのアーカイブ | ✓ | ✓ | ✓ | ✓ | — | ✓ | ✓ |
| ブランチを片付ける（取り込み済み・PR でマージ済み・上流が消えた。Undo 1 回） | ✓ | ✓ | ✓ | ✓ | △ | △ | ✓ |
| PR でマージ済みのブランチの印（GitHub で squash・rebase） | ✓ | ✓ | ✓ | ✓ | △ | — | ✓ |
| お気に入りをドラッグで並べ替える | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| ブランチのメニュー: checkout・名前の変更・削除（未マージは Delete Anyway） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| checkout していないブランチの同期（Fast-Forward・Push・Publish） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| タグの一覧 | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| タグのリモートの印（ない・違う）とポップオーバー | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| タグの署名の印 | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| タグのメニュー: Push to・Replace on・削除・リモートから削除 | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| リモートとそのブランチ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| リモートのメニュー: 追加・名前の変更・URL の変更・削除・Prune | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Pull Requests のグループ | ✓ | ✓ | ✓ | — | — | — | ✓ |
| Submodules のグループ（Update・新しいウインドウで開く） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| submodule の印とメニュー（更新・URL・追うブランチ・追加・外す・同期） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| submodule: リポジトリのデータを .git/modules に移す・それぞれで命令を動かす | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Working Copy の下の worktree と変更の数（✎ ⌂ ⑂） | ✓ | ✓ | ✓ | ✓ | △ | △ | ✓ |
| shallow clone・partial clone（History）と sparse checkout（Working Copy）の印 | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |

### 違うところ

**Branches の並び**

- TUI: `/` の付いた名前をフォルダに分けない。

**ブランチを片付ける**

- TUI: △ PR でマージ済みのブランチは探さない。

**お気に入りをドラッグで並べ替える**

- VSCode・TUI・iOS: ドラッグではなく、メニューかキーで上下に動かす。

**ブランチのメニュー: checkout・名前の変更・削除**

- VSCode: コマンドパレットの Rename Branch… は、今のブランチの名前を変える。
- iOS: メニューから消せるのは 1 つずつ。

**タグのリモートの印**

- VSCode・TUI: ポップオーバーはない。リモートごとの状態は、ツールチップか一番下の行に出す。

**タグの署名の印**

- iOS: SSH 先の鍵で確かめる。

**リモートのメニュー: 追加・名前の変更・URL の変更・削除・Prune**

- VSCode: 名前・URL・接続の確認は 1 つのシートではなく、別々の項目。

**Submodules のグループ**

- TUI・iOS: submodule は、このリポジトリと入れ替わりに開く（iPad では新しいウインドウでも）。

**Working Copy の下の worktree と変更の数**

- VSCode: ほかの worktree で使っているブランチは、Checkout の代わりに Open Worktree。
- CLI: `worktree list --changes`。
- TUI: △ フォルダ・ブランチ・変更の数だけを、別の節に出す。

## 1. タブとウインドウ

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| ウインドウの中のリポジトリのタブ | ✓ | ✓ | ✓ | n/a | n/a | n/a | n/a |
| 別のウインドウ（New Window） | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| 起動時にウインドウとタブを戻す | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| SSH・daemon のリポジトリのつなぎ中のタブ（Cancel・Try Again） | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| 題に未コミットの ● と ahead/behind | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| 最後のウインドウを閉じてもアプリは終わらない | ✓ | n/a | n/a | n/a | n/a | n/a | n/a |

### 違うところ

**ウインドウの中のリポジトリのタブ**

- TUI・iOS: タブはない。TUI は worktree の上の Enter で開き直し、iPad は 1 つのウインドウに 1 つのリポジトリ。

**別のウインドウ**

- iOS: iPad だけ。

**最後のウインドウを閉じてもアプリは終わらない**

- GTK4・Windows: ほかのアプリと同じく終わる。

## 2. ブックマーク（リポジトリの一覧）

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| All・Favorites・Places・グループのあるリポジトリのページ | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ |
| 手元・SSH のリポジトリを足す | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ |
| この機械の探すフォルダ（深さ・見張り） | △ | △ | △ | n/a | n/a | △ | n/a |
| SSH 先の探すフォルダ | ✓ | ✓ | ✓ | n/a | △ | ✓ | ✓ |
| 場所の下のリポジトリのフォルダの木 | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ |
| 手で作るグループ・行を Favorites やグループへドラッグ | △ | △ | ✓ | n/a | n/a | △ | △ |
| 状態の列（ブランチ・変更・ahead/behind・最後のコミット・開いた時）、並べ替え、列の順の入れ替え | ✓ | ✓ | ✓ | n/a | n/a | △ | ✓ |
| お気に入り・表示名・色のラベル | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ |
| タブ・ウインドウで開く、Finder（ファイル）・Terminal・エディタ | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ |
| 選んだリポジトリを Fetch | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ |
| Quick Open（あいまい検索） | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ |
| ツールバーのリポジトリ名で切り替える | ✓ | ✓ | ✓ | ✓ | n/a | n/a | ✓ |
| 自分の GitHub のリポジトリから選ぶ Clone | ✓ | ✓ | ✓ | n/a | △ | △ | ✓ |
| Clone: 取得する範囲（すべて・中身は必要なときに・最近の履歴）と、一部のフォルダだけ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | ✓ |
| subtree（追加・Pull・Push・Split） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Clone: submodule も取り出す | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | ✓ |
| 新しいリポジトリの Init | — | — | — | n/a | — | — | — |

### 違うところ

**All・Favorites・Places・グループのあるリポジトリのページ**

- iOS: 一覧はこの端末だけのもの。

**この機械の探すフォルダ**

- macOS・GTK4・Windows・TUI: △ 除くフォルダは決まったもので、変えられない。
- Windows・TUI: 見張るのは、リポジトリのページを開いている間だけ。

**SSH 先の探すフォルダ**

- CLI: アプリのために `find-repositories` で探す。

**手で作るグループ・行を Favorites やグループへドラッグ**

- macOS・GTK4・iOS: △ グループそのものは並べ替えられない。
- TUI: △ グループの名前を打つ。ドラッグはない。

**状態の列**

- TUI: △ 列の順は変えられない。
- iOS: 最後に開いた日時だけ。SSH 先のリポジトリは、macOS でも同じ。

**タブ・ウインドウで開く、Finder**

- iOS: iPad の新しいウインドウだけ。ファイルを開くアプリが iOS にはない。

**選んだリポジトリを Fetch**

- iOS: 1 つずつ順に。失敗は最後に並べる。

**Quick Open**

- TUI: SSH 先の探すフォルダは対象にしない。

**自分の GitHub のリポジトリから選ぶ Clone**

- VSCode: VSCode 本体の Git: Clone。
- CLI・TUI: △ URL だけ。自分のリポジトリの一覧はない。
- iOS: 開いているリポジトリの SSH 先に clone する。

**新しいリポジトリの Init**

- macOS: File メニューの設計にはあるが、作っていない。

## 3. Settings

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| ウインドウの高さを選んだタブの中身に合わせる | ✓ | ✓ | n/a | n/a | n/a | n/a | n/a |
| General: 開いたリポジトリをブックマークする | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| General: 起動時に開き直す・既定はタブかウインドウか | — | — | — | n/a | n/a | n/a | — |
| General: 自動で fetch | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| General: 外のエディタ | ✓ | ✓ | ✓ | n/a | n/a | n/a | n/a |
| General: 端末と diff のツール | — | — | — | n/a | n/a | n/a | — |
| Git: 機械全体のページ（Author and Signing・Commits・Operations・Working Copy・Keys and Values） | ✓ | ✓ | ✓ | — | △ | n/a | n/a |
| Git > Commits: 共有のメッセージのテンプレート | ✓ | ✓ | ✓ | — | — | n/a | ✓ |
| Git > Programs: git・gpg・ssh-keygen・gpgsm | ✓ | ✓ | ✓ | n/a | △ | n/a | n/a |
| Git > この機械の Environment Variables（渡す・秘密を隠す） | ✓ | ✓ | ✓ | n/a | n/a | n/a | n/a |
| Environment Variables: ログインシェルのものを使う（Read Again・SSH agent） | ✓ | n/a | n/a | n/a | n/a | n/a | n/a |
| Git: ローカル（この機械）と SSH 先を 1 つのタブに | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| SSH Hosts: + / − の付いたホスト、届かないものは薄く | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| SSH Hosts > Connection: 状態・Check Connection・エンジン | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| SSH Hosts > Connection: 署名の確かめ方 | ✓ | ✓ | ✓ | n/a | n/a | n/a | n/a |
| SSH Hosts > Connection: 探すフォルダ | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| SSH Hosts: ホストのすべてのリポジトリの git のページ | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| SSH Hosts: ホストの Environment Variables（ログインシェルの切り替え） | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| ホスト・この機械の列で選ぶパスのシート | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| Accounts: GitHub（CI の状態・アバター） | ✓ | ✓ | ✓ | — | n/a | — | ✓ |
| Appearance: History の順・1 行・行の項目・アバター | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| Appearance: フォント・グラフの色 | — | — | — | n/a | n/a | n/a | — |
| Theme: ウインドウの背景（透過とぼかし・背景画像・ツールバーの色・リポジトリごと） | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| Theme: 構文と差分の色（内蔵のテーマ・VSCode のテーマ・差分は標準の色） | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| Diff & Merge: 開いたときに迷わないコンフリクトを解く | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| Diff & Merge: unified/split・空白・前後の行・折り返し・タブの幅 | — | — | — | — | n/a | n/a | — |
| AI: 使う AI・CLI の場所と版・モデル・言語・リポジトリごとの許可 | ✓ | ✓ | — | — | n/a | — | ✓ |
| 目的ごとの AI のプロンプト（タブで選び、その場で編集・既定に戻す・試す） | ✓ | ✓ | — | — | n/a | — | ✓ |
| Performance: commit-graph・共有の daemon | ✓ | ✓ | ✓ | ✓ | n/a | n/a | ✓ |
| Performance: fsmonitor | ✓ | ✓ | ✓ | ✓ | n/a | n/a | n/a |
| Performance: 永続キャッシュの場所・大きさ・消去 | ✓ | ✓ | ✓ | — | △ | n/a | ✓ |
| 設定の変更の Undo・Redo | △ | △ | △ | n/a | n/a | n/a | △ |

### 違うところ

**ウインドウの高さを選んだタブの中身に合わせる**

- macOS: macOS 15 から。14 では手で大きさを変える。
- Windows: 設定はメインのウインドウの中のページ。

**General: 開いたリポジトリをブックマークする**

- TUI: 設定のページはない。アプリで決めたものを読む。

**General: 起動時に開き直す・既定はタブかウインドウか**

- macOS・GTK4: いつも開き直す。スイッチはない。

**General: 自動で fetch**

- VSCode: VSCode 本体の `git.autofetch`。
- iOS: アプリが前に出ている間だけ。

**General: 外のエディタ**

- Windows: なければメモ帳。フォルダは開けない。

**Git: 機械全体のページ**

- iOS: SSH 先のページがこの役をする。

**Git > Commits: 共有のメッセージのテンプレート**

- iOS: このアプリだけの一覧。

**Git > Programs: git・gpg・ssh-keygen・gpgsm**

- VSCode: ここで選んだ git を動かす。なければ `git.path`。

**Environment Variables: ログインシェルのものを使う**

- GTK4・Windows: 要らないので作らない。アプリは利用者の環境をもともと受け取る。

**SSH Hosts: + / − の付いたホスト、届かないものは薄く**

- VSCode: Remote-SSH がこの役をする。

**ホスト・この機械の列で選ぶパスのシート**

- Windows: File > Open… と Clone は OS のダイアログ。
- iOS: SSH 先だけ。iPhone では 1 フォルダずつ。

**Appearance: History の順・1 行・行の項目・アバター**

- TUI: 順とたたみはキーで選ぶ。

**Theme: ウインドウの背景**

- GTK4: ぼかしはない。
- Windows: ぼかしの強さは決まっている。
- iOS: 背景画像とツールバーの色だけ。iOS では後ろを透かせない。

**Theme: 構文と差分の色**

- VSCode・TUI: VSCode のテーマと、端末の色に従う。

**AI: 使う AI・CLI の場所と版・モデル・言語・リポジトリごとの許可**

- iOS: Claude Code と Codex は SSH 先で動かす。

**Performance: commit-graph・共有の daemon**

- iOS: 共有の daemon はない。SSH 先ごとに 1 つの接続を分け合う。

**Performance: fsmonitor**

- GTK4: Watchman と git 2.26 以降が要る。

**Performance: 永続キャッシュの場所・大きさ・消去**

- Windows: AI がないので History だけ。
- CLI: `log --rebuild` と `daemon rebuild` で作り直す。

**設定の変更の Undo・Redo**

- macOS・GTK4・Windows・iOS: △ git の設定とリポジトリの設定だけ。

## 4. リポジトリの設定

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| 設定のページ（ページの一覧・git の行・行ごとの出どころ・↩︎・ⓘ） | ✓ | ✓ | ✓ | ✓ | n/a | n/a | ✓ |
| Author and Signing（署名の選択・集めた鍵・mailmap） | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ |
| Commits: メッセージのテンプレート（なし・共有・独自・ファイル） | ✓ | ✓ | ✓ | △ | △ | n/a | ✓ |
| Branches: 既定のブランチを選ぶ | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ |
| Operations: 新しいブランチの上流・pull・fetch.prune・autostash・updateRefs・コンフリクトの書き方・rerere | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ |
| rerere: 1 つの解決を忘れる（マージエディタ）・すべて忘れる（リポジトリの設定） | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ |
| Working Copy: 改行・実行ビット・`.git/info/exclude` の編集 | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ |
| Remotes: 表と、つながるか確かめるシート | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ |
| Hooks: 表・Enabled・スクリプト・Create Hook… | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ |
| リポジトリが設定するプログラムを、許可するまで止める | ✓ | — | — | n/a | ✓ | — | — |
| LFS: 入っているか・パターン・Track Pattern…・ファイルの数 | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ |
| Keys and Values（git config の表、Basic / Customized / All、Combined / Levels） | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ |
| 要る git の版を添えて行を無効にする | ✓ | ✓ | ✓ | ✓ | n/a | n/a | ✓ |
| git の行にリポジトリの形（shallow・partial・sparse・maintenance） | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ |
| 取得とフォルダ: shallow clone の履歴を取り足す（数・日付まで・すべて） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| 取得とフォルダ: partial clone の中身をすべて取る（git 2.36） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| 取得とフォルダ: sparse checkout のフォルダを HEAD の木から選ぶ（git 2.25） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| 取得とフォルダ: git maintenance の切り替え（git 2.31） | ✓ | ✓ | ✓ | ✓ | △ | n/a | ✓ |

### 違うところ

**設定のページ**

- VSCode: このリポジトリの分だけ。
- TUI: 設定のページはない。

**Author and Signing**

- VSCode: 鍵を集めるのは、選んでいる形式のものだけ。
- iOS: 鍵は SSH 先のもの。

**Commits: メッセージのテンプレート**

- VSCode: △ 共有のテンプレートはない。
- iOS: 共有のテンプレートはアプリだけのもの。Mac で選んだ名前がないことがある。

**Remotes: 表と、つながるか確かめるシート**

- VSCode: 値はシートではなく入力欄で聞く。

**Hooks: 表・Enabled・スクリプト・Create Hook…**

- Windows: 無効にはできない。git が権限に関わらず動かすため。

**リポジトリが設定するプログラムを、許可するまで止める**

- GTK4・Windows・TUI・iOS: プログラムは、前と同じくそのまま動く。
- VSCode: VSCode の「ワークスペースの信頼」に任せる。
- CLI: `amonhen programs`。帯やシートはない。

**Keys and Values**

- iOS: Levels は列ではなく、キーの下の行に出す。

**git の行にリポジトリの形**

- CLI: shallow・partial・sparse なら、`status` に出る。

**取得とフォルダ: sparse checkout のフォルダを HEAD の木から選ぶ**

- TUI: フォルダを打つ。Tab で補う。

## 5. ツールバー

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| 履歴のない新しいブランチ（空から・ファイルを残して） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| ブランチの切り替え（あいまい検索・最近・追跡・新しいブランチ） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Fetch のシート（すべてか 1 つのリモート、prune を示す） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Pull のシート（コミット・merge / rebase / ff-only・なければ上流） | ✓ | ✓ | ✓ | ✓ | △ | △ | ✓ |
| Push のシート（注意・コミットと差分・lease 付きの Force Push） | ✓ | ✓ | ✓ | ✓ | △ | △ | ✓ |
| Publish（リモートと名前を選ぶ） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Merge（fast-forward だけ・no-ff・squash の選択） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| いくつもを 1 つにマージ（順番・コンフリクトの見込み） | ✓ | ✓ | ✓ | ✓ | △ | △ | ✓ |
| 前と後を描く Rebase のシート | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Stash（メッセージ・未追跡を含める） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Stash: stage した変更だけ・index を残す・選んだファイルだけ | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| ignore されたファイルを消す（先に一覧） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| 最新の stash を Pop（先に尋ねる） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Activity のくるくると数 | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Refresh・Rebuild History・Verify Signatures Again | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| 直前の操作の Undo（尋ね、何を戻すか示す） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| 範囲付きの History の検索（件名・作者・ID・パス・中身） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| ahead/behind のバッジ | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| ツールバーのカスタマイズ | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| 120 秒黙った network の git を止める | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |

### 違うところ

**ブランチの切り替え**

- VSCode: 近道はない。⌘⇧B は VSCode のビルド。

**Pull のシート**

- VSCode: コンフリクトの見込みは出さない。
- TUI: △ 手元だけのコミットは数だけで、一覧はない。

**Push のシート**

- Windows: シートは動かせず、大きさも変えられない。
- VSCode: 差分は VSCode の diff エディタで開く。
- TUI: △ 差分は出さない。

**いくつもを 1 つにマージ**

- VSCode: 並べ替えは、順に選び直す。
- CLI: `merge-check` で、コンフリクトを先に確かめられる。
- TUI: △ 印を付けた順。ぶつかるものを最後に回せるだけ。

**前と後を描く Rebase のシート**

- CLI: `rewrite-preview` が絵を出す。

**Activity のくるくると数**

- VSCode: VSCode の進み具合の通知。
- TUI: 一番上の行に操作の名前。数は出ない。

**Refresh・Rebuild History・Verify Signatures Again**

- CLI: `log --rebuild` と `daemon rebuild`。

**直前の操作の Undo**

- VSCode: 通知の Undo は尋ねない。

**ahead/behind のバッジ**

- CLI: `status` に出る。

**ツールバーのカスタマイズ**

- GTK4: アイコンだけ。2 つのメニューは動かせない。
- Windows・iOS: バーがドラッグを受けないので、シートの中の段で編集する。
- iOS: アイコンか文字のどちらか。Terminal・Editor・Finder はない。

## 5a. Stashes

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Stashes の表示（一覧と中身） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| stash の行の詳細（ブランチ・HEAD に対する元・未追跡） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Apply・Pop・Drop…（Undo できる）・Branch… | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |

### 違うところ

**Stashes の表示**

- VSCode: 一覧はサイドバー。1 つを開くとメインビューに出る。
- CLI: `refs` に並び、`show stash@{n}` で中身を出す。

## 5b. Reflog

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| 「どのブランチにもない」の付いた Reflog の表示 | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Reflog の操作（New Branch・Checkout・New Tag・Reset・Show in History・Copy） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |

## 5c. Reset

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| コミットへ Reset（Soft / Mixed / Hard、Hard は先に stash、Undo できる） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |

## 5d. Range Diff

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Range Diff の表示（= ! < >・Changes Only・差分の差分） | ✓ | ✓ | ✓ | ✓ | ✓ | △ | ✓ |
| Compare with Previous Version | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| History の 2 つのコミット・Reflog の行を 2 つの版として比べる | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| 範囲を直して比べ直す | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |

### 違うところ

**Range Diff の表示**

- TUI: △ 独立したページではない。

## 6. Working Copy

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| 1 つのチェックボックスの一覧（☑ ▣ ☐、見出し・フォルダのチェック） | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| List / Tree / File Name | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| 一覧の Staged と Unstaged の節（1 つの一覧と切り替え） | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ |
| 変更のあるファイルか、作業ツリーのすべてのファイルか | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ |
| パスで絞り込む | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| 行ごとの +/− の数と、ホバーで Discard | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Space で切り替え、⌫ で捨てる | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| 上のコミットの欄、50/72 の数と本文の目安の線 | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| リポジトリごとの下書き、テンプレートから始める | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| 最近のメッセージ（⌥↑ / ⌥↓・一覧） | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Conventional の種類・Co-authored-by・Signed-off-by を入れる | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| `#issue` の補完 | ✓ | ✓ | ✓ | — | n/a | — | ✓ |
| Commit and Push・Amend | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| Fixup / Squash Commit For | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| hooks の出力のシート | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Commit が押せない理由を出す | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| HEAD → 作業ツリーの 1 つの差分と、行・hunk のチェック | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Unstaged・Staged・All（見る側は Working Copy で 1 つ） | ✓ | ✓ | ✓ | ✓ | ✓ | △ | ✓ |
| 変更のない行を畳み、20 行ずつ・すべて開く | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ |
| hunk の見出しの Stage Hunk・Discard Hunk（選ぶと Lines）か変更の帯を、設定で選ぶ | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ |
| 選んだいくつかのファイルの差分を並べる | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ |
| 行の範囲の選択、J/K・⌥J/⌥K | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| 重ねられないファイルの Unstaged / Staged の切り替え | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| 差分の表示の選択（unified/split・前後の行・折り返し） | △ | △ | △ | △ | n/a | △ | △ |
| 空白を無視する（その間は行ごとの stage・破棄はしない） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| 行・hunk・ファイルを捨てる（Undo できる） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Add to .gitignore | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| コンフリクトのファイルからマージエディタを開く | ✓ | ✓ | ✓ | ✓ | n/a | n/a | ✓ |
| Working Copy のプレビュー（Markdown・SVG・VectorDrawable・図の前後） | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ |
| 一部のフォルダだけを取り出しているとき、一覧の上に知らせる | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |

### 違うところ

**一覧の Staged と Unstaged の節**

- TUI: 1 つの一覧だけ。

**行ごとの +/− の数と、ホバーで Discard**

- CLI: `diff --stat`。
- iOS: ホバーがないので、Discard はスワイプ。

**Space で切り替え、⌫ で捨てる**

- VSCode: ⌫ は 1 行だけ、Space は選んだ全部に効く。

**上のコミットの欄、50/72 の数と本文の目安の線**

- macOS・GTK4・Windows・VSCode: 差分の上。件名だけに畳める。
- VSCode・TUI・iOS: 72 を超えた分を、数か色で示す。目安の線はない。

**リポジトリごとの下書き、テンプレートから始める**

- VSCode・TUI: git の `commit.template` だけ。共有のテンプレートは使わない。

**Commit and Push・Amend**

- CLI: `commit --amend`。Commit and Push はない。

**Unstaged・Staged・All**

- TUI: △ いつも All。`s` で側を替えられるのは、1 つの差分に重ねられないファイルだけ。

**行の範囲の選択、J/K・⌥J/⌥K**

- iOS: J・K には外付けのキーボードが要る。

**差分の表示の選択**

- macOS・GTK4・Windows・VSCode・TUI・iOS: △ 長い行の折り返しだけ。左右に並べる表示も、前後の行数の設定もない。

**空白を無視する**

- CLI: `--combined` とは一緒に使えない。

**コンフリクトのファイルからマージエディタを開く**

- macOS・GTK4・Windows・iOS: UTF-8 でないファイルは開けない。片側を選ぶ。
- VSCode: VSCode のマージエディタを開く。
- TUI: 差分にマーカーが出て、キーで解く。

**一部のフォルダだけを取り出しているとき、一覧の上に知らせる**

- CLI: `status` に出る。

## History

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| ブランチ・タグのラベル付きのグラフ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| 大きな履歴をかたまりで読み、永続キャッシュを使う | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| 一致の数・次 / 前・一致だけの検索 | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| 表示: 順・1 行・行の項目・マージ済みを畳む・祖先を目立たせる | ✓ | ✓ | ✓ | ✓ | △ | △ | ✓ |
| アバター | ✓ | ✓ | ✓ | — | n/a | — | ✓ |
| コミットの署名の印 | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| コミットごとの CI の状態とポップオーバー | ✓ | ✓ | ✓ | — | — | — | ✓ |
| worktree の HEAD のラベル（✎ ⌂ ⑂・変更の数） | ✓ | ✓ | ✓ | ✓ | — | ✓ | ✓ |
| Go to HEAD・Parent・Child | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| Go to Ref | — | — | — | — | n/a | — | — |
| いくつものコミットを選ぶ（範囲・2 つ・飛び飛び） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| 選んだいくつもの ref の History | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| コミットのメニュー: checkout・新しいブランチやタグ・cherry-pick・revert・ID のコピー | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| 編集モード（pick・reword・squash・fixup・drop・edit、ドラッグで並べ替え） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| 書き換えの見込み（積み重ね・push 済みのブランチ、コンフリクトの見込み） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| 近道: Edit Message…・Squash into Previous…・Drop…・Combine N…・コミットのドラッグ | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| コミットを分ける | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| 編集でマージを保つ（`--rebase-merges`） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| shallow clone: 終わりの帯で取り足す、境界のコミットの印 | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |

### 違うところ

**ブランチ・タグのラベル付きのグラフ**

- TUI: 1 コミット 1 行。

**一致の数・次 / 前・一致だけの検索**

- CLI: `log <query>` が一致したものを並べる。

**表示: 順・1 行・行の項目・マージ済みを畳む・祖先を目立たせる**

- CLI: △ 順とたたみだけ。
- TUI: △ いつも 1 行。

**アバター**

- iOS: 一覧ではなく、コミットの詳細に出す。

**コミットの署名の印**

- CLI: `show` に出る。

**コミットごとの CI の状態とポップオーバー**

- iOS: 今のブランチと既定のブランチの、最近のコミットだけ。

**いくつものコミットを選ぶ**

- CLI: `diff` で 2 つまで。

**コミットのメニュー: checkout・新しいブランチやタグ・cherry-pick・revert・ID のコピー**

- VSCode: New Tag… でメッセージも書ける（注釈付きのタグ）。アプリにはない。

**編集モード**

- VSCode・TUI・iOS: History の上で直接ではなく、別の一覧で編集する。

**書き換えの見込み**

- iOS: メッセージの編集・Squash・Drop では、コンフリクトの見込みを出さない。対話的な rebase では出す。

**近道: Edit Message…・Squash into Previous…・Drop…・Combine N…・コミットのドラッグ**

- VSCode・iOS: ウインドウの外へのドラッグでは消せない。
- iOS: メッセージの編集・Squash・Drop は、シートの後すぐに書き換える。
- TUI: Squash の代わりに、親への fixup。

**shallow clone: 終わりの帯で取り足す、境界のコミットの印**

- CLI: `log` が、どこで終わっているかを知らせる。

## 7. History の右の列

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| メッセージ全体・ドラッグできる境・⤢ で広げる | ✓ | ✓ | ✓ | ✓ | n/a | △ | ✓ |
| 詳細の中を探す | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| 変更ファイルを差分のファイルの見出しで兼ねる（最初は畳む・貼り付く・操作は帯 1 本） | ✓ | ✓ | ✓ | ✓ | ✓ | △ | ✓ |
| コミットの先頭のファイルを開いて見せる（一度に開いて並べるファイル、設定） | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ |
| 変更ファイルをリストか、フォルダを畳めるツリーで | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| hunk の前後を広げる・ファイル全体を出す | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| 空白を無視する（行末・量の違い・すべて） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| 画像を比べる（並べる・スワイプ・オニオンスキン・違うピクセル） | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ |
| コミットの差分のプレビュー（Markdown・SVG・VectorDrawable） | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ |
| 透けた絵の下の市松模様を明るく・暗く（既定は絵の色から） | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ |
| すべてのファイル: その時点の木と、コミットの行に印を付けたファイルの中身 | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| すべてのファイルのプレビュー（画像・SVG・Markdown・ほかのバイナリ） | ✓ | ✓ | ✓ | △ | n/a | — | ✓ |
| 整形した Markdown の中を探す（キーの札・表のマスも） | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ |
| 整形した Markdown の目次（見出しへのリンクも） | ✓ | — | — | — | n/a | — | — |
| すべてのファイル: Android の VectorDrawable の絵 | ✓ | ✓ | ✓ | ✓ | n/a | — | ✓ |
| ファイルの見出しのメニュー（Blame・File History・パスのコピー・開く） | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| 選んだものの差分（範囲をまとめる・A..B / A...B・飛び飛び） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| 選んだものの操作（cherry-pick・revert・squash・ID のコピー） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| 署名のポップオーバー | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| 単語の強調と構文の色 | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |

### 違うところ

**メッセージ全体・ドラッグできる境・⤢ で広げる**

- TUI: △ ⤢ はない。
- iOS: iPhone では独立したページ。

**詳細の中を探す**

- VSCode: メインビュー全体を探す。まだ読んでいない差分は探さない。
- iOS: 差分は、そのページの中で探す。

**変更ファイルを差分のファイルの見出しで兼ねる**

- TUI: △ 最初に畳むのは、生成物と大きなファイルだけ。
- iOS: 詳細には一覧を出し、差分は別のページで開く。

**hunk の前後を広げる・ファイル全体を出す**

- iOS: 前後の 20 行は、すべての hunk で一度に広がる。

**画像を比べる**

- VSCode: 20 MB を超える画像は比べない。

**コミットの差分のプレビュー**

- iOS: 別のページで開く。

**すべてのファイル: その時点の木と、コミットの行に印を付けたファイルの中身**

- TUI: 中身はテキストだけ。

**すべてのファイルのプレビュー**

- GTK4: Quick Look の代わりに、GNOME のプレビューか既定のアプリ。
- Windows: Quick Look の代わりに既定のアプリ。
- VSCode: △ ほかのバイナリは VSCode のエディタで開く。読み込める Mermaid のテーマは 1 つ。

**整形した Markdown の中を探す**

- VSCode: Markdown の中を押してから ⌘F。ほかの所では VSCode の検索になる。

**整形した Markdown の目次**

- macOS: 見出しが 2 つ以上のファイルで、読んでいる見出しを細い帯で示す。乗せると一覧が出て、「固定」で開いたままになる。

**ファイルの見出しのメニュー**

- iOS: ファイルが SSH 先にあるので、「開く」はない。

**選んだものの差分**

- CLI: `diff <rev> <rev>`。

**選んだものの操作**

- TUI: 選んだコミットのマージはない。サイドバーで ref に印を付けて行う。

**署名のポップオーバー**

- VSCode・TUI: 詳細の中に出す。ポップオーバーはない。

## Blame・File History

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Blame | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| ファイルをコミットの版に戻す（この版・その前の版。選べば stage も） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| File History | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| リポジトリのタブの隣のタブに、リポジトリのツールバー付きで開く | ✓ | ✓ | ✓ | n/a | n/a | n/a | n/a |
| 行の履歴 | — | — | — | — | — | — | — |

### 違うところ

**リポジトリのタブの隣のタブに、リポジトリのツールバー付きで開く**

- TUI・iOS: メインの表示と入れ替わりに、またはページとして開く。

## 7a. パッチ

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Save as Patch（コミットごとか mbox・カバーレター・-v） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Apply Patch（am / apply・下見・3-way・--index） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| パッチのファイルをウインドウに落とす | ✓ | ✓ | ✓ | ✓ | n/a | n/a | ✓ |
| Export Archive（zip・tar.gz・tar、先頭のフォルダ、1 つのフォルダ） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Save as Bundle（すべて・一部の ref・基点より後） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| bundle のファイルから clone（HEAD がなければブランチを選ぶ） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Fetch from Bundle（名前の下に、前提のコミットを確かめて） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| 止まった `am` と Retry with 3-Way・Skip・Abort・Continue | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |

### 違うところ

**パッチのファイルをウインドウに落とす**

- VSCode: エクスプローラーのメニューから。
- TUI: パスを聞く。
- iOS: iPad だけ。

## 8. マージエディタ

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| 3 つの列（Current・Result・Incoming） | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| マーカーなしで、丸いボタンかドラッグで片側を入れる | ✓ | — | — | n/a | n/a | n/a | — |
| Show Base | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| Magic Merge（ファイルを開いたときの確かな規則も） | ✓ | ✓ | ✓ | n/a | ✓ | △ | ✓ |
| 直せる Result とコンフリクトごとの Undo | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| ファイルを Current / Incoming で解く | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |
| 外のマージツールで開く | — | — | — | n/a | n/a | — | — |
| エディタを別のウインドウに出す | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |
| Continue / Skip / Abort | ✓ | ✓ | ✓ | ✓ | △ | ✓ | ✓ |

### 違うところ

**3 つの列**

- VSCode: VSCode 本体の 3-way のマージエディタ。
- TUI: マーカーの付いたファイルの差分。
- iOS: 帯はない。iPhone では 1 列ずつ。

**マーカーなしで、丸いボタンかドラッグで片側を入れる**

- GTK4・Windows・iOS: 前の形。Current・Incoming・両方の採用を、ボタンかメニューで選ぶ。Result には、コンフリクトのマーカーが出る。

**Show Base**

- TUI・iOS: `merge.conflictStyle` が `diff3` か `zdiff3` のとき。

**Magic Merge**

- CLI: `merge-file`。git の mergetool にもなる。
- TUI: △ 開いただけでファイルを書き換えないよう、開いたときには動かさない。

**直せる Result とコンフリクトごとの Undo**

- TUI: git のエディタ。

**エディタを別のウインドウに出す**

- iOS: iPad だけ。

## 9. AI

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Claude Code と Codex | ✓ | ✓ | — | — | — | — | ✓ |
| Apple Intelligence（端末の中） | ✓ | n/a | — | n/a | n/a | — | ✓ |
| コミットのメッセージを翻訳 | ✓ | ✓ | — | — | — | — | ✓ |
| 1 回で訳す（件名の行末の「訳す」、ショートカット） | ✓ | ✓ | — | — | — | — | ✓ |
| Apple の翻訳（端末の中） | ✓ | n/a | n/a | n/a | n/a | n/a | ✓ |
| 訳をメッセージの箇所に出し、「原文に戻す」で戻す | ✓ | ✓ | — | — | — | — | ✓ |
| コミット・選んだものを解説 | ✓ | ✓ | — | — | — | — | ✓ |
| コミットのメッセージを提案 | ✓ | ✓ | — | — | — | — | ✓ |
| 差分の hunk を解説 | ✓ | ✓ | — | — | — | — | ✓ |
| hunk の見出しの ✨ で解説 | ✓ | ✓ | — | — | — | — | ✓ |
| AI のパネルで続けて聞く | ✓ | ✓ | — | — | — | — | ✓ |
| AI の会話をメインの横に（右の列か浮くカード） | ✓ | — | — | — | — | — | ✓ |
| 新しい会話でリポジトリについて自由に聞く | ✓ | — | — | — | — | — | ✓ |
| AI がリポジトリのファイルを読む（解説する hunk のファイル全体、読むだけのツール） | ✓ | — | — | — | — | — | ✓ |
| AI の問いに選んだコミット・変更・ファイルを添える | ✓ | — | — | — | — | — | ✓ |
| AI の会話をリポジトリごとに残す（アプリを閉じても） | ✓ | — | — | — | — | — | ✓ |
| AI の問答を Claude Code で続ける | ✓ | ✓ | — | — | — | — | n/a |
| AI でコンフリクトを解く | ✓ | ✓ | — | — | — | — | ✓ |
| すべてのファイルを AI で解く | — | — | — | — | — | — | — |
| コンフリクトを解説 | ✓ | ✓ | — | — | — | — | ✓ |
| リポジトリごと・リポジトリのプロンプトの初回の確認 | ✓ | ✓ | — | — | — | — | ✓ |
| 流れてくる結果とキャッシュ | ✓ | ✓ | — | — | — | — | ✓ |

### 違うところ

**Claude Code と Codex**

- iOS: SSH 先で動かす。サインインも SSH 先で済ませておく。macOS の SSH 先では、キーチェーンが SSH から読めないので、`~/.zshenv` で `CLAUDE_CODE_OAUTH_TOKEN` を export する。

**Apple の翻訳**

- iOS: iOS 18 から。

**AI の会話をメインの横に**

- iOS: iPhone ではシート。

**AI の問答を Claude Code で続ける**

- iOS: 続けるための端末がない。

**すべてのファイルを AI で解く**

- macOS: 設計はあるが作っていない。1 つずつ解く。

## 10. Activity

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| Operations（git の命令・出力・進み具合・取り消し） | ✓ | ✓ | ✓ | △ | △ | ✓ | ✓ |
| History（操作ログ・ここまで戻す） | ✓ | ✓ | ✓ | △ | △ | ✓ | ✓ |
| Performance | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ |
| History のキャッシュの書き込み（リポジトリごとの大きさ・回数・量・最後の書き込み） | ✓ | ✓ | ✓ | — | △ | ✓ | ✓ |
| Events | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ |
| JSON で書き出す | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ |
| Daemon のタブ（起動・停止・つながり） | ✓ | ✓ | ✓ | ✓ | △ | ✓ | n/a |

### 違うところ

**Operations**

- VSCode: △ 出力チャンネルのログだけ。

**History**

- VSCode: △ Undo の記録だけ。
- CLI: `undo --list` が記録を出す。

**Performance**

- VSCode: VSCode の出力チャンネル。Events と書き出しも同じ。

**History のキャッシュの書き込み**

- TUI・iOS: 開いているリポジトリの分だけ。

**Daemon のタブ**

- CLI: `daemon status`・`start`・`stop`。

## 11. メニュー

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| 共有の操作の表（`crates/commands`）から作るメニュー | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ |
| メニューバーなしで全部の操作に届く（≡） | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| キーボードの近道 | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ |
| メニューと同じ名前のコンテキストメニュー | ✓ | ✓ | ✓ | ✓ | n/a | n/a | ✓ |
| キーボードの近道のウインドウ | n/a | ✓ | — | n/a | n/a | ✓ | — |

### 違うところ

**共有の操作の表**

- VSCode: VSCode のコマンドパレットとメニュー。
- TUI: 命令の一覧（`:`）が、表の名前を使う。
- iOS: iPad のメニューバー。iOS でできるものだけ。

**キーボードの近道**

- GTK4: サイドバーの表示は F9。Filter Branches・Go to Parent / Child・New Tag にはない。マージエディタの前・次は Alt+↑・Alt+↓。
- VSCode: Alt+Z と、Go to Parent・Go to Child（Ctrl+Alt+↓・↑、macOS では ⌘⌥↓・↑）だけ。ほかは VSCode で割り当てる。
- TUI: 独自の 1 文字のキー。
- iOS: 外付けのキーボードのある iPad で。

**メニューと同じ名前のコンテキストメニュー**

- VSCode: VSCode の項目は決まった文なので、名前が入らない（Checkout main… ではなく Checkout…）。

**キーボードの近道のウインドウ**

- macOS: 代わりに、macOS の「アプリのショートカット」で変える。
- TUI: `?` でその枠のキーを並べる。

## ステータスバー

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| 進行中の操作と Continue / Skip / Abort | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| 失敗とその原因・Details | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| 切れたつながりと Reconnect | ✓ | ✓ | ✓ | n/a | n/a | ✓ | ✓ |
| 終わった操作が何をしたか、数秒 | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |

### 違うところ

**失敗とその原因・Details**

- iOS: 次の一手に、端末で開くはない。

## 確認と Undo

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| リモート・HEAD を動かす・消す操作の前のシート | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| git の操作の Undo（`undo.json`） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| 押せない部品はツールチップで理由を言う | ✓ | ✓ | ✓ | n/a | n/a | n/a | ✓ |

### 違うところ

**リモート・HEAD を動かす・消す操作の前のシート**

- VSCode: メインビューを閉じていれば、ダイアログか選択の一覧。
- TUI: 一番下の行で尋ねる。

**押せない部品はツールチップで理由を言う**

- Windows: Push は薄く描くが押せて、音が鳴る。
- VSCode・TUI: 使えない命令は隠すか、理由を言う。
- iOS: 理由はボタンの下か、押したときに出す。

## 12. GitHub

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| `gh` を通す GitHub | ✓ | ✓ | ✓ | — | — | — | ✓ |
| Pull Requests（CI・draft・レビュー、checkout・開く・URL のコピー） | ✓ | ✓ | ✓ | — | — | — | ✓ |
| プルリクエストの作成（コミット・base の選択・テンプレート・プレビュー・下書き・✨） | ✓ | △ | △ | — | — | — | △ |
| ブランチの状態のポップオーバー（CI・プルリクエスト） | ✓ | ✓ | ✓ | — | — | — | ✓ |
| Open on GitHub | ✓ | ✓ | ✓ | — | — | — | ✓ |
| メッセージの `#123` のリンク | ✓ | ✓ | ✓ | — | — | — | ✓ |
| GitHub のアバター | ✓ | ✓ | ✓ | — | — | — | ✓ |

### 違うところ

**`gh` を通す GitHub**

- iOS: `gh` は SSH 先で動く。サインインも SSH 先で。

**プルリクエストの作成**

- GTK4・Windows・iOS: △ 前の小さなシート。タイトル・本文・打って入れる base・下書きで作るだけ。コミットの一覧・base の選択・テンプレート・プレビュー・✨・下書きの保存はない。

## 13. 言語

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| 英語の UI と日本語の訳 | ✓ | ✓ | ✓ | — | ✓ | ✓ | ✓ |

### 違うところ

**英語の UI と日本語の訳**

- VSCode: 英語だけ。エンジンの文は VSCode の表示言語に従う。

## 14. Worktree

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| worktree と変更の数 | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| worktree の詳細（ブランチ・フォルダ）の吹き出しと、サイドバーでブランチを見せる | ✓ | ✗ | ✗ | △ | n/a | △ | ✗ |
| 書き込む先の worktree（✎）と切り替え | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |
| New Worktree…（ブランチ・コミットから） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Remove Worktree（尋ね、変更があれば `--force`） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| ロックと解除・移動・移したフォルダを探す（repair） | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| worktree の Prune | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| worktree のフォルダを開くと、そのリポジトリでそれを書き込む先にする | ✓ | ✓ | ✓ | ✓ | n/a | ✓ | ✓ |

### 違うところ

**書き込む先の worktree**

- CLI: 動かした場所の worktree で働く。
- TUI・iOS: ほかの worktree は、今のものと入れ替わりに開く。

**worktree の詳細**

- VSCode: △ worktree の名前の後ろにブランチを出す。吹き出しはない。
- TUI: △ Worktrees の節に各 worktree のブランチを出す。吹き出しはない。

**ロックと解除・移動・移したフォルダを探す**

- VSCode: 書き込み先の worktree は動かせない。

## SSH 先・共有の daemon・askpass

| 機能 | macOS | GTK4 | Windows | VSCode | CLI | TUI | iOS |
| --- | :-: | :-: | :-: | :-: | :-: | :-: | :-: |
| SSH 先のリポジトリ（ssh 越しのエンジン） | ✓ | ✓ | ✓ | n/a | ✓ | ✓ | ✓ |
| 共有の daemon を通す | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | n/a |
| 合うものがなければホストにエンジンを送る | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| Windows の SSH 先 | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ | ✓ |
| パスワード・パスフレーズを尋ねる askpass のダイアログ | ✓ | ✓ | ✓ | ✓ | n/a | △ | n/a |
| 署名の確かめ（この機械か、ホストの鍵） | ✓ | ✓ | ✓ | n/a | △ | ✓ | ✓ |

### 違うところ

**SSH 先のリポジトリ**

- VSCode: Remote-SSH で、拡張を SSH 先で動かす。
- iOS: アプリの中の SSH と、アプリの鍵を使う。

**共有の daemon を通す**

- iOS: iOS では daemon を動かせない。

**合うものがなければホストにエンジンを送る**

- VSCode: 動いている機械用に同梱したエンジンを使う。

**パスワード・パスフレーズを尋ねる askpass のダイアログ**

- TUI: △ 一番下の行で、Unix だけ。
- iOS: SSH 先の git は、アプリに尋ねられない。

**署名の確かめ**

- VSCode: 拡張が動いている機械で確かめる。
- CLI: `show` と `refs --verify` で。鍵は選べない。
- iOS: SSH 先の鍵だけ。
