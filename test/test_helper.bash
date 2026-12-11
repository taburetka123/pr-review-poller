# Locate and source bin/pr-review-poller for unit tests. The script's CLI
# dispatcher is guarded by [[ "${BASH_SOURCE[0]}" == "${0}" ]], so sourcing it
# defines the functions without running any subcommand.
SCRIPT_UNDER_TEST="${SCRIPT_UNDER_TEST:-${BATS_TEST_DIRNAME}/../bin/pr-review-poller}"

source_script() {
  # shellcheck disable=SC1090
  source "$SCRIPT_UNDER_TEST"
}

# End-to-end through cmd_run with every external boundary stubbed:
# gh (PATH shim), pr-review-run-all, claude, worktree cleanup. HOME is
# redirected into the test tmpdir so no real state is touched.
poll_setup() {
  export HOME="$BATS_TEST_TMPDIR/home"
  mkdir -p "$HOME/projects/work/otto-leases-service" "$HOME/projects/work/services-contracts" "$HOME/projects/work/terraform-messaging" "$HOME/worktrees"
  unset JIRA_API_TOKEN READ_ONLY_MODE GITHUB_MCP_PAT POSTGRES_PROD_PASSWORD
  mkdir -p "$HOME/.claude/secrets"
  printf "export GITHUB_MCP_PAT='fake-gh-pat'\nexport JIRA_API_TOKEN='fake-jira-token'\nexport POSTGRES_PROD_PASSWORD='fake-pg-password'\n" > "$HOME/.claude/secrets/mcp.env"
  export PR_REVIEW_POLLER_CONFIG="$BATS_TEST_TMPDIR/config.env"
  echo 'REVIEW_FREQUENCY="2h"' > "$PR_REVIEW_POLLER_CONFIG"
  export PR_REVIEW_POLLER_STATE_DIR="$BATS_TEST_TMPDIR/state"
  export PR_REVIEW_POLLER_LOCK_FILE="$BATS_TEST_TMPDIR/poller.lock"
  export PR_REVIEW_FINDINGS_ROOT="$BATS_TEST_TMPDIR/findings"
  export PR_REVIEW_RESULT_DIR="$BATS_TEST_TMPDIR/pr-review"
  export PR_REVIEW_POLLER_WORK_CWD="$HOME/projects/work/otto-leases-service"
  export PR_REVIEW_RUN_ALL="$BATS_TEST_TMPDIR/stub-run-all"
  export PR_REVIEW_WORKTREE_SCRIPT="$BATS_TEST_TMPDIR/stub-worktree"
  export PR_REVIEW_POLLER_CLAUDE="$BATS_TEST_TMPDIR/stub-claude"
  export PR_REVIEW_MCP_CONFIG_SCRIPT="$BATS_TEST_TMPDIR/stub-mcp-config"
  export STUB_MCP_JSON='{"mcpServers":{"stub":{"command":"/bin/sh","args":["-c","cd / && exec \"$@\"","sh","x y"]}}}'
  cat > "$PR_REVIEW_MCP_CONFIG_SCRIPT" <<'MCP'
#!/bin/bash
[ "${STUB_MCP_CONFIG:-}" = refuse ] && exit 3
printf '%s\n' "$STUB_MCP_JSON"
MCP
  chmod +x "$PR_REVIEW_MCP_CONFIG_SCRIPT"
  mkdir -p "$PR_REVIEW_POLLER_STATE_DIR"
  # prune gate: stamp fresh so prune_findings skips (no gh calls from prune)
  date +%s > "$PR_REVIEW_POLLER_STATE_DIR/last-prune.epoch"

  # Domain gate fixture: without it the fail-closed ownership gate refuses
  # every PR. Member column holds gh logins, matching the real map's shape.
  export PR_REVIEW_OWNED_CSV="$BATS_TEST_TMPDIR/code-owners.csv"
  cat > "$PR_REVIEW_OWNED_CSV" <<'CSV'
"Team","Pod","Member"
"otto-leases-service-co","Property Services (RTM)","aleksandr-beliakov-rs"
"services-contracts-co","Property Services (RTM)","aleksandr-beliakov-rs"
"terraform-messaging-co","Property Services (RTM)","aleksandr-beliakov-rs"
CSV

  # Author gate fixture: the repositories map with Pod as field 14 of 16.
  export PR_REVIEW_PODS_CSV="$BATS_TEST_TMPDIR/pods.csv"
  cat > "$PR_REVIEW_PODS_CSV" <<'CSV'
"GhStatus","Repository","c3","c4","c5","c6","c7","c8","c9","c10","c11","c12","c13","Pod","c15","c16"
"FoundInGh","otto-leases-service","3","4","5","6","7","8","9","10","11","12","13","Otto - Leasing","15","16"
"FoundInGh","services-contracts","3","4","5","6","7","8","9","10","11","12","13","","15","16"
"FoundInGh","terraform-messaging","3","4","5","6","7","8","9","10","11","12","13","DevOps","15","16"
CSV

  # gh stub: auth token / search prs / pr view
  mkdir -p "$BATS_TEST_TMPDIR/bin"
  cat > "$BATS_TEST_TMPDIR/bin/gh" <<'GH'
#!/bin/bash
repo="${GH_STUB_REPO:-otto-leases-service}"
case "$1 $2" in
  "auth token") echo "gho_stub" ;;
  "search prs")
    default_requested='[{"number":265,"title":"t","repository":{"nameWithOwner":"roofstock/'"$repo"'"},"author":{"login":"'"${GH_STUB_AUTHOR:-dmitry-indikeev-rs}"'"}}]'
    case "$*" in
      *--review-requested=@me*) echo "${GH_STUB_REQUESTED:-$default_requested}" ;;
      *--reviewed-by=@me*) echo "${GH_STUB_REVIEWED:-[]}" ;;
      *) echo "unexpected gh search: $*" >&2; exit 1 ;;
    esac ;;
  "pr view")
    for a in "$@"; do
      if [ "$a" = ".state" ]; then
        var="GH_STUB_PR_STATE_$3"
        echo "${!var:-${GH_STUB_PR_STATE:-OPEN}}"
        exit 0
      fi
    done
    default_rr='[{"__typename":"Team","name":"otto-leases-service-co","slug":"roofstock/otto-leases-service-co"}]'
    rr="${GH_STUB_REVIEW_REQUESTS:-$default_rr}"
    reviews='[]'
    if [ -e "$BATS_TEST_TMPDIR/posted" ]; then
      rr='[]'
      reviews='[{"author":{"login":"aleksandr-beliakov-rs"},"state":"COMMENTED","submittedAt":"'"$(date -u +%Y-%m-%dT%H:%M:%SZ)"'","commit":{"oid":"dc2354f0f3270e27d8b06cdd3801c1e7f6b69e28"}}]'
    fi
    echo '{"state":"'"${GH_STUB_PR_STATE:-OPEN}"'","headRefOid":"dc2354f0f3270e27d8b06cdd3801c1e7f6b69e28","reviews":'"$reviews"',"reviewRequests":'"$rr"',"headRefName":"LRX-9992-branch"}' ;;
  "api repos/roofstock/$repo/commits/dc2354f0f3270e27d8b06cdd3801c1e7f6b69e28") echo "${GH_STUB_COMMIT_DATE:-2026-01-01T00:00:00Z}" ;;
  "api repos/roofstock/otto-leases-service/issues/265/timeline?per_page=100") echo '[]' ;;
  "api orgs/roofstock/teams/otto-leases-service-co/memberships/aleksandr-beliakov-rs") echo '{"state":"active","role":"member"}' ;;
  "api orgs/roofstock/teams/otto-leases-service-co/members?per_page=100") echo '[{"login":"aleksandr-beliakov-rs"}]' ;;
  "api orgs/roofstock/teams/ai-code-review/memberships/aleksandr-beliakov-rs") echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
  "api repos/roofstock/otto-leases-service/pulls/265/requested_reviewers")
    printf '%s\n' "$@" >> "$BATS_TEST_TMPDIR/gh-writes"
    [ -n "${GH_STUB_REREQUEST_FAIL:-}" ] && { echo "HTTP 502: bad gateway" >&2; exit 1; }
    echo '{"requested_teams":[{"slug":"otto-leases-service-co"}]}' ;;
  *) echo "unexpected gh call: $*" >&2; exit 1 ;;
