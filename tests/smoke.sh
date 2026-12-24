#!/bin/bash
# イメージの動作確認（Linux + Docker で実行。CI でも使う）
#   tests/smoke.sh            イメージは sandux:latest（SANDUX_IMAGE で変更可）
# 結果は「OK/NG ...」の行で出す。NG があれば終了コード 1
set -uo pipefail
# 全部受け取ってから探す。「… | grep -q」は、見つけた瞬間に読むのをやめるので、書く側（curl など）が失敗し、
# pipefail のもとでは「見つからなかった」ことになってしまう
has() { local text; text=$(cat); grep -q "$@" <<< "$text"; }
here="$(cd "$(dirname "$0")/.." && pwd)"
S="$here/bin/sandux"
export SANDUX_NO_OPEN=1 SANDUX_BACKEND="${SANDUX_BACKEND:-docker}"
CLI="$SANDUX_BACKEND"   # docker / podman
fails=0
ok() { echo "OK    $*"; }
ng() { echo "NG    $*"; fails=$((fails + 1)); }
ex() { "$CLI" exec --user agent "$box" "$@"; }

for mode in dev research; do
  echo "### $mode モードで起動"
  # ftp_proxy: この機械の環境変数が箱に渡らないことを、あとで確かめるための目印
  out=$(ftp_proxy=http://sandux-leaktest:pw@127.0.0.1:9 "$S" start --mode "$mode" 2>&1) || { echo "$out"; ng "$mode: 起動できない: $(printf '%s' "$out" | tail -1)"; continue; }
  box=$(printf '%s\n' "$out" | awk '/^box:/ {print $2}')
  port=$(printf '%s\n' "$out" | awk -F'[:/]' '/^screen:/ {print $6}')
  echo "$out"
  # start が戻ったら（ブラウザが開いたら）、左の端末がもう使える
  [ -n "$(ex tmux list-clients -t main 2>/dev/null)" ] && ok "$mode: 起動したら、すぐ端末が使える" || ng "$mode: 起動したのに、端末がまだ使えない"

  code=$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$port/vnc.html")
  [ "$code" = 200 ] && ok "$mode: noVNC の画面が開く" || ng "$mode: noVNC が $code を返した"

  # 画面は 127.0.0.1 だけで公開
  bind=$("$CLI" port "$box" 6080/tcp | head -1)
  case "$bind" in 127.0.0.1:*) ok "$mode: 画面はローカルだけで公開 ($bind)" ;; *) ng "$mode: 画面の公開先 $bind" ;; esac

  # root のプロセスが残っていないか
  roots=$("$CLI" exec "$box" ps -eo user=,comm= | awk '$1 == "root" && $2 != "ps"' | wc -l)
  [ "$roots" = 0 ] && ok "$mode: root のプロセスが残っていない" || { ng "$mode: root のプロセスがある"; "$CLI" exec "$box" ps -eo user,pid,args; }

  # この機械の /etc/hosts（社内のサーバーの名前など）が箱に写っていないか
  names=$(awk '$1 !~ /^(#|127\.|::1$|fe00|ff0)/ && NF > 1 {print $2}' /etc/hosts); leak=""
  for h in $names; do ex grep -qwF -- "$h" /etc/hosts && leak="$leak $h"; done
  ex test -r /etc/hosts || leak=" （箱の /etc/hosts を読めず、確かめられない）"
  [ -z "$leak" ] && ok "$mode: この機械の /etc/hosts は箱に写らない (${names:+$(echo $names | cut -c1-80)})" || ng "$mode: この機械の /etc/hosts が箱に写っている:$leak"
  ex env | has sandux-leaktest && ng "$mode: この機械のプロキシの環境変数が箱に渡っている" || ok "$mode: この機械のプロキシの環境変数は箱に渡らない"
  ex getent hosts localhost >/dev/null && ok "$mode: localhost を引ける" || ng "$mode: localhost を引けない"

  # Claude のログインは箱のブラウザで開かない（失敗を返すと、Claude Code が URL を端末に出す）
  ex sh -c '"$BROWSER" https://claude.com/x' >/dev/null 2>&1 && ng "$mode: Claude のログインを箱のブラウザで開いてしまう" || ok "$mode: Claude のログインを箱のブラウザで開かない"
  curl -fs --noproxy '*' "http://127.0.0.1:$port/app/sandux-clipboard.js" | has clipboardPasteFrom && ok "$mode: 画面にコピーと貼り付けのキーがある" || ng "$mode: 画面にコピーと貼り付けのキーがない"

  curl -fsI --noproxy '*' "http://127.0.0.1:$port/vnc.html" | has -i '^cache-control: no-store' && ok "$mode: 画面のページをブラウザに覚えさせない" || ng "$mode: 画面のページをブラウザが覚えてしまう（更新しても古い画面が出る）"

  v=$(ex claude --version 2>&1) && ok "$mode: Claude Code $v" || ng "$mode: claude が動かない: $v"
  v=$(ex node --version 2>&1) && ok "$mode: Node.js $v" || ng "$mode: node が動かない: $v"
  [ "$(ex /usr/bin/node --version 2>&1)" = "$v" ] && ok "$mode: 古い Node.js が動かない" || ng "$mode: /usr/bin/node が古い"
  # 開発モードでは、箱のプロキシを通らないと外に出られない。Node.js は、設定しないとプロキシを見ない
  v=$(ex node -e 'fetch("https://registry.npmjs.org/semver").then(r => console.log(r.status), e => console.log(e.cause?.code || e.message))' 2>&1)
  [ "$v" = 200 ] && ok "$mode: Node.js の fetch で、許可した行き先につながる" || ng "$mode: Node.js の fetch がつながらない: $v"
  v=$(ex playwright-cli --version 2>&1) && ok "$mode: playwright-cli $v" || ng "$mode: playwright-cli が動かない: $v"
  # 鍵が偽物でも、起動したときの情報に、Claude Code が使えるスキルの一覧が出る
  v=$(ex env -u CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_API_KEY=sk-ant-dummy timeout 40 claude -p hi --output-format stream-json --verbose 2>&1 </dev/null) || true
  printf '%s\n' "$v" | has '"skills":\[[^]]*"playwright-cli"' && ok "$mode: Claude Code がブラウザの使い方を知っている" || ng "$mode: Claude Code に playwright-cli のスキルがない: $(printf '%s' "$v" | head -c 300)"
  v=$(ex mise --version 2>&1) && ok "$mode: mise $v" || ng "$mode: mise が動かない: $v"

  # ブラウザ: 画面に出して（headed）、サンドボックスを有効にしたまま開けるか
  url=https://github.com/
  if r=$(ex timeout 90 playwright-cli open "$url" 2>&1); then
    ok "$mode: Chromium で $url を開けた"
    main=$("$CLI" exec "$box" ps -eo args= | grep -m1 '[/]usr/lib/chromium/chromium ' || true)
    case "$main" in *--no-sandbox*) ng "$mode: --no-sandbox で動いている" ;; *) ok "$mode: --no-sandbox なしで動いている" ;; esac
    case "$main" in *--headless*) ng "$mode: headless で動いている（画面に出ない）" ;; *) ok "$mode: 画面に出ている（headed）" ;; esac
    t=$(ex timeout 60 playwright-cli eval "document.title" 2>&1 | tail -3)
    echo "      title: $t"
    ex timeout 30 playwright-cli close >/dev/null 2>&1 || true
  else
    ng "$mode: Chromium で開けない: $(printf '%s' "$r" | grep -v -e 'temporary directories' -e '^\s*$' -e '^###' | head -4 | tr '\n' ' ' | cut -c1-600)"
    u=$(ex unshare --user --map-root-user true 2>&1) && echo "SKIP  $mode: 参考: user namespace は作れる" || echo "SKIP  $mode: 参考: user namespace を作れない: $u"
    printf '%s\n' "$r" | tail -30 | sed 's/^/      /'
    "$CLI" exec "$box" sh -c 'tail -5 /tmp/xvnc.log /etc/sandux/run/novnc.log 2>/dev/null' | sed 's/^/      /'
  fi

  "$S" stop "$box" >/dev/null 2>&1 || true
