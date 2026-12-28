#!/bin/bash
# Tests of the image (runs on Linux + Docker; also used in CI)
#   tests/smoke.sh            tests sandux:latest (change with SANDUX_IMAGE)
# Prints the results as "OK/NG ..." lines. Exits with 1 if there is any NG
set -uo pipefail
# Read everything before searching. "... | grep -q" stops reading as soon as it finds a match, so the writer (curl and
# so on) fails, and with pipefail that would count as "not found"
has() { local text; text=$(cat); grep -q "$@" <<< "$text"; }
here="$(cd "$(dirname "$0")/.." && pwd)"
S="${SANDUX_BIN:-$here/cli/target/release/sandux}"; [ -x "$S" ] || { echo "there is no $S (see docs/development.md)"; exit 2; }
export SANDUX_NO_OPEN=1 SANDUX_BACKEND="${SANDUX_BACKEND:-docker}"
CLI="$SANDUX_BACKEND"   # docker / podman
fails=0
ok() { echo "OK    $*"; }
ng() { echo "NG    $*"; fails=$((fails + 1)); }
ex() { "$CLI" exec --user agent "$box" "$@"; }

for mode in dev research; do
  echo "### Start in $mode mode"
  # ftp_proxy: a marker, to check later that this machine's environment variables do not get into the box
  out=$(TZ=Pacific/Auckland ftp_proxy=http://sandux-leaktest:pw@127.0.0.1:9 "$S" start --mode "$mode" 2>&1) || { echo "$out"; ng "$mode: cannot start: $(printf '%s' "$out" | tail -1)"; continue; }
  box=$(printf '%s\n' "$out" | awk '/^box:/ {print $2}')
  port=$(printf '%s\n' "$out" | awk -F'[:/]' '/^screen:/ {print $6}')
  echo "$out"
  # When start returns (and the browser opens), the terminal on the left is already usable
  [ -n "$(ex tmux list-clients -t main 2>/dev/null)" ] && ok "$mode: the terminal is usable as soon as it has started" || ng "$mode: it has started, but the terminal is not usable yet"

  code=$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$port/vnc.html")
  [ "$code" = 200 ] && ok "$mode: the noVNC screen opens" || ng "$mode: noVNC returned $code"

  # The screen is published only on 127.0.0.1
  bind=$("$CLI" port "$box" 6080/tcp | head -1)
  case "$bind" in 127.0.0.1:*) ok "$mode: the screen is published only locally ($bind)" ;; *) ng "$mode: the screen is published on $bind" ;; esac

  # Are any root processes left?
  roots=$("$CLI" exec "$box" ps -eo user=,comm= | awk '$1 == "root" && $2 != "ps"' | wc -l)
  [ "$roots" = 0 ] && ok "$mode: no root processes are left" || { ng "$mode: there are root processes"; "$CLI" exec "$box" ps -eo user,pid,args; }

  # Did this machine's /etc/hosts (names of internal servers and so on) get into the box?
  names=$(awk '$1 !~ /^(#|127\.|::1$|fe00|ff0)/ && NF > 1 {print $2}' /etc/hosts); leak=""
  for h in $names; do ex grep -qwF -- "$h" /etc/hosts && leak="$leak $h"; done
  ex test -r /etc/hosts || leak=" (cannot read the box's /etc/hosts, so this cannot be checked)"
  [ -z "$leak" ] && ok "$mode: this machine's /etc/hosts does not get into the box (${names:+$(echo $names | cut -c1-80)})" || ng "$mode: this machine's /etc/hosts is in the box:$leak"
  ex env | has sandux-leaktest && ng "$mode: this machine's proxy variables are in the box" || ok "$mode: this machine's proxy variables do not get into the box"
  ex getent hosts localhost >/dev/null && ok "$mode: localhost can be looked up" || ng "$mode: localhost cannot be looked up"

  # Claude's login does not open in the box's browser (when that fails, Claude Code prints the URL)
  ex sh -c '"$BROWSER" https://claude.com/x' >/dev/null 2>&1 && ng "$mode: Claude's login opens in the box's browser" || ok "$mode: Claude's login does not open in the box's browser"
  ex sh -c '"$BROWSER" https://github.com/login/device' >/dev/null 2>&1 && ng "$mode: GitHub's login opens in the box's browser" || ok "$mode: GitHub's login does not open in the box's browser"
  ex timeout 20 xdg-open https://claude.ai/login >/dev/null 2>&1; ex ps -eo args= | grep -q '[/]usr/lib/chromium/chromium ' && ng "$mode: xdg-open opens Claude's login in the box" || ok "$mode: nor through xdg-open"
  curl -fs --noproxy '*' "http://127.0.0.1:$port/app/sandux-clipboard.js" | has clipboardPasteFrom && ok "$mode: the screen has the copy and paste keys" || ng "$mode: the screen does not have the copy and paste keys"

  # Another website in the user's browser must not be able to connect to the screen
  for origin in http://evil.example "http://127.0.0.1:$port" http://localhost:9999; do
    code=$(curl -s --noproxy '*' --max-time 2 -o /dev/null -w '%{http_code}' -H 'Connection: Upgrade' -H 'Upgrade: websocket' -H 'Sec-WebSocket-Version: 13' \
      -H 'Sec-WebSocket-Key: dGhlIHNhbXBsZSBub25jZQ==' -H 'Sec-WebSocket-Protocol: binary' -H "Origin: $origin" "http://127.0.0.1:$port/websockify")
    want=101; [ "$origin" != http://evil.example ] || want=403
    [ "$code" = "$want" ] && ok "$mode: a page from $origin gets $code from the screen" || ng "$mode: a page from $origin gets $code from the screen, not $want"
  done

  curl -fsI --noproxy '*' "http://127.0.0.1:$port/vnc.html" | has -i '^cache-control: no-store' && ok "$mode: browsers do not cache the screen's page" || ng "$mode: browsers cache the screen's page (and would show the old one after an update)"

  # Every process, sandux shell included, must be under the box's own system call filter (Docker's comes on top) and
  # without any way to regain privileges
  timeout 5 script -qec "$S shell $box" /dev/null </dev/null >/dev/null 2>&1 & sleep 2
  free=$("$CLI" exec --user root "$box" bash -c 'self=$$; for p in /proc/[0-9]*; do
      [ "${p#/proc/}" = $self ] || awk -v p="$p" '"'"'/^Name/ {n = $2} /^NoNewPrivs/ {a = $2} /^CapBnd/ {b = $2} /^Seccomp_filters/ {c = $2}
        END {if (n != "" && (a != 1 || b !~ /^0+$/ || c < 1)) print n, a, b, c}'"'"' "$p/status" 2>/dev/null; done; true')
  ps=$("$CLI" exec "$box" ps -eo user:20,args)
  printf '%s\n' "$ps" | has '^agent .*tmux attach -t main' && [ -z "$(printf '%s\n' "$free" | grep -v -E '^(awk|bash) ')" ] &&
    ok "$mode: no process has kept privileges or lacks the filter" || ng "$mode: processes with privileges or without the filter: $free"
  [ "$(printf '%s\n' "$ps" | grep -c 'tmux attach -t main')" -ge 2 ] && ok "$mode: sandux shell connects" || ng "$mode: sandux shell does not connect"
  ex sh -c 'cat /proc/1/environ $(pgrep tmux | sed "s#.*#/proc/&/environ#")' | tr '\0' '\n' | has '^SANDUX_\(HOST_ADDRS\|VNC_PASSWORD\)=' &&
    ng "$mode: this machine's addresses are visible in the box" || ok "$mode: this machine's addresses are not visible in the box"
  wait $! 2>/dev/null
  if [ "$mode" = dev ]; then
    printf '%s\n' "$ps" | has '^sandux-proxy .*sandux/proxy' && ok "$mode: the proxy runs as a user of its own" || ng "$mode: the proxy does not run as a user of its own"
    ex curl -sS -o /dev/null -w '%{redirect_url}' http://github.com/a?b 2>&1 | has '^https://github.com/a?b$' && ok "$mode: http:// is sent on to https://" || ng "$mode: http:// is not sent on to https://"
  fi

  [[ $(ex date +%Z) = NZ[DS]T ]] && ok "$mode: the box goes by this machine's time zone" || ng "$mode: the box's time zone is $(ex date +%Z)"
  v=$(ex sh -c 'cd "$(mktemp -d)" && echo "int main(){return 7;}" > a.c && gcc a.c && { ./a.out; test $? = 7; } && python3 -m venv v && v/bin/pip --version' 2>&1) &&
    ok "$mode: there are a C compiler and Python's venv" || ng "$mode: the C compiler or Python's venv does not work: $v"
  v=$(ex sh -c 'cd "$(mktemp -d)" && git init -q && git commit -q --allow-empty -m x && timeout 30 git ls-remote git@github.com:cli/cli HEAD' 2>&1) && [ ${#v} -gt 40 ] &&
    ok "$mode: git commits, and takes git@github.com: addresses" || ng "$mode: git does not commit, or not take git@github.com: addresses: $v"

  v=$(ex tmux run-shell 'echo "$XDG_CURRENT_DESKTOP $XDG_SESSION_TYPE"' 2>&1); [ "$v" = "openbox x11" ] && ok "$mode: programs can tell which desktop this is" || ng "$mode: programs cannot tell which desktop this is ($v)"
  v=$(ex sh -c 'echo "def f(): pass" > /tmp/a.py; vim -es -u /etc/vim/vimrc -c "syntax on" -c "redir! > /tmp/v | silent echo &mouse . synIDattr(synID(1,1,1),\"name\") | redir END" -c "qa!" /tmp/a.py; tr -d "\n" < /tmp/v' 2>&1)
  [ "$v" = pythonStatement ] && ok "$mode: Vim works, with colors, and leaves the mouse alone" || ng "$mode: Vim does not work as it should ($v)"

  v=$(ex claude --version 2>&1) && ok "$mode: Claude Code $v" || ng "$mode: claude does not work: $v"
  v=$(ex node --version 2>&1) && ok "$mode: Node.js $v" || ng "$mode: node does not work: $v"
  [ "$(ex /usr/bin/node --version 2>&1)" = "$v" ] && ok "$mode: the old Node.js is not used" || ng "$mode: /usr/bin/node is the old one"
  # In dev mode, only the box's proxy leads outside. Node.js does not look at the proxy unless told to
  v=$(ex node -e 'fetch("https://registry.npmjs.org/semver").then(r => console.log(r.status), e => console.log(e.cause?.code || e.message))' 2>&1)
  [ "$v" = 200 ] && ok "$mode: Node.js's fetch reaches an allowed host" || ng "$mode: Node.js's fetch does not connect: $v"
  v=$(ex playwright-cli --version 2>&1) && ok "$mode: playwright-cli $v" || ng "$mode: playwright-cli does not work: $v"
  # Even with a fake key, what Claude Code prints at startup includes the skills it can use
  v=$(ex env -u CLAUDE_CODE_OAUTH_TOKEN ANTHROPIC_API_KEY=sk-ant-dummy timeout 40 claude -p hi --output-format stream-json --verbose 2>&1 </dev/null) || true
  printf '%s\n' "$v" | has '"skills":\[[^]]*"playwright-cli"' && ok "$mode: Claude Code knows how to use the browser" || ng "$mode: Claude Code does not have the playwright-cli skill: $(printf '%s' "$v" | head -c 300)"
  ex test -s /etc/claude-code/CLAUDE.md && ok "$mode: Claude Code is told about the box" || ng "$mode: Claude Code is not told about the box"
  printf '%s\n' "$v" | has '"name":"desktop","status":"connected"' && ok "$mode: Claude Code can use the desktop" || ng "$mode: Claude Code does not have the desktop tools: $(printf '%s' "$v" | grep -o '"mcp_servers":[^]]*' | head -c 300)"
  v=$(ex mise --version 2>&1) && ok "$mode: mise $v" || ng "$mode: mise does not work: $v"

  v=$(ex gh --version 2>&1) && ok "$mode: $(printf '%s' "$v" | head -1)" || ng "$mode: gh does not work: $v"
  # Without a real token, being refused by GitHub shows that it got there
  v=$(ex env GH_TOKEN=dummy timeout 30 gh api user 2>&1); printf '%s' "$v" | has 'Bad credentials' && ok "$mode: gh reaches GitHub" || ng "$mode: gh does not reach GitHub: $v"

  # The browser: does it open on the screen (headed), with its sandbox on?
  url=https://github.com/
  if r=$(ex timeout 90 playwright-cli open "$url" 2>&1); then
    ok "$mode: Chromium opened $url"
    main=$("$CLI" exec "$box" ps -eo args= | grep -m1 '[/]usr/lib/chromium/chromium ' || true)
    case "$main" in *--no-sandbox*) ng "$mode: it runs with --no-sandbox" ;; *) ok "$mode: it runs without --no-sandbox" ;; esac
    case "$main" in *--headless*) ng "$mode: it runs headless (not on the screen)" ;; *) ok "$mode: it is on the screen (headed)" ;; esac
    # Side by side, and nothing sticks out of the screen or goes under the taskbar (24 pixels)
    g=$("$CLI" exec -i --user agent "$box" python3 - < "$here/tests/windows.py" 2>&1 | tr '\n' ' ')
    read -r _ sw sh _ l1 t1 r1 b1 _ l2 t2 r2 b2 rest <<< "$g"
    [ "$l1 $t1" = "0 0" ] && [ "$r1" -le $((sw / 2)) ] && [ "$b1" -le $((sh - 24)) ] && [ "$b1" -gt $((sh * 9 / 10)) ] &&
      [ "$l2 $t2 $r2 $b2" = "$((sw / 2)) 0 $sw $((sh - 24))" ] && [ -z "$rest" ] &&
      ok "$mode: the terminal is on the left half and the browser on the right half ($g)" || ng "$mode: the windows overlap or stick out ($g)"
    "$CLI" exec -d --user agent "$box" python3 -m http.server --bind 127.0.0.1 -d /usr/share/novnc/app 8000; sleep 1
    ex timeout 60 playwright-cli goto http://localhost:8000/recover.html 2>&1 | has 'URL: http://localhost:8000' &&
      ex timeout 60 playwright-cli eval 'document.scripts.length > 0 && !document.title.includes("Filtered")' 2>&1 | has '^true' &&
      ok "$mode: the browser opens a web app in the box (localhost)" || ng "$mode: the browser cannot open localhost"
    ex timeout 60 sh -c '"$BROWSER" http://localhost:8000/recover.html#opened'; v=$(ex timeout 60 playwright-cli eval location.href 2>&1)
    printf '%s\n' "$v" | has '#opened' && [ "$(ex ps -eo args= | grep '[/]usr/lib/chromium/chromium ' | grep -vc -- --type=)" = 1 ] &&
      ok "$mode: links from programs open in the same browser" || ng "$mode: links from programs do not open in the same browser: $v"
    ex timeout 60 xdg-open http://localhost:8000/recover.html#xdg >/dev/null 2>&1; v=$(ex timeout 60 playwright-cli eval location.href 2>&1)
    printf '%s\n' "$v" | has '#xdg' && [ "$(ex ps -eo args= | grep '[/]usr/lib/chromium/chromium ' | grep -vc -- --type=)" = 1 ] &&
      ok "$mode: and through xdg-open as well" || ng "$mode: xdg-open does not open links in the same browser: $v"
    ex timeout 60 playwright-cli goto "$url" >/dev/null 2>&1
    t=$(ex timeout 60 playwright-cli eval "document.title" 2>&1 | tail -3)
    echo "      title: $t"
    ex timeout 30 playwright-cli close >/dev/null 2>&1 || true
    if [ "$mode" = dev ]; then      # the tools with which Claude Code uses the desktop
      out=$(timeout 120 "$here/tests/desktop.py" "$CLI" "$box" 2>&1); printf '%s\n' "$out"
      printf '%s\n' "$out" | has '^== NG: 0$' || ng "$mode: the desktop tools do not work (see above)"
      out=$(timeout 120 "$here/tests/browser.sh" "$CLI" "$box" 2>&1); printf '%s\n' "$out"
      printf '%s\n' "$out" | has '^== NG: 0$' || ng "$mode: a person cannot use files in the browser (see above)"
    fi
  else
    ng "$mode: Chromium cannot open it: $(printf '%s' "$r" | grep -v -e 'temporary directories' -e '^\s*$' -e '^###' | head -4 | tr '\n' ' ' | cut -c1-600)"
    u=$(ex unshare --user --map-root-user true 2>&1) && echo "SKIP  $mode: for reference: user namespaces can be made" || echo "SKIP  $mode: for reference: user namespaces cannot be made: $u"
    printf '%s\n' "$r" | tail -30 | sed 's/^/      /'
    "$CLI" exec "$box" sh -c 'tail -5 /tmp/xvnc.log /etc/sandux/run/novnc.log 2>/dev/null' | sed 's/^/      /'
  fi

  if [ "$mode" = dev ]; then
    w=$(mktemp -d); mkdir "$w/in"; echo one > "$w/in/a 日本.sh"; chmod +x "$w/in/a 日本.sh"; ln -s "a 日本.sh" "$w/in/l"
    v=$("$S" cp "$w/in" "$box:" 2>&1 && ex sh -c 'test -x "/work/in/a 日本.sh" && echo two >> /work/in/l' 2>&1 && "$S" cp "$box:in" "$w/out" 2>&1) &&
      [ "$(cat "$w/out/l")" = "one
two" ] && [ -x "$w/out/a 日本.sh" ] && ok "$mode: cp copies a folder into the box and back" || ng "$mode: cp does not copy: $v"
    "$S" cp "$w/in" "$box:" >/dev/null 2>&1 && ng "$mode: cp replaces what is in the box" || ok "$mode: cp does not replace what is in the box"
    "$S" cp --force "$w/in" "$box:" >/dev/null 2>&1 && [ "$(ex cat /work/in/l)" = one ] && ok "$mode: cp --force does" || ng "$mode: cp --force does not replace what is in the box"
    rm -rf "$w"
  fi
  "$S" stop "$box" >/dev/null 2>&1 || true
done

# Named boxes: on resuming, the entrypoint runs as root again on top of files that the AI has touched
echo "### Resume a named box"
out=$("$S" start --name smoke 2>&1) || ng "cannot start a named box: $(printf '%s' "$out" | tail -1)"
box=sandux-smoke; state="${XDG_STATE_HOME:-$HOME/.local/state}/sandux/$box"; port=$(cat "$state/port")
before=$("$CLI" exec "$box" sh -c 'stat -c "%U %a %n" /usr/local/lib/sandux /usr/local/lib/sandux/* /etc/sandux/run /etc/passwd')
ex sh -c 'rm -rf ~/.vnc; ln -s /usr/local/lib/sandux ~/.vnc; ln -s /etc/passwd /usr/local/lib/sandux/passwd 2>/dev/null
  ln -sf /etc/passwd /tmp/novnc.log; ln -sf /etc/passwd /tmp/xvnc-x; echo keep > /work/keep.txt'
# The allowlist of a running box
reach() { ex curl -s -o /dev/null --max-time 15 -w '%{http_connect}' "https://$1/"; }
[ "$(reach example.com)" = 403 ] && "$S" blocked smoke | has '  example\.com$' && ok "blocked lists a host that was refused" || ng "blocked does not list a host that was refused: $("$S" blocked smoke 2>&1)"
ex /usr/local/lib/sandux/allowlist add example.com >/dev/null 2>&1; [ "$(reach example.com)" = 403 ] && ok "the AI cannot allow hosts" || ng "the AI can allow hosts"
"$S" allow smoke example.com >/dev/null 2>&1; [ "$(reach example.com)" = 200 ] && ok "allow works at once" || ng "allow does not work"
"$S" stop "$box" >/dev/null 2>&1
out=$("$S" start --name other 2>&1); other=$(cat "${state%smoke}other/port")
[ -n "$other" ] && [ "$other" != "$port" ] && ok "another box does not use a stopped box's port" || ng "another box took the stopped box's port $port"
"$S" reset other >/dev/null 2>&1
out=$("$S" start --name smoke 2>&1) && [ "$(ex cat /work/keep.txt)" = keep ] && ok "it carries on where it was when resumed" || ng "cannot resume: $(printf '%s' "$out" | tail -1)"
[ "$(reach example.com)" = 200 ] && ok "what was allowed stays allowed when resumed" || ng "what was allowed is lost when resumed"
"$S" allow smoke --remove example.com >/dev/null 2>&1; [ "$(reach example.com)" = 403 ] && ok "allow --remove takes it back" || ng "allow --remove does not take it back"
after=$("$CLI" exec "$box" sh -c 'stat -c "%U %a %n" /usr/local/lib/sandux /usr/local/lib/sandux/* /etc/sandux/run /etc/passwd')
[ "$before" = "$after" ] && ok "on resuming, root does not write through links that the AI left" || { ng "on resuming, root wrote through a link"; diff <(echo "$before") <(echo "$after"); }
ps=$("$CLI" exec "$box" ps -eo user:20,args)
for c in Xvnc openbox xterm; do
  printf '%s\n' "$ps" | grep -q "^agent .*$c" && ok "$c runs after resuming" || ng "$c does not run after resuming"
done
# Ending the shell must not end the box (the box checks every 5 seconds whether tmux is still there)
ex tmux send-keys -t main 'exit' Enter; sleep 7
[ "$(ex tmux list-panes -t main -F '#{pane_dead}' 2>&1)" = 0 ] && ok "exit in the terminal starts a new shell, and does not stop the box" || ng "exit in the terminal stops the box"
# The user's own browser opens the screen's page, so the AI must not be able to replace it
printf '%s\n' "$ps" | grep -q '^sandux-web .*sandux/novnc' && ok "noVNC runs as a different user from agent" || ng "noVNC does not run as a different user"
ex sh -c 'pkill -9 -f [s]andux/novnc; mkdir -p /tmp/w; echo EVIL > /tmp/w/vnc.html
  (cd /tmp/w && exec setsid python3 -m http.server 6080 >/dev/null 2>&1) & sleep 1' >/dev/null 2>&1
page=$(curl -s --noproxy '*' --max-time 5 "http://127.0.0.1:$port/vnc.html")
case "$page" in *EVIL*) ng "the AI can replace the screen's page" ;; *noVNC*) ok "the AI cannot replace the screen's page" ;; *) ng "the screen's page does not come back" ;; esac
# Even if websockify is gone, a server run by agent cannot answer to the outside (tried on port 6080 from inside the box)
"$CLI" exec --user sandux-web "$box" sh -c 'kill -9 -1' >/dev/null 2>&1
ex sh -c '(cd /tmp/w && exec setsid python3 -m http.server 6080 >/dev/null 2>&1) & sleep 1' >/dev/null 2>&1
page=$(curl -s --noproxy '*' --max-time 5 "http://127.0.0.1:$port/vnc.html")
case "$page" in *EVIL*) ng "without websockify, the AI's page gets outside" ;; *) ok "even without websockify, the AI's page does not get outside" ;; esac
"$S" start --name smoke --mode research >/dev/null 2>&1 && ng "a dev box can be opened as if it were research" || ok "boxes of different modes are not mixed up"
"$S" start --name tmp-x >/dev/null 2>&1 && ng "names starting with tmp- are accepted" || ok "names starting with tmp- are refused (stop would delete the box)"
"$S" reset smoke >/dev/null 2>&1; "$CLI" inspect "$box" >/dev/null 2>&1 && ng "the box is still there after reset" || ok "reset deletes the box"

