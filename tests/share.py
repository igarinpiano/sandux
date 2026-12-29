#!/usr/bin/env python3
"""Tests of the gate that sandux share puts before a box's screen. Runs no boxes and no real tunnels: a made-up "docker" and "tunnels"
answer, and a server in here stands for the screen. (Also run on macOS)
Prints the results as "OK/NG ..." lines. Exits with 1 if there is any NG"""
import base64
import http.server
import os
import pathlib
import re
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time

here = pathlib.Path(__file__).resolve().parent.parent
sandux = os.environ.get("SANDUX_BIN", str(here / "cli/target/release/sandux"))
if not os.access(sandux, os.X_OK):
    sys.exit(f"there is no {sandux} (see docs/development.md)")
t = pathlib.Path(tempfile.mkdtemp())
fails = 0


def check(what, ok, more=""):
    global fails
    fails += not ok
    print(f"OK    {what}" if ok else f"NG    {what}\n      {more}", flush=True)


# ---------------------------------------------------------------- the screen
seen = []


class Screen(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        seen.append((self.path, dict(self.headers.items())))
        if self.headers.get("Upgrade"):
            self.wfile.write(b"HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: x\r\n"
                             b"Set-Cookie: evil=1\r\n\r\nhello")
            while data := self.connection.recv(4096):       # says everything back, in capitals
                self.connection.sendall(data.upper())
            self.close_connection = True
            return
        body = b"x" * 300_000 if self.path == "/large" else b"the page"
        self.send_response(200)
        for name, value in (("Content-Type", "text/html"), ("Content-Length", str(len(body))), ("Set-Cookie", "evil=1"),
                            ("Access-Control-Allow-Origin", "*"), ("Refresh", "0; url=https://evil.example")):
            self.send_header(name, value)
        self.end_headers()
        if self.command != "HEAD":
            self.wfile.write(body)

    do_HEAD = do_GET

    def log_message(self, *_):
        pass


screen = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Screen)
threading.Thread(target=screen.serve_forever, daemon=True).start()

# ---------------------------------------------------------------- the box
box = t / "state/sandux/sandux-lab"
box.mkdir(parents=True)
(box / "port").write_text(f"{screen.server_port}\n")
(box / "vnc-password").write_text("Pass1234\n")
(t / "bin").mkdir()
(t / "bin/docker").write_text(f"""#!/bin/sh
if [ -e {t}/gone ]; then [ "$1" = ps ]; exit; fi
case "$1" in inspect) echo true ;; ps) echo sandux-lab ;; esac
""")
# Tunnels that say what the real ones do (and note how they were called)
tunnels = {
    "tailscale": "Available within your tailnet:\n\nhttps://my-mac.tail1234.ts.net\n|-- / proxy http://127.0.0.1:PORT\n\nPress Ctrl+C to exit.",
    "cloudflared": "INF Thank you for trying Cloudflare Tunnel. (https://developers.cloudflare.com/cloudflare-one/connections/connect-apps)\n"
                   "INF |  Your quick Tunnel has been created! Visit it at (it may take some time to be reachable):  |\n"
                   "INF |  https://some-random-words.trycloudflare.com                                               |",
    "ngrok": 'lvl=info msg="open config file"\nlvl=info msg="started tunnel" obj=tunnels name=command_line addr=http://localhost:1 url=https://ab12.ngrok-free.app',
}
for name, says in tunnels.items():
    (t / "bin" / name).write_text(f"""#!/bin/sh
echo "{name} $*" >> {t}/called
[ ! -e {t}/broken ] || {{ echo "ERR it does not work today" >&2; exit 1; }}
cat <<'X'
{says}
X
echo $$ > {t}/pid; sleep 1000 & echo $! >> {t}/pid; wait
""")
for f in (t / "bin").iterdir():
    f.chmod(0o755)
env = {k: v for k, v in os.environ.items() if not k.startswith("XDG_")} | {
    "PATH": f"{t}/bin:{os.environ['PATH']}", "HOME": str(t), "XDG_STATE_HOME": str(t / "state"), "SANDUX_BACKEND": "docker",
    "ANTHROPIC_API_KEY": "sk-do-not-tell"}


