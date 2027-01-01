require "spec"
require "./page"
require "./report"

private def example_pair(key : String) : Comparison::Pair
  Comparison.inventory.find { |pair| pair.key == key } || raise "Missing fixture #{key}"
end

private def observed(pair : Comparison::Pair, tool : String) : Comparison::Result
  quiet = [] of Comparison::Finding
  reports = Comparison::COMMANDS.to_h do |command|
    findings = command == tool ? [Comparison::Finding.new(pair.at.first, pair.rule)] : quiet
    {command, Comparison::Observation.new(findings, quiet)}
  end
  Comparison::Result.new(pair.key, reports)
end

describe Comparison::Observation do
  describe "#caught?" do
    it "credits only the target line and rule with a quiet control" do
      pair = example_pair("Lint/NotNil/direct")
      quiet = [] of Comparison::Finding
      other = Comparison::Finding.new(2_u8, "fsdd/doc-block-required")
      hit = Comparison::Finding.new(2_u8, "amber/narrow-nil")
      before = Comparison::Finding.new(1_u8, hit.code)
      after = Comparison::Finding.new(3_u8, hit.code)
      # Walk one change at a time from silence to a hit, through noise and back.
      [quiet, [before], [hit], [after], [other], [other, hit]].each_with_index do |bad, index|
        report = Comparison::Observation.new(bad, quiet)
        report.caught?(pair).should eq({2, 5}.includes?(index))
        Comparison::Observation.new(bad, [other]).caught?(pair).should be_false
      end
    end

    it "accepts either reviewed EOF line and rejects both neighbors" do
      pair = example_pair("Lint/Syntax/unfinished")
      [1_u8, 2_u8, 3_u8, 4_u8].each do |line|
        hit = Comparison::Finding.new(line, "syntax")
        Comparison::Observation.new([hit], [] of Comparison::Finding).caught?(pair).should eq({2, 3}.includes?(line))
      end
    end
  end
end

describe Comparison::Report do
  it "separates conflicting declarations from an unrelated compiler failure" do
    {"class", "struct"}.each do |kind|
      report = Comparison::Report.new("a.cr", "", "In a.cr:4:3\nError: Location is not a #{kind}", false)
      report.build.first.code.should eq("class conflict")
    end
    strict = "Showing last frame.\n\nIn a.cr:3:5\n\nWarning: strict file: missing type\n"
    Comparison::Report.new("a.cr", "", strict, true).build.first.line.should eq(3)
    expect_raises(Comparison::InvalidReport, "Inconsistent report for a.cr: missing compiler") do
      Comparison::Report.new("a.cr", "", "missing compiler", false).build
    end
  end

  it "refuses the right location in another file and a truncated editor reply" do
    error = "In b.cr:1:1\nError: unexpected token"
    expect_raises(Comparison::InvalidReport, "Inconsistent report for a.cr: #{error}") do
      Comparison::Report.new("a.cr", "", error, false).build
    end
    header = "amber-lsp: covered 1 diagnostic, 0 errors"
    expect_raises(Comparison::InvalidReport, "Inconsistent report for a.cr: #{header}") do
      Comparison::Report.new("a.cr", header, "", true).editor
    end
  end

  it "requires a single inspected target even on a quiet response" do
    empty = %({"sources":[],"summary":{"target_sources_count":0,"issues_count":0}})
    expect_raises(Comparison::InvalidReport, "Inconsistent report for a.cr: #{empty}") do
      Comparison::Report.new("a.cr", empty, "", true).ameba
    end
    valid = empty.sub("count\":0", "count\":1")
    Comparison::Report.new("a.cr", valid, "", true).ameba.should be_empty
  end

  it "requires a complete library report consistent with its exit status" do
    report = %({"issues":[],"blocking_count":0,"advisory_count":0})
    Comparison::Report.new("a.cr", report, "", true).library.should be_empty
    expect_raises(Comparison::InvalidReport, "Inconsistent report for a.cr: #{report}") do
      Comparison::Report.new("a.cr", report, "", false).library
    end
  end

  it "credits the exact edit on the changed line only" do
    report = Comparison::Report.new("a.cr", "1\n", "formatting 'STDIN' produced changes\n", false)
    report.format("1 \n", "1\n", false).first.line.should eq(1)
    report.format("1 \n", "2\n", false).first.code.should eq("other edit")
    pair = example_pair("Lint/Formatting/indent")
    edit = Comparison::Report.new("a.cr", pair.good, "formatting 'STDIN' produced changes\n", false)
    findings = edit.format(pair.bad, pair.good, false)
    findings.first.line.should eq(2)
    Comparison::Observation.new(findings, [] of Comparison::Finding).caught?(pair).should be_false
  end

  it "counts a method location and distinguishes a failed build" do
    unused = %([{"location":"a.cr:2:1"}])
    Comparison::Report.new("a.cr", unused, "", true).reach(false).first.line.should eq(2)
    Comparison::Report.new("a.cr", "", "a.cr failed", false).reach(true).first.line.should eq(0)
  end
