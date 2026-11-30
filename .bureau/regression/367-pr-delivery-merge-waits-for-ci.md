name: The kickoff commit skips CI, and merge waits for CI on the PR head and refuses red or unfinished checks
phase: GitHub-native delivery
owner: scripts/pr-delivery.sh
command: |
  ROOT="${ROOT:-$(git rev-parse --show-toplevel)}"
  TMPF=$(mktemp -d)
  trap 'rm -rf "$TMPF"' EXIT INT TERM

  ORIGIN="$TMPF/origin.git"
  REPO="$TMPF/repo"
  RUN="$TMPF/run"
  WT="$TMPF/worktree"
  BIN="$TMPF/bin"
  GH_LOG="$TMPF/gh.log"
  CHECKS_FILE="$TMPF/checks.json"
  export GH_LOG CHECKS_FILE
  mkdir -p "$RUN" "$BIN"

  git init --bare "$ORIGIN" >/dev/null 2>&1 || exit 1
  git init "$REPO" >/dev/null 2>&1 || exit 1
  git -C "$REPO" config user.name "Robin"
  git -C "$REPO" config user.email "robin@example.com"
  printf 'seed\n' > "$REPO/README.md"
  git -C "$REPO" add README.md
  git -C "$REPO" commit -m seed >/dev/null || exit 1
  git -C "$REPO" branch -M main
  git -C "$REPO" remote add origin "$ORIGIN"
  git -C "$REPO" push -u origin main >/dev/null 2>&1 || exit 1
  cp "$ROOT/templates/state.json" "$RUN/state.json"

  "$ROOT/scripts/run-worktree.sh" create \
    --run-dir "$RUN" --repo "$REPO" --base main \
    --worktree-dir "$WT" --delivery github >/dev/null || exit 1
  git -C "$WT" config user.name "Robin"
  git -C "$WT" config user.email "robin@example.com"

  cat > "$BIN/gh" <<'FAKEGH'
  #!/bin/sh
  printf '%s\n' "$*" >> "$GH_LOG"
  case "$1 $2" in
    "repo view")
      case "$*" in
        *"--jq .nameWithOwner"*) printf '%s\n' 'acme/demo' ;;
        *) printf '%s\n' '{"nameWithOwner":"acme/demo","url":"https://github.com/acme/demo","visibility":"PRIVATE"}' ;;
      esac ;;
    "issue create") printf '%s\n' 'https://github.com/acme/demo/issues/12' ;;
    "issue view") printf '%s\n' '{"number":12,"url":"https://github.com/acme/demo/issues/12","title":"Real issue"}' ;;
    "pr create") printf '%s\n' 'https://github.com/acme/demo/pull/34' ;;
    "pr edit") exit 0 ;;
    "pr ready") exit 0 ;;
    "pr merge") exit 0 ;;
    "api graphql") printf '%s\n' '0' ;;
    "pr view")
      case "$*" in
        *"--jq .author.login"*) printf '%s\n' 'robin' ;;
        *"number,url,isDraft"*) printf '%s\n' '{"number":34,"url":"https://github.com/acme/demo/pull/34","isDraft":true}' ;;
        *) printf '{"number":34,"url":"https://github.com/acme/demo/pull/34","state":"OPEN","isDraft":false,"reviewDecision":"","mergeStateStatus":"CLEAN","headRefOid":"%s"}\n' "${PR_HEAD:-}" ;;
      esac ;;
    "api user") printf '%s\n' 'robin' ;;
    api*)
      case "$*" in
        *check-runs*) cat "$CHECKS_FILE" ;;
        *) printf '%s\n' '{}' ;;
      esac ;;
    *) printf 'unexpected fake gh call: %s\n' "$*" >&2; exit 9 ;;
  esac
  FAKEGH
  chmod +x "$BIN/gh"

  mkdir -p "$RUN/github"
  printf '%s\n' 'Reproduce: run the failing command. Acceptance: command passes.' > "$RUN/github/issue.md"
  PATH="$BIN:$PATH" "$ROOT/scripts/pr-delivery.sh" open \
    --run-dir "$RUN" --issue-title "Real issue" \
    --issue-body-file "$RUN/github/issue.md" --title "Fix the real issue" \
    --summary "Make the failing command pass." >/dev/null || exit 1

  # K: the empty kickoff commit carries [skip ci], and an empty branch still renders link-only.
  git -C "$WT" log -1 --format=%s | grep -Eq '^chore: start Bureau run .+ \[skip ci\]$' \
    || { echo "K: kickoff commit lacks [skip ci]"; exit 1; }
  grep -Fq 'Planning artifacts for issue #12' "$RUN/github/pr-body.md" \
    || { echo "K: empty branch no longer renders link-only"; exit 1; }

  printf 'change\n' > "$WT/change.txt"
  git -C "$WT" add change.txt
  git -C "$WT" commit -m "fix: make command pass" >/dev/null || exit 1
  # The fake PR head is the worktree HEAD: merge refuses a PR that lags it (#167, fixture 368).
  PR_HEAD=$(git -C "$WT" rev-parse HEAD); export PR_HEAD
  cat > "$RUN/github/evidence.md" <<'EVIDENCE'
  ## Problem and intended result

  The failing command now passes.

  ## Testing performed

  - Regression command passed.
  EVIDENCE
  jq '.git.cold_review_status = "accepted" | .git.coderabbit_gate = "skip"' \
    "$RUN/state.json" > "$RUN/state.tmp" && mv "$RUN/state.tmp" "$RUN/state.json"
  PATH="$BIN:$PATH" "$ROOT/scripts/pr-delivery.sh" ready --run-dir "$RUN" >/dev/null || exit 1

  # R: ready records when it ran, which starts merge's settle period.
  jq -e '.git.ready_at | type == "number" and . > 0' "$RUN/state.json" >/dev/null \
    || { echo "R: ready did not record ready_at"; exit 1; }

  merges() { grep -Fc 'pr merge 34' "$GH_LOG" || true; }

  # A: the draft run skipped deploy-safety (id 2); the ready_for_review run failed it (id 7).
  # The later failure must not hide behind the earlier skip.
  cat > "$CHECKS_FILE" <<'JSON'
  {"check_runs":[
    {"id":3,"name":"check","status":"completed","conclusion":"success"},
    {"id":2,"name":"deploy-safety","status":"completed","conclusion":"skipped"},
    {"id":7,"name":"deploy-safety","status":"completed","conclusion":"failure"}]}
  JSON
  if BUREAU_MERGE_CI_SETTLE=0 PATH="$BIN:$PATH" "$ROOT/scripts/pr-delivery.sh" merge \
      --run-dir "$RUN" >"$TMPF/a.out" 2>&1; then
    echo "A: merged over a failed deploy-safety"; exit 1
  fi
  grep -Fq 'deploy-safety (failure)' "$TMPF/a.out" || { echo "A: refusal does not name the check"; cat "$TMPF/a.out"; exit 1; }
  grep -Fq "commits/$PR_HEAD/check-runs" "$GH_LOG" || { echo "A: did not read the PR head's check runs"; exit 1; }
  [ "$(merges)" -eq 0 ] || { echo "A: gh pr merge ran"; exit 1; }

  # B: a check still running past the deadline refuses the merge.
  cat > "$CHECKS_FILE" <<'JSON'
  {"check_runs":[
    {"id":3,"name":"check","status":"completed","conclusion":"success"},
    {"id":8,"name":"memory","status":"in_progress","conclusion":null}]}
  JSON
  if BUREAU_MERGE_CI_SETTLE=0 BUREAU_MERGE_CI_TIMEOUT=0 BUREAU_MERGE_CI_POLL=0 \
      PATH="$BIN:$PATH" "$ROOT/scripts/pr-delivery.sh" merge --run-dir "$RUN" >"$TMPF/b.out" 2>&1; then
    echo "B: merged while memory was still running"; exit 1
  fi
  grep -Fq 'still running' "$TMPF/b.out" || { echo "B: wrong refusal"; cat "$TMPF/b.out"; exit 1; }
  grep -Fq 'memory' "$TMPF/b.out" || { echo "B: refusal does not name the check"; exit 1; }
  [ "$(merges)" -eq 0 ] || { echo "B: gh pr merge ran"; exit 1; }

  # E: check runs read across every page (--paginate --slurp gives an array of pages);
  # a failure on page two still refuses the merge.
  cat > "$CHECKS_FILE" <<'JSON'
  [{"check_runs":[{"id":3,"name":"check","status":"completed","conclusion":"success"}]},
   {"check_runs":[{"id":11,"name":"lint","status":"completed","conclusion":"failure"}]}]
  JSON
  if BUREAU_MERGE_CI_SETTLE=0 PATH="$BIN:$PATH" "$ROOT/scripts/pr-delivery.sh" merge \
      --run-dir "$RUN" >"$TMPF/e.out" 2>&1; then
    echo "E: merged over a failure on page two"; exit 1
  fi
  grep -Fq 'lint (failure)' "$TMPF/e.out" || { echo "E: refusal does not name the check"; cat "$TMPF/e.out"; exit 1; }
  grep -Fq -- '--paginate --slurp' "$GH_LOG" || { echo "E: check runs not read across pages"; exit 1; }
  [ "$(merges)" -eq 0 ] || { echo "E: gh pr merge ran"; exit 1; }

  # C: a repo with no check runs merges once the settle period is over.
  printf '%s\n' '{"check_runs":[]}' > "$CHECKS_FILE"
  BUREAU_MERGE_CI_SETTLE=0 PATH="$BIN:$PATH" "$ROOT/scripts/pr-delivery.sh" merge \
    --run-dir "$RUN" >"$TMPF/c.out" 2>&1 || { echo "C: no checks should merge"; cat "$TMPF/c.out"; exit 1; }
  [ "$(merges)" -eq 1 ] || { echo "C: gh pr merge did not run"; exit 1; }

  # D: green, with a retried check whose later run passed, and the settle period honored:
  # ready_at is now and the settle is 2s, so merge must not return sooner.
  cat > "$CHECKS_FILE" <<'JSON'
  {"check_runs":[
    {"id":3,"name":"check","status":"completed","conclusion":"success"},
    {"id":2,"name":"deploy-safety","status":"completed","conclusion":"skipped"},
    {"id":8,"name":"deploy-safety","status":"completed","conclusion":"success"},
    {"id":4,"name":"memory","status":"completed","conclusion":"failure"},
    {"id":9,"name":"memory","status":"completed","conclusion":"success"},
    {"id":5,"name":"api-image","status":"completed","conclusion":"neutral"}]}
  JSON
  T0=$(date +%s)
  jq --argjson at "$T0" '.git.ready_at = $at' "$RUN/state.json" > "$RUN/state.tmp" \
    && mv "$RUN/state.tmp" "$RUN/state.json"
  BUREAU_MERGE_CI_SETTLE=2 PATH="$BIN:$PATH" "$ROOT/scripts/pr-delivery.sh" merge \
    --run-dir "$RUN" >"$TMPF/d.out" 2>&1 || { echo "D: green checks should merge"; cat "$TMPF/d.out"; exit 1; }
  [ $(( $(date +%s) - T0 )) -ge 2 ] || { echo "D: merge did not wait out the settle period"; exit 1; }
  grep -Fq "CI passed on PR head $PR_HEAD" "$TMPF/d.out" || { echo "D: no pass line"; exit 1; }
  [ "$(merges)" -eq 2 ] || { echo "D: gh pr merge did not run"; exit 1; }
  grep -Fq -- "pr merge 34 --repo acme/demo --merge --match-head-commit $PR_HEAD" "$GH_LOG" \
    || { echo "D: merge not bound to the head whose checks passed"; exit 1; }

  # S: a squash merge gets an explicit body without the kickoff subject, so its [skip ci]
  # cannot reach the commit on the base branch.
  L=$(wc -l < "$GH_LOG")
  BUREAU_MERGE_CI_SETTLE=0 PATH="$BIN:$PATH" "$ROOT/scripts/pr-delivery.sh" merge \
    --run-dir "$RUN" --merge-method squash >"$TMPF/s.out" 2>&1 || { echo "S: squash should merge"; cat "$TMPF/s.out"; exit 1; }
  tail -n +"$((L + 1))" "$GH_LOG" > "$TMPF/s.log"
  grep -Fq -- "--squash --match-head-commit $PR_HEAD --body" "$TMPF/s.log" || { echo "S: squash has no explicit body"; cat "$TMPF/s.log"; exit 1; }
  grep -Fq '* fix: make command pass' "$TMPF/s.log" || { echo "S: squash body lost the real commit"; exit 1; }
  if grep -Fq 'start Bureau run' "$TMPF/s.log"; then echo "S: squash body carries the kickoff"; exit 1; fi
  echo PASS
