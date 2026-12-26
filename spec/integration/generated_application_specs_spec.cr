require "../amber_cli_spec"
require "../../src/amber_cli/commands/new_command"
require "../../src/amber_cli/commands/generate"
require "../../src/amber_cli/database/run_database_task"

# The specs `amber generate` writes must compile and pass against the pinned
# Amber and Grant. These examples make a new application, generate code into
# it, migrate its test database and run its own spec suite, so the generators
# and the framework cannot drift apart.
module GeneratedApplicationSpecs
  # How a run of the application's spec suite ended, and what it printed.
  record SuiteResult, has_passed : Bool, output : String

  # The compiler that builds the generated application.
  def self.crystal_executable : String
    if compiler = ENV["CRYSTAL"]?
      return compiler
    end
    Process.find_executable("crystal-alpha") || Process.find_executable("crystal") ||
      raise "a Crystal compiler is required to run the generated specs"
  end

  # Makes a new SQLite application with its dependencies installed and yields
  # with its folder as the current directory.
  def self.within_new_application(& : -> Nil) : Nil
    fail "Minecart is required to install the pinned Amber for this spec" unless Process.find_executable("minecart")

    SpecHelper.within_temp_directory do |temp_dir|
      application_path = File.join(temp_dir, "generated_app")
      AmberCLI::Commands::NewCommand.new("new").parse_and_execute([application_path, "--type=web", "--skip-agent-setup"])
      Dir.cd(application_path) { yield }
    end
  end

  # Runs `amber generate` with *list_of_arguments* in the current directory.
  def self.generate(list_of_arguments : Array(String)) : Nil
    AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(list_of_arguments)
  end

  # Applies every migration to the application's test database.
  def self.migrate_test_database : Nil
    run_database_task("migrate")
  end

  # Runs one `amber database` action on the application's test database.
  def self.run_database_task(action : String) : Nil
    AmberCLI::Database::RunDatabaseTask.new(action, "sqlite3:./db/generated_app_test.db", "test", output: IO::Memory.new).perform
  end

  # Compiles and runs the spec files named by *list_of_spec_paths*.
  def self.run_specs(list_of_spec_paths : Array(String)) : SuiteResult
    output = IO::Memory.new
    status = Process.run(crystal_executable, ["spec", "--no-color"] + list_of_spec_paths,
      env: {"AMBER_ENV" => "test"}, output: output, error: output)
    SuiteResult.new(status.success?, output.to_s)
  end
end

# Saves a record through the model of a table with a column named `order` and
# finds it again, by its id and by that column.
private ORDER_COLUMN_SPEC = <<-CRYSTAL
  require "../spec_helper"

  describe Pet do
    it "saves and finds a record by its order column" do
      Pet.clear
      Owner.clear
      owner = Owner.new
      owner.save.should be_true
      pet = Pet.new
      pet.order = "first"
      pet.owner_id = owner.id
      pet.save.should be_true

      Pet.find!(pet.id).order.should eq("first")
      Pet.where(order: "first").to_a.map(&.id).should eq([pet.id])
    end
  end
  CRYSTAL

private def list_of_table_and_index_names : Array(String)
  DB.open("sqlite3:./db/generated_app_test.db") do |database|
    database.query_all("SELECT name FROM sqlite_master WHERE tbl_name = 'pets' AND sql IS NOT NULL ORDER BY name", as: String)
  end
end

describe "The specs of a generated application" do
  it "compile and pass for an API, and for one named with the single letter y" do
    GeneratedApplicationSpecs.within_new_application do
      GeneratedApplicationSpecs.generate(["api", "Pet", "name:string:required", "adopted:bool"])
      GeneratedApplicationSpecs.generate(["api", "y", "first_name:string"])
      GeneratedApplicationSpecs.migrate_test_database

      result = GeneratedApplicationSpecs.run_specs(["spec/controllers"])
      fail "the generated API specs did not pass:\n#{result.output}" unless result.has_passed
      result.output.should contain("13 examples, 0 failures, 0 errors, 0 pending")
    end
  end

  it "compile and pass for a scaffold with a column named order" do
    GeneratedApplicationSpecs.within_new_application do
      GeneratedApplicationSpecs.generate(["model", "Owner", "first_name:string"])
      GeneratedApplicationSpecs.generate(["scaffold", "Pet", "order:string", "owner:reference"])
      File.write("spec/models/pet_order_spec.cr", ORDER_COLUMN_SPEC)

      GeneratedApplicationSpecs.migrate_test_database
      list_of_table_and_index_names.should eq(["index_pets_on_owner_id", "pets"])

      result = GeneratedApplicationSpecs.run_specs(["spec/controllers/pet_controller_spec.cr", "spec/models"])
      fail "the generated scaffold specs did not pass:\n#{result.output}" unless result.has_passed
      result.output.should contain("14 examples, 0 failures, 0 errors, 0 pending")

      GeneratedApplicationSpecs.run_database_task("rollback")
      list_of_table_and_index_names.should eq([] of String)
    end
  end

  it "compile and pass for an API, scaffold, and model without fields" do
    GeneratedApplicationSpecs.within_new_application do
      GeneratedApplicationSpecs.generate(["api", "Ping"])
      GeneratedApplicationSpecs.generate(["model", "Stamp"])
      GeneratedApplicationSpecs.generate(["scaffold", "Marker"])
      GeneratedApplicationSpecs.migrate_test_database

      result = GeneratedApplicationSpecs.run_specs(["spec/controllers", "spec/models"])
      fail "the no-field generated specs did not pass:\n#{result.output}" unless result.has_passed
      result.output.should contain("19 examples, 0 failures, 0 errors, 0 pending")
    end
  end

  it "compile and pass for an API with only an email field" do
    GeneratedApplicationSpecs.within_new_application do
      GeneratedApplicationSpecs.generate(["api", "Contact", "email:email:required"])
      GeneratedApplicationSpecs.migrate_test_database

      result = GeneratedApplicationSpecs.run_specs(["spec/controllers/api_contact_controller_spec.cr", "spec/models"])
      fail "the email-only API specs did not pass:\n#{result.output}" unless result.has_passed
      result.output.should contain("7 examples, 0 failures, 0 errors, 0 pending")
    end
  end

  it "compile and pass for a scaffold with an email field" do
    GeneratedApplicationSpecs.within_new_application do
      GeneratedApplicationSpecs.generate(["scaffold", "Contact", "email:email"])
      GeneratedApplicationSpecs.migrate_test_database

      result = GeneratedApplicationSpecs.run_specs(["spec/controllers/contact_controller_spec.cr", "spec/models"])
      fail "the email scaffold specs did not pass:\n#{result.output}" unless result.has_passed
      result.output.should contain("11 examples, 0 failures, 0 errors, 0 pending")
    end
  end
end
