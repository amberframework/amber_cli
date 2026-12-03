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
          %(require "../../../config/*"),
          %(require "../../../src/controllers/application_controller"),
          %(require "../../../src/controllers/**"),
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
        source.should contain "exit(report.has_errors? ? 3 : 0)"
      end
    end
  end

  describe "#perform" do
    it "says which Amber it needs when the app's Amber has no route audit" do
      with_app_root do |root|
        compiler = File.join(root, "fake_compiler")
        File.write(compiler, "#!/bin/sh\necho \"Error: undefined constant Amber::Router::RouteAudit::AuditRouteTable\"\nexit 1\n")
        File.chmod(compiler, 0o755)
        check = AmberCLI::Routes::CheckRouteTable.new(root, "src/pet_tracker.cr", compiler, json_output: false)

        error = expect_raises(AmberCLI::Routes::RouteAuditBuildError) { check.perform }
        error.message.to_s.should contain "2.0.0-beta.18"
        Dir.exists?(check.program_directory).should be_false
      end
    end

    it "says it could not run when the entry point is missing" do
      with_app_root do |root|
        check = AmberCLI::Routes::CheckRouteTable.new(root, "src/elsewhere.cr", "crystal-alpha", json_output: false)

        expect_raises(AmberCLI::Routes::RouteAuditBuildError, /no entry point at src\/elsewhere.cr/) { check.perform }
      end
    end

    it "says it could not run when it cannot write its program" do
      with_app_root do |root|
        File.write(File.join(root, "tmp"), "a file where the tmp folder would go")
        check = AmberCLI::Routes::CheckRouteTable.new(root, "src/pet_tracker.cr", "crystal-alpha", json_output: false)

        expect_raises(AmberCLI::Routes::RouteAuditBuildError, /Could not write the route audit program/) { check.perform }
      end
    end

    it "says it could not run when a signal stops the compiler" do
      with_app_root do |root|
        compiler = File.join(root, "killed_compiler")
        File.write(compiler, "#!/bin/sh\nkill -TERM $$\n")
        File.chmod(compiler, 0o755)
        check = AmberCLI::Routes::CheckRouteTable.new(root, "src/pet_tracker.cr", compiler, json_output: false)

        expect_raises(AmberCLI::Routes::RouteAuditBuildError, /stopped by a signal/) { check.perform }
      end
    end

    it "says it could not run when the app exits while loading, before the audit" do
      with_app_root do |root|
        # The "compiler" writes a program that exits 0 without a report, as
        # an app that calls `exit` while loading would.
        compiler = File.join(root, "fake_compiler")
        File.write(compiler, "#!/bin/sh\nprintf '#!/bin/sh\\nexit 0\\n' > \"$4\"\nchmod +x \"$4\"\n")
        File.chmod(compiler, 0o755)
        check = AmberCLI::Routes::CheckRouteTable.new(root, "src/pet_tracker.cr", compiler, json_output: true)

        expect_raises(AmberCLI::Routes::RouteAuditBuildError, /before the audit ran/) { check.perform }
      end
    end

    it "keeps what the app prints while loading off standard output" do
      with_app_root do |root|
        # The "compiler" writes a program that prints a log line, then
        # writes its report to the file named first and exits 0.
        compiler = File.join(root, "fake_compiler")
        File.write(compiler, "#!/bin/sh\nprintf '#!/bin/sh\\necho \"INFO - routes loaded\"\\necho \"{}\" > \"$1\"\\nexit 0\\n' > \"$4\"\nchmod +x \"$4\"\n")
        File.chmod(compiler, 0o755)
        report_output = IO::Memory.new
        check = AmberCLI::Routes::CheckRouteTable.new(root, "src/pet_tracker.cr", compiler, json_output: true, report_output: report_output)

        check.perform.should eq 0
        report_output.to_s.should eq "{}\n"
      end
    end

    it "gives each run its own folder" do
      first = AmberCLI::Routes::CheckRouteTable.new("/app", "src/app.cr", "crystal-alpha", json_output: false)
      second = AmberCLI::Routes::CheckRouteTable.new("/app", "src/app.cr", "crystal-alpha", json_output: false)

      first.program_directory.should start_with "/app/tmp/amber_route_audit/run-"
      first.program_directory.should_not eq second.program_directory
    end
  end
end

describe "AmberCLI::Routes::CheckRouteTable#status_for" do
  check = AmberCLI::Routes::CheckRouteTable.new("/app", "src/app.cr", "crystal-alpha", json_output: false)

  it "keeps a clean table at 0 and reports route errors as 1" do
    check.status_for(0).should eq 0
    check.status_for(AmberCLI::Routes::CheckRouteTable::PROGRAM_ROUTE_ERRORS_STATUS).should eq 1
  end

  it "treats a crash while loading the app as could-not-run, not as route errors" do
    expect_raises(AmberCLI::Routes::RouteAuditBuildError, /failed while loading the app/) { check.status_for(1) }
    expect_raises(AmberCLI::Routes::RouteAuditBuildError, /stopped by a signal/) { check.status_for(nil) }
  end
end

describe "AmberCLI::Routes::CheckRouteTable with no compiler" do
  it "says it could not start the compiler" do
    with_app_root do |root|
      check = AmberCLI::Routes::CheckRouteTable.new(root, "src/pet_tracker.cr", File.join(root, "no_such_compiler"), json_output: false)
      expect_raises(AmberCLI::Routes::RouteAuditBuildError, /Could not start the compiler/) { check.perform }
    end
  end
end

describe AmberCLI::Commands::RoutesCommand do
  it "accepts --check" do
    command = AmberCLI::Commands::RoutesCommand.new("routes")
    command.option_parser.parse(["--check"])
    command.checks_route_table?.should be_true
  end
end
