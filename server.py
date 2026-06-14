#!/usr/bin/env python3
"""
Pi Signage web server.

Serves the fullscreen slideshow page plus a tiny JSON API the page polls to
discover new content. Media is served straight from ``media/active/``.

Routes:
  GET /              -> the slideshow page (Chromium opens this fullscreen)
  GET /api/manifest  -> resolved playlist + content version (no-store)
  GET /media/<file>  -> a media file from the active set
  GET /health        -> liveness + current version/count
"""
from __future__ import annotations

import logging

from flask import Flask, abort, jsonify, render_template, send_from_directory

import config
from manifest import build_manifest, compute_version, list_media

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s signage.web %(levelname)s %(message)s",
)
log = logging.getLogger("signage.web")

app = Flask(__name__)


@app.route("/")
def index():
    return render_template(
        "signage.html",
        poll_sec=config.POLL_SEC,
        transition_ms=config.TRANSITION_MS,
        fit=config.FIT,
        screen=config.SCREEN,
        video_muted=1 if config.VIDEO_MUTED else 0,
    )


@app.route("/api/manifest")
def api_manifest():
    manifest = build_manifest(config.ACTIVE_DIR, config.DEFAULT_IMAGE_DURATION)
    resp = jsonify(manifest)
    resp.headers["Cache-Control"] = "no-store, max-age=0"
    return resp


@app.route("/media/<path:filename>")
def media(filename):
    if not config.ACTIVE_DIR.exists():
        abort(404)
    return send_from_directory(config.ACTIVE_DIR, filename, max_age=3600)


@app.route("/health")
def health():
    return jsonify(
        {
            "status": "ok",
            "version": compute_version(config.ACTIVE_DIR),
            "count": len(list_media(config.ACTIVE_DIR)),
            "active_exists": config.ACTIVE_DIR.exists(),
        }
    )


def main() -> None:
    config.ACTIVE_DIR.mkdir(parents=True, exist_ok=True)
    log.info(
        "Pi Signage serving on http://%s:%s (active=%s, %d media file(s))",
        config.WEB_HOST, config.WEB_PORT, config.ACTIVE_DIR,
        len(list_media(config.ACTIVE_DIR)),
    )
    app.run(host=config.WEB_HOST, port=config.WEB_PORT, threaded=True)


if __name__ == "__main__":
    main()
