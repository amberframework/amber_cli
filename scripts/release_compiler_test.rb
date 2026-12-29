# frozen_string_literal: true

require "digest"
require "fileutils"
require "minitest/autorun"
require "open3"
require "tmpdir"
require "yaml"

class ReleaseCompilerTest < Minitest::Test
  VERSION = "1.22.3-incremental-12"
  TAP = "0ee95ef41587aa76b9912eb625b87dd20ade8ced"
  ROOT = File.expand_path("..", __dir__)

  def setup
    @dir = Dir.mktmpdir
    FileUtils.mkdir_p(File.join(@dir, "scripts"))
    %w[build_release.sh build_release_binaries.sh].each do |name|
      FileUtils.cp(File.join(ROOT, "scripts", name), File.join(@dir, "scripts"))
    end
    File.write(File.join(@dir, "shard.yml"), "version: fixture\n")
    File.write(File.join(@dir, "shard.lock"), "fixture\n")
    # Only the fixture files and output directory live in this private worktree.
    File.write(File.join(@dir, ".gitignore"), "*\n")
    _out, status = Open3.capture2e("git", "init", "-q", chdir: @dir)
    assert status.success?
    %w[crystal-alpha minecart].each do |name|
      path = File.join(@dir, name)
      File.write(path, "#!/bin/sh\nexit 99\n")
      File.chmod(0755, path)
    end
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def run_release(script, input)
    env = {"COMPILER_VERSION" => input, "PATH" => "#{@dir}:#{ENV.fetch('PATH')}"}
    Open3.capture3(env, "bash", "scripts/#{script}", "fixture", chdir: @dir)
  end

  def each_version
    [[nil, VERSION], ["", VERSION], ["1.22.3-incremental-10", "1.22.3-incremental-10"]].each do |input, expected|
      yield input, expected
    end
  end

  def test_outer_script_exports_its_own_selection
    # Observe the value before the inner script can supply its own default.
    File.write(File.join(@dir, "scripts/build_release_binaries.sh"), <<~'SH')
      echo "selected=$COMPILER_VERSION" >&2
      exit 17
    SH
    each_version do |input, expected|
      _, err, status = run_release("build_release.sh", input)
      assert_equal 17, status.exitstatus
      assert_equal "selected=#{expected}\n", err
    end
  end

  # One recorded call. The brackets show where each argument begins and ends.
  def call(*words)
    words.map { |word| "[#{word}]" }.join
  end

  # Each step is a recorder here, so the test sees what the local build hands on.
  def test_the_local_build_hands_the_checked_files_to_each_step
    FileUtils.mkdir_p(File.join(@dir, "scripts/vision_gate"))
    File.write(File.join(@dir, "scripts/vision_gate/linkage.rb"), "warn(['linkage', *ARGV].map { |word| \"[\#{word}]\" }.join)\n")
    File.write(File.join(@dir, "scripts/build_release_binaries.sh"), <<~'SH')
      printf '[%s]' build "$@" >&2
      echo >&2
      for tool in amber amber-lsp; do
        printf %s "$tool" >"$1/$tool.o"
        printf '#!/bin/sh\n' >"$1/$tool"
        chmod 755 "$1/$tool"
      done
    SH
    File.write(File.join(@dir, "scripts/release_macos.sh"), "printf '[%s]' release_macos \"$@\" >&2\necho >&2\n")
    File.write(File.join(@dir, "scripts/package_binaries.sh"), "printf '[%s]' package \"$@\" >&2\necho >&2\nexit 17\n")
    File.write(File.join(@dir, "readelf"), "#!/bin/sh\nexit 0\n")
    output = File.join(File.realpath(@dir), ".luna/release-assets/amber_cli-fixture-final")
    build = "#{output}/build"
    pins = %w[amber amber-lsp].map { |tool| Digest::SHA256.hexdigest(tool) }
    mac = [call("build", build, "macos-objects"), call("release_macos", "link", build, *pins)]
    [["Darwin", "arm64", "darwin-arm64", mac],
     ["Linux", "x86_64", "linux-x86_64", [call("build", build)]],
     ["Linux", "aarch64", "linux-arm64", [call("build", build)]]].each do |system_name, machine, target, steps|
      File.write(File.join(@dir, "uname"), "#!/bin/sh\n[ \"$1\" = -m ] && echo #{machine} || echo #{system_name}\n")
      %w[uname readelf].each { |name| File.chmod(0755, File.join(@dir, name)) }
      _, err, status = run_release("build_release.sh", nil)
      expected = steps + [call("linkage", "--kind", "tool", "#{build}/amber"),
                          call("linkage", "--kind", "tool", "#{build}/amber-lsp"), call("package", target, build, output)]
      assert_equal [17, expected], [status.exitstatus, err.lines(chomp: true)]
    end
  end

  def test_the_local_build_refuses_another_version_than_shard_yml
    File.write(File.join(@dir, "shard.yml"), "version: fixture.2\n")
    File.write(File.join(@dir, "scripts/build_release_binaries.sh"), "echo built >&2\nexit 17\n")
    out, err, status = run_release("build_release.sh", nil)
    assert_equal [1, "", ""], [status.exitstatus, out, err]
    refute File.exist?(File.join(@dir, ".luna"))
  end

  def test_both_entry_points_refuse_a_wrong_keg
    wrapper = File.realpath(File.join(@dir, "crystal-alpha"))
    each_version do |input, expected|
      %w[build_release.sh build_release_binaries.sh].each do |script|
        _, err, status = run_release(script, input)
        assert_equal 1, status.exitstatus
        assert_equal "crystal-alpha resolves to #{wrapper}, not the agent-crystal #{expected} keg\n", err
      end
    end
  end

  def test_workflow_defaults_and_explicit_overrides
    release = YAML.load_file(File.join(ROOT, ".github/workflows/release.yml"))
    vision = YAML.load_file(File.join(ROOT, ".github/workflows/vision-gate.yml"))
    inputs = (vision["on"] || vision[true]).fetch("workflow_dispatch").fetch("inputs")
    {"COMPILER_VERSION" => VERSION, "TAP_COMMIT" => TAP}.each do |key, expected|
      assert_equal expected, release.fetch("env").fetch(key)
      assert_equal expected, inputs.fetch(key.downcase).fetch("default")
      # Accept the simple GitHub Actions string fallback used by these two inputs.
      expression = vision.fetch("env").fetch(key)
      match = /\A\$\{\{ inputs\.(\w+) \|\| '([^']+)' \}\}\z/.match(expression)
      refute_nil match, expression
      assert_equal key.downcase, match[1]
      override = key == "TAP_COMMIT" ? "a" * 40 : "1.22.3-incremental-10"
      [nil, "", override].each do |provided|
        selected = provided.to_s.empty? ? match[2] : provided
        assert_equal provided == override ? override : expected, selected
      end
    end
    assert_equal "edb60b93973f85491b714fe6fe8ea21cf71f3749", vision.fetch("env").fetch("AMBER_CLI_TAP_COMMIT")
  end

  def test_the_vision_gate_reads_the_released_archives
    vision = YAML.load_file(File.join(ROOT, ".github/workflows/vision-gate.yml"))
    inputs = (vision["on"] || vision[true]).fetch("workflow_dispatch").fetch("inputs")
    env = vision.fetch("env")
    assert_equal "v2.0.33", inputs.fetch("cli_tag").fetch("default")
    assert_equal "${{ github.event.release.tag_name || inputs.cli_tag || 'v2.0.33' }}", env.fetch("CLI_TAG")
    {
      "sha256_darwin_arm64" => "32df793141842d5d179eb2e337a55add009f2bdfbbb3d0219a38b7383763e850",
      "sha256_linux_arm64" => "c866cf7fe16c1974c03281b0b5f1b4484d994f742da56fcf2e34ad2e35bfe384",
      "sha256_linux_x86_64" => "4bdaa7af446919467f7492ec2f4577feea3828996bee86f883cc7225eaa8fc84",
    }.each do |name, sha256|
      assert_equal sha256, inputs.fetch(name).fetch("default")
      assert_equal "${{ inputs.#{name} || '#{sha256}' }}", env.fetch(name.upcase)
    end
  end
end
