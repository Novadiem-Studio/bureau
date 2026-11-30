#!/usr/bin/env bash
# GitHub-native delivery for Bureau worktree runs.
#
# Usage:
#   pr-delivery.sh open    --run-dir RUN_DIR (--issue NUMBER|URL | --issue-title TITLE --issue-body-file FILE) --title TITLE [--summary TEXT] [--github-repo OWNER/REPO] [--link-only|--closes-issue]
#   pr-delivery.sh refresh --run-dir RUN_DIR
#   pr-delivery.sh review  --run-dir RUN_DIR --review-summary FILE --verdict accepted|changes-requested [--inline-comments FILE]
#   pr-delivery.sh coauthor --run-dir RUN_DIR --name NAME --email EMAIL [--commit SHA] --confirmed-human
#   pr-delivery.sh push    --run-dir RUN_DIR [--gate]
#   pr-delivery.sh ready   --run-dir RUN_DIR
#   pr-delivery.sh merge   --run-dir RUN_DIR [--merge-method merge|squash|rebase]
#   pr-delivery.sh status  --run-dir RUN_DIR
#
# --link-only renders "Planning artifacts for issue #N" instead of "Fixes #N", so merging the
# PR does not auto-close its tracking issue; --closes-issue forces the closing keyword. Either
# choice persists to state.json#git.pr_link_mode and is honored by every later refresh/ready/
# merge on this run — the caller does not need to remember to repeat it. With neither flag,
# the helper infers from the branch: zero diff against its base (e.g. only the empty
# "chore: start Bureau run" commit) means nothing was implemented, so it renders link-only;
# any real diff renders the closing keyword. The inference re-runs on every render, so a
# planning run that later gains real commits fixes itself on the next refresh.
#
# Public AND private repositories resolve auto delivery to GitHub (private default flipped
# to github 2026-09-09 per Robin: full issue/PR record everywhere). A repo opts back to local
# via state.json#git.private_delivery. Explicit github delivery fails closed.

set -euo pipefail

die() { echo "pr-delivery: $*" >&2; exit 1; }
need_cmd() { command -v "$1" >/dev/null 2>&1 || die "$1 required"; }

CMD="${1:-}"
[[ -n "$CMD" ]] || die "subcommand required: open | refresh | push | review | coauthor | ready | merge | status"
shift || true

RUN_DIR=""
ISSUE=""
ISSUE_TITLE=""
ISSUE_BODY_FILE=""
PR_TITLE=""
SUMMARY=""
REVIEW_SUMMARY=""
VERDICT=""
INLINE_COMMENTS=""
MERGE_METHOD="merge"
TARGET_GITHUB_REPO=""
LINK_MODE=""
COAUTHOR_NAME=""
COAUTHOR_EMAIL=""
COAUTHOR_COMMIT="HEAD"
CONFIRMED_HUMAN=0
GATE=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --run-dir) RUN_DIR="$2"; shift 2 ;;
    --issue) ISSUE="$2"; shift 2 ;;
    --issue-title) ISSUE_TITLE="$2"; shift 2 ;;
    --issue-body-file) ISSUE_BODY_FILE="$2"; shift 2 ;;
    --title) PR_TITLE="$2"; shift 2 ;;
    --summary) SUMMARY="$2"; shift 2 ;;
    --review-summary) REVIEW_SUMMARY="$2"; shift 2 ;;
    --verdict) VERDICT="$2"; shift 2 ;;
    --inline-comments) INLINE_COMMENTS="$2"; shift 2 ;;
    --merge-method) MERGE_METHOD="$2"; shift 2 ;;
    --github-repo) TARGET_GITHUB_REPO="$2"; shift 2 ;;
    --link-only) LINK_MODE="link-only"; shift ;;
    --closes-issue) LINK_MODE="close"; shift ;;
    --name) COAUTHOR_NAME="$2"; shift 2 ;;
    --email) COAUTHOR_EMAIL="$2"; shift 2 ;;
    --commit) COAUTHOR_COMMIT="$2"; shift 2 ;;
    --confirmed-human) CONFIRMED_HUMAN=1; shift ;;
    --gate) GATE=1; shift ;;
    -h|--help)
      sed -n '2,25p' "$0" | sed 's/^# \{0,1\}//'
      exit 0 ;;
    *) die "unknown argument: $1" ;;
  esac
done

need_cmd git
need_cmd jq
[[ -n "$RUN_DIR" ]] || die "--run-dir required"
[[ -f "$RUN_DIR/state.json" ]] || die "state.json not found in $RUN_DIR"
RUN_DIR="$(cd "$RUN_DIR" && pwd)"
STATE="$RUN_DIR/state.json"

read_git_state() { jq -c '.git // {}' "$STATE"; }

