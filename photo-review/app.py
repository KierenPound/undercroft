#!/usr/bin/env python3
"""Photo Review - a local, desktop-first browser for the photo archive.

Merges two sources into one directory tree:

  * Google Drive -> PhotoScans (including BrenReview)
  * Local SSD    -> KierenReview (albums in Brenda Pictures)

Pick a folder on the left; its photos appear on the right. Drive photos can be
moved to Drive folders; local photos can be moved between albums or to SSD Trash.

Dependency-free: Python standard library plus macOS `sips` for thumbnails.

Run with:  python3 app.py      (or double-click start.command)
"""
from __future__ import annotations

import argparse
import hashlib
import json
import mimetypes
import os
import re
import shutil
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.parse
import urllib.request
import uuid
import webbrowser
from datetime import datetime, timezone
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

APP_DIR = Path(__file__).resolve().parent
CONFIG_PATH = APP_DIR / "config.json"
CACHE_DIR = APP_DIR / "cache"
THUMB_DIR = CACHE_DIR / "thumbs"
BLOB_DIR = CACHE_DIR / "blobs"

DRIVE_API = "https://www.googleapis.com/drive/v3"
TOKEN_URL = "https://oauth2.googleapis.com/token"
FOLDER_MIME = "application/vnd.google-apps.folder"
DRIVE_FIELDS = "id,name,mimeType,size,modifiedTime,parents,thumbnailLink,md5Checksum"

# Extensions treated as photos (lower-case compare).
PHOTO_EXTS = {
    ".jpg", ".jpeg", ".png", ".heic", ".heif", ".tif", ".tiff",
    ".gif", ".bmp", ".webp", ".dng", ".cr2", ".nef", ".arw", ".orf", ".rw2",
}


def log(message: str) -> None:
    print(f"{time.strftime('%H:%M:%S')} {message}", file=sys.stderr, flush=True)


def load_config() -> dict:
    with CONFIG_PATH.open() as handle:
        return json.load(handle)


CFG: dict = {}
DRIVE: "Drive | None" = None
DRIVE_ERROR: str | None = None


# --------------------------------------------------------------------------- #
# Small helpers
# --------------------------------------------------------------------------- #
def natural_key(value: str) -> list:
    """Sort key so 'photo2' precedes 'photo10'."""
    return [int(part) if part.isdigit() else part.lower() for part in re.split(r"(\d+)", value)]


def is_photo(name: str) -> bool:
    return Path(name).suffix.lower() in PHOTO_EXTS and not name.startswith(".")


MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun",
          "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]


def _photo_stamp(value) -> float | None:
    """Turn a photo's 'modified' field (epoch seconds or a Drive ISO string) into a timestamp."""
    if isinstance(value, (int, float)) and value > 0:
        return float(value)
    if isinstance(value, str) and value:
        try:
            return datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()
        except ValueError:
            return None
    return None


def date_range_label(photos: list[dict]) -> str:
    """Human label for the span of dates across a folder, e.g. '4-8 Sep 2010'."""
    stamps = [stamp for stamp in (_photo_stamp(photo.get("modified")) for photo in photos) if stamp]
    if not stamps:
        return ""
    first = datetime.fromtimestamp(min(stamps))
    last = datetime.fromtimestamp(max(stamps))
    if first.date() == last.date():
        return f"{first.day} {MONTHS[first.month - 1]} {first.year}"
    if (first.year, first.month) == (last.year, last.month):
        return f"{first.day}-{last.day} {MONTHS[first.month - 1]} {first.year}"
    if first.year == last.year:
        return (f"{first.day} {MONTHS[first.month - 1]} - "
                f"{last.day} {MONTHS[last.month - 1]} {first.year}")
    return (f"{first.day} {MONTHS[first.month - 1]} {first.year} - "
            f"{last.day} {MONTHS[last.month - 1]} {last.year}")


def drive_escape(value: str) -> str:
    """Escape a string for use inside a Drive query literal."""
    return value.replace("\\", "\\\\").replace("'", "\\'")


