"""Photo Scanner - a tiny local web app that turns one flatbed scan into
separate, straightened photo files.

Run with:  python app.py   (or double-click start.command)
"""
from __future__ import annotations

import json
import re
import shutil
import socket
import threading
import uuid
from io import BytesIO
from pathlib import Path

import cv2
import numpy as np
from flask import Flask, abort, jsonify, render_template, request, send_file

import process
from escl import EsclScanner, ScannerError

APP_DIR = Path(__file__).resolve().parent
JOBS_DIR = APP_DIR / "jobs"
CONFIG_PATH = APP_DIR / "config.json"
OAUTH_CREDS_PATH = APP_DIR / "oauth_credentials.json"
TOKEN_PATH = APP_DIR / "token.json"
DEFAULT_BASE = Path.home() / "Desktop" / "PhotoScans"
PORT = 8765

app = Flask(__name__)
JOBS: dict[str, dict] = {}
LOCK = threading.Lock()



# --------------------------------------------------------------------------- #
# Google Drive (OAuth user account)
# --------------------------------------------------------------------------- #
_drive_service = None
_drive_error = None


def drive_service():
    """Return an authenticated Drive service, or None (with _drive_error set)."""
    global _drive_service, _drive_error
    if _drive_service is not None:
        return _drive_service

    if not TOKEN_PATH.exists():
        _drive_error = ("Not signed in. Add oauth_credentials.json (OAuth client, Desktop app type) "
                        "and run setup_drive.command to sign in.")
        return None
    try:
        from google.oauth2.credentials import Credentials
        from google.auth.transport.requests import Request
        from googleapiclient.discovery import build

        # Load the scopes saved in the token itself. Passing a different scope
        # set here makes Google reject the refresh with "invalid_scope".
        creds = Credentials.from_authorized_user_file(str(TOKEN_PATH))
        if creds.expired and creds.refresh_token:
            creds.refresh(Request())
            TOKEN_PATH.write_text(creds.to_json())
        _drive_service = build("drive", "v3", credentials=creds, cache_discovery=False)
        _drive_error = None
        return _drive_service
    except Exception as exc:  # noqa: BLE001
        _drive_error = str(exc)
        return None


def drive_info() -> dict:
    svc = drive_service()
    if svc is None:
        return {"enabled": False, "error": _drive_error}
    try:
        about = svc.about().get(fields="user").execute()
        email = about.get("user", {}).get("emailAddress", "")
        return {"enabled": True, "email": email}
    except Exception:  # noqa: BLE001
        return {"enabled": True, "email": "signed in"}


def drive_get_or_create_folder(name: str, parent_id: str) -> str | None:
    """Return the ID of a subfolder `name` under `parent_id`, creating it if needed."""
    svc = drive_service()
    if svc is None or not parent_id or not name:
        return None
    safe = name.replace("/", "-").strip()
    if not safe:
        return None
    # Look for an existing folder with that name (avoids duplicates on re-saves)
    q = (f"name = {json.dumps(safe)} and '{parent_id}' in parents "
         "and mimeType = 'application/vnd.google-apps.folder' and trashed = false")
    found = svc.files().list(q=q, fields="files(id)", pageSize=5).execute()
    files = found.get("files", [])
    if files:
        return files[0]["id"]
    body = {
        "name": safe,
        "mimeType": "application/vnd.google-apps.folder",
        "parents": [parent_id],
    }
    f = svc.files().create(body=body, fields="id").execute()
    return f.get("id")


def drive_upload(image: np.ndarray, filename: str, folder_id: str) -> str | None:
    svc = drive_service()
    if svc is None or not folder_id:
        return None
    from googleapiclient.http import MediaIoBaseUpload

    ok, encoded = cv2.imencode(".jpg", image, [cv2.IMWRITE_JPEG_QUALITY, 95])
    if not ok:
        return None
    body = {"name": filename, "parents": [folder_id]}
    media = MediaIoBaseUpload(BytesIO(encoded.tobytes()), mimetype="image/jpeg", resumable=True)
    f = svc.files().create(body=body, media_body=media, fields="id").execute()
    return f.get("id")


