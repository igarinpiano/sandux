#!/bin/bash
# Sends real keys (Cmd+C / Cmd+V) to the real Safari and Chrome on a Mac, to test copy and paste on the screen.
# Uses a fake screen server in place of a box (Apple container does not run on GitHub's Macs). Overwrites the Mac's clipboard
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; w=$(mktemp -d); port=6099; fails=0
trap 'kill $(jobs -p) 2>/dev/null; rm -rf "$w"' EXIT
curl -fsSL https://github.com/novnc/noVNC/archive/refs/tags/v1.6.0.tar.gz | tar xz -C "$w" || exit 1
n="$w/noVNC-1.6.0"
cp "$here/trace.js" "$n/app/"; cp -R "$n" "$w/old"      # old: stands for the version before copy and paste was added
perl -pi -e 's#<head>#<head>\n<script src="app/trace.js"></script>#' "$w/old/vnc.html"
cp "$here"/../../image/novnc/* "$n/app/"
# Added the same way as in the Containerfile (in python, since macOS's sed differs). Also puts the recording script first
python3 - "$n" <<'P'
import sys
p = sys.argv[1] + '/vnc.html'; s = open(p).read()
s = s.replace('<head>', '<head>\n<script src="app/trace.js"></script>\n' + open(sys.argv[1] + '/app/recover.html').read(), 1)
s = s.replace('</head>', '<script type="module" src="app/sandux-clipboard.js"></script>\n</head>', 1)
open(p, 'w').write(s)
P
lim() { perl -e 'alarm shift; exec @ARGV' "$@"; }   # run with a limit in seconds (macOS has no timeout)
echo "macOS $(sw_vers -productVersion)  Safari $(defaults read /Applications/Safari.app/Contents/Info CFBundleShortVersionString)  Chrome $(defaults read "/Applications/Google Chrome.app/Contents/Info" CFBundleShortVersionString 2>/dev/null)"
key() { lim 15 osascript -e "tell application \"System Events\" to $1" || echo "NG    cannot send the key: $1"; }
cmd() { # in the order of real fingers: press Cmd, press and release the letter, release Cmd (8 = C, 9 = V).
  # With System Events' keystroke, the press of Cmd alone does not reach the page, unlike the real thing
  lim 15 osascript -l JavaScript -e "ObjC.import('CoreGraphics'); const C = 0x100008;
    const k = (code, down, flags) => { const e = \$.CGEventCreateKeyboardEvent(null, code, down); \$.CGEventSetFlags(e, flags); \$.CGEventPost(0, e); delay(0.08) };
    k(55, true, C); k($1, true, C); k($1, false, C); k(55, false, 0); 'Cmd + $1'" || echo "NG    cannot send the key: $1"
}
click() { # clicks as a real mouse. Arguments: x y
  lim 15 osascript -l JavaScript -e "ObjC.import('CoreGraphics'); const p={x:$1,y:$2};
    for (const t of [5,1,2]) { \$.CGEventPost(0, \$.CGEventCreateMouseEvent(null, t, p, 0)); delay(0.1) } 'click $1,$2'"
}
shot() { screencapture -x "$w/s.png" && sips -Z 900 -s format jpeg -s formatOptions 35 "$w/s.png" --out "$w/s.jpg" >/dev/null && { echo "IMG $1 $(base64 < "$w/s.jpg" | tr -d '\n')"; } ; }
check() { if [ "$2" = "$3" ]; then echo "OK    $1"; else echo "NG    $1 : expected \"$3\", got \"$2\""; fails=$((fails + 1)); fi; }
serve() { node "$here/server.cjs" "$1" $port ${2:+"$2"} > "$w/log" 2>&1 & srv=$!; sleep 1; }
unserve() { kill "$srv" 2>/dev/null; wait "$srv" 2>/dev/null; cut -c1-200 "$w/log"; }
visit() { # arguments: BROWSER URL. Waits for the password field
  pid=""
  if [ "$1" = Safari ]; then lim 20 open -a Safari "$2"
  else "/Applications/$1.app/Contents/MacOS/$1" --no-first-run --no-default-browser-check --use-mock-keychain --user-data-dir="$w/chrome" "$2" >/dev/null 2>&1 & pid=$!; fi
  for _ in $(seq 40); do grep -q 'page  input' "$w/log" && break; sleep 0.5; done
}
leave() { if [ -n "$pid" ]; then kill "$pid"; wait "$pid" 2>/dev/null; else lim 15 osascript -e 'tell application "Safari" to quit'; fi; sleep 2; }
keys() { sed -n 's/.*page clipboard-keys=\([a-z]*\).*/\1/p' "$w/log" | tail -1; }
base="http://127.0.0.1:$port/vnc.html?autoconnect=1&resize=scale"
for app in Safari "Google Chrome"; do
  echo "######## $app: open the old version, then the new one"
  serve "$w/old"; visit "$app" "$base"; echo "old version: copy and paste=$(keys)"; leave; unserve > /dev/null
  serve "$n"; visit "$app" "$base"; echo "new version, same address, told nothing (before the fix): copy and paste=$(keys)"; leave; unserve > /dev/null
  serve "$n" no-store; visit "$app" "$base&t=$(date +%s)"
  check "$app: the new screen appears even if the old version was opened before" "$(keys)" true

  key "set frontmost of process \"$app\" to true"; sleep 1
  # shellcheck disable=SC2046
  click $(sed -n 's/.*page  input //p' "$w/log" | tail -1); sleep 1; key 'keystroke "x"'; sleep 0.5; key 'key code 36'
  for _ in $(seq 10); do grep -q '|HELLO-FROM-BOX' "$w/log" && break; sleep 1; done; sleep 1
  click 512 500; sleep 1
  printf BEFORE | pbcopy; echo "-- Cmd+C" >> "$w/log"; cmd 8; sleep 1
  shot "$app-copied"; check "$app: Cmd+C puts the box's text on the Mac" "$(pbpaste)" HELLO-FROM-BOX
  printf FROM-MAC | pbcopy; echo "-- Cmd+V" >> "$w/log"; cmd 9; sleep 1.5
  check "$app: Cmd+V puts the Mac's text into the box" "$(sed -n 's/.*box   clipboard //p' "$w/log" | tail -1)" '"FROM-MAC"'
  # Once more right away (does cleaning up after the first get in the way of the next?)
  printf AGAIN | pbcopy; cmd 9; sleep 1.5
  check "$app: a second Cmd+V gets into the box too" "$(sed -n 's/.*box   clipboard //p' "$w/log" | tail -1)" '"AGAIN"'
  cmd 8; sleep 1.5; check "$app: a second Cmd+C gets onto the Mac too" "$(pbpaste)" HELLO-FROM-BOX
  grep -q 'keydown Meta' "$w/log" && echo "OK    $app: the press of Cmd alone arrives too, as with real fingers" || { echo "NG    $app: the press of Cmd alone does not arrive (unlike the real thing)"; fails=$((fails + 1)); }
  leave; unserve
done
echo "== NG: $fails"; [ "$fails" = 0 ]
