# amonhen

Amon Hen（リポジトリは fukusaka/amonhen。もとの名前は amonhen-standalone）。ネイティブのアプリ（スタンドアロン版）と VSCode 拡張（`apps/vscode`）、両方が使うエンジン（Rust）をここで作る。アプリは徹底的な低遅延を最優先にしたネイティブの Git クライアント。コアは Rust で書いて各 OS で使い回し、最初の FE（フロントエンド）は macOS（AppKit ＋ Metal）で作る。自分用で、GitHub Releases で配布する。

設計の詳細は `docs/design.md` を参照すること。VSCode 拡張は `apps/vscode`（設計は `docs/vscode.md`）。

## 前提

- コア: Rust（edition 2024）の workspace。crate は `crates/` 以下、名前は `amonhen-<dir>`
- アプリ名は `Amon Hen`、バンドル ID は `io.github.fukusaka.amonhen`（snapshot 版は `.snapshot` を付ける）
- コアに OS 固有のコードを入れない。OS の機能は `amonhen-platform` のトレイトで FE から注入する
- git の読み取りは gix、書き込みは `GitBackend` の実装（デスクトップは `git` を spawn）
- 子プロセスは `amonhen_model::process::command` で起動する（Windows で窓を出さない。`clippy.toml` が `Command::new` を止める）
- FE に渡すデータはゼロコピーを原則とし、形式の変換は `amonhen-projection` に閉じ込める
- 速度に関わる変更は計測してから入れる（Rust は criterion、Swift は os_signpost）

## 構成

