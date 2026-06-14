#!/usr/bin/env python3
"""
Pull signage content from Google Drive into the local "active" set.

Strategy (offline-resilient, atomic):
  1. ``rclone sync`` the Drive folder into ``media/cache/`` - an incremental
     local mirror, so only changed files are downloaded.
  2. If the cache differs from the live ``media/active/`` set, copy the cache
     into a temp dir and atomically swap it in as the new ``active/``.
  3. On ANY failure (rclone error, no network, Drive unreachable), leave
     ``active/`` untouched so the board keeps playing the last-known-good set.

Run once per invocation; a systemd timer calls it on a schedule.
"""
from __future__ import annotations

import logging
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

import config
from manifest import MANIFEST_NAME, MEDIA_EXTS, compute_version, list_media

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s signage.sync %(levelname)s %(message)s",
)
log = logging.getLogger("signage.sync")


def rclone_source() -> str:
    """Build the rclone source: a configured remote, or a service-account string."""
    if config.RCLONE_REMOTE:
        return config.RCLONE_REMOTE

    if not config.DRIVE_FOLDER_ID:
        raise ValueError(
            "No sync source configured. Set SIGNAGE_RCLONE_REMOTE, or "
            "SIGNAGE_DRIVE_FOLDER_ID + SIGNAGE_SA_FILE in .env."
        )
    sa = config.SA_FILE
    if not Path(sa).is_file():
        raise ValueError(f"Service-account file not found: {sa}")

    # On-the-fly rclone backend (no `rclone config` needed). Read-only scope.
    return (
        f":drive,service_account_file={sa}"
        f",root_folder_id={config.DRIVE_FOLDER_ID}"
        f",scope=drive.readonly:"
    )


def _include_pattern() -> str:
    exts = sorted(MEDIA_EXTS)
    variants = exts + [e.upper() for e in exts]
    return "*.{" + ",".join(variants) + "}"


def run_rclone(dest: Path) -> None:
    """Mirror the Drive folder into ``dest`` (media + manifest.json only)."""
    source = rclone_source()
    cmd = [
        config.RCLONE_BIN, "sync", source, str(dest),
        "--drive-skip-gdocs",
        "--include", _include_pattern(),
        "--include", MANIFEST_NAME,
        "--transfers", "4",
        "--checkers", "8",
        "--contimeout", "30s",
        "--timeout", "5m",
        "--retries", "3",
        "--low-level-retries", "10",
        "--stats-one-line",
        "--stats", "30s",
    ]
    log.info("rclone sync starting -> %s", dest)
    result = subprocess.run(cmd, capture_output=True, text=True)
    if result.stdout.strip():
        log.info("rclone: %s", result.stdout.strip().splitlines()[-1])
    if result.returncode != 0:
        tail = (result.stderr or "").strip().splitlines()[-3:]
        raise subprocess.CalledProcessError(
            result.returncode, cmd, output=result.stdout, stderr="\n".join(tail)
        )


def needs_update(cache: Path, active: Path) -> bool:
    if not active.exists() or not any(active.iterdir()):
        return True
    return compute_version(cache) != compute_version(active)


def atomic_swap(cache: Path, active: Path) -> None:
    """Replace ``active`` with a fresh copy of ``cache`` atomically."""
    media_root = active.parent
    media_root.mkdir(parents=True, exist_ok=True)

    staging = Path(tempfile.mkdtemp(prefix=".active.new.", dir=str(media_root)))
    try:
        for item in cache.iterdir():
            if item.is_file():
                shutil.copy2(item, staging / item.name)
    except Exception:
        shutil.rmtree(staging, ignore_errors=True)
        raise

    trash = None
    if active.exists():
        trash = media_root / f".active.old.{int(time.time())}"
        os.replace(active, trash)
    try:
        os.replace(staging, active)
    except Exception:
        # Roll back so we never end up without an active set.
        if trash is not None and not active.exists():
            os.replace(trash, active)
        shutil.rmtree(staging, ignore_errors=True)
        raise
    finally:
        if trash is not None:
            shutil.rmtree(trash, ignore_errors=True)


def main() -> int:
    config.MEDIA_DIR.mkdir(parents=True, exist_ok=True)
    config.CACHE_DIR.mkdir(parents=True, exist_ok=True)

    try:
        run_rclone(config.CACHE_DIR)
    except FileNotFoundError:
        log.error("rclone is not installed (apt install rclone). Keeping current content.")
        return 0
    except ValueError as exc:
        log.error("Configuration error: %s", exc)
        return 2
    except subprocess.CalledProcessError as exc:
        log.warning(
            "rclone sync failed (rc=%s); keeping last-known-good content. %s",
            exc.returncode, (exc.stderr or "").strip(),
        )
        return 0

    cache_media = list_media(config.CACHE_DIR)
    if not cache_media and not config.ALLOW_EMPTY and list_media(config.ACTIVE_DIR):
        log.warning(
            "Drive folder has no media; keeping current active set "
            "(set SIGNAGE_ALLOW_EMPTY=true to allow a blank screen)."
        )
        return 0

    if needs_update(config.CACHE_DIR, config.ACTIVE_DIR):
        atomic_swap(config.CACHE_DIR, config.ACTIVE_DIR)
        log.info(
            "Active content updated: %d media file(s), version=%s",
            len(list_media(config.ACTIVE_DIR)), compute_version(config.ACTIVE_DIR),
        )
    else:
        log.info("No content change (version=%s)", compute_version(config.ACTIVE_DIR))
    return 0


if __name__ == "__main__":
    sys.exit(main())
