param(
  [Parameter(Mandatory = $true, Position = 0)]
  [string]$Cli,
  [Parameter(Position = 1)]
  [string]$FrameworkCommit = "",
  [Parameter(Position = 2)]
  [string]$FrameworkRepository = "amberframework/amber"
)

$ErrorActionPreference = "Stop"

function Invoke-Checked {
  param(
    [Parameter(Mandatory = $true)]
    [string]$Command,
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Arguments
  )

  & $Command @Arguments
  if ($LASTEXITCODE -ne 0) {
    throw "$Command failed with exit code $LASTEXITCODE"
  }
}

function Assert-ReleaseLock([string]$lock) {
  $entries = @([regex]::Split($lock, '(?m)^(?=  [A-Za-z0-9_-]+:\r?$)') | Where-Object { $_ -match '^  [A-Za-z0-9_-]+:' })
  if ($entries.Count -eq 0) {
    throw "Minecart lock is missing a checksum for a dependency"
  }
  foreach ($entry in $entries) {
    if ([regex]::Matches($entry, '(?m)^    checksum: sha256-v2:[0-9a-f]{64}\r?$').Count -ne 1) {
      throw "Minecart lock is missing a checksum for a dependency"
    }
  }
  $amberEntry = $entries | Where-Object { $_ -match '^  amber:' } | Select-Object -First 1
  if (-not $amberEntry) {
    throw "Minecart did not lock Amber"
  }
  if ($FrameworkCommit) {
    $expectedAmberCommit = $FrameworkCommit
    $expectedAmberGit = "https://github.com/$FrameworkRepository.git"
  } else {
    $expectedAmberCommit = "a946d294d17d771972dc0da7dd67af58824d6748"
    $expectedAmberGit = "https://github.com/amberframework/amber.git"
  }
  if ($amberEntry -notmatch "(?m)^    git: $([regex]::Escape($expectedAmberGit))\r?$") {
    throw "Minecart locked Amber from a repository other than $expectedAmberGit"
  }
  $pins = @{
    amber = @("2.0.0-rc.1+git.commit.$expectedAmberCommit")
    grant = @("0.32.6+git.commit.2d187a4f2e6a9daa7664a34aa90c6786dc3f46b2")
    asset_pipeline = @("0.45.0+git.commit.f585e791b462632c8d71d28c6afc1273b2b0d1ba")
    gemma = @("0.8.2+git.commit.2b79e810e86ada133f79cb689a9eac473e130f32")
    beryl = @("0.2.14", "0.2.14+git.commit.af2e750604e45348df12811db25b1655908d11b4")
    mica = @("0.10.6", "0.10.6+git.commit.6ca707ab9a78413087b37b6c9863f72c37ccea9c")
    db = @("0.15.0", "0.15.0+git.commit.ec7b045b3e2cf5962c029bf676f238f812f40872")
  }
  # The SQLite smoke has no mysql dependency. Check its pin if present.
  if ($entries -cmatch '^  mysql:') {
    $pins.mysql = @("0.22.2+git.commit.afe68eb535ab65347aaf4ad1b46409a05f6214d5")
  }
  foreach ($shard in $pins.Keys) {
    $entry = @($entries -cmatch "^  $($shard):")
    $versions = [regex]::Matches(($entry -join "\n"), '(?m)^    version: (\S+)\r?$')
    if ($entry.Count -ne 1 -or $versions.Count -ne 1 -or $versions[0].Groups[1].Value -cnotin $pins[$shard]) {
      throw "Expected $shard at $($pins[$shard] -join ' or ')"
    }
  }
}

function Assert-UploadPending([string[]]$lines) {
  $summary = @($lines -cmatch '^\d+ examples, ')
  $issue = "https://github.com/amberframework/amber/issues/2519"
  if ($summary.Count -ne 1 -or $summary[0] -cnotmatch '^\d+ examples, 0 failures, 0 errors, 1 pending$' -or
      -not ($lines -clike "*accepts the form when a browser sends files with it (Windows: $issue)")) {
    throw "Expected one pending multipart form example for $issue"
  }
}

