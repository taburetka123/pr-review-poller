load test_helper

FINDINGS_HELPER="${PR_REVIEW_FINDINGS_APPEND:-$HOME/.claude/scripts/pr-review-findings-append}"
HEAD_OID="dc2354f0f3270e27d8b06cdd3801c1e7f6b69e28"
KEY="roofstock/otto-leases-service#265"

setup() {
  if [ ! -x "$FINDINGS_HELPER" ]; then
    echo "FATAL: findings helper not installed/executable at $FINDINGS_HELPER" >&2
    return 1
  fi
  poll_setup
  export PR_REVIEW_FINDINGS_APPEND="$FINDINGS_HELPER"
  export STUB_HEADLESS=codex
  export FINDINGS_LOG="$PR_REVIEW_FINDINGS_ROOT/roofstock/otto-leases-service/265.log"
  export CODEX_REVIEWED="$PR_REVIEW_POLLER_STATE_DIR/codex-reviewed.json"
  export PR_REVIEW_SKILLS_DIR="$BATS_TEST_TMPDIR/skills"
  mkdir -p "$PR_REVIEW_SKILLS_DIR/kezoo-review-prs"
  echo "TRIAGE-PREAMBLE-MARK" > "$PR_REVIEW_SKILLS_DIR/kezoo-review-prs/codex-preamble.md"
  echo "TRIAGE-SKILL-MARK" > "$PR_REVIEW_SKILLS_DIR/kezoo-review-prs/SKILL.md"
  write_claude_stub writes
  cat > "$PR_REVIEW_RUN_ALL" <<'RA'
#!/bin/bash
printf '%s\n' "${PR_REVIEW_RUNTIME:-unset}" > "${BATS_TEST_TMPDIR:?}/run-all-runtime"
mkdir -p "${PR_REVIEW_RESULT_DIR:?}"
tee -a "${RUN_ALL_INPUT:?}" | while IFS=$'\t' read -r repo pr branch slug head since; do
  [ -z "$pr" ] && continue
  printf 'Reviewed-Commit: %s\n# PR #%s — %s\n\n%s\nREVIEW-BODY-MARK\n' "${STUB_REVIEWED_COMMIT:-${head#head=}}" "$pr" "$slug" "${STUB_RESULT_STATUS:-Status: completed}" > "$PR_REVIEW_RESULT_DIR/$pr.md"
  mkdir -p "$PR_REVIEW_RESULT_DIR/$pr.ctx"
  [ -n "${STUB_NO_MARKER:-}" ] || : > "$PR_REVIEW_RESULT_DIR/$pr.ctx/prefetch-ok"
  echo "${STUB_ERR_TEXT:-quiet}" > "$PR_REVIEW_RESULT_DIR/$pr.err"
done
echo "pr-review-run-all: completed"
RA
  chmod +x "$PR_REVIEW_RUN_ALL"
}

tick() {
  run "$SCRIPT_UNDER_TEST" run --force --min-commit-age 0 "$@"
}

assert_nothing_posted() {
  [ ! -e "$BATS_TEST_TMPDIR/gh-writes" ]
  [ ! -e "$BATS_TEST_TMPDIR/claude-argv" ]
  [ ! -e "$BATS_TEST_TMPDIR/codex-triage-ran" ]
  ! grep -q '^run-once' "$BATS_TEST_TMPDIR/dockwright-calls"
}

assert_quiet_tick_saved() {
  [ "$status" -eq 0 ]
  assert_nothing_posted
  grep -qxF "Runtime: codex" "$FINDINGS_LOG"
  grep -qxF "Commit: $HEAD_OID" "$FINDINGS_LOG"
  grep -qxF "Action: NONE — Codex, posting off" "$FINDINGS_LOG"
  grep -qxF "REVIEW-BODY-MARK" "$FINDINGS_LOG"
  [[ "$output" == *"poll done (codex, nothing posted)"* ]]
}

