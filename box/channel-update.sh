#!/bin/sh
# Channel list updater for Enigma2. Runs on the Dreambox (BusyBox sh).
# Usage: channel-update.sh [--force]
CONF=${CONF:-/etc/channel-update.conf}
E2DIR=/etc/enigma2
TUXDIR=/etc/tuxbox
STATE=/etc/channel-update.version
BACKUP=/etc/channel-update-backup.tar.gz
RELOAD=web
WEBIF=http://127.0.0.1
SOURCES=
[ ! -f "$CONF" ] || . "$CONF"

TMP=/tmp/channel-update.$$
mkdir "$TMP" || exit 1
trap 'rm -rf "$TMP"' EXIT
trap 'exit 1' HUP INT TERM

log() { echo "$*"; logger -t channel-update "$*" 2>/dev/null || true; }
die() { log "ERROR: $*"; exit 1; }

fetch() { # url target
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --connect-timeout 20 --max-time 120 -o "$2" "$1"
    else
        wget -q -O "$2" "$1"
    fi
}

sha256() {
    if command -v sha256sum >/dev/null 2>&1; then
        sha256sum < "$1" | cut -d' ' -f1
    else
        openssl dgst -sha256 < "$1" | sed 's/.* //'
    fi
}

# Prints the channel list files in the current directory
list_files() {
    for f in lamedb lamedb5 bouquets.tv bouquets.radio userbouquet.*.tv userbouquet.*.radio \
             subbouquet.*.tv subbouquet.*.radio blacklist whitelist encoding.conf; do
        [ ! -f "$f" ] || printf '%s\n' "$f"
    done
}

# Transponder lists: satellites.xml, cables.xml, terrestrial.xml, atsc.xml
copy_xml() { # source target
    mkdir -p "$2" || return 1
    for x in "$1"/*.xml; do
        [ ! -f "$x" ] || cp "$x" "$2/" || return 1
    done
}

replace_with() { # source directory
    ( cd "$E2DIR" && list_files | while read -r f; do rm -f "$f"; done )
    ( cd "$1" && list_files | while read -r f; do cp "$f" "$E2DIR/$f" || exit 1; done ) || return 1
    [ ! -d "$1/tuxbox" ] || copy_xml "$1/tuxbox" "$TUXDIR"
}

post() { # url data target
    if command -v curl >/dev/null 2>&1; then
        curl -fsSL --connect-timeout 20 --max-time 120 -d "$2" -o "$3" "$1"
    else
        wget -q -O "$3" --post-data "$2" "$1"
    fi
}

reload_ok() { grep -qi '<e2state>[[:space:]]*true' "$TMP/reload"; }

web_command() { # mode: 0 = channels and bouquets, 3 = transponder lists
    # DreamOS with "extended security": needs a session id and a POST request
    if fetch "$WEBIF/web/session" "$TMP/session" 2>/dev/null; then
        sid=$(sed -n 's|.*<e2sessionid>\([^<]*\)</e2sessionid>.*|\1|p' "$TMP/session")
        if [ -n "$sid" ]; then
            post "$WEBIF/web/servicelistreload" "mode=$1&sessionid=$sid" "$TMP/reload" && reload_ok && return 0
        fi
    fi
    # OpenWebif and older web interfaces
    fetch "$WEBIF/web/servicelistreload?mode=$1" "$TMP/reload" && reload_ok
}

web_reload() {
    if [ -d "$TMP/new/tuxbox" ]; then
        web_command 3 || log "Transponder lists could not be reloaded, they become active after the next restart"
    fi
    web_command 0
}

e2_stop()  { if command -v systemctl >/dev/null 2>&1; then systemctl stop enigma2;  else init 4; sleep 10; fi; }
e2_start() { if command -v systemctl >/dev/null 2>&1; then systemctl start enigma2; else init 3; fi; }

[ -n "$SOURCES" ] || die "SOURCES is not set in $CONF"
[ -d "$E2DIR" ] || die "$E2DIR not found"

current=0
[ ! -f "$STATE" ] || read -r current < "$STATE"
case $current in ''|*[!0-9]*) current=0 ;; esac
[ "$1" != "--force" ] || current=0

# --- Find a new version and download it
ready=
for base in $SOURCES; do
    version= file= sum=
    fetch "$base/latest.txt" "$TMP/latest" || { log "Not reachable: $base"; continue; }
    read -r version file sum < "$TMP/latest"
    case $version in ''|*[!0-9]*) log "Invalid latest.txt: $base"; continue ;; esac
    [ "$file" = "channellist-$version.tar.gz" ] || { log "Invalid latest.txt: $base"; continue; }
    if [ "$version" -le "$current" ]; then
        log "Up to date (version $current)"
        exit 0
    fi
    fetch "$base/$file" "$TMP/list.tar.gz" || { log "Download failed: $base"; continue; }
    [ "$(sha256 "$TMP/list.tar.gz")" = "$sum" ] || { log "Checksum mismatch: $base"; continue; }
    ready=1
    break
done
[ -n "$ready" ] || die "no usable source"

mkdir "$TMP/new" "$TMP/old"
( cd "$TMP/new" && tar -xzf ../list.tar.gz ) || die "cannot unpack the archive"
[ -s "$TMP/new/lamedb" ] && [ -s "$TMP/new/bouquets.tv" ] || die "archive is incomplete"

# --- Backup
( cd "$E2DIR" && list_files | while read -r f; do cp "$f" "$TMP/old/$f" || exit 1; done ) || die "backup failed"
if [ -d "$TUXDIR" ]; then copy_xml "$TUXDIR" "$TMP/old/tuxbox" || die "backup failed"; fi
( cd "$TMP/old" && tar -czf "$BACKUP" . ) || die "backup failed"

# --- Install
# Enigma2 writes lamedb when it stops, so in restart mode copy only after the stop.
ok=
if [ "$RELOAD" = restart ]; then
    e2_stop
    if replace_with "$TMP/new"; then ok=1; else replace_with "$TMP/old"; fi
    e2_start
else
    if ! replace_with "$TMP/new"; then
        log "Copying the new list failed"
    elif web_reload; then
        ok=1
        # Enigma2 reads encoding.conf only when it starts
        if [ -f "$TMP/new/encoding.conf" ] && ! cmp -s "$TMP/new/encoding.conf" "$TMP/old/encoding.conf"; then
            log "Character tables changed, they become active after the next restart"
        fi
    else
        log "Reload through the web interface failed (check WEBIF in $CONF)"
    fi
    if [ -z "$ok" ]; then
        replace_with "$TMP/old"
        web_reload
    fi
fi
[ -n "$ok" ] || die "install failed, old list restored"

echo "$version" > "$STATE"
sync
log "Installed version $version"
