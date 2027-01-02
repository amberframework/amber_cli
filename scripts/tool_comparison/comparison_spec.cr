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
      report.build.list_of_findings.first.code.should eq("class conflict")
    end
    strict = "Showing last frame.\n\nIn a.cr:3:5\n\nWarning: strict file: missing type\n"
    Comparison::Report.new("a.cr", "", strict, true).build.list_of_findings.first.line.should eq(3)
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
    report.format("1 \n", "1\n", nil).first.line.should eq(1)
    report.format("1 \n", "2\n", nil).first.code.should eq("other edit")
    pair = example_pair("Lint/Formatting/indent")
    edit = Comparison::Report.new("a.cr", pair.good, "formatting 'STDIN' produced changes\n", false)
    findings = edit.format(pair.bad, pair.good, nil)
    findings.first.line.should eq(2)
    Comparison::Observation.new(findings, [] of Comparison::Finding).caught?(pair).should be_false
  end

  it "counts a method location and distinguishes a failed build" do
    unused = %([{"location":"a.cr:2:1"}])
    Comparison::Report.new("a.cr", unused, "", true).reach(nil).first.line.should eq(2)
    expect_raises(Comparison::InvalidReport, "Inconsistent report for a.cr: a.cr failed") do
      Comparison::Report.new("a.cr", "", "a.cr failed", false).reach(Comparison::Finding.new(1_u8, "syntax", "unexpected token"))
    end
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
      Comparison::Report.new("a.cr", "", message, false).build.list_of_findings.first.line.should eq(line)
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

describe Comparison::Report do
  it "requires exactly one inspected source even when the batch is quiet" do
    multiple = %({"sources":[],"summary":{"target_sources_count":2,"issues_count":0}})
    expect_raises(Comparison::InvalidReport, "Inconsistent report for a.cr: #{multiple}") do
      Comparison::Report.new("a.cr", multiple, "", true).ameba
    end
  end

  it "separates strict parameter and return warnings and retains a second diagnostic" do
    parameter = example_pair("Typing/MethodParameterTypeRestriction/strict")
    result = example_pair("Typing/MethodReturnTypeRestriction/strict")
    parameter_warning = "In a.cr:3:1\nWarning: strict file: write the type of parameter 'total'\n"
    return_warning = "In a.cr:3:1\nWarning: strict file: write the return type\n"
    other = "In a.cr:3:1\nWarning: strict file: another warning\n"
    earlier = "In a.cr:2:1\nWarning: strict file: write the return type\n"
    {parameter_warning, return_warning, other, earlier, earlier + parameter_warning, other + return_warning}.each_with_index do |text, index|
      findings = Comparison::Report.new("a.cr", "", text, true).build.list_of_findings
      observed = Comparison::Observation.new(findings, [] of Comparison::Finding)
      observed.caught?(parameter).should eq({0, 4}.includes?(index))
      observed.caught?(result).should eq({1, 5}.includes?(index))
    end
  end

  it "accepts only the source, line and message of the primary rejection" do
    path = File.expand_path("a.cr")
    reason = "unexpected token"
    primary = Comparison::Report.new("a.cr", "", "In a.cr:1:5\nError: #{reason}", false).build.list_of_findings.first
    json = %([{"file":"#{path}","line":1,"message":"#{reason}"}])
    Comparison::Report.new("a.cr", "", json, false).reach(primary).first.code.should eq("build failed")
    {json.sub("a.cr", "b.cr"), json.sub(reason, "unrelated"), json.sub(":1,", ":2,"), "[", ""}.each do |error|
      expect_raises(Comparison::InvalidReport, "Inconsistent report for a.cr: #{error}") do
        Comparison::Report.new("a.cr", "", error, false).reach(primary)
      end
    end
    syntax = "syntax error in 'STDIN:1:5': #{reason}"
    Comparison::Report.new("a.cr", "", syntax, false).format("bad", "good", primary).first.code.should eq("parse failed")
    {syntax.sub("STDIN", "b.cr"), syntax.sub(reason, "other"), syntax.sub(":1:", ":2:"), "syntax error in ", ""}.each do |error|
      expect_raises(Comparison::InvalidReport, "Inconsistent report for a.cr: #{error}") do
        Comparison::Report.new("a.cr", "", error, false).format("bad", "good", primary)
      end
    end
  end

  it "binds malformed byte failures to their exact input" do
    primary = Comparison::Finding.new(2_u8, "syntax", Comparison::Report::BYTE_ERROR)
    encoding = "file 'STDIN' is not a valid Crystal source file: #{primary.message}"
    input = example_pair("Lint/Syntax/encoding").bad
    Comparison::Report.new("a.cr", "", encoding, false).format(input, "1", primary).first.line.should eq(0)
    error = "Error: #{encoding.sub("STDIN", "a.cr")}"
    Comparison::Report.new("a.cr", "", error, false).reach(primary).first.line.should eq(0)
    wrong = error.sub("a.cr", "b.cr")
    expect_raises(Comparison::InvalidReport, "Inconsistent report for a.cr: #{wrong}") do
      Comparison::Report.new("a.cr", "", wrong, false).reach(primary)
    end
    expect_raises(Comparison::InvalidReport, "Inconsistent report for a.cr: interrupted #{encoding}") do
      Comparison::Report.new("a.cr", "", "interrupted #{encoding}", false).format(input, "1", primary)
    end
  end
