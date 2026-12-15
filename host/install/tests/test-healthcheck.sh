#!/usr/bin/env bash
# Tests files/sunshine-healthcheck with stub systemctl, pgrep, curl and journalctl.
# Run: bash host/install/tests/test-healthcheck.sh
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
HC="$HERE/../files/sunshine-healthcheck"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/home" "$T/base/sunshine/bin"
cat > "$T/bin/systemctl" <<S
#!/bin/sh
echo "\$*" >> "$T/systemctl.log"
S
printf '#!/bin/sh\nexit 0\n' > "$T/bin/pgrep"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/curl"
printf '#!/bin/sh\nprintf "%%s\\n" "$TEST_JOURNAL"\n' > "$T/bin/journalctl"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/notify-send"
chmod +x "$T"/bin/*

fails=0
check() { local d="$1"; shift; if "$@"; then echo "ok   - $d"; else echo "FAIL - $d"; fails=$((fails + 1)); fi; }
run() { rm -f "$T/systemctl.log"; env -i PATH="$T/bin:$PATH" HOME="$T/home" CDC_BASE="$T/base" "$@" sh "$HC" ${ARGS:-} >/dev/null 2>&1; }
CFG="$T/home/.config/clouddeck-client"

mkdir -p "$CFG"; echo old > "$CFG/sunshine-disabled"
run TEST_JOURNAL="Info: Found H.264 encoder" && rc=0 || rc=$?
check "serving with a working encoder passes" [ "$rc" -eq 0 ]
check "it restarted Sunshine first" grep -qx -- "--user restart app-dev.lizardbyte.app.Sunshine.service" "$T/systemctl.log"
check "it cleared the old disable flag" [ ! -e "$CFG/sunshine-disabled" ]
check "result recorded" grep -q '^ok ' "$CFG/last-healthcheck"

run TEST_JOURNAL="Fatal: Unable to find display or encoder during startup." && rc=0 || rc=$?
check "serving without capture/encoder fails" [ "$rc" -ne 0 ]
check "...and disables the patched build" grep -q "no working capture method" "$CFG/sunshine-disabled"
check "...and restarts onto stock" [ "$(grep -c 'restart' "$T/systemctl.log")" -eq 2 ]

rm -f "$CFG/sunshine-disabled"
ARGS=--verify run TEST_JOURNAL="" && rc=0 || rc=$?
check "--verify passes when serving" [ "$rc" -eq 0 ]
check "--verify doesn't restart Sunshine" [ ! -e "$T/systemctl.log" ]

[ "$fails" -eq 0 ] && echo "all health check tests passed" || { echo "$fails health check test(s) failed"; exit 1; }
