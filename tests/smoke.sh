#!/bin/bash
# イメージの動作確認（Linux + Docker で実行。CI でも使う）
#   tests/smoke.sh            イメージは sandux:latest（SANDUX_IMAGE で変更可）
# 結果は「OK/NG ...」の行で出す。NG があれば終了コード 1
set -uo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
S="$here/bin/sandux"
export SANDUX_NO_OPEN=1 SANDUX_BACKEND="${SANDUX_BACKEND:-docker}"
CLI="$SANDUX_BACKEND"   # docker / podman
fails=0
ok() { echo "OK    $*"; }
ng() { echo "NG    $*"; fails=$((fails + 1)); }
ex() { "$CLI" exec --user agent "$box" "$@"; }

for mode in dev research; do
  echo "### $mode モードで起動"
  out=$("$S" start --mode "$mode" 2>&1) || { echo "$out"; ng "$mode: 起動できない: $(printf '%s' "$out" | tail -1)"; continue; }
  box=$(printf '%s\n' "$out" | awk '/^box:/ {print $2}')
  port=$(printf '%s\n' "$out" | awk -F'[:/]' '/^screen:/ {print $6}')
  echo "$out"

  code=$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$port/vnc.html")
  [ "$code" = 200 ] && ok "$mode: noVNC の画面が開く" || ng "$mode: noVNC が $code を返した"

  # 画面は 127.0.0.1 だけで公開
  bind=$("$CLI" port "$box" 6080/tcp | head -1)
  case "$bind" in 127.0.0.1:*) ok "$mode: 画面はローカルだけで公開 ($bind)" ;; *) ng "$mode: 画面の公開先 $bind" ;; esac

  # root のプロセスが残っていないか
  roots=$("$CLI" exec "$box" ps -eo user=,comm= | awk '$1 == "root" && $2 != "ps"' | wc -l)
  [ "$roots" = 0 ] && ok "$mode: root のプロセスが残っていない" || { ng "$mode: root のプロセスがある"; "$CLI" exec "$box" ps -eo user,pid,args; }

  v=$(ex claude --version 2>&1) && ok "$mode: Claude Code $v" || ng "$mode: claude が動かない: $v"
  v=$(ex playwright-cli --version 2>&1) && ok "$mode: playwright-cli $v" || ng "$mode: playwright-cli が動かない: $v"
  v=$(ex mise --version 2>&1) && ok "$mode: mise $v" || ng "$mode: mise が動かない: $v"

  # ブラウザ: 画面に出して（headed）、サンドボックスを有効にしたまま開けるか
  url=https://github.com/
  if r=$(ex timeout 90 playwright-cli open "$url" 2>&1); then
    ok "$mode: Chromium で $url を開けた"
    main=$("$CLI" exec "$box" ps -eo args= | grep -m1 '[/]usr/lib/chromium/chromium ' || true)
    case "$main" in *--no-sandbox*) ng "$mode: --no-sandbox で動いている" ;; *) ok "$mode: --no-sandbox なしで動いている" ;; esac
    case "$main" in *--headless*) ng "$mode: headless で動いている（画面に出ない）" ;; *) ok "$mode: 画面に出ている（headed）" ;; esac
    t=$(ex timeout 60 playwright-cli eval "document.title" 2>&1 | tail -3)
    echo "      title: $t"
    ex timeout 30 playwright-cli close >/dev/null 2>&1 || true
  else
    ng "$mode: Chromium で開けない: $(printf '%s' "$r" | grep -v -e 'temporary directories' -e '^\s*$' -e '^###' | head -4 | tr '\n' ' ' | cut -c1-600)"
    u=$(ex unshare --user --map-root-user true 2>&1) && echo "SKIP  $mode: 参考: user namespace は作れる" || echo "SKIP  $mode: 参考: user namespace を作れない: $u"
    printf '%s\n' "$r" | tail -30 | sed 's/^/      /'
    "$CLI" exec "$box" sh -c 'tail -5 /tmp/xvnc.log /tmp/novnc.log 2>/dev/null' | sed 's/^/      /'
  fi

  "$S" stop "$box" >/dev/null 2>&1 || true
done

echo "== NG: $fails"
[ "$fails" = 0 ]
