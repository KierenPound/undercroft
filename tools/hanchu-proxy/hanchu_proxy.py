#!/usr/bin/env python3
"""Hanchu iESS3 battery proxy.

Serves one small JSON endpoint so a web page can show the battery's state of
charge without calling the Hanchu cloud directly (the cloud blocks browser CORS
and needs a login token that expires).

    GET /hanchu   ->  {"ok": true, "soc": 87.5, "batteryPowerW": -320, ...}
    GET /health   ->  {"ok": true}

Credentials normally come from the page on each request (POST body, so the
password never lands in a URL or in the access log). If a request omits them,
the proxy falls back to config.json / environment variables — the mode a
standalone deployment would use.

Configuration (environment variables win over config.json):

    HANCHU_ACCOUNT, HANCHU_PASSWORD   fallback credentials (optional)
    HANCHU_SN                         fallback inverter serial (optional)
    HANCHU_PORT                       listen port (default 8788)
    HANCHU_BASE_URL                   cloud host (default https://iess3.hanchuess.com)
    HANCHU_TTL                        seconds to cache a reading (default 30)

    config.json next to this script (optional):
        {"account": "...", "password": "...", "sn": "...", "port": 8788}

Usage:
    python3 hanchu_proxy.py            # run the proxy
    python3 hanchu_proxy.py --check    # log in once and print a reading
    python3 hanchu_proxy.py --raw      # dump the raw device status
"""
from __future__ import annotations

import json
import os
import socket
import ssl
import sys
import threading
import time
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

DEFAULT_BASE_URL = "https://iess3.hanchuess.com"
DEFAULT_PORT = 8788
DEFAULT_TTL = 30
REQUEST_TIMEOUT = 15
TOKEN_REFRESH_SECONDS = 25 * 24 * 3600   # the cloud issues ~1-month tokens

_SSL = ssl.create_default_context()
_HERE = Path(__file__).resolve().parent


def log(msg: str) -> None:
    print(f"{time.strftime('%H:%M:%S')} {msg}", file=sys.stderr, flush=True)


def load_config() -> dict:
    """Merge config.json with environment overrides."""
    cfg: dict = {}
    path = _HERE / "config.json"
    if path.exists():
        try:
            cfg = json.loads(path.read_text())
        except (OSError, ValueError) as err:
            raise SystemExit(f"Could not read {path}: {err}")
    env = {
        "account": os.environ.get("HANCHU_ACCOUNT"),
        "password": os.environ.get("HANCHU_PASSWORD"),
        "sn": os.environ.get("HANCHU_SN"),
        "port": os.environ.get("HANCHU_PORT"),
        "base_url": os.environ.get("HANCHU_BASE_URL"),
        "ttl": os.environ.get("HANCHU_TTL"),
    }
    for key, value in env.items():
        if value:
            cfg[key] = value
    if not cfg.get("account") or not cfg.get("password"):
        log("No Hanchu credentials configured — expecting them from the page "
            "(or set HANCHU_ACCOUNT / HANCHU_PASSWORD).")
    if not cfg.get("sn"):
        log("No inverter serial configured — expecting it from the page "
            "(or set HANCHU_SN).")
    return cfg


def _to_watts(value, unit=None):
    """Normalise a power reading to watts (getDeviceStatus mixes W and kW)."""
    try:
        v = float(value)
    except (TypeError, ValueError):
        return None
    if unit:
        u = str(unit).strip().lower()
        if u == "kw":
            return round(v * 1000, 1)
        if u == "w":
            return round(v, 1)
    return round(v * 1000, 1) if abs(v) < 10 else round(v, 1)


def _to_kwh(value):
    """Normalise an energy counter to kWh."""
    try:
        return round(float(value), 3)
    except (TypeError, ValueError):
        return None


