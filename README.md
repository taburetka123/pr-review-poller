# pr-review-poller

Background launchd job that runs `claude -p "/kezoo-review-prs --auto"` on a timer so PRs by the roster, and by any author in the team's pod repos, get reviewed without you at the keyboard.

Pairs with the `--auto` mode on the personal `/kezoo-review-prs` skill — which posts every finding the reviewer did not dispute, and approves when none is blocker or major.

## What auto mode does per PR

Four possible actions:

- **POST** — leave each finding as a **standalone inline PR comment** (not wrapped in a review submission) so the timeline gets per-comment "commented on" entries instead of a "reviewed changes" block. Every body ends with a hidden `<!-- kezoo-review -->` marker, which the hold check reads to skip the poller's own comments. Used when the post set holds a blocker or major; every finding in the post set posts, at any severity and confidence. A POST also sends the review to your Slack channel.
- **HOLD** — submit no review. Record the PR in a local ledger (`~/.local/state/pr-review-poller/held.json`) and DM yourself on Slack with the full review so you can decide. The PR is skipped on subsequent polls (until new commits) so you aren't spammed. A HOLD for a prior-reviewer concern or a disputed finding still posts its post set. The hold reason never goes to GitHub.
- **POST + APPROVE** — when the post set holds only minor and nit findings: one `APPROVE` review on the reviewed commit that carries the line comments inside it and any file-level or out-of-diff finding in its body, which then ends with the hidden marker. All of it lands or none of it does; a rejected call is a HOLD.
- **APPROVE** — submit an `APPROVE` review with an empty body when there is nothing to post. No text, no noise.

GitHub drops a requested team once a member reviews, so a posted comment removes your team from the PR. After the triage, and on later ticks until it settles, the poller re-requests review from that team (`~/.local/state/pr-review-poller/team-requests.json`). It re-requests nothing after an APPROVE.

## Safety gates

Seven layered checks prevent duplicate reviews, mid-push reviews, reviews of other teams' PRs, and beating humans to the draw. **All seven run in the shell script before Claude is invoked** — on a tick where every PR is filtered out (the common case), no Claude session starts at all, so empty ticks cost nothing:

1. **Single-flight lock** — PID file at `~/.local/state/pr-review-poller.lock`. If a previous poll is still running, the new one exits; stale locks (process gone) are reclaimed.
2. **Last-review-commit dedup** — the skill's Phase 1 skips any PR where your last review was on the current head commit. Re-review runs only when the head has moved.
3. **Already-approved skip** — if any reviewer's latest review state is `APPROVED`, the skill skips the PR in auto mode. No piling on with comments after someone greenlit it.
4. **Commit-age gate** — a PR is only reviewed once its newest commit is ≥ `MIN_COMMIT_AGE` old (default 10 min). Gives humans a lead window and avoids reviewing mid-push.
5. **Held-ledger skip** — a PR currently marked HOLD at the current HEAD is skipped. When new commits land (HEAD moves), the entry goes stale and the PR is re-evaluated.
6. **Author gate** — a roster author is admitted wherever your login is a code owner. Any other author is admitted only when the repo's `Pod` in engineering-pods `config/repositories-config.csv` is `Otto - Leasing` or `Otto - Resident Experience` (the set follows the team the `roofstock-environment.md` project rule names). An empty pod, a repo with no row, or no map skips the PR with the reason in the log; when the map is unavailable the tick warns and goes on with the roster.
7. **Reviewed-by search** — a second search, `--reviewed-by=@me`, finds PRs whose approve a push dismissed (GitHub does not restore the review request). From it the poller takes only PRs with a record in `~/.local/state/pr-review-poller/reviewed.json`, written when the poller admits a PR; such a PR is reviewed again at its new head. Before the first tick that writes the record there is nothing to find: re-trigger an already dismissed PR by hand with `run --force` after re-requesting the review. A PR the poller admitted and you then reviewed by hand returns to the poller after the next push. A record that cannot be written is a `poll FAILED`, retried on the next hourly tick.

- `INFLIGHT_TTL` (default `1h`): how long an `[in-flight]` placeholder may persist
  before a new run treats it as orphaned (from a crashed/interrupted run) and
  re-reviews the PR. Real holds (findings verdicts) are unaffected.

The frequency gate is stamped with the tick's start time only after `poll done`; it passes 300 s early. A `poll FAILED` tick leaves no stamp, releases its own `[in-flight]` entries and shows a macOS notification, so the next hourly tick retries.