end

describe Comparison::Report do
  it "retains the primary error, call frames and overload list across a later warning" do
    text = "In a.cr:2:3\nError: can't cast Nil to Int32\n\nIn a.cr:5:2\nWarning: unrelated\n"
    parsed = Comparison::Report.new("a.cr", "", text, false).build
    parsed.list_of_findings.last.rejection?.should be_false
    rejection = parsed.primary_error || raise "Missing primary error"
    rejection.line.should eq(2)
    path = File.expand_path("a.cr")
    frame = %({"file":"#{path}","line":5,"message":"instantiating 'rank(Nil)'"})
    cause = %({"file":"#{path}","line":2,"message":"can't cast Nil to Int32"})
    chain = "[#{frame},#{cause}]"
    Comparison::Report.new("a.cr", "", chain, false).reach(rejection).first.code.should eq("build failed")
    extra = %({"file":"#{path}","line":1,"message":"other error"})
    {"[#{extra},#{cause}]", "[#{cause},#{extra}]", "[#{cause},#{cause}]",
     chain.sub("a.cr", "b.cr"), chain.sub("Int32", "Int32\\nother error"),
     chain.sub("instantiating", "interrupted")}.each do |error|
      expect_raises(Comparison::InvalidReport, "Inconsistent report for a.cr: #{error}") do
        Comparison::Report.new("a.cr", "", error, false).reach(rejection)
      end
    end
    overload = "In a.cr:1:1\nError: expected argument #1 to 'String#includes?'\n\nOverloads are:\n - String#includes?(search : Char | String)\n"
    target = Comparison::Report.new("a.cr", "", overload, false).build.list_of_findings.first
    target.message.should contain("Overloads are:")
    response = %([{"file":"#{path}","line":1,"message":#{target.message.to_json}}])
    Comparison::Report.new("a.cr", "", response, false).reach(target).first.code.should eq("build failed")
  end
end

describe Comparison do
  it "measures every pair once across the two hosted partitions" do
    pairs = Comparison.inventory
    even = Comparison.partition(pairs, "even")
    odd = Comparison.partition(pairs, "odd")
    even.size.should eq(220)
    odd.size.should eq(220)
    even.first.key.should eq(pairs.first.key)
    odd.last.key.should eq(pairs.last.key)
    (even + odd).map(&.key).sort.should eq(pairs.map(&.key).sort)
    Comparison.partition(pairs, "check").should eq(pairs)
    Comparison.partition(pairs, "renew").should eq(pairs)
    Comparison.partition([pairs.first], "odd").should be_empty
    Comparison.partition([pairs.first], "even").should eq([pairs.first])
    expect_raises(Comparison::InvalidReport, "Invalid measurement partition") do
      Comparison.partition(pairs, "missing")
    end
  end
end

describe Comparison::Report do
  it "accepts zero errors on success and exactly one on failure" do
    warning = "In a.cr:5:2\nWarning: strict file: write the return type\n"
    error = "In a.cr:2:3\nError: can't cast Nil to Int32\n"
    second = "In a.cr:5:2\nError: unexpected token\n"
    Comparison::Report.new("a.cr", "", warning, true).build.primary_error.should be_nil
    cause = Comparison::Report.new("a.cr", "", error + warning, false).build.primary_error || raise "Expected primary error"
    cause.line.should eq(2)
    cause.message.should eq("can't cast Nil to Int32")
    [{true, error}, {false, warning}, {false, error + second}].each do |success, text|
      expect_raises(Comparison::InvalidReport, "Inconsistent report for a.cr: #{text}") do
        Comparison::Report.new("a.cr", "", text, success).build
      end
    end
  end
end
