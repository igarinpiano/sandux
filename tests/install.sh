#!/bin/bash
# Tests for installing and removing. Uses a throwaway home folder, so an installed sandux is not touched.
#   tests/install.sh               install, update, refuse (nothing to run boxes with is needed, but Rust is)
#   tests/install.sh --uninstall   then also try deleting boxes and images.
#                                  WARNING: this really deletes every sandux box on this machine, and the images
#                                  sandux-base and ghcr.io/igarinpiano/sandux (for CI). Keeps SANDUX_TEST_IMAGE (sandux:latest)
# SANDUX_BIN is the executable that stands for the released one (its full path). If not set, the one that cargo build --release made
# Prints the results as "OK/NG ..." lines. Exits with 1 if there is any NG
set -uo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
B="${SANDUX_TEST_BASH:-bash}"       # to try an old bash
w="$(mktemp -d)"
trap 'rm -rf "$w"' EXIT
unset XDG_DATA_HOME XDG_STATE_HOME SUDO_USER SANDUX_REF
real_home="$HOME"
S="${SANDUX_BIN:-$here/cli/target/release/sandux}"; [ -x "$S" ] || { echo "there is no $S (see docs/development.md)"; exit 2; }
# For installing from clones, which builds them: quickly, and once for all of them
export CARGO_HOME="${CARGO_HOME:-$HOME/.cargo}" RUSTUP_HOME="${RUSTUP_HOME:-$HOME/.rustup}" CARGO_TARGET_DIR="$w/target"
export CARGO_PROFILE_RELEASE_OPT_LEVEL=0 CARGO_PROFILE_RELEASE_LTO=off CARGO_PROFILE_RELEASE_CODEGEN_UNITS=16
export HOME="$w/home" SANDUX_NO_OPEN=1; mkdir "$HOME"
APP="$HOME/.local/share/sandux"; BIN="$HOME/.local/bin/sandux"
fails=0
ok() { echo "OK    $*"; }
ng() { echo "NG    $*"; fails=$((fails + 1)); }
check() { local n="$1"; shift; if "$@"; then ok "$n"; else ng "$n"; fi; }
has() { case "$1" in *"$2"*) ;; *) return 1 ;; esac; }
commit="$(git -c safe.directory='*' -C "$here" rev-parse --short=7 HEAD)"
leftovers() { find "$HOME/.local/share" -name '.sandux-install.*' | grep -c . || true; }

echo "### Install from a clone"
out="$("$B" "$here/install.sh" 2>&1)" || ng "cannot install: $out"
v="$("$BIN" version 2>&1)"
check "the installed sandux works and knows its version ($v)" has "$v" "sandux $commit"
check "help works without anything to run boxes" has "$(PATH=/usr/bin:/bin "$BIN" help 2>&1)" "sandux uninstall"
check "if it is not on the PATH, it says how to add it" has "$out" 'export PATH="$HOME/.local/bin:$PATH"'
check "it writes only to .local in the home folder" test "$(ls -A "$HOME")" = .local
check "only the executable and the licences are installed" test "$(cd "$APP" && find . -type f | LC_ALL=C sort | tr '\n' ' ')" = "./LICENSE ./NOTICE ./SOURCE ./VERSION ./bin/sandux "
check "other users cannot change it" test -z "$(find "$APP" ! -type l -perm -0002 -o ! -type l -perm -0020 | head -1)"

echo "### Install again (update)"
mkdir -p "$HOME/.local/state/sandux/runs/r1"; echo keep > "$HOME/.local/state/sandux/runs/r1/changes.patch"
touch "$APP/old-file"
out="$(PATH="$HOME/.local/bin:$PATH" "$B" "$here/install.sh" 2>&1)" || ng "cannot update: $out"
check "with the same version, it says that it is up to date" has "$out" "is already up to date"
check "no files of the old version are left" test ! -e "$APP/old-file"
check "received diffs are left alone" test -f "$HOME/.local/state/sandux/runs/r1/changes.patch"
check "if it is on the PATH, it does not say how to add it" test -z "$(printf '%s\n' "$out" | grep 'export PATH')"
mkdir "$w/broken"; printf '#!/bin/sh\nexit 1\n' > "$w/broken/cargo"; chmod +x "$w/broken/cargo"
out="$(PATH="$w/broken:$PATH" "$B" "$here/install.sh" 2>&1)" && ng "claims success although it could not be built"
check "if it cannot be built, the old version stays" test "$("$BIN" version)" = "$v"
check "no working files are left" test "$(leftovers)" = 0

