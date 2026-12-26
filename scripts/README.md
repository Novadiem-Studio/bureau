# Usage snapshot (statusLine)

`scripts/statusline-usage.sh` is the Claude Code `statusLine` command. Claude Code pipes a
JSON payload on stdin after each API response; the script extracts the 5-hour and 7-day
`rate_limits` fields, writes `~/.novadiem/usage-snapshot.json` in the standard schema, and
prints a compact status bar. No external app, no keychain prompts, no launchd agent needed —
Claude Code itself (the token owner) hands the numbers over directly.

The status line updates the snapshot after every API response, but only where a status
line renders (the terminal CLI).

**Second writer: `scripts/usage-snapshot-hook.sh` (issue #109).** The desktop app's Code tab
never runs the status line, so a run driven from there would read whatever the last terminal
session wrote. This hook covers that gap. Register it on `PostToolUse` and `Stop` with
`"async": true`. Hooks fire in the desktop app, the CLI and subagents. A hook payload has no
rate-limit figures, so it reads them from the ClaudeUsage app's local API
(`127.0.0.1:47291/usage`). It fetches at most once a minute, writes `source: "claudeusage-hook"`
in the same schema, never replaces a snapshot newer than ClaudeUsage's `lastUpdated`, and
writes nothing if ClaudeUsage reports a different account from the session's login. When
ClaudeUsage isn't running, the hook does nothing and the snapshot keeps its last value.

Use the bureau's one global install path (`~/Code/novadiem/bureau` on Robin's machine), not
`${CLAUDE_PROJECT_DIR}`, which points at whatever repo the session is working in. In
`~/.claude/settings.json`, merged into any existing hook arrays:

```json
"PostToolUse": [{ "hooks": [{ "type": "command", "async": true, "timeout": 5,
  "command": "/Users/robin/Code/novadiem/bureau/scripts/usage-snapshot-hook.sh" }] }],
"Stop":        [{ "hooks": [{ "type": "command", "async": true, "timeout": 5,
  "command": "/Users/robin/Code/novadiem/bureau/scripts/usage-snapshot-hook.sh" }] }]
```

Retired scripts `poll-usage-snapshot.sh` and `install-usage-poller.sh` are kept in place
for reference but marked retired at the top of each file.

## Setup

Wire it in `~/.claude/settings.json` (merge into the existing file — do not replace it):

```json
{
  "statusLine": {
    "type": "command",
    "command": "<path-to-bureau>/scripts/statusline-usage.sh"
  }
}
```

No other install step. Requires **jq** (`brew install jq`).

## Verify

After any Claude Code API response, check the snapshot:

```bash
jq '{sessionUsed: .claude.sessionUsedPercent, weeklyUsed: .claude.weeklyUsedPercent, weeklyResetsIn: .claude.weeklyResetsIn}' ~/.novadiem/usage-snapshot.json
```

## Snapshot location

Default: `~/.novadiem/usage-snapshot.json`

Override with `NOVADIEM_USAGE_SNAPSHOT_PATH`. The Conductor read rules are in
`agents/orchestrator.md` § Budget handling.

## Environment variables

| Variable | Default | Purpose |
|----------|---------|---------|
| `NOVADIEM_USAGE_SNAPSHOT_PATH` | `~/.novadiem/usage-snapshot.json` | Where to write the snapshot |
| `NOVADIEM_ACCOUNT_BADGES` | `~/.novadiem/account-badges.json` | Per-account emoji/colour map (see below) |
| `NOVADIEM_SESSION_ACCOUNTS_DIR` | `~/.novadiem/session-accounts` | Per-session account cache |
| `NOVADIEM_SESSION_ACCOUNTS_TTL_DAYS` | `14` | Age at which cache entries are swept |

## Which account is this session spending?

On a machine with several Claude accounts, the percentages above are unreadable without
knowing whose they are. `scripts/statusline-account.sh` resolves that and the status line
leads with a badge: `🟢 rheo · Opus 5 · 5h 88% · wk 67%`.

Claude Code's statusLine payload carries **no account field** (checked against the payload
constructor in the 2.1.257 bundle), so the account is resolved from the config profile:

- **`CLAUDE_CONFIG_DIR` set** — the session runs in an isolated per-account profile. That
  directory is the binding and cannot change under a running session, so it is read live.
  The search stays confined to it: on a miss the badge is omitted rather than falling back
  to `$HOME` and naming the wrong account.
- **Unset** — the shared profile. Resolved **once per `session_id` and cached**, because
  switching accounts rewrites `~/.claude.json` while already-running sessions keep the
  credentials they started on. A live read would relabel every older session to the new
  account and point at the wrong quota bar.

The badge map is a **local** file, never checked in here — this repo is public and account
addresses are not ours to publish. Accounts with no entry get a stable hash-derived
emoji and colour, so they still read consistently.

```json
{
  "accounts": {
    "someone@example.com": { "emoji": "🔵", "label": "work", "color": 39 }
  }
}
```

`color` is a 256-colour code; `label` defaults to the address's local part. Both optional.

The resolved account is also stamped into the snapshot as `account`, since every session
writes that one file and a consumer otherwise cannot tell whose usage it describes.

Everything fails safe: no `jq`, no config, no helper script, unresolvable account — the
status line renders exactly as it did before.

## Snapshot schema

`source` is `"claude-code-statusline"`. Fields from `rate_limits` are the 5-hour session
window and the 7-day weekly window. Sonnet-specific fields are not available from this
source and are always `null`; `sonnetBurnMode` is always `false`.

```json
{
  "polledAt": "2026-06-12T05:31:23Z",
  "source": "claude-code-statusline",
  "account": "someone@example.com",
  "ok": true,
  "providersRequested": "claude",
  "providers": [],
  "claude": {
    "loginMethod": "Claude Max",
    "sessionLeftPercent": 100,
    "sessionUsedPercent": 0,
    "sessionWindowMinutes": 300,
    "sessionResetsIn": "0d 4h",
    "weeklyLeftPercent": 38,
    "weeklyUsedPercent": 62,
    "weeklyResetsIn": "4d 14h",
    "weeklyPaceDeficitPercent": null,
    "weeklyRunsOutIn": null,
    "sonnetLeftPercent": null,
    "sonnetUsedPercent": null,
    "sonnetResetsIn": null,
    "sonnetBurnTargetLeftPercent": null,
    "sonnetBurnMode": false
  },
  "rateLimits": {
    "fiveHour": { "usedPercent": 0, "resetsAt": 1749710400 },
    "sevenDay": { "usedPercent": 62, "resetsAt": 1750060800 }
  }
}
```

On failure (jq missing, no rate_limits in payload), the snapshot is left untouched from the
last good write. Treat as **stale** if `polledAt` is older than ~30 minutes or `ok` is false.

## Conductor behavior

1. Read snapshot at **run start** and before expensive (`frontier` / `escalated`) spawns.
2. Log budget notes in `RUN_DIR/log.md`.
3. **Model routing:** run `scripts/resolve-model-routing.sh` — see `config/runtimes/README.md`
   and `config/model-experiments/README.md`.
4. Legacy Claude-only runs may still use `scripts/resolve-model-tiers.sh` and
   `config/experiments/README.md` until migrated.

### One-shot Spark Mage helper (Codex)

`scripts/run-codex-spark-specialist.sh <RUN_DIR> <WORKTREE> <PROMPT_FILE> <ATTEMPT_ID>`
is the transport for the resolved `granular-ui-fast` execution profile. It is not a general
launcher: it accepts only a vetted first-pass `execute-plan` prompt owned by The Mage and tagged
`Execution-profile: granular-ui-fast`. It runs Spark/high in an ephemeral `codex exec`, requires
a clean worktree and one committed result, verifies the exact Mage handoff, and stores sanitized
evidence in `RUN_DIR/codex-specialists/<attempt-id>/`.

