#!/bin/sh
# CI の試験を、同じ中身（tree）につき 1 回にする。GITHUB_OUTPUT に `tree=<tree>` と `tested=true|false` を書く。
# PR の CI が試すのは PR を main に merge した結果（refs/pull/N/merge）で、試験が通ると ci.yml の tested が
# `tested-<tree>` という成果物を残す。main への push では、次のどちらかなら試験を飛ばす（tested=true）。
#   - この tree の成果物がある（PR の CI のあとで main が動いていなければ、merge したコミットは PR で試した中身と同じ）
#   - 1 つ前のコミット（first parent）の tree の成果物があり、そこからの違いが CI の試すもののない文書だけ
#     （docs/・site/・*.md。ci.yml の pull_request の paths-ignore と同じ）
# 成果物は、このリポジトリのブランチの実行のものだけを数える（fork の PR は、自分の ci.yml で試験を飛ばして成果物を
# 作れるので）。PR では、いつも tested=false。API が読めなければ、試験を流す側に倒す。
#   GH_TOKEN・GITHUB_REPOSITORY・GITHUB_EVENT_NAME を渡して、scripts/ci-tested-tree.sh（checkout は fetch-depth: 2）
set -eu

out=${GITHUB_OUTPUT:-/dev/stdout}
tree=$(git rev-parse 'HEAD^{tree}')
echo "tree=$tree" >> "$out"
if [ "${GITHUB_EVENT_NAME:-}" != push ]; then
  echo "tested=false" >> "$out"
  exit 0
fi

# GitHub の API はときどき 502 などで失敗するので、間を空けて 3 回まで試す。取れなければ空を返す。
api() {
  for wait in 0 10 30; do
    sleep "$wait"
    if gh api "$@"; then
      return 0
    fi
    echo "Couldn't read $1; trying again." >&2
  done
  return 1
}

repo_id=$(api "repos/$GITHUB_REPOSITORY" --jq .id || true)
if [ -z "$repo_id" ]; then
  echo "tested=false" >> "$out"
  exit 0
fi

# その tree を試した成果物があれば、それを残した実行の URL を出す。
tested_run() {
  api "repos/$GITHUB_REPOSITORY/actions/artifacts?name=tested-$1" --jq "[.artifacts[]
    | select(.expired == false and .workflow_run.head_repository_id == $repo_id)][0]
    // empty | \"https://github.com/$GITHUB_REPOSITORY/actions/runs/\(.workflow_run.id)\"" || true
}

run=$(tested_run "$tree")
if [ -n "$run" ]; then
  echo "This tree was tested in $run; skipping the tests."
  echo "tested=true" >> "$out"
  exit 0
fi

if parent=$(git rev-parse -q --verify 'HEAD^1^{tree}'); then
  code=$(git diff --name-only HEAD^1 HEAD | grep -Ev '^docs/|^site/|\.md$' || true)
  if [ -z "$code" ]; then
    run=$(tested_run "$parent")
    if [ -n "$run" ]; then
      echo "Only documents changed since the parent, whose tree was tested in $run; skipping the tests."
      echo "tested=true" >> "$out"
      exit 0
    fi
  fi
fi
echo "tested=false" >> "$out"
