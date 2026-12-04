# リリース

[English](../release.md)

リリースの作り方と、署名・公証・ビルドの由来の証明。

## タグと snapshot

- `v<数字>` のタグ（`v0.2.0` など）を push すると、GitHub Actions がアプリの zip、GTK4 のアプリの tar.gz・.deb・.rpm（Linux x86_64・aarch64）、エンジンだけの tar.gz（macOS arm64・
  Linux x86_64・Linux aarch64）と zip（Windows x86_64・aarch64）を Release に載せる。タグは `Cargo.toml` の
  `workspace.package.version` と一致させ、タグのコミットで CI が通っていて、`CHANGELOG.md` にその版の節があること
  （見出しのすぐ下に短い要約の段落を書く。要約が、CHANGELOG 全体へのリンクと一緒に Release の説明になる）。
  確かめが通ると、署名して載せる前に、環境 `release-approval` の承認を待つ（承認者がワークフローの実行の画面で
  承認する）。`vscode-v*` のタグも同じ。snapshot は待たない。
- タグではコンパイルし直さない: main のコミットが `workspace.package.version` を上げると（その版のタグがまだなければ）、
  main の CI が snapshot の代わりに正式版を署名せずにコンパイルし（`scripts/ci-release-commit.sh`）、タグのワーク
  フローは承認のあとで、それを組み立てて署名・公証する。タグは版を上げたコミットに打つ。ほかのコミットに打つか、
  30 日を過ぎるとコンパイルからやり直す。
- 試験は tree（コミットのファイルの中身）ごとに 1 回。PR の CI は PR を main に merge した結果を試し、その tree に
  印を付ける。main に入った merge のコミットの tree が同じなら（そのあと main が動いていなければ）、または試してある
  1 つ前のコミットとの違いが文書だけなら、main の CI は試験を飛ばして通す（`scripts/ci-tested-tree.sh`）。CodeQL は
  main と週 1 回だけで、PR では流さない。
- main では、macOS のランナーが空いた時点で main がもう先に進んでいたコミットの macOS の試験を飛ばす（CI は通る。
  先のコミットの CI が試す）。数の少ない macOS のランナーを空けるため。タグは main の先頭か、macOS のジョブが
  実際に走ったコミット（か、PR で tree を試したコミット）に打つ。
- 作るのは `.github/workflows/build.yml`: エンジンは OS と CPU ごとにそのマシンで作り、配る前にその場で一度動かして
  確かめる（`scripts/check-engine.sh`）。GTK4 のアプリは Linux の CPU ごとに Ubuntu 24.04 で作り、SSH 先に送る Linux のエンジンを入れる
  （`scripts/package-gtk4.sh`）。アプリは macOS で並べてコンパイルし（`scripts/compile-app.sh`）、最後に
  組み立てて署名する（`scripts/package-app.sh`）。手元では `scripts/build-app.sh` が同じことをまとめて行う。