# --------------------------------------------------------------------------- #
# Google Drive (OAuth user account, raw REST)
# --------------------------------------------------------------------------- #
class Drive:
    """Minimal Drive v3 client: refresh an OAuth token and call the REST API."""

    def __init__(self, token_path: Path, bootstrap_path: Path | None = None):
        self.token_path = token_path
        if not token_path.exists() and bootstrap_path and bootstrap_path.exists():
            token_path.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(bootstrap_path, token_path)
        data = json.loads(token_path.read_text())
        self.client_id = data["client_id"]
        self.client_secret = data["client_secret"]
        self.refresh_token = data["refresh_token"]
        self.access_token = data.get("token")
        self.expiry = self._parse_expiry(data.get("expiry"))
        self._lock = threading.Lock()

    @staticmethod
    def _parse_expiry(value: str | None) -> float:
        if not value:
            return 0.0
        try:
            return datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()
        except ValueError:
            return 0.0

    def _valid(self) -> bool:
        return bool(self.access_token) and time.time() < self.expiry - 60

    def _refresh(self) -> None:
        body = urllib.parse.urlencode({
            "client_id": self.client_id,
            "client_secret": self.client_secret,
            "refresh_token": self.refresh_token,
            "grant_type": "refresh_token",
        }).encode()
        request = urllib.request.Request(TOKEN_URL, data=body, method="POST")
        with urllib.request.urlopen(request, timeout=30) as response:
            payload = json.loads(response.read())
        self.access_token = payload["access_token"]
        self.expiry = time.time() + int(payload.get("expires_in", 3600))
        stored = json.loads(self.token_path.read_text())
        stored["token"] = self.access_token
        stored["expiry"] = datetime.fromtimestamp(self.expiry, timezone.utc).isoformat().replace("+00:00", "Z")
        self.token_path.write_text(json.dumps(stored))

    def _send(self, url: str, params: dict | None = None, *, method: str = "GET",
              body: dict | None = None, raw: bool = False):
        if not self._valid():
            self._refresh()
        if params:
            url = f"{url}{'&' if '?' in url else '?'}{urllib.parse.urlencode(params)}"
        data = json.dumps(body).encode() if body is not None else None
        headers = {"Authorization": f"Bearer {self.access_token}", "User-Agent": "photo-review"}
        if data:
            headers["Content-Type"] = "application/json"

        def attempt():
            request = urllib.request.Request(url, data=data, headers=headers, method=method)
            with urllib.request.urlopen(request, timeout=120) as response:
                return response.read()

        try:
            payload = attempt()
        except urllib.error.HTTPError as error:
            if error.code != 401:
                raise
            self._refresh()
            headers["Authorization"] = f"Bearer {self.access_token}"
            payload = attempt()
        return payload if raw else json.loads(payload)

    # -- API surface -------------------------------------------------------- #
    def about(self) -> str:
        data = self._send(f"{DRIVE_API}/about", {"fields": "user(emailAddress)"})
        return data.get("user", {}).get("emailAddress", "signed in")

    def list_children(self, folder_id: str) -> list[dict]:
        files: list[dict] = []
        page: str | None = None
        while True:
            params = {
                "q": f"'{folder_id}' in parents and trashed = false",
                "fields": "nextPageToken,files(" + DRIVE_FIELDS + ")",
                "pageSize": "1000",
                "orderBy": "folder,name_natural",
                "supportsAllDrives": "true",
                "includeItemsFromAllDrives": "true",
            }
            if page:
                params["pageToken"] = page
            data = self._send(f"{DRIVE_API}/files", params)
            files.extend(data.get("files", []))
            page = data.get("nextPageToken")
            if not page:
                return files

    def get_file(self, file_id: str) -> dict:
        return self._send(f"{DRIVE_API}/files/{file_id}", {"fields": DRIVE_FIELDS})

    def ensure_folder(self, name: str, parent_id: str) -> str:
        query = (f"name = '{drive_escape(name)}' and '{parent_id}' in parents "
                 f"and mimeType = '{FOLDER_MIME}' and trashed = false")
        found = self._send(f"{DRIVE_API}/files", {"q": query, "fields": "files(id)", "pageSize": "5"})
        files = found.get("files", [])
        if files:
            return files[0]["id"]
        created = self._send(f"{DRIVE_API}/files", method="POST",
                             body={"name": name, "mimeType": FOLDER_MIME, "parents": [parent_id]})
        return created["id"]

    def upload_file(self, source: Path, parent_id: str) -> dict:
        """Upload a local file to Drive and verify its parent and byte count."""
        boundary = f"photo-review-{uuid.uuid4().hex}"
        content_type = mimetypes.guess_type(source.name)[0] or "application/octet-stream"
        metadata = json.dumps({
            "name": source.name,
            "mimeType": content_type,
            "parents": [parent_id],
        }).encode()
        media = source.read_bytes()
        payload = b"".join((
            f"--{boundary}\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n".encode(),
            metadata,
            f"\r\n--{boundary}\r\nContent-Type: {content_type}\r\n\r\n".encode(),
            media,
            f"\r\n--{boundary}--\r\n".encode(),
        ))
        url = f"https://www.googleapis.com/upload/drive/v3/files?{urllib.parse.urlencode({
            'uploadType': 'multipart', 'fields': 'id', 'supportsAllDrives': 'true'
        })}"
        headers = {
            "Authorization": f"Bearer {self.access_token}",
            "Content-Type": f"multipart/related; boundary={boundary}",
            "User-Agent": "photo-review",
        }

        def attempt() -> bytes:
            request = urllib.request.Request(url, data=payload, headers=headers, method="POST")
            with urllib.request.urlopen(request, timeout=300) as response:
                return response.read()

        if not self._valid():
            self._refresh()
            headers["Authorization"] = f"Bearer {self.access_token}"
        try:
            response = attempt()
        except urllib.error.HTTPError as error:
            if error.code != 401:
                raise
            self._refresh()
            headers["Authorization"] = f"Bearer {self.access_token}"
            response = attempt()

        uploaded = json.loads(response)
        file_id = uploaded.get("id")
        if not file_id:
            raise RuntimeError("Drive upload did not return a file ID.")
        verified = self.get_file(file_id)
        if parent_id not in verified.get("parents", []):
            raise RuntimeError("Drive did not confirm the upload in the destination folder.")
        if int(verified.get("size") or -1) != len(media):
            raise RuntimeError("Drive upload size did not match the local photo.")
        checksum = verified.get("md5Checksum")
        if checksum and checksum != hashlib.md5(media).hexdigest():
            raise RuntimeError("Drive upload checksum did not match the local photo.")
        return verified

    def update_media(self, file_id: str, data: bytes, content_type: str) -> dict:
        """Replace a file's bytes in place, keeping it in its folder."""
        url = (f"https://www.googleapis.com/upload/drive/v3/files/{file_id}?"
               + urllib.parse.urlencode({"uploadType": "media", "fields": DRIVE_FIELDS,
                                         "supportsAllDrives": "true"}))
        headers = {
            "Authorization": f"Bearer {self.access_token}",
            "Content-Type": content_type,
            "User-Agent": "photo-review",
        }

        def attempt() -> bytes:
            request = urllib.request.Request(url, data=data, headers=headers, method="PATCH")
            with urllib.request.urlopen(request, timeout=300) as response:
                return response.read()

        if not self._valid():
            self._refresh()
            headers["Authorization"] = f"Bearer {self.access_token}"
        try:
            response = attempt()
        except urllib.error.HTTPError as error:
            if error.code != 401:
                raise
            self._refresh()
            headers["Authorization"] = f"Bearer {self.access_token}"
            response = attempt()
        return json.loads(response)

    def move(self, file_id: str, add_parent: str, remove_parent: str) -> dict:
        return self._send(f"{DRIVE_API}/files/{file_id}",
                          {"addParents": add_parent, "removeParents": remove_parent,
                           "fields": "id,parents"}, method="PATCH")

    def fetch_bytes(self, url: str) -> bytes:
        return self._send(url, raw=True)

    def download_to(self, file_id: str, destination: Path) -> None:
        payload = self._send(f"{DRIVE_API}/files/{file_id}?alt=media", raw=True)
        destination.write_bytes(payload)


