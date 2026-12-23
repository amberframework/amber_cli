# :nodoc:
require "json"
require "../base_tool"
require "../cli_runner"
require "../../commands/new_command"
require "../../generators/game_app"

module AmberCLI::MCP::Tools
  # Scaffolds a new Amber application. **Writes to the filesystem.**
  class CreateNewAppTool < AmberCLI::MCP::BaseTool
    private struct Arguments
      include JSON::Serializable
      getter path : String
      @[JSON::Field(key: "type")]
      getter application_type : String = "web"
      getter database : String?
      @[JSON::Field(key: "install_dependencies")]
      getter? wants_dependencies : Bool = false

      def web? : Bool
        application_type == "web"
      end
    end

    getter runner : AmberCLI::MCP::CliRunner

    # Uses *runner* to isolate the scaffold command in a child process.
    def initialize(@runner : AmberCLI::MCP::CliRunner = AmberCLI::MCP::CliRunner.new) : Nil
    end

    # Returns the tool identifier.
    def tool_name : String
      "create_new_app"
    end

    # Returns the display label.
    def title : String
      "Create a new Amber application"
    end

    # Describes the tool to MCP clients.
    def description : String
      <<-TEXT
        MUTATING: creates a new Amber application in a new directory. Requires an
        absolute `path` whose parent directory exists and that does not exist
        itself; an existing path is refused, never merged into. `type` is web (an
        application with a database, routes and views; the default), native (a
        preview: a desktop and mobile application that records SQLite) or game (a
        co-op browser game with a relay). `database` and `install_dependencies`
        apply to web only and are refused with the other types. Without
        `install_dependencies` nothing is downloaded. With it, `minecart install`
        uses the network and can take minutes; the command is ended after 10.
        TEXT
    end

    # Identifies this tool as a filesystem writer.
    def mutating? : Bool
      true
    end

    # With `install_dependencies`, Minecart downloads the application's shards.
    def open_world? : Bool
      true
    end

    # Ends a command that is still running.
    def close : Nil
      @runner.close
    end

    # Declares the supported arguments.
    def properties : Hash(String, Property)
      {
        "path"                 => Property.new("Absolute path of the application directory to create. It must not exist yet. Its last part is the application's name."),
        "type"                 => Property.new("Application type. Defaults to web. native is a preview.", list_of_choices: AmberCLI::Commands::NewCommand::VALID_APP_TYPES),
        "database"             => Property.new("Web only: the database engine to configure. Defaults to sqlite.", list_of_choices: AmberCLI::Commands::NewCommand::VALID_DATABASES),
        "install_dependencies" => Property.new("Web only: download the dependencies with Minecart after creating the files. Defaults to false.", type: "boolean"),
      }
    end

    # Names the arguments a call must have.
    def list_of_required_names : Array(String)
      ["path"]
    end

    # Runs the tool. A mistake in *arguments* is a failed result, not an error.
    def call(arguments : ToolArguments) : ToolOutcome
      input = decode(Arguments, arguments)
      target = ToolArguments.absolute_path_to_write(input.path)
      if problem = problem_with(input, target)
        return ToolOutcome.failure(problem)
      end

      # Creating the directory is what claims the path: of two calls for one
      # path, the system lets exactly one through.
      begin
        Dir.mkdir(target)
      rescue File::AlreadyExistsError
        return ToolOutcome.failure(
          "Refusing to scaffold into an existing path: #{target} already exists. " \
          "Choose a path that does not exist yet."
        )
      rescue ex : File::Error
        return ToolOutcome.failure("Could not create #{target}: #{ex.message}")
      end

      run(input, target)
    rescue ex : ToolArguments::InvalidArgumentError
      ToolOutcome.failure(ex.message.to_s)
    end

    # Everything `amber new` would refuse, found before anything is written.
    private def problem_with(input : Arguments, target : String) : String?
      problem_with_choices(input) || problem_with_name(input, File.basename(target)) ||
        AmberCLI::Commands::NewCommand.problem_with_path(target) || problem_with_parent(File.dirname(target))
    end

    private def problem_with_choices(input : Arguments) : String?
      {"type" => input.application_type, "database" => input.database}.each do |argument_name, value|
        list_of_choices = properties[argument_name].list_of_choices || [] of String
        next if value.nil? || list_of_choices.includes?(value)

        return "Invalid `#{argument_name}` #{value.inspect}. Allowed: #{list_of_choices.join(", ")}"
      end
      return if input.web?

      if input.database
        return "`database` applies to web applications only; a #{input.application_type} application has its storage set by its type."
      end
      if input.wants_dependencies?
        "`install_dependencies` applies to web applications only; a #{input.application_type} application installs its " \
        "dependencies in a setup step of its own, which its README describes."
      end
    end

    private def problem_with_name(input : Arguments, project_name : String) : String?
      return AmberCLI::Generators::ApplicationName.problem_with(project_name) unless input.application_type == "game"

      AmberCLI::Generators::GameApp::GameIdentity.from_project_name(project_name)
      nil
    rescue ex : AmberCLI::Generators::GameApp::InvalidGameName
      "#{ex.message}."
    end

    private def problem_with_parent(parent : String) : String?
      "Parent directory does not exist: #{parent}" unless Dir.exists?(parent)
    end

    private def run(input : Arguments, target : String) : ToolOutcome
      project_name = File.basename(target)
      command_arguments = ["new", project_name, "--assume-yes", "--skip-agent-setup", "--type=#{input.application_type}"]
      if database = input.database
        command_arguments << "--database=#{database}"
      end
      command_arguments << "--no-deps" if input.web? && !input.wants_dependencies?
      command = "amber #{command_arguments.join(' ')}"

      outcome = @runner.run(command_arguments, chdir: File.dirname(target))
      unless outcome.success?
        failure = ToolOutcome.failed_command(command, outcome)
        return ToolOutcome.failure("#{failure.text}\n#{leave_or_remove(target)}")
      end

      ToolOutcome.data(
        "Created #{project_name} at #{target}",
        ToolOutcome::CommandResult.new(target, project_name, command, outcome.combined_output, outcome.output_complete?)
      )
    end

    # Gives an unused path back after a failure, so the call can be repeated.
    # Files the command wrote are the user's to look at and stay.
    private def leave_or_remove(target : String) : String
      if Dir.empty?(target)
        Dir.delete(target)
        "Nothing was created."
      else
        "The files written so far are in #{target}. Remove that directory before trying the same path again."
      end
    rescue ex : File::Error
      "#{target} could not be cleaned up: #{ex.message}"
    end
  end
end
