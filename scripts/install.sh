#!/usr/bin/env bash
# =============================================================================
# Pi Signage - One-Command Installer
# =============================================================================
# Takes a freshly-flashed Raspberry Pi OS Bookworm (desktop) to a working,
# portrait digital signage board that auto-syncs from Google Drive.
# Idempotent: safe to re-run to update (it git-pulls + restarts).
#
# Cold start (fresh Pi):
#   curl -fsSL https://raw.githubusercontent.com/petgully/pi-signage/main/scripts/install.sh | sudo bash
#
# From an existing clone (update):
#   sudo bash scripts/install.sh
#
# Non-interactive (repeat / fleet deploys):
#   sudo SIGNAGE_NONINTERACTIVE=1 \
#        SIGNAGE_DRIVE_FOLDER_ID=xxxxxxxx \
#        SIGNAGE_SA_FILE=/boot/firmware/signage_sa.json \
#        bash scripts/install.sh
# =============================================================================

set -euo pipefail

# --- Configuration (override via env) ---
REPO_URL="${SIGNAGE_REPO_URL:-https://github.com/petgully/pi-signage.git}"
REPO_BRANCH="${SIGNAGE_REPO_BRANCH:-main}"
SIGNAGE_USER="${SIGNAGE_USER:-signage}"
SIGNAGE_HOME="/home/${SIGNAGE_USER}"
REPO_DIR="${SIGNAGE_HOME}/pi-signage"

WEB_PORT="${SIGNAGE_WEB_PORT:-8080}"
SYNC_INTERVAL="${SIGNAGE_SYNC_INTERVAL_SEC:-300}"
DEFAULT_IMG_DURATION="${SIGNAGE_DEFAULT_IMAGE_DURATION:-8}"

# Display / portrait rotation
HDMI_OUTPUT="${SIGNAGE_HDMI_OUTPUT:-HDMI-A-1}"
PANEL_MODE="${SIGNAGE_PANEL_MODE:-1920x1080}"   # the panel's native (pre-rotation) mode
ROTATE="${SIGNAGE_ROTATE:-90}"                   # 90 (left) or 270 (right)

# Google Drive inputs (prompted if not provided)
DRIVE_FOLDER_ID="${SIGNAGE_DRIVE_FOLDER_ID:-}"
SA_SRC="${SIGNAGE_SA_FILE:-}"                     # path to a service-account JSON to import
RCLONE_REMOTE="${SIGNAGE_RCLONE_REMOTE:-}"

NONINTERACTIVE="${SIGNAGE_NONINTERACTIVE:-0}"
SERVICE_SA_PATH="${REPO_DIR}/secrets/service_account.json"

# --- Colors ---
if [[ -t 1 ]]; then
    BOLD=$'\033[1m'; RED=$'\033[0;31m'; GREEN=$'\033[0;32m'
    YELLOW=$'\033[1;33m'; CYAN=$'\033[0;36m'; NC=$'\033[0m'
else
    BOLD=""; RED=""; GREEN=""; YELLOW=""; CYAN=""; NC=""
fi
log()  { echo -e "${CYAN}->${NC} $*"; }
ok()   { echo -e "  ${GREEN}ok${NC} $*"; }
warn() { echo -e "  ${YELLOW}!!${NC} $*"; }
err()  { echo -e "  ${RED}xx${NC} $*" >&2; }
header() {
    echo ""
    echo -e "${CYAN}=============================================${NC}"
    echo -e "${BOLD}  $*${NC}"
    echo -e "${CYAN}=============================================${NC}"
}
trap 'err "install failed at line $LINENO. See output above."' ERR

run_as_user() { sudo -u "$SIGNAGE_USER" -H bash -c "$1"; }

# Read a value from the terminal even under `curl | bash` (stdin is the script).
_read_tty() {
    local prompt="$1" default="$2" __var="$3" input=""
    if [[ ! -e /dev/tty ]] || [[ "$NONINTERACTIVE" == "1" ]]; then
        printf -v "$__var" '%s' "$default"; return
    fi
    read -r -p "$prompt" input </dev/tty || true
    if [[ -z "$input" ]]; then printf -v "$__var" '%s' "$default"
    else printf -v "$__var" '%s' "$input"; fi
}

