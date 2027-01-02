require "../spec_helper"
require "../support/crystal_alpha"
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
    status = Process.run(crystal_alpha_command, ["build", "--no-debug", "-Dwithout_openssl", "src/amber_cli.cr", "-o", executable],
      chdir: File.expand_path("../..", __DIR__), output: output, error: output)
    raise "the CLI did not build:\n#{output}" unless status.success?
    executable
  end
end

# One route as `--json` prints it.
private struct PrintedRoute
  include JSON::Serializable
  getter verb : String
  getter uri_pattern : String
  getter controller : String
  getter action : String
  getter pipeline : String
  getter scope : String
  getter note : String?

  def initialize(@verb, @uri_pattern, @controller, @action, @pipeline, @scope, @note = nil) : Nil
  end
end

Spec.after_suite { FileUtils.rm_rf(BuiltCli::FOLDER) }

private HOME_ROUTE = PrintedRoute.new("get", "/", "HomeController", "index", "web", "")

# Runs `amber routes --json` in an application whose routes file is *source*, or
# is missing without one, and returns the exit code, the output and what stood
# on standard error.
private def run_amber_routes(source : String?, options : Array(String) = ["--json"]) : {Int32, String, String}
  with_temporary_directory do |dir|
    Dir.mkdir(File.join(dir, "config"))
    File.write(File.join(dir, "config", "routes.cr"), source) if source
    output = IO::Memory.new
    errors = IO::Memory.new
    status = Process.run(BuiltCli.path, ["routes"] + options, chdir: dir, output: output, error: errors)
    return {status.exit_code, output.to_s, errors.to_s}
  end
end

