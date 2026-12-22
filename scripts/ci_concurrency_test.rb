# frozen_string_literal: true

require "minitest/autorun"
require "yaml"
require "open3"

class CiConcurrencyTest < Minitest::Test
  WORKFLOWS = %w[ci build coverage docs platform-compile vision-gate].freeze

  # Accept only this small expression grammar. Capture both predicates so the
  # cases exercise the workflow's actual event, numeric threshold and key.
  GROUP = /\A\$\{\{ github\.workflow \}\}-\$\{\{ (.+) && format\('([^']+)', github\.event\.pull_request\.number\) \|\| github\.run_id \}\}\z/

  PREDICATE = /\Agithub\.event_name == '([^']+)' && github\.event\.pull_request\.number > (\d+)\z/

  def policy(workflow, event, number, run_id)
    settings = workflow.fetch("concurrency", {})
    expression = settings["group"].to_s
    match = GROUP.match(expression)
    refute_nil match, expression
    cancel = settings.fetch("cancel-in-progress").delete_prefix("${{ ").delete_suffix(" }}")
    key = matches?(match[1], event, number) ? match[2].sub("{0}", number.to_s) : run_id
    ["#{workflow.fetch('name')}-#{key}", matches?(cancel, event, number)]
  end

  def matches?(predicate, event, number)
    match = PREDICATE.match(predicate)
    refute_nil match, predicate
    event == match[1] && number.to_i > match[2].to_i
  end

  def test_context_paths_require_literal_dots
    predicate = "github.event_name == 'pull_request' && github.event.pull_request.number > 0"
    group = "${{ github.workflow }}-${{ #{predicate} && format('pr-{0}', github.event.pull_request.number) || github.run_id }}"
    assert_match GROUP, group
    assert_match PREDICATE, predicate
    refute_match GROUP, group.sub("pull_request.number)", "pull_request_number)")
    refute_match PREDICATE, predicate.sub("pull_request.number", "pull_request_number")
    refute_match GROUP, group.sub("github.run_id", "github_run_id")
    refute_match PREDICATE, predicate.sub("github.event_name", "github_event_name")
  end

  # Replay the queued step with the remote ref at the moment the job starts.
  def publishes?(artifact, main, exit_code: 0)
    deploy = YAML.safe_load(File.read(File.join(__dir__, "../.github/workflows/docs.yml"))).fetch("jobs").fetch("deploy-docs")
    assert_equal "github.ref == 'refs/heads/main'", deploy.fetch("if")
    assert_equal "generate-docs", deploy.fetch("needs")
    steps = deploy.fetch("steps")
    publish = steps.find { |step| step["id"] == "deployment" }
    return true unless publish["if"]

    assert_equal "steps.current.outputs.publish == 'true'", publish["if"]
    current = steps.fetch(0)
    assert_equal "current", current["id"]
    assert_equal "bash", current["shell"]
    stub = <<~'BASH'
      git() {
        [[ "$*" == "ls-remote --exit-code https://github.com/amberframework/amber_cli.git refs/heads/main" ]] || exit 64
        printf '%s\trefs/heads/main\n' "$MAIN"
        return "$EXIT_CODE"
      }
    BASH
    env = {"GITHUB_SHA" => artifact, "MAIN" => main.to_s, "EXIT_CODE" => exit_code.to_s,
           "GITHUB_SERVER_URL" => "https://github.com", "GITHUB_REPOSITORY" => "amberframework/amber_cli",
           "GITHUB_OUTPUT" => "/dev/stdout"}
    output, error, status = Open3.capture3(env, "bash", "-c", stub + current.fetch("run"))
    assert_equal exit_code, status.exitstatus, error
    output.lines.include?("publish=true\n")
  end

  def test_only_current_main_can_publish_even_when_builds_finish_in_reverse
    older = "a" * 40
    newer = "a" * 39 + "b"
    assert_equal [newer], [newer, older].select { |sha| publishes?(sha, newer) }
    assert publishes?(older, older)
    refute publishes?(nil, newer)
    refute publishes?(newer, nil)
    refute publishes?(newer, newer, exit_code: 2)
  end

  def test_only_updates_to_the_same_numbered_pull_request_share_a_group
    names = WORKFLOWS.map do |file|
      workflow = YAML.safe_load(File.read(File.join(__dir__, "../.github/workflows/#{file}.yml")), aliases: true)
      name = workflow.fetch("name")
      [101, 102, 103].each do |run_id|
        [1, 2].each do |number|
          assert_equal ["#{name}-pr-#{number}", true], policy(workflow, "pull_request", number, run_id)
        end
        [0, nil].each do |number|
          assert_equal ["#{name}-#{run_id}", false], policy(workflow, "pull_request", number, run_id)
        end
        ["push", "workflow_dispatch", "release", nil].each do |event|
          assert_equal ["#{name}-#{run_id}", false], policy(workflow, event, 1, run_id)
        end
      end
      if file == "docs"
        deploy = workflow.fetch("jobs").fetch("deploy-docs")
        assert_equal({"group" => "pages", "queue" => "max"}, deploy.fetch("concurrency"))
      end
      name.downcase
    end
    assert_equal names.uniq, names
  end
end