# --------------------------------------------------------------------------- #
# Thumbnails (macOS `sips`)
# --------------------------------------------------------------------------- #
def thumb_key(source: str, identifier: str, version: str, px: int) -> Path:
    digest = hashlib.sha1(f"{source}|{identifier}|{version}|{px}".encode()).hexdigest()
    return THUMB_DIR / f"{digest}.jpg"


def sips_resize(source: Path, destination: Path, px: int) -> bool:
    try:
        subprocess.run(
            ["sips", "-Z", str(px), "-s", "format", "jpeg", str(source), "--out", str(destination)],
            check=True, capture_output=True, timeout=90,
        )
    except (subprocess.SubprocessError, OSError):
        return False
    return destination.exists() and destination.stat().st_size > 0


def local_thumb(path: Path, px: int) -> Path | None:
    version = str(int(path.stat().st_mtime))
    key = thumb_key("l", str(path), version, px)
    if key.exists():
        return key
    THUMB_DIR.mkdir(parents=True, exist_ok=True)
    return key if sips_resize(path, key, px) else None


def drive_thumb(file_id: str, px: int) -> Path | None:
    meta = DRIVE.get_file(file_id)
    version = meta.get("modifiedTime", "")
    key = thumb_key("d", file_id, version, px)
    if key.exists():
        return key
    THUMB_DIR.mkdir(parents=True, exist_ok=True)

    link = meta.get("thumbnailLink")
    if link:
        url = re.sub(r"=s\d+.*$", "", link) + f"=s{px}"
        try:
            temp = key.with_suffix(".tmp")
            temp.write_bytes(DRIVE.fetch_bytes(url))
            temp.replace(key)
            return key
        except (urllib.error.URLError, OSError):
            pass

    blob = BLOB_DIR / file_id
    try:
        if not blob.exists():
            BLOB_DIR.mkdir(parents=True, exist_ok=True)
            DRIVE.download_to(file_id, blob)
        if sips_resize(blob, key, px):
            return key
    except (urllib.error.URLError, OSError):
        pass
    return None


