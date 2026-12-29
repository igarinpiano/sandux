#!/bin/bash
# Installs, updates and removes sandux with Homebrew, from a tap that is only there for this test (needs Homebrew, git and python3).
#   tests/brew.sh FOLDER      the folder with the tar.gz and .sha256 that cli/package.sh made
# Prints the results as "OK/NG ..." lines. Exits with 1 if there is any NG
set -uo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"; files="$(cd "${1:?which folder?}" && pwd)"
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_ENV_HINTS=1
brew list --formula sandux >/dev/null 2>&1 && { echo "sandux is installed with Homebrew already. This test would get in its way"; exit 2; }
t="$(cd "$(mktemp -d)" && pwd -P)"; tap=igarinpiano/sandux-test
trap 'brew uninstall --force $tap/sandux >/dev/null 2>&1; brew untap --force $tap >/dev/null 2>&1; rm -rf "$t"' EXIT
fails=0
ok() { echo "OK    $*"; }
ng() { echo "NG    $*"; fails=$((fails + 1)); }
check() { local n="$1"; shift; if "$@"; then ok "$n"; else ng "$n"; tail -20 "$t/out" | sed 's/^/      /'; fi; }
says() { grep -qF -- "$1" "$t/out"; }
echo "### $(uname -sm), $(brew --version | head -1)"

brew tap-new --no-git $tap > "$t/out" 2>&1 || { ng "there is no making a tap"; tail -5 "$t/out"; exit 1; }
formula="$(brew --repository $tap)/Formula/sandux.rb"
make() { SANDUX_URL="file://$files" "$here/packaging/make.sh" "$1" test "$files" "$t/made" && cp "$t/made/sandux.rb" "$formula"; }
make 2026.1.2.930
brew style --formula $tap/sandux > "$t/out" 2>&1; check "Homebrew likes how the formula is written" test $? = 0
brew install $tap/sandux > "$t/out" 2>&1; rc=$?; check "it installs with one command" test $rc = 0
check "it says what else is needed" says "sandux pull"
S="$(brew --prefix)/bin/sandux"; "$S" version > "$t/out" 2>&1; check "it runs ($(cat "$t/out"))" grep -q '^sandux [0-9a-f]\{7\}' "$t/out"
check "the licences come with it" test -f "$(brew --prefix sandux)/LICENSE" -a -f "$(brew --prefix sandux)/NOTICE" -a -f "$(brew --prefix sandux)/LICENSES-crates.txt"
brew test $tap/sandux > "$t/out" 2>&1; check "Homebrew's own test passes" test $? = 0

# Later that day. (No backend, so that it does not go on to fetch the image)
make 2026.1.2.1512
SANDUX_BACKEND=none "$S" update > "$t/out" 2>&1
check "sandux update updates it with Homebrew" test "$(brew list --versions sandux)" = "sandux 2026.1.2.1512" -o "$(brew list --versions sandux)" = "sandux 2026.1.2.930 2026.1.2.1512"
check "then it goes on with the image" says "unknown SANDUX_BACKEND 'none'"
# (Without a PATH it finds nothing that runs boxes, so there is nothing else to delete)
env -u SANDUX_BACKEND XDG_STATE_HOME="$t/state" PATH="$t/none" "$S" uninstall --yes > "$t/out" 2>&1
check "sandux uninstall says that it keeps the program" says "not sandux itself"; check "and how to remove it" says "brew uninstall sandux"; check "it is still there" test -x "$S"
brew uninstall $tap/sandux > "$t/out" 2>&1; check "it goes with brew uninstall" test ! -e "$S"

echo "== NG: $fails"
[ "$fails" = 0 ]
