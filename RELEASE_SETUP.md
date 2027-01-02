# Release Process

This guide documents the current Amber CLI release path and the checks we expect before updating any public install instructions.

## What "Done" Looks Like

A successful release means all of the following have been reviewed and run:

1. A published GitHub release in `amberframework/amber_cli` builds macOS and Linux binaries.
2. The workflow uploads binary archives and checksum files. It packages a
   source archive from the tagged commit and uploads its SHA-256 for Homebrew.
3. The reviewed tap commit contains the Amber and Minecart source archive URLs
   and SHA-256 values. It is pushed only after both archives are available.
4. Tap install validation passes on supported Homebrew platforms.
5. The vision gate is green on all three platforms before announcing (see
   [Vision gate](#vision-gate) below).
6. On Apple Silicon macOS, x86_64 Linux, and ARM64 Linux, validation proves a clean
   machine can:
   - `brew install amberframework/amber_cli/amber_cli`
   - `brew test amber_cli`
   - create the ECR web template with `amber new smoke_app --type web`
   - use Minecart to write and verify the app lock, build and verify assets, run
     specs, and build the generated app
   - launch the built app and request `/` plus its manifest-rendered
     fingerprinted CSS, JavaScript, image, and favicon URLs

The install guides use the released packages: they tap both taps, trust the three
formulae and run `brew install`. The formula fixes the release and the SHA-256 of
each download, so merging the tap's pull request is what gives users the new
version. Homebrew-core dependencies still follow the local core
catalog rather than exact versions pinned by this tap.

If any one of those steps is red, the release is not ready to announce.

## PR Expectations For Release Work

Every PR that changes installation, packaging, generated scaffolds, or release automation should document:

- why the change is needed now
- whether it affects the release or install path
- what verification proves it works
- which ADR or SOP entry explains the longer-lived decision

Use the repository PR template for this so release context stays attached to the code review itself.

## Repositories and Workflows

- `amberframework/amber_cli`
  - [`.github/workflows/release.yml`](.github/workflows/release.yml)
  - [`scripts/build_release.sh`](scripts/build_release.sh)
- `amberframework/homebrew-amber_cli`
  - `Formula/amber_cli.rb` and `Formula/minecart.rb`
  - `.github/workflows/validate-install.yml`

## Required Secrets

No cross-repository token is needed. Formula updates are reviewed and committed
with the exact source archive SHA-256 values after the release assets exist.

## Release Flow

### 1. Update the version

Set `version:` in `shard.yml` to the release version you want to publish, then run:

```bash
ruby scripts/version_references.rb write
```

It updates `AmberCLI::VERSION`, the release candidate contract check, the README and the
guides listed in [`scripts/version_references.yml`](scripts/version_references.yml).
CI runs `ruby scripts/version_references.rb check` on every pull request. It also
finds the version typed by hand in a guide; `docs/ONBOARDING.md` names none, because
it installs whatever the tap releases.

To move the tagged releases `amber new` pins (Amber, Grant, Gemma, asset_pipeline,
crystal-mysql, Beryl, Mica and crystal-db), change only their
`tag:` in [`scripts/pinned_releases.yml`](scripts/pinned_releases.yml), then run:

```bash
ruby scripts/pinned_releases.rb write
```

It resolves each commit and tree with git and each checksum with `minecart lock`,
records them in `scripts/pinned_releases.lock.yml`, and rewrites the files the
source lists. CI runs `ruby scripts/pinned_releases.rb check`; `verify` resolves
the tags again and compares without writing.

crystal-audio, crystal-pg and crystal-sqlite3, which only native apps pin, move by hand:
change their values under `native_releases:` in that file and in
`src/amber_cli/pinned_releases.cr`. `check` fails while the two differ.

When the Amber pin moves, draw the route table again. Use the CLI you just built
and the Crystal Alpha compiler:

```bash
amber new /tmp/shop --assume-yes --skip-agent-setup
ruby scripts/probe_written_routes.rb /tmp/shop
```

It records in `spec/fixtures/written_routes.json` what that Amber's router holds
for each route form. The specs fail until the table names the pinned Amber.

### 2. Run the local release build

From the CLI repo:

```bash
./scripts/build_release.sh X.Y.Z
```

That should produce:

- `dist/amber_cli-darwin-arm64.tar.gz`,
  `dist/amber_cli-linux-x86_64.tar.gz`, or
  `dist/amber_cli-linux-arm64.tar.gz`
- matching `.sha256` output

### 3. Dry-run the GitHub build matrix

Before publishing a release, test the exact workflow on the branch you plan to tag:

```bash
gh workflow run release.yml \
  --repo amberframework/amber_cli \
  --ref <branch> \
  -f ref=<branch>
```

This exercises the same build matrix as the release workflow without uploading assets or touching the tap.

### 4. Publish the release

After the dry-run is green:

```bash
git tag vX.Y.Z
git push origin vX.Y.Z
gh release create vX.Y.Z --repo amberframework/amber_cli --generate-notes
```

Publishing the release triggers the automated flow:

1. build macOS and Linux binaries
2. upload archives and checksums to the release
3. package the tagged source and publish its archive and checksum

Before pushing the tap commit, download the published
`amber_cli-source-X.Y.Z.tar.gz` archive, verify its sidecar checksum, and compare
its SHA-256 with `Formula/amber_cli.rb`. The CI-generated gzip archive can
have different bytes from a local archive of the same commit, so update the
formula to the published asset hash when they differ. Then run the tap smoke
on macOS and Linux.

## CI Gates To Check

### Release build

In `amberframework/amber_cli`, the release workflow must be green for:

- `Build darwin-arm64`
- `Build linux-x86_64`
- `Build linux-arm64`
- `Upload Release Assets`

### Tap install smoke

In `amberframework/homebrew-amber_cli`, the install smoke workflow must be green for:

- `Install Smoke Test (macos-latest)`
- `Install Smoke Test (ubuntu-latest)`

That workflow explicitly runs:

```bash
brew trust --tap amberframework/amber_cli
HOMEBREW_NO_AUTO_UPDATE=1 brew install amberframework/amber_cli/amber_cli
brew test amber_cli
amber new smoke_app --type web -y
cd smoke_app
minecart install --frozen
amber assets build
amber assets check
crystal spec
crystal build src/smoke_app.cr -o bin/smoke_app
```

It then starts the built application and probes the homepage plus the
manifest-rendered CSS, JavaScript, image, and favicon URLs. It verifies asset
MIME types, immutable cache headers, SRI, and gzip negotiation. The macOS job
also rejects binaries linked to `openssl@1.1`.

### Vision gate

Vision gate green on all three platforms before announcing. The `Vision gate`
workflow ([`.github/workflows/vision-gate.yml`](.github/workflows/vision-gate.yml),
script [`scripts/vision_gate.rb`](scripts/vision_gate.rb)) must be green for:

- `Vision gate darwin-arm64`
- `Vision gate linux-arm64`
- `Vision gate linux-x86_64`

It runs on `release: published` (after waiting for the archives to upload) and
on pull requests that change the gate, the release recipe or the CLI source.
The CLI and LSP use ordinary compilation for pull requests with a verified
diff outside the recipe inputs. Recipe scripts, toolchain workflows, installer
pins, `shard.yml`, `shard.lock` and uncertain diffs keep release optimization.

The gate uses the SHA-256 verified crystal-alpha and Minecart archives in
`scripts/install_archives.sh`. The compiler loads LLVM from its adjacent lib
directory. A manual change to either the compiler version or the tap commit
keeps the selected compiler bottle, including a rebuild of the same version.
Release, manual and full recipe checks also install the pinned Homebrew bottles
of amber, amber-lsp and minecart to check the binaries users receive. Ordinary
PRs skip that pour. Every job checks amber and amber-lsp from the release archive (verified by
sha256), or on a pull request, built in the ordinary or optimized mode of the
release recipe (`scripts/build_release_binaries.sh`, the script `release.yml`
runs). The six apps and the control use `--no-debug` on pull requests, where
the checker must reject a locally built library and its PCRE2-family import.
Manual and release runs use `--release --no-debug` and the full PCRE2
control with `-Duse_pcre2`. The gate runs every generated-app cell (sqlite, pg, mysql, each with and
without `--tls`) against TLS 1.3-only PostgreSQL 17 and MySQL 8.4 servers; each
`--tls` app must complete a TLS 1.3 handshake with the chain verified and refuse
TLS 1.2. Each platform uploads its evidence as `vision-gate-<target>`, with
`gate/summary.md` at the top.

The tap update waits for a green gate: push the new `amber_cli` formula to
`amberframework/homebrew-amber_cli` only after all three jobs pass for the
release.

What the gate checks for crystal-alpha is the compiler binary itself: the
libraries it names may be LLVM, the C++ runtime and the OS layer, and it
holds 0 symbols from the seven families. LLVM's own libraries (libz, libzstd,
libxml2, libedit, ncurses) are a known exception, listed in the summary under
"Known exception: LLVM's own libraries".

v2.0.19, the release current when the gate was added, was built before the
release recipe moved to the released crystal-alpha, so its archive `amber`
fails the tool check on every platform. The first release built by the current
`release.yml` is the first that can pass. On Linux, the `crystal-alpha` wrapper
of agent-crystal 1.22.3-incremental-8 before formula revision 2 exported
`LD_RUN_PATH`, so apps carried a RUNPATH into Homebrew. Revision 2
(crimson-knight/homebrew-agent-crystal#44) removed that export. The current
wrapper supplies `CRYSTAL_PATH` only. The release script clears any inherited
`LD_RUN_PATH` and checks the binaries for embedded library search paths.
`compiler_version` is the installed package version, which carries the formula
revision (`1.22.3-incremental-8_2`).

Dispatch it against a new compiler release before adopting it:

```bash
gh workflow run vision-gate.yml -R amberframework/amber_cli \
  -f compiler_version=1.22.3-incremental-12 \
  -f tap_commit=0ee95ef41587aa76b9912eb625b87dd20ade8ced
```

For a new CLI release, add `-f cli_tag=vX.Y.Z -f sha256_darwin_arm64=...
-f sha256_linux_arm64=... -f sha256_linux_x86_64=...`, and commit those values
as the workflow defaults once the release is green.

## Manual Recovery

If the tap update fails after a release:

1. Download the release assets and checksum files from GitHub.
2. Compare the source asset hash with `Formula/amber_cli.rb` and the Minecart
   source asset hash with `Formula/minecart.rb`.
3. Fix any mismatch in the review branch; never skip verification.
4. Push the reviewed tap commit only after validation passes.

If the release build fails before the tap update:

1. fix the workflow on a branch
2. re-run the dry-run build with `workflow_dispatch`
3. cut a new tag or recreate the release once the build is green

## Current Packaging Direction

The Homebrew tap is the one-install beginner path after the formulae are trusted.
Windows x86-64 passes the generated-app CI gate but has no release archive.

The tap builds both Minecart and Amber CLI from hash-checked source archives.
For eventual `homebrew/core` inclusion, validate the formula against core's
additional audit rules.
