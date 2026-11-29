#!/bin/sh
# Apple の公証（notarization）に出す。Developer ID で署名したものだけが通る。
#   scripts/notarize.sh <app> <app の zip> [<エンジン>...]
#   scripts/notarize.sh --engines <エンジン>...   （アプリなしで、エンジンだけ）
# アプリは公証の結果を綴じ込み（ネットにつながらない Mac でも確かめられる）、zip を作り直す。単体の実行ファイル（エンジン）
# には綴じ込めないので、公証に出すだけ（初めて動かすときに Mac が Apple に確かめる）。
# 鍵は App Store Connect の API キー: AMONHEN_NOTARY_KEY（.p8 の中身を base64）・AMONHEN_NOTARY_KEY_ID・
# AMONHEN_NOTARY_ISSUER。どれかがなければ何もしない。
set -eu
if [ "$1" = "--engines" ]; then
    app= zip=
    shift
else
    app=$1 zip=$2
    shift 2
fi
if [ -z "${AMONHEN_NOTARY_KEY:-}" ] || [ -z "${AMONHEN_NOTARY_KEY_ID:-}" ] || [ -z "${AMONHEN_NOTARY_ISSUER:-}" ]; then
    echo "公証の鍵がないので、公証しない"
    exit 0
fi
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
echo "$AMONHEN_NOTARY_KEY" | base64 --decode > "$work/key.p8"
notary() {
    xcrun notarytool "$@" --key "$work/key.p8" --key-id "$AMONHEN_NOTARY_KEY_ID" --issuer "$AMONHEN_NOTARY_ISSUER"
}
# 公証に出して結果を待つ（submit <ファイル> [<表示の名前>]）。終わり方には頼らず結果を見て、Accepted でなければ Apple の記録（どこが通らなかったか）を
# 出して止める（アプリは綴じ込みで気づけるが、単体のエンジンは綴じ込まないので、ここで見ないと通らなくても配ってしまう）。
submit() {
    result=$(notary submit "$1" --wait --timeout 30m --output-format json) || {
        echo "$result" >&2
        exit 1
    }
    id=$(printf '%s' "$result" | plutil -extract id raw -o - - 2>/dev/null || true)
    status=$(printf '%s' "$result" | plutil -extract status raw -o - - 2>/dev/null || true)
    echo "公証: ${2:-$(basename "$1")} は ${status:-不明}（${id:-ID なし}）"
    if [ "$status" != Accepted ]; then
        echo "$result" >&2
        if [ -n "$id" ]; then notary log "$id" >&2 || true; fi
        exit 1
    fi
}
if [ -n "$app" ]; then
    submit "$zip"
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
    rm -f "$zip"
    ditto -c -k --keepParent "$app" "$zip"
fi
for binary in "$@"; do
    ditto -c -k "$binary" "$work/engine.zip"
    submit "$work/engine.zip" "$(basename "$binary")"
    rm -f "$work/engine.zip"
done