esac
GH
  chmod +x "$BATS_TEST_TMPDIR/bin/gh"

  # osascript stub for the failure notification: records argv, reads no stdin.
  # Head-mode tests replace it with write_osascript_shim, which reads stdin.
  cat > "$BATS_TEST_TMPDIR/bin/osascript" <<'OSA'
#!/bin/bash
echo "$*" >> "${BATS_TEST_TMPDIR:?}/osascript-calls"
OSA
  chmod +x "$BATS_TEST_TMPDIR/bin/osascript"

  export STUB_REVIEW_MODEL="claude-probe-9-9"
  export STUB_ROLE_ARGS=empty
  cat > "$BATS_TEST_TMPDIR/bin/dockwright" <<DW
#!/bin/bash
printf '%s\n' "\$*" >> "$BATS_TEST_TMPDIR/dockwright-calls"
if [ "\$1" = runtime ]; then
  [ "\${STUB_RUNTIME_RC:-0}" = 0 ] || exit "\$STUB_RUNTIME_RC"
  if [ "\$2 \$3" = "--job pr-review" ]; then
    [ "\${STUB_JOB_RC:-0}" = 0 ] || exit "\$STUB_JOB_RC"
    printf '%s\n' "\${STUB_JOB:-\${STUB_HEADLESS:-claude}}"
    exit 0
  fi
  printf '%s\n' default=claude manager=claude "headless=\${STUB_HEADLESS:-claude}"
  exit 0