write_git_state() {
  local git_json="$1" tmp
  tmp="$(mktemp "${TMPDIR:-/tmp}/bureau-pr-state.XXXXXX")"
  jq --argjson git "$git_json" '.git = $git | .last_updated = (now | strftime("%Y-%m-%dT%H:%M:%SZ"))' "$STATE" >"$tmp"
  mv "$tmp" "$STATE"
}

git_state="$(read_git_state)"
[[ "$(jq -r '.enabled // false' <<<"$git_state")" == "true" ]] || die "no active worktree recorded in state.json"
WORKTREE="$(jq -r '.worktree_path' <<<"$git_state")"
BRANCH="$(jq -r '.branch' <<<"$git_state")"
BASE="$(jq -r '.base_branch' <<<"$git_state")"
RUN_SLUG="$(jq -r '.run_slug' <<<"$git_state")"

require_worktree() { [[ -d "$WORKTREE" ]] || die "worktree missing: $WORKTREE"; }

update_state() {
  git_state="$1"
  write_git_state "$git_state"
}

resolve_delivery() {
  require_worktree
  local policy private_policy metadata visibility fallback origin_url github_remote
  policy="$(jq -r '.delivery_policy // "auto"' <<<"$git_state")"
  private_policy="$(jq -r '.private_delivery // "github"' <<<"$git_state")"
  if [[ "$policy" == "local" ]]; then
    update_state "$(jq '.delivery_mode = "local" | .delivery_fallback_reason = "explicit local delivery policy"' <<<"$git_state")"
    return 1
  fi
  origin_url="$(git -C "$WORKTREE" remote get-url origin 2>/dev/null || true)"
  github_remote=0
  case "$origin_url" in *github.com[:/]*) github_remote=1 ;; esac
  if ! command -v gh >/dev/null 2>&1; then
    if [[ "$policy" == "github" || "$github_remote" -eq 1 || -n "$TARGET_GITHUB_REPO" ]]; then
      die "gh required to resolve a GitHub delivery target; use explicit --delivery local only when local delivery is intended"
    fi
    update_state "$(jq '.delivery_mode = "local" | .delivery_fallback_reason = "GitHub CLI unavailable"' <<<"$git_state")"
    return 1
  fi
  if [[ -n "$TARGET_GITHUB_REPO" ]]; then
    metadata="$(gh repo view "$TARGET_GITHUB_REPO" --json nameWithOwner,url,visibility 2>/dev/null)" || metadata=""
  else
    metadata="$(cd "$WORKTREE" && gh repo view --json nameWithOwner,url,visibility 2>/dev/null)" || metadata=""
  fi
  if [[ -z "$metadata" ]]; then
    if [[ "$policy" == "github" || "$github_remote" -eq 1 || -n "$TARGET_GITHUB_REPO" ]]; then
      die "could not resolve the GitHub repository; check gh auth and the origin remote, or explicitly choose local delivery"
    fi
    update_state "$(jq '.delivery_mode = "local" | .delivery_fallback_reason = "GitHub repository or authentication unavailable"' <<<"$git_state")"
    return 1
  fi
  visibility="$(jq -r '.visibility' <<<"$metadata")"
  if [[ "$policy" == "auto" && "$visibility" != "PUBLIC" && "$private_policy" != "github" ]]; then
    fallback="auto policy keeps $(printf '%s' "$visibility" | tr '[:upper:]' '[:lower:]') repositories on local delivery"
    update_state "$(jq --arg repo "$(jq -r '.nameWithOwner' <<<"$metadata")" --arg visibility "$visibility" --arg reason "$fallback" \
      '.delivery_mode = "local" | .github_repo = $repo | .github_visibility = $visibility | .delivery_fallback_reason = $reason' <<<"$git_state")"
    return 1
  fi
  update_state "$(jq --arg repo "$(jq -r '.nameWithOwner' <<<"$metadata")" --arg visibility "$visibility" \
    '.delivery_mode = "github" | .github_repo = $repo | .github_visibility = $visibility | .delivery_fallback_reason = null' <<<"$git_state")"
  return 0
}

require_github_delivery() {
  local mode
  mode="$(jq -r '.delivery_mode // "unresolved"' <<<"$git_state")"
  if [[ "$mode" == "unresolved" ]]; then
    resolve_delivery || die "delivery resolved to local; use run-worktree.sh merge for this run"
  elif [[ "$mode" != "github" ]]; then
    die "delivery mode is local; use run-worktree.sh merge for this run"
  fi
  need_cmd gh
}