# --------------------------------------------------------------------------- #
# Node addressing: "d:<driveFileId>" or "l:<localRelPath>"
# --------------------------------------------------------------------------- #
class NotFound(Exception):
    pass


def local_root() -> Path:
    return Path(CFG["local"]["root"]).resolve()


def local_path(rel: str) -> Path:
    root = local_root()
    target = (root / rel).resolve()
    if target != root and root not in target.parents:
        raise NotFound("Path is outside the allowed root.")
    return target


def review_albums() -> list[Path]:
    """Album folders after the configured cut-off, sorted naturally."""
    albums_root = local_path(CFG["local"]["albums_dir"])
    cutoff = str(CFG["local"].get("after", "")).lower()
    if not albums_root.is_dir():
        return []
    albums = [entry for entry in albums_root.iterdir()
              if entry.is_dir() and not entry.name.startswith(".")]
    albums = [entry for entry in albums if entry.name.lower() > cutoff]
    return sorted(albums, key=lambda entry: natural_key(entry.name))


def local_children(rel: str, want_photos: bool) -> tuple[list[dict], list[dict]]:
    base = local_path(rel)
    if not base.is_dir():
        raise NotFound("No such folder.")
    folders, photos = [], []
    for entry in sorted(base.iterdir(), key=lambda item: natural_key(item.name)):
        if entry.name.startswith("."):
            continue
        if entry.is_dir():
            folders.append({"node": f"l:{rel}/{entry.name}", "name": entry.name})
        elif want_photos and is_photo(entry.name):
            stat = entry.stat()
            photos.append({
                "node": f"l:{rel}/{entry.name}",
                "name": entry.name,
                "src": "l",
                "bytes": stat.st_size,
                "modified": int(stat.st_mtime),
            })
    return folders, photos


def drive_children(folder_id: str, want_photos: bool) -> tuple[list[dict], list[dict]]:
    folders, photos = [], []
    for item in DRIVE.list_children(folder_id):
        if item["mimeType"] == FOLDER_MIME:
            folders.append({"node": f"d:{item['id']}", "name": item["name"]})
        elif want_photos and item["mimeType"].startswith("image/"):
            photos.append({
                "node": f"d:{item['id']}",
                "name": item["name"],
                "src": "d",
                "bytes": int(item.get("size") or 0),
                "modified": item.get("modifiedTime", ""),
            })
    return folders, photos


def target_folders() -> list[dict]:
    """Local To Delete / Miscellaneous live beside the albums, so surface them."""
    folders = []
    for key in ("delete", "misc"):
        name = CFG["targets"][key]
        if (local_root() / name).is_dir():
            folders.append({"node": f"l:{name}", "name": name})
    return folders


