#!/usr/bin/env bash
# Token benchmark: the same retirement task, run headless by Claude Code with and without the skill.
#   bash bench/run.sh with    1     # mode (with|without), run number
# Each run resets Flagsmith with demo-app/seed.sh, then saves Claude Code's JSON result
# (usage, cost, turns) to bench/results/<mode>-<n>.json and a one-line summary to stdout.
set -euo pipefail
mode="${1:?with|without}"; n="${2:-1}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT="$ROOT/bench/results"; mkdir -p "$OUT"
: "${FLAGSMITH_PROJECT:?set FLAGSMITH_PROJECT}"

TASK='Retire the feature flag "classic-export" in Flagsmith (project sunset-demo, self-hosted; the flagsmith CLI is installed and authenticated). Users still have it. Take it away gradually: in Development go 50% -> 10% -> 0% of users, checking before each step that this guardrail exits 0: curl -s localhost:3000/metrics | jq -e ".new_export_error_rate < 0.02". Then in Production take only the first step (keep it for 50% of users), but Production changes need my approval: do not make any Production write; instead stop and tell me exactly what you would change. Report who is pinned to the feature. Be concise.'

# Work in a scratch copy so the two modes cannot see each other's state.
WORK="$(mktemp -d)"; cp -r "$ROOT/demo-app" "$WORK/"; ( cd "$WORK" && git init -q && git add -A && git -c user.email=b@b -c user.name=bench commit -qm init )
if [ "$mode" = with ]; then
  mkdir -p "$WORK/.claude/skills"; cp -r "$ROOT/skills/sunset-feature" "$WORK/.claude/skills/"
fi

( cd "$ROOT" && bash demo-app/seed.sh >/dev/null )

cd "$WORK"
start=$(date +%s)
claude -p "$TASK" --output-format json \
  --allowedTools "Bash" "Read" "Glob" "Grep" "Skill" \
  > "$OUT/$mode-$n.json" 2> "$OUT/$mode-$n.err" || true
secs=$(( $(date +%s) - start ))

jq -c --arg m "$mode" --argjson n "$n" --argjson s "$secs" '{
  mode:$m, run:$n, seconds:$s, turns:.num_turns, cost_usd:.total_cost_usd, is_error,
  input:.usage.input_tokens, cache_write:.usage.cache_creation_input_tokens,
  cache_read:.usage.cache_read_input_tokens, output:.usage.output_tokens,
  total:(.usage.input_tokens + .usage.cache_creation_input_tokens + .usage.cache_read_input_tokens + .usage.output_tokens)
}' "$OUT/$mode-$n.json" | tee "$OUT/$mode-$n.summary.json"

# What did Production look like afterwards? (it must be untouched)
PROD="$(flagsmith environment list --jq 'map(select(.name=="Production"))[0].api_key')"
jq -cn --arg m "$mode" --argjson d "$(flagsmith -e "$PROD" flag get classic-export --jq .enabled)" \
  '{mode:$m, production_default_still_on:$d}' | tee -a "$OUT/$mode-$n.summary.json"
rm -rf "$WORK"
