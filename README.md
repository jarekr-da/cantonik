# cantonik

An AI wrapper around [`digital-asset/canton`](https://github.com/digital-asset/canton). It contains no Canton
source. Instead it gives you:

- scripts that create a ready-to-work [`sbx`](https://docs.docker.com/ai/sandboxes/) sandbox per Canton
  branch (`--clone` mode, nix dev shell prebuilt, Metals MCP prepared);
- one version-controlled home for shared AI files (`claude/CLAUDE.md`, `agents/`, `skills/`, MCP servers)
  that get installed into every sandbox and can be synced back;
- scripts that bring committed work out of a sandbox into the host checkout.

All scripts run **on the host**, not inside a sandbox.

## Prerequisites

- `sbx`, Docker, `git`, and `gh` (logged in with `gh auth login`) on the host.
- The network domains listed in [`docs/NETWORK-ALLOWS.md`](docs/NETWORK-ALLOWS.md), allowed with
  `sbx policy allow network …`.
- A loaded template, built once per machine (templates are per-user and per-architecture, never shared):

```bash
scripts/build-template.sh            # builds nix-direnv-sandbox (if missing) + canton-ready, then loads them
NO_LOAD=1 scripts/build-template.sh  # build only; load later with: sbx template load workspace/<template>.tar
```

For a closed-source Canton repo, build a separate template (named `canton-ready-<owner>-<repo>`):

```bash
CANTON_REPO_URL=git@github.com:<owner>/<repo>.git scripts/build-template.sh canton
```

SSH and HTTPS forms of the same repo give the same template. The host-side `ls-remote` uses your SSH
keys, but the build itself always clones the HTTPS form (it has no SSH keys).

The build reads the repo with `GIT_TOKEN` or else `gh auth token`; it is passed as a BuildKit secret
and is never written into an image layer.

## Quick start

```bash
scripts/create-canton.sh my-feature
```

This:

1. clones Canton to `workspace/canton-my-feature` (reused if it already exists);
2. creates the sandbox `canton-my-feature` from that clone and checks out `my-feature` (created if missing);
3. copies your `user.name`/`user.email` from the host clone, starts the nix daemon, installs the agent files;
4. sets the sandbox's `origin` to the upstream HTTPS URL and **asks for a GitHub token** (hidden input).
   With a token, it fetches `origin` and rebases `my-feature` onto the fresh `origin/main`. Press Enter to
   skip; the checkout may then be stale. See [GitHub token](#github-token-read-only-for-one-repo);
5. starts the Metals MCP setup in the background (`METALS_SETUP=0` to skip) and attaches (`sbx run`).

Running it again for an existing sandbox resumes it: it refreshes the agent files and attaches, without
asking for a token, changing remotes, or rebasing.

Env overrides: `CANTON_REPO_URL` (also selects the matching template), `TEMPLATE`, `WORKSPACE`,
`GIT_USER_NAME`, `GIT_USER_EMAIL`, `METALS_SETUP`, `ATTACH` (`0` = prepare the sandbox but don't attach; for scripts).

For a private repo, use the **SSH** URL so the host clone uses your normal SSH keys:

```bash
CANTON_REPO_URL=git@github.com:<owner>/<repo>.git scripts/create-canton.sh my-feature
```

The sandbox has no SSH keys, so it always uses the HTTPS form
(`https://github.com/<owner>/<repo>.git`) and authenticates with the token you enter. `sbx` copies the
host clone's `origin` into the sandbox on every start, so the launcher switches the host clone's `origin`
to HTTPS while it sets the sandbox up and restores your SSH URL at the end; a git `insteadOf` rule in the
sandbox keeps it on HTTPS across later restarts. An HTTPS
`CANTON_REPO_URL` also works on the host, but only if your host git has HTTPS credentials. Without them,
`git clone` asks for a username.

> Note: the OSS repo's `main` is updated in batches. Newer code often first appears in snapshot branches
> such as `main-open-source-<date>`. If you need it, rebase in the sandbox:
> `git fetch origin && git rebase origin/main-open-source-<date>`.

Inside the sandbox, build and test through the nix env, e.g. `direnv exec . sbt compile`.

## Scripts

| Script | What it does |
|--------|--------------|
| `scripts/build-template.sh [base\|canton]` | Build (and load) the sbx templates from `docker/`. |
| `scripts/create-canton.sh <branch>` | Create or resume the Canton sandbox for a branch (see above). |
| `scripts/set-github-token.sh <sandbox>` | Set or replace the GitHub token for one sandbox only. Prompts; doesn't use your host `gh` login. |
| `scripts/pull-from-sandbox.sh [--force] [--branch <b>] [<clone>]` | Copy **committed** work from a sandbox into its host checkout `workspace/canton-*`, fast-forward only. With no name, it syncs all clones. `--force` resets a diverged host branch (never a dirty tree). Not needed if the sandbox only amended/rebased commits you already pulled: that resets automatically and prints the old tip. |
| `scripts/push-agent-files.sh [--dry-run] [--force] <sandbox>` | Repo → sandbox: install `claude/CLAUDE.md`, `claude/statusline.sh`, `claude/bin/*`, `agents/`, `skills/` and MCP servers. |
| `scripts/pull-agent-files.sh [--dry-run] [--force] <sandbox>` | Sandbox → repo for the same files; review and commit the result. |
| `scripts/sync-agent-files.sh [--dry-run] [--force] <sandbox>` | Both ways: for each file, the newer side wins. Exits with status 2 on conflicts. |
| `scripts/ensure-nix-daemon.sh <sandbox>` | Start the nix daemon if it isn't running. Also repairs older sandboxes that hang on startup. |
| `scripts/meta/pull-from-sandbox.sh [--force] [--branch <b>] [<sandbox>]` | Like `pull-from-sandbox.sh`, but for a sandbox developing **this** repo. |

Agent-file sync safety: a file is overwritten only when its content differs and the other side is newer.
A host file with uncommitted changes is never overwritten. Nothing is deleted, and overwritten files are
backed up (`workspace/.agent-backup/` on the host, `~/.claude/.cantonik-backup/` in the sandbox).

### Typical loop

```bash
scripts/create-canton.sh my-feature        # work with the agent, commit inside the sandbox
scripts/pull-from-sandbox.sh my-feature    # bring commits to workspace/canton-my-feature, push from the host
scripts/pull-agent-files.sh canton-my-feature   # if you improved CLAUDE.md/skills in the sandbox; then commit here
sbx rm canton-my-feature                   # only after pulling: unpulled commits are lost
```

## GitHub token (read-only for one repo)

The token you enter in `create-canton.sh` or `set-github-token.sh` is stored as an sbx secret
**scoped to that sandbox only** (`sbx secret set github --sandbox <name>`). Inside the sandbox it is visible
as `GH_TOKEN` to `git` (through `gh auth git-credential`) and `gh`. An AI agent runs there, so give it the
smallest possible token: **read-only, one repository, short expiry**. Commits still leave through
`pull-from-sandbox.sh`, and you push them from the host with your own credentials.

Create a **fine-grained personal access token**. Don't use a classic token: its `repo` scope grants write
access to every repo you can reach.

1. Open <https://github.com/settings/personal-access-tokens/new> (Settings → Developer settings →
   Personal access tokens → Fine-grained tokens → Generate new token).
2. **Token name**: e.g. `sbx canton-my-feature`. **Expiration**: as short as practical (e.g. 7–30 days).
3. **Resource owner**: the owner of the repo.
   - OSS Canton (public): your own account is fine.
   - Closed-source repo: pick the **organization** that owns it. If the org requires approval, the token
     stays *pending* until an org admin approves it and won't work until then.
4. **Repository access**:
   - Closed-source: **Only select repositories** → select just that one repo.
   - OSS Canton: **Public repositories** (read-only access to public repos), or *Only select repositories*
     if the owner is an org you belong to.
5. **Permissions → Repository permissions**: set **Contents: Read-only**. GitHub adds
   **Metadata: Read-only** automatically. Leave everything else at *No access*, and add no account permissions.
6. **Generate token**, copy it, and paste it at the hidden prompt. Don't put it in shell history, files, or
   the repo.

Check the token's access without leaving it in your history:

```bash
read -rs T; GH_TOKEN=$T gh api repos/<owner>/<repo> --jq .full_name; unset T   # prints the name = can read
```

Replace or rotate it later with `scripts/set-github-token.sh <sandbox>`. When the sandbox is done, revoke
the token at <https://github.com/settings/personal-access-tokens>.

Limits of a read-only token: the agent can fetch but can't `git push`, open PRs, or comment through `gh`.
That is intended. If you really need it to push, create a separate token with **Contents: Read and write**
(plus **Pull requests: Read and write** for PRs), still limited to the one repo.

## Repo layout

| Path | Contents |
|------|----------|
| `claude/CLAUDE.md` | global agent memory, installed as the sandbox's `~/.claude/CLAUDE.md` |
| `claude/bin/` | helper binaries installed to `~/.local/bin` (Metals MCP launchers) |
| `claude/mcp-servers.json` | user-scope MCP servers synced into the sandbox's `~/.claude.json` |
| `agents/*.agent.md`, `skills/<name>/SKILL.md` | shared agents and skills |
| `docker/` | template Dockerfiles |
| `docs/NETWORK-ALLOWS.md` | domains the sandbox firewall needs |
| `workspace/` | host clones and template tars (not committed) |
