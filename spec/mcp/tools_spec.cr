require "./spec_helper"
require "../support/deep_routes_files"

# Records the arguments it was asked to run instead of launching a process, so a
# mutating tool's validation can be specced without touching the filesystem.
class RecordingCliRunner < AmberCLI::MCP::CliRunner
  getter invocations = [] of NamedTuple(args: Array(String), chdir: String)
  property outcome : AmberCLI::MCP::CliRunner::Outcome
  # Stands in for what the command does to the files.
  property before_answer : Proc(Nil) = -> { }

  def initialize(@outcome : AmberCLI::MCP::CliRunner::Outcome = AmberCLI::MCP::CliRunner::Outcome.new(0, "done", "")) : Nil
    super(executable: "/nonexistent/amber")
  end

  def run(args : Array(String), chdir : String) : AmberCLI::MCP::CliRunner::Outcome
    @invocations << {args: args, chdir: chdir}
    before_answer.call
    @outcome
  end
end

# Lets other fibers run while its command is under way.
class SlowCliRunner < RecordingCliRunner
  def run(args : Array(String), chdir : String) : AmberCLI::MCP::CliRunner::Outcome
    outcome = super
    sleep 50.milliseconds
    outcome
  end
end

private def arguments(pairs : Hash(String, T)) : AmberCLI::MCP::ToolArguments forall T
  AmberCLI::MCP::ToolArguments.new(pairs.to_json)
end

# Narrows a tool's structured payload, failing the example with a readable
# message rather than a nil assertion when a tool unexpectedly returns none.
private def structured_of(outcome : AmberCLI::MCP::ToolOutcome) : JSON::Any
  payload = outcome.structured
  fail("expected structured content, got none: #{outcome.text}") if payload.nil?
  JSON.parse(payload.to_json)
end

describe AmberCLI::MCP::Tools::AmberVersionTool do
  describe "#call" do
    it "reports the CLI version and the protocol revisions it speaks" do
      outcome = AmberCLI::MCP::Tools::AmberVersionTool.new.call(AmberCLI::MCP::ToolArguments.new)
      outcome.error?.should be_false
      outcome.text.should contain(AmberCLI::VERSION)
      structured = structured_of(outcome)
      structured.as_h.keys.should eq(%w[cliVersion crystalVersion mcpServerName supportedProtocolVersions])
      structured["cliVersion"].should eq(AmberCLI::VERSION)
      structured["supportedProtocolVersions"].should eq(["2026-07-28", "2025-11-25", "2025-06-18"])
    end

    context "at the boundary" do
      it "takes an empty object for no arguments" do
        AmberCLI::MCP::Tools::AmberVersionTool.new.call(AmberCLI::MCP::ToolArguments.new("{ }")).error?.should be_false
      end
    end

    context "just past the boundary" do
      it "refuses an argument, since it takes none" do
        outcome = AmberCLI::MCP::Tools::AmberVersionTool.new.call(arguments({"verbose" => true}))
        outcome.error?.should be_true
        outcome.structured.should be_nil
        outcome.text.should eq(%(Unknown argument "verbose". This tool takes no arguments.))
      end
    end
  end
end

describe AmberCLI::MCP::Tools::ProjectInfoTool do
  describe "#call" do
    it "identifies a scaffolded application and reports its configuration" do
      with_fixture_app do |app|
        outcome = AmberCLI::MCP::Tools::ProjectInfoTool.new.call(arguments({"path" => app}))

        outcome.error?.should be_false
        structured = structured_of(outcome)
        structured["amberApplication"].as_bool.should be_true
        structured["name"].as_s.should eq("fixture_app")
        structured["databaseAdapter"].as_s.should eq("sqlite")
        structured["templateLanguage"].as_s.should eq("ecr")
        structured["amberDependency"].as_s.should eq("2.0.0-beta.2")
        structured["files"]["configRoutes"].as_bool.should be_true
      end
    end

    context "at the boundary" do
      it "reports a plain directory as not an Amber application" do
        with_mcp_tempdir do |dir|
          outcome = AmberCLI::MCP::Tools::ProjectInfoTool.new.call(arguments({"path" => dir}))

          outcome.error?.should be_false
          structured_of(outcome)["amberApplication"].as_bool.should be_false
        end
      end
    end

    context "just past the boundary" do
      it "names a file it could not read" do
        with_fixture_app do |app|
          File.write(File.join(app, ".amber.yml"), "database: [")
          structured = structured_of(AmberCLI::MCP::Tools::ProjectInfoTool.new.call(arguments({"path" => app})))
          structured["databaseAdapter"].raw.should be_nil
          structured["problems"][0].as_s.should start_with("Could not read .amber.yml: ")
        end
      end

      it "says where the Amber application of a game is" do
        with_mcp_tempdir do |dir|
          File.write(File.join(dir, "shard.yml"), "dependencies: {amber_game_kit: {commit: abc}}")
          outcome = AmberCLI::MCP::Tools::ProjectInfoTool.new.call(arguments({"path" => dir}))
          outcome.text.should start_with("#{dir} is an Amber Game Kit game. Its Amber application is the relay in #{dir}/relay.")
          structured_of(outcome)["applicationType"].should eq("game")
        end
      end

      it "fails a path with a null character" do
        outcome = AmberCLI::MCP::Tools::ProjectInfoTool.new.call(arguments({"path" => "/tmp/a\0b"}))
        outcome.text.should eq("`path` must not contain a null character.")
      end

      it "fails a relative path rather than resolving it against the server's cwd" do
        outcome = AmberCLI::MCP::Tools::ProjectInfoTool.new.call(arguments({"path" => "some/relative/path"}))

        outcome.error?.should be_true
        outcome.text.should eq(%(`path` must be absolute, got "some/relative/path".))
      end

      it "fails a missing directory" do
        outcome = AmberCLI::MCP::Tools::ProjectInfoTool.new.call(arguments({"path" => "/nonexistent/amber/app"}))

        outcome.error?.should be_true
        outcome.text.should eq("No such directory: /nonexistent/amber/app")
        outcome.structured.should be_nil
      end
    end
  end
