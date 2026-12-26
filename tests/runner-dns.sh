#!/bin/bash
# For GitHub's machines, before tests with Podman. The name server of some of them says that api.github.com is at 127.0.0.2,
# where something on the machine itself passes it on; but in a box, that address is the box. Docker asks the name server
# behind that one. Have Podman do the same on those machines, and leave the others as they are
set -euo pipefail
if ! getent ahostsv4 api.github.com | grep '^127\.'; then echo "names are looked up as usual"; exit 0; fi
behind="$(awk '$1 == "nameserver" {print $2; exit}' /run/systemd/resolve/resolv.conf)"
[ -n "$behind" ] || { echo "no other name server is known"; exit 1; }
mkdir -p "$HOME/.config/containers/containers.conf.d"
printf '[containers]\ndns_servers = ["%s"]\n' "$behind" > "$HOME/.config/containers/containers.conf.d/90-sandux-dns.conf"
echo "Podman asks $behind instead"
