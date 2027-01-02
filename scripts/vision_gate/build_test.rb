# frozen_string_literal: true

require "minitest/autorun"
require_relative "../vision_gate"

class VisionBuildTest < Minitest::Test
  # Capture the production build invocations at the process boundary.
  class Recorder < VisionGate::Gate
    attr_accessor :library_failure
    attr_reader :commands, :cache_dirs

    def initialize(root, event)
      super(out: root, work: root, amber: "amber", minecart: "minecart",
            crystal: "/fixture/crystal-alpha", event: event)
      @commands = []
      @cache_dirs = []
    end

    def record_summary
      @compiler_binary = @crystal
      @compiler_version = "fixture"
      @cells.each do |cell|
        cell.evidence_dir = File.join(@out, cell.name)
        FileUtils.mkdir_p(cell.evidence_dir)
      end
      stub(:capture, ["fixture", true]) { write_summary }
      File.readlines(File.join(@out, "summary.md")).grep(/^- Build:/)
    end

    def log(_line)
    end

    def step(dir, label, command, chdir:, env:)
      @commands << command
      @cache_dirs << env["CRYSTAL_CACHE_DIR"] if command.first == @crystal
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
        assert_equal ["- Build: `crystal-alpha build #{flags.join(" ")}` and no other flag, with #{VisionGate::Gate::SCRUBBED_ENV.join(", ")} unset\n"],
                     gate.record_summary, "summary records the selected command"
        gate.build_controls
        if event == "pull_request"
          assert_equal "cc", gate.commands[-2].first, "PR builds a tiny library"
          assert_equal ["build", *flags, "--link-flags"], gate.commands.last[1..3]
        else
          assert_equal ["build", *flags, "-Duse_pcre2"], gate.commands.last[1..-4], "control follows app mode"
        end
        expected_dirs = VisionGate::ALL_CELLS.map(&:first) + ["controls"]
        assert_equal expected_dirs.map { |name| File.join(root, "cache", name) }, gate.cache_dirs,
                     "each app and the control have an independent cache"
        refute gate.gate_passed?, "a failed control build must fail the gate"
      end
    end
  end

  # A gate that writes down when each build starts and ends.
  class Timeline < Recorder
    attr_reader :events, :list_of_messages
    attr_accessor :raising

    def log(line)
      (@list_of_messages ||= []) << line
    end

    def build(cell)
      note(cell.name)
    end

    def build_controls
      note("controls")
    end

    def note(name)
      (@events ||= Queue.new) << [:start, name]
      sleep 0.1
      @events << [:end, name]
      raise "stopped" if name == raising
    end
  end

  # Returns the names in the order they were started and the most builds that ran at
  # the same time after the first, and checks that the first one ran alone.
  def timeline(cell_count, jobs, raising: nil)
    gate = nil
    Dir.mktmpdir do |root|
      gate = Timeline.new(root, "pull_request")
      gate.instance_variable_set(:@cells, VisionGate::ALL_CELLS.first(cell_count).map { |args| VisionGate::Cell.new(*args) })
      gate.raising = raising
      gate.stub(:jobs, jobs) { gate.build_all }
    end
    events = Array.new(gate.events.size) { gate.events.pop }
    assert_equal events[0][1], events[1][1], "the first build ends before another starts"
    running = 0
    most = events.drop(2).map { |kind, _| running += kind == :start ? 1 : -1 }.max || 0
    [events.select { |kind, _| kind == :start }.map(&:last), most, gate]
  end

  def test_refuses_nonpositive_jobs
    %w[0 -1].each do |jobs|
      _, message = capture_io do
        error = assert_raises(SystemExit) { VisionGate.parse(%W[--amber a --minecart m --out o --jobs #{jobs}]) }
        assert_equal 1, error.status
      end
      assert_equal "--jobs must be at least 1, got #{jobs}\n", message
    end
  end

  def test_accepts_one_or_two_jobs
    [1, 2].each do |jobs|
      assert_equal jobs, VisionGate.parse(%W[--amber a --minecart m --out o --jobs #{jobs}])[:jobs]
    end
  end

  def test_logs_a_single_control_build
    started, _, gate = timeline(0, 1)
    assert_equal ["controls"], started
    assert_equal ["building 1 program"], gate.list_of_messages
    _, _, gate = timeline(1, 2)
    assert_equal ["building 2 programs: one alone, then 1 at a time"], gate.list_of_messages
  end

  def test_one_program_is_built_alone_before_the_others
    all = VisionGate::ALL_CELLS.map(&:first)
    [[0, 4], [1, 4], [all.size, 1], [all.size, 2], [all.size, 99]].each do |cell_count, jobs|
      started, most, = timeline(cell_count, jobs)
      assert_equal (all.first(cell_count) + ["controls"]).sort, started.sort, "each program is built once"
      assert_equal [jobs, cell_count].min, most, "#{cell_count} apps, #{jobs} jobs"
    end
  end

  def test_the_others_are_built_when_the_first_one_stops
    name = VisionGate::ALL_CELLS.first.first
    started, _, gate = timeline(2, 2, raising: name)
    assert_equal 3, started.size
    assert_equal [["build raised stopped"], []], gate.instance_variable_get(:@cells).map(&:problems)
    _, _, gate = timeline(0, 2, raising: "controls")
    assert_equal ["control build raised stopped"], gate.instance_variable_get(:@gate_problems)
  end

  def test_a_command_finds_its_cache_folder
    Dir.mktmpdir do |root|
      sqlite = File.join(root, "cache", "sqlite")
      # The first folder is new, the second is already there, the third is new beside it.
      { "first" => sqlite, "again" => sqlite, "beside" => File.join(root, "cache", "pg") }.each do |label, cache|
        ok, = cache_gate(root).step(root, label, ["sh", "-c", 'test "$CRYSTAL_CACHE_DIR" = "$1" && test -d "$1"', "probe", cache],
                                    chdir: root, env: { "CRYSTAL_CACHE_DIR" => cache })
        assert ok, "#{label}: #{File.read(File.join(root, "#{label}.log"))}"
      end
      cache_gate(root).step(root, "none", ["true"], chdir: root)
      assert_equal %w[again.log beside.log cache first.log none.log], Dir.children(root).sort,
                   "a command without a cache gets no folder"
    end
  end

  def test_a_command_does_not_start_when_its_cache_folder_cannot_be_made
    Dir.mktmpdir do |root|
      cache = File.join(root, "cache")
      File.write(cache, "a file in the folder's place")
      error = assert_raises(Errno::EEXIST) do
        cache_gate(root).step(root, "probe", ["touch", "started"], chdir: root, env: { "CRYSTAL_CACHE_DIR" => cache })
      end
      assert_equal "File exists @ dir_s_mkdir - #{cache}", error.message
      assert_equal %w[cache], Dir.children(root), "the command did not start"
    end
  end

  def cache_gate(root)
    VisionGate::Gate.new(out: root, work: root, amber: "amber", minecart: "minecart", crystal: "crystal-alpha")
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

  def test_failed_or_missing_fixture_cannot_be_inspected
    [false, true].repeated_permutation(3) do |cc, crystal, present|
      next if cc && crystal && present

      Dir.mktmpdir do |root|
        gate = Recorder.new(root, "pull_request")
        FileUtils.mkdir_p(File.join(root, "controls"))
        File.write(File.join(root, "controls", "fixture"), "old") if present
        calls = []
        record = lambda do |_, label, *|
          calls << label
          [label == "fixture-library" ? cc : crystal, 1]
        end
        gate.stub(:step, record) do
          VisionGate::Linkage.stub(:check, ->(*) { flunk "inspect only a successful build with a binary" }) do
            gate.build_controls
          end
        end
        assert_equal (cc ? %w[fixture-library fixture-build] : %w[fixture-library]), calls
        refute gate.gate_passed?
        gate.record_summary
        assert_includes File.read(File.join(root, "summary.md")), "did not build or strip (see controls/) -> NOT AS EXPECTED"
      end
    end
  end

  def test_exact_library_diagnostic
    ["not_libvision.so", "/tmp/libvision.so.1", "libvision.so.bak", ""].each do |name|
      result = {pass: false, counts: {"pcre2" => 1}, libraries: ["libvision.so"],
                problems: ["links disallowed libraries: #{name}", "1 pcre2 imports"]}
      refute VisionGate.fixture_rejected?(result), "require the exact library basename"
      result[:problems][0] = "links disallowed libraries: other.so, /tmp/libvision.so"
      assert VisionGate.fixture_rejected?(result)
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

  def test_count_and_diagnostic_are_independent
    values = [nil, 0, 1, 2, 11]
    values.product(values).each do |count, reported|
      problems = ["links disallowed libraries: libvision.so"]
      problems << "#{reported} pcre2 imports" unless reported.nil?
      result = {pass: false, counts: {"pcre2" => count}, libraries: ["libvision.so"], problems: problems}
      assert_equal (count == 1 && reported == 1), VisionGate.fixture_rejected?(result),
                   "count and diagnostic must each equal one: #{count.inspect}, #{reported.inspect}"
    end
  end

  def test_control_needs_rejection_and_a_positive_import_count
    ["release", "pull_request"].each do |event|
      [false, true].product([0, 1, 2, 11]).each do |pass, count|
        Dir.mktmpdir do |root|
          gate = Recorder.new(root, event)
          result = {pass: pass, counts: {"pcre2" => count}}
          if event == "pull_request"
            FileUtils.mkdir_p(File.join(root, "controls"))
            File.write(File.join(root, "controls", "fixture"), "fixture")
            result[:libraries] = ["libvision.so"]
            result[:problems] = ["links disallowed libraries: libvision.so", "#{count} pcre2 imports"]
          end
          gate.stub(:step, [true, 1]) do
            VisionGate::Linkage.stub(:check, result) { gate.build_controls }
          end
          valid_count = event == "pull_request" ? count == 1 : count.positive?
          assert_equal (!pass && valid_count), gate.gate_passed?,
                       "control requires both rejection and PCRE2 imports: #{event}, pass=#{pass}, count=#{count}"
        end
      end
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
