# frozen_string_literal: true

require "minitest/autorun"
require_relative "../vision_gate"

class VisionBuildTest < Minitest::Test
  # Capture the production build invocations at the process boundary.
  class Recorder < VisionGate::Gate
    attr_reader :commands
    attr_accessor :library_failure

    def initialize(root, event)
      super(out: root, work: root, amber: "amber", minecart: "minecart",
            crystal: "/fixture/crystal-alpha", event: event)
      @commands = []
    end

    def log(_line)
    end

    def step(dir, label, command, chdir:, env:)
      @commands << command
      File.write(File.join(dir, "#{label}.log"), "")
      File.write(command.last, "") if label == "06-build"
      [label == "06-build" || (label == "fixture-library" && !library_failure), 1]
    end
  end

  def test_only_the_pull_request_event_changes_the_release_contract
    assert_equal ["pull_request"], VisionGate::APP_FLAGS.keys
    assert_equal %w[--release --no-debug], VisionGate::RELEASE_FLAGS
    previous = ENV["GITHUB_EVENT_NAME"]
    ["pull_request", "release", "workflow_dispatch", nil].each do |event|
      ENV["GITHUB_EVENT_NAME"] = event
      options = VisionGate.parse(%w[--amber a --minecart m --out o])
      assert_equal [event], [options[:event]]
    end
  ensure
    ENV["GITHUB_EVENT_NAME"] = previous
  end

  def test_app_and_control_modes
    ["pull_request", "pull_request_target", "release", "workflow_dispatch", "push", "", nil].each do |event|
      Dir.mktmpdir do |root|
        gate = Recorder.new(root, event)
        flags = event == "pull_request" ? %w[--no-debug] : %w[--release --no-debug]
        VisionGate::ALL_CELLS.each do |args|
          cell = VisionGate::Cell.new(*args)
          cell.app_dir = cell.evidence_dir = root
          gate.build(cell)
          assert cell.pass?
          assert_equal ["/fixture/crystal-alpha", "build", *flags, "src/#{cell.app_name}.cr", "-o", cell.binary],
                       gate.commands.last, "ordinary compilation only for pull requests: #{event.inspect}"
          assert_equal ["crystal-alpha", *gate.commands.last[1..-3]].join(" "), cell.facts["build_command"]
        end
        gate.build_controls
        if event == "pull_request"
          assert_equal "cc", gate.commands[-2].first, "PR builds a tiny library"
          assert_equal ["build", *flags, "--link-flags"], gate.commands.last[1..3]
        else
          assert_equal ["build", *flags, "-Duse_pcre2"], gate.commands.last[1..-4], "control follows app mode"
        end
        refute gate.gate_passed?, "a failed control build must fail the gate"
      end
    end
  end

  def test_failed_fixture_library
    Dir.mktmpdir do |root|
      gate = Recorder.new(root, "pull_request")
      gate.library_failure = true
      gate.build_controls
      assert_equal ["cc"], gate.commands.map(&:first)
      refute gate.gate_passed?
    end
  end

  def test_fixture_verdict
    refute VisionGate.fixture_rejected?(nil)
    refute VisionGate.fixture_rejected?({pass: false})
    [true, false].repeated_permutation(5) do |pass, imported, linked, library_error, symbol_error|
      problems = []
      problems << "links disallowed libraries: libvision.so" if library_error
      problems << "1 pcre2 imports" if symbol_error
      result = {pass: pass, counts: {"pcre2" => imported ? 1 : 0},
                libraries: linked ? ["/tmp/libvision.so"] : [],
                problems: problems}
      assert_equal (!pass && imported && linked && library_error && symbol_error), VisionGate.fixture_rejected?(result),
                   "the checker reports both the library and its import"
    end
  end

  def test_failed_build
    Dir.mktmpdir do |root|
      gate = Recorder.new(root, "pull_request")
      cell = VisionGate::Cell.new(*VisionGate::ALL_CELLS.first)
      cell.app_dir = cell.evidence_dir = root
      gate.stub(:step, [false, 1]) do
        File.write(File.join(root, "06-build.log"), "Warning: fixture\n")
        gate.build(cell)
      end
      assert_equal ["build failed"], cell.problems
      assert_equal "failed", cell.facts["build"]
      assert_equal 1, cell.facts["crystal_warnings"]
    end
  end
end
