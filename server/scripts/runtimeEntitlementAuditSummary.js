// Read-only comparison. No grant mutation or runtime authorization is performed here.
export function summarizeRuntimeEntitlements(expectedSources, rows) {
  if (!Array.isArray(expectedSources) || expectedSources.length === 0 || !Array.isArray(rows)) throw new TypeError('INVALID_RUNTIME_ENTITLEMENT_AUDIT_INPUT');
  const byId = new Map();
  for (const row of rows) {
    if (!row || typeof row.source_id !== 'string' || byId.has(row.source_id)) throw new Error('INVALID_OR_DUPLICATE_RUNTIME_ENTITLEMENT_ROW');
    byId.set(row.source_id, row);
  }
  const seen = new Set();
  const sources = expectedSources.map(source => {
    if (!source || typeof source.sourceId !== 'string' || !source.sourceId || seen.has(source.sourceId) || typeof source.endpointUrl !== 'string' || typeof source.staticRegistryApproved !== 'boolean') throw new Error('INVALID_RUNTIME_SOURCE_INVENTORY');
    seen.add(source.sourceId);
    const row = byId.get(source.sourceId);
    let sqlStatus = 'MISSING';
    if (row) {
      if (row.endpoint_url !== source.endpointUrl) sqlStatus = 'ENDPOINT_MISMATCH';
      else if (row.current_verified_grant !== true) sqlStatus = 'NOT_CURRENTLY_VERIFIED';
      else if (row.full_operation_scope !== true) sqlStatus = 'INSUFFICIENT_SCOPE';
      else sqlStatus = 'VERIFIED_FULL_SCOPE';
    }
    const registered = sqlStatus === 'VERIFIED_FULL_SCOPE';
    return {
      sourceId: source.sourceId,
      capability: source.capability,
      sqlStatus,
      staticRegistryApproved: source.staticRegistryApproved,
      runtimeBridgeRequired: registered && !source.staticRegistryApproved,
      retentionSeconds: registered && Number.isSafeInteger(Number(row.retention_seconds)) && Number(row.retention_seconds) > 0 ? Number(row.retention_seconds) : null,
    };
  });
  return {
    status: 'READ_ONLY_DIAGNOSTIC',
    liveProviderAccess: 'NOT_VERIFIED',
    runtimeAuthorizationChanged: false,
    sources,
    sqlVerifiedCount: sources.filter(x => x.sqlStatus === 'VERIFIED_FULL_SCOPE').length,
    staticRegistryApprovedCount: sources.filter(x => x.staticRegistryApproved).length,
    runtimeBridgeRequiredCount: sources.filter(x => x.runtimeBridgeRequired).length,
  };
}
