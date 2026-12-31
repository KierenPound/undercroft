#!/usr/bin/env python3
"""Dev Launcher - a narrow rail of development tools, docked down the left.

Serves one page (the rail) on 127.0.0.1 and, when the rail asks, opens a tool
into one of the two halves of the space beside it - the left half first, then
the right half, and after that the left again so later tools stack over the
earlier ones:

  * a web tool (GitHub, Supabase, Cloudflare, the local web terminal) opens as
    a Chrome *app* window - no tabs, no address bar;
  * a native tool (Xcode, Trae) is launched with `open`, where it last was.

Chrome discards `--window-position` and `--window-size` when an already-running
Chrome takes the handoff for a new `--app` window, so the geometry is applied by
asking Chrome over AppleScript instead. That also lets a tool that is already
open be re-snapped and brought forward rather than opened a second time.

Two rules keep it safe:

  * It binds to 127.0.0.1, so nothing off this Mac can reach it. Never put it
    behind the Cloudflare tunnel.
  * It only ever acts on tools named in config.json - the page cannot ask it to
    run an arbitrary command or open an arbitrary address.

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
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

APP_DIR = Path(__file__).resolve().parent
CONFIG_PATH = APP_DIR / "config.json"
RAIL_URL_PATH = "/rail"

CFG: dict = {}
TOOLS: dict[str, dict] = {}


def log(message: str) -> None:
    print(f"{time.strftime('%H:%M:%S')} {message}", file=sys.stderr, flush=True)


def load_config() -> dict:
    with CONFIG_PATH.open() as handle:
        return json.load(handle)


# --------------------------------------------------------------------------- #
# macOS: reading the screen, and driving Chrome
# --------------------------------------------------------------------------- #
def osascript(script: str, timeout: int = 30, attempts: int = 4) -> str:
    """Run AppleScript and return its output, or raise RuntimeError.

    The first call that drives Chrome or Finder raises a one-off macOS
    permission prompt ("... wants to control Google Chrome"). Approve it once
    and this works silently from then on.

    Chrome answers "Connection is invalid (-609)" while it is busy opening a
    window, which is exactly when it is being asked to do something, so a
    failed call is simply given another go.
    """
    for attempt in range(attempts):
        try:
            result = subprocess.run(["osascript", "-e", script], check=True,
                                    capture_output=True, timeout=timeout)
        except subprocess.TimeoutExpired as error:
            raise RuntimeError("macOS did not answer in time.") from error
        except subprocess.CalledProcessError as error:
            detail = (error.stderr or b"").decode(errors="replace").strip()
            busy = "-609" in detail or "Connection is invalid" in detail
            if not busy or attempt + 1 == attempts:
                raise RuntimeError(detail or "osascript failed.") from error
            time.sleep(0.5)
            continue
        return result.stdout.decode(errors="replace").strip()
    raise RuntimeError("osascript failed.")


def desktop() -> dict:
    """The screen in points, e.g. {left: 0, top: 0, width: 2240, height: 1260}."""
    raw = osascript('tell application "Finder" to get bounds of window of desktop')
    try:
        left, top, right, bottom = (int(part.strip()) for part in raw.split(","))
    except ValueError as error:
        raise RuntimeError(f"Could not read the screen size (got {raw!r}).") from error
    return {"left": left, "top": top, "width": right - left, "height": bottom - top}


def bounds_literal(rect: dict) -> str:
    """An AppleScript bounds literal, {left, top, right, bottom}."""
    return "{%d, %d, %d, %d}" % (rect["left"], rect["top"],
                                 rect["left"] + rect["width"],
                                 rect["top"] + rect["height"])


SLOTS = ("left", "right")


def slot_rect(slot: str) -> dict:
    """The screen rectangle for one half of the space beside the rail.

    The rail occupies a strip down the left edge, so both halves start to its
    right and split what is left. macOS clamps the top below the menu bar for
    us.
    """
    rail = int(CFG.get("rail_width", 200))
    screen = desktop()
    left = screen["left"] + rail
    width = max(480, screen["width"] - rail)
    half = width // 2
    if slot == "right":
        return {"left": left + half, "top": screen["top"],
                "width": width - half, "height": screen["height"]}
    return {"left": left, "top": screen["top"],
            "width": half, "height": screen["height"]}


def slot_of(bounds: dict) -> str | None:
    """Which half a window sits in, if either. Only the sides are compared:
    the top and bottom are clamped by the menu bar and the Dock, so the height
    never matches what was asked for."""
    for slot in SLOTS:
        rect = slot_rect(slot)
        if (abs(bounds["left"] - rect["left"]) <= 3
                and abs(bounds["left"] + bounds["width"]
                        - rect["left"] - rect["width"]) <= 3):
            return slot
    return None


def needle_for(tool: dict) -> str:
    """The text that identifies this tool's window when scanning Chrome.

    Defaults to the site's host, but a tool can set `match` when its host is
    not specific enough - the local terminal is on 127.0.0.1, which the rail's
    own window would also match.
    """
    return str(tool.get("match") or urllib.parse.urlparse(tool.get("url", "")).hostname or "")


def chrome_windows() -> list[dict]:
    """Every Chrome window, front to back, as {url, bounds}.

    This is how the service knows what is already up: the rail page cannot see
    other windows, but AppleScript can. Empty when Chrome is not running.
    """
    if not chrome_running():
        return []
    script = (
        'tell application "Google Chrome"\n'
        '  set out to ""\n'
        '  repeat with w in windows\n'
        '    try\n'
        '      set b to bounds of w\n'
        '      set out to out & (item 1 of b) & "," & (item 2 of b) & ","'
        ' & (item 3 of b) & "," & (item 4 of b) & (ASCII character 9)'
        ' & (URL of active tab of w) & linefeed\n'
        '    end try\n'
        '  end repeat\n'
        'end tell\n'
        'return out'
    )
    windows = []
    for line in osascript(script).splitlines():
        numbers, _, url = line.partition("\t")
        try:
            left, top, right, bottom = (int(part) for part in numbers.split(","))
        except ValueError:
            continue
        windows.append({"url": url.strip(),
                        "bounds": {"left": left, "top": top,
                                   "width": right - left, "height": bottom - top}})
    return windows


def window_for(tool: dict, windows: list[dict]) -> dict | None:
    """The open window belonging to this tool, if there is one."""
    needle = needle_for(tool)
    if not needle:
        return None
    return next((w for w in windows if needle in w["url"]), None)


def free_slot(windows: list[dict]) -> str:
    """Where to put the next tool: the left half if it is clear, else the right
    half, else the left again so the newest tool stacks over the oldest."""
    taken = {slot_of(window["bounds"]) for window in windows}
    for slot in SLOTS:
        if slot not in taken:
            return slot
    return SLOTS[0]


def chrome_raise(tool: dict) -> bool:
    """Bring an already-open window for this tool to the front, where it is."""
    needle = needle_for(tool)
    script = (
        'tell application "Google Chrome"\n'
        '  repeat with w in windows\n'
        '    try\n'
        f'      if (URL of active tab of w) contains "{needle}" then\n'
        '        set index of w to 1\n'
        '        activate\n'
        '        return "found"\n'
        '      end if\n'
        '    end try\n'
        '  end repeat\n'
        'end tell\n'
        'return "missing"'
    )
    return osascript(script) == "found"


def chrome_place_new(tool: dict, rect: dict) -> bool:
    """Wait for the window just opened to appear, then snap it into its area."""
    needle = needle_for(tool)
    script = (
        'tell application "Google Chrome"\n'
        '  set target to missing value\n'
        '  repeat 30 times\n'
        '    repeat with w in windows\n'
        '      try\n'
        f'        if (URL of active tab of w) contains "{needle}" then\n'
        '          set target to w\n'
        '          exit repeat\n'
        '        end if\n'
        '      end try\n'
        '    end repeat\n'
        '    if target is not missing value then exit repeat\n'
        '    delay 0.2\n'
        '  end repeat\n'
        '  if target is not missing value then\n'
        '    set bounds of target to ' + bounds_literal(rect) + '\n'
        '    set index of target to 1\n'
        '    activate\n'
        '    return "placed"\n'
        '  end if\n'
        'end tell\n'
        'return "missing"'
    )
    return osascript(script) == "placed"


def open_app_window(tool: dict, rect: dict) -> None:
    """Open a site as a Chrome app window (no tabs, no address bar).

    `--app` needs a fresh instance, which is what `-n` asks for; the running
    Chrome takes the handoff, so the profile and its sign-ins are kept. The
    position flags are a first guess only - see chrome_place_new.
    """
    command = [
        "open", "-na", "Google Chrome", "--args",
        f"--app={tool['url']}",
        f"--window-size={rect['width']},{rect['height']}",
        f"--window-position={rect['left']},{rect['top']}",
    ]
    try:
        subprocess.run(command, check=True, capture_output=True, timeout=30)
    except subprocess.CalledProcessError as error:
        detail = (error.stderr or b"").decode(errors="replace").strip()
        raise RuntimeError(detail or "Could not open Google Chrome.") from error


def launch_native(tool: dict) -> None:
    """Open a native app. `app` is either a bundle id/name or a path.

    Native windows are not repositioned: doing that needs Accessibility
    permission, and every one of these apps remembers its own window frame
    anyway. So a native tool opens where you last left it, not in a half.
    """
    target = str(tool.get("app") or "").strip()
    if not target:
        raise ValueError(f"{tool.get('label', 'Tool')} has no app configured.")
    command = ["open", target] if "/" in target else ["open", "-a", target]
    try:
        subprocess.run(command, check=True, capture_output=True, timeout=30)
    except subprocess.CalledProcessError as error:
        detail = (error.stderr or b"").decode(errors="replace").strip()
        raise RuntimeError(detail or f"Could not open {target}.") from error


def open_tool(tool: dict) -> dict:
    """Ensure a tool is open, in one of the two halves beside the rail."""
    if tool.get("mode") == "app":
        launch_native(tool)
        log(f"Launched {tool['label']}")
        return {"action": "launched", "slot": None}

    windows = chrome_windows()
    existing = window_for(tool, windows)
    if existing is not None and chrome_raise(tool):
        # Already up: bring it forward where it is. Moving a window the user
        # has placed themselves would be worse than leaving it.
        log(f"{tool['label']}: already open, brought forward")
        return {"action": "focused", "slot": slot_of(existing["bounds"])}

    slot = free_slot(windows)
    rect = slot_rect(slot)
    open_app_window(tool, rect)
    placed = chrome_place_new(tool, rect)
    log(f"{tool['label']}: opened in the {slot} half"
        + ("" if placed else " - but macOS would not place it"))
    return {"action": "opened", "slot": slot, "placed": placed}


def app_running(tool: dict) -> bool:
    """Whether a native app is up. `app` is a name or a path, so take the
    bundle's name: /Volumes/KierenSSD/Xcode.app -> Xcode."""
    name = Path(str(tool.get("app") or "")).name
    if name.endswith(".app"):
        name = name[:-4]
    return bool(name) and subprocess.run(["pgrep", "-x", name],
                                         capture_output=True).returncode == 0


