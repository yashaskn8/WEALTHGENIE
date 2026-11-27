import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import test from 'node:test';
import { fileURLToPath } from 'node:url';

const testDir = path.dirname(fileURLToPath(import.meta.url));
const script = fs.readFileSync(path.resolve(testDir, '../../scripts/start_local_demo.ps1'), 'utf8');

test('local demo launcher pins the active repository and never accepts archived origins', () => {
  assert.match(script, /github\.com\/yashaskn8\/Wealthgenie\.git/i);
  assert.match(script, /git@github\.com:yashaskn8\/Wealthgenie\.git/i);
  assert.doesNotMatch(script, /WealthGenie-AI-Powered-Financial-AdvisoryPlatform\.git/);
  assert.match(script, /\$remote -notin \$expectedOrigins -or \$branch -ne 'main'/);
});

test('local Plan Review is explicit opt-in with both worker and feature, and disabled by default', () => {
  assert.match(script, /\[switch\]\$EnablePlanReview/);
  assert.match(script, /AGENTIC_PLAN_REVIEW_ENABLED = \$\(if \(\$EnablePlanReview\) \{ 'true' \} else \{ 'false' \}\s*\)/);
  assert.match(script, /AGENT_WORKER_ENABLED = \$\(if \(\$EnablePlanReview\) \{ 'true' \} else \{ 'false' \}\s*\)/);
  assert.match(script, /AGENT_WORKER_MODE = 'embedded'/);
  assert.doesNotMatch(script, /AGENTIC_PLAN_REVIEW_ENABLED = 'true'/);
  const baseEnvironment = script.slice(script.indexOf('$commonEnv = @{'), script.indexOf('if ($EnablePrivateUpstoxQuotes) {\n  if ($upstoxAnalyticsToken)'));
  assert.ok(baseEnvironment.length > 0);
  assert.doesNotMatch(baseEnvironment, /AGENT_WORKER_ENABLED = 'true'/);
});

test('demo launcher keeps verified MongoDB and no-write protections', () => {
  assert.match(script, /Invoke-MongoIdentityCheck/);
  assert.match(script, /expectedDatabase = 'wealthgenie-demo'/);
  assert.match(script, /expectedReplicaSet = 'rs0'/);
  assert.match(script, /existing verified demo database identity/);
  assert.doesNotMatch(script, /migratePlanReviewIndexes/);
});

test('rendered browser verification is explicit, loopback-only, and separate from HTTP readiness', () => {
  assert.match(script, /\[switch\]\$RequireBrowser/);
  assert.match(script, /Join-Path \$repoRoot 'scripts\/demoBrowserSmoke\.mjs'/);
  assert.match(script, /\$browserOrigin = "http:\/\/127\.0\.0\.1:\$frontendPort"/);
  assert.match(script, /& \$nodeExe \$browserSmokeScript \$browserOrigin/);
  assert.match(script, /Rendered browser verification failed/);
  assert.match(script, /Frontend HTTP VERIFIED/);
  assert.match(script, /Rendered browser UI NOT VERIFIED/);
  assert.doesNotMatch(script, /AllowAuditBranch/);
});

test('optional ML readiness is loopback-only, secret stays on backend, and never claims inference verification', () => {
  assert.match(script, /\[switch\]\$RequireMlService/);
  assert.match(script, /Get-DotEnvValue \$rootEnvPath 'ML_SERVICE_URL'/);
  assert.match(script, /Get-DotEnvValue \$rootEnvPath 'ML_SERVICE_API_KEY'/);
  assert.match(script, /ML_SERVICE_URL must be a loopback HTTP service origin/);
  assert.match(script, /\$mlUri\.Host -notin @\('127\.0\.0\.1', 'localhost'\)/);
  assert.match(script, /\$mlUri\.UserInfo -or \$mlUri\.Query -or \$mlUri\.Fragment/);
  assert.match(script, /\$mlServiceUrl\/readyz/);
  assert.match(script, /ML service readiness: READY[\s\S]*Model inference and API-key authorization were not exercised/);
  assert.match(script, /Required local Python ML service readiness or ML_SERVICE_API_KEY is unavailable/);
  assert.match(script, /ML_SERVICE_API_KEY = \$mlServiceApiKey/);
  assert.doesNotMatch(script.slice(script.indexOf('$frontendEnv = @{')), /ML_SERVICE_API_KEY/);
  const mongoVerified = script.indexOf('MongoDB VERIFIED:');
  const readinessProbe = script.indexOf('$mlHealth = Invoke-RestMethod');
  assert.ok(readinessProbe > mongoVerified, 'ML readiness is checked only after isolated MongoDB verification');
});