expected: exit 0; stdout "PASS". K - open's empty kickoff commit subject ends in "[skip ci]" and an empty branch still renders "Planning artifacts for issue #12". R - ready writes a numeric git.ready_at. A - the latest deploy-safety run (id 7) failed while an earlier draft run (id 2) was skipped; merge refuses naming "deploy-safety (failure)", reads commits/<head>/check-runs (the PR's headRefOid, which the fake sets to the worktree HEAD), and never calls gh pr merge. B - a check in progress with a zero timeout refuses with "still running" naming memory. C - no check runs merges. D - a retried memory (failure id 4, success id 9), a superseded skip and a neutral check merge, and with ready_at now and a 2s settle the merge takes at least 2s. E - a failure on the second page of check runs (an array of pages, read with --paginate --slurp) refuses naming "lint (failure)". D also checks the merge passes --match-head-commit <head>. S - a squash merge passes an explicit --body listing "* fix: make command pass" and not the kickoff subject. Mutation: drop --paginate --slurp or read only .check_runs of an object and E fails; drop --match-head-commit and D fails; drop the squash body or its kickoff filter and S fails; drop the wait_for_head_ci call in cmd_merge and A and B fail; take the first run per name instead of max_by(.id) and A or D fails; treat a pending check as passed and B fails; drop the settle sleep and D fails; drop "[skip ci]" from the kickoff message and K fails.
