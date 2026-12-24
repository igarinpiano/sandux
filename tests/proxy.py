#!/usr/bin/env python3
"""Tests of the allowlist proxy (image/sandux/proxy), and of the script that keeps the allowlist (image/sandux/allowlist),
on their own. Needs only python3, bash and openssl; takes seconds.

A made-up upstream proxy stands in for the internet: it records what arrives, and answers with a real TLS server.
"""
import asyncio
import os
import pathlib
import runpy
import ssl
import subprocess
import sys
import tempfile

here = pathlib.Path(__file__).resolve().parent
PROXY = here.parent / "image/sandux/proxy"
fails = 0


def check(ok, what, detail=""):
    global fails
    fails += not ok
    print(f"{'OK  ' if ok else 'NG  '}  {what}" + ("" if ok else f"  ({detail})"), flush=True)


def hello(name="allowed.example", extra=b"", names=None, tail=b"", version=b"\3\3"):
    """A handmade ClientHello message"""
    v = lambda n, b: len(b).to_bytes(n, "big") + b
    sni = b"" if name is None else b"\0\0" + v(2, v(2, names or b"\0" + v(2, name.encode())))
    body = version + bytes(32) + v(1, b"") + v(2, b"\x13\x01") + v(1, b"\0") + v(2, sni + extra) + tail
    return b"\1" + v(3, body)


def record(body, kind=22):
    return bytes([kind, 3, 1]) + len(body).to_bytes(2, "big") + body


class Internet:
    """The upstream proxy. mode "raw" only records; "tls" answers as a TLS server that sends back what it gets"""

    def __init__(self, context):
        self.context, self.mode, self.asked, self.got, self.seen = context, "raw", [], b"", asyncio.Event()

    async def client(self, r, w):
        try:
            head = await r.readuntil(b"\r\n\r\n")
            self.asked.append(head.split()[1].decode())
            w.write(b"HTTP/1.1 200 OK\r\n\r\n")
            if self.mode == "tls":
                await w.start_tls(self.context)
                while data := await r.read(65536):
                    w.write(data)
                    await w.drain()
            else:
                while data := await r.read(65536):
                    self.got += data
                    self.seen.set()
        except (OSError, EOFError):
            pass
        finally:
            w.close()


async def ask(port, first, then=b"", wait=5.0):
    """Sends FIRST, then THEN when the tunnel is up. Returns the answer to FIRST and what came after"""
    r, w = await asyncio.open_connection("127.0.0.1", port)
    w.write(first)
    try:
        head = await asyncio.wait_for(r.readuntil(b"\r\n\r\n"), 5)
        for part in then if isinstance(then, list) else [then]:
            w.write(part)
            await w.drain()
            await asyncio.sleep(0.05)
        try:
            rest = await asyncio.wait_for(r.read(65536), wait)
        except (TimeoutError, asyncio.TimeoutError):
            rest = None         # still open, nothing came
        return head.decode("latin-1"), rest
    finally:
        w.close()


async def tls(port, name, context, size=0):
    """A real TLS client: how much of what it sent came back, and the TLS version"""
    r, w = await asyncio.open_connection("127.0.0.1", port)
    w.write(f"CONNECT {name}:443 HTTP/1.1\r\n\r\n".encode())
    await r.readuntil(b"\r\n\r\n")
    await w.start_tls(context, server_hostname=name)
    data = os.urandom(size)
    w.write(data)
    back = await r.readexactly(size)
    session = w.get_extra_info("ssl_object")
    w.close()
    return back == data, session.version(), session


