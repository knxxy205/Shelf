#!/usr/bin/env python3
"""Serve an isolated generated QA feed/archive directory on loopback only."""
import argparse
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
from urllib.parse import urlsplit

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("directory", type=Path)
parser.add_argument("state", type=Path)
args = parser.parse_args()
root = args.directory.resolve(strict=True)
if not root.is_dir() or args.state.exists():
    parser.error("Require an existing isolated directory and a fresh state file")


class Handler(SimpleHTTPRequestHandler):
    def do_GET(self):
        path = urlsplit(self.path).path
        if "/" in path.lstrip("/") or not path.endswith((".xml", ".zip")):
            self.send_error(404)
            return
        super().do_GET()

    def log_message(self, format, *values):
        print(format % values, flush=True)


server = ThreadingHTTPServer(("127.0.0.1", 0), partial(Handler, directory=str(root)))
with args.state.open("x") as stream:
    json.dump({"port": server.server_port, "feed": f"http://localhost:{server.server_port}/appcast.xml"}, stream)
print(f"Local QA server ready on port {server.server_port}", flush=True)
try:
    server.serve_forever()
finally:
    server.server_close()
