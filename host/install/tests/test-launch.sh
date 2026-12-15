#!/usr/bin/env bash
# Tests the fail-safe decisions of files/sunshine-launch with stub binaries.
# Run: bash host/install/tests/test-launch.sh
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
LAUNCH="$HERE/../files/sunshine-launch"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT

fails=0
mk_stub() { printf '#!/bin/sh\necho "%s $*"\n' "$2" > "$1"; chmod +x "$1"; }
# The patched stub also reports its working directory (assets are found relative to it).
mk_patched() { printf '#!/bin/sh\necho "PATCHED $*" ; pwd -P > "%s/cwd"; env > "%s/env"\n' "$T" "$T" > "$1"; chmod +x "$1"; }

setup() {
    rm -rf "${T:?}/base" "${T:?}/home" "${T:?}/bin" "$T/cwd" "$T/env" "$T/systemd-run.log"
    mkdir -p "$T/base/releases/r1/bin" "$T/home" "$T/bin"
    ln -s "$T/base/releases/r1" "$T/base/sunshine"
    mk_patched "$T/base/sunshine/bin/sunshine"
    # systemd-run / systemctl stubs: record what the launcher schedules.
    printf '#!/bin/sh\necho "$*" >> "%s/systemd-run.log"\n' "$T" > "$T/bin/systemd-run"
    printf '#!/bin/sh\nexit 0\n' > "$T/bin/systemctl"
    chmod +x "$T/bin/systemd-run" "$T/bin/systemctl"
    mk_stub "$T/stock" STOCK
    printf 'upstream_tag=v2026.914.233613\npatch_id=abcd1234\n' > "$T/base/sunshine/BUILD-INFO"
}

run() { # expected-word  [env...]
    local expect="$1"; shift
    local out want
    # Expected extra arguments: EXTRA if set, else the mode's default capture method.
    want="${EXTRA-$( [ "$expect" = PATCHED ] && [ "$(cat "$T/base/MODE" 2>/dev/null)" != user ] && echo capture=kms || true )}"
    out="$(env -i PATH="$T/bin:$PATH" HOME="$T/home" CDC_BASE="$T/base" CDC_STOCK="$T/stock" "$@" sh "$LAUNCH" --arg 2>/dev/null)"
    if [ "$out" = "$expect --arg${want:+ $want}" ]; then
        echo "ok   - $CASE"
    else
        echo "FAIL - $CASE: expected '$expect --arg${want:+ $want}', got '$out'"; fails=$((fails + 1))
    fi
}

CASE="matching version runs patched build (args passed through)"; setup
run PATCHED CDC_STOCK_VERSION=2026.914.233613

CASE="version mismatch falls back to stock"; setup
run STOCK CDC_STOCK_VERSION=2026.999.000000

CASE="no Sunshine RPM falls back to stock"; setup
run STOCK CDC_STOCK_VERSION=

CASE="disabled flag falls back to stock"; setup
mkdir -p "$T/home/.config/clouddeck-client"; echo "test" > "$T/home/.config/clouddeck-client/sunshine-disabled"
run STOCK CDC_STOCK_VERSION=2026.914.233613

CASE="missing patched binary falls back to stock"; setup
rm "$T/base/sunshine/bin/sunshine"
run STOCK CDC_STOCK_VERSION=2026.914.233613

CASE="missing BUILD-INFO falls back to stock"; setup
rm "$T/base/sunshine/BUILD-INFO"
run STOCK CDC_STOCK_VERSION=2026.914.233613

CASE="crash loop (5th start within 120 s) falls back and disables"; setup
for _ in 1 2 3 4; do
    env -i PATH="$PATH" HOME="$T/home" CDC_BASE="$T/base" CDC_STOCK="$T/stock" CDC_STOCK_VERSION=2026.914.233613 sh "$LAUNCH" >/dev/null 2>&1
done
run STOCK CDC_STOCK_VERSION=2026.914.233613
CASE="crash loop leaves the disabled flag behind"
if [ -f "$T/home/.config/clouddeck-client/sunshine-disabled" ]; then echo "ok   - $CASE"; else echo "FAIL - $CASE"; fails=$((fails + 1)); fi

CASE="old starts (>120 s ago) don't count"; setup
mkdir -p "$T/home/.local/state/clouddeck-client"
old=$(( $(date +%s) - 600 )); for _ in 1 2 3 4 5 6; do echo "$old"; done > "$T/home/.local/state/clouddeck-client/sunshine-starts"
run PATCHED CDC_STOCK_VERSION=2026.914.233613

