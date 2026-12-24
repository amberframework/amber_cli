# :nodoc:
require "json"
require "../base_tool"
require "../cli_runner"
require "../application_inspector"
require "../../commands/generate"
require "../generator_guide"
require "../find_file_in_the_way"

module AmberCLI::MCP::Tools
  # Runs an Amber generator inside an existing application. **Writes to the filesystem.**
  class GenerateComponentTool < AmberCLI::MCP::BaseTool
    private struct Arguments
      include JSON::Serializable
      getter path : String
      @[JSON::Field(key: "type")]
      getter generator_type : String
      @[JSON::Field(key: "name")]
      getter component_name : String
      @[JSON::Field(key: "fields")]
      getter list_of_fields : Array(String) = [] of String
    end

    # How `amber generate` starts the line about each file it handled.
    CREATED_LINE = "Created: "
    UPDATED_LINE = "Updated: "
    SKIPPED_LINE = "Skipped (exists): "

    ROUTES_FILE = "config/routes.cr"

    # What the compiler reads: Crystal source and the views it embeds.
    SOURCE_FILE = /\.e?cr\z/

    getter runner : AmberCLI::MCP::CliRunner

    # Uses *runner* to isolate the scaffold command in a child process.
    def initialize(@runner : AmberCLI::MCP::CliRunner = AmberCLI::MCP::CliRunner.new) : Nil
      # Generators read and rewrite config/routes.cr and number their migrations
      # by the clock, so two at once could lose a route or share a number.
      @one_at_a_time = Mutex.new
    end

    # Returns the tool identifier.
    def tool_name : String
      "generate_component"
    end

    # Returns the display label.
    def title : String
      "Generate an Amber component"
    end

    # Describes the tool to MCP clients.
    def description : String
      <<-TEXT
        MUTATING: runs an Amber generator inside an existing application. It writes
        new source files, never replaces one that is there, and reports which files
        it created, updated and skipped. scaffold, api and auth also add routes to
        config/routes.cr. The files are written, not compiled: the answer has the
        command that checks them. Names and fields known to give source that does not
        compile are refused; they were found by trying thousands of names in a new
        web application, so your own classes can still clash. Refused as well, with
        the name of the file: a controller, scaffold, api, mailer or auth whose main
        file exists, and a scaffold or api whose existing model or schema lacks what
        its controller reads. Repeating a model or migration call adds another
        migration file. Requires an absolute `path` to an Amber application root, a
        generator `type` and a component `name`. What `fields` means depends on the
        type: call `list_generators` for the format and an example of each.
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
    def properties : Hash(String, Property)
      {
        "path"   => Property.new("Absolute path to the Amber application root."),
        "type"   => Property.new("Generator to run.", list_of_choices: AmberCLI::Commands::GenerateCommand::VALID_TYPES),
        "name"   => Property.new("Name of the component, in letters, digits and single underscores, e.g. \"User\" or \"blog_post\"."),
        "fields" => Property.new("Columns, actions or options, as list_generators describes for the type, e.g. [\"title:string\", \"body:text\"] for a model or [\"index\", \"show\"] for a controller.", type: "array", items: Item.new("string"),
          maximum_entry_count: GeneratorGuide::MAXIMUM_ENTRY_COUNT),
      }
    end

    # Names the arguments a call must have.
    def list_of_required_names : Array(String)
      ["path", "type", "name"]
    end

    # Runs the tool. A mistake in *arguments* is a failed result, not an error.
    def call(arguments : ToolArguments) : ToolOutcome
      input = decode(Arguments, arguments)
      path = ToolArguments.absolute_path_to_write(input.path)
      guide = GeneratorGuide.for?(input.generator_type)
      unless guide
        return ToolOutcome.failure(
          "Unknown generator #{input.generator_type.inspect}. Available: " \
          "#{AmberCLI::Commands::GenerateCommand::VALID_TYPES.join(", ")}"
        )
      end
      if problem = guide.problem_with(input.component_name, input.list_of_fields) || problem_with_application(path)
        return ToolOutcome.failure(problem)
      end

      @one_at_a_time.synchronize do
        problem = FindFileInTheWay.new(path, guide, input.component_name, input.list_of_fields).perform
        problem ? ToolOutcome.failure(problem) : run(path, input)
      end
    rescue ex : ToolArguments::InvalidArgumentError
      ToolOutcome.failure(ex.message.to_s)
    rescue ex : File::Error
      ToolOutcome.failure("Nothing was written: #{ex.message}")
    end

    private def problem_with_application(path : String) : String?
      inspector = AmberCLI::MCP::ApplicationInspector.new(path)
      return "No such directory: #{path}" unless inspector.exists?
      return if inspector.amber_application?

      "#{path} does not look like an Amber application " \
      "(no .amber.yml and no amber dependency in shard.yml). Refusing to generate into it."
    end

    private def run(path : String, input : Arguments) : ToolOutcome
      command_arguments = ["generate", input.generator_type, input.component_name] + input.list_of_fields
      command = "amber #{command_arguments.join(' ')}"
      routes_before = routes_of(path)
      outcome = @runner.run(command_arguments, chdir: path)
      return ToolOutcome.failed_command(command, outcome) unless outcome.success?

      list_of_created_files = files_in(outcome, CREATED_LINE)
      list_of_updated_files = files_in(outcome, UPDATED_LINE)
      list_of_updated_files << ROUTES_FILE if routes_of(path) != routes_before
      list_of_skipped_files = files_in(outcome, SKIPPED_LINE)

      summary = "#{input.generator_type} #{input.component_name} in #{path}: #{list_of_created_files.size} file(s) created, " \
                "#{list_of_updated_files.size} updated, #{list_of_skipped_files.size} skipped because they exist."
      if list_of_created_files.any?(&.ends_with?(SOURCE_FILE))
        main_file = main_file_of(path)
        check_command = "crystal build --no-codegen #{Process.quote(main_file)}" if main_file
        summary += " The files are written but not compiled. Check them in #{path} with: #{check_command || "crystal build --no-codegen MAIN_FILE"}"
      end
      ToolOutcome.data(summary, ToolOutcome::CommandResult.new(path, input.component_name, command, outcome.combined_output,
        outcome.output_complete?, list_of_created_files, list_of_updated_files, list_of_skipped_files, check_command))
    end

    # The file that requires the rest of the application at *path*, under the name
    # `amber new` gives it.
    private def main_file_of(path : String) : String?
      main_file = "src/#{AmberCLI::MCP::ApplicationInspector.new(path).application_name}.cr"
      main_file if File.file?(File.join(path, main_file))
    end

    # The generator adds routes without a line about it.
    private def routes_of(path : String) : String?
      routes_path = File.join(path, ROUTES_FILE)
      File.read(routes_path) if File.file?(routes_path)
    end

    # The files on the lines of *outcome* that start with *line_start*, without
    # the terminal colors and the remark an "Updated" line ends with.
    private def files_in(outcome : AmberCLI::MCP::CliRunner::Outcome, line_start : String) : Array(String)
      outcome.stdout.gsub(/\e\[[0-9;]*m/, "").each_line.compact_map do |line|
        line.lchop?(line_start).try(&.partition(" (").first)
      end.to_a
    end
  end
end
