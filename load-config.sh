# Configuration loader, sourced by camera-sync.sh, install.sh and uninstall.sh.
#
# Every setting is an environment variable named CAMERA_SYNC_*. A variable that
# is already set in the environment wins; anything unset is read from the config
# file, /etc/canon-camera-sync/config.env. CAMERA_SYNC_CONFIG names a different
# file for a manual run; the installed units always use the default.
#
# The file holds NAME=value lines and is parsed, never sourced, so nothing in it
# is expanded or executed. A value may be wrapped in single or double quotes,
# which keep a '#' or surrounding spaces literal; in an unquoted value a '#'
# preceded by whitespace starts a comment. A name given twice takes the later
# value. canon-camera-watch.py implements the same rules for the settings it
# reads.

CONFIG_FILE_DEFAULT=/etc/canon-camera-sync/config.env
CONFIG_FILE="${CAMERA_SYNC_CONFIG:-$CONFIG_FILE_DEFAULT}"

# Every name the file may set. An unknown name is reported rather than silently
# ignored, so a typo does not leave a setting at its default unnoticed. Per-run
# switches (DRY_RUN, CAMERA_SYNC_RESCAN, CAMERA_SYNC_REFRESH*, CAMERA_SYNC_POLL)
# are deliberately absent: they only ever come from the environment of one run.
CONFIG_KEYS=" CAMERA_SYNC_DEST_DIR CAMERA_SYNC_OWNER_USER CAMERA_SYNC_OWNER_GROUP
 CAMERA_SYNC_USB_VENDOR_ID CAMERA_SYNC_USB_PRODUCT_ID CAMERA_SYNC_DETECT_NAME
 CAMERA_SYNC_USB_DELAY_SECONDS CAMERA_SYNC_TRANSPORT CAMERA_SYNC_MAC
 CAMERA_SYNC_CCAPI_PORT CAMERA_SYNC_CCAPI_USER CAMERA_SYNC_CCAPI_PASSWORD
 CAMERA_SYNC_INSTALL_DIR CAMERA_SYNC_METRICS_DIR CAMERA_SYNC_WATCH_DEBOUNCE_SECONDS
 CAMERA_SYNC_GEO CAMERA_SYNC_GEO_BUDGET_FILES_USB CAMERA_SYNC_GEO_BUDGET_FILES_CCAPI
 CAMERA_SYNC_GEO_BUDGET_FILES_CCAPI_FULL CAMERA_SYNC_GEO_BUDGET_SECONDS_USB
 CAMERA_SYNC_GEO_BUDGET_SECONDS_CCAPI CAMERA_SYNC_GEO_PROBE_FILES CAMERA_SYNC_GEO_GIVEUP
 CAMERA_SYNC_GEO_REARM_PROBE_FILES CAMERA_SYNC_GEO_REARM_KB_THRESHOLD
 CAMERA_SYNC_GEO_MIN_INTERVAL_SECONDS CAMERA_SYNC_GEO_RANGE_RECHECK_DAYS
 CAMERA_SYNC_GEO_SHOW_INFO_BATCH "
CONFIG_KEYS="${CONFIG_KEYS//$'\n'/ }"

