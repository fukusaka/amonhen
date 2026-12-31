# Windows のアプリは Rust からの WinUI 3

[English](../../journal/2026-11-16-windows-winui3.md)

**採用した**。2026-11-16。

## 何が要ったか

Windows のネイティブのアプリの土台。History の遅れが小さく、自前で作る部品が少なくて済むもの。

## 比べた案

History は、どれも同じ Direct2D・DirectWrite のコードで描ける。GPUI だけは自前の描画を持つ。

- **Rust からの WinUI 3**（windows-reactor）: History は SwapChainPanel に描く
- **C# の WinUI 3**: 候補に挙げたが、比較用には作っていない
- **素の Win32**: いちばん細かく制御できるが、部品はすべて自前になる
- **GPUI 0.2.2**: 比べるために作った

## 計測

linux のリポジトリ（148 万コミット）、x64 の Windows 11、1920×1080・59 Hz。クリックは、OS が受けてから画面に出るまでの p50。

- **Win32**
  - クリック: 30.9 ms。毎フレーム出し続けると 24.1 ms
  - 最初の History: 約 200 ms
- **WinUI 3**
  - クリック: 31.9 ms。毎フレーム出し続けても約 32 ms
  - 最初の History: 約 290 ms
- **GPUI**
  - クリック: 39.0 ms。HWND の swap chain なら 23.4 ms
  - 最初の History: 320〜370 ms

スクロールは Win32 と WinUI 3 で同じだった。どちらも、描き始めてから 1 リフレッシュで画面に出る。

## 決めたこと

Rust からの WinUI 3 にした。クリックは Win32 より半フレームほど遅くなりうる。OS の部品をそのまま使えることと引き換えに、それを受け入れた。

## 採用しなかったもの

- **Win32**: クリックは最大で約 8 ms 速いが、部品を自前で作ることになる。
- **GPUI**: 起動がいちばん遅い。既定では窓がいつも OS に合成され、1 フレームほど遅れる。HWND の swap chain ならクリックは速いが、スクロール中に約 2 フレームたまる。
- **C# の WinUI 3**: 理由の記録なし。

## 分かっていないこと

WinUI 3 の窓が前にあると、プログラムから送ったクリックは約 9.6 ms 遅れて届く。アプリの中で試した方法では避けられなかった。実際のマウスでも遅れるかは測っていない。

## どうなったら考え直すか

条件の記録なし。土台を替えられるように、描画と History の処理は窓から独立させてある。

## 出典

- [#396](https://github.com/fukusaka/amonhen/pull/396)
- [2026-12-31 の design.md](https://github.com/fukusaka/amonhen/blob/ba7dd70c86f98840d6228edc52cbe2388238e9e2/docs/ja/design.md#実装順序) の「実装順序」の 19
- 計測は `apps/windows/measure.ps1` と `measure-input.ps1`