# True (exit 0) when the branch carries any diff against its base — false for a branch
# that is empty or holds only the empty "chore: start Bureau run" kickoff commit(s). Diffs
# against the merge-base rather than the base tip, so a base that has moved on since the
# branch forked doesn't get misread as "this branch has real changes."
branch_has_real_changes() {
  local base_ref merge_base
  git -C "$WORKTREE" rev-parse --verify "origin/$BASE" >/dev/null 2>&1 \
    || git -C "$WORKTREE" fetch origin "$BASE" >/dev/null 2>&1 || true
  if git -C "$WORKTREE" rev-parse --verify "origin/$BASE" >/dev/null 2>&1; then
    base_ref="origin/$BASE"
  else
    base_ref="$BASE"
  fi
  merge_base="$(git -C "$WORKTREE" merge-base "$base_ref" HEAD 2>/dev/null)" || merge_base="$base_ref"
  ! git -C "$WORKTREE" diff --quiet "$merge_base" HEAD -- 2>/dev/null
}

# Explicit --link-only/--closes-issue (persisted as git_state.pr_link_mode) always wins.
# Absent that, infer from the branch content itself so a run that never remembers the flag
# still gets the right answer, and a planning run that later gains real commits self-corrects
# on its next render instead of staying stuck on whatever was true at `open` time.
resolve_link_mode() {
  local mode
  mode="$(jq -r '.pr_link_mode // "auto"' <<<"$git_state")"
  case "$mode" in
    link-only|close) printf '%s' "$mode"; return ;;
  esac
  if branch_has_real_changes; then
    printf 'close'
  else
    printf 'link-only'
  fi
}

# Read the live GitHub-computed closing-issue count for a PR. This is the only reliable check:
# `gh pr view --json closingIssuesReferences` has been observed returning a stale count
# immediately after a body edit, and grepping the rendered body misses GitHub's own
# keyword parser matching a closing keyword inside unrelated prose (e.g. "must not close #93"
# still parses as "close #93" — negation is not part of the grammar it matches).
graphql_closing_count() {
  local repo="$1" pr="$2" owner name
  owner="${repo%%/*}"
  name="${repo#*/}"
  gh api graphql \
    -f query='query($owner:String!,$name:String!,$pr:Int!){repository(owner:$owner,name:$name){pullRequest(number:$pr){closingIssuesReferences(first:5){totalCount}}}}' \
    -f owner="$owner" -f name="$name" -F pr="$pr" \
    --jq '.data.repository.pullRequest.closingIssuesReferences.totalCount'
}

# Fail loudly, right when the body is written, if link-only mode did not actually keep the
# PR from closing its issue — rather than trusting the phrasing and finding out at merge time.
# Fails closed (not open) when the GraphQL check itself can't be answered: an unverifiable
# safeguard is not a passed one, same discipline as the CodeRabbit gate's own fail-closed
# design (docs/github-delivery.md § CodeRabbit) — silence and safety are indistinguishable
# otherwise, and this check exists specifically to catch a silent auto-close.
verify_link_mode() {
  local repo="$1" pr="$2" link_mode="$3" count
  [[ "$link_mode" == "link-only" ]] || return 0
  count="$(graphql_closing_count "$repo" "$pr" 2>&1)" \
    || die "could not verify PR #$pr's closing-issue references via GitHub's GraphQL API — cannot confirm --link-only/inferred link-only actually kept the issue open, so refusing rather than assuming it did: $count"
  [[ "$count" =~ ^[0-9]+$ ]] || die "unexpected response verifying PR #$pr's closing-issue references via GraphQL: $count"
  [[ "$count" == "0" ]] || die "PR #$pr still has $count closing issue reference(s) per GitHub's GraphQL API despite --link-only/inferred link-only — render_body's phrasing is tripping the closing-keyword parser; fix the wording, don't trust how the body reads"
}

render_body() {
  local issue_number="$1" evidence="$2" output="$3" link_mode
  link_mode="$(resolve_link_mode)"
  {
    if [[ "$link_mode" == "link-only" ]]; then
      printf 'Planning artifacts for issue #%s\n\n' "$issue_number"
    else
      printf 'Fixes #%s\n\n' "$issue_number"
    fi
    printf '%s\n\n' "Bureau run: \`$RUN_SLUG\`"
    sed -n '1,$p' "$evidence"
  } >"$output"
}

