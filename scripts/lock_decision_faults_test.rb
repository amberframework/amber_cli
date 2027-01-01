#!/usr/bin/ruby
# frozen_string_literal: true

# ruby scripts/lock_decision_faults_test.rb
#
# Runs the whole fault program with a stand-in for the compiler. The stand-in builds a
# program that writes a test report the way Crystal does, for each copy in the source it
# was given. So these tests show what the fault program makes of a report, in seconds.
# That the proofs notice a changed value is shown by the fault program itself.
require 'fileutils'
require 'json'
require 'minitest/autorun'
require 'open3'
require 'rbconfig'
require 'tmpdir'

class LockDecisionFaultsTest < Minitest::Test
  PROGRAM = File.expand_path('lock_decision_faults.rb', __dir__)
  # Two faults, in one batch. The first is Fault001, the second Fault002.
  FIRST = 'lock_decision.cr, read differently: without \x{fffe}'
  SECOND = 'lock_decision.cr, read differently: without \x{ffff}'
  ONLY = 'without \x{fff'
  # The smallest and the largest character of each range that XML 1.0 allows, and their
  # neighbors. Ruby has no character between U+D7FF and U+E000.
  EDGES = [0x00, 0x01, 0x08, 0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x0e, 0x1f, 0x20, 0x7f, 0x80, 0xd7ff,
           0xe000, 0xfffd, 0xfffe, 0xffff, 0x10000, 0x10ffff].map { |point| [point].pack('U') }.freeze

  COMPILER = <<~'RUBY'
    source, program = ARGV.values_at(2, 4)
    here = __dir__
    modules = File.binread(source).scan(/^module (Fault\d+)$/).flatten
    if modules.any? { |name| File.exist?(File.join(here, "#{name}.does-not-compile")) }
      puts 'Error: undefined method'
      exit 1
    end
    File.write(program, "#!#{RbConfig.ruby}\nMODULES = #{modules.inspect}\nHERE = #{here.inspect}\n" + File.read(File.join(here, 'program.rb')))
    File.chmod(0o755, program)
  RUBY

  # As in Crystal's JUnitFormatter: one <testcase> for each example, and the message of
  # a failure as it is.
  WRITES_A_REPORT = <<~'RUBY'
    require 'fileutils'
    require 'json'
    cases = MODULES.map do |name|
      path = File.join(HERE, "#{name}.report")
      next File.binread(path) if File.exist?(path)
      message = name < 'Fault900' ? '<failure message="expected 1, got 2"></failure>' : ''
      %(<testcase name="#{name}::one">#{message}</testcase><testcase name="#{name}::two"/>)
    end
    exit 1 if cases.include?('no report')
    folder = ARGV.first.delete_prefix('--junit_output=')
    FileUtils.mkdir_p(folder)
    File.binwrite(File.join(folder, 'output.xml'), %(<?xml version="1.0"?>\n<testsuite>\n#{cases.join("\n").b}\n</testsuite>))
  RUBY

  def setup
    @folder = Dir.mktmpdir
    @environment = {}
    File.write(File.join(@folder, 'compiler.rb'), COMPILER)
    File.write(File.join(@folder, 'program.rb'), WRITES_A_REPORT)
    File.write(File.join(@folder, 'crystal-alpha'), "#!/bin/sh\nexec '#{RbConfig.ruby}' -rrbconfig '#{@folder}/compiler.rb' \"$@\"\n")
    File.chmod(0o755, File.join(@folder, 'crystal-alpha'))
  end

  def teardown
    FileUtils.remove_entry(@folder)
  end

  def test_plain_failures_are_caught
    assert_run 0, 'caught   ' + FIRST + ': "one"', 'caught   ' + SECOND + ': "one"',
               summary: '2 faults, 2 caught, 0 unproved, 4 builds'
  end

  def test_a_failure_may_quote_u_fffe
    fails_with "path: a\u{fffe}b"
    assert_both_caught
  end

  def test_a_failure_may_quote_a_control_character
    fails_with "path: a\u{1}b"
    assert_both_caught
  end

  def test_a_failure_may_quote_a_byte_that_is_no_character
    fails_with "path: a\xffb".b
    assert_both_caught
  end

  def test_a_failure_may_quote_each_character_at_an_edge_of_what_xml_allows
    fails_with EDGES.join
    assert_both_caught
  end

  def test_it_reads_the_source_and_the_report_as_utf_8_where_the_locale_is_c
    fails_with "path: z\u{e9}bra \u{fffe}"
    @environment = { 'LC_ALL' => 'C', 'LANG' => nil, 'LC_CTYPE' => nil, 'RUBYOPT' => nil }
    assert_both_caught
  end

  # Crystal spells a control character out in a name, but leaves U+FFFE and U+FFFF.
  def test_two_examples_that_differ_only_in_such_a_character_stay_two
    report_of 'Fault001', %(<testcase name="Fault001::a\u{fffe}"><failure/></testcase><testcase name="Fault001::a\u{ffff}"><failure/></testcase>)
    assert_run 0, 'caught   ' + FIRST + ': "a\u{fffe}" and 1 more', 'caught   ' + SECOND + ': "one"',
               summary: '2 faults, 2 caught, 0 unproved, 4 builds'
  end

  def test_an_exception_beside_such_a_character_is_still_no_failure
    report_of 'Fault001', %(<testcase name="Fault001::one"><error message="a\u{fffe}"/></testcase><testcase name="Fault001::two"/>)
    assert_run 1, "UNPROVED #{FIRST}: only exceptions: one", 'caught   ' + SECOND + ': "one"',
               summary: '2 faults, 1 caught, 1 unproved, 4 builds'
  end

  def test_a_broken_report_is_unproved_and_the_next_fault_still_runs
    report_of 'Fault001', '<testcase name="Fault001::one"><failure></testcase>'
    assert_run 1, /^UNPROVED #{Regexp.escape(FIRST)}: its test report cannot be read: .*failure/i, 'caught   ' + SECOND + ': "one"',
               summary: '2 faults, 1 caught, 1 unproved, 6 builds'
  end

  def test_an_example_of_no_copy_is_unproved_and_the_next_fault_still_runs
    report_of 'Fault001', '<testcase name="one"/>'
    assert_run 1, "UNPROVED #{FIRST}: its test report names an example of no copy: \"one\"", 'caught   ' + SECOND + ': "one"',
               summary: '2 faults, 1 caught, 1 unproved, 6 builds'
  end

  def test_a_program_without_a_report_is_unproved_and_the_next_fault_still_runs
    report_of 'Fault001', 'no report'
    assert_run 1, "UNPROVED #{FIRST}: the program ended without a test report", 'caught   ' + SECOND + ': "one"',
               summary: '2 faults, 1 caught, 1 unproved, 6 builds'
  end

  def test_a_copy_that_does_not_compile_is_unproved_and_the_next_fault_still_runs
    FileUtils.touch(File.join(@folder, 'Fault001.does-not-compile'))
    assert_run 1, "UNPROVED #{FIRST}: the copy does not compile", 'caught   ' + SECOND + ': "one"',
               summary: '2 faults, 1 caught, 1 unproved, 6 builds'
  end

  def test_the_run_ends_when_the_report_of_the_unchanged_source_is_broken
    report_of 'Fault900', '<testcase name="Fault900::one"><failure></testcase>'
    words, status = run_program
    assert_equal 1, status.exitstatus, words
    assert_match(/^unchanged spec\/lock_decision_spec\.cr has no results: its test report cannot be read: /, words)
    refute_includes words, 'caught'
  end

  private

  def fails_with(message)
    report_of 'Fault001', '<testcase name="Fault001::one"><failure message="'.b + message.b + '"></failure></testcase><testcase name="Fault001::two"/>'.b
  end

  def report_of(name, cases)
    File.binwrite(File.join(@folder, "#{name}.report"), cases)
  end

  def assert_both_caught
    assert_run 0, 'caught   ' + FIRST + ': "one"', 'caught   ' + SECOND + ': "one"',
               summary: '2 faults, 2 caught, 0 unproved, 4 builds'
  end

  def assert_run(exit_status, *lines, summary:)
    words, status = run_program
    lines.each { |line| line.is_a?(Regexp) ? assert_match(line, words) : assert_includes(words.lines(chomp: true), line) }
    assert_match(/^#{summary}, \d+ s$/, words)
    assert_equal exit_status, status.exitstatus, words
  end

  def run_program
    Open3.capture2e(@environment.merge('PATH' => "#{@folder}:#{ENV.fetch('PATH')}"), RbConfig.ruby, PROGRAM, '--jobs', '1', '--only', ONLY)
  end
end