codex_entries() {
  if [ -f "$FINDINGS_LOG" ]; then grep -cxF "Runtime: codex" "$FINDINGS_LOG" || true; else echo 0; fi
}

@test "codex tick: quiet by default — saves the review, posts nothing" {
  tick
  assert_quiet_tick_saved
  ! grep -q '^Reviewed-Commit:' "$FINDINGS_LOG"
  [ "$(jq -c . "$CODEX_REVIEWED")" = "{\"$KEY\":\"$HEAD_OID\"}" ]
  [ "$(jq -r --arg k "$KEY" '.[$k] // "gone"' "$PR_REVIEW_POLLER_STATE_DIR/held.json")" = "gone" ]
  [ -s "$PR_REVIEW_POLLER_STATE_DIR/last-run.epoch" ]
  [ ! -e "$PR_REVIEW_RESULT_DIR/265.md" ]
  [ ! -e "$PR_REVIEW_RESULT_DIR/265.ctx" ]
  [ ! -e "$PR_REVIEW_RESULT_DIR/265.err" ]
  [ "$(cat "$BATS_TEST_TMPDIR/run-all-runtime")" = "codex" ]
}

@test "codex tick: a second tick on the same head skips the PR" {
  tick
  [ "$status" -eq 0 ]
  tick
  [ "$status" -eq 0 ]
  [[ "$output" == *"skip #265 (roofstock/otto-leases-service): codex-reviewed at HEAD dc2354f"* ]]
  [ "$(wc -l < "$RUN_ALL_INPUT" | tr -d ' ')" = 1 ]
  [ "$(codex_entries)" = 1 ]
}

@test "codex tick: a review saved without codex-reviewed.json is reviewed again" {
  tick
  [ "$status" -eq 0 ]
  rm "$CODEX_REVIEWED"
  tick
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$RUN_ALL_INPUT" | tr -d ' ')" = 2 ]
  [ "$(codex_entries)" = 2 ]
}

@test "codex tick: CODEX_POST from the environment does not post" {
  CODEX_POST=1 tick
  assert_quiet_tick_saved
}

@test "codex tick: CODEX_POST=true in config.env does not post" {
  echo 'CODEX_POST=true' >> "$PR_REVIEW_POLLER_CONFIG"
  tick
  assert_quiet_tick_saved
}

@test "codex tick: --post does not post" {
  tick --post
  assert_quiet_tick_saved
}

@test "codex tick: a reviewer error fails the tick and saves nothing" {
  export STUB_RESULT_STATUS="Status: error (codex exit=1)" STUB_ERR_TEXT="ERR-TAIL-MARK"
  tick
  [ "$status" -eq 1 ]
  [[ "$output" == *"poll FAILED — codex: 1 review(s) not saved"* ]]
  [[ "$output" == *"Status: error (codex exit=1)"* ]]
  [[ "$output" == *"ERR-TAIL-MARK"* ]]
  [[ "$output" != *"poll done"* ]]
  [ "$(codex_entries)" = 0 ]
  [ ! -e "$CODEX_REVIEWED" ]
  [ ! -e "$PR_REVIEW_POLLER_STATE_DIR/last-run.epoch" ]
  [ "$(jq -r --arg k "$KEY" '.[$k] // "gone"' "$PR_REVIEW_POLLER_STATE_DIR/held.json")" = "gone" ]
  [ ! -e "$PR_REVIEW_RESULT_DIR/265.err" ]
  assert_nothing_posted
}

@test "codex tick: a result whose body only quotes Status: completed is not saved" {
  export STUB_RESULT_STATUS=$'Status: error (codex exit=1)\nStatus: completed'
  tick
  [ "$status" -eq 1 ]
  [ "$(codex_entries)" = 0 ]
  [ ! -e "$CODEX_REVIEWED" ]
}

