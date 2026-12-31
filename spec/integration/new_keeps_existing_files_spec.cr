require "../spec_helper"
require "../support/built_amber_program"
require "../support/remember_every_file"

{% skip_file unless flag?(:unix) %}

private ADVICE = "Nothing was changed. Choose another name or an empty folder."

private def run_new(folder : String, target : String, list_of_arguments : Array(String), path : String = ENV["PATH"]) : {Int32, String}
  output = IO::Memory.new
  status = Process.run(BuiltAmberProgram.path, ["new", target, "--type", "web", "--no-color"] + list_of_arguments,
    chdir: folder, env: {"PATH" => path}, output: output, error: output)
  {status.exit_code, output.to_s}
end

private def within_new_folder(& : String ->) : Nil
  folder = File.tempname("amber_new_spec")
  Dir.mkdir_p(folder)
  begin
    yield File.realpath(folder)
  ensure
    FileUtils.rm_rf(folder)
  end
end

describe "amber new over an existing app" do
  it "makes the app once, then exits with 1 and keeps every byte of it" do
    within_new_folder do |folder|
      Dir.mkdir_p(File.join(folder, "blog", ".git"))
      code, output = run_new(folder, "blog", ["-y", "--no-deps", "--skip-agent-setup"])
      {code, output}.should eq({0, output})

      File.write(File.join(folder, "blog", "config", "routes.cr"), "# my routes\n")
      files_before = remember_every_file(folder)
      files_before.size.should be > 20

      [[] of String, ["-y"]].each do |list_of_arguments|
        code, output = run_new(folder, "blog", list_of_arguments)

        code.should eq(1)
        output.lines.size.should eq(1)
        output.should match(/blog already exists and is not empty: it holds "[^"]+"\. #{Regex.escape(ADVICE)}$/)
        remember_every_file(folder).should eq(files_before)
      end
    end
  end

  it "answers in one line when a file or a broken link is in the way, also with a slash at the end" do
    within_new_folder do |folder|
      File.write(File.join(folder, "notes"), "mine")
      File.symlink("missing", File.join(folder, "to_nowhere"))
      files_before = remember_every_file(folder)

      {
        "notes"           => "notes is a file, not a folder",
        "notes/"          => "notes is a file, not a folder",
        "to_nowhere/"     => "to_nowhere is a link to a place that does not exist",
        "notes/blog"      => "notes/blog is below #{folder}/notes, which is a file, not a folder",
        "to_nowhere/blog" => "to_nowhere/blog is below #{folder}/to_nowhere, which is a link to a place that does not exist",
      }.each do |target, answer|
        code, output = run_new(folder, target, ["-y"])

        code.should eq(1)
        output.lines.size.should eq(1)
        output.should end_with(" #{folder}/#{answer}. #{ADVICE}\n")
        remember_every_file(folder).should eq(files_before)
      end
    end
  end

  it "ends a stopped install with the way on" do
    within_new_folder do |folder|
      {
        "fails"        => {"#!/bin/sh\nexit 7\n", "Minecart install --strict-pinning failed"},
        "without_lock" => {"#!/bin/sh\nexit 0\n", "Minecart completed without shard.lock"},
        "vanished"     => {"#!/no/such/shell\n", "Minecart disappeared during project setup"},
        "missing"      => {nil, "Minecart is required to create a checksum-verified Amber web app, and is not installed"},
      }.each do |name, (program, problem)|
        tools = File.join(folder, "tools_#{name}")
        Dir.mkdir_p(tools)
        File.write(File.join(tools, "minecart"), program, perm: 0o755) if program

        code, output = run_new(folder, name, ["-y"], path: "#{tools}:/usr/bin:/bin")

        code.should eq(1)
        output.lines.last.should end_with(" #{problem}; the project files were kept. Once that is solved, " \
                                          "delete everything in #{folder}/#{name} except .git and run `amber new` again.")
      end
    end
  end
end
