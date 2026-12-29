#!/bin/bash
# Builds what goes on GitHub Releases, for the system it runs on, into cli/target/package/ :
#   on Linux   sandux-linux-x86_64.tar.gz or sandux-linux-aarch64.tar.gz (runs on any distribution; needs no libraries)
#   on a Mac   sandux-macos.tar.gz (for Apple silicon and Intel)
#   on Windows (in Git Bash)   sandux-windows-x86_64.zip (Windows on Arm runs it too)
# Each holds the executable and the licences of what is in it, and comes with a checksum. Needs rustup and Python 3
set -euo pipefail
cd "$(dirname "$0")"

case "$(uname -s)" in
  Linux)  name="sandux-linux-$(uname -m)" targets="$(uname -m)-unknown-linux-musl" ;;
  Darwin) name=sandux-macos targets="aarch64-apple-darwin x86_64-apple-darwin" ;;
  MINGW*) name=sandux-windows-x86_64 targets=x86_64-pc-windows-msvc
          export RUSTFLAGS="-C target-feature=+crt-static" ;;     # needs no Visual C++ libraries then
  *) echo "package.sh: runs on Linux, macOS and Windows only" >&2; exit 1 ;;
esac
exe=""; [ "$name" != sandux-windows-x86_64 ] || exe=.exe
python="$(command -v python3 || command -v python)"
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
  built+=("target/$target/release/sandux$exe")
done
if [ "$name" = sandux-macos ]; then
  lipo -create -output "$dir/sandux" "${built[@]}"
  # Apple silicon runs nothing that is not signed. (A signature without a name: it says that the file is whole, not whose it is)
  codesign --force --sign - "$dir/sandux"
  codesign --verify --strict --all-architectures --verbose=2 "$dir/sandux"
else cp "${built[@]}" "$dir/"; fi

cp ../LICENSE ../NOTICE "$dir/"
# shellcheck disable=SC2086  # one word for each
PYTHONUTF8=1 "$python" licenses.py $targets > "$dir/LICENSES-crates.txt"
cp "$(rustc --print sysroot)/share/doc/rust/COPYRIGHT-library.html" "$dir/LICENSES-rust.html"
case "$name" in sandux-linux-*) cp musl-COPYRIGHT "$dir/LICENSES-musl.txt" ;; esac

cd "$out"
if [ -n "$exe" ]; then file="$name.zip"; "$(cygpath "$SYSTEMROOT")/System32/tar.exe" -a -cf "$file" "$name"      # (makes zip files too)
else file="$name.tar.gz"; tar -czf "$file" "$name"; fi
if command -v sha256sum >/dev/null 2>&1; then sha256sum "$file"; else shasum -a 256 "$file"; fi > "$file.sha256"
"$name/sandux$exe" version
ls -l