@test "codex tick: a missing result file fails the tick" {
  cat > "$PR_REVIEW_RUN_ALL" <<'RA'
#!/bin/bash
cat > /dev/null
RA
  tick
  [ "$status" -eq 1 ]
  [[ "$output" == *"poll FAILED — codex: 1 review(s) not saved"* ]]
  [ ! -e "$CODEX_REVIEWED" ]
}

@test "codex tick: a failed findings append fails the tick and remembers nothing" {
  printf '#!/bin/bash\nexit 2\n' > "$BATS_TEST_TMPDIR/failing-append"
  chmod +x "$BATS_TEST_TMPDIR/failing-append"
  PR_REVIEW_FINDINGS_APPEND="$BATS_TEST_TMPDIR/failing-append" tick
  [ "$status" -eq 1 ]
  [[ "$output" == *"poll FAILED — codex: 1 review(s) not saved"* ]]
  [ ! -e "$CODEX_REVIEWED" ]
}

@test "codex tick: a tree-drift result is saved but not remembered" {
  export STUB_REVIEWED_COMMIT="unknown (HEAD moved aaaaaaa -> bbbbbbb)"
  tick
  [ "$status" -eq 0 ]
  [ "$(codex_entries)" = 1 ]
  grep -qxF "Commit: unknown (HEAD moved aaaaaaa -> bbbbbbb)" "$FINDINGS_LOG"
  [ "$(jq -r --arg k "$KEY" '.[$k] // "gone"' "$CODEX_REVIEWED" 2>/dev/null || echo gone)" = "gone" ]
}

@test "codex tick: --verify with CODEX_POST=1 runs no triage and remembers nothing" {
  echo 'CODEX_POST=1' >> "$PR_REVIEW_POLLER_CONFIG"
  run "$SCRIPT_UNDER_TEST" run --verify --min-commit-age 0
  [ "$status" -eq 0 ]
  assert_nothing_posted
  [ "$(codex_entries)" = 1 ]
  [ ! -e "$CODEX_REVIEWED" ]
  echo 'REVIEW_FREQUENCY="2h"' > "$PR_REVIEW_POLLER_CONFIG"
  tick
  [ "$status" -eq 0 ]
  [ "$(wc -l < "$RUN_ALL_INPUT" | tr -d ' ')" = 2 ]
}

@test "codex tick: a quiet tick keeps the request file" {
  mkdir -p "$PR_REVIEW_POLLER_STATE_DIR/requested.d"
  local req="$PR_REVIEW_POLLER_STATE_DIR/requested.d/roofstock__otto-leases-service__265.json"
  jq -n '{pr_url: "https://github.com/roofstock/otto-leases-service/pull/265", requested_at: "2026-01-01T00:00:00Z"}' > "$req"
  tick
  [ "$status" -eq 0 ]
  [ "$(ls "$PR_REVIEW_POLLER_STATE_DIR/requested.d" | wc -l | tr -d ' ')" = 1 ]
}

@test "codex tick: the team re-request is not sent" {
  touch "$BATS_TEST_TMPDIR/posted"
  jq -n '{"roofstock/otto-leases-service#265": {teams: ["otto-leases-service-co"], since: "2026-01-01T00:00:00Z", pr_url: "https://github.com/roofstock/otto-leases-service/pull/265"}}' > "$PR_REVIEW_POLLER_STATE_DIR/team-requests.json"
  tick
  [ "$status" -eq 0 ]
  [ ! -e "$BATS_TEST_TMPDIR/gh-writes" ]
  [[ "$output" == *"would re-request review from team otto-leases-service-co"* ]]
}

