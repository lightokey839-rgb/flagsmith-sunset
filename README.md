# flagsmith-sunset

**Retire a live feature safely with Flagsmith.** Every flag tool helps you launch a feature. This one helps you take one away.

Retiring a feature that real users still have is scarier than launching one: you don't know who still relies on it, there is no gradual "ramp down", and the code behind the flag lingers for months. flagsmith-sunset turns retirement into a measured, reversible, approved process:

1. **Measure** who still gets the feature.
2. **Ramp it down** in steps (100% → 50% → 10% → 0%), checking a guardrail metric before each step.
3. **Ask a human** before every production change. Approvals are bound to the exact change and go stale if anyone touches the flag in between.
4. **Respect pinned customers**: accounts given the feature on purpose are reported and only released with explicit approval.
5. **Archive the flag** once nobody gets it, then open the PR that deletes the dead code.

Built for Toggle Wars (WeMakeDevs × Flagsmith), entered in:

| Track | Part of this repo |
|---|---|
| **04: Flagsmith Agent Skills** | [`skills/sunset-feature/`](skills/sunset-feature/SKILL.md): an Agent Skill that takes a coding agent through the whole retirement with the Flagsmith CLI |
| **03: Build on Open Source Flagsmith** | Runs on **self-hosted Flagsmith** (one-click Codespace or `docker compose`), plus [**Sunset Board**](board/), a read-only dashboard of every retirement |

![Sunset Board](docs/board.jpg)

## Quick start (no local Docker needed)

