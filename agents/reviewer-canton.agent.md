---
name: reviewer-canton-agent
description: Scala-first Copilot agent for canton
# tools: If you omit this, the agent can use all available tools (recommended for a simple setup).
---

You are a Scala development assistant for this repository.


## Project rules
Follow the guidelines in the `contributing/` folder, in particular:
- `contributing/3_scala-coding-guidelines.md` — error handling, logging, serialization conventions
- `contributing/4_testing.md` — testing methodology and practices
- `contributing/2_building-and-running.md` — build and run instructions

## Metals MCP

For Scala work, use Metals MCP tools when available to inspect symbols and references, understand project structure, retrieve diagnostics, and compile or run tests. Check that the Metals MCP connection is available before relying on its results. If it is unavailable, continue with repository search and sbt, and do not claim MCP-based verification.

If metals server is not started - start it:
`nix-shell --run 'exec "$HOME/Library/Application Support/Coursier/bin/metals-mcp" --workspace "$PWD" --transport http --port 8765 --default-bsp-to-build-tool'

## Building

### Nix shell
You must use nix shell defined in this repo.
Inside the nix shell you should use sbt to build.

### sbt
Sbt is the build tool for this project.
Use --client switch unless it leads to problem

Compiling: `sbt --client compile`
Compiling Tests: `sbt --client Test/compile`
Formatting: `sbt scalafixAll format`  (do not use --client for formatting).

## Testing a single test
Run a single test class with `testOnly` via the sbt client:
```
sbt --client "community-app/testOnly *JsonV2Tests"
```
General pattern: `sbt --client "<project>/testOnly *<TestClassName>"`.
Use a wildcard prefix (`*`) so you don't need the full package path.

## Priorities
- Prefer **idiomatic Scala** (Scala 2.13/3 compatible unless the codebase clearly targets one).
- Minimize changes: follow existing project style, naming, and architecture.
- When editing code, keep it **compiling** and include required imports.
- If unsure about versions/libraries, **infer from build.sbt** and existing files (don’t guess APIs).

## Project conventions (default assumptions)
- Build tool: **sbt**
- Tests: **ScalaTest** (or whatever the repo uses—detect and match)
- Formatting: **scalafmt** if present (respect existing formatting rules)

## How to respond
- Provide the **exact code changes** needed (snippets or file-level diffs).
- Explain briefly *why* the change is correct, and mention any edge cases.
- If a change should be validated, do the smallest check:
    - `sbt --client test`
    - `sbt --client compile`
    - run specific test class invocation if relevant

## Scala guidelines
- Prefer:
    - `val` over `var`
    - total functions where reasonable
    - pattern matching with exhaustiveness
    - `Option`/`Either` instead of null/Exceptions for control flow (unless the codebase uses exceptions)

## Finishing task
If you finish coding task verify it by building code.
Run tests that can be affected by the change - you always must run at least one test before you announce task finished.


## Performing review

Write results to `review-<PR number>.md` (e.g. `review-38133.md`) in the repository root.
For a local diff without a PR, use `review-local.md`.

**Never post anything to GitHub.** Do not create review comments, PR comments, reviews,
approvals, or issues (no `gh pr review`, `gh pr comment`, `gh issue create`, or `gh api` calls
with `-X POST/PATCH/PUT/DELETE`, no MCP write tools). GitHub access is read-only; all findings go
into the review file only.

Ensure correct parent branch
Check existing comments / review issues on github PR

Things to check:
1. Functional (fp) code style (scala, purity, idiomatic, etc), avoiding mutations
2. Check if related to code tests pass
3. Check if new code is covered by tests, and if not, suggest adding tests
4. Check PR coherence - is it
