#!/usr/bin/env python3
"""Start a camera sync the moment the camera appears on the network.

Canon bodies with CCAPI enabled announce themselves over SSDP (UPnP multicast)
when they join a network, and re-announce periodically while they stay on. This
listens for those announcements and triggers the sync unit, which replaces
polling the network on a timer.

The camera is identified by the MAC in its UPnP USN, which the M50 II builds
from the interface address:

    uuid:00000000-0000-0000-0001-AABBCCDDEEFF  ->  AA:BB:CC:DD:EE:FF

The MAC is CAMERA_SYNC_MAC, read from the environment or the same config file
the sync script uses, so there is only ever one source of truth for which camera
to watch for.
"""
import os
import re
import socket
import struct
import subprocess
import sys
import time

SSDP_GROUP = "239.255.255.250"
SSDP_PORT = 1900
SYNC_UNIT = "canon-camera-sync-wifi.service"
CONFIG = os.environ.get("CAMERA_SYNC_CONFIG", "/etc/canon-camera-sync/config.env")
# One power-on produces a burst of announcements (8 observed on the M50 II), and
# the camera re-announces roughly every 15 minutes while it stays switched on.
# The window has to clear that re-announce, or every powered-on camera triggers
# a full card enumeration four times an hour on top of the 30-minute timer.
#
# The cost of a long window is narrow: it only delays a power-cycle that happens
# within it, since a camera that has been off for longer than this fires
# immediately. The 30-minute timer is the backstop for that case, which is why
# the default sits below it.
DEFAULT_DEBOUNCE_SECONDS = "1200"
# The address the camera last announced itself from, for camera-sync.sh to try
# when its own discovery comes up empty. The directory is the unit's
# RuntimeDirectory=; a manual run without it simply records nothing.
HINT_FILE = "/run/canon-camera-watch/camera-ip"
# How often the multicast membership is renewed. Joining once at startup is not
# enough: an interface that goes away and comes back, or a new default route,
# silently ends delivery while the socket itself looks healthy.
REJOIN_SECONDS = 600

# The rules of load-config.sh, which the shell scripts share: NAME=value lines,
# '#' comment lines, a value optionally wrapped in single or double quotes that
# keep a '#' literal, and in an unquoted value a '#' after whitespace starts a
# comment. A name given twice takes the later value. Nothing is expanded.
_LINE = re.compile(r"^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=(.*)$")
_QUOTED = re.compile(r"""^(?:'([^']*)'|"([^"]*)")\s*(?:#.*)?$""")


def log(msg):
    print(msg, flush=True)


def load_config(path):
    """Return the NAME=value pairs in the config file; ValueError if malformed.

    A missing file is only an error when CAMERA_SYNC_CONFIG named it: at the
    default path, every setting may come from the environment instead.
    """
    try:
        with open(path, encoding="utf-8") as fh:
            lines = fh.read().splitlines()
    except FileNotFoundError:
        if "CAMERA_SYNC_CONFIG" in os.environ:
            raise ValueError(f"config file {path} does not exist")
        return {}
    except OSError as exc:
        raise ValueError(f"cannot read {path}: {exc}")
    values = {}
    for n, line in enumerate(lines, 1):
        if re.match(r"^\s*(#|$)", line):
            continue
        m = _LINE.match(line)
        if not m:
            raise ValueError(f"{path} line {n} is not NAME=value")
        # The value keeps its leading whitespace until the comment is cut, so
        # that "NAME=   # note" is an empty value, as in load-config.sh.
        key, raw = m.group(1), m.group(2)
        val = raw.lstrip()
        q = _QUOTED.match(val)
        if q:
            val = q.group(1) if q.group(1) is not None else q.group(2)
        elif val[:1] in ("'", '"'):
            raise ValueError(f"{path} line {n}: unterminated quote, or text after the closing quote")
        else:
            val = re.split(r"\s#", raw, maxsplit=1)[0].strip()
        values[key] = val
    return values


def setting(name, values, default=""):
    """The environment wins over the file; an empty value means the default."""
    val = os.environ[name] if name in os.environ else values.get(name, "")
    return val or default


def lan_address():
    """Source address the default route would use.

    A host running Docker or a VPN can have many interfaces, so joining the
    multicast group on an unspecified interface is a coin flip. Connecting a UDP socket
    makes the kernel consult its own routing table and pick the interface for
    us; no packet is sent, and the address dialled only has to be off-LAN.
    """
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    try:
        s.connect(("8.8.8.8", 9))
        return s.getsockname()[0]
    except OSError:
        return "0.0.0.0"
    finally:
        s.close()


