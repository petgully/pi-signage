# Pi Signage

Turn a Raspberry Pi + display into a **vertical (portrait) digital signage board**.
On power-up the Pi boots straight into a fullscreen slideshow of photos and
videos, and it **auto-syncs its content from a Google Drive folder** - drop new
files in the folder and every board updates itself within minutes.

- One-command install on a fresh Pi.
- Content managed from a Google Drive folder (no SSH, no re-flashing).
- Offline-resilient: keeps playing the last-known-good set if the network drops.
- Smooth crossfades for photos, full playback for videos, portrait layout.

---

## How it works

```
Google Drive folder ──rclone──▶ media/cache ──atomic swap──▶ media/active
                                                                  │
                       Chromium --kiosk (portrait) ◀── Flask web server (server.py)
                                                                  │
                                  slideshow page polls /api/manifest for changes
```

- `sync.py` mirrors the Drive folder locally (incremental) and atomically swaps
  in the new set. A **systemd timer** runs it on a schedule.
- `server.py` (Flask) serves the slideshow page, the playlist API, and the media.
- The page (`templates/` + `static/`) rotates the playlist and auto-refreshes
  when the content **version** changes.

---

## Quick start (on a fresh Raspberry Pi)

Raspberry Pi 4 or 5, Raspberry Pi OS **Bookworm (desktop)**.

1. Set up the Google service account once (see below) and copy its JSON key to
   the Pi (easiest: drop it on the SD card boot partition as
   `/boot/firmware/signage_sa.json`).
2. Run the installer:

```bash
curl -fsSL https://raw.githubusercontent.com/petgully/pi-signage/main/scripts/install.sh | sudo bash
```

It will ask for your **Drive folder ID**, the **service-account JSON path**, and
the rotation direction, then install everything and start the board. Reboot when
it finishes:

```bash
sudo reboot
```

To **update** later (pull latest code + restart), just re-run:

```bash
sudo bash /home/signage/pi-signage/scripts/install.sh
```

---

## Google Drive setup (service account)

A service account lets the Pi sync unattended - no browser login on the device.

1. In the [Google Cloud Console](https://console.cloud.google.com/): create (or
   pick) a project, then **APIs & Services -> Enable APIs -> Google Drive API**.
2. **APIs & Services -> Credentials -> Create credentials -> Service account.**
   Create it, then under its **Keys** tab add a **JSON** key and download it.
3. In Google Drive, create the folder for your signage content and **Share** it
   with the service account's email (looks like
   `name@project.iam.gserviceaccount.com`). Viewer access is enough.
4. Get the **folder ID** from its URL:
   `https://drive.google.com/drive/folders/<THIS_IS_THE_ID>`.

Give the JSON file and folder ID to the installer (or set them in `.env`). The
same JSON works for any number of boards.

---

## Managing content

Put your media directly in the shared Drive folder (keep them at the top level,
no subfolders):

- Images: `.jpg .jpeg .png .gif .webp .bmp`
- Videos: `.mp4 .webm .mkv .mov .m4v`

That's it - the board picks up additions/removals on the next sync.

### Optional: control order and timing with `manifest.json`

Drop a `manifest.json` in the same Drive folder to set the exact order and
per-photo duration. Without it, the playlist is every file sorted by name using
the default image duration.

```json
{
  "default_image_duration": 8,
  "items": [
    { "file": "promo1.jpg", "type": "image", "duration": 10 },
    { "file": "ad.mp4",     "type": "video" },
    { "file": "promo2.png", "type": "image" }
  ]
}
```

Only entries whose files exist are shown. Videos always play to their full
length (no `duration` needed).

---

## Portrait rotation

The installer rotates the whole display at the OS level by adding a directive to
`/boot/firmware/cmdline.txt`, e.g.:

```
video=HDMI-A-1:1920x1080@60,rotate=90
```

If the image comes out rotated the wrong way, re-run the installer with
`SIGNAGE_ROTATE=270` (or set `SIGNAGE_PANEL_MODE` / `SIGNAGE_HDMI_OUTPUT` to
match your panel), then reboot.

---

## Configuration (`.env`)

`install.sh` writes `.env` for you. See [`.env.example`](.env.example) for all
options. Common ones:

| Variable | Default | Meaning |
| --- | --- | --- |
| `SIGNAGE_DRIVE_FOLDER_ID` | - | Google Drive folder ID to sync |
| `SIGNAGE_SA_FILE` | `secrets/service_account.json` | Service-account JSON path |
| `SIGNAGE_RCLONE_REMOTE` | - | Use a pre-configured rclone remote instead |
| `SIGNAGE_SYNC_INTERVAL_SEC` | `300` | How often to pull from Drive |
| `SIGNAGE_DEFAULT_IMAGE_DURATION` | `8` | Seconds per photo |
| `SIGNAGE_FIT` | `contain` | `contain` (letterbox) or `cover` (crop) |
| `SIGNAGE_WEB_PORT` | `8080` | Local web server port |

After editing `.env`: `sudo systemctl restart signage-web`.

---

## Local development (any machine)

```bash
cd pi-signage
python3 -m venv venv && source venv/bin/activate   # Windows: venv\Scripts\activate
pip install -r requirements.txt
# drop a few images/videos into media/active/ to preview without Drive
python server.py
# open http://127.0.0.1:8080
```

`sync.py` needs `rclone` plus a Drive folder ID + service account; for a quick UI
preview just put files straight into `media/active/`.

---

## Managing the board

```bash
systemctl status signage-web           # web server
systemctl list-timers 'signage-sync*'  # when the next sync runs
sudo systemctl start signage-sync      # force a sync now
journalctl -u signage-web -f           # live web logs
journalctl -u signage-sync -f          # live sync logs
```

---

## Repository layout

```
config.py            # settings (from env / .env)
manifest.py          # playlist + content versioning
sync.py              # Google Drive -> local (rclone), atomic swap
server.py            # Flask web server
templates/           # slideshow page
static/css|js/       # styles + player
scripts/
  install.sh         # one-command installer
  signage-web.service
  signage-sync.service
  signage-sync.timer
media/               # local content cache (gitignored)
secrets/             # service-account JSON (gitignored)
```
