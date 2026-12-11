load test_helper

FINDINGS_HELPER="${PR_REVIEW_FINDINGS_APPEND:-$HOME/.claude/scripts/pr-review-findings-append}"
URL265="https://github.com/roofstock/otto-leases-service/pull/265"
URL266="https://github.com/roofstock/otto-leases-service/pull/266"

setup() {
  if [ ! -x "$FINDINGS_HELPER" ]; then
    echo "FATAL: findings helper not installed/executable at $FINDINGS_HELPER" >&2
    return 1
  fi
  poll_setup
  export PR_REVIEW_FINDINGS_APPEND="$FINDINGS_HELPER"
  unset PR_REVIEW_RESULT_DIR
  export FINDINGS_REPO="$PR_REVIEW_FINDINGS_ROOT/roofstock/otto-leases-service"
  cat > "$PR_REVIEW_WORKTREE_SCRIPT" <<'WT'
#!/bin/bash
printf '%s\n' "$*" >> "${BATS_TEST_TMPDIR:?}/worktree-calls"
printf '%s\n' "${PR_REVIEW_WORKTREE_ROOT:-unset}" > "$BATS_TEST_TMPDIR/worktree-root"
if [ "$1" = setup ]; then
  mkdir -p "$BATS_TEST_TMPDIR/wt/$2-$3"
  echo "fetch noise" >&2
  echo "$BATS_TEST_TMPDIR/wt/$2-$3"
fi
WT
  export PR_REVIEW_RUN_SCRIPT="$BATS_TEST_TMPDIR/stub-run"
  cat > "$PR_REVIEW_RUN_SCRIPT" <<'RUN'
#!/bin/bash
printf '%s\n' "$*" >> "${BATS_TEST_TMPDIR:?}/run-calls"
printf 'PR_REVIEW_RUNTIME=%s\nPR_REVIEW_REPORT_USAGE=%s\nPR_REVIEW_RESULT_DIR=%s\nGH_TOKEN=%s\n' "${PR_REVIEW_RUNTIME:-unset}" "${PR_REVIEW_REPORT_USAGE:-unset}" "${PR_REVIEW_RESULT_DIR:-unset}" "${GH_TOKEN:-unset}" > "$BATS_TEST_TMPDIR/run-env"
status="Status: completed"
[ "$2" = "${STUB_FAIL_PR:-none}" ] && status="Status: error (codex exit=1)"
printf 'Reviewed-Commit: dc2354f0f3270e27d8b06cdd3801c1e7f6b69e28\n# PR #%s — %s\n\n%s\nREVIEW-BODY-%s\n' "$2" "$3" "$status" "$2" > "$PR_REVIEW_RESULT_DIR/$2.md"
mkdir -p "$PR_REVIEW_RESULT_DIR/$2.ctx"
: > "$PR_REVIEW_RESULT_DIR/$2.ctx/prefetch-ok"
printf 'dockwright run-once: codex account=corp primary_pct=12->15\nsome noise\nERR-TAIL-MARK-%s\ntokens used\n18 109\n' "$2" > "$PR_REVIEW_RESULT_DIR/$2.err"
RUN
  chmod +x "$PR_REVIEW_RUN_SCRIPT"
}

state_snapshot() {
  local f
  for f in held.json reviewed.json team-requests.json codex-reviewed.json last-run.epoch; do
    if [ -e "$PR_REVIEW_POLLER_STATE_DIR/$f" ]; then shasum "$PR_REVIEW_POLLER_STATE_DIR/$f"; else echo "absent $f"; fi
  done
  if [ -e "$PR_REVIEW_POLLER_LOCK_FILE" ]; then shasum "$PR_REVIEW_POLLER_LOCK_FILE"; else echo "absent lock"; fi
}

