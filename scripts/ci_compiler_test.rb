# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "fileutils"
require "open3"
require "yaml"

class CiCompilerTest < Minitest::Test
  RELEASE = File.expand_path("../.github/workflows/release.yml", __dir__)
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
        definitions = steps(file, job)
        refute definitions.any? { |step| step["uses"].to_s.include?("install-crystal@") }, "one compiler installer"
        commands = definitions.map { |step| step["run"].to_s }
        setup = "ruby scripts/install_ci_compiler.rb"
        assert_equal 1, commands.count(setup), "#{file}/#{job} installs the release compiler once"
        refute_includes commands, "scripts/install_pinned_minecart.sh"
        assert_operator commands.index(setup), :<, commands.index { |cmd| cmd.include?("minecart install") }
        text = commands.join("\n")
        refute_match(/brew install .*\bcrystal\b|install_pinned_crystal/, text, "one compiler installer")
        refute_match(/\bcrystal (build|tool|spec)\b/, text)
        assert_match(/crystal-alpha (build|spec)\b/, text)
        assert_includes commands, "crystal-alpha spec" if %w[test test-macos build build-macos].include?(job)
        if file == "build"
          {"linux-x86_64" => " --static", "darwin-arm64" => ""}.each do |target, flags|
            step = definitions.find { |item| item["if"] == "matrix.target == '#{target}'" && item["name"].start_with?("Build binaries") }
            refute_nil step, "release pair for #{target}"
            assert_equal ["crystal-alpha build src/amber_cli.cr -Dwithout_openssl -o amber --release#{flags}",
                          "crystal-alpha build src/amber_lsp.cr -o amber-lsp --release#{flags}"], step.fetch("run").lines.map(&:strip)
          end
          assert_includes text, "scripts/smoke_generated_web.sh ./amber"
        end
      end
    end
    assert_includes steps("ci", "test").map { |s| s["run"] }.join("\n"),
                    "crystal-alpha build src/amber_cli.cr -Dwithout_openssl --release --no-debug -o amber_cli"
    assert_includes steps("ci", "test").map { |s| s["run"] }.join("\n"),
                    "crystal-alpha build src/amber_lsp.cr --release --no-debug -o amber_lsp"
    assert_includes steps("ci", "integration").last.fetch("run"), "crystal-alpha spec spec/integration/"
  end

  def test_coverage_jobs
    path = File.expand_path("../.github/workflows/coverage.yml", __dir__)
    jobs = YAML.safe_load(File.read(path), aliases: true).fetch("jobs")
    assert_equal %w[cli lsp], jobs.dig("coverage", "strategy", "matrix", "part")
    actions = steps("coverage", "coverage")
    guards = actions.find { |s| s["run"] == "scripts/coverage_test.sh" }
    assert_equal "matrix.part == 'lsp'", guards.fetch("if")
    share = actions.find { |s| s["run"] == 'scripts/coverage.sh --share ${{ matrix.part }}' }
    assert_equal "src/amber_lsp/ .coverage-floor-amber-lsp", share.fetch("env").fetch("COVERAGE_PART")
    assert_equal 'coverage-${{ github.run_attempt }}-${{ matrix.part }}', actions.last.dig("with", "name")
    assert_equal "coverage", jobs.dig("floors", "needs")
    assert_equal '${{ !cancelled() }}', jobs.dig("floors", "if")
    assert actions.any? { |s| s["run"] == "python3 scripts/compare_coverage_test.py" && !s.key?("if") }
    assert actions.any? { |s| s["run"].to_s.include?("ruby scripts/ci_compiler_test.rb") &&
      s["run"].include?("ruby scripts/ci_concurrency_test.rb") && s["if"] == "matrix.part == 'lsp'" }
    merge = steps("coverage", "floors")
    assert_equal "needs.coverage.result != 'success'", merge.first["if"]
    assert_equal "exit 1", merge.first["run"]
    %w[cli lsp].each do |part|
      assert merge.any? { |step| step.dig("with", "name") == 'coverage-${{ github.run_attempt }}-' + part &&
        step.dig("with", "path") == "reports/#{part}" }
    end
    assert_equal "python3 scripts/compare_coverage.py merge > merged.json", merge[-3]["run"]
    assert_equal "ruby scripts/install_ci_compiler.rb", merge[-2]["run"]
    assert_includes merge.last["run"], "merged.json .coverage-floor --outside src/amber_lsp/ || cli=$?"
    assert_includes merge.last["run"], "merged.json .coverage-floor-amber-lsp --within src/amber_lsp/ || lsp=$?"
    assert_includes merge.last["run"], 'exit "$((cli > lsp ? cli : lsp))"'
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
      invalid = key == "COMPILER_VERSION" ? %w[1.22.3 1.22.3-incremental-12_0] : ["a" * 39, "a" * 41, "z" * 40, "A" * 40]
      (invalid + [nil, "", 1]).each do |value|
        broken = pins.merge(key => value)
        broken.delete(key) if value.nil?
        error = assert_raises(ArgumentError) { CiCompiler.arguments(broken) }
        assert_equal "invalid release pin: #{key}", error.message
      end
    end
  end

  def test_refusal_before_installation
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p("#{root}/.github/workflows")
      FileUtils.mkdir_p("#{root}/scripts")
      File.write("#{root}/scripts/install_archives.sh", "touch trace")
      env = {"RUNNER_TEMP" => root, "GITHUB_ENV" => "#{root}/env"}
      release = YAML.safe_load(File.read(RELEASE))
      inputs = ["", "env:", "env: []", "[]", "env: {}", "env: false"].map { |text| [text, "BREW_COMMIT"] }
      CiCompiler::PINS.each_key do |key|
        broken = release.fetch("env").merge(key => "A" * 40)
        inputs << [YAML.dump({"env" => broken}), key]
      end
      [nil, "env: ["].each do |text|
        File.write("#{root}/.github/workflows/release.yml", text) if text
        _, err, status = Open3.capture3(env, "ruby", "#{__dir__}/install_ci_compiler.rb", chdir: root)
        assert_equal 1, status.exitstatus
        assert_equal "cannot read release compiler pins\n", err
        refute File.exist?("#{root}/trace")
        refute File.exist?("#{root}/env")
      end
      inputs.each do |text, key|
        File.write("#{root}/.github/workflows/release.yml", text)
        _, err, status = Open3.capture3(env, "ruby", "#{__dir__}/install_ci_compiler.rb", chdir: root)
        assert_equal 1, status.exitstatus
        assert_equal "invalid release pin: #{key}\n", err
        refute File.exist?("#{root}/trace")
        refute File.exist?("#{root}/env")
      end
    end
  end

  def test_docs_and_release_install_the_pair
    [["docs", "generate-docs"], ["release", "build"]].each do |file, job|
      commands = steps(file, job).map { |step| step["run"] }
      assert_equal 1, commands.grep(/ruby scripts\/install_ci_compiler.rb/).size
      if file == "release"
        assert_includes commands.join, 'tee "$RUNNER_TEMP/compiler-install.txt"'
      end
      refute_includes commands, "scripts/install_pinned_minecart.sh"
    end
  end

  def test_installer_status
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p("#{root}/.github/workflows")
      FileUtils.mkdir_p("#{root}/scripts")
      FileUtils.cp(RELEASE, "#{root}/.github/workflows/")
      File.write("#{root}/scripts/install_archives.sh", 'echo run > trace
        if [ "$RESULT" = 0 ]; then echo CRYSTAL=crystal-alpha >> "$GITHUB_ENV"; fi
        exit "$RESULT"')
      pins = YAML.safe_load(File.read(RELEASE))
      wrong = pins.merge("env" => pins["env"].merge("COMPILER_VERSION" => "1.22.3-incremental-13"))
      File.write("#{root}/.github/workflows/release.yml", YAML.dump(wrong))
      _, error, status = Open3.capture3("ruby", "#{__dir__}/install_ci_compiler.rb", chdir: root)
      assert_equal 1, status.exitstatus
      assert_equal "unsupported archive version: 1.22.3-incremental-13\n", error
      refute File.exist?("#{root}/trace")
      FileUtils.cp(RELEASE, "#{root}/.github/workflows/")
      [42, 0].each do |code|
        env = {"RUNNER_TEMP" => root, "GITHUB_ENV" => "#{root}/env", "RESULT" => code.to_s}
        _, status = Open3.capture2e(env, "ruby", "#{__dir__}/install_ci_compiler.rb", chdir: root)
        assert_equal code, status.exitstatus
        assert_equal "run", File.read("#{root}/trace").strip
        File.delete("#{root}/trace")
        if code.zero?
          assert_equal "CRYSTAL=crystal-alpha\n", File.read("#{root}/env")
        else
          refute File.exist?("#{root}/env")
        end
      end
    end
  end
end
