require "./spec_helper"

describe AmberCLI::Commands::RoutesCommand do
  describe "#parse_routes" do
    it "reads a specific application's routes in declaration order" do
      with_fixture_app do |root|
        command = AmberCLI::Commands::RoutesCommand.new("routes")
        command.routes.should be_empty
        command.parse_routes(File.join(root, "config", "routes.cr"))
        command.routes.first["URI Pattern"].should eq("/")
        command.routes[1]["Controller"].should eq("SessionsController")
        command.routes.last["Controller"].should eq("PostsController")
      end
    end

    context "at the boundary" do
      it "retains earlier routes across an empty file and a second declaration" do
        with_mcp_tempdir do |root|
          file = File.join(root, "routes.cr")
          command = AmberCLI::Commands::RoutesCommand.new("routes")
          File.write(file, %(get "/", HomeController, :index))
          command.parse_routes(file)
          command.routes.size.should eq(1)
          first = command.routes.first
          File.write(file, "")
          command.parse_routes(file)
          command.routes.should eq([first])
          File.write(file, %(get "/posts", PostsController, :index))
          command.parse_routes(file)
          command.routes.size.should eq(2)
          command.routes.first.should be(first)
        end
      end
    end

    context "just past the boundary" do
      it "leaves the command empty when the routes file is missing" do
        with_mcp_tempdir do |root|
          command = AmberCLI::Commands::RoutesCommand.new("routes")
          expect_raises(File::NotFoundError, /routes.cr/) { command.parse_routes(File.join(root, "routes.cr")) }
          command.routes.should be_empty
        end
      end
    end
  end
end

describe AmberCLI::MCP::ApplicationInspector do
  describe ".new" do
    it "reads the application's name at construction" do
      with_fixture_app do |root|
        inspector = AmberCLI::MCP::ApplicationInspector.new(root)
        File.write(File.join(root, "shard.yml"), "name: renamed")
        inspector.application_name.should eq("fixture_app")
        AmberCLI::MCP::ApplicationInspector.new(root).application_name.should eq("renamed")
      end
    end

    context "at the boundary" do
      it "recognizes a bare directory without assuming an application" do
        with_mcp_tempdir do |root|
          AmberCLI::MCP::ApplicationInspector.new(root).exists?.should be_true
        end
      end
    end

    context "just past the boundary" do
      it "survives malformed YAML without inferring a name" do
        with_mcp_tempdir do |root|
          File.write(File.join(root, "shard.yml"), "name: [")
          File.write(File.join(root, ".amber.yml"), "database: [")
          inspector = AmberCLI::MCP::ApplicationInspector.new(root)
          inspector.application_name.should be_nil
          inspector.to_json_payload.databaseAdapter.should eq("sqlite")
        end
      end
    end
  end

  describe "#amber_application?" do
    it "recognizes the CLI configuration alone" do
      with_mcp_tempdir do |root|
        File.write(File.join(root, ".amber.yml"), "{}")
        AmberCLI::MCP::ApplicationInspector.new(root).amber_application?.should be_true
      end
    end

    context "at the boundary" do
      it "recognizes an unversioned Amber dependency" do
        with_mcp_tempdir do |root|
          File.write(File.join(root, "shard.yml"), "dependencies: {amber: {}}")
          inspector = AmberCLI::MCP::ApplicationInspector.new(root)
          inspector.amber_application?.should be_true
          inspector.to_json_payload.amberDependency.should eq("unspecified")
        end
      end
    end

    context "just past the boundary" do
      it "rejects a similarly named dependency" do
        with_mcp_tempdir do |root|
          File.write(File.join(root, "shard.yml"), "dependencies: {amber_cli: {}}")
          AmberCLI::MCP::ApplicationInspector.new(root).amber_application?.should be_false
        end
      end
    end
  end

  describe "#to_json_payload" do
    it "preserves the CLI's template, model, database and commit fields" do
      with_fixture_app do |root|
        File.write(File.join(root, "shard.yml"), "dependencies: {amber: {commit: abc}}")
        File.write(File.join(root, ".amber.yml"), "template: ecr\nmodel: grant\ndatabase: pg")
        summary = AmberCLI::MCP::ApplicationInspector.new(root).to_json_payload
        summary.amberDependency.should eq("commit: abc")
        summary.databaseAdapter.should eq("pg")
        summary.templateLanguage.should eq("ecr")
        summary.modelLayer.should eq("grant")
      end
    end

    context "at the boundary" do
      it "reports a branch pin without CLI configuration" do
        with_mcp_tempdir do |root|
          File.write(File.join(root, "shard.yml"), "dependencies: {amber: {branch: main}}")
          AmberCLI::MCP::ApplicationInspector.new(root).to_json_payload.amberDependency.should eq("branch: main")
        end
      end
    end

    context "just past the boundary" do
      it "reports missing metadata as absent" do
        with_mcp_tempdir do |root|
          summary = AmberCLI::MCP::ApplicationInspector.new(root).to_json_payload
          summary.amberDependency.should be_nil
          summary.dependencies.should be_empty
          summary.files.configRoutes.should be_false
        end
      end
    end
  end
end
