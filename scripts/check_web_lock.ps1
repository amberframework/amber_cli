function Assert-ReleaseLock([string]$lock, [string]$FrameworkCommit, [string]$FrameworkRepository, [string]$AppPath) {
  # Windows requires Amber, Grant, Gemma, asset_pipeline and crystal-mysql by
  # version and commit. Beryl, Mica and crystal-db need their version and any
  # recorded commit must match. Each entry needs one well-formed checksum.
  # Only macOS and Linux compare digests. The path separator, Git line endings
  # and the missing executable bit change the checksum on Windows.
  $entries = @([regex]::Split($lock, '(?m)^(?=  [A-Za-z0-9_-]+:\r?$)') | Where-Object { $_ -match '^  [A-Za-z0-9_-]+:' })
  if ($entries.Count -eq 0) {
    throw "Minecart lock is missing a checksum for a dependency"
  }
  foreach ($entry in $entries) {
    if ([regex]::Matches($entry, '(?m)^    checksum:').Count -ne 1 -or
        $entry -cnotmatch '(?m)^    checksum: sha256-v2:[0-9a-f]{64}\r?$') {
      throw "Minecart lock is missing a checksum for a dependency"
    }
  }
  $amberEntry = $entries | Where-Object { $_ -match '^  amber:' } | Select-Object -First 1
  if (-not $amberEntry) {
    throw "Minecart did not lock Amber"
  }
  if ($FrameworkCommit) {
    $manifest = [IO.File]::ReadAllText((Join-Path $AppPath "lib/amber/shard.yml"))
    $versions = [regex]::Matches($manifest, '(?m)^version:[ \t]+(["'']?)([0-9][\w.+-]*)\1[ \t]*(?:#.*)?\r?$')
    if ($versions.Count -ne 1) { throw "Expected one version in lib/amber/shard.yml" }
    $expectedVersion = $versions[0].Groups[2].Value
    $expectedAmberCommit = $FrameworkCommit
    $expectedAmberGit = "https://github.com/$FrameworkRepository.git"
  } else {
    $expectedVersion = "2.0.0-rc.1"
    $expectedAmberCommit = "a946d294d17d771972dc0da7dd67af58824d6748"
    $expectedAmberGit = "https://github.com/amberframework/amber.git"
  }
  if ([regex]::Matches($amberEntry, '(?m)^    git:').Count -ne 1 -or
      $amberEntry -cnotmatch "(?m)^    git: $([regex]::Escape($expectedAmberGit))\r?$") {
    throw "Minecart locked Amber from a repository other than $expectedAmberGit"
  }
  $pins = @{
    amber = @("$expectedVersion+git.commit.$expectedAmberCommit")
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
