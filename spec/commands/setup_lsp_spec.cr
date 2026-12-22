require "../amber_cli_spec"
require "../../src/amber_cli/amber_release"
require "../../src/amber_cli/commands/setup_lsp_command"

describe AmberCLI::Commands::SetupLSPCommand do
  describe "#execute" do
    guide = "https://github.com/amberframework/amber/blob/v#{AmberCLI::AmberRelease::VERSION}/docs/guides/lsp-setup.md"

    it "links the default configuration to the pinned setup guide" do
      SpecHelper.within_temp_directory do
        AmberCLI::Commands::SetupLSPCommand.new("setup:lsp").execute
        File.read(".amber-lsp.yml").should contain(guide)
      end
    end

    context "at the boundary when only the configuration is missing" do
      it "restores the guide on a second setup" do
        SpecHelper.within_temp_directory do
          command = AmberCLI::Commands::SetupLSPCommand.new("setup:lsp")
          command.execute
          File.delete(".amber-lsp.yml")
          command.execute
          File.read(".amber-lsp.yml").should contain(guide)
        end
      end
    end

    context "just past the boundary when the configuration already exists" do
      it "leaves even an empty configuration alone until it is removed" do
        SpecHelper.within_temp_directory do
          File.write(".amber-lsp.yml", "")
          command = AmberCLI::Commands::SetupLSPCommand.new("setup:lsp")
          command.execute
          File.read(".amber-lsp.yml").should be_empty
          File.delete(".amber-lsp.yml")
          command.execute
          File.read(".amber-lsp.yml").should contain(guide)
        end
      end
    end
  end

  it "writes the exact directory marketplace, plugin manifest, and LSP server configuration" do
    SpecHelper.within_temp_directory do
      AmberCLI::Commands::SetupLSPCommand.new("setup:lsp").execute

      expected_marketplace = <<-JSON
      {
        "name": "amber",
        "owner": {
          "name": "Amber Framework"
        },
        "plugins": [
          {
            "name": "amber-lsp",
            "source": "./amber-lsp"
          }
        ]
      }
      JSON
      File.read(".amber/claude-marketplace/.claude-plugin/marketplace.json").should eq(expected_marketplace + "\n")

      expected_plugin = <<-JSON
      {
        "name": "amber-lsp",
        "version": "1.0.0",
        "description": "Language server for Amber V2 projects."
      }
      JSON
      File.read(".amber/claude-marketplace/amber-lsp/.claude-plugin/plugin.json").should eq(expected_plugin + "\n")

      expected_lsp = <<-JSON
      {
        "amber": {
          "command": "amber-lsp",
          "extensionToLanguage": {
            ".cr": "crystal"
          }
        }
      }
      JSON
      File.read(".amber/claude-marketplace/amber-lsp/.lsp.json").should eq(expected_lsp + "\n")
      File.file?(".lsp.json").should be_false
      File.file?(".claude-plugin/plugin.json").should be_false
      File.file?(".amber-lsp.yml").should be_true

      settings = AmberCLI::Agent::ClaudeMarketplaceSettings.from_json(File.read(".claude/settings.json"))
      marketplaces = settings.map_of_marketplace_sources_by_name || raise("Claude marketplace settings are missing")
      amber_marketplace = marketplaces["amber"]? || raise("Amber marketplace is missing")
      amber_source = amber_marketplace.source_type
      unless amber_source.is_a?(AmberCLI::Agent::ClaudeMarketplaceDirectorySourceDetails)
        raise "Amber marketplace source must be a nested directory source"
      end
      amber_source.source_type.should eq("directory")
      amber_source.directory_path.should eq("./.amber/claude-marketplace")
      amber_marketplace.directory_path.should be_nil
      is_plugin_enabled_by_plugin_id = settings.is_plugin_enabled_by_plugin_id || raise("Claude enabled plugins are missing")
      is_plugin_enabled_by_plugin_id["amber-lsp@amber"].should be_true
    end
  end

  it "merges marketplace entries and keeps existing Claude settings and hook data" do
    SpecHelper.within_temp_directory do
      Dir.mkdir_p(".claude")
      File.write(".claude/settings.json", <<-JSON)
      {
        "permissions": {"allow": ["Read"]},
        "extraKnownMarketplaces": {
          "shop": {
            "source": {"source": "directory", "path": "./.plugins/shop", "marker": "keep"},
            "marker": "keep"
          }
        },
        "enabledPlugins": {"shop-plugin@shop": true},
        "hooks": {
          "SessionStart": [{"hooks": [{"type": "command", "command": "existing-session-hook"}]}]
        }
      }
      JSON

      AmberCLI::Commands::SetupLSPCommand.new("setup:lsp").execute

      settings_json = File.read(".claude/settings.json")
      settings = AmberCLI::Agent::ClaudeMarketplaceSettings.from_json(settings_json)
      settings_json.should contain("Read")
      settings_json.should contain("marker")
      settings_json.should contain("keep")
      settings_json.should contain("existing-session-hook")
      marketplaces = settings.map_of_marketplace_sources_by_name || raise("Claude marketplace settings are missing")
      marketplaces.keys.sort.should eq(["amber", "shop"])
      is_plugin_enabled_by_plugin_id = settings.is_plugin_enabled_by_plugin_id || raise("Claude enabled plugins are missing")
      is_plugin_enabled_by_plugin_id["shop-plugin@shop"].should be_true
      is_plugin_enabled_by_plugin_id["amber-lsp@amber"].should be_true
    end
  end
end
