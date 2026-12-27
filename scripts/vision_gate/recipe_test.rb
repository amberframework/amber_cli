# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "open3"
require "fileutils"
require "yaml"
require_relative "recipe"

class VisionRecipeTest < Minitest::Test
  ROOT = File.expand_path("../..", __dir__)
  PR = "pull_request"

  def test_binary_flags
    Dir.mktmpdir do |root|
      bin = File.join(root, "agent-crystal/fixture/bin")
      FileUtils.mkdir_p(bin)
      {"crystal-alpha" => 'echo "$CRYSTAL_OPTS $*" >> trace',
       "uname" => 'if [ "$1" = -s ]; then echo Darwin; else echo arm64; fi',
       "minecart" => 'echo "$*" > install'}.each do |name, body|
        File.write("#{bin}/#{name}", "#!/bin/sh\n#{body}\n")
        File.chmod(0755, "#{bin}/#{name}")
      end
      [[PR, "ordinary"], [PR, "release"], [PR, nil], [PR, "other"], ["release", "ordinary"],
       ["workflow_dispatch", "ordinary"], [nil, "ordinary"]].each do |event, mode|
        env = {"PATH" => "#{bin}:#{ENV.fetch('PATH')}", "COMPILER_VERSION" => "fixture",
               "MINECART" => "minecart", "GITHUB_EVENT_NAME" => event}
        File.write("#{root}/trace", "")
        out, status = Open3.capture2e(env, "bash", "#{ROOT}/scripts/build_release_binaries.sh",
                                     "bin", *[mode].compact, chdir: root)
        assert status.success?, out
        suffix = event == PR && mode == "ordinary" ? " --no-debug" : " --release"
        assert_equal ["--mcpu apple-m1 build src/amber_cli.cr -o bin/amber#{suffix}",
                      "--mcpu apple-m1 build src/amber_lsp.cr -o bin/amber-lsp#{suffix}"],
                     File.readlines("#{root}/trace").map(&:chomp).grep(/ build /), "both binaries honor the PR decision"
        assert_equal "install --frozen --production --skip-ai-docs --skip-postinstall --skip-executables\n",
                     File.read("#{root}/install")
      end
    end
  end

  def test_workflow_report
    workflow = YAML.load_file("#{ROOT}/.github/workflows/vision-gate.yml")
    steps = workflow.fetch("jobs").fetch("gate").fetch("steps")
    assert_equal 2, steps.first.fetch("with").fetch("fetch-depth")
    build = steps.find { |step| step["run"].to_s.include?("bash scripts/build_release_binaries.sh") }
    assert_equal "github.event_name == 'pull_request'", build.fetch("if")
    assert_equal "${{ github.event.pull_request.base.sha }}", build.fetch("env").fetch("BASE_SHA")
    assert_includes build.fetch("run"), 'mode="$(ruby scripts/vision_gate/recipe.rb "$BASE_SHA")"'
    assert_includes build.fetch("run"), 'bash scripts/build_release_binaries.sh "$RUNNER_TEMP/cli" "$mode"'
    assert_includes build.fetch("run"), 'echo "mode=$mode"'
    assert_includes build.fetch("run"), 'echo "AMBER_SOURCE=pull request build, $mode recipe"'
  end

  def test_every_event_and_input_combination
    groups = VisionRecipe::INPUTS
    assert_includes groups, "shard.yml"
    assert_includes groups, "shard.lock"
    assert_includes groups, "scripts/build_release_binaries.sh"
    assert_includes groups, ".github/workflows/vision-gate.yml"
    [PR, "pull_request_target", "release", "workflow_dispatch", "push", "", nil].each do |event|
      [nil, [], [""], ["src/a.cr", ""]].each do |paths|
        assert_equal "release", VisionRecipe.mode(event, paths), "unknown diff keeps optimization"
      end
      unrelated = ["src/nested/shard.yml", "shard.lock.bak", "other\nfile"]
      (0..groups.length).each do |size|
        groups.combination(size) do |inputs|
          expected = event == PR && inputs.empty? ? "ordinary" : "release"
          paths = unrelated + inputs
          [paths, paths.reverse].each do |order|
            assert_equal expected, VisionRecipe.mode(event, order), "a recipe change keeps optimization"
          end
        end
      end
    end
  end

  def test_merge_diff
    Dir.mktmpdir do |dir|
      Dir.chdir(dir) do
        git = lambda do |*args|
          output, status = Open3.capture2e("git", *args)
          assert status.success?, output
          output.strip
        end
        git.call("init", "-q")
        git.call("config", "user.name", "AgentC")
        git.call("config", "user.email", "agent_c@agentc.consulting")
        File.write("shard.lock", "fixture")
        File.write("shard.yml", "fixture")
        git.call("add", "shard.lock", "shard.yml")
        git.call("commit", "-qm", "base")
        base = git.call("rev-parse", "HEAD")
        assert_nil VisionRecipe.changed_paths(base)
        git.call("checkout", "-qb", "change")
        git.call("mv", "shard.lock", "renamed\nlock")
        git.call("rm", "shard.yml")
        git.call("commit", "-qm", "move and remove")
        git.call("checkout", "-q", "--detach", base)
        git.call("merge", "--no-ff", "-qm", "merge", "change")
        assert_equal ["renamed\nlock", "shard.lock", "shard.yml"], VisionRecipe.changed_paths(base)
        assert_equal "release", VisionRecipe.mode(PR, VisionRecipe.changed_paths(base))
        [nil, "", base[1..-1], base + "a", "0" * 40].each do |invalid|
          assert_nil VisionRecipe.changed_paths(invalid)
        end
        git.call("checkout", "-qb", "ordinary", base)
        File.write("other", "fixture")
        git.call("add", "other")
        git.call("commit", "-qm", "ordinary")
        git.call("checkout", "-q", "--detach", base)
        git.call("merge", "--no-ff", "-qm", "merge", "ordinary")
        assert_equal "ordinary", VisionRecipe.mode(PR, VisionRecipe.changed_paths(base))
        Open3.stub(:capture2, ["", Struct.new(:success?).new(false)]) do
          assert_nil VisionRecipe.changed_paths(base)
        end
      end
    end
  end
end
