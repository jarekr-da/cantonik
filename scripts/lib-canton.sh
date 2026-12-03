#!/usr/bin/env bash
# lib-canton.sh — shared by create-canton.sh and build-template.sh (source it, don't run it).

CANTON_DEFAULT_REPO_URL="https://github.com/digital-asset/canton"
# Pinned commit baked into the default (OSS) template; full 40-char SHA (git fetch rejects abbreviated).
CANTON_DEFAULT_REF="3694e3fb1cbb003008975ad4084381003e6e1af9"

# Print the HTTPS equivalent of a host clone's origin, without copying credentials into the sandbox.
canton_https_origin() {
  local host path
  case "$1" in
    http://*|https://*)
      [[ $1 =~ ^https?://([^/@]+@)?([[:alnum:].-]+(:[0-9]+)?)/([[:alnum:]_./-]+)$ ]] || return 1
      host=${BASH_REMATCH[2]}; path=${BASH_REMATCH[4]} ;;
    ssh://*)
      [[ $1 =~ ^ssh://([^/@]+@)?([[:alnum:].-]+)(:[0-9]+)?/([[:alnum:]_./-]+)$ ]] || return 1
      host=${BASH_REMATCH[2]}; path=${BASH_REMATCH[4]} ;;
    *://*) return 1 ;;
    *)
      [[ $1 =~ ^([^/@:]+@)?([[:alnum:].-]+):([[:alnum:]_./-]+)$ ]] || return 1
      host=${BASH_REMATCH[2]}; path=${BASH_REMATCH[3]} ;;
  esac
  printf 'https://%s/%s\n' "$host" "$path"
}

# canton_repo_path <url> -> "owner/repo" (lowercase, no .git), for https://, ssh:// and git@host:o/r forms.
canton_repo_path() {
  local u="${1%/}" p repo rest owner
  u="${u%.git}"
  p="${u#*://}"; p="${p//://}"                 # drop scheme; scp-style 'host:owner/repo' -> 'host/owner/repo'
  repo="${p##*/}"; rest="${p%/*}"; owner="${rest##*/}"
  [ "$rest" = "$p" ] && owner=""
  printf '%s/%s' "$owner" "$repo" | tr 'A-Z' 'a-z'
}

# canton_is_default_repo <url> — true for digital-asset/canton (any host/scheme form).
canton_is_default_repo() { [ "$(canton_repo_path "$1")" = "digital-asset/canton" ]; }

# canton_template_for_url <url> -> sbx template name. OSS -> canton-ready; others -> canton-ready-<owner>-<repo>
# (so a closed-source build never overwrites the OSS template, and create-canton.sh finds the right one).
canton_template_for_url() {
  if canton_is_default_repo "$1"; then echo "canton-ready"; return; fi
  local slug
  slug="$(canton_repo_path "$1" | tr '/' '-' | tr -c 'a-z0-9.\n-' '-' | sed 's/^-*//; s/-*$//')"
  [ -n "$slug" ] || { echo "lib-canton: can't derive a template name from '$1'" >&2; return 1; }
  echo "canton-ready-$slug"
}