$cliPath = (Resolve-Path $Cli).Path
$null = Get-Command minecart -ErrorAction Stop
$smokeRoot = Join-Path $env:RUNNER_TEMP "amber-v2-windows-smoke"
$appPath = Join-Path $smokeRoot "amber_beta_smoke"

if (Test-Path $smokeRoot) {
  Remove-Item -Recurse -Force $smokeRoot
}
New-Item -ItemType Directory -Force $smokeRoot | Out-Null

Invoke-Checked -Command $cliPath -Arguments @("new", $appPath, "--type", "web", "-y")

$shardPath = Join-Path $appPath "shard.yml"
$amberConfigPath = Join-Path $appPath ".amber.yml"
$manifest = [System.IO.File]::ReadAllText($shardPath)
$amberConfig = [System.IO.File]::ReadAllText($amberConfigPath)
$readme = [System.IO.File]::ReadAllText((Join-Path $appPath "README.md"))

foreach ($expected in @("Amber V2 release candidate", "[Amber V2 guide](https://github.com/amberframework/amber/blob/v2.0.0-rc.1/docs/release-candidate-1/first-app.md)")) {
  if (-not $readme.Contains($expected)) {
    throw "Generated README.md is missing $expected"
  }
}

if (-not $manifest.Contains("github: amberframework/amber")) {
  throw "Generated shard.yml does not include Amber"
}
if (-not $manifest.Contains("commit: a946d294d17d771972dc0da7dd67af58824d6748 # v2.0.0-rc.1")) {
  throw "Generated shard.yml does not pin the supported Amber release candidate"
}
if (-not $manifest.Contains("github: crimson-knight/grant")) {
  throw "Generated shard.yml does not include Grant"
}
if (-not $manifest.Contains("commit: 2d187a4f2e6a9daa7664a34aa90c6786dc3f46b2 # v0.32.6")) {
  throw "Generated shard.yml does not pin the supported Grant release"
}
if ($manifest.Contains("crystal-sqlite3")) {
  throw "Generated shard.yml lists a SQLite driver; Grant owns it"
}
if (-not $manifest.Contains("github: amberframework/asset_pipeline")) {
  throw "Generated shard.yml does not include Asset Pipeline"
}
if (-not $manifest.Contains("commit: f585e791b462632c8d71d28c6afc1273b2b0d1ba # v0.45.0")) {
  throw "Generated shard.yml does not pin the supported Asset Pipeline release"
}
if (-not (Test-Path (Join-Path $appPath ".claude/CLAUDE.md"))) {
  throw "Minecart did not install assistant files"
}
$assistantBytes = (Get-ChildItem -Path (Join-Path $appPath ".claude") -File -Recurse | Measure-Object -Property Length -Sum).Sum
if ($assistantBytes -ge 10MB) {
  throw "Minecart copied optional dependency AI docs into the beginner app"
}
if (-not ([System.IO.File]::ReadAllText((Join-Path $appPath ".minecart-policy.yml")).Contains("require_exact: true"))) {
  throw "Generated app does not require exact root dependency pins"
}
if (-not $amberConfig.Contains("database: sqlite") -or -not $amberConfig.Contains("model: grant")) {
  throw "Generated .amber.yml does not select SQLite and Grant"
}

if ($FrameworkCommit) {
  $releasedRepository = "    github: amberframework/amber"
  $releasedFramework = "    commit: a946d294d17d771972dc0da7dd67af58824d6748 # v2.0.0-rc.1"
  if (-not $manifest.Contains($releasedRepository)) {
    throw "Generated shard.yml does not contain the expected Amber repository"
  }
  if (-not $manifest.Contains($releasedFramework)) {
    throw "Generated shard.yml does not contain the expected Amber release candidate pin"
  }
  $manifest = $manifest.Replace(
      $releasedRepository,
      "    github: $FrameworkRepository"
    )
  $manifest = $manifest.Replace(
      $releasedFramework,
      "    commit: $FrameworkCommit"
    )
  [System.IO.File]::WriteAllText($shardPath, $manifest)
}

