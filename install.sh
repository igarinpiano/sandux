#!/bin/bash
# Installs sandux. To update: sandux update (or run this again). To remove: sandux uninstall
#
#   curl -fsSL https://raw.githubusercontent.com/igarinpiano/sandux/main/install.sh | bash
#   From a clone:  ./install.sh      (builds it, which needs Rust)
#
# The first gets the executable from https://github.com/igarinpiano/sandux/releases (SANDUX_REF=20270101-0123abc for that one
# instead of the latest).
#
# What it puts where (no admin rights, and your shell settings are not touched):
#   ~/.local/share/sandux/     sandux itself
#   ~/.local/bin/sandux        the entry point (a link to it)
#
# Written to work with bash 3.2, the one that ships with macOS.
set -euo pipefail

REPO="igarinpiano/sandux"
APP="${XDG_DATA_HOME:-$HOME/.local/share}/sandux"
BIN="$HOME/.local/bin"
work=""
got=""
self="${BASH_SOURCE[0]:-}"      # empty with curl | bash (but only here: in a function it would be "main")

die() { echo "sandux: $*" >&2; exit 1; }
cleanup() {
  [ -n "$work" ] || return 0
  # Stopped while the versions were being swapped: put the old one back
  [ -e "$APP" ] || [ ! -d "$work/old" ] || mv "$work/old" "$APP"
  rm -rf "$work"
}

# Put sandux into $work/app: bin/sandux, the licences, its version (a commit) in VERSION, and where it came from in SOURCE
# (sandux update gets the new version from the same place)
fetch() {
  local here="" origin=web version
  [ -z "$self" ] || here="$(cd "$(dirname "$self")" && pwd)"
  mkdir -p "$work/app/bin"
  if [ -n "$here" ] && [ -f "$here/cli/Cargo.toml" ] && [ -f "$here/Containerfile" ]; then
    origin="$here"; build "$here"
  else download; fi
  version="$("$work/app/bin/sandux" version)" || die "what was ${got:-downloaded} does not run on this system. Nothing was changed"
  echo "${version#sandux }" > "$work/app/VERSION"
  echo "$origin" > "$work/app/SOURCE"
  chmod -R u+rwX,go-w "$work/app"
}

download() {
  local name where f
  case "$(uname -s) $(uname -m)" in
    Darwin\ *) name=sandux-macos ;;
    "Linux x86_64"|"Linux aarch64") name="sandux-linux-$(uname -m)" ;;
    *) die "there is no ready-made sandux for this system ($(uname -s) $(uname -m)).
  With Rust, it can be built from a clone of https://github.com/$REPO" ;;
  esac
  case "${SANDUX_REF:-}" in
    '') where=releases/latest/download; echo "sandux: downloading the latest release" ;;
    *[!A-Za-z0-9._-]*|*..*) die "bad SANDUX_REF: $SANDUX_REF" ;;
    *) where="releases/download/$SANDUX_REF"; echo "sandux: downloading $SANDUX_REF" ;;
  esac
  for f in "$name.tar.gz" "$name.tar.gz.sha256"; do
    curl -fsSL --proto '=https' -o "$work/$f" "https://github.com/$REPO/$where/$f" ||
      die "could not download it. Check the network and try again"
  done
  # Linux has the first, macOS the second
  (cd "$work" && { sha256sum -c "$f" || shasum -a 256 -c "$f"; }) >/dev/null 2>&1 ||
    die "what was downloaded is broken. Nothing was changed; try again"
  tar -xzf "$work/$name.tar.gz" -C "$work/app" --strip-components=1
  mv "$work/app/sandux" "$work/app/bin/"
}

build() {  # build CLONE
  local src="$1" target="${CARGO_TARGET_DIR:-$1/cli/target}" version
  command -v cargo >/dev/null 2>&1 || die "building sandux from a clone needs Rust (https://rustup.rs).
  To install the ready-made one instead, run this:
    curl -fsSL https://raw.githubusercontent.com/$REPO/main/install.sh | bash"
  # safe.directory: to read the version even from a clone owned by another user (a shared folder, say)
  if version="$(git -c safe.directory='*' -C "$src" rev-parse --short=7 HEAD 2>/dev/null)"; then
    [ -z "$(git -c safe.directory='*' -C "$src" status --porcelain 2>/dev/null)" ] || version="$version-modified"
  fi
  [ -n "${CARGO_TARGET_DIR:-}" ] || [ -w "$src/cli" ] || target="$work/target"
  echo "sandux: building it from $src"
  got=built
  (cd "$src/cli" && SANDUX_VERSION="${version:-unknown}" CARGO_TARGET_DIR="$target" cargo build --release --locked --quiet) ||
    die "could not build it. Nothing was changed"
  cp "$target/release/sandux" "$work/app/bin/"
  cp "$src/LICENSE" "$src/NOTICE" "$work/app/"
}