end

# What `list_routes` answers for an application whose routes file is *source*.
private def routes_listed_in(source : String) : AmberCLI::MCP::ToolOutcome
  with_fixture_app do |app|
    File.write(File.join(app, "config", "routes.cr"), source)
    return AmberCLI::MCP::Tools::ListRoutesTool.new.call(arguments({"path" => app}))
  end
  fail "the routes were not listed"
end

describe AmberCLI::MCP::Tools::ListRoutesTool do
  describe "#call" do
    it "lists verb routes and expands resources for the app at the given path" do
      with_fixture_app do |app|
        outcome = AmberCLI::MCP::Tools::ListRoutesTool.new.call(arguments({"path" => app}))

        outcome.error?.should be_false
        routes = structured_of(outcome)["routes"].as_a
        routes.size.should be > 0

        home = routes.find! { |route| route["uri_pattern"].as_s == "/" }
        home["verb"].as_s.should eq("get")
        home["controller"].as_s.should eq("HomeController")
        home["action"].as_s.should eq("index")
        home["pipeline"].as_s.should eq("web")

        routes.any? { |route| route["controller"].as_s == "SessionsController" }.should be_true
        # `resources` expands into the full CRUD set.
        routes.count { |route| route["controller"].as_s == "PostsController" }.should eq(8)
        home.as_h.keys.should eq(%w[verb uri_pattern controller action pipeline scope])
      end
    end

    it "lists what the scaffold generator adds to a new application" do
      with_fixture_app do |app|
        File.write(File.join(app, "config", "routes.cr"), <<-CRYSTAL)
          routes :lean_read do
            get "/pets", PetController, :index
            get "/pets/:id", PetController, :show, constraints: {"id" => :numeric}
          end
          routes :web do
            resources "/pets", PetController, except: [:index, :show]
          end
          CRYSTAL
        routes = structured_of(AmberCLI::MCP::Tools::ListRoutesTool.new.call(arguments({"path" => app})))["routes"].as_a
        routes.map(&.["action"].as_s).should eq(%w[index show new create edit update update destroy])
      end
    end

    it "notes a filter it did not read, and names a line that may draw more routes" do
      with_fixture_app do |app|
        File.write(File.join(app, "config", "routes.cr"), <<-CRYSTAL)
          routes :web do
            resources "/pets", PetController, only: LIST_OF_ACTIONS
            draw_shop
          end
          CRYSTAL
        structured = structured_of(AmberCLI::MCP::Tools::ListRoutesTool.new.call(arguments({"path" => app, "filter" => "pets"})))
        structured["routes"].as_a.map(&.["note"].as_s).should eq(["line 2: filter not read"] * 8)
        structured["unread_lines"].should eq(["line 3: `draw_shop` was not read; any routes it draws are missing"])
      end
    end

    it "names a call beside the routes blocks, and no setting and no pipeline there" do
      structured = structured_of(routes_listed_in(<<-CRYSTAL))
        Amber::Server.configure do |app|
          app.port = 80
          settings.name = "shop"
          pipeline :web do
            plug Amber::Pipe::Logger.new
          end
          admin_routes
          routes :web do
            get "/", HomeController, :index
            shop_routes
          end
        end
        CRYSTAL
      structured["unread_lines"].should eq([
        "line 7: `admin_routes` was not read; any routes it draws are missing",
        "line 10: `shop_routes` was not read; any routes it draws are missing",
      ])
      structured["routes"].as_a.size.should eq(1)
    end

    it "fails with the line when the routes file is not Crystal" do
      with_fixture_app do |app|
        File.write(File.join(app, "config", "routes.cr"), "routes :web do\n  get \"/\", (HomeController, :index\nend")
        outcome = AmberCLI::MCP::Tools::ListRoutesTool.new.call(arguments({"path" => app}))
        outcome.error?.should be_true
        outcome.text.should start_with("Could not read routes: line 2: ")
      end
    end

    context "at the boundary" do
      LIST_OF_DEEP_ROUTES_FILES.each do |shape_name, (link_count, source)|
        it "lists the route of #{shape_name} that is as deep as the limit" do
          structured_of(routes_listed_in(source.call(link_count)))["routes"].as_a.size.should eq(1)
        end
      end

      it "filters by substring" do
        with_fixture_app do |app|
          outcome = AmberCLI::MCP::Tools::ListRoutesTool.new.call(
            arguments({"path" => app, "filter" => "posts"})
          )

          routes = structured_of(outcome)["routes"].as_a
          routes.should_not be_empty
          routes.all? { |route| route["controller"].as_s == "PostsController" }.should be_true
        end
      end

      it "does not depend on the process working directory" do
        with_fixture_app do |app|
          # Proves the path argument is what is used: the server's own cwd is the
          # repository, which has no config/routes.cr of its own.
          before = Dir.current
          outcome = AmberCLI::MCP::Tools::ListRoutesTool.new.call(arguments({"path" => app}))

          Dir.current.should eq(before)
          outcome.error?.should be_false
        end
      end
    end

    context "just past the boundary" do
      LIST_OF_DEEP_ROUTES_FILES.each do |shape_name, (link_count, source)|
        it "fails for #{shape_name} one link longer, and one of any length" do
          [link_count + 1, 4_000_u16].each do |longer_count|
            outcome = routes_listed_in(source.call(longer_count))
            outcome.error?.should be_true
            outcome.text.should match(/\ACould not read routes: line \d+: .*(deep|nesting)/)
          end
        end
      end

      it "fails a missing, null or relative path" do
        tool = AmberCLI::MCP::Tools::ListRoutesTool.new
        tool.call(AmberCLI::MCP::ToolArguments.new).text.should eq("`path` is required and must be a string.")
        tool.call(arguments({"path" => nil})).text.should eq("`path` must be a string, not null.")
        tool.call(arguments({"path" => "app"})).text.should eq(%(`path` must be absolute, got "app".))
        tool.call(arguments({"path" => ""})).text.should eq(%(`path` must be absolute, got "".))
      end

      it "answers an empty list when nothing contains the filter" do
        with_fixture_app do |app|
          outcome = AmberCLI::MCP::Tools::ListRoutesTool.new.call(arguments({"path" => app, "filter" => "absent"}))
          outcome.error?.should be_false
          structured_of(outcome)["routes"].as_a.should be_empty
        end
      end

      it "fails when the directory holds no routes file" do
        with_mcp_tempdir do |dir|
          outcome = AmberCLI::MCP::Tools::ListRoutesTool.new.call(arguments({"path" => dir}))

          outcome.error?.should be_true
          outcome.text.should eq("No routes file at #{dir}/config/routes.cr. Is #{dir} an Amber application?")
          outcome.structured.should be_nil
        end
      end
    end
  end
