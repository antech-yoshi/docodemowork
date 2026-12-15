#!/bin/bash
# Mac 版「どこでもワーク」（別の Mac から Mac mini を操作するアプリ）をビルドして、この Mac に入れる。
#
#   ./scripts/install-mac-client.sh         操作する側の Mac（MacBook など）で実行する
#   ./scripts/install-mac-client.sh --zip   dist/DocodemoWorkMac.zip を作る（別の Mac で作って運ぶとき。
#                                           受け取った Mac では scripts/update-mac-client.sh で入れ替える。
#                                           GitHub の Release に上げるときは scripts/release-mac-client.sh を使う）
#
# 身元鍵はキーチェーンに置き、アプリの署名に紐づくため、/Applications に置いた同じアプリを使い続けること。
#
# 版の番号（CFBundleVersion）は、いまのコミットの日時（UTC、例 20261214.063012）にする。同じコミットから作ったアプリは、
# どの Mac で作っても同じ番号になり、アプリの「アップデートを確認」は、これより後のコミットから作った版だけを新しい版として扱う。
# 更新を探しに行く GitHub のリポジトリは、origin の URL から入れる（origin が GitHub でなければ、新しい版は探さない）。
set -euo pipefail
cd "$(dirname "$0")/.."

command -v xcodegen >/dev/null || { echo "xcodegen が必要です（brew install xcodegen）"; exit 1; }
xcodegen generate --quiet

BUILD="$(TZ=UTC git log -1 --date=format-local:%Y%m%d.%H%M%S --format=%cd 2>/dev/null || true)"
[ -n "$BUILD" ] || BUILD="$(TZ=UTC date +%Y%m%d.%H%M%S)"
COMMIT="$(git rev-parse --short HEAD 2>/dev/null || true)"
# コミットしていない変更を含むときは印を付ける（アプリの設定の「アップデート」に出る）
if [ -n "$COMMIT" ] && [ -n "$(git status --porcelain 2>/dev/null)" ]; then COMMIT="$COMMIT+"; fi
REMOTE="$(git remote get-url origin 2>/dev/null || true)"
REPOSITORY="$(printf '%s' "$REMOTE" | sed -E -e 's#^(git@github\.com:|ssh://git@github\.com/|https://github\.com/)##' -e 's#\.git$##')"
if [[ "$REMOTE" != *github.com* || ! "$REPOSITORY" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then REPOSITORY=""; fi

mkdir -p build
echo "ビルド中…（Release、版 $BUILD${COMMIT:+、コミット $COMMIT}）"
if ! xcodebuild -project DocodemoWork.xcodeproj -scheme DocodemoWorkMac -configuration Release \
    -derivedDataPath build/DerivedData -destination 'platform=macOS' -allowProvisioningUpdates \
    CURRENT_PROJECT_VERSION="$BUILD" DOCODEMO_COMMIT="$COMMIT" DOCODEMO_UPDATE_REPOSITORY="$REPOSITORY" build \
    > build/mac-client-build.log 2>&1; then
  grep -E "error:" build/mac-client-build.log | head -20 || true
  echo "ビルドに失敗しました（詳細: build/mac-client-build.log）"
  exit 1
fi
APP=build/DerivedData/Build/Products/Release/DocodemoWork.app
[ -n "$REPOSITORY" ] || echo "（origin が GitHub ではないため、このアプリは新しい版を探しません）"

if [ "${1:-}" = "--zip" ]; then
  mkdir -p dist
  rm -f dist/DocodemoWorkMac.zip
  ditto -c -k --keepParent "$APP" dist/DocodemoWorkMac.zip
  echo "dist/DocodemoWorkMac.zip を作りました（版 $BUILD）。送った先の Mac で scripts/update-mac-client.sh を実行して入れ替えてください。"
  exit 0
fi

pkill -x DocodemoWork 2>/dev/null || true
sleep 0.5
rm -rf /Applications/DocodemoWork.app
ditto "$APP" /Applications/DocodemoWork.app
open /Applications/DocodemoWork.app
echo "/Applications/DocodemoWork.app（どこでもワーク、版 $BUILD）にインストールして起動しました。「Macを追加」から操作したいMacを登録してください。"
