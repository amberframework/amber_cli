require "yaml"
require "../core/base_command"
require "../agent/agent_permissions_page"

module AmberCLI::Commands
  # The part of `shard.yml` that the page shows.
  struct PermissionsProjectManifest
    include YAML::Serializable

    @[YAML::Field(key: "name")]
    getter project_name : String = ""
  end

  # Lets a developer choose what Claude Code may do in a project without asking.
  class SetupPermissionsCommand < AmberCLI::Core::BaseCommand
    alias Choices = AmberCLI::Agent::AgentPermissionChoices
    alias PermissionsError = AmberCLI::Agent::AgentPermissionsError

    # How long the page waits for Save.
    getter wait_limit : Time::Span

    @allow_option : String? = nil
    @shows_list : Bool = false
    @opens_browser : Bool = true

    # Takes the folder of the project and how long the page waits for Save.
    def initialize(command_name : String, @project_root : String = Dir.current, @wait_limit : Time::Span = 30.minutes)
      super(command_name)
    end

    # Returns the help text: what the command does, how to call it, and the name
    # and meaning of each switch.
    def help_description : String
      <<-HELP
      Choose what Claude Code may do in this project without asking

      Usage: amber setup:permissions [options]

      Without options it opens a page with one switch for each of these names:
      #{AmberCLI::Agent::LIST_OF_AGENT_PERMISSIONS.join('\n') { |permission| "  #{permission.choice_name.ljust(10)}#{permission.label}" }}

      The choices are saved in #{Choices::FILE_PATH}. Copy that file to your next
      app and run amber setup:agent there. Codex keeps its own settings.
      HELP
    end

    # Adds `--allow`, `--list` and `--no-open`.
    def setup_command_options : Nil
      option_parser.on("--allow NAMES", "Save without the page: names split by commas, all or none") { |names| @allow_option = names }
      option_parser.on("--list", "Show the names and what is chosen") { @shows_list = true }
      option_parser.on("--no-open", "Print the address of the page instead of opening it") { @opens_browser = false }
      option_parser.missing_option do |option|
        error "#{option} needs names, such as #{option} lookup,tests"
        stop_with_failure
      end
    end

    # Saves or shows the choices. Ends the program with status 1 when it cannot.
    def execute : Nil
      stop_with_failure unless perform
    end

    # Returns false when nothing was saved or shown, after saying why.
    def perform : Bool
      if unknown_argument = remaining_arguments.first?
        raise PermissionsError.new("Unknown argument #{unknown_argument}. Write names after --allow, such as --allow lookup,tests.")
      end
      if @shows_list && @allow_option
        raise PermissionsError.new("Use --allow to save or --list to look, not both.")
      end
      project_name = read_project_name
      AmberCLI::Agent::AgentSettingsFiles.new(@project_root).check_places

      if names = @allow_option
        choices = Choices.from_option(names)
        AmberCLI::Agent::SaveAgentPermissions.new(@project_root, choices).perform
        report_saved(choices)
        true
      elsif @shows_list
        show_list
        true
      else
        open_page(project_name)
      end
    rescue ex : PermissionsError
      error ex.message.to_s
      false
    end

    protected def stop_with_failure : Nil
      exit(1)
    end

    # Starts the browser of this computer. The printed address is the way in when there is none.
    protected def open_in_browser(address : String) : Nil
      {% if flag?(:darwin) %}
        Process.new("open", [address])
      {% elsif flag?(:windows) %}
        Process.new("rundll32", ["url.dll,FileProtocolHandler", address])
      {% else %}
        Process.new("xdg-open", [address])
      {% end %}
    rescue IO::Error
      info "No browser was found. Open the address yourself."
    end

    # Makes the page with the saved choices, or with those a project starts with.
    protected def new_page(project_name : String) : AmberCLI::Agent::AgentPermissionsPage
      AmberCLI::Agent::AgentPermissionsPage.new(@project_root, project_name, Choices.load(@project_root) || Choices.at_first)
    end

    private def read_project_name : String
      path = File.join(@project_root, "shard.yml")
      unless File.file?(path)
        raise PermissionsError.new("Run amber setup:permissions in the folder of your project, the one with shard.yml.")
      end
      project_name = PermissionsProjectManifest.from_yaml(File.read(path)).project_name
      project_name.empty? ? File.basename(File.expand_path(@project_root)) : project_name
    rescue ex : YAML::ParseException | IO::Error
      raise PermissionsError.new("shard.yml cannot be read: #{ex.message}")
    end

    private def open_page(project_name : String) : Bool
      page = new_page(project_name)
      choices = page.run(@wait_limit) do |address|
        info "Choose on this page, then press Save:\n  #{address}"
        open_in_browser(address) if @opens_browser
      end
      unless choices
        raise PermissionsError.new(page.unfinished_save_message || "Nobody pressed Save within #{@wait_limit.total_minutes.to_i} minutes. Nothing was saved.")
      end
      report_saved(choices)
      true
    end

    private def report_saved(choices : Choices) : Nil
      success "Saved in #{Choices::FILE_PATH} and #{AmberCLI::Agent::AgentSettingsFiles::SETTINGS_PATH}. The switches are now:"
      show_switches(choices)
    end

    private def show_list : Nil
      choices = Choices.load(@project_root)
      info choices ? "Chosen for this project:" : "Nothing is chosen yet. The page starts with:"
      show_switches(choices || Choices.at_first)
    end

    private def show_switches(choices : Choices) : Nil
      AmberCLI::Agent::LIST_OF_AGENT_PERMISSIONS.each do |permission|
        state = choices.allows?(permission) ? "on" : "off"
        info "  #{state.ljust(5)}#{permission.choice_name.ljust(10)}#{permission.command}"
      end
    end
  end
end

AmberCLI::Core::CommandRegistry.register("setup:permissions", ["permissions"], AmberCLI::Commands::SetupPermissionsCommand)
