#!/bin/bash
# Opens the screen of a real box through sandux share in a real browser, as on a phone and on another computer. In place of a
# tunnel there is one of our own, which does what they all do: https outside, http to the gate.
# Needs an image, openssl, node and playwright-core (npm ci --prefix tests). PW_CHANNEL=chrome uses the installed Chrome, and
# PW_EXECUTABLE any other
# Prints the results as "OK/NG ..." lines. Exits with 1 if there is any NG
set -uo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
S="${SANDUX_BIN:-$here/cli/target/release/sandux}"; [ -x "$S" ] || { echo "there is no $S (see docs/development.md)"; exit 2; }
export SANDUX_NO_OPEN=1 SANDUX_BACKEND="${SANDUX_BACKEND:-docker}"
t="$(mktemp -d)"; export XDG_STATE_HOME="$t"
trap 'kill $share 2>/dev/null; "$S" reset share-test >/dev/null 2>&1; rm -rf "$t"' EXIT
share=""
"$S" start --name share-test >/dev/null 2>&1 || { echo "NG    cannot start the box"; exit 1; }
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -keyout "$t/key" -out "$t/cert" -days 2 -subj /CN=box.test 2>/dev/null
port=7411
"$S" share share-test --port $port --url https://box.test:7412 > "$t/log" 2>&1 & share=$!
for _ in $(seq 50); do grep -q '^code: ' "$t/log" && break; sleep 0.2; done
sed 's/#code=.*/#code=.../; s/^code: .*/code: .../' "$t/log"
code="$(sed -n 's/^code: *\([^ ]*\).*/\1/p' "$t/log")"
node "$here/tests/share-browser.cjs" "$t" $port 7412 "$code" "${1:-}"; rc=$?
grep -q 'somebody entered the code' "$t/log" && echo "OK    the terminal tells who came" || { echo "NG    the terminal says nothing"; rc=1; }
exit $rc
