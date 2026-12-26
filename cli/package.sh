#!/bin/bash
# Builds what goes on GitHub Releases, for the system it runs on, into cli/target/package/ :
#   on Linux   sandux-linux-x86_64.tar.gz or sandux-linux-aarch64.tar.gz (runs on any distribution; needs no libraries)
#   on a Mac   sandux-macos.tar.gz (for Apple silicon and Intel)
# Each holds the executable and the licences of what is in it, and comes with a checksum. Needs rustup and python3
set -euo pipefail
cd "$(dirname "$0")"

case "$(uname -s)" in
  Linux)  name="sandux-linux-$(uname -m)" targets="$(uname -m)-unknown-linux-musl" ;;
  Darwin) name=sandux-macos targets="aarch64-apple-darwin x86_64-apple-darwin" ;;
  *) echo "package.sh: runs on Linux and macOS only" >&2; exit 1 ;;
esac
# What sandux version prints
SANDUX_VERSION="$(git rev-parse --short=7 HEAD)"; export SANDUX_VERSION
[ -z "$(git status --porcelain)" ] || SANDUX_VERSION="$SANDUX_VERSION-modified"

export CARGO_TARGET_DIR=target
out=target/package; dir="$out/$name"
rm -rf "$out"; mkdir -p "$dir"
built=()
for target in $targets; do
  rustup target add "$target"
  cargo build --release --locked --target "$target"
  built+=("target/$target/release/sandux")
done
if [ "$name" = sandux-macos ]; then
  lipo -create -output "$dir/sandux" "${built[@]}"
  # Apple silicon runs nothing that is not signed. (A signature without a name: it says that the file is whole, not whose it is)
  codesign --force --sign - "$dir/sandux"
  codesign --verify --strict --all-architectures --verbose=2 "$dir/sandux"
else cp "${built[@]}" "$dir/"; fi

cp ../LICENSE ../NOTICE "$dir/"
# shellcheck disable=SC2086  # one word for each
python3 licenses.py $targets > "$dir/LICENSES-crates.txt"
cp "$(rustc --print sysroot)/share/doc/rust/COPYRIGHT-library.html" "$dir/LICENSES-rust.html"
[ "$name" = sandux-macos ] || cp musl-COPYRIGHT "$dir/LICENSES-musl.txt"

cd "$out"
tar -czf "$name.tar.gz" "$name"
if command -v sha256sum >/dev/null 2>&1; then sha256sum "$name.tar.gz"; else shasum -a 256 "$name.tar.gz"; fi > "$name.tar.gz.sha256"
"$name/sandux" version
ls -l
