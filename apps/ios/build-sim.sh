#!/bin/sh
# iOS の試作をシミュレータ向けにビルドし、build/AmonHen.app を作る（Xcode のプロジェクトは使わない）。
#
# SSH 先に送るエンジンを `ENGINES` に並べる（`amonhen-<os>-<arch>`。このビルドのもの）。
set -eu
cd "$(dirname "$0")"
root=../..
target=aarch64-apple-ios-sim
export IPHONEOS_DEPLOYMENT_TARGET=17.0
(cd "$root" && cargo build --release -p amonhen-ffi-c --features native-ssh --target "$target")
sdk=$(xcrun --sdk iphonesimulator --show-sdk-path)
app=build/AmonHen.app
rm -rf "$app"
mkdir -p "$app/Engines"
xcrun -sdk iphonesimulator swiftc \
    -target arm64-apple-ios17.0-simulator -sdk "$sdk" \
    -O -parse-as-library -module-name AmonHen \
    -D AMONHEN_NATIVE_SSH -Xcc -DAMONHEN_NATIVE_SSH \
    -I "$root/apps/macos/Sources/CAmonhen" \
    -L "$root/target/$target/release" -lamonhen_ffi_c -liconv -lc++ \
    -o "$app/AmonHen" \
    $root/apps/macos/Sources/AmonhenKit/*.swift Sources/*.swift
cp Info.plist "$app/"
for engine in ${ENGINES:-}; do
    cp "$engine" "$app/Engines/"
done
codesign --force --sign - "$app"
echo "$app"
