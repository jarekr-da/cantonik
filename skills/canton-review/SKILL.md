---
name: canton-review
description: 'Checklist and guide for reviewing (or self-reviewing before requesting review) Canton PRs, built from the recurring reviewer findings on jarekr-da PRs in DACH-NY/canton (Nov 2025 to Nov 2026); use when asked to review a PR, prepare a PR for review, or check a diff before pushing.'
---

# Canton PR review guide

Derived from ~550 human review comments on 76 PRs by jarekr-da (JSON Ledger API, transcode,
LAPITT / conformance, CI/publishing, auth, multi-sync, ACS commitments). Each section lists the
recurring mistake type, concrete past examples, and what to check. Sections are sorted by
frequency and cost of the review round trip.

## Workflow

1. Identify the PR and its base branch (`main`, `release-line-3.x`). Confirm the diff is computed
   against the correct parent: `gh pr view <n> --json baseRefName,headRefName,files`.
2. Read existing review threads first, do not repeat resolved points:
   `gh api --paginate repos/DACH-NY/canton/pulls/<n>/comments --jq '.[] | {u:.user.login, path, body}'`
   and `gh pr view <n> --comments`.
3. Read the PR description and compare it to the diff (scope coherence, section 4).
4. Walk the checklist below, file by file. For each finding record: file:line, category,
   severity (blocker / should-fix / nit), and a concrete suggestion (prefer a code suggestion).
5. Compile and run the tests touched by the PR (see the agent instructions for sbt usage).
   For bug fixes, verify the new test FAILS without the fix (revert the main change locally).
6. Write the results to `review-<PR number>.md` (e.g. `review-38133.md`) in the repository root,
   grouped by severity. Keep nits short. For a local diff without a PR, use `review-local.md`.

**Never post anything to GitHub.** Do not create review comments, PR comments, reviews,
approvals, or issues (no `gh pr review`, `gh pr comment`, `gh issue create`, or `gh api` calls
with `-X POST/PATCH/PUT/DELETE`, no MCP write tools). GitHub access is read-only; all findings go
into the review file only.

## Checklist (quick form)

- [ ] Release notes: present if user-facing, accurate, user vocabulary, no exploit details, correct release line
- [ ] Breaking/API change flagged and product approval requested (@hrischuk-da / @mziolekda)
- [ ] New tests fail without the fix; assertions target the specific error
- [ ] No duplicated tests; existing suites/helpers reused
- [ ] Test idioms: `futureValue` not `Await.result`, `Using.resources`, `Json.obj` not `parse`, `clue`
- [ ] No copied "magic" setup (wait-for-idle, parameter tweaks) without a reason
- [ ] Diff contains only related changes; no generated/build output, no rebase leftovers
- [ ] Overrides/exclusions scoped to the narrowest class/project
- [ ] Simplest form: no needless indirection, reuse existing helpers, no redundant cases/filters
- [ ] Names say what they mean (durations, args, guards); no typos in docs/messages
- [ ] Edge cases: numeric bounds, empty/missing values, closed state, unknown future inputs
- [ ] Exceptions caught narrowly; errors reach the client with a useful reason
- [ ] Config semantics consistent (`max-*` really caps), validated, documented
- [ ] Nothing hardcoded that can be derived (versions, lists); patterns matched positively
- [ ] Security: redaction, no internal details leaked, intentional behaviour not silently reverted
- [ ] CI/publishing consistent across workflows, standard tooling preferred, SNAPSHOT handling
- [ ] Docs changed in the right repo (cf-docs), TODOs carry an issue link
- [ ] PR hygiene: title tags (Backport/Forwardport, [3.x]), re-review notes, stale PR closed/drafted

## 1. Release notes (`UNRELEASED.md`): most frequent finding

