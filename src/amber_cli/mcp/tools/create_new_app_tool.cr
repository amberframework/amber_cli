# :nodoc:
require "json"
require "../base_tool"
require "../cli_runner"
require "../../commands/new_command"

module AmberCLI::MCP::Tools
  # Scaffolds a new Amber application. **Writes to the filesystem.**
  class CreateNewAppTool < AmberCLI::MCP::BaseTool
    getter runner : AmberCLI::MCP::CliRunner

    # Uses *runner* to isolate the scaffold command in a child process.
    def initialize(@runner : AmberCLI::MCP::CliRunner = AmberCLI::MCP::CliRunner.new) : Nil
    end

    # Returns the tool identifier.
    def name : String
      "create_new_app"
    end

    # Returns the display label.
    def title : String
      "Create a new Amber application"
    end

    # Describes the tool to MCP clients.
    def description : String
      <<-TEXT
        MUTATING: creates a new Amber application on disk, writing a full project
        tree (src/, config/, db/, spec/, public/, shard.yml, .amber.yml) at the
        given path. Requires an absolute `path` whose parent directory exists and
        whose final component does NOT already exist — this tool refuses to write
        into an existing directory rather than merging into it. Runs
        non-interactively. Dependency installation is skipped unless
        `install_dependencies` is true, because `minecart install` needs the network
        and can take minutes.
        TEXT
    end

    # Identifies this tool as a filesystem writer.
    def mutating? : Bool
      true
    end

    # Ends a command that is still running.
    def close : Nil
      @runner.close
    end

    # Declares the supported arguments.
    def input_schema : ::MCProtocol::ToolInputSchema
      schema({
        "path"                 => Property.new("Absolute path of the application directory to create. Must not already exist."),
        "database"             => Property.new("Database engine to record. Defaults to sqlite.", enum: AmberCLI::Commands::NewCommand::VALID_DATABASES),
        "type"                 => Property.new("Application type. Defaults to web; native is a preview and game uses the game kit.", enum: AmberCLI::Commands::NewCommand::VALID_APP_TYPES),
        "install_dependencies" => Property.new("Run Minecart after scaffolding. Defaults to false.", type: "boolean"),
      }, ["path"])
    end

    # Runs the tool with the supplied arguments.
    def call(arguments : ToolArguments) : ToolOutcome
      path = arguments.path
      return ToolOutcome.failure("`path` is required and must be a string.") unless path
      return ToolOutcome.failure("`path` must not contain parent directory segments.") if traversal?(path)
      unless absolute_path?(path)
        return ToolOutcome.failure("`path` must be absolute, got #{path.inspect}.")
      end

      target = File.expand_path(path)
      if File.exists?(target) || File.symlink?(target)
        return ToolOutcome.failure(
          "Refusing to scaffold into an existing path: #{target} already exists. " \
          "Choose a path that does not exist yet."
        )
      end

      parent = File.dirname(target)
      unless Dir.exists?(parent)
        return ToolOutcome.failure("Parent directory does not exist: #{parent}")
      end

      project_name = File.basename(target)
      if problem = AmberCLI::Generators::ApplicationName.problem_with(project_name)
        return ToolOutcome.failure(problem)
      end

      if error = validate_choice(arguments.database, "database", AmberCLI::Commands::NewCommand::VALID_DATABASES)
        return error
      end
      if error = validate_choice(arguments.requested_type, "type", AmberCLI::Commands::NewCommand::VALID_APP_TYPES)
        return error
      end

      run(arguments, parent, project_name, target)
    end

    private def run(arguments : ToolArguments, parent : String, project_name : String, target : String) : ToolOutcome
      args = ["new", project_name, "--assume-yes", "--skip-agent-setup"]
      if database = arguments.database
        args << "--database=#{database}"
      end
      if app_type = arguments.requested_type
        args << "--type=#{app_type}"
      end
      args << "--no-deps" unless arguments.install_dependencies?

      outcome = @runner.run(args, chdir: parent)

      if outcome.timed_out?
        return ToolOutcome.failure(
          "amber #{args.join(' ')} timed out and was killed. Partial output:\n#{outcome.combined_output}"
        )
      end

      unless outcome.success?
        return ToolOutcome.failure(
          "amber #{args.join(' ')} failed with exit code #{outcome.exit_code}:\n#{outcome.combined_output}"
        )
      end

      ToolOutcome.data(
        "Created #{project_name} at #{target}",
        ToolOutcome::CommandResult.new(target, project_name, "amber #{args.join(' ')}", outcome.combined_output)
      )
    end

    private def validate_choice(value : String?, key : String, allowed : Array(String)) : ToolOutcome?
      return if value.nil? || allowed.includes?(value)

      ToolOutcome.failure("Invalid `#{key}` #{value.inspect}. Allowed: #{allowed.join(", ")}")
    end
  end
end
