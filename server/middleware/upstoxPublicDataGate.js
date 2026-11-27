import { sendError } from './errorHandler.js';
import { isUpstoxPublicDistributionAllowed } from '../services/marketData/upstoxDistributionPolicy.js';
import { isMarketDataProductionUseAllowed } from '../services/marketData/marketDataRights.js';
import { hasCurrentSqlQuoteEntitlement, sqlQuoteEntitlementsEnabled } from '../services/marketData/sqlQuoteEntitlements.js';
import { UPSTOX_QUOTE_RIGHTS_URL } from '../services/marketData/marketDataSourceUrls.js';
import { isUpstoxOnlyMarketDataMode } from '../services/marketDataService.js';

/**
 * Public Upstox-derived output requires both the operator's enablement flag
 * and exact source-rights approval. The flag cannot grant the source rights.
 */
export function createUpstoxPublicDataGate({
  env = process.env,
  requiresUpstox = false,
  allowSqlQuoteEntitlements = false,
  allowUnavailableTwoProviderMode = false,
  marketDataTestFixtureRightsCapability = null,
} = {}) {
  return function upstoxPublicDataGate(req, res, next) {
    // These routes have their own source-rights checks and can return an
    // unavailable market DTO while profile/recommendation work continues.
    // Direct Upstox quote publication must still use the strict gate.
    if (!requiresUpstox && allowUnavailableTwoProviderMode && isUpstoxOnlyMarketDataMode(env)) return next();
    const primaryProvider = String(env.MARKET_DATA_PRIMARY_PROVIDER || 'NSE').trim().toUpperCase();
    const usesUpstox = requiresUpstox || primaryProvider === 'UPSTOX' || isUpstoxOnlyMarketDataMode(env);
    if (usesUpstox && !isUpstoxPublicDistributionAllowed(env)) {
      return sendError(
        req,
        res,
        503,
        'Upstox market-data output is disabled until public distribution permission is verified.',
        'UPSTOX_PUBLIC_DISTRIBUTION_DISABLED',
      );
    }
    if (usesUpstox && allowSqlQuoteEntitlements && sqlQuoteEntitlementsEnabled(env)) {
      return hasCurrentSqlQuoteEntitlement(UPSTOX_QUOTE_RIGHTS_URL, env).then(allowed => allowed
        ? next()
        : sendError(req, res, 503, 'Current registered quote permission is unavailable.', 'MARKET_DATA_SOURCE_RIGHTS_UNVERIFIED'));
    }
    if (usesUpstox && !isMarketDataProductionUseAllowed(
      'UPSTOX',
      UPSTOX_QUOTE_RIGHTS_URL,
      env,
      marketDataTestFixtureRightsCapability,
    )) {
      return sendError(
        req,
        res,
        503,
        'Upstox market data is unavailable because exact production source rights are not qualified.',
        'MARKET_DATA_SOURCE_RIGHTS_UNVERIFIED',
      );
    }
    return next();
  };
}
