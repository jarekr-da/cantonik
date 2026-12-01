# Canton dev environment (baked into the canton-ready template)

This is baked into the template's user memory (`~/.claude/CLAUDE.md`) so it applies in EVERY
canton-ready sandbox — including `sbx run --clone`, where the repo is cloned fresh into the container
and no project CLAUDE.md is present. It targets the OSS repo
[`digital-asset/canton`](https://github.com/digital-asset/canton).

## When asked to build: run these immediately, no exploration needed

```bash
direnv allow                                        # approves .envrc — required on every fresh clone
direnv exec . bash -c \
  'set -o pipefail; export SBT_OPTS="-Xmx8G -Djavax.net.ssl.trustStore=$(jvm-trust-proxy-ca) -Djavax.net.ssl.trustStorePassword=changeit"; mkdir -p .build-logs; stdbuf -oL -eL sbt --client compile 2>&1 | tee .build-logs/compile.log'
```

Use this same `SBT_OPTS` (heap + truststore) for **every** sbt invocation below, not just compile.

### Sandbox prerequisites (check before the first build)

1. **nix daemon must be running** (the template starts it at boot and from each shell via `nix-daemon-ensure`).
   If `[ -S /nix/var/nix/daemon-socket/socket ]` fails, direnv errors with
   `opening lock file "/nix/var/nix/db/big-lock": Permission denied` and the toolchain is missing.
   Run `nix-daemon-ensure`; on an older image start it by hand:
   `sudo -n sh -c 'nohup /nix/var/nix/profiles/default/bin/nix-daemon >/tmp/nix-daemon.log 2>&1 &'`
2. **JVM must trust the sandbox proxy CA.** HTTPS goes through `gateway.docker.internal:3128`, which
   re-signs TLS with a "Docker Sandboxes Proxy CA" (`/usr/local/share/ca-certificates/proxy-ca.crt`).
   The nix JDK's own `cacerts` lacks it, so sbt downloads (e.g. `ThisBuild / z3Install`) fail with
   `PKIX path building failed`. `jvm-trust-proxy-ca` (see below) builds the truststore. If that helper is
   missing (old image), build one by hand and use its path instead of `$(jvm-trust-proxy-ca)`:
   ```bash
   direnv exec . bash -c 'JH=$(dirname $(dirname $(readlink -f $(which java)))); mkdir -p ~/.config/canton;
     cp $JH/lib/security/cacerts ~/.config/canton/truststore.jks; chmod u+w ~/.config/canton/truststore.jks;
     keytool -importcert -noprompt -alias sbx-proxy-ca -file /usr/local/share/ca-certificates/proxy-ca.crt \
       -keystore ~/.config/canton/truststore.jks -storepass changeit'
   ```
   Never disable certificate verification instead. If an sbt server was already started without the
   truststore, `sbt --client shutdown` first.
3. **Check sbt's real exit status** (`set -o pipefail`, no trailing `| tail`) — a piped wrapper can
   report exit 0 while the build failed.

Use `direnv exec . bash -c '...'` — not `direnv exec . sbt ...` directly, and never `nix develop`
directly. Do not check `which sbt`. Do not skip `direnv allow`.

`direnv allow` only *trusts* the `.envrc`; it does not keep the env loaded. Each Bash command here
runs in a fresh non-interactive shell with no direnv prompt hook, so the project env (the nix
toolchain PATH, `DAML_VERSION`, `DPM_REGISTRY`, the z3 `LD_LIBRARY_PATH`, the locale vars) must be
re-applied **every** command via `direnv exec .` — a bare `sbt …` after `direnv allow` runs without
any of it (in fact without `sbt` at all — it lives only in the nix shell).

**Why direnv and not `nix develop -f shell.nix`:** the nix dev shell gives you the *toolchain* (sbt,
JDK 21, python, z3, …) but does **not** set the build-critical vars canton's `.envrc` derives:

- `DAML_VERSION` / `DPM_REGISTRY` — read from `project/project/DamlVersions.scala`; the daml/dpm
  build steps need them.
- `LD_LIBRARY_PATH=target/z3` (+ `DYLD_LIBRARY_PATH`) — exposes the z3 native libs; set by
  `shell.nix`'s `shellHook`, which a bare `nix print-dev-env` reproduces but `direnv` wires cleanly.
- `git config core.hooksPath .hooks` — `.envrc` sets it so the repo's git hooks are active.

## SBT heap — you must set `SBT_OPTS` yourself

Canton's `.sbtopts` deliberately sets metaspace/stack/code-cache but **not** the heap (`-Xmx`), with a
comment telling each dev to export it themselves. direnv does **not** set it either. So **always**
`export SBT_OPTS="-Xmx8G -Djavax.net.ssl.trustStore=$(jvm-trust-proxy-ca) -Djavax.net.ssl.trustStorePassword=changeit"` (as above) before sbt — without a big heap, sbt OOMs on this codebase.
Lower it if the machine has little RAM; raise it (e.g. `-Xmx12G`) for heavy integration tests.

## JVM must trust the sandbox proxy CA — use `jvm-trust-proxy-ca`

The sandbox firewall proxy re-signs all HTTPS with its own CA. curl/nix/node trust it, but the JDK uses its
own cacerts, so JVM downloads (e.g. the `z3Install` zip, coursier/maven fetches) fail with
`PKIX path building failed`. The template ships `jvm-trust-proxy-ca`: run **inside the dev shell** (it needs
the nix JDK's `keytool`), it builds a truststore = JDK cacerts + proxy CA and prints its path. That is what the
`-Djavax.net.ssl.trustStore=$(jvm-trust-proxy-ca) -Djavax.net.ssl.trustStorePassword=changeit` part of the
`SBT_OPTS` above does — keep it in every sbt command. Like the heap, it is locked in when the sbt server
boots; if sbt was started without it, `sbt --client shutdown` and rerun.

## Nix daemon

nix commands (and so `direnv exec .`) need the nix daemon. It should start by itself; if you see
"cannot connect to socket /nix/var/nix/daemon-socket/socket", run `nix-daemon-ensure` and retry.

## Common sbt commands

**Prefer `sbt --client`** for compile/test: it talks to a persistent, warm sbt *server* instead of
booting a fresh JVM per command — canton's recommended flow, and far faster across the many commands
an agent runs. Two caveats: the first `--client` call boots the server and locks in the `SBT_OPTS`
heap + `.sbtopts` from that moment (to change the heap, `sbt --client shutdown` then rerun); and if
the client can't reach or boot the server, just drop `--client` for a one-shot `sbt --batch …`.

- `sbt --client compile` — production code. `sbt --client Test/compile` — production + test code.
- `sbt --client <project>/compile` — one subproject, e.g. `community-common/compile`,
  `community-participant/compile`. Canton's project IDs already use dashes (`community-app`,
  `community-common`, …) and map to the repo layout — use them as-is.
- `sbt scalafixAll format` — the canonical **format** command (scalafix rewrite + scalafmt + license
  headers) run as ONE invocation. **Don't use `--client` for formatting**, and `compile` at least
  once first (scalafix needs a prior compile).
- `sbt --client bundle` — builds the community + enterprise release bundles under
  `community/app/target/release/canton`.

Canton compiles with Wartremover and treats **unaccounted warnings as build failures** — a clean
compile means no new warnings. Fix warnings rather than suppressing them.

## Tests

**Never run bare `sbt test`** — it runs for hours and consumes huge memory. Always scope to a class
or package, and **run at least one affected test before calling a task done** (a clean compile isn't
enough):

```bash
direnv exec . bash -c 'export SBT_OPTS="-Xmx8G -Djavax.net.ssl.trustStore=$(jvm-trust-proxy-ca) -Djavax.net.ssl.trustStorePassword=changeit"; sbt --client "community-app/testOnly *SimplestPingBftOrderingIntegrationTestH2"'
```

- **Wildcard the class name** — `*<TestClassName>` matches without the full package path, e.g.
  `"community-app/testOnly *JsonV2Tests"`. Package globs also work:
  `"testOnly com.digitalasset.canton.mypackage.*"`.
- **Integration tests** live under `com.digitalasset.canton.integration.tests` in the `community-app`
  project. `sbt pingTest` is a ready alias for a quick smoke integration test
  (`*SimplestPingBftOrderingIntegrationTestH2`).
- Some suites use static time / a `SimClock` (sim-time) rather than the wall clock; pick the variant
  the test class name/config implies. If asked to run tests with no class named, ask which.

## Project docs & Scala style

Canton's own `contributing/` folder is authoritative — consult it rather than guessing:
`contributing/2_building-and-running.md` (build/run), `contributing/3_scala-coding-guidelines.md`
(error handling, logging, serialization), and `contributing/4_testing.md` (testing methodology).

Write idiomatic Scala that matches the surrounding code: prefer `val` over `var`, `Option`/`Either`
over null/exceptions for control flow, and exhaustive pattern matches. Keep changes minimal and
compiling (include the imports), and infer library/API versions from `build.sbt` and nearby files
rather than guessing them.

## Ledger JSON API v2 module (`community/ledger/ledger-json-api/`)

If a task touches the Ledger JSON API v2 (Scala 2.13 + Tapir + Circe + ScalaPB), mind its extra
conventions:

- Endpoints are Tapir values in a `Js*Service` companion (added to its `documentation` list); the
  `Js*Service` class wires handlers with `withServerLogic`. `JsVersionService.scala` is the simplest
  template; `V2Routes.scala` shows how services compose.
- Codecs: `deriveRelaxedCodec` (fills missing JSON fields with proto defaults) for ScalaPB case
  classes, `deriveConfiguredCodec` for JS mirror classes; protobuf enums use
  `stringEncoderForEnum`/`stringDecoderForEnum`, never the relaxed codec. A message carrying Daml
  records (`Value`/`Record`) gets a mirror case class + a `ProtocolConverter` in
  `ProtocolConverters.scala`.
- **After changing endpoints, regenerate the OpenAPI/AsyncAPI docs and run the golden-file test**
  `*JsonApiReferenceDocsTest`, plus `*OpenapiTypesTest` and any `*ProtocolConvertersTest`. URL/query
  params are `kebab-case`, JSON fields `camelCase`; avoid the legacy `Js` prefix for new classes.

## Metals MCP (code navigation)

A standalone Metals MCP server (`metals-mcp` 1.6.9 via coursier) is registered at user scope as
`metals` (command `~/.local/bin/metals-mcp-canton`, stdio, **Bloop** build server). Prefer its tools
over grep for Scala semantics: `glob-search`/`typed-glob-search` (find a symbol by simple name),
`inspect` (members/signatures by FQCN), `get-docs`, `get-usages`, `get-source`, `find-dep`,
`list-modules`, `compile-file`/`compile-module`, `test`. Pass `module` (a build target from
`list-modules`, e.g. `ledger-api-core`) to scope a query.

- **Per-clone setup** is started in the background by `create-canton.sh` on the host (log:
  `/tmp/canton-metals-setup.log`; it also installs `cs`/`metals-mcp` on first use). **Run it yourself if it
  hasn't finished/was skipped, and after build changes such as new modules or dependencies:** run
  `canton-metals-setup` in the repo root (writes gitignored `project/metals.sbt` with sbt-bloop
  2.1.2 and runs `sbt --client bloopInstall`, about 2 min), then reconnect the server via `/mcp`.
  Without `.bloop/` the wrapper exits immediately with that hint.
- **Search works right after startup** (~25 s to index). **Usages and other compiler-backed answers
  need Bloop to have compiled the module first** (`compile-module`); before that `get-usages`
  returns an empty result rather than an error, so don't read emptiness as "no usages".
- **Bloop compile is not the authoritative build:** it can't load canton's custom Wartremover rules
  (`load failure warts = (com.digitalasset.canton.DiscardedFuture ... not found)` in the log), so a
  clean `compile-module` can still fail under sbt. Use Metals compile for fast feedback only and
  verify with `sbt --client <project>/compile` before calling work done.
- **Why Bloop, not sbt BSP:** `metals-mcp` aborts if build import takes more than 2 minutes (hard-coded in
  `StandaloneMcpService.start`); canton's sbt `buildTarget/sources` alone takes ~2.5 min. If
  `.metals/metals.log` shows `Connected to Build server: sbt` followed by
  `Fatal error in MCP server ... Future timed out after [2 minutes]`, Metals remembered sbt BSP as
  the chosen server: delete `.metals/` (gitignored cache), re-run `canton-metals-setup` (an sbt-BSP
  connection also rewrites `project/metals.sbt` to sbt-metals, dropping sbt-bloop) and reconnect.
- Bloop runs its own JVM (`-Xmx8G`) next to the sbt server (8G); one Metals instance per checkout.
  Logs: `.metals/metals.log`.

## Reading logs (canton, build)

Canton writes to `log/` (e.g. `canton.clog`), with `lnav` formats in the repo (`canton.lnav.json`,
`canton-json.lnav.json`). `lnav` is baked into the template's `agent` profile (on PATH everywhere, no
dev shell needed), but it **needs a real TTY** — Claude Code's shell isn't one, so interactive `lnav`
refuses to open. From inside the agent use headless mode: `lnav -n log/canton.clog` (or `tail`/`grep`).
For an interactive view, the human runs `sbx exec -it <name> bash` then `lnav log/` from a host terminal.