Exit `0` means a committed handoff is ready for normal cold review. Exit `75` proves Spark failed
without touching HEAD or the worktree, so the Conductor may start a fresh role-default Mage
attempt. Exit `2` is a contract/setup error; exit `76` or an interrupted/unrecognized status may
include worktree effects. None of those may be reset or retried automatically. The private
nonce-bearing launch prompt and raw Codex events are temporary and must not be copied into run
artifacts.

Thresholds (from `agents/orchestrator.md`):

- `sonnetBurnMode` — always `false` from this source; the legacy sonnet-burn auto-trigger is
  inactive. Use manual experiments such as `budget-pressure-standardize` instead.
- `sessionUsedPercent` ≥ 90 — session cap risk.
- `weeklyUsedPercent` ≥ 85 — defer non-critical frontier/escalated work.

### Cursor Task spawn audit

`scripts/run-cursor-specialist.sh [--plan] [--environment local|cloud] <RUN_DIR> <ROLE> <PROMPT_FILE> <ATTEMPT_ID>`
is the spawn audit helper for `runtime=cursor`. It never launches a model. `--plan` prints the
Task payload and exits 2 with `CURSOR-TRANSPORT-HOST-TASK-REQUIRED`; the Delegate or Conductor
then issues a blank Cursor Task. See `CURSOR.md` and `docs/host-cursor.md`.

---

## Post-hoc run accounting

In integrated Delegate-topology Claude runs, Delegate, Conductor, and specialist token figures are
recovered from Claude JSONL transcripts at terminal close-out. Direct-Conductor Claude runs do not
record the Delegate session identity needed to locate the transcript tree, so their per-leg figures
remain an explicit legacy gap. `scripts/aggregate-transcripts.sh` is the sole authoritative per-leg
source; the retired Stop/SubagentStop rail is not a fallback.

Run the public close-out command after the run's final merge, summary, and state/log updates:

```sh
scripts/account-run.sh "$RUN_DIR"
```

`account-run.sh` chooses a half-open upper bound, invokes
`aggregate-transcripts.sh "$RUN_DIR" --until <bound>`, validates its stdout contract, passes that
fragment to `account-tokens.sh` for derived metrics, and atomically publishes
`RUN_DIR/accounting.json`. An unchanged re-run reuses the saved `_posthoc.run_ended_at` bound; growth
in the recorded SPAWN-EVENT/Conductor-leg basis advances the bound and re-aggregates the run. There
is no deferred Stop-hook refresh after this command.

The aggregator is also useful on its own:

```sh
scripts/aggregate-transcripts.sh "$RUN_DIR"
scripts/aggregate-transcripts.sh "$RUN_DIR" --until 2026-08-14T12:00:00Z
```

It emits one JSON object containing `delegate`, `conductor`, and `specialists` blocks. Usage is
deduplicated by Claude `message.id`; transcript gaps, collisions, and incomplete zeroes are labelled
with non-exact confidence and a note. A non-Claude runtime returns a named `_runtime_gap` before any
Claude transcript lookup, and `account-run.sh` does not replace that gap with legacy hook totals.
Full contracts and confidence rules: `docs/run-accounting.md § B2`.

### Retired Stop/SubagentStop compatibility stubs

`scripts/conductor-stop.sh` and `scripts/subagent-stop.sh` are permanent exit-0 stubs. They remain
on disk so stale wiring fails softly, but they do not read transcripts, append token events, refresh
accounting, or remove run-scope files.

Do not wire either script into `~/.claude/settings.json`. Remove only legacy Bureau entries whose
commands end in `scripts/conductor-stop.sh` or `scripts/subagent-stop.sh`; preserve `statusLine` and
all unrelated settings. On its Claude-host branch, `./check-framework.sh` fails when either retired
Bureau hook remains wired.
`REVIEWER-TOKEN-EVENT` is not retired: cold-reviewer usage is still appended explicitly by
`scripts/append-reviewer-tokens.sh`, not by a Claude Stop hook.

Legacy `SPAWN-TOKEN-EVENT`, `CONDUCTOR-TOKEN-EVENT`, and `DELEGATE-TOKEN-EVENT` lines can remain in
old run logs. They are compatibility metadata only: `account-tokens.sh` no longer rolls their token
figures up, and a usable post-hoc fragment wins every per-leg write. Narrow legacy reads may recover
an old Delegate session id, missing work-shape, or an agent-id consistency check; they never restore
the retired numeric source.

### Run-scope nonce files (`~/.novadiem/active-runs/`)

Each run owns one JSON file keyed by its munged `RUN_DIR` (every `/` and `.` becomes `-`):

```json
{"run_dir":"<absolute RUN_DIR>","nonce":"<secret>","written_at":"<ISO-8601 UTC>","project_dir":"<cwd>"}
```

There is no `baseline` or live-hook role field. `run-start.sh` preserves an existing valid nonce and
`written_at` for the same `RUN_DIR`, making the nonce write-once for the run's life. Direct-Conductor
startup echoes the file so the Conductor can copy the nonce into specialist `Run nonce:` prompt
lines. Delegate startup uses `--no-pointer-echo`; its Conductor reads the file privately. The nonce
must never be copied into `log.md` or another run artifact.

The file enables strict post-hoc specialist membership when `run_started_at` exists and its
`written_at` does not postdate that bound; otherwise aggregation explicitly degrades to legacy
first-`RUN_DIR:` membership. Keep it through close-out for pre-archive re-accounting. Archive cleanup
removes only that run's keyed file and any legacy `.delegate` sibling. Do not mass-delete active-run
files while runs may still need strict re-accounting. On resume, a missing or foreign file requires recovery of the original; do not mint a
replacement nonce and do not restore the deleted `run-reopen.sh`. Post-hoc growth re-aggregation
replaces that retired baseline-reopen ceremony.

For isolated tests, `BUREAU_POINTER_FILE` forces one exact file path; `BUREAU_POINTER_DIR` overrides
the keyed directory root:

```sh
export BUREAU_POINTER_FILE="$(mktemp -d)/run-scope"
export BUREAU_POINTER_DIR="$(mktemp -d)"
```

---

# Artifact pre-flight (`preflight-artifacts.sh`)

A read-only checker that validates artifact cross-references and embedded-snippet invariants before the Challenger spawn and at close-out.

Two phases:

- `round1` (default) — gates the Challenger spawn. Requires `spec.md` and `plan.md`; checks (a) artifact presence, (b) dangling ID cross-references in `plan.md`, (c) every FR defined in `spec.md` cited by ID in `plan.md`, (d) four forbidden snippet patterns in fenced blocks (`jq -e .` lone-dot gate, `flock`, `readarray`, `mapfile`), (f) convention-citation (idea #18): a compound structural term (store-slice / db-column / saga / … the closed set in `check_convention_citations`) immediately adjacent to a backticked concrete name in `spec.md`/`plan.md` with no `CLAUDE.md §` / `novadiem-engineering §` / `no CLAUDE.md for` citation → `convention-uncited`; a citation whose file/heading does not resolve on disk → `convention-source-missing`, and (j) target-repo ADR shape when `state.json#target_repo/docs/adr/` exists: `NNNN-slug.md`, matching `# ADR-NNNN:` heading, valid `Status:`, `Date:`, `## Context`, `## Decision`, no duplicate numbers, and valid supersession targets. Convention-citation is the one *semantic* producer gate; ADR shape is purely mechanical; the reuse-claim and numeric-consistency checks are advisory producer self-check rows only (no script block — no deterministic grammar reaches zero false positives on real specs).
- `final` — gates close-out. Adds `prompts.md` to the required set and extends checks (b) and (d) to `prompts.md`; also runs check (e): every AC defined in `spec.md` cited by ID in `plan.md` or `prompts.md`, and check (i): every prompt checkpoint declares `Seams under test:` with a named public seam or explicit `none`.

Exit-code contract:

| Exit | Meaning | Output |
|------|---------|--------|
| 0 | All checks passed | stdout: `preflight: clean` |
| 1 | One or more defects found | stdout: one report line per defect — `file:approx-line — check-id — detail` |
| 2 | Cannot run (bad args, RUN_DIR missing or unreadable) | stderr: error |

Distinct from `scripts/preflight.sh`, which checks env keys against the live environment and writes `preflight.md`. This script is read-only and writes nothing.

---

# Git worktree (`run-worktree.sh`)

Isolated checkout per execute build run. Full flow: `docs/git-worktree.md`.

```bash
# After execute-plan step 5 gate, before build
./scripts/run-worktree.sh create \
  --run-dir "$RUN_DIR" \
  --repo /path/to/target/repo \
  --base devel \
  --merge-policy end_of_job \
  --delivery auto

# During run
./scripts/run-worktree.sh status --run-dir "$RUN_DIR"

# Explicit local close-out only
./scripts/run-worktree.sh merge --run-dir "$RUN_DIR"
./scripts/run-worktree.sh remove --run-dir "$RUN_DIR"
```

| Subcommand | Purpose |
|------------|---------|
| `create` | `git worktree add` + `state.json` `git` block |
| `status` | Print `git` state + `git status -sb` in worktree |
| `sync` | Rebase bureau branch onto integration branch |
| `merge` | Merge into integration branch only when delivery resolved to local |
| `remove` | Drop worktree; delete branch if already merged |

**create flags:** `--base`, `--slug`, `--merge-policy` (`end_of_job` \| `per_prompt` \| `checkpoint`),
`--delivery` (`auto` \| `github` \| `local`), `--private-delivery` (`github` \| `local`; default `github`),
`--worktree-dir` (default: `$HOME/.bureau/worktrees/REPO_BASENAME/SLUG`; override with `BUREAU_WORKTREE_ROOT` env var).

Requires **jq**. Bureau run branches use the `bureau/<slug>` prefix.

---

# GitHub pull-request delivery (`pr-delivery.sh`)

Issue-first, draft-PR-first delivery for code-changing runs. Public AND private/internal GitHub
repositories use it by default since 2026-09-09; a project opts a private repo back to local via
`project-context.md`. Full policy and evidence contract: `docs/github-delivery.md`.

```bash
./scripts/pr-delivery.sh open \
  --run-dir "$RUN_DIR" \
  --issue-title "Describe the problem" \
  --issue-body-file "$RUN_DIR/github/issue.md" \
  --title "Implement the fix"

./scripts/pr-delivery.sh refresh --run-dir "$RUN_DIR"
./scripts/pr-delivery.sh review --run-dir "$RUN_DIR" \
  --review-summary "$RUN_DIR/github/cold-review.md" --verdict accepted
./scripts/pr-delivery.sh ready --run-dir "$RUN_DIR"
./scripts/pr-delivery.sh merge --run-dir "$RUN_DIR"
```

The merge subcommand defaults to GitHub's regular merge method so every accepted branch commit
remains visible on the target branch. Pass `--merge-method squash` or `--merge-method rebase` only
when the target repository explicitly prefers that history shape.

| Subcommand | Purpose |
|---|---|
| `open` | Resolve policy, create/link issue, push branch, and open draft PR |
| `refresh` | Push commits and replace the PR body from the run evidence |
| `review` | Publish cold-review summary and optional inline comments; real collaborators may approve/request changes |
| `coauthor` | Verify a real human's exact commit trailer and record its provenance |
| `ready` | Require accepted cold review + complete evidence, then mark ready |
| `merge` | Merge through GitHub without bypassing branch protection |
| `status` | Show recorded and live GitHub delivery state |

Requires **git**, **jq**, and authenticated **gh** for GitHub mode. An `auto` policy records a
local fallback reason when GitHub is unavailable; explicit `github` policy fails closed.

---

# Gitignore enforcement (`ensure-bureau-ignored.sh`)

Idempotent helper that ensures `.bureau/runs/` and `.bureau/archive/` are in a repo's
`.gitignore` before Bureau writes there. Called by the Conductor at run start for every
new targeted run.

```bash
./scripts/ensure-bureau-ignored.sh /path/to/target/repo
```

Appends exactly `.bureau/runs/` and `.bureau/archive/` (two scoped entries) — never a blanket
`.bureau/` entry, which would silently un-track `.bureau/regression/`. Safe to run multiple
times; idempotent, no lock.

---

# Fixture promotion (`promote-fixtures.sh`)

Deterministic mechanical core of Bureau regression fixture promotion. Run at execute-plan
close-out (step 7) in the worktree, before final review and PR/local merge. Full lifecycle:
`docs/conventions/regression-fixtures.md § Regression fixture file format`. Wiring:
`workflows/execute-plan/build-tail.md` step 7.

```bash
# Dry-run first (report decisions, write nothing, run no suite):
sh scripts/promote-fixtures.sh \
  --src "$RUN_DIR/regression" \
  --repo /path/to/target/repo \
  --only slug1,slug2

# Then apply:
sh scripts/promote-fixtures.sh \
  --src "$RUN_DIR/regression" \
  --repo /path/to/target/repo \
  --only slug1,slug2 \
  --apply
```

| Arg | Type | Description |
|-----|------|-------------|
| `--src <dir>` | Required | Scratch fixture dir for this run (`RUN_DIR/regression/`). |
| `--repo <dir>` | Required | Target repo root whose `.bureau/regression/` is the promoted home. |
| `--only <slug,...>` | Optional | Comma-separated fixture slugs (without `.md`) to process. Omit to process all `NN-*.md` in `--src`. |
| `--apply` | Optional | Without it: dry-run (report decisions, write nothing, run no suite). |

| Exit code | Meaning |
|-----------|---------|
| `0` | Survivors copied and suite green (or dry-run with no clash). |
| `2` | Setup error: bad args, `--src` or `--repo` missing or not a dir, no `run.sh` in target repo. |
| `3` | Dedupe content clash (same slug, different `command:`/`expected:`) — `[CHECKPOINT]`; nothing copied past the clash; Conductor resolves. Report names every already-copied slug. |
| `4` | Suite non-green after copy; Conductor must NOT commit; investigate failing fixture. |

**Hard constraints (these never change):**
- DOES NOT mutation-test (mutation-test is an authoring-convention obligation, not a script gate).
- DOES NOT repath (repo-relative is an authoring-time guarantee per `docs/conventions/regression-fixtures.md`).
- NEVER commits (commit is a Conductor action gated on exit 0).
- NEVER pushes (delivery tooling owns the push).

---

# Cross-model pass (`model-pass.sh`)

One deterministic "improve this draft" (or memo) call to a non-Claude model, for the
`write-*` workflows' cross-model stage. Routes by a provider-prefixed
`<model-spec>`: `openrouter:` makes one metered OpenRouter POST; `codex:` runs the
local Codex CLI once on Robin's subscription (`codex exec`, ephemeral, user config
ignored, read-only sandbox, launched from an empty temp dir, no approvals). Either way it
is cheap or specialized **non-build** work. It is not a Bureau host and must not be used
to build code. The caller supplies everything;
the script makes no routing decisions and promotes nothing — it writes a **candidate**
out-file that the workflow's Scribe step reconciles. Full design: `plan-write-article-workflow.md §1`.

```bash
scripts/model-pass.sh \
  openrouter:x-ai/grok-4.3 \
  "$RUN_DIR/draft.md" \
  config/passes/improve-grok.md \
  "$RUN_DIR/passes/01-grok.md" \
  --run-dir "$RUN_DIR"

# the same pass on the local Codex CLI
scripts/model-pass.sh codex:gpt-6.1-sol "$RUN_DIR/draft.md" \
  config/passes/improve-grok.md "$RUN_DIR/passes/01-codex.md" --run-dir "$RUN_DIR"
```

Codex knobs: `MODEL_PASS_CODEX_EFFORT` (reasoning effort, default `medium`),
`MODEL_PASS_CODEX_TIMEOUT` (seconds, default `900`), `CODEX_BIN` (default `codex`). Codex
reports no `finish_reason`, so the audit line records `codex-exit-0`, `codex-exit-<rc>` or
`codex-timeout` in that field; the content checks below apply to both arms.

