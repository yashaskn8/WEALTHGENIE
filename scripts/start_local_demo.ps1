[CmdletBinding()]
param(
  [switch]$RequireRedis,
  [switch]$RequireMlService,
  [switch]$RequireBrowser,
  [switch]$EnablePlanReview,
  [switch]$EnableFullFeatures,
  [switch]$DisableGenieVoice,
  [switch]$EnablePrivateUpstoxQuotes,
  [switch]$UseDurableMongoStorage,
  [string]$RedisServerPath,
  [ValidateRange(1024, 65535)]
  [int]$BackendPort = 5001,
  [ValidateRange(1024, 65535)]
  [int]$FrontendPort = 5174,
  [ValidateRange(1024, 65535)]
  [int]$WorkerPort = 5050,
  [ValidateRange(1024, 65535)]
  [int]$ResearchPort = 5088
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$repoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$cacheRoot = Join-Path $repoRoot 'server/node_modules/.cache/wealthgenie-phase15-demo-host-20261009'
# Legacy demo database files live in node_modules/.cache and may disappear
# during npm ci. A stable, operator-selected location is available below.
# Never auto-move a live MongoDB database or create replacement data.
$legacyMongoDbPath = Join-Path $cacheRoot 'db'
$durableMongoRoot = if ($env:LOCALAPPDATA) { Join-Path $env:LOCALAPPDATA 'WealthGenie/demo-mongo' } else { $null }
if ($UseDurableMongoStorage -and -not $durableMongoRoot) {
  throw 'LOCALAPPDATA is required to use durable local MongoDB storage.'
}
$mongoDbPath = if ($UseDurableMongoStorage) { Join-Path $durableMongoRoot 'db' } else { $legacyMongoDbPath }
$mongoLogPath = Join-Path $cacheRoot 'mongod.log'
$emptyEnvPath = Join-Path $repoRoot 'server/node_modules/.cache/wealthgenie-demo-empty.env'
$statePath = Join-Path $repoRoot 'server/node_modules/.cache/wealthgenie-demo-processes.json'
$redisStatePath = Join-Path $repoRoot 'server/node_modules/.cache/wealthgenie-demo-redis.json'
$demoFixtureRoot = Join-Path $cacheRoot 'local-demo-fixtures'
$profileFixturePath = Join-Path $demoFixtureRoot 'profile-completion-synthetic-v1.json'
$taxFixturePath = Join-Path $demoFixtureRoot 'tax-context-synthetic-v1.json'
$expectedDatabase = 'wealthgenie-demo'
$expectedHost = '127.0.0.1'
$expectedPort = 27030
$expectedReplicaSet = 'rs0'
$expectedEnvironmentId = 'f9cca306-e0be-4b82-95db-4c2cf0132d75'
$redisPort = 6380
$workerPort = $WorkerPort
$researchPort = $ResearchPort
$backendPort = $BackendPort
$frontendPort = $FrontendPort
# Accept only the active WealthGenie repository, never its archived predecessor.
$expectedOrigins = @(
  'https://github.com/yashaskn8/Wealthgenie.git',
  'https://github.com/yashaskn8/Wealthgenie',
  'git@github.com:yashaskn8/Wealthgenie.git'
)
$backendPid = $null
$frontendPid = $null
$priorProcessState = $null

function Get-DotEnvValue([string]$Path, [string]$Name) {
  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $null }
  foreach ($line in Get-Content -LiteralPath $Path) {
    if ($line -match '^\s*(?:export\s+)?([A-Za-z_][A-Za-z0-9_]*)\s*=\s*(.*)$' -and $Matches[1] -ceq $Name) {
      $value = $Matches[2].Trim()
      if ($value.Length -ge 2 -and $value[0] -eq '"' -and $value[$value.Length - 1] -eq '"') {
        return $value.Substring(1, $value.Length - 2).Replace('\n', "`n").Replace('\r', "`r")
      }
      if ($value.Length -ge 2 -and $value[0] -eq "'" -and $value[$value.Length - 1] -eq "'") {
        return $value.Substring(1, $value.Length - 2)
      }
      return ($value -replace '\s+#.*$', '').Trim()
    }
  }
  return $null
}

function Test-ListeningPort([int]$Port) {
  return [bool](Get-NetTCPConnection -State Listen -LocalPort $Port -ErrorAction SilentlyContinue)
}

function Get-BaseChildEnvironment {
  $base = @{}
  foreach ($name in @('PATH', 'SystemRoot', 'WINDIR', 'TEMP', 'TMP', 'USERPROFILE', 'LOCALAPPDATA', 'APPDATA', 'HOMEDRIVE', 'HOMEPATH', 'COMSPEC', 'PATHEXT')) {
    $value = [Environment]::GetEnvironmentVariable($name, 'Process')
    if ($value) { $base[$name] = $value }
  }
  return $base
}

function Get-CheckoutFingerprint {
  $diff = (& git -C $repoRoot diff --binary HEAD -- 2>$null | Out-String)
  if ($LASTEXITCODE -ne 0) { throw 'Could not fingerprint the current checkout; no service reuse was attempted.' }
  $parts = [System.Collections.Generic.List[string]]::new()
  $parts.Add($diff)
  $untracked = @(& git -C $repoRoot ls-files --others --exclude-standard 2>$null | Sort-Object)
  if ($LASTEXITCODE -ne 0) { throw 'Could not inventory untracked checkout files; no service reuse was attempted.' }
  foreach ($relativePath in $untracked) {
    $filePath = Join-Path $repoRoot $relativePath
    if (-not (Test-Path -LiteralPath $filePath -PathType Leaf)) {
      throw 'An untracked checkout entry is not a regular file; no service reuse was attempted.'
    }
    $item = Get-Item -LiteralPath $filePath -Force
    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
      throw 'An untracked checkout entry is a reparse point; no service reuse was attempted.'
    }
    $digest = (Get-FileHash -LiteralPath $filePath -Algorithm SHA256).Hash.ToLowerInvariant()
    $parts.Add("$relativePath`n$digest")
  }
  $material = [Text.Encoding]::UTF8.GetBytes(($parts -join "`n"))
  $sha = [Security.Cryptography.SHA256]::Create()
  try { return [Convert]::ToHexString($sha.ComputeHash($material)).ToLowerInvariant() }
  finally { $sha.Dispose() }
}

function Get-DotEnvFileIdentity([string]$Path) {
  if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return 'MISSING' }
  $item = Get-Item -LiteralPath $Path
  return "$($item.Length):$($item.LastWriteTimeUtc.Ticks)"
}

function Test-ProcessExecutable([int]$ProcessId, [string]$ExpectedPath) {
  try {
    $process = Get-Process -Id $ProcessId -ErrorAction Stop
    return [string]::Equals(
      [IO.Path]::GetFullPath([string]$process.Path),
      [IO.Path]::GetFullPath($ExpectedPath),
      [StringComparison]::OrdinalIgnoreCase
    )
  } catch {
    return $false
  }
}

