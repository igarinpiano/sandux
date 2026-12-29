#!/bin/bash
# The basics, on any machine and with anything that runs boxes: a box starts, can be used, and is cut off.
# Needs an image (sandux pull or build), and nothing that is only there on Linux. smoke.sh tests far more, but only runs
# there. Takes about 3 minutes.
#   tests/basic.sh             everything
#   tests/basic.sh --no-net    without sandux test-net at the end
# Prints the results as "OK/NG ..." lines. Exits with 1 if there is any NG
set -uo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
S="${SANDUX_BIN:-$here/cli/target/release/sandux}"; [ -x "$S" ] || { echo "there is no $S (see docs/development.md)"; exit 2; }
export SANDUX_NO_OPEN=1
name="basic$$"; box="sandux-$name"
t="$(cd "$(mktemp -d)" && pwd -P)"
fails=0
show() { sed 's/^password:.*/password: (hidden)/; s/^/      /'; }
ok() { echo "OK    $*"; }
ng() { echo "NG    $*"; fails=$((fails + 1)); }
check() { local n="$1"; shift; if "$@"; then ok "$n"; else ng "$n"; tail -14 "$t/out" 2>/dev/null | show; fi; }
# What sandux itself would use
case "${SANDUX_BACKEND:-}" in
  ?*) backend="$SANDUX_BACKEND" ;;
  *) if [ "$(uname -s)" = Darwin ] && command -v container >/dev/null 2>&1; then backend=apple
     elif command -v docker >/dev/null 2>&1; then backend=docker; else backend=podman; fi ;;
esac
cli="$backend"; [ "$backend" != apple ] || cli=container
ex() { "$cli" exec --user agent "$box" "$@"; }
others="$("$S" list | awk '{print $1}' | sort)"        # boxes that are none of this test's business
trap '"$S" reset "$name" >/dev/null 2>&1; rm -rf "$t"' EXIT
echo "### $(uname -srm), $backend: $("$cli" --version 2>/dev/null | head -1), bash $BASH_VERSION"

echo "### A box"
"$S" start --name "$name" > "$t/out" 2>&1; rc=$?; show < "$t/out"
check "it starts" test $rc = 0
url="$(sed -n 's/^screen: *//p' "$t/out" | sed 's/?.*//')"
check "its screen answers at $url" test -n "$(curl -fsS --noproxy '*' --max-time 10 "$url" 2>"$t/out" | grep -i novnc | head -1)"
check "list shows it as running" test -n "$("$S" list | grep "^$box .*running")"
check "it is this kind of processor's ($(ex uname -m))" test "$(ex uname -m | sed 's/aarch64/arm64/')" = "$(uname -m | sed 's/aarch64/arm64/')"
check "the time zone is this machine's" test "$(ex date +%z)" = "$(date +%z)"
since=$SECONDS      # the first time can take minutes on a slow machine
ex timeout 240 playwright-cli open https://github.com/ > "$t/out" 2>&1; echo "exit code $?" >> "$t/out"
grep -q 'Page Title' "$t/out" || { ex ps -eo etimes,time,args | grep -i 'chrom\|playwright' | cut -c1-150 | head -8; ex tail -3 /var/log/sandux/proxy.log; } >> "$t/out" 2>&1
check "its browser opens a page ($((SECONDS - since)) s)" grep -q 'Page Title' "$t/out"
if script --version >/dev/null 2>&1; then pty() { script -qec "$1" /dev/null; }; else pty() { script -q /dev/null /bin/sh -c "$1"; }; fi     # Linux / macOS
(sleep 6; ex tmux detach-client -s main >/dev/null 2>&1) & pty "'$S' shell '$name'" </dev/null > "$t/shell" 2>&1; wait
check "shell shows the terminal" test -n "$(LC_ALL=C grep 'sandux box' "$t/shell")"

echo "### Files"
mkdir "$t/in"; echo one > "$t/in/a 日本.sh"; chmod +x "$t/in/a 日本.sh"; ln -s "a 日本.sh" "$t/in/l"
"$S" cp "$t/in" "$name:" > "$t/out" 2>&1; check "cp copies a folder into the box" ex test -x "/work/in/a 日本.sh"
check "with nothing added" test "$(ex ls -A /work/in | wc -l | tr -d ' ')" = 2
ex sh -c 'echo two >> /work/in/l'; "$S" cp "$name:in" "$t/back" > "$t/out" 2>&1
check "and back" test "$(cat "$t/back/l" 2>/dev/null)" = "one
two"

echo "### The allowlist"
reach() { ex curl -s -o /dev/null --max-time 20 -w '%{http_connect}' "https://$1/" 2>/dev/null; }
check "a host that is not on the list is refused" test "$(reach example.com)" = 403
"$S" blocked "$name" > "$t/out" 2>&1; check "blocked lists it" grep -q '  example\.com$' "$t/out"
"$S" allow "$name" example.com > "$t/out" 2>&1; check "allow lets it through" test "$(reach example.com)" = 200

echo "### Stop and resume"
"$S" stop "$name" > "$t/out" 2>&1; "$S" start --name "$name" > "$t/out" 2>&1
check "the files are still there" ex test -e /work/in/l
check "and the allowlist" test "$(reach example.com)" = 200
"$S" reset "$name" > "$t/out" 2>&1; check "reset deletes it" test -z "$("$S" list | grep "^$box ")"

echo "### run, diff, apply"
git init -q "$t/repo"; echo old > "$t/repo/a.txt"; git -C "$t/repo" add a.txt
git -C "$t/repo" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -qm init
"$S" run --repo "$t/repo" --timeout 3 --command 'echo new > a.txt; echo x > b.sh; echo report > ~/out/r.txt' > "$t/out" 2>&1; rc=$?
id="$(sed -n 's/^run: \([0-9-]*\) .*/\1/p' "$t/out")"
check "run ends well" test $rc = 0 -a -n "$id"
check "it warns about the script" grep -q 'shell script: b.sh' "$t/out"
echo y | "$S" apply "$id" > "$t/out" 2>&1; check "apply takes the changes in" test "$(cat "$t/repo/a.txt" "$t/repo/b.sh" 2>/dev/null)" = "new
x"
[ -z "$id" ] || "$S" runs rm "$id" >/dev/null 2>&1
check "no box is left" test "$("$S" list | awk '{print $1}' | sort)" = "$others"

if [ "${1:-}" != --no-net ]; then
  "$S" test-net 2>&1 | tee "$t/net"; [ "${PIPESTATUS[0]}" = 0 ] && ok "test-net" || ng "test-net"
fi
echo "== NG: $fails"
[ "$fails" = 0 ]