fi
if [ "\$1" = run-once ]; then
  printf '%s\n' "\$@" > "$BATS_TEST_TMPDIR/run-once-argv"
  cat > "$BATS_TEST_TMPDIR/run-once-stdin"
  case " \$* " in *" --tools post "*) touch "$BATS_TEST_TMPDIR/codex-triage-ran" ;; esac
  if [ -n "\${STUB_RUN_ONCE_SCRIPT:-}" ]; then . "\$STUB_RUN_ONCE_SCRIPT"; fi
  exit "\${STUB_RUN_ONCE_RC:-0}"
fi
if [ "\$1" = role-args ] && [ "\${*: -1}" = --render-only ]; then
  [ "\$2 \$3 \$4 \$5" = "GenericWorker --launch lane --cwd" ] || { echo "unexpected role-args call: \$*" >&2; exit 3; }
  case "\${STUB_ROLE_RENDER:-lines}" in
    lines) printf '%s\n' --append-system-prompt-file "$BATS_TEST_TMPDIR/role home/GenericWorker/role.lane.md" ;;
    refuse) exit 2 ;;
  esac
  exit 0
fi
if [ "\$1" = role-args ]; then
  [ "\$*" = "role-args GenericWorker --launch lane" ] || { echo "unexpected role-args call: \$*" >&2; exit 3; }
  case "\$STUB_ROLE_ARGS" in
    empty) exit 0 ;;
    lines) printf '%s\n' --append-system-prompt-file "$BATS_TEST_TMPDIR/role home/GenericWorker/role.lane.md" --settings "$BATS_TEST_TMPDIR/role-settings/0123456789abcdef.json" ;;
    refuse) echo 'role-args: role GenericWorker: $BATS_TEST_TMPDIR/roles/GenericWorker/role.lane.md missing; run \`dockwright compose\`' >&2; exit 2 ;;
    empty-then-refuse)
      echo call >> "$BATS_TEST_TMPDIR/role-args-calls"
      [ "\$(wc -l < "$BATS_TEST_TMPDIR/role-args-calls")" -ge 2 ] || exit 0
      echo 'role-args: role GenericWorker: $BATS_TEST_TMPDIR/roles/GenericWorker/role.lane.md missing; run \`dockwright compose\`' >&2; exit 2 ;;
    *) echo "unknown STUB_ROLE_ARGS: \$STUB_ROLE_ARGS" >&2; exit 4 ;;
  esac
  exit 0
fi
[ "\$1" = model ] && [ "\$2" = resolve ] || { echo "unexpected dockwright call: \$*" >&2; exit 2; }
[ "\$3" = '@opus' ] || { echo "wrong family token: \$3" >&2; exit 3; }
echo "$STUB_REVIEW_MODEL"
DW
  chmod +x "$BATS_TEST_TMPDIR/bin/dockwright"
  export PATH="$BATS_TEST_TMPDIR/bin:$PATH"

  # The stub tees its stdin OUTSIDE PR_REVIEW_RESULT_DIR (cleanup_dispatched
  # would eat anything inside it) so tests can assert the exact spec content
  # that reached run-all — guarding the tuple field-shift class at the seam.
  export RUN_ALL_INPUT="$BATS_TEST_TMPDIR/run-all-input.tsv"
  cat > "$PR_REVIEW_RUN_ALL" <<'RA'