def tool_state() -> dict[str, bool]:
    """Which tools are open right now, asked of the machine rather than guessed
    from what was clicked in this session."""
    urls = [window["url"] for window in chrome_windows()]
    state = {}
    for tool in TOOLS.values():
        if tool.get("mode") == "app":
            state[tool["id"]] = app_running(tool)
        else:
            needle = needle_for(tool)
            state[tool["id"]] = any(needle in url for url in urls) if needle else False
    return state


def dock_rail() -> bool:
    """Put the rail window where it belongs: a full-height strip on the left.

    Only a single-tab window showing /rail is touched, so a normal browser
    window that happens to have the page open is never resized.
    """
    rail = int(CFG.get("rail_width", 200))
    screen = desktop()
    rect = {"left": screen["left"], "top": screen["top"],
            "width": rail, "height": screen["height"]}
    script = (
        'tell application "Google Chrome"\n'
        '  repeat 30 times\n'
        '    repeat with w in windows\n'
        '      try\n'
        f'        if (URL of active tab of w) contains "{RAIL_URL_PATH}"'
        ' and (count of tabs of w) is 1 then\n'
        '          set bounds of w to ' + bounds_literal(rect) + '\n'
        '          set index of w to 1\n'
        '          return "docked"\n'
        '        end if\n'
        '      end try\n'
        '    end repeat\n'
        '    delay 0.2\n'
        '  end repeat\n'
        'end tell\n'
        'return "missing"'
    )
    return osascript(script) == "docked"


