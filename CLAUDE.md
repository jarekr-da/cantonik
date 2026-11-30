# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Status

Early-stage. Implemented: `scripts/create_canton.sh`, `scripts/sync-agent-files.sh`, and the shared agent files. Not yet written: pull/sync-back scripts (sandbox -> host for code, sandbox -> repo for edited agent files). Treat "Planned design" as intent, not existing code.

## Purpose

`cantonik` is an **AI wrapper repo** around [`digital-asset/canton`](https://github.com/digital-asset/canton). It does not contain Canton source. It provides:

1. Scripts to spin up a fresh [`sbx`](https://docs.docker.com/ai/sandboxes/) sandbox in `--clone` mode with Canton checked out and ready.
2. A single, version-controlled home for shared AI files (skills, agent definitions, `CLAUDE.md`-style memory) that are injected into every Canton sandbox.
3. Scripts to sync in both directions between the host and a clone sandbox: pull code commits out, push updated agent files in.

Users clone `cantonik`, then use it to create Canton clones. Agent files live here, not in the Canton repo.

An optional **closed-source Canton repo** (different URL) must be supported alongside the open-source one, so the repo URL must be configurable (not hardcoded). Never commit anything from the closed-source repo into this one.

## Reference implementation: `sbx-templates`

This is a Canton-specific take on the sibling project at `/Users/jarekratajski/dev/sbx-templates/` (which covers splice, canton, daml, wallet). Read it before designing anything. Useful pieces to adapt rather than reinvent:

- `scripts/sbx-clone.sh <feature> [<repo-dir>]` — creates/resumes one named `sbx create --clone` sandbox per feature, makes the `<feature>` branch inside the clone, then `sbx run --name`. Env overrides: `TEMPLATE`, `REPO_DIR`, `BRANCH`, `GIT_USER_NAME`/`GIT_USER_EMAIL`.
- `scripts/fetch-sandbox.sh <feature> [<branch>]` — run on the host inside the host checkout; fetches from the `sandbox-<name>` git remote that sbx exposes for a running clone sandbox.
- `scripts/build-template.sh canton` + `docker/canton-ready.Dockerfile` — builds the `canton-ready` template (nix-direnv base + Canton's pinned dev shell baked into read-only layers), exported as a tar and loaded on the host with `sbx template load`.
- `docker/canton-ready-claude.md` — Canton build/env guidance baked into the template's `~/.claude/CLAUDE.md`. This is the existing precedent for shipping agent instructions into a sandbox; cantonik should instead source such files from this repo so they can be updated without rebuilding an image.
- `scripts/bootstrap-nix.sh`, `scripts/remove-clones.sh`.

## sbx clone-mode facts that shape the design

- `sbx run --clone` / `sbx create --clone` makes a **standalone git clone inside the container**. The host filesystem is not mounted; nothing syncs automatically.
- Commits leave the sandbox via the `sandbox-<name>` remote on the host (git-daemon, only while the sandbox is running) or by `git push` from inside. Unpushed commits are lost on `sbx rm`.
- Host → sandbox: the host repo is available read-only at `/run/sandbox/source` inside the sandbox (`git fetch /run/sandbox/source`), or the host can serve repos over git protocol and the sandbox reaches it via `host.docker.internal`.
- Canton's dev shell is nix-based (`.envrc` runs `use nix ./shell.nix`). Agent shells are non-interactive, so build/test commands must be wrapped as `direnv exec . <cmd>`; bare `sbt`/`nix develop` runs without the right env.
- Sandboxes have a firewall; new domains need `sbx policy allow network <domain>` run **on the host**.
- Templates are built per-user (not distributed) because they bundle third-party binaries and must match the host arch.

## Planned design

- **Launcher script(s)** — create a Canton clone sandbox from a configurable repo URL (default OSS canton; override for the closed-source repo), named per feature/branch, using a `canton-ready`-style template.
- **Shared agent files** — a directory in this repo (skills, agents, global `CLAUDE.md` content) that is the single source of truth. Scripts install it into sandboxes (e.g. under `~/.claude/`) and can pull changes made inside a sandbox back into this repo, so editing agent files in either place stays in sync.
- **Pull script(s)** — thin wrappers over the `sandbox-<name>` remote to bring a clone's commits to the host Canton checkout (in the style of `fetch-sandbox.sh`).
- Scripts are bash (`#!/usr/bin/env bash`, `set -euo pipefail`), configured via env-var overrides with defaults, and are run **on the host**, not inside the sandbox.

## Commands

Run on the host (need `sbx`; the `canton-ready` template must already be loaded via sbx-templates):

- `scripts/create_canton.sh <branch>` — clones Canton to `workspace/canton-<branch>`, creates/resumes sandbox `canton-<branch>` (`sbx create --clone`), checks out `<branch>` inside it, installs agent files, attaches. Env: `CANTON_REPO_URL` (closed-source repo), `TEMPLATE`, `WORKSPACE`, `GIT_USER_NAME`/`GIT_USER_EMAIL`.
- `scripts/sync-agent-files.sh <sandbox>` — re-installs agent files into a running sandbox (tar piped through `sbx exec -i` into `~/.claude`). Re-run after editing files here.

Source of truth for agent files in this repo: `claude/CLAUDE.md` (installed as the sandbox's `~/.claude/CLAUDE.md`; adapted from sbx-templates' `canton-ready-claude.md`), `agents/*.agent.md`, `skills/<name>/SKILL.md`. No build/lint/test setup; scripts were only syntax-checked (`bash -n`), not run against a real sbx.
