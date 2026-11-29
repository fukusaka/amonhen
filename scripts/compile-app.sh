#!/bin/sh
# アプリの組み立てに要るものをコンパイルする（Rust のコアと macOS のエンジン、Swift のアプリ）。組み立てと署名は
# scripts/package-app.sh。CI では、ほかの OS と CPU のエンジンを作るのと並んで走る。
#   scripts/compile-app.sh [stable|snapshot]
# 出力: dist/bin/AmonHen（アプリの実行ファイル）、dist/bin/Sparkle.zip（自動更新の Sparkle.framework・sign_update・
# ライセンス）、dist/engine/amonhen-darwin-aarch64
set -eu
cd "$(dirname "$0")/.."
mode=${1:-stable}
# コアとエンジンを同じ環境で作る（版の埋め込みと配る macOS の版がそろっていれば、エンジンのビルドは作り直さない）。
AMONHEN_VERSION=$(scripts/version.sh "$mode")
export AMONHEN_VERSION
export MACOSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-14.4}"
scripts/build-core.sh
AMONHEN_ENGINE_PLATFORMS=darwin-aarch64 scripts/build-engine.sh "$AMONHEN_VERSION"
(cd apps/macos && swift build -c release --product AmonHen)
mkdir -p dist/bin
cp apps/macos/.build/release/AmonHen dist/bin/AmonHen
# Sparkle（SwiftPM が取ってきた配布物）。フレームワークの中のシンボリックリンクと実行の印を保つように zip にして
# 渡す（CI の成果物は両方を落とす）。
xcframework=$(find apps/macos/.build/artifacts -type d -name Sparkle.xcframework -not -path '*/extract/*' | head -1)
sparkle=$(dirname "$xcframework")
work=$(mktemp -d)
mkdir "$work/Sparkle"
ditto "$xcframework/macos-arm64_x86_64/Sparkle.framework" "$work/Sparkle/Sparkle.framework"
cp "$sparkle/bin/sign_update" "$sparkle/LICENSE" "$work/Sparkle/"
rm -f dist/bin/Sparkle.zip
ditto -c -k "$work" dist/bin/Sparkle.zip
rm -rf "$work"
