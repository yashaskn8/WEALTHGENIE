import { createResearchMeshClient } from '../agents/research/researchMeshClient.js';

// Read-only client-side verification: no research request, provider search,
// model execution or financial mutation. The pinned signing key is required.
try {
  if (process.env.AGENT_A2A_V1_ENABLED !== 'true'
      || process.env.AGENT_A2A_CARD_SIGNING_ENABLED !== 'true'
      || !process.env.AGENT_A2A_CARD_SIGNING_PUBLIC_JWK) {
    throw new Error('ResearchMesh signed-card configuration required');
  }
  const client = createResearchMeshClient({ env: process.env });
  await client.resolve({ signal: AbortSignal.timeout(10000) });
  process.stdout.write('RESEARCH_MESH_SIGNED_CARD_VERIFIED\n');
} catch {
  // Do not leak tokens, key material, URLs or provider error bodies.
  process.stderr.write('RESEARCH_MESH_SIGNED_CARD_NOT_VERIFIED\n');
  process.exitCode = 1;
}
