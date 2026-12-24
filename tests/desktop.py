#!/usr/bin/env python3
"""Tests of the tools with which Claude Code uses the desktop (image/sandux/desktop), in a running box.

  tests/desktop.py docker|podman BOX      (run by tests/smoke.sh)

Takes the place of Claude Code, and sees through the browser (playwright-cli) what arrives.
"""
import base64
import json
import struct
import subprocess
import sys
import time

cli, box = sys.argv[1:]
inside = [cli, "exec", "-i", "--user", "agent", "-w", "/work", box]
fails = 0


def check(ok, what, detail=""):
    global fails
    fails += not ok
    print(f"OK    desktop: {what}" if ok else f"NG    desktop: {what}  ({str(detail)[:300]})", flush=True)


def run(*command, **more):
    return subprocess.run([*inside, *command], capture_output=True, text=True, timeout=90, **more).stdout


server = subprocess.Popen([*inside, "/usr/local/lib/sandux/desktop"], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True)
number = 0


def ask(method, **params):
    global number
    number += 1
    server.stdin.write(json.dumps({"jsonrpc": "2.0", "id": number, "method": method, "params": params}) + "\n")
    server.stdin.flush()
    return json.loads(server.stdout.readline())


def do(tool, **args):
    """Returns the words and the size of the picture in the result"""
    words, size = "", None
    for part in ask("tools/call", name=tool, arguments=args)["result"]["content"]:
        if part["type"] == "text":
            words += part["text"]
        elif part["mimeType"] == "image/png":
            size = struct.unpack(">II", base64.b64decode(part["data"])[16:24])
        else:
            size = "jpeg"
    return words, size


def field():
    out = run("playwright-cli", "--raw", "eval", "document.querySelector('textarea').value")
    try:
        return json.loads(out)
    except ValueError:
        return out


PAGE = """<!doctype html><meta charset=utf-8><title>field</title>
<textarea style="position:fixed;inset:0;width:100%;height:100%"></textarea>"""

hello = ask("initialize", protocolVersion="2025-06-18", capabilities={}, clientInfo={"name": "test", "version": "0"})["result"]
tools = {t["name"] for t in ask("tools/list")["result"]["tools"]}
check("playwright-cli" in hello["instructions"] and {"screenshot", "click", "type", "key"} <= tools, "it introduces itself", tools)
words, size = do("screenshot")
check(size in ((1280, 720), "jpeg"), "a screenshot has a size that no model scales down", size)

run("sh", "-c", "mkdir -p /tmp/field && cat > /tmp/field/index.html", input=PAGE)
subprocess.run([cli, "exec", "-d", "--user", "agent", box, "python3", "-m", "http.server", "--bind", "127.0.0.1", "-d", "/tmp/field", "8001"], check=True)
time.sleep(1)
run("playwright-cli", "open", "http://localhost:8001/")

do("click", x=300, y=300)       # the terminal, on the left half
words, size = do("type", text="echo no")
check(words.startswith("Not done") and size is None, "it does not type into Claude Code's own terminal", words)
do("click", x=960, y=400)       # the page, on the right half
do("type", text="Hello, World! ~|\\ 100%")
do("key", keys="Return")
do("type", text="日本語も打てる、漢字とｶﾅと😀\n二行目")
got = field()
check(got == "Hello, World! ~|\\ 100%\n日本語も打てる、漢字とｶﾅと😀\n二行目", "typed text arrives in the browser, Japanese too", repr(got))
do("key", keys="ctrl+a backspace")
do("type", text="x" * 150 + " " + "y" * 150)
got = field()
check(got == "x" * 150 + " " + "y" * 150, "keys work, and long text arrives", repr(got))
do("click", x=960, y=400, count=3)
do("type", text="replaced")
check(field() == "replaced", "a triple click selects a line", repr(field()))
check(do("zoom", x1=640, y1=0, x2=960, y2=180)[1] in ((1200, 675), (1280, 720), "jpeg"), "zoom shows a part larger", do("zoom", x1=640, y1=0, x2=960, y2=180))

# The Stop button: found by its color on the right of the taskbar, and pressed like a person would
def button(color):
    return run("python3", "-c", """
from PIL import ImageGrab
import sys
p = ImageGrab.grab(xdisplay=":1"); w, h = p.size; want = tuple(bytes.fromhex(sys.argv[1]))
at = [(x, y) for y in range(h - 24, h) for x in range(w // 2, w) if p.getpixel((x, y)) == want]
print(*(at[len(at) // 2] if len(at) > 200 else ()))""", color).split()


def press(at):
    run("xdotool", "mousemove", *at, "click", "1")
    time.sleep(0.8)


time.sleep(0.8)
red = button("c62828")
check(red, "the taskbar shows a Stop button while it is used")
run("xdotool", "mousemove", "700", "500")       # a person moving the mouse is no reason to stop
check(do("key", keys="End")[1], "it goes on when the person moves the mouse")
press(red or ["0", "0"])
words, size = do("type", text=" and more")
check("pressed Stop" in words and size is None and field() == "replaced", "after Stop, it does nothing", words)
check("pressed Stop" in do("screenshot")[0], "after Stop, it does not even look")
check(not button("c62828"), "after Stop, the button goes away")
time.sleep(1.2)
press([str(int(red[0])) if red else "0", red[1] if red else "0"])      # Allow again, in the same place
do("click", x=960, y=400)
do("key", keys="End")
do("type", text=" again")
check(field() == "replaced again", "after Allow again, it goes on", repr(field()))

for tool, args in (("click", {"x": 1281, "y": 5}), ("key", {"keys": "nosuchkey"}), ("click", {"x": 5}), ("click", {"x": 5, "y": 5, "button": "6"}), ("nothing", {})):
    r = ask("tools/call", name=tool, arguments=args)["result"]
    check(r.get("isError") and r["content"][0]["text"], f"a mistake is explained: {tool} {args}", r)
check("error" in ask("no/such"), "an unknown request gets an error")

# The buttons of the browser's own window are out of reach for playwright-cli
do("click", x=1213, y=16)       # minimize
hidden = run("xdotool", "search", "--onlyvisible", "--class", "chromium").split()
do("click", x=30, y=710)        # Browser, in the taskbar
shown = run("xdotool", "search", "--onlyvisible", "--class", "chromium").split()
check(len(shown) > len(hidden), "it can minimize the browser and bring it back", (hidden, shown))

server.stdin.close()
check(server.wait(10) == 0, "it ends together with Claude Code")
time.sleep(0.8)
check(not button("c62828"), "at the end, the Stop button goes away")
run("playwright-cli", "close")
print(f"== NG: {fails}")
sys.exit(1 if fails else 0)
