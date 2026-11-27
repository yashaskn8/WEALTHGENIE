# WealthGenie — feature activation and blockers

Verified configuration audit: 2026-10-20. This file records code-level flags,
not a claim that any cloud deployment, provider credentials or source permissions
have been exercised. See GitHub Actions for current test status.

## Enabled where prerequisites are present

| Capability | Effective selected configuration | Verification and constraints |
| --- | --- | --- |
| Read-only Plan Review | Local environment templates and `deploy/production/config-patch.yaml`: `AGENTIC_PLAN_REVIEW_ENABLED=true` | Requires MongoDB Phase 4/5 indexes, running worker and Redis in production. Startup/persistence checks fail closed. |
| Plan Review event streaming | Local templates and production overlay: `AGENT_STREAM_ENABLED=true` | Authenticated, run-owned SSE; route is unavailable unless Plan Review itself is enabled. |
| Plan Health scheduler | Dedicated Kubernetes worker overrides `PLAN_HEALTH_SCHEDULER_ENABLED=true` | API base ConfigMap remains false; worker owns schedules and verifies indexes. |
| Agent worker | Dedicated Kubernetes worker overrides `AGENT_WORKER_ENABLED=true` | API replicas correctly remain false in external mode; this is not a disabled user feature. |
| Primary model gateway | Production API override uses `LLM_DEFAULT_PROVIDER=api`, `LLM_PRIMARY_PROVIDER=GROQ` | Requires provisioned server-side credentials; mock stays scoped to Kind/ML. |
| Gemini failover | Production overlay opts into `LLM_GEMINI_FALLBACK_ENABLED=true` | Only classified transient Groq outages, durable budget reservation, max two attempts; no fallback for authentication, rate-limits, grounding/policy rejections, or absent primary credentials. |
| GenieProof claim preview | Server-authorized unsaved candidate extraction | Does not require signing keys, external-source rights, `VITE_GENIEPROOF_ENABLED`, or verified financial claims. |

## Blocked or intentionally opt-in (DO NOT flip to true without evidence)

| Capability / flag | Blocker / required next action |
| --- | --- |
| GenieProof signed passports | Ed25519 private/public signing key pair, key ID and authorized development/test workflow; production evidence-rights and signing review outstanding. |
| `UPSTOX_PUBLIC_MARKET_DATA_LICENSE_CONFIRMED` | Provider-specific rights to publish/redistribute exact market observations must be verified. A flag or API token is not proof. |
| `MARKET_EQUITY_HISTORY_STORE_ENABLED` | Licensed retention scope, identity-qualified ingestion and retention policy; never persist unauthorized provider responses. |
| `MARKET_DATA_MODE=LEGACY` | Do not silently force UPSTOX_ONLY for all products: not all investment products have matching Upstox instruments or qualified sources. |
| `MARKET_DATA_PRIVATE_DEMO_ENABLED`, `PRIVATE_MARKET_READ_ONLY_PROBE_ENABLED` | Deliberate loopback-only opt-in, authenticated read-only provider token, and isolated environment. |
| ResearchMesh A2A, deep/adaptive/live research | Authenticated research server, signed agent card, accepted search provider and live tool permissions; the configured `fixture` provider is not production search. |
| WebAuthn verifiable financial actions | Approved production identity, passkey challenge/receipts, recent authentication and key management. |
| Remote MCP production | Dedicated MCP JWT issuer, audience, scope, strong isolated secret, trusted TLS proxy/origins and Redis-backed capacity control. |
| Agent self-evolution and automatic promotion | Runtime self-evolution/automatic promotion prohibited by security policy; offline, manually approved evaluation only. |
| `MCP_LEGACY_SSE_ENABLED` | The legacy transport is removed and must stay disabled. |
| `MCP_DIRECT_TLS` | Keep false when TLS terminates at a trusted ingress rather than Node itself. |
| `AGENT_EVOLUTION_ENABLED`, `AGENT_RESEARCH_ENABLED` | Runtime exposes these general flags, but no end-to-end activation is established just by changing them; subordinate identity, A2A and worker requirements still apply. |

## Scope / status

- This register is **configuration evidence**, not real provider/production verification.
- The root/local environment examples are templates and do not overwrite deployed secrets.
- Keep failing functionality blocked with the actual code and dependency reason; do not
  substitute fake data, weaken tests, or mark the whole application production-ready.
- Production Redis readiness: both API and worker now require a shared
  `wealthgenie-secrets/REDIS_URL` plus matching `REDIS_PASSWORD`. Provide a
  managed `rediss://` endpoint; the actual connection and failover have not
  yet been exercised with the operator's Redis credentials. Kind uses its
  separate in-cluster Redis service.
- Pending work: qualify licensed market data and per-product sources; verify a real
  model provider and bounded fallback calls; exercise Plan Review through a live external
  worker; complete documented identity/signing prerequisites; green integration and security CI.

## 2026-10-28 main-branch release-blocker audit

