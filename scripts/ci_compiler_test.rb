# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "open3"
require "yaml"

class CiCompilerTest < Minitest::Test
  JOBS = {
    "ci" => %w[test test-macos platform-specific platform-specific-macos integration],
    "build" => %w[build build-macos],
    "coverage" => %w[coverage],
    "platform-compile" => %w[linux-arm64],
  }.freeze

  def steps(file, job)
    path = File.expand_path("../.github/workflows/#{file}.yml", __dir__)
    YAML.safe_load(File.read(path), aliases: true).fetch("jobs").fetch(job).fetch("steps")
  end

  def test_all_primary_jobs
    JOBS.each do |file, jobs|
      jobs.each do |job|
        commands = steps(file, job).map { |step| step["run"].to_s }
        setup = "ruby scripts/install_ci_compiler.rb"
        assert_equal 1, commands.count(setup), "#{file}/#{job} installs the release compiler once"
        assert_operator commands.index(setup), :<, commands.index("scripts/install_pinned_minecart.sh")
        text = commands.join("\n")
        refute_match(/\bcrystal (build|tool|spec)\b/, text)
        assert_match(/crystal-alpha (build|spec)\b/, text)
        assert_includes commands, "crystal-alpha spec" if %w[test test-macos build build-macos].include?(job)
        if file == "build"
          assert_equal 2, text.lines.grep(/crystal-alpha build .*--release --static/).size
          assert_includes text, "scripts/smoke_generated_web.sh ./amber"
        end
      end
    end
    assert_equal "src/amber_lsp/ .coverage-floor-amber-lsp",
                 steps("coverage", "coverage").last.fetch("env").fetch("COVERAGE_PART")
  end

  def test_compatibility_jobs
    %w[generated-app-linkage generated-app-linkage-macos regex-on-mica].each do |job|
      assert steps("ci", job).any? { |step| step["run"].to_s.include?("crystal build src/amber_cli.cr") }, job
    end
    assert steps("platform-compile", "windows-x86-64").any? { |step| step["run"].to_s.include?("crystal build src/amber_cli.cr") }
  end
end

require_relative "install_ci_compiler"

class CiCompilerTest
  def test_pins
    pins = {"BREW_COMMIT" => "a" * 40, "CORE_COMMIT" => "b" * 40, "TAP_COMMIT" => "c" * 40,
            "COMPILER_VERSION" => "1.22.3-incremental-12"}
    assert_equal pins.values, CiCompiler.arguments(pins)
    assert_equal "1.22.3-incremental-12_1", CiCompiler.arguments(pins.merge("COMPILER_VERSION" => "1.22.3-incremental-12_1")).last
    pins.each_key do |key|
      invalid = key == "COMPILER_VERSION" ? %w[1.22.3 1.22.3-incremental-12_0] : ["a" * 39, "a" * 41, "z" * 40]
      (invalid + [nil, "", 1]).each do |value|
        broken = pins.merge(key => value)
        broken.delete(key) if value.nil?
        error = assert_raises(ArgumentError) { CiCompiler.arguments(broken) }
        assert_equal "invalid release pin: #{key}", error.message
      end
    end
  end

  def test_installer_status
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p("#{root}/.github/workflows")
      FileUtils.mkdir_p("#{root}/scripts")
      FileUtils.cp(".github/workflows/release.yml", "#{root}/.github/workflows/")
      File.write("#{root}/scripts/install_released_crystal_alpha.sh", 'printf "%s\n" "$@" > trace; exit "$RESULT"')
      [42, 0].each do |code|
        env = {"RUNNER_TEMP" => root, "GITHUB_ENV" => "#{root}/env", "RESULT" => code.to_s}
        _, status = Open3.capture2e(env, "ruby", "#{__dir__}/install_ci_compiler.rb", chdir: root)
        assert_equal code, status.exitstatus
        pins = YAML.safe_load(File.read(".github/workflows/release.yml")).fetch("env")
        assert_equal pins.values_at("BREW_COMMIT", "CORE_COMMIT", "TAP_COMMIT", "COMPILER_VERSION") +
                     ["#{root}/compiler-install.txt"], File.readlines("#{root}/trace").map(&:chomp)
        if code.zero?
          assert_equal "CRYSTAL=crystal-alpha\n", File.read("#{root}/env")
        else
          refute File.exist?("#{root}/env")
        end
      end
    end
  end
end