@test "codex-review: reviews the named PR into the findings log" {
  run "$SCRIPT_UNDER_TEST" codex-review "$URL265"
  [ "$status" -eq 0 ]
  grep -qxF "Runtime: codex" "$FINDINGS_REPO/265.log"
  grep -qxF "Commit: dc2354f0f3270e27d8b06cdd3801c1e7f6b69e28" "$FINDINGS_REPO/265.log"
  grep -qxF "Action: NONE — comparison" "$FINDINGS_REPO/265.log"
  grep -qxF "REVIEW-BODY-265" "$FINDINGS_REPO/265.log"
  [[ "$output" == *"$FINDINGS_REPO/265.log"* ]]
  [[ "$output" == *"dockwright run-once: codex account=corp primary_pct=12->15"* ]]
  [[ "$output" == *"tokens used: 18 109"* ]]
  [ "$(cat "$BATS_TEST_TMPDIR/run-calls")" = "$BATS_TEST_TMPDIR/wt/otto-leases-service-265 265 roofstock/otto-leases-service" ]
  [ "$(cat "$BATS_TEST_TMPDIR/worktree-calls")" = "$(printf '%s\n' "setup otto-leases-service 265 LRX-9992-branch dc2354f0f3270e27d8b06cdd3801c1e7f6b69e28" "cleanup otto-leases-service 265")" ]
}

@test "codex-review: uses its own worktree root and result dir" {
  run "$SCRIPT_UNDER_TEST" codex-review "$URL265"
  [ "$status" -eq 0 ]
  [ "$(cat "$BATS_TEST_TMPDIR/worktree-root")" = "$HOME/worktrees/pr-review-codex" ]
  grep -qxF "PR_REVIEW_RUNTIME=codex" "$BATS_TEST_TMPDIR/run-env"
  grep -qxF "PR_REVIEW_REPORT_USAGE=1" "$BATS_TEST_TMPDIR/run-env"
  grep -qxF "GH_TOKEN=gho_stub" "$BATS_TEST_TMPDIR/run-env"
  local dir
  dir=$(sed -n 's/^PR_REVIEW_RESULT_DIR=//p' "$BATS_TEST_TMPDIR/run-env")
  [ -n "$dir" ] && [ "$dir" != "unset" ] && [ "$dir" != "/tmp/pr-review" ]
  [ ! -e "$dir" ]
}

@test "codex-review: ignores a PR_REVIEW_RESULT_DIR from the environment" {
  mkdir -p "$BATS_TEST_TMPDIR/live-results"
  echo keep > "$BATS_TEST_TMPDIR/live-results/265.md"
  PR_REVIEW_RESULT_DIR="$BATS_TEST_TMPDIR/live-results" run "$SCRIPT_UNDER_TEST" codex-review "$URL265"
  [ "$status" -eq 0 ]
  [ "$(cat "$BATS_TEST_TMPDIR/live-results/265.md")" = "keep" ]
}

@test "codex-review: touches no state file" {
  echo '{"k":{"commit":"c","reason":"r"}}' > "$PR_REVIEW_POLLER_STATE_DIR/held.json"
  echo '{}' > "$PR_REVIEW_POLLER_STATE_DIR/codex-reviewed.json"
  local before
  before=$(state_snapshot)
  run "$SCRIPT_UNDER_TEST" codex-review "$URL265"
  [ "$status" -eq 0 ]
  [ "$(state_snapshot)" = "$before" ]
  [ ! -e "$BATS_TEST_TMPDIR/gh-writes" ]
  [ ! -e "$BATS_TEST_TMPDIR/claude-argv" ]
  ! grep -q '^run-once' "$BATS_TEST_TMPDIR/dockwright-calls" 2>/dev/null
}

@test "codex-review: runs while the lock is held" {
  echo $$ > "$PR_REVIEW_POLLER_LOCK_FILE"
  run "$SCRIPT_UNDER_TEST" codex-review "$URL265"
  [ "$status" -eq 0 ]
  [ "$(cat "$PR_REVIEW_POLLER_LOCK_FILE")" = "$$" ]
}