function Start-HiddenProcess([string]$FilePath, [string]$Arguments, [string]$WorkingDirectory, [hashtable]$ChildEnvironment, [string]$LogStem) {
  $base = Get-BaseChildEnvironment
  $original = [Environment]::GetEnvironmentVariables('Process')
  $timestamp = Get-Date -Format 'yyyyMMdd-HHmmss-fff'
  $stdoutPath = Join-Path $cacheRoot "$LogStem-$timestamp.out.log"
  $stderrPath = Join-Path $cacheRoot "$LogStem-$timestamp.err.log"
  try {
    foreach ($name in @([Environment]::GetEnvironmentVariables('Process').Keys)) {
      [Environment]::SetEnvironmentVariable([string]$name, $null, 'Process')
    }
    foreach ($name in $base.Keys) { [Environment]::SetEnvironmentVariable($name, [string]$base[$name], 'Process') }
    foreach ($name in $ChildEnvironment.Keys) { [Environment]::SetEnvironmentVariable($name, [string]$ChildEnvironment[$name], 'Process') }
    return Start-Process -FilePath $FilePath -ArgumentList $Arguments -WorkingDirectory $WorkingDirectory `
      -WindowStyle Hidden -PassThru -RedirectStandardOutput $stdoutPath -RedirectStandardError $stderrPath
  } finally {
    foreach ($name in @([Environment]::GetEnvironmentVariables('Process').Keys)) {
      [Environment]::SetEnvironmentVariable([string]$name, $null, 'Process')
    }
    foreach ($name in $original.Keys) { [Environment]::SetEnvironmentVariable([string]$name, [string]$original[$name], 'Process') }
  }
}

function Invoke-MongoIdentityCheck([string]$MongoShellPath) {
  $eval = @'
const expectedDb = 'wealthgenie-demo';
const expectedHost = '127.0.0.1:27030';
const expectedPath = __EXPECTED_PATH__;
const expectedUuid = 'f9cca306-e0be-4b82-95db-4c2cf0132d75';
const admin = db.getSiblingDB('admin');
const options = admin.runCommand({ getCmdLineOpts: 1 }).parsed || {};
const hello = admin.runCommand({ hello: 1 });
const repl = admin.runCommand({ replSetGetStatus: 1 });
const listed = admin.runCommand({ listDatabases: 1, nameOnly: true });
const target = db.getSiblingDB(expectedDb);
const sentinel = target.demo_environment_sentinels.findOne({ _id: 'wealthgenie-phase15-demo' });
let transactionCapable = false;
let session;
try {
  session = db.getMongo().startSession();
  session.startTransaction({ readConcern: { level: 'snapshot' } });
  const read = session.getDatabase(expectedDb).runCommand({
    find: 'demo_environment_sentinels',
    filter: { _id: 'wealthgenie-phase15-demo' },
    limit: 1,
  });
  transactionCapable = read.ok === 1;
  session.abortTransaction();
} catch {
  try { session?.abortTransaction(); } catch {}
} finally {
  try { session?.endSession(); } catch {}
}
const configuredPath = String(options.storage?.dbPath || '').replace(/\\/g, '/').replace(/\/+$/, '').toLowerCase();
const bind = options.net?.bindIp;
const bindList = Array.isArray(bind) ? bind : (typeof bind === 'string' ? bind.split(',') : []);
const loopbackOnly = options.net?.bindIpAll !== true && bindList.length === 1 && bindList[0] === '127.0.0.1';
const databaseExists = listed.ok === 1 && listed.databases.some(item => item.name === expectedDb);
const sentinelValid = Boolean(sentinel)
  && Object.keys(sentinel).sort().join(',') === '_id,environmentId,purpose,schemaVersion'
  && sentinel._id === 'wealthgenie-phase15-demo'
  && sentinel.environmentId === expectedUuid
  && sentinel.purpose === 'WEALTHGENIE_PHASE15_DEMO'
  && sentinel.schemaVersion === 1
  && /^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$/i.test(sentinel.environmentId);
const verified = options.net?.port === 27030
  && configuredPath === expectedPath
  && options.replication?.replSet === 'rs0'
  && loopbackOnly
  && hello.setName === 'rs0'
  && hello.me === expectedHost
  && hello.isWritablePrimary === true
  && repl.set === 'rs0'
  && databaseExists
  && sentinelValid
  && transactionCapable;
print(JSON.stringify({
  verified,
  database: expectedDb,
  host: hello.me || null,
  port: options.net?.port || null,
  replicaSet: hello.setName || null,
  primary: hello.isWritablePrimary === true,
  loopbackOnly,
  existingDataPathMatched: configuredPath === expectedPath,
  sentinelUuid: sentinel?.environmentId || null,
  sentinelValid,
  readOnlySnapshotTransaction: transactionCapable,
}));
if (!verified) quit(1);
'@
  $expectedPathJson = ConvertTo-Json -InputObject ($mongoDbPath.Replace('\', '/').TrimEnd('/').ToLowerInvariant()) -Compress
  $eval = $eval.Replace('__EXPECTED_PATH__', $expectedPathJson)
  $uri = 'mongodb://127.0.0.1:27030/admin?directConnection=true&serverSelectionTimeoutMS=2500'
  $output = @(& $MongoShellPath $uri --quiet --eval $eval 2>$null)
  if ($LASTEXITCODE -ne 0 -or $output.Count -eq 0) {
    throw 'Read-only MongoDB identity verification failed; no database writes were attempted.'
  }
  try { return ($output[-1] | ConvertFrom-Json -ErrorAction Stop) }
  catch { throw 'MongoDB returned an unreadable identity result; no database writes were attempted.' }
}

function Wait-Http([string]$Url, [int]$TimeoutSeconds = 45) {
  $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
  while ((Get-Date) -lt $deadline) {
    try {
      return Invoke-RestMethod -Uri $Url -TimeoutSec 3 -ErrorAction Stop
    } catch {
      Start-Sleep -Milliseconds 750
    }
  }
  throw "Timed out waiting for local endpoint $Url."
}

# Each auxiliary process has its own ownership record, so a failed full-profile
# startup can be retried without adopting or killing an unrelated service.
function Start-FullFeatureService([string]$Name, [int]$ServicePort, [string]$Arguments, [hashtable]$ServiceEnv) {
  $serviceStatePath = Join-Path $cacheRoot "wealthgenie-full-$Name.json"
  $record = $null
  if (Test-Path -LiteralPath $serviceStatePath -PathType Leaf) {
    $record = Get-Content -LiteralPath $serviceStatePath -Raw | ConvertFrom-Json
  }
  $serviceMatches = $record -and $record.repository -eq $repoRoot -and $record.head -eq $head `
    -and $record.checkoutFingerprint -eq $checkoutFingerprint -and $record.rootEnvIdentity -eq $rootEnvIdentity `
    -and $record.port -eq $ServicePort -and $record.frontendPort -eq $frontendPort -and $record.backendPort -eq $backendPort `
    -and $record.mongoDbPath -eq $mongoDbPath -and $record.redisUrl -eq $redisUrl -and $record.processId `
    -and (Test-ProcessExecutable ([int]$record.processId) $nodeExe)
  if ($serviceMatches) {
    $process = Get-Process -Id ([int]$record.processId) -ErrorAction Stop
    $serviceMatches = $process.StartTime.ToUniversalTime().Ticks.ToString() -eq $record.startTicks
  }
  if (Test-ListeningPort $ServicePort) {
    $owners = @(Get-NetTCPConnection -State Listen -LocalPort $ServicePort -ErrorAction SilentlyContinue | Select-Object -ExpandProperty OwningProcess -Unique)
    if (-not $serviceMatches -or $owners.Count -ne 1 -or $owners[0] -ne [int]$record.processId) {
      throw "Full feature $Name port $ServicePort is owned by an unverified process. It was not contacted or stopped."
    }
  } elseif (-not $serviceMatches) {
    $process = Start-HiddenProcess $nodeExe $Arguments (Join-Path $repoRoot 'server') $ServiceEnv "demo-full-$Name"
    $record = [pscustomobject]@{
      repository = $repoRoot; head = $head; checkoutFingerprint = $checkoutFingerprint
      rootEnvIdentity = $rootEnvIdentity; port = $ServicePort; processId = $process.Id
      frontendPort = $frontendPort; backendPort = $backendPort; mongoDbPath = $mongoDbPath; redisUrl = $redisUrl
      startTicks = $process.StartTime.ToUniversalTime().Ticks.ToString()
    }
    $record | ConvertTo-Json | Set-Content -LiteralPath $serviceStatePath -Encoding utf8
  }
  # Confirm port ownership before sending a readiness probe.
  $deadline = (Get-Date).AddSeconds(45)
  do {
    $owners = @(Get-NetTCPConnection -State Listen -LocalPort $ServicePort -ErrorAction SilentlyContinue | Select-Object -ExpandProperty OwningProcess -Unique)
    if ($owners.Count -gt 0) {
      if ($owners.Count -ne 1 -or $owners[0] -ne [int]$record.processId) { throw "Unexpected listener on full feature port $ServicePort." }
      break
    }
    if (-not (Test-ProcessExecutable ([int]$record.processId) $nodeExe)) { throw "Full feature $Name exited during startup. Inspect its local log." }
    Start-Sleep -Milliseconds 500
  } while ((Get-Date) -lt $deadline)
  if ($owners.Count -eq 0) { throw "Full feature $Name did not open its local port." }
  $ready = Wait-Http "http://127.0.0.1:$ServicePort/health/ready"
  if ($ready.status -ne 'READY') { throw "Full feature $Name is not ready." }
  Write-Host "Full feature service $Name: readiness endpoint passed."
}

function Wait-Frontend([string]$Url, [int]$TimeoutSeconds = 45) {
  $deadline = (Get-Date).AddSeconds($TimeoutSeconds)
  while ((Get-Date) -lt $deadline) {
    try {
      $response = Invoke-WebRequest -Uri $Url -TimeoutSec 3 -ErrorAction Stop
      if ($response.StatusCode -eq 200 -and $response.Content -match '<div[^>]+id="root"') {
        return $true
      }
    } catch {
      Start-Sleep -Milliseconds 750
    }
  }
  throw "Timed out waiting for the local frontend document at $Url."
}

if (($backendPort -eq $frontendPort) -or ($backendPort -in @($expectedPort, $redisPort)) -or ($frontendPort -in @($expectedPort, $redisPort))) {
  throw 'Backend and frontend ports must be distinct from each other and from MongoDB/Redis demo ports.'
}
if ($EnableFullFeatures -and (@($backendPort, $frontendPort, $workerPort, $researchPort, $expectedPort, $redisPort) | Select-Object -Unique).Count -ne 6) {
  throw 'Full feature service ports must all be distinct.'
}

if ($UseDurableMongoStorage -and -not (Test-Path -LiteralPath $cacheRoot -PathType Container)) {
  # Only runtime logs and fixtures go here, never MongoDB data.
  New-Item -ItemType Directory -Path $cacheRoot -Force | Out-Null
}
if ((-not (Test-Path -LiteralPath $cacheRoot -PathType Container)) -or (-not (Test-Path -LiteralPath $mongoDbPath -PathType Container))) {
  throw 'The previously verified demo MongoDB data directory is missing; refusing to recreate it.'
}
if ($UseDurableMongoStorage) {
  $resolvedMongoPath = (Resolve-Path -LiteralPath $mongoDbPath).Path
  $resolvedRepoRoot = (Resolve-Path -LiteralPath $repoRoot).Path.TrimEnd([IO.Path]::DirectorySeparatorChar)
  if ($resolvedMongoPath.StartsWith($resolvedRepoRoot + [IO.Path]::DirectorySeparatorChar, [StringComparison]::OrdinalIgnoreCase)) {
    throw 'Durable demo MongoDB storage must be located outside the repository.'
  }
  Write-Host 'Durable demo MongoDB selected; independent path and sentinel verification is required.'
} else {
  Write-Warning 'Account data risk: the legacy demo MongoDB is inside node_modules cache. npm ci can delete it. After stopping mongod, back up and cold-copy the database to the durable location before running with -UseDurableMongoStorage. No account or data was moved.'
}

$remote = (& git -C $repoRoot remote get-url origin 2>$null).Trim()
$branch = (& git -C $repoRoot branch --show-current 2>$null).Trim()
if ($remote -notin $expectedOrigins -or $branch -ne 'main') {
  throw 'The canonical origin or main branch does not match; no service was started.'
}
$head = (& git -C $repoRoot rev-parse HEAD).Trim()
$gitStatus = (& git -C $repoRoot status --porcelain --untracked-files=all | Out-String).Trim()
$checkoutFingerprint = Get-CheckoutFingerprint
$sourceSha = if (-not $gitStatus) { $head } else { $null }

$rootEnvPath = Join-Path $repoRoot '.env'
$serverEnvPath = Join-Path $repoRoot 'server/.env'
$rootEnvIdentity = Get-DotEnvFileIdentity $rootEnvPath
# One opt-in for the implemented local workspaces; never target a production DB.
$fullFeatureEnv = @{}
if ($EnableFullFeatures) {
  if ($DisableGenieVoice) { throw '-EnableFullFeatures conflicts with -DisableGenieVoice.' }
  $EnablePlanReview = $true
  foreach ($name in @('FINANCIAL_POSTGRES_URL', 'RUNWAY_INTEGRITY_SECRET', 'RUNWAY_EVIDENCE_KEY_V1', 'GENIEVOICE_RECEIPT_HASH_KEY')) {
    $value = Get-DotEnvValue $rootEnvPath $name
    if (-not $value) { throw "Full feature profile requires $name in project-root .env. No service was started." }
    $fullFeatureEnv[$name] = $value
  }
  $pgUri = $null
  if (-not [Uri]::TryCreate($fullFeatureEnv.FINANCIAL_POSTGRES_URL, [UriKind]::Absolute, [ref]$pgUri) -or
      $pgUri.Scheme -notin @('postgres', 'postgresql') -or $pgUri.Host -notin @('127.0.0.1', 'localhost') -or
      $pgUri.AbsolutePath -notin @('/wealthgenie_demo', '/wealthgenie-demo') -or $pgUri.Query -or $pgUri.Fragment) {
    throw 'Full feature profile requires a dedicated loopback PostgreSQL demo database (wealthgenie_demo or wealthgenie-demo), without URL query overrides.'
  }
  foreach ($name in @('GENIEPROOF_SIGNING_PRIVATE_KEY', 'GENIEPROOF_SIGNING_PUBLIC_KEY', 'GENIEPROOF_SIGNING_KEY_ID',
      'GENIEDECISION_INTEGRITY_KEYS', 'GENIEDECISION_ACTIVE_KEY_ID',
      'AGENT_A2A_DEV_TOKEN', 'AGENT_A2A_CARD_SIGNING_PRIVATE_KEY', 'AGENT_A2A_CARD_SIGNING_PUBLIC_JWK',
      'RESEARCH_SEARCH_PROVIDER_URL', 'AUTHORIZATION_SIGNING_PRIVATE_KEY', 'AUTHORIZATION_SIGNING_PUBLIC_KEY', 'AUTHORIZATION_SIGNING_KEY_ID')) {
    $value = Get-DotEnvValue $rootEnvPath $name
    if (-not $value) { throw "Full feature profile requires $name in project-root .env. No service was started." }
    $fullFeatureEnv[$name] = $value
  }
  if ($fullFeatureEnv.AGENT_A2A_DEV_TOKEN.Length -lt 32) { throw 'Full feature A2A development token must be at least 32 characters.' }
  $searchUri = $null
  if (-not [Uri]::TryCreate($fullFeatureEnv.RESEARCH_SEARCH_PROVIDER_URL, [UriKind]::Absolute, [ref]$searchUri) -or
      $searchUri.Scheme -ne 'https' -or $searchUri.UserInfo -or $searchUri.Fragment) {
    throw 'Full feature research requires a configured HTTPS search endpoint without embedded credentials.'
  }
  foreach ($name in @('RUNWAY_EVIDENCE_ACTIVE_KID', 'RUNWAY_EVIDENCE_KEY_V2', 'FINANCIAL_POSTGRES_CA_FILE',
      'GENIEPROOF_VERIFY_PUBLIC_KEYS_JSON', 'GENIEPROOF_REVOKED_SIGNING_KEY_IDS_JSON', 'AGENT_A2A_CARD_SIGNING_KEY_ID',
      'RESEARCH_SEARCH_PROVIDER_TOKEN', 'AUTHORIZATION_VERIFY_PUBLIC_KEYS_JSON')) {
    $value = Get-DotEnvValue $rootEnvPath $name
    if ($value) { $fullFeatureEnv[$name] = $value }
  }
}
$demoEmail = Get-DotEnvValue $rootEnvPath 'DEMO_EMAIL'
$demoPassword = Get-DotEnvValue $rootEnvPath 'DEMO_PASSWORD'
$serverEmail = Get-DotEnvValue $serverEnvPath 'DEMO_EMAIL'
$serverPassword = Get-DotEnvValue $serverEnvPath 'DEMO_PASSWORD'
$jwtSecret = Get-DotEnvValue $rootEnvPath 'JWT_SECRET'
$nvidiaKey = Get-DotEnvValue $rootEnvPath 'NVIDIA_API_KEY'
$nvidiaModel = Get-DotEnvValue $rootEnvPath 'NVIDIA_NIM_MODEL'
$mlServiceApiKey = Get-DotEnvValue $rootEnvPath 'ML_SERVICE_API_KEY'
# Full workspace mode also enables the existing private read-only quote path
# when an Upstox credential is already provisioned. Explicit quote mode still
# fails if no token exists; no public redistribution or storage is enabled.
if ($EnableFullFeatures -and -not $EnablePrivateUpstoxQuotes) {
  if ((Get-DotEnvValue $rootEnvPath 'UPSTOX_ANALYTICS_TOKEN') -or (Get-DotEnvValue $rootEnvPath 'UPSTOX_ACCESS_TOKEN')) {
    $EnablePrivateUpstoxQuotes = $true
  }
}
$upstoxAnalyticsToken = if ($EnablePrivateUpstoxQuotes) { Get-DotEnvValue $rootEnvPath 'UPSTOX_ANALYTICS_TOKEN' } else { $null }
$upstoxFallbackToken = if ($EnablePrivateUpstoxQuotes) { Get-DotEnvValue $rootEnvPath 'UPSTOX_ACCESS_TOKEN' } else { $null }
$mlServiceUrl = Get-DotEnvValue $rootEnvPath 'ML_SERVICE_URL'
if (-not $mlServiceUrl) { $mlServiceUrl = 'http://127.0.0.1:8000' }
$mlUri = $null
if ((-not [Uri]::TryCreate($mlServiceUrl, [UriKind]::Absolute, [ref]$mlUri)) -or
    $mlUri.Scheme -cne 'http' -or
    $mlUri.Host -notin @('127.0.0.1', 'localhost') -or
    $mlUri.UserInfo -or $mlUri.Query -or $mlUri.Fragment -or
    $mlUri.AbsolutePath -cne '/') {
  throw 'Local demo ML_SERVICE_URL must be a loopback HTTP service origin, without credentials, path, query or fragment.'
}
$mlServiceUrl = $mlUri.GetLeftPart([UriPartial]::Authority).TrimEnd('/')

if ($EnablePrivateUpstoxQuotes -and (-not $upstoxAnalyticsToken) -and (-not $upstoxFallbackToken)) {
  throw 'Private Upstox quotes require UPSTOX_ANALYTICS_TOKEN or UPSTOX_ACCESS_TOKEN in the project-root .env. No service was started; never put the token in reactapp/.env.'
}
if (-not $demoEmail -or -not $demoPassword -or $demoPassword.Length -lt 8 -or $demoPassword.Length -gt 128) {
  throw 'The selected root .env demo credentials are missing or fail the registration password length contract.'
}
if ($serverEmail -and $serverEmail -cne $demoEmail) {
  throw 'Root and server demo account emails differ; refusing to choose an account implicitly.'
}
if (-not $jwtSecret -or $jwtSecret.Length -lt 32 -or $jwtSecret -match 'CHANGE_ME|default_jwt_secret|super_secret_jwt') {
  throw 'A non-placeholder local JWT secret is required in the selected root .env.'
}

if (-not (Test-Path -LiteralPath $emptyEnvPath -PathType Leaf)) {
  New-Item -ItemType File -Path $emptyEnvPath -Force | Out-Null
}
if ((Get-Item -LiteralPath $emptyEnvPath).Length -ne 0) {
  throw 'The isolated empty dotenv file is not empty; refusing to use it.'
}

if (-not (Test-Path -LiteralPath $demoFixtureRoot -PathType Container)) {
  New-Item -ItemType Directory -Path $demoFixtureRoot -Force | Out-Null
}
$syntheticProfile = [ordered]@{
  monthly_take_home = 100000
  monthly_savings = 30000
  age = 32
  risk_tolerance = 'Moderate'
  sold_property_proceeds = $null
  has_lump_sum = $false
  lump_sum_amount = 0
  liquid_savings = 100000
  emi_burden_pct = $null
  financial_dependents = 1
  emergency_fund_months = 6
  investment_goals = @('Wealth Growth')
  investment_horizon_years = 10
}
$syntheticTaxContext = [ordered]@{
  fiscalYear = 'FY2026-27'
  incomeSource = 'salary'
  annualGrossIncome = 1200000
  regime = 'new'
}
if (-not (Test-Path -LiteralPath $profileFixturePath -PathType Leaf)) {
  [IO.File]::WriteAllText($profileFixturePath, ($syntheticProfile | ConvertTo-Json -Depth 5), [Text.UTF8Encoding]::new($false))
}
if (-not (Test-Path -LiteralPath $taxFixturePath -PathType Leaf)) {
  [IO.File]::WriteAllText($taxFixturePath, ($syntheticTaxContext | ConvertTo-Json -Depth 5), [Text.UTF8Encoding]::new($false))
}

$mongoExe = (Get-Command mongod.exe -ErrorAction SilentlyContinue)?.Source
$mongoShell = (Get-Command mongosh.exe -ErrorAction SilentlyContinue)?.Source
$nodeExe = (Get-Command node.exe -ErrorAction SilentlyContinue)?.Source
if (-not $mongoExe -or -not $mongoShell -or -not $nodeExe) {
  throw 'mongod.exe, mongosh.exe, and node.exe must already be installed; no software will be installed.'
}

if (-not (Test-ListeningPort $expectedPort)) {
  $mongoArgs = '--dbpath "' + $mongoDbPath + '" --port 27030 --bind_ip 127.0.0.1 --replSet rs0 --logpath "' + $mongoLogPath + '" --logappend'
  $mongoProcess = Start-HiddenProcess $mongoExe $mongoArgs $repoRoot @{} 'demo-mongod'
  $deadline = (Get-Date).AddSeconds(30)
  while ((Get-Date) -lt $deadline -and -not (Test-ListeningPort $expectedPort)) {
    $mongoProcess.Refresh()
    if ($mongoProcess.HasExited) { break }
    Start-Sleep -Milliseconds 500
  }
  if (-not (Test-ListeningPort $expectedPort)) {
    throw 'The existing MongoDB data path could not be opened. Its lock and files were left untouched; inspect the MongoDB log before retrying.'
  }
}

$mongoIdentity = Invoke-MongoIdentityCheck $mongoShell
if (-not $mongoIdentity.verified) {
  throw 'The listener does not match the existing verified demo database identity; no backend or frontend was started.'
}
Write-Host "MongoDB VERIFIED: $($mongoIdentity.database), loopback port $($mongoIdentity.port), replica set $($mongoIdentity.replicaSet), read-only transaction PASS."

$mlReadinessVerified = $false
try {
  $mlHealth = Invoke-RestMethod -Uri "$mlServiceUrl/readyz" -TimeoutSec 3 -ErrorAction Stop
  $mlReadinessVerified = $mlHealth.status -eq 'ready'
} catch { $mlReadinessVerified = $false }
if ($RequireMlService -and (-not $mlReadinessVerified -or -not $mlServiceApiKey)) {
  throw 'Required local Python ML service readiness or ML_SERVICE_API_KEY is unavailable; no backend or frontend service was started.'
}
if ($mlReadinessVerified) {
  Write-Host 'ML service readiness: READY on verified loopback origin. Model inference and API-key authorization were not exercised.'
} else {
  Write-Host 'ML service readiness: NOT VERIFIED. Recommendation inference uses the deterministic fallback when the Python service is unavailable.'
}

$redisAvailable = $false
$redisExe = $RedisServerPath
if (-not $redisExe) { $redisExe = (Get-Command redis-server.exe -ErrorAction SilentlyContinue)?.Source }
if (Test-ListeningPort $redisPort) {
  if (-not (Test-Path -LiteralPath $redisStatePath -PathType Leaf)) {
    throw 'Port 6380 is occupied by an unverified Redis process; startup stopped without pinging or modifying it.'
  } else {
    $state = Get-Content -LiteralPath $redisStatePath -Raw | ConvertFrom-Json
    $ownerIds = @(Get-NetTCPConnection -State Listen -LocalPort $redisPort -ErrorAction SilentlyContinue | Select-Object -ExpandProperty OwningProcess -Unique)
    if ($state.redisPid -and ($ownerIds -contains [int]$state.redisPid)) { $redisAvailable = $true }
    else { throw 'Port 6380 does not belong to the previously recorded local demo Redis process; startup stopped without contacting it.' }
  }
} elseif ($redisExe) {
  $redisExe = (Resolve-Path -LiteralPath $redisExe).Path
  $redisRoot = Join-Path $cacheRoot 'redis'
  New-Item -ItemType Directory -Path $redisRoot -Force | Out-Null
  $redisConfigPath = Join-Path $redisRoot 'redis-demo.conf'
  $redisLogPath = Join-Path $redisRoot 'redis.log'
  $redisConfig = @"
bind 127.0.0.1
protected-mode yes
port $redisPort
save ""
appendonly no
dir "$($redisRoot.Replace('\','/'))"
logfile "$($redisLogPath.Replace('\','/'))"
"@.Trim() + "`n"
  if (Test-Path -LiteralPath $redisConfigPath) {
    if ((Get-Content -LiteralPath $redisConfigPath -Raw) -cne $redisConfig) {
      throw 'An existing local Redis config differs from the isolated demo config; it was not overwritten.'
    }
  } else {
    [IO.File]::WriteAllText($redisConfigPath, $redisConfig, [Text.UTF8Encoding]::new($false))
  }
  $redisProcess = Start-HiddenProcess $redisExe ('"' + $redisConfigPath + '"') $redisRoot @{} 'demo-redis'
  $deadline = (Get-Date).AddSeconds(15)
  while ((Get-Date) -lt $deadline -and -not (Test-ListeningPort $redisPort)) {
    $redisProcess.Refresh()
    if ($redisProcess.HasExited) { break }
    Start-Sleep -Milliseconds 500
  }
  if (Test-ListeningPort $redisPort) {
    $redisAvailable = $true
    $state = [pscustomobject]@{ redisPid = $redisProcess.Id; redisConfig = $redisConfigPath }
    $state | ConvertTo-Json | Set-Content -LiteralPath $redisStatePath -Encoding utf8
  }
}
if ($RequireRedis -and -not $redisAvailable) {
  throw 'Redis-backed precomputation was requested, but no authorized isolated Redis server is available. The external REDIS_URL was not used.'
}
if ($redisAvailable) {
  $pingSource = "const {createClient}=require('redis'); const c=createClient({url:'redis://127.0.0.1:6380',socket:{connectTimeout:1500}}); try { await c.connect(); const r=await c.ping(); await c.quit(); process.stdout.write(r==='PONG'?'PONG':'BAD'); } catch { process.stdout.write('UNAVAILABLE'); process.exitCode=1; }"
  $ping = & $nodeExe -e $pingSource 2>$null
  if ($LASTEXITCODE -ne 0 -or (($ping -join '').Trim() -ne 'PONG')) {
    throw 'The isolated local Redis instance failed its bounded PING; backend startup stopped.'
  }
  Write-Host 'Redis VERIFIED: isolated loopback demo instance on port 6380; PING PASS.'
} else {
  Write-Host 'Redis NOT VERIFIED: no local Redis server is installed; the external REDIS_URL was ignored and precompute remains unavailable.'
}
$redisUrl = if ($redisAvailable) { 'redis://127.0.0.1:6380' } else { 'redis://127.0.0.1:1' }

$commonEnv = @{
  DOTENV_CONFIG_PATH = $emptyEnvPath
  NODE_ENV = 'development'
  MONGODB_URI = 'mongodb://127.0.0.1:27030/wealthgenie-demo?replicaSet=rs0'
  MONGODB_EXPECTED_DATABASE = $expectedDatabase
  MONGODB_FLAVOR = 'mongodb'
  MONGODB_AUTO_INDEX = 'false'
  MONGODB_SERVER_SELECTION_TIMEOUT_MS = '5000'
  REDIS_URL = $redisUrl
  REQUIRE_REDIS = $(if ($redisAvailable) { 'true' } else { 'false' })
  DEMO_EXPECTED_MONGODB_DATABASE = $expectedDatabase
  DEMO_EXPECTED_MONGODB_HOST = $expectedHost
  DEMO_EXPECTED_MONGODB_PORT = [string]$expectedPort
  DEMO_EXPECTED_MONGODB_ENVIRONMENT_ID = $expectedEnvironmentId
  DEMO_LIVE_PREFLIGHT = '1'
  DEMO_API_BASE_URL = "http://127.0.0.1:$backendPort/api"
  DEMO_FRONTEND_URL = "http://127.0.0.1:$frontendPort"
  DEMO_PROFILE_COMPLETION_FILE = $profileFixturePath
  DEMO_TAX_CONTEXT_FILE = $taxFixturePath
  DEMO_COMPLETION_IDEMPOTENCY_KEY = 'wealthgenie-local-demo-profile-v1'
  MARKET_DATA_MODE = 'LEGACY'
  MARKET_DATA_PRIMARY_PROVIDER = 'NSE'
  MARKET_EQUITY_HISTORY_STORE_ENABLED = 'false'
  MARKET_EQUITY_HISTORY_RETENTION_DAYS = '0'
  MARKET_BENCHMARK_QUOTE_STORE_ENABLED = 'false'
  MARKET_BENCHMARK_QUOTE_RETENTION_SECONDS = '0'
  MARKET_DATA_REFRESH_ENABLED = 'false'
  COVERAGE_ENABLED = 'true'
  COVERAGE_ALERT_WORKER_ENABLED = 'false'
  AGENT_USE_MODEL_PLANNER = 'false'
  # Only the authenticated loopback read-only preview opts into Upstox.
  # Never enable public market-data redistribution or durable quote storage.
  MARKET_DATA_PRIVATE_DEMO_ENABLED = $(if ($EnablePrivateUpstoxQuotes) { 'true' } else { 'false' })
  UPSTOX_PUBLIC_MARKET_DATA_LICENSE_CONFIRMED = 'false'
  MARKET_DATA_SQL_QUOTE_ENTITLEMENTS_ENABLED = 'false'
  # Keep the isolated demo deterministic unless the operator explicitly opts
  # into durable Plan Review with previously provisioned MongoDB indexes.
  AGENTIC_PLAN_REVIEW_ENABLED = $(if ($EnablePlanReview) { 'true' } else { 'false' })
  AGENT_WORKER_ENABLED = $(if ($EnablePlanReview) { 'true' } else { 'false' })
  AGENT_WORKER_MODE = 'embedded'
  # Local loopback preview only; browser microphone still requires explicit consent.
  GENIEVOICE_TASKS_ENABLED = $(if ($DisableGenieVoice) { 'false' } else { 'true' })
  # Persistent receipts have independent storage and release requirements.
  GENIEVOICE_RECEIPTS_ENABLED = 'false'
  RUNWAY_ENABLED = 'false'
  FINANCIAL_POSTGRES_ENABLED = 'false'
  FINANCIAL_ARCHITECTURE_ENABLED = 'false'
  FINANCIAL_PERSONALIZED_ADVICE_ENABLED = 'false'
  MCP_ENABLED = 'false'
  MCP_REMOTE_ENABLED = 'false'
  MCP_LEGACY_SSE_ENABLED = 'false'
  AGENT_VERIFIABLE_ACTIONS_ENABLED = 'false'
  AGENT_WEBAUTHN_APPROVAL_ENABLED = 'false'
  AGENT_AP2_RESEARCH_ENABLED = 'false'
  JWT_SECRET = $jwtSecret
  JWT_EXPIRES_IN = '7d'
  ML_SERVICE_URL = $mlServiceUrl
  ML_SERVICE_API_KEY = $mlServiceApiKey
  PORT = [string]$backendPort
  LOCAL_DEMO_BIND_LOOPBACK = 'true'
  CORS_ORIGINS = "http://127.0.0.1:$frontendPort"
  NVIDIA_API_KEY = $nvidiaKey
  LLM_PRIMARY_PROVIDER = 'NVIDIA_NIM'
}
if ($EnablePrivateUpstoxQuotes) {
  if ($upstoxAnalyticsToken) { $commonEnv.UPSTOX_ANALYTICS_TOKEN = $upstoxAnalyticsToken }
  elseif ($upstoxFallbackToken) { $commonEnv.UPSTOX_ACCESS_TOKEN = $upstoxFallbackToken }
}
if ($EnableFullFeatures) {
  foreach ($name in $fullFeatureEnv.Keys) { $commonEnv[$name] = $fullFeatureEnv[$name] }
  foreach ($name in @('GENIEVOICE_RECEIPTS_ENABLED', 'RUNWAY_ENABLED', 'COVERAGE_ENABLED', 'FINANCIAL_POSTGRES_ENABLED', 'FINANCIAL_ARCHITECTURE_ENABLED', 'AGENT_STREAM_ENABLED', 'MCP_ENABLED')) {
    $commonEnv[$name] = 'true'
  }
  foreach ($name in @('GENIEPROOF_ENABLED', 'GENIEPROOF_PROOFBREAK_WORKER_ENABLED', 'GENIEDECISION_MONITOR_ENABLED',
      'AGENT_RESEARCH_ENABLED', 'AGENT_A2A_V1_ENABLED', 'AGENT_DEEP_RESEARCH_ENABLED', 'AGENT_ADAPTIVE_RESEARCH_ENABLED',
      'AGENT_RESEARCH_LIVE_SEARCH_ENABLED', 'AGENT_A2A_CARD_SIGNING_ENABLED', 'AGENT_VERIFIABLE_ACTIONS_ENABLED',
      'AGENT_WEBAUTHN_APPROVAL_ENABLED', 'AGENT_AP2_RESEARCH_ENABLED')) {
    $commonEnv[$name] = 'true'
  }
  # This is a separate operator authorization, not a market-data licence.
  $adviceOptIn = Get-DotEnvValue $rootEnvPath 'FINANCIAL_PERSONALIZED_ADVICE_ENABLED'
  if ($adviceOptIn -and $adviceOptIn -cnotin @('true', 'false')) {
    throw 'FINANCIAL_PERSONALIZED_ADVICE_ENABLED must be true or false.'
  }
  if ($adviceOptIn -ceq 'true') { $commonEnv.FINANCIAL_PERSONALIZED_ADVICE_ENABLED = 'true' }
  # Core alert and planning features are local-only and retain existing persistence and model checks.
  $commonEnv.COVERAGE_ALERT_WORKER_ENABLED = 'true'
  $commonEnv.PLAN_HEALTH_SCHEDULER_ENABLED = 'true'
  $commonEnv.AGENT_USE_MODEL_PLANNER = 'true'
  $commonEnv.LLM_DEFAULT_PROVIDER = 'api'
  $configuredModelProvider = Get-DotEnvValue $rootEnvPath 'LLM_PRIMARY_PROVIDER'
  if ($configuredModelProvider) {
    $configuredModelProvider = $configuredModelProvider.ToUpperInvariant()
    if ($configuredModelProvider -notin @('NVIDIA_NIM', 'GROQ', 'GEMINI')) { throw 'Full feature mode requires a supported live model provider.' }
    $commonEnv.LLM_PRIMARY_PROVIDER = $configuredModelProvider
  }
  foreach ($name in @('GROQ_API_KEY', 'GROQ_MODEL', 'GEMINI_API_KEY', 'GEMINI_MODEL')) {
    $value = Get-DotEnvValue $rootEnvPath $name
    if ($value) { $commonEnv[$name] = $value }
  }
  $selectedKeyName = @{ NVIDIA_NIM = 'NVIDIA_API_KEY'; GROQ = 'GROQ_API_KEY'; GEMINI = 'GEMINI_API_KEY' }[$commonEnv.LLM_PRIMARY_PROVIDER]
  $selectedKey = $commonEnv[$selectedKeyName]
  if (-not $selectedKey -or $selectedKey -match '^(?:change[ _-]*me|your[ _-]|replace[ _-]*me|placeholder(?:[ _-]|$)|example(?:[ _-]|$))') {
    throw "Full feature mode requires a usable $selectedKeyName. No model calls were made."
  }
  # Scheduled external calls require explicit operator opt-in. Source-rights checks remain mandatory.
  $refreshOptIn = Get-DotEnvValue $rootEnvPath 'MARKET_DATA_REFRESH_ENABLED'
  if ($refreshOptIn -and $refreshOptIn -cnotin @('true', 'false')) { throw 'MARKET_DATA_REFRESH_ENABLED must be true or false.' }
  if ($refreshOptIn -ceq 'true') { $commonEnv.MARKET_DATA_REFRESH_ENABLED = 'true' }
  # Forward explicit operator configuration, not the confidential agreement.
  # Exact endpoint rights are still enforced by the market-data services.
  foreach ($name in @('UPSTOX_PUBLIC_MARKET_DATA_LICENSE_CONFIRMED', 'MARKET_DATA_SQL_QUOTE_ENTITLEMENTS_ENABLED', 'MARKET_EQUITY_HISTORY_STORE_ENABLED', 'MARKET_BENCHMARK_QUOTE_STORE_ENABLED')) {
    $value = Get-DotEnvValue $rootEnvPath $name
    if ($value -and $value -cnotin @('true', 'false')) { throw "$name must be true or false." }
    if ($value -ceq 'true') { $commonEnv[$name] = 'true' }
  }
  if ($commonEnv.MARKET_DATA_SQL_QUOTE_ENTITLEMENTS_ENABLED -eq 'true' -and $commonEnv.UPSTOX_PUBLIC_MARKET_DATA_LICENSE_CONFIRMED -ne 'true') {
    throw 'SQL quote entitlements require explicit Upstox public distribution confirmation.'
  }
  $mode = Get-DotEnvValue $rootEnvPath 'MARKET_DATA_MODE'
  if ($mode) {
    if ($mode -cnotin @('LEGACY', 'UPSTOX_ONLY')) { throw 'MARKET_DATA_MODE must be LEGACY or UPSTOX_ONLY.' }
    $commonEnv.MARKET_DATA_MODE = $mode
  }
  $primary = Get-DotEnvValue $rootEnvPath 'MARKET_DATA_PRIMARY_PROVIDER'
  if ($primary) {
    if ($primary -cnotin @('NSE', 'UPSTOX')) { throw 'MARKET_DATA_PRIMARY_PROVIDER must be NSE or UPSTOX.' }
    $commonEnv.MARKET_DATA_PRIMARY_PROVIDER = $primary
  }
  if ($commonEnv.MARKET_DATA_MODE -eq 'UPSTOX_ONLY') { $commonEnv.MARKET_DATA_PRIMARY_PROVIDER = 'UPSTOX' }
  if ($commonEnv.UPSTOX_PUBLIC_MARKET_DATA_LICENSE_CONFIRMED -eq 'true' -or $commonEnv.MARKET_DATA_PRIMARY_PROVIDER -eq 'UPSTOX' -or
      $commonEnv.MARKET_EQUITY_HISTORY_STORE_ENABLED -eq 'true') {
    if (-not $upstoxAnalyticsToken -and -not $upstoxFallbackToken) { throw 'Selected Upstox market configuration requires a server-only Upstox token.' }
  }
  foreach ($setting in @(
    @{flag='MARKET_EQUITY_HISTORY_STORE_ENABLED'; limit='MARKET_EQUITY_HISTORY_RETENTION_DAYS'; max=365},
    @{flag='MARKET_BENCHMARK_QUOTE_STORE_ENABLED'; limit='MARKET_BENCHMARK_QUOTE_RETENTION_SECONDS'; max=86400}
  )) {
    if ($commonEnv[$setting.flag] -eq 'true') {
      if ($commonEnv.MARKET_DATA_PRIMARY_PROVIDER -eq 'UPSTOX' -and $commonEnv.UPSTOX_PUBLIC_MARKET_DATA_LICENSE_CONFIRMED -ne 'true') {
        throw 'Upstox durable market storage requires explicit distribution confirmation as well as the existing source-rights checks.'
      }
      $raw = Get-DotEnvValue $rootEnvPath $setting.limit
      $retention = 0
      if (-not [int]::TryParse($raw, [ref]$retention) -or $retention -lt 1 -or $retention -gt $setting.max) {
        throw "$($setting.limit) must be an explicitly approved positive integer within the supported retention bound."
      }
      $commonEnv[$setting.limit] = [string]$retention
    }
  }
  if ($commonEnv.MARKET_EQUITY_HISTORY_STORE_ENABLED -eq 'true') {
    if ($commonEnv.UPSTOX_PUBLIC_MARKET_DATA_LICENSE_CONFIRMED -ne 'true') { throw 'Equity history requires explicit Upstox distribution confirmation.' }
    $targets = Get-DotEnvValue $rootEnvPath 'MARKET_EQUITY_HISTORY_TARGETS'
    if ($targets) { $commonEnv.MARKET_EQUITY_HISTORY_TARGETS = $targets }
  }
  $commonEnv.AGENT_WORKER_MODE = 'external'
  $commonEnv.AGENT_WORKER_ENABLED = 'false'
  $commonEnv.AGENT_WORKER_HEALTH_PORT = [string]$workerPort
  $commonEnv.AGENT_WORKER_HEALTH_HOST = '127.0.0.1'
  $commonEnv.AGENT_IDENTITY_PROVIDER = 'development'
  $commonEnv.AGENT_A2A_RESEARCH_URL = "http://127.0.0.1:$researchPort"
  $commonEnv.RESEARCH_SEARCH_PROVIDER = 'configured'
  $commonEnv.AGENT_APPROVAL_PROVIDER = 'webauthn'
  $commonEnv.WEBAUTHN_ORIGIN = "http://localhost:$frontendPort"
  $commonEnv.WEBAUTHN_RP_ID = 'localhost'
  $commonEnv.CORS_ORIGINS = "http://127.0.0.1:$frontendPort,http://localhost:$frontendPort"
  # Search credentials and card signing private key belong only to ResearchAgent.
  $researchEnv = @{
    NODE_ENV = 'development'; DOTENV_CONFIG_PATH = $emptyEnvPath; PORT = [string]$researchPort
    AGENT_A2A_V1_ENABLED = 'true'; AGENT_IDENTITY_PROVIDER = 'development'
    AGENT_A2A_PUBLIC_URL = "http://127.0.0.1:$researchPort"; AGENT_A2A_BIND_HOST = '127.0.0.1'
    AGENT_A2A_CARD_SIGNING_ENABLED = 'true'; RESEARCH_SEARCH_PROVIDER = 'configured'
  }
  foreach ($name in @('AGENT_A2A_DEV_TOKEN', 'AGENT_A2A_CARD_SIGNING_PRIVATE_KEY', 'AGENT_A2A_CARD_SIGNING_KEY_ID',
      'RESEARCH_SEARCH_PROVIDER_URL', 'RESEARCH_SEARCH_PROVIDER_TOKEN')) {
    if ($fullFeatureEnv.ContainsKey($name)) { $researchEnv[$name] = $fullFeatureEnv[$name] }
  }
  $commonEnv.Remove('AGENT_A2A_CARD_SIGNING_PRIVATE_KEY')
  $commonEnv.Remove('RESEARCH_SEARCH_PROVIDER_TOKEN')
  $workerEnv = $commonEnv.Clone()
  $workerEnv.AGENT_WORKER_ENABLED = 'true'
  $workerEnv.Remove('UPSTOX_ANALYTICS_TOKEN')
  $workerEnv.Remove('UPSTOX_ACCESS_TOKEN')
  $workerEnv.MARKET_DATA_REFRESH_ENABLED = 'false'
  $workerEnv.UPSTOX_PUBLIC_MARKET_DATA_LICENSE_CONFIRMED = 'false'
  $workerEnv.MARKET_DATA_SQL_QUOTE_ENTITLEMENTS_ENABLED = 'false'
  $workerEnv.MARKET_EQUITY_HISTORY_STORE_ENABLED = 'false'
  $workerEnv.MARKET_BENCHMARK_QUOTE_STORE_ENABLED = 'false'
  $workerEnv.Remove('MARKET_EQUITY_HISTORY_TARGETS')
  $workerEnv.COVERAGE_ALERT_WORKER_ENABLED = 'false'
  # Existing startup/index/authorization checks remain the authority. No migration
  # or source entitlement is fabricated by this profile.
}
if ($nvidiaModel) {
  $commonEnv.NVIDIA_NIM_MODEL = $nvidiaModel
  if ($EnableFullFeatures) { $workerEnv.NVIDIA_NIM_MODEL = $nvidiaModel }
}
if ($sourceSha) { $commonEnv.APP_BUILD_SHA = $sourceSha }
if ($EnableFullFeatures -and $sourceSha) { $workerEnv.APP_BUILD_SHA = $sourceSha }

if ($EnablePlanReview) {
  # Fail before API launch if the verified isolated database lacks Phase 4/5
  # checkpoint indexes or the durable Plan Review queue-admission fence.
  $preflightScript = Join-Path $repoRoot 'server/scripts/verifyPlanReviewDemoReadiness.js'
  if (-not (Test-Path -LiteralPath $preflightScript -PathType Leaf)) {
    throw 'Plan Review readiness verifier missing; no backend started.'
  }
  $readinessProcess = Start-HiddenProcess $nodeExe 'scripts/verifyPlanReviewDemoReadiness.js' (Join-Path $repoRoot 'server') $commonEnv 'demo-plan-review-readiness'
  if (-not $readinessProcess.WaitForExit(20000) -or $readinessProcess.ExitCode -ne 0) {
    throw 'Plan Review Phase 4/5 persistence preflight failed. No migration was attempted. Back up the verified isolated demo database; apply explicit Phase 4 and Phase 5 migrations as documented in docs/operations/plan-review-recovery.md.'
  }
}
if (Test-ListeningPort $backendPort) {
  if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) {
    throw "Backend port $backendPort is occupied without a matching prior startup record; it was not contacted or stopped."
  }
  $priorProcessState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
  $backendOwners = @(Get-NetTCPConnection -State Listen -LocalPort $backendPort -ErrorAction SilentlyContinue | Select-Object -ExpandProperty OwningProcess -Unique)
  $backendMatches = ($priorProcessState.repository -eq $repoRoot) -and ($priorProcessState.branch -eq 'main') `
    -and ($priorProcessState.head -eq $head) -and ($priorProcessState.checkoutFingerprint -eq $checkoutFingerprint) `
    -and ($priorProcessState.rootEnvIdentity -eq $rootEnvIdentity) -and ($priorProcessState.privateUpstoxEnabled -eq [bool]$EnablePrivateUpstoxQuotes) -and `
    ($priorProcessState.genieVoiceEnabled -eq (-not [bool]$DisableGenieVoice)) -and `
    ($priorProcessState.fullFeaturesEnabled -eq [bool]$EnableFullFeatures) -and `
    (-not $EnableFullFeatures -or ($priorProcessState.workerPort -eq $workerPort -and $priorProcessState.researchPort -eq $researchPort)) -and `
    ($priorProcessState.planReviewEnabled -eq [bool]$EnablePlanReview) -and $priorProcessState.backendPid `
    -and ($backendOwners -contains [int]$priorProcessState.backendPid) `
    -and (Test-ProcessExecutable ([int]$priorProcessState.backendPid) $nodeExe)
  if (-not $backendMatches) {
    throw "Backend port $backendPort is not the recorded Node process for this exact source/configuration; it was not contacted or stopped."
  }
  $backendPid = [int]$priorProcessState.backendPid
  $live = Wait-Http "http://127.0.0.1:$backendPort/health/live" 8
  if ($sourceSha -and $live.buildSha -ne $sourceSha) { throw "Backend port $backendPort is occupied by a backend with a different build identity; it was not stopped." }
  if ($live.status -ne 'ALIVE') { throw "Backend port $backendPort is occupied by an unverified backend; it was not stopped." }
} else {
  $serverProcess = Start-HiddenProcess $nodeExe 'server.js' (Join-Path $repoRoot 'server') $commonEnv 'demo-backend'
  $backendPid = $serverProcess.Id
}
$live = Wait-Http "http://127.0.0.1:$backendPort/health/live"
$ready = Wait-Http "http://127.0.0.1:$backendPort/health/ready"
if ($live.status -ne 'ALIVE' -or ($sourceSha -and $live.buildSha -ne $sourceSha) -or $ready.status -ne 'READY') {
  throw 'The local backend did not pass its build/readiness checks; no data was repaired or migrated.'
}
$verification = Invoke-RestMethod -Uri "http://127.0.0.1:$backendPort/health/verification" -Headers @{
  'X-Demo-Expected-Mongodb-Database' = $expectedDatabase
  'X-Demo-Expected-Mongodb-Host' = $expectedHost
  'X-Demo-Expected-Mongodb-Port' = [string]$expectedPort
  'X-Demo-Expected-Mongodb-Environment-Id' = $expectedEnvironmentId
} -TimeoutSec 5
if (($verification.status -ne 'DEMO_DATABASE_VERIFIED') -or ($verification.mongo.environmentSentinelVerified -ne $true) -or ($verification.mongo.transactionCapable -ne $true)) {
  throw 'Backend database identity verification failed; no account or profile mutations were performed.'
}
if (($RequireRedis -or $redisAvailable) -and (($verification.redis.required -ne $true) -or ($verification.redis.connected -ne $true))) {
  throw 'The running backend is not configured for the verified isolated Redis instance; use an unused backend port so it starts with the required Redis policy.'
}

