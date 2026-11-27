# Full local WealthGenie feature profile

Use the existing isolated Windows demo launcher from a current main checkout:

```powershell
git pull --ff-only origin main
.\scripts\start_local_demo.ps1 -EnableFullFeatures
```

This requests the implemented user-facing workspaces, voice tasks/receipts,
Plan Review, local MCP, GenieProof/ProofBreak, GenieDecision monitoring,
ResearchMesh (A2A, deep/adaptive research, live search) and WebAuthn
approvals in one launch. It does not certify a production deployment.

## Configure prerequisites outside Git

Use the project-root untracked `.env`. The launcher stops with the name
of the first missing required variable, not its value. Never place a real key
in a Vite variable, Git commit, screenshot or support chat. Reuse existing
keys for retained records; do not rotate them to fix a startup issue.

| Group | Required configuration |
| --- | --- |
| Financial SQL | FINANCIAL_POSTGRES_URL pointing to a dedicated loopback PostgreSQL database named wealthgenie_demo or wealthgenie-demo |
| Top 3 personalized product comparison | FINANCIAL_PERSONALIZED_ADVICE_ENABLED=true only after applicable advice authorization; independent of market-data permission |
| Runway | RUNWAY_INTEGRITY_SECRET, RUNWAY_EVIDENCE_KEY_V1 |
| Voice receipts | GENIEVOICE_RECEIPT_HASH_KEY |
| GenieProof | GENIEPROOF_SIGNING_PRIVATE_KEY, GENIEPROOF_SIGNING_PUBLIC_KEY, GENIEPROOF_SIGNING_KEY_ID |
| Decision monitor | GENIEDECISION_INTEGRITY_KEYS, GENIEDECISION_ACTIVE_KEY_ID |
| ResearchMesh | AGENT_A2A_DEV_TOKEN (32+ characters), AGENT_A2A_CARD_SIGNING_PRIVATE_KEY, AGENT_A2A_CARD_SIGNING_PUBLIC_JWK, RESEARCH_SEARCH_PROVIDER_URL (approved HTTPS search adapter) |
| WebAuthn | AUTHORIZATION_SIGNING_PRIVATE_KEY, AUTHORIZATION_SIGNING_PUBLIC_KEY, AUTHORIZATION_SIGNING_KEY_ID |
| Private quotes (optional) | UPSTOX_ANALYTICS_TOKEN or UPSTOX_ACCESS_TOKEN |

The optional RESEARCH_SEARCH_PROVIDER_TOKEN is sent only to the ResearchAgent
process. A market quote API is not automatically compatible with the research
search adapter. Its configured endpoint must return the existing research
search contract, not synthetic financial evidence.

Apply and verify the existing migrations only against the independently
verified isolated demo database, after backups and operator review. The
launcher does not create indexes, migrate financial records, or register
provider entitlements. Relevant runbooks:
[Plan Review](plan-review-recovery.md),
[GenieProof](genieproof-local-activation.md),
[Runway](../architecture/HOUSEHOLD_RUNWAY.md),
[financial architecture](../architecture/financial-architecture-v2.md),
[GenieDecision](../architecture/geniedecision-v3-live-production.md),
[provider entitlements](document-free-provider-entitlements.md).
Authorization persistence and voice receipt indexes also must pass the
existing runtime gates.

## Top 3 product coverage

The full profile already sets the PostgreSQL and financial architecture flags on
both frontend and backend. It now also forwards the separately authorized
FINANCIAL_PERSONALIZED_ADVICE_ENABLED setting from the root environment.
Use Where to Invest → Explore all 250 investment options → Check tailored top 3.
The product comparison returns two or three verified, distinct, suitable products,
not arbitrary issuer examples. Run the existing read-only `npm run finance:top3:audit --prefix server`
against the configured database to measure coverage; 250 categories do not imply
750 verified products. Source rights, product identity, current observations,
profile eligibility and advice authorization remain independently enforced.

## Additional activation

Full mode explicitly requests Cash Check reconfirmation alerts, the Plan Health scheduler,
and the existing live NVIDIA-backed Plan Review model planner. Live model calls require a usable
credential and the existing budget/grounding gates; this configuration does not guarantee success.
If the exact scheduled market sources and retention scope are approved, the root environment
may explicitly set `MARKET_DATA_REFRESH_ENABLED=true` to schedule the existing jobs.
The scheduler does not register provider permissions or enable equity-history storage by itself.

## Licensed market-data configuration (no agreement upload)

The full profile now forwards operator-selected provider mode, distribution confirmation,
historical storage, benchmark storage, retention limits and ingestion allowlists from the
private root environment. Previously the launcher forced the default provider and
distribution flag irrespective of local settings. If the licensed provider is Upstox,
the operator may select UPSTOX_ONLY and UPSTOX_PUBLIC_MARKET_DATA_LICENSE_CONFIRMED=true.
The token stays server-side. This selects the adapter; it is not a source grant.

