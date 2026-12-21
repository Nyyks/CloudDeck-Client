#!/usr/bin/env bash
# CloudDeck-Client host install for the CloudDeck VM (Bazzite; Fedora 43, or 45 on Pro).
# Idempotent; undo with ./uninstall.sh. Every change is listed in docs/host-changes.md.
#
# Two modes, picked by who runs it:
#   sudo ./install.sh   system-wide, all features (USB passthrough needs root)
#   ./install.sh        per-user, no root needed: everything except USB passthrough
#
# What it does (nothing in the read-only OS image, no rpm-ostree). <base> is
# /var/opt/clouddeck-client (system) or ~/.local/share/clouddeck-client (per-user):
#   <base>/releases/<build>/   patched Sunshine (from the bundle tarball)
#   <base>/sunshine            symlink to the active release
#   <base>/libexec/            sunshine-launch, sunshine-healthcheck, clouddeck-host-update
#   <base>/bin/clouddeck-agent host agent, as a system unit (root) or a user unit
#   ~USER/.config/systemd/user/app-dev.lizardbyte.app.Sunshine.service.d/zz-clouddeck-client.conf
#   clouddeck-host-update.timer  checks for new host bundles (system or user unit)
#   /var/lib/clouddeck-client/ or ~/.local/state/clouddeck-client/: state, log, backups
# Stock Sunshine (/usr/bin/sunshine), its config and pairing state stay untouched.
# The launcher falls back to stock Sunshine automatically if anything is wrong.
#
# Usage: [sudo] ./install.sh [options]
#   --user NAME                 desktop user (system install; default: whoever runs Sunshine)
#   --ignore-version-mismatch   install even though the bundle is built for another
#                               Sunshine version than the VM has, and run it on that
#                               version anyway (without this, you are asked)
#   --no-auto-update            only notify about new host bundles, don't install them
#   --auto-update               install new host bundles automatically (the default)
#   --no-restart                don't restart Sunshine or the agent now; the new build
#                               starts with the next Sunshine start and is checked then
#   --force                     skip the Fedora version and checksum checks, allow a
#                               per-user install next to a system install; implies
#                               --ignore-version-mismatch
#   --auto                      non-interactive (used by the host updater): never ask
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
UNIT=app-dev.lizardbyte.app.Sunshine.service
TARGET_USER=""
FORCE=0
RESTART=1
IGNORE_MISMATCH=0
AUTO=0
AUTO_UPDATE=""
# Test hooks (host/install/tests/test-install.sh); never set in normal use.
OS_RELEASE="${CDC_OS_RELEASE:-/etc/os-release}"
SYSTEM_USER_UNITS="${CDC_SYSTEM_USER_UNITS:-/usr/lib/systemd/user}"
STOCK_ASSETS="${CDC_STOCK_ASSETS:-/usr/share/sunshine}"

die() { echo "ERROR: $*" >&2; exit 1; }
info() { echo "==> $*"; }
warn() { echo "WARNING: $*" >&2; }

while [ $# -gt 0 ]; do
    case "$1" in
        --user) TARGET_USER="$2"; shift 2 ;;
        --force) FORCE=1; IGNORE_MISMATCH=1; shift ;;
        --ignore-version-mismatch) IGNORE_MISMATCH=1; shift ;;
        --no-restart) RESTART=0; shift ;;
        --auto-update) AUTO_UPDATE=1; shift ;;
        --no-auto-update) AUTO_UPDATE=0; shift ;;
        --auto) AUTO=1; shift ;;
        -h|--help) sed -n '2,34p' "$0"; exit 0 ;;
        *) die "unknown option $1" ;;
    esac
done

if [ "$(id -u)" -eq 0 ]; then
    MODE=system
    BASE=/var/opt/clouddeck-client
    STATE_DIR=/var/lib/clouddeck-client
else
    MODE=user
    [ -n "${HOME:-}" ] && [ -d "$HOME" ] || die "HOME is not set"
    BASE="$HOME/.local/share/clouddeck-client"
    STATE_DIR="$HOME/.local/state/clouddeck-client"
fi