class HanchuClient:
    """Minimal iESS3 cloud client: login, token refresh, realtime status."""

    def __init__(self, account: str, password: str, sn: str, base_url: str):
        self.account = account
        self.password = password
        self.sn = sn
        self.base_url = base_url.rstrip("/")
        self._token: str | None = None
        self._token_time = 0.0
        self._lock = threading.Lock()

    def _post(self, path: str, body: dict, token: str | None = None) -> dict:
        req = urllib.request.Request(
            f"{self.base_url}{path}",
            data=json.dumps(body).encode(),
            method="POST",
        )
        req.add_header("Content-Type", "application/json")
        req.add_header("appPlat", "ha")
        req.add_header("locale", "en")
        if token:
            req.add_header("access-token", token)
        try:
            with urllib.request.urlopen(req, timeout=REQUEST_TIMEOUT, context=_SSL) as res:
                return json.loads(res.read().decode("utf-8", "replace"))
        except urllib.error.HTTPError as err:
            if err.code == 401:
                return {"code": 401}
            raise

    def _login(self) -> None:
        result = self._post(
            "/gateway/identify/auth/token",
            {"account": self.account, "pwd": self.password},
        )
        if not result.get("success") or not result.get("data"):
            raise RuntimeError(f"login failed: {result.get('msg') or result.get('code')}")
        self._token = result["data"]
        self._token_time = time.time()

    def _refresh(self) -> bool:
        result = self._post(
            "/gateway/identify/auth/token/refresh", {"token": self._token}
        )
        if result.get("success") and result.get("data"):
            self._token = result["data"]
            self._token_time = time.time()
            return True
        return False

    def _ensure_token(self, force: bool = False) -> None:
        with self._lock:
            stale = (time.time() - self._token_time) >= TOKEN_REFRESH_SECONDS
            if self._token and not force and not stale:
                return
            if self._token and not force and stale and self._refresh():
                return
            self._login()

    def read(self) -> dict:
        """Return the battery reading, re-authenticating once on a 401."""
        self._ensure_token()
        status = self._post(
            "/gateway/app/ha/getDeviceStatus", {"sn": self.sn}, token=self._token
        )
        if status.get("code") == 401:
            self._ensure_token(force=True)
            status = self._post(
                "/gateway/app/ha/getDeviceStatus", {"sn": self.sn}, token=self._token
            )
        if not status.get("success"):
            raise RuntimeError(
                f"getDeviceStatus failed: {status.get('msg') or status.get('code')}"
            )
        data = status.get("data") or {}

        # Today's energy counters live on a separate endpoint; treat this as
        # optional so an idle battery still reports its SOC.
        stats: dict = {}
        try:
            stats_res = self._post(
                "/gateway/app/ha/getDeviceStatistics", {"sn": self.sn}, token=self._token
            )
            if stats_res.get("success"):
                stats = stats_res.get("data") or {}
        except Exception as err:  # noqa: BLE001 - statistics are optional
            log(f"[warn] statistics unavailable: {err}")

        soc = None
        raw_soc = data.get("batSoc")
        if raw_soc is not None:
            try:
                soc = round(float(raw_soc), 4)
                if soc <= 1.5:      # the API reports a 0-1 fraction
                    soc = round(soc * 100, 1)
            except (TypeError, ValueError):
                soc = None

        read_at = time.strftime("%Y-%m-%dT%H:%M:%S%z")
        return {
            "ok": True,
            "sn": self.sn,
            "soc": soc,
            "batteryPowerW": _to_watts(data.get("batP"), data.get("batPUnit")),
            "pvPowerW": _to_watts(data.get("pvTtPwr"), data.get("pvTtPwrUnit")),
            "gridPowerW": _to_watts(data.get("meterPPwr"), data.get("meterPPwrUnit")),
            "loadPowerW": _to_watts(data.get("loadPwr"), data.get("loadPwrUnit")),
            "chargeTodayKwh": _to_kwh(stats.get("batCharge")),
            "dischargeTodayKwh": _to_kwh(stats.get("batDisCharge")),
            "updated": read_at,
        }

    def raw_status(self) -> dict:
        """Raw getDeviceStatus payload — useful for confirming field names."""
        self._ensure_token()
        return self._post(
            "/gateway/app/ha/getDeviceStatus", {"sn": self.sn}, token=self._token
        )


class _Cache:
    """Short-lived per-serial cache so rapid refreshes don't hammer the cloud."""

    def __init__(self, ttl: int):
        self.ttl = ttl
        self._lock = threading.Lock()
        self._items: dict[str, tuple[float, dict]] = {}

    def get_or_read(self, key: str, client: HanchuClient) -> dict:
        with self._lock:
            item = self._items.get(key)
            if item is not None and (time.time() - item[0]) < self.ttl:
                return {**item[1], "cached": True}
            try:
                value = client.read()
            except Exception as err:  # noqa: BLE001 - surfaced to the page as JSON
                log(f"[error] {err}")
                return {"ok": False, "error": str(err)}
            self._items[key] = (time.time(), value)
            return {**value, "cached": False}


_CLIENTS: dict[tuple, HanchuClient] = {}
_CLIENTS_LOCK = threading.Lock()


def client_for(account: str, password: str, sn: str, base_url: str) -> HanchuClient:
    """Reuse a client per (account, serial) so its token survives across requests."""
    key = (account, sn)
    with _CLIENTS_LOCK:
        client = _CLIENTS.get(key)
        if client is None or client.password != password or client.base_url != base_url:
            client = HanchuClient(account, password, sn, base_url)
            _CLIENTS[key] = client
        return client


