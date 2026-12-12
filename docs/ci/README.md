# Amber CLI checks and releases

The [GitHub Actions workflows](../../.github/workflows/) define the checks for this repository.

## Pull requests

[CI](../../.github/workflows/ci.yml) runs on pull requests into `main` or `master` and on pushes to those branches. It checks version references, builds the CLI and language server, and runs the test suite on Ubuntu and macOS. The generated-app checks cover additional platforms. Open the failing job in the pull request’s Checks tab to find the command and its output.

CI caches downloaded shards by operating system and lockfile. It installs the dependencies for each checkout so that an older cache cannot add unpinned files to `lib/`.

## Releases

Follow the [release checklist](../RELEASE_CHECKLIST.md) to verify the framework pin, generated apps and platform requirements. Tag the reviewed commit and publish its GitHub release. Publication triggers the [release workflow](../../.github/workflows/release.yml), which builds the archives and uploads the assets to the published release. Check the uploaded checksums before updating the Homebrew formula.

For a test build, open **Build and Release Binaries** in Actions, select **Run workflow**, and supply a branch or tag as the required `ref`. The upload to a published release runs only for the release event.
