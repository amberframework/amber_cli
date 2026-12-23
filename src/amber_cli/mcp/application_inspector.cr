require "json"
require "yaml"

module AmberCLI::MCP
  # Reads an explicit application root without changing the server's working
  # directory or invoking the CLI's process-exiting configuration loader.
  class ApplicationInspector
    # The template engines a `language:` entry named before `template:` existed.
    LEGACY_TEMPLATE_LANGUAGES = {"ecr", "slang"}

    # :nodoc: One entry of `dependencies:` in shard.yml.
    struct Dependency
      include YAML::Serializable
      getter version : String?
      getter branch : String?
      getter tag : String?
      getter commit : String?
      getter path : String?

      # The pin as `shard.yml` states it.
      def pin : String
        {"tag" => tag, "branch" => branch, "commit" => commit, "path" => path}.each do |key, value|
          return "#{key}: #{value}" if value && version.nil?
        end
        version || "unspecified"
      end
    end

    private struct Manifest
      include YAML::Serializable
      @[YAML::Field(key: "name")]
      getter application_name : String?
      getter version : String?
      getter dependencies : Hash(String, Dependency?)?
    end

    private struct Configuration
      include YAML::Serializable
      getter database : String = "sqlite"
      getter template : String?
      getter language : String?
      getter model : String = "grant"
      @[YAML::Field(key: "type")]
      getter application_type : String = "web"

      # Uses the same defaults as Amber::CLI::Config without consulting the working directory.
      def initialize : Nil
      end
    end

    # Which of the files and folders of an Amber application are present.
    struct Files
      include JSON::Serializable

      @[JSON::Field(key: "shardYml")]
      getter? has_a_shard_yml : Bool
      @[JSON::Field(key: "amberYml")]
      getter? has_an_amber_yml : Bool
      @[JSON::Field(key: "configRoutes")]
      getter? has_a_routes_file : Bool
      @[JSON::Field(key: "srcDirectory")]
      getter? has_a_src_directory : Bool
      @[JSON::Field(key: "specDirectory")]
      getter? has_a_spec_directory : Bool

      # Looks for each of them under *root*.
      def initialize(root : String) : Nil
        @has_a_shard_yml = File.file?(File.join(root, "shard.yml"))
        @has_an_amber_yml = File.file?(File.join(root, ".amber.yml"))
        @has_a_routes_file = File.file?(File.join(root, "config", "routes.cr"))
        @has_a_src_directory = Dir.exists?(File.join(root, "src"))
        @has_a_spec_directory = Dir.exists?(File.join(root, "spec"))
      end
    end

    # What `project_info` reports. A field that has no answer is null: a folder
    # that is no Amber application has no database, and a native application has
    # no template language.
    @[JSON::Serializable::Options(emit_nulls: true)]
    struct Summary
      include JSON::Serializable

      getter path : String
      @[JSON::Field(key: "amberApplication")]
      getter? amber_application : Bool
      @[JSON::Field(key: "applicationType")]
      getter application_type : String?
      @[JSON::Field(key: "name")]
      getter application_name : String?
      getter version : String?
      @[JSON::Field(key: "amberDependency")]
      getter amber_dependency : String?
      @[JSON::Field(key: "databaseAdapter")]
      getter database_adapter : String?
      @[JSON::Field(key: "templateLanguage")]
      getter template_language : String?
      @[JSON::Field(key: "modelLayer")]
      getter model_layer : String?
      @[JSON::Field(key: "dependencies")]
      getter list_of_dependency_names : Array(String)
      getter files : Files
      @[JSON::Field(key: "problems")]
      getter list_of_problems : Array(String)

      # Records the project facts returned by project_info.
      def initialize(@path : String, @amber_application : Bool, @application_type : String?, @application_name : String?,
                     @version : String?, @amber_dependency : String?, @database_adapter : String?,
                     @template_language : String?, @model_layer : String?, @list_of_dependency_names : Array(String),
                     @files : Files, @list_of_problems : Array(String)) : Nil
      end
    end

    getter path : String
    getter routes_path : String
    # The files that are there but could not be read, each with the reason.
    getter list_of_problems = [] of String
    @manifest : Manifest?
    # Nil when `.amber.yml` is there but cannot be read, so no default passes
    # for its content.
    @config : Configuration?

    # Reads optional YAML once so missing or invalid configuration stays local to the call.
    def initialize(path : String) : Nil
      @path = File.expand_path(path)
      @routes_path = File.join(@path, "config", "routes.cr")
      @config_path = File.join(@path, ".amber.yml")
      @manifest = read(Manifest, "shard.yml")
      @config = File.file?(@config_path) ? read(Configuration, ".amber.yml") : Configuration.new
    end

    # Reports whether the root exists.
    def exists? : Bool
      Dir.exists?(@path)
    end

    # Recognizes either the CLI configuration or an Amber dependency.
    def amber_application? : Bool
      File.file?(@config_path) || !amber_dependency.nil?
    end

    # Reports whether the root holds a game made by `amber new --type game`. Its
    # Amber application is the relay in `relay/`.
    def game? : Bool
      list_of_dependency_names.includes?("amber_game_kit") && !amber_application?
    end

    # Returns the declared application name.
    def application_name : String?
      @manifest.try(&.application_name)
    end

    # Collects the project facts.
    def summary : Summary
      config = @config if amber_application?
      Summary.new(@path, amber_application?, application_type, application_name, @manifest.try(&.version),
        amber_dependency, config.try(&.database), template_language, config.try(&.model),
        list_of_dependency_names, Files.new(@path), list_of_problems)
    end

    private def application_type : String?
      return @config.try(&.application_type) if amber_application?
      "game" if game?
    end

    # A web application without an entry uses ECR, as the generators do. A native
    # application has no templates; its `language:` is the programming language.
    private def template_language : String?
      config = @config
      return unless config && application_type == "web"

      template = config.template
      return template if template

      language = config.language
      language && LEGACY_TEMPLATE_LANGUAGES.includes?(language) ? language : "ecr"
    end

    private def list_of_dependency_names : Array(String)
      @manifest.try(&.dependencies).try(&.keys) || [] of String
    end

    private def amber_dependency : String?
      dependencies = @manifest.try(&.dependencies)
      return unless dependencies && dependencies.has_key?("amber")

      dependencies["amber"].try(&.pin) || "unspecified"
    end

    private def read(type : T.class, file_name : String) : T? forall T
      file_path = File.join(@path, file_name)
      return unless File.file?(file_path)

      T.from_yaml(File.read(file_path))
    rescue ex : YAML::ParseException | IO::Error
      list_of_problems << "Could not read #{file_name}: #{ex.message.to_s.lines.first?}"
      nil
    end
  end
end