class Handler(BaseHTTPRequestHandler):
    server_version = "HanchuProxy/1.0"
    protocol_version = "HTTP/1.1"

    server_config: dict
    cache: "_Cache"

    def _cors(self) -> None:
        self.send_header("Access-Control-Allow-Origin", "*")
        self.send_header("Access-Control-Allow-Methods", "GET, POST, OPTIONS")
        self.send_header("Access-Control-Allow-Headers", "*")
        self.send_header("Cache-Control", "no-store")

    def _send(self, code: int, payload: dict) -> None:
        body = json.dumps(payload).encode()
        self.send_response(code)
        self.send_header("Content-Type", "application/json")
        self._cors()
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_OPTIONS(self) -> None:  # noqa: N802 - BaseHTTPRequestHandler API
        self.send_response(204)
        self._cors()
        self.send_header("Content-Length", "0")
        self.end_headers()

    def _reading(self, params: dict) -> None:
        """Resolve credentials (request first, config/env as fallback) and read."""
        cfg = self.server_config
        account = str(params.get("account") or cfg.get("account") or "")
        password = str(params.get("password") or cfg.get("password") or "")
        sn = str(params.get("sn") or cfg.get("sn") or "")
        if not account or not password or not sn:
            self._send(400, {
                "ok": False,
                "error": "account, password and sn are required "
                         "(set them in the page, or in config.json / environment)",
            })
            return
        base_url = str(cfg.get("base_url") or DEFAULT_BASE_URL)
        client = client_for(account, password, sn, base_url)
        result = self.cache.get_or_read(sn, client)
        self._send(200 if result.get("ok") else 502, result)

    def do_GET(self) -> None:  # noqa: N802 - BaseHTTPRequestHandler API
        parts = urlsplit(self.path)
        path = parts.path.rstrip("/") or "/"
        if path == "/health":
            self._send(200, {"ok": True})
            return
        if path not in ("/", "/hanchu"):
            self._send(404, {"ok": False, "error": "not found"})
            return
        self._reading({k: v[0] for k, v in parse_qs(parts.query).items()})

    def do_POST(self) -> None:  # noqa: N802 - BaseHTTPRequestHandler API
        parts = urlsplit(self.path)
        path = parts.path.rstrip("/") or "/"
        if path in ("/hanchu", "/"):
            try:
                length = int(self.headers.get("Content-Length") or 0)
                body = json.loads(self.rfile.read(length).decode() or "{}")
            except (ValueError, UnicodeDecodeError):
                self._send(400, {"ok": False, "error": "invalid JSON body"})
                return
            self._reading(body if isinstance(body, dict) else {})
            return
        self._send(404, {"ok": False, "error": "not found"})

    def log_message(self, fmt: str, *args) -> None:
        log(f"{self.address_string()} {fmt % args}")


def _lan_ip() -> str | None:
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        sock.connect(("8.8.8.8", 80))
        return sock.getsockname()[0]
    except OSError:
        return None
    finally:
        sock.close()


def _cli_client(cfg: dict) -> HanchuClient:
    """Client for --check/--raw, which have no page to supply credentials."""
    if not cfg.get("account") or not cfg.get("password") or not cfg.get("sn"):
        raise SystemExit(
            "--check/--raw need credentials: set HANCHU_ACCOUNT, HANCHU_PASSWORD "
            "and HANCHU_SN, or put them in config.json."
        )
    return HanchuClient(
        str(cfg["account"]), str(cfg["password"]), str(cfg["sn"]),
        str(cfg.get("base_url") or DEFAULT_BASE_URL),
    )


def main() -> None:
    cfg = load_config()
    port = int(cfg.get("port") or DEFAULT_PORT)
    ttl = int(cfg.get("ttl") or DEFAULT_TTL)

    if "--check" in sys.argv:
        client = _cli_client(cfg)
        try:
            print(json.dumps(client.read(), indent=2))
        except Exception as err:  # noqa: BLE001 - CLI diagnostics
            raise SystemExit(f"Check failed: {err}")
        return

    if "--raw" in sys.argv:
        client = _cli_client(cfg)
        try:
            print(json.dumps(client.raw_status(), indent=2))
        except Exception as err:  # noqa: BLE001 - CLI diagnostics
            raise SystemExit(f"Check failed: {err}")
        return

    Handler.server_config = cfg
    Handler.cache = _Cache(ttl)

    server = ThreadingHTTPServer(("0.0.0.0", port), Handler)
    log(f"Hanchu proxy listening on port {port}")
    log(f"  this Mac:  http://localhost:{port}/hanchu")
    ip = _lan_ip()
    if ip:
        log(f"  LAN/phone: http://{ip}:{port}/hanchu")
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        log("stopping")
    finally:
        server.server_close()


if __name__ == "__main__":
    main()
