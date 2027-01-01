$ErrorActionPreference = "Stop"
. "$PSScriptRoot/check_web_lock.ps1"

# Build a Windows lock from the writer's records, with different checkout bytes.
$records = Get-Content "$PSScriptRoot/pinned_releases.lock.yml" -Raw
$checksum = "sha256-v2:" + ("a" * 64)
$lock = "version: 2.0`nshards:`n"
foreach ($row in [regex]::Matches($records, '(?m)^(\w+):\r?\n  version: (\S+)\r?\n  commit: (\w+)')) {
  $shard, $version, $commit = $row.Groups[1..3].Value
  $lock += "  ${shard}:`n"
  if ($shard -eq "amber") {
    $publishedCommit = $commit
    $published = "$version+git.commit.$commit"
    $lock += "    git: https://github.com/amberframework/amber.git`n"
  }
  if ($shard -notin "beryl", "mica", "db") { $version += "+git.commit.$commit" }
  $lock += "    version: $version`n    checksum: $checksum`n"
}

function Expect-Refusal([string]$candidate, [string]$reason, [string]$chosen = "") {
  try {
    Assert-ReleaseLock $candidate $chosen "example/amber" $app
  } catch {
    if ($_.Exception.Message -cne $reason) { throw }
    Write-Host "Refused as expected: $reason"
    return
  }
  throw "Accepted a lock that should fail: $reason"
}

$app = [IO.Directory]::CreateTempSubdirectory().FullName
try {
  Assert-ReleaseLock $lock
  Expect-Refusal ($lock.Replace($published, "9.0.0+git.commit.$publishedCommit")) "Expected amber at $published"

  # One release held to its commit and one held to its version.
  $grant, $beryl = "grant", "beryl" | ForEach-Object { [regex]::Match($lock, "(?m)^  $($_):\n    version: (\S+)$").Groups[1].Value }
  $grantCommit = $grant.Substring($grant.Length - 40)
  $berylCommit = [regex]::Match($records, '(?m)^beryl:\r?\n  version: \S+\r?\n  commit: (\w+)').Groups[1].Value
  Expect-Refusal ($lock.Replace($grantCommit, "0" * 40)) "Expected grant at $grant"
  Expect-Refusal ($lock.Replace("  beryl:`n    version: $beryl", "  beryl:`n    version: 9.9.9")) "Expected beryl at $beryl or $beryl+git.commit.$berylCommit"

  foreach ($bad in @("", "sha256-v2:abc", "$checksum`n    checksum: $checksum")) {
    Expect-Refusal ($lock.Replace($checksum, $bad)) "Minecart lock is missing a checksum for a dependency"
  }

  $chosen = "b" * 40
  $selected = "2.1.0+git.commit.$chosen"
  $other = $lock.Replace("amberframework/amber", "example/amber").Replace($published, $selected)
  $null = New-Item -ItemType Directory -Path "$app/lib/amber" -Force
  Set-Content "$app/lib/amber/shard.yml" "name: amber`nversion: 2.1.0"
  Assert-ReleaseLock ($other.Replace("`n", "`r`n")) $chosen "example/amber" $app
  Expect-Refusal ($other.Replace($chosen, "c" * 40)) "Expected amber at $selected" $chosen
  Expect-Refusal ($other.Replace("2.1.0", "2.1.1")) "Expected amber at $selected" $chosen
  Expect-Refusal ($other.Replace("example/amber", "other/amber")) "Minecart locked Amber from a repository other than https://github.com/example/amber.git" $chosen
  Set-Content "$app/lib/amber/shard.yml" "name: amber"
  Expect-Refusal $other "Expected one version in lib/amber/shard.yml" $chosen
  Write-Host "Windows release lock checks passed"
} finally {
  Remove-Item -Recurse -Force $app
}