Push-Location $appPath
try {
  Invoke-Checked -Command $cliPath -Arguments @("assets", "check")
  if ($FrameworkCommit) {
    Invoke-Checked -Command "minecart" -Arguments @("install", "--strict-pinning")
  } else {
    Invoke-Checked -Command "minecart" -Arguments @("install", "--frozen")
  }
  $lock = [System.IO.File]::ReadAllText((Join-Path $appPath "shard.lock"))
  Assert-ReleaseLock $lock
  Invoke-Checked -Command $cliPath -Arguments @("assets", "build")
  Invoke-Checked -Command $cliPath -Arguments @("assets", "check")

  $assetManifestPath = Join-Path $appPath "public/assets/manifest.json"
  if (-not (Test-Path $assetManifestPath)) {
    throw "Generated app did not produce an asset manifest"
  }
  $assetManifest = [System.IO.File]::ReadAllText($assetManifestPath) | ConvertFrom-Json
  $css = $assetManifest.assets.'stylesheets/app.css'
  $javascript = $assetManifest.assets.'javascript/app.js'
  $logo = $assetManifest.assets.'images/amber-crystal.svg'
  $favicon = $assetManifest.assets.'images/favicon.svg'
  foreach ($entry in @($css, $javascript, $logo, $favicon)) {
    if (-not $entry.path -or -not $entry.integrity.StartsWith("sha256-")) {
      throw "Asset manifest entry is missing its path or integrity"
    }
    $relativeAssetPath = $entry.path.TrimStart([char[]]@('/'))
    $compiledPath = Join-Path (Join-Path $appPath "public") $relativeAssetPath
    if (-not (Test-Path $compiledPath)) {
      throw "Compiled asset is missing: $compiledPath"
    }
  }
  $relativeCssPath = $css.path.TrimStart([char[]]@('/'))
  $compiledCssPath = Join-Path (Join-Path $appPath "public") $relativeCssPath
  if (-not ([System.IO.File]::ReadAllText($compiledCssPath).Contains($logo.path))) {
    throw "Compiled CSS did not rewrite the authored logo URL"
  }
  if (Test-Path (Join-Path $appPath "public/css/app.css")) {
    throw "Generated app still contains a raw public CSS entry point"
  }

  Invoke-Checked -Command "crystal" -Arguments @("spec")
  Invoke-Checked -Command $cliPath -Arguments @(
    "generate",
    "scaffold",
    "Pet",
    "name:string:required",
    "species:string:required",
    "adopted:bool"
  )

  $routesPath = Join-Path $appPath "config/routes.cr"
  $routes = [System.IO.File]::ReadAllText($routesPath)
  if (-not $routes.Contains('resources "/pets", PetController')) {
    throw "Generated scaffold did not add the Pet resource route"
  }

  $previousAmberEnv = $env:AMBER_ENV
  try {
    $env:AMBER_ENV = "test"
    Invoke-Checked -Command $cliPath -Arguments @("database", "migrate")
  } finally {
    $env:AMBER_ENV = $previousAmberEnv
  }

  # Request specs use Amber's default development environment unless the
  # caller sets AMBER_ENV. Mirror the Unix smoke test and migrate both stores.
  Invoke-Checked -Command $cliPath -Arguments @("database", "migrate")

  Invoke-Checked -Command "crystal" -Arguments @("spec", "--no-color") | Tee-Object -Variable specOutput
  Assert-UploadPending $specOutput
  Invoke-Checked -Command $cliPath -Arguments @("assets", "build")
  Invoke-Checked -Command $cliPath -Arguments @("assets", "check")
  New-Item -ItemType Directory -Force bin | Out-Null
  Invoke-Checked -Command "crystal" -Arguments @(
    "build",
    "src/amber_beta_smoke.cr",
    "-o",
    "bin/amber_beta_smoke.exe"
  )

  $server = $null
  $previousServerPort = $env:AMBER_SERVER_PORT
  try {
    $env:AMBER_SERVER_PORT = "3210"
    $serverPath = Join-Path $appPath "bin/amber_beta_smoke.exe"
    $serverLog = Join-Path $appPath "server.log"
    $serverErrorLog = Join-Path $appPath "server-error.log"
    $server = Start-Process `
      -FilePath $serverPath `
      -PassThru `
      -RedirectStandardOutput $serverLog `
      -RedirectStandardError $serverErrorLog

    $homepage = $null
    for ($attempt = 0; $attempt -lt 30; $attempt++) {
      try {
        $homepage = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:3210/"
        break
      } catch {
        Start-Sleep -Seconds 1
      }
    }
    if (-not $homepage) {
      $serverOutput = if (Test-Path $serverErrorLog) { [System.IO.File]::ReadAllText($serverErrorLog) } else { "" }
      throw "Generated Windows app did not serve its homepage. $serverOutput"
    }
    foreach ($expected in @("Your new idea", "Amber V2 release candidate", $css.path, $javascript.path, $logo.path, $favicon.path, 'integrity="sha256-')) {
      if (-not $homepage.Content.Contains($expected)) {
        throw "Generated homepage did not contain expected asset/page content: $expected"
      }
    }

    $cssResponse = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:3210$($css.path)"
    if (-not $cssResponse.Content.Contains("--amber-accent: #e96918") -or -not $cssResponse.Content.Contains($logo.path)) {
      throw "Fingerprint CSS response did not contain the starter style and rewritten image URL"
    }
    if ($cssResponse.Headers["Content-Type"] -notmatch "text/css") {
      throw "Fingerprint CSS response has the wrong MIME type"
    }
    if ($cssResponse.Headers["Cache-Control"] -notmatch "max-age=31536000" -or $cssResponse.Headers["Cache-Control"] -notmatch "immutable") {
      throw "Fingerprint CSS response is missing immutable caching"
    }

    $javascriptResponse = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:3210$($javascript.path)"
    if ($javascriptResponse.Content -notmatch 'dataset\.javascript = "ready"' -or $javascriptResponse.Headers["Content-Type"] -notmatch "javascript") {
      throw "Fingerprint JavaScript response has the wrong body or MIME type"
    }

    $logoResponse = Invoke-WebRequest -UseBasicParsing -Uri "http://127.0.0.1:3210$($logo.path)"
    if ($logoResponse.Content -notmatch "<svg" -or $logoResponse.Headers["Content-Type"] -notmatch "image/svg\+xml") {
      throw "Fingerprint SVG response has the wrong body or MIME type"
    }

    $gzipHeadersPath = Join-Path $appPath "gzip-headers.txt"
    $gzipBodyPath = Join-Path $appPath "gzip-body.bin"
    & curl.exe --fail --silent `
      --header "Accept-Encoding: gzip" `
      --dump-header $gzipHeadersPath `
      --output $gzipBodyPath `
      "http://127.0.0.1:3210$($css.path)"
    if ($LASTEXITCODE -ne 0) {
      throw "Windows gzip asset request failed with exit code $LASTEXITCODE"
    }
    $gzipHeaders = [System.IO.File]::ReadAllText($gzipHeadersPath)
    if ($gzipHeaders -notmatch "(?im)^Content-Encoding:\s*gzip" -or
        $gzipHeaders -notmatch "(?im)^Content-Type:\s*text/css" -or
        $gzipHeaders -notmatch "(?im)^Vary:\s*Accept-Encoding") {
      throw "Windows gzip asset response is missing encoding, CSS MIME, or Vary headers"
    }
  } finally {
    $env:AMBER_SERVER_PORT = $previousServerPort
    if ($server -and -not $server.HasExited) {
      Stop-Process -Id $server.Id -Force
      Wait-Process -Id $server.Id -ErrorAction SilentlyContinue
    }
  }
} finally {
  Pop-Location
}
