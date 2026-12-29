require "../core/base_command"
require "../agent/install_claude_amber_lsp_plugin"

module AmberCLI::Commands
  # Registers the Amber LSP plugin in a project's Claude Code marketplace.
  class SetupLSPCommand < AmberCLI::Core::BaseCommand
    DEFAULT_CONFIG_PATH = ".amber-lsp.yml"

    def help_description : String
      <<-HELP
      Set up the Amber LSP plugin for Claude Code

      Usage: amber setup:lsp

      This command writes a project-local directory marketplace, the Amber LSP
      plugin manifest, and the plugin's LSP server configuration. It merges the
      marketplace registration into .claude/settings.json and preserves other
      settings.
      HELP
    end

    def setup_command_options
    end

    # Raises `AgentPermissionsError` with the file and the reason when `#execute`
    # could not read or write one. Changes nothing.
    def check(list_of_other_paths : Array(String) = [] of String) : Nil
      AmberCLI::Agent::InstallClaudeAmberLSPPlugin.new.check(list_of_other_paths + [DEFAULT_CONFIG_PATH])
      unless File.exists?(DEFAULT_CONFIG_PATH)
        AmberCLI::Agent::AgentSettingsFiles.new(Dir.current).check_writable([DEFAULT_CONFIG_PATH])
      end
    end

    # Writes the plugin, its registration and a first configuration. Ends the
    # program with status 1 when a file cannot be read or written.
    def execute : Nil
      check
      info "Setting up the Amber LSP Claude plugin..."
      list_of_updated_paths = AmberCLI::Agent::InstallClaudeAmberLSPPlugin.new.perform
      list_of_updated_paths.each { |path| info "Updated: #{path}" }
      create_default_config
      success "Amber LSP plugin setup complete."
      info "Run `amber setup:agent` to install Claude Code and Codex hooks."
    rescue ex : AmberCLI::Agent::AgentPermissionsError
      error ex.message.to_s
      exit!(error: true)
    end

    private def create_default_config : Nil
      path = DEFAULT_CONFIG_PATH
      if File.exists?(path)
        warning "Skipped (exists): #{path} — remove it first to regenerate"
        return
      end

      content = <<-YAML
      # Amber LSP Configuration
      # See: https://github.com/amberframework/amber/blob/v2.0.0-beta.26/docs/guides/lsp-setup.md

      # Override built-in rule settings
      # rules:
      #   amber/controller-naming:
      #     enabled: true
      #     severity: error
      #   amber/spec-existence:
      #     severity: hint

      # Exclude directories from analysis
      exclude:
        - lib/
        - tmp/
        - db/migrations/

      # Custom project-specific rules
      # custom_rules:
      #   - id: "project/no-puts"
      #     description: "Do not use puts in production code"
      #     severity: warning
      #     applies_to: ["src/**"]
      #     pattern: '^\\s*puts\\b'
      #     message: "Avoid 'puts' in production code. Use Log.info instead."
      YAML

      File.write(path, content)
      info "Updated: #{path}"
    end
  end
end

AmberCLI::Core::CommandRegistry.register("setup:lsp", ["lsp"], AmberCLI::Commands::SetupLSPCommand)
