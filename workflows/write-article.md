# Workflow: write-article

**When to use:** Robin wants to write a long-form article and run it through the full pipeline —
outline → a cross-model **ideas memo** → draft → higher-level improvement → a cross-model
**skeptic memo** → a configurable chain of cross-model improvement passes (Grok et al., editable
per run) → two humanizer passes → MDX output. Point it at a
topic. The publish destination is driven by an optional `RUN_DIR/publish-target.json`; if absent,
the workflow produces `RUN_DIR/article.mdx` only with no build or push.

**When NOT to use:** a quick edit to an already-published article (edit the `.mdx` directly);
content that isn't a long-form article — a blog post, a tweet, a release note, an email
(wrong shape; use `copy-review`/`message-framing` for short user-facing copy); or when the
cross-model stage should be skipped entirely (the spend isn't worth it for the piece — just
run The Scribe + The Counselor directly, no workflow).

**Type:** mixed — it spawns drafting agents (The Scribe, The Counselor) AND runs a dispatch
script (`scripts/model-pass.sh`) plus a cross-repo publish into devweb. It borrows
`operational-build.md`'s machinery (a runbook with action steps behind a gate), but note
`operational-build` is `Type: execute`; write-article is a machinery cousin, not the same type.

**Inputs:**
- A topic description — Robin provides it inline in the spawn or as a file path.
- Optionally a per-run `RUN_DIR/article-passes.json`. If present, it **replaces**
  `config/article-passes.json` entirely for this run (not a merge — predictable and explicit).
  Each pass carries `id`, `model`, `instruction`, `enabled`, plus two fields that decide WHERE and
  HOW it runs: `kind` — `improve` (default; the model returns a revised candidate the Scribe
  reconciles, step 8) or `memo` (the model returns ideas/objections the Scribe WEIGHS, never
  merges); and `stage` — for memo passes, `after-outline` (step 3a, the ideas memo) or
  `after-revise` (step 5a, the skeptic memo); improve passes run at the cross-model stage. The
  default config ships one of each: `grok-ideas`, `grok-skeptic`, `grok`.
  **A run may use local Codex instead of OpenRouter, and may drop the improve pass.** A pass whose
  `model` is `codex:<model>` runs the local Codex CLI on Robin's subscription (no OpenRouter
  spend), and a per-run config with no `improve` pass is a memo-only run: step 8 fires nothing and
  step 9 is a Claude-only revision that answers the skeptic memo. Pick this when the second model
  is there for new angles and objections rather than line edits (Robin, 2026-12-10: "Use local
  codex though, don't use Grok" and "The whole point is it's supposed to offer new angles to write
  it, not just do mechanical revisions"). Ready-made per-run configs live in
  `config/article-passes/`; copy one to `RUN_DIR/article-passes.json` before starting.
  `config/article-passes/codex-memos-breed-guide.json` is the Dec 10 breed guide shape: an ideas
  memo and a skeptic memo on `codex:gpt-6-astra` with the reader-facing breed guide briefs
  (`config/passes/ideas-breed-guide.md`, `config/passes/skeptic-breed-guide.md`), no improve pass.
- Optionally a per-run length band from the brief (for example "within about 25% of the input
  body"). The Conductor computes it **once**, before step 3, from `wc -w` of the input body (the
  researched draft or source text the brief measures against, not the whole input file with its
  source list), logs the base count and the floor and ceiling to `RUN_DIR/log.md`, and passes
  those same numbers in every Scribe and Counselor spawn from step 3 on. Never re-derive the band
  in a later spawn. Before step 12, check the latest version against **both** logged bounds with
  `wc -w`; if it falls outside the band, spawn one Scribe revise step (a new `NN-trim.md` or
  `NN-expand.md` version) that cuts or adds only enough to land inside it, keeping every fact,
  hedge and figure-check correction, and log the before and after counts. Then go on to step
  12. (On 2026-12-10 one run passed a wrong band to every spawn and needed an extra trim step;
  another finished about 31% over its input.)
- Optionally a `RUN_DIR/publish-target.json`. If present, it drives: the category/section enum
  (step 2), allowed MDX components (step 12), and the publish destination — repo path, content
  dir, build command, and live URL (step 14). If absent, the workflow produces `RUN_DIR/article.mdx`
  only; step 14 becomes article-only output with no build or push. Pre-built targets live in
  `config/publish-targets/`; copy the relevant one to `RUN_DIR/publish-target.json` before
  starting. `config/publish-targets/devweb.json` covers devweb.org.
- `RUN_DIR` is set by the Conductor per `docs/run-protocol.md`.
- For `openrouter:` passes, the OpenRouter key, supplied as `OPENROUTER_API_KEY` or through
  `OPENROUTER_KEYSTORE`, consumed by `scripts/model-pass.sh`. The script loud-fails (exit 4) if
  absent. `codex:` passes need no key: they need the Codex CLI on `PATH` (or `CODEX_BIN`).
- Out of scope: any live-web fact-check (figure-grounding is tool-free, against the draft's own
  cited sources); Gemini and other *direct* provider arms (reached only via `openrouter:`; GPT
  models are also reachable locally via `codex:`).
- In scope (standing-authorized): when a publish-target is configured, the workflow publishes live —
  it commits and pushes to `main` automatically once the proofreader clears and the build is green.
  See the Automation policy below. The dev→prod boundary is crossed under Robin's recorded standing
  authorization, gated by the proofreader, not left as a manual release step.

**Outputs:**
- `RUN_DIR/angle.md` — the angle, working title, proposed pillar.
- `RUN_DIR/versions/NN-<stage>.md` — **the versioned article line. Every stage writes a NEW
  immutable, zero-padded file; no stage ever overwrites another.** `NN` is creation order
  (`00`, `01`, …); the stage name disambiguates. The "current draft" at any point is the
  highest-numbered `versions/` file. This is what makes the run auditable end to end — diff any
  two stages forever. Typical sequence: `00-outline.md`, `01-draft.md`, `02-revise.md`,
  `03-grounding.md` (only if the figure gate triggers), `04-reconcile.md`, `05-humanize-1.md`,
  `06-humanize-2.md`, `07-article.mdx`. Memos live beside the spine in `memos/`, not in it: they
  are inputs to a version, never a version.
- `RUN_DIR/figure-check.md` — per-claim grounding record (only if the figure gate triggers).
- `RUN_DIR/passes/NN-<id>.md` — one durable candidate per cleared cross-model pass (the
  cross-model perspectives; kept in their own dir because the resume-skip predicate keys on them).
- `RUN_DIR/memos/input-<id>.md` — the packet handed to a memo pass (angle + outline + grounding
  notes for `after-outline`; the latest version for `after-revise`), kept so the memo is auditable
  against exactly what the model saw.
- `RUN_DIR/memos/NN-<id>.md` — one cleared memo per memo pass (ideas after the outline, objections
  after the revise). Memos are inputs to the Scribe, never merged mechanically; the Scribe's
  handoff records which ideas it adopted and which it declined, and the Conductor logs that.
- `RUN_DIR/manifest.md` — auto-written at close-out: one row per `versions/` stage (file, word
  count, one-line "what changed"). The audit index.
- `RUN_DIR/proofread.md` — the step-13 proofreader verdict (`CLEAR` | `HOLD`) + any concerns.
- `RUN_DIR/article.mdx` — a copy of the final `versions/NN-article.mdx`, for the publish step.
- Cross-repo (when a publish-target is configured): `<repo>/<content_dir>/<slug>.mdx` — written +
  committed + pushed live in step 14, automatically when the step-13 proofreader returns `CLEAR`
  and the build (if `build_cmd` is set) is green. Omitted when no publish-target is present.
- `RUN_DIR/log.md`, `RUN_DIR/state.json` — run narrative and close-out (step 15).

**Leans on skills:** `humanizer` and `spiral-dynamics` — both loaded by The Counselor in its
frame mode (step 1) and review mode (steps 10–11). The Scribe loads the lite house-voice rules
from `~/.claude/CLAUDE.md` for drafting.

**Reuses workflows:** `message-framing` (step 1 — The Counselor's **frame** mode) and
`copy-review` (steps 10–11 — The Counselor's **review** mode). These are reused **inline**: the
Conductor spawns The Counselor in the named mode and that mode IS the mechanism. There is no
workflow-nesting primitive in the Bureau — steps 1, 10, and 11 do NOT nest the other workflows
as sub-workflows; they reuse the same Counselor mode the other workflow runs.

**Automation policy — RESOLVED standing authorizations (Robin, 2026-06-24).** "Write an article"
runs to completion **autonomously and ships live** — it is automation, not a relay of approval
gates. The only thing that halts a run is a *real problem*, never a preference:
- **Cross-model spend — standing-authorized.** The memo passes (steps 3a, 5a) and the cross-model
  stage (step 8) fire the configured passes automatically; no per-run `[EXTERNAL-ACTION CHECKPOINT]`. Each call is still logged to
  `RUN_DIR/log.md` with an `[EXTERNAL-ACTION]` line (model, bytes, cost-signal, exit) for audit —
  the principal pre-authorized the *class* (Grok/OpenRouter and local Codex passes on his own
  drafts), every firing is logged. This is how a recurring gated action is automated legitimately; it is NOT an un-gated
  external action.
- **Data custody / disclosure — resolved.** (a) Sending pre-publication drafts to OpenRouter/xAI is
  accepted. (b) The published article does **NOT** disclose cross-model editing.
- **Live publish — standing-authorized (when a publish-target is configured).** The run commits and
  pushes to `main` automatically once the **proofreader clears** and the build (if `build_cmd` is
  set) is green. This is an explicit, recorded standing authorization to cross the dev→prod boundary
  FOR THIS WORKFLOW — not a silent boundary breach. Safeguards: the proofreader step (a cold
  automated check that HOLDS on any real concern), the green-build gate, and easy reversibility
  (`git revert` + push, or the target platform's rollback). When no publish-target is present, no
  boundary is crossed — the deliverable is `RUN_DIR/article.mdx` only.
- **The only stops are problems, not preferences:** (1) the **proofreader** finds a ship-blocking
  concern → hold just before commit + alert Robin; (2) `npm run build` fails → hold + surface;
  (3) config validation fails → hold + name the file. Nothing else waits for a human.

## Done criteria

The run is complete when ALL hold (the success path — proofreader `CLEAR`):
- `RUN_DIR/article.mdx` exists with valid frontmatter.
- The step-13 proofreader returned `CLEAR` (`RUN_DIR/proofread.md`).
- **If a publish-target is configured:** `build_cmd` (if set) exits 0 with any target-specific
  checks passing — e.g. for devweb, all-static routes (every route `○` or `●`, no `ƒ`). The
  article is committed and **pushed to `main`** — live at the target's `live_url` (step 14c).
- **If no publish-target:** `RUN_DIR/article.mdx` is the deliverable; step 14 logs article-only
  output and completes without build or push.
- `RUN_DIR/log.md` carries: the memo passes that fired (or were skipped) and the Scribe's
  adopted / declined ideas from each memo; the figure-gate decision; the logged cross-model pass
  list; one `[EXTERNAL-ACTION]` line per cross-model call that actually fired (memo and improve); the proofreader verdict; the
  push (if applicable); and the step-15 close-out with the count of paid passes.
- `RUN_DIR/state.json#accounting` is set (status `available` or, on failure, `unavailable`).

**Held (not complete):** if the proofreader returned `HOLD`, the run is paused just before commit
with Robin alerted (nothing written to the target repo, nothing pushed) — resolve the named
concerns, then re-run from step 13. A build failure (14b) halts the same way.

## Edge cases

- **Figure gate skipped (no numbers).** If the latest version carries no quantitative claims, step
  6 logs `grounding: not-triggered` to `RUN_DIR/log.md` and the run continues at step 7 without
  entering 6a (no `NN-grounding.md` version is created). This is a branch, not a failure.
- **A memo pass fails or is disabled.** Steps 3a / 5a log the failure (or `memo: not-configured`)
  and the run continues: the Scribe drafts from the outline alone, or reconciles without a skeptic
  memo. A memo is an input, never a gate.
- **A memo pass returns a rewrite instead of a memo.** `model-pass.sh --mode memo` cannot tell
  prose from ideas; the Scribe reads whatever cleared as a source of ideas only and never pastes
  it in. It notes the off-brief output in its handoff so the instruction file can be tightened.
- **Memo-only run (no improve pass).** A per-run config with only memo passes (for example
  `config/article-passes/codex-memos-breed-guide.json`) is a supported shape, not a failure: step 7
  logs an empty improve-pass list, step 8 fires nothing, and step 9 is the Claude-only revision
  that answers the skeptic memo.
- **All cross-model passes fail.** The step-8 batch may produce zero candidates (every pass
  errored, was skipped, or failed integrity). Step 9 then runs as a Claude-only final revision of
  the latest version. Every prior version is preserved — `model-pass.sh` writes nothing on failure.
- **Resume after interruption mid-batch.** Any cleared candidate already in `RUN_DIR/passes/` is
  reused — step 8 skips that pass without re-charging the paid call. The workflow re-reads the
  effective config and skips every pass whose candidate exists. Candidate identity is keyed on
  the pass **`id`** (the skip predicate matches `passes/[0-9][0-9]-<id>.md`; for memo passes,
  `memos/[0-9][0-9]-<id>.md`, see step 3a), not on list position `NN`, so
  reordering or disabling a pass in a per-run config between interruption and resume cannot cause
  a paid call to be re-charged.
- **Per-run config override.** If `RUN_DIR/article-passes.json` exists it replaces
  `config/article-passes.json` entirely (not a merge). The effective config is one or the other,
  never a blend.
- **A draft that is almost entirely a data table.** The figure gate triggers (6a grounds the
  numbers); the length-delta integrity bound in `model-pass.sh` may legitimately reject a
  cross-model pass that compresses the table — that is the partial-failure policy working, not a
  bug. Format step emits a `<RunTable>` only if the frontmatter carries a `run` object.

## Fallback behavior

- If a step fails (non-zero exit, agent error), the Conductor logs the failure to `RUN_DIR/log.md`
  per `docs/conventions/failure-signatures.md § Failure signature format` and raises a `[CHECKPOINT]`. **Do not
  auto-retry silently.**
- The article's recoverable state at any point is the latest clean `RUN_DIR/versions/` file. Every
  prior stage is preserved (immutable, numbered), so a bad step never destroys earlier work — roll
  back by reading an earlier version. The draft is never corrupted by a failed cross-model pass —
  the script fails closed and writes only to `passes/`.
- If config validation (step 7) fails, **stop and name the file** — never POST against a
  malformed config.
- If `npm run build` (step 14) fails, the article is NOT staged for release; surface the build
  error and `[CHECKPOINT]` — Robin or a follow-up run fixes the MDX.

## Observability

Everything that spends money or branches is logged to `RUN_DIR/log.md`:
- Every cross-model call (steps 3a, 5a, 8) writes an `[EXTERNAL-ACTION]` line (model, mode, bytes
  in/out, `finish_reason`, status, exit) — written by `model-pass.sh --run-dir`. Memo calls carry
  `mode=memo`, so the close-out count can split ideas/skeptic spend from improve spend.
- Each memo pass logs the packet it built and, after the consuming Scribe step, the adopted /
  declined ideas list from the Scribe's handoff. These audit lines, not a
  per-run human `go`, are the control on the standing-authorized spend.
- The planned cross-model pass list (step 7) is logged before any POST (no `go` awaited).
- The figure-gate decision (`grounding: not-triggered`, or the 6a grounding record) is logged.
- The proofreader verdict (step 13: `CLEAR` / `HOLD` + concerns) is logged; a `HOLD` also fires an
  alert to Robin and logs the hold.
- The publish (step 14c): the commit + push to `main` is logged.
- The step-15 close-out surfaces the count of paid passes fired this run, read back from the
  `[EXTERNAL-ACTION]` lines.
A human inspects the run by reading `RUN_DIR/log.md`, `RUN_DIR/proofread.md`, the
`RUN_DIR/versions/` + `RUN_DIR/passes/` files, and the published article on devweb.

## Steps

Run these as spawned subagents (see "How to spawn an agent" and "Model routing" in
`agents/orchestrator.md`). Sequential — wait for each handoff before the next. Pass `RUN_DIR`
as an absolute path in every spawn prompt.

**Versioned spine (never overwrite).** The article advances through `RUN_DIR/versions/NN-<stage>.md`
files. Each step READS the current draft (the highest-numbered `versions/` file) and WRITES its
output to the NEXT number with a stage-named file — it never edits an existing version in place.
The Conductor assigns `NN` (creation order) and passes both the input path (latest version) and the
output path (next version) in the spawn prompt. This preserves every stage for audit: at close-out
the `versions/` dir + `manifest.md` IS the audit trail, and any two stages can be diffed. Each
cross-model pass still writes its candidate to `RUN_DIR/passes/NN-<id>.md` (its own dir, for the
resume-skip predicate); step 9 reconciles those candidates into the next `versions/` file.

1. **The Counselor** (Voice, **standard**, mode: frame) — angle + house framing → `angle.md`
   Reuses the Counselor **frame** mode (see `workflows/message-framing.md`) inline — spawned, not
   nested. The Counselor classifies the audience's value system (`spiral-dynamics`), chooses the
   angle and working title in the house voice, and proposes a pillar. Writes the angle, working
   title, and proposed pillar to `RUN_DIR/angle.md` for Robin's approval at the next gate. It also
   proposes the **search-facing pair**: `seoTitle` (≤ 60 chars, in the phrasing the target reader
   types — the editorial title stays on the page and in the social cards) and `seoDescription`
   (40–240 chars); when the publish target names a `target_query`, or the brief does, the seoTitle
   carries it. Demand shapes for devweb are in `devweb/docs/plan-content-taxonomy.md` §2.
   **Voice calibration (anti-homogenization):** from the audience read here, the Conductor selects
   the voice-calibration exemplar from `config/calibration-exemplars/index.md` — match the bucket to
   the Counselor's value-system read, rotate within the bucket across runs — and passes that
   exemplar's PATH to the Scribe at steps 3-4 and the Counselor review at steps 10-11. Do NOT
   hardcode one calibration article for every run; a single fixed exemplar is the main source of
   cross-article uniformity and feeds a self-imitation loop.

2. **Action** — proceed automatically (no approval wait). The Counselor's `angle.md` records the
   chosen angle, working title, and category/section for visibility. If `RUN_DIR/publish-target.json`
   is present and has a `categories` array, the category must be one of those values (e.g. devweb's
   `frameworks | memory | engineering`). If no `categories` array is present, the Counselor proposes
   freely. The title + category carry forward to the format/publish steps. (If the angle is wrong,
   Robin redirects after seeing the result — cheap to redo; not a reason to hold the pipeline.)

3. **The Scribe** (Outline, **standard**) → next version `NN-outline.md`
   Given `angle.md` + the approved working title + pillar. Produces a section-level outline —
   heading structure (h2/h3) in order, the key claim per section, and any figures/examples to
   gather before drafting. Outline only, no prose.

   - 3a. **Action** — ideas memo (cross-model, standing-authorized, no human stop) → `memos/NN-<id>.md`
     For every enabled pass with `kind: memo` and `stage: after-outline` in the effective config
     (validated with step 7's guards first — halt and name the file on failure): build the packet
     `RUN_DIR/memos/input-<id>.md` by concatenating `angle.md`, the latest version (the outline),
     and any grounding notes or source material the run was handed, each under a `## <file>`
     heading; ensure `RUN_DIR/memos/` exists; skip if a numbered memo `memos/[0-9][0-9]-<id>.md`
     already exists (resume); else run the pass. **The skip glob is the two-digit `NN` and then
     the whole id:** the plain `memos/*-<id>.md` also matches the packet `memos/input-<id>.md`
     this step has just written, so the paid call is silently skipped (hit on 2026-12-10), and a
     loose `[0-9]*-<id>.md` lets `01-codex-ideas.md` stand in for a pass whose id is `ideas`.
     In shell: `if compgen -G "$RUN_DIR/memos/[0-9][0-9]-<id>.md" >/dev/null; then` log the skip,
     `else` run:
     ```
     bash scripts/model-pass.sh <model> "$RUN_DIR/memos/input-<id>.md" \
       "<bureau-root>/<instruction>" "$RUN_DIR/memos/NN-<id>.md" --run-dir "$RUN_DIR" --mode memo
     ```
     On non-zero exit log and continue (a memo is an input, not a gate). This is where a second
     model gets real room: it sees the plan before any prose exists and is briefed to disagree,
     find gaps, and propose sharper angles and examples (`config/passes/ideas-grok.md`, or the
     brief the pass names, e.g. `config/passes/ideas-breed-guide.md`).

4. **The Scribe** (Draft, **strong**) — reads the outline + the ideas memo → next version `NN-draft.md`
   Writes the full article body end-to-end in the house voice (loads the lite voice rules from
   `~/.claude/CLAUDE.md`). Escalated to **strong** (Opus) — this is the piece's first real prose.
   Reads every cleared memo `RUN_DIR/memos/[0-9][0-9]-<id>.md` from step 3a (if any; the
   `input-<id>.md` packets are not memos) as a source of ideas: adopt what
   sharpens the piece — an angle, a missing section, an objection to answer, a better example, a
   sharper thesis — and decline the rest. **Grounding rule for memo ideas:** an argument or
   structural idea may be adopted freely; a fact, number, name or example marked
   `[PROPOSED: needs grounding]` (or otherwise absent from the run's inputs and the draft's own
   sources) enters the draft ONLY if the Scribe can point at a source in the run inputs, and is
   otherwise declined. The handoff footer lists adopted and declined ideas with one line of why
   each; the Conductor copies that list into `log.md`.

5. **The Scribe** (Revise, **strong**) — higher-level improvement → next version `NN-revise.md`
   Reads the latest version (the draft); standard revision sub-mode: argument structure, evidence
   quality, section balance, transitions. Structural work, not a line-edit. Writes the improved
   article as a NEW version file — the prior draft version is preserved untouched.

   - 5a. **Action** — skeptic memo (cross-model, standing-authorized, no human stop) → `memos/NN-<id>.md`
     For every enabled pass with `kind: memo` and `stage: after-revise`: the packet is the latest
     version (the revised draft) copied to `RUN_DIR/memos/input-<id>.md`; same resume-skip
     (`memos/[0-9][0-9]-<id>.md`, never `memos/*-<id>.md`), invocation (`--mode memo`) and
     partial-failure policy as 3a. The brief
     (`config/passes/skeptic-grok.md`, or the pass's own brief such as
     `config/passes/skeptic-breed-guide.md`) asks the model to argue against the draft: weakest claim,
     hand-waves, expert pushback, what it should have said. The memo is consumed at step 9.

6. **Gate** — figure check (conditional): the Conductor reads the latest version for real numbers
   or quantitative claims. If present, proceed to step 6a; else log `grounding: not-triggered` to
   `RUN_DIR/log.md` and skip to step 7. "Real numbers" means specific figures, percentages, dates,
   measurements — **not** vague qualitative statements ("most teams", "a lot faster").
   - 6a. **The Scribe** (Revise, **strong**, sub-mode: ground) — figure grounding → next version `NN-grounding.md` + `figure-check.md`
     Reads the latest version. Re-examine every quantitative claim against the source the draft
     itself cites or the run's own inputs. For each number: confirm it against the cited source,
     correct it if the source disagrees, or — if it cannot be grounded against any source the draft
     names or any run input — mark it `[unverified]` so Robin decides. **No live-web fact-check**
     (out of v1; the Scribe does not invent sources). Writes the grounded article as a NEW version
     file and a separate `RUN_DIR/figure-check.md` listing each claim, its source, and its status.

7. **Action** — cross-model stage prep (standing-authorized — NO human stop)
   The cross-model spend is pre-authorized (see Automation policy). Do NOT raise a per-run
   `[EXTERNAL-ACTION CHECKPOINT]`; the run proceeds straight into the passes. The only check here is
   **config validation, which IS a hard error-stop** — never POST against a malformed config.
   **Validate the effective config** (the per-run `RUN_DIR/article-passes.json` if present, else
   `config/article-passes.json`) with these `jq -e` guards (pattern mirrors `account-run.sh` and
   `scripts/model-pass.sh`'s contract); **on any failure, halt and name the file:**
   - `jq -e '.passes | type == "array"' <config>` — `.passes` is an array.
   - `jq -e '[.passes[] | select(.enabled == true) | .model | (startswith("openrouter:") or startswith("codex:"))] | all' <config>`
     — every **enabled** pass's `model` carries a routable provider prefix: `openrouter:` (metered
     API) or `codex:` (the local Codex CLI). Any other enabled pass fails loud — it is never
     silently skipped.
   - For each enabled pass, confirm its `instruction` path resolves to a real file under the bureau
     root: `test -f "<bureau-root>/<instruction>"`. A missing
     instruction file fails **before** the API call, not as an empty-instruction POST.
   - `jq -e '[.passes[] | (.kind // "improve") | IN("improve","memo")] | all' <config>` — every
     pass's `kind` is known.
   - `jq -e '[.passes[] | select((.kind // "improve") == "memo") | .stage | IN("after-outline","after-revise")] | all' <config>`
     — every memo pass names a stage this workflow runs.
   These same guards run before 3a (the first paid call), so a malformed config halts the run
   before any POST, at whichever step meets it first.
   Log the ordered enabled **improve**-pass list (model IDs + planned call count) to `RUN_DIR/log.md`
   for the record, then proceed to step 8. Memo passes were already dispatched at 3a / 5a. (No `go` is awaited — the standing authorization + the per-call
   `[EXTERNAL-ACTION]` audit lines are the control.)

8. **Action** — cross-model stage (post-approval)
   **Precondition (before dispatching any pass):** the Conductor confirms `RUN_DIR/` and
   `RUN_DIR/passes/` exist (create `passes/` if missing). `model-pass.sh` only writes its
   `[EXTERNAL-ACTION]` audit line when `--run-dir` points at an existing dir (silent no-op
   otherwise) — without this, a fired paid call goes unlogged and step 15's count under-reports.
   Iterate the effective passes config **in order**. For each pass with `enabled: true` **and
   `kind` `improve` (or absent)** — memo passes belong to 3a / 5a and never run here — where `<id>`
   is its stable `id` and `NN` is the pass's zero-padded position in the list (`01`, `02`, …):
   - **Resume check (keyed on the pass `id`, not list position)** — if a cleared candidate for
     pass `<id>` already exists in `RUN_DIR/passes/` (match the glob `[0-9][0-9]-<id>.md`, so a
     longer id ending in `-<id>` cannot stand in for it), **skip this
     pass** (resume-idempotent — a completed candidate is never re-charged; the file existing
     means it cleared every integrity check). The skip predicate keys on `<id>`, never on `NN`:
     if a per-run config is reordered or a pass disabled between an interruption and the resume,
     `NN` shifts but `<id>` is stable, so matching on `<id>` prevents a re-charge.
   - **Otherwise run** (input is the latest `versions/` file — the current draft; the instruction
     path resolves relative to the bureau root):
     ```
     bash scripts/model-pass.sh <model> "$RUN_DIR/versions/<latest>.md" \
      "<bureau-root>/<instruction>" \
       "$RUN_DIR/passes/NN-<id>.md" --run-dir "$RUN_DIR"
     ```
     The script makes the POST, runs its integrity checks (HTTP 2xx, no `.error`,
     `finish_reason == "stop"`, output within 50%–300% of input bytes), and writes the candidate
     ONLY on full success. Its exit-code contract: **0** candidate written · **1** bad args /
     missing input · **2** provider error · **3** integrity-check failed · **4** keystore key
     missing.
   - **Partial-failure policy** — if `model-pass.sh` exits non-zero (1/2/3/4), log the failure to
     `RUN_DIR/log.md`, **skip that pass, and continue with the next.** No `versions/` file is
     written in this step (candidates land only in `passes/`; step 9 writes the next version). The
     batch continues with whatever cleared.

9. **The Scribe** (Revise, **strong**, generous integration) — reconcile the cross-model passes + answer the skeptic → next version `NN-reconcile.md`
   Given the latest `versions/` file (the current draft) + the cleared candidate in
   `RUN_DIR/passes/` of every pass the **effective config** enables as `improve` (if any; a
   candidate left by a pass the config no longer enables stays on disk for audit but is not
   handed to the Scribe, so a memo-only run is Claude-only here) + the skeptic memo(s) from step
   5a in `RUN_DIR/memos/` (if any).
   **The skeptic memo first:** for each objection, the Scribe fixes the passage, answers the
   objection in the text where the piece is stronger for it, or declines with one line of why in
   the handoff. A memo-sourced fact, number or example enters the article only when a run input or
   a source the draft already cites supports it; otherwise it is declined and logged, never shipped
   as `[unverified]`. The Conductor copies the adopted / declined list into `log.md`. Then the
   improve candidates: **The point of the cross-model stage is that other models' perspectives
   improve the piece and let it evolve — so integrate GENEROUSLY: adopt the candidates' edits by
   default.** This is NOT a gate that defends the original wording, and it is NOT a "promotion
   authority" with editorial veto. The Scribe reverts a candidate's change to its own prior wording
   ONLY when one of these hard guards genuinely applies (and names which, per change):
   - **(a) Facts** — the change breaks a grounded fact or introduces a number/claim not in the source.
   - **(b) Known no-go framing** — the change reintroduces something the run already corrected (e.g.
     a figure-gate fix); a corrected fact stays corrected.
   - **(c) Voice floor** — AI-slop vocabulary, em dashes, curly quotes (the house voice baseline).
   - **(d) Concrete specifics** — the change drops a real name or load-bearing technical detail
     (e.g. a system name) for a vaguer word.
   Everything else — phrasing, structure, tightening, rhythm — let the other model win where its
   version is as good or better. Do NOT preserve the original just because it is the original or
   because it "carries a nuance you prefer." Write the reconciled article as a NEW version file.
   **Mechanical corruption is NOT this step's job** — truncation, refusals, and garbage are already
   caught upstream by `model-pass.sh`'s integrity checks (only cleared candidates reach this step).
   If no candidates exist (all passes failed or were skipped), the Scribe does a Claude-only final
   revision of the latest version.

10. **The Counselor** (Voice, **standard**, mode: review) — humanizer pass 1: AI-tells + vocabulary scrub → next version `NN-humanize-1.md`
    Reuses the Counselor **review** mode (see `workflows/copy-review.md`) inline — spawned, not
    nested. Reads the latest version. Loads the `humanizer` skill. Objective: strip AI tells,
    inflated vocabulary, chatbot artifacts, banned words. Writes the cleaned article as a NEW
    version file.

11. **The Counselor** (Voice, **standard**, mode: review) — humanizer pass 2: read-aloud rhythm + human texture → next version `NN-humanize-2.md`
    Reuses the Counselor **review** mode inline; reads the latest version. Two objectives, both
    distinct from pass 1's de-slop: (a) sentence rhythm, paragraph flow, read-aloud cadence; and
    (b) **human texture** — apply the `humanizer` skill's **TEXTURE LENS** to put back the
    unevenness a single thoughtful person leaves in (a long sentence beside short ones, a
    sentence-initial conjunction, a brief aside, not always an aphoristic closer), and vary the
    texture device from recent articles so the corpus does not converge on one cadence. **Light
    touch: a few real moves, not a rewrite.** Hard scope: texture touches cadence/phrasing/voice
    ONLY, never a fact, number, date, name, code, quote, or figure-grounded claim, and it never
    reintroduces slop (pass 1's de-slop floor still holds). A different objective on the
    now-de-slopped text, not a redundant re-run. Writes the final prose as a NEW version file.
    (The cold proofreader at step 13 still gates everything that follows.)

12. **The Scribe** (Format, **standard**) — MDX + frontmatter → next version `NN-article.mdx`
    Given the latest version (the final prose) + the approved slug + category. A mechanical transform
    (no content edits): emits the next version as `NN-article.mdx` with correct frontmatter
    (`title`, `dek`, `date` ISO, `slug` matching `^[a-z0-9-]+$`; a `category`/`pillar` field using
    the value from step 2; `seoTitle` and `seoDescription` from `angle.md`; `author` chosen from the
    publish target's `authors_by_pillar[pillar]` list, rotating across recent articles in that
    pillar so one pen name does not take every piece; optional `read` as an integer, `draft`, `run`). For allowed MDX
    components: if `RUN_DIR/publish-target.json` has an `mdx_components` array, only those
    components may appear as JSX — any others will break the target's build. If no `mdx_components`
    is set, avoid custom JSX components entirely and emit plain MDX. The Conductor copies this final
    version to `RUN_DIR/article.mdx` for the publish step.

13. **The Challenger** (Critic, **strong**, fresh context — proofreader / publish-concern) — the safety gate → `proofread.md`, verdict `CLEAR` | `HOLD`
    Reads ONLY the final `article.mdx` (the thing about to ship), cold. This is **not** a style or
    voice review (the humanizer already owns that) — it scans for **ship-blocking concerns** that
    would make publishing this to a public site a mistake:
    - **Sensitive / non-public material** — secrets, credentials, internal-only system details,
      private information about real people or clients, security-exploitable specifics.
    - **Factual / legal / reputational risk** — claims that are wrong or unsupportable, defamation,
      unverified accusations, anything that could embarrass or expose Robin / Novadiem.
    - **Catastrophic failures** — a broken or self-contradictory thesis, an obvious howler, a number
      the figure-gate missed.
    It returns **`CLEAR`** (nothing ship-blocking — proceed to publish) or **`HOLD`** with the
    named concerns. Nitpicks and preferences are NOT `HOLD`s — only a real concern holds. Writes
    `RUN_DIR/proofread.md` (the verdict + any concerns).
    - **`CLEAR`** → continue to step 14 automatically; no human stop.
    - **`HOLD`** → **the run stops here, just before commit, and alerts Robin.** The Conductor fires
      an alert (`scripts/notify-escalation.sh`, or the `notify_robin` MCP tool) with the named
      concerns, logs the hold to `RUN_DIR/log.md`, and waits. Nothing is written into devweb and
      nothing is pushed until Robin resolves it. This is the ONE concern-driven stop in the workflow.

14. **Action** — publish (write → build → commit → push live). Runs automatically only when step 13
    returned `CLEAR`.
    **Read `RUN_DIR/publish-target.json`.** If it does not exist, this step is article-only output:
    log `publish: article-only — no publish-target configured` to `RUN_DIR/log.md` and complete.
    `RUN_DIR/article.mdx` is the deliverable. Skip 14a–c.
    If it exists:
    a. Copy `RUN_DIR/article.mdx` → `<repo>/<content_dir>/<slug>.mdx`
       (values from the publish-target config).
    b. If `build_cmd` is set: run it in `<repo>`. Apply any target-specific build checks
       (`build_check`; for `"all-static"` this means every route must be `○` or `●`, no `ƒ`).
       **If the build fails, HALT** — surface the error and hold (do not commit). A broken build
       is an error-stop, not a preference. If `build_cmd` is null/absent, skip this sub-step.
    c. On a green build (or if no build step), **commit and push to `main`** (standing-authorized
       live publish — see Automation policy):
       ```
       git -C <repo> add <content_dir>/<slug>.mdx
       git -C <repo> commit -m "content: add '<title>' (<category> pillar)"
       git -C <repo> push origin main      # → live at <live_url>
       ```
       The article is now live. (Reversible via `git revert` + push or the target platform's
       rollback if needed.)

15. **The Conductor** (**standard**) — close out + write the audit manifest + run accounting last → `manifest.md`, `log.md`, `state.json`
    Write **`RUN_DIR/manifest.md`** — the audit index: one row per `versions/` stage in order
    (`NN-<stage>` → word count → one-line "what changed from the prior version"), plus the
    `passes/` cross-model candidates. This is the end-state audit: the `versions/` dir holds every
    stage immutably and `manifest.md` is its table of contents.
    Surface the **count of paid external passes** fired this run, read back from the
    `[EXTERNAL-ACTION]` entries in `RUN_DIR/log.md`, split by `mode=memo` (ideas, skeptic) and
    `mode=improve`, plus the adopted / declined idea counts from the two Scribe handoffs. Summarize what ran and what was staged; flag
    anything deferred. As the **final** close-out action — after the manifest, the summary, and the
    final `state.json` / `log.md` updates — run `scripts/account-run.sh <RUN_DIR>` so
    `accounting.json` reflects the terminal state, then set `state.json#accounting` per
    `docs/run-accounting.md`. Note: `account-run.sh` has no
    external-API cost source — it records the note; per-pass dollar capture is a registered v2
    deferral, so v1 surfaces the *count* of paid passes plus the `log.md` bytes-in/out lines.
