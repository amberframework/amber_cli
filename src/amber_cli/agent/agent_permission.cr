module AmberCLI::Agent
  # The choices cannot be read or saved. The message tells the person what to repair.
  class AgentPermissionsError < Exception
  end

  # A family of commands that a developer can let Claude Code run without asking.
  record AgentPermission, choice_name : String, label : String, command : String, allowed_at_first : Bool do
    # Returns the entry for `permissions.allow`, such as `Bash(crystal-alpha spec *)`.
    def rule : String
      "Bash(#{command})"
    end
  end

  # The page, the saved file, the settings and the command line all read this list.
  LIST_OF_AGENT_PERMISSIONS = [
    AgentPermission.new("lookup", "Look up how a method works", "amber-lsp lookup *", true),
    AgentPermission.new("watch", "Build the app while it works", "crystal-alpha watch *", true),
    AgentPermission.new("format", "Tidy the code", "crystal-alpha tool format *", true),
    AgentPermission.new("tests", "Run your tests", "crystal-alpha spec *", true),
    AgentPermission.new("generate", "Create new files with Amber", "amber generate *", false),
    AgentPermission.new("migrate", "Change your database", "amber database migrate *", false),
    AgentPermission.new("install", "Install libraries", "minecart install *", false),
  ]
end
