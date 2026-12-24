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
check "更新したと伝える" has "$out" "新しくしました"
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
while [ \$# -gt 0 ]; do [ "\$1" = -o ] && { cp "$w/src.tgz" "\$2"; exit; }; shift; done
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
  "$BIN" start --name utest >/dev/null 2>&1 || ng "名前付きの箱を起動できない"
  "$BIN" stop utest >/dev/null 2>&1
  "$BIN" start >/dev/null 2>&1 || ng "使い捨ての箱を起動できない"
  boxes() { "$CLI" ps -a --format '{{.Names}}' | grep -c '^sandux-' || true; }
  images() { "$CLI" image ls --format '{{.Repository}}:{{.Tag}}' | grep -cE 'sandux-uninstall-test:latest|ghcr.io/igarinpiano/sandux:' || true; }

  state() { "$CLI" ps -a --format '{{.Names}} {{.Status}}' | cut -d' ' -f1,2 | sort; "$CLI" image ls -a --quiet | sort; find "$HOME" ! -path "$HOME/.docker*" | sort; }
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
  # .docker は、docker のコマンド自身が作る
  rest="$(find "$HOME" -type f ! -path "$HOME/.docker/*" | head -3)"
  [ -z "$rest" ] && ok "ホームにファイルが1つも残らない" || ng "残ったファイル: $rest"
  "$CLI" image prune -f --filter label=who=other >/dev/null 2>&1
fi
echo "== NG: $fails"
[ "$fails" = 0 ]
