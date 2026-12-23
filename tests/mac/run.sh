#!/bin/bash
# Mac の本物の Safari と Chrome に、実際のキー（Cmd+C / Cmd+V）を送って、画面のコピーと貼り付けを試す。
# 箱の代わりに偽の画面サーバーを使う（GitHub の Mac では Apple container が動かない）。Mac のクリップボードを書き換える
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; w=$(mktemp -d); port=6099; fails=0
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$w"' EXIT
curl -fsSL https://github.com/novnc/noVNC/archive/refs/tags/v1.6.0.tar.gz | tar xz -C "$w" || exit 1
n="$w/noVNC-1.6.0"
cp "$here"/../../image/novnc/* "$here/trace.js" "$n/app/"
# Containerfile と同じ足し方（macOS の sed は書き方が違うので python で）。先頭に記録用のスクリプトも足す
python3 - "$n" <<'P'
import sys
p = sys.argv[1] + '/vnc.html'; s = open(p).read()
s = s.replace('<head>', '<head>\n<script src="app/trace.js"></script>\n' + open(sys.argv[1] + '/app/recover.html').read(), 1)
s = s.replace('</head>', '<script type="module" src="app/sandux-clipboard.js"></script>\n</head>', 1)
open(p, 'w').write(s)
P
lim() { perl -e 'alarm shift; exec @ARGV' "$@"; }   # 上限（秒）を付けて動かす（macOS に timeout はない）
# 一時的: 直し方の候補（Mac でも、コピーを自分で実行する）
cp -R "$n" "$w/exec"; sed -i '' "s/if (!mac) { e.preventDefault()/if (true) { e.preventDefault()/" "$w/exec/app/sandux-clipboard.js"; grep -c 'if (true)' "$w/exec/app/sandux-clipboard.js"
echo "macOS $(sw_vers -productVersion)  Safari $(defaults read /Applications/Safari.app/Contents/Info CFBundleShortVersionString)  Chrome $(defaults read "/Applications/Google Chrome.app/Contents/Info" CFBundleShortVersionString 2>/dev/null)"
key() { lim 15 osascript -e "tell application \"System Events\" to $1" || echo "NG    キーを送れない: $1"; }
click() { # 前のウィンドウの真ん中を、本物のマウスとしてクリックする
  local g; g=$(lim 15 osascript -e "tell application \"System Events\" to tell process \"$1\" to get {position, size} of window 1" | tr -d ' ')
  lim 15 osascript -l JavaScript -e "ObjC.import('CoreGraphics'); const [x,y,w,h]='$g'.split(',').map(Number); const p={x:x+w/2,y:y+h/2};
    for (const t of [5,1,2]) { \$.CGEventPost(0, \$.CGEventCreateMouseEvent(null, t, p, 0)); delay(0.1) } 'click '+[p.x,p.y]"
}
shot() { screencapture -x "$w/s.png" && sips -Z 900 -s format jpeg -s formatOptions 35 "$w/s.png" --out "$w/s.jpg" >/dev/null && { echo "IMG $1 $(base64 < "$w/s.jpg" | tr -d '\n')"; } ; }
check() { if [ "$2" = "$3" ]; then echo "OK    $1"; else echo "NG    $1 : 「$3」のはずが「$2」"; fails=$((fails + 1)); fi; }
for t in "Safari:$n" "Safari:$w/exec" "Google Chrome:$n"; do
  app="${t%%:*}"; root="${t#*:}"; echo "######## $app $(basename "$root")"
  node "$here/server.cjs" "$root" $port > "$w/log" 2>&1 & srv=$!
  sleep 1; url="http://127.0.0.1:$port/vnc.html?autoconnect=1&resize=scale"; pid=""
  if [ "$app" = Safari ]; then lim 20 open -a Safari "$url"
  else "/Applications/$app.app/Contents/MacOS/$app" --no-first-run --no-default-browser-check --use-mock-keychain --user-data-dir="$w/chrome" "$url" >/dev/null 2>&1 & pid=$!; fi
  for _ in $(seq 40); do grep -q 'Credentials are required' "$w/log" && break; sleep 1; done; sleep 1
  key "set frontmost of process \"$app\" to true"; sleep 1
  click "$app"; sleep 1; key 'keystroke "x"'; sleep 0.5; key 'key code 36'
  for _ in $(seq 10); do grep -q 'HELLO-FROM-BOX' "$w/log" && break; sleep 1; done; sleep 1
  shot "$app-connected"; click "$app"; sleep 1
  printf BEFORE | pbcopy; echo "-- Cmd+C" >> "$w/log"; key 'keystroke "c" using command down'; sleep 1
  shot "$app-copied"; check "$app: Cmd+C で、箱の文字が Mac に入る" "$(pbpaste)" HELLO-FROM-BOX
  printf FROM-MAC | pbcopy; echo "-- Cmd+V" >> "$w/log"; key 'keystroke "v" using command down'; sleep 1.5
  check "$app: Cmd+V で、Mac の文字が箱に入る" "$(sed -n 's/.*box   clipboard //p' "$w/log" | tail -1)" '"FROM-MAC"'
  if [ -n "$pid" ]; then kill "$pid"; else lim 15 osascript -e 'tell application "Safari" to quit'; fi; sleep 2; kill $srv 2>/dev/null; wait $srv 2>/dev/null
  cut -c1-200 "$w/log"
done
echo "== NG: $fails"; [ "$fails" = 0 ]