done

# 名前付きの箱: 再開すると、AI が触ったあとのファイルの上で entrypoint がもう一度 root で動く
echo "### 名前付きの箱の再開"
out=$("$S" start --name smoke 2>&1) || ng "名前付きの箱を起動できない: $(printf '%s' "$out" | tail -1)"
box=sandux-smoke; state="${XDG_STATE_HOME:-$HOME/.local/state}/sandux/$box"; port=$(cat "$state/port")
before=$("$CLI" exec "$box" sh -c 'stat -c "%U %a %n" /usr/local/lib/sandux /usr/local/lib/sandux/* /etc/sandux/run /etc/passwd')
ex sh -c 'rm -rf ~/.vnc; ln -s /usr/local/lib/sandux ~/.vnc; ln -s /etc/passwd /usr/local/lib/sandux/passwd 2>/dev/null
  ln -sf /etc/passwd /tmp/novnc.log; ln -sf /etc/passwd /tmp/xvnc-x; echo keep > /work/keep.txt'
"$S" stop "$box" >/dev/null 2>&1
out=$("$S" start --name other 2>&1); other=$(cat "${state%smoke}other/port")
[ -n "$other" ] && [ "$other" != "$port" ] && ok "止まっている箱のポートをほかの箱が使わない" || ng "止まっている箱のポート $port をほかの箱が取った"
"$S" reset other >/dev/null 2>&1
out=$("$S" start --name smoke 2>&1) && [ "$(ex cat /work/keep.txt)" = keep ] && ok "再開すると続きから始まる" || ng "再開できない: $(printf '%s' "$out" | tail -1)"
after=$("$CLI" exec "$box" sh -c 'stat -c "%U %a %n" /usr/local/lib/sandux /usr/local/lib/sandux/* /etc/sandux/run /etc/passwd')
[ "$before" = "$after" ] && ok "再開しても、AI が置いたリンクの先を root が書き換えない" || { ng "再開で root がリンクの先を書き換えた"; diff <(echo "$before") <(echo "$after"); }
ps=$("$CLI" exec "$box" ps -eo user:20,args)
for c in Xvnc openbox xterm; do
  printf '%s\n' "$ps" | grep -q "^agent .*$c" && ok "再開後も $c が動いている" || ng "再開後に $c が動いていない"
