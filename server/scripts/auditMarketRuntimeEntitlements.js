import 'dotenv/config';
import { Pool } from 'pg';
import { createFinancialPostgresPoolOptions } from '../postgres/poolConfig.js';
import { evaluateMarketDataProductionRights } from '../services/marketData/marketDataRights.js';
import { summarizeRuntimeEntitlements } from './runtimeEntitlementAuditSummary.js';
import {
  UPSTOX_QUOTE_RIGHTS_URL, UPSTOX_HISTORICAL_CANDLE_V3_RIGHTS_URL,
  UPSTOX_TRADING_HOLIDAYS_URL, UPSTOX_NSE_MARKET_STATUS_URL,
  UPSTOX_MARKET_TIMINGS_RIGHTS_URL,
} from '../services/marketData/marketDataSourceUrls.js';

// This operator-only command makes no provider calls and never updates rights.
// Use a least-privilege PostgreSQL read role, not an entitlement-writer role.
const sources = [
  ['quotes', UPSTOX_QUOTE_RIGHTS_URL],
  ['dailyHistory', UPSTOX_HISTORICAL_CANDLE_V3_RIGHTS_URL],
  ['holidays', UPSTOX_TRADING_HOLIDAYS_URL],
  ['exchangeStatus', UPSTOX_NSE_MARKET_STATUS_URL],
  ['sessionTimings', UPSTOX_MARKET_TIMINGS_RIGHTS_URL],
].map(([capability, endpointUrl]) => {
  const rights = evaluateMarketDataProductionRights('UPSTOX', endpointUrl);
  return { capability, endpointUrl, sourceId: rights.sourceId,
    staticRegistryApproved: rights.productionUseAllowed };
});
if (!process.env.FINANCIAL_POSTGRES_URL) {
  process.stderr.write('FINANCIAL_POSTGRES_URL_REQUIRED\n');
  process.exitCode = 2;
} else {
  let pool;
  try {
    pool = new Pool(createFinancialPostgresPoolOptions(process.env, { max: 1 }));
    const { rows } = await pool.query(`
      SELECT r.source_id, r.endpoint_url, r.retention_seconds,
        COALESCE(r.verification_state='VERIFIED'
          AND r.reviewed_at IS NOT NULL AND r.reviewed_at<=now()
          AND r.revoked_at IS NULL AND r.verification_expires_at>now()
          AND (r.expires_at IS NULL OR r.expires_at>now())
          AND EXISTS (
            SELECT 1 FROM finance.provider_entitlement_receipts e
            WHERE e.source_id=r.source_id AND e.issuer=r.verification_issuer
              AND e.grant_id=r.verification_claim_id AND e.revision=r.verification_revision
              AND e.receipt_sha256=r.entitlement_receipt_sha256 AND e.result_state='VERIFIED'
          ), false) AS current_verified_grant,
        COALESCE(r.access_allowed AND r.extraction_allowed AND r.storage_allowed
          AND r.derivation_allowed AND r.public_display_allowed
          AND r.commercial_use_allowed AND r.redistribution_allowed
          AND r.retention_seconds>0, false) AS full_operation_scope
      FROM finance.provider_rights r WHERE r.source_id=ANY($1::text[])
    `, [sources.map(source => source.sourceId)]);
    const report = summarizeRuntimeEntitlements(sources, rows);
    process.stdout.write(JSON.stringify(report, null, 2) + '\n');
    if (report.sqlVerifiedCount !== sources.length
      || report.staticRegistryApprovedCount !== sources.length) process.exitCode = 2;
  } catch {
    // Deliberately exclude raw connection errors, DSNs and receipt contents.
    process.stderr.write('RUNTIME_ENTITLEMENT_AUDIT_UNAVAILABLE\n');
    process.exitCode = 2;
  } finally { if (pool) await pool.end(); }
}
