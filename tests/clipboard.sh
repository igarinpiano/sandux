#!/bin/bash
# 画面（noVNC）のコピーと貼り付けのキーを、本物のブラウザで確かめる。noVNC の版が上がって壊れたら気づけるように。
# node と playwright（か playwright-core と Chrome）が要る。PW_CHANNEL=chrome で、入っている Chrome を使う
# 結果は「OK/NG ...」の行で出す。NG があれば終了コード 1
set -uo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
S="$here/bin/sandux"
export SANDUX_NO_OPEN=1 SANDUX_BACKEND="${SANDUX_BACKEND:-docker}"
XDG_STATE_HOME=$(mktemp -d); export XDG_STATE_HOME
trap '"$S" reset clip-mac >/dev/null 2>&1; "$S" reset clip-other >/dev/null 2>&1; rm -rf "$XDG_STATE_HOME"' EXIT
fails=0
for mode in mac other; do
  "$S" start --name "clip-$mode" >/dev/null 2>&1 || { echo "NG    $mode: 箱を起動できない"; fails=$((fails + 1)); continue; }
  d="$XDG_STATE_HOME/sandux/sandux-clip-$mode"
  node "$here/tests/clipboard.cjs" "http://127.0.0.1:$(cat "$d/port")/vnc.html?autoconnect=1&resize=scale" \
    "$(cat "$d/vnc-password")" "$mode" "sandux-clip-$mode" || fails=$((fails + 1))
done
echo "== NG: $fails"
[ "$fails" = 0 ]