echo "### Install with curl | bash (only the download is faked)"
mkdir "$w/fake" "$w/release" "$w/release/any"
cp "$S" "$here/LICENSE" "$here/NOTICE" "$w/release/any/"; tar -czf "$w/release/file.tar.gz" -C "$w/release" any
released="$("$S" version)"
sum="$({ sha256sum "$w/release/file.tar.gz" || shasum -a 256 "$w/release/file.tar.gz"; } 2>/dev/null | cut -d' ' -f1)"
cat > "$w/fake/curl" <<F
#!/bin/bash
echo "\$*" >> "$w/curl.log"
[ ! -e "$w/fail" ] || exit 22
for url; do :; done      # the last one
case "\$url" in
  *raw.githubusercontent.com*/install.sh) from="$here/install.sh" ;;
  *.tar.gz) from="$w/release/file.tar.gz" ;;
  *.tar.gz.sha256) from="$w/release/sum"; name="\${url##*/}"; echo "$sum  \${name%.sha256}" > "\$from" ;;
  *) exit 22 ;;
esac
while [ \$# -gt 0 ]; do [ "\$1" = -o ] && { cp "\$from" "\$2"; exit; }; shift; done
F
chmod +x "$w/fake/curl"
rm -rf "$APP" "$BIN"
(cd "$w" && PATH="$w/fake:$PATH" "$B" < "$here/install.sh") > "$w/out" 2>&1 || ng "cannot install with curl | bash: $(cat "$w/out")"
check "the installed version is the downloaded one ($("$BIN" version 2>&1))" test "$("$BIN" version 2>&1)" = "$released"
check "it downloads only from GitHub over https" test -z "$(grep -v -e '--proto =https -o .* https://github.com/igarinpiano/sandux/releases/latest/download/sandux-' "$w/curl.log")"
case "$(uname -sm)" in Darwin*) for_this=macos ;; *) for_this="linux-$(uname -m)" ;; esac
check "the one for this system ($for_this)" has "$(cat "$w/curl.log")" "/sandux-$for_this.tar.gz"
(cd "$w" && SANDUX_REF=20270101-0123abc PATH="$w/fake:$PATH" "$B" < "$here/install.sh") > "$w/out" 2>&1
check "or an older one, if asked to" has "$(tail -1 "$w/curl.log")" "/releases/download/20270101-0123abc/sandux-"
(cd "$here" && PATH="$w/fake:$w/broken:$PATH" "$B" < install.sh) > "$w/out" 2>&1
check "even inside a clone, it does not take that one" test "$("$BIN" version 2>&1) $(cat "$APP/SOURCE")" = "$released web"
touch "$w/fail"; echo mark > "$APP/mark"
(cd "$w" && PATH="$w/fake:$PATH" "$B" < "$here/install.sh") > "$w/out" 2>&1 && ng "claims success although the download failed"
check "if the download fails, the old version stays" test -f "$APP/mark"
rm "$w/fail"; cp "$w/release/file.tar.gz" "$w/release/good"; echo x >> "$w/release/file.tar.gz"
(cd "$w" && PATH="$w/fake:$PATH" "$B" < "$here/install.sh") > "$w/out" 2>&1 && ng "claims success although the download is broken"
check "if what arrives is broken, it says so, and the old version stays" test -f "$APP/mark" -a -n "$(grep 'is broken' "$w/out")"
mv "$w/release/good" "$w/release/file.tar.gz"; rm -rf "$APP" "$BIN"
for n in 3 2; do   # when only part of the script arrived
  head -c $(($(wc -c < "$here/install.sh") * (n - 1) / n)) "$here/install.sh" | (cd "$w" && PATH="$w/fake:$PATH" "$B") >/dev/null 2>&1
done
check "if only part of it arrives, it does nothing" test ! -e "$APP" -a ! -e "$BIN"

