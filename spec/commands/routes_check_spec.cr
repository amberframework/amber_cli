require "../spec_helper"
require "../../src/amber_cli/commands/routes"

private def with_app_root(&)
  root = File.join(Dir.tempdir, "amber_routes_check_#{Random::Secure.hex(4)}")
  Dir.mkdir_p(File.join(root, "src"))
  File.write(File.join(root, "src/pet_tracker.cr"), <<-CRYSTAL)
  require "../config/*"
  require "./controllers/application_controller"
  require "./controllers/**"
  require "amber"

  Amber::Server.start
  CRYSTAL
  begin
    yield root
  ensure
    FileUtils.rm_rf(root)
  end
end

describe AmberCLI::Routes::CheckRouteTable do
  describe "#list_of_entry_point_requires" do
    it "keeps the entry point's requires, reaching the same files from the program's folder" do
      with_app_root do |root|
        check = AmberCLI::Routes::CheckRouteTable.new(root, "src/pet_tracker.cr", "crystal-alpha", json_output: false)

        check.list_of_entry_point_requires.should eq [
          %(require "../../config/*"),
          %(require "../../src/controllers/application_controller"),
          %(require "../../src/controllers/**"),
          %(require "amber"),
        ]
      end
    end
  end

  describe "#program_source" do
    it "loads the app without starting the server and exits with the audit's status" do
      with_app_root do |root|
        source = AmberCLI::Routes::CheckRouteTable.new(root, "src/pet_tracker.cr", "crystal-alpha", json_output: false).program_source

        source.should_not contain "Amber::Server.start"
        source.should contain "Amber::Router::RouteAudit::AuditRouteTable.new(Amber::Server.router).perform"
        source.should contain "exit report.exit_status"
      end
    end
  end

  describe "#perform" do
    it "says which Amber it needs when the app's Amber has no route audit" do
      with_app_root do |root|
        compiler = File.join(root, "fake_compiler")
        File.write(compiler, "#!/bin/sh\necho \"Error: undefined constant Amber::Router::RouteAudit\"\nexit 1\n")
        File.chmod(compiler, 0o755)
        check = AmberCLI::Routes::CheckRouteTable.new(root, "src/pet_tracker.cr", compiler, json_output: false)

        error = expect_raises(AmberCLI::Routes::RouteAuditBuildError) { check.perform }
        error.message.to_s.should contain "2.0.0-beta.18"
      end
    end
  end
end

describe AmberCLI::Commands::RoutesCommand do
  it "accepts --check" do
    command = AmberCLI::Commands::RoutesCommand.new("routes")
    command.option_parser.parse(["--check"])
    command.check_route_table?.should be_true
  end
end
