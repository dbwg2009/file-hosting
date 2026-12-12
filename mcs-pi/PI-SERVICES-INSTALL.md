# mcs-ctrl-pi: adding Ontime, Uptime Kuma, a Samba share and the Homepage dashboard

Step-by-step, in "show day first" order. It follows on from
`PI-SETUP.md` (Caddy, dnsmasq, Docker, Homepage …) and the mcs-backup `INSTALL.md`
(restic backups).

Written 10 Dec 2026 against: Ontime v4.16 and Uptime Kuma 2.5 (both have arm64 images).
Updated 12 Dec 2026: Homepage dashboard rebuilt (section 6, Homepage v2.10); the landing page and
sign-in pop-up were removed. Caddy blocks checked on Caddy 2.6.2 and 2.10.2.

**Sized for this Pi: 4 GB of RAM, booting from the NVMe SSD.** The Omada controller and
Paperless-ngx were left out on purpose (together they'd need about 2 GB). See
[Not on the Pi](#not-on-the-pi-omada-and-paperless) at the end.

No passwords, PINs or password hashes are in this file. Where one is needed it says `<…>`:
choose it, type it in where shown, and put it in the sealed envelope.

## Contents

0. [Before you start](#0-before-you-start)
1. [Ontime (show timer and cue sheet)](#1-ontime)
2. [Uptime Kuma (is everything up?)](#2-uptime-kuma)
3. [One shared login](#3-one-shared-login)
4. [Samba share](#4-samba-share)
5. [Backups for the new services](#5-backups-for-the-new-services)
6. [Homepage dashboard](#6-homepage-dashboard)
7. [Uptime Kuma monitors for the kit](#7-uptime-kuma-monitors-for-the-kit)
8. [Full Caddyfile](#8-full-caddyfile)
9. [Port map (updated)](#9-port-map-updated)
10. [Updating with no internet](#10-updating-with-no-internet)
11. [Troubleshooting](#11-troubleshooting)

[Not on the Pi: Omada and Paperless](#not-on-the-pi-omada-and-paperless)

### Who logs in where

One crew login, **username `mcscrew`** and one password `<crew password>`, typed by hand into
each service that has a login. It's set once and doesn't change, so nothing extra runs on the Pi
to keep it in step. Put it in the sealed envelope.

| Service | Login |
| --- | --- |
| Homepage dashboard | **No login**: anyone on the show Wi-Fi can open it. It shows nothing secret |
| Docs and manuals (docs.mcs.home.arpa) | **No login**: read-only view of the Crew share's `Docs` folder |
| Companion web UI | The crew login (Caddy asks for it) |
| Uptime Kuma | The crew login (Kuma's own login) |
| Samba share | The crew login |
| Snipe-IT | Optional: a `mcscrew` user with the crew password (3.4). People who check kit out still want their own accounts |
| Ontime | **No login**, on purpose: stage displays must open on show day. Ontime's own PIN `<Ontime PIN>` locks the editor |
| Stage Door | **No login**: tablets use the production PIN, as now |
| Cockpit | **The Pi's own `mcsdrama` login, not the crew one.** Cockpit logs in as a Linux user with `sudo`, so the crew password must never be the Pi's password |

**If the login gets in the way on show day**, everything also works directly by address with
no login: Companion `http://10.102.10.30:8000`, Ontime `http://10.102.10.30:4001`.
Only `companion.mcs.home.arpa` asks for the crew login through Caddy.

---

## 0. Before you start

Do sections 0–4 (and 6.2) **at home** (192.168.1.111) where the Pi has internet: every image is pulled
once, after which nothing needs the internet.

### 0.1 Memory, and a 2 GB swap file on the SSD

```bash
free -h
df -h /
cat /proc/swaps
```

What the Pi will use once everything in this guide is running (typical figures for each app;
check yours afterwards with `docker stats --no-stream` and `free -h`):

| | Idle | Busy |
| --- | --- | --- |
| Already installed (Snipe-IT + MariaDB, Companion, Homepage, Stage Door, Caddy, Cockpit, Docker) | ~0.9 GB | ~1.2 GB |
| Ontime | 0.1 GB | 0.15 GB |
| Uptime Kuma | 0.15 GB | 0.2 GB |
| Samba | 0.03 GB | 0.1 GB |
| **Total** | **~1.2 GB** | **~1.7 GB** |

That leaves over 2 GB of the 4 GB free for the system and file cache, so the swap file is a
safety net (e.g. a Snipe-IT import or a big Samba copy), not something it should live in.

The Pi boots from the NVMe SSD, so the swap file goes there. Which swap system Raspberry Pi OS
uses depends on its age; `cat /proc/swaps` above tells you:

**If it lists `/dev/zram0` (current Raspberry Pi OS, `rpi-swap`):**

```bash
sudo mkdir -p /etc/rpi/swap.conf.d
sudo tee /etc/rpi/swap.conf.d/80-mcs-swapfile.conf >/dev/null <<'EOF'
# mcs-ctrl-pi: plain 2 GB swap file on the NVMe SSD (PI-SERVICES-INSTALL.md 0.1)
[Main]
Mechanism=swapfile

[File]
FixedSizeMiB=2048
EOF
sudo reboot                       # rpi-swap only applies this at boot
```

**If it lists `/var/swap` (older Raspberry Pi OS, `dphys-swapfile`):**

```bash
sudo sed -i 's/^#\?CONF_SWAPSIZE=.*/CONF_SWAPSIZE=2048/' /etc/dphys-swapfile
sudo dphys-swapfile swapoff && sudo dphys-swapfile setup && sudo dphys-swapfile swapon
```

**Either way**, tell Linux to use RAM first and swap only when it must (keeps show-day
response snappy), then check:

```bash
echo 'vm.swappiness=10' | sudo tee /etc/sysctl.d/90-mcs-swap.conf
sudo sysctl --system >/dev/null
cat /proc/swaps                   # one ~2 GB entry on the SSD
free -h                           # Swap: 2.0Gi
```

If `free -h` ever shows more than a few hundred MB of swap **in use** during normal running,
something is leaking or too big: `docker stats --no-stream` shows which.

### 0.2 Keep Docker's logs small (NVMe-friendly)

```bash
sudo tee /etc/docker/daemon.json >/dev/null <<'EOF'
{ "log-driver": "json-file", "log-opts": { "max-size": "10m", "max-file": "3" } }
EOF
sudo systemctl restart docker      # restarts every container: do it now, not on a show day
```

(If `daemon.json` already exists, merge the two lines in by hand instead.)

### 0.3 DNS and Caddy

No dnsmasq change is needed: the wildcard already points every new `*.mcs.home.arpa` name at
the Pi.

After every Caddyfile change in this guide:

```bash
sudo caddy validate --config /etc/caddy/Caddyfile && sudo systemctl reload caddy
```

---

## 1. Ontime

Show timer, stage-manager countdowns and the cue sheet, in any browser. The image is
`getontime/ontime` (v4, amd64 + arm64).

### 1.1 Install

```bash
mkdir -p ~/ontime/data && cd ~/ontime
nano compose.yaml
```

`~/ontime/compose.yaml`:

```yaml
services:
  ontime:
    image: getontime/ontime:v4
    container_name: ontime
    restart: unless-stopped
    ports:
      - "4001:4001/tcp"     # web UI + websockets; open on the network so stage displays need no login or certificate
      - "8888:8888/udp"     # OSC in (from Companion, QLab or Eos)
    volumes:
      - ./data:/data/
    environment:
      TZ: Europe/London
```

```bash
docker compose up -d
curl -sI http://127.0.0.1:4001 | head -1      # HTTP/1.1 200 OK
```

### 1.2 Caddy

Add to `/etc/caddy/Caddyfile` (no login on this one, see the table above):

```caddy
# Ontime (show timer and cue sheet). No login: displays must open without one.
ontime.mcs.home.arpa {
	tls internal
	reverse_proxy 127.0.0.1:4001
}
```

Validate and reload Caddy.

### 1.3 Set it up

1. Open https://ontime.mcs.home.arpa/editor.
2. **⚙ (top left) → General settings:** set an **Editor pin code** and an **Operator pin code**
   (the second one protects the cuesheet and operator views). Ontime's own docs are frank that
   this is "a basic level of protection": anyone on the network can still send it commands.
   That's acceptable on the air-gapped show network, and it's why the Pi is never put on the
   school network. The PINs are saved in each project, so set them again after loading a new one.
3. Load a running order: the example in 1.5, or build one (walkthrough in 1.6).
4. Ontime takes its time from the Pi, which chrony keeps right.

### 1.4 Show day URLs

Open the view list from the Ontime menu for every view. The ones you'll use most:

| Who | URL |
| --- | --- |
| You / the SM building the show | `https://ontime.mcs.home.arpa/editor` |
| Cue sheet on a crew laptop or iPad | `https://ontime.mcs.home.arpa/cuesheet` |
| Operator view for one department | `https://ontime.mcs.home.arpa/op` |
| Stage display / backstage TV | `http://10.102.10.30:4001/timer` or `/backstage` |

Use the plain `http://10.102.10.30:4001/…` address on any screen that hasn't got the Caddy root
certificate installed (smart TVs, a borrowed laptop).

**Companion:** add the *Ontime* connection, host `127.0.0.1`, port `4001`, for Stream Deck
start/stop/next buttons.

### 1.5 Example show file: The Addams Family

[`addams-family-ontime.json`](addams-family-ontime.json) (next to this guide) is a ready-made
running order to start from. It was checked by importing it into Ontime 4.16 and running it.

**What's in it**

| Block | Times (example) | Notes |
| --- | --- | --- |
| Pre-show | 17:30 crew call, 18:25 the half, 18:30 house open, 18:55 beginners | House-open timer counts to 18:55 |
| Act 1 | 19:00 – 20:07 | Overture + 15 numbers, plus a 5-minute allowance for dialogue |
| Interval | 20:07 – 20:27 | 20 minutes; amber at 5 min left, red at 2 |
| Act 2 | 20:27 – 21:11 | Entr'acte + 8 numbers, plus a 10-minute dialogue allowance |
| Bows and out | 21:11 – 21:24 | Bows, then exit music and house clear |

Each song is one event (cue `1.1`, `1.2` … `2.8`), joined end-to-end so changing one length
moves everything after it. Three extra columns, **Scene**, **LX** and **Sound**, hold crew notes.
The project info (doors, interval, running time) shows on the backstage and info views.

**Before you use it**

- The song list is the licensed version as commonly performed. **Check the order against your
  own MTI script and score** and add, remove or rename numbers to match.
- The lengths are estimates. After the first full run-through, put in the real ones (or trim
  the two "Scenes and dialogue" allowances).
- Fill in the LX and Sound columns with your cue numbers if that's useful to the crew.

How to load and run it is in the walkthrough below.

### 1.6 Walkthrough: using Ontime

Checked against Ontime 4.16 with the Addams Family file loaded.

#### A. Find your way round the editor

Open `https://ontime.mcs.home.arpa/editor` on the stage manager's laptop.

| Where | What it is |
| --- | --- |
| Top bar | Scheduled start/end, expected end, **Progress** (e.g. 5 of 33), **Over / Under** (how late or early you are), and the time now |
| ⋮⋮⋮ (top left) | Menu: every view (Timer, Backstage, Countdown, Project Info…), the **stage** preset, and **This screen** options (Fullscreen, Keep Awake, Rename Client) |
| ⚙ (top left) | Settings: PINs, **Manage projects**, custom fields, URL presets, **Runtime report** |
| Left, top: playback | Big timer. The big button says **Start**, then **Next** once the show is running. Below it: ▶ start, ⏸ pause, ⏮ previous, ⏭ load next, **Roll**, ↻ restart this cue, ■ stop. The **−/+** buttons add or take away the time in the box above them |
| Left, middle: aux timers | Three spare countdowns, named *Quick change*, *Interval* and *Reset* in this file |
| Left, bottom: messages | **Timer Message** (big text on the stage timer) and **Secondary Message** (smaller line), each with an 👁 button to show or hide it, plus **Blink** and **Blackout screen** |
| Centre: the running order | **Run / Edit** (Edit lets you change things), **List / Table** (Table shows the Scene/LX/Sound columns), **Absolute / Relative** times |
| Right | Keyboard shortcuts |

#### B. Load the show (once)

1. Copy the file to the Pi:
   `scp addams-family-ontime.json mcsdrama@mcs-ctrl-pi:~/ontime/data/projects/`
   (or skip this and use **Import** in the next step to upload it from your laptop).
2. **⚙ → Manage projects** → click **addams-family** to load it (or **Import** → pick the file).
3. **⚙ → General settings** → set the Editor and Operator pin codes again.

#### C. Make it match your show

1. Click **Edit** above the running order.
2. **Rename, add or delete songs:** click a title to edit it. Select an event and press
   **Alt+E** to add one below it, **Ctrl+D** to copy it, **Alt+Backspace** to delete it, and
   **Alt+Ctrl+↑/↓** to move it.
3. **Lengths:** click an event's duration (the third time box) and type the new length, e.g.
   `00:04:30`. The 🔗 between start and end means "start when the previous one ends", so
   everything after moves along. The 🔒 means the duration stays fixed if you change the start.
4. **Performance times:** only three events have a fixed start: **PRE** (crew call),
   **HO** (house open) and **1.0** (curtain up). Change those three for a different start time,
   e.g. a 14:00 matinee.
5. **Crew columns:** switch to **Table** and type into the Scene, LX and Sound columns.
6. **One project per performance:** in **⚙ → Manage projects**, open the project's menu and
   choose **Duplicate** for each night or matinee, so each keeps its own record of how it ran.
7. Click **Run** when you've finished, so nothing gets changed by accident on the night.

#### D. Set up the screens (before the half)

1. On each screen, open its URL from the table below.
2. **⋮⋮⋮ → This screen:** turn on **Fullscreen** and **Keep Awake** (stops tablets and laptops
   going to sleep), and **Rename Client** to something like "Stage left TV".
3. From the SM laptop, **⚙ → Manage clients** shows every connected screen by that name.

| Screen | URL | Shows |
| --- | --- | --- |
| Stage manager | `https://ontime.mcs.home.arpa/editor` | Everything, plus control |
| Stage display (sightline TV) | `http://10.102.10.30:4001/timer`, or **stage** in the ⋮⋮⋮ menu | Big countdown for the current song, NOW and NEXT, messages |
| Backstage / green room | `http://10.102.10.30:4001/backstage` | Running order, what's on now and next, the project info (doors, interval) |
| Crew iPads and laptops | `https://ontime.mcs.home.arpa/cuesheet` | The whole running order with Scene/LX/Sound. Opens in **Edit**: the Operator PIN stops changes, or tap **Run** |
| One department | `https://ontime.mcs.home.arpa/op` | Operator view following one column (e.g. LX) |
| Front of house | `http://10.102.10.30:4001/countdown` | Count down to a chosen cue, e.g. the end of the interval |

Use the plain `http://10.102.10.30:4001/…` address on screens that haven't got the Caddy root
certificate.

#### E. Run the show

1. **Crew call (17:30):** click **PRE** in the running order to select it, then press **Start**.
2. **House open:** press **Next**. **HO** counts down to 18:55 (it counts to its end time, not
   for 25 minutes), so the house-open clock is right whenever you start it.
3. **Clearance:** press **Next** at beginners for **CLR**.
4. **Curtain up:** press **Next** for **1.0 Overture**, then **Next** at the start of every
   song. The rows marked CALL and NOTES are skipped automatically.
5. **Running late:** **Over / Under** in the top bar shows how far off you are, and every screen's
   expected times move with it. Nothing to do unless you want to: **+** adds the time in the box
   above it (5 minutes as supplied; change the box to `00:01:00` for smaller steps) to the
   current song if a scene is overrunning.
6. **Holds and calls:** type in **Timer Message** (e.g. `HOLD`, `5 minutes to Act 2`) and press
   its 👁 to show it on the stage timer; press 👁 again to hide it. **Blink** flashes it.
   **Blackout screen** blanks the stage screens.
7. **Quick change:** set **Aux 1: Quick change** to the time you need and press its ▶. To show it
   on the stage timer, choose it in the message panel's dropdown and press **Show secondary**.
8. **Interval:** press **Next** at the end of Act 1 for **INT** (amber at 5 minutes left, red at 2).
   Press **Next** for **2.0** when Act 2 starts.
9. **End:** **Next** for **BOW**, then **OUT**, then ■ **stop**.

**Don't press Roll on show night.** Roll runs the cues by the clock, on their own, which suits a
conference, not a musical where the SM calls each cue.

**Stream Deck:** with the Ontime connection from 1.4 added in Companion, use its actions to make
a GO button (**Start next**), plus **Pause**, **Previous**, **Add time**, **Show/hide timer
message** and **Load event** by cue (`INT`, `2.0`). If a button ever misbehaves, Ontime's HTTP
commands also work from Companion's generic HTTP connection (tested on 4.16):
`http://127.0.0.1:4001/api/start/next`, `/api/start/cue/INT` (any cue), `/api/stop`.

#### F. After each performance

**⚙ → Runtime report** shows how long each song and scene really took against the plan. Use it to
correct the durations (C3) before the next performance, so tomorrow's Over/Under is accurate.

---

## 2. Uptime Kuma

A page that shows, at a glance, whether the WING, switches, APs, Nomad, QLab Mac and every Pi
service are answering. Image `louislam/uptime-kuma:2` (2.5.x, arm64).

### 2.1 Install

```bash
mkdir -p ~/uptime-kuma/data && cd ~/uptime-kuma
nano compose.yaml
```

`~/uptime-kuma/compose.yaml`:

```yaml
services:
  uptime-kuma:
    image: louislam/uptime-kuma:2
    container_name: uptime-kuma
    restart: unless-stopped
    network_mode: host            # so it can reach the 127.0.0.1-only services, like Homepage does
    environment:
      UPTIME_KUMA_HOST: 127.0.0.1 # but only listen on localhost: Caddy is the way in
      UPTIME_KUMA_PORT: 3001
      TZ: Europe/London
    volumes:
      - ./data:/app/data
```

```bash
docker compose up -d
curl -sI http://127.0.0.1:3001 | head -1
```

### 2.2 Caddy and first login

```caddy
# Uptime Kuma (status of the kit and the Pi's services)
uptime.mcs.home.arpa {
	tls internal
	reverse_proxy 127.0.0.1:3001
}
```

Validate and reload. Open https://uptime.mcs.home.arpa, pick **SQLite** when asked for the
database, and create the admin account as the crew login: username **`mcscrew`**, password
`<crew password>`. Leave Kuma's own login on: it's the lock (Kuma only listens on 127.0.0.1, so
Caddy is the only way in).

Add the monitors now or later: the full list is in [section 7](#7-uptime-kuma-monitors-for-the-kit).

---

## 3. One shared login

### 3.1 Make the Caddy password hash

Companion has no login of its own, so Caddy asks for the crew login in front of it. Caddy stores only a one-way hash of the password:

```bash
caddy hash-password          # type <crew password> twice; it prints a line starting $2a$
```

### 3.2 Add the `login` snippet

Put this near the top of `/etc/caddy/Caddyfile`, before the first site, with the hash from 3.1
in place of `<hash>`. If the file starts with a global options block (a bare `{ … }`), the
snippet goes **after** that block, never above it.

`basicauth` is the spelling every Caddy 2 version understands. Caddy 2.8 and later also accept
`basic_auth`; the old spelling still works there (it may log a note that it's deprecated).

```caddy
# Crew login for sites with no login of their own. Use with: import login
(login) {
	basicauth {
		mcscrew <hash>
	}
}
```

Then add `import login` as the **first line inside** the `companion.mcs.home.arpa` block (full
version in [section 8](#8-full-caddyfile)). Not in `mcs.home.arpa`: Homepage is open to everyone.
Validate and reload Caddy.

Test in a private browser window: https://companion.mcs.home.arpa should ask for a username and password.
Tick "remember" (or save it in the browser) on crew laptops so it only asks once.

### 3.3 The same login everywhere else

| Where | What to do |
| --- | --- |
| Uptime Kuma | Already done in 2.2 |
| Samba | Section 4.1 (`sudo smbpasswd -a mcscrew`) |
| Ontime | Its own PIN (1.3); Ontime has no usernames |

### 3.4 Optional: Snipe-IT

Snipe-IT → **People → Create New**: username `mcscrew`, password `<crew password>`, and give
it the permissions crew should have (e.g. view and check out assets, no admin). Keep your own
Snipe-IT admin account separate.

### 3.5 If the password ever has to change

Change it in four places: `caddy hash-password` → new hash in the `login` snippet (reload
Caddy); Uptime Kuma **Settings → Security → Change Password**; `sudo smbpasswd mcscrew`;
Snipe-IT if you made the user. Then update the envelope.

---

## 4. Samba share

A Windows/Mac network folder on the Pi for moving files between the Nomad, the QLab Mac and
crew laptops, on the show network.

It uses the **crew login** (`mcscrew`) for everyone, plus your own `mcsdrama` account.

### 4.1 Install

```bash
sudo apt install -y samba
sudo mkdir -p /srv/samba/crew
sudo chown mcsdrama:mcsdrama /srv/samba/crew
```

Add the crew login as a Linux account that **can't** log in to the Pi itself, then give it the
crew password in Samba (and give yourself a Samba password too):

```bash
sudo useradd --system --no-create-home --shell /usr/sbin/nologin mcscrew
sudo smbpasswd -a mcscrew     # <crew password>
sudo smbpasswd -a mcsdrama
```

### 4.2 Configure

`sudo nano /etc/samba/smb.conf`. In the existing `[global]` section add:

```ini
   server min protocol = SMB2_10
   disable netbios = yes
   smb ports = 445
   map to guest = never
   # Mac-friendly (Finder metadata, no ._ files)
   vfs objects = catia fruit streams_xattr
   fruit:metadata = stream
   fruit:posix_rename = yes
```

Comment out (`;`) the default `[homes]` and `[printers]` sections, then add at the end:

```ini
[Crew]
   comment = MCS crew transfer area (NOT backed up)
   path = /srv/samba/crew
   valid users = mcscrew mcsdrama
   read only = no
   force user = mcsdrama
   force group = mcsdrama
   create mask = 0664
   directory mask = 0775
```

```bash
testparm -s >/dev/null && sudo systemctl restart smbd && sudo systemctl disable --now nmbd 2>/dev/null
sudo systemctl enable smbd
```

### 4.3 Connect

| From | How |
| --- | --- |
| Windows (Nomad) | Explorer → `\\10.102.10.30\Crew` (or `\\files.mcs.home.arpa\Crew`), user `mcscrew` |
| Mac (QLab) | Finder → Go → Connect to Server → `smb://10.102.10.30/Crew` |
| iPad | Files → ⋯ → Connect to Server → `smb://10.102.10.30` |

`Crew` is a transfer area and is **not** in the backups (it would fill the USB stick with media
files). Show files belong in `C:\MCS-Shows` on the Nomad, which is backed up; paperwork belongs
in Snipe-IT (attach it to the asset) or the Wolfson Drive folders.

---

## 5. Backups for the new services

The hourly `mcs-backup` already snapshots the Pi. Two additions: a small "extras" step that
makes safe copies of the new databases just before each run, and the new folders in
`backup.conf`.

### 5.1 The extras step

```bash
sudo nano /usr/local/sbin/mcs-backup-extras
```

```bash
#!/usr/bin/env bash
# mcs-backup-extras: safe copies of the Pi services' databases, run just before each mcs-backup.
set -uo pipefail
OUT=/var/backups/mcs-extra
H=/home/mcsdrama
install -d -m 700 "$OUT"

copy_sqlite() {   # copy_sqlite <name> <live database>: consistent copy, made as the file's owner
  local name=$1 src=$2 uid gid tmp
  [[ -f $src ]] || { echo "skip $name (no $src)"; return 0; }
  uid=$(stat -c %u "$src"); gid=$(stat -c %g "$src")
  tmp=$(mktemp -d); chown "$uid:$gid" "$tmp"
  if setpriv --reuid="$uid" --regid="$gid" --clear-groups \
       sqlite3 "$src" ".timeout 10000" ".backup '$tmp/out'"; then
    mv "$tmp/out" "$OUT/$name"; echo "ok $name"
  else
    echo "FAILED $name" >&2
  fi
  rm -rf "$tmp"
}

copy_sqlite uptime-kuma.db   "$H/uptime-kuma/data/kuma.db"
exit 0
```

```bash
sudo chmod 755 /usr/local/sbin/mcs-backup-extras
sudo mkdir -p /etc/systemd/system/mcs-backup.service.d
sudo tee /etc/systemd/system/mcs-backup.service.d/pi-services.conf >/dev/null <<'EOF'
[Service]
# Safe copies of the new services' databases before each backup ("-" = a failure here never stops the backup)
ExecStartPre=-/usr/local/sbin/mcs-backup-extras
EOF
sudo systemctl daemon-reload
sudo /usr/local/sbin/mcs-backup-extras          # try it: every line should say ok (or skip, for anything not installed yet)
```

### 5.2 Add the folders to backup.conf

`sudo nano /etc/mcs-backup/backup.conf`, and add these lines inside `PI_PATHS=( … )`, before the
closing `)`:

```bash
  # --- Pi services (PI-SERVICES-INSTALL.md) ---
  /var/backups/mcs-extra                       # database copies made by mcs-backup-extras
  /usr/local/sbin/mcs-backup-extras
  /etc/systemd/system/mcs-backup.service.d
  "$PI_HOME/ontime/compose.yaml"
  "$PI_HOME/ontime/data"                       # Ontime projects and settings (plain files)
  "$PI_HOME/uptime-kuma/compose.yaml"
  /etc/samba/smb.conf
  /var/lib/samba/private                       # Samba accounts (hashed passwords)
  /etc/docker/daemon.json
  /etc/rpi/swap.conf.d                         # swap file setting (0.1)
  /etc/sysctl.d/90-mcs-swap.conf
  "$PI_HOME/homepage/compose.yaml"
  "$PI_HOME/homepage/config"                    # dashboard YAML and custom.css (6)
  "$PI_HOME/homepage/public"                    # local icons and font (6)
```

```bash
sudo bash -n /etc/mcs-backup/backup.conf && echo syntax OK
sudo mcs-backup run                              # "skipping … (not there)" only for things you haven't installed
sudo mcs-backup status
```

Kuma's live database folder is deliberately **not** in `PI_PATHS`: a raw copy taken while
it's being written can be broken, so the safe copy above is what you restore from. (The Caddyfile, with the login hash, is already backed up as `/etc/caddy`.)

### 5.3 Restoring (short version)

| Service | Restore |
| --- | --- |
| Ontime | Put `ontime/data` back, `docker compose up -d` |
| Uptime Kuma | Stop it, copy `uptime-kuma.db` to `~/uptime-kuma/data/kuma.db`, start it |
| Homepage | Put `homepage/config` and `homepage/public` back, `docker compose up -d` |
| Samba | Put `smb.conf` and `/var/lib/samba/private` back, restart `smbd` |

---

## 6. Homepage dashboard

https://mcs.home.arpa, **open to anyone on the show Wi-Fi (no login)**. Theme "Poster at Night":
black halftone, acid-green headings, hard borders.

| Section | What's in it |
| --- | --- |
| Info bar | MCS HALL and the clock |
| Kit status | Up / down count from the Uptime Kuma status page `show` (7.3) |
| Now | Live Ontime Backstage view (timer, now, next) |
| Show | Ontime cue sheet, backstage view, editor (Ontime PIN) |
| Pi services | Companion (crew login), Stage Door, Uptime Kuma, Crew files, Snipe-IT, Cockpit, certificate |
| Docs and manuals | Control Room Manual, lighting plot, install manuals, kit manuals (folders on https://docs.mcs.home.arpa) |

Config files: `mcs-pi/homepage/config/` in the file-hosting repo (`settings.yaml`,
`services.yaml`, `widgets.yaml`, `bookmarks.yaml`, `custom.css`). Written for Homepage v2.10.

### 6.1 Compose

`~/homepage/compose.yaml` (replaces the one in PI-SETUP.md):

```yaml
services:
  homepage:
    image: ghcr.io/gethomepage/homepage:latest
    container_name: homepage
    restart: unless-stopped
    network_mode: host            # status checks reach 127.0.0.1-only services
    environment:
      HOMEPAGE_ALLOWED_HOSTS: mcs.home.arpa,10.102.10.30:3000
    volumes:
      - ./config:/app/config
      - ./public/icons:/app/public/icons    # local icons: no internet on the show network
      - ./public/fonts:/app/public/fonts
      - ./public/images:/app/public/images
      - /var/run/docker.sock:/var/run/docker.sock:ro
```

### 6.2 Icons, font and config (at home: needs internet)

Homepage's built-in icons load from the internet, so on the show network they'd be blank. These
are saved on the Pi and coloured acid green.

```bash
cd ~/homepage
cp -a config "config.bak-$(date +%F-%H%M)"
mkdir -p public/{icons,fonts,images}
curl -fsSL -o public/fonts/anton.woff2 \
  https://cdn.jsdelivr.net/npm/@fontsource/anton/files/anton-latin-400-normal.woff2
cd public/icons
for n in drama-masks heart-pulse timer-outline format-list-numbered account-supervisor-outline pencil-ruler gesture-tap-button door-open folder-network-outline package-variant-closed console certificate-outline book-open-page-variant-outline floor-plan file-document-outline toolbox-outline; do
  curl -fsSLO "https://cdn.jsdelivr.net/npm/@mdi/svg@7.4.47/svg/$n.svg" || echo "FAILED $n"
done
sed -i '/fill=/!s/<path /<path fill="#d4ff00" /' *.svg
ls | wc -l                                    # 16
cd ~/homepage
B=https://raw.githubusercontent.com/dbwg2009/file-hosting/main/mcs-pi/homepage/config
for f in settings.yaml services.yaml widgets.yaml bookmarks.yaml custom.css; do
  curl -fsSL -o "config/$f" "$B/$f" || echo "FAILED $f"
done
docker compose up -d
```

Any `FAILED` line: run that loop again.

### 6.3 Docs folders

```bash
mkdir -p /srv/samba/crew/Docs/{Control-Room-Manual,Lighting-Plot,Install-Manuals,Kit-Manuals}
```

Drop PDFs in from any laptop (`\\10.102.10.30\Crew\Docs`). Everything in `Docs` can be read by
anyone on the show Wi-Fi with no login: keep passwords and personal data out of it.

### 6.4 Caddy

In `/etc/caddy/Caddyfile`: **no** `import login` in the `mcs.home.arpa` block, and add the
`docs.mcs.home.arpa` block (both as in [section 8](#8-full-caddyfile)). Validate and reload.

### 6.5 Check

```bash
curl -s  -o /dev/null -w 'homepage   %{http_code}\n' -H 'Host: mcs.home.arpa' http://127.0.0.1:3000/
curl -sk -o /dev/null -w 'via Caddy  %{http_code}\n' https://mcs.home.arpa/
for f in icons/door-open.svg fonts/anton.woff2 api/config/custom.css; do
  curl -sk -o /dev/null -w "$f %{http_code}\n" "https://mcs.home.arpa/$f"
done
curl -sk -o /dev/null -w 'docs site  %{http_code}\n' https://docs.mcs.home.arpa/
```

All 200. Then open https://mcs.home.arpa and hard-refresh (Ctrl+Shift+R / Cmd+Shift+R).

### 6.6 Changing it

| Change | How |
| --- | --- |
| Add or edit a tile | `~/homepage/config/services.yaml`. Saves take effect on refresh |
| New icon | At home: `curl -fsSLO` it into `~/homepage/public/icons` (names from pictogrammers.com/library/mdi), run the `sed` line from 6.2, use `icon: /icons/<name>.svg` |
| Colours | Top of `custom.css`: `#d4ff00` acid green, `#ff2d55` pink shadow, `#0a0a0a` background |
| Backstage panel height | `iframe[src*="/backstage"]` in `custom.css` (480px) |
| Logo | Save it as `~/homepage/public/images/logo.png`; for the browser tab, set `favicon: /images/logo.png` in `settings.yaml` |

---

## 7. Uptime Kuma monitors for the kit

https://uptime.mcs.home.arpa → **Add New Monitor**. Heartbeat 30 s for show kit, 60 s for the
Pi's services; "Retries" 2 so one lost ping doesn't flash red.

### 7.1 Show kit (type **Ping**)

| Name | Address | Notes |
| --- | --- | --- |
| WING | 10.102.20.10 | |
| Rack switch (MCS-RACK-SW) | 10.102.10.10 | |
| Desk switch (MCS-DESK-SW) | 10.102.10.11 | |
| AP-STAGE | 10.102.10.20 | |
| AP-CTRL | 10.102.10.21 | |
| Nomad PC (CONTROL Wi-Fi) | 10.102.100.101 | Windows blocks ping by default: allow "File and Printer Sharing (Echo Request – ICMPv4-In)" on the Private profile, or use type **TCP Port** 445 instead (the backup share answers there) |
| QLab Mac | 10.102.30.11 | If macOS *Stealth mode* is on, it won't answer ping: use **TCP Port** 53000 (QLab's OSC) or turn stealth mode off |

**Can't be monitored from the Pi: XNODE 4 (10.101.50.1) and the Nomad's LX port
(10.101.100.101).** They're on the LX VLAN, which the install document deliberately keeps apart
from CONTROL (test T2: "No reply"). The Pi would need a leg in VLAN 10 to see them, which puts it
on the sACN network; not worth it. If the Nomad's CONTROL side is up and Eos shows the XNODE
online, that's your check.

### 7.2 Pi services

| Name | Type | Target |
| --- | --- | --- |
| Ontime | HTTP(s) | `http://127.0.0.1:4001` |
| Companion | HTTP(s) | `http://127.0.0.1:8000` |
| Stage Door | HTTP(s) – Keyword | `http://127.0.0.1:8787/health` |
| Snipe-IT | HTTP(s) | `http://127.0.0.1:8080` |
| Homepage | HTTP(s) | `http://127.0.0.1:3000` |
| Cockpit | HTTP(s) | `http://127.0.0.1:9090` |
| Caddy (HTTPS) | TCP Port | `127.0.0.1` port `443` |
| DNS (dnsmasq) | DNS | hostname `snipeit.mcs.home.arpa`, resolver `127.0.0.1`, port 53, record A |
| Time (chrony) | NTP | `127.0.0.1` port 123 |
| Samba | TCP Port | `127.0.0.1` port 445 |
| Nomad backup share | TCP Port | `10.102.100.101` port 445 |

(For Stage Door, set the keyword to whatever `curl -s http://127.0.0.1:8787/health` returns.)

### 7.3 Status page for the control-room screen

**Status Pages → New Status Page**: name `MCS Show Network`, slug **`show`**. Add two groups,
*Show kit* and *Pi services*, with the monitors above. Open
`https://uptime.mcs.home.arpa/status/show` on the control-room TV. Status pages open
without a login, so the TV needs nothing typed in.

There's no email or phone push on an air-gapped network, so this page (and the Homepage widget)
is how you find out. Kuma 2.5 can't send alerts anywhere offline without another service.

---

## 8. Full Caddyfile

`/etc/caddy/Caddyfile` with everything from PI-SETUP.md plus this guide:

```caddy
# MCS control Pi. Every HTTPS site uses Caddy's own CA (tls internal).

# If you ever add a global options block (a bare { … }), it MUST be the first block in the file.

# Crew login for sites with no login of their own. Use with: import login
(login) {
	basicauth {
		mcscrew <hash from caddy hash-password>
	}
}

# Dashboard (no login: open to anyone on the show Wi-Fi)
mcs.home.arpa {
	tls internal
	reverse_proxy 127.0.0.1:3000
}

# Docs and manuals: read-only web view of the Crew share's Docs folder (no login)
docs.mcs.home.arpa {
	tls internal
	root * /srv/samba/crew/Docs
	file_server browse
}

# Ontime (no login: displays must open without one; Ontime PIN locks the editor)
ontime.mcs.home.arpa {
	tls internal
	reverse_proxy 127.0.0.1:4001
}

# Bitfocus Companion (crew login): Host and Origin must look local or the /trpc websocket is refused
companion.mcs.home.arpa {
	tls internal
	import login
	reverse_proxy 127.0.0.1:8000 {
		header_up Host 127.0.0.1:8000
		header_up Origin http://127.0.0.1:8000
	}
}

# Stage Door (no login here: tablets use the production PIN)
stagedoor.mcs.home.arpa {
	tls internal
	reverse_proxy 127.0.0.1:8787
}

# Uptime Kuma (its own login, with the crew login)
uptime.mcs.home.arpa {
	tls internal
	reverse_proxy 127.0.0.1:3001
}

# Snipe-IT (own login)
snipeit.mcs.home.arpa {
	tls internal
	reverse_proxy 127.0.0.1:8080
}

# Cockpit (the Pi's own mcsdrama login); cockpit.conf allows unencrypted from the proxy
cockpit.mcs.home.arpa {
	tls internal
	reverse_proxy 127.0.0.1:9090
}

# Root CA download, plain HTTP so new devices can fetch it before they trust the CA
http://certs.mcs.home.arpa {
	root * /var/lib/caddy/.local/share/caddy/pki/authorities/local
	file_server browse
}
```

---

## 9. Port map (updated)

Replaces the table in PI-SETUP.md section 1. **New** rows are marked.

| Port | Service | Bound to | Name |
| --- | --- | --- | --- |
| 22 | SSH | all | – |
| 53 | dnsmasq (DNS) | all | – |
| 67/udp | dnsmasq (DHCP, show network only) | eth0 | – |
| 80 / 443 | Caddy | all | every name below, plus https://docs.mcs.home.arpa |
| 123/udp | chrony (NTP) | all | – |
| **445** | **Samba** | all | `\\10.102.10.30\Crew` |
| 3000 | Homepage | all (host network) | https://mcs.home.arpa |
| **3001** | **Uptime Kuma** | 127.0.0.1 | https://uptime.mcs.home.arpa |
| **4001** | **Ontime** | all | https://ontime.mcs.home.arpa, http://10.102.10.30:4001 |
| 8000 | Companion | all | https://companion.mcs.home.arpa |
| 8080 | Snipe-IT | 127.0.0.1 | https://snipeit.mcs.home.arpa |
| 8787 | Stage Door | 127.0.0.1 | https://stagedoor.mcs.home.arpa |
| **8888/udp** | **Ontime OSC in** | all | – |
| 9090 | Cockpit | all | https://cockpit.mcs.home.arpa |

Still free and easy to remember for later: 3002–3999, 5000–7999, 8090–8700.

---

## 10. Updating with no internet

Easiest: bring the Pi home (or patch it to the home network), then for each service:

```bash
cd ~/<service> && docker compose pull && docker compose up -d
docker image prune -f
```

(`<service>` = `ontime`, `uptime-kuma`.) Read the release notes before a major-version
jump (Ontime v4 → v5, Uptime Kuma 2 → 3); the image tags here are pinned
to the current major version so `pull` never jumps one by itself.

If the Pi can't leave the hall: on any internet-connected computer with Docker,

```bash
docker pull --platform linux/arm64 getontime/ontime:v4      # repeat for each image you're updating
docker save getontime/ontime:v4 | gzip > ontime.tar.gz
```

copy the `.tar.gz` files over on a stick, then on the Pi:

```bash
gunzip -c ontime.tar.gz | docker load
cd ~/ontime && docker compose up -d
```

Never update on a show week: `docker compose pull` gets whatever is newest.

---

## 11. Troubleshooting

Start with the checks in PI-SETUP.md section 14 (`docker ps -a`, `ss -tlnp`, `curl` the local
port, then the name).

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| Browser keeps asking for the login, or "401" | Wrong password, or the hash in the `login` snippet was pasted wrong | Re-run `caddy hash-password`, paste the new hash, validate and reload Caddy |
| Companion page asks for the login over and over | Browser not sending the login on the websocket (rare) | Use `http://10.102.10.30:8000` on that device |
| Pi slow, `free -h` shows lots of swap in use | A container using far more than its share | `docker stats --no-stream`; restart the culprit; check the RAM table in 0.1 |
| Uptime Kuma pings all red | Container can't ping | It must be `network_mode: host`; `docker exec uptime-kuma ping -c1 10.102.10.10` |
| Ontime timers don't move through the name | Websocket blocked | Caddy handles websockets by default; try `http://10.102.10.30:4001`, check `journalctl -u caddy` |
| Samba "access denied" | No Samba password for that user | `sudo smbpasswd -a mcscrew`; `sudo smbstatus` |
| Mac can't see `Crew` | Old SMB1 browsing | Connect by address (`smb://10.102.10.30/Crew`), not the Network sidebar |
| `mcs-backup` warns about the extras | One copy failed | `sudo /usr/local/sbin/mcs-backup-extras` shows which |
| `caddy validate`: "Wrong argument count or unexpected line ending after '502'" | `handle_errors 502 503 504` (needs Caddy 2.8+), from the old landing-page section | Delete that block: the landing page is gone |
| `caddy validate`: "server block without any key is global configuration, and if used, it must be first" | A bare `{ … }` block isn't the first block | Move it to the very top, or delete it if it only held the old `on_demand_tls` lines |
| `caddy validate`: "unrecognized directive: basic_auth" | Caddy older than 2.8 | Spell it `basicauth` (3.2) |
| Homepage icons blank on the show network | Icons not saved locally, or the volume line missing | `ls ~/homepage/public/icons` (16 files); `docker compose exec homepage ls /app/public/icons`; redo 6.1–6.2 |
| Homepage "Host validation failed" | Opened by a name not in `HOMEPAGE_ALLOWED_HOSTS` | Add it to the list in 6.1, `docker compose up -d` |
| Kit status shows "API error" | No Kuma status page with slug `show` | Make it (7.3) |
| Backstage panel blank | Ontime down, or the iframe uses `http://` on the `https://` dashboard | `docker ps`; `src` must be `https://ontime.mcs.home.arpa/backstage` |
| Homepage still asks for a login | `import login` still in the `mcs.home.arpa` block | Delete it, validate and reload Caddy |

---

## Not on the Pi: Omada and Paperless

Left out to keep the 4 GB Pi comfortable (Omada's Java + MongoDB is ~1.2 GB on its own,
Paperless ~0.6–1.2 GB).

**Switches and access points stay in standalone mode**, set up exactly as in the installation
document. Nothing changes on the show network.

**Omada when you want it:** install TP-Link's free **Omada Software Controller** (Omada Network
Application) on a laptop (Windows, macOS or Linux) and plug it into a CONTROL port, or join
`MCSHall-Show`, with a 10.102.x address (e.g. the installer's address, 10.102.10.99). Use it to
look at the network or update firmware, then close it.

> **Don't adopt the switches or APs into it** unless you mean to manage them from Omada for
> good. Adopting replaces each device's standalone settings (VLANs, port PVIDs, IGMP snooping,
> the `MCSHall-Show` SSID) with whatever the controller pushes, and they then expect the
> controller to be the place they're changed. Standalone, each device keeps its own web page at
> 10.102.10.10 / .11 / .20 / .21, which is what the install document and the Control Room
> Manual describe.

**Paperless:** if scanned paperwork becomes a need, it's a better fit for a machine with more
memory (or a Pi 5 with 8 GB). Until then, attach documents to the asset in Snipe-IT, or keep
them in the Wolfson Drive folders.

