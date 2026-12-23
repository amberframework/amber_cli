# :nodoc:
require "json"
require "../base_tool"
require "../cli_runner"
require "../application_inspector"
require "../../commands/generate"
require "./list_generators_tool"

module AmberCLI::MCP::Tools
  # Runs an Amber generator inside an existing application. **Writes to the filesystem.**
  class GenerateComponentTool < AmberCLI::MCP::BaseTool
    getter runner : AmberCLI::MCP::CliRunner

    # Uses *runner* to isolate the scaffold command in a child process.
    def initialize(@runner : AmberCLI::MCP::CliRunner = AmberCLI::MCP::CliRunner.new) : Nil
    end

    # Returns the tool identifier.
    def name : String
      "generate_component"
    end

    # Returns the display label.
    def title : String
      "Generate an Amber component"
    end

    # Describes the tool to MCP clients.
    def description : String
      <<-TEXT
        MUTATING: runs an Amber generator inside an existing application, writing
        new source files (and, for some generators, migrations and specs) under the
        given path. Existing files may be overwritten by the generator. Requires an
        absolute `path` to an Amber application root, a generator `type`, and a
        component `name`. Call `list_generators` for the available types and their
        arguments. Runs non-interactively.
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
        "path"   => Property.new("Absolute path to the Amber application root."),
        "type"   => Property.new("Generator to run.", enum: AmberCLI::Commands::GenerateCommand::VALID_TYPES),
        "name"   => Property.new("Name of the component to generate, e.g. \"User\" or \"Posts\"."),
        "fields" => Property.new("Field or action arguments, e.g. [\"title:string\", \"body:text\"] for a model, or [\"index\", \"show\"] for a controller.", type: "array", items: Item.new("string")),
      }, ["path", "type", "name"])
    end

    # Runs the tool with the supplied arguments.
    def call(arguments : ToolArguments) : ToolOutcome
      path = arguments.path
      return ToolOutcome.failure("`path` is required and must be a string.") unless path
      return ToolOutcome.failure("`path` must not contain parent directory segments.") if traversal?(path)
      unless absolute_path?(path)
        return ToolOutcome.failure("`path` must be absolute, got #{path.inspect}.")
      end

      generator_type = arguments.requested_type
      return ToolOutcome.failure("`type` is required and must be a string.") unless generator_type

      unless AmberCLI::Commands::GenerateCommand::VALID_TYPES.includes?(generator_type)
        return ToolOutcome.failure(
          "Unknown generator #{generator_type.inspect}. Available: " \
          "#{AmberCLI::Commands::GenerateCommand::VALID_TYPES.join(", ")}"
        )
      end

      component_name = arguments.component_name
      return ToolOutcome.failure("`name` is required and must be a string.") unless component_name
      if component_name.blank? || component_name.matches?(/\s/)
        return ToolOutcome.failure("`name` must be a single non-blank token, got #{component_name.inspect}.")
      end

      unless component_name.matches?(/\A[A-Za-z][A-Za-z0-9_-]*\z/)
        return ToolOutcome.failure("`name` must be a component identifier, got #{component_name.inspect}.")
      end
      arguments.fields.each do |field|
        if field.matches?(/[\\\/\x00]/) || field == ".." || (field.starts_with?('-') && !option_of?(generator_type, field))
          return ToolOutcome.failure("Invalid field or action: #{field.inspect}.")
        end
      end

      inspector = AmberCLI::MCP::ApplicationInspector.new(path)
      unless inspector.exists?
        return ToolOutcome.failure("No such directory: #{inspector.path}")
      end
      unless inspector.amber_application?
        return ToolOutcome.failure(
          "#{inspector.path} does not look like an Amber application " \
          "(no .amber.yml and no amber dependency in shard.yml). Refusing to generate into it."
        )
      end

      run(inspector.path, generator_type, component_name, arguments.fields)
    end

    # Accepts only the options `list_generators` advertises for this generator, so
    # no other command-line flag can travel as a field.
    private def option_of?(generator_type : String, field : String) : Bool
      list_of_options = ListGeneratorsTool::GENERATOR_OPTIONS[generator_type]?
      return false unless list_of_options

      list_of_options.any? do |option|
        option.starts_with?("--") && field.starts_with?("#{option.partition('=').first}=")
      end
    end

    private def run(app_path : String, generator_type : String, component_name : String, fields : Array(String)) : ToolOutcome
      args = ["generate", generator_type, component_name] + fields
      outcome = @runner.run(args, chdir: app_path)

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
        "Generated #{generator_type} #{component_name} in #{app_path}",
        ToolOutcome::CommandResult.new(app_path, component_name, "amber #{args.join(' ')}", outcome.combined_output, generator_type, fields)
      )
    end
  end
end
