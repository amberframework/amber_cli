require "json"
require "./agent_permission_choices"
require "./agent_setup_guidance"
require "./hook_settings"

module AmberCLI::Agent
  # The part of `.claude/settings.json` that the choices change. The other keys,
  # hooks included, are written back as they were read.
  class ClaudePermissionSettings
    include JSON::Serializable
    include JSON::Serializable::Unmapped

    property permissions : ClaudePermissions?

    # Starts the settings of a project that has none.
    def initialize
    end
  end

  # Bring `permissions.allow` in line with the choices file. Only the exact
  # entries of the switches and of `amber setup:agent` are managed here.
  class ApplyAgentPermissions
    # Takes the settings file as text, empty when there is none, and the choices,
    # nil while nobody has chosen.
    def initialize(@existing_json : String, @choices : AgentPermissionChoices?)
    end

    # Returns the new text of the settings file: the other entries in their order,
    # then the chosen ones. While nobody has chosen, the entries of setup that are
    # missing are added at the end.
    def perform : String
      settings = @existing_json.empty? ? ClaudePermissionSettings.new : ClaudePermissionSettings.from_json(@existing_json)
      permissions = settings.permissions ||= ClaudePermissions.new
      list_of_setup_rules = AgentSetupGuidance::LIST_OF_SETUP_RULES
      if choices = @choices
        list_of_managed_rules = LIST_OF_AGENT_PERMISSIONS.map(&.rule) + list_of_setup_rules
        permissions.list_of_allowed_rules = permissions.list_of_allowed_rules - list_of_managed_rules + choices.list_of_allowed_rules
      else
        permissions.list_of_allowed_rules += list_of_setup_rules - permissions.list_of_allowed_rules
      end
      settings.to_pretty_json + "\n"
    end
  end
end
