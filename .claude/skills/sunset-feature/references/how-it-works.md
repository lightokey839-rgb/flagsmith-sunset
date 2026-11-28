# How sunset.sh works

## Ramp-down mechanics

- The first `step` in an environment creates a feature-specific segment `sunset-<feature>-<env>` with one `PERCENTAGE_SPLIT` condition (keep X% of identities).
- It turns the flag ON for that segment (priority 0) and then turns the environment default OFF. Users outside the segment lose the feature; users inside keep it.
- Later steps only lower X. Percentage splits hash the identity, so the users who keep the feature at 10% are a subset of those who kept it at 50%: nobody flips back and forth.
- Identity overrides ("pins") always win over segments, so pinned customers keep the feature until `release-pins`.
- `rollback` turns the default back ON first (so nobody loses the feature mid-rollback), then deletes the segment.

## Measuring reach

`reach_pct` evaluates the flag for a fixed synthetic sample (`sunset-probe-1..N`, default 100) with `flagsmith evaluate --identity`, without persisting identities. The same sample is used every run, so steps are comparable.

## Read-back

After every write, the script reads the segment back from Flagsmith and re-measures reach. If the stored percentage is not the one it wrote, it fails instead of reporting success.

## Approval codes

For production (environment name matches `SUNSET_PROTECTED`, default `prod`), a write first prints the change and a code: the first 8 hex characters of `sha256(change | live state)`. The live state includes the default, the current keep percentage and the pinned identities. If anyone changes the flag before the code is used, the code no longer matches and the write is refused as stale.

## Workaround for a CLI bug

`PERCENTAGE_SPLIT` conditions need `"property": null`. The Flagsmith CLI v2.0.0 `--rules` option drops null fields, and the API then answers 500. The script therefore writes segments with `flagsmith api` and a JSON body.

## State

`.sunset/<feature>.<env>.json` holds the plan (steps, next step, guardrail) and a history of each step with its time and measured reach. Flagsmith stays the source of truth; the file only records what happened.