# ---------------------------------------------------------------- preflight
# shellcheck disable=SC1090
. "$OS_RELEASE"
[ "${ID:-}" = bazzite ] || [[ " ${ID_LIKE:-} " == *" fedora "* ]] || die "not a Bazzite/Fedora system (ID=${ID:-})"
STOCK_VER="$(rpm -q --qf '%{VERSION}' Sunshine 2>/dev/null)" || die "stock Sunshine RPM not found"
[ -f "$SYSTEM_USER_UNITS/$UNIT" ] || die "Sunshine user unit $UNIT not found"

if [ "$MODE" = system ]; then
    command -v setcap >/dev/null || die "setcap not found"
    if [ -z "$TARGET_USER" ]; then
        TARGET_USER="$(ps -o user= -C sunshine 2>/dev/null | head -n1 | tr -d ' ')"
        [ -n "$TARGET_USER" ] || TARGET_USER="$(getent passwd 1000 | cut -d: -f1)"
    fi
    id "$TARGET_USER" >/dev/null 2>&1 || die "user $TARGET_USER does not exist (use --user)"
    TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
else
    me="$(id -un)"
    [ -z "$TARGET_USER" ] || [ "$TARGET_USER" = "$me" ] ||
        die "--user $TARGET_USER needs root (sudo); without root this installs for you ($me) only"
    TARGET_USER="$me"
    TARGET_HOME="$HOME"
    if [ -f /var/lib/clouddeck-client/install-state ] && [ -d /var/opt/clouddeck-client/sunshine ] && [ "$FORCE" -eq 0 ]; then
        die "a system-wide install exists. Update it with: sudo ./install.sh
       (or remove it first with: sudo /var/opt/clouddeck-client/uninstall.sh). Use --force
       to install per-user anyway; it then takes over Sunshine, the system agent keeps running."
    fi
fi
TARGET_UID="$(id -u "$TARGET_USER")"
TARGET_GROUP="$(id -gn "$TARGET_USER")"
info "$MODE install for $TARGET_USER (uid $TARGET_UID), stock Sunshine $STOCK_VER"

# Files that end up in the user's home: owned by them (only root needs to say so).
own=()
[ "$MODE" = system ] && own=(-o "$TARGET_USER" -g "$TARGET_GROUP")
# Our own files: root-owned in a system install.
root_own=()
[ "$MODE" = system ] && root_own=(-o root -g root)

as_user() {
    if [ "$MODE" = system ]; then
        runuser -u "$TARGET_USER" -- env XDG_RUNTIME_DIR="/run/user/$TARGET_UID" \
            DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$TARGET_UID/bus" "$@"
    else
        env XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-/run/user/$TARGET_UID}" \
            DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-unix:path=/run/user/$TARGET_UID/bus}" "$@"
    fi
}

# ---------------------------------------------------------------- bundle
shopt -s nullglob
tarballs=("$HERE"/clouddeck-sunshine-*.tar.zst)
[ "${#tarballs[@]}" -eq 1 ] || die "expected exactly one clouddeck-sunshine-*.tar.zst next to install.sh, found ${#tarballs[@]}"
TARBALL="${tarballs[0]}"
NAME="$(basename "$TARBALL" .tar.zst)"
if [ -f "$TARBALL.sha256" ]; then
    (cd "$HERE" && sha256sum -c --quiet "$(basename "$TARBALL").sha256") || die "checksum mismatch for $TARBALL"
else
    [ "$FORCE" -eq 1 ] || die "missing $TARBALL.sha256 (use --force to skip)"
fi
BUNDLE_NAME="$(basename "$HERE")"
BUNDLE_RELEASE=""
if [ -f "$HERE/BUNDLE-INFO" ]; then
    BUNDLE_NAME="$(sed -n 's/^bundle=//p' "$HERE/BUNDLE-INFO")"
    BUNDLE_RELEASE="$(sed -n 's/^release=//p' "$HERE/BUNDLE-INFO")"
fi
info "bundle: $NAME${BUNDLE_RELEASE:+ (release $BUNDLE_RELEASE)}"

