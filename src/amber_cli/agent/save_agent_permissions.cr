require "./agent_settings_files"
require "./apply_agent_permissions"

module AmberCLI::Agent
  # The choices are saved, and Claude Code's settings do not follow them yet.
  # The message names the command that finishes the save.
  class UnfinishedSaveError < AgentPermissionsError
  end

  # When a developer saves the choices, put them in the project's file first,
  # then in Claude Code's settings.
  class SaveAgentPermissions
    # Takes the folder of the project and the choices to save.
    def initialize(@project_root : String, @choices : AgentPermissionChoices, @files : AgentSettingsFiles = AgentSettingsFiles.new(project_root))
    end

    # Reads and writes everything before the first file changes. Raises
    # `AgentPermissionsError` when nothing was saved, and `UnfinishedSaveError`
    # when only the settings could not be put in place.
    def perform : Nil
      @files.lock do
        # A file that this version cannot read is never overwritten.
        AgentPermissionChoices.load(@project_root)
        _, settings_json = @files.merge(AgentSettingsFiles::SETTINGS_PATH) do |existing_json|
          ApplyAgentPermissions.new(existing_json, @choices).perform
        end
        @files.stage(AgentSettingsFiles::CHOICES_PATH, @choices.to_pretty_json + "\n")
        @files.stage(AgentSettingsFiles::SETTINGS_PATH, settings_json)
        @files.put_in_place(AgentSettingsFiles::CHOICES_PATH)
        put_settings_in_place
      end
    rescue ex : AgentSettingsFileError
      raise AgentPermissionsError.new("#{ex.message} Nothing was saved.")
    end

    private def put_settings_in_place : Nil
      @files.put_in_place(AgentSettingsFiles::SETTINGS_PATH)
    rescue ex : AgentSettingsFileError
      raise UnfinishedSaveError.new("Your choices are saved in #{AgentSettingsFiles::CHOICES_PATH}, but #{ex.message} Repair that, then run amber setup:permissions and press Save. The page loads your latest choices.")
    end
  end
end