class Share:
    """sandux share, running"""

    def __init__(self, *args):
        self.log = t / "log"
        self.p = subprocess.Popen([sandux, "share", *args], env=env, stdin=subprocess.DEVNULL, stdout=self.log.open("w"),
                                  stderr=subprocess.STDOUT, start_new_session=True)
        for _ in range(150):
            if self.p.poll() is not None or "whoever has the code" in self.said():
                break
            time.sleep(0.1)
        code = re.search(r"^code: +(\S+)", self.said(), re.M)
        self.code = code[1] if code else ""

    def said(self):
        return self.log.read_text(errors="replace")

    def end(self, sig=signal.SIGINT):
        if self.p.poll() is None:
            self.p.send_signal(sig)
        return self.p.wait(20)


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


def ask(first, *fields, body=b"", raw=None, wait=10):
    """Sends a request the way a tunnel does, and returns (status, fields, body)"""
    with socket.create_connection(("127.0.0.1", port), 10) as s:
        s.settimeout(wait)
        s.sendall(raw if raw is not None else "\r\n".join([f"{first} HTTP/1.1", *fields, "", ""]).encode() + body)
        data = b""
        try:
            while part := s.recv(65536):
                data += part
        except (TimeoutError, ConnectionError):
            pass
    head, _, rest = data.partition(b"\r\n\r\n")
    lines = head.decode(errors="replace").split("\r\n")
    status = int(lines[0].split(" ")[1]) if len(lines[0].split(" ")) > 1 else 0
    return status, {k.lower(): v.strip() for k, _, v in (line.partition(":") for line in lines[1:])}, rest.decode(errors="replace")


HOST, ORIGIN, HTTPS = "Host: box.example.com", "Origin: https://box.example.com", "X-Forwarded-Proto: https"


def enter(code, *fields):
    return ask("POST /sandux/enter", *(fields or (HOST, ORIGIN, HTTPS)), f"Content-Length: {len(code)}", body=code.encode())


