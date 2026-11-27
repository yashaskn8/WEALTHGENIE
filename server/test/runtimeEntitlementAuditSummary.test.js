import assert from 'node:assert/strict';
import test from 'node:test';
import { summarizeRuntimeEntitlements } from '../scripts/runtimeEntitlementAuditSummary.js';

const sources = [
  {
    "sourceId": "quotes",
    "capability": "quote",
    "endpointUrl": "https://example.test/quote?instrument={key}",
    "staticRegistryApproved": false
  },
  {
    "sourceId": "history",
    "capability": "history",
    "endpointUrl": "https://example.test/history",
    "staticRegistryApproved": false
  }
];
const row = {
  "source_id": "quotes",
  "endpoint_url": "https://example.test/quote?instrument={key}",
  "current_verified_grant": true,
  "full_operation_scope": true,
  "retention_seconds": "3600",
  "private_secret": "DO_NOT_ECHO"
};
test('registered rights and runtime permission remain distinct', () => {
  const report = summarizeRuntimeEntitlements(sources, [row]);
  assert.equal(report.sqlVerifiedCount, 1);
  assert.equal(report.staticRegistryApprovedCount, 0);
  assert.equal(report.runtimeBridgeRequiredCount, 1);
  assert.equal(report.sources[1].sqlStatus, 'MISSING');
  assert.equal(report.sources[0].retentionSeconds, 3600);
  assert.equal(report.runtimeAuthorizationChanged, false);
  assert.doesNotMatch(JSON.stringify(report), /DO_NOT_ECHO/);
});
test('wrong endpoints, revoked or expired grants and missing scope never qualify', () => {
  for (const [change, status] of [
    [{endpoint_url:'https://other.test/quote'}, 'ENDPOINT_MISMATCH'],
    [{current_verified_grant:false}, 'NOT_CURRENTLY_VERIFIED'],
    [{full_operation_scope:false}, 'INSUFFICIENT_SCOPE'],
  ]) {
    const report = summarizeRuntimeEntitlements(sources, [{...row,...change}]);
    assert.equal(report.sources[0].sqlStatus, status);
    assert.equal(report.sqlVerifiedCount, 0);
  }
  assert.throws(() => summarizeRuntimeEntitlements(sources, [row,row]), /DUPLICATE/);
});
