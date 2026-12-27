# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "open3"
require "tmpdir"

class VisionInstallTest < Minitest::Test
  COMPILER = "crimson-knight/agent-crystal/agent-crystal"
  CLI = "amberframework/amber_cli"
  SCRIPT = "install_released_crystal_alpha.sh"

  def setup
    @root = Dir.mktmpdir
    FileUtils.mkdir_p("#{@root}/vision_gate")
    FileUtils.cp(File.expand_path("../#{SCRIPT}", __dir__), @root)
    FileUtils.cp(File.join(__dir__, "install_homebrew_amber_cli.sh"), "#{@root}/vision_gate")
    FileUtils.mkdir_p("#{@root}/Formula")
    File.write("#{@root}/Formula/agent-crystal.rb", "  version \"1.22.3\"\n  sha256 \"fixture\"\n")
    %w[1.22.3/libexec/agent-crystal-bin opt/amber_cli/bin/amber opt/amber_cli/bin/amber-lsp
       opt/minecart/libexec/minecart bin/minecart].each do |name|
      path = File.join(@root, name)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, "#!/bin/sh\necho fixture\n")
      File.chmod(0755, path)
    end
    File.write("#{@root}/homebrew_pinned.sh", <<~'SH')
      homebrew_setup() { :; }
      homebrew_pin_tap() { echo "pin $*" >> trace; }
      homebrew_install_pinned() { echo "install $*" >> trace; return "$RESULT"; }
      homebrew_record_bottles() { echo "verified" >> "$1"; }
      crystal-alpha() { echo 'Crystal 1.22.3 [test]'; }
      git() { echo fixture; }
      brew() {
        case "$1" in
          --repository|--cellar|--prefix) pwd ;;
          list) echo 'agent-crystal 1.22.3' ;;
          trust) : ;;
          *) exit 77 ;;
        esac
      }
    SH
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def install(extra, result = 0)
    Open3.capture2e({"RESULT" => result.to_s, "INSTALL_PCRE2_CONTROL" => extra.empty? ? "0" : "1"},
                    "bash", SCRIPT, "brew", "core", "compiler", "1.22.3", "compiler.txt", *extra, chdir: @root)
  end

  def test_short_installer
    5.times do |count|
      out, err, status = Open3.capture3("bash", SCRIPT, *Array.new(count, "arg"), chdir: @root)
      assert_equal 2, status.exitstatus
      assert_empty out
      assert_equal "usage: #{SCRIPT} BREW_COMMIT CORE_COMMIT TAP_COMMIT COMPILER_VERSION EVIDENCE_FILE [CLI_TAP CLI_REPORT]\n", err
      refute File.exist?("#{@root}/trace")
    end
  end

  def test_standalone_bottles
    File.write("#{@root}/bin/brew", "#!/bin/sh\ntest \"$1\" = shellenv\n")
    File.chmod(0755, "#{@root}/bin/brew")
    [42, 0].each do |code|
      output, status = Open3.capture2e({"RESULT" => code.to_s, "HOMEBREW_PINNED_PREFIX" => @root},
                                      "bash", "vision_gate/install_homebrew_amber_cli.sh", "cli", "cli.txt", chdir: @root)
      assert_equal code, status.exitstatus, output
      assert_equal ["pin #{CLI} https://github.com/amberframework/homebrew-amber_cli cli",
                    "install #{CLI}/amber_cli #{CLI}/minecart"], File.readlines("#{@root}/trace").map(&:chomp)
      File.delete("#{@root}/trace")
      if code.zero?
        assert_includes File.read("#{@root}/cli.txt"), "verified"
      else
        refute File.exist?("#{@root}/cli.txt")
      end
    end
  end

  def test_selected_compiler_tap_reaches_the_bottle_installer
    revision = "b" * 40
    output, status = Open3.capture2e({"RESULT" => "0"}, "bash", SCRIPT,
                                    "brew", "core", revision, "1.22.3", "compiler.txt", chdir: @root)
    assert status.success?, output
    assert_equal ["pin crimson-knight/agent-crystal https://github.com/crimson-knight/homebrew-agent-crystal #{revision}"],
                 File.readlines("#{@root}/trace").grep(/^pin /).map(&:chomp)
  end

  def test_vision
    output, status = install(%w[cli cli.txt])
    assert status.success?, output
    assert_equal ["install #{COMPILER} pcre2 #{CLI}/amber_cli #{CLI}/minecart\n"],
                 File.readlines("#{@root}/trace").grep(/^install/), "Vision pours one verified closure"
    assert_includes File.read("#{@root}/trace"), "pin #{CLI} https://github.com/amberframework/homebrew-amber_cli cli"
    %w[compiler cli].each { |name| assert_includes File.read("#{@root}/#{name}.txt"), "verified" }
  end

  def test_pr_bottles
    output, status = Open3.capture2e({"RESULT" => "0", "INSTALL_PCRE2_CONTROL" => "0"}, "bash", SCRIPT,
                                    "brew", "core", "compiler", "1.22.3", "compiler.txt", "cli", "cli.txt", chdir: @root)
    assert status.success?, output
    assert_equal ["install #{COMPILER} #{CLI}/amber_cli #{CLI}/minecart\n"],
                 File.readlines("#{@root}/trace").grep(/^install/)
    workflow = File.read(File.expand_path("../../.github/workflows/vision-gate.yml", __dir__))
    assert_includes workflow, "INSTALL_PCRE2_CONTROL=${{ github.event_name == 'pull_request' && '0' || '1' }}"
  end

  def test_release
    output, status = install([])
    assert status.success?, output
    assert_equal ["install #{COMPILER}\n"], File.readlines("#{@root}/trace").grep(/^install/)
    refute File.exist?("#{@root}/cli.txt")
  end

  def test_partial_vision
    [["cli"], ["", "cli.txt"], ["cli", ""], %w[cli cli.txt extra]].each do |args|
      output, status = install(args)
      assert_equal 2, status.exitstatus
      assert_equal "Vision requires the CLI tap and report\n", output
      refute File.exist?("#{@root}/trace")
    end
  end

  def test_bottle_failure
    _, status = install(%w[cli cli.txt], 42)
    assert_equal 42, status.exitstatus
    assert_empty Dir["#{@root}/*.txt"]
  end
end
