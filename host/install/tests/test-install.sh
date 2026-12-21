#!/usr/bin/env bash
# End-to-end test of the per-user install (no root): make-bundle.sh, install.sh,
# the host updater (clouddeck-host-update) and uninstall.sh, with stub system tools
# (rpm, systemctl, systemd-run, journalctl) and a fake Sunshine build.
# Run as a normal user: bash host/install/tests/test-install.sh
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
SRC="$(cd "$HERE/.." && pwd)"
[ "$(id -u)" -ne 0 ] || { echo "run this as a non-root user (it tests the per-user install)"; exit 1; }
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fails=0
check() { # description, command...
    local d="$1"; shift
    if "$@"; then echo "ok   - $d"; else echo "FAIL - $d"; fails=$((fails + 1)); fi
}
has() { grep -q -- "$2" "$1" 2>/dev/null; }

# ---------------------------------------------------------------- fixtures
export HOME="$T/home"
mkdir -p "$HOME" "$T/stubs" "$T/sys/units" "$T/sys/assets" "$T/dl" "$T/bundles"
printf 'ID=bazzite\nID_LIKE="fedora"\nVERSION_ID=43\n' > "$T/sys/os-release"
touch "$T/sys/units/app-dev.lizardbyte.app.Sunshine.service"
echo '{"apps":[{"name":"CloudDeck"}]}' > "$T/sys/assets/apps.json"
cat > "$T/stubs/rpm" <<'EOF'
#!/bin/sh
[ -n "$TEST_STOCK" ] && printf '%s' "$TEST_STOCK"
EOF
cat > "$T/stubs/systemctl" <<EOF
#!/bin/sh
echo "\$*" >> "$T/systemctl.log"
exit 0
EOF
cat > "$T/stubs/ldd" <<'EOF'
#!/bin/sh
# TEST_LDD: what ldd reports (e.g. a missing library); nothing otherwise.
[ -n "${TEST_LDD:-}" ] && printf '%s\n' "$TEST_LDD"
exit 0
EOF
cat > "$T/stubs/systemd-run" <<EOF
#!/bin/sh
echo "\$*" >> "$T/systemd-run.log"
EOF
cat > "$T/stubs/journalctl" <<'EOF'
#!/bin/sh
printf '%s\n' "${TEST_JOURNAL:-}"
EOF
chmod +x "$T"/stubs/*
export PATH="$T/stubs:$PATH" CDC_OS_RELEASE="$T/sys/os-release" CDC_SYSTEM_USER_UNITS="$T/sys/units" \
    CDC_STOCK_ASSETS="$T/sys/assets" CDC_NO_NOTIFY=1 TEST_STOCK=2026.914.233613

# A fake patched Sunshine build, packed like build.sh, then a bundle by make-bundle.sh.
make_bundle() { # <sunshine-version> <release> [assets-line]
    # BUNDLE_FC: Fedora version (default 43). BUILD_EXTRA: another BUILD-INFO line (a rebuild).
    local ver="$1" rel="$2" assets="${3-assets=relative}" st="$T/stage-$1-$2" name fc="${BUNDLE_FC:-43}"
    name="clouddeck-sunshine-$ver-p2.abcd1234-fc$fc-x86_64"
    rm -rf "$st"; mkdir -p "$st/var/opt/clouddeck-client/sunshine/bin" "$st/var/opt/clouddeck-client/sunshine/share/sunshine"
    printf '#!/bin/sh\necho fake sunshine\n' > "$st/var/opt/clouddeck-client/sunshine/bin/sunshine"
    chmod +x "$st/var/opt/clouddeck-client/sunshine/bin/sunshine"
    echo '{"apps":[{"name":"Desktop"}]}' > "$st/var/opt/clouddeck-client/sunshine/share/sunshine/apps.json"
    printf 'upstream_tag=v%s\npatch_id=abcd1234\n%s\n%s' "$ver" "$assets" "${BUILD_EXTRA:+$BUILD_EXTRA
}" > "$st/var/opt/clouddeck-client/sunshine/BUILD-INFO"
    mkdir -p "$T/build"
    tar --zstd -C "$st" -cf "$T/build/$name.tar.zst" var/opt/clouddeck-client
    (cd "$T/build" && sha256sum "$name.tar.zst" > "$name.tar.zst.sha256")
    printf '#!/bin/sh\nexit 0\n' > "$T/build/clouddeck-agent"; chmod +x "$T/build/clouddeck-agent"
    # Relative paths, as CI passes them.
    (cd "$T" && bash "$SRC/make-bundle.sh" "build/$name.tar.zst" build/clouddeck-agent "bundles/$rel" "$rel" >/dev/null)
    rm -f "$T/build/$name.tar.zst" "$T/build/$name.tar.zst.sha256"
    BUNDLE_TGZ="$T/bundles/$rel/clouddeck-host-$ver-p2.abcd1234-fc$fc-x86_64.tar.gz"
    rm -rf "$T/x"; mkdir -p "$T/x"
    tar -xzf "$BUNDLE_TGZ" -C "$T/x"
    BUNDLE_DIR="$(find "$T/x" -mindepth 1 -maxdepth 1 -type d)"
}
reset_logs() { rm -f "$T/systemctl.log" "$T/systemd-run.log"; }
BASE="$HOME/.local/share/clouddeck-client"
STATE="$HOME/.local/state/clouddeck-client"
UNITS="$HOME/.config/systemd/user"
DROPIN="$UNITS/app-dev.lizardbyte.app.Sunshine.service.d/zz-clouddeck-client.conf"

# ---------------------------------------------------------------- install (matching version)
make_bundle 2026.914.233613 v9.9.9
reset_logs
out="$(bash "$BUNDLE_DIR/install.sh" </dev/null 2>&1)" && rc=0 || rc=$?
check "per-user install succeeds" [ "$rc" -eq 0 ]
[ "$rc" -eq 0 ] || echo "$out"
check "bundle carries BUNDLE-INFO with its release" has "$BUNDLE_DIR/BUNDLE-INFO" '^release=v9.9.9$'
check "mode recorded as user" [ "$(cat "$BASE/MODE")" = user ]
check "active release under ~/.local/share" [ "$(readlink "$BASE/sunshine")" = "$BASE/releases/clouddeck-sunshine-2026.914.233613-p2.abcd1234-fc43-x86_64" ]
check "launcher, health check and updater installed" [ -x "$BASE/libexec/sunshine-launch" ] && [ -x "$BASE/libexec/sunshine-healthcheck" ] && [ -x "$BASE/libexec/clouddeck-host-update" ]
check "per-user drop-in points to the per-user launcher" has "$DROPIN" '^ExecStart=%h/.local/share/clouddeck-client/libexec/sunshine-launch$'
check "agent as a user unit, without USB" has "$UNITS/clouddeck-agent.service" '-usb=false'
check "update timer and service as user units" [ -f "$UNITS/clouddeck-host-update.timer" ] && [ -f "$UNITS/clouddeck-host-update.service" ]
check "update timer enabled" has "$T/systemctl.log" 'enable --now clouddeck-host-update.timer'
check "auto-update on by default" has "$STATE/update.conf" '^auto_update=1$'
check "install state: per-user, bundle release" has "$STATE/install-state" '^mode=user$' && has "$STATE/install-state" '^bundle_release=v9.9.9$'
check "defaults link to CloudDeck's stock files" [ "$(readlink "$BASE/sunshine/share/sunshine/apps.json")" = "$T/sys/assets/apps.json" ]
check "switch-over scheduled with the health check" has "$T/systemd-run.log" 'sunshine-healthcheck'
check "no version override for a matching build" [ ! -e "$BASE/sunshine/ALLOW-STOCK-VERSION" ]
check "user is told USB needs the system install" grep -q "USB passthrough" <<<"$out"

# ---------------------------------------------------------------- version mismatch
make_bundle 2026.1215.151033 v9.9.9
prev="$(readlink "$BASE/sunshine")"
out="$(bash "$BUNDLE_DIR/install.sh" </dev/null 2>&1)" && rc=0 || rc=$?
check "mismatch without a terminal is refused" [ "$rc" -ne 0 ]
check "mismatch prints the error" grep -q "ERROR: version mismatch: this bundle is built for Sunshine 2026.1215.151033, but this CloudDeck has Sunshine 2026.914.233613" <<<"$out"
check "refused mismatch changes nothing" [ "$(readlink "$BASE/sunshine")" = "$prev" ]

out="$(bash "$BUNDLE_DIR/install.sh" --ignore-version-mismatch </dev/null 2>&1)" && rc=0 || rc=$?
check "mismatch can be ignored" [ "$rc" -eq 0 ]
check "ignored mismatch still prints the error" grep -q "ERROR: version mismatch" <<<"$out"
check "ignored mismatch is remembered for exactly this version" [ "$(cat "$BASE/sunshine/ALLOW-STOCK-VERSION")" = 2026.914.233613 ]

if command -v script >/dev/null 2>&1; then
    make_bundle 2026.1215.162219 v9.9.9
    out="$(printf 'n\n' | script -qec "bash '$BUNDLE_DIR/install.sh'" /dev/null 2>&1)" || true
    check "asks on a terminal, and 'n' keeps it out" grep -q "Install anyway and run this build on Sunshine 2026.914.233613" <<<"$out"
    check "answer 'n' changes nothing" [ ! -d "$BASE/releases/clouddeck-sunshine-2026.1215.162219-p2.abcd1234-fc43-x86_64" ]
    out="$(printf 'y\n' | script -qec "bash '$BUNDLE_DIR/install.sh'" /dev/null 2>&1)" || true
    check "answer 'y' installs it" [ "$(cat "$BASE/sunshine/ALLOW-STOCK-VERSION" 2>/dev/null)" = 2026.914.233613 ] &&
        [ "$(readlink "$BASE/sunshine")" = "$BASE/releases/clouddeck-sunshine-2026.1215.162219-p2.abcd1234-fc43-x86_64" ]
fi

make_bundle 2026.914.233613 v9.9.8 ""
out="$(bash "$BUNDLE_DIR/install.sh" </dev/null 2>&1)" && rc=0 || rc=$?
check "per-user install refuses builds with fixed /var/opt assets" [ "$rc" -ne 0 ] && grep -q "only runs from /var/opt" <<<"$out"

# ---------------------------------------------------------------- Fedora version (Pro plans run 45)
printf 'ID=bazzite\nID_LIKE="fedora"\nVERSION_ID=45\n' > "$T/sys/os-release"
active="$(readlink "$BASE/sunshine")"
make_bundle 2026.914.233613 v9.9.9
out="$(bash "$BUNDLE_DIR/install.sh" </dev/null 2>&1)" && rc=0 || rc=$?
check "Fedora 45: a Fedora 43 bundle is refused" [ "$rc" -ne 0 ] && grep -q "built for Fedora 43, but this CloudDeck runs Fedora 45" <<<"$out"
check "the refusal names the bundle to download" grep -q -- "-fc45-x86_64.tar.gz" <<<"$out"
check "the refusal changes nothing" [ "$(readlink "$BASE/sunshine")" = "$active" ]
out="$(bash "$BUNDLE_DIR/install.sh" --force </dev/null 2>&1)" && rc=0 || rc=$?
check "--force installs it anyway, with a warning" [ "$rc" -eq 0 ] && grep -q "WARNING: this bundle is built for Fedora 43" <<<"$out"
BUNDLE_FC=45 make_bundle 2026.914.233613 v9.9.9
out="$(bash "$BUNDLE_DIR/install.sh" </dev/null 2>&1)" && rc=0 || rc=$?
check "Fedora 45: the Fedora 45 bundle installs" [ "$rc" -eq 0 ] &&
    [ "$(readlink "$BASE/sunshine")" = "$BASE/releases/clouddeck-sunshine-2026.914.233613-p2.abcd1234-fc45-x86_64" ]
[ "$rc" -eq 0 ] || echo "$out"

# A rebuild of the same version gets its own folder; the old one stays until pruned.
fc45="$BASE/releases/clouddeck-sunshine-2026.914.233613-p2.abcd1234-fc45-x86_64"
BUNDLE_FC=45 BUILD_EXTRA="built=rebuild" make_bundle 2026.914.233613 v9.9.9
out="$(bash "$BUNDLE_DIR/install.sh" </dev/null 2>&1)" && rc=0 || rc=$?
check "a rebuild with the same name installs" [ "$rc" -eq 0 ] && grep -q "another build of" <<<"$out"
[ "$rc" -eq 0 ] || echo "$out"
check "the rebuild is active, in its own folder" [ "$(readlink "$BASE/sunshine")" != "$fc45" ] &&
    [[ "$(readlink "$BASE/sunshine")" == "$fc45"-???????? ]] && has "$BASE/sunshine/BUILD-INFO" '^built=rebuild$'
check "the earlier build stays (a running Sunshine may use it)" [ -x "$fc45/bin/sunshine" ]

# A build whose libraries the VM lacks is refused, and leaves nothing behind.
active="$(readlink "$BASE/sunshine")"
before="$(find "$BASE/releases" -mindepth 1 -maxdepth 1 | sort)"
BUNDLE_FC=45 BUILD_EXTRA="built=newer-qt" make_bundle 2026.914.233613 v9.9.9
out="$(TEST_LDD="libQt6Core.so.6: version Qt_6.12 not found (required by sunshine)" bash "$BUNDLE_DIR/install.sh" </dev/null 2>&1)" && rc=0 || rc=$?
check "missing libraries: refused" [ "$rc" -ne 0 ] && grep -q "Qt_6.12 not found" <<<"$out"
check "missing libraries: active build unchanged" [ "$(readlink "$BASE/sunshine")" = "$active" ]
check "missing libraries: the unusable build is removed" [ "$(find "$BASE/releases" -mindepth 1 -maxdepth 1 | sort)" = "$before" ]
printf 'ID=bazzite\nID_LIKE="fedora"\nVERSION_ID=43\n' > "$T/sys/os-release"

# back to the matching v9.9.9 build, deferred, notify-only
make_bundle 2026.914.233613 v9.9.9
reset_logs
mkdir -p "$HOME/.config/clouddeck-client"; echo "healthcheck failed" > "$HOME/.config/clouddeck-client/sunshine-disabled"
bash "$BUNDLE_DIR/install.sh" --no-restart --no-auto-update </dev/null >/dev/null 2>&1
check "--no-restart leaves a pending check for the next start" [ -f "$HOME/.config/clouddeck-client/pending-healthcheck" ]
check "--no-restart doesn't switch now" [ ! -e "$T/systemd-run.log" ]
check "a newly activated release clears an old disable flag" [ ! -e "$HOME/.config/clouddeck-client/sunshine-disabled" ]
check "--no-auto-update stored" has "$STATE/update.conf" '^auto_update=0$'
bash "$BUNDLE_DIR/install.sh" --no-restart </dev/null >/dev/null 2>&1
check "the update setting survives a reinstall" has "$STATE/update.conf" '^auto_update=0$'

# ---------------------------------------------------------------- updater
# GitHub's releases list, newest first: a pre-release (skipped), v9.9.10 with
# bundles for two Sunshine versions, the installed v9.9.9.
url() { echo "https://github.com/Nyyks/CloudDeck-Client/releases/download/$1/clouddeck-host-$2-p2.abcd1234-fc43-x86_64.tar.gz"; }
releases() { # <file> <tag:version>...
    local f="$1"; shift
    { echo '['; local first=1 e
      for e in "$@"; do
          [ "$first" -eq 1 ] || echo ','
          first=0
          printf '{"tag_name":"%s","assets":[{"name":"x","browser_download_url": "%s"},{"browser_download_url":"%s.sha256"}]}\n' \
              "${e%%:*}" "$(url "${e%%:*}" "${e#*:}")" "$(url "${e%%:*}" "${e#*:}")"
      done
      echo ']'; } > "$f"
}
releases "$T/rel.json" v9.9.11-beta.1:2026.914.233613 v9.9.10:2026.1215.151033 v9.9.10:2026.914.233613 v9.9.9:2026.914.233613
make_bundle 2026.914.233613 v9.9.10
cp "$BUNDLE_TGZ" "$BUNDLE_TGZ.sha256" "$T/dl/"
UPD="$BASE/libexec/clouddeck-host-update"
export CDC_RELEASES_JSON="$T/rel.json" CDC_DOWNLOAD_DIR="$T/dl"

out="$("$UPD" 2>&1)" || true
check "notify-only: reports the update" grep -q "update available: clouddeck-host-2026.914.233613-p2.abcd1234-fc43-x86_64 (v9.9.10)" <<<"$out"
check "notify-only: installs nothing" has "$STATE/install-state" '^bundle_release=v9.9.9$'
check "notify-only: notifies once" has "$STATE/update.log" 'notify: CloudDeck host update available'

echo auto_update=1 > "$STATE/update.conf"
reset_logs; rm -f "$HOME/.config/clouddeck-client/pending-healthcheck"
echo "# older revision" >> "$BASE/libexec/sunshine-healthcheck"   # the new release brings changed scripts
out="$(TEST_JOURNAL="CLIENT CONNECTED" "$UPD" 2>&1)" && rc=0 || rc=$?
check "auto-update installs the newest release's bundle for this Sunshine" [ "$rc" -eq 0 ] && has "$STATE/install-state" '^bundle_release=v9.9.10$'
[ "$rc" -eq 0 ] || echo "$out"
check "pre-releases are skipped" has "$STATE/install-state" '^bundle=clouddeck-host-2026.914.233613-p2.abcd1234-fc43-x86_64$'
check "during a stream the update waits for the next Sunshine start" [ -f "$HOME/.config/clouddeck-client/pending-healthcheck" ] && [ ! -e "$T/systemd-run.log" ]
check "status file says so" has "$STATE/update-status" 'active from the next Sunshine start'

out="$("$UPD" 2>&1)" || true
check "second run: up to date" grep -q "up to date" <<<"$out"

releases "$T/rel-old.json" v9.9.9:2026.914.233613
out="$(CDC_RELEASES_JSON="$T/rel-old.json" "$UPD" 2>&1)" || true
check "never downgrades to an older release" grep -q "not downgrading" <<<"$out"

out="$(TEST_STOCK=2027.1.1 CDC_STOCK_VERSION=2027.1.1 "$UPD" 2>&1)" || true
check "no bundle for a new Sunshine yet: says so" has "$STATE/update-status" 'no host bundle for Sunshine 2027.1.1'
check "...and tells the user once" has "$STATE/update.log" 'notify: CloudDeck host: waiting for an update'
check "...and installs nothing" has "$STATE/install-state" '^bundle_release=v9.9.10$'

# The VM image moved to Sunshine 2026.1215.151033: the matching bundle installs,
# right away when nobody is streaming.
make_bundle 2026.1215.151033 v9.9.10
cp "$BUNDLE_TGZ" "$BUNDLE_TGZ.sha256" "$T/dl/"
reset_logs
out="$(TEST_STOCK=2026.1215.151033 TEST_JOURNAL="CLIENT DISCONNECTED" "$UPD" 2>&1)" && rc=0 || rc=$?
check "image update: installs the bundle for the new Sunshine" [ "$rc" -eq 0 ] && has "$STATE/install-state" '^stock_sunshine=2026.1215.151033$'
[ "$rc" -eq 0 ] || echo "$out"
check "no stream: switches over right away" has "$T/systemd-run.log" 'sunshine-healthcheck'
check "old releases are pruned (active + one previous kept)" [ "$(find "$BASE/releases" -mindepth 1 -maxdepth 1 -type d | wc -l)" -le 2 ]

echo bad > "$T/dl/$(basename "$BUNDLE_TGZ")"
echo "auto_update=1" > "$STATE/update.conf"
sed -i 's/^bundle_release=.*/bundle_release=v9.9.9/' "$STATE/install-state"
out="$(TEST_STOCK=2026.1215.151033 "$UPD" 2>&1)" && rc=0 || rc=$?
check "a corrupt download is rejected" [ "$rc" -ne 0 ] && grep -q "checksum mismatch" <<<"$out"

# ---------------------------------------------------------------- uninstall
reset_logs
bash "$BASE/uninstall.sh" --purge >/dev/null 2>&1 && rc=0 || rc=$?
check "uninstall --purge succeeds" [ "$rc" -eq 0 ]
check "drop-in removed" [ ! -e "$DROPIN" ]
check "user units removed" [ ! -e "$UNITS/clouddeck-agent.service" ] && [ ! -e "$UNITS/clouddeck-host-update.timer" ]
check "timer and agent stopped" has "$T/systemctl.log" 'disable --now clouddeck-host-update.timer' && has "$T/systemctl.log" 'disable --now clouddeck-agent.service'
check "files and state purged" [ ! -e "$BASE" ] && [ ! -e "$STATE" ]

[ "$fails" -eq 0 ] && echo "all install tests passed" || { echo "$fails install test(s) failed"; exit 1; }