def chrome_running() -> bool:
    """Whether Chrome is up. Asking AppleScript would start it, which we do not
    want just to find out."""
    return subprocess.run(["pgrep", "-x", "Google Chrome"],
                          capture_output=True).returncode == 0


def open_rail_window(url: str) -> str:
    """Show the rail: reload the window if it is already there, else open one.

    Reloading keeps a restart from stacking a second rail on top of the first;
    the page docks itself again as it loads.
    """
    if chrome_running():
        script = (
            'tell application "Google Chrome"\n'
            '  repeat with w in windows\n'
            '    try\n'
            f'      if (URL of active tab of w) contains "{RAIL_URL_PATH}" then\n'
            '        tell w to reload active tab\n'
            '        set index of w to 1\n'
            '        activate\n'
            '        return "reloaded"\n'
            '      end if\n'
            '    end try\n'
            '  end repeat\n'
            'end tell\n'
            'return "missing"'
        )
        try:
            if osascript(script) == "reloaded":
                return "reloaded the rail window it found"
        except RuntimeError as error:
            log(f"Could not reuse an existing rail window ({error})")

    subprocess.run(["open", "-na", "Google Chrome", "--args", f"--app={url}"],
                   check=False, capture_output=True, timeout=30)
    return "opened the rail as a Chrome app window"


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
            if parsed.path in ("/", "/index.html", RAIL_URL_PATH):
                body = (APP_DIR / "index.html").read_bytes()
                self.send_response(200)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.send_header("Content-Length", str(len(body)))
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
                self.wfile.write(body)
                return
            if parsed.path == "/api/tools":
                return self.send_json({"tools": list(TOOLS.values()),
                                       "rail_width": CFG.get("rail_width", 200),
                                       "open": tool_state()})
            if parsed.path == "/api/state":
                return self.send_json({"open": tool_state()})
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
            if parsed.path == "/api/open":
                tool = TOOLS.get(str(body.get("id") or ""))
                if tool is None:
                    return self.send_json({"error": "Unknown tool."}, 404)
                return self.send_json({"ok": True, "tool": tool["id"], **open_tool(tool)})
            if parsed.path == "/api/dock-rail":
                return self.send_json({"ok": True, "docked": dock_rail()})
            self.send_json({"error": "Not found."}, 404)
        except Exception as error:  # noqa: BLE001
            log(f"POST {self.path} failed: {error}")
            self.send_json({"error": str(error)}, 500)