async def main():
    folder = tempfile.TemporaryDirectory(prefix="sandux-proxy-")
    tmp = pathlib.Path(folder.name)
    subprocess.run(["openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1", "-nodes",
                    "-keyout", tmp / "key", "-out", tmp / "crt", "-days", "2", "-subj", "/CN=allowed.example",
                    "-addext", "subjectAltName=DNS:allowed.example,DNS:a.sub.example"], check=True, capture_output=True)
    server = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    server.load_cert_chain(tmp / "crt", tmp / "key")
    net = Internet(server)
    up = await asyncio.start_server(net.client, "127.0.0.1", 0)
    (tmp / "allow").write_text("allowed.example\n.sub.example\n192.0.2.7\n")
    s = await asyncio.start_server(lambda r, w: None, "127.0.0.1", 0)
    port = s.sockets[0].getsockname()[1]
    s.close()
    proxy = subprocess.Popen([sys.executable, "-I", PROXY, tmp / "allow", tmp / "log", "--port", str(port),
                              "--upstream", "127.0.0.1:%d" % up.sockets[0].getsockname()[1]])
    try:
        for _ in range(100):
            try:
                (await asyncio.open_connection("127.0.0.1", port))[1].close()
                break
            except OSError:
                await asyncio.sleep(0.05)

        # --- real TLS
        net.mode = "tls"
        c = ssl.create_default_context(cafile=tmp / "crt")
        ok, version, _ = await tls(port, "allowed.example", c, 3_000_000)
        check(ok and version == "TLSv1.3", "TLS 1.3 gets through, and 3 MB come back unchanged", version)
        check((await tls(port, "a.sub.example", c, 10))[0], "a subdomain of a .example entry gets through")
        server.set_ecdh_curve("secp521r1")
        check((await tls(port, "allowed.example", c, 10))[0], "a server that asks for a second greeting works")
        server.set_ecdh_curve("prime256v1")
        c.maximum_version = ssl.TLSVersion.TLSv1_2
        ok, version, _ = await tls(port, "allowed.example", c, 10)
        check(ok and version == "TLSv1.2", "TLS 1.2 gets through", version)
        many = await asyncio.gather(*(tls(port, "allowed.example", c, 100_000) for _ in range(60)))
        check(all(m[0] for m in many), "60 connections at once work")

        # --- which hosts
        net.mode = "raw"
        net.asked.clear()
        for host in ("other.example", "allowed.example.other.example", "xallowed.example", "sub.example.",
                     "allowed.example@other.example", "[::1]", "", "a b"):
            head, _ = await ask(port, f"CONNECT {host}:443 HTTP/1.1\r\n\r\n".encode())
            check(head.split()[1] in ("403", "400"), f"CONNECT {host!r} is refused", head)
        head, _ = await ask(port, b"CONNECT allowed.example:22 HTTP/1.1\r\n\r\n")
        check(" 403 " in head, "a port other than 443 is refused", head)
        head, _ = await ask(port, b"GET http://allowed.example/x?y HTTP/1.1\r\nHost: other.example\r\n\r\n")
        check(" 301 " in head and "Location: https://allowed.example/x?y\r\n" in head, "http:// is redirected to https://", head)
        head, _ = await ask(port, b"GET http://other.example/ HTTP/1.1\r\n\r\n")
        check(" 403 " in head, "http:// of another host is refused", head)
        head, _ = await ask(port, b"GET / HTTP/1.1\r\nHost: allowed.example\r\n\r\n")
        check(" 403 " in head, "a request that is not for a proxy is refused", head)
        check(net.asked == [], "nothing was sent anywhere for the refused ones", net.asked)

        # --- the name in the TLS greeting
        async def greet(what, parts, through, host="allowed.example"):
            net.got = b""
            net.seen.clear()
            parts = parts if isinstance(parts, list) else [parts]
            _, rest = await ask(port, f"CONNECT {host}:443 HTTP/1.1\r\n\r\n".encode(), parts, 0.3 if through else 5)
            await asyncio.sleep(0.05)
            if through:
                check(rest is None and net.got == b"".join(parts), what, (rest, net.got[:80]))
            else:
                bad = parts[-1] if len(parts) > 1 else b"".join(parts)
                check(rest == b"\x15\x03\x03\0\2\2\x70" and bad not in net.got, what, (rest, net.got[:80]))

        v = lambda n, b: len(b).to_bytes(n, "big") + b
        good, other = hello(), hello("other.example")
        await greet("a greeting with the right name is passed on", record(good), True)
        await greet("upper case makes no difference", record(hello("Allowed.Example")), True)
        await greet("a greeting in several records and packets is put together",
                    [record(good[:3]), record(good[3:50])[:20], record(good[3:50])[20:], record(good[50:])], True)
        await greet("another name is refused", record(other), False)
        await greet("another name in several records is refused", record(other[:9]) + record(other[9:]), False)
        await greet("a greeting without a name is refused", record(hello(None)), False)
        await greet("a hidden name (ECH) is refused", record(hello(extra=b"\xfe\x0d" + v(2, b"\0" * 8))), False)
        await greet("two name extensions are refused", record(hello(extra=good[-24:])), False)
        two = b"\0" + v(2, b"allowed.example") + b"\0" + v(2, b"other.example")
        await greet("two names in one extension are refused", record(hello(names=two)), False)
        await greet("something left over after the greeting is refused", record(hello(tail=b"x")), False)
        await greet("a second message in the same record is refused", record(good + other), False)
        await greet("what is not TLS is refused", b"GET / HTTP/1.1\r\nHost: other.example\r\n\r\n", False)
        await greet("a second greeting with another name is refused", [record(good), record(b"\1", 20), record(other)], False)
        await greet("a second greeting in pieces with another name is refused",
                    [record(good), record(b"\1", 20) + record(other[:1]) + record(other[1:])], False)
        await greet("an encrypted message that looks a little like a greeting is passed on",
                    [record(good), record(b"\1", 20), record(b"\1\x9c" + bytes(38))], True)
        await greet("to an allowed address, a greeting without a name is passed on", record(hello(None)), True, "192.0.2.7")
        await greet("to an allowed address, a greeting with a name is refused", record(other), False, "192.0.2.7")

        # --- the rest
        up.close()
        log = (tmp / "log").read_text()
        check("DENY 'other.example': not on the allowlist" in log and "DENY allowed.example: the TLS greeting names 'other.example'" in log,
              "the log says what was refused and why", log[-500:])
        (tmp / "allow").write_text("new.example\n")
        head, _ = await ask(port, b"CONNECT new.example:443 HTTP/1.1\r\n\r\n", b"", 0.2)
        check(" 403 " not in head, "a change to the allowlist takes effect at once", head)
        check(proxy.poll() is None, "the proxy is still running")
    finally:
        proxy.terminate()
    parts = runpy.run_path(str(PROXY), run_name="proxy")
    for n in range(len(good) - 4):      # every way of cutting it short is an error, not a crash
        try:
            parts["server_name"](good[4:4 + n])
            if n != 41:                   # 41: exactly up to where extensions may be left out
                check(False, f"a greeting cut at {n} is refused")
        except parts["Refused"]:
            pass
    keep_list(tmp, parts["allowed"], parts["load"])
    print(f"== NG: {fails}")
    return fails