The loop has no stop file. `pr-review-poller stop` unloads the launchd job, and that is the kill switch.

### Running on Codex

The CLI of a tick is the answer of `dockwright runtime --job pr-review`: `[runtime.jobs] pr-review` in `dockwright.toml`, and without that key `[runtime] headless`. `run --runtime claude|codex` names it for one run. A dockwright that does not know `--job` exits 2, and the tick then reads the `headless=` line of `dockwright runtime`. Any other value, or any other failure of the call, ends the tick with `poll FAILED — runtime` before a model starts: an unknown value never means Claude. `run --head` refuses on Codex. On Claude the tick works as described above.

- **A Codex tick is quiet by default: nothing reaches GitHub or Slack.** The poller appends each completed review to the PR's findings log as an entry with `Runtime: codex` and `Action: NONE — Codex, posting off`, records the reviewed head in `~/.local/state/pr-review-poller/codex-reviewed.json`, and ends before the triage and before the team re-request. A later quiet tick skips a PR whose head is recorded there. The PR stays out of `held.json`, so the loop reviews it again, and posts, once the CLI is Claude again. A queued request file stays.
- **Posting on Codex has one switch:** the exact line `CODEX_POST=1` in `config.env`, with nothing else on it. A later line that sets it to another value or unsets it turns posting off again. A `CODEX_POST` environment variable, any other spelling (`CODEX_POST="1"`, `export CODEX_POST=1`, `CODEX_POST=true`) and `--post` do not turn it on, and a `--verify` tick is quiet whatever the file says. With the switch on, the triage runs on Codex through `dockwright run-once --tools post` and sends no Slack message.
- **The reviewer on Codex** gets the PR, its comments, its reviews and its tickets as files that `pr-review-prefetch` wrote, and runs in a read-only sandbox with no network and no GitHub or Jira token in its environment. A run that exits non-zero is recorded as `Status: error`, never as a review. A reviewer error ends the tick with `poll FAILED — codex: <n> review(s) not saved`. The run starts only on a Codex account whose rule in `[[codex.accounts]]` covers the review worktree. It runs with `--no-project-context`: Codex loads neither the PR tree's `AGENTS.md` nor its skills (`.agents/skills`, `.codex/skills`) as instructions, nor the account's skills and plugins, and the reviewer meets the PR's files only as text under review.

What the quiet tick does not cover: the macOS Keychain was not measured from inside the sandbox. A token read there has no network to leave by, but it could appear in the review text, which stays in the local findings log.

What the posting switch does not cover: the same residual paths as a Claude tick. Only the skill's instructions hold the posting rules, the triage session holds the work account's GitHub token with network access, and the triage runs in the work clone, whose own `AGENTS.md` Codex loads as instructions. The posting path has run only against stubs: the first tick after `CODEX_POST=1` is its first run on GitHub.

`pr-review-poller codex-review <pr-url>…` reviews the named open PRs on Codex for a side-by-side read. It uses worktrees under `~/worktrees/pr-review-codex` and its own result directory, takes no lock, changes no state file, runs no triage and writes nothing to GitHub. Each review lands in the findings log with `Action: NONE — comparison`, and the command prints the log path and the usage of the account's `primary` window over the run (`primary_pct=<before>-><after>`). It exits 1 when any PR was not reviewed.

## Install

```
./install.sh                                         # defaults: hourly trigger, 2h frequency gate, 10m commit-age gate
./install.sh --frequency 4h --min-commit-age 5m      # custom
```

`launchd` fires the job hourly at minute 0 (`StartCalendarInterval`). If the Mac was asleep, one coalesced tick fires immediately on wake. A tick that arrives sooner than `--frequency` since the previous run is skipped in the shell before any work happens, so the effective cadence is "every N hours, plus one catch-up tick on wake from sleep".

Re-run any time to change settings. `install.sh` renders the plist and config but does NOT start polling — use `pr-review-poller start` when you're ready.

