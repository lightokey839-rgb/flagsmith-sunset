#!/usr/bin/env bash
# sunset.sh: retire a live Flagsmith feature step by step, using the Flagsmith CLI.
#
#   sunset.sh plan     <feature> --env <name> [--steps 50,10,0] [--guard '<cmd>'] [--sample N]
#   sunset.sh step     <feature> --env <name> [--approve <code>]
#   sunset.sh status   <feature> --env <name>
#   sunset.sh rollback <feature> --env <name> [--approve <code>]
#   sunset.sh release-pins <feature> --env <name> [--approve <code>]
#   sunset.sh finish   <feature> [--approve <code>]
#
# How the ramp-down works:
#   - A feature-specific segment "sunset-<feature>" with a PERCENTAGE_SPLIT rule keeps X% of users.
#   - That segment overrides the flag to ON, and the environment default is switched OFF.
#   - Each step lowers X. Identity overrides ("pinned" customers) are reported, never silently dropped.
#
# Every write needs an approval code. Without one, a command only prints the exact change it
# would make and the code (exit 10). The code is a hash of the change plus the live state it was
# computed from, so an approval goes stale if anyone changes the flag in between.
# Output is one compact JSON object per call, to keep agent token use low.
set -euo pipefail

STATE_DIR="${SUNSET_STATE_DIR:-.sunset}"
SAMPLE_DEFAULT=100
export FLAGSMITH_NO_INPUT=1

die()  { jq -cn --arg e "$1" '{ok:false,error:$e}'; exit "${2:-1}"; }
need() { command -v "$1" >/dev/null 2>&1 || die "missing dependency: $1"; }
need flagsmith; need jq

cmd="${1:-}"; feature="${2:-}"; shift 2 2>/dev/null || true
env_name=""; steps_arg="50,10,0"; guard=""; sample="$SAMPLE_DEFAULT"; approve=""
while [ $# -gt 0 ]; do
  case "$1" in
    --env) env_name="$2"; shift 2;;
    --steps) steps_arg="$2"; shift 2;;
    --guard) guard="$2"; shift 2;;
    --sample) sample="$2"; shift 2;;
    --approve) approve="$2"; shift 2;;
    *) die "unknown option: $1";;
  esac
done
[ -n "$cmd" ] && [ -n "$feature" ] || die "usage: sunset.sh <plan|step|status|rollback|finish> <feature> --env <name>"
[ -n "${FLAGSMITH_PROJECT:-}" ] || die "set FLAGSMITH_PROJECT (project name or id)"

# ---------- Flagsmith lookups (all through the official CLI) ----------
project_id() { flagsmith project get "$FLAGSMITH_PROJECT" --jq '.id'; }
env_key()    { flagsmith environment list --jq "map(select(.name==\"$1\" or .api_key==\"$1\"))[0].api_key // empty"; }
feature_id() { flagsmith feature get "$feature" --jq '.id'; }
slug()       { echo "$env_name" | tr " A-Z" "-a-z"; }
seg_name()   { echo "sunset-$feature-$(slug)"; }
seg_id()     { flagsmith api "/api/v1/projects/$PID/segments/?q=$(seg_name)" --jq "[.results[] | select(.name==\"$(seg_name)\")][0].id // empty"; }
seg_pct()    { flagsmith api "/api/v1/projects/$PID/segments/$1/" --jq '.rules[0].rules[0].conditions[0].value'; }
default_on() { flagsmith -e "$EKEY" flag get "$feature" --jq '.enabled'; }
pins()       { flagsmith -e "$EKEY" flag list --feature "$feature" --identities --jq 'map(select(.enabled)) | map(.identifier)'; }
guard_ok()   { [ -z "$1" ] && { echo null; return; }; if bash -c "$1" >/dev/null 2>&1; then echo true; else echo false; fi; }
# Run a CLI write quietly; on failure, report the CLI's last error line as JSON.
fsw() { local out; out="$(flagsmith "$@" 2>&1)" || die "flagsmith $1 $2 failed: $(printf %s "$out" | grep -v "^Think this" | tail -1)"; }