def drive_folder_target_folders() -> list[dict]:
    """Subfolders of the configured 'To Folder' picker (e.g. Drive / BrenReview)."""
    folder_id = CFG.get("folder_target", {}).get("folder_id")
    if not folder_id:
        return []
    return drive_children(folder_id, want_photos=False)[0]


def local_folder_target_folders() -> list[dict]:
    """Top-level KierenReview albums, used as local photo destinations."""
    albums_dir = CFG["local"]["albums_dir"]
    return [
        {"node": f"l:{albums_dir}/{album.name}", "name": album.name}
        for album in review_albums()
    ]


def can_bin_local_folder(node: str) -> bool:
    if not node.startswith("l:"):
        return False
    folder = local_path(node[2:])
    albums_root = local_path(CFG["local"]["albums_dir"])
    return folder.is_dir() and folder != albums_root and albums_root in folder.parents


def node_children(node: str) -> list[dict]:
    if node == "review":
        items = target_folders()
        items.extend({"node": f"l:{CFG['local']['albums_dir']}/{album.name}", "name": album.name}
                     for album in review_albums())
        return items
    if node.startswith("d:"):
        return drive_children(node[2:], want_photos=False)[0]
    if node.startswith("l:"):
        return local_children(node[2:], want_photos=False)[0]
    raise NotFound("Unknown node.")


def node_folder(node: str) -> tuple[str, str, list[dict], list[dict]]:
    """Return (label, kind, folders, photos) for a node."""
    if node == "review":
        return CFG["local"].get("root_label", "KierenReview"), "local", node_children("review"), []
    if node.startswith("d:"):
        folder_id = node[2:]
        if folder_id == CFG["drive"]["root_folder_id"]:
            label = CFG["drive"].get("root_label", "PhotoScans")
        else:
            label = DRIVE.get_file(folder_id)["name"]
        folders, photos = drive_children(folder_id, want_photos=True)
        return label, "drive", folders, photos
    if node.startswith("l:"):
        rel = node[2:]
        base = local_path(rel)
        if str(base) == str(local_root()):
            label = CFG["local"].get("root_label", "KierenReview")
        else:
            label = base.name
        folders, photos = local_children(rel, want_photos=True)
        return label, "local", folders, photos
    raise NotFound("Unknown node.")


# --------------------------------------------------------------------------- #
# Moving photos
# --------------------------------------------------------------------------- #
def resolve_destination(target: str, folder_node: str | None) -> str:
    """Return the Drive folder id for a move target.

    "delete"/"misc" resolve to the like-named folder under the Drive root;
    "folder" uses a Drive folder chosen from the To Folder dropdown.
    """
    if target == "folder":
        if not folder_node or not folder_node.startswith("d:"):
            raise NotFound("No destination folder selected.")
        folder_id = folder_node[2:]
        allowed = {
            item["node"].split(":", 1)[1]
            for item in drive_folder_target_folders()
        }
        if folder_id not in allowed:
            raise NotFound("Unknown destination folder.")
        return folder_id
    if target in CFG.get("targets", {}):
        return DRIVE.ensure_folder(CFG["targets"][target], CFG["drive"]["root_folder_id"])
    raise NotFound("Unknown destination.")


def move_local_to_drive(node: str, destination_id: str) -> None:
    source = local_path(node[2:])
    if not source.is_file():
        raise NotFound("File no longer exists.")
    DRIVE.upload_file(source, destination_id)
    try:
        source.unlink()
    except OSError as error:
        raise RuntimeError(
            f"Uploaded to Drive, but could not remove the SSD original: {error}"
        ) from error


def local_trash_directory(source: Path) -> Path:
    """Return this file's per-user macOS Trash on the same mounted volume."""
    device = source.stat().st_dev
    volume_root = source
    while volume_root.parent != volume_root:
        parent = volume_root.parent
        if parent.stat().st_dev != device:
            break
        volume_root = parent
    return volume_root / ".Trashes" / str(os.getuid())


def move_local_to_trash(node: str) -> None:
    source = local_path(node[2:])
    if not source.is_file():
        raise NotFound("File no longer exists.")

    trash = local_trash_directory(source)
    trash.mkdir(parents=True, exist_ok=True)
    if trash.stat().st_dev != source.stat().st_dev:
        raise RuntimeError("The volume Trash is not on the same disk.")

    destination = trash / source.name
    suffix = 1
    while destination.exists():
        destination = trash / f"{source.stem} ({suffix}){source.suffix}"
        suffix += 1
    source.rename(destination)


