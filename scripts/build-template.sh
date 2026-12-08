#!/usr/bin/env bash
# build-template.sh — build an sbx template image, export it to a tar and load it into sbx.
#
# Usage:
#   scripts/build-template.sh base     # nix-direnv-sandbox (generic: Nix + direnv + lnav)
#   scripts/build-template.sh canton   # canton-ready (FROM the base + canton's pinned OSS dev shell)
#   scripts/build-template.sh          # default: canton (builds/loads the base first if missing)
#
# Another Canton repo (e.g. the closed-source one):
#   CANTON_REPO_URL=https://github.com/<owner>/<repo> scripts/build-template.sh canton
#   CANTON_REPO_URL=git@github.com:<owner>/<repo>.git scripts/build-template.sh canton   # SSH form works too
#   - SSH URLs: the host-side ls-remote uses your SSH keys; the build itself clones the HTTPS equivalent
#   - the template is named canton-ready-<owner>-<repo> (the OSS one stays canton-ready); override with TEMPLATE
#   - CANTON_REF defaults to that repo's HEAD (git ls-remote), not the pinned OSS commit
#   - private repos: the token (GIT_TOKEN, else `gh auth token`) goes to the build as a BuildKit
#     secret — never baked into the image or logged. GIT_TOKEN also authenticates the ls-remote.
#
# Templates bake the toolchain into READ-ONLY image layers, so /nix never consumes the sandbox's
# 20G writable overlay. Needs Docker; network domains must be allowed first (docs/NETWORK-ALLOWS.md)
# and run `gh auth login` beforehand (unauthenticated GitHub rate limits break the Nix install).
#
# The canton image is exported with `--output type=oci` straight to a tar, which avoids unpacking a
# second large copy into the Docker image store. The small base is loaded into the store (so canton
# can build FROM it) and `docker save`d.
#
# Env overrides: CANTON_REPO_URL, CANTON_REF (full 40-char SHA), TEMPLATE, CANTON_TAG, BASE_TAG, GIT_TOKEN, KEEP_IMAGE=1, NO_LOAD=1.
#
# When done it runs `sbx template load` on the tar itself (skip with NO_LOAD=1, or if `sbx` isn't on PATH
# you get the command to run by hand).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TARGET="${1:-canton}"
OUT_DIR="$HERE/workspace"

# shellcheck source=lib-canton.sh
. "$HERE/scripts/lib-canton.sh"

BASE_TAG="${BASE_TAG:-nix-direnv-sandbox:latest}"
CANTON_REPO_URL="${CANTON_REPO_URL:-$CANTON_DEFAULT_REPO_URL}"
TEMPLATE="${TEMPLATE:-$(canton_template_for_url "$CANTON_REPO_URL")}"
CANTON_TAG="${CANTON_TAG:-$TEMPLATE:latest}"
# The build container has no SSH keys, so it always clones over HTTPS (token auth), even for an SSH URL.
CANTON_BUILD_URL="$(canton_https_origin "$CANTON_REPO_URL")" \
  || { echo "build-template: can't derive an HTTPS URL from CANTON_REPO_URL='$CANTON_REPO_URL'" >&2; exit 1; }

# The docker driver can't do --output type=oci; a docker-container builder can, but it can't see the
# host daemon's image store, so the base is exposed through a short-lived local registry.
BUILDER_NAME="cantonik-oci-builder"
REG_CNAME="cantonik-build-reg"
REG_PORT=15000

log() { printf '\033[1;34m[build-template]\033[0m %s\n' "$*"; }
command -v docker >/dev/null || { echo "build-template: docker not found" >&2; exit 1; }
mkdir -p "$OUT_DIR"

# Auth for a non-default (typically private) repo: GIT_TOKEN, else the gh CLI's token. The default OSS
# repo is built anonymously unless GIT_TOKEN is set explicitly.
GIT_TOKEN="${GIT_TOKEN:-}"
if [ -z "$GIT_TOKEN" ] && ! canton_is_default_repo "$CANTON_REPO_URL" && command -v gh >/dev/null 2>&1; then
  GIT_TOKEN="$(gh auth token 2>/dev/null || true)"
fi
export GIT_TOKEN

# git_auth <git args…> — run git with the token as an http header (env-only, never on the command line).
git_auth() {
  if [ -n "$GIT_TOKEN" ]; then
    GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=http.extraHeader \
    GIT_CONFIG_VALUE_0="Authorization: Basic $(printf 'x-access-token:%s' "$GIT_TOKEN" | base64 | tr -d '\n')" git "$@"
  else
    git "$@"
  fi
}

resolve_canton_ref() {
  if [ -n "${CANTON_REF:-}" ]; then return; fi
  if canton_is_default_repo "$CANTON_REPO_URL"; then CANTON_REF="$CANTON_DEFAULT_REF"; return; fi
  log "no CANTON_REF given — resolving HEAD of $CANTON_REPO_URL (git ls-remote)…"
  CANTON_REF="$(git_auth ls-remote "$CANTON_REPO_URL" HEAD | awk 'NR==1 {print $1}')" || true
  [[ "$CANTON_REF" =~ ^[0-9a-f]{40}$ ]] \
    || { echo "build-template: could not resolve HEAD of $CANTON_REPO_URL (no access? set GIT_TOKEN or CANTON_REF)" >&2; exit 1; }
}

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

  log "building $tag (FROM $BASE_TAG) -> OCI tar ${out}…"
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
    OUTFILE="$TEMPLATE.tar"
    resolve_canton_ref
    log "template '$TEMPLATE' from $CANTON_REPO_URL @ $CANTON_REF$([ -n "$GIT_TOKEN" ] && echo ' (authenticated, token passed as a build secret)')"
    SECRET_ARGS=(); [ -n "$GIT_TOKEN" ] && SECRET_ARGS=(--secret id=git_token,env=GIT_TOKEN)
    oci_build_from_base "$HERE/docker/canton-ready.Dockerfile" "$CANTON_TAG" "$OUT_DIR/$OUTFILE" \
      --build-arg CANTON_REPO="$CANTON_BUILD_URL" --build-arg CANTON_REF="$CANTON_REF" \
      ${SECRET_ARGS[@]+"${SECRET_ARGS[@]}"}
    ;;
  *) echo "unknown target '$TARGET' (use: base | canton)" >&2; exit 2 ;;
esac

if [ "${NO_LOAD:-0}" != 1 ] && command -v sbx >/dev/null 2>&1; then
  log "loading $OUT_DIR/$OUTFILE into sbx …"
  sbx template load "$OUT_DIR/$OUTFILE"
  log "done — template loaded."
else
  log "done. Not loaded (NO_LOAD=1 or 'sbx' not found); load it on the HOST: sbx template load \"$OUT_DIR/$OUTFILE\""
fi

cat <<MSG

Next:
  $( [ "$TARGET" = canton ] && ! canton_is_default_repo "$CANTON_REPO_URL" && echo "CANTON_REPO_URL=$CANTON_REPO_URL ")scripts/create-canton.sh <branch>
MSG
