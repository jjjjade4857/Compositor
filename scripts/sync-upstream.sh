#!/usr/bin/env bash
set -euo pipefail
tag=$(gh api repos/robbietilton/Compositor/releases/latest --jq .tag_name)
[[ "$tag" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]
branch="sync/upstream-$tag"
port_label=upstream-port
port_title="Port upstream $tag into zh-Hans"

record_conflict() {
  local files=$1
  gh label create "$port_label" --color FBCA04 \
    --description "Upstream release waiting for a manual Chinese port" >/dev/null 2>&1 || true
  local number
  number=$(gh issue list --state open --limit 100 --json number,title \
    --jq ".[] | select(.title == \"$port_title\") | .number" | head -1 || true)
  if [[ -n "$number" ]]; then
    echo "Merge conflicts for $tag; already tracked in issue #$number."
    return
  fi
  local body
  body=$(printf '%s\n' \
    "上游 \`$tag\` 与中文分支有合并冲突，需要人工移植。自动合并已中止，没有推送分支，也没有改动 zh-Hans。" \
    "" \
    "冲突文件：$files" \
    "" \
    "步骤：\`git fetch upstream --tags && scripts/port-upstream.sh $tag\`，按 docs/port-playbook.md 解决后开 PR。" \
    "" \
    "移植合并进 zh-Hans 后，这个 issue 会被每日检查自动关闭。")
  if gh issue create --title "$port_title" --label "$port_label" --body "$body" >/dev/null 2>&1; then
    echo "Merge conflicts for $tag; opened an issue to track the manual port."
  else
    gh issue create --title "$port_title" --body "$body" >/dev/null
    echo "Merge conflicts for $tag; opened an issue (label unavailable) to track the manual port."
  fi
}

close_port_issues() {
  gh issue list --state open --limit 100 --json number,title \
    --jq '.[] | "\(.number) \(.title)"' | while read -r number title; do
    case "$title" in "Port upstream v"*) ;; *) continue ;; esac
    local candidate
    candidate=$(printf '%s' "$title" | grep -oE 'v[0-9]+\.[0-9]+\.[0-9]+' | head -1 || true)
    [[ -n "$candidate" ]] || continue
    git fetch -q upstream "refs/tags/$candidate:refs/tags/$candidate" 2>/dev/null || true
    if git merge-base --is-ancestor "$candidate" HEAD 2>/dev/null; then
      gh issue close "$number" --comment "上游 $candidate 已并入 zh-Hans，自动关闭。" >/dev/null 2>&1 || true
    fi
  done || true
}

git remote add upstream https://github.com/robbietilton/Compositor.git 2>/dev/null \
  || git remote set-url upstream https://github.com/robbietilton/Compositor.git
git fetch upstream "refs/tags/$tag:refs/tags/$tag"
if git merge-base --is-ancestor "$tag" HEAD; then
  echo 'Latest release is already incorporated.'
  close_port_issues
  exit 0
fi
# A network failure must fail the run, rather than look like a missing branch.
existing=$(git ls-remote origin "refs/heads/$branch")
git config user.name github-actions[bot]
git config user.email 41898282+github-actions[bot]@users.noreply.github.com
if [[ -n "$existing" ]]; then
  git fetch origin "refs/heads/$branch"
  git checkout -b "$branch" FETCH_HEAD
  if ! git merge-base --is-ancestor "$tag" HEAD; then
    if ! git merge --no-edit "$tag"; then
      conflicts=$(git diff --name-only --diff-filter=U | paste -sd ', ' -)
      git merge --abort
      record_conflict "$conflicts"
      exit 0
    fi
  fi
else
  git checkout -b "$branch"
  if ! git merge --no-edit "$tag"; then
    conflicts=$(git diff --name-only --diff-filter=U | paste -sd ', ' -)
    git merge --abort
    record_conflict "$conflicts"
    exit 0
  fi
fi
python3 scripts/generate-localization.py
python3 scripts/audit-localization.py
python3 scripts/review-localization.py
git add Compositor/Resources
git diff --cached --quiet || git commit -m "Regenerate Chinese resources for $tag"
git push origin "$branch"
# GITHUB_TOKEN pushes and PRs do not trigger normal push/PR workflow runs.
# Dispatch both builds and upstream tests explicitly, including retries after interruption.
gh workflow run chinese.yml --ref "$branch"
gh workflow run verify.yml --ref "$branch"
pr=$(gh pr list --base zh-Hans --head "$branch" --state open --json number --jq '.[0].number // empty')
if [[ -z "$pr" ]]; then
  gh pr create --draft --base zh-Hans --head "$branch" \
    --title "Review Chinese support for upstream $tag" \
    --body 'Upstream release merged. Require successful Chinese build AND Verify runs on this branch head; review dynamic labels, secondary menus, and project round trips before merging. No automatic release or app replacement is performed.'
fi
