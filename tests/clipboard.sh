#!/bin/bash
# Tests the copy and paste keys of the screen (noVNC) in a real browser, to notice if a new noVNC breaks them.
# Needs node and playwright (or playwright-core and Chrome). PW_CHANNEL=chrome uses the installed Chrome
# Prints the results as "OK/NG ..." lines. Exits with 1 if there is any NG
set -uo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
S="${SANDUX_BIN:-$here/cli/target/release/sandux}"; [ -x "$S" ] || { echo "there is no $S (see docs/development.md)"; exit 2; }
export SANDUX_NO_OPEN=1 SANDUX_BACKEND="${SANDUX_BACKEND:-docker}"
XDG_STATE_HOME=$(mktemp -d); export XDG_STATE_HOME
trap '"$S" reset clip-mac >/dev/null 2>&1; "$S" reset clip-other >/dev/null 2>&1; rm -rf "$XDG_STATE_HOME"' EXIT
fails=0
for mode in mac other; do
  "$S" start --name "clip-$mode" >/dev/null 2>&1 || { echo "NG    $mode: cannot start the box"; fails=$((fails + 1)); continue; }
  d="$XDG_STATE_HOME/sandux/sandux-clip-$mode"
  node "$here/tests/clipboard.cjs" "http://127.0.0.1:$(cat "$d/port")/vnc.html?autoconnect=1&resize=scale" \
    "$(cat "$d/vnc-password")" "$mode" "sandux-clip-$mode" || fails=$((fails + 1))
done
echo "== NG: $fails"
[ "$fails" = 0 ]
