load test_helper

URL="https://github.com/roofstock/otto-leases-service/pull/265"
KEY="roofstock/otto-leases-service#265"

setup() {
  poll_setup
  unset GH_TOKEN
  export GH_HINT=
  REQUEST="$PR_REVIEW_POLLER_STATE_DIR/requested.d/roofstock__otto-leases-service__265.json"
  mv "$BATS_TEST_TMPDIR/bin/gh" "$BATS_TEST_TMPDIR/bin/gh-stub"
  cat > "$BATS_TEST_TMPDIR/bin/gh" <<'GH'
#!/bin/bash
case "$*" in
  ${GH_FAIL_CALL:-__no_matching_call__})
    printf '%s\n' 'GitHub response body'
    printf '%s\n' 'GH-BOOM' >&2
    exit 1 ;;
esac
if [ -n "$GH_HINT" ] && { [ "$1 $2" != "auth token" ] || [ -z "${GH_QUIET_AUTH:-}" ]; }; then
  printf '%s\n' 'hint: try gh event listen' >&2
fi
if [ "$1 $2" != "auth token" ] && [ "${GH_TOKEN:-}" != gho_stub ]; then
  printf '%s\n' 'invalid token' >&2
  exit 1
fi
exec "$(dirname "$0")/gh-stub" "$@"
GH
  printf '#!/bin/bash\nprintf "%%s\\n" "- 0 com.kezoo.pr-review-poller"\n' > "$BATS_TEST_TMPDIR/bin/launchctl"
  chmod +x "$BATS_TEST_TMPDIR/bin/gh" "$BATS_TEST_TMPDIR/bin/launchctl"
  git -C "$PR_REVIEW_POLLER_WORK_CWD" init -q
  git -C "$PR_REVIEW_POLLER_WORK_CWD" remote add origin git@github-work:roofstock/otto-leases-service.git
}

poller() {
  run /bin/bash "$SCRIPT_UNDER_TEST" "$@"
}

seed_due_team() {
  touch "$BATS_TEST_TMPDIR/posted"
  jq -n --arg k "$KEY" --arg url "$URL" '{($k): {pr_url: $url, since: "2026-01-01T00:00:00Z", teams: ["otto-leases-service-co"]}}' > "$PR_REVIEW_POLLER_STATE_DIR/team-requests.json"
}

@test "request queues a PR with a gh hint on stderr" {
  export GH_HINT=1 GH_QUIET_AUTH=1
  poller request "$URL"
  [ "$status" -eq 0 ]
  [[ "$output" == *"queued $KEY"* ]]
  [ "$(jq -r .pr_url "$REQUEST")" = "$URL" ]
}

@test "request uses the auth token with a gh hint on stderr" {
  export GH_HINT=1
  poller request "$URL"
  [ "$status" -eq 0 ]
  [ "$(jq -r .pr_url "$REQUEST")" = "$URL" ]
}

@test "run admits a queued PR with gh hints beside search, PR, membership and commit data" {
  export GH_HINT=1 GH_QUIET_AUTH=1 GH_STUB_REQUESTED='[]'
  mkdir -p "$(dirname "$REQUEST")"
  jq -n --arg url "$URL" '{pr_url: $url, requested_at: "2026-01-01T00:00:00Z"}' > "$REQUEST"
  write_claude_stub writes
  poller run --force --min-commit-age 10m
  [ "$status" -eq 0 ]
  [[ "$output" == *"launching 1 reviewer"* ]]
  grep -Fq 'head=dc2354f0f3270e27d8b06cdd3801c1e7f6b69e28' "$RUN_ALL_INPUT"
}

@test "a due team is re-requested with gh hints beside the PR, members, timeline and response" {
  seed_due_team
  export GH_HINT=1 GH_STUB_REQUESTED='[]'
  write_claude_stub writes
  poller run --force
  [ "$status" -eq 0 ]
  [[ "$output" == *"re-requested review from team otto-leases-service-co on $KEY"* ]]
  [[ "$output" != *"failed"* ]]
  [ "$(jq -c . "$PR_REVIEW_POLLER_STATE_DIR/team-requests.json")" = '{}' ]
}

@test "prune uses the auth token with a gh hint on stderr" {
  export GH_HINT=1 GH_STUB_PR_STATE=MERGED
  local finding="$PR_REVIEW_FINDINGS_ROOT/roofstock/otto-leases-service/265.log"
  mkdir -p "$(dirname "$finding")"
  touch "$finding"
  poller prune
  [ "$status" -eq 0 ]
  [[ "$output" == *"deleted=1, kept=0, gh-errors=0"* ]]
  [ ! -f "$finding" ]
}

@test "codex-review can read PR state with gh hints beside the auth token and PR data" {
  export GH_HINT=1 GH_STUB_PR_STATE=CLOSED
  poller codex-review "$URL"
  [ "$status" -eq 1 ]
  [[ "$output" == *"not reviewed: $KEY is CLOSED"* ]]
}

assert_gh_error() {
  local diagnostic="$1"
  shift
  local GH_FAIL_CALL="$1"
  export GH_FAIL_CALL
  shift
  poller "$@"
  [[ "$output" == *"$diagnostic"*'GitHub response body'*'GH-BOOM'* ]]
}

@test "all four commands preserve gh auth failure diagnostics" {
  local command
  for command in prune run request codex-review; do
    case "$command" in
      prune|run) assert_gh_error "could not get gh token" 'auth token *' "$command" ;;
      request|codex-review) assert_gh_error "could not get gh token" 'auth token *' "$command" "$URL" ;;
    esac
  done
}

@test "request preserves gh PR read failure diagnostics" {
  assert_gh_error "gh pr view failed" 'pr view *' request "$URL"
  [ "$status" -eq 1 ]
  [ ! -f "$REQUEST" ]
}

@test "run preserves gh search and PR admission failure diagnostics" {
  write_claude_stub writes
  assert_gh_error "gh search failed" 'search prs --review-requested=*' run --force
  assert_gh_error "gh search failed" 'search prs --reviewed-by=*' run --force
  assert_gh_error "gh pr view failed" 'pr view * --json state,reviews,*' run --force
  assert_gh_error "head commit lookup failed" 'api repos/*/commits/*' run --force
}

@test "run preserves gh failure diagnostics when restoring a team request" {
  seed_due_team
  export GH_STUB_REQUESTED='[]'
  write_claude_stub writes
  assert_gh_error "could not read review requests" 'pr view * --json state,author,*' run --force
  assert_gh_error "could not read the timeline" 'api repos/*/issues/*/timeline*' run --force
  assert_gh_error "re-request of team otto-leases-service-co on $KEY failed" 'api repos/*/pulls/*/requested_reviewers *' run --force
  [ "$(jq --arg k "$KEY" 'has($k)' "$PR_REVIEW_POLLER_STATE_DIR/team-requests.json")" = true ]
}
