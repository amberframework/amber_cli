require "json"
require "./agent_permission"
require "./agent_setup_guidance"

module AmberCLI::Agent
  # The permissions a developer switched on, in the shape of the saved file. The
  # file is the one truth: Claude Code's settings are written from it.
  class AgentPermissionChoices
    include JSON::Serializable
    include JSON::Serializable::Strict

    FILE_PATH = ".amber/agent_permissions.json"

    # The rules of the switches that are on, or nil while nobody has chosen.
    @[JSON::Field(key: "allow")]
    getter list_of_chosen_rules : Array(String)?

    # Each watch entry that `amber setup:agent` added to Claude Code's settings,
    # so that it goes with its switch after the main file has changed.
    @[JSON::Field(key: "watch_entries_of_setup", ignore_serialize: list_of_setup_watch_rules.empty?)]
    getter list_of_setup_watch_rules : Array(String) = [] of String

    # Keeps the rules of *list_of_permissions* in the order of the page.
    def initialize(list_of_permissions : Array(AgentPermission))
      list_of_rules = LIST_OF_AGENT_PERMISSIONS.select { |permission| list_of_permissions.includes?(permission) }
      @list_of_chosen_rules = list_of_rules.map(&.rule)
    end

    # Takes the chosen rules, nil while nobody has chosen, and the watch entries of setup.
    def initialize(@list_of_chosen_rules : Array(String)?, @list_of_setup_watch_rules : Array(String))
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

    # Reads the saved file of the project in *project_root*. Without one, or with
    # one that only holds watch entries of setup, nobody has chosen yet.
    # Raises `AgentPermissionsError` when the file holds anything else than choices.
    def self.load(project_root : String) : self
      path = File.join(project_root, FILE_PATH)
      return new(nil, [] of String) unless File.exists?(path)

      choices = from_json(File.read(path))
      list_of_watch_rules = choices.list_of_setup_watch_rules
      if !choices.chosen? && list_of_watch_rules.empty?
        raise AgentPermissionsError.new("#{FILE_PATH} cannot be read: Missing JSON attribute: allow. Repair or delete it and try again.")
      end
      unknown_rule = choices.list_of_allowed_rules.find { |rule| LIST_OF_AGENT_PERMISSIONS.none? { |permission| permission.rule == rule } }
      unknown_rule ||= list_of_watch_rules.find { |rule| !AgentSetupGuidance.watch_rule?(rule) }
      if unknown_rule
        raise AgentPermissionsError.new("#{FILE_PATH} holds an entry this page does not know: #{unknown_rule}. Remove it and try again.")
      end
      return choices unless choices.chosen?

      new(LIST_OF_AGENT_PERMISSIONS.select { |permission| choices.allows?(permission) }).recording(list_of_watch_rules)
    rescue ex : JSON::ParseException | IO::Error
      raise AgentPermissionsError.new("#{FILE_PATH} cannot be read: #{ex.message.to_s.lines.first?}. Repair or delete it and try again.")
    end

    # Returns whether a developer has saved a choice.
    def chosen? : Bool
      !list_of_chosen_rules.nil?
    end

    # Returns the rules of the switches that are on. Before a choice these are
    # the ones that start on.
    def list_of_allowed_rules : Array(String)
      list_of_chosen_rules || self.class.at_first.list_of_allowed_rules
    end

    # Returns the same choices with *list_of_watch_rules* as the watch entries of setup.
    def recording(list_of_watch_rules : Array(String)) : self
      self.class.new(list_of_chosen_rules, list_of_watch_rules)
    end

    # Returns the choices as `--allow` takes them, such as `lookup,tests`, or `none`.
    def to_option : String
      list_of_permissions = LIST_OF_AGENT_PERMISSIONS.select { |permission| allows?(permission) }
      list_of_permissions.empty? ? "none" : list_of_permissions.join(',', &.choice_name)
    end

    # Returns whether the switch of *permission* is on.
    def allows?(permission : AgentPermission) : Bool
      list_of_allowed_rules.includes?(permission.rule)
    end
  end
end
