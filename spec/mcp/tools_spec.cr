require "./spec_helper"

# Records the arguments it was asked to run instead of launching a process, so a
# mutating tool's validation can be specced without touching the filesystem.
class RecordingCliRunner < AmberCLI::MCP::CliRunner
  getter invocations = [] of NamedTuple(args: Array(String), chdir: String)
  property outcome : AmberCLI::MCP::CliRunner::Outcome

  def initialize(@outcome : AmberCLI::MCP::CliRunner::Outcome = AmberCLI::MCP::CliRunner::Outcome.new(0, "done", "")) : Nil
    super(executable: "/nonexistent/amber")
  end

  def run(args : Array(String), chdir : String) : AmberCLI::MCP::CliRunner::Outcome
    @invocations << {args: args, chdir: chdir}
    @outcome
  end
end

private def arguments(pairs : Hash(String, T)) : AmberCLI::MCP::ToolArguments forall T
  AmberCLI::MCP::ToolArguments.from_json(pairs.to_json)
end

# Narrows a tool's structured payload, failing the example with a readable
# message rather than a nil assertion when a tool unexpectedly returns none.
private def structured_of(outcome : AmberCLI::MCP::ToolOutcome) : JSON::Any
  payload = outcome.structured
  fail("expected structured content, got none: #{outcome.text}") if payload.nil?
  JSON.parse(payload.to_json)
end

# :ditto:
private def annotations_of(tool : MCProtocol::Tool) : Hash(String, JSON::Any)
  meta = tool.meta
  fail("expected annotations on #{tool.name}") if meta.nil?
  meta
end

describe AmberCLI::MCP::Tools::AmberVersionTool do
  it "reports the CLI version and the protocol revisions it speaks" do
    outcome = AmberCLI::MCP::Tools::AmberVersionTool.new.call(AmberCLI::MCP::ToolArguments.new)

    outcome.error?.should be_false
    outcome.text.should contain(AmberCLI::VERSION)
    structured = structured_of(outcome)
    structured["cliVersion"].as_s.should eq(AmberCLI::VERSION)
    structured["supportedProtocolVersions"].as_a.map(&.as_s).should contain("2026-07-28")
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
        routes.count { |route| route["controller"].as_s == "PostsController" }.should be > 4
      end
    end

    context "at the boundary" do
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
  it "enumerates every generator the generate command accepts" do
    outcome = AmberCLI::MCP::Tools::ListGeneratorsTool.new.call(AmberCLI::MCP::ToolArguments.new)

    outcome.error?.should be_false
    structured = structured_of(outcome)
    types = structured["generators"].as_a.map(&.["type"].as_s)
    types.should eq(AmberCLI::Commands::GenerateCommand::VALID_TYPES)
    structured["fieldTypes"].as_a.map(&.as_s).should contain("string")

    scaffold = structured["generators"].as_a.find! { |generator| generator["type"].as_s == "scaffold" }
    scaffold["preview"].as_bool.should be_false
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
      end

      it "honors both advertised limits" do
        [1, 25].each do |limit|
          result = AmberCLI::MCP::Tools::SearchDocsTool.new.call(arguments({"query" => "amber", "limit" => limit}))
          structured_of(result)["matches"].as_a.size.should eq(limit)
        end
      end
    end

    context "just past the boundary" do
      it "rejects limits outside the schema and a missing query" do
        tool = AmberCLI::MCP::Tools::SearchDocsTool.new
        [0, 26].each do |limit|
          result = tool.call(arguments({"query" => "amber", "limit" => limit}))
          result.text.should eq("`limit` must be between 1 and 25.")
          result.structured.should be_nil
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
        invocation[:args].should eq(["new", "my_app", "--assume-yes", "--skip-agent-setup", "--database=sqlite", "--no-deps"])
        invocation[:chdir].should eq(dir)
      end
    end

    context "at the boundary" do
      it "allows a new child with every supported database and application type" do
        with_mcp_tempdir do |dir|
          runner = RecordingCliRunner.new
          tool = AmberCLI::MCP::Tools::CreateNewAppTool.new(runner)
          %w[pg mysql sqlite].zip(%w[web native game]).each do |db, kind|
            result = tool.call(arguments({"path" => File.join(dir, "demo"), "database" => db, "type" => kind, "install_dependencies" => true}))
            result.error?.should be_false
            runner.invocations.last[:args].should eq(["new", "demo", "--assume-yes", "--skip-agent-setup", "--database=#{db}", "--type=#{kind}"])
          end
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
          outcome.text.should eq("amber new my_app --assume-yes --skip-agent-setup --no-deps failed with exit code 1:\nboom")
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

      it "passes each option list_generators advertises for the type" do
        with_fixture_app do |app|
          runner = RecordingCliRunner.new
          tool = AmberCLI::MCP::Tools::GenerateComponentTool.new(runner)
          {
            "job"     => ["--queue=mailers", "--max-retries=5"],
            "mailer"  => ["--actions=welcome,notify"],
            "channel" => ["--topics=a,b"],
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
            result.text.should eq("`name` must be a component identifier, got #{component.inspect}.")
          end
          result = tool.call(arguments({"path" => app, "type" => "controller", "name" => "Post", "fields" => ["../edit"]}))
          result.text.should eq(%(Invalid field or action: "../edit".))
          {
            "model"      => "--help",
            "controller" => "-h",
            "mailer"     => "--queue=mailers",
            "job"        => "--queue",
            "channel"    => "--topicsX=a",
          }.each do |kind, field|
            result = tool.call(arguments({"path" => app, "type" => kind, "name" => "Post", "fields" => [field]}))
            result.text.should eq("Invalid field or action: #{field.inspect}.")
          end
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
          outcome.text.should eq(%(`name` must be a single non-blank token, got "User Profile".))
          runner.invocations.should be_empty
        end
      end
    end
  end
end

describe AmberCLI::MCP::ToolRegistry do
  it "advertises read-only and destructive hints so a host can gate the writers" do
    registry = AmberCLI::MCP::ToolRegistry.default

    definitions = registry.definitions.index_by(&.name)
    read_only = annotations_of(definitions["list_routes"])["annotations"]
    read_only["readOnlyHint"].as_bool.should be_true
    read_only["destructiveHint"].as_bool.should be_false

    mutating = annotations_of(definitions["create_new_app"])["annotations"]
    mutating["readOnlyHint"].as_bool.should be_false
    mutating["destructiveHint"].as_bool.should be_true
  end

  it "requires an explicit path on every application-scoped tool" do
    registry = AmberCLI::MCP::ToolRegistry.default

    ["project_info", "list_routes", "create_new_app", "generate_component"].each do |name|
      tool = registry[name]? || fail("missing #{name}")
      required = tool.input_schema.required || fail("missing required fields")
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
      registry.names.should eq(["read_doc", "search_docs"])
      registry.size.should eq(2_u32)
      registry["read_doc"]?.should be(replacement)
    end

    context "at the boundary" do
      it "exposes all eight default definitions and their standard annotations" do
        registry = AmberCLI::MCP::ToolRegistry.default
        registry.size.should eq(8_u32)
        registry.definitions.map(&.name).should eq(registry.names)
        registry.definitions.select(&.annotations.try(&.destructiveHint)).map(&.name).should eq(["create_new_app", "generate_component"])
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
        routes = AmberCLI::MCP::ToolOutcome::RouteTable.new([] of AmberCLI::MCP::ToolOutcome::Route)
        AmberCLI::MCP::ToolOutcome.data("Empty", routes).structured.to_json.should eq(%({"routes":[]}))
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
