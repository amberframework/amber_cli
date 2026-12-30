# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "fileutils"
require "rbconfig"
require_relative "action_pins"

class ActionPinsTest < Minitest::Test
  PIN = "a" * 40
  REF = "actions/cache/restore@#{PIN}"
  TAG = "v6.1.0"

  def in_workflow(text, lookup = ->(*) { PIN })
    Dir.mktmpdir do |root|
      file = File.join(root, "ci.yml")
      File.write(file, text)
      ActionPins.check([file], lookup).map { |error| error.sub(file, "ci.yml") }
    end
  end

  def test_references
    calls = []
    source = <<~YAML
      steps:
        - uses: "#{REF}" # #{TAG}
        - uses: actions/cache/save@#{PIN} # #{TAG}
        - uses: ./local
        - run: |
            uses: actions/ignored@main
    YAML
    assert_empty in_workflow(source, ->(*args) { calls << args; PIN })
    assert_equal [["https://github.com/actions/cache.git", TAG]], calls
    calls.clear
    source += "  - uses: #{REF} # v6.1.1\n  - uses: actions/checkout@#{PIN} # #{TAG}\n"
    assert_empty in_workflow(source, ->(*args) { calls << args; PIN })
    assert_equal [["https://github.com/actions/cache.git", TAG], ["https://github.com/actions/cache.git", "v6.1.1"],
                  ["https://github.com/actions/checkout.git", TAG]], calls
    [39, 41].map { |size| "a" * size }.concat(["A" * 40, "g" + "a" * 39, TAG, ""]).each do |value|
      assert_equal ["ci.yml:2: x/y@#{value} expected full SHA"], in_workflow("steps:\n- uses: x/y@#{value} # #{TAG}")
    end
    assert_equal ["ci.yml:1: x/y expected full SHA"], in_workflow("uses: x/y")
    ["", "v6", "v6.1", "6.1.0", "v6.1.0.0", "v6.1.0x"].each do |label|
      assert_equal ["ci.yml:1: #{REF} expected version # vX.Y.Z"], in_workflow("uses: #{REF} # #{label}")
    end
    assert_equal ["ci.yml:1: #{REF} expected version # vX.Y.Z"], in_workflow("uses: #{REF}")
  end

  def test_mismatch
    other = "b" + PIN[1..-1]
    actual = in_workflow("steps:\n  - uses: #{REF} # #{TAG}\n", ->(*) { other })
    assert_equal ["ci.yml:2: #{REF} # #{TAG} resolves to #{other}"], actual, "one changed digit fails"
    assert_equal ["ci.yml:1: #{REF} # #{TAG} lookup failed"], in_workflow("uses: #{REF} # #{TAG}", ->(*) { nil })
  end

  def test_missing_or_invalid_workflow
    assert_equal ["no external action pins"], ActionPins.check([])
    assert_equal ["no external action pins"], in_workflow("steps: []")
    assert_equal ["ci.yml: cannot read workflow (Psych::SyntaxError)"], in_workflow("steps: [")
    assert_equal ["missing.yml: cannot read workflow (Errno::ENOENT)"], ActionPins.check(["missing.yml"])
  end

  def test_invalid_yaml_values_at_end_of_file
    ["|", "|-", ">", ">-"].each do |style|
      assert_equal ["ci.yml:1: expected single-line uses value"], in_workflow("uses: #{style}\n  #{REF}\n")
    end
    ["  - entry", "  key: value", "  #{REF} # #{TAG}"].each do |nested|
      assert_equal ["ci.yml:1: expected single-line uses value"], in_workflow("uses:\n#{nested}\n")
    end
  end

  def test_yaml_line_endings
    other = "b" * 40
    ["\n", "\r\n", "\r", "\u0085", "\u2028", "\u2029"].each do |separator|
      ["", separator].each do |ending|
        step = "steps:#{separator}- uses: #{REF}"
        labeled = "#{step} # #{TAG}#{ending}"
        assert_empty in_workflow(labeled), separator.inspect
        assert_equal ["ci.yml:2: #{REF} # #{TAG} resolves to #{other}"], in_workflow(labeled, ->(*) { other })
        assert_equal ["ci.yml:2: #{REF} expected version # vX.Y.Z"], in_workflow(step + ending)
      end
    end
  end

  def test_invalid_encoding_keeps_checking_other_files
    Dir.mktmpdir do |root|
      bad = File.join(root, "a.yml")
      wrong = File.join(root, "b.yml")
      File.write(wrong, "steps:\n- uses: x/y@main\n")
      ["# invalid \xFF\n".b, "\xFF\xFEa\x00".b, "\xFE\xFF\x00a".b, "# \xC3".b].each do |bytes|
        File.binwrite(bad, bytes)
        assert_equal ["#{bad}: invalid UTF-8", "#{wrong}:2: x/y@main expected full SHA"],
                     ActionPins.check([bad, wrong])
      end
    end
  end

  def test_utf8_under_c_locale
    Dir.mktmpdir do |root|
      File.binwrite(File.join(root, "ci.yml"), "name: caf\u00e9\u2028uses: #{REF} # #{TAG}\n")
      command = 'abort "wrong external encoding" unless Encoding.default_external == Encoding::US_ASCII; ' \
                'abort "unexpected refusal" unless ActionPins.check(["ci.yml"], ->(*) { "a" * 40 }).empty?'
      ["-EUS-ASCII", "-EUS-ASCII:US-ASCII"].each do |encoding|
        output, status = Open3.capture2e({"LANG" => "C", "LC_ALL" => "C"}, RbConfig.ruby, encoding,
                                        "-r", File.join(__dir__, "action_pins.rb"), "-e", command, chdir: root)
        assert status.success?, "the same UTF-8 workflow passes with #{encoding}: #{output}"
      end
    end
  end

  def test_local_errors_prevent_all_lookups
    Dir.mktmpdir do |root|
      first = File.join(root, "z.yml")
      second = File.join(root, "a.yml")
      File.write(first, "steps:\n- uses: #{REF} # #{TAG}\n- uses: x/y@main\n- uses: #{REF}\n")
      File.write(second, "steps:\n- uses: []\n- uses: #{REF} # v6.1.1\n")
      list_of_calls = []
      errors = ActionPins.check([first, second], ->(*args) { list_of_calls << args; PIN })
      assert_equal ["#{first}:3: x/y@main expected full SHA", "#{first}:4: #{REF} expected version # vX.Y.Z",
                    "#{second}:2: expected single-line uses value"], errors
      assert_empty list_of_calls
    end
  end

  def test_entrypoint
    Dir.mktmpdir do |root|
      workflows = File.join(root, ".github/workflows")
      FileUtils.mkdir_p(workflows)
      File.write("#{root}/git", "#!/bin/sh\nprintf '%s\\trefs/tags/v6.1.0\\n' '#{PIN}'\n")
      File.chmod(0755, "#{root}/git")
      run = lambda do |error|
        out, err, status = Open3.capture3({"PATH" => "#{root}:#{ENV['PATH']}"}, RbConfig.ruby,
                                         File.join(__dir__, "action_pins.rb"), chdir: root)
        assert_equal error ? 1 : 0, status.exitstatus
        assert_equal error ? "" : "All external action pins match their release tags.\n", out
        assert_equal error ? "#{error}\n" : "", err
      end
      run.call("no external action pins")
      File.write("#{workflows}/good.yml", "uses: #{REF} # #{TAG}\n")
      run.call(nil)
      bad = "#{workflows}/bad.yaml"
      ["x/y@main", REF, REF.sub(PIN, "b" * 40) + " # #{TAG}", "#{REF} # v1.2.3"].zip(
        ["expected full SHA", "expected version # vX.Y.Z", "resolves to #{PIN}", "lookup failed"]
      ).each do |input, message|
        File.write(bad, "steps:\n- uses: #{input}\n")
        run.call(".github/workflows/bad.yaml:2: #{input} #{message}")
      end
      File.write(bad, "steps: [")
      run.call(".github/workflows/bad.yaml: cannot read workflow (Psych::SyntaxError)")
      File.write(bad, "uses: #{REF} # #{TAG}\n")
      File.write("#{workflows}/good.yml", "uses: x/y@tag\n")
      run.call(".github/workflows/good.yml:1: x/y@tag expected full SHA")
    end
  end

  def test_tag_resolution
    Dir.mktmpdir do |repo|
      git = lambda do |*args|
        result, status = Open3.capture2e("git", "-C", repo, "-c", "user.name=AgentC",
                                        "-c", "user.email=agent_c@agentc.consulting", *args)
        assert status.success?, result
        result.strip
      end
      git.call("init", "-q")
      git.call("commit", "--allow-empty", "-qm", "fixture")
      git.call("tag", "v1.0.0")
      git.call("tag", "-a", "v1.0.1", "-m", "annotated")
      commit = git.call("rev-parse", "HEAD")
      assert_equal commit, ActionPins.resolve(repo, "v1.0.0")
      assert_equal commit, ActionPins.resolve(repo, "v1.0.1")
      assert_nil ActionPins.resolve(repo, "v1.0.2")
      assert_nil ActionPins.resolve(File.join(repo, "absent"), "v1.0.0")
      direct = "#{commit}\trefs/tags/v1.0.0\n"
      status = Struct.new(:success?).new(true)
      peeled = "#{commit}\trefs/tags/v1.0.0^{}\n"
      [peeled, direct + peeled * 2, direct + direct.sub("v1.0.0", "v1.0.0-extra"),
       direct.sub("\n", " extra\n"), direct.sub(commit, "g" * 40),
       direct + peeled.sub(commit, "a" * 39), direct + peeled.sub(commit, "a" * 41)].each do |rows|
        Open3.stub(:capture3, [rows, "", status]) { assert_nil ActionPins.resolve(repo, "v1.0.0"), "ambiguous tag rows" }
      end
      Open3.stub(:capture3, ->(*) { raise Errno::ENOENT }) { assert_nil ActionPins.resolve(repo, "v1.0.0") }
      Open3.stub(:capture3, [direct * 2, "", status]) { assert_nil ActionPins.resolve(repo, "v1.0.0") }
      Open3.stub(:capture3, [direct + "invalid\n", "", status]) { assert_nil ActionPins.resolve(repo, "v1.0.0") }
    end
  end
end