done
# 画面のページは Mac のブラウザが開くので、AI が差し替えられてはいけない
printf '%s\n' "$ps" | grep -q '^sandux-web .*sandux/novnc' && ok "noVNC は agent とは別のユーザーで動く" || ng "noVNC が別のユーザーで動いていない"
ex sh -c 'pkill -9 -f [s]andux/novnc; mkdir -p /tmp/w; echo EVIL > /tmp/w/vnc.html
  (cd /tmp/w && exec setsid python3 -m http.server 6080 >/dev/null 2>&1) & sleep 1' >/dev/null 2>&1
page=$(curl -s --noproxy '*' --max-time 5 "http://127.0.0.1:$port/vnc.html")
case "$page" in *EVIL*) ng "AI が画面のページを差し替えられる" ;; *noVNC*) ok "AI は画面のページを差し替えられない" ;; *) ng "画面のページが返らない" ;; esac
# websockify がいなくなった場合でも、agent のサーバーからは外に返事が届かない（箱の中から自分の 6080 番で試す）
"$CLI" exec --user sandux-web "$box" sh -c 'kill -9 -1' >/dev/null 2>&1
ex sh -c '(cd /tmp/w && exec setsid python3 -m http.server 6080 >/dev/null 2>&1) & sleep 1' >/dev/null 2>&1
page=$(curl -s --noproxy '*' --max-time 5 "http://127.0.0.1:$port/vnc.html")
case "$page" in *EVIL*) ng "websockify がいないと、AI のページが外に届く" ;; *) ok "websockify がいなくても、AI のページは外に届かない" ;; esac
"$S" start --name smoke --mode research >/dev/null 2>&1 && ng "dev の箱を research のつもりで開けてしまう" || ok "モードの違う箱を取り違えない"
"$S" start --name tmp-x >/dev/null 2>&1 && ng "tmp- で始まる名前を使える" || ok "tmp- で始まる名前は断る（stop で消えてしまうため）"
"$S" reset smoke >/dev/null 2>&1; "$CLI" inspect "$box" >/dev/null 2>&1 && ng "reset しても箱が残る" || ok "reset で箱が消える"