# Each bundle is built for one Fedora version (-fc<version>- in its name): the patched
# Sunshine links against that version's libraries.
BUNDLE_FC="$(sed -n 's/.*-fc\([0-9][0-9]*\)-[^-]*$/\1/p' <<<"$NAME")"
BUNDLE_FC="${BUNDLE_FC:-43}"
if [ "${VERSION_ID:-}" != "$BUNDLE_FC" ]; then
    if [ "$FORCE" -eq 1 ]; then
        warn "this bundle is built for Fedora $BUNDLE_FC, this CloudDeck runs Fedora ${VERSION_ID:-?}; installing anyway
       (--force). If its Sunshine can't start here, the launcher falls back to stock Sunshine."
    else
        die "this bundle is built for Fedora $BUNDLE_FC, but this CloudDeck runs Fedora ${VERSION_ID:-?}.
       Download the bundle whose name ends in -fc${VERSION_ID:-?}-x86_64.tar.gz from the latest release
       (use --force to install this one anyway)."
    fi
fi

BUILD_INFO="$(tar --zstd -xOf "$TARBALL" var/opt/clouddeck-client/sunshine/BUILD-INFO 2>/dev/null)" ||
    die "tarball has no BUILD-INFO"
BUILT_FOR="$(sed -n 's/^upstream_tag=v\{0,1\}//p' <<<"$BUILD_INFO")"
if [ "$MODE" = user ] && ! grep -qx 'assets=relative' <<<"$BUILD_INFO"; then
    die "this bundle's Sunshine build only runs from /var/opt: it's from before CloudDeck-Client
       1.3.0. Download the host bundle from the latest release, or install this one with sudo."
fi

# ---------------------------------------------------------------- version check
# The patched build should match the image's Sunshine exactly. If it doesn't, say so,
# and let the user decide: the answer is stored per release and per Sunshine version
# (<release>/ALLOW-STOCK-VERSION), so the launcher runs the build on exactly this
# version, and goes back to stock if the image's Sunshine changes again.
ALLOW_STOCK=""
if [ "$BUILT_FOR" != "$STOCK_VER" ]; then
    echo "ERROR: version mismatch: this bundle is built for Sunshine $BUILT_FOR, but this CloudDeck has Sunshine $STOCK_VER." >&2
    echo "       Look for a bundle built for $STOCK_VER in the releases. A build for another version may" >&2
    echo "       not work; if it doesn't serve, the launcher falls back to stock Sunshine on its own." >&2
    if [ "$IGNORE_MISMATCH" -eq 1 ]; then
        echo "       Ignoring the mismatch as requested." >&2
    elif [ "$AUTO" -eq 0 ] && [ -t 0 ]; then
        read -r -p "Install anyway and run this build on Sunshine $STOCK_VER? [y/N] " answer
        case "$answer" in
            y|Y|yes|Yes|YES) ;;
            *) die "not installed (version mismatch)" ;;
        esac
    else
        die "not installed (version mismatch). Rerun with --ignore-version-mismatch to install anyway."
    fi
    ALLOW_STOCK="$STOCK_VER"
fi

# ---------------------------------------------------------------- stage release
REL="$BASE/releases/$NAME"
# A rebuild of the same Sunshine version and patches has the same name (e.g. built
# against other libraries). Keep it apart, so the folder a running Sunshine uses is
# never replaced under it; the updater prunes the old one later.
if [ -d "$REL" ] && [ "$(cat "$REL/BUILD-INFO" 2>/dev/null)" != "$BUILD_INFO" ]; then
    REL="$REL-$(sha256sum <<<"$BUILD_INFO" | cut -c1-8)"
    info "another build of $NAME is installed; this one goes to $(basename "$REL")"
fi
TS="$(date +%Y%m%d-%H%M%S)"
BACKUP="$STATE_DIR/backup/$TS"
mkdir -p "$BASE/releases" "$BASE/libexec" "$STATE_DIR"
changed=0
release_changed=0

if [ -d "$REL" ]; then
    info "release already present: $REL"
else
    tmp="$(mktemp -d "$BASE/releases/.tmp.XXXXXX")"
    tar --zstd -xf "$TARBALL" -C "$tmp" --no-same-owner
    src="$tmp/var/opt/clouddeck-client/sunshine"
    [ -x "$src/bin/sunshine" ] || { rm -rf "$tmp"; die "tarball has no bin/sunshine"; }
    mv "$src" "$REL"
    rm -rf "$tmp"
    changed=1
    info "extracted to $REL"
fi

