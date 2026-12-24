#!/bin/bash
# Sets up Docker in a fresh Ubuntu in WSL, and runs the tests there as an ordinary user (for .github/workflows/platforms.yml).
#   wsl -d Ubuntu-24.04 -u root -- bash tests/wsl.sh setup      Docker, and a user "tester" with a copy of this repository
#   wsl -d Ubuntu-24.04 -u root -- bash tests/wsl.sh test       build, smoke.sh and test-net
#   wsl -d Ubuntu-24.04 -u root -- bash tests/wsl.sh screen     start a box and print the address of its screen
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
as_tester() { su - tester -c "cd ~/sandux && export SANDUX_NO_OPEN=1 WSL_DISTRO_NAME='${WSL_DISTRO_NAME:-}' && $1"; }
case "${1:-}" in
  setup)
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq docker.io docker-buildx git curl jq python3 procps >/dev/null
    systemctl is-system-running --wait || true
    systemctl start docker && docker version --format 'Docker {{.Server.Version}}'
    useradd -m -s /bin/bash -G docker tester
    cp -R "$here" /home/tester/sandux && chown -R tester: /home/tester/sandux ;;
  test)
    as_tester 'uname -r; ip -o -4 addr show; bin/sandux build' | tail -20
    rc=0
    as_tester 'tests/smoke.sh' || rc=1
    as_tester 'bin/sandux test-net' || rc=1
    exit $rc ;;
  screen) as_tester 'bin/sandux start --name screen' | sed -n 's/^screen: *//p' ;;
  *) sed -n '2,7p' "$0"; exit 2 ;;
esac