write_triage_script() {
  export STUB_RUN_ONCE_SCRIPT="$BATS_TEST_TMPDIR/run-once-body"
  cat > "$STUB_RUN_ONCE_SCRIPT" <<'BODY'
printf '%s\n' "$PWD" > "$BATS_TEST_TMPDIR/run-once-cwd"
printf 'GH_TOKEN=%s\n' "${GH_TOKEN:-unset}" > "$BATS_TEST_TMPDIR/run-once-env"
touch "$BATS_TEST_TMPDIR/posted"
mkdir -p "$PR_REVIEW_FINDINGS_ROOT/roofstock/otto-leases-service"
printf '=== stub ===\nAction: POST 1 comments\n' >> "$PR_REVIEW_FINDINGS_ROOT/roofstock/otto-leases-service/265.log"
BODY
}

@test "codex tick: CODEX_POST=1 runs the triage through run-once" {
  echo 'CODEX_POST=1' >> "$PR_REVIEW_POLLER_CONFIG"
  write_triage_script
  tick
  [ "$status" -eq 0 ]
  [ "$(grep -c '^run-once' "$BATS_TEST_TMPDIR/dockwright-calls")" = 1 ]
  local want
  want=$(printf '%s\n' run-once --runtime codex --model "$STUB_REVIEW_MODEL" --effort medium --tools post --bind-cwd \
    --system-file "$BATS_TEST_TMPDIR/role home/GenericWorker/role.lane.md" \
    --add-dir "$PR_REVIEW_POLLER_STATE_DIR" --add-dir "$PR_REVIEW_FINDINGS_ROOT" --add-dir "$PR_REVIEW_RESULT_DIR" \
    --timeout 1800)
  [ "$(cat "$BATS_TEST_TMPDIR/run-once-argv")" = "$want" ]
  [ "$(sed -n 1p "$BATS_TEST_TMPDIR/run-once-stdin")" = "TRIAGE-PREAMBLE-MARK" ]
  [ "$(sed -n 2p "$BATS_TEST_TMPDIR/run-once-stdin")" = "TRIAGE-SKILL-MARK" ]
  [ "$(tail -n 1 "$BATS_TEST_TMPDIR/run-once-stdin")" = "Arguments: --auto --min-commit-age 0 --post --reviews-pre-run https://github.com/roofstock/otto-leases-service/pull/265" ]
  [ "$(cat "$BATS_TEST_TMPDIR/run-once-cwd")" = "$PR_REVIEW_POLLER_WORK_CWD" ]
  [ ! -e "$BATS_TEST_TMPDIR/claude-argv" ]
  grep -qxF -- "team_reviewers[]=otto-leases-service-co" "$BATS_TEST_TMPDIR/gh-writes"
  [ ! -e "$CODEX_REVIEWED" ]
  [[ "$output" == *"poll done"* ]]
  [[ "$output" != *"nothing posted"* ]]
}

@test "codex tick: a failed Codex triage fails the tick" {
  echo 'CODEX_POST=1' >> "$PR_REVIEW_POLLER_CONFIG"
  write_triage_script
  STUB_RUN_ONCE_RC=1 tick
  [ "$status" -eq 1 ]
  [[ "$output" == *"poll FAILED — codex triage exited rc=1"* ]]
}

@test "codex tick: a missing triage preamble fails the tick before the triage" {
  echo 'CODEX_POST=1' >> "$PR_REVIEW_POLLER_CONFIG"
  rm "$PR_REVIEW_SKILLS_DIR/kezoo-review-prs/codex-preamble.md"
  tick
  [ "$status" -eq 1 ]
  [[ "$output" == *"poll FAILED"*"codex-preamble.md"* ]]
  [ ! -e "$BATS_TEST_TMPDIR/codex-triage-ran" ]
  [ "$(jq -r --arg k "$KEY" '.[$k] // "gone"' "$PR_REVIEW_POLLER_STATE_DIR/held.json")" = "gone" ]
}

assert_no_model_started() {
  [ "$status" -eq 1 ]
  [[ "$output" == *"poll FAILED — runtime"* ]]
  [ ! -e "$RUN_ALL_INPUT" ]
  [ ! -e "$BATS_TEST_TMPDIR/claude-argv" ]
  ! grep -q '^run-once' "$BATS_TEST_TMPDIR/dockwright-calls"
}

