require "../spec_helper"
require "json"

{% skip_file unless flag?(:unix) %}

# Runs *code* after scripts/probe_written_routes.rb is loaded, and returns
# whether it ended well, and what it printed.
private def run_with_the_probe(code : String) : {Bool, String}
  output = IO::Memory.new
  probe = File.expand_path("../../scripts/probe_written_routes.rb", __DIR__)
  status = Process.run("ruby", ["-r", probe, "-e", code], output: output, error: output)
  {status.success?, output.to_s}
end

describe "scripts/probe_written_routes.rb" do
  it "takes every form from the table of the reader's spec, in its order" do
    table = File.expand_path("../fixtures/written_routes.json", __DIR__)
    _, output = run_with_the_probe("print JSON.generate(numbered_forms(JSON.parse(File.read(TABLE))).map(&:last))")
    sources = JSON.parse(File.read(table))["forms"].as_a.map(&.["source"].as_s)
    Array(String).from_json(output).should eq(sources)
  end

  context "at the boundary" do
    it "numbers the first and the last form with a UInt8" do
      run_with_the_probe("print report_call(0), report_call(255)").should eq({true, "report_routes(0_u8, json) do\nreport_routes(255_u8, json) do\n"})
    end
  end

  context "just past the boundary" do
    it "refuses a form past the last number" do
      ended_well, output = run_with_the_probe("print report_call(256)")
      ended_well.should be_false
      output.should contain("form 256 is past 255, the last a UInt8 numbers (ArgumentError)")
    end

    it "refuses a table that holds a form twice" do
      ended_well, output = run_with_the_probe(%(numbered_forms("forms" => ["a", "b", "a"].map { |source| { "source" => source } })))
      ended_well.should be_false
      output.should contain("the table holds this form twice: a (ArgumentError)")
    end
  end
end
