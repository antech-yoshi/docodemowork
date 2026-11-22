#!/bin/bash
# 接続先の Mac（Mac mini）で実行して、別の Mac から届いた DocodemoWork Host に入れ替える。
#
#   送る側:  ./scripts/install-host.sh --zip
#            tailscale file cp dist/DocodemoWorkHost.zip scripts/update-host.sh mac-mini:
#            （2回目からは zip だけ送ればよい）
#   Mac mini: bash ~/Downloads/update-host.sh [zip のパス]
#
# どこでもワークで接続したまま実行できるよう、次の順で進める。
#   1. 新しいアプリを展開して署名を確かめる（ここで止まっても、動いているホストには触れない）
#   2. 署名が今のアプリと違えば中止する（画面収録・アクセシビリティの許可が外れるため）
#   3. 今のアプリを ~/Downloads/DocodemoWorkHost-previous.zip に控えて、/Applications のアプリを入れ替える
#   4. 古いホストを終了して新しいホストを起動する（接続はいったん切れ、数秒後につなぎ直せる）
#   5. 入れ終わった zip を消す（次に送った zip が同じ名前で届くように）
set -euo pipefail

if [ $# -ge 1 ]; then
  ZIP="$1"
else
  # Taildrop は同じ名前のファイルがあると「DocodemoWorkHost (1).zip」のように名前を変えて届けるので、いちばん新しいものを使う
  ZIP="$(ls -t "$HOME"/Downloads/DocodemoWorkHost*.zip 2>/dev/null | grep -v -- '-previous\.zip$' | head -n 1 || true)"
fi
APP=/Applications/DocodemoWorkHost.app
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

[ -n "$ZIP" ] && [ -f "$ZIP" ] || { echo "DocodemoWorkHost の zip が見つかりません: ${ZIP:-~/Downloads/DocodemoWorkHost*.zip}"; exit 1; }

echo "展開しています…（$(basename "$ZIP")）"
ditto -x -k --noqtn "$ZIP" "$WORK"
NEW="$WORK/DocodemoWorkHost.app"
[ -d "$NEW" ] || { echo "zip の中に DocodemoWorkHost.app がありません"; exit 1; }
# 自分の Mac で作って送ったアプリなので、ダウンロードの印（quarantine）を外す
xattr -dr com.apple.quarantine "$NEW" 2>/dev/null || true
codesign --verify --deep --strict "$NEW"

requirement() { codesign -dr - "$1" 2>&1 | sed -n 's/^[# ]*designated => //p'; }
if [ -d "$APP" ]; then
  OLD_REQ="$(requirement "$APP")"
  NEW_REQ="$(requirement "$NEW")"
  if [ "$OLD_REQ" != "$NEW_REQ" ] && [ "${FORCE:-}" != 1 ]; then
    echo "署名が今のアプリと違うため中止しました。入れ替えると画面収録・アクセシビリティの許可をやり直す必要があります。"
    echo "  今: $OLD_REQ"
    echo "  新: $NEW_REQ"
    echo "それでも入れ替えるときは FORCE=1 bash $0 で実行してください。"
    exit 1
  fi
  ditto -c -k --keepParent "$APP" "$HOME/Downloads/DocodemoWorkHost-previous.zip"
  echo "今のアプリを控えました: ~/Downloads/DocodemoWorkHost-previous.zip"
  # 動いているホストはそのままにして、アプリだけ先に入れ替える（失敗しても今の接続は切れない）
  mv "$APP" "$WORK/DocodemoWorkHost-old.app"
fi
if ! ditto "$NEW" "$APP"; then
  echo "コピーに失敗したので元に戻します。"
  rm -rf "$APP"
  [ -d "$WORK/DocodemoWorkHost-old.app" ] && mv "$WORK/DocodemoWorkHost-old.app" "$APP"
  exit 1
fi

echo "ホストを起動し直します（どこでもワークの接続はいったん切れます）…"
pkill -x DocodemoWorkHost 2>/dev/null || true
for _ in $(seq 20); do pgrep -x DocodemoWorkHost >/dev/null || break; sleep 0.5; done
open "$APP"
rm -f "$ZIP"
echo "入れ替えました（ビルド $(defaults read "$APP/Contents/Info" CFBundleVersion 2>/dev/null || echo '?')）。届いた zip は消しました。"
