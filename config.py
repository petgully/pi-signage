"""
Central configuration for Pi Signage.

Every value can be overridden via environment variables (loaded from a local
``.env`` file when present). Sensible defaults let the app run out of the box
for local development without any setup.
"""
from __future__ import annotations

import os
from pathlib import Path

try:
    from dotenv import load_dotenv
except Exception:  # python-dotenv is optional; app still runs without it
    load_dotenv = None

BASE_DIR = Path(__file__).resolve().parent

if load_dotenv is not None:
    load_dotenv(BASE_DIR / ".env")


# --------------------------------------------------------------------------- #
# Typed env helpers
# --------------------------------------------------------------------------- #
def _str(name: str, default: str) -> str:
    value = os.environ.get(name)
    return value if value not in (None, "") else default


def _int(name: str, default: int) -> int:
    try:
        return int(str(os.environ.get(name, "")).strip())
    except (TypeError, ValueError):
        return default


def _float(name: str, default: float) -> float:
    try:
        return float(str(os.environ.get(name, "")).strip())
    except (TypeError, ValueError):
        return default


def _bool(name: str, default: bool) -> bool:
    raw = os.environ.get(name)
    if raw is None or raw == "":
        return default
    return raw.strip().lower() in ("1", "true", "yes", "on")


# --------------------------------------------------------------------------- #
# Paths (local content cache + secrets)
# --------------------------------------------------------------------------- #
MEDIA_DIR = Path(_str("SIGNAGE_MEDIA_DIR", str(BASE_DIR / "media")))
CACHE_DIR = MEDIA_DIR / "cache"      # rclone's persistent incremental mirror
ACTIVE_DIR = MEDIA_DIR / "active"    # what the web server actually serves
SECRETS_DIR = Path(_str("SIGNAGE_SECRETS_DIR", str(BASE_DIR / "secrets")))

# --------------------------------------------------------------------------- #
# Google Drive / rclone sync
# --------------------------------------------------------------------------- #
# Primary (unattended) auth: a Google service-account JSON + the Drive folder ID.
SA_FILE = _str("SIGNAGE_SA_FILE", str(SECRETS_DIR / "service_account.json"))
DRIVE_FOLDER_ID = _str("SIGNAGE_DRIVE_FOLDER_ID", "")
# Optional override: a pre-configured rclone remote, e.g. "gdrive:Signage".
# When set, it takes precedence over the service-account connection string.
RCLONE_REMOTE = _str("SIGNAGE_RCLONE_REMOTE", "")
RCLONE_BIN = _str("SIGNAGE_RCLONE_BIN", "rclone")
SYNC_INTERVAL_SEC = _int("SIGNAGE_SYNC_INTERVAL_SEC", 300)
# When the Drive folder is empty, keep the current content instead of going
# black (guards against an accidental wipe). Set true to mirror empties.
ALLOW_EMPTY = _bool("SIGNAGE_ALLOW_EMPTY", False)

# --------------------------------------------------------------------------- #
# Playback behaviour
# --------------------------------------------------------------------------- #
DEFAULT_IMAGE_DURATION = _float("SIGNAGE_DEFAULT_IMAGE_DURATION", 8.0)
POLL_SEC = _int("SIGNAGE_POLL_SEC", 15)          # how often the page checks for new content
TRANSITION_MS = _int("SIGNAGE_TRANSITION_MS", 1000)
FIT = _str("SIGNAGE_FIT", "contain")             # "contain" (letterbox) | "cover" (fill+crop)
VIDEO_MUTED = _bool("SIGNAGE_VIDEO_MUTED", False)

# --------------------------------------------------------------------------- #
# Display (informational; rotation is applied at the OS level by install.sh)
# --------------------------------------------------------------------------- #
SCREEN = _str("SIGNAGE_SCREEN", "1080x1920")     # logical portrait resolution

# --------------------------------------------------------------------------- #
# Web server
# --------------------------------------------------------------------------- #
WEB_HOST = _str("SIGNAGE_WEB_HOST", "127.0.0.1")
WEB_PORT = _int("SIGNAGE_WEB_PORT", 8080)
