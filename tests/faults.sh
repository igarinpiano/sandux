#!/bin/bash
# Tests for what sandux does when something goes wrong around it: a Docker that does not answer for a moment, a box
# that cannot start, two of them started at once. Runs no boxes: a made-up "docker" answers (needs git and python3; also run on macOS).
# Prints the results as "OK/NG ..." lines. Exits with 1 if there is any NG
set -uo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
B="${SANDUX_TEST_BASH:-bash}"       # to try an old bash
S="${SANDUX_BIN:-$here/bin/sandux}"   # SANDUX_BIN: to try the Rust version (its full path)
t="$(mktemp -d)"
trap 'pkill -f "$t" 2>/dev/null; rm -rf "$t"' EXIT
export HOME="$t/home" SANDUX_BACKEND=docker SANDUX_NO_OPEN=1 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset ANTHROPIC_API_KEY CLAUDE_CODE_OAUTH_TOKEN XDG_DATA_HOME
mkdir "$HOME" "$t/bin"
fails=0
ok() { echo "OK    $*"; }
ng() { echo "NG    $*"; fails=$((fails + 1)); }
check() { local n="$1"; shift; if "$@"; then ok "$n"; else ng "$n"; [ ! -f "$F/out" ] || tail -4 "$F/out" | sed 's/^/      /'; fi; }

sandux() { if [ -n "${SANDUX_BIN:-}" ]; then "$S" "$@"; else "$B" "$S" "$@"; fi; }

# The made-up docker. The files in $F say what happens: up (a box is there), hiccup (the next query fails),
# error (what docker run says when it fails), slow (docker run takes a while), forever (the work in the box never ends),
# old (the image is from before there was an allowlist to change)
cat > "$t/bin/docker" <<'D'
#!/bin/bash
echo "$*" >> "$F/calls"
case "$1" in
  run) [ ! -e "$F/slow" ] || sleep 2
       [ ! -e "$F/error" ] || { cat "$F/error" >&2; exit 125; }; touch "$F/up"
       port="$(printf '%s\n' "$*" | sed 's/.*127\.0\.0\.1:\([0-9]*\):6080.*/\1/')"
       python3 "$T/page.py" "$port" >/dev/null 2>&1 & ;;
  rm) rm -f "$F/up" ;;
  info) cat "$F/size" 2>/dev/null ;;
  container) [ -e "$F/up" ]; exit ;;
  inspect) [ ! -e "$F/hiccup" ] || { rm "$F/hiccup"; exit 1; }; [ ! -e "$F/up" ] || echo true ;;
  exec) case "$*" in
    *"test -x"*/allowlist) [ ! -e "$F/old" ] || exit 1 ;;
    *prepare*) cat >/dev/null; echo 1111111111111111111111111111111111111111 ;;
    *"test -f"*) [ ! -e "$F/forever" ] || exit 1; [ ! -e "$F/ended" ] || exit 0; touch "$F/hiccup" "$F/ended"; exit 1 ;;   # not yet; done the next time
    *"cat >"*) cat >/dev/null ;;
    *"cat "*exit*) echo 0 ;; esac ;;
esac
exit 0
D
chmod +x "$t/bin/docker"; cp "$here/tests/page.py" "$t/"
export PATH="$t/bin:$PATH" T="$t"
fresh() { export F="$t/$1" XDG_STATE_HOME="$t/$1/state"; mkdir -p "$F"; }
repo="$t/repo"; git init -q "$repo"; echo a > "$repo/a"; git -C "$repo" add a
git -C "$repo" -c user.name=t -c user.email=t@example.invalid -c commit.gpgsign=false commit -qm init

echo "### A query that fails once"
fresh follow      # takes a while, so start it first and look at it at the end
sandux start --name follow > "$F/out" 2>&1; touch "$F/hiccup"; follow="$F" since=$SECONDS
fresh run
sandux run --timeout 1 --repo "$repo" --command x > "$F/out" 2>&1
check "run: the work is not thrown away" test "$(cat "$XDG_STATE_HOME"/sandux/runs/*/status)" = "done"

