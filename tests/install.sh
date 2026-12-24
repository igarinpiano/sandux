#!/bin/bash
# インストールと削除の確認。使い捨てのホームで試すので、いま入っている sandux には触らない。
#   tests/install.sh               入れる・更新する・断る（箱を動かすものは要らない）
#   tests/install.sh --uninstall   続けて、箱やイメージの削除も試す。
#                                  【注意】この機械にある sandux の箱を全部と、sandux-base・ghcr.io/igarinpiano/sandux の
#                                  イメージを本当に消す（CI 用）。SANDUX_TEST_IMAGE（既定 sandux:latest）は消さない
# 結果は「OK/NG ...」の行で出す。NG があれば終了コード 1
set -uo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
B="${SANDUX_TEST_BASH:-bash}"       # 古い bash で試すとき用
w="$(mktemp -d)"
trap 'rm -rf "$w"' EXIT
unset XDG_DATA_HOME XDG_STATE_HOME SUDO_USER SANDUX_REF
real_home="$HOME"
export HOME="$w/home" SANDUX_NO_OPEN=1; mkdir "$HOME"
APP="$HOME/.local/share/sandux"; BIN="$HOME/.local/bin/sandux"
fails=0
ok() { echo "OK    $*"; }
ng() { echo "NG    $*"; fails=$((fails + 1)); }
check() { local n="$1"; shift; if "$@"; then ok "$n"; else ng "$n"; fi; }
has() { case "$1" in *"$2"*) ;; *) return 1 ;; esac; }
commit="$(git -c safe.directory='*' -C "$here" rev-parse --short=7 HEAD)"
leftovers() { find "$HOME/.local/share" -name '.sandux-install.*' | grep -c . || true; }

echo "### クローンから入れる"
out="$("$B" "$here/install.sh" 2>&1)" || ng "入らない: $out"
v="$("$BIN" version 2>&1)"
check "入れた sandux が動き、版が分かる ($v)" has "$v" "sandux $commit"
check "箱を動かすものがなくても、help が出る" has "$(PATH=/usr/bin:/bin "$B" "$BIN" help 2>&1)" "sandux uninstall"
check "PATH が通っていないと、通し方を出す" has "$out" 'export PATH="$HOME/.local/bin:$PATH"'
check "ホームには .local の中だけに置く" test "$(ls -A "$HOME")" = .local
check "要らないもの（試験や .git）は入れない" test ! -e "$APP/tests" -a ! -e "$APP/.git"
check "ほかのユーザーが書き換えられない" test -z "$(find "$APP" ! -type l -perm -0002 -o ! -type l -perm -0020 | head -1)"

echo "### もう一度入れる（更新）"
mkdir -p "$HOME/.local/state/sandux/runs/r1"; echo keep > "$HOME/.local/state/sandux/runs/r1/changes.patch"
touch "$APP/old-file"
out="$(PATH="$HOME/.local/bin:$PATH" "$B" "$here/install.sh" 2>&1)" || ng "更新できない: $out"
check "同じ版なら、もう最新だと伝える" has "$out" "もう最新です"
check "前の版のファイルが残らない" test ! -e "$APP/old-file"
check "受け取った差分には触らない" test -f "$HOME/.local/state/sandux/runs/r1/changes.patch"
check "PATH が通っていれば、通し方を出さない" test -z "$(printf '%s\n' "$out" | grep 'export PATH')"
check "作業用のものを残さない" test "$(leftovers)" = 0

