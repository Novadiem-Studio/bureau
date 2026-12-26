# Delegate Bridge — Integrated Topology (v2)

> On-demand module for `docs/delegate-bridge.md`. Load only for integrated-topology runs or v2 implementation work.

# Integrated topology (v2)

In v2 the Delegate is the **default top-level session** Robin talks to, and it spawns the Conductor as a
**resumable host subagent**. At each checkpoint the Conductor *returns* a structured block to
the Delegate instead of emitting an interactive `[CHECKPOINT]`; the Delegate stages the cold
read-set and spawns a fresh cold reviewer through `scripts/run-cold-reviewer.sh`, then
resumes the Conductor with the selected host primitive. The file-mailbox relay (the `watcher.sh` poll loop +
`await-verdict.sh`) is not in this path. All v1 review content survives unchanged — the 6-item
critic checklist, the 9 escalation signals, the verdict schema + Artifact-hash binding, the 5-step
integration checklist, and the § 9 ledger schema — only the topology and the invocation mechanism
change.

Startup invariant: the Delegate creates the run dir first with
`scripts/run-start.sh ... --no-pointer-echo`, so the run-scope file exists for post-hoc specialist
membership without placing its nonce in the Delegate transcript. The Conductor reads that file
privately before its first specialist spawn and puts the nonce only in specialist `Run nonce:`
prompt lines; it never returns, logs, or summarizes the value. The former `role:delegate`
`.delegate` pointer and its hook attribution are retired; no current startup path writes one.

On Claude, terminal `account-run.sh` recovers the Delegate, Conductor, and specialist legs from
JSONL using the identities recorded in `delegate-state.json`, SPAWN-EVENTs, and the run-scope
nonce. On Codex it records the named manager/Conductor/specialist accounting gap and uses the
transport mapping in `docs/host-runtime.md`; the topology and checkpoint protocol are otherwise
unchanged.

This section is the single source both personas (`agents/delegate.md`, `agents/orchestrator.md`)
and the three one-shot scripts reference. A reader can build all of them from this section alone.

## v2 §1 — Conductor return-block schemas (OQ2)

The Conductor returns its checkpoint payload as a fenced block in its final message. The Delegate
parses `return-type` FIRST, then branches. The shared header applies to both shapes; a
`routine-checkpoint` adds the integration-subtype fields, and a `genuine-fork` adds three fields.
This is the parse contract the Delegate and the prompts.md builders implement; reproduce it
verbatim:

> RECIPROCAL SYNC NOTE: `agents/orchestrator.md § A4` reproduces this CONDUCTOR-RETURN schema
> verbatim. If the schema is edited in one file it must be edited in the other, in the same
> commit. The canonical source is this section (`docs/delegate-bridge/v2-integrated.md § v2 §1`);
> the A4 copy is the Conductor's per-checkpoint reminder.

```
CONDUCTOR-RETURN
return-type:     routine-checkpoint | genuine-fork   # parse this first
checkpoint:      NN
run-dir:         <abs RUN_DIR>          # echoes the Delegate-created run dir for verdict binding
artifact:        <abs path>
artifact-hash:   <sha256>               # Delegate binds the verdict to this (FR9)
log-slice:       <abs path>             # this checkpoint's slice ONLY — never full log.md (FR5/EC8)
resume-token:    <unique opaque string> # A1 integrity marker; Conductor must echo it on resume
# NOTE: the return block carries NO revise counter (W5). The SOLE cap authority is the
# Delegate's delegate-state.json#revise_counts[NN] (W-a), mutated by revise-cap.sh (W-c);
# the Conductor never tracks or echoes it.
question:        <one line>
# routine-checkpoint adds:
checkpoint-subtype: routine | integration
worktree-path:   <abs> | (none)         # integration subtype only — feeds integration-gate.sh
base-ref:        <git-ref>              # integration subtype only
gate-point:      phase | interval | post-merge | final   # integration subtype only (#92 cadence)
# NOTE: each element of claimed-gates below MUST be an object with "name"/
# "command" keys. A bare-string element is not a valid claim — integration-gate.sh
# drops it and records the shape problem in errors[] rather than silently
# counting it (issue #74). Add "guard": true to a quick self-contained check (a protected-files
# git diff, a pin; never a suite or a command needing a secret): the gate re-runs it (#176).
claimed-gates:   [<single-line inline JSON array of {"name","command",...} objects>]   # integration subtype only (cross-check input)
# genuine-fork adds:
escalation-reason: <one line>
signal-fired:    <one or more of 1..9 — the escalation signals in agents/delegate.md>
pending-checkpoint: <"routine on artifact X; held until fork resolves" | none>   # EC5
```