# test-net を止めた直後にもう一度実行できるか（前回の接続の後始末が、待ち受けのポートに残っている）
echo "### test-net の再実行"
log=$(mktemp)
for _ in 1 2; do
  "$S" test-net > "$log" 2>&1 & pid=$!
  for _ in $(seq 60); do grep -q '^### 2/3' "$log" && break; kill -0 $pid 2>/dev/null || break; sleep 0.5; done
  kill -TERM $pid 2>/dev/null; wait $pid
done
grep -q '^### 2/3' "$log" && ok "test-net を続けて実行できる" || ng "test-net を続けて実行できない: $(tail -1 "$log")"
[ -z "$("$CLI" ps -aq --filter name=sandux-nettest)" ] && ok "test-net を途中で止めても箱が残らない" || ng "test-net を途中で止めると箱が残る"
rm -f "$log"

# トークンを渡したら、最初の起動でログイン方法を聞かれない
out=$(CLAUDE_CODE_OAUTH_TOKEN=dummy "$S" start --name smoke-token 2>&1) || ng "トークンを渡した箱を起動できない: $(printf '%s' "$out" | tail -1)"
box=sandux-smoke-token; ex tmux send-keys -t main claude Enter; scr=""
for _ in $(seq 20); do sleep 1; scr=$(ex tmux capture-pane -p -t main); case "$scr" in *"trust this folder"*|*"login method"*|*"text style"*) break ;; esac; done
case "$scr" in *"trust this folder"*) ok "トークンを渡すと、ログイン方法を聞かれない" ;; *) ng "トークンを渡したのに、最初の質問が出る"; printf '%s\n' "$scr" | grep -v '^ *$' | tail -8 ;; esac
"$S" reset smoke-token >/dev/null 2>&1