**Fail-closed:** the out-file is written ONLY when every integrity check passes — HTTP 2xx,
no `.error`, non-empty content, `finish_reason` exactly `"stop"`, and output within 50%-300%
of the input byte count. On any failure it writes nothing, errors to stderr, and exits
non-zero (the candidate is built at a temp path and `mv`'d into place only after all checks
pass, so "out-file exists" means "this candidate cleared"). Use it from a workflow action
step, never speculatively — each call spends real money on a third-party API.

| Arg | Type | Description |
|-----|------|-------------|
| `<model-spec>` | Required | Provider-prefixed model id: `openrouter:x-ai/grok-4.3` or `codex:gpt-6.1-sol`. |
| `<draft-file>` | Required | Absolute path to the draft markdown to improve (must exist, non-empty). |
| `<instruction-file>` | Required | Absolute path to the pass instruction file (must exist, non-empty). |
| `<out-file>` | Required | Absolute path for the candidate; parent dir must exist. Written only on full success. |
| `--run-dir <RUN_DIR>` | Optional | Append one `[EXTERNAL-ACTION]` audit line (model, bytes in/out, `finish_reason`, status, exit) to `RUN_DIR/log.md`. |

| Exit code | Meaning |
|-----------|---------|
| `0` | Candidate written to `<out-file>`. |
| `1` | Bad arguments or missing input files (before any network call). |
| `2` | Provider error (non-2xx HTTP, curl failure, or `.error` in the response; for `codex:`, a non-zero `codex exec` exit or a timeout). |
| `3` | Integrity check failed (`finish_reason` != `stop`, empty content, or length-delta out of range). |
| `4` | OpenRouter key missing (`OPENROUTER_API_KEY` absent and no valid `OPENROUTER_KEYSTORE` supplied), or the Codex CLI is not on PATH. |

The request body is built with `jq -n` (the draft is arbitrary markdown — never
string-interpolated). The key is read from `OPENROUTER_API_KEY`, or from the optional
`OPENROUTER_KEYSTORE` file if supplied; it is never echoed.

---

# Integration gate (`integration-gate.sh`)

The **single shared integration-checkpoint gate executor** (Delegate v2, spec OQ1 / FR14).
It is the one copy of the gate logic, extracted from `watcher.sh`'s inline executor so there
is no duplicate to drift. Two callers run it: the **v2 Delegate** (manager mode) before it
spawns the cold reviewer at an integration checkpoint, and the **refactored v1 watcher**
(in place of its inline body). "The build cannot grade its own homework" (FR14): the caller,
never the Conductor/build, runs it; the canonical gate set is resolved from the project's own
runners/manifest, **never** from `claimed-gates`.

```bash
scripts/integration-gate.sh \
  --checkpoint-type integration \
  --worktree-path "$WORKTREE" \
  --base-ref devel \
  --claimed-gates '[{"name":"unit","command":"…","result":"red","pre-existing":true}]' \
  --known-flaky-gates '[]' \
  --state-json "$RUN_DIR/state.json" \
  --out "$CTX"
```

