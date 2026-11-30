name: Accepted prompts back up to a ref outside refs/heads/; only a gate push reaches the PR branch, merge refuses a PR that lags the worktree, and a CI gate on an unpushed HEAD fails at once
phase: GitHub-native delivery
owner: scripts/pr-delivery.sh (push, merge) + scripts/integration-gate.sh (CI poller)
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
    "pr merge") exit 0 ;;
    "pr ready") exit 0 ;;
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
  BR=$(jq -r '.git.branch' "$RUN/state.json")
  KICKOFF=$(git -C "$WT" rev-parse HEAD)
  remote() { git -C "$REPO" ls-remote "$ORIGIN" "$1" | cut -f1; }
  merges() { grep -Fc 'pr merge 34' "$GH_LOG" || true; }

  # B: a plain push backs the accepted prompt up outside refs/heads/; the PR branch stays put.
  printf 'one\n' > "$WT/one.txt"; git -C "$WT" add one.txt
  git -C "$WT" commit -m "feat: prompt 01" >/dev/null || exit 1
  C1=$(git -C "$WT" rev-parse HEAD)
  PATH="$BIN:$PATH" "$ROOT/scripts/pr-delivery.sh" push --run-dir "$RUN" >"$TMPF/b.out" 2>&1 \
    || { echo "B: backup push failed"; cat "$TMPF/b.out"; exit 1; }
  [ "$(remote "refs/bureau-backup/$BR")" = "$C1" ] || { echo "B: backup ref not at HEAD"; exit 1; }
  [ "$(remote "refs/heads/$BR")" = "$KICKOFF" ] || { echo "B: a backup push moved the PR branch"; exit 1; }
  jq -e --arg c "$C1" --arg r "refs/bureau-backup/$BR" '.git.backup_ref == $r and .git.backup_sha == $c' \
    "$RUN/state.json" >/dev/null || { echo "B: state does not record the backup"; exit 1; }

  # M: merge refuses while the PR head (still the kickoff) lags the worktree HEAD.
  jq '.git.cold_review_status = "accepted" | .git.coderabbit_gate = "skip"' \
    "$RUN/state.json" > "$RUN/state.tmp" && mv "$RUN/state.tmp" "$RUN/state.json"
  printf '%s\n' '{"check_runs":[]}' > "$CHECKS_FILE"
  PR_HEAD="$KICKOFF"; export PR_HEAD
  if BUREAU_MERGE_CI_SETTLE=0 PATH="$BIN:$PATH" "$ROOT/scripts/pr-delivery.sh" merge \
      --run-dir "$RUN" >"$TMPF/m.out" 2>&1; then
    echo "M: merged a PR that lags the worktree"; exit 1
  fi
  grep -Fq 'push --gate' "$TMPF/m.out" || { echo "M: refusal does not say how to publish"; cat "$TMPF/m.out"; exit 1; }
  [ "$(merges)" -eq 0 ] || { echo "M: gh pr merge ran"; exit 1; }

  # G: a gate push moves the PR branch and the backup to HEAD.
  printf 'two\n' > "$WT/two.txt"; git -C "$WT" add two.txt
  git -C "$WT" commit -m "feat: prompt 02" >/dev/null || exit 1
  C2=$(git -C "$WT" rev-parse HEAD)
  PATH="$BIN:$PATH" "$ROOT/scripts/pr-delivery.sh" push --run-dir "$RUN" --gate >"$TMPF/g.out" 2>&1 \
    || { echo "G: gate push failed"; cat "$TMPF/g.out"; exit 1; }
  [ "$(remote "refs/heads/$BR")" = "$C2" ] || { echo "G: PR branch not at HEAD"; exit 1; }
  [ "$(remote "refs/bureau-backup/$BR")" = "$C2" ] || { echo "G: backup ref not at HEAD"; exit 1; }
  jq -e --arg c "$C2" '.git.gate_pushed_sha == $c' "$RUN/state.json" >/dev/null || { echo "G: gate push not recorded"; exit 1; }

  # R: ready refuses while the PR still shows an older head after refresh published HEAD, so
  # ready_for_review runs never start on the wrong commit; once the PR shows HEAD it goes ahead.
  printf '## Problem and intended result\n\nDone.\n\n## Testing performed\n\n- Ran it.\n' > "$RUN/github/evidence.md"
  PR_HEAD="$KICKOFF"; export PR_HEAD
  if BUREAU_READY_HEAD_TRIES=2 BUREAU_READY_HEAD_POLL=0 PATH="$BIN:$PATH" "$ROOT/scripts/pr-delivery.sh" ready \
      --run-dir "$RUN" >"$TMPF/r.out" 2>&1; then
    echo "R: marked ready while the PR head lagged"; exit 1
  fi
  grep -Fq 'not marking it ready' "$TMPF/r.out" || { echo "R: wrong refusal"; cat "$TMPF/r.out"; exit 1; }
  if grep -Fq 'pr ready 34' "$GH_LOG"; then echo "R: gh pr ready ran"; exit 1; fi
  PR_HEAD="$C2"; export PR_HEAD
  PATH="$BIN:$PATH" "$ROOT/scripts/pr-delivery.sh" ready --run-dir "$RUN" >"$TMPF/r2.out" 2>&1 \
    || { echo "R: ready refused a PR at HEAD"; cat "$TMPF/r2.out"; exit 1; }
  grep -Fq 'pr ready 34' "$GH_LOG" || { echo "R: gh pr ready did not run"; exit 1; }

  # D: with the PR at HEAD, merge goes through and deletes the backup ref; the branch stays.
  PR_HEAD="$C2"; export PR_HEAD
  BUREAU_MERGE_CI_SETTLE=0 PATH="$BIN:$PATH" "$ROOT/scripts/pr-delivery.sh" merge \
    --run-dir "$RUN" >"$TMPF/d.out" 2>&1 || { echo "D: merge failed"; cat "$TMPF/d.out"; exit 1; }
  [ "$(merges)" -eq 1 ] || { echo "D: gh pr merge did not run"; exit 1; }
  [ -z "$(remote "refs/bureau-backup/$BR")" ] || { echo "D: backup ref survived the merge"; exit 1; }
  [ "$(remote "refs/heads/$BR")" = "$C2" ] || { echo "D: PR branch disturbed"; exit 1; }

  # N: integration-gate.sh in CI mode on a HEAD origin does not have fails at once (not_pushed)
  # instead of polling head_mismatch to the deadline.
  GATE="$ROOT/scripts/integration-gate.sh"
  W="$TMPF/gw"; O="$TMPF/gorigin.git"; FK="$TMPF/fk"; GB="$TMPF/gbin"
  mkdir -p "$W" "$FK" "$GB"
  git init --bare -q "$O"
  git -C "$W" init -q; git -C "$W" config user.email t@t; git -C "$W" config user.name t
  git -C "$W" commit -q --allow-empty -m base
  git -C "$W" checkout -qb feat
  GBASE=$(git -C "$W" rev-parse HEAD)
  git -C "$W" remote add origin "$O"; git -C "$W" push -q origin feat 2>/dev/null
  echo c1 > "$W/f.txt"; git -C "$W" add -A; git -C "$W" commit -qm c1
  printf '{"scope":{},"git":{"pr_number":7,"github_repo":"o/r"}}\n' > "$TMPF/gstate.json"
  printf '#!/bin/sh\ncase "$1 $2" in\n  "pr view") cat "%s/head"; exit 0 ;;\n  "pr checks") echo "[]"; exit 0 ;;\nesac\nexit 1\n' "$FK" > "$GB/gh"
  chmod +x "$GB/gh"
  echo "$GBASE" > "$FK/head"
  mkdir "$TMPF/n"
  T0=$(date +%s)
  PATH="$GB:$PATH" "$GATE" --checkpoint-type integration --worktree-path "$W" --base-ref "$GBASE" \
    --claimed-gates '[]' --state-json "$TMPF/gstate.json" --out "$TMPF/n" \
    --gate-mode ci --ci-poll 1 --ci-timeout 30 >/dev/null 2>&1
  [ $(( $(date +%s) - T0 )) -lt 20 ] || { echo "N: gate polled instead of failing at once"; exit 1; }
  jq -e '.gate_mode == "ci" and .gates[0].result == "red" and .ci.status == "not_pushed"
    and (.ci.detail | test("push --gate"))' "$TMPF/n/integration-results.json" >/dev/null \
    || { echo "N: not reported as not_pushed"; jq -c '.ci' "$TMPF/n/integration-results.json"; exit 1; }

  # L: origin already has HEAD but the PR still shows the old head (GitHub catching up): keep polling.
  git -C "$W" push -q origin feat 2>/dev/null
  mkdir "$TMPF/l"
  PATH="$GB:$PATH" "$GATE" --checkpoint-type integration --worktree-path "$W" --base-ref "$GBASE" \
    --claimed-gates '[]' --state-json "$TMPF/gstate.json" --out "$TMPF/l" \
    --gate-mode ci --ci-poll 1 --ci-timeout 2 >/dev/null 2>&1
  jq -e '.ci.status == "head_mismatch_timeout"' "$TMPF/l/integration-results.json" >/dev/null \
    || { echo "L: a pushed HEAD the PR has not caught up to should keep polling"; jq -c '.ci' "$TMPF/l/integration-results.json"; exit 1; }
  echo PASS
