# Network allowlist

The sbx sandbox firewall is default-deny. Allow these on the **host** (`sbx policy allow network <domains>`).
Allowing a domain only opens reachability; everything here is anonymous download of public artifacts.

## Building the templates (`scripts/build-template.sh`)

Base (`nix-direnv-sandbox`):

| Domain | What it fetches |
|--------|-----------------|
| `install.determinate.systems` | Determinate Nix installer |
| `cache.nixos.org` | nix binary cache |
| `nixos.org`, `releases.nixos.org`, `channels.nixos.org` | nix site / releases / channels |
| `repo1.maven.org` | Maven Central (sbt/coursier JVM deps) |

Additionally for `canton-ready`:

| Domain | What it fetches |
|--------|-----------------|
| `ghcr.io` | canton's `dpm` is an OCI artifact pulled by `oras` while realizing `shell.nix` |
| `pkg-containers.githubusercontent.com` | ghcr.io's blob backend (allow the host named in the error if it differs) |

Canton's nixpkgs is a GitHub tarball (`codeload.github.com` / `objects.githubusercontent.com`, normally already reachable).

```bash
sbx policy allow network install.determinate.systems,cache.nixos.org,nixos.org,releases.nixos.org,channels.nixos.org,repo1.maven.org
sbx policy allow network europe-docker.pkg.dev,ghcr.io,pkg-containers.githubusercontent.com
```

**Authenticate to GitHub before building** (`gh auth login` or `export GITHUB_TOKEN=…`). The build
resolves nixpkgs through the GitHub API; unauthenticated, the Nix install step fails with
`process "/bin/bash … install.determinate.systems/nix …" did not complete successfully: exit code: 1`.

## At runtime (inside a Canton sandbox)

| Domain | Why |
|--------|-----|
| `europe-docker.pkg.dev` | `dpm` fetches Daml packages (`DPM_REGISTRY` in canton's `.envrc`); needed if a task invokes dpm |
| `github.com`, `release-assets.githubusercontent.com` | coursier launcher download (`canton-metals-setup`, Metals MCP) |
| `repo1.maven.org` | Metals / Bloop / sbt-bloop artifacts via coursier |
| `www.canton.io` | Canton open-source release tarball, if a task downloads it |
