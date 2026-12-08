# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Status

Early-stage. Implemented: `scripts/create-canton.sh`, `scripts/pull-agent-files.sh`, `scripts/push-agent-files.sh`, `scripts/sync-agent-files.sh`, `scripts/build-template.sh`, `scripts/pull-from-sandbox.sh`, `scripts/meta/pull-from-sandbox.sh` and the shared agent files. Treat "Planned design" as intent, not existing code.

## Purpose

`cantonik` is an **AI wrapper repo** around [`digital-asset/canton`](https://github.com/digital-asset/canton). It does not contain Canton source. It provides:

1. Scripts to spin up a fresh [`sbx`](https://docs.docker.com/ai/sandboxes/) sandbox in `--clone` mode with Canton checked out and ready.
2. A single, version-controlled home for shared AI files (skills, agent definitions, `CLAUDE.md`-style memory) that are injected into every Canton sandbox.
3. Scripts to sync in both directions between the host and a clone sandbox: pull code commits out, push updated agent files in.

Users clone `cantonik`, then use it to create Canton clones. Agent files live here, not in the Canton repo.

An optional **closed-source Canton repo** (different URL) must be supported alongside the open-source one, so the repo URL must be configurable (not hardcoded). Never commit anything from the closed-source repo into this one.

## Template build (self-contained)

`scripts/build-template.sh [base|canton]` builds the sbx templates from `docker/` and writes OCI/docker tars to `workspace/`; it then runs `sbx template load` itself (`NO_LOAD=1` to skip).

- `nix-direnv-sandbox` (`docker/nix-direnv.Dockerfile`): claude-code sandbox base + Determinate Nix, flakes, direnv/nix-direnv, lnav, `nix-daemon-ensure` (idempotent daemon start via sudo, run from the entrypoint AND from `/etc/sandbox-persistent.sh`, since sbx may not run the image entrypoint — a fresh sandbox once had no daemon), and `jvm-trust-proxy-ca` (JVM truststore with the sbx proxy CA).
- `canton-ready` (`docker/canton-ready.Dockerfile`): FROM the base, plus canton's pinned OSS `shell.nix` dev shell realized into `/nix` (read-only layers, so it doesn't use the 20G writable overlay) and `claude/CLAUDE.md` baked as `~/.claude/CLAUDE.md` (a fallback; `push-agent-files.sh` overwrites it) and the status line (`claude/statusline.sh` + `claude/install-statusline.py`, which merges the `statusLine` entry into `~/.claude/settings.json` without touching other settings). `CANTON_REF` pins the baked commit (full 40-char SHA) and is recorded in `/etc/canton-ready.ref`; if the cloned checkout's `nix/`/`shell.nix` drift from it, the first build is just slower.
- Build needs Docker on the host, `gh auth login`, and the domains in `docs/NETWORK-ALLOWS.md`. Origin: derived from the sibling `sbx-templates` project (splice/daml/wallet parts intentionally not carried over).
- **Other Canton repos (closed-source):** `CANTON_REPO_URL=<url> scripts/build-template.sh canton` builds a separate template named `canton-ready-<owner>-<repo>` (OSS stays `canton-ready`; `scripts/lib-canton.sh` derives the name, and `create-canton.sh` derives the same name from the same variable). `CANTON_REF` defaults to that repo's HEAD via `git ls-remote` (the pinned SHA is OSS-only). The URL may be SSH (`git@github.com:o/r.git`, same template name); the Docker build always gets the HTTPS form (`canton_https_origin`), since it has no SSH keys. Private access: `GIT_TOKEN`, else `gh auth token`, is handed to the build as a BuildKit secret (`--mount=type=secret,id=git_token` in the Dockerfile, tracing off) so it never lands in a layer or the log. Reusing the OSS template for a closed repo also works — small `shell.nix` drift only slows the first build.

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
- Naming: kebab-case for all scripts and files (`create-canton.sh`, `build-template.sh`), never snake_case.
- Scripts are bash (`#!/usr/bin/env bash`, `set -euo pipefail`), configured via env-var overrides with defaults, and are run **on the host**, not inside the sandbox.

## Commands

Run on the host (need `sbx`, and the `canton-ready` template loaded — see Template build):

- `scripts/set-github-token.sh <sandbox-name>` — prompts for your GitHub token and sets or replaces it for that sandbox only. Does not use your host `gh` login.
- `scripts/create-canton.sh <branch>` — clones Canton to `workspace/canton-<branch>`, creates/resumes sandbox `canton-<branch>` (`sbx create --clone`), checks out `<branch>` inside it, installs agent files, attaches. Starts the Metals MCP setup in the background (`METALS_SETUP=0` to skip). Env: `CANTON_REPO_URL` (closed-source repo; also selects the matching template), `TEMPLATE`, `WORKSPACE`, `GIT_USER_NAME`/`GIT_USER_EMAIL`, `ATTACH=0` (don't `sbx run` at the end; for scripted use).
  New sandboxes default `user.name` and `user.email` from the host clone's effective Git config. On resume, only missing fields are filled unless you explicitly supply `GIT_USER_NAME` or `GIT_USER_EMAIL`. No other Git settings or credentials are copied.
  Use an SSH `CANTON_REPO_URL` for private repos: the host clone uses the user's SSH keys, while the sandbox always uses HTTPS. sbx copies the host clone's origin URL into the sandbox clone on every sandbox start, so the launcher switches a non-HTTPS host origin to HTTPS during setup, restores it at the end (EXIT trap, and before `sbx run`), and sets a global `url.<https>.insteadOf <ssh-url>` in the sandbox (`~/.gitconfig` survives restarts; also applied on resume).
  On first creation, the launcher sets the sandbox's `origin` to the host clone's upstream over HTTPS and prompts for your GitHub token (hidden). Providing one replaces only the sandbox-scoped GitHub secret, fetches `origin`, and rebases the requested branch onto the freshly fetched `origin/main` before Metals starts. Press Enter to skip; without a token (including non-interactive runs), it warns the checkout may be stale. Resuming doesn't prompt, change remotes, or rebase.
- `scripts/push-agent-files.sh [--dry-run] [--force] <sandbox>` — repo -> sandbox: installs `claude/CLAUDE.md`, `agents/`, `claude/statusline.sh`, and `skills/` -> `<clone>/.claude/skills` (the sandbox's `~/.claude/skills` is a read-only virtiofs mount of the host sbx skills store, so skills go in the project dir, hidden via `.git/info/exclude`; `AGENT_PROJECT_DIR` overrides `workspace/<sandbox>`) Also `claude/bin/*` -> `~/.local/bin` (the Metals launchers) and syncs MCP servers (below). Everything else goes to `~/.claude` (tar piped through `sbx exec -i`; `statusLine` merged into `settings.json`). Status line: model, cost, context %, git branch, `*` if tracked files are modified, last commit (dirty check cached 5s).
- `scripts/pull-agent-files.sh [--dry-run] [--force] <sandbox>` — sandbox -> repo for the same files; review/commit the result.
- `scripts/ensure-nix-daemon.sh <sandbox>` — starts the nix daemon if it isn't up (`create-canton.sh` calls it). If an older sandbox hangs after branch checkout or on `sbx run`, run this on the host: it repairs a recursive Bash startup hook in place. No rebuild or re-clone is needed.
- `scripts/sync-agent-files.sh [--dry-run] [--force] <sandbox>` — both ways: per file the newer side wins.
  Safety (shared engine `scripts/lib-agent-files.sh` + `scripts/agent-files.py`): a file is overwritten only if content differs AND the overwritten side isn't newer (mtime, clock-skew corrected, `AGENT_SYNC_TOLERANCE`=2s); same date + different content = conflict (skipped, exit 2); a host file with uncommitted git changes is never overwritten by a pull, even with `--force`; nothing is deleted; overwritten files are backed up (host `workspace/.agent-backup/<ts>/`, sandbox `~/.claude/.cantonik-backup/<ts>/`). tar preserves mtimes so synced copies share a date. `create-canton.sh` uses `push --force` (the template's baked `CLAUDE.md` would look newer). Tested with a fake `sbx` shim only.

- `scripts/pull-from-sandbox.sh [--force] [--branch <b>] [<clone-name>]` — sandbox -> host sync of committed work, fast-forward only. Branch is "smart": whatever is checked out in the sandbox clone (via `sbx exec`), unless `--branch`. Updates the host branch via `git merge --ff-only` if it's checked out there, else by moving the ref (host checkout never switches branches). No clone name = all `workspace/canton-*` (skips clones whose sandbox is gone); stops at the first problem: dirty host tree, diverged or host-ahead branch, detached/stopped sandbox, missing `sandbox-<name>` remote. `--force` overrides only diverged/ahead (resets to the sandbox tip, prints the old tip), never a dirty tree. If the host tip is in the sandbox branch's reflog (the sandbox amended/rebased/reset a commit the host already pulled), that reset happens automatically without `--force`, with a warning if the old tip is on a non-sandbox remote. Sandbox uncommitted changes only warn. Tested against a fake `sbx` with local repos, not a real sandbox. The engine lives in `scripts/lib-sync.sh` (`sync_one <dir> [<sandbox>]`).
- `scripts/meta/pull-from-sandbox.sh [--force] [--branch <b>] [<sandbox-name>]` — same engine, but targets THIS repo (cantonik) rather than a canton clone: pulls the committed work of the sandbox that develops cantonik into the host checkout. Sandbox name is auto-detected from the repo's single `sandbox-*` remote (name it if there are several); branch is smart as above.

**MCP servers** are synced by push/pull/sync too: user-scope `mcpServers` in the sandbox's `~/.claude.json` <-> `claude/mcp-servers.json` (`name -> {type, command, args, env}`; `${HOME}` is expanded per sandbox). Only that key is read/changed (the rest of `~/.claude.json` is Claude Code's own state); pushes use `claude mcp add-json --scope user`. Servers that exist only in the sandbox are pulled into the repo file automatically (review/commit), except ones with literal secrets in `env`/`headers`/args/url (skipped with a hint to use `${VAR}`). Entries have no dates: a differing entry is a conflict unless `--force` (push/sync: host wins, pull: sandbox wins). Never deletes. A server that needs its own binary still needs it delivered (`claude/bin`). Account-level connectors are out of scope.

**Metals MCP** (`claude/bin/metals-mcp-canton`, `claude/bin/canton-metals-setup`, taken from a working sandbox; documented for the agent in `claude/CLAUDE.md`): installed by push/sync, registered via `claude/mcp-servers.json`, and prepared per clone by `create-canton.sh` (cs + `metals-mcp` installed at runtime by `canton-metals-setup`, needs `repo1.maven.org` and `github.com`; Bloop, not sbt BSP). The in-repo changes to use the shared `jvm-trust-proxy-ca` truststore and the runtime install are untested against a real sandbox.

Source of truth for agent files in this repo: `claude/CLAUDE.md` (installed as the sandbox's `~/.claude/CLAUDE.md`), `claude/bin/*`, `agents/*.agent.md`, `skills/<name>/SKILL.md`. No build/lint/test setup; scripts were only syntax-checked (`bash -n`), not run against a real sbx.