@test "tick: an unknown runtime fails the tick before any model" {
  STUB_HEADLESS=gemini tick
  assert_no_model_started
}

@test "tick: a failed dockwright runtime fails the tick before any model" {
  STUB_RUNTIME_RC=1 tick
  assert_no_model_started
}

@test "tick: the pr-review job key picks the CLI" {
  STUB_JOB=codex STUB_HEADLESS=claude tick
  assert_quiet_tick_saved
  grep -qx 'runtime --job pr-review' "$BATS_TEST_TMPDIR/dockwright-calls"
  ! grep -qx 'runtime' "$BATS_TEST_TMPDIR/dockwright-calls"
}

@test "tick: a dockwright without --job falls back to the headless= line" {
  STUB_JOB_RC=2 STUB_HEADLESS=codex tick
  assert_quiet_tick_saved
  grep -qx 'runtime --job pr-review' "$BATS_TEST_TMPDIR/dockwright-calls"
  grep -qx 'runtime' "$BATS_TEST_TMPDIR/dockwright-calls"
}

@test "tick: a failed --job call fails the tick before any model" {
  STUB_JOB_RC=1 STUB_HEADLESS=codex tick
  assert_no_model_started
  [[ "$output" == *"[runtime.jobs] pr-review"* ]]
  ! grep -qx 'runtime' "$BATS_TEST_TMPDIR/dockwright-calls"
}

@test "tick: an unknown --job answer fails the tick before any model" {
  STUB_JOB=gemini STUB_HEADLESS=codex tick
  assert_no_model_started
}

@test "tick: an unknown headless= line behind the fallback fails the tick before any model" {
  STUB_JOB_RC=2 STUB_HEADLESS=gemini tick
  assert_no_model_started
}

@test "tick: --runtime wins over the config" {
  STUB_HEADLESS=claude tick --runtime codex
  assert_quiet_tick_saved
  run "$SCRIPT_UNDER_TEST" run --runtime gemini
  [ "$status" -eq 2 ]
}

@test "tick: --head with codex refuses" {
  write_osascript_shim
  run "$SCRIPT_UNDER_TEST" run --head
  [ "$status" -eq 2 ]
  [ ! -s "$BATS_TEST_TMPDIR/osa-script" ]
}