def _next_photo_number(names) -> int:
    """Return the next sequence number from existing photo filenames."""
    found = []
    for name in names:
        match = re.fullmatch(r"photo_(\d+)(?:-\d+)?\.jpe?g", name, re.IGNORECASE)
        if match:
            found.append(int(match.group(1)))
    return max(found, default=0) + 1


def next_local_photo_number(folder: Path) -> int:
    names = (path.name for path in folder.iterdir()) if folder.exists() else ()
    return _next_photo_number(names)


def next_drive_photo_number(folder_id: str) -> int:
    """Continue numbering from images already present in a Drive album folder."""
    svc = drive_service()
    if svc is None:
        raise RuntimeError(f"Google Drive is unavailable: {_drive_error or 'not signed in'}")

    names = []
    page_token = None
    while True:
        params = {
            "q": f"'{folder_id}' in parents and trashed = false",
            "fields": "nextPageToken,files(name)",
            "pageSize": 1000,
        }
        if page_token:
            params["pageToken"] = page_token
        response = svc.files().list(**params).execute()
        names.extend(item.get("name", "") for item in response.get("files", []))
        page_token = response.get("nextPageToken")
        if not page_token:
            break
    return _next_photo_number(names)


def prepare_drive_folder(name: str, cfg: dict) -> str:
    """Validate Drive settings and return the destination album folder ID."""
    parent_id = cfg.get("drive_folder_id")
    if not parent_id:
        raise RuntimeError("Google Drive is enabled, but its folder ID is missing.")
    if drive_service() is None:
        raise RuntimeError(f"Google Drive is unavailable: {_drive_error or 'not signed in'}")
    try:
        folder_id = drive_get_or_create_folder(name, parent_id)
    except Exception as exc:  # noqa: BLE001
        raise RuntimeError(f"Could not open the Google Drive folder: {exc}") from exc
    if not folder_id:
        raise RuntimeError("Could not find or create the Google Drive album folder.")
    return folder_id


# --------------------------------------------------------------------------- #
# config
# --------------------------------------------------------------------------- #
def load_config() -> dict:
    cfg = {
        "host": "EPSON8190AD.local",
        "scheme": "https",
        "base_dir": str(DEFAULT_BASE),
        "drive_enabled": False,
        "drive_folder_id": "",
    }
    if CONFIG_PATH.exists():
        try:
            cfg.update(json.loads(CONFIG_PATH.read_text()))
        except (OSError, ValueError):
            pass
    return cfg


def write_config(cfg: dict) -> None:
    CONFIG_PATH.write_text(json.dumps(cfg, indent=2))


def get_scanner() -> EsclScanner:
    cfg = load_config()
    return EsclScanner(host=cfg["host"], scheme=cfg.get("scheme", "https"))


def safe_folder(name: str) -> str:
    name = (name or "").strip()
    for ch in '/\\:*?"<>|':
        name = name.replace(ch, "-")
    name = name.replace("..", "").strip(" .")
    return name


def update(job_id: str, **fields) -> None:
    with LOCK:
        JOBS[job_id].update(fields)


