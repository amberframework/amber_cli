require "../spec_helper"
require "../support/built_amber_program"
require "../support/remember_every_file"

{% skip_file unless flag?(:unix) %}

private def run_new(folder : String, list_of_arguments : Array(String)) : {Int32, String}
  output = IO::Memory.new
  status = Process.run(BuiltAmberProgram.path, ["new", "blog", "--type", "web", "--no-color"] + list_of_arguments,
    chdir: folder, output: output, error: output)
  {status.exit_code, output.to_s}
end

describe "amber new over an existing app" do
  it "makes the app once, then exits with 1 and keeps every byte of it" do
    folder = File.tempname("amber_new_spec")
    Dir.mkdir_p(File.join(folder, "blog", ".git"))
    begin
      code, output = run_new(folder, ["-y", "--no-deps", "--skip-agent-setup"])
      {code, output}.should eq({0, output})

      File.write(File.join(folder, "blog", "config", "routes.cr"), "# my routes\n")
      files_before = remember_every_file(folder)
      files_before.size.should be > 20

      [[] of String, ["-y"]].each do |list_of_arguments|
        code, output = run_new(folder, list_of_arguments)

        code.should eq(1)
        output.lines.size.should eq(1)
        output.should match(/blog already exists and is not empty: it holds "[^"]+"\. Nothing was changed\. Choose another name or an empty folder\.$/)
        remember_every_file(folder).should eq(files_before)
      end
    ensure
      FileUtils.rm_rf(folder)
    end
  end
end
