#!/bin/sh
# main への push の CI で、このコミットがアプリとエンジンの版を上げたコミット（Cargo.toml の workspace.package.version
# が 1 つ前のコミット（first parent）と違い、その版のタグ v<版> がまだない）なら、GITHUB_OUTPUT に `release=true` を、
# そうでなければ `release=false` を書く。ci.yml はそのコミットで snapshot の代わりに正式版を作っておき、タグの
# release.yml はそれを載せる（作り直さない）。
#   GH_TOKEN・GITHUB_REPOSITORY を渡して、scripts/ci-release-commit.sh（checkout は fetch-depth: 2）
set -eu

out=${GITHUB_OUTPUT:-/dev/stdout}
version_of() {
  sed -n '/^\[workspace.package\]/,/^\[/s/^version = "\(.*\)"/\1/p'
}
version=$(version_of < Cargo.toml)
previous=$(git show HEAD^1:Cargo.toml 2>/dev/null | version_of || true)
if [ "$version" = "$previous" ]; then
  echo "release=false" >> "$out"
  exit 0
fi
# タグがあるか。API が読めなければ snapshot の側に倒す（タグのときに作り直すだけで、何も失わない）。
tags=
for wait in 0 10 30; do
  sleep "$wait"
  if tags=$(gh api "repos/$GITHUB_REPOSITORY/git/matching-refs/tags/v$version" --jq '.[].ref'); then
    break
  fi
  tags=unknown
  echo "Couldn't read the tags; trying again." >&2
done
if [ -z "$tags" ] || ! printf '%s\n' "$tags" | grep -qx -e "refs/tags/v$version" -e unknown; then
  echo "The version went from $previous to $version: building the stable release instead of a snapshot."
  echo "release=true" >> "$out"
else
  echo "release=false" >> "$out"
fi