end

describe AmberCLI::MCP::Tools::ListGeneratorsTool do
  describe "#call" do
    it "enumerates every generator the generate command accepts" do
      outcome = AmberCLI::MCP::Tools::ListGeneratorsTool.new.call(AmberCLI::MCP::ToolArguments.new)

      outcome.error?.should be_false
      structured = structured_of(outcome)
      types = structured["generators"].as_a.map(&.["type"].as_s)
      types.should eq(AmberCLI::Commands::GenerateCommand::VALID_TYPES)
      structured["fieldTypes"].as_a.map(&.as_s).should contain("string")

      scaffold = structured["generators"].as_a.find! { |generator| generator["type"].as_s == "scaffold" }
      scaffold["preview"].as_bool.should be_false
      scaffold.as_h.keys.should eq(%w[type summary preview fieldsFormat fieldsExample])
      scaffold["fieldsFormat"].should eq(AmberCLI::MCP::GeneratorGuide::COLUMNS_FORMAT)
      controller = structured["generators"].as_a.find! { |generator| generator["type"].as_s == "controller" }
      controller["fieldsFormat"].should eq("Action names, one per entry. Without any, the controller gets index.")
      controller["fieldsExample"].should eq(["index", "show"])
      structured["generators"].as_a.select(&.["preview"].as_bool).map(&.["type"].as_s).should eq(%w[api auth])
    end

    context "at the boundary" do
      it "publishes an empty example where fields have no use" do
        structured = structured_of(AmberCLI::MCP::Tools::ListGeneratorsTool.new.call(AmberCLI::MCP::ToolArguments.new))
        structured["generators"].as_a.last["type"].should eq("auth")
        structured["generators"].as_a.last["fieldsExample"].as_a.should be_empty
      end
    end

    context "just past the boundary" do
      it "refuses an argument, since it takes none" do
        outcome = AmberCLI::MCP::Tools::ListGeneratorsTool.new.call(arguments({"type" => "model"}))
        outcome.structured.should be_nil
        outcome.text.should eq(%(Unknown argument "type". This tool takes no arguments.))
      end
    end
  end
end