try:
    print("### Without a tunnel (for one of your own)", flush=True)
    port = free_port()
    s = Share("lab", "--port", str(port))
    check("it says where to point it, and the code", f"http://127.0.0.1:{port}" in s.said() and re.fullmatch(r"([a-z2-9]{5}-){3}[a-z2-9]{5}", s.code), s.said())
    with socket.socket() as other:
        other.settimeout(2)
        mine = socket.gethostbyname(socket.gethostname()) if sys.platform != "darwin" else "127.0.0.1"
        check("it listens on this machine only", mine.startswith("127.") or other.connect_ex((mine, port)) != 0)

    print("### Without the code", flush=True)
    status, fields, page = ask("GET /", HOST)
    check("there is only the page that asks for it", status == 200 and "Enter the code" in page and "NONCE" not in page, page[:300])
    check("which nobody can put in a frame, keep or add to", fields.get("x-frame-options") == "DENY" and fields.get("cache-control") == "no-store"
          and "default-src 'none'" in fields.get("content-security-policy", ""), fields)
    for what in ("GET /vnc.html", "GET /app/ui.js", "GET /websockify", "GET /../../etc/passwd", "HEAD /vnc.html", "GET //x"):
        ask(what, HOST)
    ws = ("Upgrade: websocket", "Connection: Upgrade", "Sec-WebSocket-Key: a", "Sec-WebSocket-Version: 13")
    check("no way to the screen itself", ask("GET /websockify", HOST, ORIGIN, *ws)[0] == 403)
    check("nor with a made-up cookie", ask("GET /websockify", HOST, ORIGIN, *ws, "Cookie: __Host-sandux=; sandux=x")[0] == 403)
    check("nothing of all this reached the box", not seen, seen)
    start = time.time()
    check("a wrong code is refused", enter("aaaaa-bbbbb-ccccc-ddddd")[0] == 403 and enter("")[0] == 403)
    check("and takes a second each", time.time() - start > 2)
    check("a right one from the page of another site too", enter(s.code, HOST, "Origin: https://evil.example")[0] == 400 and enter(s.code, HOST)[0] == 400)
    check("the terminal says that somebody tried", "wrong code (number 1)" in s.said(), s.said())
    for what, raw in (("no request", b"\x16\x03\x01\x02\x00\x01\x00\x01\xfc\x03\x03\r\n\r\n"), ("one without an end", b"GET / HTTP/1.1\r\nA: " + b"x" * 40000),
                      ("a line that goes on in the next", b"GET / HTTP/1.1\r\nHost: a\r\n b: c\r\n\r\n"), ("only line feeds", b"GET / HTTP/1.1\n\n"),
                      ("a whole address", b"GET http://127.0.0.1/ HTTP/1.1\r\n\r\n")):
        check(f"{what}: refused", ask("", raw=raw)[0] == 400)
    check("only GET and HEAD, without anything after them", {ask(f"{m} /", HOST)[0] for m in ("PUT", "DELETE", "OPTIONS", "CONNECT", "POST")} == {405}
          and ask("GET /", HOST, "Content-Length: 5", body=b"GET /")[0] == 405 and ask("GET /", HOST, "Transfer-Encoding: chunked")[0] == 405)

    print("### With the code", flush=True)
    status, fields, text = enter(s.code.upper().replace("-", " "), HOST, ORIGIN, HTTPS, "CF-Connecting-IP: 203.0.113.9", "User-Agent: (iPhone; x\x1b[2J)")
    check("(control characters are refused)", status == 400)
    status, fields, text = enter(s.code.upper().replace("-", " "), HOST, ORIGIN, HTTPS, "CF-Connecting-IP: 203.0.113.9", "User-Agent: Mozilla (iPhone; x)")
    cookie = fields.get("set-cookie", "")
    check("the right one opens the door, however it is typed", status == 200 and text.endswith("#password=Pass1234"), (status, text))
    check("over https, with the strictest cookie", all(w in cookie for w in ("__Host-sandux=", "HttpOnly", "Secure", "SameSite=Strict", "Path=/")), cookie)
    check("the terminal says so, and where from", "somebody entered the code (203.0.113.9, iPhone)" in s.said(), s.said())
    mine = f"Cookie: a=b; {cookie.split(';')[0]}"
    status, fields, _ = ask("GET /", HOST, mine)
    check("then the address leads to the screen", status == 302 and fields.get("location", "").startswith("vnc.html?autoconnect=1"), fields)
    status, fields, page = ask("GET /vnc.html?autoconnect=1", HOST, mine, "Authorization: Basic x", "X-Forwarded-For: 203.0.113.9", "Tailscale-User-Login: me@example.com",
                               "Accept: text/html")
    check("the box's page comes", status == 200 and page == "the page", (status, page))
    path, got = seen[-1]
    check("the box does not learn who asks, nor the cookie", path == "/vnc.html?autoconnect=1" and not {k.lower() for k in got} - {"host", "origin", "accept", "connection"}, got)
    check("nor can it set cookies, let other sites read, or send the visitor away", not {"set-cookie", "access-control-allow-origin", "refresh"} & fields.keys(), fields)
    check("a large file comes whole", len(ask("GET /large", HOST, mine)[2]) == 300_000)
    check("HEAD too, without a body", ask("HEAD /large", HOST, mine)[2] == "")
    check("another site cannot connect to the screen", ask("GET /websockify", HOST, "Origin: https://evil.example", *ws, mine)[0] == 403
          and ask("GET /websockify", HOST, "Origin: null", *ws, mine)[0] == 403 and ask("GET /websockify", HOST, *ws, mine)[0] == 403)
    for what, fields in (("the name in Host", (HOST, ORIGIN)), ("the name in X-Forwarded-Host", ("Host: 127.0.0.1:7000", "X-Forwarded-Host: box.example.com", ORIGIN))):
        with socket.create_connection(("127.0.0.1", port), 10) as c:
            c.settimeout(10)
            c.sendall("\r\n".join(["GET /websockify HTTP/1.1", *fields, *ws, mine, "", "early"]).encode())
            data = b""
            while b"EARLY" not in data and (part := c.recv(4096)):
                data += part
            c.sendall(b"and later")
            time.sleep(0.3)
            data += c.recv(4096)
            check(f"the screen connects, both ways, without losing anything ({what})", data.startswith(b"HTTP/1.1 101") and b"helloEARLY" in data
                  and data.endswith(b"AND LATER") and b"evil" not in data, data)
    check("it ends with Ctrl-C", s.end() == 0 and "can only be opened from this machine again" in s.said(), s.said())
    with socket.socket() as c:
        check("and nothing listens any more", c.connect_ex(("127.0.0.1", port)) != 0)

    print("### A proxy that does not hand on the name", flush=True)
    s = Share("--port", str(port))
    bare = ("Host: 127.0.0.1:7000", ORIGIN)
    status, _, text = enter(s.code, *bare)
    check("it says what to do", status == 400 and "--url" in text and "--url" in s.said(), (status, text))
    s.end()
    s = Share("--port", str(port), "--url", "https://box.example.com/")
    check("with --url it works", enter(s.code, *bare)[0] == 200)
    check("and it gives the whole address", f"address:  https://box.example.com/#code={s.code}" in s.said(), s.said())
    s.end()

    print("### Tunnels", flush=True)
    for name, program, address, call in (
            ("tailscale", "tailscale", "https://my-mac.tail1234.ts.net", r"tailscale serve \d+"),
            ("cloudflare", "cloudflared", "https://some-random-words.trycloudflare.com", r"cloudflared tunnel --no-autoupdate --url http://127\.0\.0\.1:\d+"),
            ("ngrok", "ngrok", "https://ab12.ngrok-free.app", r"ngrok http \d+ --log stdout --log-format logfmt")):
        (t / "called").unlink(missing_ok=True)
        s = Share("--with", name)
        check(f"{name}: it gives the address", f"address:  {address}/#code={s.code}" in s.said(), s.said())
        called = (t / "called").read_text().strip() if (t / "called").exists() else "not at all"
        check(f"{name}: it is called with the port of the gate ({called})", re.fullmatch(call, called))
        pids = [int(p) for p in (t / "pid").read_text().split()]
        code = s.end(signal.SIGTERM if name == "ngrok" else signal.SIGINT)
        time.sleep(0.2)
        alive = [p for p in pids if subprocess.run(["ps", "-o", "stat=", "-p", str(p)], capture_output=True, text=True).stdout.strip(" \nZ+s<NlSl") != ""]
        check(f"{name}: it ends with sandux, and all that it started", code == 0 and not alive, (code, alive))
    s = Share("--with", "cloudflare", "--mail", "a@example.com", "--mail", "*@example.org")
    s.end()
    check("cloudflare: --mail limits who gets there", (t / "called").read_text().strip().endswith("--allowed-mail a@example.com --allowed-mail *@example.org"))
    (t / "broken").touch()
    s = Share("--with", "cloudflare")
    check("if it does not start, it says why", s.end() == 1 and "does not work today" in s.said() and "ended without giving an address" in s.said(), s.said())
    (t / "broken").unlink()
    s = Share("--with", "printf '\\033[1mat https://my.example\\033[0m for {port}\\n'; echo key=$ANTHROPIC_API_KEY.; exec sleep 1000")
    check("any other command: its output is shown, and the code", "| at https://my.example for " in s.said() and s.code, s.said())
    check("it does not get the key", "| key=." in s.said(), s.said())
    s.end()
    s = Share("--with", "sleep 4; echo it broke; exit 3 # {port}")
    check("when the tunnel ends, so does sandux", s.p.wait(20) == 1 and "it broke" in s.said() and "has ended" in s.said(), s.said())
    s = Share("--port", str(port))
    (t / "gone").touch()
    check("and when the box stops", s.p.wait(40) == 1 and "the box has stopped" in s.said(), s.said())
    (t / "gone").unlink()

    print("### Mistakes", flush=True)
    for args, says in ((("--with", "nothing"), "a command with {port} in it"), (("--mail", "a@b.c"), "goes with --with cloudflare"), (("--port", "x"), "--port"),
                       (("--with", "cloudflare", "--mail", "-x@y"), "e-mail address"), (("--url", "box.example.com"), "--url is the address"), (("a", "b"), "usage:"),
                       (("--listen", "localhost"), "--listen"), (("--hours", "-1"), "--hours")):
        s = Share(*args)
        check(" ".join(args), s.end() == 1 and says in s.said(), s.said())
    s = Share("--listen", "0.0.0.0", "--port", str(port))
    check("--listen for others without https: it warns", "without https" in s.said(), s.said())
    s.end()
finally:
    subprocess.run(["pkill", "-f", str(t)], check=False)
    subprocess.run(["rm", "-rf", str(t)], check=False)
print(f"== NG: {fails}")
sys.exit(1 if fails else 0)
