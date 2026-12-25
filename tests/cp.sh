#!/bin/bash
# Tests of sandux cp on this machine's side. Runs no boxes: a made-up "docker" sends what a box could send, tampered with
# or not, and keeps what it is given (needs python3 to make the archives; also run on macOS, where tar is another one).
# Copying with a real box is tested in smoke.sh.
# Prints the results as "OK/NG ..." lines. Exits with 1 if there is any NG
set -uo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
B="${SANDUX_TEST_BASH:-bash}"       # to try an old bash
S="${SANDUX_BIN:-$here/bin/sandux}"   # SANDUX_BIN: to try the Rust version (its full path)
t="$(cd "$(mktemp -d)" && pwd -P)"; trap 'rm -rf "$t"' EXIT
export HOME="$t/home" XDG_STATE_HOME="$t/state" SANDUX_BACKEND=docker T="$t"
mkdir "$HOME" "$t/bin" "$t/here"; cd "$t/here" || exit 1
fails=0
ok() { echo "OK    $*"; }
ng() { echo "NG    $*"; fails=$((fails + 1)); }
check() { local n="$1"; shift; if "$@"; then ok "$n"; else ng "$n"; sed 's/^/      /' "$t/out"; fi; }
says() { grep -qF -- "$1" "$t/out"; }
sandux() { if [ -n "${SANDUX_BIN:-}" ]; then "$S" "$@"; else "$B" "$S" "$@"; fi; }
cp_() { sandux cp "$@" > "$t/out" 2>&1; }
cat > "$t/bin/docker" <<'D'
#!/bin/bash
case "$1" in
  ps) echo sandux-one ;;
  inspect) echo true ;;
  exec) case "$*" in *RECEIVE*|*"tar -x"*) cat > "$T/given.tar"; echo /work/there ;; *) cat "$T/sent.tar" ;; esac ;;
esac
D
chmod +x "$t/bin/docker"; export PATH="$t/bin:$PATH"
# sent NAME:KIND:VALUE... makes what the box sends. KIND: file, dir, link, hard, fifo, dev, suid
sent() { python3 - "$t/sent.tar" "$@" <<'P'
import io, sys, tarfile
kinds = {"dir": tarfile.DIRTYPE, "link": tarfile.SYMTYPE, "hard": tarfile.LNKTYPE, "fifo": tarfile.FIFOTYPE, "dev": tarfile.CHRTYPE}
with tarfile.open(sys.argv[1], "w") as tar:
    for entry in sys.argv[2:]:
        name, kind, value = entry.split(":", 2)
        i = tarfile.TarInfo(name)
        i.mode = {"dir": 0o755, "suid": 0o4755}.get(kind, 0o644)
        i.type = kinds.get(kind, tarfile.REGTYPE)
        if kind in ("link", "hard"):
            i.linkname = value
        data = value.encode() if kind in ("file", "suid") else b""
        i.size = len(data)
        tar.addfile(i, io.BytesIO(data))
P
}
inside() { [ -z "$(find "$t" \( -name EVIL -o -name '.sandux-cp*' \) -print)" ]; }

echo "### Out of a box"
sent ./a.txt:file:hello
cp_ one:a.txt .; check "a file arrives" test "$(cat a.txt)" = hello
cp_ :a.txt b.txt; check "under another name, from the only running box" test "$(cat b.txt)" = hello
echo mine > a.txt; cp_ one:a.txt .; check "what is there is not replaced" test "$(cat a.txt)" = mine
check "and it says how to" says "--force"
cp_ --force one:a.txt .; check "--force replaces a file" test "$(cat a.txt)" = hello
sent ./d:dir: ./d/x:file:1 ./d/s:dir: ./d/s/y:file:2 ./d/s/l:link:../x ./d/l:link:s/y ./d/.vscode:dir: ./d/.vscode/tasks.json:file:{} ./d/Makefile:file:x
cp_ one:d .; check "a folder arrives with the links inside it" test "$(cat d/s/l)$(cat d/l)" = 12
check "it warns like diff does" says "settings that tools read by themselves, for example when you open the folder: .vscode/tasks.json"
cp_ --force one:d .; check "a folder is never replaced" says "Move it away"
cp_ one:d/ e; check "a folder under another name, with a / at the end" test -f e/s/y

mkdir elsewhere; ln -s elsewhere z0; sent ./z0:file:new; cp_ --force one:z0 .; check "--force replaces a link, and does not go through it" test "$(cat z0)" = new -a -z "$(ls elsewhere)"

