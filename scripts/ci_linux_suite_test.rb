# frozen_string_literal: true

require "minitest/autorun"
require "yaml"
require "open3"
require_relative "ci_linux_suite"

class LinuxSuiteTest < Minitest::Test
  def workflow(file)
    YAML.safe_load(File.read(File.expand_path("../.github/workflows/#{file}.yml", __dir__)), aliases: true)
  end

  def test_shared_main_and_standalone_routes
    steps = workflow("build").fetch("jobs").fetch("build").fetch("steps")
    ["Verify the Linux suite routes", "Test binaries", "The CLI links no C SQLite library"].each do |name|
      active = steps.select { |step| step["name"] == name && !step.key?("if") && !step["continue-on-error"] }
      assert_equal 1, active.size, "always run #{name}"
      refute_empty active.first.fetch("run").strip
    end
    assert steps.any? { |s| s["run"] == "ruby scripts/ci_linux_suite_test.rb" && !s.key?("if") }
    refute workflow("build").dig("jobs", "build").key?("if"), "Linux build always runs"
    selector = steps.find { |s| s["id"] == "suite" }
    refute_nil selector, "select the Linux full suite owner"
    refute selector.key?("if"), "selector always runs"
    assert_equal 'ruby scripts/ci_linux_suite.rb >> "$GITHUB_OUTPUT"', selector.fetch("run")
    guarded = steps.select { |s| s["if"] == "steps.suite.outputs.owner != 'ci'" }
    assert_equal ["Build LSP binary for integration specs", "Run tests"], guarded.map { |s| s["name"] }
    assert_operator steps.index(selector), :<, steps.index(guarded.first)
    assert_equal "crystal-alpha spec", guarded.last["run"]
    mac = workflow("build").fetch("jobs").fetch("build-macos").fetch("steps")
    assert mac.any? { |s| s["run"] == "crystal-alpha spec" && !s.key?("if") }
    assert steps.any? { |s| s["name"] == "Smoke test generated Amber V2 web app" && !s.key?("if") }
    assert steps.any? { |s| s["name"] == "Build binaries (Linux)" && s["if"] == "matrix.target == 'linux-x86_64'" }
  end

  # The comparison job prints the SHA-256 of sorted JUnit class and name
  # pairs, retaining duplicates. Pass both job logs to repeat that check.
  def inventory(log)
    compilers = log.scan(/crystal_alpha_binary_sha256=([0-9a-f]{64})$/).flatten.uniq
    suites = log.scan(/examples ([1-9][0-9]*) sha256 ([0-9a-f]{64})$/)
    return unless compilers.size == 1 && suites.size == 1

    compilers + suites.first
  end

  def test_identity
    template = "crystal_alpha_binary_sha256=#{'a' * 64}\nexamples 2 sha256 #{'b' * 64}\n"
    expected = inventory(template)
    refute_nil expected
    assert_equal expected, inventory(template)
    [template.sub("2 sha", "1 sha"), template.sub("2 sha", "3 sha"), template.sub("=a", "=c"),
     template.sub(" bb", " cb"), template.chomp.chop, "", template * 2].each do |changed|
      refute_equal expected, inventory(changed), "comparison rejects incomplete or different evidence"
    end
    if ENV.key?("SUITE_PROOF")
      logs = %w[build ci].map { |job| File.read(File.join(ENV.fetch("SUITE_PROOF"), "#{job}.log")) }
      refute_nil inventory(logs.first)
      assert_equal inventory(logs.first), inventory(logs.last)
    end
  end

  def test_events
    ["pull_request", "push", "workflow_dispatch", "pull_request_target", "", nil].product(
      ["refs/heads/main", "refs/heads/main2", "refs/heads/develop", "refs/heads/release/v2", "refs/tags/v2", "refs/pull/1/merge", "", nil],
      ["main", "main2", "develop", "", nil]
    ).each do |event, ref, base|
      shared = (event == "pull_request" && base == "main" && ref == "refs/pull/1/merge") ||
               (event == "push" && ref == "refs/heads/main" && base.to_s.empty?)
      assert_equal shared ? "ci" : "build", LinuxSuite.owner(event, ref, base),
                   "only a main push or main PR uses the CI suite: #{[event, ref, base]}"
    end
    ["refs/pull/0/merge", "refs/pull/1/head", "refs/pull/01/merge"].each do |ref|
      assert_equal "build", LinuxSuite.owner("pull_request", ref, "main")
    end
    assert_equal "ci", LinuxSuite.owner("pull_request", "refs/pull/219/merge", "main")
  end

  def test_ci_owner
    ci = workflow("ci")
    triggers = ci["on"] || ci.fetch(true)
    %w[push pull_request].each do |event|
      assert_equal ["branches"], triggers.fetch(event).keys - ["tags"]
      assert_includes triggers.fetch(event).fetch("branches"), "main"
    end
    job = ci.fetch("jobs").fetch("test")
    refute job["needs"], "the CI suite has independent scheduling"
    mac = ci.fetch("jobs").fetch("test-macos").fetch("steps")
    assert mac.any? { |s| s["run"] == "crystal-alpha spec" && !s.key?("if") }, "the Mac suite still runs"
    refute job.key?("if"), "CI job always runs"
    assert_equal ["ubuntu-24.04"], job.fetch("strategy").fetch("matrix").fetch("os")
    suite = job.fetch("steps").select { |s| s["run"] == "crystal-alpha spec" }
    assert_equal 1, suite.size
    refute suite.first.key?("if"), "CI suite always runs"
    refute suite.first["continue-on-error"]
    refute job["continue-on-error"]
  end

  def test_entry_point
    [["push", "refs/heads/main", "", "ci"], ["pull_request", "refs/pull/123/merge", "main", "ci"],
     ["workflow_dispatch", "refs/heads/main", "", "build"], [nil, nil, nil, "build"]].each do |event, ref, base, owner|
      env = {"GITHUB_EVENT_NAME" => event, "GITHUB_REF" => ref, "GITHUB_BASE_REF" => base}
      output, status = Open3.capture2e(env, "ruby", File.join(__dir__, "ci_linux_suite.rb"))
      assert status.success?, output
      assert_equal "owner=#{owner}\n", output
    end
  end
end