Every field is a fact or a mechanical routing tag. `signal-fired` carries the integer id of the
matched escalation signal, so the classification is auditable, never a free-text judgment. The
Conductor writes `artifact`, `log-slice`, and `state.json` BEFORE it returns (EC1
write-before-return), so a dead-Conductor recovery finds the checkpoint-completing artifacts on
disk.

A pre-spec grill checkpoint adds no new return-block field and no `checkpoint-subtype: grill`.
If the batched items are a material Robin decision, return `genuine-fork` using the existing
escalation signal(s). If the checkpoint is only a low-stakes confirmation of recommended
defaults, return `routine-checkpoint` with `checkpoint-subtype: routine`.

## v2 §2 — Mode detection (OQ4)

Two-layer, **spawn-prompt-authoritative**:

(a) The Delegate's spawn prompt to the Conductor carries an explicit `topology: integrated`
directive: *"return to me at each checkpoint; do not write `NN-request.md`, do not call
`await-verdict.sh`, do not emit an interactive `[CHECKPOINT]`."* This is authoritative from the
first Conductor turn; `RUN_DIR` already exists because the Delegate created it before spawning.

(b) The Delegate writes `delegate-state.json#topology: "integrated"` (the Delegate-only file, W-a).
A *resumed* Conductor (or Delegate) reads it to re-derive mode; the Conductor never writes
`delegate-state.json`.

The Conductor's per-checkpoint branch evaluates, in order:

1. spawn-prompt `topology: integrated` (or, on resume, `delegate-state.json#topology: "integrated"`)
   → **v2 return-to-caller**;
2. else `RUN_DIR/delegate-session.json` present with a live watcher → **v1** write `NN-request.md` +
   `await-verdict.sh` (unchanged);
3. else → interactive `[CHECKPOINT]` (the default, unchanged).

v1 detection is unchanged precisely because FR16 forbids touching the launcher that writes
`delegate-session.json`.

## v2 §3 — Cold-reviewer spawn recipe (OQ3, SINGLE SOURCE)

This is the canonical invocation **both** the v2 Delegate and the refactored v1 watcher (Phase 4)
use. Document it verbatim:

```sh
REVIEW_META="$(
  scripts/run-cold-reviewer.sh \
    "$RUN_DIR" "$CTX" NN "NN-<k>" "<artifact-basename>" "<routine|integration>"
)"
REVIEWER_VERDICT_PATH="$(printf '%s' "$REVIEW_META" | jq -r .verdict_path)"
REVIEWER_ENVELOPE_PATH="$(printf '%s' "$REVIEW_META" | jq -r .envelope_path)"
```