echo "### sandux update (what runs the boxes is faked; only looks at how it is called)"
printf '#!/bin/sh\necho "$*" >> "%s"\n' "$w/docker.log" > "$w/fake/docker"; chmod +x "$w/fake/docker"
up() { : > "$w/docker.log"; [ $# -gt 0 ] || set -- "$BIN"; PATH="$w/fake:$PATH" SANDUX_BACKEND=docker "$@" update; }
g() { git -c safe.directory='*' -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false "$@"; }
# Installed from a clone: when the original repository moves on, the clone is updated too
# (CI checks out without a branch, so make main)
g clone -q "$here" "$w/origin" 2>/dev/null; g -C "$w/origin" checkout -q -B main; g clone -q "$w/origin" "$w/clone" 2>/dev/null
"$B" "$w/clone/install.sh" >/dev/null 2>&1 || ng "cannot install from a clone"
echo new > "$w/origin/image/new-file"; g -C "$w/origin" add -A; g -C "$w/origin" commit -qm new
want="sandux $(g -C "$w/origin" rev-parse --short=7 HEAD)"
out="$(up 2>&1)" || ng "update failed: $out"
check "it updates the clone and installs again" test "$("$BIN" version)" = "$want"
check "then it updates the box image" test "$(head -1 "$w/docker.log")" = "pull ghcr.io/igarinpiano/sandux:latest"
out="$(up 2>&1)" || ng "update failed when already up to date: $out"
check "if it is up to date, it says so" has "$out" "is already up to date"
# When the clone has changes that keep it from simply moving on
echo theirs > "$w/origin/README.md"; g -C "$w/origin" commit -qam theirs
echo mine > "$w/clone/README.md"
out="$(up 2>&1)" && ng "claims success although the clone could not be updated"
check "local changes in the clone survive, and the old version stays" test "$(cat "$w/clone/README.md") $("$BIN" version)" = "mine $want"
check "if sandux cannot be updated, the image is left alone" test ! -s "$w/docker.log"
g -C "$w/clone" checkout -q README.md; g -C "$w/clone" checkout -q -b work
out="$(up 2>&1)" && ng "goes on although another branch is checked out"
check "if the clone is not on main, it says how to fix that and stops" has "$out $("$BIN" version)" "(it is on work)"
check "that fix works" sh -c "$(printf '%s\n' "$out" | sed -n 's/.*Run this, then try again: //p') >/dev/null 2>&1"
up >/dev/null 2>&1; check "back on main, it updates" test "$("$BIN" version)" = "sandux $(g -C "$w/origin" rev-parse --short=7 HEAD)"
mv "$w/clone" "$w/clone-moved"
out="$(up 2>&1)" && ng "claims success although the clone is gone"
check "if the clone is gone, it says so" has "$out" "is gone: $w/clone"
# Installed with curl
rm -rf "$APP" "$BIN"; (cd "$w" && PATH="$w/fake:$PATH" "$B" < "$here/install.sh") >/dev/null 2>&1
echo 0000000 > "$APP/VERSION"
out="$(up 2>&1)" || ng "update failed when installed with curl: $out"
check "it updates by downloading from GitHub" test "$("$BIN" version)" = "$released"
check "then it updates the box image (installed with curl)" has "$(cat "$w/docker.log")" "pull ghcr.io/igarinpiano/sandux:latest"
echo 0000000 > "$APP/VERSION"; touch "$w/fail"
out="$(up 2>&1)" && ng "claims success although the download failed"
check "if the download fails, update keeps the old version" test "$("$BIN" version)" = "sandux 0000000" -a ! -s "$w/docker.log"
rm "$w/fail"
out="$(up "$S" 2>&1)" && ng "update goes on although it is not installed"
check "when used without installing, it says how to update" has "$out" "git pull"
# From the time when sandux was a shell script: its update ran install.sh, and then the new sandux pull
rm -rf "$APP" "$BIN"; mkdir -p "$APP/bin" "$APP/image"; echo old > "$APP/image/entrypoint"
printf '#!/bin/bash\necho "sandux 1111111"\n' > "$APP/bin/sandux"; chmod +x "$APP/bin/sandux"
echo 1111111 > "$APP/VERSION"; echo web > "$APP/SOURCE"; ln -s "$APP/bin/sandux" "$BIN"
out="$(cd "$w" && PATH="$w/fake:$PATH" SANDUX_UPDATING=1 "$B" < "$here/install.sh" 2>&1)"
check "it replaces the shell version, and nothing of that is left" test "$("$BIN" version)" = "$released" -a ! -e "$APP/image"
check "and says so" has "$out" "Updated to $released (was 1111111)"
rm -rf "$APP" "$BIN"

echo "### When Apple container is not ready (container is faked; only looks at how it is called)"
mkdir "$w/apple"; K="$w/app root/kernels"; mkdir -p "$K"
cat > "$w/apple/container" <<F
#!/bin/sh
echo "\$*" >> "$w/container.log"
case "\$1 \$2" in
  "list "*)        [ ! -e "$w/stopped" ] ;;
  "system status") printf '{\n  "paths" : {\n    "appRoot" : "%s\\\\/"\n  }\n}\n' "\$(echo "$w/app root" | sed 's#/#\\\\/#g')" ;;
  "builder status") echo running ;;
