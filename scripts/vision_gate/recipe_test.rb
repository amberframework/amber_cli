# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "open3"
require "fileutils"
require "yaml"
require_relative "recipe"
require_relative "linkage"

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

  def test_archive_layout
    linkage = VisionGate::Linkage
    Dir.mktmpdir do |root|
      wrapper = "#{root}/bin/crystal-alpha"
      binary = "#{root}/libexec/agent-crystal-bin"
      FileUtils.mkdir_p(["#{root}/bin", "#{root}/libexec"])
      File.write(wrapper, "#!/bin/sh\n" + 'exec "$root/libexec/agent-crystal-bin" "$@"')
      assert_raises(Errno::ENOENT) { linkage.resolve_executable(wrapper) }
      File.write(binary, "compiler")
      assert_equal [wrapper, binary].map { |path| File.realpath(path) }, linkage.resolve_executable(wrapper)
    end
    paths = ["$ORIGIN/../lib"]
    assert linkage.archive_loader?(:compiler, paths, true)
    [:homebrew, :app].each { |kind| refute linkage.archive_loader?(kind, paths, true) }
    [[], ["$ORIGIN/../lib2"], paths + ["/tmp"]].each do |other|
      refute linkage.archive_loader?(:compiler, other, true)
    end
    refute linkage.archive_loader?(:compiler, paths, false)
  end

  def test_workflow_report
    release = YAML.load_file("#{ROOT}/.github/workflows/release.yml")
    commands = release.fetch("jobs").fetch("build").fetch("steps").map { |step| step["run"] }
    assert_equal ["bash scripts/build_release_binaries.sh ."], commands.compact.grep(/build_release_binaries/)
    workflow = YAML.load_file("#{ROOT}/.github/workflows/vision-gate.yml")
    steps = workflow.fetch("jobs").fetch("gate").fetch("steps")
    selector = steps.fetch(steps.index { |s| s["id"] == "recipe" })
    assert_includes selector.fetch("run"), 'ruby scripts/vision_gate/recipe.rb "$BASE_SHA"'
    bottles = steps.find { |s| s["run"].to_s.include?("bash scripts/install_released_crystal_alpha.sh") }
    assert_equal "steps.recipe.outputs.mode != 'ordinary'", bottles.fetch("if")
    archive = steps.find { |s| s["run"].to_s.include?("bash scripts/install_archives.sh") }
    assert_operator steps.index(bottles), :<, steps.index(archive)
    gate = steps.find { |s| s["name"] == "Run the vision gate" }.fetch("run")
    assert_includes gate, 'if [[ "${{ steps.recipe.outputs.mode }}" != ordinary ]]'
    assert_equal 3, gate.scan(/--tool "homebrew:/).size
    assert_includes gate, '"${bottles[@]}"'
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
    expected_inputs = %w[
      shard.yml shard.lock scripts/build_release_binaries.sh scripts/build_release.sh
      scripts/install_released_crystal_alpha.sh scripts/install_pinned_minecart.sh
      scripts/install_archives.sh scripts/homebrew_pinned.sh scripts/vision_gate/install_homebrew_amber_cli.sh
      scripts/vision_gate/recipe.rb .github/workflows/release.yml .github/workflows/vision-gate.yml
    ]
    assert_equal expected_inputs.sort, groups.sort, "all twelve recipe inputs participate"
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

  def test_incomplete_tree_reads
    status = Struct.new(:success?)
    base = "a" * 40
    Open3.stub(:capture2, ->(*) { flunk "invalid SHA must be refused before Git" }) do
      assert_nil VisionRecipe.changed_paths(base.upcase)
    end
    [["partial\0", false], ["truncated", true], ["", true]].each do |text, ok|
      replies = [["#{base} #{'b' * 40}", status.new(true)], [text, status.new(ok)]]
      Open3.stub(:capture2, ->(*) { replies.shift }) do
        assert_nil VisionRecipe.changed_paths(base), "failed or incomplete diff keeps optimization"
        assert_empty replies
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
        assert_nil VisionRecipe.changed_paths(base), "a single parent is insufficient"
        git.call("checkout", "-q", "--detach", base)
        git.call("merge", "--no-ff", "-qm", "merge", "change")
        assert_equal ["renamed\nlock", "shard.lock", "shard.yml"], VisionRecipe.changed_paths(base)
        assert_equal "release", VisionRecipe.mode(PR, VisionRecipe.changed_paths(base))
        [nil, "", base[1..-1], base + "a", "0" * 40, "A" * 40].each do |invalid|
          assert_nil VisionRecipe.changed_paths(invalid)
        end
        git.call("checkout", "-qb", "ordinary", base)
        File.write("other", "fixture")
        git.call("add", "other")
        git.call("commit", "-qm", "ordinary")
        git.call("checkout", "-q", "--detach", base)
        git.call("merge", "--no-ff", "-qm", "merge", "ordinary")
        assert_equal "ordinary", VisionRecipe.mode(PR, VisionRecipe.changed_paths(base))
        git.call("checkout", "-qb", "empty", base)
        git.call("commit", "--allow-empty", "-qm", "empty")
        git.call("checkout", "-q", "--detach", base)
        git.call("merge", "--no-ff", "-qm", "merge", "empty")
        assert_nil VisionRecipe.changed_paths(base), "empty merge keeps optimization"
        Open3.stub(:capture2, ["", Struct.new(:success?).new(false)]) do
          assert_nil VisionRecipe.changed_paths(base)
        end
      end
    end
  end
end
