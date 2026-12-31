require "../mcp/spec_helper"
require "../support/deep_routes_files"

{% skip_file unless flag?(:unix) %}

# Stands in for Minecart: writes down how it was started, starts a program of
# its own and waits. The server has to end both.
private WAITING_MINECART = <<-'RUBY'
  #!/usr/bin/env ruby
  child = Process.spawn("sleep", "120")
  notes = File.join(ENV.fetch("SPEC_NOTES"), "minecart")
  File.write("#{notes}.part", [Process.pid, child, Process.getpgrp, Process.ppid, ENV.key?("AMBER_MCP_LEAD_GROUP"), Dir.pwd].join("\n"))
  File.rename("#{notes}.part", notes)
  Process.wait(child)
  RUBY

# Starts the server in a terminal, closes the terminal once it serves and
# reports how the server ended.
private CLOSING_TERMINAL = <<-'RUBY'
  require "pty"
  require "timeout"
  screen, keyboard, server = PTY.spawn(*ARGV)
  text = +""
  text << screen.readpartial(4096) until text.include?("Ctrl-C")
  # The terminal is gone once both of its ends here are closed.
  [screen, keyboard].each(&:close)
  begin
    Timeout.timeout(20) { Process.wait(server) }
    print "exit #{$?.exitstatus}"
  rescue Timeout::Error
    Process.kill(:KILL, server)
    print "still running"
  end
  RUBY

private class BuiltCli
  FOLDER = File.join(Dir.tempdir, "amber_mcp_spec_#{Process.pid}")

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

private def unused_port : Int32
  probe = TCPServer.new("127.0.0.1", 0)
  probe.local_address.port
ensure
  probe.try(&.close)
end

# Runs `amber mcp serve` in *dir* and yields the process and a client for it.
private def with_built_server(dir : String, env : Hash(String, String) = {} of String => String,
                              list_of_options : Array(String) = [] of String, & : Process, HTTP::Client ->) : Nil
  port = unused_port
  log_path = File.join(dir, "server.log")
  File.open(log_path, "w") do |log|
    server = Process.new(BuiltCli.path, ["mcp", "serve", "--port", port.to_s] + list_of_options, env: env, chdir: dir, output: log, error: log)
    begin
      is_ready = eventually(20.seconds) do
        HTTP::Client.get("http://127.0.0.1:#{port}/healthz").body == "ok"
      rescue Socket::ConnectError
        false
      end
      fail "the server did not start:\n#{File.read(log_path)}" unless is_ready
      client = HTTP::Client.new("127.0.0.1", port)
      yield server, client
      client.close
    ensure
      if server.exists?
        server.terminate(graceful: false)
        server.wait
      end
    end
  end
end

private def call_tool(client : HTTP::Client, tool_name : String, tool_arguments) : JSON::Any
  response = client.post("/mcp", headers: legacy_headers, body: legacy_call_body(tool_name, tool_arguments))
  response.status_code.should eq(200)
  parse_body(response)["result"]
end

# Runs `amber routes --json` in an application whose routes file is *source* and
# returns the exit code, the output and what stood on standard error.
private def run_amber_routes(source : String) : {Int32, String, String}
  with_mcp_tempdir do |dir|
    Dir.mkdir(File.join(dir, "config"))
    File.write(File.join(dir, "config", "routes.cr"), source)
    output = IO::Memory.new
    errors = IO::Memory.new
    status = Process.run(BuiltCli.path, ["routes", "--json"], chdir: dir, output: output, error: errors)
    return {status.exit_code, output.to_s, errors.to_s}
  end
end