def move_local_to_local(node: str, destination_node: str) -> None:
    source = local_path(node[2:])
    if not source.is_file():
        raise NotFound("File no longer exists.")
    if not destination_node.startswith("l:"):
        raise NotFound("Unknown local destination.")

    destination = local_path(destination_node[2:])
    allowed = {album.resolve() for album in review_albums()}
    if destination not in allowed:
        raise NotFound("Unknown KierenReview folder.")
    if source.parent.resolve() == destination:
        raise NotFound("The photo is already in that folder.")

    target = destination / source.name
    suffix = 1
    while target.exists():
        target = destination / f"{source.stem} ({suffix}){source.suffix}"
        suffix += 1
    source.rename(target)


def bin_local_folder(node: str) -> str:
    if not can_bin_local_folder(node):
        raise NotFound("Only folders inside KierenReview can be binned.")
    source = local_path(node[2:])
    trash = local_trash_directory(source)
    trash.mkdir(parents=True, exist_ok=True)
    if trash.stat().st_dev != source.stat().st_dev:
        raise RuntimeError("The volume Trash is not on the same disk.")

    destination = trash / source.name
    suffix = 1
    while destination.exists():
        destination = trash / f"{source.name} ({suffix})"
        suffix += 1
    source.rename(destination)
    return source.name


def move_drive(node: str, destination_id: str) -> None:
    file_id = node[2:]
    meta = DRIVE.get_file(file_id)
    if destination_id in meta.get("parents", []):
        return  # already there
    parents = ",".join(meta.get("parents", []))
    DRIVE.move(file_id, destination_id, parents)


def move_photo(node: str, target: str, folder_node: str | None = None) -> None:
    if not node.startswith(("l:", "d:")):
        raise NotFound("Unknown node.")
    if node.startswith("l:") and target == "delete":
        # Local KierenReview photos go to the SSD Trash without a Drive upload.
        move_local_to_trash(node)
        return
    if target == "folder" and folder_node and folder_node.startswith("l:"):
        if not node.startswith("l:"):
            raise NotFound("Drive photos can only be moved to Drive folders.")
        move_local_to_local(node, folder_node)
        return
    destination_id = resolve_destination(target, folder_node)
    if node.startswith("l:"):
        move_local_to_drive(node, destination_id)
    else:
        move_drive(node, destination_id)


# --------------------------------------------------------------------------- #
# Rotating photos (macOS `sips`; positive degrees rotate clockwise)
# --------------------------------------------------------------------------- #
def sips_rotate(source: Path, destination: Path, degrees: int) -> None:
    try:
        subprocess.run(
            ["sips", "-r", str(degrees), str(source), "--out", str(destination)],
            check=True, capture_output=True, timeout=180,
        )
    except (subprocess.SubprocessError, OSError) as error:
        destination.unlink(missing_ok=True)
        raise RuntimeError(f"Rotation failed: {error}") from error
    if not destination.exists() or destination.stat().st_size == 0:
        destination.unlink(missing_ok=True)
        raise RuntimeError("Rotation produced no output.")


def rotate_local(node: str, degrees: int) -> dict:
    path = local_path(node[2:])
    if not path.is_file():
        raise NotFound("File no longer exists.")
    temp = path.parent / f".rot.{path.name}"
    try:
        sips_rotate(path, temp, degrees)
        os.replace(temp, path)
    finally:
        temp.unlink(missing_ok=True)
    return {"node": node, "modified": int(path.stat().st_mtime)}


def rotate_drive(node: str, degrees: int) -> dict:
    file_id = node[2:]
    meta = DRIVE.get_file(file_id)
    name = meta.get("name", "photo.jpg")
    suffix = Path(name).suffix or ".jpg"
    BLOB_DIR.mkdir(parents=True, exist_ok=True)
    source = BLOB_DIR / f"rot-{file_id}{suffix}"
    rotated = BLOB_DIR / f"rot-{file_id}.out{suffix}"
    try:
        DRIVE.download_to(file_id, source)
        sips_rotate(source, rotated, degrees)
        content_type = meta.get("mimeType") or mimetypes.guess_type(name)[0] or "image/jpeg"
        updated = DRIVE.update_media(file_id, rotated.read_bytes(), content_type)
    finally:
        source.unlink(missing_ok=True)
        rotated.unlink(missing_ok=True)
    return {"node": node, "modified": updated.get("modifiedTime", "")}


