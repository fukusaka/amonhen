# 開発

[English](../development.md)

ビルド・テストと、確認用の起動オプション。設計は [design.md](design.md)、作業の決まりは [AGENTS.md](../../AGENTS.md) を参照。Windows の実機の準備と操作は [windows.md](windows.md)。

## ビルドとテスト

```sh
cargo test --workspace
cargo clippy --workspace --all-targets -- -D warnings
scripts/build-core.sh && (cd apps/macos && swift test)
scripts/build-engine.sh          # dist/engine にエンジン、dist/render に VSCode の絵の手伝い（macOS・Linux。Linux 用のエンジンには zig か、Linux なら musl-tools が要る）
scripts/build-app.sh snapshot   # dist/ に .app と zip を作る（compile-app.sh・Linux のエンジン・package-app.sh）
scripts/check-engine.sh dist/engine/amonhen-darwin-aarch64   # 作ったエンジンと dist/render の絵の手伝いを一度動かす（版、このリポジトリを読めるか、描けるか）
scripts/third-party-notices.sh   # dist/THIRD-PARTY-NOTICES.md（cargo install --locked cargo-about --features cli）
cargo deny check licenses advisories   # 依存が deny.toml で許したライセンスだけか、知られた脆弱性がないか（cargo install --locked cargo-deny）
cargo build -p amonhen-cli && cargo build -p amonhen-render && (cd apps/vscode && npm ci && npm test)   # VSCode 拡張
(cd apps/vscode && npm run test:e2e)   # 実際の VSCode での VSCode 拡張（上の行のあとで）
(cd apps/gtk4 && cargo clippy --all-targets -- -D warnings && cargo run --release -- <repo>)   # GTK4 のアプリ（GTK 4.14 以降と libadwaita が要る。libgtk-4-dev libadwaita-1-dev か brew install gtk4 libadwaita pkgconf）
scripts/package-gtk4.sh          # GTK4 のアプリを dist/amonhen-gtk-<版>-linux-<arch>.tar.gz・.deb・.rpm に（Linux で。dpkg-dev と rpm が要る。dist/engine の Linux のエンジンがあれば入れる）
```

