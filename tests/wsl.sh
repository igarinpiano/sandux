#!/bin/bash
# Runs the tests in a fresh Ubuntu in WSL (for .github/workflows/platforms.yml).
#   wsl -d Ubuntu-24.04 -u root -- bash tests/wsl.sh setup       Docker, and a user "tester" with a copy of this repository
#   wsl -d Ubuntu-24.04 -u tester -- bash tests/wsl.sh test      build, smoke.sh and test-net
#   wsl -d Ubuntu-24.04 -u tester -- bash tests/wsl.sh rust      builds the Rust version (cli/), and runs basic.sh with it
#   wsl -d Ubuntu-24.04 -u tester -- bash tests/wsl.sh screen [rust]
#                                                                starts a box, which opens its screen in Windows. Prints
#                                                                the address of the screen, and what is blocked
set -euo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
rust="$HOME/sandux/cli/target/release/sandux"
case "${1:-}" in
  setup)
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq docker.io docker-buildx git curl jq python3 procps gcc libc6-dev >/dev/null
    systemctl is-system-running --wait || true
    systemctl start docker && docker version --format 'Docker {{.Server.Version}}'
    useradd -m -s /bin/bash -G docker tester
    cp -R "$here" /home/tester/sandux && chown -R tester: /home/tester/sandux ;;
  test)
    cd ~/sandux; export SANDUX_NO_OPEN=1
    id; uname -r; ip -o -4 addr show
    bin/sandux build > ~/build.log 2>&1 || { tail -40 ~/build.log; exit 1; }
    rc=0
    tests/smoke.sh || rc=1
    bin/sandux test-net || rc=1
    exit $rc ;;
  rust)
    cd ~/sandux
    curl -fsSL --proto '=https' https://sh.rustup.rs | sh -s -- -y -q --profile minimal
    # shellcheck disable=SC1090,SC1091
    . ~/.cargo/env
    (cd cli && cargo build --release --locked)
    SANDUX_BIN="$rust" tests/basic.sh ;;
  screen)
    cd ~/sandux; name=screen sandux=bin/sandux
    [ "${2:-}" != rust ] || { name=screen-rust; sandux="$rust"; }
    "$sandux" start --name $name | sed -n 's/^screen: */screen /p'
    echo "blocked $(cat ~/.local/state/sandux/sandux-$name/host-nets)" ;;
  *) sed -n '2,9p' "$0"; exit 2 ;;
esac
