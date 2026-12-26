name: F371 · integration-gate.sh in CI mode still runs the regression runner and the claimed guards locally, and run-cold-reviewer.sh names their kept logs in the integration prompt (issue #176)
command: |
  set -e
  ROOT="${ROOT:-$(git rev-parse --show-toplevel)}"
  GATE="$ROOT/scripts/integration-gate.sh"
  TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
  W="$TMP/wt"; RD="$TMP/run"; BIN="$TMP/bin"
  mkdir -p "$W" "$RD/regression" "$BIN"
  git -C "$W" init -q -b main; git -C "$W" config user.email t@t; git -C "$W" config user.name t
  # The bureau-manifold shape: the regression runner lives in RUN_DIR, where CI can never run it.
  printf '#!/bin/sh\necho "PASS 01-captured-fixture.md"\necho ran >> "%s/ran-regression"\nexit 0\n' "$TMP" > "$RD/regression/run.sh"
  # A manifest test script: CI stands in for it, so it must not run here.
  printf '{"scripts":{"test":"echo t"}}\n' > "$W/package.json"
  printf '#!/bin/sh\necho "$*" >> "%s/ran-npm"\nexit 0\n' "$TMP" > "$BIN/npm"
  echo keep > "$W/protected.txt"
  git -C "$W" add -A; git -C "$W" commit -qm base
  BASE=$(git -C "$W" rev-parse HEAD)
  git -C "$W" checkout -q -b feat
  echo c1 > "$W/f.txt"; git -C "$W" add -A; git -C "$W" commit -qm c1
  printf '{"scope":{},"git":{"pr_number":7,"github_repo":"o/r"}}\n' > "$RD/state.json"
  # Fake gh: the PR head is the worktree HEAD and every check passed.
  printf '#!/bin/sh\ncase "$1 $2" in\n  "pr view") git -C "%s" rev-parse HEAD; exit 0 ;;\n  "pr checks") echo "[{\\"name\\":\\"tests\\",\\"bucket\\":\\"pass\\",\\"state\\":\\"SUCCESS\\",\\"workflow\\":\\"ci\\",\\"link\\":\\"\\"}]"; exit 0 ;;\nesac\nexit 1\n' "$W" > "$BIN/gh"
  chmod +x "$BIN/gh" "$BIN/npm"
  CLAIMS=$(python3 -c 'import json,sys; b=sys.argv[1]; t=sys.argv[2]; print(json.dumps([
    {"name": "guard-protected", "command": "git diff --exit-code %s -- protected.txt" % b, "guard": True},
    {"name": "guard-false-claim", "command": "echo guard-said-no; exit 3", "guard": True},
    {"name": "guard-noisy", "command": "i=0; while [ $i -lt 60 ]; do printf %0400d 7; echo; printf %0400d 8 >&2; echo >&2; i=$((i+1)); done", "guard": True},
    {"name": "unmarked", "command": "touch %s/ran-unmarked" % t}]))' "$BASE" "$TMP")
  G="$RD/checkpoints/02-gate-sources"; mkdir -p "$G"
  PATH="$BIN:$PATH" "$GATE" --checkpoint-type integration --worktree-path "$W" --base-ref "$BASE" \
    --claimed-gates "$CLAIMS" --state-json "$RD/state.json" --out "$G" \
    --gate-mode ci --ci-poll 1 --ci-timeout 5 2>/dev/null

  # A: CI decided the suite; the run-dir regression runner and both marked guards ran here.
  jq -e '.gate_mode=="ci" and .canonical_source=="ci+regression-only"
    and ([.gates[].name]==["ci","regression","guard-protected","guard-false-claim","guard-noisy"])
    and (.gates[4] | tojson | length) <= 4096 and .gates[4].result=="green"
    and .gates[1].local_in_ci==true and .gates[1].result=="green" and .gates[1].runner_source=="run-dir"
    and .gates[1].stdout_path=="gate-output/regression.stdout.log"
    and .gates[2].claimed_guard==true and .gates[2].result=="green"
    and .gates[3].claimed_guard==true and .gates[3].result=="red" and .gates[3].exit_code_branch==3
    and ([.under_declaration[].name]==["regression"])' "$G/integration-results.json" >/dev/null \
    || { echo "FAIL A"; jq -c '{gate_mode,canonical_source,gates:[.gates[]|{name,result,local_in_ci,claimed_guard}],under:[.under_declaration[].name]}' "$G/integration-results.json"; exit 1; }
  [ -s "$TMP/ran-regression" ] || { echo "FAIL A: the regression runner did not run in CI mode"; exit 1; }
  grep -q "PASS 01-captured-fixture.md" "$G/gate-output/regression.stdout.log"
  grep -q "guard-said-no" "$G/gate-output/claimed-guard-02-guard-false-claim.stdout.log"
  [ ! -e "$TMP/ran-npm" ] || { echo "FAIL A: CI mode ran the manifest gates"; exit 1; }
  [ ! -e "$TMP/ran-unmarked" ] || { echo "FAIL A: an unmarked claimed gate was run"; exit 1; }

  # B: a branch that deletes its committed runner is red in CI mode too (127, missing).
  W2="$TMP/wt2"; mkdir -p "$W2/.bureau/regression"
  git -C "$W2" init -q -b main; git -C "$W2" config user.email t@t; git -C "$W2" config user.name t
  printf '#!/bin/sh\nexit 0\n' > "$W2/.bureau/regression/run.sh"
  git -C "$W2" add -A; git -C "$W2" commit -qm base
  BASE2=$(git -C "$W2" rev-parse HEAD)
  git -C "$W2" checkout -q -b feat; git -C "$W2" rm -q .bureau/regression/run.sh; git -C "$W2" commit -qm drop
  printf '#!/bin/sh\ncase "$1 $2" in\n  "pr view") git -C "%s" rev-parse HEAD; exit 0 ;;\n  "pr checks") echo "[{\\"name\\":\\"tests\\",\\"bucket\\":\\"pass\\",\\"state\\":\\"SUCCESS\\",\\"workflow\\":\\"ci\\",\\"link\\":\\"\\"}]"; exit 0 ;;\nesac\nexit 1\n' "$W2" > "$BIN/gh"
  mkdir "$TMP/b"; printf '{"scope":{}}\n' > "$TMP/b-state.json"
  PATH="$BIN:$PATH" "$GATE" --checkpoint-type integration --worktree-path "$W2" --base-ref "$BASE2" \
    --claimed-gates '[]' --state-json "$TMP/b-state.json" --out "$TMP/b" \
    --pr 7 --repo o/r --gate-mode ci --ci-poll 1 --ci-timeout 5 2>/dev/null
  jq -e '.gate_mode=="ci" and .gates[1].name=="regression" and .gates[1].result=="red"
    and .gates[1].exit_code_branch==127 and .gates[1].runner_source=="missing"
    and (.gates[1].missing_reason|test("not on the branch"))' "$TMP/b/integration-results.json" >/dev/null \
    || { echo "FAIL B"; jq -c '.gates' "$TMP/b/integration-results.json"; exit 1; }

  # D: an unsafe runner refresh still escalates in CI mode (issue #99 rule, #176 path).
  M="$TMP/d-main"; W3="$TMP/d-wt"; mkdir -p "$M" "$TMP/d"
  git -C "$M" init -q; git -C "$M" config user.email t@t; git -C "$M" config user.name t
  printf 'x\n' > "$M/x.txt"; git -C "$M" add -A; git -C "$M" commit -qm base
  BASE3=$(git -C "$M" rev-parse HEAD)
  mkdir -p "$M/.bureau/regression"; printf '#!/bin/sh\nexit 0\n' > "$M/.bureau/regression/run.sh"
  git -C "$M" worktree add -q -b build "$W3" "$BASE3"
  printf '#!/bin/sh\ncase "$1 $2" in\n  "pr view") git -C "%s" rev-parse HEAD; exit 0 ;;\n  "pr checks") echo "[{\\"name\\":\\"tests\\",\\"bucket\\":\\"pass\\",\\"state\\":\\"SUCCESS\\",\\"workflow\\":\\"ci\\",\\"link\\":\\"\\"}]"; exit 0 ;;\nesac\nexit 1\n' "$W3" > "$BIN/gh"
  PATH="$BIN:$PATH" "$GATE" --checkpoint-type integration --worktree-path "$W3" --base-ref "$BASE3" \
    --claimed-gates '[]' --state-json "$TMP/b-state.json" --out "$TMP/d" \
    --pr 7 --repo o/r --gate-mode ci --ci-poll 1 --ci-timeout 5 2>/dev/null
  jq -e '(.escalate_marker | startswith("regression runner absent from worktree")) and .ci.status=="passed"' "$TMP/d/integration-results.json" >/dev/null \
    || { echo "FAIL D: an unsafe refresh did not escalate in CI mode"; jq -c '{escalate_marker,gates}' "$TMP/d/integration-results.json"; exit 1; }

  # E: a guard mark that cannot run is a red record saying why, never a silent drop,
  # and a green guard alone is not a gate that ran (local mode, no runner anywhere).
  W4="$TMP/e-wt"; mkdir -p "$W4" "$TMP/e"
  git -C "$W4" init -q -b main; git -C "$W4" config user.email t@t; git -C "$W4" config user.name t
  echo x > "$W4/x.txt"; git -C "$W4" add -A; git -C "$W4" commit -qm base
  BASE4=$(git -C "$W4" rev-parse HEAD)
  E_CLAIMS='[{"name":"regression","command":"true","guard":true},{"name":"g-str","command":"true","guard":"true"},{"name":"g-empty","command":" ","guard":true},{"name":"g-ok","command":"true","guard":true}]'
  "$GATE" --checkpoint-type integration --worktree-path "$W4" --base-ref "$BASE4" \
    --claimed-gates "$E_CLAIMS" --known-flaky-gates '[{"name":"g-str"}]' \
    --state-json "$TMP/b-state.json" --out "$TMP/e" --final 2>/dev/null
  jq -e '([.gates[].name]==["regression","g-ok","regression","g-str","g-empty"])
    and .gates[0].result=="absent" and .gates[1].claimed_guard==true and .gates[1].result=="green"
    and ([.gates[2:][] | select(.claimed_guard==true and .result=="red" and (.guard_refused|length>0))] | length)==3
    and (.gates[2].guard_refused|test("reserved"))
    and ([.gates[] | select(.flaky==true)] | length)==0
    and ([.under_declaration[].name]==["regression"])' "$TMP/e/integration-results.json" >/dev/null \
    || { echo "FAIL E"; jq -c '[.gates[]|{name,result,guard_refused}]' "$TMP/e/integration-results.json"; exit 1; }
  W4_TIP=$(git -C "$W4" rev-parse HEAD)
  jq '.gates |= [.[] | select(.guard_refused == null)]' "$TMP/e/integration-results.json" > "$TMP/e/green-guard-only.json"
  if "$ROOT/scripts/terminal-pairing.sh" --gate "$TMP/e/green-guard-only.json" --review-sha "$W4_TIP" > "$TMP/e/pair.out" 2>&1; then
    echo "FAIL E: a green claimed guard over an absent suite paired"; cat "$TMP/e/pair.out"; exit 1
  fi
  grep -q "no gate ran" "$TMP/e/pair.out" || { echo "FAIL E: pairing refused for the wrong reason"; cat "$TMP/e/pair.out"; exit 1; }

  # F: pairing refuses a CI-mode final result that lost its regression record, and
  # accepts the same result with it (the red guard is dropped for both).
  jq '.final_gate = true | .gates |= [.[] | select(.claimed_guard != true)]' "$G/integration-results.json" > "$TMP/f-with.json"
  jq '.gates |= [.[] | select(.name != "regression")]' "$TMP/f-with.json" > "$TMP/f-without.json"
  TIP=$(jq -r .branch_tip "$TMP/f-with.json")
  "$ROOT/scripts/terminal-pairing.sh" --gate "$TMP/f-with.json" --review-sha "$TIP" > "$TMP/f.out" 2>&1 \
    || { echo "FAIL F: a CI-mode final result with its regression gate did not pair"; cat "$TMP/f.out"; exit 1; }
  if "$ROOT/scripts/terminal-pairing.sh" --gate "$TMP/f-without.json" --review-sha "$TIP" > "$TMP/f.out" 2>&1; then
    echo "FAIL F: a CI-mode final result with no regression gate paired"; exit 1
  fi
  grep -q "ci-mode gate recorded no regression gate" "$TMP/f.out" || { echo "FAIL F: wrong refusal"; cat "$TMP/f.out"; exit 1; }

  # C: the reviewer prompt names every kept gate log, and they stay out of artifacts.sha256.
  printf '# phase diff\n' > "$RD/phase.diff"; printf '# slice\n' > "$RD/slice.md"; : > "$RD/log.md"
  printf '{"runtime":"claude","roles":{"delegate":{"model":"opus"}}}\n' > "$RD/model-routing.json"
  python3 - "$RD" "$G" <<'PYRECIPE'
  import json, os, sys
  rd, g = sys.argv[1:3]
  files = {"phase.diff": [rd + "/phase.diff"], "log-slice.md": [rd + "/slice.md"],
           "state.json": [rd + "/state.json"], "integration-results.json": [g + "/integration-results.json"]}
  # Only the result is listed: the stager must add the kept gate output itself (#176).
  open(rd + "/checkpoints/02-review-sources.json", "w").write(json.dumps({"files": files}))
  PYRECIPE
  cat > "$BIN/claude" <<STUB
  #!/bin/sh
  printf '%s\n' "\$@" > "$TMP/argv"
  printf '{"type":"result","subtype":"error_max_turns","is_error":true,"num_turns":201}\n'
  exit 1
  STUB
  chmod +x "$BIN/claude"
  CTX="$RD/checkpoints/02-context"; mkdir -p "$CTX"
  env -u DELEGATE_MAX_TURNS PATH="$BIN:$PATH" BUREAU_REVIEWER_HOST=claude BUREAU_REVIEWER_MODEL=opus \
    bash "$ROOT/scripts/run-cold-reviewer.sh" "$RD" "$CTX" 02 02-1 phase.diff integration >/dev/null 2>"$TMP/err" || true
  [ -f "$TMP/argv" ] || { echo "FAIL C: the stub reviewer was never reached"; cat "$TMP/err"; exit 1; }
  for log in regression.stdout.log regression.stderr.log claimed-guard-01-guard-protected.stdout.log \
             claimed-guard-02-guard-false-claim.stdout.log claimed-guard-03-guard-noisy.stderr.log ci-poll.log; do
    grep -qF "$CTX/gate-output/$log" "$TMP/argv" || { echo "FAIL C: the reviewer prompt does not name gate-output/$log"; exit 1; }
  done
  ! grep -q "gate-output" "$CTX/artifacts.sha256" || { echo "FAIL C: kept gate output became an artifact"; exit 1; }
  echo PASS