- `crates/layout`: FE 間で共通の `#[repr(C)]` レコード
- `crates/model`: 内部モデル、`GitBackend` トレイト
- `crates/core`: 状態・スナップショット・Intent の処理
- `crates/projection`: FE ごとの形への変換、`FrontendProfile`
- `crates/platform`: `Platform` トレイト
- `crates/backend-gix`: gix による `GitBackend`
- `crates/watch`: リポジトリの変化の検知（notify、デスクトップ向け）
- `crates/icons`: どの FE も同じ形で描くアイコン。`svg/` の SVG をビルドのときに線のパスに直す（決まりと経緯は `docs/icons.md`）
- `crates/syntax`: tree-sitter による構文の色付け。文法が C なので、コアの `syntax` フィーチャーで切り離せる
- `crates/pele`: pele（Obsidian の Mermaid の描き手）の移植。Markdown の図を描く。コアの `diagrams` フィーチャーで、アプリ（FFI・GTK4）と `crates/render` だけが入れる
- `crates/dot`: Graphviz の DOT の図を描く（自前の実装。Graphviz のコードは使わない。dot 以外の配置は `src/engines/`、公開の論文の手法）。pele の SVG・文字の部品を使い、色は pele と同じ CSS の変数。コアの `diagrams` フィーチャーで入る。集めた DOT を描いて確かめるのは `cargo run --release -p amonhen-dot --example corpus -- <dir>`
- `crates/math`: Markdown の数式（TeX）を描く。読み取りと組版は RaTeX（`ratex-parser`・`ratex-layout`、版は固定）、SVG は自前で書く（字形は KaTeX のフォントの輪郭、色は CSS の変数 `--math-fg`）。コアの `math` フィーチャーで、アプリ（FFI・GTK4）と `crates/render` だけが入れる。測るのは `cargo run --release -p amonhen-math --example corpus -- stress`
- `crates/render`: `amonhen-render`（VSCode 拡張の絵の手伝い）。Markdown の図・数式、Android の VectorDrawable の絵、SVG のモバイル向けの確認を作る別の実行ファイル。拡張がエンジンの隣に同梱し、ファイルごとに起動して JSON の行でやりとりする（取り決めは `docs/front.md`）。絵の機能はエンジン（`crates/cli`）には入れない
- `crates/remote`: daemon との通信（フレーム・要求の形）、手元の `RemoteBackend` と daemon の `Server`。SSH 先でのコマンドの実行は `ssh::Transport`（既定は `ssh` を起動する `OpenSsh`）
- `crates/ssh`: プロセスの中の SSH（russh、暗号は ring）。`ssh` を起動できない FE（iOS）が `ssh::Transport` として使う。SSH 先の鍵は known_hosts の形のファイルで確かめる
- `crates/front`: FE 向けの窓口（命令と答えは JSON、大きなデータはレコード。取り決めは `docs/front.md`）。共有の daemon が出し、VSCode 拡張と CLI が使う。同じ処理を同じプロセスでも使える（`InProcess`）
- `crates/daemon`: daemon（ライブラリ）。エンジンは CLI と 1 つの実行ファイル `amonhen` で、`--stdio <repo>` は SSH 先でリポジトリの git の操作を行い、`--serve` は手元に常駐する共有の daemon（Unix ドメインソケット。アプリ・CLI の `daemon:/path`・`daemon:ssh://host/path` がつなぐ。SSH 先は daemon が `--stdio` でつないで共有する）。配るエンジンは `scripts/build-engine.sh` で作る（darwin-aarch64、musl の linux-x86_64・linux-aarch64、windows-x86_64・windows-aarch64。CI は `.github/workflows/build.yml` で OS と CPU ごとにそのマシンで作り、`scripts/check-engine.sh` で動かして確かめる）。置き場所は `~/.local/share/amonhen`（`amonhen install`・`amonhen engine`、`crates/cli/src/install.rs`）
- `crates/cli`: `amonhen`（CLI）。コアでできることはすべて CLI から使える（VSCode 拡張・ほかの FE の試金石）。アプリで開く・グラフ付きの log・status・diff・show・stage・discard・commit・refs・watch・run（コアの命令の JSON）・undo・merge-file・merge-check。どれも `--json` あり。コアへは `amonhen-front` の窓口だけを通る（手元は同じプロセス、`daemon:`・`ssh://` は共有の daemon のコア）、History はアプリと同じ永続キャッシュを使う。`.app` では `Contents/Helpers/amonhen`（`MacOS` には置けない。大文字小文字を区別しないので `AmonHen` を上書きする）
- `crates/ffi-c`: C ABI。`build.rs` が `include/amonhen.h` を生成する（コミットする）
- `apps/vscode`: VSCode 拡張（TypeScript。もとは vscode-amonhen のリポジトリ。履歴ごと取り込んだ）。エンジンを同梱し、共有の daemon の FE 向けの窓口を使う。決まりは下の「VSCode 拡張」。正式版のタグは `vscode-v*`（アプリ・エンジンは `v*`）
- `apps/gtk4`: GTK4 のアプリ（gtk4-rs、`amonhen-gtk`）。Linux・BSD が本命（Windows・macOS でも動くが、配るのはそれぞれのネイティブの FE）。コアを FFI なしで直接使う。GTK が要るので、ルートとは別の Cargo の workspace（`Cargo.lock` も別）
- `apps/windows`: Windows の FE（Rust から windows-reactor で WinUI 3、History は Direct2D・DirectWrite で SwapChainPanel に描く）。今は骨格を決めた試作で、`--host win32` と比べるための GPUI 版（`apps/windows/gpui`）、計測のスクリプト（`measure.ps1`・`measure-input.ps1`）がある。ルートとは別の Cargo の workspace
- `apps/macos`: SwiftPM のパッケージ。`AmonhenKit`（コアの Swift ラッパー）と `AmonHen`（AppKit のアプリ）

## 確認

- `cargo test --workspace`
- `cargo clippy --workspace --all-targets -- -D warnings`
- `scripts/build-core.sh && (cd apps/macos && swift test)`
- 見た目: `apps/macos/.build/debug/AmonHen <repo> --snapshot out.png`、速さ: `--measure-scroll`
- VSCode 拡張: `cargo build -p amonhen-cli && cargo build -p amonhen-render && (cd apps/vscode && npm ci && npm run typecheck && npm test)`
- VSCode 拡張を実際の VSCode で: `(cd apps/vscode && npm run test:e2e)`（Linux で画面がなければ `xvfb-run -a`、Windows の実機に ssh からなら `scripts\e2e-windows.ps1`、画面で見るなら `-Desktop`）
- GTK4 のアプリ: `(cd apps/gtk4 && cargo fmt --check && cargo clippy --all-targets -- -D warnings)`、見た目: `cargo run --release -- <repo> --snapshot out.png`、速さ: `--measure-scroll`
- Windows のアプリ（Windows で）: `(cd apps/windows && cargo fmt --check && cargo clippy --all-targets -- -D warnings && cargo test)`