# Read CONFIG_FILE into shell variables, skipping any name the environment
# already sets. CONFIG_FILE_KEYS lists the names taken from the file. Returns 1,
# with the reason on stderr, if the file cannot be used.
CONFIG_FILE_KEYS=" "
load_config() {
    local line key raw val n=0 k
    local re_line='^[[:space:]]*(export[[:space:]]+)?([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*=(.*)$'
    local re_single="^'([^']*)'[[:space:]]*(#.*)?$"
    local re_double='^"([^"]*)"[[:space:]]*(#.*)?$'
    # Taken before the first line is read, so a name the file sets twice is not
    # mistaken for one the environment set.
    local -A from_env=()
    for k in $CONFIG_KEYS; do
        [[ -n "${!k+set}" ]] && from_env[$k]=1
    done

    if [[ ! -e "$CONFIG_FILE" ]]; then
        # Only the default location is optional: with no file at all, every
        # setting is expected in the environment and read_settings/check_settings
        # report whatever is missing. A path given explicitly must exist.
        if [[ -n "${CAMERA_SYNC_CONFIG:-}" ]]; then
            echo "ERROR: config file $CONFIG_FILE does not exist." >&2
            return 1
        fi
        return 0
    fi
    if [[ ! -r "$CONFIG_FILE" ]]; then
        echo "ERROR: cannot read $CONFIG_FILE; it is readable by root only, so run with sudo." >&2
        return 1
    fi

    while IFS= read -r line || [[ -n "$line" ]]; do
        n=$(( n + 1 ))
        line="${line%$'\r'}"
        [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
        if ! [[ "$line" =~ $re_line ]]; then
            echo "ERROR: $CONFIG_FILE line $n is not NAME=value." >&2
            return 1
        fi
        key="${BASH_REMATCH[2]}"
        # Everything after '=', leading whitespace included: it is what makes a
        # '#' straight after "NAME= " a comment rather than the value.
        raw="${BASH_REMATCH[3]}"
        val="${raw#"${raw%%[![:space:]]*}"}"
        if [[ "$val" =~ $re_single || "$val" =~ $re_double ]]; then
            val="${BASH_REMATCH[1]}"
        elif [[ "$val" == [\"\']* ]]; then
            echo "ERROR: $CONFIG_FILE line $n: unterminated quote, or text after the closing quote." >&2
            return 1
        else
            val="${raw%%[[:space:]]#*}"
            val="${val#"${val%%[![:space:]]*}"}"
            val="${val%"${val##*[![:space:]]}"}"
        fi
        if [[ "$CONFIG_KEYS" != *" $key "* ]]; then
            echo "WARNING: $CONFIG_FILE line $n: unknown setting $key, ignored." >&2
            continue
        fi
        [[ -n "${from_env[$key]:-}" ]] && continue
        printf -v "$key" '%s' "$val"
        [[ "$CONFIG_FILE_KEYS" == *" $key "* ]] || CONFIG_FILE_KEYS+="$key "
    done < "$CONFIG_FILE"
}

# Map the CAMERA_SYNC_* settings onto the names the scripts use, with defaults.
# An empty value counts as unset, so "NAME=" in the file means "use the default".
read_settings() {
    DEST_BASE="${CAMERA_SYNC_DEST_DIR:-}"
    OWNER_USER="${CAMERA_SYNC_OWNER_USER:-}"
    OWNER_GROUP="${CAMERA_SYNC_OWNER_GROUP:-}"
    if [[ -z "$OWNER_GROUP" && -n "$OWNER_USER" ]]; then
        OWNER_GROUP="$(id -gn "$OWNER_USER" 2>/dev/null || true)"
    fi
    VENDOR_ID="${CAMERA_SYNC_USB_VENDOR_ID:-04a9}"
    PRODUCT_ID="${CAMERA_SYNC_USB_PRODUCT_ID:-}"
    CAMERA_DETECT_NAME="${CAMERA_SYNC_DETECT_NAME:-canon}"
    PRE_DELAY="${CAMERA_SYNC_USB_DELAY_SECONDS:-5}"
    SCRIPT_INSTALL_DIR="${CAMERA_SYNC_INSTALL_DIR:-/opt/canon-camera-sync}"
    METRICS_DIR="${CAMERA_SYNC_METRICS_DIR:-/var/lib/node_exporter/textfile_collector}"
    # auto prefers USB whenever the camera is plugged in (faster, no camera-side
    # setup) and falls back to Wi-Fi; usb or ccapi pins one transport.
    TRANSPORT="${CAMERA_SYNC_TRANSPORT:-auto}"
    TRANSPORT="${TRANSPORT,,}"
    # The camera is found by its Wi-Fi MAC; empty turns the Wi-Fi path off.
    CAMERA_MAC="${CAMERA_SYNC_MAC:-}"
    CCAPI_PORT="${CAMERA_SYNC_CCAPI_PORT:-8080}"
    # Only needed if an account is registered under the camera's Camera Control
    # API > Account settings; with none, CCAPI is open on the LAN.
    CCAPI_USER="${CAMERA_SYNC_CCAPI_USER:-}"
    CCAPI_PASSWORD="${CAMERA_SYNC_CCAPI_PASSWORD:-}"
}

# Validate what both the sync and the installer depend on, and normalise
# CAMERA_MAC to lower-case colons. Returns 1, with every problem on stderr.
check_settings() {
    local bad=0
    if [[ -z "$DEST_BASE" ]]; then
        echo "ERROR: CAMERA_SYNC_DEST_DIR is not set." >&2; bad=1
    elif [[ "$DEST_BASE" == /path/to/your/photo/destination ]]; then
        echo "ERROR: CAMERA_SYNC_DEST_DIR still has the example value." >&2; bad=1
    elif [[ "$DEST_BASE" != /* ]]; then
        echo "ERROR: CAMERA_SYNC_DEST_DIR must be an absolute path (got '$DEST_BASE')." >&2; bad=1
    fi
    if [[ -z "$OWNER_USER" ]]; then
        echo "ERROR: CAMERA_SYNC_OWNER_USER is not set." >&2; bad=1
    elif [[ "$OWNER_USER" == your_username ]]; then
        echo "ERROR: CAMERA_SYNC_OWNER_USER still has the example value." >&2; bad=1
    elif ! id -u "$OWNER_USER" &>/dev/null; then
        echo "ERROR: CAMERA_SYNC_OWNER_USER '$OWNER_USER' does not exist on this system." >&2; bad=1
    elif ! getent group "$OWNER_GROUP" &>/dev/null; then
        echo "ERROR: CAMERA_SYNC_OWNER_GROUP '$OWNER_GROUP' does not exist on this system." >&2; bad=1
    fi
    case "$TRANSPORT" in
        auto|usb) ;;
        ccapi)
            if [[ -z "$CAMERA_MAC" ]]; then
                echo "ERROR: CAMERA_SYNC_TRANSPORT is ccapi but CAMERA_SYNC_MAC is not set." >&2; bad=1
            fi ;;
        *)  echo "ERROR: CAMERA_SYNC_TRANSPORT must be auto, usb or ccapi (got '$TRANSPORT')." >&2; bad=1 ;;
    esac
    # The camera displays its port as 08080, so a leading zero is expected and
    # must not be read as octal.
    if ! [[ "$CCAPI_PORT" =~ ^[0-9]{1,5}$ ]] || (( 10#$CCAPI_PORT < 1 || 10#$CCAPI_PORT > 65535 )); then
        echo "ERROR: CAMERA_SYNC_CCAPI_PORT must be a TCP port number (got '$CCAPI_PORT')." >&2; bad=1
    else
        CCAPI_PORT=$(( 10#$CCAPI_PORT ))
    fi
    if [[ -n "$CAMERA_MAC" ]]; then
        if [[ "$CAMERA_MAC" =~ ^([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}$ ]]; then
            CAMERA_MAC="${CAMERA_MAC//-/:}"
            CAMERA_MAC="${CAMERA_MAC,,}"
        else
            echo "ERROR: CAMERA_SYNC_MAC must be a MAC address such as AA:BB:CC:DD:EE:FF (got '$CAMERA_MAC')." >&2; bad=1
        fi
    fi
    if [[ "$METRICS_DIR" != /* ]]; then
        echo "ERROR: CAMERA_SYNC_METRICS_DIR must be an absolute path (got '$METRICS_DIR')." >&2; bad=1
    fi
    return "$bad"
}
