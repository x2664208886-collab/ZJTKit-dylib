#!/usr/bin/env bash
# push-to-github.sh — 建仓 + 打 tag + 发布 Release（需 git 与 gh）
#   ./scripts/push-to-github.sh [repo] [tag] [public|private]
set -euo pipefail
cd "$(dirname "$0")/.."

REPO="${1:-ZJTKit}"
TAG="${2:-v1.1.0}"
VIS="${3:-public}"

command -v git >/dev/null || { echo "[!] 缺 git"; exit 1; }
command -v gh  >/dev/null || { echo "[!] 缺 gh（brew install gh && gh auth login）"; exit 1; }
gh auth status >/dev/null 2>&1 || { echo "[!] 先 gh auth login"; exit 1; }

[ -d .git ] || { git init -q; git branch -M main; }
git add -A
git -c user.name="ZJTKit" -c user.email="zjtkit@local" commit -m "ZJTKit $TAG" || true
git tag -f "$TAG"

if gh repo view "$REPO" >/dev/null 2>&1; then
  git remote get-url origin >/dev/null 2>&1 || git remote add origin "https://github.com/$(gh api user -q .login)/$REPO.git"
  git push -u origin main --tags
else
  gh repo create "$REPO" "--$VIS" --source=. --remote=origin --push
fi

mkdir -p dist
ZIP="dist/ZJTKit-$TAG-src.zip"
rm -f "$ZIP"
git archive --format=zip -o "$ZIP" --prefix="ZJTKit/" "$TAG"
shasum -a 256 "$ZIP" | awk '{print $1"  '"$(basename "$ZIP")"'"}' > dist/SHA256SUMS.txt

gh release create "$TAG" "$ZIP" dist/SHA256SUMS.txt \
   --title "ZJTKit $TAG" --notes-file CHANGELOG.md --latest

echo "完成：$(gh repo view "$REPO" --json url -q .url)/releases/tag/$TAG"
