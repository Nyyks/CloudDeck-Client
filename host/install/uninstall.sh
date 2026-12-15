#!/usr/bin/env bash
# Undo host/install/install.sh: Sunshine goes back to the stock RPM exactly as before.
# A copy of this script is kept at /var/opt/clouddeck-client/uninstall.sh (system
# install, run it with sudo) or ~/.local/share/clouddeck-client/uninstall.sh
# (per-user install, run it as yourself).
#
# Usage: [sudo] ./uninstall.sh [--purge] [--no-restart]
#   default  : remove the unit drop-in (stock Sunshine runs again), the agent and the
#              update timer; keep files for reinstall
#   --purge  : also delete the installed files, the install state and the user's
#              ~/.config/clouddeck-client and ~/.local/state/clouddeck-client
set -euo pipefail

UNIT=app-dev.lizardbyte.app.Sunshine.service
PURGE=0
RESTART=1

die() { echo "ERROR: $*" >&2; exit 1; }
info() { echo "==> $*"; }

while [ $# -gt 0 ]; do
    case "$1" in
        --purge) PURGE=1; shift ;;
        --no-restart) RESTART=0; shift ;;
        -h|--help) sed -n '2,11p' "$0"; exit 0 ;;
        *) die "unknown option $1" ;;
    esac
done

if [ "$(id -u)" -eq 0 ]; then
    MODE=system
    BASE=/var/opt/clouddeck-client
    STATE_DIR=/var/lib/clouddeck-client
else
    MODE=user
    BASE="$HOME/.local/share/clouddeck-client"
    STATE_DIR="$HOME/.local/state/clouddeck-client"
fi

TARGET_USER=""
DROPIN=""
if [ -f "$STATE_DIR/install-state" ]; then
    TARGET_USER="$(sed -n 's/^user=//p' "$STATE_DIR/install-state")"
    DROPIN="$(sed -n 's/^dropin=//p' "$STATE_DIR/install-state")"
fi
if [ "$MODE" = user ]; then
    TARGET_USER="$(id -un)"
    TARGET_HOME="$HOME"
else
    [ -n "$TARGET_USER" ] || TARGET_USER="$(getent passwd 1000 | cut -d: -f1)"
    TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
fi
TARGET_UID="$(id -u "$TARGET_USER")"
USER_UNITS="$TARGET_HOME/.config/systemd/user"
[ -n "$DROPIN" ] || DROPIN="$USER_UNITS/$UNIT.d/zz-clouddeck-client.conf"

as_user() {
    if [ "$MODE" = system ]; then
        runuser -u "$TARGET_USER" -- env XDG_RUNTIME_DIR="/run/user/$TARGET_UID" \
            DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$TARGET_UID/bus" "$@"
    else
        env XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$TARGET_UID}" \
            DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-unix:path=/run/user/$TARGET_UID/bus}" "$@"
    fi
}

if [ -e "$DROPIN" ]; then
    BK="$STATE_DIR/backup/uninstall-$(date +%Y%m%d-%H%M%S)"
    mkdir -p "$BK"
    cp -a "$DROPIN" "$BK/" 2>/dev/null || true
    rm -f "$DROPIN"
    rmdir --ignore-fail-on-non-empty "$(dirname "$DROPIN")" 2>/dev/null || true
    info "removed $DROPIN (stock Sunshine will run)"
else
    info "no drop-in found; Sunshine already runs stock"
fi

# Agent and updater units. Stopping the agent detaches every forwarded USB device and
# restores the display mode if a stream changed it. The user units of a per-user
# install are removed by either mode (a system install replaces them).
for u in clouddeck-host-update.timer clouddeck-host-update.service clouddeck-agent.service; do
    if [ -f "$USER_UNITS/$u" ]; then
        as_user systemctl --user disable --now "$u" >/dev/null 2>&1 || true
        rm -f "$USER_UNITS/$u"
        info "stopped and removed the per-user $u"
    fi
done
as_user systemctl --user daemon-reload || true
if [ "$MODE" = system ]; then
    for u in clouddeck-host-update.timer clouddeck-host-update.service clouddeck-agent.service; do
        if [ -f "/etc/systemd/system/$u" ]; then
            systemctl disable --now "$u" >/dev/null 2>&1 || true
            rm -f "/etc/systemd/system/$u"
            info "stopped and removed $u"
        fi
    done
    rm -rf /etc/clouddeck-client
    systemctl daemon-reload
elif [ -f /etc/systemd/system/clouddeck-agent.service ]; then
    echo "NOTE: a system-wide install's agent and update timer are still there; remove them with" >&2
    echo "      sudo /var/opt/clouddeck-client/uninstall.sh" >&2
fi
[ -d "$STATE_DIR" ] && echo "$(date -Is) uninstall mode=$MODE purge=$PURGE" >> "$STATE_DIR/changes.log"

if [ "$PURGE" -eq 1 ]; then
    # Only remove the patched files once nothing runs from them.
    if [ "$RESTART" -eq 0 ] && pgrep -u "$TARGET_UID" -f "^$BASE/" >/dev/null; then
        die "patched Sunshine is still running; rerun without --no-restart to purge"
    fi
fi

if [ "$RESTART" -eq 1 ]; then
    if [ "$PURGE" -eq 1 ]; then
        # Restart now, synchronously, so the files below are no longer in use.
        info "restarting Sunshine onto the stock build now (your stream will drop briefly)"
        as_user systemctl --user restart "$UNIT"
    else
        as_user systemctl --user reset-failed clouddeck-sunshine-revert.service 2>/dev/null || true
        as_user systemd-run --user --unit=clouddeck-sunshine-revert --on-active=15 \
            --description="CloudDeck-Client: switch Sunshine back to stock" \
            systemctl --user restart "$UNIT" >/dev/null
        info "Sunshine restarts onto the stock build in 15 s; your stream will drop briefly."
    fi
fi

if [ "$PURGE" -eq 1 ]; then
    # Sunshine's KWin screen-capture permission files for our builds (per-user installs).
    for f in "$TARGET_HOME"/.local/share/applications/*.kwin*.desktop; do
        [ -f "$f" ] && grep -q "^Exec=$TARGET_HOME/.local/share/clouddeck-client/" "$f" && rm -f "$f"
    done
    rm -rf "$BASE" "$STATE_DIR" "$TARGET_HOME/.local/share/clouddeck-client" \
        "$TARGET_HOME/.config/clouddeck-client" "$TARGET_HOME/.local/state/clouddeck-client"
    info "purged $BASE, $STATE_DIR and the user's clouddeck-client files"
fi
info "done"