@test "codex-review: a closed PR is refused" {
  GH_STUB_PR_STATE=MERGED run "$SCRIPT_UNDER_TEST" codex-review "$URL265"
  [ "$status" -eq 1 ]
  [[ "$output" == *"roofstock/otto-leases-service#265"*"MERGED"* ]]
  [ ! -e "$BATS_TEST_TMPDIR/worktree-calls" ]
  [ ! -e "$BATS_TEST_TMPDIR/run-calls" ]
}

@test "codex-review: a failed review is reported, the next PR still runs" {
  STUB_FAIL_PR=265 run "$SCRIPT_UNDER_TEST" codex-review "$URL265" "$URL266"
  [ "$status" -eq 1 ]
  [ ! -e "$FINDINGS_REPO/265.log" ]
  [[ "$output" == *"Status: error (codex exit=1)"* ]]
  [[ "$output" == *"ERR-TAIL-MARK-265"* ]]
  grep -qxF "REVIEW-BODY-266" "$FINDINGS_REPO/266.log"
  grep -qxF "cleanup otto-leases-service 265" "$BATS_TEST_TMPDIR/worktree-calls"
}

@test "codex-review: a failed worktree setup is reported, the next PR still runs" {
  cat > "$PR_REVIEW_WORKTREE_SCRIPT" <<'WT'
#!/bin/bash
[ "$1" = setup ] && [ "$3" = 265 ] && { echo "setup boom" >&2; exit 1; }
[ "$1" = setup ] && { mkdir -p "$BATS_TEST_TMPDIR/wt/$2-$3"; echo "$BATS_TEST_TMPDIR/wt/$2-$3"; }
exit 0
WT
  run "$SCRIPT_UNDER_TEST" codex-review "$URL265" "$URL266"
  [ "$status" -eq 1 ]
  [ ! -e "$FINDINGS_REPO/265.log" ]
  [ -s "$FINDINGS_REPO/266.log" ]
}

@test "codex-review: a missing Jira token does not stop the review" {
  rm "$HOME/.claude/secrets/mcp.env"
  run "$SCRIPT_UNDER_TEST" codex-review "$URL265"
  [ "$status" -eq 0 ]
  [ -s "$FINDINGS_REPO/265.log" ]
}

@test "codex-review: no URL is a usage error" {
  run "$SCRIPT_UNDER_TEST" codex-review
  [ "$status" -eq 2 ]
  run "$SCRIPT_UNDER_TEST" codex-review not-a-url
  [ "$status" -eq 2 ]
}

@test "codex-review: a gh that writes a hint to stderr still gives a readable PR" {
  mv "$BATS_TEST_TMPDIR/bin/gh" "$BATS_TEST_TMPDIR/bin/gh-real"
  cat > "$BATS_TEST_TMPDIR/bin/gh" <<'GH'
#!/bin/bash
[ "$1 $2" = "pr view" ] && echo "hint: a line gh prints beside its JSON" >&2
exec "$(dirname "$0")/gh-real" "$@"
GH
  chmod +x "$BATS_TEST_TMPDIR/bin/gh"
  run "$SCRIPT_UNDER_TEST" codex-review "$URL265"
  [ "$status" -eq 0 ]
  [ -s "$FINDINGS_REPO/265.log" ]
}

@test "codex-review: a failed gh read names gh's error" {
  mv "$BATS_TEST_TMPDIR/bin/gh" "$BATS_TEST_TMPDIR/bin/gh-real"
  cat > "$BATS_TEST_TMPDIR/bin/gh" <<'GH'
#!/bin/bash
[ "$1 $2" = "pr view" ] && { echo "GH-BOOM" >&2; exit 1; }
exec "$(dirname "$0")/gh-real" "$@"
GH
  chmod +x "$BATS_TEST_TMPDIR/bin/gh"
  run "$SCRIPT_UNDER_TEST" codex-review "$URL265"
  [ "$status" -eq 1 ]
  [[ "$output" == *"gh pr view failed"*"GH-BOOM"* ]]
}
