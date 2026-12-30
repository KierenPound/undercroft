#!/usr/bin/env python3
"""Dev Launcher - one page, a rail of tools, two panes.

A tiny local service that serves the launcher page and, when the page asks,
opens a native macOS app (Xcode, Trae ...). Two design rules keep it safe:

  * It binds to 127.0.0.1, so nothing off this Mac can reach it. Never put it
    behind the Cloudflare tunnel.
  * It only ever runs apps named in config.json - the page cannot ask it to run
    an arbitrary command.

Web dashboards that refuse to be embedded (GitHub, Supabase, Cloudflare) are
opened by the page itself as windows sized to the pane, so they are not this
service's concern.

Run with:  python3 app.py      (or double-click start.command)
"""
from __future__ import annotations

import argparse
import json
import subprocess
import sys
import threading
import time
import urllib.parse
import webbrowser
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

APP_DIR = Path(__file__).resolve().parent
CONFIG_PATH = APP_DIR / "config.json"


def log(message: str) -> None:
    print(f"{time.strftime('%H:%M:%S')} {message}", file=sys.stderr, flush=True)


def load_config() -> dict:
    with CONFIG_PATH.open() as handle:
        return json.load(handle)


CFG: dict = {}
TOOLS: dict[str, dict] = {}


def launch_native(tool: dict) -> None:
    """Open a native app. `app` is either a bundle id/name or a path."""
    target = str(tool.get("app") or "").strip()
    if not target:
        raise ValueError(f"{tool.get('label', 'Tool')} has no app configured.")
    command = ["open", target] if "/" in target else ["open", "-a", target]
    try:
        subprocess.run(command, check=True, capture_output=True, timeout=30)
    except subprocess.CalledProcessError as error:
        detail = (error.stderr or b"").decode(errors="replace").strip()
        raise RuntimeError(detail or f"Could not open {target}.") from error


# --------------------------------------------------------------------------- #
# HTTP layer
# --------------------------------------------------------------------------- #
class Handler(BaseHTTPRequestHandler):
    server_version = "DevLauncher"

    def log_message(self, fmt, *args):  # keep the terminal readable
        return

    def send_json(self, payload: dict, status: int = 200) -> None:
        body = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:
        parsed = urllib.parse.urlparse(self.path)
        try:
            if parsed.path in ("/", "/index.html"):
                body = (APP_DIR / "index.html").read_bytes()
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Content-Length", str(len(body)))
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                self.wfile.write(body)
                return
            if parsed.path == "/api/tools":
                return self.send_json({"tools": list(TOOLS.values())})
            self.send_json({"error": "Not found."}, 404)
        except Exception as error:  # noqa: BLE001 - surfaced to the page
            log(f"GET {self.path} failed: {error}")
            self.send_json({"error": str(error)}, 500)

    def do_POST(self) -> None:
        parsed = urllib.parse.urlparse(self.path)
        length = int(self.headers.get("Content-Length") or 0)
        try:
            body = json.loads(self.rfile.read(length) or b"{}")
        except ValueError:
            return self.send_json({"error": "Body must be JSON."}, 400)
        try:
            if parsed.path == "/api/launch":
                tool = TOOLS.get(str(body.get("id") or ""))
                if tool is None:
                    return self.send_json({"error": "Unknown tool."}, 404)
                if tool.get("mode") != "native":
                    return self.send_json({"error": "That tool is not a native app."}, 400)
                launch_native(tool)
                log(f"Launched {tool['label']}")
                return self.send_json({"ok": True, "tool": tool["id"]})
            self.send_json({"error": "Not found."}, 404)
        except Exception as error:  # noqa: BLE001
            log(f"POST {self.path} failed: {error}")
            self.send_json({"error": str(error)}, 500)


def main() -> None:
    global CFG, TOOLS
    parser = argparse.ArgumentParser(description="Dev Launcher local server")
    parser.add_argument("--port", type=int, default=None)
    parser.add_argument("--open", action="store_true", help="open a browser on start")
    args = parser.parse_args()

    CFG = load_config()
    TOOLS = {tool["id"]: tool for tool in CFG.get("tools", [])}
    host = str(CFG.get("host", "127.0.0.1"))
    port = args.port or int(CFG.get("port", 8791))

    server = ThreadingHTTPServer((host, port), Handler)
    server.daemon_threads = True
    url = f"http://127.0.0.1:{port}"
    log(f"Dev Launcher on this Mac: {url}")
    if args.open:
        threading.Thread(target=lambda: (time.sleep(1.2), webbrowser.open(url)),
                         daemon=True).start()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        log("Stopping.")


if __name__ == "__main__":
    main()