if [ -n "$ALLOW_STOCK" ]; then
    if [ "$(cat "$REL/ALLOW-STOCK-VERSION" 2>/dev/null)" != "$ALLOW_STOCK" ]; then
        echo "$ALLOW_STOCK" > "$REL/ALLOW-STOCK-VERSION"
        changed=1
    fi
    echo "WARNING: the patched build will run on Sunshine $ALLOW_STOCK although it is built for $BUILT_FOR." >&2
elif [ -e "$REL/ALLOW-STOCK-VERSION" ]; then
    rm -f "$REL/ALLOW-STOCK-VERSION"
fi

missing="$(ldd "$REL/bin/sunshine" 2>&1 | grep -E 'not found' || true)"
if [ -n "$missing" ]; then
    echo "$missing" >&2
    # Don't leave a build behind that can't run here (unless it's the active one).
    if [ "$changed" -eq 1 ] && [ "$(readlink -f "$BASE/sunshine" 2>/dev/null)" != "$(readlink -f "$REL")" ]; then
        rm -rf -- "$REL"
    fi
    die "patched Sunshine is missing the libraries above on this host"
fi

if [ "$MODE" = system ]; then
    # Same file capabilities as the stock binary (KMS capture needs CAP_SYS_ADMIN).
    setcap cap_sys_admin,cap_sys_nice=p "$REL/bin/sunshine"
    getcap "$REL/bin/sunshine" | grep -q cap_sys_admin || die "setcap failed"
fi

