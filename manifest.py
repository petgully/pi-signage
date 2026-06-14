"""
Playlist manifest: turn a folder of media into an ordered, versioned playlist.

Two modes:
  * Authored  - if the folder ships a ``manifest.json``, its ``items`` define the
                order and per-image durations (only entries whose files actually
                exist are kept).
  * Automatic - otherwise the playlist is every supported media file, sorted by
                name, using the default image duration.

The ``version`` is a short hash of the folder contents (name + size + mtime of
every file, including ``manifest.json``). It changes whenever the content or the
authored playlist changes, which is how the on-screen page knows to refresh.
"""
from __future__ import annotations

import hashlib
import json
import time
from pathlib import Path
from typing import Dict, List, Optional

IMAGE_EXTS = {"jpg", "jpeg", "png", "gif", "webp", "bmp"}
VIDEO_EXTS = {"mp4", "webm", "mkv", "mov", "m4v"}
MEDIA_EXTS = IMAGE_EXTS | VIDEO_EXTS

MANIFEST_NAME = "manifest.json"


def _ext(name: str) -> str:
    return name.rsplit(".", 1)[-1].lower() if "." in name else ""


def classify(name: str) -> Optional[str]:
    """Return "image", "video", or None for a filename."""
    ext = _ext(name)
    if ext in IMAGE_EXTS:
        return "image"
    if ext in VIDEO_EXTS:
        return "video"
    return None


def list_media(directory: Path) -> List[str]:
    """Supported media filenames in ``directory`` (top level only), name-sorted."""
    if not directory.exists():
        return []
    names = []
    for p in directory.iterdir():
        if p.is_file() and classify(p.name):
            names.append(p.name)
    names.sort(key=str.lower)
    return names


def compute_version(directory: Path) -> str:
    """Stable short hash of a directory's contents (name + size + mtime)."""
    digest = hashlib.sha1()
    if directory.exists():
        for p in sorted(directory.iterdir(), key=lambda x: x.name.lower()):
            if not p.is_file():
                continue
            try:
                st = p.stat()
            except OSError:
                continue
            digest.update(p.name.encode("utf-8", "replace"))
            digest.update(str(st.st_size).encode())
            digest.update(str(int(st.st_mtime)).encode())
    return digest.hexdigest()[:16]


def _load_authored(directory: Path) -> Optional[Dict]:
    mpath = directory / MANIFEST_NAME
    if not mpath.exists():
        return None
    try:
        data = json.loads(mpath.read_text(encoding="utf-8"))
        return data if isinstance(data, dict) else None
    except (OSError, ValueError):
        return None


def build_manifest(active_dir: Path, default_duration: float) -> Dict:
    """Build the resolved playlist served to the screen."""
    files = (
        {p.name: p for p in active_dir.iterdir() if p.is_file()}
        if active_dir.exists()
        else {}
    )
    authored = _load_authored(active_dir)
    items: List[Dict] = []

    if authored and isinstance(authored.get("items"), list):
        ddur = _coerce_float(authored.get("default_image_duration"), default_duration)
        for raw in authored["items"]:
            if not isinstance(raw, dict):
                continue
            fname = raw.get("file")
            if not fname or fname not in files:
                continue
            mtype = raw.get("type") or classify(fname)
            if mtype not in ("image", "video"):
                continue
            entry: Dict = {"file": fname, "type": mtype}
            if mtype == "image":
                entry["duration"] = _coerce_float(raw.get("duration"), ddur)
            items.append(entry)
    else:
        for fname in sorted(files, key=str.lower):
            mtype = classify(fname)
            if not mtype:
                continue
            entry = {"file": fname, "type": mtype}
            if mtype == "image":
                entry["duration"] = float(default_duration)
            items.append(entry)

    return {
        "version": compute_version(active_dir),
        "default_image_duration": float(default_duration),
        "count": len(items),
        "generated_at": time.strftime("%Y-%m-%dT%H:%M:%S"),
        "items": items,
    }


def _coerce_float(value, fallback: float) -> float:
    try:
        out = float(value)
        return out if out > 0 else float(fallback)
    except (TypeError, ValueError):
        return float(fallback)
