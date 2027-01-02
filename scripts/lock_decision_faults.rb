#!/usr/bin/env ruby
# frozen_string_literal: true

# Shows that the proofs of the lock decision, of the Git wait and of a native app's
# `make verify-lock` notice a wrong value.
#
# It reads the values from the source: every pin of every release, every limit, length,
# count and member of a list. It changes one value at a time in a copy of the real
# source, runs the proof that belongs to it, and requires a named example to fail on
# its comparison. An example that ends with an exception, a copy that does not compile,
# or a test report that cannot be read proves nothing and is listed as unproved.
#
# Each copy stands in a module of its own with its own proof, so that one build tests
# many copies. The unchanged source runs first and has to pass.
#
# Usage: ruby scripts/lock_decision_faults.rb [--batch N] [--jobs N] [--only TEXT]... [--list]
require "etc"
require "fileutils"
require "open3"
require "optparse"
require "rexml/document"
require "tmpdir"

# The source, the cases and the reports are UTF-8, also where the locale is C.
Encoding.default_external = Encoding::UTF_8

class LockDecisionFaults
  Fault = Struct.new(:name, :proof, :changed_file, :text, :number) do
    def module_name
      format("Fault%03d", number)
    end
  end
  Result = Struct.new(:failures, :errors, :number_of_examples)

  # Why a batch has no results. *details* are the compiler's own words.
  class NoResults < StandardError
    attr_reader :details

    def initialize(reason, details = reason)
      super(reason)
      @details = details
    end
  end

  # What XML 1.0 does not allow in a document, not even escaped.
  FORBIDDEN_IN_XML = /[^\t\n\r\u{20}-\u{d7ff}\u{e000}-\u{fffd}\u{10000}-\u{10ffff}]/

  ROOT = File.expand_path("..", __dir__)
  # Each proof with the files it is about, in the order the compiler needs them. A file
  # that stands in more than one list is changed for the first proof that has it, unless
  # the fault names another.
  PROOFS = {
    "spec/lock_decision_spec.cr" => %w[src/amber_cli/amber_release.cr src/amber_cli/lock_decision.cr src/amber_cli/pinned_releases.cr],
    "spec/git_wait_spec.cr" => %w[src/amber_cli/git/run_git.cr],
    "spec/generators/native_lock_check_spec.cr" => %w[
      src/amber_cli/native/naming.cr src/amber_cli/native/capability_manifest.cr src/amber_cli/native/apple_shell_generator.cr
      src/amber_cli/generators/yaml_scalar.cr src/amber_cli/amber_release.cr src/amber_cli/lock_decision.cr
      src/amber_cli/pinned_releases.cr src/amber_cli/generators/native_app.cr
    ]
  }.freeze
  NATIVE_PROOF = PROOFS.keys.last
  # What the files and the proofs take from outside.
  LIBRARIES = %w[spec yaml file_utils set asset_pipeline/ui].freeze
  RELEASE_ROW = /^    PinnedRelease\.new\("([^"]+)", "([^"]+)", (\w+)::VERSION, .*?:(commit|version)\),\n/

  def initialize(arguments)
    @batch = 12
    @jobs = 2
    @only = []
    OptionParser.new do |options|
      options.on("--batch N", Integer) { |number| @batch = number }
      options.on("--jobs N", Integer) { |number| @jobs = number }
      options.on("--only TEXT") { |text| @only << text }
      options.on("--list") { @list = true }
    end.parse!(arguments)
    @sources = PROOFS.values.flatten.uniq.to_h { |path| [path, File.read(File.join(ROOT, path))] }
    @builds = 0
    @lock = Mutex.new
  end

  def perform
    started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    list_of_faults = find_faults
    list_of_faults.select! { |fault| @only.any? { |text| fault.name.include?(text) } } unless @only.empty?
    list_of_faults.each.with_index(1) { |fault, number| fault.number = number }
    if @list
      list_of_faults.each { |fault| puts fault.name }
      puts "#{list_of_faults.size} faults"
      return true
    end

    # Each batch stands where its proof stands, so the proof finds scripts/ from there.
    # The native app reads lock_decision.cr from the folder above its own file.
    @folder = Dir.mktmpdir("lock-decision-faults-")
    FileUtils.mkdir_p(File.join(@folder, "spec", "generators"))
    FileUtils.cp(File.join(ROOT, "src/amber_cli/lock_decision.cr"), File.join(@folder, "spec"))
    FileUtils.mkdir_p(File.join(@folder, "scripts"))
    %w[pinned_releases.yml pinned_releases.lock.yml].each { |name| FileUtils.cp(File.join(ROOT, "scripts", name), File.join(@folder, "scripts")) }

    intact = PROOFS.keys.each_with_index.map { |proof, index| Fault.new("unchanged #{proof}", proof, nil, nil, 900 + index) }
    @intact = {}
    intact.each do |copy|
      begin
        @intact.merge!(run_batch([copy], "unchanged"))
      rescue NoResults => reason
        abort "#{copy.name} has no results: #{reason.message}\n#{reason.details}"
      end
      result = @intact.fetch(copy.module_name)
      unless result.failures.empty? && result.errors.empty? && result.number_of_examples.positive?
        abort "#{copy.name} fails: #{(result.failures + result.errors).join('; ')}"
      end
      puts "ok       #{copy.name}: #{result.number_of_examples} examples pass"
    end
    @examples = intact.to_h { |copy| [copy.proof, @intact.fetch(copy.module_name).number_of_examples] }

    unproved = run_all(list_of_faults)
    seconds = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at).round
    puts "#{list_of_faults.size} faults, #{list_of_faults.size - unproved.size} caught, #{unproved.size} unproved, #{@builds} builds, #{seconds} s"
    unproved.each { |name| puts "UNPROVED #{name}" }
    unproved.empty?
  ensure
    FileUtils.remove_entry(@folder) if @folder
  end

  private

  def run_all(list_of_faults)
    unproved = []
    queue = Queue.new
    list_of_faults.group_by(&:proof).each_value { |group| group.each_slice(@batch) { |batch| queue << batch } }
    workers = Array.new(@jobs) do |worker|
      Thread.new do
        number = 0
        while (batch = take(queue))
          results = results_of(batch, "worker#{worker}-#{number += 1}")
          @lock.synchronize { batch.each { |fault| report(fault, results[fault.module_name], unproved) } }
        end
      end
    end
    workers.each(&:join)
    unproved
  end

  def take(queue)
    queue.pop(true)
  rescue ThreadError
    nil
  end

  # The result of each copy, or the reason why it has none. One copy can take the whole
  # batch with it, when it does not compile or spoils the report. Each runs alone then.
  def results_of(batch, name)
    run_batch(batch, name)
  rescue NoResults => reason
    return { batch.first.module_name => reason } if batch.size == 1

    batch.each.with_index(1).reduce({}) { |all, (fault, number)| all.merge(results_of([fault], "#{name}-#{number}")) }
  end

  def report(fault, result, unproved)
    if result.is_a?(NoResults)
      puts "UNPROVED #{fault.name}: #{result.message}"
    elsif result.number_of_examples != @examples.fetch(fault.proof)
      puts "UNPROVED #{fault.name}: #{result.number_of_examples} of #{@examples.fetch(fault.proof)} examples ran"
    elsif result.failures.empty?
      puts "UNPROVED #{fault.name}: #{result.errors.empty? ? 'every example passes' : "only exceptions: #{result.errors.join('; ')}"}"
    else
      others = result.failures.size + result.errors.size - 1
      puts "caught   #{fault.name}: \"#{result.failures.first}\"#{" and #{others} more" if others.positive?}"
      return
    end
    unproved << fault.name
  end

  # Builds the copies as one program and runs it. Answers the result of each copy.
  def run_batch(batch, name)
    source_path = File.join(@folder, File.dirname(batch.first.proof), "#{name}.cr")
    program_path = File.join(@folder, name)
    File.write(source_path, LIBRARIES.map { |library| %(require "#{library}"\n) }.join + "\n" + batch.map { |fault| copy_of(fault) }.join("\n"))
    @lock.synchronize { @builds += 1 }
    words, status = Open3.capture2e("crystal-alpha", "build", "--no-debug", source_path, "-o", program_path, chdir: ROOT)
    raise NoResults.new("the copy does not compile", words) unless status.success?

    report_folder = File.join(@folder, "#{name}-report")
    # Each proven wait has a scheduler of its own. Twelve copies open more than macOS's usual 256 files.
    Open3.capture2e(program_path, "--junit_output=#{report_folder}", rlimit_nofile: 1024)
    report_path = File.join(report_folder, "output.xml")
    raise NoResults, "the program ended without a test report" unless File.file?(report_path)

    results = batch.to_h { |fault| [fault.module_name, Result.new([], [], 0)] }
    read_report(report_path, results)
    results
  ensure
    FileUtils.rm_rf([source_path, program_path, report_folder].compact)
  end

  def read_report(path, results)
    report = REXML::Document.new(without_forbidden_characters(File.read(path)))
    raise NoResults, "its test report is empty" unless report.root

    report.each_element("//testcase") do |example|
      module_name, short_name = example.attributes["name"].to_s.match(/\A(Fault\d+)::(.*)\z/m)&.captures
      result = results[module_name] or raise NoResults, "its test report names an example of no copy: #{example.attributes['name'].inspect}"
      result.number_of_examples += 1
      result.failures << short_name if example.elements["failure"]
      result.errors << short_name if example.elements["error"]
    end
  rescue RuntimeError => error # REXML::ParseException is one, and REXML's own limits raise it too.
    raise NoResults, "its test report cannot be read: #{error.message.lines.first.strip[0, 200]}"
  end

  # A failed example quotes its case, and a case may hold U+FFFE, a control character or
  # a broken byte. Crystal writes them into the report as they are. Each is spelled out
  # here, so that two texts that differ only there stay different.
  def without_forbidden_characters(text)
    text.scrub { |bytes| bytes.unpack("C*").map { |byte| format("\\x{%02x}", byte) }.join }
        .gsub(FORBIDDEN_IN_XML) { |character| format("\\u{%04x}", character.ord) }
  end

  def copy_of(fault)
    files = PROOFS.fetch(fault.proof).map { |path| path == fault.changed_file ? fault.text : @sources.fetch(path) }
    # An example is found again by the module in its name. A group named by a type has
    # it already, and one named in words gets it here.
    files << File.read(File.join(ROOT, fault.proof)).gsub(/^describe "/, %(describe "#{fault.module_name}::))
    "module #{fault.module_name}\n#{files.map { |text| without_requires(text) }.join("\n")}\nend\n"
  end

  # Only the head of a file requires others. A later line like that belongs to a text,
  # such as a file of a generated app.
  def without_requires(text)
    head_ends_at = text.index(/^(?:module|describe|class|private|struct|enum|def|[A-Z])\b/) || text.size
    text[0...head_ends_at].gsub(/^require .*\n/, "") + text[head_ends_at..]
  end

  # --- Where the values are ---

  def find_faults
    @faults = []
    find_pins
    find_databases
    find_lock_values
    find_git_values
    find_native_values
    @faults
  end

  def find_pins
    path = "src/amber_cli/pinned_releases.cr"
    rows = @sources.fetch(path).to_enum(:scan, RELEASE_ROW).map { Regexp.last_match }
    abort "#{path} has no release" if rows.empty?

    rows.each do |row|
      shard_name, display_name, module_name, pin = row.captures
      change(path, "#{shard_name}: shard name", row.begin(1)...row.end(1), "#{shard_name}x")
      change(path, "#{shard_name}: display name", row.begin(2)...row.end(2), "#{display_name}x")
      change(path, "#{shard_name}: kind of pin", row.begin(4)...row.end(4), pin == "commit" ? "version" : "commit")
      leave_out(path, shard_name, row.begin(0)...row.end(0))

      file = [path, "src/amber_cli/amber_release.cr"].find { |candidate| @sources.fetch(candidate).include?("module #{module_name}\n") }
      start = @sources.fetch(file).index("module #{module_name}\n")
      %w[VERSION COMMIT TREE CHECKSUM].each do |field|
        value = @sources.fetch(file).match(/#{field} += "([^"]+)"/, start)
        change(file, "#{shard_name}: #{field.downcase}", value.begin(1)...value.end(1), other_last_character(value[1]))
      end
    end
  end

  # A list that loses its only release still has to say what it lists.
  def leave_out(path, shard_name, row)
    text = @sources.fetch(path)
    name = "#{shard_name}: left out of its list"
    if text[0...row.begin].end_with?("[\n") && text[row.end..].start_with?("  ]")
      change(path, name, row.begin - 2...row.end + 3, "[] of PinnedRelease")
    else
      change(path, name, row, "")
    end
  end

  def find_databases
    path = "src/amber_cli/pinned_releases.cr"
    in_each(path, /^    when (.*?) then/) do |line, start|
      line.to_enum(:scan, /"(\w+)"/).each do
        name = Regexp.last_match
        change(path, "database #{name[1]}", start + name.begin(1)...start + name.end(1), "#{name[1]}x")
      end
    end
    text = @sources.fetch(path)
    both = text.match(/LIST_OF_WEB_PINNED_RELEASES \+ LIST_OF_MYSQL_PINNED_RELEASES/)
    change(path, "a MySQL app: without crystal-mysql", both.begin(0)...both.end(0), "LIST_OF_WEB_PINNED_RELEASES")
    change(path, "a MySQL app: without Gemma", both.begin(0)...both.end(0), "LIST_OF_PINNED_RELEASES + LIST_OF_MYSQL_PINNED_RELEASES")
  end

  # What a native app's `make verify-lock` holds, and where it builds its check.
  def find_native_values
    path = "src/amber_cli/pinned_releases.cr"
    each_match(path, /LIST_OF_OPTIONAL_NATIVE_RELEASES = (LIST_OF_MYSQL_PINNED_RELEASES \+ )\[/) do |match|
      change(path, "a native app: without crystal-mysql", match.begin(1)...match.end(1), "")
    end
    each_match(path, /module BoehmGcRelease\n    VERSION += "([^"]+)"\n    SHA256 += "([^"]+)"/) do |match|
      { "version" => 1, "checksum" => 2 }.each do |name, group|
        change(path, "Boehm GC: #{name}", match.begin(group)...match.end(group), other_last_character(match[group]), NATIVE_PROOF)
      end
    end
    path = "src/amber_cli/generators/native_app.cr"
    each_match(path, /^LOCK_CHECK := (build\/macos)\/verify_lock/) { |match| change(path, "the check's path: absolute", match.begin(1)...match.end(1), "$(BUILD_DIR)") }
    each_match(path, /@mkdir -p (build\/macos)$/) { |match| change(path, "the check's folder: absolute", match.begin(1)...match.end(1), "$(BUILD_DIR)") }
    each_match(path, /"OPTIONAL_RELEASES", AmberCLI::(LIST_OF_OPTIONAL_NATIVE_RELEASES)/) do |match|
      change(path, "releases held when present: crystal-mysql alone", match.begin(1)...match.end(1), "LIST_OF_MYSQL_PINNED_RELEASES")
    end
  end

  # Each part of the rule about a value that YAML reads differently.
  def find_read_differently
    path = "src/amber_cli/lock_decision.cr"
    each_match(path, /READ_DIFFERENTLY = \/(.*)\/$/) do |match|
      start = match.begin(1)
      part = lambda do |name, text, other|
        offset = match[1].index(text) or abort "#{path}: READ_DIFFERENTLY has no #{text}"
        change(path, "read differently: #{name}", start + offset...start + offset + text.size, other)
      end
      marks = match[1][/\A\\A\[(.*?[^\\])\]\|/, 1] or abort "#{path}: READ_DIFFERENTLY has no list of first marks"
      marks.scan(/\\.|./).each { |mark| part.call("without #{mark} at the start", "[#{marks}]", "[#{marks.sub(mark) { '' }}]") }
      part.call("without - at the start", "[-?](", "[?](")
      part.call("without ? at the start", "[-?](", "[-](")
      part.call("a lone - or ? accepted", '(?: |\\z)', " ")
      part.call("without a colon and a space", "|: |", "|")
      part.call("without a colon at the end", "|:\\z", "")
      part.call("without a comment", "| #|", "|")
      %w[\\x{80}-\\x{9f} \\x{2028} \\x{2029} \\x{fffe} \\x{ffff}].each { |point| part.call("without #{point}", point, "") }
    end
  end

  def find_lock_values
    find_read_differently
    path = "src/amber_cli/lock_decision.cr"
    # Lengths of checksums, and the longest quotation.
    each_match(path, /\[0-9a-f\]\{(\d+)\}/) { |match| one_up_and_down(path, match, 1, "hex digits") }
    each_match(path, /LONGEST_QUOTE = (\d+)/) { |match| one_up_and_down(path, match, 1, "longest quotation") }
    # Texts that stand in a lock.
    each_match(path, /(\w+) += "([^"]+)"$/) { |match| change(path, "#{match[1]}", match.begin(2)...match.end(2), "#{match[2]}x") }
    each_match(path, /(?:"|\{)(sha256-v2|git-tree|\+git\.commit)(?=[:.])/) { |match| change_on_line(path, match, 1, "#{match[1]}x") }
    each_match(path, /(?:\?:|\||\\A)(sha256-v2|sha256|git-tree):\[/) { |match| change_on_line(path, match, 1, "#{match[1]}x") }
    each_match(path, /version\}(\+git\.commit\.)/) { |match| change_on_line(path, match, 1, "+git.commitx.") }
    # The indentation of an entry and of a field, and the marks of an override.
    each_match(path, /(ENTRY_LINE|FIELD_LINE) += \/\\A( +)/) do |match|
      change(path, "#{match[1]}: one space more", match.begin(2)...match.end(2), "#{match[2]} ")
      change(path, "#{match[1]}: one space fewer", match.begin(2)...match.end(2), match[2][1..])
    end
    each_match(path, /\(\?: # (Overridden)\)\?/) { |match| change_on_line(path, match, 1, "overridden") }
    each_match(path, /# (NOTICE): This/) { |match| change_on_line(path, match, 1, "Notice") }
    # Members of a list.
    each_match(path, /SOURCE_KEYS += \{(.*)\}/) do |match|
      members = match[1].scan(/"\w+"/)
      members.each { |member| change(path, "SOURCE_KEYS: without #{member}", match.begin(1)...match.end(1), (members - [member]).join(", ")) }
    end
    # Who may leave a checksum out, and who may keep an earlier one.
    each_match(path, /elsif (pinned) \|\| (list_of_sources != \["path"\])/) do |match|
      whole = match.begin(1)...match.end(2)
      change(path, "a missing checksum: refused for a local folder too", whole, "true")
      change(path, "a missing checksum: accepted for every release we do not pin", whole, match[1])
      change(path, "a missing checksum: accepted for a local folder that we pin", whole, match[2])
      change(path, "a missing checksum: accepted beside a second source", whole, %(#{match[1]} || !list_of_sources.includes?("path")))
      %w[git hg fossil].each { |key| change(path, "a missing checksum: accepted for #{key} too", whole, %(#{match[1]} || !{["path"], ["#{key}"]}.includes?(list_of_sources))) }
    end
    each_match(path, /(!pinned && )(EARLIER_CHECKSUM\.matches\?\(checksum\))/) do |match|
      change(path, "an earlier checksum: accepted for a release we pin", match.begin(1)...match.end(1), "")
      change(path, "an earlier checksum: refused for every release", match.begin(0)...match.end(0), "false")
    end
    each_match(path, /\(@required \+ @optional\)(?=\.any)/) do |match|
      change(path, "releases we pin: without the required", match.begin(0)...match.end(0), "@optional")
      change(path, "releases we pin: without the optional", match.begin(0)...match.end(0), "@required")
    end
    each_match(path, /\{(release\.checksum), ("git-tree:\#\{release\.tree\}")\}\.includes/) do |match|
      change(path, "accepted checksums: without the recorded one", match.begin(1)...match.end(2), match[2])
      change(path, "accepted checksums: without the Git tree", match.begin(1)...match.end(2), match[1])
    end
    each_match(path, /accepted_versions << version unless release\.pinned_by_commit/) do |match|
      change(path, "accepted versions: the bare one never", match.begin(0)...match.end(0), "")
      change(path, "accepted versions: the bare one always", match.begin(0)...match.end(0), "accepted_versions << version")
    end
    each_match(path, /\(@required \+ @optional\)(?=\.each)/) do |match|
      change(path, "releases to check: without the required", match.begin(0)...match.end(0), "@optional")
      change(path, "releases to check: without the optional", match.begin(0)...match.end(0), "@required")
    end
    each_match(path, /\[VERSION_HEADING, SHARDS_HEADING\]/) do |match|
      change(path, "headings: without the version", match.begin(0)...match.end(0), "[SHARDS_HEADING]")
      change(path, "headings: without the shards", match.begin(0)...match.end(0), "[VERSION_HEADING]")
    end
    each_match(path, /shard_name == "(amber)"/) { |match| change_on_line(path, match, 1, "amberx") }
    each_match(path, /^        !(windows)\?/) do |match|
      change(path, "platforms that compare values: macOS alone differs", match.begin(0)...match.end(0), "        !mac_os?")
      change(path, "platforms that compare values: Linux alone differs", match.begin(0)...match.end(0), "        !linux?")
    end
    counts_and_comparisons(path, @sources.fetch(path).index("def perform")...@sources.fetch(path).size)
  end

  def find_git_values
    path = "src/amber_cli/git/run_git.cr"
    each_match(path, /^    ([A-Z_]+) += ([\d_]+?)(?=\.(?:milli)?seconds$|_u\d+$)/) do |match|
      value = match[2].delete("_").to_i
      [value + 1, value - 1].each { |other| change(path, "#{match[1]}: #{other} for #{value}", match.begin(2)...match.end(2), other.to_s) }
    end
    each_match(path, /(NONE|EPERM|ESRCH|else) +(?:then )? *AfterKill::(\w+)/) do |match|
      other = match[2] == "Wait" ? "Report" : "Wait"
      change(path, "after a kill, #{match[1]}: #{other} for #{match[2]}", match.begin(2)...match.end(2), other)
    end
    each_match(path, /\? Leftover::(\w+) : Leftover::(\w+)$/) do |match|
      change(path, "what is left: the two answers about open output exchanged", match.begin(1)...match.end(2), "#{match[2]} : Leftover::#{match[1]}")
    end
    each_match(path, /in \.(\w+)\? +then (" and [^"]+")$/) do |match|
      change(path, "the words about #{match[1]}: none", match.begin(2)...match.end(2), '""')
    end
    each_match(path, /^      (is_group_alive = ask_group\.call)\n      (open_streams = count_open_streams\.call)$/) do |match|
      change(path, "the look at the output before the question to the group", match.begin(1)...match.end(2), "#{match[2]}\n      #{match[1]}")
    end
    each_match(path, /^      (!has_ended && )turns/) do |match|
      change(path, "another turn for the readers after the end", match.begin(1)...match.end(1), "")
    end
    each_match(path, /answer == Errno::(NONE)$/) do |match|
      %w[EPERM ESRCH].each { |other| change(path, "the group lives on #{other}", match.begin(1)...match.end(1), "NONE || answer == Errno::#{other}") }
    end
    find_wait_steps(path)
    text = @sources.fetch(path)
    counts_and_comparisons(path, text.index("def self.next_step_for_streams")...text.index("# *git_command* is the Git program"))
  end

  # What the two waits do with the single decisions: when they read the time, what they
  # send to the group, and what they take from an arrival.
  def find_wait_steps(path)
    each_match(path, /is_kill = (RunGit\.kill_again\?\(now - killed_at\))$/) do |match|
      change(path, "the repeated KILL: never", match.begin(1)...match.end(1), "false")
      change(path, "the repeated KILL: also long after the last", match.begin(1)...match.end(1), "true")
    end
    each_match(path, /^ +(killed_at = now if is_kill)$/) { |match| change(path, "the repeated KILL: its time not kept", match.begin(1)...match.end(1), "") }
    each_match(path, /^ +(false) # An empty group/) do |match|
      change(path, "an empty group: asked again", match.begin(1)...match.end(1), "RunGit.group_alive?(signal_group.call(false))")
    end
    { "the output" => /is_group_alive, open_streams = RunGit\.look_at/, "Git itself" => /is_collected = RunGit\.take_arrivals/ }.each do |name, look|
      each_match(path, /^ +(elapsed = clock\.call - started_at)\n +(#{look}.*)$/) do |match|
        change(path, "#{name}: the time read after the look", match.begin(1)...match.end(2), "#{match[2]}\n        #{match[1]}")
      end
    end
    { "within a look" => /take_arrivals\(stream_ends.*\n.*\n/, "in the pause" => /when error = stream_ends\.receive\n.*\n/ }.each do |name, place|
      each_match(path, /#{place} +(first_error \|\|= error)$/) { |match| change(path, "a reader's error #{name}: forgotten", match.begin(1)...match.end(1), "") }
    end
    each_match(path, /\{ \|answer\| (!answer\.nil\?) \}/) { |match| change(path, "the word about the limit within a look: taken for Git's end", match.begin(1)...match.end(1), "true") }
    each_match(path, /is_collected = true( if answer)$/) { |match| change(path, "the word about the limit in the pause: taken for Git's end", match.begin(1)...match.end(1), "") }
  end

  # Every number that is compared, one up and one down, and every comparison itself.
  def counts_and_comparisons(path, range)
    each_match(path, /(==|!=|>=|<=|>|<) (\d+|[A-Z_]{4,})\b/) do |match|
      next unless range.cover?(match.begin(0))

      one_up_and_down(path, match, 2, "a count") if match[2].match?(/\d/)
      other = { "==" => "!=", "!=" => "==", ">" => ">=", ">=" => ">", "<" => "<=", "<=" => "<" }.fetch(match[1])
      change_on_line(path, match, 1, other)
    end
  end

  def one_up_and_down(path, match, group, what)
    value = match[group].to_i
    [value + 1, value - 1].each do |other|
      next if other.negative?

      change(path, "#{what}: #{other} for #{value} (line #{line_of(path, match)})", match.begin(group)...match.end(group), other.to_s)
    end
  end

  def change_on_line(path, match, group, text)
    change(path, "#{text} for #{match[group]} (line #{line_of(path, match)})", match.begin(group)...match.end(group), text)
  end

  def each_match(path, pattern)
    matches = @sources.fetch(path).to_enum(:scan, pattern).map { Regexp.last_match }
    abort "#{path} has nothing like #{pattern.inspect}, so this program has to learn where the value went" if matches.empty?
    matches.each do |match|
      line_start = @sources.fetch(path).rindex("\n", match.begin(0)) || 0
      yield match unless @sources.fetch(path)[line_start..match.begin(0)].match?(/\A\n? *#/)
    end
  end

  def in_each(path, pattern)
    each_match(path, pattern) { |match| yield match[1], match.begin(1) }
  end

  def line_of(path, match)
    @sources.fetch(path)[0...match.begin(0)].count("\n") + 1
  end

  def other_last_character(value)
    value[0...-1] + (value.end_with?("0") ? "1" : "0")
  end

  def change(path, name, range, text, proof = PROOFS.find { |_, files| files.include?(path) }.first)
    copy = @sources.fetch(path).dup
    copy[range] = text
    @faults << Fault.new("#{File.basename(path)}, #{name}", proof, path, copy)
  end
end

exit(LockDecisionFaults.new(ARGV).perform ? 0 : 1) if $PROGRAM_NAME == __FILE__