# Use CloudDeck's defaults, not upstream's. Sunshine copies <assets>/apps.json into
# ~/.config/sunshine when that file is missing (CloudDeck recreates it at boot), and
# CloudDeck's image ships its own defaults there (the "CloudDeck" app). Symlink every
# top-level default file our build shares with the stock assets, so the patched build
# always uses the stock version, including after CloudDeck image updates.
if [ -d "$STOCK_ASSETS" ]; then
    for f in "$REL/share/sunshine"/*; do
        name="$(basename "$f")"
        [ -f "$STOCK_ASSETS/$name" ] || continue
        [ -L "$f" ] && continue
        [ -f "$f" ] || continue
        mv "$f" "$f.upstream"
        ln -s "$STOCK_ASSETS/$name" "$f"
        info "defaults: $name -> $STOCK_ASSETS/$name"
    done
fi

# Repair: if the user's apps.json is exactly upstream's default (written by an earlier
# install of ours), put CloudDeck's default back. A customized file is never touched.
USER_APPS="$TARGET_HOME/.config/sunshine/apps.json"
if [ -f "$USER_APPS" ] && [ -f "$REL/share/sunshine/apps.json.upstream" ] && [ -f "$STOCK_ASSETS/apps.json" ] &&
   cmp -s "$USER_APPS" "$REL/share/sunshine/apps.json.upstream"; then
    mkdir -p "$BACKUP"; cp -a "$USER_APPS" "$BACKUP/apps.json.user"
    install -m 0644 "${own[@]}" "$STOCK_ASSETS/apps.json" "$USER_APPS"
    changed=1
    info "restored CloudDeck's apps.json (upstream default backed up to $BACKUP/)"
fi

# Activate release (atomic symlink swap).
if [ "$(readlink "$BASE/sunshine" 2>/dev/null)" != "$REL" ]; then
    ln -sfn "$REL" "$BASE/.sunshine.new" && mv -Tf "$BASE/.sunshine.new" "$BASE/sunshine"
    changed=1
    release_changed=1
    info "active release -> $REL"
fi

for f in sunshine-launch sunshine-healthcheck clouddeck-host-update; do
    if ! cmp -s "$HERE/files/$f" "$BASE/libexec/$f"; then
        install -m 0755 "${root_own[@]}" "$HERE/files/$f" "$BASE/libexec/$f"
        changed=1
    fi
done
echo "$MODE" > "$BASE/MODE"
if [ -f "$HERE/BUNDLE-INFO" ]; then
    install -m 0644 "${root_own[@]}" "$HERE/BUNDLE-INFO" "$BASE/BUNDLE-INFO"
fi
# Keep a copy of the uninstaller on the host so removal never needs the bundle.
install -m 0755 "${root_own[@]}" "$HERE/uninstall.sh" "$BASE/uninstall.sh"

# Unit files: system units in /etc (system install) or user units in the user's
# ~/.config/systemd/user (per-user install). Sets unit_changed=1 if it changed.
USER_UNITS="$TARGET_HOME/.config/systemd/user"
install_unit() { # <source> <name>
    local dir=/etc/systemd/system
    [ "$MODE" = user ] && dir="$USER_UNITS"
    if ! cmp -s "$1" "$dir/$2"; then
        mkdir -p "$dir"
        install -m 0644 "$1" "$dir/$2"
        unit_changed=1
    fi
}
sysctl_() { # systemctl for this mode's units
    if [ "$MODE" = system ]; then systemctl "$@"; else as_user systemctl --user "$@"; fi
}

# ---------------------------------------------------------------- host agent
# Optional in the bundle: older bundles have no agent.
if [ -f "$HERE/clouddeck-agent" ]; then
    unit_changed=0
    install -d -m 0755 "$BASE/bin"
    if ! cmp -s "$HERE/clouddeck-agent" "$BASE/bin/clouddeck-agent"; then
        install -m 0755 "${root_own[@]}" "$HERE/clouddeck-agent" "$BASE/bin/clouddeck-agent"
        unit_changed=1
    fi
    if [ "$MODE" = system ]; then
        install -d -m 0755 /etc/clouddeck-client
        env_line="$(printf 'CDC_SOCKET_GROUP=%s\nCDC_DESKTOP_USER=%s' "$TARGET_GROUP" "$TARGET_USER")"
        if [ "$(cat /etc/clouddeck-client/agent.env 2>/dev/null)" != "$env_line" ]; then
            echo "$env_line" > /etc/clouddeck-client/agent.env
            unit_changed=1
        fi
        install_unit "$HERE/files/clouddeck-agent.service" clouddeck-agent.service
    else
        install_unit "$HERE/files/user/clouddeck-agent.service" clouddeck-agent.service
    fi
    sysctl_ daemon-reload
    sysctl_ enable clouddeck-agent.service >/dev/null 2>&1 || true
    if ! sysctl_ is-active --quiet clouddeck-agent.service; then
        sysctl_ restart clouddeck-agent.service || true
        changed=1
    elif [ "$unit_changed" -eq 1 ]; then
        if [ "$RESTART" -eq 1 ]; then
            # Restarting detaches any forwarded USB devices; clients reattach.
            sysctl_ restart clouddeck-agent.service || true
            changed=1
        else
            info "host agent updated; the new one starts with the next boot (--no-restart)"
        fi
    fi
    sleep 1
    if sysctl_ is-active --quiet clouddeck-agent.service; then
        info "host agent running"
    elif [ "$MODE" = system ]; then
        echo "WARNING: clouddeck-agent failed to start: journalctl -u clouddeck-agent -b" >&2
    else
        echo "WARNING: clouddeck-agent failed to start: journalctl --user -u clouddeck-agent -b" >&2
    fi
fi

# ---------------------------------------------------------------- updates
# clouddeck-host-update.timer: checks for a newer bundle for this VM's Sunshine and
# installs it (or only notifies, with --no-auto-update). The setting survives updates.
if [ -n "$AUTO_UPDATE" ] || [ ! -f "$STATE_DIR/update.conf" ]; then
    echo "auto_update=${AUTO_UPDATE:-1}" > "$STATE_DIR/update.conf"
fi
unit_changed=0
if [ "$MODE" = system ]; then
    install_unit "$HERE/files/clouddeck-host-update.service" clouddeck-host-update.service
else
    install_unit "$HERE/files/user/clouddeck-host-update.service" clouddeck-host-update.service
fi
install_unit "$HERE/files/clouddeck-host-update.timer" clouddeck-host-update.timer
[ "$unit_changed" -eq 1 ] && sysctl_ daemon-reload
if sysctl_ enable --now clouddeck-host-update.timer >/dev/null 2>&1; then
    if grep -qx 'auto_update=0' "$STATE_DIR/update.conf"; then
        info "update check on (notify only: new host bundles are not installed automatically)"
    else
        info "automatic updates on (clouddeck-host-update.timer)"
    fi
else
    echo "WARNING: could not enable clouddeck-host-update.timer; no automatic update checks" >&2
fi

# ---------------------------------------------------------------- user unit drop-in
DROPDIR="$USER_UNITS/$UNIT.d"
DROPIN="$DROPDIR/zz-clouddeck-client.conf"
DROPSRC="$HERE/files/zz-clouddeck-client.conf"
[ "$MODE" = user ] && DROPSRC="$HERE/files/user/zz-clouddeck-client.conf"
if ! cmp -s "$DROPSRC" "$DROPIN"; then
    if [ -e "$DROPIN" ]; then
        mkdir -p "$BACKUP"; cp -a "$DROPIN" "$BACKUP/"
        info "backed up existing drop-in to $BACKUP/"
    fi
    install -d "${own[@]}" "$TARGET_HOME/.config/systemd" "$USER_UNITS" "$DROPDIR"
    install -m 0644 "${own[@]}" "$DROPSRC" "$DROPIN"
    changed=1
    info "installed $DROPIN"
fi

# A system install takes over from an earlier per-user one: stop its user units
# (the system agent and updater replace them). Its files stay until it is uninstalled.
if [ "$MODE" = system ]; then
    for u in clouddeck-agent.service clouddeck-host-update.timer; do
        if [ -f "$USER_UNITS/$u" ]; then
            as_user systemctl --user disable --now "$u" >/dev/null 2>&1 || true
            rm -f "$USER_UNITS/$u" "$USER_UNITS/${u%.timer}.service"
            info "stopped the per-user $u (replaced by the system install)"
        fi
    done
fi

# ---------------------------------------------------------------- record state
cat > "$STATE_DIR/install-state" <<EOF
installed_at=$(date -Is)
mode=$MODE
release=$NAME
bundle=$BUNDLE_NAME
bundle_release=$BUNDLE_RELEASE
user=$TARGET_USER
dropin=$DROPIN
stock_sunshine=$STOCK_VER
built_for=$BUILT_FOR
allow_stock_version=$ALLOW_STOCK
EOF
echo "$(date -Is) install $NAME mode=$MODE user=$TARGET_USER changed=$changed${ALLOW_STOCK:+ version-mismatch-ignored=$ALLOW_STOCK}" >> "$STATE_DIR/changes.log"

# ---------------------------------------------------------------- switch over
as_user systemctl --user daemon-reload
CFG="$TARGET_HOME/.config/clouddeck-client"
if [ "$RESTART" -eq 0 ]; then
    if [ "$changed" -eq 1 ]; then
        # The next Sunshine start runs the new build; sunshine-launch then checks it.
        install -d -m 0755 "${own[@]}" "$CFG"
        # A new release gets its chance even if the previous one was disabled (like
        # the health check does on a normal install).
        [ "$release_changed" -eq 0 ] || rm -f "$CFG/sunshine-disabled"
        touch "$CFG/pending-healthcheck"
        [ "$MODE" = system ] && chown "$TARGET_USER:$TARGET_GROUP" "$CFG/pending-healthcheck"
    fi
    info "done. Sunshine was NOT restarted (--no-restart); it switches on its next start."
    exit 0
fi
if [ "$changed" -eq 0 ] && pgrep -u "$TARGET_UID" -f "^$BASE/sunshine/bin/sunshine" >/dev/null; then
    info "already installed and running the patched build; nothing to do."
    exit 0
fi

rm -f "$CFG/pending-healthcheck"
as_user systemctl --user reset-failed clouddeck-sunshine-switch.service 2>/dev/null || true
as_user systemd-run --user --unit=clouddeck-sunshine-switch --on-active=15 \
    --description="CloudDeck-Client: switch Sunshine to the patched build" \
    "$BASE/libexec/sunshine-healthcheck" >/dev/null

extra=""
if [ "$MODE" = user ]; then
    extra="
    Per-user install (no root): everything works except USB passthrough, which
    needs the system-wide install (sudo ./install.sh). Sunshine captures the
    screen through KWin here instead of KMS."
fi
cat <<EOF

==> Installed. In 15 seconds Sunshine restarts onto the patched build.
    YOUR STREAM WILL DROP for a few seconds. Reconnect afterwards.
    If the patched build isn't serving within 45 s, it falls back to stock Sunshine on its own.
$extra
    Check the result after reconnecting:
      cat ~/.config/clouddeck-client/last-healthcheck
      journalctl --user -u $UNIT -b | grep clouddeck-client
EOF
