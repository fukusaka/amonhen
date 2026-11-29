#!/bin/sh
# ランディングページ（site/）を <出力先> に作る。ページの {{VERSION}} と {{VSCODE_VERSION}} を、いまの正式版
# （v* と vscode-v* の、pre-release でない最新）の版に置き換え、絵はリポジトリの中のものを写す。
# 版は引数でも渡せる（手元で試すとき。省くと gh で GitHub に聞く）。
#   scripts/build-site.sh <出力先> [<版> <VSCode 拡張の版>]
set -eu

out=${1:?usage: scripts/build-site.sh <out> [<version> <vscode-version>]}
root=$(cd "$(dirname "$0")/.." && pwd)

latest() {
  gh release list --repo fukusaka/amonhen --exclude-drafts --exclude-pre-releases --limit 100 \
    --json tagName --jq "[.[].tagName | select(test(\"$1\"))][0] // empty"
}
if [ $# -ge 3 ]; then
  version=$2
  vscode=$3
else
  tag=$(latest '^v[0-9]')
  vtag=$(latest '^vscode-v[0-9]')
  if [ -z "$tag" ] || [ -z "$vtag" ]; then
    echo "build-site: no stable release found (app: '$tag', VSCode: '$vtag')" >&2
    exit 1
  fi
  version=${tag#v}
  vscode=${vtag#vscode-v}
fi

rm -rf "$out"
mkdir -p "$out"
cp -R "$root/site/." "$out/"
find "$out" -name '*.html' | while IFS= read -r page; do
  sed -e "s/{{VERSION}}/$version/g" -e "s/{{VSCODE_VERSION}}/$vscode/g" "$page" > "$page.tmp"
  mv "$page.tmp" "$page"
done
if grep -rl '{{' "$out" --include='*.html' >&2; then
  echo "build-site: placeholders left in the pages above" >&2
  exit 1
fi

mkdir -p "$out/images"
cp "$root/docs/images/history.png" "$root/docs/images/banner.png" "$out/images/"
cp "$root/apps/vscode/media/icon.png" "$out/images/icon.png"
echo "build-site: app $version, VSCode extension $vscode -> $out"
