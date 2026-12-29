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
  end

  # When a developer has chosen, bring `permissions.allow` in line with the
  # choices and keep the entries that are the owner's.
  class ApplyAgentPermissions
    WATCH_RULE_START = "Bash(crystal-alpha watch "
    SETUP_RULE       = "Bash(#{AgentSetupGuidance::LIST_OF_COMMANDS[:setup]})"
    SPEC_RULE        = "Bash(#{AgentSetupGuidance::LIST_OF_COMMANDS[:spec]})"

    # Takes the settings file as text, empty when there is none, and the choices.
    def initialize(@existing_json : String, @choices : AgentPermissionChoices)
    end

    # Returns the new text of the settings file: the owner's entries, then the chosen ones.
    def perform : String
      settings = @existing_json.empty? ? ClaudePermissionSettings.new : ClaudePermissionSettings.from_json(@existing_json)
      permissions = settings.permissions ||= ClaudePermissions.new
      list_of_owner_rules = permissions.list_of_allowed_rules.reject { |rule| self.class.decided_by_a_switch?(rule) }
      permissions.list_of_allowed_rules = list_of_owner_rules + @choices.list_of_allowed_rules
      settings.to_pretty_json + "\n"
    end

    # Returns whether *rule* is an entry of a switch or one that `amber setup:agent`
    # writes for the same commands. Every other entry is the owner's.
    def self.decided_by_a_switch?(rule : String) : Bool
      return true if rule == SETUP_RULE || rule == SPEC_RULE
      return true if LIST_OF_AGENT_PERMISSIONS.any? { |permission| permission.rule == rule }

      watched_file = rule.lchop?(WATCH_RULE_START).try(&.rchop?(".cr)"))
      watched_file ? !watched_file.includes?(' ') && !watched_file.includes?('*') : false
    end
  end
end