cmd_open() {
  require_worktree
  [[ -n "$PR_TITLE" ]] || die "--title required for open"
  if ! resolve_delivery; then
    echo "Delivery resolved to local. Use run-worktree.sh merge at close-out."
    return 0
  fi

  mkdir -p "$RUN_DIR/github"
  local issue_json issue_number issue_url evidence body pr_json pr_number pr_url kickoff origin_repo head_ref target_repo
  if [[ -n "$ISSUE" ]]; then
    issue_json="$(gh issue view "$ISSUE" --repo "$(jq -r '.github_repo' <<<"$git_state")" --json number,url,title)" \
      || die "could not read linked issue: $ISSUE"
  else
    [[ -n "$ISSUE_TITLE" ]] || die "open requires --issue or --issue-title"
    [[ -f "$ISSUE_BODY_FILE" ]] || die "new issues require --issue-body-file with reproduction or acceptance criteria"
    issue_url="$(gh issue create --repo "$(jq -r '.github_repo' <<<"$git_state")" --title "$ISSUE_TITLE" --body-file "$ISSUE_BODY_FILE")" \
      || die "issue creation failed"
    issue_json="$(gh issue view "$issue_url" --repo "$(jq -r '.github_repo' <<<"$git_state")" --json number,url,title)"
  fi
  issue_number="$(jq -r '.number' <<<"$issue_json")"
  issue_url="$(jq -r '.url' <<<"$issue_json")"
  update_state "$(jq --argjson issue "$issue_number" --arg issue_url "$issue_url" \
    '.issue_number = $issue | .issue_url = $issue_url | .status = "issue_linked"' <<<"$git_state")"
  if [[ -n "$LINK_MODE" ]]; then
    update_state "$(jq --arg mode "$LINK_MODE" '.pr_link_mode = $mode' <<<"$git_state")"
  fi

  evidence="$RUN_DIR/github/evidence.md"
  body="$RUN_DIR/github/pr-body.md"
  if [[ ! -f "$evidence" ]]; then
    {
      printf '## Problem and intended result\n\n%s\n\n' "${SUMMARY:-Pending — replace before ready for review.}"
      printf '## Important architectural decisions\n\n- Pending — replace before ready for review.\n\n'
      printf '## Testing performed\n\n- Pending — replace before ready for review.\n\n'
      printf '## Screenshots\n\n- Pending — attach/link screenshots or replace with a specific not-applicable reason.\n\n'
      printf '## Risks\n\n- Pending — replace before ready for review.\n\n'
      printf '## Rollback\n\n- Pending — replace before ready for review.\n\n'
      printf '## Bureau cold review\n\n- Pending — review has not passed yet.\n\n'
      printf '## Objection resolution\n\n- None recorded yet.\n'
    } >"$evidence"
  fi
  render_body "$issue_number" "$evidence" "$body"

  git -C "$WORKTREE" rev-parse --verify "origin/$BASE" >/dev/null 2>&1 \
    || git -C "$WORKTREE" fetch origin "$BASE"
  if [[ "$(git -C "$WORKTREE" rev-list --count "origin/$BASE..HEAD")" == "0" ]]; then
    # [skip ci]: the draft PR opens on this empty commit, and a run of the target repo's
    # whole suite on no changes is minutes billed on a private repo for nothing (#165).
    kickoff="chore: start Bureau run $RUN_SLUG [skip ci]"
    git -C "$WORKTREE" commit --allow-empty -m "$kickoff"
  fi
  git -C "$WORKTREE" push -u origin "$BRANCH"
  update_state "$(jq '.status = "branch_pushed"' <<<"$git_state")"
  target_repo="$(jq -r '.github_repo' <<<"$git_state")"
  origin_repo="$(cd "$WORKTREE" && gh repo view --json nameWithOwner --jq '.nameWithOwner')"
  if [[ "$origin_repo" == "$target_repo" ]]; then
    head_ref="$BRANCH"
  else
    head_ref="$(printf '%s' "$origin_repo" | cut -d/ -f1):$BRANCH"
  fi
  # Bureau opens every PR as a draft, and CodeRabbit does not auto-review drafts, so a
  # target repo with no config gets its review silently skipped. WARN here rather than
  # writing the file: seeding it would dirty the worktree (cmd_merge requires it clean)
  # and land a path outside the run's declared scope. The merge gate fails closed on the
  # same condition, so this is an early notice, not the enforcement.
  if [[ -n "${WORKTREE:-}" && ! -f "$WORKTREE/.coderabbit.yaml" && ! -f "$WORKTREE/.coderabbit.yml" ]]; then
    echo "pr-delivery: WARNING $target_repo has no .coderabbit.yaml — CodeRabbit will SKIP this draft PR." >&2
    echo "pr-delivery:          Copy templates/coderabbit.yaml to the repo root and commit it," >&2
    echo "pr-delivery:          or coderabbit-gate.sh will block the merge." >&2
  fi
  pr_url="$(gh pr create --repo "$target_repo" --draft --base "$BASE" --head "$head_ref" --title "$PR_TITLE" --body-file "$body")" \
    || die "draft pull request creation failed"
  pr_json="$(gh pr view "$pr_url" --repo "$(jq -r '.github_repo' <<<"$git_state")" --json number,url,isDraft)"
  pr_number="$(jq -r '.number' <<<"$pr_json")"
  pr_url="$(jq -r '.url' <<<"$pr_json")"

  # Record the PR before verifying its link mode: the PR already exists on GitHub at this
  # point, so if verify_link_mode dies below, state.json must still know about it — otherwise
  # a later `refresh` fails with "run open first" against a PR that is sitting there orphaned.
  update_state "$(jq \
    --argjson issue "$issue_number" --arg issue_url "$issue_url" \
    --argjson pr "$pr_number" --arg pr_url "$pr_url" --arg evidence "$evidence" \
    '.issue_number = $issue | .issue_url = $issue_url | .pr_number = $pr | .pr_url = $pr_url |
     .pr_is_draft = true | .pr_evidence_path = $evidence | .status = "pull_request_open"' <<<"$git_state")"
  verify_link_mode "$target_repo" "$pr_number" "$(resolve_link_mode)"

  echo "Issue: $issue_url"
  echo "Draft PR: $pr_url"
  echo "Evidence: $evidence"
}