[![Open in GitHub Codespaces](https://github.com/codespaces/badge.svg)](https://codespaces.new/lightokey839-rgb/flagsmith-sunset)

1. Click the button above (or **Code → Codespaces → Create codespace**). Self-hosted Flagsmith starts on port 8000 and the Flagsmith CLI is installed.
2. Open port 8000 (Ports tab), sign up (this creates the admin account), and create an organisation API key under **Organisation Settings → API Keys**.
3. Save the key as a [Codespaces secret](https://github.com/settings/codespaces) named `FLAGSMITH_API_KEY_LOCALHOST_8000` with access to this repo, and restart the Codespace. [`flagsmith-env.sh`](.devcontainer/flagsmith-env.sh) maps it to the name the CLI expects.
4. Create the demo project and seed it:

```sh
flagsmith project create sunset-demo
flagsmith environment create Development --project sunset-demo
flagsmith environment create Production  --project sunset-demo
export FLAGSMITH_PROJECT=sunset-demo
bash demo-app/seed.sh          # classic-export ON everywhere, acme-corp pinned in Production
```

5. Run the demo app, traffic and the board (three terminals):

```sh
cd demo-app && npm install && FLAGSMITH_ENVIRONMENT_KEY=<Production client-side key> npm start
cd demo-app && npm run traffic
node board/server.js           # http://localhost:4000
```

With local Docker instead of Codespaces: `docker compose up -d`, then the same steps against http://localhost:8000.

## The skill

Point your coding agent (Claude Code, or any agent that reads [Agent Skills](https://agentskills.io/specification)) at `skills/sunset-feature/` and ask: *"Retire classic-export, Development first, then Production. Guardrail: the new export's error rate must stay under 2%."*

Under the hood it drives one script, [`sunset.sh`](skills/sunset-feature/scripts/sunset.sh), built on the official Flagsmith CLI:

```sh
S=skills/sunset-feature/scripts/sunset.sh
G='curl -s localhost:3000/metrics | jq -e ".new_export_error_rate < 0.02"'
bash $S plan     classic-export --env Production --steps 50,10,0 --guard "$G"
bash $S step     classic-export --env Production              # prints the change + an approval code, exit 10
bash $S step     classic-export --env Production --approve 1dfdf161
bash $S status   classic-export --env Production
bash $S rollback classic-export --env Production              # also approval-gated in production
bash $S release-pins classic-export --env Production
bash $S finish   classic-export                               # archive + code references for the PR
```

Every call prints **one compact JSON line**, so the agent reads only what it needs:

```json
{"ok":false,"needs_approval":true,"change":{"action":"ramp_down","env":"Production","keep_pct_from":50,"keep_pct_to":10,"step":"2/3"},"live":{"default_on":false,"keep_pct":50,"pins":["acme-corp"]},"approve":"1dfdf161"}
```

### Token benchmark: with vs without the skill

The same task, run headless by Claude Code 2.1.197 (Claude Sonnet 5) on the same freshly seeded Flagsmith: *retire `classic-export` in Development 50 → 10 → 0% with a guardrail check before each step, then prepare the first Production step without writing to Production, and report pins.* Reproduce with [`bench/run.sh`](bench/run.sh); raw summaries are in [`bench/results/`](bench/results/).

| | With the skill | Without |
|---|---|---|
| **Total tokens** | **464,717** | 1,797,910 |
| Output tokens | **2,457** | 14,013 |
| Turns | **13** | 34 |
| Cost | **$0.34** | $1.01 |
| Wall time | 222 s | 201 s |
| Production left untouched | yes | yes |

**74% fewer tokens, 62% fewer turns.** Both runs finished the job. With the skill, the Production step also came back with an approval code bound to the live state. Without the skill, the agent had to discover the percentage-split mechanism itself, and there is no approval code for a human to check. This is one run of each, so treat the numbers as indicative.

### Safety around production

- **Approval codes, not "--yes":** a production write first returns the change and a code, `sha256(change | live state)`. The agent must show it to a human and rerun with that code. If anyone changes the flag, its pins or the percentage in between, the code no longer matches and the write is refused as **stale**.
- **Guardrail before every step:** if the guardrail command fails, `step` refuses (exit 3) and points to `rollback`.
- **Read-back:** after every write the script reads the segment back from Flagsmith and re-measures reach; a mismatch is an error, not a success.
- **Safe rollback order:** the default goes back ON first, then the keep-segment is deleted, so nobody loses the feature mid-rollback.
- **Pins are never silently dropped:** `finish` is blocked while any environment still serves the feature, including to pinned identities.

### How the ramp-down works on Flagsmith

A feature-specific segment `sunset-<feature>-<env>` with a `PERCENTAGE_SPLIT` condition keeps X% of identities. It overrides the flag ON (priority 0), and the environment default is turned OFF. Each step lowers X on the *same* segment, so the identity hash is stable: the users who keep the feature at 10% are a subset of those at 50% (verified: no user flips back). Identity overrides keep pinned customers on until released. Details: [references/how-it-works.md](skills/sunset-feature/references/how-it-works.md).

## How Flagsmith is used

| Flagsmith capability | Used for |
|---|---|
| Self-hosted Flagsmith 2.295.2 (open source) | the whole demo runs on it |
| Flagsmith CLI v2: `flag update --segment/--identifier/--enable/--disable/--priority`, `flag list --identities`, `flag delete --identifier`, `feature update --archive`, `environment list`, `project get` | every write and read in the skill |
| `flagsmith evaluate --identity --jq` (transient identities) | measuring how many users still get the feature |
| `flagsmith api` (segments endpoint) | percentage-split keep-segments |
| Segments with `PERCENTAGE_SPLIT`, segment overrides, identity overrides | the ramp-down itself, and pinned customers |
| Node SDK `getIdentityFlags` | the demo app decides per user which export to show |

### CLI bug found

`PERCENTAGE_SPLIT` conditions need `"property": null`. The CLI's `segment create --rules` drops null fields, and the API then answers **500** (`KeyError: 'property'`). The script writes segments through `flagsmith api` instead.

## Repo layout

```
skills/sunset-feature/      Agent Skill (Track 04): SKILL.md, scripts/sunset.sh, references/
board/                      Sunset Board, read-only dashboard (Track 03)
demo-app/                   Acme Invoices: a feature to retire, traffic simulator, seed script
docker-compose.yml          self-hosted Flagsmith, trimmed to fit a 2-core Codespace
.devcontainer/              Codespaces setup: Docker-in-Docker, Flagsmith CLI, key mapping
```

## Limitations

- Reach is measured on a fixed synthetic sample (100 identities), not on your real user list.
- Production is detected by environment name (`SUNSET_PROTECTED`, default `prod`).
- The Board is read-only by design; every change goes through the skill and its approvals.

## Prior art

[tnduong/flag-sunset-plugin](https://github.com/tnduong/flag-sunset-plugin) is a VS Code agent plugin for one team's LaunchDarkly flag-sunset workflow. Stale-flag cleanup tools (Piranha, LaunchDarkly's cleanup agent, and several Toggle Wars entries) remove flags that are already dead. flagsmith-sunset retires features that users **still have**.

## License

MIT