This is a **source-and-CI evidence snapshot**, not a declaration that all features are gap-free, live integrations are exercised, or production release is authorized. All checks below refer to `main` merge commit `1899ad5a8f983037841ea1bf381f4ab023314356` unless otherwise stated. The snapshot must be refreshed after dependency remediation.

### Confirmed release blocker — Python supply chain (P0)

- [CI push run 40690202178](https://github.com/yashaskn8/Wealthgenie/actions/runs/40690202178) failed the Integration & Security **dependency audit release gate**: backend npm audit = success, frontend npm audit = success, Python pip-audit = failure.
- The Python audit reported `dnspython 2.8.0` (CVE-2026-114605; fixed in 2.9.0), `litellm 1.102.0` (CVE-2026-114612; fixed releases include 1.102.2), and `pymongo 4.18.2` (CVE-2026-106435; fixed in 4.18.3). These are actual reported dependency findings, not evidence of exploitation.
- Remediate against the authenticated upstream package releases on a **single, current `main` worktree**. Change version constraints as warranted and regenerate `ml-service/uv.lock`, `ml-service/requirements.txt`, `ml-service/requirements-agent-evolution-tests.txt`, and `ml-service/requirements-ci-audit.txt` with the repository's pinned `uv` commands. Run `node ml-service/scripts/validate_dependency_lock.js`, the ML test suite, strict dependency audit, and full CI at the **new final SHA**. Do not hand-edit hashes, relax `--require-hashes`, or ignore the newly identified CVEs.
- No dependency changes are claimed by this audit record. The affected package updates are **OPEN**, and production deployment remains **NO-GO** until verified.

### Other material, independently gated capabilities

| Capability | What is source-verified | Remaining qualification / release gate |
| --- | --- | --- |
| Financial universe and Top-3 / 250 reference families | The 95 additional entries are explicitly non-investable discovery archetypes; see `docs/research/financial-universe-qualification-audit-20261022.md` | Product-level issuer identity, availability, tax treatment, licensed provider rights, source freshness and investor suitability; do not pad shortlists or promote archetypes to securities |
| GenieProof signed financial claims | `GENIEPROOF_STATUS.json` records `BLOCKED_LEGAL` / `enabled:false`; unsaved read-only claim preview is a distinct capability | Independent Department of Posts source-reuse qualification, approved signing operation and deployment verification; no production activation |
| GenieVoice | Separate voice-hardening workflow was green for the indicated `main` commit; source-based adversarial checks are documented | Consented real-device audio, speech-provider retention/privacy approval, human accessibility and successful non-skipped production-like smoke verification |
| Household Runway | Adversarial CI gate was green at the indicated commit | External privacy, retention, Indian legal and deployment sign-off, real staging failover/load and user-comprehension testing; flags remain off by default |
| GenieDecision near-real-time monitoring | Owner-scoped event, preview, and replay contracts are documented and regression tested | Real worker heartbeat/leases, staging concurrency and restore measurements, source rights and privacy review; do not claim instantaneous or bank-verified data |
| GenieChat / RAG | CI AI/ML & RAG gate was green; trusted corpus is explicitly small and allowlisted | Live authenticated provider tests, rights review and a broader evidence-grounded benchmark before general financial-advisor claims |
| Plan Review / workers / market data | Configuration and fail-closed startup checks exist | Real production Redis/worker credentials, external provider permission and live staging behavior remain independently unverified |
| Branch governance / deployment | The default branch was `main`; CI/CD consolidation PR #81 merged at the stated SHA | `main` was reported **unprotected**; configure GitHub branch protection/rulesets and verify CI plus non-skipped deployment on a final clean SHA |

**Known-good test slices do not override a failing security gate.** No production feature flag should be flipped solely to satisfy a checklist, and source/licensing or regulator approval cannot be substituted by synthetic tests.

## 2026-11-28 local activation wiring update

This source-only update supersedes the older local configuration descriptions,
not the production release gates. The [full local launcher](full-local-features.md)
now requests GenieVoice and receipts, Runway, Cash Check and reconfirmation alerts,
Plan Review with model planning and streaming, Plan Health, financial SQL and
private architecture, local MCP, GenieProof/ProofBreak, GenieDecision monitoring,
A2A/ResearchMesh and live search, and WebAuthn. The standalone worker and research
service are separately started and checked; local API binding is loopback-only.
No actual runtime or deployment verification is implied.

Remaining independent opt-ins: personalized Top 3 advice (separate authorization),
scheduled market refresh (operator-approved sources), public market distribution,
durable equity-history storage and source entitlement registration. Production
GenieProof, production remote MCP, regulated advice, and production deployment
qualification remain gated. Legacy SSE and automatic runtime agent promotion are
not supported activation targets. The local private Upstox path is conditional on
an existing server credential.

The previously recorded Python findings named dnspython 2.8.0, litellm 1.102.0 and
pymongo 4.18.2. Current requirements.txt pins 2.9.0, 1.102.2 and 4.19.0
respectively; current clean dependency audit/CI status has not been independently
verified by this update.
