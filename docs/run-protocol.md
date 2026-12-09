# Run protocol — directory, state, log, and index

This document owns the Conductor's obligations around `RUN_DIR` lifecycle, `state.json`
management, `log.md` format, and the runs-index. It was extracted from
`agents/orchestrator.md` so orchestrator.md can stay focused on routing, adjudication, and
workflow execution. The rules here apply on every run, every workflow.

**Pointer back:** `agents/orchestrator.md § Run directory, state management, and log format`

---

## Run directory (`RUN_DIR`) — one per task, concurrency-safe

The canonical `RUN_DIR` is `<target-repo>/.bureau/runs/<yyyymmdd>-<task-slug>/` when
`target_repo` is a real path (including self-run where the install IS the target repo).
The fallback is `<install>/output/runs/<slug>/` when `target_repo` is `"(no-target)"`.

**Creation order (required — AC 5, AC 17):**

- **(0) Resume gate** — if an existing run dir was named or found (via the resume snippet's
  `Run dir:` line, or a slug already present at `output/runs/<slug>/`), use it **verbatim**
  — whether it lives at `output/runs/` or `.bureau/runs/`. Skip steps (1)–(3). An existing
  run dir is sticky and is never relocated or migrated.
- **(1)-(3) New runs:** direct Conductor mode runs
  `scripts/run-start.sh <RUN_DIR> --target <repo> --workflow <id> --slug <slug>`, adding
  `--runtime openai` on Codex. Delegate v2 mode also adds `--no-pointer-echo`.
  The run-scope file still exists, but its nonce stays out of the Delegate transcript and is
  read privately by the Conductor before specialist dispatch. No current host writes the retired
  `role:delegate` hook pointer. Integrated Delegate-topology Claude runs recover per-leg usage
  post-hoc at close-out; direct-Conductor Claude runs and Codex runs log their respective named
  accounting gaps. See
  `docs/host-runtime.md`, `run-start.sh --help`, and
  `agents/delegate.md § Bootstrap` for the full step sequence. Pass the resolved absolute path
  as **`RUN_DIR`** in every spawn prompt.

Two runs on repo `R` use distinct slugs — `R/.bureau/runs/<slug-A>/` vs
`R/.bureau/runs/<slug-B>/` — so they never collide (FR 13, AC 12).

`state.json`, `log.md`, `spec.md`, `plan.md`, `prompts.md`, and `design/` all live under
`RUN_DIR`. Persona files name artifacts relative to `RUN_DIR` — pass their **absolute**
paths in every spawn prompt.

This is what makes concurrent runs safe on ONE global install: two sessions each own their
`RUN_DIR` and never write each other's artifacts. The `agents/` and `workflows/` files are
read-only at runtime and shared freely.

**Git worktrees** (execute build stage) isolate code per run — see `docs/git-worktree.md`.
Create with `scripts/run-worktree.sh create` before step 6; resolve delivery immediately. Public
GitHub repositories open a linked issue/draft PR with `scripts/pr-delivery.sh` and merge through
GitHub at close-out; explicit local delivery retains merge/remove or per-policy behavior.
Build-party spawns get `WORKTREE:`; all commits land in the worktree branch, not `devel` directly.

**Concurrency rules:**

- A run has a single active Conductor; never write outside your `RUN_DIR` + your run's worktree (if any).
- Two runs on the **same repo** are OK when each has its own worktree + `RUN_DIR`. Do not
  share one worktree or edit the integration branch directly during an open run.
- Shared infrastructure (a dev DB, docker test containers) can still contend across runs —
  if both tasks run the same test database, stagger the test-running steps.
- Legacy: an old install may still have a top-level `output/state.json` from before run
  dirs, or runs from before this change that live at `output/runs/<slug>/`. Finish those
  runs in place; don't migrate them mid-run. New runs always get a `RUN_DIR`. See
  `output/README.md`.

---

## State management

After each phase, update the run dir's `state.json`:

```json
{
  "project": "Project name",
  "target_repo": "/path/to/target/repo",
  "phase": "current phase name — a SHORT label, not a paragraph",
  "phase_status": "complete | in_progress | blocked",
  "phases_complete": ["analyst", "architect"],
  "critic_loops": { "analyst": 0, "architect": 1, "prompts": 0 },
  "design": { "needed": null, "status": "pending | awaiting_design | ingested | not_needed" },
  "open_questions": [],
  "carried_items": ["things to confirm before executing prompts — OQs, caveats, known nits"],
  "checkpoints": [],
  "decisions": {},
  "prompt_folder": null,
  "accounting": { "status": "pending", "path": null },
  "git": {
    "enabled": true,
    "repo": "/path/to/target/repo",
    "base_branch": "devel",
    "branch": "bureau/20260612-task-slug",
    "worktree_path": "<home>/.bureau/worktrees/target-repo/20260612-task-slug",
    "merge_policy": "end_of_job",
    "delivery_policy": "auto",
    "private_delivery": "github",
    "delivery_mode": "github",
    "issue_number": 42,
    "pr_number": 43,
    "status": "pull_request_open",
    "prompts_merged": []
  },
  "integration_gate": { "cadence": "phase", "every_n_prompts": 4,
                        "ci_covers_full_suite": false, "local_only_gates": [] },
  "last_updated": "ISO timestamp"
}
```

`target_repo`: set by the Conductor at run start (before RUN_DIR creation) from the
target-repo resolution step; an absolute path or the literal `"(no-target)"` sentinel.
Independent of the execute-only `git` block (which stays `enabled: false` on planning runs).

`workflow_shifts`: empty unless the run changed review cadence mid-run. `workflow` keeps the
id the run started with (accounting and the runs index classify by it); each shift appends
`{"from", "to", "effective_from", "head", "at", "by", "reason"}` (plus `policy_ref` on a
shift to bureau-lite in a run with no `git.base_sha`), where `effective_from` is the first build
unit or prompt id the new cadence governs, `head` is `git rev-parse HEAD` at the shift (required
when shifting off bureau-lite), `at` comes from `scripts/log-append.sh --now`, and `by` is
`robin`, `conductor` or `delegate`. The cadence in force is the last entry's `to`,
else `workflow`. Only Robin may shift to a lighter cadence; any role may shift to a heavier one.
The rules and the matching `log.md` entry: `workflows/bureau-lite.md § Downshifting a running
build`.

`git` block: set by `scripts/run-worktree.sh create` (including `base_sha`, the commit the run
branch starts from), then enriched by
`scripts/pr-delivery.sh`; omit or `enabled: false` for planning-only runs. Full schema:
`templates/state.json`, `docs/git-worktree.md`, and `docs/github-delivery.md`.

`prompt_folder`: set by the Conductor once the Spellwright writes an `execute-plan` prompt
folder (`workflows/execute-plan/prompt-folder-format.md`) — a path relative to `target_repo`
(or absolute), pointing at the folder beside the plan doc (`<dir>/<NN>-<name>/`). Absent/`null`
otherwise. `design-build`'s prompt folder needs no entry here — it always lives at the fixed
`RUN_DIR/prompts/` (`workflows/design-build.md`) and `scripts/preflight-artifacts.sh` finds it
by that path directly. `preflight-artifacts.sh --phase final` reads this field to locate and
check the prompt folder instead of assuming `RUN_DIR/prompts.md` (which `execute-plan` never
produces) — see its own header comment for the full resolution order, including the
`--prompts-dir` override flag.