# =============================================================================
preflight() {
    header "Pre-flight checks"
    if [[ "$(id -u)" -ne 0 ]]; then
        err "Must run as root. Try: sudo bash $0"; exit 1
    fi
    ok "Running as root"

    if ! id -u "$SIGNAGE_USER" >/dev/null 2>&1; then
        warn "User '$SIGNAGE_USER' not found. Creating it..."
        adduser --disabled-password --gecos "" "$SIGNAGE_USER"
        usermod -aG sudo,video,render,plugdev,users "$SIGNAGE_USER" 2>/dev/null || true
        echo "${SIGNAGE_USER}:signage" | chpasswd
        ok "Created user '$SIGNAGE_USER' (password: signage - CHANGE IT)"
    else
        ok "User '$SIGNAGE_USER' exists"
    fi

    if ! ping -c 1 -W 3 8.8.8.8 >/dev/null 2>&1; then
        err "No internet. Connect to WiFi/Ethernet first, then re-run."; exit 1
    fi
    ok "Internet reachable"
}

# =============================================================================
gather_inputs() {
    header "Configuration"

    if [[ -z "$RCLONE_REMOTE" && -z "$DRIVE_FOLDER_ID" ]]; then
        echo -e "${BOLD}Google Drive folder ID${NC} (from the folder URL .../folders/<ID>)"
        _read_tty "  > " "" DRIVE_FOLDER_ID
    fi
    if [[ -z "$RCLONE_REMOTE" && -z "$DRIVE_FOLDER_ID" ]]; then
        warn "No Drive folder ID given - sync will be inactive until you set one in ${REPO_DIR}/.env"
    fi

    if [[ -z "$SA_SRC" && -z "$RCLONE_REMOTE" ]]; then
        echo -e "${BOLD}Service-account JSON path${NC} (file to import into secrets/)"
        echo "  Tip: copy it to the SD card boot partition, e.g. /boot/firmware/signage_sa.json"
        _read_tty "  > [skip] " "" SA_SRC
    fi

    echo -e "${BOLD}Portrait rotation${NC}: 90 = rotate left, 270 = rotate right"
    _read_tty "  > [${ROTATE}] " "$ROTATE" ROTATE

    echo ""
    echo -e "${CYAN}Summary:${NC}"
    echo "  User:           ${SIGNAGE_USER}"
    echo "  Repo:           ${REPO_URL} (${REPO_BRANCH})"
    echo "  Install dir:    ${REPO_DIR}"
    echo "  Drive folder:   ${DRIVE_FOLDER_ID:-<rclone remote: ${RCLONE_REMOTE:-none}>}"
    echo "  Service acct:   ${SA_SRC:-<none / configure later>}"
    echo "  Display:        ${HDMI_OUTPUT} ${PANEL_MODE} rotate=${ROTATE} (portrait)"
    echo "  Web port:       ${WEB_PORT}"
    echo "  Sync interval:  ${SYNC_INTERVAL}s"
    if [[ "$NONINTERACTIVE" != "1" && -e /dev/tty ]]; then
        local confirm=""
        _read_tty "Proceed? (Y/n) " "y" confirm
        if [[ "${confirm,,}" =~ ^n ]]; then warn "Aborted by user."; exit 0; fi
    fi
}

# =============================================================================
install_apt_packages() {
    header "System packages"
    apt-get update -qq

    local chrome_pkg=""
    if apt-cache show chromium >/dev/null 2>&1; then chrome_pkg="chromium"
    elif apt-cache show chromium-browser >/dev/null 2>&1; then chrome_pkg="chromium-browser"
    else warn "No chromium package found - install a browser manually."; fi

    local pkgs=(git curl ca-certificates rclone unclutter
                python3 python3-venv python3-pip)
    [[ -n "$chrome_pkg" ]] && pkgs+=("$chrome_pkg")
    log "Installing: ${pkgs[*]}"
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq "${pkgs[@]}" >/dev/null
    ok "Packages installed"
}

