#!/usr/bin/env bash
# build-template.sh — build an sbx template image and export it to a tar you load on the HOST.
#
# Usage:
#   scripts/build-template.sh base     # nix-direnv-sandbox (generic: Nix + direnv + lnav)
#   scripts/build-template.sh canton   # canton-ready (FROM the base + canton's pinned OSS dev shell)
#   scripts/build-template.sh          # default: canton (builds/loads the base first if missing)
#
# Templates bake the toolchain into READ-ONLY image layers, so /nix never consumes the sandbox's
# 20G writable overlay. Needs Docker; network domains must be allowed first (docs/NETWORK-ALLOWS.md)
# and run `gh auth login` beforehand (unauthenticated GitHub rate limits break the Nix install).
#
# The canton image is exported with `--output type=oci` straight to a tar, which avoids unpacking a
# second large copy into the Docker image store. The small base is loaded into the store (so canton
# can build FROM it) and `docker save`d.
#
# Env overrides: BASE_TAG, CANTON_TAG, CANTON_REPO, CANTON_REF (full 40-char SHA), KEEP_IMAGE=1.
#
# After it finishes, on the HOST:
#   sbx template load workspace/<image>.tar
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TARGET="${1:-canton}"
OUT_DIR="$HERE/workspace"

BASE_TAG="${BASE_TAG:-nix-direnv-sandbox:latest}"
CANTON_TAG="${CANTON_TAG:-canton-ready:latest}"
CANTON_REPO="${CANTON_REPO:-https://github.com/digital-asset/canton}"
CANTON_REF="${CANTON_REF:-eaa9e7a4bf48793acb35aba270b85a970afe6006}"   # full SHA (git fetch rejects abbreviated); digital-asset/canton main

# The docker driver can't do --output type=oci; a docker-container builder can, but it can't see the
# host daemon's image store, so the base is exposed through a short-lived local registry.
BUILDER_NAME="cantonik-oci-builder"
REG_CNAME="cantonik-build-reg"
REG_PORT=15000

log() { printf '\033[1;34m[build-template]\033[0m %s\n' "$*"; }
command -v docker >/dev/null || { echo "build-template: docker not found" >&2; exit 1; }
mkdir -p "$OUT_DIR"

PROXY_ARGS=(
  --build-arg HTTP_PROXY="${HTTP_PROXY:-${http_proxy:-}}"
  --build-arg HTTPS_PROXY="${HTTPS_PROXY:-${https_proxy:-}}"
  --build-arg NO_PROXY="${NO_PROXY:-${no_proxy:-}}"
)

# The Dockerfiles clone their repo inside the build; the context only holds small COPY assets
# (the baked CLAUDE.md and status line files), never the host workspace.
new_ctx() { mktemp -d; }
stage_ctx_assets() { cp "$HERE/claude/CLAUDE.md" "$HERE/claude/statusline.sh" "$HERE/claude/install-statusline.py" "$1/"; }

_cleanup() {
  docker buildx rm "$BUILDER_NAME" >/dev/null 2>&1 || true
  docker rm -f "$REG_CNAME" >/dev/null 2>&1 || true
}
trap _cleanup EXIT INT TERM

build_base() {
  local ctx; ctx="$(new_ctx)"
  log "building $BASE_TAG (generic base) into the local store…"
  docker buildx build -f "$HERE/docker/nix-direnv.Dockerfile" "${PROXY_ARGS[@]}" --load -t "$BASE_TAG" "$ctx"
  rm -rf "$ctx"
}

ensure_base_loaded() {
  docker image inspect "$BASE_TAG" >/dev/null 2>&1 && return
  if [ -f "$OUT_DIR/nix-direnv-sandbox.tar" ]; then
    log "loading base $BASE_TAG from workspace/nix-direnv-sandbox.tar…"
    docker load -i "$OUT_DIR/nix-direnv-sandbox.tar"
  else
    log "base $BASE_TAG missing and no base tar — building it first."
    build_base
  fi
}

# Reclaim Docker disk after exporting (the tar is the deliverable). KEEP_IMAGE=1 keeps it.
reclaim() {
  [ "${KEEP_IMAGE:-0}" = 1 ] && { log "KEEP_IMAGE=1 — leaving images in the Docker daemon."; return; }
  log "reclaiming Docker space (rmi $* + prune build cache)…"
  docker rmi -f "$@" >/dev/null 2>&1 || true
  docker builder prune -af >/dev/null 2>&1 || true
}

# oci_build_from_base <dockerfile> <image-tag> <out-tar> [extra docker build flags…]
# `-t` is REQUIRED with the OCI exporter: it makes `sbx template load` tag the image (otherwise it
# loads untagged and `sbx ... -t <name>` silently uses a stale image of that name).
oci_build_from_base() {
  local dockerfile="$1" tag="$2" out="$3"; shift 3
  ensure_base_loaded
  local ctx; ctx="$(new_ctx)"
  stage_ctx_assets "$ctx"

  log "starting temporary local registry on localhost:${REG_PORT}…"
  docker rm -f "$REG_CNAME" >/dev/null 2>&1 || true
  docker run -d --name "$REG_CNAME" -p "127.0.0.1:${REG_PORT}:5000" registry:2
  local reg_base="localhost:${REG_PORT}/${BASE_TAG}"
  docker tag "$BASE_TAG" "$reg_base"
  docker push "$reg_base"

  if ! docker buildx inspect "$BUILDER_NAME" >/dev/null 2>&1; then
    log "creating docker-container builder '$BUILDER_NAME' (supports OCI export)…"
    docker buildx create --name "$BUILDER_NAME" --driver docker-container --driver-opt network=host
  fi

  log "building $tag (FROM $BASE_TAG) -> OCI tar $out…"
  docker buildx build -f "$dockerfile" "${PROXY_ARGS[@]}" \
    --builder "$BUILDER_NAME" -t "$tag" --build-arg BASE="$reg_base" "$@" \
    --output "type=oci,dest=$out" "$ctx"
  rm -rf "$ctx"; ls -lh "$out"
  reclaim "$BASE_TAG"
}

case "$TARGET" in
  base)
    build_base
    OUTFILE="nix-direnv-sandbox.tar"
    log "exporting $BASE_TAG -> $OUT_DIR/$OUTFILE …"
    docker save "$BASE_TAG" -o "$OUT_DIR/$OUTFILE"; ls -lh "$OUT_DIR/$OUTFILE"
    reclaim "$BASE_TAG"
    ;;
  canton)
    OUTFILE="canton-ready.tar"
    oci_build_from_base "$HERE/docker/canton-ready.Dockerfile" "$CANTON_TAG" "$OUT_DIR/$OUTFILE" \
      --build-arg CANTON_REPO="$CANTON_REPO" --build-arg CANTON_REF="$CANTON_REF"
    ;;
  *) echo "unknown target '$TARGET' (use: base | canton)" >&2; exit 2 ;;
esac

cat <<MSG

[build-template] done. Now, on the HOST:
  sbx template load "$OUT_DIR/$OUTFILE"
  scripts/create_canton.sh <branch>
MSG