end

describe Comparison::Snapshot do
  it "keeps byte and filename probes and all rule identifiers" do
    pairs = Comparison.inventory
    pairs.reject { |pair| pair.rule.starts_with?("Reverse/") }.map(&.rule).uniq.size.should eq(115)
    pairs.count { |pair| pair.bad_path != pair.good_path }.should eq(6)
    example_pair("Lint/Syntax/encoding").bad.should eq("1\n# caf\xff\n")
  end

  it "rejects missing, repeated and incomplete observations" do
    pair = example_pair("Reverse/Certificate/primary")
    result = observed(pair, "library")
    [([] of Comparison::Result), [result, result]].each do |results|
      expect_raises(Comparison::InvalidReport, "Missing or duplicate results") do
        Comparison::Snapshot.new("2027-01-01", [pair], results)
      end
    end
    result.reports.delete("editor")
    expect_raises(Comparison::InvalidReport, "Incomplete commands for #{pair.key}") do
      Comparison::Snapshot.new("2027-01-01", [pair], [result])
    end
  end

  it "renders both directions equally and preserves order across workers" do
    first = example_pair("Lint/NotNil/direct")
    second = example_pair("Reverse/Certificate/primary")
    pairs = [first, second]
    results = [observed(first, "ameba"), observed(second, "library")]
    snapshot = Comparison::Snapshot.new("2027-01-01", pairs, results.reverse)
    snapshot.to_json.should eq(Comparison::Snapshot.new("2027-01-01", pairs, results).to_json)
    page = Comparison::Page.new(snapshot, pairs).perform
    page.should contain("1/1 | 0/1 | 0/1 | 0/1 | 0/1 |")
    page.should contain("0/1 | 1/1 | 0/1 | 0/1 | 0/1 |")
    snapshot.matches.delete(second.key)
    expect_raises(Comparison::InvalidReport, "Snapshot does not cover the inventory") do
      Comparison::Page.new(snapshot, pairs)
    end
  end
end

describe Comparison::Report do
  it "accepts lines 1 through 255 and names invalid locations" do
    [1_u8, 255_u8].each do |line|
      message = "In a.cr:#{line}:1\nError: unexpected token"
      Comparison::Report.new("a.cr", "", message, false).build.first.line.should eq(line)
    end
    {"0", "256"}.each do |line|
      message = "In a.cr:#{line}:1\nError: unexpected token"
      expect_raises(Comparison::InvalidReport, "Inconsistent report for a.cr: #{message}") do
        Comparison::Report.new("a.cr", "", message, false).build
      end
    end
  end

  it "rejects an empty editor response even on success" do
    expect_raises(Comparison::InvalidReport, "Inconsistent report for a.cr: ") do
      Comparison::Report.new("a.cr", "", "", true).editor
    end
  end
end

describe Comparison::Pair do
  it "repeats every possible catch and both reachability neighbors on a check" do
    pairs = Comparison.inventory
    pairs.each do |pair|
      pair.commands(true).should eq(Comparison::COMMANDS)
      check = pair.commands(false)
      %w(ameba library editor alpha alpha-format stock stock-format).each do |tool|
        check.includes?(tool).should be_true
      end
      hit = Comparison::Finding.new(pair.at.first, "uncalled")
      report = Comparison::Observation.new([hit], [] of Comparison::Finding)
      required = report.caught?(pair) || {"Lint/UnreachableCode", "Reverse/ReturningAbort"}.includes?(pair.rule)
      check.includes?("alpha-reach").should eq(required)
      check.includes?("stock-reach").should eq(required)
    end
  end

  it "rejects an omitted method search for the uncalled method probe" do
    pair = example_pair("Reverse/UncalledMethod/primary")
    result = observed(pair, "alpha-reach")
    result.reports.delete("stock-reach")
    expect_raises(Comparison::InvalidReport, "Incomplete commands for #{pair.key}") do
      Comparison::Snapshot.new("2027-01-01", [pair], [result], full: false)
    end
  end
end
