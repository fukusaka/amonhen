#!/bin/sh
# iOS の試作を実機向けにビルドし、build-dev/AmonHen.app を作る（Xcode のプロジェクトは使わない。build-sim.sh の実機版）。
# 署名には、Xcode が作った最新の開発用のプロビジョニングプロファイル（端末を登録したもの）と「Apple Development」の
# 証明書を使う。入れるのは `xcrun devicectl device install app --device <端末> build-dev/AmonHen.app`。
#
# AmonhenKit はモジュールとして先にビルドし、History の描画（Metal）は macOS のアプリと同じソースを使う。
# SSH 先に送るエンジンを `ENGINES` に並べる（`amonhen-<os>-<arch>`。このビルドのもの）。
set -eu
cd "$(dirname "$0")"
root=../..
target=aarch64-apple-ios
export IPHONEOS_DEPLOYMENT_TARGET=17.0
(cd "$root" && cargo build --release -p amonhen-ffi-c --features native-ssh --target "$target")
sdk=$(xcrun --sdk iphoneos --show-sdk-path)
flags="-target arm64-apple-ios17.0 -sdk $sdk -O -D AMONHEN_NATIVE_SSH -Xcc -DAMONHEN_NATIVE_SSH -I $root/apps/macos/Sources/CAmonhen"
app=build-dev/AmonHen.app
rm -rf "$app" build-dev/kit
mkdir -p "$app/Engines" build-dev/kit
xcrun -sdk iphoneos swiftc $flags -parse-as-library -module-name AmonhenKit \
    -emit-module -emit-module-path build-dev/kit/AmonhenKit.swiftmodule -emit-library -static -o build-dev/kit/libAmonhenKit.a \
    $root/apps/macos/Sources/AmonhenKit/*.swift
# macOS のアプリと共有するソース（AppKit に頼らないもの）。
shared="GraphRenderer HistoryRenderThread FrameProfile TextRenderer Localization Failures"
sources=""
for f in $shared; do sources="$sources $root/apps/macos/Sources/AmonHen/$f.swift"; done
xcrun -sdk iphoneos swiftc $flags -parse-as-library -module-name AmonHen -I build-dev/kit \
    -L build-dev/kit -lAmonhenKit -L "$root/target/$target/release" -lamonhen_ffi_c -liconv -lc++ \
    -o "$app/AmonHen" $sources Sources/*.swift
cp Info.plist "$app/"
# 画面の訳（macOS のアプリと同じ。鍵はコードの中の英語の文）。
cp -R $root/apps/macos/Localization/*.lproj "$app/"
# アイコン: 1024 px の 1 枚から actool が大きさごとの絵を作る（snapshot 版は帯付きの絵。絵は scripts/make-icon.swift --ios）。
icon=AppIcon
case "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' Info.plist)" in *.snapshot) icon=AppIcon-Snapshot ;; esac
set_dir=build-dev/Assets.xcassets/AppIcon.appiconset
rm -rf build-dev/Assets.xcassets
mkdir -p "$set_dir"
cp "Icons/$icon.png" "$set_dir/AppIcon.png"
cat > "$set_dir/Contents.json" <<'JSON'
{"images":[{"filename":"AppIcon.png","idiom":"universal","platform":"ios","size":"1024x1024"}],"info":{"author":"xcode","version":1}}
JSON
xcrun actool --compile "$app" --platform iphoneos --minimum-deployment-target 17.0 --app-icon AppIcon \
    --target-device iphone --target-device ipad --output-partial-info-plist build-dev/icon.plist \
    --output-format human-readable-text --errors --warnings build-dev/Assets.xcassets >/dev/null
/usr/libexec/PlistBuddy -c "Merge build-dev/icon.plist" "$app/Info.plist" >/dev/null
for engine in ${ENGINES:-}; do
    cp "$engine" "$app/Engines/"
done
# 署名: プロファイルを入れ、その権限（チーム ID 付きの application-identifier）で署名する。
prof=$(ls -t ~/Library/Developer/Xcode/UserData/Provisioning\ Profiles/*.mobileprovision | head -1)
cp "$prof" "$app/embedded.mobileprovision"
security cms -D -i "$prof" > build-dev/profile.plist
/usr/libexec/PlistBuddy -x -c 'Print :Entitlements' build-dev/profile.plist > build-dev/ent.plist
id="$(/usr/libexec/PlistBuddy -c 'Print :Entitlements:com.apple.developer.team-identifier' build-dev/profile.plist).$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Info.plist")"
/usr/libexec/PlistBuddy -c "Set :application-identifier $id" build-dev/ent.plist
for engine in "$app"/Engines/*; do [ -f "$engine" ] && codesign --force --sign "Apple Development" "$engine"; done
codesign --force --sign "Apple Development" --entitlements build-dev/ent.plist "$app"
echo "$app"
