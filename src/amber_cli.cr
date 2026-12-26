require "log"
require "./version"
require "./exceptions/*"
require "./environment"

# New core architecture modules
require "./amber_cli/exceptions"
require "./amber_cli/core/word_transformer"
require "./amber_cli/core/generator_config"
require "./amber_cli/core/template_engine"
require "./amber_cli/core/base_command"
require "./amber_cli/core/configurable_generator_manager"

# Include comprehensive documentation for crystal docs generation
require "./amber_cli/documentation"
require "./amber_cli/static_assets"

# Load all commands - they will register themselves
require "./amber_cli/commands/new_command"
require "./amber_cli/commands/assets"
require "./amber_cli/commands/database"
require "./amber_cli/commands/routes"
require "./amber_cli/commands/watch"
require "./amber_cli/commands/build"
require "./amber_cli/commands/encrypt"
require "./amber_cli/commands/exec"
require "./amber_cli/commands/plugin"
require "./amber_cli/commands/pipelines"
require "./amber_cli/commands/generate"
require "./amber_cli/commands/setup_lsp_command"
require "./amber_cli/commands/setup_agent_command"
require "./amber_cli/commands/check_amber_agent_setup_command"
require "./amber_cli/commands/mcp"

backend = Log::IOBackend.new
backend.formatter = Log::Formatter.new do |entry, io|
  io << entry.timestamp.to_s("%I:%M:%S")
  io << " "
  io << entry.source
  io << " (#{entry.severity})" if entry.severity > Log::Severity::Debug
  io << " "
  io << entry.message
end
Log.builder.bind "*", :info, backend

module AmberCLI
  VERSION = "2.0.33"

  def self.run(args = ARGV)
    if args.empty?
      show_help
      return
    end

    command_name = args[0]
    command_args = args[1..]

    # Handle version flag
    if command_name == "--version" || command_name == "-v" || command_name == "version"
      puts "Amber CLI v#{VERSION}"
      return
    end

    Core::CommandRegistry.execute_command(command_name, command_args)
  end

  private def self.show_help
    puts <<-HELP
      Amber CLI v#{VERSION} - Crystal web framework tool

      Usage: amber <command> [options]

      Available commands:
        new (n)         Create a new Amber V2 application
        generate (g)    Generate models, controllers, scaffolds, jobs, mailers, schemas, channels
        database (db)   Database operations and migrations
        assets          Build or verify fingerprinted static assets
        routes (r)      Display application routes
        watch (w)       Start development server with file watching
        build (b)       Build the release binary (--target-tier for a known deploy CPU)
        encrypt (e)     Encrypt/decrypt environment files
        exec (x)        Execute Crystal code in application context
        plugin (pl)     Generate application plugins
        pipelines       Show application pipelines and plugs
        setup:lsp (lsp) Set up Amber LSP for Claude Code integration
        setup:agent (agent) Set up Claude Code and Codex feedback hooks
        doctor          Check Amber agent setup and trust
        mcp             Run an MCP server exposing Amber tools to agents

      Options:
        --version, -v   Show version number

      Use 'amber <command> --help' for more information about a command.
      HELP
  end
end

# `amber mcp serve` started this process and may have to end it with everything it
# starts. The variable goes first, so programs started from here stay in the group.
AmberCLI::MCP::CliRunner.lead_group if ENV.delete(AmberCLI::MCP::CliRunner::LEAD_GROUP_VARIABLE)

# Run the CLI if this is the main file
AmberCLI.run if PROGRAM_NAME.includes?("amber")
