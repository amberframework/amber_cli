# Amber V2 Release Candidate Checklist

Release order matters because generated apps pin a framework version and the
Homebrew formula pins Amber and Minecart source archives and checksums.

## 1. Framework prerequisite

1. Confirm the published `v2.0.0-beta.26.1` prerelease has its source archive and
   checksum and matches the generated app's exact framework pin.
2. Check the framework's migration and support-matrix links.

## 2. CLI release

1. Confirm `shard.yml` and `AmberCLI::VERSION` both say `2.0.35`, committed on
   `release/X.Y.Z` or merged to `main`: that commit is the release commit.
2. Generate a web app and verify it pins the framework prerelease.
3. Verify the generated app pins Grant `0.32.6` and Asset Pipeline `0.45.0`
   by commit, has a Minecart SHA-256 checksum for every dependency, and has
   assistant files. Confirm SQLite uses Grant's own engine without `crystal-sqlite3`.
4. On macOS, x86-64 Linux, and ARM64 Linux, run `minecart install --frozen`; run
   `amber assets build` and `amber assets check`; run app specs; build and start
   the app; then follow the manifest-rendered CSS, JavaScript, SVG, and favicon
   URLs from `/`.
5. For fingerprinted responses, verify MIME, SRI in rendered tags, immutable
   caching, `nosniff`, and gzip negotiation. Confirm CSS rewrites its authored
   image URL and that `public/assets/` contains no source-owned raw entry point.
6. On macOS, reject any binary linked to `openssl@1.1`. Compare the minimum
   macOS of every shipped file with the previous release. Any increase needs
   an explicit decision and a line in the release notes. Check both arm64
   objects and every static library member against `scripts/macos_minimum`.
   Link on macOS 15 and start both commands extracted from the checked
   archive there. Confirm the generated web app uses that same archive.
7. Confirm the Windows x86-64 generated app passes its full CI smoke, including
   launch and asset probes. This is a generated-app release gate, with no
   Windows archive yet.
8. Run the macOS workflows manually on the release commit
   (`gh workflow run ci.yml -R amberframework/amber_cli --ref <release branch or commit's branch>`
   and `gh workflow run build.yml -R amberframework/amber_cli --ref <release branch or commit's branch>`,
   or Actions > CI and Build and Test > Run workflow) and wait for every macOS
   job to pass. Pull requests and default-branch pushes skip macOS until our
   own macOS test VMs take over. A manual run tests the branch head, so list
   each file's manual run on the release commit's full SHA
   (`gh run list -R amberframework/amber_cli --workflow <file> -e workflow_dispatch -c <full sha>`)
   and confirm it passed. If the commit changes, run them again. The Vision
   gate runs its macOS target on `release: published` (section 5).
9. Confirm the CI job "Generated game build, 3-minute playtest, budget
   (hosted)" is green in that run on the release commit: `amber new my_game --type game`
   builds, runs its specs, and plays 3 minutes headless within the kit budget.
10. Tag `v2.0.35`, publish the release, and wait for the binary and source
    archives and checksum files to upload. Tag only the commit whose macOS run
    passed in step 8. Compare the published source archive hash with the
    reviewed Homebrew formula before pushing the tap.

## 3. Homebrew

1. Update the underscore tap, `amberframework/homebrew-amber_cli`.
2. Verify both source archive checksums in the formula.
3. Once the tap's pull request is merged, run the README's install block on macOS
   and Linux. The Install guide workflow does this on Linux when dispatched.
4. Repeat the complete generated-web-app smoke test from the installed formula.

## 4. Documentation

1. Publish framework, CLI, and website guides with the same command names,
   versions, platform matrix, and preview labels.
2. Check that no onboarding page uses a hyphenated tap or formula name, a
   tap without trusted formulae, a fixed tap commit, a personal Amber fork, a moving `v2-dev` dependency, or
   Slang for a new V2 app.
3. Verify all release/download links and commands from a clean shell.

## 5. Vision gate

1. Vision gate green on all three platforms before announcing. The
   `Vision gate` workflow (`.github/workflows/vision-gate.yml`, script
   `scripts/vision_gate.rb`) runs on `release: published` for macOS arm64,
   ARM64 Linux, and x86-64 Linux. It generates sqlite, pg, and mysql apps, each
   with and without `--tls`, with a Post scaffold and a mailer; builds them with
   `--release --no-debug` only; and proves each links only the OS layer, serves
   HTTPS over TLS 1.3 and refuses TLS 1.2, holds every database connection over
   TLS 1.3, and completes a Post round trip. It also checks `amber` and
   `amber-lsp` from the release archive, `amber`, `amber-lsp` and `minecart` as
   the pinned Homebrew bottles install them, `crystal-alpha` itself (LLVM's own
   libraries are a listed known exception), and a `-Duse_pcre2` control that
   must fail. Push the tap update only after the gate is green.
2. Re-run it against a new compiler release before adopting that compiler:
   `gh workflow run vision-gate.yml -R amberframework/amber_cli -f compiler_version=<agent-crystal version> -f tap_commit=<40-hex crimson-knight/homebrew-agent-crystal commit>`.
   For a new CLI release, also pass `-f cli_tag=vX.Y.Z` and the three
   `sha256_*` archive values, then commit them as the workflow defaults.
3. Download each platform artifact (`vision-gate-<target>`) and keep its
   `gate/summary.md` with the release record.

Do not mark the release candidate complete if macOS, x86-64 Linux, or ARM64 Linux cannot
install the CLI and complete the generated web-app and asset smoke, or if the
vision gate is red on any of them. Record a
Windows CI failure as a failed generated-app release gate; Windows packaging
remains a separate open item.
