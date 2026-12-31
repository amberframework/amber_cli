require "json"
require "./agent_settings_files"
require "./claude_marketplace_settings"

module AmberCLI::Agent
  MINIMUM_AMBER_LSP_VERSION       = "1.0.0"
  CLAUDE_AMBER_LSP_PLUGIN_VERSION = "1.0.0"

  class ClaudeMarketplaceOwner
    include JSON::Serializable

    @[JSON::Field(key: "name")]
    property owner_name : String

    def initialize(@owner_name : String)
    end
  end

  class ClaudeMarketplacePlugin
    include JSON::Serializable

    @[JSON::Field(key: "name")]
    property plugin_name : String
    @[JSON::Field(key: "source")]
    property source_location : String

    def initialize(@plugin_name : String, @source_location : String)
    end
  end

  class ClaudeMarketplaceManifest
    include JSON::Serializable

    @[JSON::Field(key: "name")]
    property marketplace_name : String
    @[JSON::Field(key: "owner")]
    property marketplace_owner : ClaudeMarketplaceOwner
    @[JSON::Field(key: "plugins")]
    property list_of_plugins : Array(ClaudeMarketplacePlugin)

    def initialize(@marketplace_name : String, @marketplace_owner : ClaudeMarketplaceOwner, @list_of_plugins : Array(ClaudeMarketplacePlugin))
    end
  end

  class ClaudePluginManifest
    include JSON::Serializable

    @[JSON::Field(key: "name")]
    property plugin_name : String
    property version : String
    property description : String

    def initialize(@plugin_name : String, @version : String, @description : String)
    end
  end

  class AmberLSPServerSettings
    include JSON::Serializable

    @[JSON::Field(key: "command")]
    property server_command : String
    @[JSON::Field(key: "extensionToLanguage")]
    property language_by_file_extension : Hash(String, String)

    def initialize(@server_command : String, @language_by_file_extension : Hash(String, String))
    end
  end

  class ClaudeLSPServerSettings
    include JSON::Serializable

    @[JSON::Field(key: "amber")]
    property amber_lsp_server_settings : AmberLSPServerSettings

    def initialize(@amber_lsp_server_settings : AmberLSPServerSettings)
    end
  end

  # Merges the Amber directory marketplace into the project's Claude settings.
  class MergeAmberLSPIntoClaudeSettings
    MARKETPLACE_NAME = "amber"
    MARKETPLACE_PATH = "./.amber/claude-marketplace"
    PLUGIN_NAME      = "amber-lsp"

    def initialize(@existing_json : String)
    end

    def perform : String
      settings = @existing_json.empty? ? ClaudeMarketplaceSettings.new : ClaudeMarketplaceSettings.from_json(@existing_json)
      map_of_marketplace_sources_by_name = settings.map_of_marketplace_sources_by_name || {} of String => ClaudeMarketplaceDirectorySource
      marketplace_source = map_of_marketplace_sources_by_name[MARKETPLACE_NAME]? || ClaudeMarketplaceDirectorySource.new
      case source = marketplace_source.source_type
      when ClaudeMarketplaceDirectorySourceDetails
        source.source_type = "directory"
        source.directory_path = MARKETPLACE_PATH
      when String
        marketplace_source.source_type = ClaudeMarketplaceDirectorySourceDetails.new("directory", MARKETPLACE_PATH)
      end
      marketplace_source.directory_path = nil
      map_of_marketplace_sources_by_name[MARKETPLACE_NAME] = marketplace_source
      settings.map_of_marketplace_sources_by_name = map_of_marketplace_sources_by_name

      is_plugin_enabled_by_plugin_id = settings.is_plugin_enabled_by_plugin_id || {} of String => Bool
      is_plugin_enabled_by_plugin_id["#{PLUGIN_NAME}@#{MARKETPLACE_NAME}"] = true
      settings.is_plugin_enabled_by_plugin_id = is_plugin_enabled_by_plugin_id
      settings.to_pretty_json + "\n"
    end
  end

  # Writes the project-local Claude Code marketplace and Amber LSP plugin.
  class InstallClaudeAmberLSPPlugin
    private MARKETPLACE_PATH     = ".amber/claude-marketplace/.claude-plugin/marketplace.json"
    private PLUGIN_PATH          = ".amber/claude-marketplace/amber-lsp/.claude-plugin/plugin.json"
    private SERVER_PATH          = ".amber/claude-marketplace/amber-lsp/.lsp.json"
    private LIST_OF_PLUGIN_PATHS = [MARKETPLACE_PATH, PLUGIN_PATH, SERVER_PATH]

    # Takes the files of the project in the current folder.
    def initialize(@files : AgentSettingsFiles = AgentSettingsFiles.new(Dir.current))
    end

    # Raises `AgentPermissionsError` with the file and the reason when `#perform`
    # could not read or write one. Changes nothing.
    def check(list_of_other_paths : Array(String) = [] of String) : Nil
      @files.check_output_paths(LIST_OF_PLUGIN_PATHS + list_of_other_paths)
      existing_json, merged_json = merge_settings
      list_of_paths = @files.list_of_changed_paths(map_of_texts_by_path) << AgentSettingsFiles::LOCK_PATH
      list_of_paths << AgentSettingsFiles::SETTINGS_PATH if merged_json != existing_json
      @files.check_writable(list_of_paths)
    end

    # Writes the files that change and returns their paths. The settings are read
    # and written while no other command changes them.
    def perform : Array(String)
      @files.check_output_paths(LIST_OF_PLUGIN_PATHS)
      list_of_updated_paths = @files.write_changed_texts(map_of_texts_by_path)
      @files.lock do
        existing_json, merged_json = merge_settings
        if merged_json != existing_json
          @files.stage(AgentSettingsFiles::SETTINGS_PATH, merged_json)
          @files.put_in_place(AgentSettingsFiles::SETTINGS_PATH)
          list_of_updated_paths << AgentSettingsFiles::SETTINGS_PATH
        end
      end
      list_of_updated_paths
    end

    private def merge_settings : {String, String}
      @files.merge(AgentSettingsFiles::SETTINGS_PATH) { |existing_json| MergeAmberLSPIntoClaudeSettings.new(existing_json).perform }
    end

    private def map_of_texts_by_path : Hash(String, String)
      {
        MARKETPLACE_PATH => marketplace_manifest.to_pretty_json + "\n",
        PLUGIN_PATH      => plugin_manifest.to_pretty_json + "\n",
        SERVER_PATH      => lsp_server_settings.to_pretty_json + "\n",
      }
    end

    private def marketplace_manifest : ClaudeMarketplaceManifest
      ClaudeMarketplaceManifest.new(
        "amber",
        ClaudeMarketplaceOwner.new("Amber Framework"),
        [ClaudeMarketplacePlugin.new("amber-lsp", "./amber-lsp")],
      )
    end

    private def plugin_manifest : ClaudePluginManifest
      ClaudePluginManifest.new(
        "amber-lsp",
        CLAUDE_AMBER_LSP_PLUGIN_VERSION,
        "Language server for Amber V2 projects.",
      )
    end

    private def lsp_server_settings : ClaudeLSPServerSettings
      server = AmberLSPServerSettings.new("amber-lsp", {".cr" => "crystal"})
      ClaudeLSPServerSettings.new(server)
    end
  end
end
