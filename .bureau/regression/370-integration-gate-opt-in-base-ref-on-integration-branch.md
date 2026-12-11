name: F370 · integration-gate.sh trusts the CI opt-in only when --base-ref is already on the integration branch, so a run cannot opt its own final or post-merge gate into CI (issue #172)
command: |
  set -e
  ROOT="${ROOT:-$(git rev-parse --show-toplevel)}"
  GATE="$ROOT/scripts/integration-gate.sh"
  TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
  W="$TMP/wt"; BIN="$TMP/bin"
  mkdir -p "$W" "$BIN"
  git -C "$W" init -q -b main; git -C "$W" config user.email t@t; git -C "$W" config user.name t
  ON='```json integration_gate
  {"ci_covers_full_suite": true, "local_only_gates": []}
  ```'
  printf '# Project Context\n' > "$W/project-context.md"
  git -C "$W" add -A; git -C "$W" commit -qm base0
  BASE0=$(git -C "$W" rev-parse HEAD)
  # The run branch writes its own opt-in, then commits more work on top.
  git -C "$W" checkout -q -b feat
  printf '# Project Context\n\n%s\n' "$ON" > "$W/project-context.md"
  git -C "$W" commit -qam "run opts itself in"
  RUNEDIT=$(git -C "$W" rev-parse HEAD)
  echo c1 > "$W/f.txt"; git -C "$W" add -A; git -C "$W" commit -qm c1
  # Fake gh: the PR head is the worktree HEAD; its base is $TMP/prbase (default main), and the
  # base tip is that branch as GitHub would see it: origin/<b>, else the local <b> (no remote here).
  printf '#!/bin/sh\ncase "$1 $2" in\n  "pr view") case "$*" in *baseRef*) b=$(cat "%s/prbase" 2>/dev/null || echo main); t=$(cat "%s/prtip" 2>/dev/null || git -C "%s" rev-parse --verify -q refs/remotes/origin/$b || git -C "%s" rev-parse --verify -q refs/heads/$b || echo 0000000000000000000000000000000000000000); echo "$b $t" ;; *) git -C "%s" rev-parse HEAD ;; esac; exit 0 ;;\n  "pr checks") echo "[{\\"name\\":\\"tests\\",\\"bucket\\":\\"pass\\",\\"state\\":\\"X\\",\\"workflow\\":\\"ci\\",\\"link\\":\\"\\"}]"; exit 0 ;;\nesac\nexit 1\n' "$TMP" "$TMP" "$W" "$W" "$W" > "$BIN/gh"
  chmod +x "$BIN/gh"
  st() { printf '{"scope":{},"git":{"pr_number":%s,"github_repo":"o/r"%s}}\n' "$2" "$3" > "$TMP/$1"; }
  st st-none.json 7 ""
  st st-helper.json 7 ',"base_branch":"helper"'
  st st-nopr.json null ""
  gate() {  # <case> <base-ref> <state> <extra args...>
    c="$1"; b="$2"; s="$3"; shift 3
    mkdir "$TMP/$c"
    PATH="$BIN:$PATH" "$GATE" --checkpoint-type integration --worktree-path "$W" --base-ref "$b" \
      --claimed-gates '[]' --state-json "$TMP/$s" --out "$TMP/$c" \
      --gate-mode ci --ci-poll 1 --ci-timeout 3 "$@" 2>/dev/null
  }
  mode() {  # <case> <gate_mode> <reason regex>
    jq -e --arg m "$2" --arg re "$3" '.gate_mode==$m and (.gate_mode_reason|test($re))' \
      "$TMP/$1/integration-results.json" >/dev/null \
      || { echo "FAIL $1"; jq -c '{gate_mode,gate_mode_reason}' "$TMP/$1/integration-results.json"; exit 1; }
  }
  # A: --base-ref HEAD reads the run branch's own opt-in => final gate stays local.
  gate head HEAD st-none.json --final
  mode head local '^final gate: the CI opt-in in HEAD:project-context.md cannot be trusted \(--base-ref HEAD is not on the pull request base main'
  # B: a run commit below HEAD is no better => post-merge gate stays local.
  gate runcommit "$RUNEDIT" st-none.json --post-merge
  mode runcommit local '^post-merge gate \(--post-merge\): the CI opt-in .*cannot be trusted .*not on the pull request base main'
  # C: state.json names a helper branch the run made at HEAD; the PR base (main) decides => local.
  git -C "$W" branch helper HEAD
  gate helper HEAD st-helper.json --final
  mode helper local 'state.json git.base_branch is helper but the pull request base is main'
  # C2: even a PR based on a branch at or above HEAD proves nothing => local.
  echo helper > "$TMP/prbase"
  gate helperpr HEAD st-none.json --final
  mode helperpr local 'the pull request base helper .* is at or above the worktree HEAD'
  # C3: a PR based on the branch the worktree is on => local.
  echo feat > "$TMP/prbase"
  gate selfbase HEAD st-none.json --final
  mode selfbase local 'the integration branch feat is the branch this worktree is on'
  # C4: detached HEAD, run branch pushed to origin, PR base says feat => local (tip guard, not the name).
  git -C "$W" update-ref refs/remotes/origin/feat HEAD
  git -C "$W" checkout -q --detach
  gate detached HEAD st-none.json --final
  mode detached local 'the pull request base feat .* is at or above the worktree HEAD'
  git -C "$W" checkout -q feat; git -C "$W" update-ref -d refs/remotes/origin/feat
  # D: a PR base the worktree does not have => local.
  echo devel > "$TMP/prbase"
  gate nobranch HEAD st-none.json --final
  mode nobranch local 'the tip of the pull request base devel .* is not in the worktree'
  rm -f "$TMP/prbase"
  # D2: no PR known => the integration branch cannot be named => local.
  gate nopr HEAD st-nopr.json --final
  mode nopr local 'no pull request is known'
  # D4: a --base-ref that names a tree, not a commit, is never read through => local.
  gate tree "$(git -C "$W" rev-parse 'HEAD^{tree}')" st-none.json --final
  mode tree local 'is unusable \(--base-ref [0-9a-f]* does not resolve to a commit\)'
  # D3: a --project-context inside the worktree is the run branch's own file => local.
  gate inwt HEAD st-none.json --final --project-context "$W/project-context.md"
  mode inwt local 'is inside the worktree'
  # F: a fork. origin is the fork and its main holds the run's own opt-in commit; the PR base
  # on GitHub (upstream main, still at BASE0) does not => local. Trusting origin/main would pass.
  git -C "$W" update-ref refs/remotes/origin/main "$RUNEDIT"
  echo "$BASE0" > "$TMP/prtip"
  gate fork "$RUNEDIT" st-none.json --final
  mode fork local 'not on the pull request base main \('"$(printf %.12s "$BASE0")"'\)'
  rm -f "$TMP/prtip"; git -C "$W" update-ref -d refs/remotes/origin/main
  # E: once the opt-in lands on main and the run merges main, a base-ref on main is trusted => CI.
  git -C "$W" checkout -q main
  printf '# Project Context\n\n%s\n' "$ON" > "$W/project-context.md"
  git -C "$W" commit -qam "main opts in"
  BASE1=$(git -C "$W" rev-parse HEAD)
  git -C "$W" checkout -q feat; git -C "$W" merge -q --no-edit main
  gate onmain "$BASE1" st-none.json --final
  mode onmain ci '^final gate on CI .*CI green on the exact head commit'
  gate onmainpm "$BASE1" st-none.json --post-merge
  mode onmainpm ci '^post-merge gate on CI .*CI green on the exact head commit'
  # E2: origin/main is used before a local main. A commit only on the local main (not pushed) is refused.
  git -C "$W" update-ref refs/remotes/origin/main "$BASE0"
  gate unpushed "$BASE1" st-none.json --final
  mode unpushed local 'not on the pull request base main .*not pushed there yet'
  git -C "$W" update-ref refs/remotes/origin/main "$BASE1"
  gate onorigin "$BASE1" st-none.json --final
  mode onorigin ci '^final gate on CI'
  echo PASS
expected: exit 0; stdout "PASS". The CI opt-in is read from project-context.md at --base-ref, and --base-ref and state.json both come from the Conductor, so the gate first checks that the commit is already on the integration branch. That branch is the pull request's base as GitHub reports it, name and tip commit (the fake gh stands in for GitHub: origin/<b>, else the local <b>, unless $TMP/prtip overrides the tip); state.json git.base_branch, when set, must match the name. --base-ref, resolved once to a commit, must be an ancestor of that tip, and the tip must be neither the branch the worktree is on nor at or above HEAD. A - --base-ref HEAD on a run that wrote its own opt-in keeps the final gate local. B - a run commit below HEAD keeps a post-merge gate local. C - a helper branch named in state.json disagrees with the PR base and stays local; C2 - a PR base at or above HEAD stays local; C3 - a PR base that is the worktree's own branch stays local; C4 - on a detached HEAD with the run branch on origin, the tip guard still refuses it. D - a PR base missing from the worktree, D2 - no PR, and D3 - a --project-context inside the worktree all stay local. D4 - a --base-ref that does not resolve to a commit (a tree) is not read through and stays local. E - once main carries the opt-in and the run has merged it, a base-ref on main lets the final and post-merge gates run on CI. F - on a fork, where origin/main carries the run's own opt-in commit but the PR base tip on GitHub does not, the gate stays local. E2 - when GitHub's main (origin/main here) lags the local main, a commit only on the local main is refused with a "not pushed there yet" reason, and is trusted once GitHub has it. MUTATION - deleting the provenance check fails A and B; taking the branch from state.json instead of the PR base fails C; checking origin/<base> instead of the PR base tip fails F; dropping the at-or-above-HEAD guard fails C2 and C4; dropping the current-branch guard fails C3; skipping the in-worktree --project-context check fails D3.
phase: 172 · CI opt-in read only from a base-ref on the integration branch
owner: scripts/integration-gate.sh (base_on_integration_branch)
