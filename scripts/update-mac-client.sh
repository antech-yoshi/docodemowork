#!/bin/bash
# 操作する側の Mac（MacBook など）で実行して、別の Mac から届いた Mac 版「どこでもワーク」に入れ替える。
#
#   送る側:   ./scripts/install-mac-client.sh --zip
#             tailscale file cp dist/DocodemoWorkMac.zip scripts/update-mac-client.sh macbook-air:
#             （2回目からは zip だけ送ればよい）
#   受け取る側: bash ~/Downloads/update-mac-client.sh [zip のパス]
#
# アプリの「アップデートを確認」で入れ替えた版を前の版に戻すときも、アプリが残した
# ~/Library/Application Support/DocodemoWork/DocodemoWorkMac-previous.zip を渡して使える。
#
# 次の順で進める。
#   1. 新しいアプリを展開して署名を確かめる（ここで止まっても、動いているアプリには触れない）
#   2. 署名が今のアプリと違えば中止する（登録した Mac の身元鍵をキーチェーンから読むときに確認が出たり、
#      アクセシビリティの許可が外れたりするため）
#   3. 今のアプリを ~/Downloads/DocodemoWorkMac-previous.zip に控えて、/Applications のアプリを入れ替える
#   4. 動いているアプリを終了して、新しいアプリを起動する（接続していたら切れるので、一覧から接続し直す）
#   5. 入れ終わった zip を消す（次に送った zip が同じ名前で届くように）
set -euo pipefail

if [ $# -ge 1 ]; then
  ZIP="$1"
else
  # Taildrop は同じ名前のファイルがあると「DocodemoWorkMac (1).zip」のように名前を変えて届けるので、いちばん新しいものを使う
  ZIP="$(ls -t "$HOME"/Downloads/DocodemoWorkMac*.zip 2>/dev/null | grep -v -- '-previous\.zip$' | head -n 1 || true)"
fi
APP=/Applications/DocodemoWork.app
BUNDLE_ID=technology.ansung.DocodemoWorkMac
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

[ -n "$ZIP" ] && [ -f "$ZIP" ] || { echo "Mac 版の zip が見つかりません: ${ZIP:-~/Downloads/DocodemoWorkMac*.zip}"; exit 1; }

echo "展開しています…（$(basename "$ZIP")）"
ditto -x -k --noqtn "$ZIP" "$WORK"
NEW="$WORK/DocodemoWork.app"
[ -d "$NEW" ] || { echo "zip の中に DocodemoWork.app がありません"; exit 1; }
[ "$(defaults read "$NEW/Contents/Info" CFBundleIdentifier 2>/dev/null)" = "$BUNDLE_ID" ] \
  || { echo "zip の中のアプリが Mac 版のどこでもワークではありません"; exit 1; }
# 自分の Mac で作って送ったアプリなので、ダウンロードの印（quarantine）を外す
xattr -dr com.apple.quarantine "$NEW" 2>/dev/null || true
codesign --verify --deep --strict "$NEW"

requirement() { codesign -dr - "$1" 2>&1 | sed -n 's/^[# ]*designated => //p'; }
if [ -d "$APP" ]; then
  OLD_REQ="$(requirement "$APP")"
  NEW_REQ="$(requirement "$NEW")"
  if [ "$OLD_REQ" != "$NEW_REQ" ] && [ "${FORCE:-}" != 1 ]; then
    echo "署名が今のアプリと違うため中止しました。入れ替えると、登録した Mac の身元鍵を読むときにキーチェーンの確認が出たり、"
    echo "アクセシビリティの許可をやり直したりする必要があります。"
    echo "  今: $OLD_REQ"
    echo "  新: $NEW_REQ"
    echo "それでも入れ替えるときは FORCE=1 bash $0 で実行してください。"
    exit 1
  fi
  ditto -c -k --keepParent "$APP" "$HOME/Downloads/DocodemoWorkMac-previous.zip"
  echo "今のアプリを控えました: ~/Downloads/DocodemoWorkMac-previous.zip"
  # 動いているアプリはそのままにして、アプリだけ先に入れ替える（失敗しても今の接続は切れない）
  mv "$APP" "$WORK/DocodemoWork-old.app"
fi
if ! ditto "$NEW" "$APP"; then
  echo "コピーに失敗したので元に戻します。"
  rm -rf "$APP"
  [ -d "$WORK/DocodemoWork-old.app" ] && mv "$WORK/DocodemoWork-old.app" "$APP"
  exit 1
fi

if pgrep -x DocodemoWork >/dev/null; then
  echo "どこでもワークを起動し直します（接続していたら切れます。一覧から接続し直してください）…"
  pkill -x DocodemoWork 2>/dev/null || true
  for _ in $(seq 20); do pgrep -x DocodemoWork >/dev/null || break; sleep 0.5; done
fi
open "$APP"
rm -f "$ZIP"
echo "入れ替えました（ビルド $(defaults read "$APP/Contents/Info" CFBundleVersion 2>/dev/null || echo '?')）。届いた zip は消しました。"
