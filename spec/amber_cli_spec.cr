require "spec"
require "file_utils"
require "json"
require "yaml"

# Only require our new core modules directly, avoiding the main amber_cli.cr which has dependencies
require "../src/version"
require "../src/amber_cli/exceptions"
require "../src/amber_cli/core/word_transformer"
require "../src/amber_cli/core/generator_config"
require "../src/amber_cli/core/template_engine"
require "../src/amber_cli/core/base_command"
require "../src/amber_cli/core/configurable_generator_manager"

# Test helpers
module SpecHelper
  def self.create_temp_directory
    temp_dir = File.tempname("amber_cli_spec")
    Dir.mkdir_p(temp_dir)
    temp_dir
  end

  def self.cleanup_temp_directory(dir : String)
    FileUtils.rm_rf(dir) if Dir.exists?(dir)
  end

  def self.create_test_config(dir : String, config : Hash) : String
    config_path = File.join(dir, ".amber-generators.json")
    File.write(config_path, config.to_json)
    config_path
  end

  def self.create_test_template(dir : String, template_name : String, content : String) : String
    template_dir = File.join(dir, ".amber", "templates")
    Dir.mkdir_p(template_dir)
    template_path = File.join(template_dir, "#{template_name}.amber-template")
    File.write(template_path, content)
    template_path
  end

  # Runs Git for a fixture and returns what it wrote. The Git settings around the test
  # run are cleared; *settings* are the ones that the fixture wants. A command that
  # fails, fails the example.
  def self.git(folder_path : String, *arguments : String, settings : Hash(String, String) = {} of String => String) : String
    is_success, output, errors = run_git(folder_path, arguments, settings)
    fail "git #{arguments.join(' ')} failed in #{folder_path}: #{errors}" unless is_success
    output
  end

  # What Git itself says when it refuses a command.
  def self.refusal_of_git(folder_path : String, *arguments : String, settings : Hash(String, String) = {} of String => String) : String
    is_success, output, errors = run_git(folder_path, arguments, settings)
    fail "git #{arguments.join(' ')} worked in #{folder_path}: #{output}" if is_success
    errors.should start_with("fatal: ")
    errors
  end

  private def self.run_git(folder_path : String, arguments : Enumerable(String), settings : Hash(String, String)) : Tuple(Bool, String, String)
    environment = {} of String => String?
    ENV.keys.each { |name| environment[name] = nil if name.starts_with?("GIT_") }
    environment.merge!(settings)
    output = IO::Memory.new
    errors = IO::Memory.new
    status = Process.run("git", arguments.to_a, env: environment, chdir: folder_path, output: output, error: errors)
    {status.success?, output.to_s, errors.to_s.strip}
  end

  def self.within_temp_directory(&block)
    temp_dir = create_temp_directory
    original_dir = Dir.current

    begin
      Dir.cd(temp_dir)
      yield temp_dir
    ensure
      Dir.cd(original_dir)
      cleanup_temp_directory(temp_dir)
    end
  end
end

# Include all spec files
require "./core/word_transformer_spec"
require "./core/generator_config_spec"
require "./core/template_engine_spec"
require "./commands/base_command_spec"
require "./commands/new_command_spec"
require "./commands/assets_command_spec"
require "./commands/watch_command_spec"
require "./commands/build_command_spec"
require "./commands/generate_command_spec"
require "./commands/exec_command_spec"
require "./native/capability_manifest_spec"
require "./generators/native_app_spec"
require "./integration/generator_manager_spec"

describe "Amber CLI New Architecture" do
  it "loads all core modules successfully" do
    # Test that all our new classes can be instantiated
    transformer = AmberCLI::Core::WordTransformer
    engine = AmberCLI::Core::TemplateEngine.new

    transformer.should_not be_nil
    engine.should_not be_nil

    # Basic functionality test
    result = transformer.transform("user", "pascal_case")
    result.should eq("User")
  end
end