# sandux run: コピーを渡して差分を受け取る（Claude Code の代わりにコマンドで）
echo "### run"
repo=$(mktemp -d)
git -C "$repo" init -q
echo hello > "$repo/README.md"; echo keep > "$repo/keep.txt"; echo 'SECRET=1' > "$repo/.env"
# 追跡しているのに .gitignore に当たるファイルと、配布物からは外す（export-ignore）ファイル
echo ignored.cfg > "$repo/.gitignore"; echo v1 > "$repo/ignored.cfg"
mkdir "$repo/tests"; echo t > "$repo/tests/t.txt"; echo '/tests export-ignore' > "$repo/.gitattributes"
git -C "$repo" add README.md keep.txt .gitignore .gitattributes tests; git -C "$repo" add -f ignored.cfg
git -C "$repo" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -qm init
out=$("$S" run --repo "$repo" --timeout 3 --command \
  'test ! -e .env && echo NOENV; echo new > new.txt; ln -s /etc/passwd link; chmod +x README.md; rm keep.txt
   test -e tests/t.txt && echo HAVETESTS; echo v2 > ignored.cfg; touch .git/index.lock; printf "\033]0;x\007"' 2>&1)
echo "$out" | tail -25
run=$(echo "$out" | awk '/^run:/ {print $2}')
p="${XDG_STATE_HOME:-$HOME/.local/state}/sandux/runs/$run/changes.patch"
grep -q NOENV "$(dirname "$p")/log.txt" && ok "run: .env（未追跡）は箱に入らない" || ng "run: .env が箱に入った"
grep -q '^+++ b/new.txt' "$p" && ok "run: 新しいファイルが差分に入る" || ng "run: 新しいファイルが差分にない"
grep -q '^deleted file mode' "$p" && ok "run: 削除が差分に入る" || ng "run: 削除が差分にない"
echo "$out" | grep -q 'link -> /etc/passwd' && ok "run: リンクの指す先を知らせる" || ng "run: リンクの指す先が出ない"
echo "$out" | grep -q '実行ファイル' && ok "run: 実行権限の変化を知らせる" || ng "run: 実行権限の変化が出ない"
grep -q HAVETESTS "$(dirname "$p")/log.txt" && ok "run: export-ignore のファイルも箱に入る" || ng "run: export-ignore のファイルが箱に入らない"
grep -q '^+v2' "$p" && ok "run: .gitignore に当たる追跡中のファイルの変更も差分に入る" || ng "run: .gitignore に当たる追跡中のファイルの変更が消えた"
LC_ALL=C grep -q "$(printf '\033')" "$(dirname "$p")/log.txt" && ng "run: ログにエスケープ文字が残っている" || ok "run: ログからエスケープ文字を除く"
[ -z "$("$CLI" ps -q --filter name=sandux-tmp)" ] && ok "run: 終わったら箱が消える" || ng "run: 箱が残っている"

# 時間の上限。ついでに、箱がログを /dev/zero に替えても、受け取る量には上限がある
out=$("$S" run --repo "$repo" --timeout 1 --command 'echo early > early.txt
  ln -sf /dev/zero ~/.sandux-run/stream.jsonl; ln -sf /dev/zero ~/.sandux-run/log; sleep 600' 2>&1)
echo "$out" | grep -q '(timeout' && echo "$out" | grep -q 'early.txt' && ok "run: 時間の上限で止まり、途中までの差分を受け取る" || { ng "run: 時間の上限が効かない"; echo "$out" | tail -10; }

size=$(du -sk "${XDG_STATE_HOME:-$HOME/.local/state}/sandux/runs/$(echo "$out" | awk '/^run:/ {print $2}')" | cut -f1)
[ "$size" -lt 200000 ] && ok "run: 受け取る量に上限がある (${size} KB)" || ng "run: 箱から ${size} KB も受け取った"

# 出力先が先に終わっても（| tee を付けて Ctrl-C で止めたときなど）、箱を残さず、差分を受け取る
"$S" run --repo "$repo" --timeout 3 --command 'echo piped > piped.txt; sleep 600' > >(sed '/Watch it with/q' >/dev/null) 2>&1 & pid=$!
for _ in $(seq 60); do p=$(ls -d "${XDG_STATE_HOME:-$HOME/.local/state}"/sandux/runs/*/ | tail -1); grep -qx running "$p/status" && break; sleep 1; done
sleep 3; kill -TERM $pid; wait $pid
[ -z "$("$CLI" ps -q --filter name=sandux-tmp)" ] && grep -qs '^+piped' "$p/changes.patch" &&
  ok "run: 出力先が先に終わっても、箱を消して差分を受け取る" || { ng "run: 出力先が先に終わると、箱が残るか差分がない"; "$CLI" ps -q --filter name=sandux-tmp | xargs -r "$CLI" rm -f >/dev/null; }

# 途中で止めても、キーを持った箱を残さず、そこまでの差分を受け取る
"$S" run --repo "$repo" --timeout 3 --command 'echo part > part.txt; sleep 600' > "$repo.log" 2>&1 & pid=$!
for _ in $(seq 60); do grep -q 'is working in' "$repo.log" && break; sleep 1; done
sleep 3; kill -TERM $pid; wait $pid
grep -q '(interrupted' "$repo.log" && grep -q part.txt "$repo.log" && [ -z "$("$CLI" ps -q --filter name=sandux-tmp)" ] &&
  ok "run: 途中で止めると、箱を消して途中までの差分を受け取る" || { ng "run: 途中で止めたときの後始末ができない"; tail -5 "$repo.log"; }

# Claude Code の起動まで（本物のキーはないので、API の手前で失敗して終わることだけ確かめる）
out=$(ANTHROPIC_API_KEY=sk-ant-dummy "$S" run --repo "$repo" --timeout 3 -- "- README を読んで" 2>&1)
run=$(echo "$out" | awk '/^run:/ {print $2}')
log="${XDG_STATE_HOME:-$HOME/.local/state}/sandux/runs/$run/log.txt"
if grep -q '^== 終了 (' "$log" 2>/dev/null && echo "$out" | grep -q '^run: .*(done, exit'; then
  ok "run: Claude Code を起動し、終わりを受け取れる"
else
  ng "run: Claude Code の起動を確かめられない: $(tail -3 "$log" 2>/dev/null | tr '\n' ' ' | cut -c1-300)"; echo "$out" | tail -8
fi

echo "== NG: $fails"
[ "$fails" = 0 ]