next_steps() {
  echo
  case ":$PATH:" in
    *":$BIN:"*) ;;
    *)
      local rc="$HOME/.bashrc"
      case "${SHELL:-}" in */zsh) rc="$HOME/.zshrc" ;; esac
      echo "- $BIN is not on your PATH. Run this, then open a new terminal:"
      echo "    echo 'export PATH=\"\$HOME/.local/bin:\$PATH\"' >> $rc" ;;
  esac
  if [ "$(uname -s)" = Darwin ]; then
    local major; major="$(sw_vers -productVersion 2>/dev/null | cut -d. -f1)"
    if command -v container >/dev/null 2>&1 || command -v docker >/dev/null 2>&1 || command -v podman >/dev/null 2>&1; then :
    elif [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" != 1 ] || [ "${major:-0}" -lt 26 ]; then
      # Apple container needs Apple silicon and macOS 26
      echo "- Nothing to run boxes with is installed. On this Mac, install one of Docker Desktop, OrbStack and Colima, and start it."
      echo "  Give it at least 4 GB of memory (Colima: colima start --cpu 4 --memory 6)"
    else
      echo "- Apple container, which runs the boxes, is not installed. Install the file ending in \"installer-signed.pkg\" from"
      echo "  the page below (it asks for an admin password), then run: container system start"
      echo "  (when it asks whether to install the kernel [Y/n], press Enter)"
      echo "    https://github.com/apple/container/releases/latest"
    fi
  elif ! command -v docker >/dev/null 2>&1 && ! command -v podman >/dev/null 2>&1; then
    echo "- Neither Docker nor Podman, which run the boxes, is installed. Install one of them"
  fi
  echo "- Get the box image:    sandux pull   (or make it here: sandux build)"
  echo "- Open a box:           sandux"
  echo "- Update:               sandux update"
  echo "- Delete everything:    sandux uninstall"
}

main() {
  # With sudo, files owned by root would end up in the home folder, and later updates and removal would fail
  [ -z "${SUDO_USER:-}" ] || die "run this without sudo (it needs no admin rights)"
  # Do not overwrite something else with the same name
  if [ -e "$BIN/sandux" ] || [ -L "$BIN/sandux" ]; then
    [ "$(readlink "$BIN/sandux" 2>/dev/null || true)" = "$APP/bin/sandux" ] ||
      die "$BIN/sandux is something else. Look at it, move it away, and try again"
  fi
  if [ -e "$APP" ] && [ ! -f "$APP/VERSION" ]; then
    die "$APP is something else. Look at it, move it away, and try again"
  fi

  mkdir -p "$(dirname "$APP")" "$BIN"
  work="$(mktemp -d "$(dirname "$APP")/.sandux-install.XXXXXX")"
  trap cleanup EXIT
  trap 'exit 130' INT TERM HUP
  fetch
  local new old=""
  new="sandux $(cat "$work/app/VERSION")"
  # Swap everything at once when it is all there (if this stops halfway, the old version still works)
  if [ -d "$APP" ]; then
    old="$(cat "$APP/VERSION")"
    mv "$APP" "$work/old"
  fi
  mv "$work/app" "$APP" || { [ ! -d "$work/old" ] || mv "$work/old" "$APP"; die "could not write to $APP"; }
  ln -sf "$APP/bin/sandux" "$BIN/sandux"

  if [ -z "$old" ]; then echo "Installed $new ($BIN/sandux)"
  else
    if [ "$new" = "sandux $old" ]; then echo "$new is already up to date"
    else echo "Updated to $new (was $old)"; fi
    # sandux update goes on to update the image by itself
    [ -z "${SANDUX_UPDATING:-}" ] || return 0
  fi
  next_steps
}

main "$@"   # the last line, so that nothing runs if only part of this file arrived
