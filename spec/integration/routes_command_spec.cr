require "../spec_helper"
require "../support/deep_routes_files"
require "../support/temporary_directory"
require "json"

{% skip_file unless flag?(:unix) %}

private class BuiltCli
  FOLDER = File.join(Dir.tempdir, "amber_routes_spec_#{Process.pid}")

  # The CLI, built once for this file.
  class_getter path : String do
    executable = File.join(FOLDER, "amber")
    Dir.mkdir_p(FOLDER)
    output = IO::Memory.new
    compiler = ENV["CRYSTAL"]? || Process.find_executable("crystal-alpha") || "crystal"
    status = Process.run(compiler, ["build", "--no-debug", "-Dwithout_openssl", "src/amber_cli.cr", "-o", executable],
      chdir: File.expand_path("../..", __DIR__), output: output, error: output)
    raise "the CLI did not build:\n#{output}" unless status.success?
    executable
  end
end

Spec.after_suite { FileUtils.rm_rf(BuiltCli::FOLDER) }

# Runs `amber routes --json` in an application whose routes file is *source* and
# returns the exit code, the output and what stood on standard error.
private def run_amber_routes(source : String) : {Int32, String, String}
  with_temporary_directory do |dir|
    Dir.mkdir(File.join(dir, "config"))
    File.write(File.join(dir, "config", "routes.cr"), source)
    output = IO::Memory.new
    errors = IO::Memory.new
    status = Process.run(BuiltCli.path, ["routes", "--json"], chdir: dir, output: output, error: errors)
    return {status.exit_code, output.to_s, errors.to_s}
  end
end

describe "amber routes" do
  it "names on standard error what it could not read, and keeps the JSON clean" do
    routes = "routes :web do\n  get \"/\", HomeController, :index\n  resources \"/pets\", PetController, only: ACTIONS\n  draw_shop\nend"
    exit_code, output, errors = run_amber_routes(routes)
    exit_code.should eq(0)
    JSON.parse(output).as_a.size.should eq(9)
    errors.should contain("config/routes.cr, line 3: filter not read (get /pets)")
    errors.should contain("config/routes.cr, line 4: `draw_shop` was not read; any routes it draws are missing")
  end

  context "at the boundary" do
    LIST_OF_DEEP_ROUTES_FILES.each do |shape_name, (link_count, source)|
      it "lists the route of #{shape_name} that is as deep as the limit" do
        exit_code, output, _ = run_amber_routes(source.call(link_count))
        exit_code.should eq(0)
        JSON.parse(output).as_a.size.should eq(1)
      end
    end

    it "says nothing on standard error about a file it read in full" do
      exit_code, _, errors = run_amber_routes("routes :web do\n  get \"/\", HomeController, :index\nend")
      {exit_code, errors}.should eq({0, ""})
    end
  end

  context "just past the boundary" do
    LIST_OF_DEEP_ROUTES_FILES.each do |shape_name, (link_count, source)|
      it "ends with 1 and the line for #{shape_name} one link longer, and one of any length" do
        [link_count + 1, 20_000_u16].each do |longer_count|
          exit_code, output, _ = run_amber_routes(source.call(longer_count))
          exit_code.should eq(1)
          output.should contain("Could not read config/routes.cr, line ")
        end
      end
    end

    it "names on standard error a call beside the routes blocks" do
      source = "Amber::Server.configure do\n  admin_routes\n  routes :web do\n    get \"/\", HomeController, :index\n  end\nend"
      exit_code, output, errors = run_amber_routes(source)
      {exit_code, JSON.parse(output).as_a.size}.should eq({0, 1})
      errors.should contain("config/routes.cr, line 2: `admin_routes` was not read; any routes it draws are missing")
    end

    it "ends with 1 and the line of a file that is not Crystal" do
      exit_code, output, _ = run_amber_routes("routes :web do\n  get \"/\", HomeController, :index")
      exit_code.should eq(1)
      output.should contain("Could not read config/routes.cr, line 2:")
    end
  end
end
