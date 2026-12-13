#!/usr/bin/env bash
# mcs-offline-prep.sh: get mcs-ctrl-pi ready for the offline show network.
# Run ONCE on the Pi while it is still online (as mcsdrama, NOT with sudo):
#   curl -fsSL https://raw.githubusercontent.com/dbwg2009/file-hosting/main/mcs-pi/offline-prep/mcs-offline-prep.sh -o ~/mcs-offline-prep.sh && bash ~/mcs-offline-prep.sh
# Safe to re-run: finished items are skipped. Carries on past failures, prints a summary at the end.
#
# Does:
#   1  APT keeps downloaded .debs; apt full-upgrade
#   2  rpi-eeprom-update -a (bootloader; applied at next reboot)
#   3  Homepage "Poster at Night" steps 2-3 (local fonts/icons, compose volumes + allowed hosts) and Docs folders
#   4  docker compose pull + up -d in every stack under ~, then docker save (gzip) of every image to /srv/images
#   5  Installers library on the Crew share  (/srv/samba/crew/Installers)
#   6  Kit manuals (PDF) on the Crew share   (/srv/samba/crew/Docs/Kit-Manuals)
#   7  Summary + list of manual downloads
#
# Options (environment variables):
#   EOS_MAC=1     also fetch ETCnomad for Mac (~1 GB)
#   SKIP_APT=1 SKIP_EEPROM=1 SKIP_HOMEPAGE=1 SKIP_DOCKER=1 SKIP_INSTALLERS=1 SKIP_DOCS=1
#   HUGE_GB=3     downloads bigger than this many GB are skipped and listed (set ALLOW_HUGE=1 to fetch anyway)

set -u -o pipefail

# ---------------------------------------------------------------- settings
CREW="${CREW:-/srv/samba/crew}"
INST="$CREW/Installers"
KIT="$CREW/Docs/Kit-Manuals"
IMAGES="${IMAGES:-/srv/images}"
HP="$HOME/homepage"
REPO_RAW=https://raw.githubusercontent.com/dbwg2009/file-hosting/main/mcs-pi
NEED_GB=15          # free space wanted on / before starting
HUGE_GB="${HUGE_GB:-3}"
UA="Mozilla/5.0 (X11; Linux aarch64) mcs-offline-prep/1.0"
STAMP=$(date +%F-%H%M)
STATE="$HOME/.local/state/mcs-offline-prep"   # "already downloaded" markers
AH=https://portal.adamhall.com/api/downloadcenter/article/download
XPAGE="https://www.cameolight.com/en/solutions/rental/lighting-control/network-splitter/20892/xnode-4"
LOG="$HOME/mcs-offline-prep-$STAMP.log"

# ---------------------------------------------------------------- logging
exec > >(tee -a "$LOG") 2>&1
declare -a RESULTS=() MANUAL=()
REBOOT=0
c_g=$'\e[32m'; c_r=$'\e[31m'; c_y=$'\e[33m'; c_b=$'\e[1m'; c_0=$'\e[0m'
say()  { printf '%s\n' "$*"; }
hdr()  { printf '\n%s==== %s ====%s\n' "$c_b" "$*" "$c_0"; }
ok()   { RESULTS+=("OK    $*");   printf '%s  OK   %s%s\n' "$c_g" "$*" "$c_0"; }
bad()  { RESULTS+=("FAIL  $*");   printf '%s  FAIL %s%s\n' "$c_r" "$*" "$c_0"; }
skip() { RESULTS+=("SKIP  $*");   printf '%s  SKIP %s%s\n' "$c_y" "$*" "$c_0"; }
manual() { MANUAL+=("$1|$2|$3"); }   # what | page URL | where to put it

if [ "$(id -u)" -eq 0 ]; then
  say "Run this as mcsdrama, not with sudo (it asks for sudo itself)."; exit 1
fi

hdr "mcs-offline-prep  $(date)  log: $LOG"
sudo -v || { say "sudo failed"; exit 1; }
( while true; do sudo -n true 2>/dev/null; sleep 50; kill -0 $$ 2>/dev/null || exit; done ) &
KEEPALIVE=$!
trap 'kill $KEEPALIVE 2>/dev/null' EXIT

if ! curl -fsS -m 15 -o /dev/null https://raw.githubusercontent.com/; then
  say "${c_r}No internet. Run this while the Pi is at home and online.${c_0}"; exit 1
fi