echo "### A box that cannot start"
fresh fail; echo "no such image" > "$F/error"
sandux run --repo "$repo" --command x > "$F/out" 2>&1; rc=$?
check "run: it fails" test $rc != 0
check "run: the copy of the code is not left behind" test -z "$(find "$XDG_STATE_HOME" -name base.tar)"
check "run: its record says that it did not start" test "$(cat "$XDG_STATE_HOME"/sandux/runs/*/status)" = not-started

echo "### Two boxes of the same name"
fresh taken; echo 'Conflict. The container name "/sandux-lab" is already in use by container "abc".' > "$F/error"
sandux start --name lab > "$F/out" 2>&1; rc=$?
check "a box that something else made meanwhile is left alone" test $rc != 0 -a -z "$(grep '^rm -f' "$F/calls")"
fresh twice; touch "$F/slow"
sandux start --name lab > "$F/out1" 2>&1 & first=$!
sleep 0.7; sandux start --name lab > "$F/out" 2>&1; wait $first
pw1="$(sed -n 's/^password: //p' "$F/out1")"
check "started twice at once: only one box is made" test "$(grep -c '^run ' "$F/calls")" = 1
check "started twice at once: both show the same password" test -n "$pw1" -a "$pw1" = "$(sed -n 's/^password: //p' "$F/out")"
check "no lock is left behind" test -z "$(find "$XDG_STATE_HOME" -name '*.lock')"
fresh killed; mkdir -p "$XDG_STATE_HOME/sandux"; echo 99999999 > "$XDG_STATE_HOME/sandux/sandux-lab.lock"
sandux start --name lab > "$F/out" 2>&1; rc=$?
check "a lock left by one that was killed does not matter" test $rc = 0

echo "### Options"
fresh options
for bad in https://example.com/ 'a b*' '*' example.com:443 ../x; do
  sandux start --allow "$bad" > "$F/out" 2>&1; rc=$?
  check "--allow '$bad' is refused before anything starts" test $rc != 0 -a -z "$(grep '^run ' "$F/calls" 2>/dev/null)"
done
sandux start --name good --allow 'example.com,.example.org, *.example.net' > "$F/out" 2>&1
check "--allow takes hosts, .hosts and *.hosts" grep -q 'SANDUX_ALLOW=example.com,.example.org' "$F/calls"
ANTHROPIC_API_KEY=other sandux start --name good > "$F/out" 2>&1
check "a named box says when it keeps an older key" grep -q 'keeps the key' "$F/out"
sandux start --name good > "$F/out" 2>&1
check "and says nothing without a key" test -z "$(grep 'keeps the key' "$F/out")"
sandux test-net --lan > "$F/out" 2>&1
check "--lan without a value says so" grep -q 'needs a value' "$F/out"

echo "### Ctrl-C and a closed terminal"
# typed WHEN KEYS... -- ARGUMENTS... : runs sandux in a terminal, and types KEYS (^C, or "hangup" to close it) each time
# after the text WHEN has come. Prints the exit code
cat > "$t/typed.py" <<'P'
import os, pty, select, signal, sys, time
end = sys.argv.index("--")
steps, command = list(zip(sys.argv[1:end:2], sys.argv[2:end:2])), sys.argv[end + 1:]
pid, terminal = pty.fork()
if pid == 0:
    for s in signal.SIGINT, signal.SIGTERM, signal.SIGHUP:      # they are turned off when these tests run in the background
        signal.signal(s, signal.SIG_IGN if os.environ.get("NOHUP") and s == signal.SIGHUP else signal.SIG_DFL)
    os.execvp(command[0], command)
seen, log, limit = b"", open(os.environ["F"] + "/out", "wb"), time.time() + 40
while time.time() < limit:
    if terminal is not None and select.select([terminal], [], [], 0.1)[0]:
        try:
            data = os.read(terminal, 65536)
        except OSError:
            data = b""
        if not data:
            break
        seen += data; log.write(data); log.flush()
    while terminal is not None and steps and steps[0][0].encode() in seen:
        seen = seen.split(steps[0][0].encode(), 1)[1]
        time.sleep(0.3)
        if steps.pop(0)[1] == "hangup":
            os.close(terminal); terminal = None
        else:
            os.write(terminal, b"\x03")
    if terminal is None:
        break
