# Repeat the tool comparison

From the root of a trusted checkout on Apple silicon macOS or x86-64 Linux (Ubuntu 24.04), run

```sh
bash scripts/tool_comparison/run.sh check
```

Use a host with a C toolchain, pkg-config, curl, tar, shasum, Ruby and Bash.
Crystal can execute macros while checking a file. Review new fixtures before running them.
The script downloads the versions in [tools.sh](tools.sh) and [amber.pin](amber.pin) into a fresh directory.
Each archive must match its SHA-256 before extraction.
The script builds the comparison programs with crystal-alpha, runs the specs and measures each side in a clean project.
Workers share the verified binaries and have separate compiler caches.
A Ruby supervisor allows each command 60 seconds.
A failed or stalled worker stops its peers and their children before either published file is replaced.
The script checks the page and the per-pair results byte for byte.
Every check repeats Ameba, both Amber paths and both compiler builds and formatters on both sides of every pair.
A full renewal also runs both method searches on every file.
To stay within the hosted time budget, a check repeats those supplemental searches on the uncalled-method probe and the two neighboring rule families for statements after an exit.
The method list can earn credit only for an uncalled method.
The spec walks the whole inventory to verify that a check runs every command eligible for credit.
A check uses the published snapshot date so time passing alone cannot change the page.

## Update a release

The [workflow](../../.github/workflows/tool-comparison.yml) waits for the release build to upload and verify its archives.
Two Linux jobs measure alternate entries in the same inventory.
A final job verifies both pins, requires one report per pair and checks the page and results.
Local checks run measurement and comparison through one script.
Each worker has its own process group and compiler cache.
It checks the completed release tag and checks the latest release weekly.
A new tag supplies its exact version and both GitHub archive digests for a trial measurement.
A changed digest under the same version stops the job.
A difference fails the job and shows a diff. The job has read access.

Review the release and its checksums. Update `amber.pin` in the order tag, Darwin arm64 SHA-256, Linux x86-64 SHA-256.
For a compiler or Ameba upgrade, update both platform pins in `tools.sh`, the version line in `page.cr` and the relevant examples.
Review the release's diagnostic IDs against `Observation#caught?` and the command parsers.
Add a newly relevant code along with its closest unrelated example.
Run `bash scripts/tool_comparison/run.sh renew` to write today's UTC date, [results.json](results.json) and [the page](../../docs/tool-comparison.md).
Review their changes together and run the check again.
The pull request job checks the proposed pins.

## Evidence and limits

[Pairs](pairs.json) are in row order, one pair per line.
Each has a key, target lines, code and a correction.
Optional path fields override `src/probe.cr`. Six pairs change only the filename.
`bad_base64` preserves one malformed byte.
Keep the original bytes, including line endings.
Update [SHA256SUMS](SHA256SUMS) after reviewing changes to inputs.
The Ameba examples identify a representative spec in [v1.7.1](https://github.com/crystal-ameba/ameba/tree/a0eb6df4bab9f7056c7d154bdec0be00694d9c28).
The project fixture pins the sources of the [Amber pack](amber_v2.yml.fixture) and [Grant pack](tenancy.yml.fixture).
The notices cover adapted examples and pack files from [Ameba](LICENSE-ameba), [Amber](LICENSE-amber) and [Grant](LICENSE-grant).

Each result lists the qualifying commands. An empty list means none qualified.
The library and editor paths check different policies.
The editor entry point runs the server analyzer on a saved file. It does not test an editor extension or transport.
The compiler's bare key means `build --no-codegen --warnings all`.
The suffixes `-format` and `-reach` mean `tool format --check -` and `tool unreachable --format json`.
An uncalled method differs from a statement after a return.
Each command needs its own quiet correction. A diagnostic for another fault on the same line earns no credit.
Malformed input can fail analysis. The exact known byte failure is listed separately and a different failure stops the run.

The [specs](comparison_spec.cr) walk the target line, diagnostic ID and correction independently.
They check both compiler type conflicts, malformed reports, byte preservation, the two directions and missing rows.
For a negative control, change `good.empty?` in `Observation#caught?` to `true` in a disposable copy.
The quiet-control example must fail. Restore the source before measuring.