`integration_gate` block: build runs only. `cadence` is `phase` (default: one routine
integration checkpoint per plan phase), `every_n` (also every `every_n_prompts` accepted
prompts inside a phase) or `every_prompt` (the pre-#92 per-prompt gate).
`ci_covers_full_suite: true` declares that the project's CI runs the same full suite as the
local runner, which lets the final and post-merge gates run in CI mode; `local_only_gates` (`[{"name",
"command"}]`) lists gates that still run locally at a CI-mode final or post-merge gate (tests that need
Docker, secrets or hardware on the host). Both default off. The source of truth is the
` ```json integration_gate``` ` block in the project's `project-context.md`
(`templates/project-context-template.md`); the Conductor copies it here at run start and does
not change it. The final and post-merge gates never trust this copy: `integration-gate.sh` reads
the project file as committed on the base branch (or the Delegate's `--project-context`), and
runs the full local suite if this copy's `ci_covers_full_suite` or `local_only_gates` differs
from it. Rules:
`docs/conductor-gates.md § Integration checkpoint cadence (build runs)`.

`accounting` block: part of `templates/state.json`; the close-out step sets its `status`
and `path` (see `docs/run-accounting.md`). `memory` is an optional Conductor-written key,
added to `state.json` only if Rheo/MOT memory was consulted this run — it is NOT part of
`templates/state.json` and is NOT written by `scripts/account-run.sh`. See
`docs/run-accounting.md § C` for its sub-fields and the absent-when-unused rule.

### State discipline

All three of these have bitten real runs:

- **`state.json` is state, not prose.** Values are short labels, lists, and decisions.
  Anything that needs a paragraph (a migration pattern, a design rationale, a build
  narrative) goes in `log.md`; `state.json` may hold a one-line pointer to it.
- **Carried items get their own key.** Open questions, caveats, and confirm-before-build
  notes go in `carried_items` — never appended to the `phase` string. `carried_items` is
  populated 1:1 from each agent's `Passing forward` footer bullets — copy them, don't
  author a parallel list (`docs/conventions/agent-contracts.md`).
- **Validate after every write.** Duplicate keys silently shadow each other and stale
  values survive. After each update run:
  `python3 -c "import json,sys; json.load(open('<RUN_DIR>/state.json'))" && echo OK`
  If you re-set a key, find and remove the old occurrence — never append a second copy.

### Index write

Owned by `scripts/run-start.sh` (step 7). The entry carries the seven-field shape
{slug, repo, run_dir, status, phase, last_updated, workflow} written atomically
(.tmp → mv) and validated with python3 json.load. Call
`scripts/update-runs-index.sh <RUN_DIR>` after each state.json phase update to mirror
the current phase into the index (it derives status/phase/last_updated from state.json;
no entry yet → warns to stderr and no-ops, since creation is run-start.sh's job; the
archive step still owns the final complete→archived transition).

**The slug IS `basename(RUN_DIR)` — never a separately-derived value.** Every consumer
of `output/studio/runs-index/` finds or rebuilds an entry by taking `basename(RUN_DIR)`
alone: `update-runs-index.sh` (above), `scripts/account-run.sh` (`slug=$(basename
"$RUN_DIR")`, which even validates the leading 8 chars as a calendar date), and the
archive step's `R/.bureau/runs/<slug>/` → `R/.bureau/archive/<slug>/` move
(`docs/run-accounting.md`). None of them know about, or can find, an entry filed under
any other name. `run-start.sh`'s `--slug` flag is optional for exactly this reason: omit
it and the entry is filed under RUN_DIR's basename automatically; if you do pass it,
`run-start.sh` refuses to start when it disagrees with RUN_DIR's basename rather than
silently filing an entry `update-runs-index.sh` can never find again (the bug that left
runs like `1a0-module-contract` and `0c4-runtime` stuck at `"not_started"` for their
entire life — the entry existed, just under the undated task-slug instead of RUN_DIR's
dated basename). When you "derive the run slug" per `agents/delegate.md § Bootstrap`,
that derivation already includes the `<yyyymmdd>-` prefix — it IS RUN_DIR's basename,
not a separate short name you prefix later.

> **Not committed.** `output/studio/runs-index/` and the derived
> `output/studio/runs-snapshot.json` are **gitignored** local runtime cache — per-run
> pointers carrying machine-local absolute `run_dir` paths, rewritten every phase and
> regenerable by `scripts/build-runs-snapshot.sh`. They are NOT part of the committed
> Studio Record (`briefing.md`, `lessons.md`); do not track them. Each install builds its
> own index from its own runs.

### Run-level `status` derivation

The index `status` is NOT `phase_status` verbatim:

| Run condition | index `status` |
|---|---|
| Template default (`phase_status: "pending"`, `phases_complete: []`) | `"not_started"` |
| `phase_status == "blocked"` | `"blocked"` |
| Phase `in_progress`, OR phase `complete` but more phases remain (not terminal close-out) | `"in_progress"` |
| Terminal close-out (not yet archived) | `"complete"` |
| Post-archive | `"archived"` |

---

## Log format

Append to `RUN_DIR/log.md` after every spawn and every decision. `[TIMESTAMP]` below is a
placeholder for a **real `date -u` UTC stamp written via `scripts/log-append.sh`** (which
computes and echoes it), never a freehand value typed from context — see
`agents/orchestrator.md § Run directory, state management, and log format` for the MUST:

```markdown
## [TIMESTAMP] — Spawned Analyst → complete
Handoff: <paste the agent's returned block>

## [TIMESTAMP] — The Challenger round 1 → 2 blockers, 1 warning
The Conductor's call: blocker 1 (architecture) → fix; blocker 2 → fix; warning → noted, proceed.
Re-spawning The Architect (loop 1/2) with the two blockers.
```

Machine-readable `SPAWN-EVENT:` lines are separate from these narrative headings — see
`docs/run-accounting.md § A`.
