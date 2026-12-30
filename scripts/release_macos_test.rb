# frozen_string_literal: true

require "digest"
require "fileutils"
require "json"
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

  # An executable of @dir that adds its name and arguments to @dir/calls and then does BODY.
  # A call starts with its number of words, and each word ends with a zero byte: "-arch arm64" as one
  # argument differs from two.
  def recorder(name, body)
    path = File.join(@dir, name)
    File.write(path, "#!/bin/sh\nset -e\nprintf '%s\\0' $(($# + 1)) '#{name}' \"$@\" >>'#{@dir}/calls'\n#{body}")
    File.chmod(0755, path)
  end

  # One array for each call, in order: the tool and its arguments.
  def calls
    words = File.read(File.join(@dir, "calls")).split("\0", -1)[0...-1]
    list = []
    list << words.shift(words.shift.to_i) until words.empty?
    list
  end

  # Started from the root folder, so that a step finds its files only through its arguments.
  def run_step(*args)
    out, err, result = Open3.capture3(@env, "bash", SCRIPT, *args, chdir: "/")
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
    assert_equal [0, "#{expected.values.join("\n")}\n", ""], run_step(*args)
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

  # The real collector is a download, so `shasum` answers with its two pins for the two
  # stand-ins alone. Any other bytes keep their own digest and are refused.
  def test_the_link_step_checks_the_collector_and_links_both_programs_for_the_minimum
    collector = "4946f5bffaceac9224502320f941350ab5301293e876d947d57926468b880941"
    library_pin = "0fec25d338466caa9c7c7de4cdc7475e40ae611f9ddcde9f4cf9d0ca8b7edeb8"
    recorder("curl", "cp '#{@dir}/bottle.tar.gz' collector.tar.gz\n")
    recorder("xcrun", "")
    pins = write_pair(".o", mach_o(kind: 1), mach_o(kind: 1))
    objects = "amber.o: macOS 15.0\namber-lsp.o: macOS 15.0\n"
    download = %w[curl -fsSL --retry 3 --connect-timeout 30 --max-time 300 -H] + ["Authorization: Bearer QQ=="] +
               ["https://ghcr.io/v2/homebrew/core/bdw-gc/blobs/sha256:#{collector}", "-o", "collector.tar.gz"]
    links = %w[amber amber-lsp].map do |tool|
      %W[xcrun clang -arch arm64 -mmacosx-version-min=15.0 -Wl,-fatal_warnings -rdynamic -o #{tool} #{tool}.o libgc.a]
    end
    { 0 => [[0, "#{objects}libgc.a(gc.o): macOS 15.0\n", ""], [download, *links]],
      1 => [[1, objects, "libgc.a: libgc.a(gc.o): macOS 15.0.1 exceeds 15.0\n"], [download]],
      nil => [[1, objects, "checksum mismatch libgc.a\n"], [download]] }.each do |patch, (expected, expected_calls)|
      member = mach_o(patch: patch.to_i, kind: 1)
      library = "!<arch>\n#{'gc.o'.ljust(48)}#{member.bytesize.to_s.ljust(10)}`\n".b + member
      folder = File.join(@dir, "bdw-gc/8.2.12/lib")
      FileUtils.mkdir_p(folder)
      File.binwrite(File.join(folder, "libgc.a"), library)
      # The bottle holds other files too; the step takes the library alone.
      File.write(File.join(folder, "libcord.a"), "another library")
      bottle = File.join(@dir, "bottle.tar.gz")
      assert system("tar", "-czf", bottle, "-C", @dir, "bdw-gc/8.2.12/lib/libcord.a", "bdw-gc/8.2.12/lib/libgc.a")
      answers = { Digest::SHA256.file(bottle).hexdigest => collector }
      answers[Digest::SHA256.hexdigest(library)] = library_pin if patch
      File.write(File.join(@dir, "shasum"), "#!/usr/bin/env ruby\nrequire 'digest'\n" \
        "abort 'expected -a 256' unless ARGV == %w[-a 256]\n" \
        "sum = Digest::SHA256.hexdigest($stdin.binmode.read)\nputs \"\#{#{answers.inspect}.fetch(sum, sum)}  -\"\n")
      File.chmod(0755, File.join(@dir, "shasum"))
      FileUtils.rm_f(File.join(@dir, "calls"))
      assert_equal expected, run_step("link", @dir, *pins)
      # Apple's own Ruby asks xcrun for the SDK whenever it starts.
      assert_equal expected_calls, calls - [%w[xcrun --sdk macosx --show-sdk-path]]
    end
  end

  def test_start_refuses_a_command_that_is_linked_a_folder_or_not_executable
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
      File.unlink(path)
      Dir.mkdir(path)
      assert_refusal("missing command #{name}", "start", @dir, VERSION, COMMIT)
      Dir.rmdir(path)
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
      # The local build packs into its own folder, which exists by then.
      Dir.mkdir(output) if target == "darwin-arm64"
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

  # `tar` hands on every member, but the unpacked API card gains a line.
  def test_the_packager_refuses_an_archive_with_another_api_card
    write_pair("", mach_o, mach_o)
    tar = ENV.fetch('PATH').split(':').map { |folder| File.join(folder, "tar") }.find { |path| File.executable?(path) }
    File.write(File.join(@dir, "tar"), "#!/bin/sh\n#{tar} \"$@\" || exit 9\n" \
      "[ \"$1\" != -xzf ] || echo changed >>\"$4/share/amber_cli/api/crystal.yml\"\n")
    File.chmod(0755, File.join(@dir, "tar"))
    output = File.join(@dir, "output")
    status, out, = package("darwin-arm64", @dir, output)
    assert_equal [1, "amber: macOS 15.0\namber-lsp: macOS 15.0\namber: OK\namber-lsp: OK\n"], [status, out.lines.first(4).join]
    refute File.exist?(File.join(output, "amber_cli-darwin-arm64.tar.gz.sha256"))
  end

  # A folder with the released compiler's layout, holding two stand-ins that print a word.
  def compiler_path
    keg = File.join(@dir, "agent-crystal/1.22.3-incremental-12")
    FileUtils.mkdir_p([File.join(keg, "bin"), File.join(keg, "libexec")])
    { "bin/crystal-alpha" => "crystal-alpha", "libexec/agent-crystal-bin" => "compiler" }.each do |path, words|
      program("tool", words)
      File.rename(File.join(@dir, "tool"), File.join(keg, path))
    end
    program("minecart", "installed")
    "#{keg}/bin"
  end

  def test_the_object_build_compiles_both_programs_for_the_minimum_and_checks_each
    keg = compiler_path
    path = "#{keg}:#{@env.fetch('PATH')}"
    File.write(File.join(@dir, "uname"), "#!/bin/sh\n[ \"$1\" = -m ] && echo arm64 || echo Darwin\n")
    File.chmod(0755, File.join(@dir, "uname"))
    output = File.join(@dir, "objects")
    recorder("minecart", "")
    # `time -l` runs the compiler, whose stand-in answers --version and writes the object of a build.
    recorder("time", "[ \"$1\" = -l ]\nshift\nexec \"$@\"\n")
    recorder("crystal-alpha", "[ \"$1\" = build ] || exit 0\ncp '#{@dir}/'\"$(basename \"$4\")\".ready \"$4.o\"\n")
    File.rename(File.join(@dir, "crystal-alpha"), File.join(keg, "crystal-alpha"))
    first = [%w[minecart install --frozen --production --skip-ai-docs --skip-postinstall --skip-executables],
             %w[crystal-alpha --version]]
    builds = { "amber" => "amber_cli", "amber-lsp" => "amber_lsp" }.map do |tool, source|
      build = %W[crystal-alpha build src/#{source}.cr -o #{output}/#{tool} --release --error-on-warnings
                 --release-units 8 --cross-compile --target=aarch64-apple-macosx15.0]
      [%w[time -l] + build, build]
    end
    { [0, 0] => [0, ["amber.o: macOS 15.0", "amber-lsp.o: macOS 15.0"], "", builds],
      [1, 0] => [1, [], "#{output}/amber.o: amber.o: macOS 15.0.1 exceeds 15.0\n", builds.first(1)],
      [0, 1] => [1, ["amber.o: macOS 15.0"], "#{output}/amber-lsp.o: amber-lsp.o: macOS 15.0.1 exceeds 15.0\n", builds]
    }.each do |patches, (status, checked, reason, expected_calls)|
      write_pair(".ready", *patches.map { |patch| mach_o(patch: patch, kind: 1) })
      FileUtils.rm_f(File.join(@dir, "calls"))
      out, err, result = Open3.capture3({ "PATH" => path }, "bash", File.join(ROOT, "scripts/build_release_binaries.sh"),
                                        output, "macos-objects", chdir: ROOT)
      assert_equal [status, checked, reason], [result.exitstatus, out.lines(chomp: true).grep(/\.o: /), err]
      assert_equal first + expected_calls.flatten(1), calls
    end
  end

  def test_the_object_build_runs_only_on_apple_silicon
    script = File.join(ROOT, "scripts/build_release_binaries.sh")
    env = {"PATH" => "#{compiler_path}:#{@env.fetch('PATH')}"}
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
      "ruby scripts/check_kept_uploads_test.rb",
      "ruby scripts/check_kept_uploads.rb ./amber",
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
      "scripts/smoke_generated_web.sh ./amber",
      "ruby scripts/check_kept_uploads.rb ./amber"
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
      "services" => { "postgres" => {
        "image" => "postgres:17.12@sha256:87c8b42f423b45d5247e6aa8fdb2e7762fec164c68a50fe3eb07e7bfcaf4dbcf",
        "env" => { "POSTGRES_USER" => "gemma", "POSTGRES_PASSWORD" => "gemma-spec" }, # secret-scan-gate:allow (local test credential, thrown away with the CI container)
        "ports" => ["5432:5432"],
        "options" => '--health-cmd "pg_isready -h 127.0.0.1 -U gemma" --health-interval 2s --health-timeout 2s --health-retries 45'
      } },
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

  # SHA-256 of each job, and of everything outside the jobs, as YAML reads it: every name,
  # setting and shell line, in order. The tests above say what the parts mean; this one
  # notices a part they do not name. After a change to release.yml was read and is wanted,
  # its new digest from the failure goes here.
  WORKFLOW_DIGESTS = {
    "outside the jobs" => "2432e5d284c118474d8923f7fa9bb897287aef7acedbc5cce80cba59e72f39fc",
    "build" => "046f716cf2ed33fa98f701d68a6e75507db461988841eb9c1c9e310ee17348f6",
    "macos-objects" => "97ac3dcc31bf8f7571a6ee723742e48366577aa09a72ae5821b674e81fab2e43",
    "macos-link" => "5df4619c2393ad1339fe0addb07b04c57c7bfe4f596a6e3e936aa41e94bca1a0",
    "macos-smoke" => "7ed3f6ab44692053e097cad8490a18e8a14ac003aae7b20d7613de1e16d8a016",
    "package-source" => "32c26fae2a32c4abc2191a35c671224061dd7cec601e8a368096f1991256744d",
    "upload-assets" => "fdea4cce84e329c529b7a030a7912f5b7e8764303e80763cb91145c4e7a578d7"
  }.freeze

  def test_no_part_of_the_release_workflow_changes_unnoticed
    outside = workflow.reject { |key, _| key == "jobs" }
    parts = { "outside the jobs" => outside.to_a }.merge(workflow.fetch("jobs"))
    actual = parts.transform_values { |part| Digest::SHA256.hexdigest(JSON.generate(part)) }
    assert_equal WORKFLOW_DIGESTS, actual
    assert_equal WORKFLOW_DIGESTS.keys, actual.keys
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
