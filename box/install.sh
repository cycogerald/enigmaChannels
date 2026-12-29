#!/bin/sh
# Installs the channel list updater on an Enigma2 box (run as root on the box).
# Usage: sh install.sh             install or upgrade
#        sh install.sh --remove    remove (keeps config and channel list)
# The check runs 3 minutes after boot and then every 6 hours.
R=${ROOT:-}    # only used for testing
cd "$(dirname "$0")" || exit 1
UNIT=$R/etc/systemd/system/channel-update
INIT=$R/etc/init.d/channel-update

if command -v systemctl >/dev/null 2>&1; then mode=systemd
elif [ -d "$R/etc/init.d" ] && [ -d "$R/etc/rc3.d" ]; then mode=init
else echo "ERROR: neither systemd nor /etc/init.d + /etc/rc3.d found" >&2; exit 1
fi

if [ "${1:-}" = "--remove" ]; then
    if [ $mode = systemd ]; then
        systemctl disable channel-update.timer
        systemctl stop channel-update.timer
        rm -f "$UNIT.service" "$UNIT.timer"
        systemctl daemon-reload
    else
        [ ! -f "$INIT" ] || sh "$INIT" stop
        rm -f "$INIT" "$R/etc/rc3.d/S99channel-update"
    fi
    rm -f "$R/usr/bin/channel-update.sh"
    echo "Removed"
    exit 0
fi

set -e
[ -f "$R/etc/channel-update.conf" ] || cp channel-update.conf "$R/etc/channel-update.conf"
if grep -q '^SOURCES=.*YOUR_' "$R/etc/channel-update.conf"; then
    echo "ERROR: set your GitHub user and repo in /etc/channel-update.conf, then run this again" >&2
    exit 1
fi
cp channel-update.sh "$R/usr/bin/channel-update.sh"
chmod 755 "$R/usr/bin/channel-update.sh"

if [ $mode = systemd ]; then
    cat > "$UNIT.service" <<'U'
[Unit]
Description=Channel list update

[Service]
Type=oneshot
ExecStart=/usr/bin/channel-update.sh
U
    cat > "$UNIT.timer" <<'U'
[Unit]
Description=Regular channel list update

[Timer]
OnBootSec=3min
OnUnitInactiveSec=6h

[Install]
WantedBy=timers.target
U
    systemctl daemon-reload
    systemctl enable channel-update.timer
else
    cat > "$INIT" <<'I'
#!/bin/sh
PID=/var/run/channel-update.pid
running() { [ -f "$PID" ] && grep -q channel-update "/proc/$(cat "$PID")/cmdline" 2>/dev/null; }
case "$1" in
    start)
        running && exit 0
        sh /etc/init.d/channel-update loop </dev/null >/dev/null 2>&1 &
        echo $! > "$PID"
        ;;
    stop)
        running && kill "$(cat "$PID")"
        rm -f "$PID"
        ;;
    loop)
        trap '' HUP
        sleep 180
        while :; do /usr/bin/channel-update.sh; sleep 21600; done
        ;;
    *) echo "Usage: $0 start|stop"; exit 1 ;;
esac
exit 0
I
    chmod 755 "$INIT"
    ln -sf ../init.d/channel-update "$R/etc/rc3.d/S99channel-update"
fi

echo "Installed ($mode). Running the first check now:"
rc=0
"$R/usr/bin/channel-update.sh" || rc=$?
if [ $mode = systemd ]; then systemctl start channel-update.timer; else sh "$INIT" stop; sh "$INIT" start; fi
exit $rc
