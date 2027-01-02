require "yaml"
require "../core/base_command"
require "../agent/agent_setup_manifest"
require "../agent/agent_setup_guidance"
require "../agent/hook_settings"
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

    def help_description : String
      "Set up the Claude Code and Codex agent loop for a Crystal project"
    end

    # Adds nothing: this command takes no options.
    def setup_command_options : Nil
    end

    # Writes the agents' files into the current project, then warns about each Git
    # ignore rule that keeps a settings file out of worktrees.
    def execute : Nil
      write_agent_files
      list_of_ignore_rule_warnings.each { |message| warning message }
    end

    # Writes the hooks, their settings and the instructions of both agents into
    # the current project. Raises `ArgumentError` when it finds no main file.
    def write_agent_files : Nil
      main_file = find_project_main_file
      uses_amber_stack = Guidance.uses_amber_v2_stack?(Dir.current)
      required_lookup_instruction = Guidance.required_lookup_instruction_for(Dir.current)
      if uses_amber_stack
        SetupLSPCommand.new("setup:lsp").execute
      else
        info "Setting up the Amber LSP Claude plugin..."
        list_of_updated_paths = AmberCLI::Agent::InstallClaudeAmberLSPPlugin.new.perform
        list_of_updated_paths.each { |path| info "Updated: #{path}" }
        success "Amber LSP plugin setup complete."
      end
      [{".claude/settings.json", true}, {".codex/hooks.json", false}].each do |path, is_claude_settings|
        write_merged_hooks(path, is_claude_settings, main_file)
      end
      write_hook_script(main_file)
      write_setup_manifest
      ["CLAUDE.md", "AGENTS.md"].each do |path|
        write_agent_loop_instructions(path, Guidance.instructions(main_file, required_lookup_instruction))
      end
      success "Amber agent loop installed."
    end

    # One warning for each settings file of an agent that a Git ignore rule matches.
    # The answer depends on the repository around the current project.
    def list_of_ignore_rule_warnings : Array(String)
      list_of_warnings = [] of String
      settings = AmberCLI::Agent::FindAgentHookIgnoreRules.new(Dir.current).perform { |message| list_of_warnings << message }
      settings.each do |ignored_setting|
        list_of_warnings << "Git ignore rule #{ignored_setting.matching_line} matches #{ignored_setting.path}; agent worktrees will run without those hooks."
      end
      list_of_warnings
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

    private def write_merged_hooks(path : String, is_claude_settings : Bool, main_file : String) : Nil
      existing_json = File.file?(path) ? File.read(path) : ""
      merged_json = AmberCLI::Agent::MergeAgentHooksIntoSettings.new(existing_json, is_claude_settings, main_file).perform
      return if existing_json == merged_json

      Dir.mkdir_p(File.dirname(path))
      File.write(path, merged_json)
      info "Updated: #{path}"
    end

    private def write_hook_script(main_file : String) : Nil
      path = ".amber/amber-agent-hook"
      content = AGENT_HOOK_SCRIPT
        .gsub("__AMBER_MAIN__", main_file)
        .gsub("__AMBER_LOOKUP_INSTRUCTION__", Guidance::REQUIRED_LOOKUP_INSTRUCTION)
        .gsub("__PLAIN_CRYSTAL_LOOKUP_INSTRUCTION__", Guidance::PLAIN_CRYSTAL_REQUIRED_LOOKUP_INSTRUCTION)
        .gsub("__PLAIN_CRYSTAL_READINESS_ITEM__", Guidance::PLAIN_CRYSTAL_READINESS_ITEM)
      Dir.mkdir_p(".amber")
      if !File.file?(path) || File.read(path) != content
        File.write(path, content)
        info "Updated: #{path}"
      end
      File.chmod(path, 0o755)
    end

    private def write_setup_manifest : Nil
      manifest = AmberCLI::Agent::AgentSetupManifest.new(
        AmberCli::VERSION,
        MINIMUM_AMBER_LSP_VERSION,
        GENERATED_HOOK_VERSION,
      )
      Dir.mkdir_p(".amber")
      File.write(".amber/agent_setup.json", manifest.to_pretty_json + "\n")
    end

    private def write_agent_loop_instructions(path : String, section : String) : Nil
      content = File.file?(path) ? File.read(path) : ""
      marker_start = content.index(DOCUMENT_START)
      marker_end = content.index(DOCUMENT_END)
      if marker_start && marker_end && marker_start < marker_end
        updated = content.sub(content[marker_start...(marker_end + DOCUMENT_END.size)], section)
      elsif marker_start || marker_end
        raise ArgumentError.new("Incomplete Amber agent loop marker in #{path}")
      else
        updated = content.empty? ? section : content.rstrip + "\n\n" + section
      end
      return if updated == content

      File.write(path, updated)
      info "Updated: #{path}"
    end
  end
end

AmberCLI::Core::CommandRegistry.register("setup:agent", ["agent"], AmberCLI::Commands::SetupAgentCommand)
