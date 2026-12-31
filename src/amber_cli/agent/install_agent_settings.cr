require "./agent_settings_files"
require "./apply_agent_permissions"
require "./hook_settings"

module AmberCLI::Agent
  # When `amber setup:agent` runs, bring the hooks and the entries in Claude
  # Code's settings in line with this version and with what the developer chose.
  class InstallAgentSettings
    # Takes the folder of the project.
    def initialize(@project_root : String, @files : AgentSettingsFiles = AgentSettingsFiles.new(project_root))
    end

    # Raises `AgentPermissionsError` with the file and the reason when `#perform`
    # could not read or write one. Changes nothing.
    def check : Nil
      existing_json, merged_json = merge_settings
      @files.check_writable([AgentSettingsFiles::LOCK_PATH])
      @files.check_writable([AgentSettingsFiles::SETTINGS_PATH]) if merged_json != existing_json
    end

    # Writes the settings when they change. Returns whether they did.
    def perform : Bool
      @files.lock do
        existing_json, merged_json = merge_settings
        if merged_json != existing_json
          @files.stage(AgentSettingsFiles::SETTINGS_PATH, merged_json)
          @files.put_in_place(AgentSettingsFiles::SETTINGS_PATH)
        end
        merged_json != existing_json
      end
    end

    private def merge_settings : {String, String}
      choices = AgentPermissionChoices.load(@project_root)
      @files.merge(AgentSettingsFiles::SETTINGS_PATH) do |existing_json|
        MergeAgentHooksIntoSettings.new(ApplyAgentPermissions.new(existing_json, choices).perform).perform
      end
    end
  end
end