free_gb() { df -BG --output=avail "${1:-/}" | tail -1 | tr -dc 0-9; }
FREE=$(free_gb /)
say "Free space on /: ${FREE} GB"
df -h / /srv 2>/dev/null | sed 's/^/  /'
LOWDISK=0
if [ "${FREE:-0}" -lt "$NEED_GB" ]; then
  LOWDISK=1
  say "${c_y}WARNING: under ${NEED_GB} GB free. Big optional items (Pi OS image, Mac installers) will be skipped.${c_0}"
fi

DOCKER=docker
docker info >/dev/null 2>&1 || DOCKER="sudo docker"

# ---------------------------------------------------------------- download helpers
# size_of URL -> bytes (0 if unknown)
size_of() {
  curl -fsSIL -A "$UA" -m 30 "$1" 2>/dev/null | tr -d '\r' | awk 'tolower($1)=="content-length:"{n=$2} END{print n+0}'
}
# too_big URL LABEL -> returns 0 (true) if over HUGE_GB and not allowed
too_big() {
  local b; b=$(size_of "$1")
  if [ "$b" -gt 0 ]; then say "    size: $(numfmt --to=iec "$b" 2>/dev/null || echo "$b bytes")"; fi
  if [ "${ALLOW_HUGE:-0}" != 1 ] && [ "$b" -gt $((HUGE_GB*1024*1024*1024)) ]; then
    say "${c_y}    HUGE ($(numfmt --to=iec "$b")): skipped. Re-run with ALLOW_HUGE=1 to fetch it.${c_0}"
    return 0
  fi
  return 1
}

# get DIR FILENAME URL PAGE LABEL
#   FILENAME fixed: skipped if present (unless the server has a newer copy: curl -z)
get() {
  local dir="$1" name="$2" url="$3" page="$4" label="$5" f tmp
  mkdir -p "$dir"; f="$dir/$name"; tmp="$f.part"
  say "  - $label"
  if [ -s "$f" ]; then
    if curl -fsSL -A "$UA" --retry 3 -m 3600 -z "$f" -o "$tmp" "$url" 2>/dev/null && [ -s "$tmp" ]; then
      mv -f "$tmp" "$f"; ok "$label (updated: $name)"
    else
      rm -f "$tmp"; ok "$label (already there: $name)"
    fi
    return 0
  fi
  if too_big "$url" "$label"; then skip "$label (huge)"; manual "$label" "$page" "$dir"; return 1; fi
  if curl -fL -A "$UA" --retry 3 --retry-delay 5 -m 5400 --progress-bar -o "$tmp" "$url" && [ -s "$tmp" ]; then
    if head -c 512 "$tmp" | grep -qi '<!doctype html\|<html'; then
      rm -f "$tmp"; bad "$label (got a web page, not a file)"; manual "$label" "$page" "$dir"; return 1
    fi
    mv -f "$tmp" "$f"; ok "$label -> $f"
  else
    rm -f "$tmp"; bad "$label"; manual "$label" "$page" "$dir"; return 1
  fi
}

# getcd DIR KEY URL PAGE LABEL: filename comes from the server (Content-Disposition).
#   KEY marks it done ($STATE/KEY holds the file's path), so a re-run skips it.
getcd() {
  local dir="$1" key="$2" url="$3" page="$4" label="$5" mark tmpd fn ext
  mkdir -p "$dir" "$STATE"; mark="$STATE/$key"
  say "  - $label"
  if [ -s "$mark" ] && [ -s "$(cat "$mark")" ]; then ok "$label (already there: $(basename "$(cat "$mark")"))"; return 0; fi
  if too_big "$url" "$label"; then skip "$label (huge)"; manual "$label" "$page" "$dir"; return 1; fi
  tmpd=$(mktemp -d "$STATE/dl-XXXX")
  if ( cd "$tmpd" && curl -fL -A "$UA" --retry 3 --retry-delay 5 -m 5400 --progress-bar -OJ "$url" ); then
    fn=$(ls -A "$tmpd" | head -1)
    if [ -z "$fn" ] || head -c 512 "$tmpd/$fn" | grep -qi '<!doctype html\|<html'; then
      rm -rf "$tmpd"; bad "$label (no file / got a web page)"; manual "$label" "$page" "$dir"; return 1
    fi
    ext=""
    case "$fn" in DownloadAsset*|*\?*|*.aspx) ext=x;; *.*) ;; *) ext=x;; esac
    if [ -n "$ext" ]; then   # server gave no real file name: name it KEY.<type>
      case "$(file -b --mime-type "$tmpd/$fn" 2>/dev/null)" in
        application/pdf) ext=pdf;; application/zip) ext=zip;; application/x-dosexec|application/vnd.microsoft.portable-executable) ext=exe;;
        application/x-apple-diskimage|application/x-bzip2|application/zlib) ext=dmg;; *) ext=bin;;
      esac
      mv "$tmpd/$fn" "$tmpd/$key.$ext"; fn="$key.$ext"
    fi
    mv -f "$tmpd/$fn" "$dir/$fn"; rm -rf "$tmpd"; printf '%s' "$dir/$fn" > "$mark"
    ok "$label -> $dir/$fn"
  else
    rm -rf "$tmpd"; bad "$label"; manual "$label" "$page" "$dir"; return 1
  fi
}

