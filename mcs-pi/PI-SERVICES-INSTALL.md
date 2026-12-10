# mcs-ctrl-pi: adding Ontime, Uptime Kuma, single sign-on and Samba

Step-by-step, in "show day first" order. It follows on from
`PI-SETUP.md` (Caddy, dnsmasq, Docker, Homepage …) and the mcs-backup `INSTALL.md`
(restic backups).

Written 10 Dec 2026 against: Ontime v4.16, Uptime Kuma 2.5, Authelia 4.39, LLDAP 0.6.
All have arm64 images.

**Sized for this Pi: 4 GB of RAM, booting from the NVMe SSD.** The Omada controller and
Paperless-ngx were left out on purpose (together they'd need about 2 GB). See
[Not on the Pi](#not-on-the-pi-omada-and-paperless) at the end.

No passwords, keys or tokens are in this file. Where one is needed you either choose it
(`<…>`) or a command makes it straight into a file on the Pi. Put the ones you choose in the
sealed envelope.

## Contents

0. [Before you start](#0-before-you-start)
1. [Ontime (show timer and cue sheet)](#1-ontime)
2. [Uptime Kuma (is everything up?)](#2-uptime-kuma)
3. [Single sign-on: LLDAP + Authelia](#3-single-sign-on-lldap--authelia)
4. [Samba share](#4-samba-share)
5. [Optional: Snipe-IT logins from LLDAP](#5-optional-snipe-it-logins-from-lldap)
6. [Backups for the new services](#6-backups-for-the-new-services)
7. [Homepage tiles](#7-homepage-tiles)
8. [Uptime Kuma monitors for the kit](#8-uptime-kuma-monitors-for-the-kit)
9. [Full Caddyfile](#9-full-caddyfile)
10. [Port map (updated)](#10-port-map-updated)
11. [Updating with no internet](#11-updating-with-no-internet)
12. [Troubleshooting](#12-troubleshooting)

[Not on the Pi: Omada and Paperless](#not-on-the-pi-omada-and-paperless)

### What single sign-on covers (and what it can't)

One LLDAP account per person, and one Authelia login that works across every protected web page.
Two LLDAP groups: **`crew`** (every student) and **`crew-admins`** (you, plus whoever runs the
network).

| Service | How it logs in | Who gets in |
| --- | --- | --- |
| Homepage dashboard | Authelia in front (Caddy `forward_auth`) | crew |
| Uptime Kuma | Authelia in front; Kuma's own login turned off | crew |
| Companion web UI | Authelia in front | crew |
| Cockpit | Authelia in front, **then** the Pi's own login (Cockpit only knows Linux users) | crew-admins |
| Snipe-IT (optional, section 5) | Same username and password via LDAP, but its own login page | crew |
| LLDAP | Its own page; students use it to change their password | everyone (own account only) |
| **Ontime** | **No SSO, on purpose.** Stage displays and the cue sheet must open with no login on show day. Ontime's own PIN locks the editor | anyone on the show network |
| **Stage Door** | **No SSO.** Tablets use the production PIN | tablets |
| **Samba** | **No SSO.** Windows/Mac file sharing can't use Authelia; it has its own accounts | `mcscrew` account |

**Break-glass:** if Authelia is down, everything still works directly by address:
Companion `http://10.102.10.30:8000`, Homepage `http://10.102.10.30:3000`,
Ontime `http://10.102.10.30:4001`. Only the nice
`*.mcs.home.arpa` names sit behind the login.

---

## 0. Before you start

Do sections 0–4 **at home** (192.168.1.111) where the Pi has internet: every image is pulled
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
| LLDAP + Authelia | 0.06 GB | 0.1 GB |
| Samba | 0.03 GB | 0.1 GB |
| **Total** | **~1.3 GB** | **~1.8 GB** |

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

### 0.3 Shared bits

```bash
docker network create mcs-sso                       # LLDAP, Authelia and (optionally) Snipe-IT share this
```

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
# Ontime (show timer and cue sheet). No SSO: displays must open without a login.
ontime.mcs.home.arpa {
	tls internal
	reverse_proxy 127.0.0.1:4001
}
```

Validate and reload Caddy.

### 1.3 Set it up

1. Open https://ontime.mcs.home.arpa/editor.
2. **Settings → App settings:** set a **PIN** for the editor/cue sheet/operator views. Ontime's
   own docs are frank that this is "a basic level of protection": anyone on the network can still
   send it commands. That's acceptable on the air-gapped show network, and it's why the Pi is
   never put on the school network.
3. Build the running order (or import a spreadsheet: **Editor → Import**).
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

### 2.2 Caddy (temporary, without SSO)

```caddy
# Uptime Kuma (status of the kit and the Pi's services)
uptime.mcs.home.arpa {
	tls internal
	reverse_proxy 127.0.0.1:3001
}
```

Validate and reload. Open https://uptime.mcs.home.arpa, pick **SQLite** when asked for the
database, and create an admin account `<your choice>` (keep it for the envelope).
Leave Kuma's own login **on** until section 3.6, when Authelia takes over.

Add the monitors now or later: the full list is in [section 8](#8-uptime-kuma-monitors-for-the-kit).

---

## 3. Single sign-on: LLDAP + Authelia

- **LLDAP** is the list of people and groups (a tiny LDAP server with a web page).
- **Authelia** is the login page at `auth.mcs.home.arpa`. Caddy asks it "is this person logged
  in and allowed here?" before showing a protected site. (It can also be an OIDC "Log in
  with…" provider; nothing on this Pi needs that now.)

Both together use about 60 MB. Authentik would do the same job but wants 1–2 GB, so it's the
wrong fit for a 4 GB Pi.

No email on the show network, so: **password resets are done by a crew-admin in LLDAP**, and
Authelia writes any "email" it would have sent into a file instead.

### 3.1 Folders and secrets

```bash
mkdir -p ~/sso/{authelia,lldap} && cd ~/sso
umask 077
mkdir -p secrets/authelia

# LLDAP: two random secrets, plus the LLDAP admin password you choose (envelope)
read -rsp 'Choose the LLDAP admin password: ' P; echo
{
  echo "LLDAP_JWT_SECRET=$(openssl rand -hex 32)"
  echo "LLDAP_KEY_SEED=$(openssl rand -hex 32)"
  echo "LLDAP_LDAP_USER_PASS=$P"
} > secrets/lldap.env; unset P

# Authelia: three random secrets
for s in JWT_SECRET SESSION_SECRET STORAGE_ENCRYPTION_KEY; do
  openssl rand -hex 64 > secrets/authelia/$s
done
chmod -R go-rwx secrets
umask 022
```

Lose `STORAGE_ENCRYPTION_KEY` and Authelia's database can't be read (users would just re-register
any 2FA). The backups in section 6 include `~/sso/secrets`.

### 3.2 LLDAP

`~/sso/compose.yaml` (start with just LLDAP; Authelia is added in 3.4):

```yaml
services:
  lldap:
    image: lldap/lldap:stable
    container_name: lldap
    restart: unless-stopped
    networks: [mcs-sso]
    ports:
      - "127.0.0.1:17170:17170"   # web UI (through Caddy). LDAP 3890 stays on the mcs-sso network only
    env_file: ./secrets/lldap.env
    environment:
      TZ: Europe/London
      LLDAP_LDAP_BASE_DN: dc=mcs,dc=home,dc=arpa
      LLDAP_HTTP_URL: https://lldap.mcs.home.arpa
    volumes:
      - ./lldap:/data

networks:
  mcs-sso:
    external: true
```

```bash
docker compose up -d lldap
docker logs lldap --tail 20
```

Caddy:

```caddy
# LLDAP: people and groups. Its own login; students use it to change their password.
lldap.mcs.home.arpa {
	tls internal
	reverse_proxy 127.0.0.1:17170
}
```

Validate, reload, then open https://lldap.mcs.home.arpa and log in as `admin` with the password
from 3.1.

1. **Groups → Create:** `crew`, `crew-admins`.
2. **Users → Create** a service account **`authelia`** with a long random password (generate one:
   `openssl rand -base64 30`). Add it to the built-in group **`lldap_strict_readonly`**. Save its
   password straight into the Pi (it isn't needed anywhere else):
   ```bash
   read -rsp 'authelia LDAP password: ' P; echo; printf '%s' "$P" > ~/sso/secrets/authelia/LDAP_PASSWORD; unset P
   chmod 600 ~/sso/secrets/authelia/LDAP_PASSWORD
   ```
3. **Users → Create** yourself, add to `crew` **and** `crew-admins`. LLDAP wants
   an email address even though nothing is ever sent.
4. Create each student: username, first/last name, an email (a school address is fine), a
   temporary password; add to `crew`. Tell them to change it at https://lldap.mcs.home.arpa.
5. A shared **`display`** user in `crew` is handy for the control-room TV showing Uptime Kuma.

### 3.3 Authelia configuration

```bash
nano ~/sso/authelia/configuration.yml
```

`~/sso/authelia/configuration.yml` (no secrets in it: they come from `~/sso/secrets`):

```yaml
# Authelia for mcs.home.arpa. Secrets are passed in as *_FILE environment variables.
theme: auto

server:
  address: 'tcp://:9091/'

log:
  level: info

totp:
  issuer: 'MCS Hall'

authentication_backend:
  password_reset:
    disable: true            # no email here; reset passwords in LLDAP
  ldap:
    implementation: lldap
    address: 'ldap://lldap:3890'
    base_dn: 'dc=mcs,dc=home,dc=arpa'
    user: 'uid=authelia,ou=people,dc=mcs,dc=home,dc=arpa'

access_control:
  default_policy: deny
  rules:
    # Admin-only pages
    - domain:
        - 'cockpit.mcs.home.arpa'
      subject: 'group:crew-admins'
      policy: one_factor
    # Everyone in the crew
    - domain:
        - 'mcs.home.arpa'
        - 'uptime.mcs.home.arpa'
        - 'companion.mcs.home.arpa'
      subject:
        - 'group:crew'
        - 'group:crew-admins'
      policy: one_factor

session:
  cookies:
    - domain: 'mcs.home.arpa'
      authelia_url: 'https://auth.mcs.home.arpa'
      default_redirection_url: 'https://mcs.home.arpa'
  inactivity: '2h'
  expiration: '12h'
  remember_me: '1M'          # "Remember me" keeps a device (e.g. the control-room TV) logged in for a month

regulation:
  max_retries: 5
  find_time: '2m'
  ban_time: '5m'

storage:
  local:
    path: '/config/db.sqlite3'

notifier:
  filesystem:
    filename: '/config/notification.txt'   # "emails" (e.g. 2FA sign-up codes) land here
```

### 3.4 Run Authelia

Add to `~/sso/compose.yaml`, under `services:` next to `lldap`:

```yaml
  authelia:
    image: authelia/authelia:4.39
    container_name: authelia
    restart: unless-stopped
    depends_on: [lldap]
    networks: [mcs-sso]
    ports:
      - "127.0.0.1:9091:9091"
    environment:
      TZ: Europe/London
      AUTHELIA_IDENTITY_VALIDATION_RESET_PASSWORD_JWT_SECRET_FILE: /secrets/JWT_SECRET
      AUTHELIA_SESSION_SECRET_FILE: /secrets/SESSION_SECRET
      AUTHELIA_STORAGE_ENCRYPTION_KEY_FILE: /secrets/STORAGE_ENCRYPTION_KEY
      AUTHELIA_AUTHENTICATION_BACKEND_LDAP_PASSWORD_FILE: /secrets/LDAP_PASSWORD
    volumes:
      - ./authelia:/config
      - ./secrets/authelia:/secrets:ro
```

```bash
cd ~/sso && docker compose up -d
docker logs authelia --tail 30           # wants "Startup complete"; any config error is named here
curl -s http://127.0.0.1:9091/api/health # {"status":"OK"}
```

### 3.5 Caddy: the login page and the `sso` snippet

Put the snippet **at the top** of the Caddyfile (before the first site), and the Authelia site
anywhere:

```caddy
# Ask Authelia before showing a protected site. Use with: import sso
(sso) {
	forward_auth 127.0.0.1:9091 {
		uri /api/authz/forward-auth
		copy_headers Remote-User Remote-Groups Remote-Email Remote-Name
	}
}

# Authelia login page
auth.mcs.home.arpa {
	tls internal
	reverse_proxy 127.0.0.1:9091
}
```

Validate and reload. Open https://auth.mcs.home.arpa and log in as yourself: you should see
"Logged in".

### 3.6 Put the protected sites behind it

Add `import sso` as the **first line inside** each of these site blocks (full versions in
[section 9](#9-full-caddyfile)): `mcs.home.arpa` (Homepage), `uptime.mcs.home.arpa`,
`companion.mcs.home.arpa`, `cockpit.mcs.home.arpa`. Validate and reload.

Test in a private browser window: https://mcs.home.arpa should bounce to the Authelia page and
back after logging in, and https://cockpit.mcs.home.arpa should refuse a `crew`-only user.

Then turn off Uptime Kuma's own login (Authelia is now the lock, and Kuma only listens on
127.0.0.1): **Settings → Security → Disable Auth**, confirm with the admin password.

**Optional, admins only:** change the first rule's `policy` to `two_factor` and register an
authenticator app at https://auth.mcs.home.arpa. The sign-up code arrives in
`~/sso/authelia/notification.txt` (`cat` it) instead of an email. TOTP depends on the clock,
which chrony keeps right.

---

## 4. Samba share

A Windows/Mac network folder on the Pi for moving files between the Nomad, the QLab Mac and
crew laptops, on the show network.

Samba can't use Authelia or LLDAP logins (it needs Windows-style password hashes LLDAP doesn't
keep), so it has **one shared crew account** and your own account.

### 4.1 Install

```bash
sudo apt install -y samba
sudo mkdir -p /srv/samba/crew
sudo chown mcsdrama:mcsdrama /srv/samba/crew
```

Add the shared login (a Linux account that can't log in to the Pi itself), then give it and you
Samba passwords (envelope):

```bash
sudo useradd --system --no-create-home --shell /usr/sbin/nologin mcscrew
sudo smbpasswd -a mcscrew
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

## 5. Optional: Snipe-IT logins from LLDAP

Not true single sign-on (Snipe-IT still shows its own login page), but the **same username and
password**, and leavers are switched off in one place.

1. Put Snipe-IT's app on the SSO network. `~/snipeit/docker-compose.override.yml`:
   ```yaml
   services:
     app:
       networks: [default, mcs-sso]
   networks:
     mcs-sso:
       external: true
   ```
   `cd ~/snipeit && docker compose up -d`
2. In LLDAP, create a service user `snipeit` (random password) in `lldap_strict_readonly`.
3. Snipe-IT → **Admin → Settings → LDAP**:

| Field | Value |
| --- | --- |
| LDAP Integration / Password Sync | on / on |
| LDAP Server | `ldap://lldap:3890` |
| Bind Username | `uid=snipeit,ou=people,dc=mcs,dc=home,dc=arpa` |
| Bind Password | the `snipeit` user's password |
| Base Bind DN | `ou=people,dc=mcs,dc=home,dc=arpa` |
| LDAP Filter | `&(objectClass=person)(memberOf=cn=crew,ou=groups,dc=mcs,dc=home,dc=arpa)` |
| Username Field | `uid` |
| Last Name / First Name / Email | `sn` / `givenname` / `mail` |

Test with **Test LDAP Synchronisation** and **Test LDAP Login**, then **People → LDAP Sync**.
Keep your existing local Snipe-IT admin as the break-glass login. Synced users have no
permissions until you give them a group in Snipe-IT.

---

## 6. Backups for the new services

The hourly `mcs-backup` already snapshots the Pi. Two additions: a small "extras" step that
makes safe copies of the new databases just before each run, and the new folders in
`backup.conf`.

### 6.1 The extras step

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
copy_sqlite authelia.sqlite3 "$H/sso/authelia/db.sqlite3"
copy_sqlite lldap.db         "$H/sso/lldap/users.db"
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

### 6.2 Add the folders to backup.conf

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
  "$PI_HOME/sso/compose.yaml"
  "$PI_HOME/sso/authelia/configuration.yml"
  "$PI_HOME/sso/secrets"                       # inside the encrypted repository only
  "$PI_HOME/snipeit/docker-compose.override.yml"
  /etc/samba/smb.conf
  /var/lib/samba/private                       # Samba accounts (hashed passwords)
  /etc/docker/daemon.json
  /etc/rpi/swap.conf.d                         # swap file setting (0.1)
  /etc/sysctl.d/90-mcs-swap.conf
```

```bash
sudo bash -n /etc/mcs-backup/backup.conf && echo syntax OK
sudo mcs-backup run                              # "skipping … (not there)" only for things you haven't installed
sudo mcs-backup status
```

Live databases (`~/uptime-kuma/data`, `~/sso/lldap`, `~/sso/authelia/db.sqlite3`) are deliberately **not** copied raw: a copy taken while
they're being written can be broken. The safe copies above are what you restore from.

### 6.3 Restoring (short version)

| Service | Restore |
| --- | --- |
| Ontime | Put `ontime/data` back, `docker compose up -d` |
| Uptime Kuma | Stop it, copy `uptime-kuma.db` to `~/uptime-kuma/data/kuma.db`, start it |
| LLDAP / Authelia | Stop `~/sso`, copy `lldap.db` → `~/sso/lldap/users.db`, `authelia.sqlite3` → `~/sso/authelia/db.sqlite3`, put `secrets` back, start |
| Samba | Put `smb.conf` and `/var/lib/samba/private` back, restart `smbd` |

---

## 7. Homepage tiles

Add to `~/homepage/config/services.yaml` (keep the existing groups; this adds to them):

```yaml
- Show control:
    - Ontime:
        href: https://ontime.mcs.home.arpa/editor
        description: Show timer and cue sheet
        siteMonitor: http://127.0.0.1:4001
    - Companion:
        href: https://companion.mcs.home.arpa
        description: Stream Deck / show control
        siteMonitor: http://127.0.0.1:8000
    - Stage Door:
        href: https://stagedoor.mcs.home.arpa
        description: Sign-in and fire register
        siteMonitor: http://127.0.0.1:8787/health

- Network:
    - Uptime Kuma:
        href: https://uptime.mcs.home.arpa
        description: Is everything up?
        siteMonitor: http://127.0.0.1:3001
        widget:
          type: uptimekuma
          url: http://127.0.0.1:3001
          slug: show                 # the status page made in section 8.3
    - Files (Samba):
        href: smb://10.102.10.30/Crew
        description: \\10.102.10.30\Crew, user mcscrew

- Admin:
    - Snipe-IT:
        href: https://snipeit.mcs.home.arpa
        description: Asset tracking
        siteMonitor: http://127.0.0.1:8080
    - Accounts:
        href: https://lldap.mcs.home.arpa
        description: Change your password; admins add crew
        siteMonitor: http://127.0.0.1:17170
    - Cockpit:
        href: https://cockpit.mcs.home.arpa
        description: Pi admin
        siteMonitor: http://127.0.0.1:9090
    - Certificates:
        href: http://certs.mcs.home.arpa
        description: Install root.crt on new devices
```

Homepage reloads `services.yaml` by itself.

---

## 8. Uptime Kuma monitors for the kit

https://uptime.mcs.home.arpa → **Add New Monitor**. Heartbeat 30 s for show kit, 60 s for the
Pi's services; "Retries" 2 so one lost ping doesn't flash red.

### 8.1 Show kit (type **Ping**)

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

### 8.2 Pi services

| Name | Type | Target |
| --- | --- | --- |
| Ontime | HTTP(s) | `http://127.0.0.1:4001` |
| Companion | HTTP(s) | `http://127.0.0.1:8000` |
| Stage Door | HTTP(s) – Keyword | `http://127.0.0.1:8787/health` |
| Snipe-IT | HTTP(s) | `http://127.0.0.1:8080` |
| Homepage | HTTP(s) | `http://127.0.0.1:3000` |
| Cockpit | HTTP(s) | `http://127.0.0.1:9090` |
| Authelia | HTTP(s) – Keyword `OK` | `http://127.0.0.1:9091/api/health` |
| LLDAP | TCP Port | `127.0.0.1` port `17170` |
| Caddy (HTTPS) | TCP Port | `127.0.0.1` port `443` |
| DNS (dnsmasq) | DNS | hostname `snipeit.mcs.home.arpa`, resolver `127.0.0.1`, port 53, record A |
| Time (chrony) | NTP | `127.0.0.1` port 123 |
| Samba | TCP Port | `127.0.0.1` port 445 |
| Nomad backup share | TCP Port | `10.102.100.101` port 445 |

(For Stage Door, set the keyword to whatever `curl -s http://127.0.0.1:8787/health` returns.)

### 8.3 Status page for the control-room screen

**Status Pages → New Status Page**: name `MCS Show Network`, slug **`show`**. Add two groups,
*Show kit* and *Pi services*, with the monitors above. Open
`https://uptime.mcs.home.arpa/status/show` on the control-room TV, log in once as the `display`
user with "Remember me" ticked.

There's no email or phone push on an air-gapped network, so this page (and the Homepage widget)
is how you find out. Kuma 2.5 can't send alerts anywhere offline without another service.

---

## 9. Full Caddyfile

`/etc/caddy/Caddyfile` with everything from PI-SETUP.md plus this guide:

```caddy
# MCS control Pi. Every HTTPS site uses Caddy's own CA (tls internal).

# Ask Authelia before showing a protected site. Use with: import sso
(sso) {
	forward_auth 127.0.0.1:9091 {
		uri /api/authz/forward-auth
		copy_headers Remote-User Remote-Groups Remote-Email Remote-Name
	}
}

# Authelia login page
auth.mcs.home.arpa {
	tls internal
	reverse_proxy 127.0.0.1:9091
}

# LLDAP: people and groups (own login)
lldap.mcs.home.arpa {
	tls internal
	reverse_proxy 127.0.0.1:17170
}

# Dashboard (crew)
mcs.home.arpa {
	tls internal
	import sso
	reverse_proxy 127.0.0.1:3000
}

# Ontime (no SSO: displays must open without a login)
ontime.mcs.home.arpa {
	tls internal
	reverse_proxy 127.0.0.1:4001
}

# Bitfocus Companion (crew): Host and Origin must look local or the /trpc websocket is refused
companion.mcs.home.arpa {
	tls internal
	import sso
	reverse_proxy 127.0.0.1:8000 {
		header_up Host 127.0.0.1:8000
		header_up Origin http://127.0.0.1:8000
	}
}

# Stage Door (no SSO: tablets use the production PIN)
stagedoor.mcs.home.arpa {
	tls internal
	reverse_proxy 127.0.0.1:8787
}

# Uptime Kuma (crew; Kuma's own login is off)
uptime.mcs.home.arpa {
	tls internal
	import sso
	reverse_proxy 127.0.0.1:3001
}

# Snipe-IT (own login, optionally LDAP)
snipeit.mcs.home.arpa {
	tls internal
	reverse_proxy 127.0.0.1:8080
}

# Cockpit (admins, then the Pi's own login); cockpit.conf allows unencrypted from the proxy
cockpit.mcs.home.arpa {
	tls internal
	import sso
	reverse_proxy 127.0.0.1:9090
}

# Root CA download, plain HTTP so new devices can fetch it before they trust the CA
http://certs.mcs.home.arpa {
	root * /var/lib/caddy/.local/share/caddy/pki/authorities/local
	file_server browse
}
```

---

## 10. Port map (updated)

Replaces the table in PI-SETUP.md section 1. **New** rows are marked.

| Port | Service | Bound to | Name |
| --- | --- | --- | --- |
| 22 | SSH | all | – |
| 53 | dnsmasq (DNS) | all | – |
| 67/udp | dnsmasq (DHCP, show network only) | eth0 | – |
| 80 / 443 | Caddy | all | every name below |
| 123/udp | chrony (NTP) | all | – |
| **445** | **Samba** | all | `\\10.102.10.30\Crew` |
| 3000 | Homepage | all (host network) | https://mcs.home.arpa |
| **3001** | **Uptime Kuma** | 127.0.0.1 | https://uptime.mcs.home.arpa |
| **3890** | **LLDAP (LDAP)** | `mcs-sso` Docker network only | – |
| **4001** | **Ontime** | all | https://ontime.mcs.home.arpa, http://10.102.10.30:4001 |
| 8000 | Companion | all | https://companion.mcs.home.arpa |
| 8080 | Snipe-IT | 127.0.0.1 | https://snipeit.mcs.home.arpa |
| 8787 | Stage Door | 127.0.0.1 | https://stagedoor.mcs.home.arpa |
| **8888/udp** | **Ontime OSC in** | all | – |
| 9090 | Cockpit | all | https://cockpit.mcs.home.arpa |
| **9091** | **Authelia** | 127.0.0.1 | https://auth.mcs.home.arpa |
| **17170** | **LLDAP (web)** | 127.0.0.1 | https://lldap.mcs.home.arpa |

Still free and easy to remember for later: 3002–3999, 5000–7999, 8100–8700.

---

## 11. Updating with no internet

Easiest: bring the Pi home (or patch it to the home network), then for each service:

```bash
cd ~/<service> && docker compose pull && docker compose up -d
docker image prune -f
```

(`<service>` = `ontime`, `uptime-kuma`, `sso`.) Read the release notes before a major-version
jump (Ontime v4 → v5, Authelia 4.39 → 4.40, Uptime Kuma 2 → 3); the image tags here are pinned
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

## 12. Troubleshooting

Start with the checks in PI-SETUP.md section 14 (`docker ps -a`, `ss -tlnp`, `curl` the local
port, then the name).

| Symptom | Likely cause | Fix |
| --- | --- | --- |
| Protected page says **401** or a blank page, no redirect to login | Authelia down, or `uri` wrong in the `sso` snippet | `docker logs authelia`; `curl http://127.0.0.1:9091/api/health` |
| Login works but you bounce back to the login page | Cookie domain mismatch, or the device's clock is far out | `session.cookies.domain` must be `mcs.home.arpa`; check the device's time |
| "Unauthorized" after logging in | Your user isn't in the group that rule needs | Add them to `crew` / `crew-admins` in LLDAP; log out and in |
| Authelia won't start: "error loading secret" | A `*_FILE` secret missing or empty | `ls -l ~/sso/secrets/authelia`; recreate the missing one (3.1) |
| Pi slow, `free -h` shows lots of swap in use | A container using far more than its share | `docker stats --no-stream`; restart the culprit; check the RAM table in 0.1 |
| Authelia: LDAP "invalid credentials" | `authelia` LLDAP password and `LDAP_PASSWORD` file differ | Reset it in LLDAP, rewrite the file, `docker compose restart authelia` |
| Uptime Kuma pings all red | Container can't ping | It must be `network_mode: host`; `docker exec uptime-kuma ping -c1 10.102.10.10` |
| Ontime timers don't move through the name | Websocket blocked | Caddy handles websockets by default; try `http://10.102.10.30:4001`, check `journalctl -u caddy` |
| Samba "access denied" | No Samba password for that user | `sudo smbpasswd -a mcscrew`; `sudo smbstatus` |
| Mac can't see `Crew` | Old SMB1 browsing | Connect by address (`smb://10.102.10.30/Crew`), not the Network sidebar |
| `mcs-backup` warns about the extras | One copy failed | `sudo /usr/local/sbin/mcs-backup-extras` shows which |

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