`.github/workflows` のワークフロー（か `.github/actions` の action）を変えたら、[actionlint](https://github.com/rhysd/actionlint) と [zizmor](https://docs.zizmor.sh)（`brew install actionlint zizmor`）で確かめる。

```sh
actionlint && zizmor --persona=pedantic .
```

開発中のビルド（`apps/macos/.build` から起動したアプリ、`target/*/amonhen`）は、エンジンを自分のチェックアウトの中だけで探す。SSH 先へ送るエンジンは `dist/engine`、共有の daemon は `target/release/amonhen`。worktree ではそこで作る。別のビルドかもしれない本体のチェックアウトのものは拾わない。

## 確認用の起動オプション

### macOS

`AmonHen <repo>` に付ける。`--snapshot out.png` は、画面を PNG に書き出して終了する。

| オプション | すること |
| --- | --- |
| `--select-first`・`--select-row N` | History のその行を選ぶ。`--snapshot` なしでも効く |
| `--working-copy` | Working Copy を出す |
| `--find TEXT`・`--search TEXT` | 差分の中を探す、History を検索する |
| `--merge-editor PATH` | そのファイルをマージエディタで開く |
| `--blame PATH`・`--file-history PATH` | そのタブを開く |
| `--app-settings` | Settings のウインドウを撮る。`--app-settings-tab NAME` で英語の名前のタブを、`--settings-page NAME` で Git か SSH Hosts のページを選ぶ |
| `--snapshot-after SECONDS` | その秒数だけ待ってから撮る。SSH 先につながるのを待つときなど |
| `--measure-scroll [--scroll-rows N]` | History を 600 フレーム自動でスクロールし、速さと処理ごとの内訳を出す |
| `--measure-select N` | コミットを N 個選び、詳細が出るまでの段階ごとの時間を出す |
| `--log-scroll` | トラックパッドでのスクロールの減速を記録する |
| `--show-latency` | 入力から表示までの時間を、タイトルの下に出す |

**README の画面**は、本物のウインドウを撮る。`--snapshot` では、ツールバーが空のまま写る。

1. ウインドウの大きさを、デバッグ版の設定のドメインの `NSWindow Frame Repository <パス>` で決める。README は 1200×720: `"1300 500 1200 720 0 0 <画面の幅> <画面の高さ> "`
2. アバターを出さないなら、`defaults write AmonHen showAvatars -bool NO` を書き、撮ったら消す
3. デバッグ版を、リポジトリと `--select-row N` で起動する
4. `screencapture -o -l<ウインドウの ID>` で撮る

### GTK4

`amonhen-gtk <repo> --snapshot out.png` は、見えている行を読んだら、窓を PNG に書き出して終了する。macOS で真っ白になるときは `GSK_RENDERER=cairo`。写すものは、次のフラグで用意する。

**History**

| フラグ | すること |
| --- | --- |
| `--scroll-to N`・`--select-rows N,N,...` | その行へ送る、その行を選ぶ |
| `--select-ref NAME`・`--select-refs NAME,NAME,...` | その ref の History を出す |
| `--find-message TEXT`・`--find-diff TEXT` | 詳細の中、差分の中を探す |
| `--find-markdown TEXT` | すべてのファイルで最初に出した、整形の Markdown の中を探す |
| `--search QUERY [--only-matching]` | History を検索する |
| `--menu-ref NAME`・`--menu-row N` | その ref・行の右クリックのメニューを開く。`--menu-item TITLE` なら項目を選ぶ。サブメニューは ` > ` でつなぐ |
| `--open-menu repository\|primary\|history-display\|repository-name` | そのメニューを開く。`repository-name` では、`AMONHEN_CHOOSE_REPOSITORY=NAME` でその表示名の行を開く |
| `--ci-row N` | CI の状態を読んだら、その行の CI の印を押す |
| `--drop-commit FROM:TO` | そのコミットを、TO の行の上、その行そのもの（`@N`）、一覧の外（`out`）へドラッグする |
| `--diff-file-menu N`・`--signature-popover` | 出しているコミットのファイル・署名を操作する |
| `--edit-commits ID` | 編集モードを開く。`--edit-range N`・`--edit-plan pick,squash,drop,...`・`--edit-move FROM:ABOVE`・`--edit-apply` と使う |

**サイドバー**

| フラグ | すること |
| --- | --- |
| `--sidebar-menu SPEC` | ref・リモート・見出し・worktree・`pr/<番号>` のメニューを開く。`a,b` は複数選択。`--menu-item` も使える |
| `--sidebar-mark SPEC` | その行の印の吹き出しを開く。`signature:TAG` はタグの署名 |
| `--filter-sidebar WORDS` | サイドバーを絞り込む |
| `--conflicts` | Conflicts の行を選ぶ |

**ページとタブ**

| フラグ | すること |
| --- | --- |
| `--working-copy` | `--select-path PATH`・`--layout list\|tree\|flat` と使う。`--toggle-row N` は、その差分の行の印を一度クリックしたことにする |
| `--keys list:space,diff:j,...` | そのキーを 1 つずつ押す: `list:space`・`list:delete`・`diff:space`・`diff:j`・`diff:k`・`diff:alt+j`・`diff:alt+k`・`commit` |
| `--stashes` | `--stash-button apply\|pop\|drop\|branch` と使う |
| `--reflog` | Reflog を出す |
| `--range-diff[=RANGES]` | `--select-pair N`・`--menu-pair N` と使う |
| `--repository-settings PAGE` | そのページを出す |
| `--edit-worktree PATH` | その worktree を書き込む先にする |
| `--tab LOCATION` | 最初の窓に裏のタブを足す。繰り返せる。ほかのフラグは、最初のタブに効く |
| `--blame PATH`・`--file-history PATH` | リポジトリのタブの隣に、そのタブを開く |
| `--connecting` | つなぎ中のページを、1.5 秒後に撮る。遅い `AMONHEN_SSH` と使う |

**窓とシート**

| フラグ | すること |
| --- | --- |
| `--activity operations\|history\|performance\|events\|daemon` | Activity のそのページを開く |
| `--settings general\|git[/PAGE]\|ssh-hosts[/HOST/PAGE]\|accounts\|appearance\|diff-merge\|ai\|performance` | Settings のそのページを開く |
| `--merge-editor PATH` | `--accept ours\|theirs\|both\|base` と使う |
| `--apply-patch PATH,...` | パッチのシートを開く |
| `--repositories` | `--menu-row N`・`--menu-item TITLE` と使う |
| `--quick-open QUERY` | Quick Open を開く |
| `AMONHEN_PICKER_SNAPSHOT=PNG` | パスを選ぶシートを、出て 1.5 秒後に撮って取り消す。`AMONHEN_PICKER_CHOOSE` があれば決める |
| `AMONHEN_SCAN_ADD` | SSH 先の探すフォルダの ＋ を一度押す。`--settings ssh-hosts/HOST/connection` と使う |

**動かす**

| フラグ | すること |
| --- | --- |
| `--perform JSON` | コアの命令を 1 つ、メニューと同じ経路で動かす |
| `--action ID,...` | コマンドの表の操作を、700 ms ずつ空けて順に動かす |
| `--print-file-menu PATH` | Working Copy のファイルのメニューを出力する |
| `--print-menus` | Repository メニューと主メニュー（≡）を 1 項目 1 行で出力し、窓を作らずに終える |
| `--switch-query TEXT [--switch-enter]` | `--action switch-branch` と使う。ブランチの切り替えに打ち込み、選んだ行で切り替える |
| `--busy` | 操作が動いているものとして、Activity を回す |
| `--ai translate,explain,hunk,working-hunk,suggest,use,resolve,explain-conflict` | その AI のボタンを、押せるようになったら押す。`--ai-allow` はリポジトリごとの確認を飛ばす。`gtk.ini` の `assistantPath.<cli>` で、試し用の偽の CLI などの場所を指せる |
| `AMONHEN_SETTINGS_SCRIPT` | 設定のページ（`--settings git/PAGE`・`--repository-settings`・SSH 先のページ）で手順を動かす: `switch:NAME=on\|off`・`git=PATH`・`revert:git` ほか（`reposettings.rs`） |
| `AMONHEN_DAEMON=PATH` | 同梱・置き場所のものではなく、そのエンジンを共有の daemon にする |

**測る**

| フラグ | すること |
| --- | --- |
| `--measure-scroll [--scroll-rows N]` | History を、1 フレームに 40 行（か N 行）ずつ 600 フレームスクロールする。1 フレームのメインスレッドの時間・History の snapshot の時間・落としたフレーム・フレームの始まりから画面に出るまでの時間を出す。描画器は `GSK_RENDERER=cairo\|gl\|vulkan` で選ぶ |
| `--measure-select N` | History の行を N 個順に選び、差分が出るまでの段階ごとの p50・p95 を出す |
| `AMONHEN_HANG_LOG=DIR` | メインループが 0.15 秒答えないたびに、スタックを `DIR/hang-<時刻>.txt` に、1 行を `DIR/hangs.log` に書く（macOS は `sample`、ほかは `gdb`） |

## VSCode 拡張

設計は [vscode.md](vscode.md)。

### 作る

エンジンと絵の手伝いは、リポジトリのルートで作る。テストはそれを使う。手伝いの図と数式のフィーチャーがエンジンに混ざらないよう、別々に作る。

```sh
cargo build -p amonhen-cli
cargo build -p amonhen-render
```

続けて拡張を作る。

```sh
cd apps/vscode
npm install
npm run build      # dist/extension.js を生成
npm run typecheck
npm test
npm run test:e2e   # 実際の VSCode で（VSCode 1.120.0 を .vscode-test/ に落とす）
```

- **エンジンと手伝いを `bin/` に同梱する**には、ルートで `scripts/build-engine.sh` と `scripts/third-party-notices.sh`、`apps/vscode` で `scripts/bundle-engine.sh` を動かす。ライセンスと `dist/THIRD-PARTY-NOTICES.md` も、拡張のフォルダに写す。
- **試す**には、VSCode で F5 を押す。拡張を読み込んだウインドウが開く。
- **git コマンドごとの所要時間**は、Output の「Amon Hen」でログレベルを Trace にすると出る。

### 実際の VSCode でのテスト

`npm run test:e2e`（`e2e/run.mjs`）は、VSCode を落としたあとなら 1 回 10 秒ほど。画面のない Linux では、CI と同じく `xvfb-run -a npm run test:e2e`。

- **用意するもの**: 拡張をビルドし、一時ディレクトリに `.vsix` と同じ形で並べる（`bin/` にルートで作ったエンジン）。そこに `core.autocrlf=true` でリポジトリを clone するので、ファイルは CRLF になる。それを、拡張を読み込んだ VSCode で開く（`@vscode/test-cli`、設定は `.vscode-test.mjs`）。
- **手元で動いている daemon やアプリには触らない**: エンジンの置き場所、共有の daemon のソケットとキャッシュ、`HOME` は、一時ディレクトリの中に向ける。
- **テストの動き方**（`e2e/*.test.ts`、mocha）: 拡張ホストで動く。メインビューの Webview が送るはずのメッセージを渡し（`activate` がパネルを返す）、送り返されるメッセージと、リポジトリの様子を git で確かめる。

確かめることなど:

- 同梱のエンジンでの起動と、共有の daemon を通した History
- CRLF のファイルでの、行単位の stage・行の破棄・Undo・commit。daemon でと、`amonhen.daemon.enabled` を切って
- 別のつながりと CLI との、1 つの daemon の共有
- 拡張が起動するプロセスがすべて `windowsHide` であることと、リポジトリを閉じると git のプロセスが終わること

**別の git で流す**には、`AMONHEN_E2E_GIT` に渡す。リポジトリをその git で作り、VSCode の `git.path` もその git にする。CI の `git-minimum` のジョブは、これでサポートする最低の版を流す。渡さなければ VSCode が自分で選ぶ。Windows では PATH より先に Program Files を探し、ほかでは起動したときの PATH を使う。

### ディレクトリ

`apps/vscode` の下:

| ディレクトリ | 内容 |
| --- | --- |
| `src/daemon/` | エンジン。探して置く、共有の daemon とのつながり、FE 向けの窓口のクライアント、それを通した History・差分・書き込み |
| `src/git/` | git 実行層。プロセス起動、常駐 `cat-file`、出力のパース、`.git` の更新時刻による変化検知 |
| `src/diff/` | 行単位の差分と、選んだ変更だけを当てる処理 |
| `src/state/` | 状態管理層。リポジトリごとのキャッシュと更新 |
| `src/history/`, `src/workingCopy/`, `src/view/` | メインビューの各画面と拡張ホストの間のメッセージ、History のグラフと rebase の組み立て |
| `src/blame/`, `src/fileHistory/`, `src/reflog/`, `src/rangeDiff/`, `src/daemonStatus/` | メインビューのそれぞれのページ（Blame・File History・Reflog・Range Diff・Daemon）と拡張ホストの間のメッセージ |
| `src/settings/` | Repository Settings。ページと行、config のファイルから決まる効いている値、フック |
| `src/sync/` | Fetch・Pull・Push の確認の決まり（prune、取り込み方、送る前の注意） |
| `src/branch/` | Switch Branch の決まり（最近のブランチを上に、リモートのブランチ、打った名前で新しく） |
| `src/bundle/` | Export Archive と bundle の操作の決まり |
| `src/failure/` | 失敗の知らせ。git の出力から原因、全文は Details |
| `src/ui/` | サイドバーのナビ、メインビューのパネルと画面ごとのコントローラー、コマンド |
| `src/webview/` | メインビューの Webview（Working Copy、History、差分の描画） |
| `test/` | `node --test` で動くテスト。git 実行層は一時ディレクトリの実リポジトリで確かめる |
| `e2e/` | 拡張を読み込んだ実際の VSCode で動くテスト（`npm run test:e2e`） |
| `scripts/` | エンジンを `bin/` に写す処理、snapshot のバージョン計算、ssh から Windows のデスクトップで `test:e2e` を走らせる処理 |
