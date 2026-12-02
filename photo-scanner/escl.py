"""Minimal eSCL / AirScan client for network scanners (Epson ET-2820 etc.).

Pure standard library - no external dependencies. eSCL is the same protocol
macOS "Image Capture" / AirScan use, so no vendor drivers are required.
"""
from __future__ import annotations

import ssl
import time
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET

ESCL = "http://schemas.hp.com/imaging/escl/2011/05/03"
PWG = "http://www.pwg.org/schemas/2010/12/sm"


class ScannerError(RuntimeError):
    """Raised when the scanner cannot be reached or rejects a request."""


class EsclScanner:
    def __init__(self, host: str = "EPSON8190AD.local", scheme: str = "https",
                 port: int | None = None, timeout: int = 240):
        if "://" in host:
            scheme, host = host.split("://", 1)
        host = host.strip().rstrip("/")
        if ":" in host:
            h, _, p = host.rpartition(":")
            if p.isdigit():
                host, port = h, int(p)
        if port is None:
            port = 443 if scheme == "https" else 80
        self.host = host
        self.scheme = scheme
        self.port = port
        self.timeout = timeout
        self._ctx = ssl.create_default_context()
        # Network scanners use self-signed certificates.
        self._ctx.check_hostname = False
        self._ctx.verify_mode = ssl.CERT_NONE

    @property
    def base(self) -> str:
        default = 443 if self.scheme == "https" else 80
        if self.port == default:
            return f"{self.scheme}://{self.host}"
        return f"{self.scheme}://{self.host}:{self.port}"

    def _open(self, req: urllib.request.Request, timeout: int | None = None):
        return urllib.request.urlopen(req, timeout=timeout or self.timeout, context=self._ctx)

    # ------------------------------------------------------------------ #
    # discovery / status
    # ------------------------------------------------------------------ #
    def capabilities_xml(self) -> str:
        req = urllib.request.Request(self.base + "/eSCL/ScannerCapabilities")
        try:
            with self._open(req, timeout=12) as r:
                return r.read().decode("utf-8", "replace")
        except Exception as exc:  # noqa: BLE001 - surface a friendly message
            raise ScannerError(f"Cannot reach the scanner at {self.base} ({exc})") from exc

    def info(self) -> dict:
        root = ET.fromstring(self.capabilities_xml())
        model_el = root.find(f"{{{PWG}}}MakeAndModel")
        resolutions: list[int] = []
        for dr in root.iter(f"{{{ESCL}}}DiscreteResolution"):
            x = dr.find(f"{{{ESCL}}}XResolution")
            if x is not None and x.text:
                resolutions.append(int(x.text))
        return {
            "model": model_el.text if model_el is not None else "Unknown scanner",
            "host": self.base,
            "resolutions": sorted(set(resolutions)),
        }

    def status(self) -> dict:
        """Return the scanner state and any active jobs."""
        try:
            req = urllib.request.Request(self.base + "/eSCL/ScannerStatus")
            with self._open(req, timeout=12) as r:
                xml = r.read().decode("utf-8", "replace")
        except Exception:  # noqa: BLE001
            return {"state": "Unknown", "jobs": []}
        root = ET.fromstring(xml)
        state_el = root.find(f"{{{PWG}}}State")
        jobs = []
        for job in root.iter(f"{{{ESCL}}}JobInfo"):
            uri = job.find(f"{{{PWG}}}JobUri")
            js = job.find(f"{{{PWG}}}JobState")
            age = job.find(f"{{{ESCL}}}Age")
            jobs.append({
                "uri": (uri.text if uri is not None else ""),
                "state": (js.text if js is not None else "Unknown"),
                "age": int(age.text) if age is not None and age.text else 0,
            })
        return {
            "state": state_el.text if state_el is not None else "Unknown",
            "jobs": jobs,
        }

    def cancel_job(self, job_uri: str) -> bool:
        if not job_uri:
            return False
        if not job_uri.lower().startswith("http"):
            job_uri = self.base + "/" + job_uri.lstrip("/")
        try:
            with self._open(urllib.request.Request(job_uri, method="DELETE"), timeout=10) as r:
                return 200 <= r.status < 300
        except Exception:  # noqa: BLE001
            return False

    def cancel_all_jobs(self) -> int:
        """Cancel any job that isn't already completed/canceled. Returns count."""
        st = self.status()
        canceled = 0
        for job in st["jobs"]:
            if job["state"] in ("Canceled", "Completed", "Aborted"):
                continue
            if self.cancel_job(job["uri"]):
                canceled += 1
        # give the scanner a moment to release the platen
        if canceled:
            time.sleep(1.5)
        return canceled

    # ------------------------------------------------------------------ #
    # scanning
    # ------------------------------------------------------------------ #
    def _post_job(self, settings: str) -> str:
        req = urllib.request.Request(
            self.base + "/eSCL/ScanJobs",
            data=settings.encode("utf-8"),
            headers={"Content-Type": "text/xml"},
            method="POST",
        )
        try:
            with self._open(req, timeout=40) as r:
                status, location = r.status, r.headers.get("Location")
        except urllib.error.HTTPError as exc:
            body = exc.read()[:300].decode("utf-8", "replace")
            raise ScannerError(f"The scanner rejected the scan job (HTTP {exc.code}: {body})") from exc
        except Exception as exc:  # noqa: BLE001
            raise ScannerError(f"Could not start the scan ({exc})") from exc

        if status not in (200, 201) or not location:
            raise ScannerError(f"Unexpected response from scanner (HTTP {status})")
        if not location.lower().startswith("http"):
            location = self.base + "/" + location.lstrip("/")
        return location

    def scan(self, width: int = 2550, height: int = 3510, xres: int = 600,
             yres: int = 600, color_mode: str = "RGB24",
             fmt: str = "image/jpeg", source: str = "Platen") -> bytes:
        """Run a single flatbed scan and return the encoded image bytes.

        ``width``/``height`` are in 1/300-inch units per the eSCL spec, so the
        default 2550 x 3510 is the full A4/Letter platen regardless of dpi.
        The job is always DELETE'd on completion so the scanner returns to Idle.
        """
        settings = f"""<?xml version="1.0" encoding="UTF-8"?>
<scan:ScanSettings xmlns:scan="{ESCL}" xmlns:pwg="{PWG}">
  <pwg:Version>2.9</pwg:Version>
  <pwg:ScanRegions>
    <pwg:ScanRegion>
      <pwg:XOffset>0</pwg:XOffset>
      <pwg:YOffset>0</pwg:YOffset>
      <pwg:Width>{width}</pwg:Width>
      <pwg:Height>{height}</pwg:Height>
    </pwg:ScanRegion>
  </pwg:ScanRegions>
  <pwg:InputSource>{source}</pwg:InputSource>
  <scan:ColorMode>{color_mode}</scan:ColorMode>
  <scan:DocumentFormatExt>{fmt}</scan:DocumentFormatExt>
  <scan:XResolution>{xres}</scan:XResolution>
  <scan:YResolution>{yres}</scan:YResolution>
  <scan:CompressionFactor>1</scan:CompressionFactor>
</scan:ScanSettings>"""

        job_uri = None
        try:
            try:
                job_uri = self._post_job(settings)
            except ScannerError:
                # Epson returns 503 while an earlier (possibly stale) job is
                # still showing as Processing. Cancel it and try once more.
                if self.cancel_all_jobs():
                    job_uri = self._post_job(settings)
                else:
                    raise

            doc_url = job_uri.rstrip("/") + "/NextDocument"
            deadline = time.time() + self.timeout
            last_err: object = "no data"
            while time.time() < deadline:
                try:
                    with self._open(urllib.request.Request(doc_url), timeout=self.timeout) as r:
                        data = r.read()
                        if data:
                            return data
                except urllib.error.HTTPError as exc:
                    last_err = f"HTTP {exc.code}"
                    if exc.code in (404, 503, 409):  # job still warming up
                        time.sleep(1.0)
                        continue
                    raise ScannerError(f"Scanner failed while sending the image ({exc.code})") from exc
                except Exception as exc:  # noqa: BLE001
                    last_err = exc
                    time.sleep(1.0)
            raise ScannerError(f"Timed out waiting for the scan ({last_err})")
        finally:
            if job_uri:
                self.cancel_job(job_uri)