| Flag | Required | Description |
|------|----------|-------------|
| `--checkpoint-type` | yes | `integration` runs the gate; `routine` is a no-op (exit 0, no file). |
| `--worktree-path` | yes (integration) | Abs path to the build worktree, or `(none)` → short-circuit escalate. |
| `--base-ref` | yes (integration) | Git ref; unresolvable in the worktree → short-circuit escalate. |
| `--claimed-gates` | yes (integration) | Single-line inline JSON array. **Cross-check input only** (never the executed set). |
| `--known-flaky-gates` | optional | Single-line inline JSON array; demotes a named red to `flaky: true` in `gates`, `under_declaration` and (failed on branch) `pre_existing`. A gate red because its runner went missing is never demoted. |
| `--state-json` | yes (integration) | Abs path to `RUN_DIR/state.json` — the `#scope` projection source. |
| `--run-dir` | optional | Abs path to `RUN_DIR`, the second place the regression runner is looked for. Default: the directory holding `--state-json`. |
| `--out <dir>` | yes | The caller-staged `$CTX` dir. The script **writes into it but never creates it** (the caller owns `$CTX`); it fails clearly if the dir is absent. |
| `--gate-mode <local\|ci>` | optional | `local` (default) runs the canonical gate set. `ci` confirms `gh pr checks` is fully green on the worktree's exact HEAD instead (#92). |
| `--final` | optional | The final/terminal gate. Full local suite, unless the project file's `integration_gate` block has `ci_covers_full_suite: true`: then `--gate-mode ci` may decide it, and each `local_only_gates` entry (`{name, command}`) still runs locally. Read from the project file, never `state.json`; a `state.json` copy whose `ci_covers_full_suite` or `local_only_gates` differs forces local; duplicate local-only gate names are malformed and force local. |
| `--project-context <path>` | optional | The project file holding the ` ```json integration_gate``` ` block. Default: `project-context.md` as committed on `--base-ref` (the run branch cannot change it). Without this flag, the opt-in counts only when `--base-ref` is already on the integration branch: the PR's base as `gh pr view --json baseRefName,baseRefOid` reports it (`state.json#git.base_branch`, when set, must match the name): `--base-ref`, resolved once to a commit, must be an ancestor of that tip commit, and the tip must be neither the branch the worktree is on nor at or above HEAD. `origin` is not used, since it may be a fork. No PR, or a `--project-context` inside the worktree, also runs local. The reason is recorded (#172). |
| `--post-merge` | optional | This gate follows a merge of the base branch. Full local suite, unless the project file opts in with `ci_covers_full_suite: true`, under the same rules as `--final`: then `--gate-mode ci` decides it on the exact head and each `local_only_gates` entry still runs locally (#170). |
| `--since-ref <ref>` | optional | The commit the previous integration gate verified. A merge commit in `since-ref..HEAD` makes the gate post-merge (as `--post-merge`); so does an unresolvable ref, since a merge cannot be ruled out. |
| `--pr <n\|url>` / `--repo <OWNER/REPO>` | optional | The PR to read and its repo (passed as `gh -R`). Default: `state.json#git.pr_number` / `#git.github_repo`. |
| `--ci-timeout <s>` | optional | Deadline for CI to finish (default 3600). Pending at the deadline is **red** (`exit_code_branch` 124, `ci.status` `pending_timeout`), never a pass. |
| `--ci-poll <s>` / `--ci-no-checks-grace <s>` | optional | Poll interval (default 30); how long to wait for a first check on the head commit before concluding it has no CI (default 300). |

**CI mode** reads `gh pr view --json headRefOid` before and after `gh pr checks --json
name,state,bucket,workflow,link` and requires both to equal the worktree HEAD, so the checks
belong to that exact commit. Any `fail` or `cancel` bucket is red at once; any check that is not
`pass` or `skipping` is a wait; green needs at least one `pass`. It falls back to the local suite,
recording why in `gate_mode_reason`, for a `--final` or post-merge gate without the project file's
`ci_covers_full_suite` opt-in (or with a malformed `local_only_gates` list, an unreadable project
file, or a `state.json#integration_gate` copy that differs from it), no known PR, no
`gh` on PATH, three `gh` errors in a row, or no checks on the head commit after the grace period.
A CI red stays red: re-run the checkpoint with `--gate-mode local` when it needs local diagnosis.
CI stands in for the manifest gates only (#176). A CI-mode gate still resolves and runs the
regression runner here, with all of its fail-closed rules (a removed runner is red, no runner is
`absent`, an unsafe refresh escalates), whether CI came back green or red. The record follows
the `ci` gate with `local_in_ci: true`, `canonical_source` reads `ci+<local source>` (for example
`ci+regression-only`, or `ci+local-only+regression-absent`), and `regression_runner` is filled in.
A run-dir runner is one CI can never run, and without this the cold reviewer had only the
build's word for it.

**Claimed guards (#176).** A claimed gate marked `"guard": true` (a cheap check the build names,
such as `git diff --exit-code <base> -- <protected files>`) is re-run in the worktree in either
mode and recorded with `claimed_guard: true` and its output under
`gate-output/claimed-guard-NN-<name>.*.log`. It is a build-defined command: it never joins the
canonical set or `under_declaration`. A red re-run is a false claim, and like any red gate it
blocks pairing, and a green one never counts as a gate that ran. `terminal-pairing.sh` also refuses a CI-mode final result with no `regression` record ("ci-mode gate recorded no regression gate"). A guard claim never counts as declaring a canonical gate in `under_declaration`. At most 12 guards run, each record with an 8-line tail (full logs stay in `gate-output/`). Unmarked claimed gates are still never run.
When `--gate-mode ci --final` falls back to the local suite, the gate still reads `gh pr checks`
once, with no waiting, for the PR whose head equals the worktree HEAD, and appends it as a last
gate `ci-final-veto` (#149). It is an extra veto, never a stand-in: green only when no check
on that head failed or is pending and at least one passed (skipped checks are allowed, as in CI
mode), and `terminal-pairing.sh` never counts it as a gate that ran, so it cannot pair a final
gate whose local gates were all absent; a red check, pending, no checks, a head mismatch, no known PR, no `gh`, or
a failed or unreadable `gh` call makes it red, with `ci_status` and `detail` naming which, and
`gate_mode_reason` ends `final gate CI veto: <status>`. The record stays small whatever CI
returns: `failed` and `pending` hold at most 20 check names (each cut to 200 bytes of escaped JSON) beside
the full `failed_count`, `pending_count` and `checks_count`, and the full check list is not kept
(a list past the argument limit once left the results unwritten). `gate_mode` stays `local` and
`ci` stays null. `--gate-mode local --final` reads no CI. A run with no PR or no CI runs its
final gate in `--gate-mode local --final`: there `ci --final` is always red (`no_pr`,
`gh_missing` or `no_checks`). Each integration run removes an earlier
`integration-results.json` from `--out` before anything else can fail, so a run that writes
nothing leaves no file to pair; a file it cannot remove it empties if it can, and exits 2.
In CI mode `under_declaration` cross-checks the regression gate that ran locally, as in local
mode; the `ci` record and `local_only_gates` entries are left out (the build cannot declare them).

**Regression runner (#115).** The standing `regression` gate runs the first runner it finds:
`<worktree>/.bureau/regression/run.sh` (the project's committed suite), then
`RUN_DIR/regression/run.sh` (for runs whose target repo must not carry `.bureau/`, such as a
client team's repo; it runs with the worktree as cwd). The record's `runner_source` says which
(`worktree` or `run-dir`). With neither, the gate is recorded `result: "absent"`,
`exit_code_branch: null`, with `runner_searched` and `fixtures_found` (NN-*.md files sitting in
those dirs, unexecuted). Nothing runs, so it is never red; `canonical_source` reads
`regression-absent`, or `manifest-only` when manifest gates still ran. The cold reviewer notes
an absent gate in Uncertainties and escalates only when every gate other than a `ci-final-veto`
record is absent (`agents/delegate.md` § Five-step verifying checklist).

**Kept output.** Every gate's stdout and stderr stream straight into `--out/gate-output/`
(`<gate>.stdout.log`, `<gate>.stderr.log`; `pre-existing-<gate>.<branch|base>.*.log` for
re-validated pre-existing reds; `ci-poll.log` and `ci-checks.json` in CI mode). Each gate record
carries `stdout_path`, `stderr_path`, `stdout_tail`, `stderr_tail` and `duration_s`. The
regression gate also carries `runner_path` and `runner_sha256`, plus `suite` when the runner
prints a `BUREAU-SUITE: <command>` line, so a runner switched between a fast and a full suite
is visible in the record. `run-cold-reviewer.sh` leaves `gate-output/` out of the reviewer's
artifact manifest, but names every staged `gate-output/` file in the integration prompt as
evidence to read on demand (#176), so the full logs are in the reviewer's read set by default.

**Regression runner provisioning (#99).** Canonical selection happens first. A selected
`RUN_DIR/regression/run.sh` runs directly, and a removed/broken tracked suite stays red.
If the worktree has no runner or only an untracked runner, the gate can refresh its suite
from the target repo's main checkout (located through Git's common directory, never
`state.json`). An untracked runner in a linked worktree is not trusted by itself: refresh
it from the owner's checkout on each gate, or escalate if its owner has no usable copy.
The primary checkout's own runner is used in place. No runner anywhere still means
`absent`, so manifest gates can run as described above.

Provisioning stages a fresh copy and replaces the entire ignored `.bureau/regression/`
directory; stale worktree-only files do not survive. It never runs the main checkout's
runner in place, because runners can derive their root from their own path. Source
symlinks and symlinked suite directories are rejected. Leaf destination symlinks are
removed with the old directory, never followed. Any tracked path under the destination,
or any unignored file that would be copied or removed, blocks replacement. A copy or
validation failure produces an `escalate_marker` starting `regression runner absent from
worktree` before canonical gates run. `regression_runner` records `source` (`worktree`,
`run-dir`, `main-checkout-copy`, `main-checkout`, `absent`, or `unavailable` for an existing
red missing-suite record), `main_checkout`, `copied_from`, `copied_files` and
`replaced_worktree_runner`; since #176 it is filled in CI mode too.

- **Output:** writes `integration-results.json` into `--out` — the EVIDENCE file (`schema_version`,
  `checkpoint_type`, `escalate_marker`, `canonical_source`, `final_gate`, `gate_mode`, `gate_mode_requested`,
  `gate_mode_reason`, `gate_commands`, `ci`, `regression_runner`, `gates`, `pre_existing`,
  `under_declaration`, `scope`, `fast_forward_ok`, `conflicts_clean`, `errors`). `gate_mode` is
  the mode that produced the result (`local`, `ci`, or `none` when an escalate marker short-circuited
  the gate) and `gate_commands` the commands actually behind it. `scope` includes
  `cut_symbol_hits` (list shape preserved; every symbol seen, including informational removed/context/
  header hits), `cut_symbol_introduced` (only symbols on added lines or new paths, the ones that block),
  `cut_symbol_attribution` (per-symbol, per-file line-kind
  counts), and `scope_diff_clean` (fails only on added-line or new-path symbol leaks, scope path violations, or a
  patch the parser cannot fully account for, reported as `parse_error`). It
  carries **NO `verdict` key** — the proceed/revise/escalate Decision is the cold reviewer's (`NN-verdict.md`).
- **Deps:** POSIX `sh` + `python3` + `git` — exactly what `watcher.sh` already required (no new dep).
  CI mode uses `gh` when it is on PATH and falls back to local without it.
- **Exit codes:** `0` results written (or routine no-op); `2` usage error (missing/unknown flag,
  bad `--gate-mode` or timing value, `--out` absent or not a directory) or a fail-closed write.
- **Callers:** the v2 Delegate (manager mode) and the refactored v1 `watcher.sh` (Phase 4).

---

# Terminal review pairing (`terminal-pairing.sh`)

At the terminal gate the whole-PR cold review may run while the final integration gate runs
(#92). Its verdict counts only when paired with a **green final gate on the same head SHA**.
This script makes that pairing a script guarantee.

```bash
scripts/terminal-pairing.sh --gate "$CTX/integration-results.json" \
  --review-sha <40-hex SHA handed to the reviewer at spawn> \
  --out "$RUN_DIR/checkpoints/NN-terminal-pairing.json"
```

- **Exit 0 `paired`:** `final_gate` true, every gate green (`exit_code_branch` 0) or `absent` with at least one green
  that is not a `ci_veto` record (a lone green `ci-final-veto` does not pair), no escalate marker, fast-forward and conflicts clean, CI `head_sha` equal to `branch_tip` in CI mode, and
  `branch_tip` equal to the review SHA. The verdict counts.
- **Exit 1 `discard`:** the final gate is not green (or not a final gate). Discard the review
  uncounted and run the fix loop.
- **Exit 3 `refused`:** the gate is green but verified a different SHA. Refuse the verdict.
- **Exit 2:** usage error (a short SHA is an error, never a prefix match) or an unreadable file.

The one-line JSON record (`status`, `paired`, `reason`, `review_sha`, `gate_sha`, `gate_green`)
goes to stdout and to `--out`.

---

# Risk-tag check (`risk-tags.sh`) and coverage (`risk-coverage.sh`)

`risk-tags.sh` decides whether one `bureau-lite` build unit gets a cold Challenger review, by
matching the changed paths and changed lines of `base..head` against `config/risk-tags.json`
(plus any ` ```json risk_tags``` ` block in `project-context.md` as committed at the run's
start). Judgement may add a review; it may not skip one this script asks for
(`workflows/bureau-lite.md` step 8).

```bash
POLICY_REF=$(jq -er '.git.base_sha //
  ([.workflow_shifts[]? | select(.to == "bureau-lite")][-1].policy_ref) //
  error("missing recorded risk policy ref")' "$RUN_DIR/state.json") || exit 2
scripts/risk-tags.sh --worktree "$WORKTREE" --base "$UNIT_BASE" \
  --policy-ref "$POLICY_REF" \
  --out "$RUN_DIR/risk-tags/<NN>.json"
```

- **Exit 0 `clean`:** no tag fired. The unit ships on the coder's tests + CodeRabbit.
- **Exit 1 `review`:** a `review` tag fired. Run the cold build-diff Challenger on the unit.
- **Exit 3 `escalate`:** a `money` or `destructive-migration` tag (or a project tag raised to
  `escalate`) fired. Stop and checkpoint.
- **Exit 2 `error`:** bad args, missing `python3`/`git`, a dirty worktree, a base that is not an
  ancestor of head, an empty range, an invalid config or project block, or any internal error.
  Fail closed: treat as review.

The record names files, line numbers and the matched pattern, never the line text, and carries
the scan time, config sha256 and policy ref. A project block may only add tags or patterns or
raise a class; `ignore_paths`, a lower class, a `line_scope` on a default tag or a second block
is an exit 2.

`risk-coverage.sh` is the check the Conductor does not grade. `integration-gate.sh` runs it at
every integration gate of a run that uses `bureau-lite` and records a `risk-coverage` gate in
`integration-results.json` (record at `$OUT/risk-coverage.json`); `preflight-artifacts.sh
--phase final` runs it again at close-out. By hand:

```bash
scripts/risk-coverage.sh "$RUN_DIR" [--worktree <path>] [--out <file>]
```

It walks first-parent history from `state.json#git.base_sha` (or, after a downshift, from the
`effective_from` unit's record; it ends at an upshift's `head`) and exits 1 on any of: a commit
in no record (a merge needs none only when its side parents are on the base branch), a record
whose re-scan with the default config and the run's policy ref disagrees with it, a
review/error/escalate record with no `"status":"complete"` challenger-role SPAWN-EVENT for
`challenger-unit-<unit>-<n>` after the record's scan time (a `review` record may instead have a
later `RISK-TAGS waiver: unit <unit>` log heading), or an escalate record without a later
`WORKFLOW-SHIFT: bureau-lite to execute-plan` heading and matching state entry. Escalation
waivers cannot resume lite dispatch. Every lite interval is checked, including those before
an upshift and later downshift. Failed re-scans block until repaired, and `known-flaky-gates`
cannot demote coverage failures. Exit 0 also covers a run that
never used `bureau-lite`; exit 2 is a setup error, including a `WORKFLOW-SHIFT` to bureau-lite
in `log.md` that `state.json` does not record.

---

# Surface review reduce (`surface-review-reduce.py`)

The deterministic reduce step of the opt-in parallel surface review (issue #143). It validates
the reviewers' findings files, merges them by exact `(file, line)`, checks that every re-run
reviewer closed or re-raised each blocker in its closure packet, and computes the route and the
round cap, so the Conductor does not grade its own stop. The contracts are C1 (findings file)
and C1b (closure packet), stated verbatim in `agents/critic/surface-review.md`, and C2 (this
CLI), which this section documents.

```bash
scripts/surface-review-reduce.py lenses "$RUN_DIR/surface-review/r<N>" --lenses S1,S4 --diff-sha <hex>
scripts/surface-review-reduce.py final  "$RUN_DIR/surface-review/r<N>" --lenses S1,S4 --diff-sha <hex> \
  --max-fix-rounds "$(jq -r .max_critic_loops "$RUN_DIR/state.json")" [--overrides <file>]
```

- **Inputs:** `r<N>/lens-s<k>.json` for each lens in `--lenses`; `interaction.json` (`final`
  only). For N >= 2 also `../r<N-1>/final.json` (route must be `fix`), its `closure-x.json`, and
  `closure-s<k>.json` for every lens in its `rerun_lenses`. `--lenses` must include every prior
  `rerun_lenses` entry and may add a fired lens (which then has nothing to close).
  `--lenses none` is the readiness-only fix round (N >= 2, prior `rerun_lenses` empty).
- **Outputs:** `lenses` writes `merged.json` (`surface-merged/1`); `final` writes `final.json`
  (`surface-final/1`) and, on route `fix`, `closure-s<k>.json` per lens in `rerun_lenses` plus
  `closure-x.json` (`surface-closure/1`). Sorted-key JSON through a temp file and `os.replace`;
  no timestamps or absolute paths, so the same inputs give the same bytes. One stdout line:
  `surface-review r<N> <stage>: <F> findings, <B> blockers[, route <route>]`.
- A successful `final` also removes every other `closure-*.json` in the round dir, so after a
  re-run (an override, a raised cap) the packets on disk match the latest `final.json`.
- The script reads nothing else: no git, no `log.md`, no `state.json` (M arrives as
  `--max-fix-rounds`).

Exit codes:

- **Exit 0:** the record was written.
- **Exit 2:** usage or invalid input (a C1/C1b rule, closure accounting, a skipped re-run lens,
  a prior route other than `fix`, a bad override, a string holding an unpaired surrogate such
  as `\ud800`, an output path that is not a regular file).
  Nothing written; one stderr line names the file and the rule. All checks run before the first
  `os.replace`; a rename that fails after them (only a second writer in the round dir could
  cause one) is not rolled back. An unlink of a stale closure packet that fails after the
  replaces also exits 2, with `final.json` already written. That is harmless: the next round
  reads only the packets the prior `rerun_lenses` asks for, so a leftover packet is ignored.
- **Check order** (C2): arguments, then prior-round inputs (step 2), then the `--lenses` rules
  (step 3), then this round's reviewer files exist (step 4), then C1 validation (step 5). In
  round 1, step 3 checks only the `--lenses` count (exactly two); identity against `fired` is
  enforced at step 5 through the C1 rules (each lens in its file's `fired`, `fired` the same in
  every file). So a round-1 `--lenses` with a wrong id whose reviewer file is missing exits 3
  (step 4), not 2. (If the fired lens it left out already has its file in the round dir, step 3
  refuses that file as not in `--lenses` and exits 2.)
- **Exit 3:** a missing input (a reviewer file, the prior `final.json`, a required closure
  packet, the overrides file). Nothing written. Prior-round inputs are checked first.

Route (`final`), first match wins, with K = N - 1 fix rounds used and M = `--max-fix-rounds`:

| Condition | `route` | Next |
|---|---|---|
| any `gate_miss` | `escalate` | a third surface fired; escalate as today, blockers travel in `final.json` |
| open blocker and K >= M | `checkpoint` | `[CHECKPOINT]` to Robin |
| open blocker | `fix` | coder fixes; `rerun_lenses` and the interaction reviewer re-run in r<N+1> |
| none | `ship` | done |

An open blocker is one not listed in `--overrides` (`{"overrides":[{"id","reason"}]}`).

---

# CodeRabbit chunk pass (`coderabbit-pass.sh`)

Runs one coder chunk through CodeRabbit **before** the Challenger sees it (issue #65). A
pre-filter, not a gate: it clears the mechanical-robustness class cheaply (no Claude quota) so
the cold read spends on scope, contract and design, and fewer chunks bounce.

```bash
scripts/coderabbit-pass.sh run "$WORKTREE" <base-commit> "$RUN_DIR/coderabbit/<prompt-id>-findings.json" \
  --run-dir "$RUN_DIR" --prompt-id <prompt-id> [--light]
scripts/coderabbit-pass.sh dispositions "$RUN_DIR/coderabbit/<prompt-id>-findings.json" <dispositions.tsv> --run-dir "$RUN_DIR"
```

- `run` executes `coderabbit review --agent --committed --base <current branch> --base-commit <base>`
  in the worktree, keeps only findings on files the chunk changed, normalizes them (id, file,
  severity, line range, instruction, suggestions) with counts into the findings JSON, saves the
  raw event stream beside it, and appends one `CODERABBIT-PASS:` line to `log.md`.
- `dispositions` records the coder's table (`<id>\t<fixed|skipped>\t<reason>`) into the same file
  and sets `status: dispositioned`; unknown ids, missing ids, or a skipped finding without a
  reason are refused, so the Challenger always gets a complete table.
- **Exit codes:** `0` ran / recorded; `1` bad arguments or refused dispositions; `3` CodeRabbit
  unavailable (binary, key, network, service error, malformed stream) — the findings file says
  `status: unavailable` and the chunk goes straight to the Challenger.
- `CODERABBIT_BIN` points fixtures at a stub. Requires `--base` support in the CLI (0.7.x).
- Observed 2026-09-16: a second review over a range CodeRabbit has already reviewed can return
  zero findings (the service deduplicates what it already reported). Run the pass once per
  chunk commit and keep the first findings file; a re-run is not a second opinion.
- **Callers:** the Conductor in `workflows/execute-plan/build-tail.md` step 6.

# Cold reviewer dispatcher (`run-cold-reviewer.sh`)

The six-position dispatcher retains its existing `routine` and `integration` calls. On the
Cursor host it is two-phase: the plain call exits 2 with a Task plan the Delegate issues by
hand, and `run-cold-reviewer.sh --resume <task-response-file> <same six args>` turns the Task's
final message into the verdict, the envelope, and the usual metadata JSON (schema-validated,
plan-bound, atomic; `docs/host-cursor.md § Cold reviewer`). An audited
Codebase Readiness Audit uses the same launcher with the closed staged packet as `CTX`:

```bash
scripts/run-cold-reviewer.sh \
  "$RUN_DIR" \
  "$RUN_DIR/audit/reviews/<attempt_id>-packet" \
  0 readiness-adapter packet.json readiness-audit
```

In `readiness-audit` mode, `packet.json`—not the three legacy checkpoint/spawn/artifact
placeholders—owns the attempt, output, question, allowlist, hashes, and corrected-audit binding.
The adapter requires a readable, valid `model-routing.json` with a supported runtime and a
nonempty `roles.challenger.model` (plus a valid Challenger reasoning effort for Codex); audited
mode has no silent routing defaults. Routing, the selected verdict schema, and Codex `state.json`
are read through no-follow, nonblocking descriptors and copied into the private adapter workspace
only after regular-file, link-count-one, before/after identity, raw-byte, pathname, and parent
bindings succeed; later routing and schema decisions consume those private exact-byte snapshots.
It validates the closed staged and authoritative read set
before and after the provider, including the exact machine-readable domain register, canonical
coverage/version ledgers, reservation-allocation uniqueness, and every historical audited
seal's immutable packet, full domain/coverage/version semantics, and canonical-verdict binding.
Every required regular file must have link count one; an external hard-link alias on a packet,
authoritative version artifact, historical verdict/result, or private Codex snapshot fails closed.
Traversed directories must remain non-symlink directories with stable device/inode identities.
Domain labels and exclusion reasons retain contract-valid UTF-8 Unicode scalar values while the
machine block still requires compact JSON and raw-ASCII sorted object keys. Valid RFC 8259 string
escape spellings are preserved rather than normalized. Single JSON artifacts permit leading or
trailing whitespace only from the RFC 8259 set (space, tab, LF, and CR); BOMs, non-breaking spaces,
vertical tabs, form feeds, duplicate keys, invalid constants, and trailing values fail closed.
Coverage and version NDJSON remain newline-terminated compact objects with no whitespace outside
strings and raw-ASCII sorted keys, while equivalent valid string escape spellings are accepted
without byte-normalizing their values. It gives the provider only that isolated packet. Claude
runs from the staged root with Read-only tools, no settings, and no
session persistence. Codex runs ephemerally from a read-only packet copy with network disabled and
explicit denies for the live run, original packet, target repository, Bureau framework, home and
session/configuration stores, and any supplied unstaged sentinel. Before reserving a Codex result,
the adapter strictly parses `RUN_DIR/state.json`, requires `target_repo` to resolve to one existing
absolute directory, and resolves every mandatory or explicitly overridden deny location. It denies
both the caller-supplied absolute spelling and physical canonical path when they differ; malformed,
missing, relative, or unresolvable state, home, store, sentinel, or mandatory location fails before
provider invocation.

After copying a Codex packet into its private ephemeral context, the adapter enumerates and hashes
the exact snapshot against retained validated packet state. It repeats that check after the provider
returns; an added, removed, changed, linked, or special snapshot member rejects the output before
candidate acceptance.

Before a new readiness provider invocation, the adapter strictly validates existing canonical
verification verdicts with their complete immutable attempt lineage: fixed manifest fields, exact
allowlist and staged hashes, domain/coverage closure, reservation and version-index semantics,
authoritative immutable reservation/corrected/index binding, and the exact result candidate. Only
a fully valid canonical `BLOCKED` lineage retires that corrected-audit version, so another attempt
requires a new version; malformed existing attempt state fails closed as invalid run state rather
than becoming retirement evidence. A transport or pre-verdict failure without a canonical verdict
remains retryable under a fresh identity. Historical audited seals bind contract hashes to their
immutable packet-era members, not later mutable product/framework sources. Standard historical
seals likewise retain their indexed immutable bindings without being rebound to unversioned
current files. For an audited historical seal, the staged reservation must equal that version's
authoritative immutable reservation. Its staged version index must equal the complete semantic and
exact-byte authoritative append-only prefix ending at the selected corrected event; when the seal
event is indexed, the immediately following authoritative event must bind that corrected artifact
and the exact immutable seal. Later authoritative versions are a valid suffix and do not invalidate
the historical packet.

Recoverable version-directory states must still be appendable under the authoritative ledger
order. A reserved-only directory must have a version greater than every indexed version. An
unindexed corrected audit is recoverable only as the highest existing version above all indexed
versions. A corrected version's unindexed seal is recoverable only when that version is
the latest existing/indexed version and its corrected event is terminal. An older missing-event
state requires explicit repair and stops review before provider invocation.
The adapter never starts a new review for a selected version that already contains an immutable
`seal.json`, including a recoverable seal whose `sealed` event has not yet been appended. That
missing-event state remains recoverable by the owning Conductor lifecycle, but it is not eligible
for another provider attempt.

The adapter exclusively reserves `audit/reviews/<attempt_id>-result/`, validates and atomically
publishes the provider's exact six-field candidate as `<output_id>.json`, reopens and fully
revalidates those immutable published bytes, derives the standard Challenger verdict only from
that reopened candidate, and atomically publishes `verdicts/<attempt_id>.json`. Any malformed
packet, changed binding, result or verdict collision, provider mismatch, or partial attempt fails
closed. It never deletes, repairs, reuses, or overwrites readiness output; retry with a freshly
staged packet and a new attempt identity. Publication links the immutable artifact before syncing
its parent directory. A durability error after that link does not roll the visible artifact back:
the attempt remains consumed for explicit recovery or a fresh identity, preserving the same
no-repair rule.
Candidate and verdict publication are anchored to directory descriptors opened without following
symlinks and matched to the device/inode identities recorded after reservation. Temporary create,
write, fsync, link, and unlink operations use only descriptor-relative basenames. Replacing or
symlinking either parent path cannot redirect publication; a path-identity change fails closed. If
the verified directory was detached after a successful link, the linked artifact remains consumed
recovery evidence rather than being removed or republished elsewhere.
The result directory itself is exclusively created relative to a verified reviews-parent descriptor,
and the reservation helper retains that creation-time descriptor continuously through provider
execution and both publications; it never closes and later adopts the pathname by device/inode.
Helper descriptors use close-on-exec and live in a separate custody process, so the provider does
not inherit or gain access to them. The canonical pathname must continue to name the created
identity. The published candidate is opened relative to the retained result descriptor, then its
descriptor is retained through canonical publication and bound to parent and member device/inode,
exact raw bytes and SHA-256, regular-file type, size, and link count one. The same binding is checked
before derivation, immediately before the verdict link, and immediately after it; derivation consumes
only a private copy of the bytes read from that retained descriptor. Existing unsealed verification
lineage and historical audited lineage both require the canonical verdict's exact bytes to be the
retained candidate bytes plus only the adapter-owned `verdict` and `timestamp` members; parsed-object
equivalence is insufficient.
The canonical verdict is likewise reopened relative to the retained verdict-directory descriptor
immediately after its no-clobber link. Its descriptor remains in custody through the terminal helper
handshake, with exact raw bytes/SHA-256, device/inode, type, size, link count, member path, and parent
identity checked after publication and again immediately before helper success. The private helper
command channel publishes descriptor-relative regular files and binds every request and response to
a fresh cryptographic nonce, fresh command token, and monotonic sequence. Responses are consumed
with no-follow/nonblocking bounded descriptor reads, strict single-value duplicate-free JSON, and
before/after file, path, link-count, and channel-parent identity checks; FIFOs, symlinks, hard links,
replacement, trailing data, forged tokens/nonces, and replay fail closed.
Immediately before canonical verdict publication, the adapter repeats the complete packet and
authoritative-source validation using no-follow, nonblocking descriptor reads with before/after
file, parent, link-count, size, byte-hash, and device/inode checks, then compares that retained
binding state. An unlink, replacement, hard-link, parent substitution, or packet/authoritative
mutation fails closed. If detection occurs after the no-clobber verdict link, the visible artifact
remains consumed recovery evidence under the durability/no-repair rule above.

---

# Revision cap (`revise-cap.sh`)

Deterministic revision-cap enforcement (Delegate v2, spec W-c / FR11 / AC15). On a `revise`
verdict the Delegate calls this one-shot; it atomically increments the single authoritative
counter (`delegate-state.json#revise_counts[NN]`) and emits the cap decision. The Delegate acts
on this stdout, never on its own cap inference — restoring v1 `verdict-write.sh`'s hard cap as a
**script guarantee**, not a model instruction.

```bash
scripts/revise-cap.sh "$RUN_DIR/delegate-state.json" 05 2
# stdout: "revise" (under cap) | "escalate" (new count >= cap)
```

| Arg | Required | Description |
|-----|----------|-------------|
| `<delegate-state.json-path>` | yes | Abs path to the per-run `delegate-state.json`. |
| `<NN>` | yes | Zero-padded checkpoint ordinal (the `revise_counts` key). |
| `<cap>` | yes | Integer cap (default policy: 2). |

- **Output:** `revise` or `escalate` to stdout; the file's `revise_counts[NN]` is incremented and
  written atomically (`.tmp` → `os.replace`, so concurrent calls cannot corrupt the JSON).
- **Deps:** POSIX `sh` + `python3`.
- **Exit codes:** `0` success; `1` any error (file not found, invalid JSON, non-integer cap, write
  failure).
- **Caller:** the v2 Delegate (manager mode), on a `revise` verdict.

---

# Ledger `Robin's call:` set (`ledger-set-robins-call.sh`)

Deterministic `Robin's call:` population on an escalation resolution (Delegate v2, spec W6 / AC14).
The model never hand-edits the append-only ledger (`delegate-decisions.md`): this one-shot locates
the blank `Robin's call:` line for record `NN` and fills only that line, touching nothing else — so
the append-only invariant stays a **script guarantee**. `ledger-append.sh` is untouched.

```bash
LEDGER_FILE="$RUN_DIR/delegate-decisions.md" \
  scripts/ledger-set-robins-call.sh 05 "approved as-is"
```

- **Inputs:** `<NN>` (checkpoint ordinal) + `"<literal value>"`. Among `NN`'s § 9 records
  (`## NN.<attempt> — <timestamp>`) it targets the one whose `decision:` is `escalate` —
  `Robin's call:` only ever resolves an escalation, and `revise` records carry a blank field that
  stays blank (so `NN` alone is ambiguous on the revise→escalate cap path). The ledger path
  resolves from `$LEDGER_FILE` (preferred) else `$RUN_DIR/delegate-decisions.md`.
- **Output:** that escalate record's blank `Robin's call:` line is filled (atomic `.tmp` →
  `os.replace`; every other byte preserved). Refuses to overwrite an already-filled field, and
  refuses if there is no unresolved escalation record for `NN`.
- **Deps:** POSIX `sh` + `python3`.
- **Exit codes:** `0` filled; `1` any error (no unresolved escalation for `NN`, already filled, bad
  args, write failure, or neither `$LEDGER_FILE` nor `$RUN_DIR` set).
- **Caller:** the v2 Delegate (manager mode), on an escalation resolution.

---

## ChatGPT flat export

`sync-chatgpt-export.sh` copies canon visual docs + locked `reference/` assets into
`../chatgpt-export/` (flat directory for ChatGPT and similar upload UIs).

```bash
./scripts/sync-chatgpt-export.sh
ls ../chatgpt-export/
```

Run after editing `LORE.md`, `VISUAL-CANON.md`, `VISUAL-SYSTEM.md`, or adding a locked
reference image. Full manifest: `reference/README.md` (copied flat as `UPLOAD-INDEX.md`).

# Copilot cloud-agent status

`scripts/copilot-status.sh` reports GitHub Copilot cloud-agent spend and the open PRs the
agent has opened across `rheos` and `Novadiem-Studio`: AI credits used against the monthly
allowance, days to reset, Actions minutes, and each agent PR's draft state, size and CI.
`--alerts` prints only what needs a human (credits under 20% with more than three days
left, net overage billing, a finished agent PR awaiting review or with an empty diff, failing CI, or CI held for approval) and is silent otherwise. CI state comes from the head commit's Actions runs, because GitHub holds workflow runs on Copilot PRs as `action_required` until someone approves them, and held runs never show up in the PR's status rollup.
`--json` prints the full snapshot.

Needs the `user` scope on the gh token (`gh auth refresh -h github.com -s user`). Each run
appends a line to `~/.novadiem/copilot-usage.jsonl`. The billing API reports Copilot credits
as one aggregate SKU. The "since last run" delta is the cost of one task only when a single
session ran between the two snapshots; otherwise it is their combined spend. The web AI usage
page is still the only per-model breakdown.

**`scripts/challenger-spawn-hook.sh` (issue #135).** A PreToolUse hook on the Agent tool that
denies any Challenger spawn whose `model` is not opus or fable, including an omitted model. It
fails open on bad input and never touches other roles. Wiring, in `~/.claude/settings.json`:

```json
"PreToolUse": [{ "matcher": "Agent|Task", "hooks": [{ "type": "command", "timeout": 5,
  "command": "/bin/sh -c '[ -x \"$0\" ] && exec \"$0\"; exit 0' /Users/robin/Code/novadiem/bureau/scripts/challenger-spawn-hook.sh" }] }]
```
