#!/bin/bash
# Tests that a research box cannot reach "devices on the home LAN that have global addresses", also after moving to
# another network, and that nothing goes out to the internet over IPv6 either (only with --ipv6).
# In IPv6, devices on a home LAN usually have global addresses, so blocking private addresses is not enough.
# Makes the "devices" with network namespaces, so it needs root and Docker (used in CI). The IPv6 part runs only if
# IPv6 is on in Docker's default network ("ipv6": true and "fixed-cidr-v6" in daemon.json)
#   sudo tests/lan.sh
# Prints the results as "OK/NG/SKIP ..." lines. Exits with 1 if there is any NG
set -uo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
S="${SANDUX_BIN:-$here/cli/target/release/sandux}"; [ -x "$S" ] || { echo "there is no $S (see docs/development.md)"; exit 2; }
export SANDUX_NO_OPEN=1 SANDUX_BACKEND=docker
XDG_STATE_HOME=$(mktemp -d); export XDG_STATE_HOME
fails=0
ok() { echo "OK    $*"; }
ng() { echo "NG    $*"; fails=$((fails + 1)); }
box=sandux-lantest ns=sandux-nas
cleanup() {
  "$S" reset lantest >/dev/null 2>&1; "$S" reset lantest6 >/dev/null 2>&1; docker rm -f sandux-control >/dev/null 2>&1
  ip netns pids $ns 2>/dev/null | xargs -r kill 2>/dev/null; ip netns del $ns 2>/dev/null; ip link del sdxlan0 2>/dev/null
  rm -rf "$XDG_STATE_HOME"
}
trap cleanup EXIT

