require "../spec_helper"
require "../support/written_forms"

{% skip_file unless flag?(:unix) %}

# Runs *code* after scripts/probe_written_routes.rb is loaded, and returns
# whether it ended well, and what it printed.
private def run_with_the_probe(code : String) : {Bool, String}
  output = IO::Memory.new
  probe = File.expand_path("../../scripts/probe_written_routes.rb", __DIR__)
  status = Process.run("ruby", ["-r", probe, "-e", code], output: output, error: output)
  {status.success?, output.to_s}
end

# What the probe takes from a compiler that runs the shell's *command*.
private def compiler_error_after(command : String) : {Bool, String}
  run_with_the_probe("print compiler_error_of(7, *Open3.capture2e('sh', '-c', #{command.inspect}))")
end

describe "scripts/probe_written_routes.rb" do
  it "takes every form from the table of the reader's spec, in its order" do
    _, output = run_with_the_probe("print JSON.generate(numbered_forms(JSON.parse(File.read(TABLE))).map(&:last))")
    Array(String).from_json(output).should eq(WrittenForms.read.forms.map(&.source))
  end

  it "keeps what the compiler says against a form, and nothing for one it takes" do
    compiler_error_after("echo 'In form.cr'; echo 'Error: no overload'; echo hint; exit 1").should eq({true, "Error: no overload"})
    compiler_error_after("echo 'Error: a warning'").should eq({true, ""})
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

    it "stops at a compiler that was interrupted, whatever it printed" do
      {
        "echo 'Killed: 9'; exit 137"                     => "Killed: 9",
        "echo 'Killed: 9'; exit 1"                       => "Killed: 9",
        "echo 'Error: no overload'; kill -9 $$"          => "Error: no overload",
        "echo 'Error: no overload'; echo Stop; exit 137" => "Stop",
      }.each do |command, last_line|
        ended_well, output = compiler_error_after(command)
        {command, ended_well}.should eq({command, false})
        output.should contain("the compiler was interrupted at form 7: #{last_line}")
      end
    end

    it "refuses a table that holds a form twice" do
      ended_well, output = run_with_the_probe(%(numbered_forms("forms" => ["a", "b", "a"].map { |source| { "source" => source } })))
      ended_well.should be_false
      output.should contain("the table holds this form twice: a (ArgumentError)")
    end
  end
end