def main() -> None:
    global CFG, TOOLS
    parser = argparse.ArgumentParser(description="Dev Launcher local server")
    parser.add_argument("--port", type=int, default=None)
    parser.add_argument("--open", action="store_true",
                        help="open the rail as a Chrome app window on start")
    args = parser.parse_args()

    CFG = load_config()
    TOOLS = {tool["id"]: tool for tool in CFG.get("tools", [])}
    host = str(CFG.get("host", "127.0.0.1"))
    port = args.port or int(CFG.get("port", 8791))

    try:
        server = ThreadingHTTPServer((host, port), Handler)
    except OSError as error:
        if getattr(error, "errno", None) in (48, 98):  # address already in use
            log(f"Port {port} is already in use - the launcher is probably "
                f"already running. Open {host}:{port}, or stop the other copy.")
            raise SystemExit(1) from error
        raise
    server.daemon_threads = True

    url = f"http://127.0.0.1:{port}{RAIL_URL_PATH}"
    log(f"Dev Launcher rail: {url}  (local only - never expose this)")
    if args.open:
        def show_rail() -> None:
            # Only once the server is answering, or the rail loads an error page.
            time.sleep(0.8)
            log(open_rail_window(url))

        threading.Thread(target=show_rail, daemon=True).start()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        log("Stopping.")


if __name__ == "__main__":
    main()