describe "amber mcp serve" do
  {% for signal in %w[INT TERM HUP] %}
    it "ends with everything a running command started on SIG{{signal.id}}" do
      with_mcp_tempdir do |temp_dir|
        dir = File.realpath(temp_dir)
        tools_path = File.join(dir, "tools")
        Dir.mkdir(tools_path)
        minecart_path = File.join(tools_path, "minecart")
        File.write(minecart_path, WAITING_MINECART)
        File.chmod(minecart_path, 0o755)

        with_built_server(dir, {"PATH" => "#{tools_path}:#{ENV["PATH"]}", "SPEC_NOTES" => dir}) do |server, client|
          target = File.join(dir, "demo_app")
          answers = Channel(JSON::Any | Exception).new(1)
          spawn(name: "MCP create") do
            answers.send(begin
              call_tool(client, "create_new_app", {path: target, install_dependencies: true})
            rescue ex
              ex
            end)
          end

          note_path = File.join(dir, "minecart")
          eventually(30.seconds) { File.exists?(note_path) }.should be_true
          minecart, grandchild, group, command, has_marker, directory = File.read(note_path).lines
          group.should eq(command)
          group.should_not eq(Process.pgid(server.pid).to_s)
          has_marker.should eq("false")
          directory.should eq(target)

          other_client = HTTP::Client.new("127.0.0.1", client.port)
          within(5.seconds) { other_client.get("/healthz").body }.should eq("ok")
          other_client.close

          server.signal(Signal::{{signal.id}})
          answer = within(30.seconds) { answers.receive }
          fail("the running call got no answer: #{answer.message}") if answer.is_a?(Exception)
          answer["isError"].should eq(true)
          answer["content"][0]["text"].as_s.should contain("failed with exit code 137")
          within(30.seconds) { server.wait }.exit_code.should eq(0)
          [minecart, grandchild, command].each do |process_id|
            eventually { !Process.exists?(process_id.to_i64) }.should be_true
          end
        end
      end
    end
  {% end %}

  it "ends when its terminal closes, though it can no longer print" do
    output = IO::Memory.new
    Process.run("ruby", ["-e", CLOSING_TERMINAL, BuiltCli.path, "mcp", "serve", "--port", unused_port.to_s], output: output, error: output)
    output.to_s.should eq("exit 0")
  end

  it "creates each type of application with the storage that type has" do
    with_mcp_tempdir do |dir|
      with_built_server(dir) do |_, client|
        web = File.join(dir, "my_shop")
        created = call_tool(client, "create_new_app", {path: web, database: "pg"})
        created["isError"]?.should be_nil
        created["structuredContent"]["outputComplete"].should eq(true)
        project = call_tool(client, "project_info", {path: web})["structuredContent"]
        project["applicationType"].should eq("web")
        project["databaseAdapter"].should eq("pg")
        project["templateLanguage"].should eq("ecr")

        native = File.join(dir, "my_desk")
        call_tool(client, "create_new_app", {path: native, type: "native"})["isError"]?.should be_nil
        project = call_tool(client, "project_info", {path: native})["structuredContent"]
        project["applicationType"].should eq("native")
        project["databaseAdapter"].should eq("sqlite")
        project["templateLanguage"].raw.should be_nil

        game = File.join(dir, "my_game")
        call_tool(client, "create_new_app", {path: game, type: "game"})["isError"]?.should be_nil
        project = call_tool(client, "project_info", {path: game})["structuredContent"]
        project["applicationType"].should eq("game")
        project["databaseAdapter"].raw.should be_nil

        call_tool(client, "create_new_app", {path: web})["isError"].should eq(true)
        File.read(File.join(web, ".amber.yml")).should contain("database: pg")
      end
    end
  end

  it "generates what every published example says, and reports or refuses a repeat" do
    with_mcp_tempdir do |dir|
      with_built_server(dir) do |_, client|
        app = File.join(dir, "my_shop")
        call_tool(client, "create_new_app", {path: app})["isError"]?.should be_nil

        generators = call_tool(client, "list_generators", {} of String => String)["structuredContent"]["generators"].as_a
        generators.each do |generator|
          generator_type = generator["type"].as_s
          result = call_tool(client, "generate_component",
            {path: app, type: generator_type, name: "#{generator_type}_sample", fields: generator["fieldsExample"].as_a.map(&.as_s)})
          result["isError"]?.should be_nil
          list_of_created_files = result["structuredContent"]["createdFiles"].as_a.map(&.as_s)
          list_of_created_files.should_not be_empty
          list_of_created_files.each { |path| File.file?(File.join(app, path)).should be_true }
        end
        File.read(File.join(app, "src/jobs/job_sample.cr")).should contain(%("mailers"))
        File.read(File.join(app, "src/controllers/controller_sample_controller.cr")).should contain("def show")

        routes = call_tool(client, "list_routes", {path: app, filter: "scaffold_samples"})["structuredContent"]["routes"].as_a
        routes.map(&.["action"].as_s).sort!.should eq(%w[create destroy edit index new show update update])

        job_path = File.join(app, "src/jobs/job_sample.cr")
        File.write(job_path, "# mine\n")
        repeated = call_tool(client, "generate_component", {path: app, type: "job", name: "JobSample"})
        repeated["structuredContent"]["createdFiles"].as_a.should be_empty
        repeated["structuredContent"]["skippedFiles"].should eq(["src/jobs/job_sample.cr", "spec/jobs/job_sample_spec.cr"])
        repeated["content"][0]["text"].as_s.should start_with("job JobSample in #{app}: 0 file(s) created, 0 updated, 2 skipped because they exist.\n")
        File.read(job_path).should eq("# mine\n")

        list_of_files = Dir.glob(File.join(app, "**", "*"))
        {
          "controller" => "src/controllers/controller_sample_controller.cr",
          "scaffold"   => "src/controllers/scaffold_sample_controller.cr",
          "api"        => "src/controllers/api/api_sample_controller.cr",
          "mailer"     => "src/mailers/mailer_sample_mailer.cr",
          "auth"       => "src/models/auth_sample.cr",
        }.each do |generator_type, path|
          refused = call_tool(client, "generate_component", {path: app, type: generator_type, name: "#{generator_type}_sample"})
          refused["isError"].should be_true
          refused["content"][0]["text"].as_s.should start_with("#{path} exists. ")
        end
        Dir.glob(File.join(app, "**", "*")).should eq(list_of_files)
      end
    end
  end

  it "refuses a scaffold for the controllers a new application already has" do
    with_mcp_tempdir do |dir|
      with_built_server(dir) do |_, client|
        app = File.join(dir, "my_shop")
        call_tool(client, "create_new_app", {path: app})["isError"]?.should be_nil
        ["application", "home"].each do |name|
          refused = call_tool(client, "generate_component", {path: app, type: "scaffold", name: name, fields: ["title:string"]})
          refused["isError"].should be_true
          refused["content"][0]["text"].as_s.should start_with("src/controllers/#{name}_controller.cr exists. ")
        end
      end
    end
  end

  it "writes every file of a component whose name has 200 letters" do
    with_mcp_tempdir do |dir|
      with_built_server(dir) do |_, client|
        app = File.join(dir, "my_shop")
        call_tool(client, "create_new_app", {path: app})["isError"]?.should be_nil
        AmberCLI::Commands::GenerateCommand::VALID_TYPES.each_with_index do |generator_type, index|
          result = call_tool(client, "generate_component", {path: app, type: generator_type, name: "a#{index}" + "b" * 198})
          result["isError"]?.should be_nil
          result["structuredContent"]["createdFiles"].as_a.should_not be_empty
        end
      end
    end
  end

  it "leaves no line of a new application's routes file unread" do
    with_mcp_tempdir do |dir|
      with_built_server(dir) do |_, client|
        web = File.join(dir, "my_shop")
        call_tool(client, "create_new_app", {path: web})["isError"]?.should be_nil
        call_tool(client, "generate_component", {path: web, type: "api", name: "Pet", fields: ["title:string"]})["isError"]?.should be_nil
        game = File.join(dir, "my_game")
        call_tool(client, "create_new_app", {path: game, type: "game"})["isError"]?.should be_nil
        {web, File.join(game, "relay")}.each do |app|
          listed = call_tool(client, "list_routes", {path: app})["structuredContent"]
          listed["routes"].as_a.should_not be_empty
          listed["unread_lines"].as_a.should be_empty
          errors = IO::Memory.new
          Process.run(BuiltCli.path, ["routes"], chdir: app, error: errors).success?.should be_true
          errors.to_s.should be_empty
        end

        native = File.join(dir, "my_desk")
        call_tool(client, "create_new_app", {path: native, type: "native"})["isError"]?.should be_nil
        call_tool(client, "list_routes", {path: native})["content"][0]["text"].as_s.should start_with("No routes file at ")
      end
    end
  end

  it "goes on serving after a routes file that is nested too deeply" do
    with_mcp_tempdir do |dir|
      Dir.mkdir(File.join(dir, "config"))
      with_built_server(dir) do |_, client|
        LIST_OF_DEEP_ROUTES_FILES.each_value do |(_, source)|
          File.write(File.join(dir, "config", "routes.cr"), source.call(20_000_u16))
          call_tool(client, "list_routes", {path: dir})["content"][0]["text"].as_s.should start_with("Could not read routes: line ")
        end
        client.get("/healthz").body.should eq("ok")
      end
    end
  end

  it "accepts the Origin header of every origin given with --allow-origin, and no other" do
    with_mcp_tempdir do |dir|
      options = ["--allow-origin", "https://mcp.example.com", "--allow-origin=http://desk.example:8080"]
      with_built_server(dir, list_of_options: options) do |_, client|
        {
          "https://mcp.example.com"  => 200,
          "http://desk.example:8080" => 200,
          "http://desk.example"      => 403,
          "https://evil.example.com" => 403,
        }.each do |origin, status_code|
          headers = legacy_headers
          headers["Origin"] = origin
          client.post("/mcp", headers: headers, body: %({"jsonrpc":"2.0","id":1,"method":"ping"})).status_code.should eq(status_code)
        end
      end
    end
  end

  it "answers no preflight, also for an origin given with --allow-origin" do
    with_mcp_tempdir do |dir|
      with_built_server(dir, list_of_options: ["--allow-origin", "https://mcp.example.com"]) do |_, client|
        response = client.exec("OPTIONS", "/mcp", headers: HTTP::Headers{
          "Origin" => "https://mcp.example.com", "Access-Control-Request-Method" => "POST",
        })
        response.status_code.should eq(405)
        response.headers["Allow"].should eq("POST")
        response.headers.has_key?("Access-Control-Allow-Origin").should be_false
      end
    end
  end

  it "refuses at once the longest lists a request can carry" do
    with_mcp_tempdir do |dir|
      with_built_server(dir) do |_, client|
        list_of_actions = (1..300_000).map { |number| "a#{number}" }
        {
          {type: "controller", fields: list_of_actions}                        => "`fields` must have at most 100 entries.",
          {type: "mailer", fields: ["--actions=#{list_of_actions.join(",")}"]} => "--actions must have at most 100 entries.",
        }.each do |given, message|
          within(10.seconds) do
            result = call_tool(client, "generate_component", {path: dir, type: given[:type], name: "Post", fields: given[:fields]})
            result["isError"].should be_true
            result["content"][0]["text"].should eq(message)
            client.get("/healthz").body.should eq("ok")
          end
        end
      end
    end
  end

  it "exits 1 when its options are wrong" do
    {
      ["mcp", "serve", "--port", "0"]                   => "Invalid port '0'. Expected an integer between 1 and 65535.",
      ["mcp", "serve", "extra"]                         => "Unexpected argument 'extra'. Usage: amber mcp serve [options]",
      ["mcp", "serve", "--host", "0.0.0.0"]             => "Refusing to bind 0.0.0.0: ",
      ["mcp", "serve", "--allow-origin", "example.com"] => %(Invalid origin "example.com". ),
    }.each do |command_arguments, message|
      output = IO::Memory.new
      Process.run(BuiltCli.path, command_arguments, output: output, error: output).exit_code.should eq(1)
      output.to_s.should start_with(message)
    end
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
