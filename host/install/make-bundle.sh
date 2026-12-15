#!/usr/bin/env bash
# Assembles the VM host bundle (clouddeck-host-*.tar.gz + .sha256) from a patched
# Sunshine build and the host agent. Used by CI (.github/workflows/host.yml) and by
# host/sunshine-patches/build-local.sh, so both produce the same layout.
#
#   host/install/make-bundle.sh <sunshine.tar.zst> <clouddeck-agent> <out-dir> <release> [suffix]
#
# <release> is the GitHub release the bundle belongs to (v1.3.0), or a dev label
# (dev-abc1234, local-abc1234). The host updater only auto-installs over bundles
# from real releases. [suffix] is appended to the bundle name (build-local.sh adds
# "-i<id>" so a bundle with new scripts gets a new name).
set -euo pipefail

TB="$(realpath -- "$1")"; AGENT="$(realpath -- "$2")"; OUT="$(realpath -m -- "$3")"; RELEASE="$4"; SUFFIX="${5:-}"
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
SRC="$REPO/host/install"
[ -f "$TB" ] && [ -f "$TB.sha256" ] || { echo "missing $TB or its .sha256" >&2; exit 1; }
[ -x "$AGENT" ] || { echo "missing agent binary $AGENT" >&2; exit 1; }

NAME="$(basename "$TB" .tar.zst)"                       # clouddeck-sunshine-<ver>-p<n>.<id>-fc43-x86_64
B="clouddeck-host-${NAME#clouddeck-sunshine-}$SUFFIX"
SUNSHINE="${NAME#clouddeck-sunshine-}"; SUNSHINE="${SUNSHINE%%-p*}"
mkdir -p "$OUT"
cd "$OUT"
rm -rf "$B"
mkdir -p "$B"
cp "$SRC/install.sh" "$SRC/uninstall.sh" "$REPO/LICENSE" "$B/"
cp -r "$SRC/files" "$B/files"
cp "$TB" "$TB.sha256" "$B/"
cp "$AGENT" "$B/clouddeck-agent"
cp "$REPO/host/tools/display-test.sh" "$B/"
cat > "$B/BUNDLE-INFO" <<EOF
bundle=$B
release=$RELEASE
sunshine=$SUNSHINE
commit=$(git -C "$REPO" rev-parse HEAD 2>/dev/null || echo unknown)
repo=${GITHUB_REPOSITORY:-Nyyks/CloudDeck-Client}
built=$(date -u +%FT%TZ)
EOF
chmod +x "$B"/*.sh "$B"/files/sunshine-* "$B"/files/clouddeck-host-update "$B/clouddeck-agent"
tar -czf "$B.tar.gz" "$B"
sha256sum "$B.tar.gz" > "$B.tar.gz.sha256"
rm -rf "$B"
echo "bundle: $OUT/$B.tar.gz"
