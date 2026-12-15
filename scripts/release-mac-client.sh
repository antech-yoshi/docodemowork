#!/bin/bash
# Mac 版「どこでもワーク」を GitHub の Release に上げる。
# Mac 版は、起動したとき・1日1回・メニューの「アップデートを確認…」で、ここに上げた新しい版を見つけて知らせる。
#
#   ./scripts/release-mac-client.sh
#
# 次の順で進める（gh（GitHub CLI）にログインしている必要がある）。
#   1. コミットしていない変更が無く、いまのコミットが GitHub にプッシュ済みかを確かめる
#      （Release を、そのコミットのソースと結び付けるため。足りなければ何もせずに止まる）
#   2. scripts/install-mac-client.sh --zip で組み立てる（版の番号は、いまのコミットの日時。例 20261214.063012）
#   3. タグ mac-<版の番号> の Release を作り、dist/DocodemoWorkMac.zip を付ける。
#      説明には、前の Mac 版の Release からのコミットの1行目を並べる（Mac 版の知らせに出る）
# 同じ版の Release がもうあれば、何もしない。
set -euo pipefail
cd "$(dirname "$0")/.."

command -v gh >/dev/null || { echo "gh（GitHub CLI）が必要です（brew install gh のあと gh auth login）"; exit 1; }
gh auth status >/dev/null 2>&1 || { echo "gh にログインしていません（gh auth login）"; exit 1; }
if [ -n "$(git status --porcelain)" ]; then
  echo "コミットしていない変更があります。コミットしてから実行してください。"
  exit 1
fi
BRANCH="$(git rev-parse --abbrev-ref HEAD)"
git fetch --quiet origin
if ! git rev-parse --verify --quiet "origin/$BRANCH" >/dev/null || ! git merge-base --is-ancestor HEAD "origin/$BRANCH"; then
  echo "いまのコミットが GitHub（origin/$BRANCH）にありません。プッシュしてから実行してください。"
  exit 1
fi

COMMIT="$(git rev-parse HEAD)"
BUILD="$(TZ=UTC git log -1 --date=format-local:%Y%m%d.%H%M%S --format=%cd)"
TAG="mac-$BUILD"
if gh release view "$TAG" >/dev/null 2>&1; then
  echo "この版の Release（$TAG）はもうあります。"
  exit 0
fi

./scripts/install-mac-client.sh --zip
INFO="$PWD/build/DerivedData/Build/Products/Release/DocodemoWork.app/Contents/Info"
[ "$(defaults read "$INFO" CFBundleVersion)" = "$BUILD" ] || { echo "組み立てたアプリの版の番号が $BUILD ではありません。"; exit 1; }
[ -n "$(defaults read "$INFO" DocodemoWorkUpdateRepository 2>/dev/null)" ] \
  || { echo "組み立てたアプリに更新先が入っていません（origin が GitHub のリポジトリか確かめてください）。"; exit 1; }
codesign --verify --deep --strict "$(dirname "$(dirname "$INFO")")"

git fetch --quiet --tags origin || true
PREVIOUS="$(git tag --list 'mac-*' --sort=-v:refname --merged HEAD | head -n 1)"
if [ -n "$PREVIOUS" ]; then
  NOTES="$(git log --no-merges --format='- %s' "$PREVIOUS..HEAD" | head -n 30)"
else
  NOTES="$(git log --no-merges --format='- %s' -n 5)"
fi
[ -n "$NOTES" ] || NOTES="- $(git log -1 --format=%s)"
WHEN="$(date -r "$(date -j -u -f '%Y%m%d.%H%M%S' "$BUILD" +%s)" '+%Y-%m-%d %H:%M')"

gh release create "$TAG" dist/DocodemoWorkMac.zip --target "$COMMIT" \
  --title "Mac 版 $WHEN（$(git rev-parse --short HEAD)）" --notes "$NOTES"
git fetch --quiet origin "refs/tags/$TAG:refs/tags/$TAG" || true
echo "Release $TAG を作りました。Mac 版は、起動したとき・1日1回・「アップデートを確認…」でこの版を見つけます。"
