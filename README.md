# Canon Camera Auto-Sync

Automatically downloads photos, RAW files, and videos from a Canon camera — over
**USB** when it is plugged in, or over **Wi-Fi** when it is not. Files are
organized into `YYYY/MM/` folders by capture date. Only new files are downloaded
on each sync — no duplicates, no re-downloads.

Originally built for the Canon EOS M50 Mark II. The USB path works with **any
camera supported by [gphoto2](http://gphoto2.org/proj/libgphoto2/support.php)** —
just set its USB IDs in the [configuration](#configuration). The Wi-Fi path uses Canon's CCAPI and so
works with [any Canon body that supports it](#wi-fi-transfer-ccapi).

## How It Works

1. **Camera plugged in via USB** → udev detects the configured USB device
2. **udev rule** sets USB permissions and tells systemd to start the sync service
3. **systemd service** waits a few seconds for the camera to initialize, then runs the sync script as root (required for USB driver detachment)
4. **Sync script** kills `gvfs-gphoto2-volume-monitor` (GNOME grabs exclusive USB access otherwise), then uses `gphoto2` to download only new files
5. File ownership is set to your configured user after download
6. A state file (`.last_sync_count`) tracks what was synced — only new files are fetched
7. If the SD card was formatted or swapped (file count decreased), a full sync runs automatically

**Over Wi-Fi** the same script instead talks to Canon's CCAPI over HTTP, finding
the camera on the network by its MAC address. Transport selection is automatic:
USB wins whenever the camera is plugged in, Wi-Fi is used when it is not. See
[Wi-Fi transfer (CCAPI)](#wi-fi-transfer-ccapi).

**After a sync**, when its ledger says there is something worth checking, a
geotag review looks for GPS coordinates the card has gained since for photos
already in the archive, and swaps in the better copy. See
[Geotag review](#geotag-review--automatic-event-driven-backfill).

### Output Folder Structure

```
/your/photo/destination/
├── 2024/
│   ├── 02/
│   │   ├── IMG_4778.CR3
│   │   ├── IMG_4778.JPG
│   │   └── ...
│   └── 08/
├── 2025/
│   └── 10/
└── 2026/
    └── 03/
```

---

## Prerequisites

- **Linux** with systemd (Debian/Ubuntu, Fedora, Arch, etc.)
- **gphoto2** — communicates with the camera over USB
- USB connection to camera (the camera must be in **PTP mode**, not mass storage)

For the optional Wi-Fi transport, additionally:

- **curl** and **python3** — both are present on most systems already
- A Canon body that supports **CCAPI**, activated once over USB
  (see [Wi-Fi transfer (CCAPI)](#wi-fi-transfer-ccapi))

---

## Installation

### Quick Install (recommended)

One command to download, configure, and install everything:

```bash
wget -qO- https://raw.githubusercontent.com/polymons/canon-camera-sync/main/setup.sh | bash
```


This will:
1. Download the project
2. Detect any connected cameras and show their USB IDs
3. Create `/etc/canon-camera-sync/config.env` and open it in your editor — fill
   in your values and save (an existing file is opened for review instead)
4. Install the udev rule, systemd service, and sync script (asks for sudo)

Run the same command again later to change settings and reinstall.

> **Prerequisites:** `wget` and `gphoto2` must be installed first (see below).

---

### Manual Install

If you prefer to install step by step:

#### 1. Install dependencies

```bash
# Debian/Ubuntu
sudo apt install gphoto2

# Fedora
sudo dnf install gphoto2

# Arch
sudo pacman -S gphoto2
```

#### 2. Find your camera's USB IDs

Plug in your camera and run:

```bash
lsusb | grep -i canon
```

Example output:

```
Bus 001 Device 015: ID 04a9:32f9 Canon, Inc. Canon Digital Camera
```

- **`04a9`** = Vendor ID (Canon — same for all Canon cameras)
- **`32f9`** = Product ID (specific to Canon EOS M50 Mark II — **yours will differ** if you have another model)

**Common Canon product IDs:**

| Product ID | Camera Model |
|------------|--------------|
| `32f9` | Canon EOS M50 Mark II |
| `32d2` | Canon EOS R |
| `32da` | Canon EOS RP |
| `32e2` | Canon EOS R5 |
| `32e4` | Canon EOS R6 |

For non-Canon cameras, also change the vendor ID (e.g., Nikon = `04b0`, Sony = `054c`).

#### 3. Create the config file

```bash
sudo ./install.sh
```

On the first run there is no config yet, so the installer creates
`/etc/canon-camera-sync/config.env` from [`config.env.example`](config.env.example)
and stops. Fill in the three required settings (see
[Configuration](#configuration)):

```bash
sudoedit /etc/canon-camera-sync/config.env
```

#### 4. Install

```bash
sudo ./install.sh
```

This will:
- Copy the sync script to `CAMERA_SYNC_INSTALL_DIR` (`/opt/canon-camera-sync`)
- Generate and install the udev rule to `/etc/udev/rules.d/`
- Generate and install the USB sync service to `/etc/systemd/system/`
- If `CAMERA_SYNC_MAC` is set, also install the Wi-Fi watcher, the Wi-Fi sync
  service and its backstop timer, and enable the watcher and the timer; if it
  is not, remove them should an earlier install have put them in place
- Create the destination directory, its `.geo/` state directory, and the
  [metrics](#monitoring-optional) directory
- Reload udev rules and systemd

#### 5. Test

```bash
# Manual test (camera must be connected via USB)
sudo /opt/canon-camera-sync/camera-sync.sh

# Or watch logs in real-time, then plug in the camera
journalctl -u canon-camera-sync.service -f
```

---

## Configuration

Every setting is an environment variable named `CAMERA_SYNC_*`, and they all
live in one file: `/etc/canon-camera-sync/config.env`. The sync script, the
Wi-Fi watcher, the installer and the uninstaller all read it from there.
[`config.env.example`](config.env.example) documents every setting; three are
required:

```bash
CAMERA_SYNC_DEST_DIR=/home/youruser/Pictures/Canon
CAMERA_SYNC_OWNER_USER=youruser
CAMERA_SYNC_USB_PRODUCT_ID=32f9
```

| Setting | Default | Description |
|---|---|---|
| `CAMERA_SYNC_DEST_DIR` | — | Where to save photos. Absolute path, no spaces |
| `CAMERA_SYNC_OWNER_USER` | — | Linux user that owns the downloaded files |
| `CAMERA_SYNC_OWNER_GROUP` | the owner's primary group | Group for the downloaded files |
| `CAMERA_SYNC_USB_PRODUCT_ID` | — | USB product ID from `lsusb` (camera-model-specific) |
| `CAMERA_SYNC_USB_VENDOR_ID` | `04a9` (Canon) | USB vendor ID from `lsusb` |
| `CAMERA_SYNC_DETECT_NAME` | `canon` | Brand name `gphoto2 --auto-detect` must report |
| `CAMERA_SYNC_USB_DELAY_SECONDS` | `5` | Seconds to wait after USB connect before syncing |
| `CAMERA_SYNC_INSTALL_DIR` | `/opt/canon-camera-sync` | Where the scripts are installed |
| `CAMERA_SYNC_METRICS_DIR` | `/var/lib/node_exporter/textfile_collector` | See [Monitoring](#monitoring-optional) |

The Wi-Fi settings (`CAMERA_SYNC_MAC`, `CAMERA_SYNC_TRANSPORT`,
`CAMERA_SYNC_CCAPI_*`) and the geotag review's (`CAMERA_SYNC_GEO*`) are
optional; see [Wi-Fi transfer](#wi-fi-transfer-ccapi) and
[Geotag review](#geotag-review--automatic-event-driven-backfill).

**Format.** One `NAME=value` per line; lines starting with `#` are comments, an
empty value means the default, and a name given twice takes the later value.
The file is read as data, never run as a shell script, so nothing in it is
expanded. Wrap a value in single quotes if it contains spaces or a `#`. The
installer keeps the file owned and readable by root only, since it can hold the
CCAPI password.

**The environment wins.** A setting already present in the environment
overrides the file, so any of them can be changed for a single run:

```bash
sudo env CAMERA_SYNC_TRANSPORT=usb /opt/canon-camera-sync/camera-sync.sh
```

For a manual run, `CAMERA_SYNC_CONFIG` can name a different file to read
instead, which is handy for trying settings out; the installer and the systemd
units always use `/etc/canon-camera-sync/config.env`.

### Changing settings later

Edit the file, and the next sync picks up the change:

```bash
sudoedit /etc/canon-camera-sync/config.env
```

Settings marked `[install]` in the file are written into the udev rule and the
systemd units, so they take effect only when the installer runs again: the
destination, the USB IDs and delay, the camera MAC, and the install and metrics
directories. Either run the Quick Install command again, which opens the
existing file for review rather than replacing it, or run the installer from a
checkout:

```bash
git clone https://github.com/polymons/canon-camera-sync.git
cd canon-camera-sync
sudo ./install.sh
```

The Wi-Fi watcher reads its settings once, at startup. The installer restarts
it; after changing only `CAMERA_SYNC_WATCH_DEBOUNCE_SECONDS`, restart it by
hand: `sudo systemctl restart canon-camera-watch.service`.

---

## Usage

### Automatic sync (plug-and-play)

Once installed, simply **plug in your camera via USB**. The sync starts automatically within a few seconds. No manual steps needed.

### Manual sync

```bash
sudo /opt/canon-camera-sync/camera-sync.sh
```

Paths here assume the default `CAMERA_SYNC_INSTALL_DIR`.

### Force a re-scan of the card

A run normally starts by asking whether the *card* has changed since last time,
and stops there if it has not. That is the wrong question after the archive
loses files: delete a month locally and the card still reports the same count
and the same last filename, so the run exits believing there is nothing to do
and those photos are never fetched again.

Making that safe automatically would mean walking the whole archive on every
poll — the exact cost that check exists to avoid, on a drive that may be spun
down. So it is an explicit request instead:

```bash
sudo env CAMERA_SYNC_RESCAN=1 /opt/canon-camera-sync/camera-sync.sh
```

Run it after deleting or restoring anything by hand. It compares the card
against what is actually on disk and fetches back whatever is missing. Nothing
else does: a run that goes on past that first check only for the
[geotag review](#geotag-review--automatic-event-driven-backfill) downloads
nothing new, so a photo deleted from the archive on purpose stays deleted.

It does **not** re-download files that are still there: the second check matches
on filename, so a rescan with nothing missing prints `All N files already exist
locally` and transfers nothing. To re-fetch files that *are* present, see
Refresh mode below.

Deleting the state file has the same effect and is still worth knowing about, as
it also resets what the next run considers "already synced":

```bash
# In your CAMERA_SYNC_DEST_DIR
rm /your/photo/destination/.last_sync_count
```

### Refresh mode — re-fetch files to pick up coordinates

The EOS M50 Mark II, like many Canon bodies, has no GPS receiver. It records
coordinates only while a paired phone feeds them over Bluetooth, so shots taken
with that link down get a GPS block
containing no latitude or longitude, and no amount of normal syncing will ever
improve them — they are already in the archive, so the filename check skips them.

Refresh mode re-fetches such files and replaces a local copy **only** when the
card copy genuinely has coordinates it lacks:

```bash
# 1. Go/no-go. Fetches ONE file, reports what each copy has, changes nothing.
sudo env CAMERA_SYNC_REFRESH=probe CAMERA_SYNC_REFRESH_SCOPE=2026/09 \
     /opt/canon-camera-sync/camera-sync.sh

# 2. Only if the probe shows the card is better:
sudo env CAMERA_SYNC_REFRESH=run CAMERA_SYNC_REFRESH_SCOPE=2026/09 \
     /opt/canon-camera-sync/camera-sync.sh
```

`CAMERA_SYNC_REFRESH_SCOPE` is a path prefix relative to `CAMERA_SYNC_DEST_DIR`, so
`2026/09` is a month and `2026/09/IMG_7037` is one shot and its raw. It is
required for `run` — unscoped, every file in the archive without coordinates
would be a candidate.

| Variable | Default | Meaning |
|---|---|---|
| `CAMERA_SYNC_REFRESH` | unset | `probe` (one file, report only) or `run` |
| `CAMERA_SYNC_REFRESH_SCOPE` | — | path prefix; required for `run` |
| `CAMERA_SYNC_REFRESH_GIVEUP` | `10` | stop after this many card copies in a row turn out to have no coordinates either and nothing has been promoted. `0` disables |

What it will and will not do:

- **Replaces only on a gain.** The card copy must have latitude and longitude
  and the local copy must have none. A copy that is no better is deleted from
  quarantine and the local file is not touched.
- **Replaces only the same photo.** Camera file numbers repeat after a counter
  reset or at 9999, so the name proves nothing: the card copy must carry the
  same EXIF capture time as the archived one, or it is left alone.
- **Never deletes your files.** Every replaced original is hard-linked into
  `.refresh/backup/<timestamp>/` before the new file is moved into place, so the
  live path never stops existing even if the run is killed mid-file.
- **Refuses a shrinking file.** Gaining a GPS block can only make a file bigger.
- **Ignores dot-directories**, so a shot culled into `.deleted/` is never
  resurrected, and previous backups are never re-processed.
- **Skips videos** and anything that is not a JPG or CR3.
- **Fetches nothing new.** Files on the card that are not in the archive are
  reported and left for a normal sync.
- **Writes neither the state file nor the metrics**, for the same reason
  `DRY_RUN` does not: it collects no new photos, and stamping "up to date" for a
  listing it never worked through would make the next run skip real files.
- **Resumes for free.** A replaced file now has coordinates, so it is no longer
  a candidate; re-run the same command to continue.

Downloads land in `.refresh/incoming/` and are cleared at the start of each run.
Both directories sit inside the destination on purpose: dot-prefixed so photo
managers that skip hidden directories never index them, and inside the tree
because the systemd unit's `ReadWritePaths=` grants write access to nothing else.

Promoted files get their mtime bumped. Photo managers that watch a folder
commonly decide whether to re-read a file's metadata by comparing its
modification time, so a file arriving with the camera's original timestamp could
keep its stale, coordinate-less metadata indefinitely. After a refresh, an
ordinary library rescan is enough.

### Geotag review — automatic, event-driven backfill

Refresh mode above is the manual, scoped version of this. The **geotag review**
is the automatic one, and it is what makes late-arriving coordinates a solved
problem rather than something to remember to go and fix.

The camera gets location from the phone over Bluetooth. That link is often down
when the shutter fires, and the coordinates can be merged onto the card
afterwards — sometimes long after the archive already holds a copy of the file.
Nothing in a normal sync notices, because the "is this file missing?" test is
basename-only: a file that is already here is never looked at again, whatever
happened to the card copy since.

The review runs at the end of an ordinary sync, so **every event that already
starts one also asks this question** — the udev rule when a cable goes in,
`canon-camera-watch.service` when the camera announces itself over Wi-Fi, and
the 30-minute timer as a backstop. Nothing new needs to be scheduled.

#### What makes it affordable

A ledger at `.geo/ledger.tsv` in the destination records what each file looked like, both
locally and on the card, the last time it was examined. A file whose local copy
is unchanged and whose card-side size and timestamp are unchanged cannot have
gained anything, and is skipped for nothing. In the steady state an event costs
a listing comparison and no traffic at all.

Four tiers, cheapest first, and nothing is ever ruled out on a weak signal:

| Tier | Cost | What it does |
|---|---|---|
| the listing | free | which archived files are still on the card |
| whole-KB sizes | free, **USB only** | a *changed* KB figure is definite evidence; an unchanged one proves nothing (see below) |
| exact size and mtime | ~200 B per file | `?kind=info` over Wi-Fi, one batched `--show-info` over USB. The real change detector |
| the GPS answer | 256 KiB, or a whole file | only for files the tier above could not settle |

The 256 KiB figure is exact, not a heuristic: `has_gps` reads exactly that many
bytes and cannot see past them, so an `HTTP Range` request the same length gives
the same verdict as the complete file. Where the camera serves Range, settling a
backlog of thousands of photos costs hundreds of megabytes instead of tens of
gigabytes. Where it does not, the review says so in the log and drops to a much
smaller per-event budget.

> **The USB whole-KB signal is statistical, not per-file.** A GPS merge adds
> only ~100–200 bytes, which crosses a whole-KB boundary about one time in six.
> So it is only ever used to move a file *into* the queue, never to rule one
> out — and across a card it is a reliable hint that something rewrote the files.

#### It does not assume the camera can help

Whether a given body writes coordinates onto a card file after capture is an
empirical question, and on the M50 Mark II archive this was developed against,
93% of stills had a GPS block with no latitude or longitude in it. A single miss therefore proves nothing — it is the
base rate. So the ledger tracks a **premise**:

- `unknown` — spend at most `CAMERA_SYNC_GEO_PROBE_FILES` (5) checks per event, no more;
- `proven` — something has actually been found; the full budget unlocks;
- `disproven` — `CAMERA_SYNC_GEO_GIVEUP` (25) checks have found nothing at all. Stop. Events
  after this cost only a metadata probe, which is nearly free.

A written-off premise is not a dead end. It reopens the moment there is evidence:
a card file whose size or timestamp has changed, several whole-KB sizes moving at
once over USB, or `CAMERA_SYNC_GEO=rearm` by hand. So the worst case for a camera
that never re-tags anything is a handful of wasted checks, once — and if that
ever changes, the next event notices.

#### What it will and will not do

- **Promotion goes through the same `refresh_commit`** as manual refresh mode,
  with the same guarantees: replaces only on a genuine coordinate gain, refuses
  a card copy smaller than the local file or with a different capture time, and
  hard-links the original into `.refresh/backup/<timestamp>/` before anything
  overwrites it. A different photo under the same name is recognised from the
  256 KiB sniff, before it can count as evidence either way.
- **A 256 KiB sniff is never installed.** It answers the question; the file that
  replaces a photo is always fetched in full.
- **It cannot fail a sync.** It runs after the state file is written and after
  the run is already recorded as a success, and every error path inside it is
  non-fatal. A run that aborted collecting new photos never reaches it at all.
- **Files the camera no longer holds are reported, not attempted.** They are
  counted, and listed one path per line in `.geo/unreachable.txt` at
  the end of each completed pass. Only a recorded GPS track can fix those, and
  that file is the input list for doing it.
- **Budgets bound every event** and the ledger is the resume point, so a large
  backlog drains over several camera-online events instead of one long run.

#### Configuration

Every setting is optional; the defaults below apply while it is unset. Like any
other setting, each can go in the config file or be set for a single run.

```bash
CAMERA_SYNC_GEO=auto                           # auto | off | force
CAMERA_SYNC_GEO_BUDGET_FILES_USB=150           # a cable connect is deliberate, so it gets more
CAMERA_SYNC_GEO_BUDGET_FILES_CCAPI=400         # with Range: 400 x 256 KiB = 100 MB per event
CAMERA_SYNC_GEO_BUDGET_FILES_CCAPI_FULL=20     # without Range, every check is a whole file
CAMERA_SYNC_GEO_BUDGET_SECONDS_USB=900
CAMERA_SYNC_GEO_BUDGET_SECONDS_CCAPI=300
CAMERA_SYNC_GEO_PROBE_FILES=5                  # checks per event while the premise is unknown
CAMERA_SYNC_GEO_GIVEUP=25                      # checks with no result before writing it off
CAMERA_SYNC_GEO_REARM_PROBE_FILES=25           # metadata probes per event while written off
CAMERA_SYNC_GEO_REARM_KB_THRESHOLD=3           # changed whole-KB sizes that reopen it (USB)
CAMERA_SYNC_GEO_MIN_INTERVAL_SECONDS=3600
CAMERA_SYNC_GEO_RANGE_RECHECK_DAYS=30
CAMERA_SYNC_GEO_SHOW_INFO_BATCH=1              # 0 if --show-info misbehaves on your firmware
```

Set for a single run, `CAMERA_SYNC_GEO` also takes three operator verbs:

```bash
# What would this event download and look at, and why? Reads the card listing
# and the archive; downloads nothing and writes nothing, metrics included.
sudo env CAMERA_SYNC_GEO=plan /opt/canon-camera-sync/camera-sync.sh

# Where did the archive stand after the last review? Reads only the ledger, so
# it answers with the camera off; writes nothing.
sudo env CAMERA_SYNC_GEO=status /opt/canon-camera-sync/camera-sync.sh

# Reopen a written-off premise and make every settled file a candidate again.
sudo env CAMERA_SYNC_GEO=rearm /opt/canon-camera-sync/camera-sync.sh
```

The ledger holds one row per still in the archive and drops a row once its
file leaves the archive. To start completely over, delete `.geo/ledger.tsv` in
the destination. Rebuilding it costs budget, never data.

#### Monitoring

The review exports `canon_sync_geo_*` metrics alongside the sync's own (see
[Monitoring](#monitoring-optional)):
- the premise (`canon_sync_geo_premise`) and whether the camera serves partial
  downloads (`canon_sync_geo_range_supported`);
- archive coverage: stills, geotagged, settled, unreachable, still candidates;
- what the last event did: files checked, changed and promoted, errors, whether
  it ran out of budget, and the bytes it pulled (`canon_sync_geo_run_bytes`,
  the one to watch if you suspect the review is being expensive).

### Check logs

```bash
# View the most recent service run
journalctl -u canon-camera-sync.service -e

# Show only errors
journalctl -u canon-camera-sync.service -p err --no-pager

# Follow logs live (run before connecting camera)
journalctl -u canon-camera-sync.service -f

# The Wi-Fi path: the sync service and the watcher that triggers it
journalctl -u canon-camera-sync-wifi.service -u canon-camera-watch.service -e
```

---

## Wi-Fi transfer (CCAPI)

When no cable is to hand, the camera can be synced over Wi-Fi using **CCAPI**
(Canon Camera Control API) — Canon's official HTTP interface for listing and
downloading what is on the card. The same sync logic, retries and integrity
checks are used; only the transport differs.

> **You need a Windows or Mac computer and a USB cable once, to activate CCAPI.**
> Canon ships the activation tool for those two platforms only, and it talks to
> the camera over USB. After that one-time step everything is wireless, and the
> sync itself runs fine on Linux.

### Step 1 — Activate CCAPI on the camera (one time)

1. Update the camera to the latest firmware.
2. Register (free) with Canon's Developer Community for your region and download
   the **CCAPI Activation Tool**:
   - Americas — <https://developercommunity.usa.canon.com/>
   - EMEA / Asia — <https://developers.canon-europe.com/>
3. Make sure the computer is **connected to the internet** — activation fails
   offline.
4. Turn the camera **off**, connect it by USB, then turn it **on**.
5. Run the Activation Tool and click **Execute Activation**, accept the notice,
   then quit the tool.
6. Turn the camera off and unplug it.
7. Confirm it worked: **MENU → Wi-Fi settings** now lists **[Camera Control API]**.

If that menu entry is missing, CCAPI is not active and nothing below will work.

### Step 2 — Put the camera on your Wi-Fi

Do this with a **fully charged battery** — a large transfer runs for a while —
and with **no USB cable attached**, since the camera disables Wi-Fi while USB is
connected.

1. **MENU → Set-up tab → Auto power off: Disable**, and **Eco mode: Off**.
   Without this the camera sleeps and drops the transfer part-way through.
2. **MENU → Wi-Fi settings → Camera Control API → Add connection**.
3. **Add with wizard →** select your network's SSID → enter its password.
4. **IP address set → Auto setting** (DHCP is fine — the sync finds the camera by
   MAC address, so it does not care what address it gets).
5. Note the **Port No.** shown on the Camera Control API screen. The default is
   `08080`, i.e. port `8080`.
6. Set **Auto connect → Enable**. The camera then rejoins Wi-Fi by itself every
   time it is switched on, which is what makes unattended syncing work.
7. *(Optional)* **Account settings** registers a username and password for HTTP
   authentication. With no account registered CCAPI is open to anything on your
   LAN, which is usually fine on a home network.

To reconnect later: **MENU → Wi-Fi settings → Camera Control API → Connect**.

### Step 3 — Point the sync at the camera

Find the camera's Wi-Fi MAC under **MENU → Wi-Fi settings → MAC address**, and
put it in the config file (`sudoedit /etc/canon-camera-sync/config.env`):

```bash
CAMERA_SYNC_MAC=AA:BB:CC:DD:EE:FF        # yours; dashes or colons, either is fine
#CAMERA_SYNC_CCAPI_PORT=8080             # only if you changed it on the camera
#CAMERA_SYNC_CCAPI_USER=                 # only if you registered an account
#CAMERA_SYNC_CCAPI_PASSWORD=
```

Wrap the password in single quotes if it contains spaces or a `#`.

Then re-run the installer (see
[Changing settings later](#changing-settings-later)): with `CAMERA_SYNC_MAC` set
it also installs and enables the Wi-Fi units described under
[Triggering](#triggering).

That is the whole configuration. The address is resolved from the ARP table on
every run, so the camera can stay on DHCP with no router reservation. If the MAC
is not cached yet, the script sweeps your local subnet once to find it.

**Transport selection is automatic.** USB is preferred whenever the camera is
plugged in — it is faster and needs no camera-side setup — and Wi-Fi is used
when it is not. Nothing needs changing when you switch between the two. Set
`CAMERA_SYNC_TRANSPORT` only to pin one:

| Value | Behaviour |
|---|---|
| `auto` | USB if connected, otherwise Wi-Fi (the default) |
| `usb` | USB only, never fall back to the network |
| `ccapi` | Network only, even if the camera is also plugged in |

With no `CAMERA_SYNC_MAC` set, the Wi-Fi path is skipped entirely and `auto` behaves
exactly like `usb`.

### Step 4 — Check it before a long transfer

With the camera connected (its screen shows **[Wi-Fi on]**):

```bash
# Does CCAPI answer at all? Lists the API versions the camera supports.
curl -sS http://<camera-ip>:8080/ccapi

# What would be synced, without downloading anything.
sudo env DRY_RUN=1 /opt/canon-camera-sync/camera-sync.sh
```

Put the variable after `sudo env`, as here, not before `sudo`: sudo drops
variables set in front of it, and the run would then download for real.

The script prints which transport it chose — `Camera found on USB.` or
`Camera found on the network at <ip> (CCAPI port 8080).`

### Triggering

There is no udev event for a camera on Wi-Fi, but the camera announces itself:
with CCAPI enabled it broadcasts a UPnP/SSDP `ssdp:alive` message when it joins
the network. `canon-camera-watch.service` listens for that and starts a sync
within seconds, so nothing has to poll.

`install.sh` installs and enables the watcher and the backstop timer below
whenever `CAMERA_SYNC_MAC` is set, and removes them when it is cleared. To check
they are running:

```bash
systemctl status canon-camera-watch.service canon-camera-sync-wifi.timer
```

The watcher identifies the camera by the MAC embedded in its UPnP UUID, read
from the same `CAMERA_SYNC_MAC` setting the sync uses, and debounces the burst of
announcements a camera sends on power-on so one switch-on produces one sync. The
debounce starts only once systemd has accepted the sync, so a failed start is
retried on the camera's next announcement. The watcher renews its multicast
membership every 10 minutes, so it keeps hearing the camera after a network
interface restarts or the default route moves.

The timer is a **safety net**, not the main trigger: it re-checks every 30
minutes in case an announcement was lost (multicast is not reliable), cannot
stack runs on top of one in progress, and treats "no camera right now" as
success rather than a failed unit. Combined with the camera's **Auto connect**,
switching the camera on is all that is needed for a sync to happen.

Discovery itself is announcement-driven too: the script asks over SSDP first —
one multicast packet, answered by the camera with its own address — then
checks the ARP table, then tries the address the watcher last saw the camera
announce itself from, used only if the ARP table ties it to the camera's MAC.
A run started by hand also sweeps the subnet as a last resort.

### How files are filed

Photos are stored under `YYYY/MM/` by **capture date**, read from the image's
own EXIF `DateTimeOriginal`. If that cannot be read, the script falls back to the
HTTP `Last-Modified` header and then to the camera's file metadata. A file whose
date cannot be established from any of those is **discarded and retried on the
next run**, rather than being filed under the wrong month.

### Limits

- Expect roughly 1–3 MB/s on the camera's 2.4GHz radio, so a large backlog takes
  a while. It is bounded and resumable: nothing is lost if it is interrupted.
- Very large video files may be better fetched over USB or a card reader.

## Monitoring (optional)

Every run writes Prometheus metrics to a file, so progress, outcomes and error
counts can be graphed rather than dug out of the journal:

```
/var/lib/node_exporter/textfile_collector/canon_camera_sync.prom
```

If that directory does not exist, or is not writable, **metrics are silently
skipped and the sync behaves exactly as it would without them**. Nothing here is
required — the script has no dependency on a monitoring stack.

`install.sh` creates the directory. To put it elsewhere, set
`CAMERA_SYNC_METRICS_DIR` in the config file and re-run the installer, which
also grants the units write access to the new path. To redirect or disable
metrics for one manual run, set it in the environment:

```bash
sudo mkdir -p /tmp/metrics   # the directory must already exist
sudo env CAMERA_SYNC_METRICS_DIR=/tmp/metrics /opt/canon-camera-sync/camera-sync.sh   # write there instead
sudo env CAMERA_SYNC_METRICS_DIR=/nonexistent /opt/canon-camera-sync/camera-sync.sh   # no metrics at all
```

`DRY_RUN=1` and `CAMERA_SYNC_REFRESH` never write metrics, so neither a dry
run nor a refresh can disturb the numbers.

What is exported: whether a run is in progress and which phase it is in, whether
the camera was reachable and over which transport, files queued/downloaded/
failed for the current run, the pending backlog, cumulative download and failure
counters, run duration, last exit code, and timestamps for the last successful
sync and the last time the camera was seen. Counters survive across runs because
the script reads its own previous `.prom` back at startup — which matters when
most runs are short "no camera" checks that must not reset anything.

To pick these up, point node_exporter's textfile collector at the directory:

```bash
node_exporter --collector.textfile.directory=/var/lib/node_exporter/textfile_collector
```

If node_exporter runs in a container, bind-mount the directory read-only and
pass the path it has inside the container instead. node_exporter also exports
`node_textfile_mtime_seconds` for the file, which tells a stalled run apart from
no run at all.

Logs go to the systemd journal under the three units (`canon-camera-sync.service`,
`canon-camera-sync-wifi.service`, `canon-camera-watch.service`). To ship them to
a log store, match on those `_SYSTEMD_UNIT` values rather than reading the whole
journal.

**If the units are hardened**, the metrics path must be declared writable or the
emitter silently no-ops. `install.sh` already adds both lines; a hand-written
unit with `ProtectSystem=strict` needs them too:

```ini
ReadWritePaths=-/var/lib/node_exporter/textfile_collector
RuntimeDirectory=canon-camera-sync
```

The leading `-` makes the path optional, so a missing directory is skipped
rather than preventing the unit from starting. `RuntimeDirectory=` is unrelated
to metrics but equally necessary: `ProtectSystem=strict` makes all of `/run`
read-only, which would otherwise disable the script's concurrency lock without
any visible symptom.

## Uninstalling

```bash
sudo ./uninstall.sh
```

This stops and removes the udev rule, the USB and Wi-Fi units, the installed
scripts and the metrics file. Your photos, their state files and the config
file are left in place; `sudo rm -r /etc/canon-camera-sync` removes the config
too.

## Tests

```bash
./tests/run.sh                 # everything that needs no camera
sudo ./tests/run.sh --with-archive  # also runs the GPS parser over every still in CAMERA_SYNC_DEST_DIR
```

`--with-archive` reads the destination from the config file, which is readable
by root only; setting `CAMERA_SYNC_DEST_DIR` in the environment instead lets it
run without sudo.

The suite is plain bash with no framework. The camera-facing tests use the
script's own offline seam, so the geotag review runs end to end — budgets,
promotion, backups, ledger and metrics — without a camera attached.

---

## Project Files

| File | Purpose |
|------|---------|
| `camera-sync.sh` | Main sync script — detects camera, downloads new files, sets ownership |
| `config.env.example` | Every setting, with comments and defaults — the installer copies it to `/etc/canon-camera-sync/config.env` |
| `load-config.sh` | Reads the config file and the environment; shared by the sync script and both installers |
| `setup.sh` | One-command bootstrap — downloads, configures, and installs everything |
| `install.sh` | Installer — creates the config file on first run, then generates the udev rule and systemd units and installs everything |
| `uninstall.sh` | Uninstaller — stops and removes the units, rule, scripts and metrics file; keeps photos and config |
| `99-camera-sync.rules` | Template udev rule (reference; `install.sh` generates the actual installed rule) |
| `camera-sync.service` | Template systemd service (reference; `install.sh` generates the actual installed service) |
| `camera-sync-wifi.service` | Template systemd service for the Wi-Fi (CCAPI) transport; installed when `CAMERA_SYNC_MAC` is set |
| `camera-sync-wifi.timer` | Backstop timer that re-checks for the camera every 30 min in case an announcement was missed; installed and enabled when `CAMERA_SYNC_MAC` is set |
| `canon-camera-watch.py` | SSDP listener — starts a sync when the camera announces itself on the network |
| `canon-camera-watch.service` | Template systemd unit for the listener above; installed and enabled when `CAMERA_SYNC_MAC` is set |
| `tests/run.sh` | Test suite — see [Tests](#tests) |

---

## Troubleshooting

### Wi-Fi: `[Camera Control API]` is missing from the camera menu

CCAPI has not been activated. It is a one-time USB step with Canon's Activation
Tool — see [Step 1](#step-1--activate-ccapi-on-the-camera-one-time).

### Wi-Fi: the camera is on the network but nothing answers

Check the camera shows **[Wi-Fi on]** for Camera Control API rather than sitting
in the menu, and that `CAMERA_SYNC_CCAPI_PORT` matches the **Port No.** on its Camera Control
API screen. Then try the API directly:

```bash
curl -sS http://<camera-ip>:8080/ccapi
```

If the camera cannot be found at all, confirm it is on the same subnet and that
your router does not have **AP/client isolation** enabled, which blocks
wired-to-wireless traffic.

### Why not gphoto2 over Wi-Fi (PTP/IP)?

gphoto2 supports PTP/IP, and it works on older Canon bodies, but Canon's
"Remote control (EOS Utility)" mode on newer ones expects Canon's own EOS Utility
to announce itself first. Verified on an **EOS M50 Mark II**: TCP port 15740
opens and the PTP/IP Init Command Request is accepted, then the camera resets the
connection and reports **Err 11, "connection target not found"** — with every
available driver. Canon's manual states plainly that the EOS software must be
running on the computer. CCAPI is the supported route, which is why this project
uses it.

### USB Permission Denied

gphoto2 needs root to send `USBDEVFS_DISCONNECT` and detach the kernel USB driver. The service runs as root for this reason.

1. Verify the service has no `User=` line: `systemctl cat canon-camera-sync.service`
2. Verify the udev rule grants device access: `cat /etc/udev/rules.d/99-canon-camera-sync.rules`

### gphoto2 can't access camera

If another process (like a desktop file manager) grabs the camera first:

```bash
pkill -f gvfs-gphoto2-volume-monitor
```

To prevent this permanently:

```bash
sudo chmod -x /usr/lib/gvfs/gvfs-gphoto2-volume-monitor
```

### Service doesn't trigger on USB connect

```bash
# Verify rule is installed
cat /etc/udev/rules.d/99-canon-camera-sync.rules

# Monitor udev events (plug in camera while watching)
sudo udevadm monitor --property

# Test the rule manually
sudo udevadm test $(udevadm info -q path -n /dev/bus/usb/001/015)
```

### Camera not detected by gphoto2

```bash
gphoto2 --auto-detect
```

If nothing shows, ensure the camera is in **PTP mode** (not mass storage):
- **Canon**: Menu → Wrench tab → Communication settings → USB connection type → **Auto** or **Photo Transfer Protocol**

### Debug logging

```bash
gphoto2 --debug --debug-logfile=gphoto2-debug.log --list-files
```

---

## Notes

- Downloads **all file types**: CR3/CR2 (RAW), JPG, MOV (video), etc.
- Files are **not deleted** from the camera after download
- The `%Y/%m` filename pattern uses the file's **capture date**, not the current date
- The pre-delay in the systemd service gives the camera time to initialize over USB
- If the SD card is formatted or swapped (file count drops), a full sync runs automatically
- The generated udev rule gives the `plugdev` group access to the camera (`MODE="0660"`) and tags it for systemd, which is what starts the sync service
- The archive is plain files in `YYYY/MM/` folders, so any photo manager can index it; mount it read-only there if the manager has no reason to write

## License

MIT