echo "### A box that sends something else"
sent ./a:file:x ../EVIL:file:x; cp_ one:a z1; check "a file outside the folder (..)" inside
sent "./a:file:x" "$t/EVIL:file:x"; cp_ one:a z2; check "a file outside the folder (absolute)" inside
sent ./a:dir: "./a/up:link:$t" ./a/up/EVIL:file:x; cp_ one:a z3; check "a file through a link" inside
sent ./a:file:x ./b:file:x; cp_ one:a z4; check "something in addition is refused" test ! -e z4 -a ! -e b
sent ./b:file:x; cp_ one:a z5; check "something else is refused" test ! -e z5 -a ! -e b
sent ./a:link:/etc/passwd; cp_ one:a z6; check "a link in place of a file is refused" test ! -L z6
sent ./a:dir: ./a/ok:file:1 ./a/abs:link:/etc/passwd ./a/up:link:../../x ./a/top:link:. ./a/p:dir: ./a/p/q:dir: ./a/p/q/d:link:../.. ./a/p/q/through:link:d/../x ./a/p/q/fine:link:../../ok ./a/p/q/far:link:../../../x
cp_ one:a z7; check "links that lead out are left out, the others stay" test "$(cd z7 && find . -type l | sort | tr '\n' ' ')" = "./p/q/d ./p/q/fine ./top "
# Some versions of tar already turn such links into plain files by themselves
if [ -f z7/abs ]; then echo "SKIP  whether they are listed (this machine's tar has already made plain files of them)"
else check "and they are listed" says "a/abs -> /etc/passwd"; fi
if [ -z "${SANDUX_BIN:-}" ]; then     # the Rust version has unit tests for this
  sed -n '/^harmless_link() {/,/^}/p' "$S" > "$t/harmless_link.sh"
  links() { "$B" -c '. "$1"; shift; while [ $# -gt 0 ]; do harmless_link "$1" "$2" && printf y || printf n; shift 2; done' - "$t/harmless_link.sh" "$@"; }
  check "links that may stay" test "$(links /l x /l ./x /l a/b/c /p/l ../x /p/q/l ../../x /p/q/l .. /p/l ..x /p/l a..b/c)" = yyyyyyyy
  check "links that may not" test "$(links '' x '' ../x /l .. /l ../x /p/l ../../x /l /etc/passwd /l // /p/q/l a/../b /p/q/l ../d/../x /p/l .././/../x /l '' /p/l x/..)" = nnnnnnnnnnnn
fi
sent ./a:dir: ./a/pipe:fifo: ./a/s:suid:x ./a/f:file:1; cp_ one:a z8; check "named pipes and setuid are left out" test -z "$(find z8 ! -type f ! -type d -o -perm -4000)" -a -f z8/f
sent "./a:dir:" "./a/$(printf '\033')]0;x$(printf '\007').sh:file:1"; cp_ one:a z9; check "file names cannot drive the terminal" test -z "$(LC_ALL=C grep "$(printf '\033')" "$t/out")"
echo "not a tar" > "$t/sent.tar"; cp_ one:a z10; rc=$?; check "something that is not an archive is refused" test $rc != 0 -a ! -e z10
if [ -z "${SANDUX_BIN:-}" ]; then     # and for this
  sed 's/^MAX_COPY=.*/MAX_COPY=5000/; s#^SANDUX_ROOT=.*#SANDUX_ROOT="$HOME"#' "$S" > "$t/small"; sent "./a:file:$(head -c 9000 /dev/zero | tr '\0' x)"
  "$B" "$t/small" cp one:a z11 > "$t/out" 2>&1; rc=$?; check "more than the limit is refused" test $rc != 0 -a ! -e z11
fi
check "nothing is left behind" inside

echo "### Into a box"
given() { python3 -c 'import os, sys, tarfile; print(" ".join(sorted(map(os.path.normpath, tarfile.open(sys.argv[1]).getnames()))))' "$t/given.tar"; }
mkdir -p proj/.git proj/node_modules; echo 1 > proj/x; echo K=1 > proj/.env; echo K= > proj/.env.example; echo 'url = https://me:pw@example.com/x' > proj/.git/config; ln -s x proj/l
command -v xattr >/dev/null && xattr -w com.example.test 1 proj/x
cp_ proj one:; check "a folder goes in whole, with nothing added ($(given))" test "$(given)" = "proj proj/.env proj/.env.example proj/.git proj/.git/config proj/l proj/node_modules proj/x"
check "it says which secrets went in" says "/proj/.env"; check "but not for examples" test -z "$(grep example "$t/out")"
check "a password in a Git URL as well" says ".git/config (a password in a URL)"
(cd proj && cp_ . one:); check "\".\" goes in under its real name" test "$(given | cut -d' ' -f1)" = proj
ln -s proj/x link; cp_ link one:; check "of a link to a file, the file goes in" test "$(python3 -c 'import sys, tarfile; print(tarfile.open(sys.argv[1]).getmembers()[0].isfile())' "$t/given.tar")" = True
cp_ ./a:b one:; check "a missing file is named" says "no such file: ./a:b"

echo "### Mistakes"
cp_ a b; check "neither side is a box" says usage
cp_ one:a one:b; check "both sides are a box" says usage
cp_ one:a two:b .; check "two boxes" says "one box at a time"
cp_ one:a; check "only one argument" says usage
cp_ one:/ .; check "the whole box" says "name a file or a folder"
cp_ one:a nowhere/x; check "a folder that is not there" says "no such folder: nowhere"

echo "== NG: $fails"
[ "$fails" = 0 ]
