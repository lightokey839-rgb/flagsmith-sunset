---
name: sunset-feature
description: Retire a live feature that is behind a Flagsmith flag, step by step and safely. Measures who still gets it, ramps it down (for example 100→50→10→0%) with a guardrail check between steps, asks a human before every production change, handles pinned customers explicitly, archives the flag, and opens the PR that deletes the dead code. Use when asked to retire, sunset, deprecate, phase out or remove a feature that users still have, not just to clean up an already-dead flag.
license: MIT
compatibility: Needs bash, jq, git, the Flagsmith CLI v2 (https://docs.flagsmith.com/integrating-with-flagsmith/CLI) authenticated with a Master API key, and gh for the final PR. Works with Flagsmith Cloud or self-hosted (set FLAGSMITH_API_URL).
metadata:
  author: flagsmith-sunset
  version: "0.1.0"
allowed-tools: Bash(bash:*) Bash(git:*) Bash(gh pr create:*) Read Edit
---

# Sunset a feature

Retiring a feature means taking it away from users who still have it. Do it in steps, with evidence, and never surprise production.

All Flagsmith work goes through one script. It prints **one JSON line** per call; read that line and do not dump flags, segments or the `.sunset/` files into the conversation.

The script is `scripts/sunset.sh` inside this skill's folder (for example `.claude/skills/sunset-feature/scripts/sunset.sh`). Below, `$S` stands for that path; always run it with `bash`.

Environment the script needs: `FLAGSMITH_PROJECT` (name or id), plus whatever the CLI needs to authenticate (`FLAGSMITH_API_URL` for self-hosted, and the Master API key variable). If a call returns `{"ok":false,"error":...}` about setup, stop and tell the user what is missing. Never ask the user to paste an API key into the chat.

## 1. Agree the plan with the user (one short message)

Confirm: the feature name, the environments in order (non-production first), the steps (default `50,10,0`), and a **guardrail** command that exits 0 while things are healthy (for example `curl -s localhost:3000/metrics | jq -e '.new_export_error_rate < 0.02'`). If the user has no guardrail, say that steps will be blind and ask whether to proceed.

Then, per environment:

```
bash $S plan <feature> --env <Environment> --steps 50,10,0 --guard '<command>'
```

Report `reach_now` (share of users who have the feature today), `pins` (customers given it explicitly) and `guard_healthy`.

## 2. Ramp down, one step at a time

```
bash $S step <feature> --env <Environment>
```

- **Non-production** applies immediately. Report `done.reach_pct` and move on when the guardrail is healthy.
- **Production** (any environment whose name matches `prod`) returns `needs_approval:true` and exit code 10 with a `change` and an `approve` code. Show the user the change in one line, for example: *"Production: keep classic-export for 50% → 10% of users (step 2/3). Approve? (code 1dfdf161)"*. Wait for an explicit yes in the chat, then run the same command with `--approve <code>`.
- If the reply has `stale_or_wrong_code:true`, the flag changed since the user approved. Show the new change and ask again. Never reuse, guess or self-approve a code.
- Between steps run `bash $S status <feature> --env <Environment>`. If `guard_healthy` is `false`, or a step exits 3, **stop ramping**. Tell the user, and offer `bash $S rollback <feature> --env <Environment>` (production rollback also needs an approved code).

Do not take more than one production step per approval, and do not loop steps without checking status in between.

## 3. Pinned customers

`pins` are identities that were given the feature on purpose. They keep it after the ramp reaches 0%. Ask the user what to do with them (tell the account owners first, or release now). Only with an explicit yes:

```
bash $S release-pins <feature> --env <Environment>          # production returns a code first
```

## 4. Finish

```
bash $S finish <feature>
```

- `blocked:true` (exit 4) lists every environment that still serves the feature. Resolve those first.
- Otherwise it returns an approval code. Show the user "archive `<feature>` and delete its sunset segments", wait for yes, then rerun with `--approve <code>`.
- The result lists `code_references`. Remove each flag check, **keeping the code path users get when the flag is off**, and delete code that only the old path used. Run the project's tests.
- Open a PR on a new branch with `gh pr create`. In the body include: the steps taken with their reach and times (from `.sunset/<feature>.<env>.json` → `history`), released pins, and the approval codes used.

## Exit codes

| Code | Meaning | What to do |
|---|---|---|
| 0 | done | report the one-line result |
| 1 | error | read `error`, fix or ask |
| 3 | guardrail failing | stop, offer rollback |
| 4 | finish blocked | resolve the listed blockers |
| 10 | needs approval | ask the user, rerun with `--approve` |

See [references/how-it-works.md](references/how-it-works.md) only if you need the mechanics (segments, read-back, approval hashing).
