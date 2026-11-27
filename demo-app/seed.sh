#!/usr/bin/env bash
# Put the demo back to its starting point: classic-export ON for everyone in every environment,
# one pinned enterprise customer (acme-corp) in Production, no sunset segments, no .sunset state.
# Needs FLAGSMITH_PROJECT and CLI auth (see README). Idempotent.
set -euo pipefail
export FLAGSMITH_NO_INPUT=1
F=classic-export
PID="$(flagsmith project get "$FLAGSMITH_PROJECT" --jq .id)"

if flagsmith feature get "$F" --jq .id >/dev/null 2>&1; then
  flagsmith feature update "$F" --unarchive --yes >/dev/null 2>&1 || true
else
  flagsmith feature create "$F" --enabled --description "Old CSV export, being retired" >/dev/null
fi

for sid in $(flagsmith api "/api/v1/projects/$PID/segments/" --jq "[.results[] | select(.name|startswith(\"sunset-$F-\")) | .id] | .[]"); do
  flagsmith api "/api/v1/projects/$PID/segments/$sid/" -X DELETE >/dev/null
done

for key in $(flagsmith environment list --jq '.[].api_key'); do
  flagsmith -e "$key" flag update "$F" --enable --yes >/dev/null
  for id in $(flagsmith -e "$key" flag list --feature "$F" --identities --jq '.[].identifier'); do
    flagsmith -e "$key" flag delete "$F" --identifier "$id" --yes >/dev/null
  done
done

PROD="$(flagsmith environment list --jq 'map(select(.name=="Production"))[0].api_key')"
flagsmith -e "$PROD" flag update "$F" --identifier acme-corp --enable --yes >/dev/null
rm -rf .sunset
echo '{"ok":true,"seeded":"classic-export ON everywhere, acme-corp pinned in Production"}'
