require "./agent_settings_files"
require "./apply_agent_permissions"
require "./find_project_main_file"

module AmberCLI::Agent
  # The choices are saved, and Claude Code's settings do not follow them yet.
  # The message names the command that finishes the save.
  class UnfinishedSaveError < AgentPermissionsError
  end

  # When a developer saves the choices, write the project's file first, then
  # bring Claude Code's settings in line with that file.
  class SaveAgentPermissions
    # Takes the folder of the project and the choices to save.
    def initialize(@project_root : String, @choices : AgentPermissionChoices, @files : AgentSettingsFiles = AgentSettingsFiles.new(project_root))
    end

    # Reads and prepares everything before the first change. Raises
    # `AgentPermissionsError` when nothing was saved, and `UnfinishedSaveError`
    # when only the settings could not be written.
    def perform : Nil
      @files.lock do
        choices = @choices.recording(AgentPermissionChoices.load(@project_root).list_of_setup_watch_rules)
        settings_json = @files.read(AgentSettingsFiles::SETTINGS_PATH)
        main_file = find_main_file
        check_settings(settings_json)
        @files.prepare([AgentSettingsFiles::CHOICES_PATH, AgentSettingsFiles::SETTINGS_PATH])

        @files.replace(AgentSettingsFiles::CHOICES_PATH, choices.to_pretty_json + "\n")
        follow_saved_choices(settings_json, main_file)
      end
    rescue ex : AgentSettingsFileError
      raise AgentPermissionsError.new("#{ex.message} Nothing was saved.")
    end

    private def follow_saved_choices(settings_json : String, main_file : String?) : Nil
      saved_choices = AgentPermissionChoices.load(@project_root)
      @files.replace(AgentSettingsFiles::SETTINGS_PATH, ApplyAgentPermissions.new(settings_json, saved_choices, main_file).perform)
    rescue ex : AgentSettingsFileError
      raise UnfinishedSaveError.new("Your choices are saved in #{AgentSettingsFiles::CHOICES_PATH}, but #{ex.message} Repair that, then run amber setup:permissions --allow #{@choices.to_option} to finish.")
    end

    private def check_settings(settings_json : String) : Nil
      ApplyAgentPermissions.new(settings_json, @choices).perform
    rescue ex : JSON::ParseException
      raise AgentPermissionsError.new("#{AgentSettingsFiles::SETTINGS_PATH} cannot be read: #{ex.message.to_s.lines.first?}. Repair it and save again. Nothing was saved.")
    end

    private def find_main_file : String?
      FindProjectMainFile.new(@project_root).perform
    rescue ex : YAML::ParseException | IO::Error
      raise AgentPermissionsError.new("shard.yml cannot be read: #{ex.message}. Nothing was saved.")
    end
  end
end