test('launcher persists ownership before browser smoke so a failed smoke can be retried safely', () => {
  const ownershipWrite = script.indexOf('$processState | ConvertTo-Json | Set-Content -LiteralPath $statePath -Encoding utf8');
  const browserSmoke = script.indexOf('& $nodeExe $browserSmokeScript $browserOrigin 2>&1');
  const successWrite = script.indexOf('$processState.browserVerified = $true');
  assert.ok(ownershipWrite >= 0);
  assert.ok(browserSmoke > ownershipWrite);
  assert.ok(successWrite > browserSmoke);
  assert.match(script, /browserVerified = \$false/);
});

test('local demo explicitly pins MongoDB account database and keeps legacy storage recoverable', () => {
  assert.match(script, /MONGODB_EXPECTED_DATABASE = \$expectedDatabase/);
  assert.match(script, /\[switch\]\$UseDurableMongoStorage/);
  assert.match(script, /Join-Path \$env:LOCALAPPDATA 'WealthGenie\/demo-mongo'/);
  assert.match(script, /No account or data was moved/);
  assert.match(script, /Invoke-MongoIdentityCheck/);
});

test('local expo launcher enables private Upstox only via an explicit guarded switch and server-only token', () => {
  assert.match(script, /\[switch\]\$EnablePrivateUpstoxQuotes/);
  assert.match(script, /Get-DotEnvValue \$rootEnvPath 'UPSTOX_ANALYTICS_TOKEN'/);
  assert.match(script, /Get-DotEnvValue \$rootEnvPath 'UPSTOX_ACCESS_TOKEN'/);
  assert.match(script, /Private Upstox quotes require UPSTOX_ANALYTICS_TOKEN or UPSTOX_ACCESS_TOKEN/);
  assert.match(script, /MARKET_DATA_PRIVATE_DEMO_ENABLED = \$\(if \(\$EnablePrivateUpstoxQuotes\) \{ 'true' \} else \{ 'false' \}\)/);
  assert.match(script, /UPSTOX_PUBLIC_MARKET_DATA_LICENSE_CONFIRMED = 'false'/);
  assert.match(script, /\$priorProcessState\.privateUpstoxEnabled -eq \[bool\]\$EnablePrivateUpstoxQuotes/);
  assert.match(script, /privateUpstoxEnabled = \[bool\]\$EnablePrivateUpstoxQuotes/);
  assert.match(script, /LIVE PROVIDER CONNECTIVITY NOT VERIFIED/);
  const serverEnv = script.slice(script.indexOf('$commonEnv = @{'), script.indexOf('$frontendEnv = @{'));
  const frontendEnv = script.slice(script.indexOf('$frontendEnv = @{'), script.indexOf('if ($sourceSha) { $frontendEnv'));
  assert.match(serverEnv, /\$commonEnv\.UPSTOX_ANALYTICS_TOKEN = \$upstoxAnalyticsToken/);
  assert.doesNotMatch(frontendEnv, /UPSTOX_.*TOKEN|MARKET_DATA_PRIVATE_DEMO_ENABLED/);
});

test('local GenieVoice preview is on by default, paired across processes and independently reversible', () => {
  assert.match(script, /\[switch\]\$DisableGenieVoice/);
  assert.match(script, /GENIEVOICE_TASKS_ENABLED = \$\(if \(\$DisableGenieVoice\) \{ 'false' \} else \{ 'true' \}\)/);
  assert.match(script, /VITE_GENIEVOICE_TASKS_ENABLED = \$commonEnv\.GENIEVOICE_TASKS_ENABLED/);
  assert.match(script, /GENIEVOICE_RECEIPTS_ENABLED = 'false'/);
  assert.match(script, /genieVoiceEnabled = \(-not \[bool\]\$DisableGenieVoice\)/);
  assert.equal([...script.matchAll(/\$priorProcessState\.genieVoiceEnabled -eq \(-not \[bool\]\$DisableGenieVoice\)/g)].length, 2);
});

test('full local profile pairs workspace flags, limits database scope and preserves gate checks', () => {
  assert.match(script, /\[switch\]\$EnableFullFeatures/);
  assert.match(script, /\$EnablePlanReview = \$true/);
  assert.match(script, /\$pgUri\.Host -notin @\('127\.0\.0\.1', 'localhost'\)/);
  assert.match(script, /\$pgUri\.AbsolutePath -notin @\('\/wealthgenie_demo', '\/wealthgenie-demo'\)/);
  for (const name of ['RUNWAY_ENABLED','FINANCIAL_POSTGRES_ENABLED','FINANCIAL_ARCHITECTURE_ENABLED']) {
    assert.ok(script.includes('VITE_' + name + ' = $commonEnv.' + name));
  }
  assert.match(script, /UPSTOX_PUBLIC_MARKET_DATA_LICENSE_CONFIRMED = 'false'/);
  assert.equal([...script.matchAll(/\$priorProcessState\.fullFeaturesEnabled -eq \[bool\]\$EnableFullFeatures/g)].length, 2);
  assert.equal([...script.matchAll(/\$priorProcessState\.planReviewEnabled -eq \[bool\]\$EnablePlanReview/g)].length, 2);
});