# =============================================================================
clone_or_pull_repo() {
    header "Source code"
    local script_dir detected_repo
    script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" 2>/dev/null && pwd || echo '')"

    if [[ -n "$script_dir" && -f "${script_dir}/../server.py" ]]; then
        detected_repo="$(cd "${script_dir}/.." && pwd)"
        if [[ "$detected_repo" != "$REPO_DIR" ]]; then
            warn "Running from clone at ${detected_repo}; syncing to ${REPO_DIR}"
            mkdir -p "$(dirname "$REPO_DIR")"
            if [[ -d "${REPO_DIR}/.git" ]]; then
                run_as_user "cd '$REPO_DIR' && git pull --ff-only || true"
            else
                rm -rf "$REPO_DIR"; cp -a "$detected_repo" "$REPO_DIR"
            fi
        else
            run_as_user "cd '$REPO_DIR' && git pull --ff-only 2>/dev/null || true"
            ok "Updated existing clone"
        fi
    elif [[ -d "${REPO_DIR}/.git" ]]; then
        log "Pulling latest..."
        run_as_user "cd '$REPO_DIR' && git fetch --quiet origin && git checkout --quiet '$REPO_BRANCH' && git pull --ff-only --quiet"
        ok "Repo updated"
    else
        log "Cloning ${REPO_URL}..."
        mkdir -p "$(dirname "$REPO_DIR")"
        run_as_user "git clone --branch '$REPO_BRANCH' --quiet '$REPO_URL' '$REPO_DIR'"
        ok "Repo cloned to ${REPO_DIR}"
    fi
    chown -R "${SIGNAGE_USER}:${SIGNAGE_USER}" "$REPO_DIR"
}

# =============================================================================
setup_python_env() {
    header "Python environment"
    if [[ ! -d "${REPO_DIR}/venv" ]]; then
        run_as_user "cd '$REPO_DIR' && python3 -m venv venv"
        ok "venv created"
    else
        ok "venv exists"
    fi
    run_as_user "cd '$REPO_DIR' && source venv/bin/activate && pip install --upgrade --quiet pip && pip install --quiet -r requirements.txt"
    ok "Dependencies installed"
}

# =============================================================================
import_service_account() {
    header "Google service account"
    run_as_user "mkdir -p '${REPO_DIR}/secrets'"
    if [[ -n "$SA_SRC" && -f "$SA_SRC" ]]; then
        cp "$SA_SRC" "$SERVICE_SA_PATH"
        chown "${SIGNAGE_USER}:${SIGNAGE_USER}" "$SERVICE_SA_PATH"
        chmod 600 "$SERVICE_SA_PATH"
        ok "Imported service account -> ${SERVICE_SA_PATH} (mode 600)"
    elif [[ -f "$SERVICE_SA_PATH" ]]; then
        chmod 600 "$SERVICE_SA_PATH"
        ok "Service account already present"
    else
        warn "No service account imported. Drive sync stays idle until you add:"
        warn "  ${SERVICE_SA_PATH}  (and share the Drive folder with its email)"
    fi
}

# =============================================================================
write_env_file() {
    header ".env file"
    local env_file="${REPO_DIR}/.env"
    if [[ -f "$env_file" && "${SIGNAGE_FORCE_ENV:-0}" != "1" ]]; then
        warn ".env exists - keeping it (SIGNAGE_FORCE_ENV=1 to overwrite)"
        return
    fi
    cat > "$env_file" <<EOF
# Generated by install.sh on $(date -Iseconds)
SIGNAGE_DRIVE_FOLDER_ID=${DRIVE_FOLDER_ID}
SIGNAGE_SA_FILE=${SERVICE_SA_PATH}
SIGNAGE_RCLONE_REMOTE=${RCLONE_REMOTE}
SIGNAGE_SYNC_INTERVAL_SEC=${SYNC_INTERVAL}
SIGNAGE_DEFAULT_IMAGE_DURATION=${DEFAULT_IMG_DURATION}
SIGNAGE_SCREEN=1080x1920
SIGNAGE_WEB_HOST=127.0.0.1
SIGNAGE_WEB_PORT=${WEB_PORT}
EOF
    chown "${SIGNAGE_USER}:${SIGNAGE_USER}" "$env_file"
    chmod 600 "$env_file"
    ok "Wrote ${env_file}"
}

