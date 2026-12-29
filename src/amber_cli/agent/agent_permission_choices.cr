require "json"
require "./agent_permission"

module AmberCLI::Agent
  # The permissions a developer switched on, in the shape of the saved file.
  class AgentPermissionChoices
    include JSON::Serializable
    include JSON::Serializable::Strict

    FILE_PATH = ".amber/agent_permissions.json"

    @[JSON::Field(key: "allow")]
    getter list_of_allowed_rules : Array(String)

    # Keeps the rules of *list_of_permissions* in the order of the page.
    def initialize(list_of_permissions : Array(AgentPermission))
      list_of_rules = LIST_OF_AGENT_PERMISSIONS.select { |permission| list_of_permissions.includes?(permission) }
      @list_of_allowed_rules = list_of_rules.map(&.rule)
    end

    # Returns the switches as a project without a saved file shows them.
    def self.at_first : self
      new(LIST_OF_AGENT_PERMISSIONS.select(&.allowed_at_first))
    end

    # Reads names such as `["lookup", "tests"]`.
    # Raises `AgentPermissionsError` for a name that is not in the list.
    def self.from_names(list_of_names : Array(String)) : self
      list_of_permissions = list_of_names.map do |choice_name|
        permission = LIST_OF_AGENT_PERMISSIONS.find { |candidate| candidate.choice_name == choice_name }
        permission || raise AgentPermissionsError.new("'#{choice_name.scrub}' is not one of: #{LIST_OF_AGENT_PERMISSIONS.join(", ", &.choice_name)}. You can also write all or none by itself.")
      end
      new(list_of_permissions)
    end

    # Reads the value of `--allow`: names split by commas, `all` or `none`.
    def self.from_option(option_text : String) : self
      return new(LIST_OF_AGENT_PERMISSIONS) if option_text == "all"
      return new([] of AgentPermission) if option_text == "none"

      from_names(option_text.split(',').map(&.strip))
    end

    # Reads the saved file of the project in *project_root*, or starts with
    # `.at_first` when the project has none.
    # Raises `AgentPermissionsError` when the file holds anything else than choices.
    def self.load(project_root : String) : self
      path = File.join(project_root, FILE_PATH)
      return at_first unless File.exists?(path)

      choices = from_json(File.read(path))
      list_of_known_rules = LIST_OF_AGENT_PERMISSIONS.map(&.rule)
      if unknown_rule = choices.list_of_allowed_rules.find { |rule| !list_of_known_rules.includes?(rule) }
        raise AgentPermissionsError.new("#{FILE_PATH} holds an entry this page does not know: #{unknown_rule}. Remove it and try again.")
      end
      new(LIST_OF_AGENT_PERMISSIONS.select { |permission| choices.allows?(permission) })
    rescue ex : JSON::ParseException | IO::Error
      raise AgentPermissionsError.new("#{FILE_PATH} cannot be read: #{ex.message.to_s.lines.first?}. Repair or delete it and try again.")
    end

    # Returns whether the switch of *permission* is on.
    def allows?(permission : AgentPermission) : Bool
      list_of_allowed_rules.includes?(permission.rule)
    end
  end
end
