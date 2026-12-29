require "./agent_settings_files"
require "./apply_agent_permissions"
require "./hook_settings"

module AmberCLI::Agent
  # When `amber setup:agent` runs, bring the hooks and the permissions of the
  # project in line with this version and with what the developer chose.
  class InstallAgentSettings
    # Takes the folder of the project and the main file that Claude Code may watch.
    def initialize(@project_root : String, @main_file : String, @files : AgentSettingsFiles = AgentSettingsFiles.new(project_root))
    end

    # Writes the files that change and returns their paths. The choices file comes
    # first, so that a second run finishes one that stopped halfway.
    # Raises `AgentPermissionsError` with the file and the reason.
    def perform : Array(String)
      @files.lock do
        choices = AgentPermissionChoices.load(@project_root)
        settings_json = @files.read(AgentSettingsFiles::SETTINGS_PATH)
        list_of_changes = [] of {String, String}
        if adds_watch_entry?(choices, settings_json)
          choices = choices.recording(choices.list_of_setup_watch_rules + [AgentSetupGuidance.watch_rule(@main_file)])
          list_of_changes << {AgentSettingsFiles::CHOICES_PATH, choices.to_pretty_json + "\n"}
        end
        new_settings_json = merge_claude_settings(settings_json, choices)
        list_of_changes << {AgentSettingsFiles::SETTINGS_PATH, new_settings_json} if new_settings_json != settings_json
        codex_json = @files.read(AgentSettingsFiles::CODEX_HOOKS_PATH)
        new_codex_json = MergeAgentHooksIntoSettings.new(codex_json, false).perform
        list_of_changes << {AgentSettingsFiles::CODEX_HOOKS_PATH, new_codex_json} if new_codex_json != codex_json

        @files.prepare(list_of_changes.map(&.first))
        list_of_changes.map do |path, content|
          @files.replace(path, content)
          path
        end
      end
    rescue ex : AgentSettingsFileError
      raise AgentPermissionsError.new("#{ex.message} Repair that, then run amber setup:agent again.")
    end

    # An entry that is there without a record is the owner's, so it gets none.
    private def adds_watch_entry?(choices : AgentPermissionChoices, settings_json : String) : Bool
      return false if choices.chosen?

      watch_rule = AgentSetupGuidance.watch_rule(@main_file)
      list_of_present_rules = choices.list_of_setup_watch_rules + ClaudePermissionSettings.read(settings_json).list_of_allowed_rules
      !list_of_present_rules.includes?(watch_rule)
    end

    # Without a choice, setup adds its own five entries.
    private def merge_claude_settings(settings_json : String, choices : AgentPermissionChoices) : String
      settings_json = ApplyAgentPermissions.new(settings_json, choices, @main_file).perform
      MergeAgentHooksIntoSettings.new(settings_json, true, choices.chosen? ? nil : @main_file).perform
    end
  end
end