# =============================================================================
apply_rotation() {
    header "Portrait rotation"
    local cmdline="/boot/firmware/cmdline.txt"
    [[ -f "$cmdline" ]] || cmdline="/boot/cmdline.txt"
    if [[ ! -f "$cmdline" ]]; then
        warn "cmdline.txt not found - set rotation manually via Screen Configuration."
        return
    fi
    local token="video=${HDMI_OUTPUT}:${PANEL_MODE}@60,rotate=${ROTATE}"
    local content
    content="$(tr -d '\n' < "$cmdline")"
    # Drop any previous video= directive, then append ours. Keep a single line.
    content="$(echo "$content" | sed -E 's/[[:space:]]*video=[^[:space:]]+//g')"
    echo "$(echo "${content} ${token}" | tr -s ' ' | sed -E 's/^ //; s/ $//')" > "$cmdline"
    ok "Set ${token} in ${cmdline} (applies on reboot)"
}

# =============================================================================
install_services() {
    header "systemd services"
    local src="${REPO_DIR}/scripts"

    for unit in signage-web.service signage-sync.service signage-sync.timer; do
        cp "${src}/${unit}" "/etc/systemd/system/${unit}"
        sed -i "s|User=signage|User=${SIGNAGE_USER}|g; s|Group=signage|Group=${SIGNAGE_USER}|g; s|/home/signage/pi-signage|${REPO_DIR}|g" "/etc/systemd/system/${unit}"
    done
    # Apply the configured sync interval to the timer.
    sed -i "s|OnUnitActiveSec=300|OnUnitActiveSec=${SYNC_INTERVAL}|g" /etc/systemd/system/signage-sync.timer

    systemctl daemon-reload
    systemctl enable signage-web.service >/dev/null 2>&1
    systemctl enable signage-sync.timer >/dev/null 2>&1
    ok "Installed + enabled signage-web.service and signage-sync.timer"
}

# =============================================================================
setup_kiosk_autostart() {
    header "Kiosk autostart + display"

    # Detect chromium binary
    local chrome_bin="chromium-browser"
    command -v chromium-browser >/dev/null 2>&1 || { command -v chromium >/dev/null 2>&1 && chrome_bin="chromium"; }

    local autostart_dir="${SIGNAGE_HOME}/.config/autostart"
    run_as_user "mkdir -p '$autostart_dir'"
    cat > "${autostart_dir}/signage-kiosk.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Pi Signage Kiosk
Comment=Open the signage slideshow fullscreen
Exec=bash -c 'until curl -sf http://localhost:${WEB_PORT}/health >/dev/null; do sleep 2; done; ${chrome_bin} --kiosk --noerrdialogs --disable-infobars --disable-session-crashed-bubble --disable-features=TranslateUI --no-first-run --check-for-update-interval=604800 --autoplay-policy=no-user-gesture-required --incognito http://localhost:${WEB_PORT}'
X-GNOME-Autostart-enabled=true
EOF
    chown "${SIGNAGE_USER}:${SIGNAGE_USER}" "${autostart_dir}/signage-kiosk.desktop"
    ok "Chromium will open fullscreen on login (waits for the web server)"

    # Disable screen blanking + hide cursor (X11/LXDE session)
    local lxde_autostart="${SIGNAGE_HOME}/.config/lxsession/LXDE-pi/autostart"
    run_as_user "mkdir -p '$(dirname "$lxde_autostart")'"
    if [[ ! -f "$lxde_autostart" ]]; then
        cat > "$lxde_autostart" <<'EOF'
@lxpanel --profile LXDE-pi
@pcmanfm --desktop --profile LXDE-pi
@xset s off
@xset -dpms
@xset s noblank
@unclutter -idle 0.5 -root
EOF
    else
        for line in "@xset s off" "@xset -dpms" "@xset s noblank" "@unclutter -idle 0.5 -root"; do
            grep -qF "$line" "$lxde_autostart" || echo "$line" >> "$lxde_autostart"
        done
    fi
    chown -R "${SIGNAGE_USER}:${SIGNAGE_USER}" "${SIGNAGE_HOME}/.config/lxsession" 2>/dev/null || true
    ok "Screen blanking disabled, cursor hidden"

    # Desktop auto-login
    if [[ -f /etc/lightdm/lightdm.conf ]]; then
        if grep -q "^autologin-user=" /etc/lightdm/lightdm.conf; then
            sed -i "s|^autologin-user=.*|autologin-user=${SIGNAGE_USER}|" /etc/lightdm/lightdm.conf
        else
            sed -i "s|^#autologin-user=.*|autologin-user=${SIGNAGE_USER}|" /etc/lightdm/lightdm.conf || \
                echo "autologin-user=${SIGNAGE_USER}" >> /etc/lightdm/lightdm.conf
        fi
        ok "LightDM auto-login -> ${SIGNAGE_USER}"
    elif command -v raspi-config >/dev/null 2>&1; then
        raspi-config nonint do_boot_behaviour B4 >/dev/null 2>&1 || true
        ok "Auto-login set via raspi-config"
    else
        warn "Could not set auto-login. Run: sudo raspi-config -> System -> Boot -> Desktop Autologin"
    fi
}