Only enable MARKET_EQUITY_HISTORY_STORE_ENABLED and MARKET_BENCHMARK_QUOTE_STORE_ENABLED
when the grant covers those operations. Supply the approved retention period as
MARKET_EQUITY_HISTORY_RETENTION_DAYS (1–365) and
MARKET_BENCHMARK_QUOTE_RETENTION_SECONDS (1–86400), respectively.
MARKET_EQUITY_HISTORY_TARGETS is an optional bounded allowlist described in
[qualified-market-history.md](qualified-market-history.md).

Run the read-only `npm run market:doctor --prefix server` with the same server
environment to see exact source-rights blockers. The current market-data
runtime reads the static source register, whereas the financial product SQL
pipeline reads registered signed grants. Registering a SQL entitlement alone
does not upgrade the separate static market-data register. For direct canonical quotes only,
`MARKET_DATA_SQL_QUOTE_ENTITLEMENTS_ENABLED=true` opts into the new SQL bridge.
It requires the explicit distribution confirmation, enabled financial PostgreSQL and the
current exact signed grant. Historical, stored and aggregated paths still require their own
runtime integration; do not fabricate a grant or mark
unknown source records approved. See [document-free provider entitlements](document-free-provider-entitlements.md).
The confidential agreement never needs to be included in this workflow.

## Integrated startup and hard-coded configuration fixes

The frontend uses relative `/api` requests through Vite's configured loopback
proxy, so authentication cookies, CSRF handling and the localhost WebAuthn
origin remain aligned. The launcher accepts `-WorkerPort` and
`-ResearchPort` in addition to backend/frontend ports; all local service
ports must be distinct. The isolated MongoDB sentinel and database identity
remain deliberate fixed safety boundaries.

Set the root `LLM_PRIMARY_PROVIDER` to the intended supported provider
(`NVIDIA_NIM`, `GROQ` or `GEMINI`). The matching server credential is
required in full mode; model names are forwarded when provided. The default
remains NVIDIA_NIM for the existing local profile. A configured key does not
prove inference works. The existing model budget and fallback policies apply.

The launcher verifies ResearchAgent readiness and then uses the actual client
with its pinned public JWK to verify the signed Agent Card and interface before
starting the external worker. Only ResearchAgent needs the card signing private
key. No research query or paid model call is made by that verification.
The worker readiness gate rejects an expired GenieDecision heartbeat.

GenieVoice's SIP what-if comparison now offers an explicitly selected task
receipt when both API and UI receipt flags are enabled. Receipt saving defaults
off per task. It uses the existing recorded-preview API and retains metadata
and hashes, not the calculation values; the existing seven-day retention applies.
Startup rejects missing or reused receipt keys and missing indexes before
serving requests. Invalid receipt responses never display comparison results.

These are integration changes, not proof of a deployed production release.
Historical and stored market-data entitlement integration, full product evidence,
production GenieProof qualification, remote MCP identity and complete E2E tests
remain separate release gates.

## Automatic integration regression gate

The existing CI workflow now explicitly runs the health, launcher, production
flag packaging, SQL quote-entitlement and voice-receipt test suites before
the broader regression suite. Frontend lint, tests and production build remain
part of the same CI workflow. It uses disposable test services, not private
provider credentials, and cannot approve or manufacture production evidence.

The API's readiness endpoint now checks current PostgreSQL connectivity when
enabled, private finance indexes, and GenieVoice receipt storage. Concurrent
requests share an in-flight check; no successful result is cached after it
settles. Failures yield HTTP 503 with bounded, non-secret reason strings.
An idle PostgreSQL client disconnection is handled without an uncaught pool
error. Later readiness checks can recover without a manual feature toggle.
The startup script also checks the actual same-origin frontend API proxy and,
for a clean checkout, the build SHA returned by Express. Cash Check flags are
paired; an explicit frontend disable is honored in development too.

These checks do not restart unknown processes, auto-apply database migrations,
rotate secrets, grant provider rights, or enable production features that have
not been qualified. A failing check requires investigation; a passing source
contract is not a substitute for authenticated end-to-end testing.

## Process layout and verification

- API: 127.0.0.1:5001 by default; frontend: localhost:5174 by default.
- ResearchAgent: loopback port 5088; local research tasks are ephemeral.
- External agent worker: loopback health port 5050; starts ProofBreak and
  Decision monitoring. The API does not also run an embedded agent worker.
- WebAuthn: use the exact localhost frontend origin printed by the launcher.
  Enroll a real passkey; no development-approval substitute is selected.
- Decision monitoring remains per-user/per-scenario opt-in.
- A successful health probe verifies readiness, not real research, live quotes,
  financial accuracy, successful passkey enrollment, or production approval.

Stop old launcher-owned processes gracefully before switching profiles or
pulling another revision. Occupied unverified ports are rejected rather than
automatically killing existing services. If the launcher exits during startup,
inspect the named logs and stop any processes it started before retrying.

## Deliberately not activated

Unqualified public provider redistribution, unqualified product data, production
GenieProof signing, real financial transactions, removed MCP SSE transport,
live agent self-evolution, and automatic promotion remain outside this local
profile. Your actual provider grant must be registered for the exact licensed
operations and sources. Existing signature, authorization, provenance,
retention and expiry checks remain intact. No source-rights evidence is
invented by switching on a feature.
