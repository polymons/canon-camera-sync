#!/bin/bash
set -euo pipefail

# ─── Canon Camera Auto-Sync — Quick Setup ──────────────────────────────────────
# Downloads the project, creates the config file (or opens the existing one),
# and installs everything. Run it again later to change settings and reinstall.
#
# Usage:
#   wget -qO- https://raw.githubusercontent.com/polymons/canon-camera-sync/main/setup.sh | bash
#   or:
#   curl -fsSL https://raw.githubusercontent.com/polymons/canon-camera-sync/main/setup.sh | bash
#
# Everything runs inside main(), called on the last line. Piped into bash, the
# script is then read in full before any of it runs, and the prompts read from
# the terminal rather than from the rest of the script.

REPO="polymons/canon-camera-sync"
BRANCH="main"
CONFIG_FILE=/etc/canon-camera-sync/config.env

main() {
    echo ""
    echo "╔══════════════════════════════════════════════╗"
    echo "║    Canon Camera Auto-Sync — Quick Setup      ║"
    echo "╚══════════════════════════════════════════════╝"
    echo ""

    # ─── Preflight checks ──────────────────────────────────────────────────────

    if [[ $EUID -eq 0 ]]; then
        echo "ERROR: Do not run this script as root."
        echo "It will ask for sudo when needed."
        exit 1
    fi

    for cmd in wget gphoto2; do
        if ! command -v "$cmd" &>/dev/null; then
            echo "ERROR: '$cmd' is not installed."
            echo ""
            echo "Install it first:"
            echo "  Debian/Ubuntu: sudo apt install $cmd"
            echo "  Fedora:        sudo dnf install $cmd"
            echo "  Arch:          sudo pacman -S $cmd"
            exit 1
        fi
    done

    local editor_cmd="${EDITOR:-${VISUAL:-}}"
    if [[ -z "$editor_cmd" ]]; then
        for e in nano vim vi; do
            if command -v "$e" &>/dev/null; then
                editor_cmd="$e"
                break
            fi
        done
    fi
    if [[ -z "$editor_cmd" ]]; then
        echo "ERROR: No text editor found. Set the EDITOR environment variable."
        exit 1
    fi

    # ─── Download project ──────────────────────────────────────────────────────
    # A private directory from mktemp: a fixed path in /tmp could be created
    # first by another local user, who could then swap the install.sh that sudo
    # runs below.

    echo "[1/4] Downloading project files..."
    INSTALL_TMP="$(mktemp -d)"
    trap 'rm -rf "$INSTALL_TMP"' EXIT
    wget -qO "$INSTALL_TMP/archive.tar.gz" "https://github.com/$REPO/archive/refs/heads/$BRANCH.tar.gz"
    tar -xzf "$INSTALL_TMP/archive.tar.gz" -C "$INSTALL_TMP" --strip-components=1
    rm "$INSTALL_TMP/archive.tar.gz"
    echo "  [OK] Downloaded"

    # ─── Help user find their camera USB IDs ───────────────────────────────────

    echo ""
    echo "[2/4] Detecting camera..."
    echo ""
    echo "  If your camera is plugged in, here are the USB devices found:"
    echo "  ─────────────────────────────────────────────────────────────"
    lsusb | grep -iE "canon|nikon|sony|fuji|olympus|panasonic|camera" \
        || echo "  (no camera-like devices detected — plug in your camera to find the IDs)"
    echo "  ─────────────────────────────────────────────────────────────"
    echo ""
    echo "  The product ID is the part after the colon."
    echo "  Example: ID 04a9:32f9 → CAMERA_SYNC_USB_PRODUCT_ID=32f9"
    echo ""

    # ─── Create or open the config file ────────────────────────────────────────

    echo "[3/4] Configuration ($CONFIG_FILE)..."
    if sudo test -e "$CONFIG_FILE"; then
        echo "  Existing settings found; they open for review."
    else
        sudo install -D -m 600 "$INSTALL_TMP/config.env.example" "$CONFIG_FILE"
        echo "  [OK] Created from config.env.example"
    fi
    echo ""
    echo "  Your editor ($editor_cmd) will now open it. Fill in the three settings"
    echo "  under 'Required' (and CAMERA_SYNC_MAC for Wi-Fi), then save and exit."
    echo ""
    read -rp "  Press Enter to open the editor..." < /dev/tty
    SUDO_EDITOR="$editor_cmd" sudoedit "$CONFIG_FILE" < /dev/tty

    if sudo grep -qE '^CAMERA_SYNC_DEST_DIR=/path/to/your/photo/destination' "$CONFIG_FILE"; then
        echo ""
        echo "ERROR: CAMERA_SYNC_DEST_DIR still has the placeholder path."
        echo "Edit it with:  sudoedit $CONFIG_FILE"
        echo "Then run this setup again."
        exit 1
    fi

    # ─── Run installer ─────────────────────────────────────────────────────────

    echo ""
    echo "[4/4] Installing (requires sudo)..."
    echo ""
    sudo bash "$INSTALL_TMP/install.sh"

    echo ""
    echo "Setup complete! Settings live in $CONFIG_FILE."
    echo "To change them later, run this setup again."
    echo ""
    echo "Test by plugging in your camera, then check logs:"
    echo "  journalctl -u canon-camera-sync.service -f"
}

main "$@"