esac
F
chmod +x "$w/apple/container"
apple() { : > "$w/container.log"; PATH="$w/apple:$PATH" SANDUX_BACKEND=apple "$S" "$@" 2>&1; }
fetched() { grep -q '^image pull\|^build\|^run' "$w/container.log"; }
touch "$w/stopped"
for c in pull build start; do
  out="$(apple $c)" && ng "$c: goes on although it is not running"
  if has "$out" "container system start" && ! fetched; then ok "$c: if it is not running, says how to start it before downloading"; else ng "$c: when it is not running: $out"; fi
done
rm "$w/stopped"
for c in pull build start; do
  out="$(apple $c)" && ng "$c: goes on although there is no kernel"
  if has "$out" "container system kernel set --recommended" && ! fetched; then ok "$c: without a kernel, says how to install it before downloading"; else ng "$c: without a kernel: $out"; fi
done
touch "$K/vmlinux"; ln -s "$K/vmlinux" "$K/default.kernel-arm64"
out="$(apple pull)"; check "pull: goes on if there is a kernel" fetched
rm -r "$K"
out="$(apple pull)"; check "pull: goes on if the kernel's location is unknown" fetched

echo "### When it should refuse"
echo mine > "$BIN"
"$B" "$here/install.sh" >/dev/null 2>&1 && ng "overwrites another sandux"
check "it does not overwrite something else with the same name" test "$(cat "$BIN")" = mine
rm "$BIN"; mkdir -p "$APP"; echo mine > "$APP/data"
"$B" "$here/install.sh" >/dev/null 2>&1 && ng "overwrites another folder"
check "it does not overwrite another folder with the same name" test "$(cat "$APP/data")" = mine
rm -rf "$APP"
SUDO_USER=x "$B" "$here/install.sh" >/dev/null 2>&1 && ng "installs with sudo"
check "it does not install with sudo" test ! -e "$APP"