def rotate_photo(node: str, degrees: int) -> dict:
    degrees %= 360
    if degrees not in (90, 180, 270):
        raise NotFound("Rotate by 90, 180 or 270 degrees.")
    if node.startswith("l:"):
        return rotate_local(node, degrees)
    if node.startswith("d:"):
        return rotate_drive(node, degrees)
    raise NotFound("Unknown node.")


# --------------------------------------------------------------------------- #
# HTTP layer
# --------------------------------------------------------------------------- #
class Handler(BaseHTTPRequestHandler):
    server_version = "PhotoReview"

    def log_message(self, fmt, *args):  # keep the terminal readable
        return

    # -- responses ---------------------------------------------------------- #
    def send_json(self, payload: dict, status: int = 200) -> None:
        body = json.dumps(payload).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.end_headers()
        self.wfile.write(body)

    def send_bytes(self, payload: bytes, content_type: str, status: int = 200,
                   cache: str = "no-store") -> None:
        self.send_response(status)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(payload)))
        self.send_header("Cache-Control", cache)
        self.end_headers()
        self.wfile.write(payload)

    # -- routes ------------------------------------------------------------- #
    def do_GET(self) -> None:
        parsed = urllib.parse.urlparse(self.path)
        query = urllib.parse.parse_qs(parsed.query)
        try:
            if parsed.path in ("/", "/index.html"):
                return self.send_bytes((APP_DIR / "index.html").read_bytes(),
                                       "text/html; charset=utf-8")
            if parsed.path == "/api/status":
                return self.send_json(status_payload())
            if parsed.path == "/api/tree":
                return self.send_json({"roots": [
                    {"node": f"d:{CFG['drive']['root_folder_id']}",
                     "label": CFG["drive"].get("root_label", "PhotoScans"), "kind": "drive"},
                    {"node": "review",
                     "label": CFG["local"].get("root_label", "KierenReview"), "kind": "local"},
                ]})
            if parsed.path == "/api/children":
                return self.send_json({"folders": node_children(query["node"][0])})
            if parsed.path == "/api/folders":
                kind = query.get("kind", ["drive"])[0]
                if kind == "local":
                    label = "KierenReview"
                    folders = local_folder_target_folders()
                elif kind == "drive":
                    label = CFG.get("folder_target", {}).get("label", "BrenReview")
                    folders = drive_folder_target_folders()
                else:
                    raise NotFound("Unknown folder source.")
                return self.send_json({
                    "label": label,
                    "folders": folders,
                })
            if parsed.path == "/api/folder":
                return self.send_json(folder_payload(query))
            if parsed.path == "/api/thumb":
                return self.thumb_response(query)
            if parsed.path == "/api/image":
                return self.image_response(query["node"][0])
            raise NotFound("Not found.")
        except NotFound as error:
            self.send_json({"error": str(error)}, 404)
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
            if parsed.path == "/api/move":
                moved, failed = [], []
                folder_node = body.get("folder")
                for node in body.get("nodes", []):
                    try:
                        move_photo(node, body.get("target"), folder_node)
                        moved.append(node)
                    except Exception as error:  # noqa: BLE001
                        failed.append({"node": node, "error": str(error)})
                return self.send_json({"moved": moved, "failed": failed})
            if parsed.path == "/api/rotate":
                result = rotate_photo(str(body.get("node") or ""), int(body.get("degrees") or 0))
                return self.send_json(result)
            if parsed.path == "/api/bin-folder":
                name = bin_local_folder(str(body.get("node") or ""))
                return self.send_json({"binned": name})
            raise NotFound("Not found.")
        except NotFound as error:
            self.send_json({"error": str(error)}, 404)
        except Exception as error:  # noqa: BLE001
            log(f"POST {self.path} failed: {error}")
            self.send_json({"error": str(error)}, 500)

    # -- image helpers ------------------------------------------------------ #
    def thumb_response(self, query: dict) -> None:
        node = query["node"][0]
        px = int(query.get("px", [CFG.get("thumbnail_px", 320)])[0])
        px = min(max(px, 96), 512)
        if node.startswith("d:"):
            path = drive_thumb(node[2:], px)
        elif node.startswith("l:"):
            path = local_thumb(local_path(node[2:]), px)
        else:
            raise NotFound("Unknown node.")
        if path is None:
            raise NotFound("No thumbnail available.")
        self.send_bytes(path.read_bytes(), "image/jpeg", cache="max-age=86400")

    def image_response(self, node: str) -> None:
        if node.startswith("d:"):
            meta = DRIVE.get_file(node[2:])
            payload = DRIVE.fetch_bytes(f"{DRIVE_API}/files/{node[2:]}?alt=media")
            content_type = meta.get("mimeType", "application/octet-stream")
        elif node.startswith("l:"):
            path = local_path(node[2:])
            if not path.is_file():
                raise NotFound("File no longer exists.")
            payload = path.read_bytes()
            content_type = mimetypes.guess_type(path.name)[0] or "application/octet-stream"
        else:
            raise NotFound("Unknown node.")
        self.send_bytes(payload, content_type)


