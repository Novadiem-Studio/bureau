# GitHub delivery

Code-changing Bureau runs use an issue, isolated branch/worktree, early draft pull request,
cold-review evidence, and a GitHub merge. This is the default for public AND private GitHub
repositories (the private default flipped to GitHub on 2026-09-09: Robin wants the full
issue/PR/merge record everywhere his work lands, so features and bug fixes always open a
tracking issue and a draft PR without being told). A project opts a private repo back to local
delivery with `git.private_delivery: local` in `project-context.md`. Non-GitHub repositories
retain an explicit local fallback.

The purpose is a truthful collaboration record. Do not split coherent work into junk pull
requests, create throwaway issues, fabricate reviewers, or attribute agents as co-authors.

## Policy

| `git.delivery_policy` | Public GitHub repo | Private/internal GitHub repo | GitHub unavailable |
|---|---|---|---|
| `auto` (default) | GitHub | `git.private_delivery` (`github` by default since 2026-09-09) | Non-GitHub remote: local; unresolved GitHub remote: fail closed |
| `github` | GitHub or fail closed | GitHub or fail closed | Fail closed |
| `local` | Local | Local | Local |

`scripts/pr-delivery.sh open` resolves the policy and writes `git.delivery_mode`. A local merge
is blocked while an `auto` or `github` policy is unresolved, and remains blocked after it resolves
to GitHub. This prevents an accidental return to the old branch-to-local-merge close-out.

Security reports do not go through public issue creation. Follow the target project's private
security-reporting policy; record the private reference in `log.md`, then use GitHub delivery only
if the eventual PR can safely be public.

## Opening sequence

1. Write an issue body in `RUN_DIR/github/issue.md`:
   - bug: reproduction criteria, expected/actual behavior, and affected version;
   - feature: acceptance criteria and explicit out-of-scope boundaries.
2. Obtain external-action authorization unless already covered. Standing authorization
   (Robin, 2026-09-09): on Robin's own repositories (`rheos/*`, `Novadiem-Studio/*`),
   issue and pull-request creation under this protocol is pre-authorized — do not ask
   per run. Repos owned by clients or third parties still require authorization.
3. Create the worktree with `--delivery auto` (the default).
4. Open or link the issue and open the draft PR before implementation:

```sh
<FRAMEWORK>/scripts/pr-delivery.sh open \
  --run-dir "$RUN_DIR" \
  --issue-title "<issue title>" \
  --issue-body-file "$RUN_DIR/github/issue.md" \
  --title "<pull request title>" \
  --summary "<problem and intended result>"
```

Use `--issue <number-or-url>` to link existing work. For a genuine contribution from a fork,
add `--github-repo <upstream-owner/repo>`; the helper pushes the Bureau branch to `origin` and
opens the PR against that upstream repository with a qualified head ref.

