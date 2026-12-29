require "json"
require "./agent_permission_choices"
require "./hook_settings"

module AmberCLI::Agent
  # The part of `.claude/settings.json` that the choices change. Every other key,
  # hooks included, is written back as it was read.
  class ClaudePermissionSettings
    include JSON::Serializable
    include JSON::Serializable::Unmapped

    property permissions : ClaudePermissions?

    # Starts the settings of a project that has none.
    def initialize
    end

    # Reads the settings file as text, empty when there is none.
    def self.read(settings_json : String) : self
      settings_json.empty? ? new : from_json(settings_json)
    end

    # Returns the entries of `permissions.allow`, none when the key is missing.
    def list_of_allowed_rules : Array(String)
      permissions.try(&.list_of_allowed_rules) || [] of String
    end
  end

  # Bring `permissions.allow` in line with the choices file and keep the entries
  # that are the owner's.
  class ApplyAgentPermissions
    # Takes the settings file as text, empty when there is none, the choices, and
    # the main file that `amber setup:agent` finds in the project.
    def initialize(@existing_json : String, @choices : AgentPermissionChoices, @main_file : String? = nil)
    end

    # Returns the new text of the settings file: the owner's entries, then the
    # chosen ones. While nobody has chosen, only the watch entries that setup
    # added for an earlier main file go.
    def perform : String
      settings = ClaudePermissionSettings.read(@existing_json)
      permissions = settings.permissions ||= ClaudePermissions.new
      if list_of_chosen_rules = @choices.list_of_chosen_rules
        list_of_owner_rules = permissions.list_of_allowed_rules.reject { |rule| decided_by_a_switch?(rule) }
        permissions.list_of_allowed_rules = list_of_owner_rules + list_of_chosen_rules
      else
        list_of_current_rules = AgentSetupGuidance.list_of_rules(@main_file)
        permissions.list_of_allowed_rules.reject! do |rule|
          @choices.list_of_setup_watch_rules.includes?(rule) && !list_of_current_rules.includes?(rule)
        end
      end
      settings.to_pretty_json + "\n"
    end

    # Returns whether *rule* is an entry of a switch, one that `amber setup:agent`
    # writes for the main file, or a watch entry it added before. Every other
    # entry is the owner's.
    def decided_by_a_switch?(rule : String) : Bool
      LIST_OF_AGENT_PERMISSIONS.any? { |permission| permission.rule == rule } ||
        AgentSetupGuidance.list_of_rules(@main_file).includes?(rule) ||
        @choices.list_of_setup_watch_rules.includes?(rule)
    end
  end
end
