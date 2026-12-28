#!/bin/bash
# Files in the box's browser, for a person and for Claude Code: browser.sh docker|podman BOX (called by smoke.sh).
# Playwright runs the browser, and would keep the file dialog and the downloads to itself (image/sandux/browser-files.js)
set -uo pipefail
cli="$1" box="$2"
fails=0
ok() { echo "OK    browser: $*"; }
ng() { echo "NG    browser: $*"; fails=$((fails + 1)); }
check() { local n="$1"; shift; if "$@"; then ok "$n"; else ng "$n"; fi; }
ex() { "$cli" exec --user agent -w /work "$box" "$@"; }
pw() { ex timeout 60 playwright-cli "$@" 2>&1; }
eventually() { local _; for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do "$@" && return; sleep 0.6; done; return 1; }

"$cli" exec -i --user agent "$box" sh -c 'mkdir -p /tmp/b && cat > /tmp/b/index.html && echo hello > /work/given.txt &&
  mkdir -p /work/given/sub && echo a > /work/given/a.txt && echo b > /work/given/sub/b.txt' <<'P'
<!doctype html><title>files</title><style>body>*{display:block;margin:20px;font-size:24px}</style>
<input type=file id=file onchange="said.textContent = 'got ' + this.files[0].name">
<input type=file webkitdirectory id=folder onchange="said.textContent = 'got ' + [...this.files].map(f => f.webkitRelativePath).sort()">
<a id=link href="data:application/octet-stream,hello" download="made here.txt">download</a><p id=said></p>
P
"$cli" exec -d --user agent "$box" python3 -m http.server --bind 127.0.0.1 -d /tmp/b 8002; sleep 1      # (desktop.py has 8001)
v="$(pw open http://localhost:8002/)"
[ "$(pw --raw eval document.title)" = '"files"' ] || { ng "the page for this test does not open: $v"; echo "== NG: $fails"; exit 1; }
said() { [ "$(pw --raw eval 'said.textContent')" = "\"$1\"" ]; }
dialog() { ex wmctrl -l | grep -q " $1\$"; }
no_dialog() { ! dialog "Open File"; }
# With the mouse of the desktop, as a person does. The page knows where on the screen its elements are
press() {
  local at; read -r -a at <<< "$(pw --raw eval "(() => { const r = $1.getBoundingClientRect(); return (screenX + r.x + 30) + ' ' + (screenY + outerHeight - innerHeight + r.y + 10) })()" | tr -d '"')"
  sleep 0.5; ex xdotool mousemove "${at[@]}" click 1
}

press file; check "the dialog opens for a person" eventually dialog "Open File"
v="$(pw snapshot)"; check "meanwhile, Claude's commands go on" test -z "$(printf '%s\n' "$v" | grep '^### Error')"
ex xdotool type --delay 50 /work/given.txt; sleep 2
# The Open button, at the bottom right. (Within the window: xdotool is off by the title bar when it says where a window is)
eval "$(ex xdotool search --name '^Open File$' getwindowgeometry --shell | grep '^[A-Z]*=[0-9]*$')"
ex xdotool mousemove --window "${WINDOW:-0}" "$((${WIDTH:-99} - 50))" "$((${HEIGHT:-99} - 25))" click 1
check "what the person chooses arrives" eventually said "got given.txt"
eventually no_dialog || ex xdotool key Escape
press folder; check "and the one for a folder" eventually dialog "Select Folder to Upload"
ex xdotool key Escape; sleep 1

pw reload >/dev/null
v="$(pw click '#file')"; check "Claude's click opens no dialog" no_dialog
check "and it is told to upload" test -n "$(printf '%s\n' "$v" | grep 'File chooser')"
pw upload /work/given.txt >/dev/null; check "what Claude uploads arrives" said "got given.txt"

pw click '#folder' >/dev/null; pw upload /work/given >/dev/null
check "and a folder, with what is in the folders in it" said "got given/a.txt,given/sub/b.txt"

press link; press link
two() { [ "$(ex sh -c 'cd ~/Downloads && cat "made here.txt" "made here (1).txt"' 2>/dev/null)" = hellohello ]; }
check "a person's downloads are in ~/Downloads, under their own names" eventually two
v="$(pw click '#link')"; sleep 1
check "Claude's are where it expects them" test -n "$(printf '%s\n' "$v" | grep 'Downloaded file made here.txt')" -a "$(ex sh -c 'ls ~/Downloads | wc -l')" = 2
pw close >/dev/null
echo "== NG: $fails"
[ "$fails" = 0 ]