describe AmberCLI::MCP::Tools::SearchDocsTool do
  describe "#call" do
    it "finds a term in the bundled documentation" do
      outcome = AmberCLI::MCP::Tools::SearchDocsTool.new.call(arguments({"query" => "amber"}))

      outcome.error?.should be_false
      matches = structured_of(outcome)["matches"].as_a
      matches.should_not be_empty
      matches.first["document"].as_s.should_not be_empty
      matches.first["lineNumber"].as_i.should be > 0
    end

    context "at the boundary" do
      it "reports no matches without failing" do
        outcome = AmberCLI::MCP::Tools::SearchDocsTool.new.call(
          arguments({"query" => "zzz-no-such-term-zzz"})
        )

        outcome.error?.should be_false
        structured_of(outcome)["matches"].as_a.should be_empty
        structured_of(outcome)["moreMatches"].should eq(false)
        outcome.text.should start_with(%(No matches for "zzz-no-such-term-zzz" in README.md, ))
      end

      it "honors both advertised limits" do
        [1, 25].each do |limit|
          result = AmberCLI::MCP::Tools::SearchDocsTool.new.call(arguments({"query" => "amber", "limit" => limit}))
          structured_of(result)["matches"].as_a.size.should eq(limit)
          structured_of(result)["moreMatches"].should eq(true)
          result.text.should start_with(%(The first #{limit} matches for "amber"; there are more))
        end
      end
    end

    context "just past the boundary" do
      it "rejects limits outside the schema and a missing query" do
        tool = AmberCLI::MCP::Tools::SearchDocsTool.new
        [-1, 0, 26, 255, 256, 4_294_967_296].each do |limit|
          result = tool.call(arguments({"query" => "amber", "limit" => limit}))
          result.text.should eq("`limit` must be an integer from 1 to 25.")
          result.structured.should be_nil
          result.error?.should be_true
        end
        tool.call(AmberCLI::MCP::ToolArguments.new).text.should eq("`query` is required and must be a string.")
      end

      it "rejects a blank query" do
        outcome = AmberCLI::MCP::Tools::SearchDocsTool.new.call(arguments({"query" => "  "}))
        outcome.error?.should be_true
        outcome.text.should eq("`query` must not be blank.")
      end
    end
  end
end

describe AmberCLI::MCP::Tools::ReadDocTool do
  describe "#call" do
    it "lists the corpus when called with no id" do
      outcome = AmberCLI::MCP::Tools::ReadDocTool.new.call(AmberCLI::MCP::ToolArguments.new)

      outcome.error?.should be_false
      structured_of(outcome)["documents"].as_a.map(&.["id"].as_s).should contain("README.md")
    end

    context "at the boundary" do
      it "returns a document's full text" do
        outcome = AmberCLI::MCP::Tools::ReadDocTool.new.call(arguments({"id" => "README.md"}))

        outcome.error?.should be_false
        outcome.text.should contain("Amber")
        structured_of(outcome)["id"].as_s.should eq("README.md")
      end
    end

    context "just past the boundary" do
      it "does not take a null id for a missing one" do
        outcome = AmberCLI::MCP::Tools::ReadDocTool.new.call(arguments({"id" => nil}))
        outcome.error?.should be_true
        outcome.text.should eq("`id` must be a string, not null.")
      end

      it "fails an unknown id" do
        outcome = AmberCLI::MCP::Tools::ReadDocTool.new.call(arguments({"id" => "docs/nope.md"}))

        outcome.error?.should be_true
        outcome.text.should eq(%(Unknown document "docs/nope.md". Available: #{AmberCLI::MCP::DocumentIndex.ids.join(", ")}))
        outcome.structured.should be_nil
      end
    end
  end
end

describe AmberCLI::MCP::Tools::CreateNewAppTool do
  describe "#call" do
    it "is advertised as mutating" do
      AmberCLI::MCP::Tools::CreateNewAppTool.new.mutating?.should be_true
    end

    it "runs the CLI non-interactively and without dependency installation by default" do
      with_mcp_tempdir do |dir|
        runner = RecordingCliRunner.new
        outcome = AmberCLI::MCP::Tools::CreateNewAppTool.new(runner).call(
          arguments({"path" => File.join(dir, "my_app"), "database" => "sqlite"})
        )

        outcome.error?.should be_false
        runner.invocations.size.should eq(1)
        invocation = runner.invocations.first
        invocation[:args].should eq(["new", "my_app", "--assume-yes", "--skip-agent-setup", "--type=web", "--database=sqlite", "--no-deps"])
        invocation[:chdir].should eq(dir)
      end
    end

    context "at the boundary" do
      it "passes every database of a web application, and the other types without one" do
        with_mcp_tempdir do |dir|
          runner = RecordingCliRunner.new
          tool = AmberCLI::MCP::Tools::CreateNewAppTool.new(runner)
          AmberCLI::Commands::NewCommand::VALID_DATABASES.each do |database|
            tool.call(arguments({"path" => File.join(dir, database), "database" => database, "install_dependencies" => true})).error?.should be_false
            runner.invocations.last[:args].should eq(["new", database, "--assume-yes", "--skip-agent-setup", "--type=web", "--database=#{database}"])
          end
          ["native", "game"].each do |type|
            tool.call(arguments({"path" => File.join(dir, "my_#{type}"), "type" => type, "install_dependencies" => false})).error?.should be_false
            runner.invocations.last[:args].should eq(["new", "my_#{type}", "--assume-yes", "--skip-agent-setup", "--type=#{type}"])
          end
        end
      end

      it "lets one of two simultaneous calls for a path create it" do
        with_mcp_tempdir do |dir|
          runner = SlowCliRunner.new
          tool = AmberCLI::MCP::Tools::CreateNewAppTool.new(runner)
          outcomes = Channel(AmberCLI::MCP::ToolOutcome).new(2)
          target = File.join(dir, "demo")
          2.times { spawn(name: "MCP create") { outcomes.send(tool.call(arguments({"path" => target}))) } }
          list_of_outcomes = [outcomes.receive, outcomes.receive]
          runner.invocations.size.should eq(1)
          list_of_outcomes.count(&.error?).should eq(1)
          refused = list_of_outcomes.find!(&.error?)
          refused.text.should eq("Refusing to scaffold into an existing path: #{target} already exists. Choose a path that does not exist yet.")
        end
      end
    end

    context "just past the boundary" do
      it "refuses traversal before expansion, a missing path and a dangling symlink" do
        with_mcp_tempdir do |dir|
          runner = RecordingCliRunner.new
          tool = AmberCLI::MCP::Tools::CreateNewAppTool.new(runner)
          tool.call(AmberCLI::MCP::ToolArguments.new).text.should eq("`path` is required and must be a string.")
          tool.call(arguments({"path" => "#{dir}/sub/../demo"})).text.should eq("`path` must not contain parent directory segments.")
          link = File.join(dir, "link")
          File.symlink(File.join(dir, "absent"), link)
          tool.call(arguments({"path" => link})).text.should eq("Refusing to scaffold into an existing path: #{link} already exists. Choose a path that does not exist yet.")
          runner.invocations.should be_empty
        end
      end

      it "refuses a target directory that already exists" do
        with_mcp_tempdir do |dir|
          runner = RecordingCliRunner.new
          outcome = AmberCLI::MCP::Tools::CreateNewAppTool.new(runner).call(arguments({"path" => dir}))

          outcome.error?.should be_true
          outcome.text.should eq("Refusing to scaffold into an existing path: #{dir} already exists. Choose a path that does not exist yet.")
          runner.invocations.should be_empty
        end
      end

      it "refuses a target file that already exists" do
        with_mcp_tempdir do |dir|
          target = File.join(dir, "taken")
          File.write(target, "occupied")

          runner = RecordingCliRunner.new
          outcome = AmberCLI::MCP::Tools::CreateNewAppTool.new(runner).call(arguments({"path" => target}))

          outcome.error?.should be_true
          outcome.text.should eq("Refusing to scaffold into an existing path: #{target} already exists. Choose a path that does not exist yet.")
          runner.invocations.should be_empty
        end
      end

      it "refuses a relative path" do
        runner = RecordingCliRunner.new
        outcome = AmberCLI::MCP::Tools::CreateNewAppTool.new(runner).call(arguments({"path" => "my_app"}))

        outcome.error?.should be_true
        outcome.text.should eq(%(`path` must be absolute, got "my_app".))
        runner.invocations.should be_empty
      end

      it "refuses a parent directory that does not exist" do
        runner = RecordingCliRunner.new
        outcome = AmberCLI::MCP::Tools::CreateNewAppTool.new(runner).call(
          arguments({"path" => "/nonexistent/parent/my_app"})
        )

        outcome.error?.should be_true
        outcome.text.should eq("Parent directory does not exist: /nonexistent/parent")
        runner.invocations.should be_empty
      end

      it "refuses what the command would refuse, before it starts" do
        with_mcp_tempdir do |dir|
          runner = RecordingCliRunner.new
          tool = AmberCLI::MCP::Tools::CreateNewAppTool.new(runner)
          spaced = File.join(dir, "my apps")
          Dir.mkdir(spaced)
          {
            {"path" => "#{dir}/9lives"} => %("9lives" cannot name an application: use letters, digits, underscores (_) and dashes (-), starting with a letter. The name also names the app's databases.),
            {"path" => "#{dir}/demo__game", "type" => "game"} => "'demo__game' cannot name a game: use letters, digits and single underscores or dashes, starting with a letter (my_game, my-game and MyGame all work; MyGame becomes my_game).",
            {"path" => "#{spaced}/shop"} => "Path and project name can't contain a space. Replace spaces with underscores or dashes: #{spaced}/shop should be #{dir}/my_apps/shop",
            {"path" => "#{dir}/shop", "type" => "desktop"} => %(Invalid `type` "desktop". Allowed: web, native, game),
            {"path" => "#{dir}/shop", "type" => "native", "database" => "pg"} => "`database` applies to web applications only; a native application has its storage set by its type.",
          }.each do |pairs, message|
            outcome = tool.call(arguments(pairs))
            outcome.error?.should be_true
            outcome.text.should eq(message)
          end
          outcome = tool.call(arguments({"path" => "#{dir}/shop", "type" => "game", "install_dependencies" => true}))
          outcome.text.should eq("`install_dependencies` applies to web applications only; a game application installs its dependencies in a setup step of its own, which its README describes.")
          runner.invocations.should be_empty
          Dir.children(dir).should eq(["my apps"])
        end
      end

      it "reports a command past its deadline and keeps the files it wrote" do
        with_mcp_tempdir do |dir|
          target = File.join(dir, "my_app")
          runner = RecordingCliRunner.new(AmberCLI::MCP::CliRunner::Outcome.new(-1, "started", "slow network", true))
          runner.before_answer = -> { File.write(File.join(target, "shard.yml"), "name: my_app") }
          outcome = AmberCLI::MCP::Tools::CreateNewAppTool.new(runner).call(arguments({"path" => target}))
          outcome.error?.should be_true
          outcome.structured.should be_nil
          outcome.text.should eq("amber new my_app --assume-yes --skip-agent-setup --type=web --no-deps timed out and was killed. " \
                                 "Partial output:\nstarted\nslow network\n" \
                                 "The files written so far are in #{target}. Remove that directory before trying the same path again.")
          File.exists?(File.join(target, "shard.yml")).should be_true
        end
      end

      it "refuses an unknown database" do
        with_mcp_tempdir do |dir|
          runner = RecordingCliRunner.new
          outcome = AmberCLI::MCP::Tools::CreateNewAppTool.new(runner).call(
            arguments({"path" => File.join(dir, "app"), "database" => "oracle"})
          )

          outcome.error?.should be_true
          outcome.text.should eq(%(Invalid `database` "oracle". Allowed: pg, mysql, sqlite))
          runner.invocations.should be_empty
        end
      end

      it "reports a failing child process as a tool failure rather than raising" do
        with_mcp_tempdir do |dir|
          runner = RecordingCliRunner.new(
            AmberCLI::MCP::CliRunner::Outcome.new(1, "", "boom")
          )
          outcome = AmberCLI::MCP::Tools::CreateNewAppTool.new(runner).call(
            arguments({"path" => File.join(dir, "my_app")})
          )

          outcome.error?.should be_true
          outcome.text.should eq("amber new my_app --assume-yes --skip-agent-setup --type=web --no-deps failed with exit code 1:\nboom\nNothing was created.")
          Dir.empty?(dir).should be_true
        end
      end
    end
  end
end

describe AmberCLI::MCP::Tools::GenerateComponentTool do
  describe "#call" do
    it "is advertised as mutating" do
      AmberCLI::MCP::Tools::GenerateComponentTool.new.mutating?.should be_true
    end

    context "at the boundary" do
      it "runs the generator in the application directory" do
        with_fixture_app do |app|
          runner = RecordingCliRunner.new
          outcome = AmberCLI::MCP::Tools::GenerateComponentTool.new(runner).call(
            arguments({"path" => app, "type" => "model", "name" => "User", "fields" => ["name:string"]})
          )

          outcome.error?.should be_false
          invocation = runner.invocations.first
          invocation[:args].should eq(["generate", "model", "User", "name:string"])
          invocation[:chdir].should eq(File.expand_path(app))
        end
      end

      it "reports each file as created, updated or skipped" do
        with_fixture_app do |app|
          said = "Generating scaffold: Pet\n\e[96mCreated: src/models/pet.cr\e[0m\nSkipped (exists): spec/support/csrf_helpers.cr\n" \
                 "Updated: src/app.cr (ApplicationController now loads before the other controllers)\n"
          runner = RecordingCliRunner.new(AmberCLI::MCP::CliRunner::Outcome.new(0, said, ""))
          runner.before_answer = -> { File.write(File.join(app, "config", "routes.cr"), "changed") }
          outcome = AmberCLI::MCP::Tools::GenerateComponentTool.new(runner).call(arguments({"path" => app, "type" => "scaffold", "name" => "Pet"}))
          outcome.text.should start_with("scaffold Pet in #{app}: 1 file(s) created, 2 updated, 1 skipped because they exist. " \
                                         "The files are written but not compiled. Check them in #{app} with: crystal build --no-codegen MAIN_FILE\n")
          structured = structured_of(outcome)
          structured["createdFiles"].should eq(["src/models/pet.cr"])
          structured["updatedFiles"].should eq(["src/app.cr", "config/routes.cr"])
          structured["skippedFiles"].should eq(["spec/support/csrf_helpers.cr"])
          structured["outputComplete"].should eq(true)
          structured["checkCommand"]?.should be_nil
        end
      end

      it "gives the command that compiles the application, quoted, and none after a migration" do
        {
          {"fixture_app", "src/models/pet.cr"}        => "crystal build --no-codegen src/fixture_app.cr",
          {"it's", "src/views/pet/index.ecr"}         => "crystal build --no-codegen 'src/it'\"'\"'s.cr'",
          {"fixture_app", "db/migrations/1_pets.sql"} => nil,
        }.each do |(app_name, created_file), check_command|
          with_fixture_app(app_name) do |app|
            File.write(File.join(app, "src", "#{app_name}.cr"), "")
            runner = RecordingCliRunner.new(AmberCLI::MCP::CliRunner::Outcome.new(0, "Created: #{created_file}\n", ""))
            outcome = AmberCLI::MCP::Tools::GenerateComponentTool.new(runner).call(arguments({"path" => app, "type" => "model", "name" => "Pet"}))
            structured_of(outcome)["checkCommand"]?.try(&.as_s).should eq(check_command)
            outcome.text.includes?("not compiled").should eq(!check_command.nil?)
          end
        end
      end

      it "runs two simultaneous generators one after the other" do
        with_fixture_app do |app|
          runner = SlowCliRunner.new
          running = 0
          most_at_once = 0
          runner.before_answer = -> do
            running += 1
            most_at_once = Math.max(most_at_once, running)
            sleep 20.milliseconds
            running -= 1
          end
          tool = AmberCLI::MCP::Tools::GenerateComponentTool.new(runner)
          outcomes = Channel(AmberCLI::MCP::ToolOutcome).new(2)
          ["Pet", "Owner"].each do |component_name|
            spawn(name: "MCP generate") { outcomes.send(tool.call(arguments({"path" => app, "type" => "job", "name" => component_name}))) }
          end
          2.times { outcomes.receive.error?.should be_false }
          runner.invocations.size.should eq(2)
          most_at_once.should eq(1)
        end
      end

      it "passes each option list_generators advertises for the type" do
        with_fixture_app do |app|
          runner = RecordingCliRunner.new
          tool = AmberCLI::MCP::Tools::GenerateComponentTool.new(runner)
          {
            "job"    => ["--queue=mailers", "--max-retries=5"],
            "mailer" => ["--actions=welcome,notify"],
          }.each do |kind, options|
            tool.call(arguments({"path" => app, "type" => kind, "name" => "Post", "fields" => options})).error?.should be_false
            runner.invocations.last[:args].should eq(["generate", kind, "Post"] + options)
          end
        end
      end

      it "passes every registered generator type to the CLI" do
        with_fixture_app do |app|
          runner = RecordingCliRunner.new
          tool = AmberCLI::MCP::Tools::GenerateComponentTool.new(runner)
          AmberCLI::Commands::GenerateCommand::VALID_TYPES.each do |kind|
            tool.call(arguments({"path" => app, "type" => kind, "name" => "Post"})).error?.should be_false
            runner.invocations.last[:args].should eq(["generate", kind, "Post"])
          end
        end
      end
    end

    context "just past the boundary" do
      it "rejects missing fields and traversal in the project, component or action" do
        with_fixture_app do |app|
          runner = RecordingCliRunner.new
          tool = AmberCLI::MCP::Tools::GenerateComponentTool.new(runner)
          tool.call(AmberCLI::MCP::ToolArguments.new).text.should eq("`path` is required and must be a string.")
          tool.call(arguments({"path" => app})).text.should eq("`type` is required and must be a string.")
          tool.call(arguments({"path" => app, "type" => "model"})).text.should eq("`name` is required and must be a string.")
          tool.call(arguments({"path" => "#{app}/sub/../", "type" => "model", "name" => "Post"})).text.should eq("`path` must not contain parent directory segments.")
          ["../Post", "..\\Post", "--help"].each do |component|
            result = tool.call(arguments({"path" => app, "type" => "model", "name" => component}))
            result.text.should eq("`name` must be letters and digits, with single underscores between words, starting with a letter; got #{component.inspect}.")
          end
          {
            "model"      => "--help",
            "controller" => "../edit",
            "mailer"     => "--queue=mailers",
            "job"        => "--queue",
            "channel"    => "--topics=a",
          }.each do |kind, field|
            result = tool.call(arguments({"path" => app, "type" => kind, "name" => "Post", "fields" => [field]}))
            result.error?.should be_true
            result.text.should contain(field.inspect)
          end
          runner.invocations.should be_empty
        end
      end

      it "refuses a generator whose main file is there, by the name of the file" do
        with_fixture_app do |app|
          Dir.mkdir_p(File.join(app, "src", "controllers"))
          File.write(File.join(app, "src", "controllers", "pet_controller.cr"), "")
          runner = RecordingCliRunner.new
          outcome = AmberCLI::MCP::Tools::GenerateComponentTool.new(runner).call(arguments({"path" => app, "type" => "scaffold", "name" => "Pet"}))
          outcome.error?.should be_true
          outcome.text.should start_with("src/controllers/pet_controller.cr exists. ")
          runner.invocations.should be_empty
        end
      end

      it "refuses to generate into a directory that is not an Amber application" do
        with_mcp_tempdir do |dir|
          runner = RecordingCliRunner.new
          outcome = AmberCLI::MCP::Tools::GenerateComponentTool.new(runner).call(
            arguments({"path" => dir, "type" => "model", "name" => "User"})
          )

          outcome.error?.should be_true
          outcome.text.should eq("#{dir} does not look like an Amber application (no .amber.yml and no amber dependency in shard.yml). Refusing to generate into it.")
          runner.invocations.should be_empty
        end
      end

      it "refuses a directory that does not exist" do
        runner = RecordingCliRunner.new
        outcome = AmberCLI::MCP::Tools::GenerateComponentTool.new(runner).call(arguments({"path" => "/nonexistent/app", "type" => "model", "name" => "User"}))
        outcome.text.should eq("No such directory: /nonexistent/app")
        runner.invocations.should be_empty
      end

      it "reports a failed and a late command with everything they said" do
        with_fixture_app do |app|
          {
            AmberCLI::MCP::CliRunner::Outcome.new(1, "half", "boom")        => "amber generate job Send failed with exit code 1:\nhalf\nboom",
            AmberCLI::MCP::CliRunner::Outcome.new(-1, "half", "slow", true) => "amber generate job Send timed out and was killed. Partial output:\nhalf\nslow",
          }.each do |ending, message|
            outcome = AmberCLI::MCP::Tools::GenerateComponentTool.new(RecordingCliRunner.new(ending)).call(arguments({"path" => app, "type" => "job", "name" => "Send"}))
            outcome.error?.should be_true
            outcome.structured.should be_nil
            outcome.text.should eq(message)
          end
        end
      end

      it "refuses an unknown generator" do
        with_fixture_app do |app|
          runner = RecordingCliRunner.new
          outcome = AmberCLI::MCP::Tools::GenerateComponentTool.new(runner).call(
            arguments({"path" => app, "type" => "widget", "name" => "User"})
          )

          outcome.error?.should be_true
          outcome.text.should eq(%(Unknown generator "widget". Available: #{AmberCLI::Commands::GenerateCommand::VALID_TYPES.join(", ")}))
          runner.invocations.should be_empty
        end
      end

      it "refuses a name that is not a single token" do
        with_fixture_app do |app|
          runner = RecordingCliRunner.new
          outcome = AmberCLI::MCP::Tools::GenerateComponentTool.new(runner).call(
            arguments({"path" => app, "type" => "model", "name" => "User Profile"})
          )

          outcome.error?.should be_true
          outcome.text.should eq(%(`name` must be letters and digits, with single underscores between words, starting with a letter; got "User Profile".))
          runner.invocations.should be_empty
        end
      end
    end
  end
end

describe AmberCLI::MCP::ToolRegistry do
  it "publishes the standard hints of each tool on the wire" do
    definitions = JSON.parse(AmberCLI::MCP::ToolRegistry.default.list_of_definitions.to_json).as_a.index_by(&.["name"].as_s)
    reading = {"readOnlyHint" => true, "destructiveHint" => false, "idempotentHint" => true, "openWorldHint" => false}
    writing = {"readOnlyHint" => false, "destructiveHint" => true, "idempotentHint" => false}
    definitions.each do |tool_name, definition|
      expected = case tool_name
                 when "create_new_app"     then writing.merge({"openWorldHint" => true})
                 when "generate_component" then writing.merge({"openWorldHint" => false})
                 else                           reading
                 end
      definition["annotations"].should eq(expected)
      definition["_meta"]?.should be_nil
      definition["inputSchema"]["additionalProperties"].should eq(false)
    end
    definitions["search_docs"]["inputSchema"]["properties"]["limit"].should eq(
      {"description" => "How many matches to return. Defaults to 25.", "type" => "integer", "minimum" => 1, "maximum" => 25})
  end

  it "publishes the largest number of entries of every list a tool takes" do
    list_of_limits = JSON.parse(AmberCLI::MCP::ToolRegistry.default.list_of_definitions.to_json).as_a.flat_map do |definition|
      list_of_lists = definition["inputSchema"]["properties"].as_h.select { |_, property| property["type"] == "array" }
      list_of_lists.map { |property_name, property| {definition["name"].as_s, property_name, property["maxItems"]?.try(&.as_i)} }
    end
    list_of_limits.should eq([{"generate_component", "fields", 100}])
  end

  it "requires an explicit path on every application-scoped tool" do
    registry = AmberCLI::MCP::ToolRegistry.default

    ["project_info", "list_routes", "create_new_app", "generate_component"].each do |name|
      tool = registry[name]? || fail("missing #{name}")
      required = tool.definition.inputSchema.required || fail("missing required fields")
      required.should contain("path")
    end
  end
end

describe AmberCLI::MCP::ToolRegistry do
  describe "#register" do
    it "grows once per distinct tool and replaces a duplicate in place" do
      registry = AmberCLI::MCP::ToolRegistry.new
      registry.size.should be_a(UInt32)
      registry.size.should eq(0_u32)
      first = AmberCLI::MCP::Tools::ReadDocTool.new
      registry.register(first).should be(first)
      registry.size.should eq(1_u32)
      registry["read_doc"]?.should be(first)
      registry.register(AmberCLI::MCP::Tools::SearchDocsTool.new)
      registry.size.should eq(2_u32)
      replacement = AmberCLI::MCP::Tools::ReadDocTool.new
      registry.register(replacement)
      registry.list_of_tool_names.should eq(["read_doc", "search_docs"])
      registry.size.should eq(2_u32)
      registry["read_doc"]?.should be(replacement)
    end

    context "at the boundary" do
      it "exposes all eight default definitions and their standard annotations" do
        registry = AmberCLI::MCP::ToolRegistry.default
        registry.size.should eq(8_u32)
        registry.list_of_definitions.map(&.name).should eq(registry.list_of_tool_names)
        registry.list_of_definitions.select(&.annotations.try(&.destructiveHint)).map(&.name).should eq(["create_new_app", "generate_component"])
      end
    end

    context "just past the boundary" do
      it "leaves the registry unchanged after a missing lookup" do
        registry = AmberCLI::MCP::ToolRegistry.default
        registry[""]?.should be_nil
        registry.size.should eq(8_u32)
      end
    end
  end
end

describe AmberCLI::MCP::ToolOutcome do
  describe ".data" do
    it "renders the typed payload exactly once in a fenced block" do
      payload = AmberCLI::MCP::ToolOutcome::Document.new("a", "body")
      outcome = AmberCLI::MCP::ToolOutcome.data("Read", payload)
      outcome.text.should eq("Read\n\n```json\n#{payload.to_pretty_json}\n```")
      outcome.structured.should eq(payload)
    end

    context "at the boundary" do
      it "keeps an empty list as an array inside an object" do
        library = AmberCLI::MCP::ToolOutcome::Library.new([] of AmberCLI::MCP::DocumentIndex::Entry)
        AmberCLI::MCP::ToolOutcome.data("Empty", library).structured.to_json.should eq(%({"documents":[]}))
        routes = AmberCLI::MCP::ToolOutcome::RouteTable.new([] of AmberCLI::MCP::ToolOutcome::Route, [] of String)
        AmberCLI::MCP::ToolOutcome.data("Empty", routes).structured.to_json.should eq(%({"routes":[],"unread_lines":[]}))
      end
    end

    context "just past the boundary" do
      it "does not fabricate data for text-only output" do
        AmberCLI::MCP::ToolOutcome.new("Empty").structured.should be_nil
      end
    end
  end

  describe ".failure" do
    it "reports the tool's error text" do
      result = AmberCLI::MCP::ToolOutcome.failure("Rejected")
      result.text.should eq("Rejected")
      result.error?.should be_true
    end

    context "at the boundary" do
      it "preserves the failure flag even for an empty message" do
        AmberCLI::MCP::ToolOutcome.failure("").error?.should be_true
      end
    end

    context "just past the boundary" do
      it "never leaks a previous success into a failed result" do
        failure = AmberCLI::MCP::ToolOutcome.failure("no result")
        failure.structured.should be_nil
        AmberCLI::MCP::ToolOutcome.new("ok").error?.should be_false
      end
    end
  end
end

describe AmberCLI::MCP::ToolOutcome do
  describe ".failed_command" do
    it "gives the exit code and everything the command said" do
      outcome = AmberCLI::MCP::ToolOutcome.failed_command("amber new x", AmberCLI::MCP::CliRunner::Outcome.new(3, "out", "err"))
      outcome.error?.should be_true
      outcome.text.should eq("amber new x failed with exit code 3:\nout\nerr")
    end

    context "at the boundary" do
      it "reports a command that said nothing" do
        AmberCLI::MCP::ToolOutcome.failed_command("amber new x", AmberCLI::MCP::CliRunner::Outcome.new(1, "", "")).text
          .should eq("amber new x failed with exit code 1:\n")
      end
    end

    context "just past the boundary" do
      it "gives no exit code for a command that was ended at its deadline" do
        outcome = AmberCLI::MCP::ToolOutcome.failed_command("amber new x", AmberCLI::MCP::CliRunner::Outcome.new(-1, "half", "", true))
        outcome.text.should eq("amber new x timed out and was killed. Partial output:\nhalf")
        outcome.structured.should be_nil
      end
    end
  end
end
