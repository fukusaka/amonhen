#!/bin/sh
# iOS の試作をシミュレータ向けにビルドし、build/AmonHen.app を作る（Xcode のプロジェクトは使わない）。
#
# AmonhenKit はモジュールとして先にビルドし、History の描画（Metal）は macOS のアプリと同じソースを使う。
# SSH 先に送るエンジンを `ENGINES` に並べる（`amonhen-<os>-<arch>`。このビルドのもの）。
set -eu
cd "$(dirname "$0")"
root=../..
target=aarch64-apple-ios-sim
export IPHONEOS_DEPLOYMENT_TARGET=17.0
(cd "$root" && cargo build --release -p amonhen-ffi-c --features native-ssh --target "$target")
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
flags="-target arm64-apple-ios17.0-simulator -sdk $sdk -O -D AMONHEN_NATIVE_SSH -Xcc -DAMONHEN_NATIVE_SSH -I $root/apps/macos/Sources/CAmonhen"
app=build/AmonHen.app
rm -rf "$app" build/kit
mkdir -p "$app/Engines" build/kit
xcrun -sdk iphonesimulator swiftc $flags -parse-as-library -module-name AmonhenKit \
    -emit-module -emit-module-path build/kit/AmonhenKit.swiftmodule -emit-library -static -o build/kit/libAmonhenKit.a \
    $root/apps/macos/Sources/AmonhenKit/*.swift
# macOS のアプリと共有するソース（AppKit に頼らないもの）。
shared="GraphRenderer HistoryRenderThread FrameProfile TextRenderer Localization Failures"
sources=""
for f in $shared; do sources="$sources $root/apps/macos/Sources/AmonHen/$f.swift"; done
xcrun -sdk iphonesimulator swiftc $flags -parse-as-library -module-name AmonHen -I build/kit \
    -L build/kit -lAmonhenKit -L "$root/target/$target/release" -lamonhen_ffi_c -liconv -lc++ \
    -o "$app/AmonHen" $sources Sources/*.swift
cp Info.plist "$app/"
for engine in ${ENGINES:-}; do
    cp "$engine" "$app/Engines/"
done
codesign --force --sign - "$app"
echo "$app"