# --------------------------------------------------------------------------- #
# scan job
# --------------------------------------------------------------------------- #
def run_job(job_id: str, folder: str, dpi: int, preview: bool) -> None:
    outdir = JOBS_DIR / job_id
    outdir.mkdir(parents=True, exist_ok=True)
    drive_uploaded = 0
    drive_only = False
    saved_dir = None
    try:
        update(job_id, message=f"Scanning at {dpi} dpi - keep the lid closed (about 90 s)...",
               progress=8)

        raw = get_scanner().scan(width=2550, height=3510, xres=dpi, yres=dpi)

        update(job_id, progress=50, message="Scan received - looking for photos...")
        img = cv2.imdecode(np.frombuffer(raw, np.uint8), cv2.IMREAD_COLOR)
        if img is None:
            raise ScannerError("The scanner returned data that could not be decoded as an image.")

        if preview:
            cv2.imwrite(str(outdir / "scan_original.jpg"), img,
                        [cv2.IMWRITE_JPEG_QUALITY, 95])

        warning = None
        if process.is_blank(img):
            warning = "The scan looks blank - is the lid closed and are the photos on the glass?"

        boxes = process.detect_photos(img)
        update(job_id, progress=70,
               message=f"Found {len(boxes)} photo(s) - straightening and cropping...")

        if boxes:
            crops = [c for c in (process.extract(img, b) for b in boxes)
                     if c is not None and min(c.shape[:2]) > 60]
        else:
            crops = []
        if not crops:
            crops = [img]
            if not warning:
                warning = "No separate photos were detected, so the whole scan was kept as one image."

        results = []
        n = len(crops)
        for i, crop in enumerate(crops, 1):
            name = f"photo_{i:02d}.jpg"
            cv2.imwrite(str(outdir / name), crop, [cv2.IMWRITE_JPEG_QUALITY, 95])
            thumb_w = 360
            thumb_h = max(1, int(round(thumb_w * crop.shape[0] / crop.shape[1])))
            thumb = cv2.resize(crop, (thumb_w, thumb_h), interpolation=cv2.INTER_AREA)
            cv2.imwrite(str(outdir / f"thumb_{i:02d}.jpg"), thumb, [cv2.IMWRITE_JPEG_QUALITY, 80])
            results.append({"name": name, "index": i,
                            "w": int(crop.shape[1]), "h": int(crop.shape[0])})
            update(job_id, progress=70 + int(25 * i / n))

        if not preview:
            cfg = load_config()
            drive_only = bool(cfg.get("drive_enabled"))
            target = Path(cfg["base_dir"]).expanduser() / folder
            drive_parent = None
            if drive_only:
                drive_parent = prepare_drive_folder(folder, cfg)
                next_number = next_drive_photo_number(drive_parent)
                saved_dir = f"Google Drive/{folder}"
            else:
                target.mkdir(parents=True, exist_ok=True)
                next_number = next_local_photo_number(target)
                saved_dir = str(target)

            for result, crop in zip(results, crops):
                name = f"photo_{next_number:02d}.jpg"
                if drive_only:
                    file_id = drive_upload(crop, name, drive_parent)
                    if not file_id:
                        raise RuntimeError(f"Could not upload {name} to Google Drive.")
                    drive_uploaded += 1
                else:
                    shutil.copy2(outdir / result["name"], target / name)
                result["saved_as"] = name
                next_number += 1

        message = (f"Done - {n} photo(s) saved to {saved_dir}" if saved_dir
                   else f"Preview ready - {n} photo(s) detected, nothing saved")
        if drive_uploaded and not drive_only:
            message += f" · {drive_uploaded} uploaded to Drive"
        update(job_id, state="done", progress=100, message=message, results=results,
               count=n, saved_dir=saved_dir, warning=warning,
               drive_uploaded=drive_uploaded if drive_uploaded else None,
               drive_only=drive_only)
    except Exception as exc:  # noqa: BLE001 - report any failure to the UI
        message = str(exc)
        if drive_only and drive_uploaded:
            message += f" ({drive_uploaded} photo(s) already saved to {saved_dir})"
        update(job_id, state="error", message=message)


# --------------------------------------------------------------------------- #
# routes
# --------------------------------------------------------------------------- #
def local_ip() -> str:
    try:
        s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
        s.connect(("8.8.8.8", 80))
        ip = s.getsockname()[0]
        s.close()
        return ip
    except OSError:
        return "127.0.0.1"


@app.route("/")
def index():
    cfg = load_config()
    return render_template("index.html",
                           base_dir=cfg["base_dir"], host=cfg["host"],
                           drive_enabled=cfg.get("drive_enabled", False),
                           drive_folder_id=cfg.get("drive_folder_id", ""),
                           local_ip=local_ip(), port=PORT)


