#!/bin/sh
# ランディングページ（site/）を <出力先> に作る。ページの {{VERSION}} と {{VSCODE_VERSION}} を、いまの正式版
# （v* と vscode-v* の、pre-release でない最新）の版に置き換え、絵はリポジトリの中のものを写す。
# 版は引数でも渡せる（手元で試すとき。省くと gh で GitHub に聞く）。
# アプリの自動更新のフィード（Sparkle の appcast。docs/design.md の「Auto-update (Sparkle 2)」）も作る:
# appcast.xml（正式版）と appcast-snapshot.xml。中身は最新の 1 件だけで、Release に付いた <zip>.sparkle
# （scripts/package-app.sh が書く版・大きさ・署名）から作る。署名のない版は載せない。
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

# Release <tag> のアプリの更新を 1 件だけ載せたフィードを <file> に書く。Release がない（snapshot を作り直している
# 途中など）か読めなければ、いま出ているものを残す。それもなければ、何も載せない（Sparkle は「最新」と答える）。
appcast() {
  file=$1 tag=$2
  if ! item=$(appcast_item "$tag"); then
    if curl -fsSL "https://fukusaka.github.io/amonhen/$file" -o "$out/$file"; then
      echo "build-site: $file: kept the published feed (could not read the release $tag)"
      return
    fi
    item=
  fi
  cat > "$out/$file" <<XML
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Amon Hen</title>
$item
  </channel>
</rss>
XML
  if [ -n "$item" ]; then
    echo "build-site: $file: $tag"
  else
    echo "build-site: $file: no signed update"
  fi
}

appcast_item() {
  tag=$1
  [ -n "$tag" ] || return 1
  release=$(gh release view "$tag" --repo fukusaka/amonhen --json url,body,assets) || return 1
  sparkle=$(printf '%s\n' "$release" | jq -r '[.assets[].name | select(endswith(".zip.sparkle"))][0] // empty') || return 1
  [ -n "$sparkle" ] || return 0
  zip=${sparkle%.sparkle}
  url=$(printf '%s\n' "$release" | jq -r --arg zip "$zip" '[.assets[] | select(.name == $zip) | .url][0] // empty') || return 1
  [ -n "$url" ] || return 0
  fields=$(gh release download "$tag" --repo fukusaka/amonhen --pattern "$sparkle" --output -) || return 1
  field() { printf '%s\n' "$fields" | sed -n "s/^$1=//p"; }
  [ -n "$(field signature)" ] || return 0
  # 説明（CHANGELOG の版の要約）を Markdown のまま見せる。
  notes=$(printf '%s\n' "$release" | jq -r .body | sed 's/]]>/]]]]><![CDATA[>/g') || return 1
  page=$(printf '%s\n' "$release" | jq -r .url) || return 1
  cat <<XML
    <item>
      <title>$(field short_version)</title>
      <sparkle:version>$(field version)</sparkle:version>
      <sparkle:shortVersionString>$(field short_version)</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$(field minimum_system)</sparkle:minimumSystemVersion>
      <sparkle:fullReleaseNotesLink>$page</sparkle:fullReleaseNotesLink>
      <description sparkle:format="markdown"><![CDATA[$notes]]></description>
      <enclosure url="$url" length="$(field length)" type="application/octet-stream" sparkle:edSignature="$(field signature)"/>
    </item>
XML
}

appcast appcast.xml "${tag:-$(latest '^v[0-9]')}"
appcast appcast-snapshot.xml snapshot
echo "build-site: app $version, VSCode extension $vscode -> $out"
