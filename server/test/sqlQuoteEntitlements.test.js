import assert from 'node:assert/strict';
import test from 'node:test';
import { readFileSync } from 'node:fs';
import { hasCurrentSqlQuoteEntitlement } from '../services/marketData/sqlQuoteEntitlements.js';
import { buildUpstoxQuoteRequestUrl, UPSTOX_QUOTE_RIGHTS_URL } from '../services/marketData/marketDataSourceUrls.js';

const env = { NODE_ENV: 'development', MARKET_DATA_SQL_QUOTE_ENTITLEMENTS_ENABLED: 'true',
  UPSTOX_PUBLIC_MARKET_DATA_LICENSE_CONFIRMED: 'true', FINANCIAL_POSTGRES_ENABLED: 'true' };
const url = buildUpstoxQuoteRequestUrl(['NSE_INDEX|Nifty 50']);

test('direct quote SQL entitlement requires exact current scope and receipt', async () => {
  let queries = 0;
  const getPool = async () => ({ query: async (sql, params) => {
    queries++;
    assert.deepEqual(params, ['UPSTOX_QUOTES_V3', UPSTOX_QUOTE_RIGHTS_URL]);
    for (const required of ["r.verification_state='VERIFIED'", 'r.revoked_at IS NULL',
      'r.verification_expires_at>clock_timestamp()', 'r.endpoint_url=$2',
      'e.receipt_sha256=r.entitlement_receipt_sha256', 'r.redistribution_allowed',
      'r.retention_seconds>0']) assert.ok(sql.includes(required), required);
    return { rows: [{ allowed: queries === 1 }] };
  } });
  assert.equal(await hasCurrentSqlQuoteEntitlement(url, env, { getPool }), true);
  assert.equal(await hasCurrentSqlQuoteEntitlement(url, env, { getPool }), false);
  assert.equal(queries, 2);
});
test('wrong endpoint, disabled settings and CI do not access database', async () => {
  let queries = 0;
  const getPool = async () => { queries++; throw new Error('unexpected database call'); };
  for (const changed of [
    { MARKET_DATA_SQL_QUOTE_ENTITLEMENTS_ENABLED: 'false' },
    { UPSTOX_PUBLIC_MARKET_DATA_LICENSE_CONFIRMED: 'false' },
    { FINANCIAL_POSTGRES_ENABLED: 'false' }, { NODE_ENV: 'test' }, { CI: 'true' },
  ]) assert.equal(await hasCurrentSqlQuoteEntitlement(url, { ...env, ...changed }, { getPool }), false);
  for (const invalid of ['https://evil.example/v3/market-quote/quotes?instrument_key=x',
    'https://api.upstox.com/v3/market-quote/quotes', 'https://api.upstox.com/v2/market/holidays']) {
    assert.equal(await hasCurrentSqlQuoteEntitlement(invalid, env, { getPool }), false);
  }
  assert.equal(queries, 0);
});
test('missing rows and database errors fail closed', async () => {
  for (const rows of [[], [{ allowed: 'true' }], [{ allowed: false }], [{ allowed: true }, { allowed: true }]]) {
    assert.equal(await hasCurrentSqlQuoteEntitlement(url, env, {
      getPool: async () => ({ query: async () => ({ rows }) }),
    }), false);
  }
  assert.equal(await hasCurrentSqlQuoteEntitlement(url, env, {
    getPool: async () => { throw new Error('private credential'); },
  }), false);
});
test('only direct route opts into bridge and provider bypasses request cache', () => {
  const app = readFileSync(new URL('../app.js', import.meta.url), 'utf8');
  assert.ok(app.includes("app.use('/api/market-data', createMarketQuotesRouter({ env }))"));
  assert.ok(!app.includes("app.get('/api/market-data/quotes', createUpstoxPublicDataGate"));
  const route = readFileSync(new URL('../routes/marketQuotes.js', import.meta.url), 'utf8');
  const provider = readFileSync(new URL('../services/marketData/UpstoxMarketDataProvider.js', import.meta.url), 'utf8');
  const facade = readFileSync(new URL('../services/marketDataService.js', import.meta.url), 'utf8');
  assert.ok(route.includes('allowSqlQuoteEntitlements: true'));
  assert.ok(route.includes('useSqlQuoteEntitlements: true'));
  assert.ok(route.includes("private, no-store, max-age=0"));
  assert.ok(provider.includes('privateDemoAllowed || sqlMode'));
  assert.ok(facade.includes('sqlMode && rightsAllowed && !(await hasCurrentSqlQuoteEntitlement'));
});