GitHub cannot open a PR from a branch with no commits. When needed, `open` creates one empty
`chore: start Bureau run … [skip ci]` commit. `[skip ci]` keeps the target repo's suite from running
on a commit with no changes, which a private repo pays for by the minute (issue #165). The default regular merge preserves that truthful start marker
and every subsequent branch commit in the target branch's history. Use an explicit squash override
only when the target repository prefers a collapsed history.

`open` creates `RUN_DIR/github/evidence.md` and `pr-body.md`, records the Bureau run id, pushes
the branch, and stores issue/PR identifiers in `state.json`. The issue link is **not**
unconditionally `Fixes #…`: a planning-only run (spec/plan/prompts, no code) must not silently
auto-close its tracking issue when the PR merges, so the helper only closes the issue when the
branch actually implements something.

### Closing the issue vs. only referencing it

By default `open`/`refresh` infer the link from the branch itself: if it carries a real diff
against its base, the body reads `Fixes #N`; if the branch is empty or holds only the empty
`chore: start Bureau run …` commit(s) — i.e. nothing was implemented — the body reads
`Planning artifacts for issue #N` instead, which does not close the issue on merge. This is
re-evaluated on every `refresh`, so a planning run that later gains real commits fixes itself
on its next refresh without anyone having to remember a flag.

Override the inference explicitly when needed — e.g. one run of a multi-run build against a
shared tracking issue, where this run has real commits but should not be the one that closes
the issue:

```sh
<FRAMEWORK>/scripts/pr-delivery.sh open --run-dir "$RUN_DIR" ... --link-only
<FRAMEWORK>/scripts/pr-delivery.sh open --run-dir "$RUN_DIR" ... --closes-issue
```

Either flag persists to `state.json#git.pr_link_mode` and is honored by every later
`refresh`/`ready`/`merge` on that run — passed once at `open`, it does not need repeating.

**Verify the actual effect via the API, never by reading the rendered body.** GitHub's
closing-keyword parser matches a keyword (`close(s|d)`, `fix(es|ed)`, `resolve(s|d)`)
immediately followed by `#N` anywhere in the body — including inside a sentence explaining
why the PR must *not* close the issue. "...this run must not close #93..." still reads as a
closing reference to GitHub; a human proofread of the text will not catch this.
`gh pr view --json closingIssuesReferences` has also been observed returning a stale count
immediately after a body edit. The only reliable check is the live GraphQL count:

```sh
gh api graphql -f query='{repository(owner:"OWNER",name:"REPO"){pullRequest(number:N){closingIssuesReferences(first:5){totalCount}}}}'
```

Expect `0` for a link-only PR. `pr-delivery.sh open`/`refresh` run this same check
automatically right after writing the body and `die` if a link-only PR still shows a nonzero
count — and also `die`, rather than silently passing, if the GraphQL call itself fails (rate
limit, auth, network). An unanswered safeguard is not a satisfied one: this check exists
specifically to catch a silent auto-close, so failing open on an API error would defeat the
reason it exists (the same fail-closed discipline as the CodeRabbit gate below).
`pr-delivery.sh status` prints the live count alongside the resolved link mode for manual
inspection.

## Pushing during a run

Between integration gates, push each accepted prompt with:

```sh
<FRAMEWORK>/scripts/pr-delivery.sh push --run-dir "$RUN_DIR"
```

It pushes HEAD to `refs/bureau-backup/<branch>` on origin, a ref outside `refs/heads/`, and
records `git.backup_ref` and `git.backup_sha`. GitHub keeps the objects but starts no workflow,
preview build or PR update for that ref, so the work is off the machine after every prompt
without a CI run on a private repo's billed minutes (issue #167). Right before an integration
gate, add `--gate`: HEAD then also goes to the PR branch (fast-forward only), which starts the
target's CI on the commit the gate reads, and `git.gate_pushed_sha` records it. `refresh` and
`ready` also publish to the PR branch; they run at close-out.

`ready` waits up to a minute for the PR to show the HEAD that `refresh` just pushed and refuses
if it never does, so `ready_for_review` runs start on the right commit. `merge` refuses when the
PR head is not the worktree HEAD, so a PR missing accepted commits never merges. After a successful merge it deletes the backup ref. An abandoned run keeps its
backup: delete it by hand with `git push origin :refs/bureau-backup/<branch>` once nothing is
needed from it.

## Evidence and cold review

Before review, replace every placeholder in `RUN_DIR/github/evidence.md`. It must contain:

- problem and intended result;
- important architectural decisions;
- tests and checks actually run;
- screenshots or an explicit not-applicable statement;
- risks and rollback instructions;
- the Challenger verdict;
- each objection and how it was resolved.

Publish current commits and evidence with:

```sh
<FRAMEWORK>/scripts/pr-delivery.sh refresh --run-dir "$RUN_DIR"
```

Write the Challenger summary to a file and translate it into GitHub activity:

```sh
<FRAMEWORK>/scripts/pr-delivery.sh review \
  --run-dir "$RUN_DIR" \
  --review-summary "$RUN_DIR/github/cold-review.md" \
  --verdict accepted
```

Use `--verdict changes-requested` when blockers remain. When line-specific findings help, add
`--inline-comments <json-file>` where the file is an array of `{path,line,body,side?}` objects.
The helper posts comments against the current branch commit.

If the authenticated GitHub user authored the PR, the helper posts the cold verdict as a normal
PR comment; it never pretends that self-review is an approval. If a genuinely separate
collaborator runs it, it submits an approval or requested-changes review. Repository branch
protection remains authoritative for required human approvals.

## Ready and merge

After the cold verdict is accepted, all objections are resolved, the evidence is complete, and
the worktree is clean:

```sh
<FRAMEWORK>/scripts/pr-delivery.sh ready --run-dir "$RUN_DIR"
<FRAMEWORK>/scripts/pr-delivery.sh merge --run-dir "$RUN_DIR"
<FRAMEWORK>/scripts/run-worktree.sh remove --run-dir "$RUN_DIR"
```

`ready` rejects evidence that still holds the template's `Pending —` lines, or `TBD` or `TODO` as a
word. It does not check angle brackets (issue #158). `merge` rejects drafts and outstanding requested changes,
then waits for CI on the PR's head commit (issue #165) and delegates the merge to GitHub without
bypassing branch protection.

The CI wait exists because `ready` and `merge` run back to back, and a target repo may keep checks
that only matter at merge time off draft pushes (`if: github.event.pull_request.draft == false`,
with `ready_for_review` in the trigger types), so they start only when the PR leaves draft. `merge`
waits a settle period after `ready` (30s) so those runs register, then until no check run on the
head is queued or running (45 min deadline). The latest run of each check name decides; skipped and
neutral pass, anything else refuses the merge, as does the deadline. A repo with no check runs
merges once the settle period is over. Check runs are read across every page. The merge passes `--match-head-commit` with the head whose checks passed, so a push after the CI read makes GitHub refuse it. A squash merge gets an explicit body without the kickoff subject, so its `[skip ci]` never reaches the commit on the base branch. Tune with `BUREAU_MERGE_CI_SETTLE`, `BUREAU_MERGE_CI_TIMEOUT`
and `BUREAU_MERGE_CI_POLL` (seconds). `merge`, `squash`, and
`rebase` methods are supported; regular `merge` is the default so the accepted branch commits stay
visible on the target branch, and target-repository policy wins. Package checks, dev verification,
run logs, state updates, and accounting still happen at workflow close-out.

## Merge gate

`git.merge_gate` decides **who triggers** `pr-delivery.sh merge` once the mergeable preconditions
hold — tests green, cold review posted with an `accepted` verdict, objections resolved, evidence
complete, worktree clean:

| `git.merge_gate` | Behavior |
|---|---|
| `self` (default for GitHub delivery) | The Conductor runs `pr-delivery.sh merge` itself as soon as those preconditions hold — no per-run human checkpoint. Hands-off. |
| `human` (opt-out) | The Conductor raises the `[DEV-VERIFIED CHECKPOINT]` and waits for the human "go" before `pr-delivery.sh merge`. |

`self` removes the human **click**, never the **gates**: an unmerged PR still needs green tests
and an `accepted` cold review, and the production-deploy and external-action boundaries are
unchanged (merging the PR to the default/integration branch is *delivery*, not a production
deploy). It never fabricates an approval — a self-authored PR's verdict is posted as a comment,
and repository **branch protection stays authoritative**: a repo that requires a human review
holds at that gate regardless of `merge_gate`. Set `git.merge_gate: human` in `project-context.md`
for any repo whose merge you want to hand-approve. A shared/multi-maintainer install may prefer
`human` as its default.

### CodeRabbit

CodeRabbit sits in the flow twice. **Per chunk, before the Challenger** (issue #65):
`scripts/coderabbit-pass.sh` runs the CLI on the coder's committed diff, the coder dispositions
every finding, and the Challenger reads the table as evidence. That pass is a pre-filter and
degrades to "unavailable" without blocking. It also uses the CLI, which reviews local changes
bound to the key's org regardless of repo owner, so it works on `Novadiem-Studio/bureau` under
the `rheos` key where PR review does not (`memory: coderabbit-org-scoping`). Note that run PRs
are opened as drafts and CodeRabbit does not review drafts, so for a run the chunk pass is
usually the only CodeRabbit read before merge.

**At merge**, CodeRabbit is a **hard precondition of `pr-delivery.sh merge`**, enforced by
`scripts/coderabbit-gate.sh` and not by the `reviewDecision` check above.

**Why it needs its own gate.** CodeRabbit posts as an *issue comment* from
`coderabbitai[bot]`, usually not as a formal review. On a reviewed PR, `gh pr view --json reviews`
returns `[]` and `reviewDecision` is `""` — so the `reviewDecision != CHANGES_REQUESTED`
precondition is structurally blind to it and cannot fail on a CodeRabbit finding, ever.

**The trap the gate exists for: the bot comments even when it has not reviewed.** Two states
produce a `coderabbitai[bot]` comment with no review behind it, so "did the bot comment?" is
not a usable test:

| State | Marker in the comment | Why it happens |
|---|---|---|
| Draft skipped | `skip review by coderabbit.ai` | CodeRabbit does not auto-review drafts, and `pr-delivery.sh open` opens **every** PR with `--draft` |
| Rate limited | `rate limited by coderabbit.ai` | Plan limit or exhausted credits |

Only the reviewed **commit range** is evidence. A real review reports
`Reviewing files that changed ... between <base> and <head>`; the gate compares that head
against the PR's current head, so a review of an earlier commit fails as stale rather than
passing. When the summary carries no range at all (auto-review paused, or after
`@coderabbitai resume`), the gate reads `pulls/{n}/reviews` instead and accepts a review by
`coderabbitai[bot]` whose `commit_id` is the current head (issue #146). A review of another
commit, or by any other login, does not count.

**What the gate requires to pass:** a review whose reported head equals the PR's current head,
and every open finding **named by id** in a disposition recorded in `log.md` for that exact head:

```
CODERABBIT-EVENT: {"head":"<sha>","disposition":"addressed|overruled","ids":["<id>", ...],"note":"<why>"}
```

Findings are dispositioned one by one, by id (issue #146). The open set is:

- every top-level inline review comment by `coderabbitai[bot]` (`pulls/{n}/comments`, any
  commit; a reply in a thread is not a finding), by its numeric comment id;
- every entry in the "Outside diff range comments (N)" section of a bot review on the head.
  These have no comment id, so the gate derives `b<review id>-<first 12 hex of the sha256 of
  "<file:lines>|<title>">` (the text as the gate's @tsv step escapes it, so copy ids from the gate's own output, not by hand). If it cannot parse exactly N entries, it fails closed.
  When one review lists the same file:lines and title more than once, the first keeps that id
  and each later repeat hashes the same text plus a tab and its ordinal (2, 3, ...), so every
  repeat is its own open finding with a stable id (issue #149).

The gate prints the open ids and a ready-to-fill event line. Ids compare as strings, so
`4662945345` and `"4662945345"` match; one event or several may name them, with `addressed` or
`overruled`. An id outside the id grammar (digits, or `b<digits>-<hex>`), such as one holding
a newline, names nothing. A count clears nothing: an event that names no ids (the old
`"findings":<n>` shape) dispositions no finding, however large the number, so a matching
total can never cover a finding nobody named. A summary that claims more actionable comments
than the gate found ids for also fails closed, as does a failed or unreadable lookup. The gate
reads that claim, `Actionable comments posted: N` (bold or not, `posted:** N` included), from
the bot's formal reviews on the head, where CodeRabbit posts it, taking the largest N, and from
the last `posted: N` line in the issue comments, taking the larger of the two (issue #149). An N
of more than 18 digits cannot be compared and fails closed. N is only a lower bound: CodeRabbit's own count can
be smaller than its inline plus outside-diff entries, so it can fail the gate but never clears
a finding.

A disposition keyed to a different head does not clear findings on this one — same discipline as
the `BLOCKER-EVENT` ledger. Overruling is allowed and recorded; ignoring is not.

**Target-repo config is required.** Because Bureau always opens drafts, a repo with no
`.coderabbit.yaml` gets its review silently skipped. `pr-delivery.sh open` WARNS when the target
repo has none; copy `templates/coderabbit.yaml` (which sets `reviews.auto_review.drafts: true`)
to the repo root and commit it. The script deliberately does not write the file itself: seeding
it would dirty the worktree that `merge` requires clean, and add a path outside the run's
declared scope.

**On `bureau` itself, use the CLI, not the PR path (Robin, 2026-09-13).** CodeRabbit
organizations are scoped per GitHub owner, each with its own plan, credits and API keys.
`Novadiem-Studio` is a separate CodeRabbit org from `rheos`, and its repos do not auto-review
under the `rheos` plan — a second subscription for one repo one person works on is not worth it.
Until that is resolved, review `bureau` changes locally instead:

```bash
coderabbit review --committed --base-commit <base> --agent
```

The CLI reviews **local git changes with no PR required** and, unlike `coderabbit pullrequest`,
it works regardless of which owner the repo sits under — it is bound to the key's org, not the
repo's. Verified 2026-09-13: a review of `bureau` ran clean against a `rheos`-bound key. So a
self-run on `bureau` should either set the opt-out below or gate on a local CLI review; the
GitHub-comment path will never produce a verdict there.

**Opting out.** Set `state.json#git.coderabbit_gate` to `"skip"` for a repo where CodeRabbit is
not installed, and log the reason. The gate fails closed by design: an absent bot blocks the
merge rather than passing it, because silence and approval are indistinguishable otherwise.

Observed failure this guards against: `rheos/rheo-stream` PR #25 reached `main` on 2026-09-12
with **zero** CodeRabbit review comments — the bot had posted "Draft PR not reviewed" eight
seconds after the PR opened, and the run merged nine hours later without reading it.

## Genuine co-authorship

When another human materially contributes code, design, tests, or the solution itself, record
their verified GitHub commit identity and add exactly this trailer to the relevant commit:

```text
Co-authored-by: Full Name <verified-email@example.com>
```

Confirm the identity with the person or from their own commits. Never add a trailer for an agent,
review-only feedback, nominal participation, or a person who did not co-author the change. The
trailer must be in a commit that lands through the merged PR. After the commit exists, make the
provenance check inspectable:

```sh
<FRAMEWORK>/scripts/pr-delivery.sh coauthor \
  --run-dir "$RUN_DIR" \
  --name "Full Name" \
  --email "verified-email@example.com" \
  --commit <sha> \
  --confirmed-human
```

The helper refuses base-branch commits and commits missing the exact trailer, then records the
verified human identity and commit in `state.json#git.coauthors`.

## State and observability

Inspect delivery with `scripts/pr-delivery.sh status --run-dir "$RUN_DIR"`. The `git` block stores
the resolved repository visibility, fallback reason, issue/PR links, draft status, cold-review
status, and terminal merge time. The human-readable sequence and every external-action approval
remain in `RUN_DIR/log.md`.
