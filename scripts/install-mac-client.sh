#!/bin/bash
# Mac 版「どこでもワーク」（別の Mac から Mac mini を操作するアプリ）をビルドして、この Mac に入れる。
#
#   ./scripts/install-mac-client.sh         操作する側の Mac（MacBook など）で実行する
#   ./scripts/install-mac-client.sh --zip   dist/DocodemoWorkMac.zip を作る（別の Mac で作って運ぶとき。
#                                           受け取った Mac では scripts/update-mac-client.sh で入れ替える）
#
# 身元鍵はキーチェーンに置き、アプリの署名に紐づくため、/Applications に置いた同じアプリを使い続けること。
set -euo pipefail
cd "$(dirname "$0")/.."

command -v xcodegen >/dev/null || { echo "xcodegen が必要です（brew install xcodegen）"; exit 1; }
xcodegen generate --quiet

mkdir -p build
echo "ビルド中…（Release）"
if ! xcodebuild -project DocodemoWork.xcodeproj -scheme DocodemoWorkMac -configuration Release \
    -derivedDataPath build/DerivedData -destination 'platform=macOS' -allowProvisioningUpdates build \
    > build/mac-client-build.log 2>&1; then
  grep -E "error:" build/mac-client-build.log | head -20 || true
  echo "ビルドに失敗しました（詳細: build/mac-client-build.log）"
  exit 1
fi
APP=build/DerivedData/Build/Products/Release/DocodemoWork.app

if [ "${1:-}" = "--zip" ]; then
  mkdir -p dist
  rm -f dist/DocodemoWorkMac.zip
  ditto -c -k --keepParent "$APP" dist/DocodemoWorkMac.zip
  echo "dist/DocodemoWorkMac.zip を作りました。送った先の Mac で scripts/update-mac-client.sh を実行して入れ替えてください。"
  exit 0
fi

pkill -x DocodemoWork 2>/dev/null || true
sleep 0.5
rm -rf /Applications/DocodemoWork.app
ditto "$APP" /Applications/DocodemoWork.app
open /Applications/DocodemoWork.app
echo "/Applications/DocodemoWork.app（どこでもワーク）にインストールして起動しました。「Macを追加」から操作したいMacを登録してください。"