# =============================================================================
initial_sync_and_start() {
    header "First sync + start services"
    log "Running an initial content sync (best-effort)..."
    run_as_user "cd '$REPO_DIR' && source venv/bin/activate && python sync.py" || \
        warn "Initial sync did not complete (check Drive folder ID + service account)."

    systemctl restart signage-web.service || warn "web service restart returned non-zero"
    systemctl start signage-sync.timer || true

    sleep 3
    if systemctl is-active --quiet signage-web.service; then
        ok "signage-web.service is active"
    else
        warn "signage-web.service not active - check: journalctl -u signage-web -n 40"
    fi
}

# =============================================================================
print_summary() {
    local ip; ip="$(hostname -I | awk '{print $1}')"
    echo ""
    echo -e "${GREEN}=============================================${NC}"
    echo -e "${BOLD}${GREEN}  Pi Signage install complete!${NC}"
    echo -e "${GREEN}=============================================${NC}"
    echo ""
    echo -e "  ${BOLD}Local URL:${NC}    http://localhost:${WEB_PORT}  (also http://${ip}:${WEB_PORT})"
    echo -e "  ${BOLD}Install dir:${NC}  ${REPO_DIR}"
    echo -e "  ${BOLD}Content:${NC}      drop photos/videos in your Google Drive folder"
    echo ""
    echo -e "${CYAN}Next:${NC}"
    echo "  1. Reboot to apply portrait rotation + auto-login:   sudo reboot"
    echo "  2. After reboot the board opens fullscreen and rotates your media."
    echo ""
    echo -e "${CYAN}Manage:${NC}"
    echo "  systemctl status signage-web         # web server"
    echo "  systemctl list-timers signage-sync*  # next sync time"
    echo "  journalctl -u signage-web -f         # live logs"
    echo "  sudo bash ${REPO_DIR}/scripts/install.sh   # update (git pull + restart)"
    echo ""
    echo "  If the rotation is upside-down/wrong way, re-run with SIGNAGE_ROTATE=270."
    echo ""
}

# =============================================================================
main() {
    header "Pi Signage - Installer"
    echo "  Time: $(date)"
    echo "  Host: $(hostname)"
    preflight
    gather_inputs
    install_apt_packages
    clone_or_pull_repo
    setup_python_env
    import_service_account
    write_env_file
    apply_rotation
    install_services
    setup_kiosk_autostart
    initial_sync_and_start
    print_summary
}

main "$@"