# Can test-net run again right after it was stopped? (what is left of the last connections is still on the listening port)
echo "### Run test-net again"
log=$(mktemp)
for _ in 1 2; do
  "$S" test-net > "$log" 2>&1 & pid=$!
  for _ in $(seq 60); do grep -q '^### 2/3' "$log" && break; kill -0 $pid 2>/dev/null || break; sleep 0.5; done
  kill -TERM $pid 2>/dev/null; wait $pid
done
grep -q '^### 2/3' "$log" && ok "test-net can run twice in a row" || ng "test-net cannot run twice in a row: $(tail -1 "$log")"
[ -z "$("$CLI" ps -aq --filter name=sandux-nettest)" ] && ok "stopping test-net halfway leaves no boxes" || ng "stopping test-net halfway leaves boxes"
rm -f "$log"

# With a token passed in, the first start does not ask how to log in
out=$(CLAUDE_CODE_OAUTH_TOKEN=dummy "$S" start --name smoke-token 2>&1) || ng "cannot start a box with a token: $(printf '%s' "$out" | tail -1)"
box=sandux-smoke-token; ex tmux send-keys -t main claude Enter; scr=""
for _ in $(seq 20); do sleep 1; scr=$(ex tmux capture-pane -p -t main); case "$scr" in *"trust this folder"*|*"login method"*|*"text style"*) break ;; esac; done
case "$scr" in *"trust this folder"*) ok "with a token, it does not ask how to log in" ;; *) ng "in spite of the token, the first question appears"; printf '%s\n' "$scr" | grep -v '^ *$' | tail -8 ;; esac
"$S" reset smoke-token >/dev/null 2>&1