def status_payload() -> dict:
    drive_email, drive_ok = None, False
    if DRIVE is not None:
        try:
            drive_email, drive_ok = DRIVE.about(), True
        except Exception as error:  # noqa: BLE001
            drive_email = f"error: {error}"
    root = local_root()
    return {
        "drive": {"ok": drive_ok, "email": drive_email, "error": DRIVE_ERROR},
        "local": {"ok": root.is_dir(), "root": str(root)},
        "targets": CFG["targets"],
    }


def folder_payload(query: dict) -> dict:
    node = query["node"][0]
    size = int(query.get("size", [CFG.get("page_size", 32)])[0])
    page = max(1, int(query.get("page", ["1"])[0]))

    label, kind, folders, photos = node_folder(node)
    photos.sort(key=lambda item: natural_key(item["name"]))
    total = len(photos)
    dates = date_range_label(photos)
    if size > 0:
        start = (page - 1) * size
        photos = photos[start:start + size]
        pages = max(1, -(-total // size))
    else:
        pages = 1

    for photo in photos:
        photo["thumb"] = f"/api/thumb?node={urllib.parse.quote(photo['node'])}&v={photo['modified']}"
    return {
        "node": node, "label": label, "kind": kind, "dates": dates,
        "folders": folders, "photos": photos,
        "total": total, "page": page, "size": size, "pages": pages,
        "deleteLabel": "Bin" if kind == "local" else CFG["targets"]["delete"],
        "miscLabel": CFG["targets"]["misc"],
        "canBinFolder": can_bin_local_folder(node),
    }


def main() -> None:
    global CFG, DRIVE, DRIVE_ERROR
    parser = argparse.ArgumentParser(description="Photo Review local server")
    parser.add_argument("--port", type=int, default=None)
    parser.add_argument("--open", action="store_true", help="open a browser on start")
    args = parser.parse_args()

    CFG = load_config()
    host = str(CFG.get("host", "127.0.0.1"))
    port = args.port or int(CFG.get("port", 8799))

    if CFG.get("drive", {}).get("enabled", True):
        try:
            token = (APP_DIR / CFG["drive"]["token_path"]).resolve()
            bootstrap = (APP_DIR / CFG["drive"]["bootstrap_token_path"]).resolve()
            DRIVE = Drive(token, bootstrap)
            log(f"Drive signed in as {DRIVE.about()}")
        except Exception as error:  # noqa: BLE001
            DRIVE_ERROR = str(error)
            log(f"Drive unavailable: {error}")

    server = ThreadingHTTPServer((host, port), Handler)
    server.daemon_threads = True
    url = f"http://127.0.0.1:{port}"
    log(f"Photo Review on this Mac: {url}")
    if host == "0.0.0.0":
        log(f"Other devices on your home network: http://<this-Mac's-Wi-Fi-IP>:{port}")
    if args.open:
        threading.Thread(target=lambda: (time.sleep(1.2), webbrowser.open(url)),
                         daemon=True).start()
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        log("Stopping.")


if __name__ == "__main__":
    main()
