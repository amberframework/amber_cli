require "./spec_helper"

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
          summary = inspector.summary
          summary.amber_application?.should be_true
          summary.database_adapter.should be_nil
          summary.application_type.should be_nil
          summary.list_of_problems.size.should eq(2)
          summary.list_of_problems[0].should start_with("Could not read shard.yml: ")
          summary.list_of_problems[1].should start_with("Could not read .amber.yml: ")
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
          inspector.summary.amber_dependency.should eq("unspecified")
          File.write(File.join(root, "shard.yml"), "dependencies:\n  amber:\n")
          AmberCLI::MCP::ApplicationInspector.new(root).summary.amber_dependency.should eq("unspecified")
        end
      end

      it "reads a shard.yml with an empty dependencies key" do
        with_mcp_tempdir do |root|
          File.write(File.join(root, "shard.yml"), "name: plain\ndependencies:\n")
          summary = AmberCLI::MCP::ApplicationInspector.new(root).summary
          summary.application_name.should eq("plain")
          summary.list_of_dependency_names.should be_empty
          summary.list_of_problems.should be_empty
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

  describe "#summary" do
    it "publishes every key, with null for what does not apply" do
      with_mcp_tempdir do |root|
        reply = JSON.parse(AmberCLI::MCP::ApplicationInspector.new(root).summary.to_json).as_h
        reply.keys.should eq(%w[path amberApplication applicationType name version amberDependency databaseAdapter templateLanguage modelLayer dependencies files problems])
        reply["files"].as_h.keys.should eq(%w[shardYml amberYml configRoutes srcDirectory specDirectory])
        %w[applicationType name version amberDependency databaseAdapter templateLanguage modelLayer].each { |key| reply[key].raw.should be_nil }
        reply["amberApplication"].should eq(false)
      end
    end

    it "tells a native application, a web application and a game apart" do
      with_mcp_tempdir do |root|
        # As src/amber_cli/generators/native_app.cr writes it.
        File.write(File.join(root, ".amber.yml"), "database: sqlite\nlanguage: crystal\nmodel: grant\ntype: native\n")
        native = AmberCLI::MCP::ApplicationInspector.new(root).summary
        native.application_type.should eq("native")
        native.template_language.should be_nil
        native.database_adapter.should eq("sqlite")

        # As `amber new` writes it, and as it was before `template:` existed.
        File.write(File.join(root, ".amber.yml"), "type: web\ndatabase: pg\nlanguage: crystal\nmodel: grant\ntemplate: ecr\n")
        web = AmberCLI::MCP::ApplicationInspector.new(root).summary
        web.application_type.should eq("web")
        web.template_language.should eq("ecr")
        File.write(File.join(root, ".amber.yml"), "language: slang\n")
        AmberCLI::MCP::ApplicationInspector.new(root).summary.template_language.should eq("slang")
        File.write(File.join(root, ".amber.yml"), "language: crystal\n")
        AmberCLI::MCP::ApplicationInspector.new(root).summary.template_language.should eq("ecr")

        File.delete(File.join(root, ".amber.yml"))
        File.write(File.join(root, "shard.yml"), "dependencies: {amber_game_kit: {commit: abc}}")
        game = AmberCLI::MCP::ApplicationInspector.new(root)
        game.game?.should be_true
        game.summary.application_type.should eq("game")
        game.summary.amber_application?.should be_false
      end
    end

    it "preserves the CLI's template, model, database and commit fields" do
      with_fixture_app do |root|
        File.write(File.join(root, "shard.yml"), "dependencies: {amber: {commit: abc}}")
        File.write(File.join(root, ".amber.yml"), "template: ecr\nmodel: grant\ndatabase: pg")
        summary = AmberCLI::MCP::ApplicationInspector.new(root).summary
        summary.amber_dependency.should eq("commit: abc")
        summary.database_adapter.should eq("pg")
        summary.template_language.should eq("ecr")
        summary.model_layer.should eq("grant")
      end
    end

    context "at the boundary" do
      it "reports a branch, tag and path pin without CLI configuration" do
        with_mcp_tempdir do |root|
          File.write(File.join(root, "shard.yml"), "dependencies: {amber: {branch: main}}")
          AmberCLI::MCP::ApplicationInspector.new(root).summary.amber_dependency.should eq("branch: main")
          File.write(File.join(root, "shard.yml"), "dependencies: {amber: {tag: v2}}")
          AmberCLI::MCP::ApplicationInspector.new(root).summary.amber_dependency.should eq("tag: v2")
          File.write(File.join(root, "shard.yml"), "dependencies: {amber: {path: ../amber}}")
          AmberCLI::MCP::ApplicationInspector.new(root).summary.amber_dependency.should eq("path: ../amber")
        end
      end
    end

    context "just past the boundary" do
      it "reports missing metadata as absent" do
        with_mcp_tempdir do |root|
          summary = AmberCLI::MCP::ApplicationInspector.new(root).summary
          summary.amber_dependency.should be_nil
          summary.list_of_dependency_names.should be_empty
          summary.files.has_a_routes_file?.should be_false
        end
      end
    end
  end
end

describe AmberCLI::MCP::ApplicationInspector do
  describe "#game?" do
    it "recognizes a game by its dependency" do
      with_mcp_tempdir do |root|
        File.write(File.join(root, "shard.yml"), "dependencies: {amber_game_kit: {commit: abc}}")
        AmberCLI::MCP::ApplicationInspector.new(root).game?.should be_true
      end
    end

    context "at the boundary" do
      it "recognizes the dependency without a pin" do
        with_mcp_tempdir do |root|
          File.write(File.join(root, "shard.yml"), "dependencies:\n  amber_game_kit:\n")
          AmberCLI::MCP::ApplicationInspector.new(root).game?.should be_true
        end
      end
    end

    context "just past the boundary" do
      it "calls neither an Amber application nor an empty folder a game" do
        with_mcp_tempdir do |root|
          AmberCLI::MCP::ApplicationInspector.new(root).game?.should be_false
          File.write(File.join(root, "shard.yml"), "dependencies: {amber: {tag: v2}, amber_game_kit: {commit: abc}}")
          AmberCLI::MCP::ApplicationInspector.new(root).game?.should be_false
        end
      end
    end
  end
end

describe AmberCLI::MCP::ApplicationInspector::Dependency do
  describe "#pin" do
    it "states the pin as shard.yml does" do
      AmberCLI::MCP::ApplicationInspector::Dependency.from_yaml("branch: main").pin.should eq("branch: main")
      AmberCLI::MCP::ApplicationInspector::Dependency.from_yaml("version: ~> 2.0").pin.should eq("~> 2.0")
    end

    context "at the boundary" do
      it "prefers the version over a branch" do
        AmberCLI::MCP::ApplicationInspector::Dependency.from_yaml("{version: 2.0.0, branch: main}").pin.should eq("2.0.0")
      end
    end

    context "just past the boundary" do
      it "says so when there is no pin" do
        dependency = AmberCLI::MCP::ApplicationInspector::Dependency.from_yaml("github: amberframework/amber")
        dependency.version.should be_nil
        dependency.pin.should eq("unspecified")
      end
    end
  end
end
