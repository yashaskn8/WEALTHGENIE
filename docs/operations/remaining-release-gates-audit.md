# Remaining release gates — implementation audit

This audit records source inspection and isolated logic checks, not production certification.
The full local profile remains documented in [full-local-features.md](full-local-features.md).

## Market data and confidential permissions

The Upstox public-route gate now checks the canonical quote endpoint template rather
than the bare URL that could never match the required query parameter. This does
not approve the endpoint. Upstox's V3 [quote](https://upstox.com/developer/api-documentation/get-full-market-quote-v3/),
[history](https://upstox.com/developer/api-documentation/v3/get-historical-candle-data/),
[market timings](https://upstox.com/developer/api-documentation/get-market-timings/)
and [instrument identity](https://upstox.com/developer/api-documentation/instruments/)
contracts are distinct. A data feed or API token does not supply issuer terms,
tax classifications or coverage of every investment category.

With the actual server environment already provisioned privately, run:

```sh
npm run market:doctor --prefix server
npm run market:rights:audit --prefix server
npm run finance:top3:audit --prefix server
```

These are read-only diagnostics, not permission registration or live provider
probes. The second command compares the five canonical Upstox source IDs with
current SQL entitlements and their immutable receipt ledger. It distinguishes
missing, mismatched, unverified and insufficient-scope grants, and reports
registered grants still disconnected from the runtime authority. It does not
read confidential approval documents. Its DB role needs read-only access to
the two finance entitlement tables. Exit code 2 means blocked or unavailable.
All commands require the intended database configuration; never paste DSNs or tokens.

The remaining runtime bridge must consult the authoritative grants at source
access and publication, recheck rights on retained/cached data, enforce the
shortest applicable retention/expiry, and preserve revocation. Do not use a
global boolean, a stale process-wide permission cache, or a self-issued provider
receipt as proof. Existing SQL grant registration is described in
[document-free-provider-entitlements.md](document-free-provider-entitlements.md).
A bounded first bridge is now implemented for direct canonical Upstox quotes only.
It requires `MARKET_DATA_SQL_QUOTE_ENTITLEMENTS_ENABLED=true`, enabled financial PostgreSQL,
explicit distribution confirmation, a configured server credential and a current exact signed
SQL grant with its matching immutable receipt. It rechecks grants before fetching and before
publication, bypasses the provider cache and returns no-store responses. It is not yet used by
market-context aggregation, history, scheduled ingestion, stored quotes or recommendations.
The diagnostic still reports the static registry independently for those paths.
The authenticated investment technical-evidence UI now offers a manual `Refresh licensed live quotes`
action for NIFTY 50 and India VIX. The UI does not automatically call the provider or replace retained
history with live quotes. It clears prior values before a refresh and on a failed response. The new code
requires full integration and real-provider tests before deployment.

## Top 3 coverage

The existing coverage report now includes families with exactly two verified
candidates in its list of incomplete three-product slots. The minimum two-product
comparison and maximum of three remain unchanged. A 250-family catalog is not
evidence of 750 independently qualified products. Use the existing evidence
queue, qualification and provider-permission pipeline; do not pad results.
Data licensing does not establish authorization to give personalized advice.

## Production GenieProof

The runtime expressly rejects production even with flags and signing keys set.
GENIEPROOF_STATUS.json records a separate Department of Posts source-reuse gate.
Production launch requires the independent evidence qualification, signing
and privacy controls in the existing release runbooks. The local research
prototype is not a substitute.

## Remote MCP and governed evolution

Remote MCP requires its dedicated JWT issuer, audience, scope and isolated
secret, allowed hosts/origins, a trusted TLS boundary and distributed Redis
capacity control. The runtime validates these prerequisites. Follow the
[official MCP authorization guidance](https://ts.sdk.modelcontextprotocol.io/v2/serving/authorization)
for audience-bound tokens. Verify the actual configured identity provider and
negative authorization tests before opening a network endpoint. Retain
Streamable HTTP, not removed legacy SSE.

Use the governed offline/manual workflow described in
[ci-cd-consolidation.md](ci-cd-consolidation.md) for agent evolution. It requires
pinned dependencies, a signed independent holdout bundle and explicitly
configured providers. Automatic promotion remains disabled; human approval
and evaluation are not dead code.

## Dead-code cleanup and release verification

A confirmed unused local variable in the Top 3 coverage summary was removed.
The legacy SSE rejection, deprecated exported compatibility alias and retired
tax endpoint contracts are not proven dead. Do not delete them based on a
search count alone.

On a complete checkout, run static analysis on both server and React packages,
with all worker, CLI, Vite, dynamic route and test entry points accounted for.
[Knip's project-file guidance](https://knip.dev/guides/configuring-project-files)
and [production mode](https://knip.dev/features/production-mode) explain why
entry points matter. Review Python imports and dynamically registered modules
separately. Treat tool reports as candidates; verify deletion with lint, build,
tests and integration CI. A full checkout and dependency install were unavailable
in this audit. No dependency-wide cleanup or final CI pass is claimed.

## Automated integration follow-up

The primary CI workflow explicitly gates the new connectivity regression
suites. Enabled PostgreSQL, private finance and voice-receipt dependencies are
now rechecked by the live API readiness endpoint. The local launcher tests the
actual browser API proxy and its clean-checkout build identity. These changes
reduce configuration drift and false-ready reports; they do not establish
permission scope, complete the historical/aggregated market entitlement bridge,
or prove a production deployment.
