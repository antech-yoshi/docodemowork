#!/bin/bash
# Mac ホスト（DocodemoWork Host）をビルドしてインストールする。
#
#   ./scripts/install-host.sh         このMacの /Applications に入れて起動する（Mac mini 上で実行する想定）
#   ./scripts/install-host.sh --zip   dist/DocodemoWorkHost.zip を作る（別のMacへ運ぶとき）
#
# 画面収録・アクセシビリティの許可はアプリの署名と置き場所に紐づくため、
# 必ず /Applications に置いた同じアプリを使い続けること（デスクトップ等に置くと映像の開始が止まることがある）。
set -euo pipefail
cd "$(dirname "$0")/.."

command -v xcodegen >/dev/null || { echo "xcodegen が必要です（brew install xcodegen）"; exit 1; }
xcodegen generate --quiet

mkdir -p build
echo "ビルド中…（Release）"
if ! xcodebuild -project DocodemoWork.xcodeproj -scheme DocodemoWorkHost -configuration Release \
    -derivedDataPath build/DerivedData -destination 'platform=macOS' -allowProvisioningUpdates build \
    > build/host-build.log 2>&1; then
  grep -E "error:" build/host-build.log | head -20 || true
  echo "ビルドに失敗しました（詳細: build/host-build.log）"
  exit 1
fi
APP=build/DerivedData/Build/Products/Release/DocodemoWorkHost.app

if [ "${1:-}" = "--zip" ]; then
  mkdir -p dist
  rm -f dist/DocodemoWorkHost.zip
  ditto -c -k --keepParent "$APP" dist/DocodemoWorkHost.zip
  echo "dist/DocodemoWorkHost.zip を作りました。Mac mini で展開し「アプリケーション」フォルダへ移してから開いてください。"
  exit 0
fi

pkill -x DocodemoWorkHost 2>/dev/null || true
sleep 0.5
rm -rf /Applications/DocodemoWorkHost.app
ditto "$APP" /Applications/DocodemoWorkHost.app
open /Applications/DocodemoWorkHost.app
echo "/Applications/DocodemoWorkHost.app にインストールして起動しました。メニューバーのアイコンから設定してください。"
