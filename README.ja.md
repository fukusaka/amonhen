<h1><img src="docs/images/banner.png" alt="Amon Hen"></h1>

[![CI](https://github.com/fukusaka/amonhen/actions/workflows/ci.yml/badge.svg)](https://github.com/fukusaka/amonhen/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/fukusaka/amonhen?filter=!vscode-*)](https://github.com/fukusaka/amonhen/releases/latest)
[![License](https://img.shields.io/badge/license-MIT%20OR%20Apache--2.0-blue)](#ライセンス)

[Web サイト](https://fukusaka.github.io/amonhen/ja/) · [English](README.md)

軽快に応える Git の GUI。欲しいものを自分の手で。

![Amon Hen で開いたこのリポジトリ。History と、v0.2.17 のリリースのコミットの詳細・差分](docs/images/history.png)

## できること

- **History** — ブランチのグラフ付きで、コミットの履歴を見ます。探します。メッセージの書き換え、squash、並べ替え、
  cherry-pick、revert もできます。パッチに書き出したり、メールや diff のパッチを当てたりもできます。コミットのファイルを zip や tar.gz に書き出したり、git が clone できる bundle にコミットを保存したりもできます。
- **行ごとのコミット** — 変更の中から、コミットに入れる行だけを選びます。いらない変更は捨てられます。
- **Undo** — 履歴の書き換えや stash の削除も含め、たいていの操作は元に戻せます。
- **マージエディタ** — 両側と結果を見比べながら、コンフリクトを解消します。
- **コマンドと VSCode** — 同じことを、`amonhen` コマンドと VSCode 拡張からもできます。
- **SSH 越し** — 別のマシンにあるリポジトリも、手元と同じように使えます。

> [!WARNING]
> 開発の途中です。機能・ファイルの形式・コマンドは、予告なく変わることがあります。保証はありません。大事な
> リポジトリは、バックアップを取っておいてください。

## インストール

Mac（macOS 14.4 以降、Apple シリコン）の場合:

1. 最新の [`Amon-Hen-<版>.zip`](https://github.com/fukusaka/amonhen/releases/latest) を取ってきます。
2. 展開して、`Amon Hen.app` を `/Applications` に移します。
3. 開きます。

Linux（x86_64・arm64。Ubuntu 24.04・Debian 13・Fedora 40 以降）では、作り始めの GTK4 のアプリを使えます:

1. [Releases](https://github.com/fukusaka/amonhen/releases/latest) から最新の `amonhen-gtk-<版>-linux-<CPU>.deb`
   （Ubuntu・Debian）か `.rpm`（Fedora など）を取ってきます。
2. `sudo apt install ./<ファイル>.deb` か `sudo dnf install ./<ファイル>.rpm` で入れます。GTK・libadwaita・git も
   一緒に入ります。
3. アプリの一覧から Amon Hen を開くか、`amonhen-gtk` を実行します。

パッケージの確かめ方、root なしで入れる Linux の tar.gz、コマンド、Windows（コマンド）、VSCode 拡張、開発中の版、
インストールのスクリプトについては、[インストール](docs/ja/install.md)を見てください。

## 文書

- [インストール](docs/ja/install.md)
- [使い方](docs/ja/usage.md): アプリ、SSH 越しのリポジトリ、コマンド
- [VSCode 拡張](apps/vscode/README.ja.md)
- [FE ごとの機能](docs/ja/frontends.md): macOS のアプリ・GTK4 のアプリ・VSCode 拡張・CLI のそれぞれにあるもの
- [アイコン](docs/ja/icons.md): どの FE も同じに描くアイコンと、それをどう決めたか
- [設計](docs/ja/design.md)と、[VSCode 拡張](docs/ja/vscode.md)・[エンジンのやりとりの決まり](docs/ja/front.md)の作り
- [計測の記録](docs/ja/measurements.md): 何を測り、何を決めたか
- [開発](docs/ja/development.md)、[Windows の実機](docs/ja/windows.md)と[リリースの出し方](docs/ja/release.md)
- [変更履歴](CHANGELOG.md)（英語）

## ライセンス

[MIT](LICENSE-MIT) か [Apache License 2.0](LICENSE-APACHE) の、好きなほうで使えます。