def open_listener(local_ip):
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM, socket.IPPROTO_UDP)
    s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("", SSDP_PORT))
    mreq = struct.pack("4s4s", socket.inet_aton(SSDP_GROUP), socket.inet_aton(local_ip))
    s.setsockopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP, mreq)
    # Without a timeout, recvfrom blocks for ever. That matters because it is
    # also how this process would fail: a socket wedged by an interface going
    # away never returns, the process never exits, and Restart=always therefore
    # never gets the chance to fix it. Waking every 30s costs nothing and turns
    # a silent hang into a loop that can notice.
    s.settimeout(30)
    return s


def record_address(ip):
    """Leave the camera's address where camera-sync.sh looks for it."""
    tmp = HINT_FILE + ".tmp"
    try:
        with open(tmp, "w", encoding="ascii") as fh:
            fh.write(ip + "\n")
        os.replace(tmp, HINT_FILE)
    except OSError:
        pass


def trigger():
    """Start the sync unit; True if systemd accepted the job."""
    # --no-block matters: the sync unit is Type=oneshot and a full card can take
    # an hour, so a blocking start would stop us listening for the duration.
    try:
        subprocess.run(
            ["systemctl", "start", "--no-block", SYNC_UNIT],
            check=True, capture_output=True, text=True, timeout=30,
        )
        log(f"Triggered {SYNC_UNIT}.")
        return True
    except subprocess.CalledProcessError as exc:
        log(f"ERROR: could not start {SYNC_UNIT}: {(exc.stderr or '').strip()}")
    except Exception as exc:
        log(f"ERROR: could not start {SYNC_UNIT}: {exc}")
    return False


def main():
    try:
        values = load_config(CONFIG)
    except ValueError as exc:
        log(f"ERROR: {exc}")
        return 1
    raw_mac = setting("CAMERA_SYNC_MAC", values)
    if not raw_mac:
        log(f"ERROR: CAMERA_SYNC_MAC is not set (environment or {CONFIG}) — nothing to watch for.")
        return 1
    if not re.fullmatch(r"([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}", raw_mac):
        log(f"ERROR: CAMERA_SYNC_MAC must be a MAC address such as AA:BB:CC:DD:EE:FF (got '{raw_mac}').")
        return 1
    mac = re.sub(r"[:-]", "", raw_mac).lower()
    debounce = setting("CAMERA_SYNC_WATCH_DEBOUNCE_SECONDS", values, DEFAULT_DEBOUNCE_SECONDS)
    if not debounce.isdigit():
        log(f"ERROR: CAMERA_SYNC_WATCH_DEBOUNCE_SECONDS must be a whole number of seconds (got '{debounce}').")
        return 1
    debounce_seconds = int(debounce)

    local_ip = lan_address()
    try:
        sock = open_listener(local_ip)
    except OSError as exc:
        log(f"ERROR: cannot listen on {SSDP_GROUP}:{SSDP_PORT} via {local_ip}: {exc}")
        return 1

    pretty = ":".join(mac[i:i + 2] for i in range(0, len(mac), 2)).upper()
    log(f"Watching {SSDP_GROUP}:{SSDP_PORT} on {local_ip} for {pretty}.")
    last = 0.0
    joined = time.monotonic()
    recorded = ""

    while True:
        if time.monotonic() - joined >= REJOIN_SECONDS:
            # A fresh socket and a fresh join, on whichever interface the
            # default route uses now. Opened before the old one closes, so no
            # announcement falls in between; SO_REUSEADDR lets both bind.
            new_ip = lan_address()
            try:
                new_sock = open_listener(new_ip)
            except OSError as exc:
                log(f"ERROR: cannot rejoin {SSDP_GROUP} via {new_ip}: {exc}")
                return 1
            sock.close()
            sock = new_sock
            joined = time.monotonic()
            if new_ip != local_ip:
                log(f"Now listening on {new_ip} (was {local_ip}).")
                local_ip = new_ip
        try:
            data, addr = sock.recvfrom(4096)
        except socket.timeout:
            # Nothing announced itself in the last 30s, which is the normal
            # state of affairs. Must be caught before OSError below: on modern
            # Python socket.timeout is a subclass of it.
            continue
        except OSError as exc:
            log(f"ERROR: receive failed: {exc}")
            return 1

        if data[:6].upper() != b"NOTIFY":
            continue
        text = data.decode("utf-8", "replace")
        if mac not in re.sub(r"[:-]", "", text).lower():
            continue

        if re.search(r"(?im)^NTS:\s*ssdp:byebye", text):
            log(f"Camera at {addr[0]} announced ssdp:byebye (leaving the network).")
            continue
        if not re.search(r"(?im)^NTS:\s*ssdp:alive", text):
            continue

        if addr[0] != recorded:
            record_address(addr[0])
            recorded = addr[0]
        now = time.time()
        if now - last < debounce_seconds:
            continue
        log(f"Camera {pretty} is up at {addr[0]}.")
        # Only a start systemd accepted silences the burst that follows; after
        # a failed one, the camera's next announcement tries again.
        if trigger():
            last = now

    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit(0)