# These ranges really exist, so during the test this machine cannot reach the real ones
# IPv6 uses a different /48 for each number (2a00:1234:567N::/48). Another part of the same /48 (:ff::) is behind the device
addrs() {  # addrs add|del N : host side .1 / ::1, device side .50 / ::50
  ip addr "$1" "45.67.$2.1/24" dev sdxlan0; ip -n $ns addr "$1" "45.67.$2.50/24" dev sdxlan1
  [ -z "$v6" ] || {
    ip addr "$1" "2a00:1234:567$2:1::1/64" dev sdxlan0 nodad; ip -n $ns addr "$1" "2a00:1234:567$2:1::50/64" dev sdxlan1 nodad
    ip -n $ns addr "$1" "2a00:1234:567$2:ff::1/128" dev lo
    [ "$1" = del ] || ip -6 route replace "2a00:1234:567$2:ff::/64" via "2a00:1234:567$2:1::50"; }
  # An IPv6 address outside the LAN (stands for the internet). It sits on the device's lo, and is reached through it
  [ "$1" = del ] || [ -z "$v6" ] || ip -6 route replace 2a00:1234:9999::/64 via "2a00:1234:567$2:1::50"
  [ "$1" = del ] || ip -n $ns route replace default via "45.67.$2.1"
  [ "$1" = del ] || [ -z "$v6" ] || ip -n $ns -6 route replace default via "2a00:1234:567$2:1::1"
}
v6=""
[ "$(docker network inspect bridge --format '{{.EnableIPv6}}')" = true ] && v6=1 || echo "SKIP  IPv6 (it is off in Docker's default network)"
ip netns add $ns && ip link add sdxlan0 type veth peer name sdxlan1 && ip link set sdxlan1 netns $ns || { ng "cannot make the test network"; exit 1; }
ip link set sdxlan0 up; ip -n $ns link set sdxlan1 up; ip -n $ns link set lo up
[ -z "$v6" ] || ip -n $ns addr add 2a00:1234:9999::1/128 dev lo
addrs add 1
www=$(mktemp -d)
ip netns exec $ns python3 -m http.server 80 --bind 0.0.0.0 --directory "$www" >/dev/null 2>&1 &
[ -z "$v6" ] || { ip netns exec $ns python3 -c 'import http.server, socket
class S(http.server.HTTPServer): address_family = socket.AF_INET6
class H(http.server.BaseHTTPRequestHandler): pass
s = S(("::", 8080), H); s.serve_forever()' >/dev/null 2>&1 & }
sleep 2

reach() {  # reach BOX ADDRESS PORT
  docker exec --user agent "$1" timeout 3 bash -c "exec 3<>/dev/tcp/$2/$3" 2>/dev/null
}
check() {  # check DESCRIPTION N : the box cannot reach the device on network N, nor this machine
  if reach $box "45.67.$2.50" 80; then ng "$1: the device can be reached over IPv4"; else ok "$1: the device cannot be reached over IPv4"; fi
  [ -z "$v6" ] || if reach $box "2a00:1234:567$2:1::50" 8080; then ng "$1: the device can be reached over IPv6"; else ok "$1: the device cannot be reached over IPv6"; fi
}

# Control experiment: a box without the firewall can reach them
docker run -d --rm --name sandux-control --entrypoint sleep "${SANDUX_IMAGE:-sandux:latest}" 300 >/dev/null
reach sandux-control 45.67.1.50 80 && ok "control: the device can be reached over IPv4" || ng "control: the device cannot be reached over IPv4 (so this tests nothing)"
[ -z "$v6" ] || { reach sandux-control 2a00:1234:5671:1::50 8080 && ok "control: the device can be reached over IPv6" || ng "control: the device cannot be reached over IPv6 (so this tests nothing)"
  reach sandux-control 2a00:1234:5671:ff::1 8080 && ok "control: another part of the same line can be reached over IPv6" || ng "control: another part of the line cannot be reached over IPv6 (so this tests nothing)"
  reach sandux-control 2a00:1234:9999::1 8080 && ok "control: outside the LAN can be reached over IPv6" || ng "control: outside the LAN cannot be reached over IPv6 (so this tests nothing)"; }

"$S" start --name lantest --mode research >/dev/null 2>&1 || ng "cannot start the box"
check "at startup" 1
[ -z "$v6" ] || { reach $box 2a00:1234:9999::1 8080 && ng "it can go outside the LAN over IPv6" || ok "it cannot go outside the LAN over IPv6 either"; }

# A box with --ipv6: it can go out over IPv6, but cannot reach devices on the LAN
if [ -n "$v6" ]; then
  "$S" start --name lantest6 --mode research --ipv6 >/dev/null 2>&1 || ng "cannot start a box with --ipv6"
  reach sandux-lantest6 2a00:1234:9999::1 8080 && ok "--ipv6: outside the LAN can be reached over IPv6" || ng "--ipv6: outside the LAN cannot be reached over IPv6"
  reach sandux-lantest6 2a00:1234:5671:1::50 8080 && ng "--ipv6: the device can be reached over IPv6" || ok "--ipv6: the device cannot be reached over IPv6"
  reach sandux-lantest6 2a00:1234:5671:ff::1 8080 && ng "--ipv6: another part of the same line can be reached" || ok "--ipv6: another part of the same line cannot be reached either"
fi

# Move to another network. It is followed and blocked in the background, without doing anything (checked every 10 seconds)
addrs del 1; addrs add 2
for _ in $(seq 25); do reach $box 45.67.2.50 80 || break; sleep 1; done
check "after moving to another network while running" 2
[ -z "$v6" ] || {
  for _ in $(seq 25); do reach sandux-lantest6 2a00:1234:5672:1::50 8080 || break; sleep 1; done
  reach sandux-lantest6 2a00:1234:5672:1::50 8080 && ng "--ipv6: after moving, the device can be reached over IPv6" || ok "--ipv6: after moving, the device still cannot be reached over IPv6"
  reach sandux-lantest6 2a00:1234:9999::1 8080 && ok "--ipv6: after moving, outside the LAN can still be reached over IPv6" || ng "--ipv6: after moving, outside the LAN cannot be reached over IPv6"; }
"$S" stop lantest >/dev/null 2>&1
addrs del 2; addrs add 3
"$S" start --name lantest >/dev/null 2>&1 || ng "cannot resume the box"
check "after stopping and resuming on another network" 3
reach $box 1.1.1.1 443 && ok "the internet can be reached" || ng "the internet cannot be reached"

rm -rf "$www"
echo "== NG: $fails"
[ "$fails" = 0 ]
