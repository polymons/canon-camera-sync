#!/bin/bash
set -euo pipefail

# ─── Canon Camera Sync — Uninstaller ───────────────────────────────────────────
# Stops and removes everything install.sh put in place: the udev rule, the USB
# and Wi-Fi units, the installed scripts and the metrics file. The photos, their
# state files and the config file are left alone.
# Must be run as root (sudo ./uninstall.sh).

if [[ $EUID -ne 0 ]]; then
    echo "ERROR: This script must be run as root. Use: sudo ./uninstall.sh"
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# The same file the installer and the installed units use.
unset CAMERA_SYNC_CONFIG
# shellcheck source=load-config.sh
source "$SCRIPT_DIR/load-config.sh"
# The install directory and metrics path come from the config; an unreadable or
# broken config still leaves the defaults to uninstall from.
load_config || echo "  [!!] continuing with default paths"
read_settings

echo "Uninstalling canon-camera-sync..."

UNITS=(canon-camera-watch.service canon-camera-sync-wifi.timer
       canon-camera-sync-wifi.service canon-camera-sync.service)
systemctl disable --now "${UNITS[@]}" >/dev/null 2>&1 || true
for unit in "${UNITS[@]}"; do
    if [[ -f "/etc/systemd/system/$unit" ]]; then
        rm "/etc/systemd/system/$unit"
        echo "  [OK] Removed $unit"
    fi
done

UDEV_RULE="/etc/udev/rules.d/99-canon-camera-sync.rules"
if [[ -f "$UDEV_RULE" ]]; then
    rm "$UDEV_RULE"
    echo "  [OK] Removed $UDEV_RULE"
else
    echo "  [--] $UDEV_RULE not found, skipping"
fi

# Only the files the installer puts there: the directory comes from a config
# file and could be shared, so it goes only once nothing else is left in it.
if [[ -d "$SCRIPT_INSTALL_DIR" ]]; then
    rm -f "$SCRIPT_INSTALL_DIR"/{camera-sync.sh,load-config.sh,canon-camera-watch.py}
    if rmdir "$SCRIPT_INSTALL_DIR" 2>/dev/null; then
        echo "  [OK] Removed $SCRIPT_INSTALL_DIR"
    else
        echo "  [OK] Removed the scripts from $SCRIPT_INSTALL_DIR; other files there were left alone"
    fi
else
    echo "  [--] $SCRIPT_INSTALL_DIR not found, skipping"
fi

rm -f "$METRICS_DIR/canon_camera_sync.prom"

udevadm control --reload-rules
systemctl daemon-reload
echo "  [OK] udev rules and systemd reloaded"

echo ""
echo "Uninstall complete."
echo "NOTE: Your photos in ${DEST_BASE:-the destination directory} were NOT removed."
if [[ -e "$CONFIG_FILE" ]]; then
    echo "      Your settings were kept; to remove them too: sudo rm $CONFIG_FILE"
fi
