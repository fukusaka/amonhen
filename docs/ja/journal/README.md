# ジャーナル

[English](../../journal/README.md)

なぜ今の形なのかの記録。選んだもの、採用しなかったもの、入れたけれど外したもの、保留にしているもの。今どうなっているかは、ほかの文書に書く。

## 採用した

- [コアは Rust、画面は OS ごとのネイティブ](2026-10-15-native-ui-rust-core.md)（2026-10-15）
- [グラフの魚眼のレーン](2026-10-15-fisheye-lanes.md)（2026-10-15）
- [読み取りは gix、書き込みは git](2026-10-15-gix-reads-git-writes.md)（2026-10-15）
- [共有の daemon は XPC ではなく Unix ドメインソケット](2026-10-16-daemon-unix-socket.md)（2026-10-16）
- [VSCode 拡張は共有の daemon に直接つなぐ](2026-10-17-vscode-front-api.md)（2026-10-17）
- [File History は `git log --follow` を使わない](2026-10-23-file-history-without-follow.md)（2026-10-23）
- [VSCode の確認は、メインビューに重ねるシート](2026-11-11-vscode-confirm-sheet.md)（2026-11-11）
- [変わった分だけ書く History のキャッシュ](2026-11-12-history-cache-append.md)（2026-11-12）
- [History を 1 つの描画のスレッドで描く](2026-11-12-history-render-thread.md)（2026-11-12）
- [Windows のアプリは Rust からの WinUI 3](2026-11-16-windows-winui3.md)（2026-11-16）
- [図と数式は WebKit も JavaScript も使わずに描く](2026-11-23-diagrams-without-webkit.md)（2026-11-23）
- [絵を描く機能はエンジンに入れない](2026-11-25-drawing-helper.md)（2026-11-25）
- [partial clone の中身は、頼まれたときだけ取る](2026-11-27-partial-clone-ask.md)（2026-11-27）
- [ペアリングした iPhone・iPad が起動できるのはエンジンだけ](2026-12-24-pairing-limits.md)（2026-12-24）
- [エンジンは、できることで合わせる](2026-12-31-feature-matched-engines.md)（2026-12-31）
- [リポジトリ自身のプログラムは、許可するまで止める](2026-12-31-hold-repository-programs.md)（2026-12-31）

## 採用しなかった

- [GTK4 のアプリの描画専用のスレッド](2026-11-14-gtk4-render-thread.md)（2026-11-14）

## 入れたけれど外した

- [すべての worktree の変更を Working Copy に並べる](2026-10-18-worktree-changes.md)（2026-10-18）
- [コミットのテンプレートの置換文字列](2026-10-25-template-placeholders.md)（2026-10-25）
- [pull の取り込み方を選ぶメニュー](2026-10-31-pull-menus.md)（2026-10-31）
- [AI の答えを出す別のパネル](2026-12-03-ai-panel.md)（2026-12-03）
- [マージエディタのマーカーと Accept のボタン](2026-12-04-merge-editor-markers.md)（2026-12-04）
- [Mac を経由して SSH 先を開く中継](2026-12-25-ssh-relay-through-mac.md)（2026-12-25）

## 保留

- [git notes の編集と同期](2026-10-28-git-notes.md)（2026-10-28）
- [行の履歴](2026-10-30-line-history.md)（2026-10-30）
- [bisect](2026-11-05-bisect.md)（2026-11-05）
- [ファイルを見る画面を 1 つにまとめる](2026-11-05-one-content-view.md)（2026-11-05）
- [Markdown の PlantUML の図](2026-11-24-plantuml.md)（2026-11-24）

## 書き方

- 1 つの決定を 1 ファイルに書く。名前は、決めた日を付けた `YYYY-MM-DD-<topic>.md`。上の一覧にも足す。
- 何が要ったか、比べた案、選んだものと理由、ほかを選ばなかった理由、どうなったら考え直すかを書く。
- 計測は、測った条件と一緒に書く。PR へリンクするか、コミットを書く。
- 理由の記録がないときは、推測で埋めずに「記録なし」と書く。
- 決定が変わったら、新しい件を書いて互いにリンクする。