echo "### curl | bash で入れる（取ってくるところだけ偽物に差し替える）"
mkdir "$w/fake"
git -c safe.directory='*' -C "$here" archive --format=tar.gz --prefix=sandux-main/ -o "$w/src.tgz" HEAD
cat > "$w/fake/curl" <<F
#!/bin/bash
echo "\$*" >> "$w/curl.log"
[ ! -e "$w/fail" ] || exit 22
from="$w/src.tgz"; case "\$*" in *raw.githubusercontent.com*/install.sh) from="$here/install.sh" ;; esac
while [ \$# -gt 0 ]; do [ "\$1" = -o ] && { cp "\$from" "\$2"; exit; }; shift; done
F
chmod +x "$w/fake/curl"
rm -rf "$APP" "$BIN"
(cd "$w" && PATH="$w/fake:$PATH" "$B" < "$here/install.sh") > "$w/out" 2>&1 || ng "curl | bash で入らない: $(cat "$w/out")"
check "入れた版が、取ってきた版と同じ ($("$BIN" version 2>&1))" test "$("$BIN" version 2>&1)" = "sandux $commit"
check "https の GitHub からだけ取ってくる" has "$(cat "$w/curl.log")" "--proto =https -o"
touch "$w/fail"; echo mark > "$APP/mark"
(cd "$w" && PATH="$w/fake:$PATH" "$B" < "$here/install.sh") > "$w/out" 2>&1 && ng "取ってこられないのに、成功と言う"
check "取ってこられないときは、前の版をそのまま残す" test -f "$APP/mark"
rm "$w/fail"; rm -rf "$APP" "$BIN"
for n in 3 2; do   # スクリプトが途中までしか届かなかったとき
  head -c $(($(wc -c < "$here/install.sh") * (n - 1) / n)) "$here/install.sh" | (cd "$w" && PATH="$w/fake:$PATH" "$B") >/dev/null 2>&1
done
check "途中までしか届かなければ、何もしない" test ! -e "$APP" -a ! -e "$BIN"

echo "### sandux update（箱を動かすものは偽物にして、呼ばれ方だけを見る）"
printf '#!/bin/sh\necho "$*" >> "%s"\n' "$w/docker.log" > "$w/fake/docker"; chmod +x "$w/fake/docker"
up() { : > "$w/docker.log"; PATH="$w/fake:$PATH" SANDUX_BACKEND=docker "$B" "$BIN" update; }
g() { git -c safe.directory='*' -c user.name=t -c user.email=t@example.com -c commit.gpgsign=false "$@"; }
# クローンから入れたとき: 元のリポジトリが進んだら、クローンごと新しくなる
# （CI では、どのブランチでもない状態で取り出しているので、main を作る）
g clone -q "$here" "$w/origin" 2>/dev/null; g -C "$w/origin" checkout -q -B main; g clone -q "$w/origin" "$w/clone" 2>/dev/null
"$B" "$w/clone/install.sh" >/dev/null 2>&1 || ng "クローンから入らない"
echo new > "$w/origin/image/new-file"; g -C "$w/origin" add -A; g -C "$w/origin" commit -qm new
want="sandux $(g -C "$w/origin" rev-parse --short=7 HEAD)"
out="$(up 2>&1)" || ng "update に失敗: $out"
check "クローンを新しくして、入れ直す" test "$("$BIN" version)" = "$want" -a -f "$APP/image/new-file"
check "続けて、箱のイメージも新しくする" test "$(head -1 "$w/docker.log")" = "pull ghcr.io/igarinpiano/sandux:latest"
out="$(up 2>&1)" || ng "最新のときに update に失敗: $out"
check "もう最新なら、そう伝える" has "$out" "もう最新です"
# クローンに、単純には進められない変更があるとき
echo theirs > "$w/origin/README.md"; g -C "$w/origin" commit -qam theirs
echo mine > "$w/clone/README.md"
out="$(up 2>&1)" && ng "クローンを新しくできないのに、成功と言う"
check "クローンの手元の変更は壊さず、前の版を残す" test "$(cat "$w/clone/README.md") $("$BIN" version)" = "mine $want"
check "本体を新しくできないときは、イメージにも触らない" test ! -s "$w/docker.log"
g -C "$w/clone" checkout -q README.md; g -C "$w/clone" checkout -q -b work
out="$(up 2>&1)" && ng "別のブランチを開いているのに進む"
check "クローンが main を開いていなければ、直し方を伝えて止まる" has "$out $("$BIN" version)" "いまは work）"
check "その直し方で、新しくできる" sh -c "$(printf '%s\n' "$out" | sed -n 's/.*やり直してください: //p') >/dev/null 2>&1"
up >/dev/null 2>&1; check "main に戻したら、新しくなる" test "$("$BIN" version)" = "sandux $(g -C "$w/origin" rev-parse --short=7 HEAD)"
mv "$w/clone" "$w/clone-moved"
out="$(up 2>&1)" && ng "クローンがないのに、成功と言う"
check "クローンがなくなっていたら、そう伝える" has "$out" "クローンが見つかりません: $w/clone"
# curl で入れたとき
rm -rf "$APP" "$BIN"; (cd "$w" && PATH="$w/fake:$PATH" "$B" < "$here/install.sh") >/dev/null 2>&1
echo 0000000 > "$APP/VERSION"
out="$(up 2>&1)" || ng "curl で入れたものの update に失敗: $out"
check "GitHub から取ってきて新しくする" test "$("$BIN" version)" = "sandux $commit"
check "続けて、箱のイメージも新しくする（curl で入れたとき）" has "$(cat "$w/docker.log")" "pull ghcr.io/igarinpiano/sandux:latest"
echo 0000000 > "$APP/VERSION"; touch "$w/fail"
out="$(up 2>&1)" && ng "取ってこられないのに、成功と言う"
check "取ってこられなければ、前の版を残す" test "$("$BIN" version)" = "sandux 0000000" -a ! -s "$w/docker.log"
rm "$w/fail"
out="$(PATH="$w/fake:$PATH" SANDUX_BACKEND=docker "$B" "$here/bin/sandux" update 2>&1)" && ng "入れていないのに update が進む"
check "入れずに使っているときは、新しくし方を伝える" has "$out" "git pull"
rm -rf "$APP" "$BIN"

echo "### Apple container の用意ができていないとき（container は偽物にして、呼ばれ方だけを見る）"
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
apple() { : > "$w/container.log"; PATH="$w/apple:$PATH" SANDUX_BACKEND=apple "$B" "$here/bin/sandux" "$@" 2>&1; }
fetched() { grep -q '^image pull\|^build\|^run' "$w/container.log"; }
touch "$w/stopped"
for c in pull build start; do
  out="$(apple $c)" && ng "$c: 止まっているのに進む"
  if has "$out" "container system start" && ! fetched; then ok "$c: 止まっていたら、取ってくる前に動かし方を出す"; else ng "$c: 止まっているとき: $out"; fi
done
rm "$w/stopped"
for c in pull build start; do
  out="$(apple $c)" && ng "$c: カーネルがないのに進む"
  if has "$out" "container system kernel set --recommended" && ! fetched; then ok "$c: カーネルがなければ、取ってくる前に入れ方を出す"; else ng "$c: カーネルがないとき: $out"; fi
done
touch "$K/vmlinux"; ln -s "$K/vmlinux" "$K/default.kernel-arm64"
out="$(apple pull)"; check "pull: カーネルがあれば進む" fetched
rm -r "$K"
out="$(apple pull)"; check "pull: カーネルの置き場所が分からないときは、止めずに進む" fetched

echo "### 断るべきとき"
echo mine > "$BIN"
"$B" "$here/install.sh" >/dev/null 2>&1 && ng "別の sandux を上書きする"
check "同じ名前の別のものは上書きしない" test "$(cat "$BIN")" = mine
rm "$BIN"; mkdir -p "$APP"; echo mine > "$APP/data"
"$B" "$here/install.sh" >/dev/null 2>&1 && ng "別のフォルダを上書きする"
check "同じ名前の別のフォルダは上書きしない" test "$(cat "$APP/data")" = mine
rm -rf "$APP"
SUDO_USER=x "$B" "$here/install.sh" >/dev/null 2>&1 && ng "sudo で入れてしまう"
check "sudo では入れない" test ! -e "$APP"

if [ "${1:-}" = --uninstall ]; then
  echo "### 全部消す"
  CLI="${SANDUX_BACKEND:=docker}"; export SANDUX_BACKEND
  # docker / podman だけは、本物のホームで動かす（root なしの podman は、箱とイメージをホームの中に置く）
  mkdir "$w/cli"; printf '#!/bin/sh\nHOME="%s" exec "%s" "$@"\n' "$real_home" "$(command -v "$CLI")" > "$w/cli/$CLI"
  chmod +x "$w/cli/$CLI"; PATH="$w/cli:$PATH"
  img="${SANDUX_TEST_IMAGE:-sandux:latest}"; export SANDUX_IMAGE=sandux-uninstall-test:latest
  cleanup() { "$CLI" rm -f other-app >/dev/null 2>&1; "$CLI" image rm other-image:1 other-old:1 >/dev/null 2>&1; rm -rf "$w"; }
  trap cleanup EXIT
  "$B" "$here/install.sh" >/dev/null 2>&1 || ng "入らない"
  "$CLI" tag "$img" "$SANDUX_IMAGE"; "$CLI" tag "$img" ghcr.io/igarinpiano/sandux:test
  # sandux と関係のない箱とイメージ。更新で名前が外れた古いイメージも、sandux のものと、そうでないものを用意する
  "$CLI" tag "$img" other-image:1; "$CLI" run -d --name other-app --entrypoint sleep other-image:1 600 >/dev/null
  # 名前の付いていないイメージを作る（同じ名前で2回取り込むと、前のものから名前が外れる）
  mk() { local i; for i in 1 2; do date > "$w/f$i"; tar -cf - -C "$w" "f$i" | "$CLI" import -c "LABEL $1" - "$2" >/dev/null 2>&1; done; "$CLI" image rm "$2" >/dev/null 2>&1; }
  dangling() { "$CLI" image ls -q --filter dangling=true --filter "label=$1" | grep -c . || true; }
  src=org.opencontainers.image.source=https://github.com/igarinpiano/sandux
  mk "$src" sandux-old:1; mk who=other other-old:1; others="$(dangling who=other)"
  [ "$(dangling "$src")" -ge 1 ] && [ "$others" -ge 1 ] || ng "試験の用意: 名前の外れたイメージを作れない"
  out="$("$BIN" start --name utest 2>&1)" || ng "名前付きの箱を起動できない: $out"
  "$BIN" stop utest >/dev/null 2>&1
  out="$("$BIN" start 2>&1)" || ng "使い捨ての箱を起動できない: $out"
  boxes() { "$CLI" ps -a --format '{{.Names}}' | grep -c '^sandux-' || true; }
  images() { "$CLI" image ls --format '{{.Repository}}:{{.Tag}}' | grep -cE 'sandux-uninstall-test:latest|ghcr.io/igarinpiano/sandux:' || true; }

  state() { "$CLI" ps -a --format '{{.Names}} {{.Status}}' | cut -d' ' -f1,2 | sort; "$CLI" image ls -a --quiet | sort; find "$HOME" | sort; }
  before="$(state)"
  dry="$("$BIN" uninstall --dry-run --yes 2>&1)"
  check "--dry-run は、--yes を付けても何も消さない" test "$before" = "$(state)"
  for x in sandux-utest sandux-tmp- "$SANDUX_IMAGE" ghcr.io/igarinpiano/sandux:test "古いもの" "$HOME/.local/state/sandux" "$APP" "$BIN"; do
    has "$dry" "$x" || ng "--dry-run の一覧に $x がない"
  done
  out="$(echo n | "$BIN" uninstall 2>&1)"
  check "本番でも、消す前に --dry-run と同じ一覧を見せる" test "$(printf '%s\n' "$dry" | grep '^  ')" = "$(printf '%s\n' "$out" | grep '^  ')"
  check "「n」なら何も消さない" test "$(boxes) $(images)" = "2 2" -a -x "$BIN"
  out="$(DOCKER_HOST=unix:///nonexistent CONTAINER_HOST=unix:///nonexistent "$BIN" uninstall --yes 2>&1)" &&
    [ "$CLI" = docker ] && ng "箱が残っているか分からないのに進む"
  [ "$CLI" != docker ] || check "箱が残っているか分からないときは、何も消さない" test -x "$BIN" -a -d "$HOME/.local/state/sandux"
  "$BIN" uninstall --dryrun >/dev/null 2>&1 && ng "知らないオプションを付けても進む"
  check "オプションを打ち間違えたら、何も消さない" test "$before" = "$(state)"
  out="$("$BIN" uninstall --yes 2>&1)" || ng "削除に失敗: $out"
  check "箱が全部消える（止めていた箱も）" test "$(boxes)" = 0
  check "イメージが消える" test "$(images)" = 0
  check "更新で残った古いイメージも消える" test "$(dangling "$src")" = 0
  check "本体、呼び出し口、記録が消える" test ! -e "$APP" -a ! -e "$BIN" -a ! -L "$BIN" -a ! -e "$HOME/.local/state/sandux"
  check "関係のない箱には触らない" test "$("$CLI" inspect -f '{{.State.Running}}' other-app 2>/dev/null)" = true
  check "関係のないイメージには触らない" test "$("$CLI" image ls -q other-image:1 | grep -c .) $(dangling who=other)" = "1 $others"
  rest="$(find "$HOME" -type f | head -3)"
  [ -z "$rest" ] && ok "ホームにファイルが1つも残らない" || ng "残ったファイル: $rest"
  "$CLI" image prune -f --filter label=who=other >/dev/null 2>&1
fi
echo "== NG: $fails"
[ "$fails" = 0 ]