describe "amber routes" do
  it "names on standard error what it could not read, and keeps the JSON clean" do
    routes = "routes :web do\n  get \"/\", HomeController, :index\n  resources \"/pets\", PetController, only: ACTIONS\n  draw_shop\nend"
    exit_code, output, errors = run_amber_routes(routes)
    exit_code.should eq(0)
    list_of_actions = [
      {"index", "get /pets"}, {"new", "get /pets/new"}, {"create", "post /pets"}, {"show", "get /pets/:id"},
      {"edit", "get /pets/:id/edit"}, {"update", "put /pets/:id"}, {"update", "patch /pets/:id"}, {"destroy", "delete /pets/:id"},
    ]
    list_of_noted_routes = list_of_actions.map do |action, route|
      verb, _, uri_pattern = route.partition(' ')
      PrintedRoute.new(verb, uri_pattern, "PetController", action, "web", "", "line 3: filter not read")
    end
    Array(PrintedRoute).from_json(output).should eq([HOME_ROUTE] + list_of_noted_routes)
    list_of_remarks = list_of_actions.map { |_, route| "config/routes.cr, line 3: filter not read (#{route})" }
    errors.lines.should eq(list_of_remarks + ["config/routes.cr, line 4: `draw_shop` was not read; any routes it draws are missing"])
  end

  it "names a call it could not read in a file without a route" do
    remark = "config/routes.cr, line 2: `install_shop` was not read; any routes it draws are missing\n"
    source = "routes :web do\n  install_shop { true }\nend"
    run_amber_routes(source).should eq({0, "[]\n", remark})
    run_amber_routes(source, [] of String).should eq({0, "", remark})
  end

  context "at the boundary" do
    LIST_OF_DEEP_ROUTES_FILES.each do |shape_name, (link_count, source)|
      it "lists the route of #{shape_name} that is as deep as the limit" do
        exit_code, output, _ = run_amber_routes(source.call(link_count))
        exit_code.should eq(0)
        Array(PrintedRoute).from_json(output).map(&.controller[0]).should eq(['A'])
      end
    end

    it "says nothing on standard error about a file it read in full" do
      exit_code, output, errors = run_amber_routes("routes :web do\n  get \"/\", HomeController, :index\nend")
      {exit_code, errors}.should eq({0, ""})
      Array(PrintedRoute).from_json(output).should eq([HOME_ROUTE])
    end

    it "is built with the crystal-alpha on PATH" do
      with_temporary_directory do |dir|
        compiler = File.join(dir, "crystal-alpha")
        File.write(compiler, "", perm: 0o755)
        crystal_alpha_command(dir).should eq(compiler)
      end
    end
  end

  context "just past the boundary" do
    LIST_OF_DEEP_ROUTES_FILES.each do |shape_name, (link_count, source)|
      it "ends with 1 and the line for #{shape_name} one link longer, and one of any length" do
        [link_count + 1, 20_000_u16].each do |longer_count|
          exit_code, output, errors = run_amber_routes(source.call(longer_count))
          {exit_code, output}.should eq({1, ""})
          errors.should match(/Could not read config\/routes\.cr, line \d+: .*(nested more than 120 levels deep|syntax nesting too deep)/)
        end
      end
    end

    it "names on standard error a call beside the routes blocks" do
      source = "Amber::Server.configure do\n  admin_routes\n  routes :web do\n    get \"/\", HomeController, :index\n  end\nend"
      exit_code, output, errors = run_amber_routes(source)
      exit_code.should eq(0)
      Array(PrintedRoute).from_json(output).should eq([HOME_ROUTE])
      errors.should eq("config/routes.cr, line 2: `admin_routes` was not read; any routes it draws are missing\n")
    end

    it "ends with 1 and the line of a file that is not Crystal" do
      exit_code, output, errors = run_amber_routes("routes :web do\n  get \"/\", HomeController, :index")
      {exit_code, output}.should eq({1, ""})
      errors.should contain("Error: Could not read config/routes.cr, line 2: ")
    end

    it "ends with 1 and the line of one open bracket too many" do
      exit_code, output, errors = run_amber_routes("\n#{"(" * 101}1#{")" * 101}")
      {exit_code, output}.should eq({1, ""})
      errors.should contain("Error: Could not read config/routes.cr, line 2: more than 100 brackets are open")
    end

    {"" => "", "{% if true %}" => "{% end %}"}.each do |opening, closing|
      it "keeps to the limits on brackets and calls after #{opening.inspect}" do
        {
          "#{"(" * 100}1#{")" * 100}" => nil,
          "#{"(" * 101}1#{")" * 101}" => "more than 100 brackets are open",
          "#{"a " * 118}1"            => nil,
          "#{"a " * 126}1"            => "nested more than 120 levels deep",
          "#{"a " * 127}1"            => "syntax nesting too deep (exceeds 127)",
        }.each do |code, message|
          exit_code, output, errors = run_amber_routes("#{opening}\n#{code}\n#{closing}")
          if message
            {exit_code, output, errors}.should eq({1, "", "Error: Could not read config/routes.cr, line 2: #{message}\n"})
          else
            {exit_code, output}.should eq({0, "[]\n"})
          end
        end
      end
    end

    it "ends with 1 and the line of code that moves or ends the parser's lines" do
      {"\0" => "a NUL byte ends the code", "#<loc:push>" => "a #<loc:...> directive moves the line numbers"}.each do |text, message|
        exit_code, output, errors = run_amber_routes("get \"/\", HomeController, :index\n\n#{text}\ndraw_shop")
        {exit_code, output, errors}.should eq({1, "", "Error: Could not read config/routes.cr, line 3: #{message}\n"})
      end
    end

    it "ends with 1 and the line of a byte that is not UTF-8" do
      exit_code, output, errors = run_amber_routes("routes :web do\n  # \xFF\nend")
      {exit_code, output, errors}.should eq({1, "", "Error: Could not read config/routes.cr, line 2: a byte is not UTF-8\n"})
    end

    it "ends with 1 and an empty output outside an application, and for a folder in place of the file" do
      exit_code, output, errors = run_amber_routes(nil)
      {exit_code, output}.should eq({1, ""})
      errors.should contain("Error: Not valid project root directory.\nRun `amber routes` in project root directory.")

      with_temporary_directory do |dir|
        Dir.mkdir_p(File.join(dir, "config", "routes.cr"))
        output, errors = IO::Memory.new, IO::Memory.new
        status = Process.run(BuiltCli.path, ["routes", "--json"], chdir: dir, output: output, error: errors)
        {status.exit_code, output.to_s}.should eq({1, ""})
        errors.to_s.should contain("Error: Could not read config/routes.cr: ")
      end
    end

    it "says that it needs crystal-alpha when PATH holds none" do
      with_temporary_directory do |dir|
        File.write(File.join(dir, "crystal"), "", perm: 0o755)
        expect_raises(Exception, "this spec builds the CLI with crystal-alpha, and there is none on PATH") { crystal_alpha_command(dir) }
      end
    end
  end
end