Installed artifacts:
- bin: `~/.local/bin/pr-review-poller` (symlink → repo)
- plist: `~/Library/LaunchAgents/com.kezoo.pr-review-poller.plist`
- config: `~/.config/pr-review-poller/config.env`
- logs: `~/worktrees/.pr-review-poller-{stdout,stderr}.log`
- credential: each real tick exports `JIRA_API_TOKEN` from `~/.claude/secrets/mcp.env` with `READ_ONLY_MODE=true`, so reviewers and triage read Jira and `mcp-atlassian` hides its write tools. A tick with no usable token fails.
- session isolation: reviewers and triage load `--setting-sources user` and take their project MCP servers from `~/.claude/scripts/pr-review-mcp-config`. User-scope servers from `~/.claude.json` load beside them and start in the session's cwd, so a user-scope server must not run code from its cwd. A PR's `.claude/**`, `CLAUDE.md`, `.mcp.json`, `node_modules`, Python modules and git hooks configure and run nothing at launch or in a session hook, and reviewers still read those files as the diff under review. A PR's `.claude/scheduled_tasks.json` fires nothing, because `pr-review-run` sets `CLAUDE_CODE_DISABLE_CRON=1`, but it still makes `CronList` and `CronDelete` available to the reviewer. A reviewer takes the repo's `CLAUDE.md` and `.claude/rules` from its clone through `--add-dir`. Two cases are not covered: a command the reviewer itself runs in the PR tree, and a clone a person has switched to a hostile PR's branch, where `--add-dir` loads that branch's `CLAUDE.md` and rules and triage's Bash meets that tree.

## Day-to-day

```
pr-review-poller              # status — is it running? schedule? last run? config?
pr-review-poller start        # begin polling (launchctl load)
pr-review-poller start --no-post   # begin polling, never post (any later start with flags drops it)
pr-review-poller stop         # pause polling (launchctl unload)
pr-review-poller run          # run one cycle right now (headless, respects lock)
pr-review-poller run --head   # debug of the skill only; with no PR URLs the triage reviews nothing
pr-review-poller logs         # tail -F the stdout log
pr-review-poller config       # print the config file
pr-review-poller request <pr-url>   # queue one named PR for the next tick
pr-review-poller codex-review <pr-url>…   # review named PRs on Codex into the findings log; posts nothing
pr-review-poller help
```

Ad-hoc override:

```
pr-review-poller run --min-commit-age 0   # disable age gate for this single run
pr-review-poller run --force              # bypass the frequency gate for this single run
pr-review-poller run --runtime codex      # run this cycle on Codex (or claude), whatever [runtime.jobs] pr-review and [runtime] headless say
pr-review-poller run --no-post            # do not post this run: POST decisions become HOLD,
                                          # APPROVE still approves. Default posts, except --verify and --head
```

Review a named PR:

`pr-review-poller request <pr-url>` queues one PR that the searches would not admit. The last line of its output is the answer:

| Last line | Exit | Meaning |
|---|---|---|
| `queued <owner>/<repo>#<n>` | 0 | the PR waits in `~/.local/state/pr-review-poller/requested.d/` |
| `not queued: MERGED` or `CLOSED` | 4 | the PR is not open |
| `not queued: not cloned` | 4 | `~/projects/work/<repo>` is not a clone of `<owner>/<repo>`, or the PR comes from a fork |
| `not queued: reviewed at head` | 4 | the work account's latest review is at the PR's head |
| `not queued: approved` | 4 | someone's latest review is an approve |
| `not queued: held at head` | 4 | the ledger holds the PR at its head for a human |
| `not queued: poller stopped` | 4 | the launchd job is not loaded |
| `expected GitHub PR URL` | 2 | the argument is not a PR URL |

A `gh` failure exits 1 with the error on stderr and queues nothing. The command works from any directory: it reads the PR from the work clone that `PR_REVIEW_POLLER_WORK_CWD` names, the same default as `run`, and exits 1 when that clone is missing.

The next tick that passes the frequency gate reviews a queued PR. For such a PR the tick skips the author gate and the code-owner gate, so a review or an approve under the work account can land in any cloned repo and on any author's PR. The tick keeps every other check: the clone, the open state, the commit-age gate, the dedup against his last review, another reviewer's approve and the ledger. A failed code-owner map still skips the PR.

The request file leaves the queue when the tick skips the PR for good (not open, reviewed at head, approved, held at head), or when a tick that started after the request ends its triage with `poll done`. A failed tick, an in-flight entry and the commit-age gate keep the file. A `--verify` tick skips a queued PR before any check: it changes neither the request file nor the ledger for it, so the next real tick reviews it. `pr-review-poller status` lists the queue. To drop a request by hand, remove its file `~/.local/state/pr-review-poller/requested.d/<owner>__<repo>__<n>.json`.

## Uninstall

```
./uninstall.sh
```

Removes the plist, symlink, config, and lock file. Leaves the logs for post-mortem.
