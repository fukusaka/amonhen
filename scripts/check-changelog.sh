#!/bin/sh
# 出した版の CHANGELOG.md の節が、その版のタグのときから変わっていないかを確かめる。
#   scripts/check-changelog.sh [<数>]   各部（App and engine・VSCode extension）の新しい版から <数> 個（既定 3）
# 版を出した後に、Unreleased の節を持つ前のブランチをマージすると、git はその項目を近くにある出した版の節に入れてしまう
# （Unreleased が版の見出しに変わったので）。そうなったら、項目を新しい Unreleased の節に移す。出した版の節を
# わざと直すことはしない（Release の説明もタグのときのまま）。
# タグがまだない版（版を上げたコミットからタグを打つまで）と、この検査を入れる前の版は確かめない。手元にない
# タグは origin から取る。
set -eu

count=${1:-3}
file=CHANGELOG.md
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

# 部 $2 の新しい版から $3 個の版を出す。
versions() {
    awk -v part="## $2" '
        $0 == part { on = 1; next }
        on && /^## / { exit }
        on && /^### \[/ { v = $0; sub(/^### \[/, "", v); sub(/\].*/, "", v); print v }
    ' "$1" | head -n "$3"
}

# 部 $2 の版 $3 の節（見出しから次の見出しの前まで）を出す。
section() {
    awk -v part="## $2" -v head="### [$3]" '
        $0 == part { inpart = 1; next }
        inpart && /^## / { exit }
        inpart && index($0, head) == 1 { on = 1; print; next }
        on && /^### / { exit }
        on { print }
    ' "$1"
}

status=0
check() {
    part=$1
    prefix=$2
    for version in $(versions "$file" "$part" "$count"); do
        tag=$prefix$version
        if ! git rev-parse -q --verify "refs/tags/$tag" >/dev/null; then
            # 2 はタグがないとき。ほかの失敗（つながらないなど）は確かめられないので止める。
            rc=0
            git ls-remote --exit-code --tags origin "refs/tags/$tag" >/dev/null || rc=$?
            if [ "$rc" = 2 ]; then
                echo "$tag はまだない（確かめない）"
                continue
            fi
            [ "$rc" = 0 ] || { echo "::error::$tag があるかを origin に確かめられなかった" >&2; exit 1; }
            git fetch -q --depth=1 --no-tags origin "refs/tags/$tag:refs/tags/$tag"
        fi
        # この検査より前の版は確かめない（そのころの節は、出した後に要約や項目を直したものがある）。
        if ! git cat-file -e "$tag:scripts/check-changelog.sh" 2>/dev/null; then
            echo "$tag: この検査より前の版（確かめない）"
            continue
        fi
        git show "$tag:$file" >"$work/released"
        section "$work/released" "$part" "$version" >"$work/then"
        section "$file" "$part" "$version" >"$work/now"
        if cmp -s "$work/then" "$work/now"; then
            echo "$tag: 出したときのまま"
        else
            echo "::error file=$file::$part の $version の節が、$tag で出したときから変わった。足した項目は新しい Unreleased の節に移す" >&2
            diff -u "$work/then" "$work/now" | sed "1,2d" >&2 || true
            status=1
        fi
    done
}
check "App and engine" v
check "VSCode extension" vscode-v
exit "$status"
