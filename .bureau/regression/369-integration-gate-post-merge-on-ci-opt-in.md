name: F369 · integration-gate.sh decides a post-merge gate in CI when the base-ref project file declares ci_covers_full_suite, still runs its local-only gates, and keeps the local suite when the opt-in is absent or diverges (issue #170)
command: |
  set -e
  ROOT="${ROOT:-$(git rev-parse --show-toplevel)}"
  GATE="$ROOT/scripts/integration-gate.sh"
  TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
  W="$TMP/wt"; FK="$TMP/fake"; BIN="$TMP/bin"
  mkdir -p "$W" "$FK" "$BIN"
  git -C "$W" init -q -b main; git -C "$W" config user.email t@t; git -C "$W" config user.name t
  # The Manifold shape: no local regression runner anywhere, so a local gate has nothing to run.
  printf '#!/bin/sh\necho "docker smoke ok"\necho docker >> "%s/ran-docker"\nexit 0\n' "$TMP" > "$W/docker-smoke.sh"
  pc() {  # pc <file> <json-block-or-empty>: a project-context.md with that integration_gate block
    python3 - "$1" "$2" <<'PY'
  import sys
  path, block = sys.argv[1], sys.argv[2]
  text = "# Project Context\n\n## Git integration (execute / build runs)\n- **Integration branch:** `main`\n"
  if block:
      text += "\n## Integration gate (build runs)\n\n```json integration_gate\n" + block + "\n```\n"
  open(path, "w").write(text)
  PY
  }
  ON='{"cadence": "phase", "ci_covers_full_suite": true, "local_only_gates": [{"name": "docker smoke", "command": "sh docker-smoke.sh"}]}'
  OFF='{"cadence": "phase", "ci_covers_full_suite": false, "local_only_gates": []}'
  # BASE0 has no project file; BASE (on main) adds one that opts in.
  git -C "$W" add -A; git -C "$W" commit -qm base0
  BASE0=$(git -C "$W" rev-parse HEAD)
  pc "$W/project-context.md" "$ON"
  git -C "$W" add -A; git -C "$W" commit -qm base
  BASE=$(git -C "$W" rev-parse HEAD)
  git -C "$W" checkout -q -b feat
  echo c1 > "$W/f.txt"; git -C "$W" add -A; git -C "$W" commit -qm c1
  GATED=$(git -C "$W" rev-parse HEAD)
  # main moves on and the run merges it in: the next gate is a post-merge gate.
  git -C "$W" checkout -q main; echo m > "$W/m.txt"; git -C "$W" add -A; git -C "$W" commit -qm main2
  git -C "$W" checkout -q feat; git -C "$W" merge -q --no-edit main
  pc "$TMP/pc-off.md" "$OFF"
  # Fake gh: the PR head is the worktree HEAD; every check passed, pending when $FK/pending exists.
  printf '#!/bin/sh\ncase "$1 $2" in\n  "pr view") case "$*" in *baseRef*) echo "main $(git -C "%s" rev-parse main)" ;; *) git -C "%s" rev-parse HEAD ;; esac; exit 0 ;;\n  "pr checks")\n    b=pass; [ -f "%s/pending" ] && b=pending\n    echo "[{\\"name\\":\\"tests\\",\\"bucket\\":\\"$b\\",\\"state\\":\\"X\\",\\"workflow\\":\\"ci\\",\\"link\\":\\"\\"}]"; exit 0 ;;\nesac\nexit 1\n' "$W" "$W" "$FK" > "$BIN/gh"
  chmod +x "$BIN/gh"
  GIT='"git":{"pr_number":7,"github_repo":"o/r"}'
  printf '{"scope":{},%s}\n' "$GIT" > "$TMP/st-none.json"
  printf '{"scope":{},%s,"integration_gate":{"ci_covers_full_suite":true,"local_only_gates":[]}}\n' "$GIT" > "$TMP/st-short.json"
  printf '{"scope":{},%s,"integration_gate":{"ci_covers_full_suite":true}}\n' "$GIT" > "$TMP/st-flip.json"
  gate() {  # <case> <base-ref> <state> <extra args...>: a non-final gate in ci mode
    c="$1"; b="$2"; st="$3"; shift 3
    rm -f "$TMP/ran-docker"; mkdir "$TMP/$c"
    PATH="$BIN:$PATH" "$GATE" --checkpoint-type integration --worktree-path "$W" --base-ref "$b" \
      --claimed-gates '[]' --state-json "$TMP/$st" --out "$TMP/$c" \
      --gate-mode ci --ci-poll 1 --ci-timeout 3 "$@" 2>/dev/null
  }
  ci_with_docker() {  # <case> <reason regex>: CI decided, the local-only gate ran, the absent runner is recorded (#176)
    jq -e --arg re "$2" '.final_gate==false and .gate_mode=="ci" and .canonical_source=="ci+local-only+regression-absent"
      and (.gate_mode_reason|test($re))
      and (.gate_mode_reason|test("ci_covers_full_suite: true in .*project-context.md.*docker smoke.*CI green on the exact head commit"))
      and ([.gates[].name]==["ci","docker smoke","regression"])
      and (.gates[0].result=="green") and (.gates[1].result=="green" and .gates[1].local_only==true)
      and (.gates[2].result=="absent" and .gates[2].local_in_ci==true and .gates[2].exit_code_branch==null)' \
      "$TMP/$1/integration-results.json" >/dev/null \
      || { echo "FAIL $1"; jq -c '{gate_mode,canonical_source,gate_mode_reason}' "$TMP/$1/integration-results.json"; exit 1; }
    [ -s "$TMP/ran-docker" ] || { echo "FAIL $1: the local-only gate did not run"; exit 1; }
  }
  local_with() {  # <case> <reason regex>: the local suite was chosen (nothing to run here)
    jq -e --arg re "$2" '.gate_mode=="local" and .ci==null and .canonical_source=="regression-absent"
      and (.gate_mode_reason|test($re))' "$TMP/$1/integration-results.json" >/dev/null \
      || { echo "FAIL $1"; jq -c '{gate_mode,canonical_source,gate_mode_reason}' "$TMP/$1/integration-results.json"; exit 1; }
    [ ! -e "$TMP/ran-docker" ] || { echo "FAIL $1: a local-only gate ran in local mode"; exit 1; }
  }

  # A: base-ref file opts in, a merge since the last gate => CI on the exact head, local-only gate runs.
  gate on "$BASE" st-none.json --since-ref "$GATED"
  ci_with_docker on '^post-merge gate on CI \(merge commit\(s\) since the last gate'
  grep -q "docker smoke ok" "$TMP/on/gate-output/local-only-01-docker_smoke.stdout.log"
  # A2: --post-merge with no earlier gate to diff from => the same.
  gate flag "$BASE" st-none.json --post-merge
  ci_with_docker flag '^post-merge gate on CI \(post-merge gate \(--post-merge\)'
  # A3: an unresolvable --since-ref cannot rule a merge out, but the opt-in covers it => CI.
  gate badref "$BASE" st-none.json --since-ref no-such-ref
  ci_with_docker badref 'not resolvable'
  # C: opted in, CI still pending at the deadline => red, never green.
  touch "$FK/pending"
  gate pend "$BASE" st-none.json --since-ref "$GATED"
  jq -e '.gate_mode=="ci" and .gates[0].result=="red" and .gates[0].exit_code_branch==124
    and .ci.status=="pending_timeout"' "$TMP/pend/integration-results.json" >/dev/null
  rm -f "$FK/pending"
  # B: the project does not opt in => local, as before (nothing ran: the shape issue #170 is about).
  gate off "$BASE" st-none.json --since-ref "$GATED" --project-context "$TMP/pc-off.md"
  local_with off '^merge commit\(s\) since the last gate .*first gate after a merge runs the full local suite \(the project has not declared'
  gate offflag "$BASE" st-none.json --post-merge --project-context "$TMP/pc-off.md"
  local_with offflag '^post-merge gate \(--post-merge\): the first gate after a merge runs the full local suite'
  gate offbad "$BASE" st-none.json --since-ref no-such-ref --project-context "$TMP/pc-off.md"
  local_with offbad 'not resolvable.*; ran the local suite'
  # D: the base ref has no project file; the run branch carries one that opts in => local.
  gate branchadd "$BASE0" st-none.json --since-ref "$GATED"
  local_with branchadd "^merge commit.*has not declared integration_gate.ci_covers_full_suite in $BASE0:project-context.md"
  # E: state.json drops the local-only gate => divergence, local.
  gate short "$BASE" st-short.json --since-ref "$GATED"
  local_with short '^merge commit.*differs from the project file.*missing local-only gate\(s\): docker smoke'
  # F: state.json flips the opt-in on while the project file says off => divergence, local.
  gate flip "$BASE" st-flip.json --since-ref "$GATED" --project-context "$TMP/pc-off.md"
  local_with flip 'differs from the project file.*ci_covers_full_suite is true in state.json but false'
  # H: two local-only gates with the same name are malformed => local (a later green
  # record must not stand in for an earlier red one).
  pc "$TMP/pc-dup.md" '{"ci_covers_full_suite": true, "local_only_gates": [{"name": "smoke", "command": "false"}, {"name": "smoke", "command": "true"}]}'
  gate dup "$BASE" st-none.json --since-ref "$GATED" --project-context "$TMP/pc-dup.md"
  local_with dup 'local_only_gates in .* is malformed .*unique names'
  # H2: an explicit null local_only_gates is malformed too (absent means none; null is not a list).
  pc "$TMP/pc-null.md" '{"ci_covers_full_suite": true, "local_only_gates": null}'
  gate nul "$BASE" st-none.json --since-ref "$GATED" --project-context "$TMP/pc-null.md"
  local_with nul 'local_only_gates in .* is malformed'
  # G: a routine gate (no merge, no --post-merge) is unaffected: plain CI, no local-only gates.
  gate routine "$BASE" st-none.json --since-ref HEAD
  jq -e '.gate_mode=="ci" and .canonical_source=="ci+regression-absent" and ([.gates[].name]==["ci","regression"])
    and .gates[1].result=="absent"
    and .gate_mode_reason=="CI green on the exact head commit"' "$TMP/routine/integration-results.json" >/dev/null
  echo PASS
expected: exit 0; stdout "PASS". The worktree has no local regression runner (bureau-manifold's shape, where every post-merge gate used to run nothing). A post-merge gate is a merge in --since-ref..HEAD, an unresolvable --since-ref, or --post-merge. A - with the base-ref project file declaring ci_covers_full_suite: true, a post-merge gate in --gate-mode ci is decided by CI on the exact head (gate_mode ci, canonical_source ci+local-only+regression-absent, the missing runner recorded as an absent regression gate marked local_in_ci per issue #176, final_gate false, a reason starting "post-merge gate on CI" that names the merge, the project file and the local-only gate), and the "docker smoke" local-only gate runs, green, output kept. A2 - --post-merge alone does the same. A3 - an unresolvable --since-ref with the opt-in does too. C - pending at the deadline is red (124). B - without the opt-in each of the three still chooses the local suite with the old reason plus why the opt-in does not apply. D - a run branch that carries an opted-in project-context.md while --base-ref has none stays local (the base-ref copy is read). E - a state.json copy missing a local-only gate and F - one that flips the opt-in both stay local. H - duplicate local-only gate names, and an explicit null local_only_gates, are malformed and stay local. G - a routine gate with no merge runs plain CI and no local-only gates (the absent regression gate is still recorded). MUTATION - deleting the opt-in check from the post-merge branch (always local) fails A, A2, A3; skipping it (always CI) fails B, D, E, F; reading HEAD or state.json instead of the base-ref file fails D and F; not recording local_only for the post-merge path fails A.
phase: 170 · post-merge integration gate on CI (ci_covers_full_suite)
owner: scripts/integration-gate.sh (post-merge opt-in from the project file + divergence check)
