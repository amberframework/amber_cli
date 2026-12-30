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
        refute definitions.fetch(commands.index(setup)).key?("if"), "#{file}/#{job} setup runs unconditionally"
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
    refute merge[-2].key?("if")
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
      env = {"GITHUB_JOB" => nil, "RUNNER_TEMP" => root, "GITHUB_PATH" => "#{root}/paths", "GITHUB_ENV" => "#{root}/env"}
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
      definitions = steps(file, job)
      commands = definitions.map { |step| step["run"] }
      assert_equal 1, commands.grep(/ruby scripts\/install_ci_compiler.rb/).size
      setup = commands.index { |cmd| cmd.to_s.include?("ruby scripts/install_ci_compiler.rb") }
      refute definitions.fetch(setup).key?("if")
      first_use = commands.index { |cmd| cmd.to_s.match?(/minecart install|bash scripts\/build_release_binaries/) }
      assert_operator setup, :<, first_use
      if file == "docs"
        assert_equal "ruby scripts/install_ci_compiler.rb", commands.fetch(setup)
        docs_command = /crystal-alpha[ \t]+docs(?=\s|\z|[;&|])/
        docs = commands.index { |cmd| cmd.to_s.match?(/\A\s*#{docs_command}/) }
        refute_nil docs, "generate-docs runs crystal-alpha docs"
        assert_operator setup, :<, docs
        refute definitions.fetch(docs).key?("if")
        assert_equal 1, commands.join("\n").scan(docs_command).size, "one docs command"
        # Cover package installs and the pinned, released and archive installers.
        installer = /(?:install|setup).*crystal|install_archives\.sh|install_ci_compiler\.rb/i
        definitions.each_with_index do |step, index|
          refute_match installer, step["uses"].to_s, "one compiler installer"
          refute_match installer, step["run"].to_s, "one compiler installer" unless index == setup
        end
      else
        assert_includes commands.fetch(setup), 'echo "CRYSTAL_LIBRARY_PATH=$(tail -1 "$GITHUB_PATH")/../libexec/gc/lib" >> "$GITHUB_ENV"'
        assert_equal "bash", definitions.fetch(setup).fetch("shell")
        assert_includes commands.fetch(setup), "set -o pipefail"
        assert_includes commands.fetch(setup), 'tee "$RUNNER_TEMP/compiler-install.txt"'
      end
      refute_includes commands, "scripts/install_pinned_minecart.sh"
    end
  end

  def test_only_full_mac_suites_need_the_documentation_tool
    (JOBS.values.flatten + ["floors", "generate-docs", nil, "", "test-macos-extra"]).each do |job|
      assert_equal %w[test-macos build-macos].include?(job), CiCompiler.needs_llvm_config?(job), job.inspect
    end
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p("#{root}/.github/workflows")
      FileUtils.mkdir_p("#{root}/scripts")
      FileUtils.cp(RELEASE, "#{root}/.github/workflows/")
      File.write("#{root}/scripts/install_archives.sh", 'echo archives >> trace')
      File.write("#{root}/scripts/homebrew_pinned.sh", <<~'SH')
        HOMEBREW_PINNED_PREFIX="$PWD"
        homebrew_setup() {
          echo "$1 $2" >> trace
          if [[ -n "${GITHUB_PATH:-}" ]]; then echo brew >> "$GITHUB_PATH"; fi
          if [[ -n "${GITHUB_ENV:-}" ]]; then echo brew >> "$GITHUB_ENV"; fi
        }
        homebrew_install_pinned() { echo "$1" >> trace; }
      SH
      pins = YAML.safe_load(File.read(RELEASE)).fetch("env")
      config = "#{root}/opt/llvm@21/bin/llvm-config"
      FileUtils.mkdir_p(File.dirname(config))
      ["test-macos", "build-macos"].each do |job|
        [nil, "21.1.7", "21.1.9", "21.1.80", "exit", "21.1.8"].each do |version|
          FileUtils.rm_f(config)
          if version
            body = version == "exit" ? "exit 42" : "echo #{version}"
            File.write(config, "#!/bin/sh\n#{body}\n")
            File.chmod(0755, config)
          end
          env = {"GITHUB_JOB" => job, "GITHUB_ENV" => "#{root}/env", "RUNNER_TEMP" => root, "GITHUB_PATH" => "#{root}/paths"}
          _, err, status = Open3.capture3(env, "ruby", "#{__dir__}/install_ci_compiler.rb", chdir: root)
          refute File.exist?("#{root}/paths")
          trace = ["#{pins['BREW_COMMIT']} #{pins['CORE_COMMIT']}", "llvm@21"]
          if version == "21.1.8"
            assert_equal 0, status.exitstatus, err
            assert_equal "LLVM_CONFIG=#{config}\n", File.read("#{root}/env")
            File.delete("#{root}/env")
            trace << "archives"
          else
            assert_equal 1, status.exitstatus
            assert_equal "expected llvm-config 21.1.8\n", err
            refute File.exist?("#{root}/env")
          end
          assert_equal trace, File.readlines("#{root}/trace").map(&:chomp)
          File.delete("#{root}/trace")
        end
      end
    end
  end

  def test_missing_runner_inputs_and_homebrew_failures_stop_before_the_next_step
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p("#{root}/.github/workflows")
      FileUtils.mkdir_p("#{root}/scripts")
      FileUtils.cp(RELEASE, "#{root}/.github/workflows/")
      File.write("#{root}/scripts/install_archives.sh", "echo archive >> trace")
      File.write("#{root}/scripts/homebrew_pinned.sh", <<~'SH')
        homebrew_setup() { echo setup >> trace; test "$FAULT" != setup; }
        homebrew_install_pinned() { echo install >> trace; test "$FAULT" != install; }
      SH
      run = lambda do |env, message, expected|
        out, error, status = Open3.capture3(env, "ruby", "#{__dir__}/install_ci_compiler.rb", chdir: root)
        assert_equal 1, status.exitstatus
        assert_empty out
        assert_equal "#{message}\n", error
        trace = "#{root}/trace"
        if expected
          assert_equal expected, File.read(trace)
        else
          refute File.exist?(trace)
        end
        FileUtils.rm_f(trace)
        %w[env paths].each { |file| refute File.exist?("#{root}/#{file}") }
      end
      %w[test-macos build-macos test].each do |job|
        env = {"GITHUB_JOB" => job, "RUNNER_TEMP" => root, "GITHUB_PATH" => "#{root}/paths", "GITHUB_ENV" => "#{root}/env"}
        %w[RUNNER_TEMP GITHUB_PATH GITHUB_ENV].each do |field|
          [nil, ""].each { |value| run.call(env.merge(field => value), "missing #{field}", nil) }
        end
        next if job == "test"

        run.call(env.merge("FAULT" => "setup"), "Homebrew setup failed", "setup\n")
        run.call(env.merge("FAULT" => "install"), "Homebrew llvm@21 install failed", "setup\ninstall\n")
      end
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
      env = {"GITHUB_JOB" => nil, "RUNNER_TEMP" => root, "GITHUB_PATH" => "#{root}/paths", "GITHUB_ENV" => "#{root}/env"}
      File.binwrite(env.fetch("GITHUB_ENV"), "EXISTING=value\n")
      File.binwrite(env.fetch("GITHUB_PATH"), "/existing/bin\n")
      %w[1.22.3-incremental-11 1.22.3-incremental-13 1.22.3-incremental-12_1].each do |version|
        wrong = pins.merge("env" => pins["env"].merge("COMPILER_VERSION" => version))
        File.write("#{root}/.github/workflows/release.yml", YAML.dump(wrong))
        _, error, status = Open3.capture3(env, "ruby", "#{__dir__}/install_ci_compiler.rb", chdir: root)
        assert_equal 1, status.exitstatus
        assert_equal "unsupported archive version: #{version}\n", error
        refute File.exist?("#{root}/trace")
        assert_equal "EXISTING=value\n", File.binread(env.fetch("GITHUB_ENV")), "#{version} changed GITHUB_ENV"
        assert_equal "/existing/bin\n", File.binread(env.fetch("GITHUB_PATH")), "#{version} changed GITHUB_PATH"
      end
      File.delete(env.fetch("GITHUB_ENV"), env.fetch("GITHUB_PATH"))
      FileUtils.cp(RELEASE, "#{root}/.github/workflows/")
      [42, 0].each do |code|
        _, status = Open3.capture2e(env.merge("RESULT" => code.to_s), "ruby", "#{__dir__}/install_ci_compiler.rb", chdir: root)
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