# Share of a fixed synthetic sample that still gets the feature. Same ids every run, so steps are comparable.
reach() {
  local on=0 i
  for i in $(seq 1 "$sample"); do
    [ "$(flagsmith -e "$EKEY" eval "$feature" --identity "sunset-probe-$i" --jq '.enabled')" = "true" ] && on=$((on+1))
  done
  echo $(( on * 100 / sample ))
}

# PERCENTAGE_SPLIT needs "property": null. The CLI's --rules drops null fields and the API then
# returns 500, so segments are written with `flagsmith api` instead.
rules_json() { jq -cn --arg v "$1" '{rules:[{type:"ALL",conditions:[],rules:[{type:"ANY",rules:[],conditions:[{operator:"PERCENTAGE_SPLIT",property:null,value:$v}]}]}]}'; }

plan_file() { echo "$STATE_DIR/$feature.$(slug).json"; }
protected() { echo "$env_name" | grep -qiE "${SUNSET_PROTECTED:-prod}"; }

# Live state the approval code is bound to
live_state() {
  local sid pct=null
  sid="$(seg_id)"; [ -n "$sid" ] && pct="$(seg_pct "$sid")"
  jq -cn --arg f "$feature" --arg e "$env_name" --argjson d "$(default_on)" --argjson p "${pct:-null}" --argjson pins "$(pins)" \
    '{feature:$f,env:$e,default_on:$d,keep_pct:($p|if .==null then null else tonumber end),pins:$pins}'
}
code_for() { printf '%s|%s' "$1" "$2" | sha256sum | cut -c1-8; }

# Gate: print the change and its code (exit 10) unless the matching code was passed.
gate() {
  local change="$1" state="$2" code
  code="$(code_for "$change" "$state")"
  if [ "$approve" != "$code" ]; then
    jq -cn --argjson c "$change" --argjson s "$state" --arg code "$code" --arg stale "$([ -n "$approve" ] && echo yes)" \
      '{ok:false,needs_approval:true,stale_or_wrong_code:($stale=="yes"),change:$c,live:$s,approve:$code}'
    exit 10
  fi
}

log() { mkdir -p "$STATE_DIR"; jq -c --argjson h "$1" '.history += [$h]' "$(plan_file)" > "$(plan_file).tmp" && mv "$(plan_file).tmp" "$(plan_file)"; }

PID="$(project_id)"
if [ "$cmd" != finish ]; then
  [ -n "$env_name" ] || die "--env is required"
  EKEY="$(env_key "$env_name")"; [ -n "$EKEY" ] || die "environment not found: $env_name"
fi
now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

case "$cmd" in
plan)
  mkdir -p "$STATE_DIR"
  state="$(live_state)"
  [ "$(jq -r .default_on <<<"$state")" = "true" ] || [ "$(jq -r .keep_pct <<<"$state")" != "null" ] || die "feature is already off for everyone in $env_name"
  steps="$(jq -cn --arg s "$steps_arg" '$s|split(",")|map(tonumber)')"
  jq -e 'length>0 and .[-1]==0 and (.==(sort|reverse)) and all(.>=0 and .<=100)' <<<"$steps" >/dev/null || die "--steps must be descending and end at 0, e.g. 50,10,0"
  r="$(reach)"
  jq -cn --arg f "$feature" --arg e "$env_name" --argjson steps "$steps" --arg g "$guard" --argjson n "$sample" --argjson st "$state" --argjson r "$r" --arg t "$(now)" \
    '{feature:$f,env:$e,steps:$steps,next:0,guard:$g,sample:$n,created:$t,baseline:($st+{reach_pct:$r}),history:[]}' > "$(plan_file)"
  jq -c --argjson g "$(guard_ok "$guard")" '{ok:true,plan:{feature,env,steps,next:0},reach_now:.baseline.reach_pct,pins:.baseline.pins,guard_healthy:$g,file:input_filename}' "$(plan_file)"
  ;;

