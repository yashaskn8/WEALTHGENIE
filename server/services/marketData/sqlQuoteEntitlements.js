import { getFinancialPostgresPool } from '../../postgres/connection.js';
import { resolveSourceRights } from '../postTaxSourceRights.js';
import { UPSTOX_QUOTE_RIGHTS_URL } from './marketDataSourceUrls.js';

export function sqlQuoteEntitlementsEnabled(env = process.env) {
  return env.MARKET_DATA_SQL_QUOTE_ENTITLEMENTS_ENABLED === 'true';
}

/**
 * Bounded bridge for the canonical, non-persisted Upstox quote API only.
 * No in-memory permission cache: check the database at access and publication.
 * The SQL grant must match the same canonical source and immutable receipt.
 */
export async function hasCurrentSqlQuoteEntitlement(url, env = process.env, {
  getPool = getFinancialPostgresPool,
} = {}) {
  if (!sqlQuoteEntitlementsEnabled(env)
    || env.UPSTOX_PUBLIC_MARKET_DATA_LICENSE_CONFIRMED !== 'true'
    || env.FINANCIAL_POSTGRES_ENABLED !== 'true'
    || env.NODE_ENV === 'test' || env.CI === 'true' || env.GITHUB_ACTIONS === 'true') return false;
  const source = resolveSourceRights({ provider: 'UPSTOX', url });
  if (source.sourceId !== 'UPSTOX_QUOTES_V3' || source.url !== UPSTOX_QUOTE_RIGHTS_URL) return false;
  try {
    const pool = await getPool(env);
    if (!pool) return false;
    const { rows } = await pool.query(`
      SELECT EXISTS (
        SELECT 1 FROM finance.provider_rights r
        JOIN finance.provider_entitlement_receipts e ON e.source_id=r.source_id
          AND e.issuer=r.verification_issuer AND e.grant_id=r.verification_claim_id
          AND e.revision=r.verification_revision AND e.receipt_sha256=r.entitlement_receipt_sha256
          AND e.result_state='VERIFIED'
        WHERE r.source_id=$1 AND r.endpoint_url=$2
          AND r.verification_state='VERIFIED' AND r.revoked_at IS NULL
          AND r.reviewed_at IS NOT NULL AND r.reviewed_at<=clock_timestamp()
          AND r.verification_expires_at>clock_timestamp()
          AND (r.expires_at IS NULL OR r.expires_at>clock_timestamp())
          AND r.access_allowed AND r.extraction_allowed AND r.storage_allowed
          AND r.derivation_allowed AND r.public_display_allowed
          AND r.commercial_use_allowed AND r.redistribution_allowed
          AND r.retention_seconds>0
      ) AS allowed
    `, [source.sourceId, UPSTOX_QUOTE_RIGHTS_URL]);
    return rows.length === 1 && rows[0].allowed === true;
  } catch {
    // No credential-bearing database error or raw grant enters API output.
    return false;
  }
}
