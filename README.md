# flagsmith-sunset

Retire a live feature safely with Flagsmith. Every flag tool helps you launch a feature; this one helps you take one away.

> Work in progress for Toggle Wars (WeMakeDevs × Flagsmith), entered in Track 03 (Build on Open Source Flagsmith) and Track 04 (Flagsmith Agent Skills).

## What it will do

1. Find who still gets the feature.
2. Ramp it down in steps (100% → 50% → 10% → 0%), checking a guardrail between steps.
3. Ask a human before every production change, with a one-command rollback ready.
4. Archive the flag at 0%.
5. Open the pull request that deletes the dead code.

## Run self-hosted Flagsmith

**In GitHub Codespaces (no local Docker needed):** click **Code → Codespaces → Create codespace**. Flagsmith starts automatically on port 8000.

**With local Docker:**

```sh
docker compose up -d
```

Then open http://localhost:8000. On first visit, sign up to create the admin account.