@app.route("/api/drive")
def api_drive():
    info = drive_info()
    cfg = load_config()
    return jsonify(ok=True, **info,
                   configured=cfg.get("drive_enabled", False),
                   folder_id=cfg.get("drive_folder_id", ""))


@app.route("/api/drive", methods=["POST"])
def api_drive_save():
    data = request.get_json(force=True) or {}
    cfg = load_config()
    cfg["drive_enabled"] = bool(data.get("drive_enabled"))
    if "drive_folder_id" in data:
        cfg["drive_folder_id"] = str(data.get("drive_folder_id", "")).strip()
    write_config(cfg)
    info = drive_info()
    return jsonify(ok=True, configured=cfg["drive_enabled"],
                   folder_id=cfg["drive_folder_id"], **info)


@app.route("/api/scanner")
def api_scanner():
    try:
        return jsonify(ok=True, **get_scanner().info())
    except Exception as exc:  # noqa: BLE001
        return jsonify(ok=False, error=str(exc))


@app.route("/api/config", methods=["POST"])
def api_config():
    data = request.get_json(force=True) or {}
    cfg = load_config()
    if data.get("host"):
        cfg["host"] = data["host"].strip()
    if data.get("base_dir"):
        cfg["base_dir"] = data["base_dir"].strip()
    write_config(cfg)
    return jsonify(ok=True, **cfg)


@app.route("/api/scan", methods=["POST"])
def api_scan():
    data = request.get_json(force=True) or {}
    preview = bool(data.get("preview"))
    folder = safe_folder(data.get("folder", ""))
    if not preview and not folder:
        return jsonify(ok=False, error="Please enter a folder name."), 400
    cfg = load_config()
    if not preview and cfg.get("drive_enabled"):
        if not cfg.get("drive_folder_id"):
            return jsonify(ok=False, error="Google Drive is enabled, but its folder ID is missing."), 400
        if drive_service() is None:
            return jsonify(ok=False, error=f"Google Drive is unavailable: {_drive_error or 'not signed in'}"), 503
    try:
        dpi = int(data.get("dpi", 600))
    except (TypeError, ValueError):
        dpi = 600

    job_id = uuid.uuid4().hex[:8]
    with LOCK:
        JOBS[job_id] = {"state": "running", "progress": 0, "message": "Starting...",
                        "results": [], "folder": folder, "dpi": dpi, "preview": preview}
    threading.Thread(target=run_job, args=(job_id, folder, dpi, preview), daemon=True).start()
    return jsonify(ok=True, job_id=job_id)


@app.route("/api/job/<job_id>")
def api_job(job_id):
    job = JOBS.get(job_id)
    if not job:
        return jsonify(ok=False, error="Unknown job"), 404
    return jsonify(ok=True, **job)


def _rotated(bgr, degrees: int):
    d = int(degrees or 0) % 360
    if d == 0:
        return bgr
    if d == 90:
        return cv2.rotate(bgr, cv2.ROTATE_90_CLOCKWISE)
    if d == 180:
        return cv2.rotate(bgr, cv2.ROTATE_180)
    return cv2.rotate(bgr, cv2.ROTATE_90_COUNTERCLOCKWISE)