cmd_refresh() {
  require_worktree
  require_github_delivery
  local pr issue evidence body
  pr="$(jq -r '.pr_number // empty' <<<"$git_state")"
  issue="$(jq -r '.issue_number // empty' <<<"$git_state")"
  evidence="$(jq -r '.pr_evidence_path // empty' <<<"$git_state")"
  [[ -n "$pr" && -n "$issue" ]] || die "no pull request/issue recorded; run open first"
  [[ -f "$evidence" ]] || die "evidence file missing: $evidence"
  body="$RUN_DIR/github/pr-body.md"
  render_body "$issue" "$evidence" "$body"
  gh pr edit "$pr" --repo "$(jq -r '.github_repo' <<<"$git_state")" --body-file "$body" >/dev/null
  verify_link_mode "$(jq -r '.github_repo' <<<"$git_state")" "$pr" "$(resolve_link_mode)"
  git -C "$WORKTREE" push origin "$BRANCH"
  echo "Updated PR #$pr and pushed $BRANCH"
}

# Push during a run (#167). Without --gate, HEAD goes to refs/bureau-backup/<branch>: a ref
# outside refs/heads/, so the work is off this machine after every accepted prompt while GitHub
# starts no workflow, preview build or PR update for it. With --gate, HEAD also goes to the PR
# branch (fast-forward only), which runs the target's CI: right before an integration gate.
# `refresh` and `ready` publish to the PR branch too; they run at close-out.
cmd_push() {
  require_worktree
  require_github_delivery
  local head backup
  head="$(git -C "$WORKTREE" rev-parse HEAD)"
  backup="refs/bureau-backup/$BRANCH"
  if [[ "$GATE" -eq 1 ]]; then
    git -C "$WORKTREE" push origin "HEAD:refs/heads/$BRANCH"
  fi
  git -C "$WORKTREE" push --force origin "HEAD:$backup"
  update_state "$(jq --arg ref "$backup" --arg sha "$head" --argjson gate "$GATE" \
    '.backup_ref = $ref | .backup_sha = $sha
     | if $gate == 1 then .gate_pushed_sha = $sha else . end' <<<"$git_state")"
  if [[ "$GATE" -eq 1 ]]; then
    echo "Pushed $head to $BRANCH (its CI runs) and to $backup"
  else
    echo "Backed up $head to $backup (no CI)"
  fi
}

cmd_review() {
  require_worktree
  require_github_delivery
  [[ -f "$REVIEW_SUMMARY" ]] || die "--review-summary FILE required"
  case "$VERDICT" in accepted|changes-requested) ;; *) die "--verdict must be accepted or changes-requested" ;; esac
  local pr actor author review_url head_sha repo_name review_mode
  pr="$(jq -r '.pr_number // empty' <<<"$git_state")"
  repo_name="$(jq -r '.github_repo // empty' <<<"$git_state")"
  [[ -n "$pr" && -n "$repo_name" ]] || die "no pull request recorded; run open first"
  [[ -z "$(git -C "$WORKTREE" status --porcelain)" ]] || die "worktree has uncommitted changes"
  git -C "$WORKTREE" push origin "$BRANCH"
  actor="$(gh api user --jq '.login')"
  author="$(gh pr view "$pr" --repo "$repo_name" --json author --jq '.author.login')"
  review_mode="comment"
  if [[ "$actor" != "$author" ]]; then
    if [[ "$VERDICT" == "accepted" ]]; then
      gh pr review "$pr" --repo "$repo_name" --approve --body-file "$REVIEW_SUMMARY"
      review_mode="approval"
    else
      gh pr review "$pr" --repo "$repo_name" --request-changes --body-file "$REVIEW_SUMMARY"
      review_mode="changes-requested"
    fi
  else
    gh pr comment "$pr" --repo "$repo_name" --body-file "$REVIEW_SUMMARY" >/dev/null
  fi

  review_url="$(jq -r '.pr_url' <<<"$git_state")"
  update_state "$(jq --arg status "$VERDICT" --arg url "$review_url" --arg mode "$review_mode" \
    '.cold_review_status = $status | .cold_review_url = $url | .cold_review_mode = $mode' <<<"$git_state")"

  if [[ -n "$INLINE_COMMENTS" ]]; then
    [[ -f "$INLINE_COMMENTS" ]] || die "inline comments file missing: $INLINE_COMMENTS"
    jq -e 'type == "array" and all(.[]; (.path|type)=="string" and (.line|type)=="number" and (.body|type)=="string")' "$INLINE_COMMENTS" >/dev/null \
      || die "inline comments must be a JSON array of {path,line,body[,side]}"
    head_sha="$(git -C "$WORKTREE" rev-parse HEAD)"
    while IFS= read -r comment; do
      gh api "repos/$repo_name/pulls/$pr/comments" --method POST \
        -f body="$(jq -r '.body' <<<"$comment")" \
        -f commit_id="$head_sha" \
        -f path="$(jq -r '.path' <<<"$comment")" \
        -F line="$(jq -r '.line' <<<"$comment")" \
        -f side="$(jq -r '.side // "RIGHT"' <<<"$comment")" >/dev/null
    done < <(jq -c '.[]' "$INLINE_COMMENTS")
  fi

  echo "Recorded $VERDICT cold review on PR #$pr ($review_mode)"
}