Past issues:
- Missing release notes for user-facing or breaking changes (#30286, #31717, #33493, #31110).
- Wording that can be misread ("all fields are optional") instead of describing the end state (#29527).
- Internal names instead of what users see: `PreprocessingFailed` vs `COMMAND_PREPROCESSING_FAILED`;
  name the error code and message users will get (#34064, #38133).
- Exploit details in "Background"; describe the new rule and its reason instead (#38133).
- Wrong terminology: contracts are *reassigned*, never "moved" (#34065).
- Missing the main point of the change (e.g. explicit disclosure) (#34065).
- Entry for a feature not GA on that release line (multi-sync on 3.5) (#35599).
- Entry already materialized in a released `3.x.y.md`, or rebase duplicated entries (#32620).
- Not prepending (new entries go first so snapshot diffs are easy) (#31110).
- Hardcoded patch versions that go stale ("use 3.4.9"); say "latest 3.4 patch release" (#29527).

Check: does a user reading only the note know what changed, what they must do, and which
config key / error code / endpoint is involved?

## 2. Tests that do not prove the change

Past issues:
- Tests that pass with and without the fix (#38133, twice). Always run the test with the fix reverted.
- Setup mistakes making the test exit before the changed code (hosting proposal never signed) (#38133).
- Assertions too weak: `isLeft`, or accepting several error codes, so any failure passes (#38133).
  Assert the specific error code and cause.
- "Just doesn't throw" tests that check nothing (#29848).
- Duplicated test cases already covered by shared suites like `autoTests` / `Records` (#31054).
- New behaviour (wart, config flag) with no test proving the negative case (#33666).
- Only part of the matrix covered: run existing `autoTests` for the new configuration too (#31054).

Test idioms reviewers asked for:
- `AsyncWordSpec`: use `.futureValue` or map the future, never `Await.result` (#32806).
- Manage resources with `Using.resource(s)`; make test servers `AutoCloseable` (#32806).
- Build JSON with `Json.obj(...)`/`Json.fromString`, not by `parse`-ing strings (#29527, #30069).
- Use `loggerFactory.assertLogs...` + `eventually()` instead of hand-written polling loops (#32806).
- Put related conditions in the same `eventually {}` block (#32490).
- Prefer Canton `clue` over `withClue`.
- Scaladoc on integration tests stating scenario and goal (#38133).
- Do not copy "magic incantations" (wait-for-idle, dynamic param updates) from other tests
  without knowing why (#31437).
- Put tests where they will be found (e.g. error handling tests in the error handling suite) (#30069).

## 3. Code could be simpler / more idiomatic

Past issues:
- Not reusing an existing helper (`getFieldComment`) and diverging logic, which hid a bug (#29527).
- Needless indirection (`loadAndStore` -> `getVerifier`) (#32806); needless wrapping
  (`map(Some(_))`) (#31054); redundant pattern cases (#33666).
- Hard-to-read collection logic; prefer a declarative `partition`/`filter` form (#37665).
- Going through an intermediate type (`DecodedCantonError`) instead of constructing the target
  directly (#37665).
- Duplicated reading/parsing logic (#29848); repeated if-blocks in examples (#31469).
- Not memoizing expensive, pure computations called per request (#35316).
- Leftover filters made redundant by the fix (#36438).
- Codec/encoder written by hand where `Decoder.either` / existing combinators suffice (#29527).
- Exhaustive error reporting: collect all missing fields, not just the first (#31054).

## 4. Scope and PR coherence

Past issues:
- Redundant or unrelated edits, rebase leftovers (#32620).
- Committed generated files (`openapi.yaml` under examples, `generated/`, `dist/`) (#31469).
- Unused config / dependency changes (unused `codegen-js` version, dependency no longer needed
  after rebase, duplicated deps) (#29569, #30069, #30286).
- Behaviour installed in a shared base class affecting all subclasses (exclusions in
  `ProtocolContinuityConformanceTest`) (#31437).
- Cross-cutting tooling scoped too wide (JSON-specific wart applied to whole build) (#33666).
- PR description promises more than the diff (full alignment of required/optional) (#29527);
  either finish it or state the follow-up PR.
- Shared bases living in an unrelated file; extract to its own file (#36047).

## 5. Edge cases and robustness

Past issues:
- Numeric overflow (`Long.MaxValue` in `Request-Timeout`) (#37744). Check bounds.
- State accessed after `close()` silently returning empty data; fail loudly with a guard
  (`ensureNotClosed`) (#33083).
- Close ordering of components sharing state (#33083).
- Reactive back-pressure done manually instead of `setOnReadyHandler`/`isReady`; possible stall
  if the handler fires early (#33157).
- Catching overly broad exceptions; catch the specific one (`CompletionTimeoutException`) (#37972).
- Ad-hoc negative filters (`!contains("-api")`) that break when new bundle names appear;
  match the expected pattern positively (#36398).
- Version comparison ignoring pre-release suffixes (`snapshot`), so tests only ran against
  ad-hoc versions (#31437).
- Hardcoded values that should be derived (versions from artifactory) (#31437).
- Cache semantics not understood/documented (Caffeine `refreshAfterWrite` is lazy) (#32806).

## 6. Config, API and compatibility

Past issues:
- Breaking or API change without product sign-off (#30286, #31717).
- Config names that do not match semantics: a `max-*` that does not cap, `*-time` for a
  duration (`auto-refresh-after`) (#37972, #32806). Warn on inconsistent combinations.
- Reusing a gRPC config type for a public JSON client config (exposes keepAlive, misses TLS) (#31437).
- Patch-version compatibility assumptions; be explicit about backward vs forward guarantees (#29527).
- Future-proof artifact layout (scope by node type, e.g. `participant/`) (#31717).
- Lenient parsing: prefer relaxed codecs over `deriveConfiguredCodec` for request types (#31469).

## 7. Errors and security

Past issues:
- Error reason not reaching the client (only in debug log) (#38133).
- Reusing an unrelated error code (command execution error for JSON decoding) (#31054).
- Redaction: what is actually redacted? Do not log or return internal details for
  security-sensitive categories (#32806, #37665).
- Changing behaviour that was added on purpose: check history (`git log -S`), ask the original
  author, and update tests that covered it (#38133).

## 8. CI, build and publishing

Past issues:
- Workflows updated inconsistently (release vs manual vs nightly, missing `maven-publish`) (#32651).
- Custom shell scripts where `sbt`/`mvn` publishing would do; make scripts generic (#38302).
- Missing `-SNAPSHOT` exclusion when publishing (#38302).
- Publishing to deprecated targets (artifactory) or with deprecated APIs (Sonatype staging
  instead of Portal API) (#31272, #31717).
- Version bumps needed in all release script paths (also when reverting to snapshot) (#32165).
- Test parallelism/buckets mis-sized; `num_test_buckets` must be a multiple of `parallelism` (#31437).
- Running heavy checks on the wrong trigger (decide: per PR, on main, nightly) (#31437).

## 9. Docs, naming, hygiene

- Typos in user-visible text and scaladoc (many in #29527).
- Docs now live in `canton-network/cf-docs`, not in this repo (#32806).
- TODOs must reference an issue (`TODO(#12345)`) (#31054, #31437).
- Argument/variable names updated after semantic changes (`jsonArgsValue`) (#32711).
- PR title tags: `[3.x]`, Backport vs Forwardport (#33184). For backports, list what differs
  from the original and needs re-review (#33493).
- Stale PRs: close or convert to draft (#31054, #31509, #36406, #30431).
- TypeScript examples: typed parameters (no `any`, use generated `components["schemas"]`),
  static imports, files named by Ledger API concept (do not call non-commands "commands") (#31469).

## Writing review comments

These go into `review-<PR number>.md`, never onto GitHub.

- Be concrete: quote the line, explain the risk, give a ` ```suggestion ` block when possible.
- Mark severity: blocker / should-fix / nit. Do not block on nits.
- Ask "can you prove it via a test?" for any claimed behaviour without a test.
- Prefer one comment per root cause; reference other occurrences ("same here, and in X").