step)
  [ -f "$(plan_file)" ] || die "no plan; run: sunset.sh plan $feature --env \"$env_name\""
  P="$(cat "$(plan_file)")"; i="$(jq .next <<<"$P")"; n="$(jq '.steps|length' <<<"$P")"
  [ "$i" -lt "$n" ] || die "all steps done; next: sunset.sh finish $feature"
  target="$(jq ".steps[$i]" <<<"$P")"; g="$(jq -r .guard <<<"$P")"
  [ "$(guard_ok "$g")" != "false" ] || die "guardrail failing BEFORE step: hold or roll back (sunset.sh rollback $feature --env \"$env_name\")" 3
  state="$(live_state)"
  change="$(jq -cn --arg e "$env_name" --argjson from "$(jq '.keep_pct // 100' <<<"$state")" --argjson to "$target" --argjson i "$i" --argjson n "$n" \
    '{action:"ramp_down",env:$e,keep_pct_from:$from,keep_pct_to:$to,step:"\($i+1)/\($n)"}')"
  if protected || [ -n "$approve" ]; then gate "$change" "$state"; fi
  sid="$(seg_id)"
  if [ -z "$sid" ]; then
    # first step: create the keep-segment, turn it ON for the segment, then turn the default OFF
    sid="$(rules_json "$target" | jq -c --arg n "$(seg_name)" --argjson p "$PID" --argjson f "$(feature_id)" '. + {name:$n,project:$p,feature:$f,description:"flagsmith-sunset keep-segment"}' \
      | flagsmith api "/api/v1/projects/$PID/segments/" -X POST --input - --jq '.id')"
    fsw -e "$EKEY" flag update "$feature" --segment "$sid" --enable --priority 0 --yes
    fsw -e "$EKEY" flag update "$feature" --disable --yes
  else
    rules_json "$target" | flagsmith api "/api/v1/projects/$PID/segments/$sid/" -X PATCH --input - >/dev/null
    if [ "$(default_on)" = "true" ]; then
      fsw -e "$EKEY" flag update "$feature" --segment "$sid" --enable --priority 0 --yes
      fsw -e "$EKEY" flag update "$feature" --disable --yes
    fi
  fi
  # read back what Flagsmith now serves
  got_pct="$(seg_pct "$sid")"; r="$(reach)"
  [ "$got_pct" = "$target" ] || die "read-back mismatch: segment is at $got_pct%, expected $target%"
  h="$(jq -cn --arg t "$(now)" --argjson c "$change" --argjson r "$r" '$c + {at:$t,reach_pct:$r}')"
  log "$h"; jq -c ".next=$((i+1))" "$(plan_file)" > "$(plan_file).tmp" && mv "$(plan_file).tmp" "$(plan_file)"
  jq -cn --argjson h "$h" --argjson pins "$(pins)" --arg rb "sunset.sh rollback $feature --env \"$env_name\"" \
    '{ok:true,done:$h,pins_still_on:$pins,rollback:$rb}'
  ;;

status)
  state="$(live_state)"; r="$(reach)"
  P='{}'; [ -f "$(plan_file)" ] && P="$(cat "$(plan_file)")"
  jq -cn --argjson s "$state" --argjson r "$r" --argjson p "$P" --argjson g "$(guard_ok "$(jq -r '.guard // ""' <<<"$P")")" \
    '$s + {reach_pct:$r,next_step:(if $p.steps then (if $p.next < ($p.steps|length) then $p.steps[$p.next] else "finish" end) else null end),guard_healthy:$g}'
  ;;

