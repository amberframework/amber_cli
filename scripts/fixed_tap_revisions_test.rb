# frozen_string_literal: true

require "minitest/autorun"
require "open3"
require "rbconfig"
require "tmpdir"

# Runs the script on guides written for each case.
class FixedTapRevisionsTest < Minitest::Test
  SCRIPT = File.join(__dir__, "fixed_tap_revisions.rb")
  ROOT = File.expand_path("..", __dir__)
  ADVICE = "these guide lines hold a tap at a fixed revision; install the released packages instead:\n"
  FULL = "4ce433bb47c855afa7a660e4e5f48b9ff5b4bc4e"
  CLI = 'git -C "$(brew --repo amberframework/amber_cli)" checkout main'
  COMPILER = 'git -C "$(brew --repo crimson-knight/agent-crystal)" checkout main'

  def setup
    @dir = Dir.mktmpdir
  end

  def teardown
    FileUtils.rm_rf(@dir)
  end

  def test_guides_without_a_fixed_tap_revision_pass
    [
      "",
      code("brew tap amberframework/amber_cli", "brew install amberframework/amber_cli/amber_cli"),
      code(COMPILER, CLI),
      code("git switch -c feature", "git checkout main", "git checkout -b my-branch", "git reset --hard"),
      "A lamp anyone can switch, and a button to reset the game.",
      "Pin the framework to `commit: 6ca707ab9a78413087b37b6c9863f72c37ccea9c`.",
      "Update the tap.\n\nMica is at commit `6ca707ab`.",
      "The tap checks a SHA-256 such as #{"ab12" * 16}.",
      "The tap is defaced, and the tap has 123456 stars."
    ].each { |text| assert_equal ["", "", 0], check(text), text }
  end

  def test_a_fixed_revision_in_a_command_is_refused_with_its_line
    [
      CLI.sub("main", "--detach #{FULL}"), CLI.sub("main", "4ce433bb"), CLI.sub("main", "4ce433b"), CLI.sub("main", "v2.0.27"),
      CLI.sub("main", "main~1"), CLI.sub("checkout main", "fetch origin"), "  #{CLI}", "#{CLI} && true", "/usr/bin/#{CLI}",
      CLI.sub("amberframework", "someone"), 'tap_path="$(brew --repo amberframework/amber_cli)"',
      'cd "$(brew --repository amberframework/amber_cli)"', "cd /opt/homebrew/Library/Taps/amberframework",
      "git checkout 4ce433bb", "git checkout --detach origin/main", "git switch v2.0.27", "git reset --hard HEAD^", "cd tap && git checkout #{FULL}"
    ].each { |line| assert_refused(code(COMPILER, line, CLI), "3:#{line}") }
  end

  def test_a_command_split_over_lines_is_read_as_one
    assert_refused(code("git \\", "  checkout \\", "  4ce433bb"), "2:git checkout 4ce433bb")
    assert_refused(code("git -C \"$(brew \\", "  --repo amberframework/amber_cli)\" fetch"), "2:git -C \"$(brew --repo amberframework/amber_cli)\" fetch")
  end

  def test_a_tap_and_a_commit_in_a_paragraph_or_link_are_refused
    [
      "Before installing, check out commit `4ce433bb` of the `amberframework/amber_cli` tap.",
      "From the amberframework/amber_cli tap directory, run `git checkout 4ce433bb`.",
      "Use https://github.com/amberframework/homebrew-amber_cli/tree/#{FULL} instead.",
      "The compiler comes from crimson-knight/agent-crystal at BDD8C299."
    ].each { |text| assert_refused("# Install\n\n#{text}\n", "3:#{text}") }
    assert_refused("Check out commit\n`4ce433bb` of the\ntap.", "1:Check out commit `4ce433bb` of the tap.")
  end

  def test_every_guide_is_read_and_every_problem_named
    first = write("first.md", code(CLI))
    second = write("second.md", "#{code("git checkout 4ce433bb")}\n\nThe tap at bdd8c299.\n")
    expected = "#{ADVICE}#{second}:2:git checkout 4ce433bb\n#{second}:5:The tap at bdd8c299.\n"
    assert_equal ["", expected, 1], run_script(first, second)
  end

  def test_without_a_guide_it_shows_the_usage
    assert_equal ["", "usage: fixed_tap_revisions.rb GUIDE...\n", 1], run_script
  end

  def test_this_repositorys_guides_pass
    guides = [File.join(ROOT, "README.md"), File.join(ROOT, "docs/ONBOARDING.md"), *Dir[File.join(ROOT, "docs/guides/*.md")]]
    assert_equal ["", "", 0], run_script(*guides)
  end

  private

  def code(*lines)
    ["```bash", *lines, "```"].join("\n")
  end

  def write(name, text)
    File.join(@dir, name).tap { |path| File.write(path, text) }
  end

  def check(text)
    run_script(write("guide.md", text))
  end

  def assert_refused(text, problem)
    assert_equal ["", "#{ADVICE}#{File.join(@dir, "guide.md")}:#{problem}\n", 1], check(text), text
  end

  def run_script(*arguments)
    output, error, status = Open3.capture3(RbConfig.ruby, SCRIPT, *arguments)
    [output, error, status.exitstatus]
  end
end