# gh_assets OWNER/REPO TAGPREFIX REGEX... -> prints "tag<TAB>name<TAB>url" for matching assets of the newest release whose tag starts with TAGPREFIX
gh_assets() {
  local repo="$1" pre="$2"; shift 2
  curl -fsSL -A "$UA" -H 'Accept: application/vnd.github+json' "https://api.github.com/repos/$repo/releases?per_page=30" |
  python3 -c '
import json, re, sys
pre, pats = sys.argv[1], sys.argv[2:]
rels = [r for r in json.load(sys.stdin) if not r.get("draft") and not r.get("prerelease") and r["tag_name"].startswith(pre)]
if not rels: sys.exit(1)
r, hit = rels[0], False
for p in pats:
    for a in r["assets"]:
        if re.search(p, a["name"], re.I):
            print(r["tag_name"], a["name"], a["browser_download_url"], sep="\t"); hit = True; break
sys.exit(0 if hit else 1)
' "$pre" "$@"
}

# scrape PAGE REGEX -> first match of REGEX in the page's HTML (spaces in URLs encoded)
scrape() {
  curl -fsSL -A "$UA" -m 60 "$1" 2>/dev/null | grep -oE "$2" | head -1 | sed 's/ /%20/g'
}

# ================================================================= 1 APT
if [ "${SKIP_APT:-0}" = 1 ]; then skip "apt"; else
hdr "1. APT: keep .debs, full-upgrade"
KEEP=/etc/apt/apt.conf.d/99mcs-keep-debs
if [ "$(cat "$KEEP" 2>/dev/null)" != 'APT::Keep-Downloaded-Packages "true";' ]; then
  echo 'APT::Keep-Downloaded-Packages "true";' | sudo tee "$KEEP" >/dev/null && ok "APT keeps downloaded packages ($KEEP)" || bad "APT keep-packages setting"
else ok "APT keep-packages already set"; fi
CADDY_BEFORE=$(caddy version 2>/dev/null | awk '{print $1}')
if sudo apt-get update; then ok "apt update"; else bad "apt update"; fi
if sudo DEBIAN_FRONTEND=noninteractive apt-get -y -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold full-upgrade; then
  ok "apt full-upgrade"
else bad "apt full-upgrade (see log)"; fi
CADDY_AFTER=$(caddy version 2>/dev/null | awk '{print $1}')
[ "$CADDY_BEFORE" != "$CADDY_AFTER" ] && say "${c_y}  Caddy changed: $CADDY_BEFORE -> $CADDY_AFTER${c_0}"
if [ -f /etc/caddy/Caddyfile ]; then
  if sudo caddy validate --config /etc/caddy/Caddyfile >/dev/null 2>&1; then ok "Caddyfile still valid"; else bad "Caddyfile does NOT validate after upgrade: sudo caddy validate --config /etc/caddy/Caddyfile"; fi
fi
[ -f /var/run/reboot-required ] && REBOOT=1
say "  .debs kept in /var/cache/apt/archives: $(ls /var/cache/apt/archives/*.deb 2>/dev/null | wc -l) files"
fi

# ================================================================= 2 EEPROM
if [ "${SKIP_EEPROM:-0}" = 1 ]; then skip "eeprom"; else
hdr "2. Bootloader EEPROM"
if command -v rpi-eeprom-update >/dev/null; then
  OUT=$(sudo rpi-eeprom-update -a 2>&1); echo "$OUT" | sed 's/^/  /'
  if echo "$OUT" | grep -qi 'reboot'; then REBOOT=1; ok "EEPROM update staged (applies at reboot)"
  elif echo "$OUT" | grep -qi 'up to date\|up-to-date'; then ok "EEPROM already up to date"
  else ok "rpi-eeprom-update ran (check output above)"; fi
else bad "rpi-eeprom-update not found (sudo apt install rpi-eeprom)"; fi
fi

