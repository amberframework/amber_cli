# frozen_string_literal: true

require "digest"
require "fileutils"
require "minitest/autorun"
require "open3"
require "tmpdir"
require "yaml"

class ReleaseMacTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  SCRIPT = File.join(ROOT, "scripts/release_macos.sh")
  PACKAGER = File.join(ROOT, "scripts/package_binaries.sh")
  VERSION = "2.0.34"
  COMMIT = "123456789abc"

  def setup
    @dir = Dir.mktmpdir
    @env = {"PATH" => "#{@dir}:#{ENV.fetch('PATH')}"}
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def program(name, output, status = 0)
    path = File.join(@dir, name)
    File.write(path, "#!/bin/sh\nprintf '%s\\n' '#{output}'\nexit #{status}\n")
    File.chmod(0755, path)
  end

  # A thin arm64 Mach-O file of 56 bytes that declares macOS 15.0, or 15.0.PATCH.
  def mach_o(patch: 0, kind: 2)
    command = [0x32, 24, 1, 0x0F0000 + patch, 0x1A0500, 0].pack("L<6")
    [0xFEEDFACF, 0x0100000C, 0, kind, 1, command.bytesize, 0, 0].pack("L<8") + command
  end

  def write_pair(suffix, amber, language_server)
    { "amber" => amber, "amber-lsp" => language_server }.map do |name, bytes|
      path = File.join(@dir, "#{name}#{suffix}")
      File.binwrite(path, bytes)
      File.chmod(0755, path)
      Digest::SHA256.hexdigest(bytes)
    end
  end

  # Packs the pair in @dir, from the repository as the release workflow does.
  def package(*args)
    unless system("command -v sha256sum >/dev/null")
      File.write(File.join(@dir, "sha256sum"), "#!/bin/sh\nexec shasum -a 256 \"$@\"\n")
      File.chmod(0755, File.join(@dir, "sha256sum"))
    end
    out, err, result = Open3.capture3(@env, "bash", PACKAGER, *args, chdir: ROOT)
    [result.exitstatus, out, err]
  end

  def run_step(*args)
    out, err, result = Open3.capture3(@env, "bash", SCRIPT, *args, chdir: @dir)
    [result.exitstatus, out, err]
  end

  def assert_refusal(reason, *args)
    status, _, err = run_step(*args)
    assert_equal [1, "#{reason}\n"], [status, err]
  end

  def test_each_archived_command_must_identify_this_release_and_start_successfully
    program("sw_vers", "15.0")
    program("uname", "arm64")
    expected = {"amber" => "Amber CLI v#{VERSION}", "amber-lsp" => "amber-lsp 1.0.0 (amber_cli #{VERSION}, commit #{COMMIT})"}
    expected.each { |name, value| program(name, value) }
    args = ["start", @dir, VERSION, COMMIT]
    assert_equal 0, run_step(*args).first
    expected.each do |name, value|
      [value.sub(VERSION, "2.0.35"), "", value + " extra"].each do |bad|
        program(name, bad)
        assert_refusal("unexpected #{name} version", *args)
      end
      program(name, value, 1)
      assert_refusal("failed to start #{name}", *args)
      File.unlink(File.join(@dir, name))
      assert_refusal("missing command #{name}", *args)
      program(name, value)
      assert_equal 0, run_step(*args).first
    end
    assert_refusal("unexpected amber-lsp version", "start", @dir, VERSION, "abcdef123456")
    ["14.9", "16.0", "26.7", ""].each do |os|
      program("sw_vers", os)
      assert_refusal("expected the macOS 15 arm64 runner", *args)
    end
    program("sw_vers", "15.8.3")
    program("uname", "x86_64")
    assert_refusal("expected the macOS 15 arm64 runner", *args)
  end

  def test_both_object_digests_are_checked_before_linking
    pins = %w[amber amber-lsp].map do |name|
      File.write(File.join(@dir, "#{name}.o"), name)
      Digest::SHA256.hexdigest(name)
    end
    %w[amber amber-lsp].each_with_index do |name, index|
      path = File.join(@dir, "#{name}.o")
      ["", "a" * 63, "a" * 65, pins[1-index]].each do |bad|
        args = pins.dup
        args[index] = bad
        assert_refusal("checksum mismatch #{name}.o", "link", @dir, *args)
      end
      File.unlink(path)
      assert_refusal("missing input #{name}.o", "link", @dir, *pins)
      File.symlink("missing", path)
      assert_refusal("missing input #{name}.o", "link", @dir, *pins)
      File.unlink(path)
      File.write(path, name)
    end
  end

  def test_archive_hash_is_required_before_reading_members
    path = File.join(@dir, "release.tar.gz")
    assert_refusal("missing input release.tar.gz", "verify", path, "a" * 64)
    File.write(path, "changed")
    ["", "x" * 64, Digest::SHA256.hexdigest("original")].each do |pin|
      assert_refusal("checksum mismatch release.tar.gz", "verify", path, pin)
    end
  end

  def test_a_matching_archive_passes_only_with_programs_for_the_minimum
    path = File.join(@dir, "amber_cli-darwin-arm64.tar.gz")
    {
      [0, 0] => [0, "amber: macOS 15.0\namber-lsp: macOS 15.0\n", ""],
      [1, 0] => [1, "", "#{path}: amber: macOS 15.0.1 exceeds 15.0\n"],
      [0, 1] => [1, "amber: macOS 15.0\n", "#{path}: amber-lsp: macOS 15.0.1 exceeds 15.0\n"]
    }.each do |patches, expected|
      write_pair("", *patches.map { |patch| mach_o(patch: patch) })
      assert system("tar", "-czf", path, "-C", @dir, "amber", "amber-lsp")
      assert_equal expected, run_step("verify", path, Digest::SHA256.file(path).hexdigest)
    end
    link = File.join(@dir, "linked.tar.gz")
    File.symlink(path, link)
    assert_refusal("missing input linked.tar.gz", "verify", link, Digest::SHA256.file(path).hexdigest)
  end

  def test_objects_above_the_minimum_stop_before_the_collector_is_fetched
    fetched = File.join(@dir, "fetched")
    File.write(File.join(@dir, "curl"), "#!/bin/sh\ntouch '#{fetched}'\nprintf changed > collector.tar.gz\n")
    File.chmod(0755, File.join(@dir, "curl"))
    {
      [1, 0] => ["", "amber.o: amber.o: macOS 15.0.1 exceeds 15.0\n"],
      [0, 1] => ["amber.o: macOS 15.0\n", "amber-lsp.o: amber-lsp.o: macOS 15.0.1 exceeds 15.0\n"]
    }.each do |patches, output|
      pins = write_pair(".o", *patches.map { |patch| mach_o(patch: patch, kind: 1) })
      assert_equal [1, *output], run_step("link", @dir, *pins)
      refute File.exist?(fetched)
    end
    pins = write_pair(".o", mach_o(kind: 1), mach_o(kind: 1))
    assert_equal [1, "amber.o: macOS 15.0\namber-lsp.o: macOS 15.0\n", "checksum mismatch collector.tar.gz\n"],
                 run_step("link", @dir, *pins)
    assert File.exist?(fetched)
  end

  def test_start_refuses_a_command_that_is_linked_or_not_executable
    program("sw_vers", "15.0")
    program("uname", "arm64")
    program("amber", "Amber CLI v#{VERSION}")
    program("amber-lsp", "amber-lsp 1.0.0 (amber_cli #{VERSION}, commit #{COMMIT})")
    %w[amber amber-lsp].each do |name|
      path = File.join(@dir, name)
      File.chmod(0644, path)
      assert_refusal("missing command #{name}", "start", @dir, VERSION, COMMIT)
      File.chmod(0755, path)
      File.rename(path, "#{path}.real")
      File.symlink("#{path}.real", path)
      assert_refusal("missing command #{name}", "start", @dir, VERSION, COMMIT)
      File.rename("#{path}.real", path)
    end
    assert_equal 0, run_step("start", @dir, VERSION, COMMIT).first
  end

  def test_each_step_asks_for_its_exact_number_of_words
    { "link" => 3, "verify" => 2, "start" => 3 }.each do |step, count|
      [count - 1, count + 1].each do |size|
        assert_equal [64, "", ""], run_step(step, *[@dir] * size)
      end
    end
    [[], ["pack"]].each do |args|
      assert_equal [64, "", "expected link, verify or start\n"], run_step(*args)
    end
  end

  def test_the_packager_ships_both_commands_the_card_and_their_checksums
    digests = write_pair("", mach_o, mach_o + "second")
    minimum = "amber: macOS 15.0\namber-lsp: macOS 15.0\n"
    { "darwin-arm64" => minimum, "linux-x86_64" => "", "linux-arm64" => "" }.each do |target, checked|
      output = File.join(@dir, target)
      assert_equal [0, "#{checked}amber: OK\namber-lsp: OK\n", ""], package(target, @dir, output)
      name = "amber_cli-#{target}.tar.gz"
      archive = File.join(output, name)
      assert_equal "#{Digest::SHA256.file(archive).hexdigest}  #{name}\n", File.read("#{archive}.sha256")
      unpacked = File.join(output, "unpacked")
      Dir.mkdir(unpacked)
      assert system("tar", "-xzf", archive, "-C", unpacked)
      assert_equal %w[amber amber-lsp checksums.txt share/amber_cli/api/crystal.yml],
                   Dir.glob("**/*", base: unpacked).reject { |path| File.directory?(File.join(unpacked, path)) }.sort
      assert_equal "#{digests[0]}  amber\n#{digests[1]}  amber-lsp\n", File.read(File.join(unpacked, "checksums.txt"))
      assert_equal digests, %w[amber amber-lsp].map { |tool| Digest::SHA256.file(File.join(unpacked, tool)).hexdigest }
      assert_equal File.binread(File.join(ROOT, "src/amber_lsp/cards/crystal.yml")),
                   File.binread(File.join(unpacked, "share/amber_cli/api/crystal.yml"))
    end
  end

  def test_the_packager_refuses_a_wrong_request_or_a_program_above_the_minimum
    output = File.join(@dir, "output")
    [[], ["darwin-arm64", @dir], ["darwin-arm64", @dir, output, "more"]].each do |args|
      assert_equal [64, "", ""], package(*args)
    end
    ["darwin-x86_64", ""].each do |target|
      assert_equal [1, "", "unsupported release target: #{target}\n"], package(target, @dir, output)
    end
    refute File.exist?(output)
    {
      [1, 0] => ["", "amber: macOS 15.0.1 exceeds 15.0\n"],
      [0, 1] => ["amber: macOS 15.0\n", "amber-lsp: macOS 15.0.1 exceeds 15.0\n"]
    }.each_with_index do |(patches, (accepted, reason)), index|
      write_pair("", *patches.map { |patch| mach_o(patch: patch) })
      archive = File.join("#{output}#{index}", "amber_cli-darwin-arm64.tar.gz")
      assert_equal [1, accepted, "#{archive}: #{reason}"], package("darwin-arm64", @dir, "#{output}#{index}")
      refute File.exist?("#{archive}.sha256")
    end
  end

  def test_the_object_build_runs_only_on_apple_silicon
    script = File.join(ROOT, "scripts/build_release_binaries.sh")
    keg = File.join(@dir, "agent-crystal/1.22.3-incremental-12")
    FileUtils.mkdir_p([File.join(keg, "bin"), File.join(keg, "libexec")])
    { "bin/crystal-alpha" => "crystal-alpha", "libexec/agent-crystal-bin" => "compiler" }.each do |path, words|
      program("tool", words)
      File.rename(File.join(@dir, "tool"), File.join(keg, path))
    end
    program("minecart", "installed")
    env = {"PATH" => "#{keg}/bin:#{@env.fetch('PATH')}"}
    { ["Darwin", "x86_64"] => "not a release target: Darwin x86_64\n",
      ["Linux", "x86_64"] => "expected Apple Silicon\n" }.each do |(system_name, machine), reason|
      File.write(File.join(@dir, "uname"), "#!/bin/sh\n[ \"$1\" = -m ] && echo #{machine} || echo #{system_name}\n")
      File.chmod(0755, File.join(@dir, "uname"))
      _, err, result = Open3.capture3(env, "bash", script, File.join(@dir, "objects"), "macos-objects", chdir: ROOT)
      assert_equal [1, reason], [result.exitstatus, err]
      assert_empty Dir.glob(File.join(@dir, "objects/*"))
    end
  end

  # What each job of the release workflow must do, in this order. A line is a command
  # of a step, or an action with the artifact name and the path that it is given.
  REQUIRED_STEPS = {
    "build" => [
      "actions/checkout",
      'actual_arch="$(uname -m)"',
      'expected_arch="${{ matrix.runner_arch }}"',
      'if [[ "$actual_arch" != "$expected_arch" ]]; then',
      "exit 1",
      'ruby scripts/install_ci_compiler.rb | tee "$RUNNER_TEMP/compiler-install.txt"',
      'test "$shard_version" = "$cli_version"',
      'requested_ref="${{ github.event.release.tag_name || github.event.inputs.ref }}"',
      'if [[ "$requested_ref" == v* ]]; then',
      'test "v$shard_version" = "$requested_ref"',
      "bash scripts/build_release_binaries.sh .",
      "./amber --version",
      "test -x amber-lsp",
      "for binary in amber amber-lsp; do",
      'ruby scripts/vision_gate/linkage.rb --kind tool "$binary" linkage-evidence || status=1',
      'exit "$status"',
      "scripts/smoke_generated_web.sh ./amber",
      'bash scripts/package_binaries.sh "${{ matrix.target }}" . dist',
      "actions/upload-artifact amber_cli-${{ matrix.target }} dist/amber_cli-${{ matrix.target }}.tar.gz " \
      "dist/amber_cli-${{ matrix.target }}.tar.gz.sha256"
    ],
    "macos-objects" => [
      "actions/checkout",
      'ruby scripts/install_ci_compiler.rb | tee "$RUNNER_TEMP/compiler-install.txt"',
      '[[ $REQUESTED != v* || $REQUESTED == "v$version" ]]',
      "bash scripts/build_release_binaries.sh objects macos-objects",
      'echo "commit=$commit" >> "$GITHUB_OUTPUT"',
      'echo "amber=$(shasum -a 256 < objects/amber.o | cut -c1-64)" >> "$GITHUB_OUTPUT"',
      'echo "lsp=$(shasum -a 256 < objects/amber-lsp.o | cut -c1-64)" >> "$GITHUB_OUTPUT"',
      "actions/upload-artifact macos-objects objects/*.o"
    ],
    "macos-link" => [
      "actions/checkout",
      "actions/download-artifact macos-objects objects",
      'test "$(git rev-parse HEAD)" = "$SOURCE_COMMIT"',
      'bash scripts/release_macos.sh link objects "$CLI_OBJECT" "$LSP_OBJECT"',
      "for tool in amber amber-lsp; do",
      'ruby scripts/vision_gate/linkage.rb --kind tool "objects/$tool" linkage-evidence',
      "bash scripts/package_binaries.sh darwin-arm64 objects dist",
      'bash scripts/release_macos.sh start dist/verify "$version" "$(git rev-parse HEAD | cut -c1-12)"',
      'echo "digest=$(cut -c1-64 dist/amber_cli-darwin-arm64.tar.gz.sha256)" >> "$GITHUB_OUTPUT"',
      "actions/upload-artifact amber_cli-darwin-arm64 dist/amber_cli-darwin-arm64.tar.gz*"
    ],
    "macos-smoke" => [
      "actions/checkout",
      "actions/download-artifact amber_cli-darwin-arm64 dist",
      'test "$(git rev-parse HEAD)" = "$SOURCE_COMMIT"',
      'bash scripts/release_macos.sh verify dist/amber_cli-darwin-arm64.tar.gz "$EXPECTED"',
      "tar xzf dist/amber_cli-darwin-arm64.tar.gz amber amber-lsp share",
      'ruby scripts/install_ci_compiler.rb | tee "$RUNNER_TEMP/compiler-install.txt"',
      "scripts/smoke_generated_web.sh ./amber"
    ],
    "package-source" => [
      "actions/checkout",
      'requested_ref="${{ github.event.release.tag_name || github.event.inputs.ref }}"',
      'if [[ "$requested_ref" == v* ]]; then',
      'test "v$version" = "$requested_ref"',
      'git archive --format=tar.gz --prefix="amber_cli-${version}/" HEAD > "dist/amber_cli-source-${version}.tar.gz"',
      'sha256sum "amber_cli-source-${version}.tar.gz" > "amber_cli-source-${version}.tar.gz.sha256"',
      "actions/upload-artifact amber_cli-source dist/amber_cli-source-*.tar.gz dist/amber_cli-source-*.tar.gz.sha256"
    ],
    "upload-assets" => [
      "actions/checkout",
      "actions/download-artifact artifacts",
      'test "$(git rev-parse HEAD)" = "$SOURCE_COMMIT"',
      'bash scripts/release_macos.sh verify artifacts/amber_cli-darwin-arm64/amber_cli-darwin-arm64.tar.gz "$EXPECTED"',
      '"artifacts/amber_cli-source/amber_cli-source-${version}.tar.gz" \\',
      '"artifacts/amber_cli-source/amber_cli-source-${version}.tar.gz.sha256" \\',
      'artifacts/amber_cli-darwin-arm64/amber_cli-darwin-arm64.tar.gz \\',
      'artifacts/amber_cli-darwin-arm64/amber_cli-darwin-arm64.tar.gz.sha256 \\',
      'artifacts/amber_cli-linux-x86_64/amber_cli-linux-x86_64.tar.gz \\',
      'artifacts/amber_cli-linux-x86_64/amber_cli-linux-x86_64.tar.gz.sha256 \\',
      'artifacts/amber_cli-linux-arm64/amber_cli-linux-arm64.tar.gz \\',
      'artifacts/amber_cli-linux-arm64/amber_cli-linux-arm64.tar.gz.sha256; do',
      'if [ ! -f "$f" ]; then',
      "exit 1",
      '(cd artifacts/amber_cli-source && sha256sum --check "${source_archive}.sha256")',
      "for target in darwin-arm64 linux-x86_64 linux-arm64; do",
      '(cd "artifacts/amber_cli-${target}" && sha256sum --check "${archive}.sha256") >&2',
      "softprops/action-gh-release",
      'ruby scripts/release_assets.rb "$RELEASE_TAG" artifacts'
    ]
  }.freeze

  # Every setting of each job beside its name and its steps. A setting that is added,
  # such as a condition that switches a job off, differs from this list too.
  OBJECTS = "${{ needs.macos-objects.outputs."
  LINK = "${{ needs.macos-link.outputs."
  JOB_SETTINGS = {
    "build" => {
      "runs-on" => "${{ matrix.os }}",
      "strategy" => { "fail-fast" => false, "matrix" => { "include" => [
        { "target" => "linux-x86_64", "os" => "ubuntu-24.04", "runner_arch" => "x86_64", "baseline_cpu" => "x86-64" },
        { "target" => "linux-arm64", "os" => "ubuntu-24.04-arm", "runner_arch" => "aarch64", "baseline_cpu" => "generic" }
      ] } }
    },
    "macos-objects" => {
      "runs-on" => "macos-26", "timeout-minutes" => 15,
      "outputs" => { "commit" => "${{ steps.compile.outputs.commit }}", "amber" => "${{ steps.compile.outputs.amber }}",
                     "lsp" => "${{ steps.compile.outputs.lsp }}" }
    },
    "macos-link" => {
      "needs" => "macos-objects", "runs-on" => "macos-15", "timeout-minutes" => 15,
      "outputs" => { "digest" => "${{ steps.pack.outputs.digest }}", "commit" => "#{OBJECTS}commit }}" }
    },
    "macos-smoke" => { "needs" => "macos-link", "runs-on" => "macos-26", "timeout-minutes" => 20 },
    "package-source" => { "runs-on" => "ubuntu-24.04" },
    "upload-assets" => {
      "needs" => %w[build macos-link macos-smoke package-source], "runs-on" => "ubuntu-24.04",
      "if" => "github.event_name == 'release'", "permissions" => { "contents" => "write" }
    }
  }.freeze

  def workflow
    @workflow ||= YAML.load_file(File.join(ROOT, ".github/workflows/release.yml"))
  end

  def job(name)
    workflow.fetch("jobs").fetch(name)
  end

  # The step as REQUIRED_STEPS writes it: its commands, or its action and what that is given.
  def lines_of(step)
    return step["run"].lines.map(&:strip) unless step["uses"]

    [[step["uses"].split("@").first, *step.fetch("with", {}).values_at("name", "path").compact].join(" ").split.join(" ")]
  end

  def test_every_job_of_the_release_does_its_steps_in_order
    assert_equal REQUIRED_STEPS.keys.sort, workflow.fetch("jobs").keys.sort
    REQUIRED_STEPS.each do |name, required|
      steps = job(name)["steps"]
      assert_equal required, steps.flat_map { |step| lines_of(step) }.select { |line| required.include?(line) }, name
      # A required step runs on every release, and its failure ends the job.
      steps.each do |step|
        next if (lines_of(step) & required).empty?

        assert_equal [nil, nil], step.values_at("if", "continue-on-error"), name
        several = step["run"].to_s.lines.grep(/\A\s*(bash|ruby) scripts/).any? && step["run"].lines.length > 1
        assert_match(/\Aset -\S*o pipefail|\Astatus=0/, step["run"]) if several
      end
    end
  end

  def test_every_job_of_the_release_has_exactly_its_settings
    jobs = workflow.fetch("jobs")
    assert_equal JOB_SETTINGS, jobs.transform_values { |job| job.reject { |key, _| %w[name steps].include?(key) } }
    assert_equal({ "contents" => "read" }, workflow["permissions"])
    # YAML reads the unquoted key `on` as true.
    assert_equal({ "types" => ["published"] }, workflow.fetch(true)["release"])
  end

  def test_the_jobs_hand_on_one_commit_and_the_digests
    { "macos-objects" => "compile", "macos-link" => "pack" }.each do |name, id|
      writers = job(name)["steps"].select { |step| step["run"].to_s.include?("GITHUB_OUTPUT") }
      assert_equal [id], writers.map { |step| step["id"] }
    end
    handed = { "SOURCE_COMMIT" => "#{LINK}commit }}", "EXPECTED" => "#{LINK}digest }}" }
    { "macos-link" => { "SOURCE_COMMIT" => "#{OBJECTS}commit }}", "CLI_OBJECT" => "#{OBJECTS}amber }}",
                        "LSP_OBJECT" => "#{OBJECTS}lsp }}" },
      "macos-smoke" => handed, "upload-assets" => handed }.each do |name, env|
      step = job(name)["steps"].find { |candidate| candidate["run"].to_s.include?("$SOURCE_COMMIT") }
      assert_equal env, step["env"], name
    end
    requested = "${{ github.event.release.tag_name || github.event.inputs.ref }}"
    { "build" => requested, "macos-objects" => requested, "package-source" => requested,
      "macos-link" => "#{OBJECTS}commit }}", "macos-smoke" => "#{LINK}commit }}",
      "upload-assets" => "${{ github.event.release.tag_name }}" }.each do |name, commit|
      assert_equal commit, job(name)["steps"].first.dig("with", "ref"), name
    end
  end

  def test_the_publisher_attaches_each_archive_with_its_checksum
    action = job("upload-assets")["steps"].find { |step| step["uses"].to_s.start_with?("softprops/action-gh-release@") }
    archives = %w[darwin-arm64 linux-x86_64 linux-arm64].map { |target| "artifacts/amber_cli-#{target}/amber_cli-#{target}.tar.gz" }
    archives << "artifacts/amber_cli-source/amber_cli-source-*.tar.gz"
    assert_equal archives.flat_map { |path| [path, "#{path}.sha256"] }, action.dig("with", "files").lines.map(&:strip)
    assert_equal true, action.dig("with", "fail_on_unmatched_files")
  end
end
