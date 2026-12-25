#!/usr/bin/env python3
"""Stands in for the screen's page of a box, for the tests that run no boxes: page.py PORT answers 200 to everything."""
import http.server
import socketserver
import sys


class Page(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        self.send_response(200)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def log_message(self, *args):
        pass


# Not one of http.server's own servers: those look up a name for the address first, which can take long on a Mac
class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = daemon_threads = True


Server(("127.0.0.1", int(sys.argv[1])), Page).serve_forever()