cmd_ready() {
  require_worktree
  require_github_delivery
  local pr evidence
  pr="$(jq -r '.pr_number // empty' <<<"$git_state")"
  evidence="$(jq -r '.pr_evidence_path // empty' <<<"$git_state")"
  [[ "$(jq -r '.cold_review_status // empty' <<<"$git_state")" == "accepted" ]] \
    || die "cold review has not been accepted"
  [[ -f "$evidence" ]] || die "evidence file missing: $evidence"
  [[ -z "$(git -C "$WORKTREE" status --porcelain)" ]] || die "worktree has uncommitted changes"
  # Placeholder text is what the evidence template writes ("Pending —") plus TBD and TODO.
  # Angle brackets are not checked: the template writes none, and telling a placeholder
  # from literal `x<k>` syntax needs a markdown parser (issue #158).
  local lint_rc=0
  grep -Eq 'Pending —|(^|[^[:alnum:]_])(TBD|TODO)([^[:alnum:]_]|$)' "$evidence" || lint_rc=$?
  case "$lint_rc" in
    0) die "evidence still contains placeholder text; complete $evidence before ready" ;;
    1) ;;
    *) die "could not read $evidence to lint it for placeholder text" ;;
  esac
  cmd_refresh
  # refresh pushed HEAD. Wait until the PR shows it before marking ready: workflows the
  # ready_for_review event starts (merge-time checks a target keeps off drafts) run on the PR
  # head at that moment, and if it were still the previous commit, the merged head would carry
  # only its skipped draft runs, which merge's CI wait counts as passed (#167).
  local local_head pr_head tries=0
  local_head="$(git -C "$WORKTREE" rev-parse HEAD)"
  while :; do
    pr_head="$(gh pr view "$pr" --repo "$(jq -r '.github_repo' <<<"$git_state")" --json headRefOid \
      | jq -r '.headRefOid // empty')" || pr_head=""
    [[ "$pr_head" == "$local_head" ]] && break
    (( ++tries < ${BUREAU_READY_HEAD_TRIES:-12} )) \
      || die "PR #$pr head is ${pr_head:-unreadable}, not the published HEAD ${local_head:0:12}; not marking it ready"
    sleep "${BUREAU_READY_HEAD_POLL:-5}"
  done
  gh pr ready "$pr" --repo "$(jq -r '.github_repo' <<<"$git_state")" >/dev/null
  # ready_at (epoch seconds) starts merge's settle period: workflows the ready_for_review
  # event starts take a few seconds to register check runs (#165).
  update_state "$(jq --argjson at "$(date +%s)" \
    '.pr_is_draft = false | .status = "ready_for_review" | .ready_at = $at' <<<"$git_state")"
  echo "PR #$pr is ready for review"
}

cmd_coauthor() {
  require_worktree
  [[ "$CONFIRMED_HUMAN" -eq 1 ]] || die "--confirmed-human required; agents and nominal participants are not co-authors"
  [[ -n "$COAUTHOR_NAME" && -n "$COAUTHOR_EMAIL" ]] || die "--name and --email required"
  [[ "$COAUTHOR_EMAIL" == *@*.* ]] || die "co-author email does not look valid"
  local sha trailer
  sha="$(git -C "$WORKTREE" rev-parse "$COAUTHOR_COMMIT^{commit}" 2>/dev/null)" \
    || die "co-author commit not found: $COAUTHOR_COMMIT"
  git -C "$WORKTREE" merge-base --is-ancestor "$BASE" "$sha" \
    || die "co-author commit is not on the Bureau branch ancestry"
  git -C "$WORKTREE" merge-base --is-ancestor "$sha" HEAD \
    || die "co-author commit is not reachable from the Bureau branch"
  if git -C "$WORKTREE" merge-base --is-ancestor "$sha" "$BASE"; then
    die "co-author commit predates this Bureau branch"
  fi
  trailer="Co-authored-by: $COAUTHOR_NAME <$COAUTHOR_EMAIL>"
  git -C "$WORKTREE" show -s --format=%B "$sha" | grep -Fqx "$trailer" \
    || die "commit $sha does not contain the exact trailer: $trailer"
  update_state "$(jq --arg name "$COAUTHOR_NAME" --arg email "$COAUTHOR_EMAIL" --arg commit "$sha" \
    '.coauthors = ((.coauthors // []) + [{name:$name,email:$email,commit:$commit}] | unique_by([.email,.commit]))' <<<"$git_state")"
  echo "Recorded genuine co-author $COAUTHOR_NAME on $sha"
}