check() { # description, command...
    local d="$1"; shift
    if "$@"; then echo "ok   - $d"; else echo "FAIL - $d"; fails=$((fails + 1)); fi
}

CASE="patched build starts inside its release (relative assets)"; setup
run PATCHED CDC_STOCK_VERSION=2026.914.233613
check "working directory is the active release" [ "$(cat "$T/cwd")" = "$(cd "$T/base/releases/r1" && pwd -P)" ]

CASE="mismatch the user chose to ignore, for exactly this version, runs patched"; setup
echo 2026.999.000000 > "$T/base/sunshine/ALLOW-STOCK-VERSION"
run PATCHED CDC_STOCK_VERSION=2026.999.000000

CASE="ignored mismatch doesn't carry over to yet another version"; setup
echo 2026.999.000000 > "$T/base/sunshine/ALLOW-STOCK-VERSION"
run STOCK CDC_STOCK_VERSION=2026.1000.000000

CASE="ignored mismatch doesn't cover a missing Sunshine RPM"; setup
echo "" > "$T/base/sunshine/ALLOW-STOCK-VERSION"
run STOCK CDC_STOCK_VERSION=

CASE="ignored mismatch still has the crash-loop guard"; setup
echo 2026.999.000000 > "$T/base/sunshine/ALLOW-STOCK-VERSION"
for _ in 1 2 3 4; do
    env -i PATH="$T/bin:$PATH" HOME="$T/home" CDC_BASE="$T/base" CDC_STOCK="$T/stock" CDC_STOCK_VERSION=2026.999.000000 sh "$LAUNCH" >/dev/null 2>&1
done
run STOCK CDC_STOCK_VERSION=2026.999.000000

CASE="per-user install picks KWin capture and the user's agent socket"; setup
echo user > "$T/base/MODE"
EXTRA="capture=kwin" run PATCHED CDC_STOCK_VERSION=2026.914.233613 XDG_RUNTIME_DIR=/run/user/4242
check "agent socket in XDG_RUNTIME_DIR" grep -qx 'CLOUDDECK_AGENT_SOCKET=/run/user/4242/clouddeck-client/agent.sock' "$T/env"

CASE="per-user install keeps a capture method set in sunshine.conf"; setup
echo user > "$T/base/MODE"
mkdir -p "$T/home/.config/sunshine"; printf 'capture = portal\n' > "$T/home/.config/sunshine/sunshine.conf"
EXTRA="" run PATCHED CDC_STOCK_VERSION=2026.914.233613

CASE="per-user capture override file"; setup
echo user > "$T/base/MODE"
mkdir -p "$T/home/.config/clouddeck-client"; echo kms > "$T/home/.config/clouddeck-client/sunshine-capture"
EXTRA="capture=kms" run PATCHED CDC_STOCK_VERSION=2026.914.233613

CASE="system install picks KMS capture and no socket"; setup
EXTRA="capture=kms" run PATCHED CDC_STOCK_VERSION=2026.914.233613
check "no CLOUDDECK_AGENT_SOCKET in a system install" sh -c "! grep -q CLOUDDECK_AGENT_SOCKET '$T/env'"

CASE="system install keeps a capture method set in sunshine.conf"; setup
mkdir -p "$T/home/.config/sunshine"; printf 'capture=wlr\n' > "$T/home/.config/sunshine/sunshine.conf"
EXTRA="" run PATCHED CDC_STOCK_VERSION=2026.914.233613

CASE="system install: auto in the override file passes nothing"; setup
mkdir -p "$T/home/.config/clouddeck-client"; echo auto > "$T/home/.config/clouddeck-client/sunshine-capture"
EXTRA="" run PATCHED CDC_STOCK_VERSION=2026.914.233613

CASE="first start after a deferred update schedules the check"; setup
mkdir -p "$T/home/.config/clouddeck-client"; touch "$T/home/.config/clouddeck-client/pending-healthcheck"
run PATCHED CDC_STOCK_VERSION=2026.914.233613
check "verify scheduled with systemd-run" grep -q -- "sunshine-healthcheck --verify" "$T/systemd-run.log"
check "pending flag consumed" [ ! -e "$T/home/.config/clouddeck-client/pending-healthcheck" ]

CASE="pending check isn't scheduled when stock runs"; setup
mkdir -p "$T/home/.config/clouddeck-client"; touch "$T/home/.config/clouddeck-client/pending-healthcheck"
run STOCK CDC_STOCK_VERSION=2026.999.000000
check "nothing scheduled" [ ! -e "$T/systemd-run.log" ]

[ "$fails" -eq 0 ] && echo "all launcher tests passed" || { echo "$fails launcher test(s) failed"; exit 1; }