`$CTX = RUN_DIR/checkpoints/NN-context/` is the staged input packet (v2 §9). The helper rejects
symlinks, a full `log.md`, and transcript-like files, reads the host runtime and Delegate model
from `model-routing.json`, computes the staged artifact's SHA-256 and writes it to
`$CTX/artifact.sha256` (v2 §9), writes the packet manifest `$CTX/artifacts.sha256` and names every
artifact in it in the prompt, logs the exact task prompt before the provider call, and emits
deterministic verdict/envelope/event/stderr paths plus `artifact_sha256` and `hash_match` (the
FR9 binding pre-check) and `artifacts_read_complete` / `artifacts_unread` / `artifacts_unexpected` (the packet-coverage
check against the verdict's `Artifacts-read`). A `false` on either appends a warning line to
`RUN_DIR/log.md`. The Delegate remains the authority: on `hash_match: false` or
`artifacts_read_complete: false` it discards the verdict and re-spawns.

- **Claude adapter:** preserves the proven CWD=`$CTX`, `--setting-sources ""`,
  `--system-prompt`, `--tools "Read"`, `--add-dir "$CTX"`, inline-schema, no-session-persistence
  recipe. `--bare` remains forbidden because it breaks Claude authentication.
- **Codex adapter:** copies the staged packet to a temporary directory, runs an ephemeral
  `codex exec` with `--ephemeral --ignore-user-config --ignore-rules`, disables network tools, sets the snapshot
  read-only, and explicitly denies the live run, target repository, framework checkout, home
  directory, and Codex/Claude session stores. `--output-schema` binds the verdict. The task
  prompt names snapshot paths only.
- **Cursor adapter (two phases):** the recipe above exits 2 with a Task plan
  (`<spawn>-reviewer-task-plan.json`, `CURSOR-REVIEWER-HOST-TASK-REQUIRED`); the Delegate issues
  the local blank read-only Task, saves its final message, and runs the same recipe with
  `--resume <response-file>` prefixed. The resume binds the response to the plan (spawn, checkpoint,
  staged artifact digest), validates the verdict against `config/delegate-verdict.schema.json`,
  writes verdict and envelope atomically, marks the plan resumed, and returns the same
  `REVIEW_META`. See `docs/host-cursor.md § Cold reviewer`.

In both adapters the reviewer physically cannot read `RUN_DIR/log.md` or a prior verdict. The
leak is prevented, not caught (AC13). The normalized envelope lets the existing
`append-reviewer-tokens.sh` account either provider without changing the ledger schema. Full
host guarantees and the non-reviewer Codex accounting gap are in `docs/host-runtime.md`.

## v2 §4 — COLD-REVIEWER-MODE markers + slice recipe (W-d)

`agents/delegate.md` is a dual-mode file (manager/relay mode + cold-reviewer mode). The
cold-reviewer-mode content is wrapped in two exact marker lines, each on its own line:

```
# COLD-REVIEWER-MODE:BEGIN
…the cold-reviewer-mode section: the 6-item critic checklist, the 5-step verifying checklist,
the 9-signal backstop, the verdict semantics, the FR-44 note, and the DELEGATE FLAG guard…
# COLD-REVIEWER-MODE:END
```

Both the v2 Delegate's stager and the refactored v1 watcher extract ONLY that section with the same
`awk` slice:

```sh
awk '/^# COLD-REVIEWER-MODE:BEGIN/,/^# COLD-REVIEWER-MODE:END/' \
  "$ROOT/agents/delegate.md" > "$CTX/delegate-reviewer.md"
```

The output file is **`delegate-reviewer.md`** — this is what gets staged into `$CTX`. The full
dual-mode `agents/delegate.md` is NEVER staged: it grants manager-mode Bash/Write/spawn
capabilities a read-only reviewer must not read as its own (W7 capability-contamination guard).

## v2 §5 — Gate-execution ownership (OQ1)

`scripts/integration-gate.sh` is the **single shared executor** for integration checkpoints:

- The **v2 Delegate** (manager mode) invokes it before spawning the cold reviewer at an integration
  checkpoint.
- The **refactored v1 watcher** calls it in place of its inline executor (Phase 4 / Prompt 4) — one
  copy, two callers, no duplicate to drift.
- **Inputs (CLI flags):** `--checkpoint-type`, `--worktree-path`, `--base-ref`, `--claimed-gates`,
  `--known-flaky-gates` (optional), `--state-json`, `--out <dir>`, and the optional gate-mode
  flags `--gate-mode <local|ci>`, `--final`, `--post-merge`, `--since-ref`, `--pr`, `--repo`, `--ci-timeout`,
  `--ci-poll`, `--ci-no-checks-grace` (#92; `scripts/README.md § Integration gate`).
- **Gate mode (#92):** `local` (the default; the v1 watcher always uses it) runs the canonical
  gate set in the worktree. `ci` confirms `gh pr checks` is fully green on the worktree's exact
  HEAD, polls with a deadline, and treats pending as a wait, never a pass. It falls back to
  `local` for a `--final` or post-merge gate (`--post-merge`, a merge commit since
  `--since-ref`, or an unresolvable `--since-ref`) unless the project file declares `ci_covers_full_suite: true`, and for no known
  PR, no `gh`, or no checks on the head commit. A `--final` gate in `ci` mode that runs the local suite still reads the
  head's CI once, as a `ci-final-veto` gate (#149). The Delegate chooses the mode per
  `agents/delegate.md` § Main manager loop, step 2; a run with no PR or no CI runs its final
  gate in `--gate-mode local --final`, since `ci --final` is always red there (`no_pr`,
  `gh_missing` or `no_checks`).
- **Output:** writes `integration-results.json` to the `--out` dir, naming `gate_mode`,
  `gate_mode_reason` and `gate_commands`, and streams every gate's stdout/stderr into
  `--out/gate-output/` (kept for diagnosis; not part of the reviewer's artifact manifest, but
  named in the integration prompt as read-on-demand evidence, #176). In `ci` mode CI stands in
  for the manifest gates only: the regression runner still runs locally (`local_in_ci: true`),
  and claimed gates marked `"guard": true` are re-run in either mode (`claimed_guard: true`).
- **Regression runner (#99):** after canonical selection, a linked worktree's untracked
  suite can be refreshed from the target repo's main checkout by replacing its ignored
  `.bureau/regression/` directory, recorded in `regression_runner`. A selected run-directory
  runner and ordinary absence retain their existing behavior; unsafe refreshes escalate,
  and removed/broken tracked suites remain red (`scripts/README.md § Integration gate`).
- **Deps:** POSIX `sh` + `python3` + `git` — exactly what `watcher.sh` already required, so a
  pure-v1 host gains no new dependency. CI mode also uses `gh` when present.

"The build cannot grade its own homework" (FR14): the Delegate runs the gates; the Conductor/build
never runs them, and the cold reviewer never runs them (it stays read-only). The canonical gate set
is resolved from the project's own runners/manifest, never from `claimed-gates` — the verified party
does not define what gets executed.

## v2 §6 — Ledger ownership (OQ5 / W6)

The **Delegate** (top-level session, manager mode) appends each verdict via the **unchanged
`scripts/ledger-append.sh`** — one call per cold-reviewer verdict = one appended record (the
per-verdict / single-writer / append-only invariants of FR10, § 9 schema).

Record labels: `NN.A` for a cold-reviewer verdict at checkpoint NN, attempt A; `NN.Fk` for the k-th
Conductor-raised genuine fork at checkpoint NN (no reviewer ran; the Delegate appends it before
asking Robin). `ledger-set-robins-call.sh` accepts either form, and a bare `NN` when exactly one
escalation record at that checkpoint still has a blank `Robin's call:` line.

`Robin's call:` on an escalation-resolution entry is filled by the deterministic one-shot
**`scripts/ledger-set-robins-call.sh`**, NOT by a model hand-edit:

```
ledger-set-robins-call.sh <NN> "<literal value>"
```

It locates the blank `Robin's call:` line for record `NN` and fills only that field, touching
nothing else. The model never writes to `delegate-decisions.md` directly, so the append-only
invariant stays a SCRIPT guarantee (it would degrade to instruction-enforced if the warm Delegate
free-hand-edited the file).

## v2 §7 — Deterministic revision cap (W-c / FR11)

On a `revise` verdict, the Delegate calls **`scripts/revise-cap.sh`**:

```
revise-cap.sh <delegate-state.json-path> <NN> <cap>
```

It atomically increments `revise_counts[NN]` in `delegate-state.json` and emits to stdout:

- `escalate` — if the new count reaches `cap`;
- `revise` — otherwise.

The Delegate acts on this stdout, never on its own cap inference. **Default cap: 2.** The cap is a
SCRIPT guarantee, not a model instruction — this restores v1 `verdict-write.sh`'s hard cap ("rewrite
to escalate at cap regardless of what the Delegate emitted", AC15). The return block carries no
counter (W5), so the cap can neither fire early nor never.

## v2 §8 — `delegate-state.json` spec (W-a / Data Models)

New file, per-run, at `RUN_DIR/delegate-state.json`. **Delegate-only writes.** Schema:

```json
{
  "topology": "integrated",
  "conductor_agent_id": "<id>",
  "active_checkpoint": "NN",
  "revise_counts": { "NN": 0 },
  "revision_cap": 2
}
```

Field notes: `topology` is the OQ4 resume echo (read by a resumed Conductor; `"watcher"`/absent ⇒
not v2). `conductor_agent_id` is the EC2/EC6 reconnect handle, rewritten at each checkpoint boundary.
`active_checkpoint` is the EC2 resume marker. `revise_counts` is the EC7 cap counter, mutated by
`revise-cap.sh` (v2 §7), never the model. `revision_cap` is an optional override (default 2).

`state.json` is unchanged and **Conductor-only** (it still carries `#scope`, `#git`, etc. that
`integration-gate.sh` reads). `delegate-state.json` is additive: no v1 script reads it (it did not
exist in v1), and `delegate-session.json` (the v1 launcher's PID file) is a different file,
untouched.

**Single-writer-per-file invariant (extended).** The bridge keeps exactly one writer per file:
`state.json` → **Conductor** only; `delegate-state.json` → **Delegate** only. A Conductor
read-modify-write of `state.json` can never clobber the Delegate's runtime block, because the two
blocks live in two files (this is why W-a chose a separate file over "Conductor re-reads before
every write", AC16).

## v2 §9 — Staged manifest (per-checkpoint)

Every new reviewer spawn rebuilds `$CTX = RUN_DIR/checkpoints/NN-context/` from current
sources. This is unconditional: Conductor re-returns, Delegate corrections, human edits, and
retries all use the same path. A matching staged hash alone does **not** prove freshness.

Before invoking `run-cold-reviewer.sh`, write
`RUN_DIR/checkpoints/NN-review-sources.json` outside `$CTX`:

```json
{"files": {
  "plan.md": ["/absolute/RUN_DIR/plan.md"],
  "spec.md": ["/absolute/RUN_DIR/spec.md"],
  "state.json": ["/absolute/RUN_DIR/state.json"],
  "log-slice.md": ["/absolute/RUN_DIR/checkpoints/NN-log-slice.md"]
}}
```

Each value is an ordered nonempty list of absolute **live source** paths. Prefer separate
artifacts; a composite is rebuilt by concatenating its listed sources with one newline
between each, never by copying an earlier composite. Sources inside `$CTX`, prior review archives, archived slices, full logs, transcripts
or verdicts are refused. Do not include framework instructions or digest files: the
helper derives those itself. Missing recipes/sources fail closed before a provider runs.
For integration, run the gate into `checkpoints/NN-gate-sources/` (outside `$CTX`) and
include its current `integration-results.json` and each retained `gate-output/` file in
`files`; regenerate the gate for every integration review. Routine packets exclude them.

`stage-cold-review.py`, called by the dispatcher, derives packet bytes and their digests
from the same source reads, checks the sources stayed stable while building, replaces the
old packet completely, and preserves the exact read-set in
`checkpoints/<spawn-id>-reviewer-context/` **before** dispatch. It also archives the current
slice at `checkpoints/<spawn-id>-log-slice.md`. Both archives are outside `$CTX` and must
never be added to a later packet. A reused spawn id is refused; retry with a new id.
Lost historical inputs are recorded as lost, never reconstructed and labelled original.
Cursor `--resume` validates the frozen packet against that spawn's archive; it does not
restage from potentially changed live sources while a Task is in flight. Readiness audits
retain their separate sealed-packet contract.

The rebuilt packet contains exactly:

- **the artifact under review** (copied by name), the primary artifact named as
  `<artifact-basename>`;
- **any supplementary artifacts** the checkpoint also reviews (e.g. `spec.md` staged beside a primary
  `plan.md`), copied by name. Every staged file outside the fixed set in this list is an artifact:
  the helper names each one in the prompt with its digest, and the reviewer must read it;
- **`log-slice.md`** — this checkpoint's log slice only;
- **`state.json`** — the scope projection (the Conductor writes this before returning);
- **`bureau-agents.md`** — an immutable content-copy of canonical `$ROOT/AGENTS.md`, read first so
  the reviewer can satisfy the Bureau startup instruction without access to the live framework root;
- **`conventions.md`** — router from `$ROOT/docs/`;
- **`conventions/`** — convention modules from `$ROOT/docs/conventions/`, loaded on demand;
- **`delegate-reviewer.md`** — the cold-reviewer-mode SECTION of `agents/delegate.md`, via the W-d
  slice (v2 §4);
- **`integration-results.json`** — integration checkpoints only, written by `integration-gate.sh`
  into the separate gate-source directory and copied from that source recipe. The kept
  output is staged in `$CTX/gate-output/`; `run-cold-reviewer.sh`
  leaves that directory out of the artifact manifest, like `conventions/`, and names each of
  its files in the integration prompt as evidence to read on demand (#176).
- **`artifact.sha256`** — the artifact's SHA-256 in `sha256sum` text format, written into `$CTX` by
  `stage-cold-review.py` while building the packet, before archiving and dispatch. The reviewer is
  Read-only and cannot compute a digest; the task prompt tells it to copy this value verbatim into
  `Artifact-hash`. Added 2026-09-05 after a routine verdict returned an all-zeros placeholder hash
  and had to be discarded (FR9).
- **`artifacts.sha256`**: the packet manifest, also written by `stage-cold-review.py`
  during packet build, before archiving. One
  `sha256sum`-format line per artifact (primary first, then the supplementary artifacts sorted),
  packet-relative paths. The prompt names every artifact with its digest, and the verdict's
  `Artifacts-read` must list each one as `{path, sha256}` copied from this file. The helper checks
  that list against the manifest in both directions and returns `artifacts_read_complete`,
  `artifacts_unread` and `artifacts_unexpected` (a reported pair not in the manifest); the
  Delegate discards an incomplete verdict and re-spawns, as for `hash_match: false`. Added
  2026-09-25 (#79): the prompt used to name the primary alone, so a staged `spec.md` went unread and
  the reviewer accepted spec-side fixes on the plan's evidence (rheo-stream run 0d, checkpoint 02).

**NEVER staged:** the full `log.md`, the full dual-mode `agents/delegate.md`, any prior
`NN-verdict.md`. `$CTX` is the cold reviewer's only read root (v2 §3), so the manifest IS its world;
the full `log.md` being absent is what makes the verdict cold (FR5/EC8). Derived
`*log-slice*` names are forbidden; only the root current `log-slice.md` is allowed in
routine/integration packets. Readiness packets forbid every log-slice name.

## v2 §10 — Cold-reviewer signal backstop + named gap (FR8 / AC3)

For every routine checkpoint the cold reviewer **independently re-applies all 9 escalation signals**
(`agents/delegate.md`) against the staged manifest, as a backstop to the Conductor's classification:
a genuine fork the Conductor under-classified as routine is caught when the cold reviewer returns
`escalate` (which the Delegate then surfaces to Robin). Detectability from the staged artifact +
context alone:

| # | Signal (abbrev) | Cold-detectable? | Why |
|---|---|---|---|
| 1 | Challenger BLOCKER fix wrong/thin | Yes | Adjudication review (checklist item 1) reads the BLOCKER + fix in the artifact + log-slice. |
| 2 | Scope decision materially changes cost/timeline | Partial | Detectable if the scope/cost is written into the artifact; a conversation-only cost claim is invisible. |
| 3 | Two equally valid approaches, tradeoff is Robin's | Partial | Detectable if both approaches are in the artifact; an alternative discussed only in conversation is not. |
| 4 | Touches a Robin-marked sensitive system (prod DB, billing, auth) | Yes | Enumerated-keyword/name match on the artifact (same posture as verifying mode). |
| 5 | Production/release deploy, public shipping | Yes | The artifact/plan names the action. |
| 6 | Destructive/irreversible, secrets/access, security/privacy | Yes | Artifact/diff inspection + keyword. |
| 7 | Unresolved BLOCKER · exhausted revision cap · specialist conflict | Partial | BLOCKER + conflict are in the artifact/log-slice; **cap-exhaustion is NOT cold-detectable** — it is a cross-checkpoint counter the warm manager owns (`revise_counts`, EC7). |
| 8 | Unexpected scope expansion · overlaps Robin's unrelated work | Partial | Scope-expansion vs spec § Requirements is detectable; **"overlaps unrelated work" is NOT** — it needs live external context. |
| 9 | Spec-compliant but doctrine-violating (over-engineering) | Yes | The reviewer has the staged conventions router/modules + the artifact. |

**The named residual under-escalation gap:** cap-exhaustion (7), unrelated-work overlap (8), and
conversation-only tradeoffs (2/3). The cold reviewer cannot independently catch these. For (7) the
warm Delegate manager enforces the cap before spawning a reviewer (EC7, via `revise-cap.sh`). For (8)
and the conversation-only parts of (2/3), the **Conductor's classification remains primary** — it is
the only actor that sees the conversation. The backstop catches the artifact-detectable majority (1,
4, 5, 6, 9 fully; 2, 3, 7-BLOCKER/conflict, 8-scope-expansion to the extent written); the gap is
stated, not hidden (FR8, AC3 — the Challenger checks both).

---