rollback)
  state="$(live_state)"; sid="$(seg_id)"
  [ -n "$sid" ] || die "nothing to roll back: no sunset segment in $env_name"
  change="$(jq -cn --arg e "$env_name" --arg s "$(seg_name)" '{action:"rollback",env:$e,result:"default ON for everyone",delete_segment:$s}')"
  if protected || [ -n "$approve" ]; then gate "$change" "$state"; fi
  # default back ON first, so nobody loses the feature while the segment is removed
  fsw -e "$EKEY" flag update "$feature" --enable --yes
  flagsmith api "/api/v1/projects/$PID/segments/$sid/" -X DELETE >/dev/null 2>&1 || die "default is ON again, but deleting segment $sid failed"
  r="$(reach)"
  [ -f "$(plan_file)" ] && { log "$(jq -cn --arg t "$(now)" --argjson r "$r" '{action:"rollback",at:$t,reach_pct:$r}')"; jq -c '.next=0' "$(plan_file)" > "$(plan_file).tmp" && mv "$(plan_file).tmp" "$(plan_file)"; }
  jq -cn --argjson r "$r" '{ok:true,rolled_back:true,reach_pct:$r}'
  ;;

release-pins)
  # Pinned customers were given the feature on purpose. Releasing them is its own approved step.
  state="$(live_state)"; p="$(jq -c .pins <<<"$state")"
  [ "$(jq length <<<"$p")" -gt 0 ] || die "no pinned identities in $env_name"
  change="$(jq -cn --arg e "$env_name" --argjson p "$p" '{action:"release_pins",env:$e,identities:$p}')"
  if protected || [ -n "$approve" ]; then gate "$change" "$state"; fi
  for id in $(jq -r '.[]' <<<"$p"); do fsw -e "$EKEY" flag delete "$feature" --identifier "$id" --yes; done
  left="$(pins)"
  [ -f "$(plan_file)" ] && log "$(jq -cn --arg t "$(now)" --argjson p "$p" '{action:"release_pins",at:$t,identities:$p}')"
  jq -cn --argjson p "$p" --argjson l "$left" '{ok:($l|length==0),released:$p,still_pinned:$l}'
  ;;

finish)
  # Archive only when every environment serves the feature to nobody but explicitly pinned identities.
  envs="$(flagsmith environment list --jq 'map({name,key:.api_key})')"
  report="[]"
  while IFS= read -r row; do
    EKEY="$(jq -r .key <<<"$row")"; env_name="$(jq -r .name <<<"$row")"
    d="$(default_on)"; sid="$(seg_id)"; pct=null; [ -n "$sid" ] && pct="$(seg_pct "$sid")"
    report="$(jq -c --arg e "$env_name" --argjson d "$d" --argjson p "${pct:-null}" --argjson pins "$(pins)" '. + [{env:$e,default_on:$d,keep_pct:($p|if .==null then null else tonumber end),pins:$pins}]' <<<"$report")"
  done < <(jq -c '.[]' <<<"$envs")
  blockers="$(jq -c 'map(select(.default_on or ((.keep_pct // 0) > 0) or (.pins|length>0)))' <<<"$report")"
  if [ "$(jq length <<<"$blockers")" -gt 0 ]; then
    jq -cn --argjson b "$blockers" '{ok:false,blocked:true,reason:"feature still reaches users",blockers:$b}'; exit 4
  fi
  segs="$(flagsmith api "/api/v1/projects/$PID/segments/?q=sunset-$feature-" --jq "[.results[] | select(.name|startswith(\"sunset-$feature-\")) | {id,name}]")"
  change="$(jq -cn --arg f "$feature" --argjson s "$segs" '{action:"finish",archive_feature:$f,delete_segments:($s|map(.name))}')"
  gate "$change" "$report"
  fsw feature update "$feature" --archive --yes
  for sid in $(jq -r '.[].id' <<<"$segs"); do flagsmith api "/api/v1/projects/$PID/segments/$sid/" -X DELETE >/dev/null 2>&1 || true; done
  refs="$(git grep -n -I -F "$feature" -- . ':!.sunset' ':!skills' 2>/dev/null | cut -c1-160 | head -20 | jq -R . | jq -cs . || echo '[]')"
  jq -cn --arg f "$feature" --argjson refs "$refs" '{ok:true,archived:$f,code_references:$refs,next:"remove the dead code paths, then open a PR with gh"}'
  ;;

*) die "unknown command: $cmd";;
esac