- VSCode 拡張は `vscode-v*` のタグで、エンジンを同梱した .vsix を載せる（下の「[VSCode 拡張](#vscode-拡張)」を参照）。
- main の CI（`ci.yml`）が通るたびに、そのコミットがまだ main の先頭なら（先に進んでいたら先のコミットの CI に任せる。版を上げたコミットでは、上の正式版をコンパイルする）、そのコミットで `snapshot` という pre-release を作り直す（アプリ・エンジン・拡張。
  バージョンは `<次の patch>-snapshot.<コミット数>+<sha>`。版を上げてからタグを打つまでは `<版>-snapshot.…` で、snapshot は
  そのあとの正式版より必ず古くなる）。Windows のエンジンは macOS のビルドと並んで作り、最後の
  仕事で同梱して載せる。
- 変更は [CHANGELOG.md](../../CHANGELOG.md)（英語。アプリとエンジン、VSCode 拡張の節に分けた 1 つのファイル）に書く。
  タグを打つ前に、その節の `Unreleased` を版と日付の見出しに改め、その下に要約を書いてコミットする。
  出した版の節はタグのときのままにする。後から変わると CI（`scripts/check-changelog.sh`）が落ちる。版を出す前に
  作ったブランチをマージすると、その `Unreleased` の項目は出した版の節に入ってしまう（見出しが版に変わったので）。
  新しい `Unreleased` の節に移す。
- リリースのあとは、Windows の実機で `scripts/check-windows.ps1` を流して確かめる（[windows.md](windows.md#実機でリリースを確かめる)）。

## VSCode 拡張

| チャンネル | 作られるタイミング | バージョン |
| --- | --- | --- |
| stable | `vscode-v*` タグの push（アプリ・エンジンの `v*` とは別） | `x.y.z` |
| snapshot | main の先頭の CI が通るたび（アプリ・エンジンと同じ `snapshot` という pre-release に載せる） | `x.y.(z+1)-snapshot.<前回リリースからの apps/vscode のコミット数>+<sha>` |

snapshot は次の patch（版を上げてからタグを打つまでは、その版）の pre-release 扱いなので、正式版を入れると snapshot より新しいと判定される。

正式版の `.vsix` に同梱するエンジンは、拡張をエンジンとは別に出すので snapshot のモードで作る。
版は snapshot のものになるが、macOS のものは Developer ID で署名し、公証にも出す。
`vscode-release.yml` は、タグのコミットの snapshot に main の CI が作ったものを使い、ないとき（main が先に進んでいた、
7 日を過ぎて成果物が切れた）だけ作り直す。
`.vsix` には、エンジンの OS と CPU ごとの絵の手伝い `amonhen-render`（`dist/render`。エンジンと一緒に作って確かめ、macOS のものは同じく署名して公証に出す）も同梱する。アプリとエンジンの tar.gz・zip には入れない。

正式版を出す手順:

1. [CHANGELOG.md](../../CHANGELOG.md) の「VSCode extension」の節の `Unreleased` を、出すバージョンと日付の見出しに改め、その下に要約を書いてコミットする
2. `(cd apps/vscode && npm version patch --no-git-tag-version)` を、1. と同じコミットに入れる
3. main に push し、CI が通ったら `git tag vscode-v<版> && git push origin vscode-v<版>`（リリースは、タグのコミットで
   CI が通っていることを確かめ、CHANGELOG のその節を説明にする）

## ランディングページ

ランディングページ（<https://fukusaka.github.io/amonhen/>、英語と日本語）は `site/` にある。`scripts/build-site.sh`
がアプリと VSCode 拡張の最新の正式版の版を埋め込み、`.github/workflows/pages.yml` が main の `site/` が変わったときに
GitHub Pages に出す。2 つのリリースのワークフローも最後にこれを動かすので、ダウンロードのリンクは手を加えなくても正式版に
ついていく。手元で見るには `scripts/build-site.sh /tmp/site && python3 -m http.server -d /tmp/site`。

## ライセンス

アプリ（`Contents/Resources`）、エンジンのどの tar.gz・zip、`.vsix` にも、`LICENSE-MIT`・`LICENSE-APACHE`・`NOTICE` と、
中に組み込んだ依存のライセンスの一覧 `THIRD-PARTY-NOTICES.md` を入れる（`about.toml` で cargo about が作る。musl libc
は `about.hbs` に手で足す）。`deny.toml` で許していないライセンスの依存が入ると、CI が落ちる。

## ビルドの由来の証明

Release のファイルには、このリポジトリのどのコミットから、どの CI で作ったかの証明（artifact attestations）が付く
（v0.1.0 より後のもの）。

```sh
gh attestation verify Amon-Hen-0.2.0.zip --repo fukusaka/amonhen
```

## 署名と公証（macOS）

署名と公証の secret は環境 `release` に置き、使えるのは `main` と `v*`・`vscode-v*` のタグだけにしている。正式版は、
それを読むビルドが始まる前に、環境 `release-approval`（secret は置かない。承認者はリポジトリの持ち主）の承認も要る。

環境 `release` の secret に Developer ID Application の証明書と App Store Connect の API キーがあれば、アプリと
macOS のエンジンを Developer ID で署名し、Apple の公証に出す（アプリには結果を綴じ込む）。ブラウザで取っても
そのまま開ける。正式版・snapshot・拡張の正式版に同梱するエンジンのどれも公証に出す。`scripts/notarize.sh` は提出ごとに
結果が Accepted かを確かめ、違えば Apple の記録を出して組み立てを止める（単体のエンジンは結果を綴じ込まないので、
ほかでは気づけない）。

```sh
base64 -i DeveloperID.p12 | gh secret set AMONHEN_CERT_P12 --env release
gh secret set AMONHEN_CERT_PASSWORD --env release
gh secret set AMONHEN_CERT_NAME --env release --body "Developer ID Application: 名前 (チーム ID)"
base64 -i AuthKey_XXXXXXXXXX.p8 | gh secret set AMONHEN_NOTARY_KEY --env release
gh secret set AMONHEN_NOTARY_KEY_ID --env release --body "<Key ID>"
gh secret set AMONHEN_NOTARY_ISSUER --env release --body "<Issuer ID>"
```

Developer ID の証明書は期限（いまは約 1 年）が来る前に作り直し、`AMONHEN_CERT_P12` と `AMONHEN_CERT_PASSWORD` を
入れ替える。`build.yml` を呼ぶワークフローは `secrets: inherit` で secret を渡し（渡さないと、そこでは空になる）、CI は
secret が空なら ad-hoc で作らずに止まる。手元で secret なしに作れば ad-hoc 署名になる。手元では `AMONHEN_SIGN_IDENTITY` に証明書の名前を渡すと、同じ
証明書で署名する。Windows・Linux のエンジンは署名していない（下を参照）。

### 更新の署名の鍵（Sparkle）

アプリは Sparkle で自分を更新し（`docs/design.md` の「自動更新（Sparkle 2）」）、更新にはどれも EdDSA の鍵で署名
する。鍵の組は Sparkle の `generate_keys`（ビルドすると SwiftPM が `apps/macos/.build/artifacts` に置く）で 1 度だけ
作る: 公開鍵を出し、秘密鍵はログインのキーチェーンにアカウント `amonhen` で置く（Sparkle の既定の `ed25519` は、その Mac で Sparkle の署名をするアプリすべてが共有する）。秘密鍵はリポジトリの外の一時ファイルに書き出して（コミット
できないように）環境 `release` の secret に入れ、ファイルは消す。鍵はキーチェーンかほかの控えに残しておき（なくすと、
入っているものを更新できなくなる）、公開鍵を `apps/macos/sparkle-public-key.txt` としてコミットする。

```sh
apps/macos/.build/artifacts/sparkle/Sparkle/bin/generate_keys --account amonhen
dir=$(mktemp -d)
apps/macos/.build/artifacts/sparkle/Sparkle/bin/generate_keys --account amonhen -x "$dir/key"
gh secret set AMONHEN_SPARKLE_KEY --env release < "$dir/key"
rm -rf "$dir"
apps/macos/.build/artifacts/sparkle/Sparkle/bin/generate_keys --account amonhen -p > apps/macos/sparkle-public-key.txt
```

secret がなければ zip に署名せず、その版はフィードに載らない。公開鍵のファイルがなければ、アプリはフィードを持たず、
更新を確かめない。

## Windows のエンジンは署名しない

Windows のエンジンは、いまは署名しない。2026 年 10 月に v0.2.5 と vscode-v0.2.3 を Windows 11 Pro で確かめた:

- ブラウザで取った zip には Windows が Mark of the Web を付ける。エクスプローラーの「すべて展開」は `amonhen.exe` に
  引き継ぎ、`Expand-Archive`（Windows PowerShell 5.1 と PowerShell 7）は引き継がない。`Invoke-WebRequest` と
  `curl` は、そもそも付けない。
- SmartScreen（「Windows によって PC が保護されました」）が出るのは、印の付いた `amonhen.exe` をエクスプローラーから
  （ダブルクリックで）起動したときだけ。端末から起動すれば、印があっても警告なしで動く。
- `amonhen.exe install` はエンジンを `%LOCALAPPDATA%\amonhen` に新しいファイルとして書くので、入れたエンジン（CLI と
  共有の daemon）に印は付かない。
- .vsix に同梱したエンジンにも印は付かず（Remote-SSH でも同じ）、拡張は警告なしで起動する。
- Smart App Control（Windows 11）は、どこから来たかによらず署名のない実行ファイルを止める（同梱のエンジンも）。前は
  まっさらなインストールでしか有効にできなかったが、最近の Windows の更新で入れ直さなくても有効にできる。確かめた機械
  では切れていた。

署名で何が変わるかと比べた:

- Azure Artifact Signing（もとの Trusted Signing、月 $9.99）は、個人は米国とカナダしか受け付けない。
- 個人（IV・OV）の証明書と CI から使えるクラウド署名（SSL.com eSigner など）は年に約 $300 かかり、証明書の期間は
  いまは最長 460 日。
- 署名しても SmartScreen の警告はすぐには消えない（EV でも消えなくなった）。評判は積み上げることになる。変わるのは、
  Smart App Control がエンジンを止めなくなること。

Smart App Control が利用者のところでエンジンを止めたとき、Artifact Signing が米国・カナダ以外の個人を受け付けたとき、
Windows の FE（ダブルクリックで起動するアプリ）を出すときに見直す。