@test "claude tick: the triage argv is unchanged" {
  mkdir "$CODEX_REVIEWED"
  chmod 000 "$CODEX_REVIEWED"
  STUB_HEADLESS=claude tick
  chmod 755 "$CODEX_REVIEWED"
  [ "$status" -eq 0 ]
  [ "$(cat "$BATS_TEST_TMPDIR/run-all-runtime")" = "claude" ]
  [ "$(grep -c '^--CALL--$' "$BATS_TEST_TMPDIR/claude-argv")" = 1 ]
  [ "$(sed '/^--CALL--$/d' "$BATS_TEST_TMPDIR/claude-argv")" = "$(printf '%s\n' --model "$STUB_REVIEW_MODEL" --effort medium --setting-sources user --mcp-config "$STUB_MCP_JSON" -p "/kezoo-review-prs --auto --min-commit-age 0 --post --reviews-pre-run https://github.com/roofstock/otto-leases-service/pull/265")" ]
  [ -z "$(ls -A "$CODEX_REVIEWED")" ]
  [[ "$output" == *"poll done"* ]]
  [[ "$output" != *"codex"* ]]
}

@test "status: prints the runtime and the Codex posting state" {
  run "$SCRIPT_UNDER_TEST" status
  [[ "$output" == *"runtime:"*"codex"* ]]
  [[ "$output" == *"codex posting:"*"off"* ]]
  echo 'CODEX_POST=1' >> "$PR_REVIEW_POLLER_CONFIG"
  run "$SCRIPT_UNDER_TEST" status
  [[ "$output" == *"codex posting:"*"on"* ]]
  STUB_RUNTIME_RC=1 run "$SCRIPT_UNDER_TEST" status
  [[ "$output" == *"runtime:"*"unknown"* ]]
}

@test "codex tick: only the bare line CODEX_POST=1 turns posting on" {
  local line
  for line in 'CODEX_POST="1"' 'CODEX_POST=$FOO' ': ${CODEX_POST:=1}' 'export CODEX_POST=1' ' CODEX_POST=1' '# CODEX_POST=1' \
      $'CODEX_POST=1\nCODEX_POST=0' $'CODEX_POST=1\nunset CODEX_POST' $'if false; then\nCODEX_POST=1\nfi'; do
    printf 'REVIEW_FREQUENCY="2h"\n%s\n' "$line" > "$PR_REVIEW_POLLER_CONFIG"
    rm -f "$CODEX_REVIEWED"
    FOO=1 CODEX_POST=1 tick
    [ "$status" -eq 0 ] || { echo "line: $line"; return 1; }
    [ ! -e "$BATS_TEST_TMPDIR/codex-triage-ran" ] || { echo "posted on: $line"; return 1; }
    [[ "$output" == *"poll done (codex, nothing posted)"* ]] || { echo "not quiet: $line"; return 1; }
  done
}

@test "tick: --runtime with an empty or missing value is refused" {
  STUB_HEADLESS=claude run "$SCRIPT_UNDER_TEST" run --force --min-commit-age 0 --runtime ''
  [ "$status" -eq 2 ]
  STUB_HEADLESS=claude run "$SCRIPT_UNDER_TEST" run --force --min-commit-age 0 --runtime
  [ "$status" -eq 2 ]
  [ ! -e "$RUN_ALL_INPUT" ]
  [ ! -e "$BATS_TEST_TMPDIR/claude-argv" ]
}

@test "codex tick: a result the Codex reviewer branch did not produce is not saved" {
  STUB_NO_MARKER=1 tick
  [ "$status" -eq 1 ]
  [[ "$output" == *"poll FAILED — codex: 1 review(s) not saved"* ]]
  [[ "$output" == *"no Codex context marker"* ]]
  [ "$(codex_entries)" = 0 ]
  [ ! -e "$CODEX_REVIEWED" ]
}

@test "codex tick: a result that names another PR or repo is not saved" {
  cat > "$PR_REVIEW_RUN_ALL" <<'RA'
#!/bin/bash
mkdir -p "${PR_REVIEW_RESULT_DIR:?}/265.ctx"
cat > /dev/null
: > "$PR_REVIEW_RESULT_DIR/265.ctx/prefetch-ok"
printf 'Reviewed-Commit: dc2354f0f3270e27d8b06cdd3801c1e7f6b69e28\n%s\n\nStatus: completed\n' "$STUB_HEADING" > "$PR_REVIEW_RESULT_DIR/265.md"
RA
  local heading
  for heading in '# PR #265 — roofstock/other-repo' '# PR #7 — roofstock/otto-leases-service' $'# PR #265 — roofstock/otto-leases-service\n\nStatus: completed\n# PR #265 — roofstock/other-repo'; do
    STUB_HEADING="$heading" tick
    [ "$status" -eq 1 ] || { echo "saved: $heading"; return 1; }
    [ "$(codex_entries)" = 0 ]
  done
  STUB_HEADING='# PR #265 — roofstock/otto-leases-service' tick
  [ "$status" -eq 0 ]
  [ "$(codex_entries)" = 1 ]
}

@test "codex tick: an empty codex-reviewed.json is rebuilt" {
  : > "$CODEX_REVIEWED"
  tick
  [ "$status" -eq 0 ]
  [ "$(jq -r --arg k "$KEY" '.[$k]' "$CODEX_REVIEWED")" = "$HEAD_OID" ]
}
