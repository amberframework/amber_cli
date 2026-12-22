require "../amber_cli_spec"
require "../../src/amber_cli/commands/new_command"

# The settings `amber new` writes into `config/environments/*.yml` must be
# settings the pinned Amber reads. A key Amber does not know is dropped
# without a word when the YAML loads, so a misspelled or not-yet-released key
# would leave the app on Amber's defaults. These examples install the pinned
# Amber with Minecart, build a small program against it, and load each
# generated environment file through `Amber::Environment::Loader`, the way
# the app does at start.
module GeneratedSettingsLoadSpec
  ENVIRONMENT_NAMES = %w(development test production)

  # Production ships with an empty `secret_key_base`, which Amber refuses to
  # start with; the deploy sets it through this variable.
  SECRET_KEY_BASE = "0123456789abcdef" * 4

  # Loads each environment file of the config directory named by ARGV[0]
  # into Amber, validates the server settings as `Amber::Server` does at
  # start, and prints them as Amber holds them, keyed by their YAML names.
  PROBE_SOURCE = <<-CRYSTAL
    require "json"
    require "amber"

    config_directory = ARGV[0]
    loaded = {} of String => YAML::Any
    #{ENVIRONMENT_NAMES.inspect}.each do |environment_name|
      server = Amber::Environment::Loader.new(environment_name, config_directory).settings.server
      server.validate!(Amber::Environment::Env.new(environment_name))
      loaded[environment_name] = YAML.parse(server.to_yaml)
    end
    STDOUT.puts loaded.to_json
    CRYSTAL

  def self.crystal_executable : String
    if compiler = ENV["CRYSTAL"]?
      return compiler
    end
    Process.find_executable("crystal-alpha") || Process.find_executable("crystal") ||
      raise "a Crystal compiler is required to load the generated settings into Amber"
  end

  # Runs the probe inside `app_path`, which holds the installed Amber, against
  # each config directory; returns the loaded server settings per directory
  # and environment.
  def self.load_settings(app_path : String, list_of_config_directories : Array(String)) : Hash(String, JSON::Any)
    probe_path = File.join(app_path, "probe_generated_settings.cr")
    File.write(probe_path, PROBE_SOURCE)
    binary_path = File.join(app_path, "bin", "probe_generated_settings")
    Dir.mkdir_p(File.dirname(binary_path))
    build_output = IO::Memory.new
    status = Process.run(crystal_executable, ["build", "--no-debug", probe_path, "-o", binary_path],
      chdir: app_path, output: build_output, error: build_output)
    fail "the probe did not build against the pinned Amber:\n#{build_output}" unless status.success?

    environment = {"AMBER_SERVER_SECRET_KEY_BASE" => SECRET_KEY_BASE}
    list_of_config_directories.to_h do |config_directory|
      output = IO::Memory.new
      error = IO::Memory.new
      status = Process.run(binary_path, [config_directory], env: environment, chdir: app_path, output: output, error: error)
      fail "the pinned Amber refused #{config_directory}:\n#{error}" unless status.success?
      {config_directory, JSON.parse(output.to_s)}
    end
  end

  # Every key the generated YAML sets in the `section_name` mapping (`server`,
  # then `server.ssl`) holds the same value once Amber has loaded it.
  # Returns one line per key that does not.
  def self.list_of_differences(generated : YAML::Any, loaded : JSON::Any, section_name : String) : Array(String)
    list_of_differences = [] of String
    generated.as_h.each do |key, generated_value|
      key_name = key.as_s
      next if key_name == "secret_key_base"
      loaded_value = loaded[key_name]?
      if generated_value.as_h?
        if loaded_value
          list_of_differences.concat(list_of_differences(generated_value, loaded_value, "#{section_name}.#{key_name}"))
        else
          list_of_differences << "#{section_name}.#{key_name} is not a setting Amber reads"
        end
      elsif loaded_value.nil?
        list_of_differences << "#{section_name}.#{key_name} is not a setting Amber reads"
      elsif generated_value.to_json != loaded_value.to_json
        list_of_differences << "#{section_name}.#{key_name}: generated #{generated_value.to_json}, Amber holds #{loaded_value.to_json}"
      end
    end
    list_of_differences
  end
end

describe "Settings written by amber new" do
  it "load into the pinned Amber with every server and TLS value as written" do
    minecart = Process.find_executable("minecart")
    fail "Minecart is required to install the pinned Amber for this spec" unless minecart

    SpecHelper.within_temp_directory do |temp_dir|
      web_path = File.join(temp_dir, "settings_web")
      tls_path = File.join(temp_dir, "settings_tls")
      AmberCLI::Commands::NewCommand.new("new").parse_and_execute([web_path, "--type=web", "--skip-agent-setup"])
      AmberCLI::Commands::NewCommand.new("new").parse_and_execute([tls_path, "--type=web", "--tls", "--no-deps", "--skip-agent-setup"])

      File.read(File.join(web_path, "shard.lock")).should contain(
        "version: #{AmberCLI::AmberRelease::VERSION}+git.commit.#{AmberCLI::AmberRelease::COMMIT}")

      list_of_config_directories = [web_path, tls_path].map { |path| File.join(path, "config", "environments") }
      loaded_by_directory = GeneratedSettingsLoadSpec.load_settings(web_path, list_of_config_directories)

      list_of_config_directories.each do |config_directory|
        GeneratedSettingsLoadSpec::ENVIRONMENT_NAMES.each do |environment_name|
          generated = YAML.parse(File.read(File.join(config_directory, "#{environment_name}.yml")))["server"]
          loaded = loaded_by_directory[config_directory][environment_name]
          GeneratedSettingsLoadSpec.list_of_differences(generated, loaded, "server").should eq([] of String)

          loaded["max_connections"].as_i.should eq(3000)
          loaded["listen_backlog"].as_i.should eq(4096)
          loaded["request_head_timeout_seconds"].as_i.should eq(10)
          loaded["request_body_timeout_seconds"].as_i.should eq(30)
          loaded["write_timeout_seconds"].as_i.should eq(30)
          loaded["keep_alive_timeout_seconds"].as_i.should eq(150)
          loaded["gc_free_space_divisor"].as_i.should eq(0)
        end
      end

      tls_production = loaded_by_directory[list_of_config_directories.last]["production"]["ssl"]
      tls_production["cipher_suites"].as_a.first.as_s.should eq("TLS_AES_128_GCM_SHA256")
      tls_production["key_exchange_groups"].as_a.first.as_s.should eq("x25519")
      tls_production["session_ticket_count"].as_i.should eq(1)
    end
  end
end