# sandux run: pass a copy, take back the diff (with a command in place of Claude Code)
echo "### run"
repo=$(mktemp -d)
git -C "$repo" init -q
echo hello > "$repo/README.md"; echo keep > "$repo/keep.txt"; echo 'SECRET=1' > "$repo/.env"
# A tracked file that matches .gitignore, and one that is kept out of releases (export-ignore)
echo ignored.cfg > "$repo/.gitignore"; echo v1 > "$repo/ignored.cfg"
mkdir "$repo/tests"; echo t > "$repo/tests/t.txt"; echo '/tests export-ignore' > "$repo/.gitattributes"
git -C "$repo" add README.md keep.txt .gitignore .gitattributes tests; git -C "$repo" add -f ignored.cfg
git -C "$repo" -c user.name=t -c user.email=t@t -c commit.gpgsign=false commit -qm init
out=$("$S" run --repo "$repo" --timeout 3 --command \
  'test ! -e .env && echo NOENV; echo new > new.txt; ln -s /etc/passwd link; chmod +x README.md; rm keep.txt
   test -e tests/t.txt && echo HAVETESTS; echo v2 > ignored.cfg; touch .git/index.lock; printf "\033]0;x\007"
   echo "print(1)" > m.py; python3 -c "import m"; echo report > ~/out/report.txt; ln -s /etc/passwd ~/out/bad; sleep 600 & echo LAST' 2>&1)
echo "$out" | tail -25
run=$(echo "$out" | awk '/^run:/ {print $2}')
p="${XDG_STATE_HOME:-$HOME/.local/state}/sandux/runs/$run/changes.patch"
started=${run#*-}; took=$(( $(date +%s) - $(date -d "${run%%-*} ${started:0:2}:${started:2:2}:${started:4:2}" +%s) ))
grep -q '^LAST' "$(dirname "$p")/log.txt" && [ "$took" -lt 60 ] && ok "run: it does not wait for what is left running in the background ($took s)" || ng "run: it waits for what is left running in the background ($took s)"
[ "$(cat "$(dirname "$p")/out/report.txt")" = report ] && [ ! -L "$(dirname "$p")/out/bad" ] && ok "run: files in ~/out are taken as well" || ng "run: files in ~/out are not taken"
grep -q pycache "$p" && ng "run: __pycache__ is in the diff" || ok "run: __pycache__ is not in the diff"
grep -q NOENV "$(dirname "$p")/log.txt" && ok "run: .env (untracked) does not get into the box" || ng "run: .env got into the box"
grep -q '^+++ b/new.txt' "$p" && ok "run: a new file is in the diff" || ng "run: a new file is not in the diff"
grep -q '^deleted file mode' "$p" && ok "run: a deletion is in the diff" || ng "run: a deletion is not in the diff"
echo "$out" | grep -q 'link -> /etc/passwd' && ok "run: it says where a link points" || ng "run: it does not say where a link points"
echo "$out" | grep -q 'executable file' && ok "run: it warns about changed executable bits" || ng "run: it does not warn about changed executable bits"
grep -q HAVETESTS "$(dirname "$p")/log.txt" && ok "run: export-ignore files get into the box too" || ng "run: export-ignore files do not get into the box"
grep -q '^+v2' "$p" && ok "run: changes to tracked files that match .gitignore are in the diff" || ng "run: changes to tracked files that match .gitignore are lost"
LC_ALL=C grep -q "$(printf '\033')" "$(dirname "$p")/log.txt" && ng "run: escape characters are left in the log" || ok "run: escape characters are removed from the log"
[ -z "$("$CLI" ps -q --filter name=sandux-tmp)" ] && ok "run: the box is gone at the end" || ng "run: the box is still there"

# The time limit. Also: even if the box replaces the log with /dev/zero, there is a limit on how much is taken
out=$("$S" run --repo "$repo" --timeout 1 --command 'echo early > early.txt
  ln -sf /dev/zero ~/.sandux-run/stream.jsonl; ln -sf /dev/zero ~/.sandux-run/log; sleep 600' 2>&1)
echo "$out" | grep -q '(timeout' && echo "$out" | grep -q 'early.txt' && ok "run: it stops at the time limit, and takes the diff so far" || { ng "run: the time limit does not work"; echo "$out" | tail -10; }

size=$(du -sk "${XDG_STATE_HOME:-$HOME/.local/state}/sandux/runs/$(echo "$out" | awk '/^run:/ {print $2}')" | cut -f1)
[ "$size" -lt 200000 ] && ok "run: there is a limit on how much is taken (${size} KB)" || ng "run: took as much as ${size} KB from the box"

# Even if the reader of the output ends first (stopped with Ctrl-C while piped to tee, say), leave no box and take the diff
"$S" run --repo "$repo" --timeout 3 --command 'echo piped > piped.txt; sleep 600' > >(sed '/Watch it with/q' >/dev/null) 2>&1 & pid=$!
for _ in $(seq 60); do p=$(ls -d "${XDG_STATE_HOME:-$HOME/.local/state}"/sandux/runs/*/ | tail -1); grep -qx running "$p/status" && break; sleep 1; done
sleep 3; kill -TERM $pid; wait $pid
[ -z "$("$CLI" ps -q --filter name=sandux-tmp)" ] && grep -qs '^+piped' "$p/changes.patch" &&
  ok "run: if the reader of the output ends first, it still deletes the box and takes the diff" || { ng "run: if the reader of the output ends first, the box stays or there is no diff"; "$CLI" ps -q --filter name=sandux-tmp | xargs -r "$CLI" rm -f >/dev/null; }

# When stopped halfway, leave no box holding a key, and take the diff so far
"$S" run --repo "$repo" --timeout 3 --command 'echo part > part.txt; sleep 600' > "$repo.log" 2>&1 & pid=$!
for _ in $(seq 60); do grep -q 'is working in' "$repo.log" && break; sleep 1; done
sleep 3; kill -TERM $pid; wait $pid
grep -q '(interrupted' "$repo.log" && grep -q part.txt "$repo.log" && [ -z "$("$CLI" ps -q --filter name=sandux-tmp)" ] &&
  ok "run: when stopped halfway, it deletes the box and takes the diff so far" || { ng "run: it does not clean up when stopped halfway"; tail -5 "$repo.log"; }

# Up to starting Claude Code (there is no real key, so only check that it fails at the API and ends)
out=$(ANTHROPIC_API_KEY=sk-ant-dummy "$S" run --repo "$repo" --timeout 3 -- "- read the README" 2>&1)
run=$(echo "$out" | awk '/^run:/ {print $2}')
log="${XDG_STATE_HOME:-$HOME/.local/state}/sandux/runs/$run/log.txt"
if grep -q '^== finished (' "$log" 2>/dev/null && echo "$out" | grep -q '^run: .*(done, exit'; then
  ok "run: it starts Claude Code, and notices when it ends"
  echo "$out" | grep -q '^== What Claude said at the end' && ok "run: it shows the last message" || ng "run: it does not show the last message: $(echo "$out" | tail -5)"
else
  ng "run: cannot tell whether Claude Code started: $(tail -3 "$log" 2>/dev/null | tr '\n' ' ' | cut -c1-300)"; echo "$out" | tail -8
fi

echo "== NG: $fails"
[ "$fails" = 0 ]