expected: exit 0; stdout "PASS". B - `pr-delivery.sh push` puts HEAD at refs/bureau-backup/<branch> on origin, leaves refs/heads/<branch> at the kickoff, and records git.backup_ref and git.backup_sha. M - merge with the PR head at the kickoff (behind the worktree HEAD) refuses, names `push --gate`, and never calls gh pr merge. G - `push --gate` puts both refs/heads/<branch> and the backup ref at HEAD and records git.gate_pushed_sha. D - with the PR head at HEAD, merge calls gh pr merge once, deletes the backup ref on origin, and leaves the branch. N - integration-gate.sh --gate-mode ci, with the PR head and origin's branch both behind the worktree HEAD, returns within 20s of a 30s deadline with ci.status "not_pushed", a red gate and a detail naming `push --gate`. L - once origin's branch is at HEAD but the PR head still lags, the gate keeps polling and ends head_mismatch_timeout. R - after refresh, ready with the PR head still at the kickoff refuses with "not marking it ready" and never calls gh pr ready; with the PR head at HEAD it calls gh pr ready. Mutation: drop the head wait in cmd_ready and R fails; push the PR branch in the plain push and B fails; drop the head check in cmd_merge and M fails; drop the PR branch push under --gate and G fails; drop the backup deletion and D fails; drop the not_pushed return or its break and N fails; return not_pushed without comparing origin's tip to HEAD and L fails.
