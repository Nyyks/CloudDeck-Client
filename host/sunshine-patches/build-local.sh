#!/usr/bin/env bash
# Local build of the patched Sunshine and the VM host bundle, using Docker.
#   host/sunshine-patches/build-local.sh            # build -> out/host/
#   CLEAN=1 host/sunshine-patches/build-local.sh    # drop the cached checkout first
#   SUNSHINE_TAG=v2026.1215.151033 host/sunshine-patches/build-local.sh   # another Sunshine version
#   FEDORA=45 host/sunshine-patches/build-local.sh  # for another Fedora (see FEDORA_VERSIONS)
# Source checkout, build tree and ccache live in Docker volumes, so rebuilds
# after a patch change only recompile what changed.
set -euo pipefail
REPO="$(cd "$(dirname "$0")/../.." && pwd)"
FEDORA="${FEDORA:-43}"
IMAGE="clouddeck-sunshine-builder:fc$FEDORA"
# One build tree per Fedora version (different compilers and libraries).
WORKVOL=cdc-sunshine-work
[ "$FEDORA" = 43 ] || WORKVOL="$WORKVOL-fc$FEDORA"
OUT="$REPO/out/host"
mkdir -p "$OUT"

# Git Bash on Windows: Docker needs C:/... paths, and MSYS must not rewrite
# the container-side paths.
export MSYS_NO_PATHCONV=1
HOST_REPO="$(cd "$REPO" && (pwd -W 2>/dev/null || pwd))"
HOST_OUT="$HOST_REPO/out/host"

# SKIP_BUILD=1: only re-assemble the bundle (installer changes, same Sunshine build)
if [ "${SKIP_BUILD:-0}" != 1 ]; then
  if ! docker image inspect "$IMAGE" >/dev/null 2>&1 || [ "${REBUILD_IMAGE:-0}" = 1 ]; then
    docker build -t "$IMAGE" --build-arg FEDORA="$FEDORA" -f "$HOST_REPO/host/sunshine-patches/Containerfile" "$HOST_REPO/host/sunshine-patches"
  fi
  if [ "${CLEAN:-0}" = 1 ]; then docker volume rm -f "$WORKVOL" >/dev/null; fi

  # Memory/CPU caps: Docker Desktop and other WSL distros share one VM, so an
  # uncapped -j16 C++ build can exhaust the host's RAM.
  docker run --rm --memory "${DOCKER_MEMORY:-10g}" -e JOBS="${JOBS:-8}" \
    -v "$HOST_REPO:/src:ro" \
    -v "$HOST_OUT:/out" \
    -v "$WORKVOL:/work" \
    -v cdc-sunshine-ccache:/root/.cache/ccache \
    -v cdc-sunshine-uv:/root/.cache/uv \
    -e WORK=/work/sunshine \
    -e RUN_TESTS="${RUN_TESTS:-0}" \
    -e SUNSHINE_TAG="${SUNSHINE_TAG:-}" \
    "$IMAGE" bash /src/host/sunshine-patches/build.sh /src /out
fi

# Host agent: test + static build in the official Go image (always; ~10 s with cache).
docker run --rm -v "$HOST_REPO:/src" -v cdc-go-cache:/root/.cache -w /src/host/agent \
  -e CGO_ENABLED=0 golang:1.27 sh -c \
  "go vet ./... && go test -count=1 ./... && go build -trimpath -ldflags '-s -w -X main.version=$(git -C "$REPO" rev-parse --short=7 HEAD)' -o /src/out/host/clouddeck-agent ./cmd/clouddeck-agent"

# Assemble the bundle the VM installer expects (same script as CI). The "-i" part
# identifies the installer revision, so a bundle with new scripts gets a new name.
cd "$OUT"
TB="$(ls -t clouddeck-sunshine-*-fc"$FEDORA"-*.tar.zst | head -n1)"
INST_ID="$(cd "$REPO/host/install" && find install.sh uninstall.sh files -type f | sort | xargs cat | cat - "$OUT/clouddeck-agent" | sha256sum | cut -c1-6)"
"$REPO/host/install/make-bundle.sh" "$OUT/$TB" "$OUT/clouddeck-agent" "$OUT" "local-$(git -C "$REPO" rev-parse --short=7 HEAD)" "-i$INST_ID"