#!/bin/bash
[ -n "${RUN_ALL_SLEEP:-}" ] && sleep "$RUN_ALL_SLEEP"
date +%s > "${BATS_TEST_TMPDIR:?}/run-all-epoch"
printf 'JIRA_API_TOKEN=%s\nREAD_ONLY_MODE=%s\nGITHUB_MCP_PAT=%s\nPOSTGRES_PROD_PASSWORD=%s\n' "${JIRA_API_TOKEN:-unset}" "${READ_ONLY_MODE:-unset}" "${GITHUB_MCP_PAT:-unset}" "${POSTGRES_PROD_PASSWORD:-unset}" > "${BATS_TEST_TMPDIR:?}/run-all-env"
mkdir -p "${PR_REVIEW_RESULT_DIR:?}"
tee "${RUN_ALL_INPUT:?}" | while IFS=$'\t' read -r repo pr branch slug head since; do
  [ -z "$pr" ] && continue
  printf 'Status: ok\nComplexity: 2\n## Findings\nNo findings.\n' > "$PR_REVIEW_RESULT_DIR/$pr.md"
done
echo "pr-review-run-all: completed"
RA
  chmod +x "$PR_REVIEW_RUN_ALL"
  printf '#!/bin/bash\nexit 0\n' > "$PR_REVIEW_WORKTREE_SCRIPT"
  chmod +x "$PR_REVIEW_WORKTREE_SCRIPT"
}

