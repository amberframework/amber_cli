require "json"
require "yaml"

module AmberCLI::MCP
  # Reads an explicit application root without changing the server's working
  # directory or invoking the CLI's process-exiting configuration loader.
  class ApplicationInspector
    private struct Dependency
      include YAML::Serializable
      getter version : String?
      getter branch : String?
      getter commit : String?
    end

    private struct Manifest
      include YAML::Serializable
      @[YAML::Field(key: "name")]
      getter application_name : String?
      getter version : String?
      getter dependencies : Hash(String, Dependency) = {} of String => Dependency
    end

    private struct Configuration
      include YAML::Serializable
      getter database : String = "sqlite"
      getter template : String?
      getter language : String?
      getter model : String = "grant"

      # Uses the same defaults as Amber::CLI::Config without consulting the working directory.
      def initialize : Nil
      end
    end

    record Files, shardYml : Bool, amberYml : Bool, configRoutes : Bool, srcDirectory : Bool, specDirectory : Bool do
      include JSON::Serializable
    end

    struct Summary
      include JSON::Serializable

      getter path : String
      getter? exists : Bool
      getter? amberApplication : Bool
      @[JSON::Field(key: "name", emit_null: true)]
      getter application_name : String?
      @[JSON::Field(emit_null: true)]
      getter version : String?
      @[JSON::Field(emit_null: true)]
      getter amberDependency : String?
      getter databaseAdapter : String
      getter templateLanguage : String
      getter modelLayer : String
      getter dependencies : Array(String)
      getter files : Files

      # Records the project facts returned by project_info.
      def initialize(@path : String, @exists : Bool, @amberApplication : Bool, @application_name : String?,
                     @version : String?, @amberDependency : String?, @databaseAdapter : String,
                     @templateLanguage : String, @modelLayer : String, @dependencies : Array(String), @files : Files) : Nil
      end
    end

    getter path : String
    getter routes_path : String
    @manifest : Manifest?
    @config : Configuration

    # Reads optional YAML once so missing or invalid configuration stays local to the call.
    def initialize(path : String) : Nil
      @path = File.expand_path(path)
      @routes_path = File.join(@path, "config", "routes.cr")
      @shard_path = File.join(@path, "shard.yml")
      @config_path = File.join(@path, ".amber.yml")
      @manifest = read_manifest
      @config = read_config
    end

    # Reports whether the root exists.
    def exists? : Bool
      Dir.exists?(@path)
    end

    # Recognizes either the CLI configuration or an Amber dependency.
    def amber_application? : Bool
      File.file?(@config_path) || !amber_dependency.nil?
    end

    # Returns the declared application name.
    def application_name : String?
      @manifest.try(&.application_name)
    end

    # Returns the project facts under the MCP wire keys.
    def to_json_payload : Summary
      manifest = @manifest
      files = Files.new(File.file?(@shard_path), File.file?(@config_path), File.file?(@routes_path),
        Dir.exists?(File.join(@path, "src")), Dir.exists?(File.join(@path, "spec")))
      Summary.new(@path, exists?, amber_application?, application_name, manifest.try(&.version),
        amber_dependency, @config.database, @config.template || @config.language || "ecr",
        @config.model, manifest.try(&.dependencies.keys) || [] of String, files)
    end

    private def amber_dependency : String?
      spec = @manifest.try(&.dependencies["amber"]?)
      return unless spec
      if version = spec.version
        version
      elsif branch = spec.branch
        "branch: #{branch}"
      elsif commit = spec.commit
        "commit: #{commit}"
      else
        "unspecified"
      end
    end

    private def read_manifest : Manifest?
      Manifest.from_yaml(File.read(@shard_path)) if File.file?(@shard_path)
    rescue YAML::ParseException
      nil
    end

    private def read_config : Configuration
      return Configuration.new unless File.file?(@config_path)
      Configuration.from_yaml(File.read(@config_path))
    rescue YAML::ParseException
      Configuration.new
    end
  end
end