(Use the baked `lnav`; it's architecture-correct for this sandbox. To load canton's log formats for a
headless query you can `lnav -i canton.lnav.json` once.)

## Commits

- **Work on a feature branch, never local `main`/`master`** — canton's `.hooks/pre-commit` blocks
  commits to them (and `.hooks/pre-push` blocks pushing to them). Create/switch to a branch first.
- Write a **descriptive** message: a succinct first line ending with the main issue number in
  parentheses, e.g. `New command for in-flight submissions (#19592)`. Avoid `wip`/`addressing comments`.
- Verify `git config user.name` / `user.email` are set before committing — if missing, stop and have
  the user set them.
- Follow the repo's **[`AI_POLICY.md`](https://github.com/digital-asset/canton/blob/main/AI_POLICY.md)**:
  you are accountable for every line; self-review aggressively; keep PR descriptions concise and free
  of padded AI prose; don't open a PR you wouldn't have opened without AI help. PRs opened
  autonomously by a bot need **two** human reviews.

## Git & PRs

You must not push and create PRs, unless asked.
Generally do not commit also unless asked.

## If nix commands fail

Check the daemon: `[ -S /nix/var/nix/daemon-socket/socket ] && echo running || echo missing`.
In a template sandbox it starts at boot; logs are at `/tmp/nix-daemon.log` (or `/var/log/nix-daemon.log`).

## Shared agents & skills (installed by cantonik)

The cantonik wrapper repo (`scripts/push-agent-files.sh`), not the template image, installs into
the sandbox: this file, the agents in `~/.claude/agents/`, and the `canton-review` skill. The skill
goes into the **project's** `.claude/skills/` (not `~/.claude/skills/`, which only holds
claude.ai-synced skills under `synced/`). It stays out of `git status` via a `/.claude/` line in
`.git/info/exclude`, so it is untracked — a fresh clone lacks it until the script runs again.

- Skill `canton-review` — checklist for reviewing a Canton PR or self-reviewing a diff before
  pushing. Use it when asked to review a PR or prepare one for review.
- Agents `reviewer-canton-agent` (`reviewer-canton.agent.md`) and `scala-canton-agent`
  (`minimal-canton.agent.md`) — Scala-first agents for this repo.

Other skills in `.claude/skills/` (e.g. `investigate-flaky-test`, `polish-release-notes`) are
**tracked in the canton repo itself** and arrive with upstream `[main] Update …` sync commits —
they are not installed by cantonik.
