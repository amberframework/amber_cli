require "yaml"
require "../core/base_command"
require "../agent/agent_setup_manifest"
require "../agent/agent_setup_guidance"
require "../agent/install_agent_settings"
require "../agent/resolve_compiler_for_agent_loop"
require "../agent/find_agent_hook_ignore_rules"
require "../../version"
require "./setup_lsp_command"

module AmberCLI::Commands
  # Installs the optional Claude Code and Codex feedback loop into an Amber V2 app.
  class SetupAgentCommand < AmberCLI::Core::BaseCommand
    alias Guidance = AmberCLI::Agent::AgentSetupGuidance
    AGENT_HOOK_SCRIPT = {{ read_file("#{__DIR__}/../templates/agent/amber-agent-hook") }}
      .gsub("__SETUP_COMMAND__", Guidance::LIST_OF_COMMANDS[:setup])
      .gsub("__FORMAT_ARGUMENTS__", Guidance::LIST_OF_COMMANDS[:format].lchop("crystal-alpha ").rchop(" *"))
      .gsub("__HOOK_VERSION__", Guidance::GENERATED_HOOK_VERSION)
    MINIMUM_AMBER_LSP_VERSION = AmberCLI::Agent::MINIMUM_AMBER_LSP_VERSION
    GENERATED_HOOK_VERSION    = Guidance::GENERATED_HOOK_VERSION
    DOCUMENT_START            = Guidance::DOCUMENT_START
    DOCUMENT_END              = Guidance::DOCUMENT_END
    HOOK_SCRIPT_PATH          = ".amber/amber-agent-hook"
    CODEX_HOOKS_PATH          = ".codex/hooks.json"
    private SETUP_MANIFEST_PATH       = ".amber/agent_setup.json"
    private LIST_OF_GUIDES            = ["CLAUDE.md", "AGENTS.md"]
    private LIST_OF_OUTPUTS           = [CODEX_HOOKS_PATH, HOOK_SCRIPT_PATH, SETUP_MANIFEST_PATH] + LIST_OF_GUIDES

    def help_description : String
      "Set up the Claude Code and Codex agent loop for a Crystal project"
    end

    # Adds nothing: this command takes no options.
    def setup_command_options : Nil
    end

    # Writes the hooks, their settings and the instructions of both agents into
    # the current project, after reading and checking every file. Ends the program
    # with status 1 when one cannot be read or written. Raises `ArgumentError`
    # when it finds no main file.
    def execute : Nil
      main_file = find_project_main_file
      files = AmberCLI::Agent::AgentSettingsFiles.new(Dir.current)
      claude_plugin = AmberCLI::Agent::InstallClaudeAmberLSPPlugin.new(files)
      agent_settings = AmberCLI::Agent::InstallAgentSettings.new(Dir.current, files)
      setup_lsp = SetupLSPCommand.new("setup:lsp") if Guidance.uses_amber_v2_stack?(Dir.current)

      setup_lsp ? setup_lsp.check(LIST_OF_OUTPUTS) : claude_plugin.check(LIST_OF_OUTPUTS)
      agent_settings.check
      map_of_texts_by_path = build_map_of_texts_by_path(files, main_file)
      files.check_writable(files.list_of_changed_paths(map_of_texts_by_path))

      if setup_lsp
        setup_lsp.execute
      else
        info "Setting up the Amber LSP Claude plugin..."
        claude_plugin.perform.each { |path| info "Updated: #{path}" }
        success "Amber LSP plugin setup complete."
      end
      info "Updated: #{AmberCLI::Agent::AgentSettingsFiles::SETTINGS_PATH}" if agent_settings.perform
      files.write_changed_texts(map_of_texts_by_path).each { |path| info "Updated: #{path}" }
      File.chmod(HOOK_SCRIPT_PATH, 0o755)
      warn_about_ignored_agent_hook_settings
      success "Amber agent loop installed."
    rescue ex : AmberCLI::Agent::AgentPermissionsError
      error ex.message.to_s
      exit!(error: true)
    end

    private def find_project_main_file : String
      unless File.file?("shard.yml")
        raise ArgumentError.new("Run amber setup:agent from a Crystal project with shard.yml")
      end

      manifest = YAML.parse(File.read("shard.yml"))
      targets = manifest["targets"]?.try(&.as_h?)
      first_target = targets.try(&.values.first?)
      target_main = first_target.try(&.["main"]?)
      main_file = target_main.try(&.as_s?)

      unless first_target
        project_name = manifest["name"]?.try(&.as_s?)
        main_file = "src/#{project_name}.cr" if project_name
      end

      if !main_file || !main_file.matches?(/\A(?:src\/)?[A-Za-z0-9_\/.-]+\.cr\z/) || main_file.includes?("..") || !File.file?(main_file)
        raise ArgumentError.new("shard.yml must declare an existing targets.<name>.main or src/<name>.cr Crystal file")
      end
      main_file
    end

    # Returns the files that are written without the lock, with their new texts.
    private def build_map_of_texts_by_path(files : AmberCLI::Agent::AgentSettingsFiles, main_file : String) : Hash(String, String)
      _, codex_hooks = files.merge(CODEX_HOOKS_PATH) do |existing_json|
        AmberCLI::Agent::MergeAgentHooksIntoSettings.new(existing_json, false).perform
      end
      section = Guidance.instructions(main_file, Guidance.required_lookup_instruction_for(Dir.current))
      map_of_texts_by_path = {
        CODEX_HOOKS_PATH    => codex_hooks,
        HOOK_SCRIPT_PATH    => hook_script(main_file),
        SETUP_MANIFEST_PATH => setup_manifest,
      }
      LIST_OF_GUIDES.each do |path|
        _, map_of_texts_by_path[path] = files.merge(path) { |content| merge_instructions(path, content, section) }
      end
      map_of_texts_by_path
    end

    private def warn_about_ignored_agent_hook_settings : Nil
      list_of_ignored_agent_hook_settings = AmberCLI::Agent::FindAgentHookIgnoreRules.new(Dir.current).perform
      list_of_ignored_agent_hook_settings.each do |ignored_setting|
        warning "Git ignore rule #{ignored_setting.matching_line} matches #{ignored_setting.path}; agent worktrees will run without those hooks."
      end
    end

    private def hook_script(main_file : String) : String
      AGENT_HOOK_SCRIPT
        .gsub("__AMBER_MAIN__", main_file)
        .gsub("__AMBER_LOOKUP_INSTRUCTION__", Guidance::REQUIRED_LOOKUP_INSTRUCTION)
        .gsub("__PLAIN_CRYSTAL_LOOKUP_INSTRUCTION__", Guidance::PLAIN_CRYSTAL_REQUIRED_LOOKUP_INSTRUCTION)
        .gsub("__PLAIN_CRYSTAL_READINESS_ITEM__", Guidance::PLAIN_CRYSTAL_READINESS_ITEM)
    end

    private def setup_manifest : String
      manifest = AmberCLI::Agent::AgentSetupManifest.new(
        AmberCli::VERSION,
        MINIMUM_AMBER_LSP_VERSION,
        GENERATED_HOOK_VERSION,
      )
      manifest.to_pretty_json + "\n"
    end

    private def merge_instructions(path : String, content : String, section : String) : String
      marker_start = content.index(DOCUMENT_START)
      marker_end = content.index(DOCUMENT_END)
      if marker_start && marker_end && marker_start < marker_end
        content.sub(content[marker_start...(marker_end + DOCUMENT_END.size)], section)
      elsif marker_start || marker_end
        raise AmberCLI::Agent::AgentPermissionsError.new("Incomplete Amber agent loop marker in #{path}: restore or remove #{DOCUMENT_START} and #{DOCUMENT_END}.")
      else
        content.empty? ? section : content.rstrip + "\n\n" + section
      end
    end
  end
end

AmberCLI::Core::CommandRegistry.register("setup:agent", ["agent"], AmberCLI::Commands::SetupAgentCommand)