# Wait for CI on the pull request's head commit before merging (#165). `ready` and `merge`
# run back to back, and a target repo may keep merge-time checks off draft pushes so that
# they start only on ready_for_review; without this wait such a check would start after the
# merge, and on some targets a merge is a production deploy. Reads check runs (GitHub Actions
# and other apps), not legacy commit statuses. The latest run of each check name decides, so
# a draft run skipped by `if: !draft` is superseded by the run ready_for_review started.
# Skipped and neutral count as passed. Tunables, in seconds:
#   BUREAU_MERGE_CI_SETTLE  after `ready`, before the check list is trusted (default 30)
#   BUREAU_MERGE_CI_TIMEOUT for queued or running checks to finish (default 2700)
#   BUREAU_MERGE_CI_POLL    between reads (default 15)
wait_for_head_ci() {
  local repo="$1" sha="$2" settle timeout poll ready_at now start runs latest failed pending
  settle="${BUREAU_MERGE_CI_SETTLE:-30}"
  timeout="${BUREAU_MERGE_CI_TIMEOUT:-2700}"
  poll="${BUREAU_MERGE_CI_POLL:-15}"
  ready_at="$(jq -r '.ready_at // 0' <<<"$git_state")"
  now="$(date +%s)"
  if (( now < ready_at + settle )); then
    sleep $(( ready_at + settle - now ))
  fi
  start="$(date +%s)"
  while :; do
    # Every page: a failure past the first 100 check runs must still refuse the merge.
    # --slurp returns the pages as one array; a single object is read the same way.
    runs="$(gh api --paginate --slurp "repos/$repo/commits/$sha/check-runs?per_page=100")" \
      || die "could not read check runs for PR head $sha"
    latest="$(jq -c '[(if type == "array" then .[] else . end) | (.check_runs // [])[]]
        | group_by(.name) | map(max_by(.id))' <<<"$runs")" \
      || die "could not parse check runs for PR head $sha"
    failed="$(jq -r '[.[] | select(.status == "completed")
        | select(.conclusion as $c | ["success","skipped","neutral"] | index($c) | not)
        | "\(.name) (\(.conclusion))"] | join(", ")' <<<"$latest")"
    [[ -z "$failed" ]] || die "CI failed on PR head $sha: $failed"
    pending="$(jq -r '[.[] | select(.status != "completed") | .name] | join(", ")' <<<"$latest")"
    if [[ -z "$pending" ]]; then
      echo "CI passed on PR head $sha"
      return 0
    fi
    (( $(date +%s) - start < timeout )) \
      || die "CI still running on PR head $sha after ${timeout}s: $pending"
    sleep "$poll"
  done
}