## VSCode 拡張（`apps/vscode`）

- TypeScript。`package.json` の `name` は `amonhen`、表示名は `Amon Hen`。コマンド ID・設定キー・View ID の接頭辞は `amonhen.`、独自 URI スキームは `amonhen:`
- `extensionKind: ["workspace"]`。Remote-SSH では拡張ホストが SSH 先で動き、エンジンと git もそこで動く
- 既定では、同梱したエンジンの共有の daemon で History・差分・操作を行う（`src/daemon/`。取り決めは `docs/front.md`）。エンジンを使わないとき（`amonhen.daemon.enabled` を切る、合うエンジンがない）は、拡張の git 実行層（`git` を spawn、常駐 `cat-file`）で動く。状態変化の検知は組み込みの `vscode.git` 拡張 API を使う
- ナビはサイドバーの TreeView、中身（Working Copy・History と差分）はエディタ領域の 1 つの Webview（メインビュー）。コンフリクトの解決は標準の 3-way マージエディタ
- 履歴を書き換える操作は、前に `HEAD` と関係する ref を記録して Undo できるようにする（記録はコアと同じ `<git dir>/amonhen/undo.json`）
- git 実行層では、読み取りに `--no-optional-locks`、status は `--porcelain=v2 -z`、log は `%x00` 区切りで分けて取り、Webview には最小限だけ送る（Remote-SSH では postMessage が SSH を通る）
- 作り方・試し方は `docs/development.md`、リリースは `docs/release.md` の「VSCode extension」

## 進捗

`docs/design.md` の「Implementation order」を参照（VSCode 拡張は `docs/vscode.md` も）。完了したステップはそこのチェックボックスを更新すること。各ステップは 1 行に保ち、作ったものの詳細（「Done: …」の列挙）を書き足さない。未完のステップには、残りの作業だけを短く書く。

経緯を残す価値のある決定（選んだもの・採用しなかったもの・入れたけれど外したもの・保留）は、`docs/journal/` に 1 件 1 ファイル（`YYYY-MM-DD-<topic>.md`、日本語版は `docs/ja/journal/`）で書く。作業のたびに書くものではない。形は `docs/journal/README.md`。決定が変わったら、前の件を書き直さずに新しい件を書いてリンクする。

## 文書

文書は英語が正（`README.md`・`docs/*.md`）で、日本語版を `README.ja.md`・`docs/ja/` に置く（`apps/vscode` は README だけで、`README.ja.md` を並べる）。文書を変えるときは、日本語版も同じように直す（チェックボックスも両方）。

FE の機能を足す・外す・変えるときは、`docs/frontends.md` の表と注も同じ変更で直し、`scripts/frontend-gaps.py` を動かす（冒頭の「足りないもの」を表から書き直し、日英の印と △ の注の抜けを調べる）。

文書は拾い読みできる形に保つ。1 つの段落・箇条・表のセルに詰め込まず（目安は英語 400 字・日本語 250 字）、長くなったら小見出しや箇条に分ける。設計の文書には今の形と理由を書き、そこに至る経緯はジャーナルに書く。

利用者から見える変更を加えたら、ルートの `CHANGELOG.md`（英語だけ）の該当する節（App and engine か VSCode extension）の `Unreleased` に追記する（コミット単位ではなく、リリース単位でまとめる）。版を出すときは `Unreleased` を `### [x.y.z] - YYYY-MM-DD` に改め、そのすぐ下に版をひとことで表す短い要約の段落を書く。要約は GitHub の Release の説明になり（`scripts/changelog-notes.sh`）、なければリリースが止まる。