# ================================================================= 3 HOMEPAGE (setup steps 2, 3, 9)
if [ "${SKIP_HOMEPAGE:-0}" = 1 ]; then skip "homepage"; else
hdr "3. Homepage: local fonts/icons, compose, Docs folders"
if [ -d "$HP" ]; then
  mkdir -p "$HP"/public/{icons,fonts,images}
  # step 2: font
  if [ -s "$HP/public/fonts/anton.woff2" ]; then ok "Anton font already there"
  else curl -fsSL -o "$HP/public/fonts/anton.woff2" https://cdn.jsdelivr.net/npm/@fontsource/anton/files/anton-latin-400-normal.woff2 && ok "Anton font" || bad "Anton font"; fi
  # step 2: icons (only the missing ones)
  miss=0
  for n in drama-masks heart-pulse timer-outline format-list-numbered account-supervisor-outline pencil-ruler gesture-tap-button door-open folder-network-outline package-variant-closed console certificate-outline book-open-page-variant-outline floor-plan file-document-outline toolbox-outline; do
    [ -s "$HP/public/icons/$n.svg" ] && continue
    curl -fsSL -o "$HP/public/icons/$n.svg" "https://cdn.jsdelivr.net/npm/@mdi/svg@7.4.47/svg/$n.svg" || { miss=$((miss+1)); say "    FAILED icon $n"; }
  done
  sed -i '/fill=/!s/<path /<path fill="#d4ff00" /' "$HP"/public/icons/*.svg 2>/dev/null
  n=$(ls "$HP"/public/icons/*.svg 2>/dev/null | wc -l)
  [ "$miss" -eq 0 ] && ok "Homepage icons ($n in public/icons, acid green)" || bad "Homepage icons: $miss failed (re-run the script)"
  # step 3: compose volumes + allowed hosts (fixcompose.py only adds what's missing)
  CF=""; for c in compose.yaml compose.yml docker-compose.yml docker-compose.yaml; do [ -f "$HP/$c" ] && CF="$HP/$c" && break; done
  if [ -n "$CF" ] && curl -fsSL -o /tmp/fixcompose.py "$REPO_RAW/homepage/fixcompose.py"; then
    cp "$CF" /tmp/hp-compose.test
    if python3 /tmp/fixcompose.py /tmp/hp-compose.test >/tmp/fixcompose.out 2>&1; then
      if cmp -s "$CF" /tmp/hp-compose.test; then ok "Homepage compose already has the volumes and hosts"
      else cp "$CF" "$CF.bak-$STAMP"; cp /tmp/hp-compose.test "$CF"; ok "Homepage compose updated (backup $CF.bak-$STAMP): $(tr '\n' ' ' </tmp/fixcompose.out)"; fi
    else bad "Homepage compose: $(cat /tmp/fixcompose.out)"; fi
  else bad "Homepage compose (no compose file in $HP, or fixcompose.py download failed)"; fi
else skip "Homepage (no $HP folder)"; fi
# step 9: Docs folders (bookmarks point here)
if [ -d "$CREW" ]; then
  mkdir -p "$CREW"/Docs/{Control-Room-Manual,Lighting-Plot,Install-Manuals,Kit-Manuals} && ok "Docs folders on the Crew share" || bad "Docs folders"
else bad "Crew share $CREW not found (PI-SERVICES-INSTALL 4.1)"; fi
fi

# ================================================================= 4 DOCKER
if [ "${SKIP_DOCKER:-0}" = 1 ]; then skip "docker"; else
hdr "4. Docker: pull, up, save images to $IMAGES"
sudo mkdir -p "$IMAGES" && sudo chown "$(id -un):$(id -gn)" "$IMAGES"
declare -A IMGS=()
STACKS=()
for d in "$HOME"/*/ /opt/*/; do
  for c in compose.yaml compose.yml docker-compose.yml docker-compose.yaml; do
    [ -f "$d$c" ] && { STACKS+=("${d%/}"); break; }
  done
done
say "  Stacks: ${STACKS[*]:-none}"
for s in "${STACKS[@]}"; do
  name=$(basename "$s"); say "  -- $name"
  # keep what runs now as <image>:rollback, in case a new image misbehaves (see summary)
  while read -r i; do
    [ -z "$i" ] && continue
    $DOCKER image inspect "$i" >/dev/null 2>&1 || continue
    n="${i%@*}"; [[ "${n##*/}" == *:* ]] && n="${n%:*}"
    $DOCKER tag "$i" "$n:rollback" 2>/dev/null
  done < <(cd "$s" && $DOCKER compose config --images 2>/dev/null)
  if ( cd "$s" && { $DOCKER compose pull --ignore-buildable 2>/dev/null || $DOCKER compose pull; } ); then ok "pull $name"; else bad "pull $name"; fi
  # base images of locally built services, so they can be rebuilt offline
  while read -r base; do
    [ -z "$base" ] && continue
    $DOCKER pull "$base" >/dev/null && IMGS["$base"]=1 && ok "pull base image $base ($name)" || bad "pull base image $base ($name)"
  done < <(grep -hiE '^\s*FROM\s' "$s"/Dockerfile* "$s"/*/Dockerfile* 2>/dev/null | awk '
      { i=2; while ($i ~ /^--/) i++; img[NR]=$i; for (j=i+1;j<=NF;j++) if (tolower($j)=="as") alias[$(j+1)]=1 }
      END { for (n in img) if (!(img[n] in alias) && img[n] !~ /^\$/ && img[n] != "scratch") print img[n] }' | sort -u)
  if ( cd "$s" && $DOCKER compose up -d ); then ok "up $name"; else bad "up $name"; fi
  while read -r i; do [ -n "$i" ] && IMGS["$i"]=1; done < <(cd "$s" && $DOCKER compose config --images 2>/dev/null)
done
# anything else running
while read -r i; do [ -n "$i" ] && IMGS["$i"]=1; done < <($DOCKER ps --format '{{.Image}}')
say "  Saving ${#IMGS[@]} images (gzip; takes a while)"
GZ=gzip; command -v pigz >/dev/null && GZ=pigz
for i in "${!IMGS[@]}"; do
  id=$($DOCKER image inspect -f '{{.Id}}' "$i" 2>/dev/null) || { bad "save $i (image not on the Pi)"; continue; }
  f="$IMAGES/$(echo "$i" | sed 's#[/:@]#_#g').tar.gz"
  if [ -s "$f" ] && [ "$(cat "$f.id" 2>/dev/null)" = "$id" ]; then ok "image $i (already saved)"; continue; fi
  if $DOCKER save "$i" | $GZ -1 > "$f.part" && [ -s "$f.part" ]; then
    mv -f "$f.part" "$f"; echo "$id" > "$f.id"; echo "$i" > "$f.name"; ok "image $i -> $(du -h "$f" | cut -f1)"
  else rm -f "$f.part"; bad "save $i"; fi
done
cat > "$IMAGES/LOAD-ALL.sh" <<'EOF'
#!/usr/bin/env bash
# Load every saved image back into Docker (offline rebuild). Then: cd ~/<stack> && docker compose up -d
cd "$(dirname "$0")"
for f in *.tar.gz; do echo "loading $f"; gunzip -c "$f" | docker load; done
EOF
chmod +x "$IMAGES/LOAD-ALL.sh"
ok "Images in $IMAGES ($(du -sh "$IMAGES" | cut -f1)); restore with $IMAGES/LOAD-ALL.sh"
# health check
BADC=$($DOCKER ps -a --filter status=exited --filter status=restarting --filter status=dead --format '{{.Names}} ({{.Status}})')
[ -z "$BADC" ] && ok "all containers running" || bad "containers not running: $BADC"
fi

# ================================================================= 5 INSTALLERS
if [ "${SKIP_INSTALLERS:-0}" = 1 ]; then skip "installers"; else
hdr "5. Installers library: $INST"
mkdir -p "$INST"

# --- ETC Eos (Nomad). IDs are ETC's DownloadAsset links for v3.3.11 (Dec 2026).
EOSPAGE=https://www.etcconnect.com/Eos-Software
say " ETC Eos v3.3.11 + fixture library"
getcd "$INST/ETC-Eos" eos-3.3.11-pc   "https://www.etcconnect.com/WorkArea/DownloadAsset.aspx?id=10737522370" "$EOSPAGE" "Eos v3.3.11 for PC (ETCnomad Windows)"
getcd "$INST/ETC-Eos" eos-3.3.11-notes "https://www.etcconnect.com/WorkArea/DownloadAsset.aspx?id=10737522371" "$EOSPAGE" "Eos v3.3.11 release notes"
getcd "$INST/ETC-Eos" eos-fixlib-2611  "https://www.etcconnect.com/WorkArea/DownloadAsset.aspx?id=10737522161" "$EOSPAGE#libraries" "Eos fixture library patch (Nov 2026)"
getcd "$INST/ETC-Eos" eos-fixlib-info  "https://www.etcconnect.com/WorkArea/DownloadAsset.aspx?id=10737522160" "$EOSPAGE#libraries" "Eos fixture library information"
if [ "${EOS_MAC:-0}" = 1 ] && [ "$LOWDISK" = 0 ]; then
  getcd "$INST/ETC-Eos" eos-3.3.11-mac "https://www.etcconnect.com/WorkArea/DownloadAsset.aspx?id=10737522369" "$EOSPAGE" "Eos v3.3.11 ETCnomad Mac"
fi
say "    (If the Nomad runs a different 3.3.x, the matching build is on $EOSPAGE / 'All Eos Family Software Versions'.)"

# --- Behringer WING / Midas DL32: Music Tribe pages are JavaScript-only
say " WING / DL32"
manual "Behringer WING firmware (newest, 3.1.x) + WING Edit for Windows/Mac" "https://www.behringer.com/en/products/0603-AEN  (Downloads -> Firmware / Software)" "$INST/WING"
manual "Midas DL32 firmware" "https://www.midasconsoles.com/en/products/0606-ACR  (Downloads -> Firmware)" "$INST/DL32"
mkdir -p "$INST/WING" "$INST/DL32"

# --- Cameo XNODE 4 (Adam Hall download centre)
say " Cameo XNODE 4"
getcd "$INST/Cameo-XNODE4" xnode4-fw    "$AH/01a02431-ec48-7ea4-bd9d-2646774a63a3" "$XPAGE" "XNODE 4 firmware"
getcd "$INST/Cameo-XNODE4" xnode4-notes "$AH/1e3f6a63-31c6-4ca3-a58f-c5a041d9c99e" "$XPAGE" "XNODE 4 firmware release notes"

# --- TP-Link Omada: newest firmware on the UK download page (fallback: newest known on 13 Dec 2026)
say " TP-Link Omada firmware (check the label: H/W Ver must match the file name)"
omada_fw() {  # model page fallback label
  local page="https://support.omadanetworks.com/uk/download/firmware/$1/" fb="$2" label="$3" url
  url=$(scrape "$page" 'https://static\.tp-link\.com/upload/firmware/[^"<>]+\.zip')
  [ -z "$url" ] && url="$fb"
  get "$INST/Omada" "$(basename "$(printf '%b' "${url//%/\\x}")")" "$url" "$page" "$label"
}
omada_fw sg2008p "https://static.tp-link.com/upload/firmware/2026/202606/20260612/SG2008P(UN)_V3.30_3.30.6%20Build%2020260509.zip" "SG2008P switch firmware"
omada_fw eap610  "https://static.tp-link.com/upload/firmware/2026/202611/20261123/EAP610_V4_1.8.42%20Build%2020261112.zip" "EAP610 access point firmware"
manual "Omada firmware for OLDER hardware versions (only if the label's H/W Ver is not in the downloaded file names)" "https://support.omadanetworks.com/uk/download/firmware/  (pick model + version)" "$INST/Omada"

# --- Companion offline module bundle matching the installed Companion
say " Companion module bundle"
CV=""
for p in /opt/companion/package.json /opt/companion/resources/package.json /usr/local/src/companion/package.json; do
  [ -f "$p" ] && CV=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1])).get("version",""))' "$p" 2>/dev/null) && [ -n "$CV" ] && break
done
[ -z "$CV" ] && [ -f /opt/companion/BUILD ] && CV=$(cut -d- -f1 /opt/companion/BUILD)
CV=${CV#v}; say "    installed Companion: ${CV:-unknown}"
BURL=$(curl -fsSL -A "$UA" "https://api.bitfocus.io/v1/product/companion-offline-module-bundle/packages?branch=stable&limit=100" | python3 -c '
import json, sys
want = sys.argv[1]
pk = [p for p in json.load(sys.stdin)["packages"] if p.get("target") == "generic"]
exact = [p for p in pk if p["version"].lstrip("v") == want]
mm = [p for p in pk if want and p["version"].lstrip("v").split(".")[:2] == want.split(".")[:2]]
print((exact or mm or pk)[0]["uri"])' "$CV" 2>/dev/null)
if [ -n "$BURL" ]; then
  get "$INST/Companion" "$(basename "${BURL%%\?*}")" "$BURL" "https://user.bitfocus.io/download" "Companion offline module bundle (for v${CV:-latest})"
else bad "Companion bundle (API lookup failed)"; manual "Companion offline module bundle for v${CV:-?}" "https://user.bitfocus.io/download" "$INST/Companion"; fi
say "    Import: Companion -> Modules -> Import offline module bundle."

# --- QLab 5
say " QLab"
get "$INST/QLab" QLab.dmg https://qlab.app/downloads/QLab.dmg https://qlab.app/download/ "QLab 5 (latest) for Mac"

# --- Ontime desktop (same major version as the Pi's v4 container)
say " Ontime desktop"
if A=$(gh_assets cpvalente/ontime v4 'win.*\.exe$' 'arm64.*\.dmg$' 'x64.*\.dmg$|intel.*\.dmg$'); then
  while IFS=$'\t' read -r tag name url; do get "$INST/Ontime/$tag" "$name" "$url" https://github.com/cpvalente/ontime/releases "Ontime $tag $name"; done <<<"$A"
else bad "Ontime release lookup"; manual "Ontime desktop v4 (Windows .exe, Mac .dmg)" https://github.com/cpvalente/ontime/releases "$INST/Ontime"; fi

# --- restic.exe for the Nomad backups
say " restic for Windows"
if A=$(gh_assets restic/restic v 'windows_amd64\.zip$'); then
  IFS=$'\t' read -r tag name url <<<"$A"
  RD="$INST/restic/$tag"
  if [ -s "$RD/restic.exe" ]; then ok "restic.exe $tag (already there)"
  elif get "$RD" "$name" "$url" https://github.com/restic/restic/releases "restic $tag zip"; then
    python3 - "$RD/$name" "$RD" <<'EOF' && ok "restic.exe $tag -> $RD/restic.exe (copy to mcs-backup\nomad\tools\)" || bad "unzip restic"
import sys, zipfile, os
z = zipfile.ZipFile(sys.argv[1])
exe = [n for n in z.namelist() if n.endswith(".exe")][0]
open(os.path.join(sys.argv[2], "restic.exe"), "wb").write(z.read(exe))
EOF
  fi
else bad "restic release lookup"; manual "restic.exe (windows_amd64 zip)" https://github.com/restic/restic/releases "$INST/restic"; fi

# --- Raspberry Pi Imager + OS image
say " Raspberry Pi Imager + Raspberry Pi OS Lite 64-bit"
if A=$(gh_assets raspberrypi/rpi-imager v '\.exe$' '\.dmg$'); then
  while IFS=$'\t' read -r tag name url; do get "$INST/Raspberry-Pi" "$name" "$url" https://www.raspberrypi.com/software/ "Raspberry Pi Imager $tag $name"; done <<<"$A"
else
  get "$INST/Raspberry-Pi" imager_latest.exe https://downloads.raspberrypi.com/imager/imager_latest.exe https://www.raspberrypi.com/software/ "Raspberry Pi Imager (Windows)"
fi
if [ "$LOWDISK" = 1 ]; then skip "Pi OS image (low disk)"; manual "Raspberry Pi OS Lite 64-bit image" https://www.raspberrypi.com/software/operating-systems/ "$INST/Raspberry-Pi"
else
  OSURL=$(curl -fsSIL -A "$UA" -o /dev/null -w '%{url_effective}' https://downloads.raspberrypi.com/raspios_lite_arm64_latest)
  if [ -n "$OSURL" ] && [ "${OSURL##*.}" = xz ]; then
    get "$INST/Raspberry-Pi" "$(basename "$OSURL")" "$OSURL" https://www.raspberrypi.com/software/operating-systems/ "Raspberry Pi OS Lite 64-bit image"
    get "$INST/Raspberry-Pi" "$(basename "$OSURL").sha256" "$OSURL.sha256" https://www.raspberrypi.com/software/operating-systems/ "Pi OS image checksum"
  else bad "Pi OS image (couldn't resolve latest)"; manual "Raspberry Pi OS Lite 64-bit image" https://www.raspberrypi.com/software/operating-systems/ "$INST/Raspberry-Pi"; fi
fi
fi

# ================================================================= 6 MANUALS
if [ "${SKIP_DOCS:-0}" = 1 ]; then skip "docs"; else
hdr "6. Kit manuals: $KIT"
mkdir -p "$KIT"
E="https://www.etcconnect.com/WorkArea/DownloadAsset.aspx?id="
getcd "$KIT/ETC-Eos" eos-manual-3.3.10 "${E}10737521785" https://www.etcconnect.com/Eos-Software "ETC Eos Family v3.3.10 user manual"
getcd "$KIT/ETC-Eos" eos-shortcuts     "${E}10737521784" https://www.etcconnect.com/Eos-Software "ETC Eos v3.3.10 keyboard shortcuts"
get "$KIT/Behringer-WING" "WING-manual.pdf" "https://cdn.mediavalet.com/aunsw/musictribe/m6Gtew1v9UCRK22GG4TxhA/3ZFYMKP0sESuAFkHeBx8UA/Original/Manual_WING,%20WING%20RACK,%20WING%20Compact.pdf" "https://www.behringer.com/en/products/0603-AEN" "Behringer WING manual"
manual "Midas DL32 user manual / quick start guide (PDF)" "https://www.midasconsoles.com/en/products/0606-ACR  (Downloads -> Documentation)" "$KIT/Midas-DL32"
mkdir -p "$KIT/Midas-DL32"
getcd "$KIT/Cameo" xnode4-manual  "$AH/3aee9bbb-8d0c-4cd2-a573-0a5409ca2c2b" "${XPAGE:-https://www.cameolight.com}" "Cameo XNODE 4 manual"
getcd "$KIT/Cameo" azors2-manual  "$AH/b8b34fd3-d709-4a00-805a-2d811a839548" https://www.cameolight.com/en/solutions/rental/moving-lights/spot-moving-heads/28489/azor-s2 "Cameo Azor S2 manual"
getcd "$KIT/Cameo" azors2-sheet   "$AH/2d0aedc6-80d4-406f-8057-3ebf71293add" https://www.cameolight.com/en/solutions/rental/moving-lights/spot-moving-heads/28489/azor-s2 "Cameo Azor S2 data sheet"
VL=https://vari-lite.s3.eu-west-1.amazonaws.com
get "$KIT/Zero88-Chilli" chilli-mk1-mk2-operating-manual.pdf "$VL/manuals/chilli-dimmer-operating-manual.pdf" https://vari-lite.com/global/products/chilli-mk1-and-mk2 "Zero88 Chilli (mk1/mk2) manual"
get "$KIT/Zero88-Chilli" chilli-pro-mk3-manual.pdf          "$VL/manuals/chillipro.pdf"                     https://www.vari-lite.com/global/products/chilli-pro-mk3 "Zero88 Chilli Pro (mk3) manual"
get "$KIT/Zero88-Chilli" chilli-2410i-datasheet.pdf         "$VL/datasheets/chilli-2410i-datasheet-06-2012.pdf" https://vari-lite.com/global/products/chilli-mk1-and-mk2 "Zero88 Chilli 2410i datasheet"
get "$KIT/Omada" SG2008P-installation-guide.pdf "https://static.tp-link.com/upload/manual/2025/202511/20251105/7100001764_SG2008P(UN)3.30Multi-model_IG%EF%BC%88NewVI%EF%BC%89.pdf" https://support.omadanetworks.com/uk/product/sg2008p/ "TP-Link SG2008P installation guide"
manual "TP-Link EAP610 installation guide + Omada standalone EAP user guide (PDF)" "https://support.omadanetworks.com/uk/product/eap610/  (Documents)" "$KIT/Omada"
manual "Omada JetStream smart switch user guide (web UI, PDF)" "https://support.omadanetworks.com/uk/product/sg2008p/  (Documents -> User Guide)" "$KIT/Omada"
chmod -R a+rX "$CREW/Docs" 2>/dev/null
fi

# ================================================================= 7 SUMMARY
hdr "7. Summary"
printf '%s\n' "${RESULTS[@]}" | sed 's/^/  /'
nf=$(printf '%s\n' "${RESULTS[@]}" | grep -c '^FAIL' || true)
say ""
say "  Installers: $(du -sh "$INST" 2>/dev/null | cut -f1)   Kit manuals: $(du -sh "$KIT" 2>/dev/null | cut -f1)   Images: $(du -sh "$IMAGES" 2>/dev/null | cut -f1)   Free on /: $(free_gb /) GB"
if [ "${#MANUAL[@]}" -gt 0 ]; then
  MF="$INST/MANUAL-DOWNLOADS.txt"
  { echo "Download these by hand (in a browser), then copy them to the folder shown. Written $(date)."; echo
    for m in "${MANUAL[@]}"; do IFS='|' read -r w p d <<<"$m"; printf -- '- %s\n    page:   %s\n    put in: %s\n\n' "$w" "$p" "$d"; done; } > "$MF" 2>/dev/null
  say ""; say "${c_b}MANUAL DOWNLOADS (also saved to $MF):${c_0}"
  for m in "${MANUAL[@]}"; do IFS='|' read -r w p d <<<"$m"; printf '  - %s\n      %s\n      -> %s\n' "$w" "$p" "$d"; done
  say "  From a laptop: \\\\10.102.10.30\\Crew\\Installers  (smb://10.102.10.30/Crew)"
fi
chmod -R a+rX "$INST" 2>/dev/null
say ""
[ "$nf" -gt 0 ] && say "${c_r}$nf item(s) failed. Re-run the script to retry them (done items are skipped).${c_0}" || say "${c_g}Nothing failed.${c_0}"
if [ "$REBOOT" = 1 ]; then
  say "${c_y}${c_b}REBOOT NEEDED (kernel/firmware/EEPROM). Do it TONIGHT while you can still fix things: sudo reboot${c_0}"
  say "  After the reboot: ls /dev/nvme0n1 && findmnt / (still on the SSD?), docker ps, systemctl is-active caddy smbd companion"
fi
say "If a service misbehaves after its update: edit ~/<stack>/compose.yaml, set image: <image>:rollback, docker compose up -d"
say "Log: $LOG"
cp "$LOG" "$INST/_last-prep.log" 2>/dev/null