while time.time() < limit:
    done, status = os.waitpid(pid, os.WNOHANG)
    if done:
        print(os.waitstatus_to_exitcode(status)); sys.exit()
    time.sleep(0.1)
os.kill(pid, 9); print("it did not end")
P
typed() {
  local a args=()
  for a; do
    if [ "$a" != SANDUX ]; then args+=("$a"); elif [ -n "${SANDUX_BIN:-}" ]; then args+=("$S"); else args+=("$B" "$S"); fi
  done
  python3 "$t/typed.py" "${args[@]}"
}
status() { cat "$XDG_STATE_HOME"/sandux/runs/*/status; }
fresh stop; touch "$F/forever"; rc=$(typed "is working in" ^C -- SANDUX run --repo "$repo" --command x)
check "Ctrl-C during a run stops the work and takes what is there" test "$rc $(status)" = "0 interrupted" -a ! -e "$F/up"
fresh discard; touch "$F/forever"; rc=$(typed "is working in" ^C "stopping the work" ^C -- SANDUX run --repo "$repo" --command x)
check "Ctrl-C again discards it, and leaves no box ($rc)" test "$rc" = 130 -a ! -e "$F/up"
fresh early; touch "$F/slow"; rc=$(typed "starting sandux-" ^C -- SANDUX run --repo "$repo" --command x)
check "Ctrl-C while the box starts leaves no box and no copy ($rc)" test "$rc $(status)" = "130 not-started" -a ! -e "$F/up" -a -z "$(find "$XDG_STATE_HOME" -name base.tar -o -name vnc-password)"
fresh hangup; touch "$F/forever"; rc=$(typed "is working in" hangup -- SANDUX run --repo "$repo" --command x)
check "when the terminal is closed, it takes what is there, and leaves no box ($rc)" test "$(status)" = interrupted -a ! -e "$F/up"
fresh nohup; touch "$F/forever"; (sleep 4; rm "$F/forever") & NOHUP=1 typed "is working in" hangup -- SANDUX run --repo "$repo" --command x >/dev/null
check "but not with nohup: the work goes on to its end ($(status))" test "$(status)" = "done" -a ! -e "$F/up"
fresh question; mkdir -p "$XDG_STATE_HOME/sandux/runs/1"; rc=$(typed "[y/N]" ^C -- SANDUX uninstall)
check "Ctrl-C at a question is a no ($rc)" test "$rc" != 0 -a -d "$XDG_STATE_HOME/sandux/runs/1"

echo "### An old image, and a network that is not all there"
fresh old; touch "$F/old"; sandux start --name old > "$F/out" 2>&1; sandux allow old example.com > "$F/out" 2>&1; rc=$?
check "allow says how to get a box that can do it" test $rc != 0 -a -n "$(grep 'sandux pull, and sandux reset old' "$F/out")"
mkdir "$t/net"; printf '#!/bin/sh\ncase "$*" in *"$ANSWERS"*) exit 0;; esac; exit 124\n' > "$t/net/timeout"
printf '#!/bin/sh\necho default via fe80::1\n' > "$t/net/ip"; printf '#!/bin/sh\n' > "$t/net/getent"; chmod +x "$t/net"/*
nettest() { ANSWERS="$1" PATH="$t/net:$PATH" "$B" "$here/image/sandux/nettest" --mode "$2" --open 192.0.2.1:80 --open '[2001:db8::1]:80' > "$F/out" 2>&1; }
nettest 192.0.2.1 none; rc=$?
check "test-net, without the firewall: an IPv6 address that does not answer is not held against it" test $rc = 0 -a -n "$(grep '^SKIP .*2001:db8::1' "$F/out")"
nettest 2001:db8::1 none; rc=$?
check "an IPv4 address that does not answer is" test $rc = 1 -a -n "$(grep '^NG .*192.0.2.1' "$F/out")"

echo "### Other machines"
fresh vm; echo "2 2000000000" > "$F/size"
sandux start --name vm > "$F/out" 2>&1
check "a box gets no more CPUs than Docker's virtual machine has" grep -q -- '--cpus 2 ' "$F/calls"
check "it says when that has too little memory" grep -q 'only 2000 MB' "$F/out"
fresh big; echo "64 64000000000" > "$F/size"; sandux start --name big > "$F/out" 2>&1
check "with enough, a box gets the usual 4, and nothing is said" test -n "$(grep -- '--cpus 4 ' "$F/calls")" -a -z "$(grep 'MB of memory' "$F/out")"
mkdir "$t/wsl"; printf '#!/bin/sh\nprintf "%%s|" "$@" > "$F/opened"\nexit 1\n' > "$t/wsl/rundll32.exe"; chmod +x "$t/wsl/rundll32.exe"
(unset SANDUX_NO_OPEN; WSL_DISTRO_NAME=Ubuntu PATH="$t/wsl:$PATH" sandux view big > "$F/out" 2>&1); rc=$?
check "in WSL, the screen opens in the browser on Windows" test $rc = 0 -a "$(cat "$F/opened")" = "url.dll,FileProtocolHandler|$(sed -n 's/^screen:   //p' "$F/out")|"

echo "### This machine's addresses"
cat > "$t/wsl/ipconfig.exe" <<'I'
#!/bin/sh
printf 'Windows IP \\215\\\\\\220\\254\r\n\r\n   IPv6 Address. . . . : 2001:db8:1:2:3:4:5:6\r\n   Link-local. . . : fe80::1%%4\r\n'
printf '   IPv4 \\203A\\203h : 203.0.113.77\r\n   Subnet . . . : 255.255.255.0\r\n   Gateway . . . : 203.0.113.1\r\n'
I
chmod +x "$t/wsl/ipconfig.exe"
fresh wsl; WSL_DISTRO_NAME=Ubuntu PATH="$t/wsl:$PATH" sandux start --name wsl > "$F/out" 2>&1
all="$(sed -n 's/^run .*SANDUX_HOST_ADDRS=\([^-]*\) --.*/\1/p' "$F/calls")"
check "in WSL, those of Windows are blocked too ($all)" test -n "$(echo " $all" | grep ' 2001:db8:1:2:3:4:5:6/48 ' | grep ' 203.0.113.77/32 ' | grep ' 203.0.113.1/32 ')" -a -z "$(echo "$all" | grep '255\.\|fe80')"
if [ -z "${SANDUX_BIN:-}" ]; then     # the Rust version asks the system itself, not ifconfig
  sed -n '/^host_nets() {/,/^}/p; /^in_wsl() {/p; /^windows_program() {/,/^}/p' "$S" > "$t/host_nets.sh"; mkdir "$t/busybox"
  printf '#!/bin/sh\necho "eth0  Link encap:Ethernet"\necho "  inet addr:203.0.113.9  Bcast:203.0.113.255  Mask:255.255.255.0"\necho "  inet6 addr: 2001:db8::1/64 Scope:Global"\n' > "$t/busybox/ifconfig"
  chmod +x "$t/busybox/ifconfig"
  out="$(PATH="$t/busybox:$PATH" "$B" -c '. "$1"; host_nets' - "$t/host_nets.sh")"
  check "nothing broken comes out of BusyBox, which writes them differently ($out)" test -z "$(printf '%s' "$out" | grep 'addr')"
  own="$(WSL_DISTRO_NAME=Ubuntu PATH="$t/wsl:$PATH" "$B" -c '. "$1"; host_nets own' - "$t/host_nets.sh")"
  check "but those of Windows are not taken for addresses of Linux ($own)" test -z "$(echo "$own" | grep '203\.\|2001:db8:1:')"
fi

F="$follow"; rest=$((14 - SECONDS + since)); [ $rest -le 0 ] || sleep $rest
watched() { pgrep -f "$S (start --name follow|__follow sandux-follow)" >/dev/null; }
check "a box is still watched for a change of network after a failed query" watched
rm -f "$F/up"

echo "== NG: $fails"
[ "$fails" = 0 ]