if ($EnableFullFeatures) {
  # Only after the API process and database identity are verified.
  Start-FullFeatureService 'research' $researchPort 'agents/research/researchAgentServer.js' $researchEnv
  $meshProbe = Start-HiddenProcess $nodeExe 'scripts/verifyResearchMeshConnection.js' (Join-Path $repoRoot 'server') $commonEnv 'demo-research-mesh-verification'
  if (-not $meshProbe.WaitForExit(15000) -or $meshProbe.ExitCode -ne 0) {
    throw 'ResearchMesh signed Agent Card verification failed. Check the configured public JWK, key ID and ResearchAgent log.'
  }
  Start-FullFeatureService 'worker' $workerPort 'worker.js' $workerEnv
}

$frontendEnv = @{
  VITE_API_URL = '/api'
  VITE_DEV_API_TARGET = "http://127.0.0.1:$backendPort"
  VITE_GENIEVOICE_TASKS_ENABLED = $commonEnv.GENIEVOICE_TASKS_ENABLED
  VITE_GENIEVOICE_RECEIPTS_ENABLED = $commonEnv.GENIEVOICE_RECEIPTS_ENABLED
  VITE_RUNWAY_ENABLED = $commonEnv.RUNWAY_ENABLED
  VITE_FINANCIAL_POSTGRES_ENABLED = $commonEnv.FINANCIAL_POSTGRES_ENABLED
  VITE_FINANCIAL_ARCHITECTURE_ENABLED = $commonEnv.FINANCIAL_ARCHITECTURE_ENABLED
  VITE_COVERAGE_ENABLED = $commonEnv.COVERAGE_ENABLED
  HOST = '127.0.0.1'
  PORT = [string]$frontendPort
}
if ($sourceSha) { $frontendEnv.VITE_BUILD_SHA = $sourceSha }
if (-not (Test-ListeningPort $frontendPort)) {
  $vitePath = Join-Path $repoRoot 'reactapp/node_modules/vite/bin/vite.js'
  if (-not (Test-Path -LiteralPath $vitePath -PathType Leaf)) { throw 'The installed Vite runtime is unavailable; no dependency installation was attempted.' }
  $viteArgs = '"' + $vitePath + '" --host 127.0.0.1 --port ' + $frontendPort + ' --strictPort'
  $frontendProcess = Start-HiddenProcess $nodeExe $viteArgs (Join-Path $repoRoot 'reactapp') $frontendEnv 'demo-frontend'
  $frontendPid = $frontendProcess.Id
} else {
  if (-not $priorProcessState) {
    if (-not (Test-Path -LiteralPath $statePath -PathType Leaf)) {
      throw "Frontend port $frontendPort is occupied without a matching prior startup record; it was not contacted or stopped."
    }
    $priorProcessState = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
  }
  $frontendOwners = @(Get-NetTCPConnection -State Listen -LocalPort $frontendPort -ErrorAction SilentlyContinue | Select-Object -ExpandProperty OwningProcess -Unique)
  $frontendMatches = ($priorProcessState.repository -eq $repoRoot) -and ($priorProcessState.branch -eq 'main') `
    -and ($priorProcessState.head -eq $head) -and ($priorProcessState.checkoutFingerprint -eq $checkoutFingerprint) `
    -and ($priorProcessState.rootEnvIdentity -eq $rootEnvIdentity) -and ($priorProcessState.privateUpstoxEnabled -eq [bool]$EnablePrivateUpstoxQuotes) -and `
    ($priorProcessState.genieVoiceEnabled -eq (-not [bool]$DisableGenieVoice)) -and `
    ($priorProcessState.fullFeaturesEnabled -eq [bool]$EnableFullFeatures) -and `
    (-not $EnableFullFeatures -or ($priorProcessState.workerPort -eq $workerPort -and $priorProcessState.researchPort -eq $researchPort)) -and `
    ($priorProcessState.planReviewEnabled -eq [bool]$EnablePlanReview) -and $priorProcessState.frontendPid `
    -and ($frontendOwners -contains [int]$priorProcessState.frontendPid) `
    -and (Test-ProcessExecutable ([int]$priorProcessState.frontendPid) $nodeExe)
  if (-not $frontendMatches) {
    throw "Frontend port $frontendPort is not the recorded Node process for this exact source/configuration; it was not contacted or stopped."
  }
  $frontendPid = [int]$priorProcessState.frontendPid
}
$frontendVerified = Wait-Frontend "http://127.0.0.1:$frontendPort/login"
if (-not $frontendVerified) { throw 'The local frontend did not become reachable.' }
$processState = [pscustomobject]@{
  repository = $repoRoot
  branch = $branch
  head = $head
  checkoutFingerprint = $checkoutFingerprint
  rootEnvIdentity = $rootEnvIdentity
  worktreeClean = [bool](-not $gitStatus)
  mongoPort = $expectedPort
  mongoDbPath = $mongoDbPath
  redisPort = $(if ($redisAvailable) { $redisPort } else { $null })
  redisUrl = $redisUrl
  redisRequired = [bool]$redisAvailable
  backendPort = $backendPort
  frontendPort = $frontendPort
  privateUpstoxEnabled = [bool]$EnablePrivateUpstoxQuotes
  genieVoiceEnabled = (-not [bool]$DisableGenieVoice)
  fullFeaturesEnabled = [bool]$EnableFullFeatures
  workerPort = $workerPort
  researchPort = $researchPort
  planReviewEnabled = [bool]$EnablePlanReview
  browserSmokeRequired = [bool]$RequireBrowser
  browserVerified = $false
  sourceShaPublished = [bool]$sourceSha
  backendPid = $backendPid
  frontendPid = $frontendPid
}
# Record ownership before the optional browser smoke so a failed smoke can be
# retried safely against the same launcher-owned services.
$processState | ConvertTo-Json | Set-Content -LiteralPath $statePath -Encoding utf8
# The same-origin browser API proxy must reach a real Express response, not
# Vite's HTML fallback. Check after recording ownership to allow safe retries.
$proxiedApi = Wait-Http "http://127.0.0.1:$frontendPort/api/health" 10
$directApi = Wait-Http "http://127.0.0.1:$backendPort/api/health" 10
if ($proxiedApi.status -ne 'ok' -or $proxiedApi.service -ne $directApi.service -or
    $directApi.status -ne 'ok' -or -not $proxiedApi.engines -or
    [Math]::Abs([double]$proxiedApi.uptime_seconds - [double]$directApi.uptime_seconds) -gt 15) {
  throw 'Frontend API proxy did not return the expected running API health contract.'
}
if ($sourceSha) {
  $proxyResponse = Invoke-WebRequest -Uri "http://127.0.0.1:$frontendPort/api/health" -TimeoutSec 5 -UseBasicParsing
  if ([string]$proxyResponse.Headers['X-WealthGenie-Build'] -ne $sourceSha) {
    throw 'Frontend proxy is serving a different or unidentified API build.'
  }
}
Write-Host 'Frontend API proxy: live Express health contract verified.'
if ($RequireBrowser) {
  $browserSmokeScript = Join-Path $repoRoot 'scripts/demoBrowserSmoke.mjs'
  if (-not (Test-Path -LiteralPath $browserSmokeScript -PathType Leaf)) {
    throw 'The read-only browser smoke script is missing; rendered UI verification was not attempted.'
  }
  $browserOrigin = "http://127.0.0.1:$frontendPort"
  $browserOutput = @(& $nodeExe $browserSmokeScript $browserOrigin 2>&1)
  if ($LASTEXITCODE -ne 0) {
    throw 'Rendered browser verification failed. The frontend remains available for inspection; no account or financial data was changed.'
  }
  $processState.browserVerified = $true
  $processState | ConvertTo-Json | Set-Content -LiteralPath $statePath -Encoding utf8
  Write-Host (($browserOutput | Out-String).Trim())
}
Write-Host "Backend VERIFIED: loopback port $backendPort, READY, connected to the existing demo sentinel and transaction-capable replica set."
Write-Host "Frontend HTTP VERIFIED: loopback port $frontendPort, login document returned HTTP 200 with the React root element."
if (-not $RequireBrowser) {
  Write-Host 'Rendered browser UI NOT VERIFIED: pass -RequireBrowser to run the read-only loopback browser smoke.'
}
if ($EnablePrivateUpstoxQuotes) {
  Write-Host 'Private Upstox demo: server-only credential configured (hidden); authenticated localhost quotes allowed; LIVE PROVIDER CONNECTIVITY NOT VERIFIED.'
} else {
  Write-Host 'Private Upstox demo: disabled. Pass -EnablePrivateUpstoxQuotes with a project-root token to enable it.'
}
Write-Host 'GenieVoice: local preview configuration selected by the launcher; microphone and voice behavior have not been verified.'
if ($DisableGenieVoice) { Write-Host 'GenieVoice local preview disabled by operator.' }
else { Write-Host 'GenieVoice local preview enabled; use -DisableGenieVoice to opt out.' }
if ($EnableFullFeatures) {
  Write-Host 'Full local workspace profile selected, including ResearchMesh and the external monitoring worker. Provider data, receipts and end-to-end behavior still require independent verification.'
  Write-Host "For WebAuthn passkeys, open http://localhost:$frontendPort (the configured relying-party origin)."
  if ($commonEnv.FINANCIAL_PERSONALIZED_ADVICE_ENABLED -eq 'true') {
    Write-Host 'Top 3 product comparison: operator-authorized configuration selected; actual product coverage is not verified.'
  } else {
    Write-Host 'Top 3 product comparison: catalog enabled; personalized advice remains separately gated by FINANCIAL_PERSONALIZED_ADVICE_ENABLED.'
  }
}
else { Write-Host 'Persistent voice receipts and extended financial workspaces remain opt-in with -EnableFullFeatures.' }
Write-Host 'Credentials source: project-root .env only; server/.env was not loaded. Credential values were not printed.'
if ($serverPassword -and $serverPassword -cne $demoPassword) {
  Write-Host 'Environment note: root/server demo passwords differ; the verified root .env value was selected without changing either file.'
}
if (-not $sourceSha) {
  Write-Host 'Build identity: unavailable because the worktree is dirty; no commit SHA was published as a build claim.'
}
Write-Host 'The launcher itself performed no registration, database migration, index creation or profile mutation.'
if ($EnableFullFeatures) {
  Write-Host 'Cash reconfirmation alerts and live model planning are configured; provider calls and actual outcomes remain unverified.'
  Write-Host ('Scheduled market refresh configured: ' + $commonEnv.MARKET_DATA_REFRESH_ENABLED + '. Source-rights checks still apply.')
  Write-Host ('Selected market mode: ' + $commonEnv.MARKET_DATA_MODE + '; distribution confirmation: ' + $commonEnv.UPSTOX_PUBLIC_MARKET_DATA_LICENSE_CONFIRMED + '; historical storage: ' + $commonEnv.MARKET_EQUITY_HISTORY_STORE_ENABLED + '; benchmark storage: ' + $commonEnv.MARKET_BENCHMARK_QUOTE_STORE_ENABLED + '.')
  Write-Host 'These settings do not establish endpoint rights or successful provider access.'
}
