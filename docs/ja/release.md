# リリース

[English](../release.md)

リリースの作り方と、署名・公証・ビルドの由来の証明。

## タグと snapshot

| 出すもの | いつ | どこに |
| --- | --- | --- |
| アプリとエンジン | `v0.2.0` のような `v<数字>` のタグを push したとき | その Release |
| VSCode 拡張 | `vscode-v*` のタグを push したとき（[下](#vscode-拡張)） | その Release |
| 3 つの snapshot | main の先頭の CI（`ci.yml`）が通るたび | `snapshot` という pre-release。毎回作り直す |

**アプリとエンジンの Release に載せるファイル:**

- アプリの zip と、自動更新のためのその署名（`.zip.sparkle`）
- GTK4 のアプリの tar.gz・.deb・.rpm（Linux x86_64・aarch64）
- エンジンだけの tar.gz（macOS arm64・Linux x86_64・Linux aarch64）と zip（Windows x86_64・aarch64）

### タグを打つ前に

- タグが、`Cargo.toml` の `workspace.package.version` と一致している。
- タグのコミットで、CI が通っている。
- `CHANGELOG.md` にその版の節があり、見出しのすぐ下に短い要約の段落がある。要約は、CHANGELOG 全体へのリンクと一緒に、Release の説明になる。

確かめが通ると、署名して載せる前に、環境 `release-approval` の承認を待つ。承認者が、ワークフローの実行の画面で承認する。`vscode-v*` のタグも同じで、snapshot は待たない。

**タグは、版を上げたコミットに打つ。** ほかのコミットでは、次の理由で時間がかかる。

- **タグではコンパイルし直さない。** main のコミットが版を上げ、その版のタグがまだなければ、main の CI が snapshot の代わりに、正式版を署名せずにコンパイルする（`scripts/ci-release-commit.sh`）。タグのワークフローは、承認のあとで、それを組み立てて署名・公証する。
- **ほかのコミットに打つか**、30 日を過ぎると、コンパイルからやり直す。

**macOS の試験が走ったかを確かめる。** これは自動では確かめない。main が先に進んで macOS の試験を飛ばしたときも、CI は通る（下を参照）。main の先端か、macOS のジョブが走ったか PR で同じ tree を試したコミットに、タグを打つ。

### CI が飛ばすもの

- **試験は tree ごとに 1 回。** tree は、コミットのファイルの中身のこと。PR の CI は、PR を main に merge した結果を試し、その tree に印を付ける。main の CI は、tree がそれと同じか、試した親との違いが文書だけなら、試験を飛ばして通す（`scripts/ci-tested-tree.sh`）。
- **CodeQL** は、main と週 1 回だけ。PR では流さない。
- **main がもう先に進んでいたコミットの macOS の試験**は、macOS のランナーが空いた時点で飛ばす。数の少ないランナーを空けるため。CI は通り、先のコミットの CI が試す。

### 作り方

作るのは `.github/workflows/build.yml`。手元では、`scripts/build-app.sh` が同じことをまとめて行う。

- **エンジン**: OS と CPU ごとにそのマシンで作り、配る前にその場で一度動かして確かめる（`scripts/check-engine.sh`）。
- **GTK4 のアプリ**: Linux の CPU ごとに Ubuntu 24.04 で作り、SSH 先に送る Linux のエンジンを入れる（`scripts/package-gtk4.sh`）。
- **macOS のアプリ**: 並べてコンパイルし（`scripts/compile-app.sh`）、最後に組み立てて署名する（`scripts/package-app.sh`）。

### snapshot

- **版**は `<次の patch>-snapshot.<コミット数>+<sha>`。版を上げてからタグを打つまでは `<版>-snapshot.…`。snapshot は、そのあとの正式版より必ず古くなる。
- **作るのは main の先頭だけ。** main が先に進んでいたら、先のコミットの CI に任せる。版を上げたコミットでは、代わりに正式版をコンパイルする。
- **Windows のエンジン**は macOS のビルドと並んで作り、最後の仕事で同梱して載せる。

### CHANGELOG

[CHANGELOG.md](../../CHANGELOG.md)（英語）は 1 つのファイルで、アプリとエンジン、VSCode 拡張の節に分ける。

- **タグを打つ前に**、その節の `Unreleased` を版と日付の見出しに改め、その下に要約を書いてコミットする。
- **出した版の節は、タグのときのままにする。** 後から変わると、CI が落ちる（`scripts/check-changelog.sh`）。
- **版を出す前に作ったブランチ**をマージすると、その `Unreleased` の項目は、出した版の節に入ってしまう。見出しが版に変わったため。新しい `Unreleased` の節に移す。

### リリースのあと

Windows の実機で `scripts/check-windows.ps1` を流して確かめる（[windows.md](windows.md#実機でリリースを確かめる)）。

## VSCode 拡張

| チャンネル | 作られるタイミング | バージョン |
| --- | --- | --- |
| stable | `vscode-v*` タグの push（アプリ・エンジンの `v*` とは別） | `x.y.z` |
| snapshot | main の先頭の CI が通るたび（アプリ・エンジンと同じ `snapshot` という pre-release に載せる） | `x.y.(z+1)-snapshot.<前回リリースからの apps/vscode のコミット数>+<sha>` |

snapshot は、次の patch（版を上げてからタグを打つまでは、その版）の pre-release 扱い。そのため、正式版のほうが新しいと判定される。

**正式版の `.vsix` に同梱するもの:**

- **エンジン**。拡張をエンジンとは別に出すので、snapshot のモードで作り、版も snapshot のものになる。macOS のものは、Developer ID で署名し、公証にも出す。
  - `vscode-release.yml` は、タグのコミットの snapshot に main の CI が作ったものを使う。作り直すのは、main が先に進んでいたか、7 日を過ぎて成果物が切れたときだけ。
- **絵の手伝い** `amonhen-render`（`dist/render`）。エンジンの OS と CPU ごとに、エンジンと一緒に作って確かめ、署名して公証に出す。アプリと、エンジンの tar.gz・zip には入れない。

**正式版を出す手順:**

1. [CHANGELOG.md](../../CHANGELOG.md) の「VSCode extension」の節の `Unreleased` を、版と日付の見出しに改め、その下に要約を書く
2. `(cd apps/vscode && npm version patch --no-git-tag-version)` を動かし、1. と同じコミットに入れる
3. main に push し、CI が通ったら `git tag vscode-v<版> && git push origin vscode-v<版>`。リリースは、タグのコミットで CI が通っていることを確かめ、CHANGELOG のその節を説明にする

## ランディングページ

ランディングページ（<https://fukusaka.github.io/amonhen/>、英語と日本語）は `site/` にある。

- **出す**: main の `site/`・`docs/images/`・`scripts/build-site.sh` が変わったときと、snapshot・リリースのたびに、`.github/workflows/pages.yml` が GitHub Pages に出す。自動更新のフィード（`appcast.xml`・`appcast-snapshot.xml`）も一緒に出す。
- **ダウンロードのリンク**: `scripts/build-site.sh` が、アプリと VSCode 拡張の最新の正式版の版を埋め込む。2 つのリリースのワークフローも最後にページを出し直すので、リンクは正式版についていく。
- **手元で見る**: `scripts/build-site.sh /tmp/site && python3 -m http.server -d /tmp/site`

## ライセンス

アプリ（`Contents/Resources`）、エンジンのどの tar.gz・zip、`.vsix` にも、次のものを入れる。

- `LICENSE-MIT`・`LICENSE-APACHE`・`NOTICE`
- `THIRD-PARTY-NOTICES.md`: 中に組み込んだ依存のライセンスの一覧。`about.toml` で cargo about が作り、musl libc は `about.hbs` に手で足す。

`deny.toml` で許していないライセンスの依存が入ると、CI が落ちる。

## ビルドの由来の証明

Release のファイルには、このリポジトリのどのコミットから、どの CI で作ったかの証明（artifact attestations）が付く。v0.1.0 より後のもの。

```sh
gh attestation verify Amon-Hen-0.2.0.zip --repo fukusaka/amonhen
```

## 署名と公証（macOS）

アプリと macOS のエンジンは、Developer ID で署名し、Apple の公証に出す。アプリには結果を綴じ込むので、ブラウザで取ってもそのまま開ける。正式版・snapshot・拡張の正式版に同梱するエンジンの、どれも同じ。

- **secret** は環境 `release` に置く。Developer ID Application の証明書と、App Store Connect の API キー。使えるのは `main` と `v*`・`vscode-v*` のタグだけ。
- **正式版**は、それを読むビルドが始まる前に、環境 `release-approval` の承認も要る。secret は置かず、承認者はリポジトリの持ち主。
- **`scripts/notarize.sh`** は、提出ごとに結果が Accepted かを確かめる。違えば Apple の記録を出して、組み立てを止める。単体のエンジンは結果を綴じ込まないので、ほかでは気づけない。
- **`build.yml` を呼ぶワークフロー**は、`secrets: inherit` で secret を渡す。渡さないと、そこでは空になる。CI は、空なら ad-hoc で作らずに止まる。
- **手元**で secret なしに作れば、ad-hoc 署名になる。`AMONHEN_SIGN_IDENTITY` に証明書の名前を渡すと、その証明書で署名する。
- **Windows・Linux のエンジン**は、署名していない（[下](#windows-のエンジンは署名しない)）。

secret の入れ方:

```sh
base64 -i DeveloperID.p12 | gh secret set AMONHEN_CERT_P12 --env release
gh secret set AMONHEN_CERT_PASSWORD --env release
gh secret set AMONHEN_CERT_NAME --env release --body "Developer ID Application: 名前 (チーム ID)"
base64 -i AuthKey_XXXXXXXXXX.p8 | gh secret set AMONHEN_NOTARY_KEY --env release
gh secret set AMONHEN_NOTARY_KEY_ID --env release --body "<Key ID>"
gh secret set AMONHEN_NOTARY_ISSUER --env release --body "<Issuer ID>"
```

Developer ID の証明書は、期限（いまは約 1 年）が来る前に作り直し、`AMONHEN_CERT_P12` と `AMONHEN_CERT_PASSWORD` を入れ替える。

### 更新の署名の鍵（Sparkle）

アプリは Sparkle で自分を更新し（`docs/design.md` の「自動更新（Sparkle 2）」）、更新にはどれも EdDSA の鍵で署名する。鍵の組は、1 度だけ作る。

1. Sparkle の `generate_keys` を動かす。ビルドすると、SwiftPM が `apps/macos/.build/artifacts` に置く。公開鍵を出し、秘密鍵はログインのキーチェーンに置く
2. 秘密鍵を書き出して、環境 `release` の secret に入れ、ファイルは消す。コミットできないように、リポジトリの外の一時ファイルにする
3. 公開鍵を、`apps/macos/sparkle-public-key.txt` としてコミットする

```sh
apps/macos/.build/artifacts/sparkle/Sparkle/bin/generate_keys --account amonhen
dir=$(mktemp -d)
apps/macos/.build/artifacts/sparkle/Sparkle/bin/generate_keys --account amonhen -x "$dir/key"
gh secret set AMONHEN_SPARKLE_KEY --env release < "$dir/key"
rm -rf "$dir"
apps/macos/.build/artifacts/sparkle/Sparkle/bin/generate_keys --account amonhen -p > apps/macos/sparkle-public-key.txt
```

- **秘密鍵は残しておく**。キーチェーンか、ほかの控えに。なくすと、入っているものを更新できなくなる。
- **アカウントは `amonhen`**。Sparkle の既定の `ed25519` は、その Mac で Sparkle の署名をするアプリすべてが共有する。
- **secret がなければ**、zip に署名せず、その版はフィードに載らない。
- **公開鍵のファイルがなければ**、アプリはフィードを持たず、更新を確かめない。

## Windows のエンジンは署名しない

Windows のエンジンは、いまは署名しない。

**署名しないとどうなるか**。2026 年 10 月に、v0.2.5 と vscode-v0.2.3 を Windows 11 Pro で確かめた。

- **Mark of the Web** は、ブラウザで取った zip に付く。エクスプローラーの「すべて展開」は `amonhen.exe` に引き継ぎ、`Expand-Archive`（Windows PowerShell 5.1 と PowerShell 7）は引き継がない。`Invoke-WebRequest` と `curl` は、そもそも付けない。
- **SmartScreen**（「Windows によって PC が保護されました」）が出るのは、印の付いた `amonhen.exe` を、エクスプローラーでダブルクリックしたときだけ。端末から起動すれば、印があっても警告なしで動く。
- **入れたエンジン**（CLI と共有の daemon）に、印は付かない。`amonhen.exe install` は、`%LOCALAPPDATA%\amonhen` に新しいファイルとして書く。
- **.vsix に同梱したエンジン**にも、印は付かない。Remote-SSH でも同じ。拡張は警告なしで起動する。
- **Smart App Control**（Windows 11）は、どこから来たかによらず、署名のない実行ファイルを止める。同梱のエンジンも。前はまっさらなインストールが要ったが、最近の更新で、入れ直さなくても有効にできる。確かめた機械では切れていた。

**署名にかかるものと、変わること:**

- **Azure Artifact Signing**（もとの Trusted Signing、月 $9.99）は、個人は米国とカナダしか受け付けない。
- **個人（IV・OV）の証明書**と、SSL.com eSigner のような CI から使えるクラウド署名は、年に約 $300。証明書の期間は、いまは最長 460 日。
- **SmartScreen の警告**は、すぐには消えない。EV でも消えなくなった。評判は積み上げることになる。
- **変わるのは**、Smart App Control がエンジンを止めなくなること。

**見直すのは**、Smart App Control が利用者のところでエンジンを止めたとき、Artifact Signing が米国・カナダ以外の個人を受け付けたとき、Windows の FE（ダブルクリックで起動するアプリ）を出すとき。