write_claude_stub() {  # $1 = "writes" | "silent"
  # Both stubs APPEND their argv (one element per line, --CALL-- terminator)
  # so tests can assert on EVERY claude invocation of the tick, not just the
  # last one — a retry path added later must not escape the pin guard
  # (Tier-2 delta finding F).
  if [ "$1" = "writes" ]; then
    cat > "$PR_REVIEW_POLLER_CLAUDE" <<'CL'
#!/bin/bash
{ printf '%s\n' "$@"; echo '--CALL--'; } >> "${BATS_TEST_TMPDIR:?}/claude-argv"
printf 'GH_CONFIG_DIR=%s\nPATH_HEAD=%s\nGH_RESOLVED=%s\n' "${GH_CONFIG_DIR:-unset}" "${PATH%%:*}" "$(command -v gh)" > "$BATS_TEST_TMPDIR/claude-env"
printf 'JIRA_API_TOKEN=%s\nREAD_ONLY_MODE=%s\nGITHUB_MCP_PAT=%s\nPOSTGRES_PROD_PASSWORD=%s\n' "${JIRA_API_TOKEN:-unset}" "${READ_ONLY_MODE:-unset}" "${GITHUB_MCP_PAT:-unset}" "${POSTGRES_PROD_PASSWORD:-unset}" >> "$BATS_TEST_TMPDIR/claude-env"
mkdir -p "$PR_REVIEW_FINDINGS_ROOT/roofstock/otto-leases-service"
printf '=== stub ===\nAction: HOLD\n' >> "$PR_REVIEW_FINDINGS_ROOT/roofstock/otto-leases-service/265.log"
CL
  elif [ "$1" = "posts" ]; then
    cat > "$PR_REVIEW_POLLER_CLAUDE" <<'CL'
#!/bin/bash
{ printf '%s\n' "$@"; echo '--CALL--'; } >> "${BATS_TEST_TMPDIR:?}/claude-argv"
touch "$BATS_TEST_TMPDIR/posted"
mkdir -p "$PR_REVIEW_FINDINGS_ROOT/roofstock/otto-leases-service"
printf '=== stub ===\nAction: POST 1 comments\n' >> "$PR_REVIEW_FINDINGS_ROOT/roofstock/otto-leases-service/265.log"
CL
  elif [ "$1" = "attempts-write" ]; then
    # Simulates a triage session that decides APPROVE and tries to submit it:
    # the gh resolved via ITS OWN PATH must be the verify guard, which denies.
    cat > "$PR_REVIEW_POLLER_CLAUDE" <<'CL'
#!/bin/bash
{ printf '%s\n' "$@"; echo '--CALL--'; } >> "${BATS_TEST_TMPDIR:?}/claude-argv"
gh pr review 265 --approve --body "" || echo "write attempt denied rc=$?" >> "${BATS_TEST_TMPDIR:?}/claude-denials"
mkdir -p "$PR_REVIEW_FINDINGS_ROOT/roofstock/otto-leases-service"
printf '=== stub ===\nAction: APPROVE (blocked by verify guard)\n' >> "$PR_REVIEW_FINDINGS_ROOT/roofstock/otto-leases-service/265.log"
CL
  elif [ "$1" = "records-then-dies" ]; then
    cat > "$PR_REVIEW_POLLER_CLAUDE" <<'CL'
#!/bin/bash
{ printf '%s\n' "$@"; echo '--CALL--'; } >> "${BATS_TEST_TMPDIR:?}/claude-argv"
L="$PR_REVIEW_POLLER_STATE_DIR/held.json"
jq '.["roofstock/otto-leases-service#265"] = {commit: "dc2354f0f3270e27d8b06cdd3801c1e7f6b69e28", held_at: "2026-01-01T00:00:00Z", reason: "posting 2 comment(s) did not finish; see the findings log", pr_url: "https://github.com/roofstock/otto-leases-service/pull/265"}' "$L" > "$L.tmp" && mv "$L.tmp" "$L"
touch "$BATS_TEST_TMPDIR/posted"
exit 1
CL
  elif [ "$1" = "holds-ticket" ]; then
    cat > "$PR_REVIEW_POLLER_CLAUDE" <<'CL'
#!/bin/bash
{ printf '%s\n' "$@"; echo '--CALL--'; } >> "${BATS_TEST_TMPDIR:?}/claude-argv"
L="$PR_REVIEW_POLLER_STATE_DIR/held.json"
jq --arg reason "${STUB_HOLD_REASON:?}" '.["roofstock/otto-leases-service#265"] = {commit: "dc2354f0f3270e27d8b06cdd3801c1e7f6b69e28", held_at: "2026-01-01T00:00:00Z", reason: $reason, pr_url: "https://github.com/roofstock/otto-leases-service/pull/265"}' "$L" > "$L.tmp" && mv "$L.tmp" "$L"
mkdir -p "$PR_REVIEW_FINDINGS_ROOT/roofstock/otto-leases-service"
printf '=== stub ===\nAction: HOLD\n' >> "$PR_REVIEW_FINDINGS_ROOT/roofstock/otto-leases-service/265.log"
exit "${STUB_TRIAGE_RC:-0}"
CL
  elif [ "$1" = "holds-stale" ]; then
    cat > "$PR_REVIEW_POLLER_CLAUDE" <<'CL'
#!/bin/bash
{ printf '%s\n' "$@"; echo '--CALL--'; } >> "${BATS_TEST_TMPDIR:?}/claude-argv"
L="$PR_REVIEW_POLLER_STATE_DIR/held.json"
jq '.["roofstock/otto-leases-service#265"] = {commit: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb", held_at: "2026-01-01T00:00:00Z", reason: "1 major finding at conf 4", pr_url: "https://github.com/roofstock/otto-leases-service/pull/265"}' "$L" > "$L.tmp" && mv "$L.tmp" "$L"
mkdir -p "$PR_REVIEW_FINDINGS_ROOT/roofstock/otto-leases-service"
printf '=== stub ===\nAction: HOLD\n' >> "$PR_REVIEW_FINDINGS_ROOT/roofstock/otto-leases-service/265.log"
CL
  else
    cat > "$PR_REVIEW_POLLER_CLAUDE" <<'CL'
#!/bin/bash
{ printf '%s\n' "$@"; echo '--CALL--'; } >> "${BATS_TEST_TMPDIR:?}/claude-argv"
exit 0
CL
  fi
  chmod +x "$PR_REVIEW_POLLER_CLAUDE"
}

write_osascript_shim() {
  cat > "$BATS_TEST_TMPDIR/bin/osascript" <<'OSA'
#!/bin/bash
cat > "${BATS_TEST_TMPDIR:?}/osa-script"
OSA
  chmod +x "$BATS_TEST_TMPDIR/bin/osascript"
}