test('full local feature profile selects private Upstox quotes only with configured credentials', () => {
  assert.match(script, /if \(\$EnableFullFeatures -and -not \$EnablePrivateUpstoxQuotes\) \{\s*if \(\(Get-DotEnvValue \$rootEnvPath 'UPSTOX_ANALYTICS_TOKEN'\) -or \(Get-DotEnvValue \$rootEnvPath 'UPSTOX_ACCESS_TOKEN'\)\) \{\s*\$EnablePrivateUpstoxQuotes = \$true/);
  assert.match(script, /UPSTOX_PUBLIC_MARKET_DATA_LICENSE_CONFIRMED = 'false'/);
});

test('full local mode configures the remaining real services, not mock substitutes', () => {
  for (const name of ['GENIEPROOF_ENABLED','GENIEPROOF_PROOFBREAK_WORKER_ENABLED','GENIEDECISION_MONITOR_ENABLED',
    'AGENT_A2A_V1_ENABLED','AGENT_DEEP_RESEARCH_ENABLED','AGENT_ADAPTIVE_RESEARCH_ENABLED',
    'AGENT_RESEARCH_LIVE_SEARCH_ENABLED','AGENT_WEBAUTHN_APPROVAL_ENABLED','AGENT_VERIFIABLE_ACTIONS_ENABLED']) {
    assert.ok(script.includes("'" + name + "'"), name);
  }
  assert.match(script, /\$commonEnv\.AGENT_WORKER_MODE = 'external'/);
  assert.match(script, /\$commonEnv\.AGENT_WORKER_ENABLED = 'false'/);
  assert.match(script, /\$workerEnv\.AGENT_WORKER_ENABLED = 'true'/);
  assert.match(script, /\$commonEnv\.AGENT_APPROVAL_PROVIDER = 'webauthn'/);
  assert.match(script, /\$commonEnv\.WEBAUTHN_RP_ID = 'localhost'/);
  assert.match(script, /\$commonEnv\.RESEARCH_SEARCH_PROVIDER = 'configured'/);
  assert.match(script, /Start-FullFeatureService 'research' \$researchPort 'agents\/research\/researchAgentServer\.js' \$researchEnv/);
  assert.match(script, /Start-FullFeatureService 'worker' \$workerPort 'worker\.js' \$workerEnv/);
  assert.ok(script.indexOf("Start-FullFeatureService 'worker'") > script.indexOf('Backend database identity verification failed'));
  assert.match(script, /\$commonEnv\.Remove\('AGENT_A2A_CARD_SIGNING_PRIVATE_KEY'\)/);
  assert.match(script, /\$commonEnv\.Remove\('RESEARCH_SEARCH_PROVIDER_TOKEN'\)/);
  assert.match(script, /\$workerEnv\.Remove\('UPSTOX_ACCESS_TOKEN'\)/);
  const frontendEnv = script.slice(script.indexOf('$frontendEnv = @{'), script.indexOf('if ($sourceSha) { $frontendEnv'));
  assert.doesNotMatch(frontendEnv, /PRIVATE_KEY|TOKEN|INTEGRITY_KEYS/);
});

test('full local profile forwards only an explicit server-side top-three advice opt-in', () => {
  assert.match(script, /FINANCIAL_PERSONALIZED_ADVICE_ENABLED = 'false'/);
  assert.match(script, /\$adviceOptIn = Get-DotEnvValue \$rootEnvPath 'FINANCIAL_PERSONALIZED_ADVICE_ENABLED'/);
  assert.match(script, /if \(\$adviceOptIn -ceq 'true'\) \{ \$commonEnv\.FINANCIAL_PERSONALIZED_ADVICE_ENABLED = 'true' \}/);
  const frontendEnv = script.slice(script.indexOf('$frontendEnv = @{'), script.indexOf('if ($sourceSha) { $frontendEnv'));
  assert.doesNotMatch(frontendEnv, /FINANCIAL_PERSONALIZED_ADVICE_ENABLED/);
});

test('full profile activates cash alerts and real model planning without implicit market refresh', () => {
  assert.match(script, /\$commonEnv\.COVERAGE_ALERT_WORKER_ENABLED = 'true'/);
  assert.match(script, /\$commonEnv\.PLAN_HEALTH_SCHEDULER_ENABLED = 'true'/);
  assert.match(script, /\$commonEnv\.AGENT_USE_MODEL_PLANNER = 'true'/);
  assert.match(script, /\$commonEnv\.LLM_DEFAULT_PROVIDER = 'api'/);
  assert.match(script, /MARKET_DATA_REFRESH_ENABLED = 'false'/);
  assert.match(script, /if \(\$refreshOptIn -ceq 'true'\) \{ \$commonEnv\.MARKET_DATA_REFRESH_ENABLED = 'true' \}/);
  assert.match(script, /\$workerEnv\.MARKET_DATA_REFRESH_ENABLED = 'false'/);
  assert.match(script, /\$workerEnv\.COVERAGE_ALERT_WORKER_ENABLED = 'false'/);
  assert.match(script, /LOCAL_DEMO_BIND_LOOPBACK = 'true'/);
  const server = fs.readFileSync(path.resolve(testDir, '../server.js'), 'utf8');
  assert.match(server, /env\.NODE_ENV === 'development' && env\.LOCAL_DEMO_BIND_LOOPBACK === 'true'/);
  assert.match(server, /server\.listen\(config\.port, '127\.0\.0\.1'\)/);
});

test('licensed market settings are explicit operator inputs and API-only', () => {
  for (const name of ['UPSTOX_PUBLIC_MARKET_DATA_LICENSE_CONFIRMED',
    'MARKET_EQUITY_HISTORY_STORE_ENABLED', 'MARKET_BENCHMARK_QUOTE_STORE_ENABLED']) {
    assert.ok(script.includes(name + " = 'false'"));
    assert.ok(script.includes('$workerEnv.' + name + " = 'false'"));
    assert.ok(script.includes("'" + name + "'"));
  }
  assert.match(script, /\$mode = Get-DotEnvValue \$rootEnvPath 'MARKET_DATA_MODE'/);
  assert.match(script, /\$primary = Get-DotEnvValue \$rootEnvPath 'MARKET_DATA_PRIMARY_PROVIDER'/);
  assert.match(script, /limit='MARKET_EQUITY_HISTORY_RETENTION_DAYS'; max=365/);
  assert.match(script, /limit='MARKET_BENCHMARK_QUOTE_RETENTION_SECONDS'; max=86400/);
  assert.match(script, /\$retention -lt 1 -or \$retention -gt \$setting\.max/);
  assert.match(script, /Selected Upstox market configuration requires a server-only Upstox token/);
  const frontendEnv = script.slice(script.indexOf('$frontendEnv = @{'), script.indexOf('if ($sourceSha) { $frontendEnv'));
  assert.doesNotMatch(frontendEnv, /UPSTOX_|MARKET_EQUITY_HISTORY_|MARKET_BENCHMARK_QUOTE_/);
});

test('full profile connects same-origin frontend, configurable auxiliary ports and verified ResearchMesh', () => {
  assert.match(script, /VITE_API_URL = '\/api'/);
  assert.match(script, /VITE_DEV_API_TARGET = "http:\/\/127\.0\.0\.1:\$backendPort"/);
  assert.match(script, /VITE_GENIEVOICE_RECEIPTS_ENABLED = \$commonEnv\.GENIEVOICE_RECEIPTS_ENABLED/);
  assert.match(script, /\[int\]\$WorkerPort = 5050/);
  assert.match(script, /\[int\]\$ResearchPort = 5088/);
  assert.match(script, /Full feature service ports must all be distinct/);
  const research = script.indexOf("Start-FullFeatureService 'research'");
  const verify = script.indexOf("'scripts/verifyResearchMeshConnection.js'");
  const worker = script.indexOf("Start-FullFeatureService 'worker'");
  assert.ok(research >= 0 && verify > research && worker > verify);
  assert.match(script, /ResearchMesh signed Agent Card verification failed/);
  assert.match(script, /Get-DotEnvValue \$rootEnvPath 'LLM_PRIMARY_PROVIDER'/);
  assert.match(script, /Full feature mode requires a usable \$selectedKeyName/);
  assert.match(script, /\$commonEnv\.LLM_PRIMARY_PROVIDER = \$configuredModelProvider/);
});

test('launcher pairs Cash Check flags and checks the actual browser API proxy', () => {
  assert.match(script, /VITE_COVERAGE_ENABLED = \$commonEnv\.COVERAGE_ENABLED/);
  assert.match(script, /Wait-Http "http:\/\/127\.0\.0\.1:\$frontendPort\/api\/health"/);
  assert.match(script, /Wait-Http "http:\/\/127\.0\.0\.1:\$backendPort\/api\/health"/);
  assert.match(script, /X-WealthGenie-Build/);
  assert.match(script, /Frontend proxy is serving a different or unidentified API build/);
  assert.ok(script.indexOf('Frontend API proxy: live Express health contract verified') < script.indexOf('& $nodeExe $browserSmokeScript $browserOrigin'));
});