def keep_list(tmp, allowed, load):
    """The script that keeps the allowlist, with its folders changed"""
    tmp = tmp / "list"
    for d in ("run", "log"):
        (tmp / d).mkdir(parents=True)
    (tmp / "allowlist-dev.txt").write_text("# comment\ngithub.com\n.example.net\n\n")
    script = (PROXY.parent / "allowlist").read_text().replace("/etc/sandux", str(tmp)).replace("/var/log/sandux", str(tmp / "log"))
    (tmp / "allowlist").write_text(script)

    def run(*args, given=""):
        r = subprocess.run(["bash", tmp / "allowlist", *args], capture_output=True, text=True, env={"PATH": os.environ["PATH"], "SANDUX_ALLOW": given}, check=False)
        return r.returncode, r.stdout, r.stderr

    entries = lambda: load(tmp / "run/allowlist")
    run("make", given="Given.example, *.sub.example,b*d,https://x/")
    check(entries() == {"github.com", ".example.net", "given.example", ".sub.example"}, "the list is made from what comes with sandux and what was given", entries())
    run("add", "new.example", "new.example")
    run("make", given="Given.example")
    check("new.example" in entries(), "what was added is still there when the box starts again", entries())
    run("remove", "given.example")
    run("make", given="Given.example")
    check("given.example" not in entries(), "what was given at the start can be taken back for good", entries())
    code, _, err = run("remove", "new.example", "github.com")
    check(code == 1 and "github.com was not added" in err and "new.example" in entries(), "what comes with sandux cannot be taken back", err)
    check(run("added")[1] == ".sub.example\nnew.example\n", "it lists what was added", run("added")[1])
    check(run("blocked")[:2] == (0, ""), "nothing was blocked yet, and that is no failure", run("blocked"))
    hosts = ["no.example", "github.com", "a.github.com", "example.net", "a.b.example.net", "xexample.net", "sub.example"]
    (tmp / "log/proxy.log.1").write_text("2026-01-01 00:00:01,000 DENY 'no.example': not on the allowlist\n")
    (tmp / "log/proxy.log").write_text("".join(f"2026-01-02 00:00:0{i},000 DENY {h!r}: not on the allowlist\n" for i, h in enumerate(hosts)) +
        "2026-01-02 00:00:09,000 OK github.com\n2026-01-03 00:00:00,000 DENY github.com: the TLS greeting names 'a: b'\n"
        "2026-01-04 00:00:00,000 DENY 'a\\x1b[2J.example': not on the allowlist\n2026-01-04 00:00:00,000 DENY '$(x).example': not on the allowlist\n")
    rows = [line.split("\t") for line in run("blocked")[1].splitlines()]
    check([r[2] for r in rows if not r[3]] == [h for h in reversed(hosts) if not allowed(h, entries())], "blocked lists what the proxy still refuses, latest first", rows)
    check(rows[-1] == ["2", "2026-01-02 00:00:00", "no.example", ""], "with how often and when, the older log included", rows[-1])
    check(rows[0][2:] == ["github.com", "the TLS greeting names 'a: b'"], "and other reasons", rows[0])


sys.exit(1 if asyncio.run(main()) else 0)