@app.route("/api/save", methods=["POST"])
def api_save():
    data = request.get_json(force=True) or {}
    job_id = (data.get("job_id") or "").strip()
    job = JOBS.get(job_id)
    if not job:
        return jsonify(ok=False, error="That scan has expired - scan again."), 404

    folder = safe_folder(data.get("folder", ""))
    if not folder:
        return jsonify(ok=False, error="Please enter a folder name."), 400

    rotations = data.get("rotations") or {}
    cfg = load_config()
    drive_only = bool(cfg.get("drive_enabled"))
    target = Path(cfg["base_dir"]).expanduser() / folder
    saved = []
    drive_ids = []
    drive_parent = None
    try:
        if drive_only:
            drive_parent = prepare_drive_folder(folder, cfg)
            next_number = next_drive_photo_number(drive_parent)
            saved_dir = f"Google Drive/{folder}"
        else:
            target.mkdir(parents=True, exist_ok=True)
            next_number = next_local_photo_number(target)
            saved_dir = str(target)
    except Exception as exc:  # noqa: BLE001
        return jsonify(ok=False, error=str(exc)), 502

    for r in job.get("results", []):
        idx = r["index"]
        src = JOBS_DIR / job_id / f"photo_{idx:02d}.jpg"
        if not src.exists():
            continue
        bgr = cv2.imread(str(src))
        if bgr is None:
            continue
        bgr = _rotated(bgr, rotations.get(str(idx), rotations.get(idx, 0)))
        name = f"photo_{next_number:02d}.jpg"
        if drive_only:
            try:
                fid = drive_upload(bgr, name, drive_parent)
            except Exception as exc:  # noqa: BLE001
                uploaded = f" Earlier uploads: {', '.join(saved)}." if saved else ""
                return jsonify(ok=False,
                               error=f"Google Drive upload failed for {name}: {exc}.{uploaded}"), 502
            if fid:
                drive_ids.append(fid)
            else:
                uploaded = f" Earlier uploads: {', '.join(saved)}." if saved else ""
                return jsonify(ok=False,
                               error=f"Could not upload {name} to Google Drive.{uploaded}"), 502
        else:
            dst = target / name
            if not cv2.imwrite(str(dst), bgr, [cv2.IMWRITE_JPEG_QUALITY, 95]):
                return jsonify(ok=False, error=f"Could not write {name} to the save folder."), 500
        saved.append(name)
        next_number += 1

    if not saved:
        return jsonify(ok=False, error="No photos to save."), 400
    resp = {"ok": True, "saved_dir": saved_dir, "saved": saved, "count": len(saved),
            "drive_only": drive_only}
    if drive_only:
        resp["drive_uploaded"] = len(drive_ids)
    return jsonify(**resp)


@app.route("/thumb/<job_id>/<int:index>")
def thumb(job_id, index):
    path = JOBS_DIR / job_id / f"thumb_{index:02d}.jpg"
    if not path.exists():
        abort(404)
    rot = request.args.get("rot", type=int)
    if rot:
        bgr = cv2.imread(str(path))
        if bgr is not None:
            bgr = _rotated(bgr, rot)
            ok, buf = cv2.imencode(".jpg", bgr, [cv2.IMWRITE_JPEG_QUALITY, 85])
            if ok:
                return send_file(BytesIO(buf.tobytes()), mimetype="image/jpeg")
    return send_file(path, mimetype="image/jpeg")


@app.route("/full/<job_id>/<int:index>")
def full(job_id, index):
    path = JOBS_DIR / job_id / f"photo_{index:02d}.jpg"
    if not path.exists():
        abort(404)
    rot = request.args.get("rot", type=int)
    if rot:
        bgr = cv2.imread(str(path))
        if bgr is not None:
            bgr = _rotated(bgr, rot)
            ok, buf = cv2.imencode(".jpg", bgr, [cv2.IMWRITE_JPEG_QUALITY, 95])
            if ok:
                return send_file(BytesIO(buf.tobytes()), mimetype="image/jpeg")
    return send_file(path, mimetype="image/jpeg")


def _cleanup_jobs() -> None:
    if JOBS_DIR.exists():
        shutil.rmtree(JOBS_DIR, ignore_errors=True)
    JOBS_DIR.mkdir(parents=True, exist_ok=True)


if __name__ == "__main__":
    _cleanup_jobs()
    ip = local_ip()
    print(f"Photo Scanner running:")
    print(f"  on this Mac:  http://127.0.0.1:{PORT}")
    print(f"  from phone:   http://{ip}:{PORT}  (phone must be on the same WiFi)")
    print("Press Ctrl+C here to stop.")
    app.run(host="0.0.0.0", port=PORT, threaded=True, debug=False)
