#!/bin/bash
# 「グローバルアドレスを持つ家庭内LANの機器」に、調査モードの箱から届かないことを確かめる。別のネットワークに
# 移ったあとも同じ。IPv6 では、インターネットにも出ない（--ipv6 を付けたときだけ出る）ことも確かめる。
# 家庭内LANの機器は、IPv6 ではふつうグローバルアドレスを持つ。プライベートなアドレスを塞ぐだけでは足りない。
# ネットワーク名前空間で「機器」を作るので、root と Docker が要る（CI で使う）。IPv6 の部分は、Docker の
# 既定のネットワークで IPv6 が有効なときだけ試す（daemon.json に "ipv6": true と "fixed-cidr-v6"）
#   sudo tests/lan.sh
# 結果は「OK/NG/SKIP ...」の行で出す。NG があれば終了コード 1
set -uo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
S="$here/bin/sandux"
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

# 実在しない範囲ではないので、テストの間だけ、この機械からその範囲には出られなくなる
# IPv6 は番号ごとに別の /48（2a00:1234:567番号::/48）。同じ /48 の別の区画（:ff::）にも、機器を通って届く
addrs() {  # addrs add|del 番号 : ホスト側 .1 / ::1、機器側 .50 / ::50
  ip addr "$1" "45.67.$2.1/24" dev sdxlan0; ip -n $ns addr "$1" "45.67.$2.50/24" dev sdxlan1
  [ -z "$v6" ] || {
    ip addr "$1" "2a00:1234:567$2:1::1/64" dev sdxlan0 nodad; ip -n $ns addr "$1" "2a00:1234:567$2:1::50/64" dev sdxlan1 nodad
    ip -n $ns addr "$1" "2a00:1234:567$2:ff::1/128" dev lo
    [ "$1" = del ] || ip -6 route replace "2a00:1234:567$2:ff::/64" via "2a00:1234:567$2:1::50"; }
  # LAN の外（インターネットの代わり）の IPv6 アドレス。機器の lo に付け、機器を通って届くようにする
  [ "$1" = del ] || [ -z "$v6" ] || ip -6 route replace 2a00:1234:9999::/64 via "2a00:1234:567$2:1::50"
  [ "$1" = del ] || ip -n $ns route replace default via "45.67.$2.1"
  [ "$1" = del ] || [ -z "$v6" ] || ip -n $ns -6 route replace default via "2a00:1234:567$2:1::1"
}
v6=""
[ "$(docker network inspect bridge --format '{{.EnableIPv6}}')" = true ] && v6=1 || echo "SKIP  IPv6（Docker の既定のネットワークで IPv6 が無効）"
ip netns add $ns && ip link add sdxlan0 type veth peer name sdxlan1 && ip link set sdxlan1 netns $ns || { ng "試験用のネットワークを作れない"; exit 1; }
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

reach() {  # reach 箱 アドレス ポート
  docker exec --user agent "$1" timeout 3 bash -c "exec 3<>/dev/tcp/$2/$3" 2>/dev/null
}
check() {  # check 説明 番号 : 番号のネットワークの機器とこの機械に、箱から届かない
  if reach $box "45.67.$2.50" 80; then ng "$1: 機器の IPv4 に届いてしまった"; else ok "$1: 機器の IPv4 には届かない"; fi
  [ -z "$v6" ] || if reach $box "2a00:1234:567$2:1::50" 8080; then ng "$1: 機器の IPv6 に届いてしまった"; else ok "$1: 機器の IPv6 には届かない"; fi
}

# 対照実験: ファイアウォールなしの箱からは届く
docker run -d --rm --name sandux-control --entrypoint sleep "${SANDUX_IMAGE:-sandux:latest}" 300 >/dev/null
reach sandux-control 45.67.1.50 80 && ok "対照: 機器の IPv4 に届く" || ng "対照: 機器の IPv4 に届かない（試験になっていない）"
[ -z "$v6" ] || { reach sandux-control 2a00:1234:5671:1::50 8080 && ok "対照: 機器の IPv6 に届く" || ng "対照: 機器の IPv6 に届かない（試験になっていない）"
  reach sandux-control 2a00:1234:5671:ff::1 8080 && ok "対照: 同じ回線の別の区画の IPv6 に届く" || ng "対照: 別の区画の IPv6 に届かない（試験になっていない）"
  reach sandux-control 2a00:1234:9999::1 8080 && ok "対照: LAN の外の IPv6 に届く" || ng "対照: LAN の外の IPv6 に届かない（試験になっていない）"; }

"$S" start --name lantest --mode research >/dev/null 2>&1 || ng "箱を起動できない"
check "起動したとき" 1
[ -z "$v6" ] || { reach $box 2a00:1234:9999::1 8080 && ng "IPv6 で LAN の外に出られてしまった" || ok "IPv6 では LAN の外にも出られない"; }

# --ipv6 の箱: IPv6 で外に出られるが、LAN の機器には届かない
if [ -n "$v6" ]; then
  "$S" start --name lantest6 --mode research --ipv6 >/dev/null 2>&1 || ng "--ipv6 の箱を起動できない"
  reach sandux-lantest6 2a00:1234:9999::1 8080 && ok "--ipv6: LAN の外の IPv6 に届く" || ng "--ipv6: LAN の外の IPv6 に届かない"
  reach sandux-lantest6 2a00:1234:5671:1::50 8080 && ng "--ipv6: 機器の IPv6 に届いてしまった" || ok "--ipv6: 機器の IPv6 には届かない"
  reach sandux-lantest6 2a00:1234:5671:ff::1 8080 && ng "--ipv6: 同じ回線の別の区画に届いてしまった" || ok "--ipv6: 同じ回線の別の区画にも届かない"
fi

# 別のネットワークに移る。何もしなくても、裏で追いかけて塞ぐ（10秒ごとに見る）
addrs del 1; addrs add 2
for _ in $(seq 25); do reach $box 45.67.2.50 80 || break; sleep 1; done
check "動いたまま別のネットワークに移ったあと" 2
[ -z "$v6" ] || {
  for _ in $(seq 25); do reach sandux-lantest6 2a00:1234:5672:1::50 8080 || break; sleep 1; done
  reach sandux-lantest6 2a00:1234:5672:1::50 8080 && ng "--ipv6: 移ったあと、機器の IPv6 に届いてしまった" || ok "--ipv6: 移ったあとも、機器の IPv6 には届かない"
  reach sandux-lantest6 2a00:1234:9999::1 8080 && ok "--ipv6: 移ったあとも、LAN の外の IPv6 に届く" || ng "--ipv6: 移ったあと、LAN の外の IPv6 に届かない"; }
"$S" stop lantest >/dev/null 2>&1
addrs del 2; addrs add 3
"$S" start --name lantest >/dev/null 2>&1 || ng "箱を再開できない"
check "止めて別のネットワークで再開したあと" 3
reach $box 1.1.1.1 443 && ok "インターネットには届く" || ng "インターネットに届かない"

rm -rf "$www"
echo "== NG: $fails"
[ "$fails" = 0 ]