cmd_merge() {
  require_worktree
  require_github_delivery
  case "$MERGE_METHOD" in merge|squash|rebase) ;; *) die "--merge-method must be merge, squash, or rebase" ;; esac
  local pr pr_json flag now head_sha
  pr="$(jq -r '.pr_number // empty' <<<"$git_state")"
  [[ -n "$pr" ]] || die "no pull request recorded; run open first"
  [[ "$(jq -r '.cold_review_status // empty' <<<"$git_state")" == "accepted" ]] \
    || die "cold review has not been accepted"
  [[ -z "$(git -C "$WORKTREE" status --porcelain)" ]] || die "worktree has uncommitted changes"
  pr_json="$(gh pr view "$pr" --repo "$(jq -r '.github_repo' <<<"$git_state")" --json isDraft,state,reviewDecision,mergeStateStatus,url,headRefOid)"
  [[ "$(jq -r '.state' <<<"$pr_json")" == "OPEN" ]] || die "PR #$pr is not open"
  [[ "$(jq -r '.isDraft' <<<"$pr_json")" == "false" ]] || die "PR #$pr is still a draft"
  [[ "$(jq -r '.reviewDecision // ""' <<<"$pr_json")" != "CHANGES_REQUESTED" ]] || die "PR #$pr has unresolved requested changes"
  # Between gates accepted prompts go only to the backup ref (#167), so the PR can lag the
  # worktree. Merge only the commit this run verified: the PR head must be the worktree HEAD.
  head_sha="$(jq -r '.headRefOid // empty' <<<"$pr_json")"
  [[ -n "$head_sha" ]] || die "could not read the head commit of PR #$pr"
  local local_head
  local_head="$(git -C "$WORKTREE" rev-parse HEAD)"
  [[ "$head_sha" == "$local_head" ]] \
    || die "PR #$pr head is ${head_sha:0:12} but the worktree HEAD is ${local_head:0:12}; publish it first (pr-delivery.sh push --gate, or refresh)"
  wait_for_head_ci "$(jq -r '.github_repo' <<<"$git_state")" "$head_sha"
  # CodeRabbit posts as an issue comment, never a formal review, so the
  # reviewDecision check above is structurally blind to it. Gate separately.
  # Opt a repo out with state.json#git.coderabbit_gate = "skip" (record why).
  if [[ "$(jq -r '.coderabbit_gate // ""' <<<"$git_state")" != "skip" ]]; then
    local cr_out cr_rc
    cr_out="$(bash "$(dirname "${BASH_SOURCE[0]}")/coderabbit-gate.sh" "$RUN_DIR" 2>&1)"; cr_rc=$?
    if [[ $cr_rc -ne 0 ]]; then
      printf '%s\n' "$cr_out" >&2
      die "CodeRabbit gate failed for PR #$pr — resolve the defects above, or set state.json#git.coderabbit_gate=\"skip\" with a logged reason"
    fi
    printf '%s\n' "$cr_out"
  fi
  flag="--$MERGE_METHOD"
  local -a merge_args=(--repo "$(jq -r '.github_repo' <<<"$git_state")" "$flag"
    --match-head-commit "$head_sha")
  # --match-head-commit: GitHub refuses the merge if the head moved after its CI was read.
  # A squash takes its default body from the commit subjects, which would carry the
  # kickoff's [skip ci] into the commit on the base branch and skip its push workflows (#165).
  if [[ "$MERGE_METHOD" == "squash" ]]; then
    local squash_body
    squash_body="$(git -C "$WORKTREE" log --reverse --format='* %s' "origin/$BASE..HEAD" \
      | grep -v '^\* chore: start Bureau run ' || true)"
    merge_args+=(--body "$squash_body")
  fi
  gh pr merge "$pr" "${merge_args[@]}"
  now="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  update_state "$(jq --arg now "$now" '.status = "merged" | .merged_at = $now | .pr_is_draft = false' <<<"$git_state")"
  # The merged commit is the worktree HEAD (checked above, bound by --match-head-commit), so
  # the backup ref holds nothing the base branch lacks. An abandoned run keeps its backup.
  local backup
  backup="$(jq -r '.backup_ref // empty' <<<"$git_state")"
  [[ -n "$backup" ]] || backup="refs/bureau-backup/$BRANCH"
  if git -C "$WORKTREE" ls-remote --exit-code origin "$backup" >/dev/null 2>&1; then
    git -C "$WORKTREE" push -q origin ":$backup" \
      || echo "pr-delivery: warning: merged, but could not delete $backup on origin" >&2
  fi
  echo "Merged PR #$pr through GitHub"
}

cmd_status() {
  local mode pr
  mode="$(jq -r '.delivery_mode // "unresolved"' <<<"$git_state")"
  if [[ "$mode" == "unresolved" ]]; then
    require_worktree
    resolve_delivery || true
    mode="$(jq -r '.delivery_mode' <<<"$git_state")"
  fi
  echo "Delivery mode: $mode"
  jq '{delivery_policy,private_delivery,delivery_mode,delivery_fallback_reason,github_repo,github_visibility,issue_number,issue_url,pr_number,pr_url,pr_is_draft,cold_review_status,cold_review_mode,coauthors,status}' <<<"$git_state"
  pr="$(jq -r '.pr_number // empty' <<<"$git_state")"
  if [[ "$mode" == "github" && -n "$pr" ]]; then
    gh pr view "$pr" --repo "$(jq -r '.github_repo' <<<"$git_state")" --json number,url,state,isDraft,reviewDecision,mergeStateStatus
    if [[ -d "$WORKTREE" ]]; then
      local link_mode closing_count repo_name
      link_mode="$(resolve_link_mode)"
      repo_name="$(jq -r '.github_repo' <<<"$git_state")"
      closing_count="$(graphql_closing_count "$repo_name" "$pr" 2>/dev/null)" || closing_count="unknown"
      echo "PR link mode: $link_mode (closingIssuesReferences via GraphQL: $closing_count — the authoritative check, not the rendered body)"
    fi
  fi
}

case "$CMD" in
  open) cmd_open ;;
  refresh) cmd_refresh ;;
  push) cmd_push ;;
  review) cmd_review ;;
  coauthor) cmd_coauthor ;;
  ready) cmd_ready ;;
  merge) cmd_merge ;;
  status) cmd_status ;;
  *) die "unknown subcommand: $CMD" ;;
esac