if [ "${1:-}" = --uninstall ]; then
  echo "### Delete everything"
  CLI="${SANDUX_BACKEND:=docker}"; export SANDUX_BACKEND
  # Run only docker / podman with the real home folder (rootless podman keeps boxes and images in there)
  mkdir "$w/cli"; printf '#!/bin/sh\nHOME="%s" exec "%s" "$@"\n' "$real_home" "$(command -v "$CLI")" > "$w/cli/$CLI"
  chmod +x "$w/cli/$CLI"; PATH="$w/cli:$PATH"
  img="${SANDUX_TEST_IMAGE:-sandux:latest}"; export SANDUX_IMAGE=sandux-uninstall-test:latest
  cleanup() { "$CLI" rm -f other-app >/dev/null 2>&1; "$CLI" image rm other-image:1 other-old:1 >/dev/null 2>&1; rm -rf "$w"; }
  trap cleanup EXIT
  "$B" "$here/install.sh" >/dev/null 2>&1 || ng "cannot install"
  "$CLI" tag "$img" "$SANDUX_IMAGE"; "$CLI" tag "$img" ghcr.io/igarinpiano/sandux:test
  # Boxes and images that have nothing to do with sandux. Also old images left without a name, sandux's and others'
  "$CLI" tag "$img" other-image:1; "$CLI" run -d --name other-app --entrypoint sleep other-image:1 600 >/dev/null
  # Make images without a name (importing twice under one name takes the name from the first)
  mk() { local i; for i in 1 2; do date > "$w/f$i"; tar -cf - -C "$w" "f$i" | "$CLI" import -c "LABEL $1" - "$2" >/dev/null 2>&1; done; "$CLI" image rm "$2" >/dev/null 2>&1; }
  dangling() { "$CLI" image ls -q --filter dangling=true --filter "label=$1" | grep -c . || true; }
  src=org.opencontainers.image.source=https://github.com/igarinpiano/sandux
  mk "$src" sandux-old:1; mk who=other other-old:1; others="$(dangling who=other)"
  [ "$(dangling "$src")" -ge 1 ] && [ "$others" -ge 1 ] || ng "test setup: cannot make images without a name"
  out="$("$BIN" start --name utest 2>&1)" || ng "cannot start a named box: $out"
  "$BIN" stop utest >/dev/null 2>&1
  out="$("$BIN" start 2>&1)" || ng "cannot start a disposable box: $out"
  boxes() { "$CLI" ps -a --format '{{.Names}}' | grep -c '^sandux-' || true; }
  images() { "$CLI" image ls --format '{{.Repository}}:{{.Tag}}' | grep -cE 'sandux-uninstall-test:latest|ghcr.io/igarinpiano/sandux:' || true; }

  state() { "$CLI" ps -a --format '{{.Names}} {{.Status}}' | cut -d' ' -f1,2 | sort; "$CLI" image ls -a --quiet | sort; find "$HOME" | sort; }
  before="$(state)"
  dry="$("$BIN" uninstall --dry-run --yes 2>&1)"
  check "--dry-run deletes nothing, even with --yes" test "$before" = "$(state)"
  for x in sandux-utest sandux-tmp- "$SANDUX_IMAGE" ghcr.io/igarinpiano/sandux:test "old one(s)" "$HOME/.local/state/sandux" "$APP" "$BIN"; do
    has "$dry" "$x" || ng "$x is not in the --dry-run list"
  done
  out="$(echo n | "$BIN" uninstall 2>&1)"
  check "for real too, it shows the same list as --dry-run before deleting" test "$(printf '%s\n' "$dry" | grep '^  ')" = "$(printf '%s\n' "$out" | grep '^  ')"
  check "with n, nothing is deleted" test "$(boxes) $(images)" = "2 2" -a -x "$BIN"
  out="$(DOCKER_HOST=unix:///nonexistent CONTAINER_HOST=unix:///nonexistent "$BIN" uninstall --yes 2>&1)" &&
    [ "$CLI" = docker ] && ng "goes on although it cannot tell whether boxes are left"
  [ "$CLI" != docker ] || check "if it cannot tell whether boxes are left, nothing is deleted" test -x "$BIN" -a -d "$HOME/.local/state/sandux"
  "$BIN" uninstall --dryrun >/dev/null 2>&1 && ng "goes on with an unknown option"
  check "with a mistyped option, nothing is deleted" test "$before" = "$(state)"
  out="$("$BIN" uninstall --yes 2>&1)" || ng "uninstall failed: $out"
  check "all boxes are gone (stopped ones too)" test "$(boxes)" = 0
  check "the images are gone" test "$(images)" = 0
  check "old images left by updates are gone too" test "$(dangling "$src")" = 0
  check "sandux, its entry point and its records are gone" test ! -e "$APP" -a ! -e "$BIN" -a ! -L "$BIN" -a ! -e "$HOME/.local/state/sandux"
  check "unrelated boxes are left alone" test "$("$CLI" inspect -f '{{.State.Running}}' other-app 2>/dev/null)" = true
  check "unrelated images are left alone" test "$("$CLI" image ls -q other-image:1 | grep -c .) $(dangling who=other)" = "1 $others"
  rest="$(find "$HOME" -type f | head -3)"
  [ -z "$rest" ] && ok "not a single file is left in the home folder" || ng "files left: $rest"
  "$CLI" image prune -f --filter label=who=other >/dev/null 2>&1
fi
echo "== NG: $fails"
[ "$fails" = 0 ]
