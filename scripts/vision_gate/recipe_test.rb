# frozen_string_literal: true

require "minitest/autorun"
require "json"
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
      record = "ruby -rjson -e 'puts JSON.generate(ARGV)' --"
      {"crystal-alpha" => %(#{record} "$CRYSTAL_OPTS" "$@" >> trace),
       "uname" => 'if [ "$1" = -s ]; then echo Darwin; else echo arm64; fi',
       "minecart" => %(#{record} "$@" > install)}.each do |name, body|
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
        flag = event == PR && mode == "ordinary" ? "--no-debug" : "--release"
        # The first word is CRYSTAL_OPTS, the others are the arguments.
        assert_equal [["--mcpu apple-m1", "--version"],
                      ["--mcpu apple-m1", "build", "src/amber_cli.cr", "-o", "bin/amber", flag],
                      ["--mcpu apple-m1", "build", "src/amber_lsp.cr", "-o", "bin/amber-lsp", flag]],
                     File.readlines("#{root}/trace").map { |line| JSON.parse(line) }, "both binaries honor the PR decision"
        assert_equal %w[install --frozen --production --skip-ai-docs --skip-postinstall --skip-executables],
                     JSON.parse(File.read("#{root}/install"))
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
      error = assert_raises(Errno::ENOENT) { linkage.resolve_executable(wrapper) }
      resolved = File.join(File.realpath(root), "libexec/agent-crystal-bin")
      # Ruby includes a platform-dependent realpath operation in the diagnostic.
      expected = assert_raises(Errno::ENOENT) { File.realpath(resolved) }
      assert_equal expected.message, error.message
      assert_includes error.message, resolved
      File.write(binary, "compiler")
      assert_equal [wrapper, binary].map { |path| File.realpath(path) }, linkage.resolve_executable(wrapper)
      File.write(wrapper, "#!/bin/sh\n" + 'exec "$root/libexec/other" "$@"')
      error = assert_raises(ArgumentError) { linkage.resolve_executable(wrapper) }
      assert_equal "unsupported archive wrapper target: $root/libexec/other", error.message
    end
    paths = ["$ORIGIN/../lib"]
    assert linkage.archive_loader?(:compiler, paths, true)
    [:homebrew, :app].each { |kind| refute linkage.archive_loader?(kind, paths, true) }
    [[], ["$ORIGIN/../lib2"], paths + ["/tmp"]].each do |other|
      refute linkage.archive_loader?(:compiler, other, true)
    end
    assert_equal false, linkage.archive_loader?(:compiler, paths, false)
    assert_equal false, linkage.archive_loader?(:compiler, paths, nil)
  end

  def test_compiler_loader_verdict
    linkage = VisionGate::Linkage
    loader = "/lib64/ld-linux-x86-64.so.2"
    path = "$ORIGIN/../lib"
    [[path, loader, []], [path + "2", loader, ["library search path outside Homebrew: #{path}2"]],
     [path + ":/tmp", loader, ["library search path outside Homebrew: #{path}, /tmp"]],
     [path, "/tmp/ld.so", ["library search path outside Homebrew: #{path}",
                           'interpreter "/tmp/ld.so" is neither the system loader nor Homebrew' + "'s"]]].each do |entry, interpreter, expected|
      command = lambda do |*args|
        output = case args.first
                 when "file" then "ELF executable"
                 when "readelf"
                   args[1] == "-l" ? "[program interpreter: #{interpreter}]" : "(NEEDED) [libc.so.6]\n(RUNPATH) [#{entry}]"
                 when "ldd" then "libc.so.6"
                 when "nm" then args.size == 2 ? "0 T main\n" * linkage::MINIMUM_DEFINED_SYMBOLS : ""
                 else flunk args.inspect
                 end
        [output, true]
      end
      linkage.stub(:macos?, false) do
        linkage.stub(:run, command) do
          result = linkage.check(__FILE__, :compiler)
          assert_equal expected, result[:problems]
          assert_equal expected.empty?, result[:pass]
        end
      end
    end
  end

  def test_workflow_report
    release = YAML.load_file("#{ROOT}/.github/workflows/release.yml")
    commands = release.fetch("jobs").fetch("build").fetch("steps").map { |step| step["run"] }
    assert_equal ["bash scripts/build_release_binaries.sh ."], commands.compact.grep(/build_release_binaries/)
    workflow = YAML.load_file("#{ROOT}/.github/workflows/vision-gate.yml")
    steps = workflow.fetch("jobs").fetch("gate").fetch("steps")
    events = workflow["on"] || workflow.fetch(true)
    paths = events.fetch("pull_request").fetch("paths")
    %w[install_ci_compiler.rb release_macos.sh package_binaries.sh check_macos_minimum.rb macos_minimum].each do |name|
      assert_includes paths, "scripts/#{name}"
    end
    selector = steps.fetch(steps.index { |s| s["id"] == "recipe" })
    refute selector.key?("if")
    assert_includes selector.fetch("run"), 'ruby scripts/vision_gate/recipe.rb "$BASE_SHA"'
    bottles = steps.find { |s| s["run"].to_s.include?("bash scripts/install_released_crystal_alpha.sh") }
    assert_equal "steps.recipe.outputs.mode != 'ordinary'", bottles.fetch("if")
    archive = steps.find { |s| s["run"].to_s.include?("bash scripts/install_archives.sh") }
    assert_equal "env.COMPILER_VERSION == '1.22.3-incremental-12' && env.TAP_COMMIT == '0ee95ef41587aa76b9912eb625b87dd20ade8ced'", archive.fetch("if")
    assert_operator steps.index(selector), :<, steps.index(bottles)
    assert_operator steps.index(bottles), :<, steps.index(archive)
    gate_step = steps.find { |s| s["name"] == "Run the vision gate" }
    refute gate_step.key?("if")
    gate = gate_step.fetch("run")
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
      scripts/release_macos.sh scripts/package_binaries.sh scripts/check_macos_minimum.rb scripts/macos_minimum
      scripts/install_released_crystal_alpha.sh scripts/install_pinned_minecart.sh
      scripts/install_ci_compiler.rb scripts/install_archives.sh scripts/homebrew_pinned.sh scripts/vision_gate/install_homebrew_amber_cli.sh
      scripts/vision_gate/recipe.rb .github/workflows/release.yml .github/workflows/vision-gate.yml
    ]
    assert_equal expected_inputs.sort, groups.sort, "all release recipe inputs participate"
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