expected: exit 0; stdout "PASS". A - in --gate-mode ci with CI green on the exact head, integration-results.json records gate_mode ci and canonical_source ci+regression-only, then the CI gate, then the run-dir regression gate (green, local_in_ci, runner_source run-dir, its stdout kept at gate-output/regression.stdout.log), then the two claimed gates marked "guard": true, re-run as claimed_guard records (one green, one red with exit 3 and its output kept under claimed-guard-02-*); under_declaration names the regression gate the claims left out; the package.json test script and the unmarked claimed gate never run. B - a branch that deletes its committed .bureau/regression/run.sh is red in CI mode (exit 127, runner_source missing). D - an unsafe runner refresh (an unignored .bureau/ copy) escalates in CI mode as in local mode. E - a claimed guard named like a gate the gate records itself ("regression"), one whose guard value is the string "true", and one with a blank command each become a red claimed_guard record with guard_refused saying why; a valid guard re-runs green; a red claimed guard named in known-flaky-gates is never demoted; a guard claim named "regression" does not hide the canonical regression gate from under_declaration; terminal-pairing.sh refuses a final result whose only non-absent gate is a green claimed guard ("no gate ran"). A also re-runs a noisy guard (60 lines of 400 bytes on each stream) whose record stays within 4096 serialized bytes. F - terminal-pairing.sh pairs a CI-mode final result that carries its regression record and refuses the same result without it ("ci-mode gate recorded no regression gate"). C - run-cold-reviewer.sh, from a source recipe that lists only integration-results.json, stages the gate-output/ beside it by default and sends an integration prompt that names every kept log under $CTX/gate-output/, and artifacts.sha256 lists none of them. MUTATION - running the canonical resolution only in local mode (the pre-#176 else branch) fails A (no regression record, no ran-regression marker) and B; dropping `and not skip_manifest` makes A run npm; deleting the claimed-guard re-run fails A; dropping ${prompt_gate_output} from the integration prompt or the default gate-output staging in stage-cold-review.py fails C; dropping the max_record_bytes cut fails A; dropping the ci-mode regression requirement in terminal-pairing.sh fails F; skipping the guard_refused records or counting claimed_guard as a gate that ran in terminal-pairing.sh fails E; keeping the CI record in the escalate branch without the escalate marker fails D.
phase: 176 · CI-mode gates keep local regression evidence for the cold reviewer
owner: scripts/integration-gate.sh (CI-mode regression + claimed guards); scripts/run-cold-reviewer.sh (integration prompt)
