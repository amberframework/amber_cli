require "../amber_cli_spec"
require "../support/agent_hook_messages"
require "digest/sha256"
require "../../src/amber_cli/commands/setup_agent_command"

record AgentHookFixture, project_root : String, hook_path : String, lsp_path : String, lsp_log : String, environment : Hash(String, String)

# Compiler formatting varies by version. The first stop must show every byte
# that the developer sees when repeating the same check in the terminal.
private def expect_compile_error(fixture : AgentHookFixture, environment : Hash(String, String), path : String) : Nil
  status, output, diagnostic = AgentHookSpecHelper.run_hook(fixture, "errors", "", environment)
  {status, output}.should eq({1_u8, ""})
  diagnostic.should contain(path)
  diagnostic.should contain("undefined constant MissingBaseClass")
  first = AgentHookSpecHelper.run_hook(fixture, "stop", AgentHookMessages::FIRST_STOP, environment)
  first.should eq({2_u8, "", "#{diagnostic.rchop('\n')}\n\n#{AgentHookMessages::REPAIR}"})
end

module AgentHookSpecHelper
  def self.create_ready_project(project_root : String, version : String = "1.0.0", coverage : String = "amber-lsp: covered no diagnostics", coverage_exit : String = "0", minimum_version : String = "1.0.0") : AgentHookFixture
    Dir.mkdir_p("src")
    Dir.mkdir_p(".amber/claude-marketplace/.claude-plugin")
    Dir.mkdir_p(".amber/claude-marketplace/amber-lsp/.claude-plugin")
    Dir.mkdir_p(".claude")
    Dir.mkdir_p(".codex")
    File.write("shard.yml", "name: hook_app\ntargets:\n  app:\n    main: src/app.cr\n")
    File.write("src/app.cr", "puts :ready\n")
    File.write(".amber/agent_setup.json", AmberCLI::Agent::AgentSetupManifest.new(
      AmberCli::VERSION,
      minimum_version,
      AmberCLI::Agent::AgentSetupGuidance::GENERATED_HOOK_VERSION,
    ).to_pretty_json + "\n")
    File.write(".amber/claude-marketplace/.claude-plugin/marketplace.json", <<-JSON)
      {
        "name": "amber",
        "owner": {"name": "Amber Framework"},
        "plugins": [{"name": "amber-lsp", "source": "./amber-lsp"}]
      }
      JSON
    File.write(".amber/claude-marketplace/amber-lsp/.claude-plugin/plugin.json", <<-JSON)
      {
        "name": "amber-lsp",
        "version": "1.0.0",
        "description": "Language server for Amber V2 projects."
      }
      JSON
    File.write(".amber/claude-marketplace/amber-lsp/.lsp.json", <<-JSON)
      {
        "amber": {
          "command": "amber-lsp",
          "extensionToLanguage": {".cr": "crystal"}
        }
      }
      JSON
    File.write(".claude/settings.json", <<-JSON)
      {
        "extraKnownMarketplaces": {
          "amber": {
            "source": {"source": "directory", "path": "./.amber/claude-marketplace"}
          }
        },
        "enabledPlugins": {"amber-lsp@amber": true}
      }
      JSON
    claude_settings = AmberCLI::Agent::MergeAgentHooksIntoSettings.new(File.read(".claude/settings.json"), true).perform
    File.write(".claude/settings.json", claude_settings)
    codex_settings = AmberCLI::Agent::MergeAgentHooksIntoSettings.new("", false).perform
    File.write(".codex/hooks.json", codex_settings)

    script = AmberCLI::Commands::SetupAgentCommand::AGENT_HOOK_SCRIPT
      .gsub("__AMBER_MAIN__", "src/app.cr")
      .gsub("__AMBER_LOOKUP_INSTRUCTION__", AmberCLI::Agent::AgentSetupGuidance::REQUIRED_LOOKUP_INSTRUCTION)
      .gsub("__PLAIN_CRYSTAL_LOOKUP_INSTRUCTION__", AmberCLI::Agent::AgentSetupGuidance::PLAIN_CRYSTAL_REQUIRED_LOOKUP_INSTRUCTION)
      .gsub("__PLAIN_CRYSTAL_READINESS_ITEM__", AmberCLI::Agent::AgentSetupGuidance::PLAIN_CRYSTAL_READINESS_ITEM)
    hook_path = File.join(project_root, ".amber/amber-agent-hook")
    File.write(hook_path, script)
    File.chmod(hook_path, 0o755)

    tools = File.join(project_root, "fake-tools")
    Dir.mkdir_p(tools)
    lsp_path = File.join(tools, "amber-lsp")
    lsp_log = File.join(project_root, "amber-lsp.log")
    write_lsp(lsp_path, version, coverage, coverage_exit)
    environment = {
      "PATH"               => "#{tools}:/usr/bin:/bin",
      "AMBER_LSP_BIN"      => lsp_path,
      "TEST_LSP_LOG"       => lsp_log,
      "TEST_VERSION"       => version,
      "TEST_COVERAGE"      => coverage,
      "TEST_COVERAGE_EXIT" => coverage_exit,
      "TMPDIR"             => File.join(project_root, "hook-cache"),
    }
    Dir.mkdir_p(environment["TMPDIR"])
    AgentHookFixture.new(project_root, hook_path, lsp_path, lsp_log, environment)
  end

  def self.write_lsp(path : String, version : String, coverage : String, coverage_exit : String) : Nil
    content = <<-'SH'
      #!/bin/sh
      printf '%s\n' "$*" >> "$TEST_LSP_LOG"
      case "$1" in
        --version) printf 'amber-lsp %s\n' "$TEST_VERSION"; exit 0 ;;
        --check) printf '%s\n' "$TEST_COVERAGE"; exit "$TEST_COVERAGE_EXIT" ;;
      esac
      exit 2
      SH
    File.write(path, content)
    File.chmod(path, 0o755)
    write_sidecar(path)
  end

  def self.write_sidecar(binary_path : String) : Nil
    checksum = Digest::SHA256.hexdigest(File.read(binary_path))
    File.write("#{binary_path}.sha256", "#{checksum}  #{binary_path}\n")
  end

  def self.write_legacy_agent_hooks : Nil
    events = AmberCLI::Agent::HookEvents.new
    events.list_of_session_start_hook_groups = [legacy_hook_group("session", nil)]
    events.list_of_pre_tool_use_hook_groups = [legacy_hook_group("pre", AmberCLI::Agent::MergeAgentHooksIntoSettings::CLAUDE_PRE_MATCHER)]
    events.list_of_post_tool_use_hook_groups = [legacy_hook_group("post", "Edit|Write|MultiEdit|NotebookEdit")]
    events.list_of_stop_hook_groups = [legacy_hook_group("stop", nil)]

    claude = AmberCLI::Agent::HookSettings.from_json(File.read(".claude/settings.json"))
    claude.agent_hook_events = events
    File.write(".claude/settings.json", claude.to_pretty_json + "\n")

    codex_events = AmberCLI::Agent::HookEvents.new
    codex_events.list_of_session_start_hook_groups = [legacy_hook_group("session", nil)]
    codex_events.list_of_pre_tool_use_hook_groups = [legacy_hook_group("pre", AmberCLI::Agent::MergeAgentHooksIntoSettings::CODEX_PRE_MATCHER)]
    codex_events.list_of_post_tool_use_hook_groups = [legacy_hook_group("post", "Edit|Write|MultiEdit|NotebookEdit")]
    codex_events.list_of_stop_hook_groups = [legacy_hook_group("stop", nil)]
    codex = AmberCLI::Agent::HookSettings.new
    codex.agent_hook_events = codex_events
    File.write(".codex/hooks.json", codex.to_pretty_json + "\n")
  end

  private def self.legacy_hook_group(mode : String, matcher : String?) : AmberCLI::Agent::HookGroup
    hook = AmberCLI::Agent::HookHandler.new("command", ".amber/amber-agent-hook #{mode}")
    AmberCLI::Agent::HookGroup.new(matcher, [hook])
  end

  def self.run_hook(fixture : AgentHookFixture, mode : String, payload : String = "{}", environment_overrides : Hash(String, String) = {} of String => String) : Tuple(Int32, String, String)
    output = IO::Memory.new
    errors = IO::Memory.new
    environment = fixture.environment.merge({"CRYSTAL" => nil}).merge(environment_overrides)
    status = Process.run(
      fixture.hook_path,
      [mode],
      input: IO::Memory.new(payload),
      output: output,
      error: errors,
      env: environment,
    )
    {status.exit_code, output.to_s, errors.to_s}
  end
end

describe "amber-agent-hook readiness and preflight" do
  it "prints the installed version and API lookup guidance at SessionStart" do
    SpecHelper.within_temp_directory do |project_root|
      fixture = AgentHookSpecHelper.create_ready_project(project_root)

      session = AgentHookSpecHelper.run_hook(fixture, "session")

      session[0].should eq(0)
      session[1].should contain("Amber agent setup is OK.")
      session[1].should contain("amber-lsp version: 1.0.0")
      session[1].should contain("Before writing code that calls Grant, Amber, asset_pipeline, or Crystal standard library methods, list each method you will call and run `amber-lsp lookup 'Type.method'` (class method) or `amber-lsp lookup 'Type#method'` (instance method) for each one, adding `--verify` when the answer is unknown. Use exactly the signatures and return types it reports, and follow any card note it prints.")
    end
  end

  it "accepts declined coverage for a plain Crystal project after verifying the LSP" do
    SpecHelper.within_temp_directory do |project_root|
      fixture = AgentHookSpecHelper.create_ready_project(
        project_root,
        coverage: "amber-lsp: declined project is not an Amber V2 stack project",
        coverage_exit: "2",
      )

      check = AgentHookSpecHelper.run_hook(fixture, "check")
      session = AgentHookSpecHelper.run_hook(fixture, "session")

      check[0].should eq(0)
      check[1].should eq("plain Crystal project: Amber rules do not apply; lookup and Crystal hints are active\n")
      session[0].should eq(0)
      session[1].should contain("plain Crystal project: Amber rules do not apply; lookup and Crystal hints are active")
      session[1].should contain("amber-lsp version: 1.0.0")
      session[1].should contain("Before writing code that calls Crystal standard library methods or methods from this project's own shards, list each method you will call and run `amber-lsp lookup 'Type.method'` (class method) or `amber-lsp lookup 'Type#method'` (instance method) for each one, adding `--verify` when the answer is unknown. Use exactly the signatures and return types it reports, and follow any card note it prints.")
      session[1].should_not contain("Before writing code that calls Grant, Amber, asset_pipeline")
    end
  end

  it "formats a plain Crystal project's edited file without reporting the declined rule check" do
    SpecHelper.within_temp_directory do |project_root|
      fixture = AgentHookSpecHelper.create_ready_project(
        project_root,
        coverage: "amber-lsp: declined project is not an Amber V2 stack project",
        coverage_exit: "2",
      )
      compiler_path = File.join(project_root, "fake-tools", "crystal-alpha")
      File.write(compiler_path, "#!/bin/sh\nexit 0\n")
      File.chmod(compiler_path, 0o755)
      payload = {"tool_name" => "Edit", "tool_input" => {"file_path" => File.join(project_root, "src/app.cr")}}.to_json

      inherited_compiler = ENV["CRYSTAL"]?
      post = begin
        ENV["CRYSTAL"] = "/missing/absolute/compiler"
        AgentHookSpecHelper.run_hook(fixture, "post", payload)
      ensure
        ENV["CRYSTAL"] = inherited_compiler
      end

      post[0].should eq(0)
      post[2].should eq("")
    end
  end

  it "reports a covered project's post-edit findings" do
    SpecHelper.within_temp_directory do |project_root|
      fixture = AgentHookSpecHelper.create_ready_project(
        project_root,
        coverage: "src/app.cr:1:1 error: unscoped query",
        coverage_exit: "1",
      )
      compiler_path = File.join(project_root, "fake-tools", "crystal-alpha")
      File.write(compiler_path, "#!/bin/sh\nexit 0\n")
      File.chmod(compiler_path, 0o755)
      payload = {"tool_name" => "Edit", "tool_input" => {"file_path" => File.join(project_root, "src/app.cr")}}.to_json

      post = AgentHookSpecHelper.run_hook(fixture, "post", payload)

      post[0].should eq(2)
      post[2].should contain("error: unscoped query")
    end
  end

  it "still fails when amber-lsp reports failed coverage" do
    SpecHelper.within_temp_directory do |project_root|
      fixture = AgentHookSpecHelper.create_ready_project(
        project_root,
        coverage: "amber-lsp: failed invalid project configuration",
        coverage_exit: "1",
      )

      check = AgentHookSpecHelper.run_hook(fixture, "check")

      check[0].should eq(2)
      check[1].should contain("amber-lsp does not cover this project main entry file")
    end
  end

  it "checks a verified binary and project coverage once, then serves the cached result without another binary call" do
    SpecHelper.within_temp_directory do |project_root|
      fixture = AgentHookSpecHelper.create_ready_project(project_root)

      first_check = AgentHookSpecHelper.run_hook(fixture, "check")
      first_check[0].should eq(0)
      first_check[1].should eq("Amber agent setup is ready.\n")
      File.read(fixture.lsp_log).should contain("--version")
      File.read(fixture.lsp_log).should contain("--check src/app.cr")
      File.read(fixture.lsp_log).lines.size.should eq(2)

      cached_check = AgentHookSpecHelper.run_hook(fixture, "check")
      cached_check[0].should eq(0)
      File.read(fixture.lsp_log).lines.size.should eq(2)
    end
  end

  it "reports a missing binary in SessionStart and returns the same refusal from a Crystal edit" do
    SpecHelper.within_temp_directory do |project_root|
      fixture = AgentHookSpecHelper.create_ready_project(project_root)
      missing_binary = {"AMBER_LSP_BIN" => "/nonexistent"}
      session = AgentHookSpecHelper.run_hook(fixture, "session", "{}", missing_binary)
      preflight = AgentHookSpecHelper.run_hook(
        fixture,
        "pre",
        {"tool_name" => "Edit", "tool_input" => {"file_path" => "/project/src/change.cr"}}.to_json,
        missing_binary,
      )

      session[0].should eq(0)
      session[1].should contain("The amber-lsp binary was not found at /nonexistent or on PATH.")
      session[1].should contain("Do not edit Crystal files yet. Tell the user to run `amber setup:agent` in this project, then continue.")
      preflight[0].should eq(2)
      preflight[2].should eq(session[1])
    end
  end

  it "uses AMBER_LSP_BIN as the selected executable and reports a single missing-binary item" do
    SpecHelper.within_temp_directory do |project_root|
      fixture = AgentHookSpecHelper.create_ready_project(project_root)

      check = AgentHookSpecHelper.run_hook(fixture, "check", "{}", {"AMBER_LSP_BIN" => "/nonexistent"})

      check[0].should eq(2)
      check[1].lines.size.should eq(1)
      check[1].should contain("The amber-lsp binary was not found at /nonexistent or on PATH.")
    end
  end

  it "reports cwd-relative generated hook commands as outdated during readiness" do
    SpecHelper.within_temp_directory do |project_root|
      fixture = AgentHookSpecHelper.create_ready_project(project_root)
      AgentHookSpecHelper.write_legacy_agent_hooks

      check = AgentHookSpecHelper.run_hook(fixture, "check")

      check[0].should eq(2)
      check[1].should contain("The generated agent hook commands are out of date; run `amber setup:agent`.")
    end
  end

  it "finds amber-lsp on PATH when AMBER_LSP_BIN is unset" do
    SpecHelper.within_temp_directory do |project_root|
      fixture = AgentHookSpecHelper.create_ready_project(project_root)
      environment = fixture.environment.merge({"CRYSTAL" => nil})
      environment.delete("AMBER_LSP_BIN")
      status = Process.run(fixture.hook_path, ["check"], input: IO::Memory.new("{}"), output: IO::Memory.new,
        error: IO::Memory.new, env: environment)

      status.exit_code.should eq(0)
    end
  end

  it "orders every version pair and refuses unreadable versions on either side" do
    hook = File.read("#{__DIR__}/../../src/amber_cli/templates/agent/amber-agent-hook")
    comparison = hook[/^version_is_at_least\(\) \{.*?^\}/m]
    check_pair = ->(actual : String, minimum : String, expected : Int32) do
      status = Process.run("sh", ["-c", "#{comparison}\nversion_is_at_least \"$1\" \"$2\"", "sh", actual, minimum])
      {actual, minimum, status.exit_code?}.should eq({actual, minimum, expected})
    end

    # A hyphen is a legal nonnumeric identifier that sorts before digits as text.
    list_of_versions = %w[
      2.0.0-0 2.0.0-1 2.0.0-- 2.0.0-01a 2.0.0-beta.26.1 2.0.0-beta.27
      2.0.0-rc.1 2.0.0-rc.1.0 2.0.0-rc.2 2.0.0-rc.10
      2.0.0-rc.99999999999999999999 2.0.0-rc.100000000000000000000 2.0.0-rc.100000000000000000001
      2.0.0 2.0.1-rc.1 2.0.1 2.10.0 3.0.0
      99999999999999999999.0.0 100000000000000000000.0.0 100000000000000000001.0.0
    ]
    list_of_versions.each_with_index do |actual, rank|
      list_of_versions.each_with_index do |minimum, minimum_rank|
        check_pair.call(actual, minimum, rank >= minimum_rank ? 0 : 1)
      end
    end
    check_pair.call("2.0.0-rc.1+build-1", "2.0.0-rc.1", 0)
    check_pair.call("2.0.0-rc.1", "2.0.0-rc.1+build-1", 0)
    %w[2 2.0 2.0.0.1 2..0 2.0. 2.0.0- 2.0.0-+build 2.0.0-.rc 2.0.0-rc..1 2.0.0-rc. 2.0.0-01 2.0.0-rc.01].each do |invalid|
      check_pair.call(invalid, "1.0.0", 1)
      check_pair.call("3.0.0", invalid, 1)
    end
  end

  it "orders dotted prereleases against the setup minimum and ignores build metadata" do
    %w[2.0.0-beta.26.1 2.0.0-beta.27 2.0.0-rc.1+build-1 2.0.0-rc.2 2.0.0-rc.10 2.0.0].each do |version|
      SpecHelper.within_temp_directory do |project_root|
        fixture = AgentHookSpecHelper.create_ready_project(project_root, version: version, minimum_version: "2.0.0-rc.1")
        check = AgentHookSpecHelper.run_hook(fixture, "check")
        if version.starts_with?("2.0.0-beta")
          check[0].should eq(2)
          check[1].should contain("The amber-lsp version #{version} is below the required 2.0.0-rc.1; update amber-lsp.")
        else
          check[0].should eq(0)
        end
      end
    end
  end

  it "fails a release below the setup minimum before running project coverage" do
    SpecHelper.within_temp_directory do |project_root|
      fixture = AgentHookSpecHelper.create_ready_project(project_root, version: "0.9.9")

      check = AgentHookSpecHelper.run_hook(fixture, "check")

      check[0].should eq(2)
      check[1].should contain("The amber-lsp version 0.9.9 is below the required 1.0.0; update amber-lsp.")
      File.read(fixture.lsp_log).should_not contain("--check")
    end
  end

  it "fails closed when the adjacent checksum is missing" do
    SpecHelper.within_temp_directory do |project_root|
      fixture = AgentHookSpecHelper.create_ready_project(project_root)
      File.delete("#{fixture.lsp_path}.sha256")

      check = AgentHookSpecHelper.run_hook(fixture, "check")

      check[0].should eq(2)
      check[1].should contain("The amber-lsp checksum is missing or does not match")
      File.read(fixture.lsp_log).should_not contain("--check")
    end
  end

  it "fails closed when the adjacent checksum does not match the binary" do
    SpecHelper.within_temp_directory do |project_root|
      fixture = AgentHookSpecHelper.create_ready_project(project_root)
      File.write("#{fixture.lsp_path}.sha256", "#{"0" * 64}  amber-lsp\n")

      check = AgentHookSpecHelper.run_hook(fixture, "check")

      check[0].should eq(2)
      check[1].should contain("The amber-lsp checksum is missing or does not match")
      File.read(fixture.lsp_log).should_not contain("--check")
    end
  end

  it "reads the release checksum from prefix share when no adjacent checksum exists" do
    SpecHelper.within_temp_directory do |project_root|
      fixture = AgentHookSpecHelper.create_ready_project(project_root)
      File.delete("#{fixture.lsp_path}.sha256")
      release_prefix = File.join(project_root, "release")
      release_binary = File.join(release_prefix, "bin/amber-lsp")
      Dir.mkdir_p(File.dirname(release_binary))
      File.copy(fixture.lsp_path, release_binary)
      digest = Digest::SHA256.hexdigest(File.read(release_binary))
      checksum_dir = File.join(release_prefix, "share/amber_cli")
      Dir.mkdir_p(checksum_dir)
      File.write(File.join(checksum_dir, "checksums.txt"), "#{digest}  amber-lsp\n")

      check = AgentHookSpecHelper.run_hook(fixture, "check", "{}", {"AMBER_LSP_BIN" => release_binary})

      check[0].should eq(0)
      check[1].should eq("Amber agent setup is ready.\n")
    end
  end

  it "fails coverage when amber-lsp reports declined" do
    SpecHelper.within_temp_directory do |project_root|
      fixture = AgentHookSpecHelper.create_ready_project(project_root, coverage: "amber-lsp: declined unsupported file")

      check = AgentHookSpecHelper.run_hook(fixture, "check")

      check[0].should eq(2)
      check[1].should contain("amber-lsp does not cover this project main entry file")
    end
  end

  it "fails when the Claude plugin is stale" do
    SpecHelper.within_temp_directory do |project_root|
      fixture = AgentHookSpecHelper.create_ready_project(project_root)
      File.write(".amber/claude-marketplace/amber-lsp/.claude-plugin/plugin.json", %({"name":"amber-lsp","version":"0.9.0","description":"old"}\n))

      check = AgentHookSpecHelper.run_hook(fixture, "check")

      check[0].should eq(2)
      check[1].should contain("The Claude Amber LSP plugin files or settings are missing or out of date")
    end
  end

  it "fails when the Claude marketplace source is not nested under extraKnownMarketplaces" do
    SpecHelper.within_temp_directory do |project_root|
      fixture = AgentHookSpecHelper.create_ready_project(project_root)
      File.write(".claude/settings.json", <<-JSON)
        {
          "extraKnownMarketplaces": {
            "amber": {
              "source": "directory",
              "path": "./.amber/claude-marketplace"
            }
          },
          "enabledPlugins": {"amber-lsp@amber": true}
        }
        JSON

      check = AgentHookSpecHelper.run_hook(fixture, "check")

      check[0].should eq(2)
      check[1].should contain("The Claude Amber LSP plugin files or settings are missing or out of date")
    end
  end

  it "invalidates its cache when the setup record changes" do
    SpecHelper.within_temp_directory do |project_root|
      fixture = AgentHookSpecHelper.create_ready_project(project_root)
      first_check = AgentHookSpecHelper.run_hook(fixture, "check")
      first_check[0].should eq(0)
      first_calls = File.read(fixture.lsp_log).lines.size
      setup_manifest = AmberCLI::Agent::AgentSetupManifest.new(
        AmberCli::VERSION,
        "1.0.0",
        AmberCLI::Agent::AgentSetupGuidance::GENERATED_HOOK_VERSION,
      )
      File.write(".amber/agent_setup.json", setup_manifest.to_json + "\n ")

      second_check = AgentHookSpecHelper.run_hook(fixture, "check")

      second_check[0].should eq(0)
      File.read(fixture.lsp_log).lines.size.should be > first_calls
    end
  end

  it "blocks Edit and Write Crystal paths and allows Markdown edits in both setup states" do
    SpecHelper.within_temp_directory do |project_root|
      fixture = AgentHookSpecHelper.create_ready_project(project_root)
      payloads = [
        {"tool_name" => "Edit", "tool_input" => {"file_path" => "/project/src/model.cr"}}.to_json,
        {"tool_name" => "Write", "tool_input" => {"file_path" => "/project/src/new_model.cr"}}.to_json,
      ]
      markdown = {"tool_name" => "Edit", "tool_input" => {"file_path" => "/project/README.md"}}.to_json

      payloads.each do |payload|
        AgentHookSpecHelper.run_hook(fixture, "pre", payload)[0].should eq(0)
        refused = AgentHookSpecHelper.run_hook(fixture, "pre", payload, {"AMBER_LSP_BIN" => "/nonexistent"})
        refused[0].should eq(2)
        refused[2].should contain("The amber-lsp binary was not found at /nonexistent or on PATH.")
      end
      AgentHookSpecHelper.run_hook(fixture, "pre", markdown, {"AMBER_LSP_BIN" => "/nonexistent"})[0].should eq(0)
    end
  end

  it "blocks Codex apply_patch additions and Bash Crystal heredocs while allowing no-write Bash" do
    SpecHelper.within_temp_directory do |project_root|
      fixture = AgentHookSpecHelper.create_ready_project(project_root)
      codex_patch = {"tool_name" => "apply_patch", "tool_input" => {"command" => "*** Begin Patch\n*** Add File: src/new_model.cr\n+class NewModel\n+end\n*** End Patch"}}.to_json
      bash_heredoc = {"tool_name" => "Bash", "tool_input" => {"command" => "cat > src/new_model.cr <<'EOF'\nclass NewModel\nend\nEOF"}}.to_json
      no_write_bash = {"tool_name" => "Bash", "tool_input" => {"command" => "crystal-alpha spec"}}.to_json

      [codex_patch, bash_heredoc].each do |payload|
        AgentHookSpecHelper.run_hook(fixture, "pre", payload)[0].should eq(0)
        refused = AgentHookSpecHelper.run_hook(fixture, "pre", payload, {"AMBER_LSP_BIN" => "/nonexistent"})
        refused[0].should eq(2)
        refused[2].should contain("The amber-lsp binary was not found at /nonexistent or on PATH.")
      end
      AgentHookSpecHelper.run_hook(fixture, "pre", no_write_bash, {"AMBER_LSP_BIN" => "/nonexistent"})[0].should eq(0)
    end
  end

  it "detects Codex tee writes into Crystal files" do
    SpecHelper.within_temp_directory do |project_root|
      fixture = AgentHookSpecHelper.create_ready_project(project_root)
      tee_payload = {"tool_name" => "Bash", "tool_input" => {"command" => "printf 'class NewModel' | tee src/new_model.cr"}}.to_json

      result = AgentHookSpecHelper.run_hook(fixture, "pre", tee_payload, {"AMBER_LSP_BIN" => "/nonexistent"})

      result[0].should eq(2)
      result[2].should contain("The amber-lsp binary was not found")
    end
  end
end

private struct PostFeedback
  include JSON::Serializable

  @[JSON::Field(key: "hookSpecificOutput")]
  getter output : Context

  struct Context
    include JSON::Serializable

    @[JSON::Field(key: "hookEventName")]
    getter event : String
    @[JSON::Field(key: "additionalContext")]
    getter message : String
  end
end

describe "generated agent contracts" do
  {
    "Claude" => %({"tool_name":"Write","tool_input":{"file_path":"src/app.cr"}}),
    "Codex"  => %({"tool_name":"apply_patch","tool_input":{"command":"*** Begin Patch\\n*** Update File: src/app.cr\\n*** End Patch"}}),
  }.each do |harness, payload|
    it "A1 delivers #{harness} diagnostics as one nonblocking message or a repair" do
      SpecHelper.within_temp_directory do |root|
        fixture = AgentHookSpecHelper.create_ready_project(root)
        compiler = File.join(root, "fake-tools/crystal-alpha")
        File.write(compiler, "#!/bin/sh\nexit 0\n")
        File.chmod(compiler, 0o755)
        AgentHookSpecHelper.run_hook(fixture, "post").should eq({0, "", ""})
        clean = AgentHookSpecHelper.run_hook(fixture, "post", payload)
        clean[0].should eq(0)
        PostFeedback.from_json(clean[1]).output.message.should eq("amber-lsp: covered no diagnostics")
        warning = "warning: \"one\"\\path\tπ\nwarning: two\r\e[0m"
        post = AgentHookSpecHelper.run_hook(fixture, "post", payload, {"TEST_COVERAGE" => warning})
        post[0].should eq(0)
        post[2].should eq("")
        context = PostFeedback.from_json(post[1]).output
        context.event.should eq("PostToolUse")
        context.message.should eq(warning)
        repair = AgentHookSpecHelper.run_hook(fixture, "post", payload, {"TEST_COVERAGE" => "error: repair", "TEST_COVERAGE_EXIT" => "1"})
        repair.should eq({2, "", "error: repair\n"})
      end
    end
  end

  it "A1 keeps every file in one Codex response, even when the last file fails" do
    SpecHelper.within_temp_directory do |root|
      fixture = AgentHookSpecHelper.create_ready_project(root)
      File.write("src/other.cr", "")
      File.write(fixture.lsp_path, <<-SH)
        #!/bin/sh
        case "$2" in
          */app.cr) echo 'warning: first' ;;
          */other.cr) echo 'warning: second'; exit "$TEST_COVERAGE_EXIT" ;;
        esac
        SH
      payload = %({"tool_name":"apply_patch","tool_input":{"command":"*** Begin Patch\\n*** Update File: src/app.cr\\n*** Add File: src/other.cr\\n*** End Patch"}})
      env = {"CRYSTAL" => "/usr/bin/true"}
      post = AgentHookSpecHelper.run_hook(fixture, "post", payload, env)
      PostFeedback.from_json(post[1]).output.message.should eq("warning: first\nwarning: second")
      env["TEST_COVERAGE_EXIT"] = "1"
      AgentHookSpecHelper.run_hook(fixture, "post", payload, env).should eq({2, "", "warning: first\nwarning: second\n"})
    end
  end

  it "A2 checks unrequired source in the main file's context and names the broken file" do
    compiler = Process.find_executable("crystal-alpha") || raise "Missing crystal-alpha"
    SpecHelper.within_temp_directory do |root|
      fixture = AgentHookSpecHelper.create_ready_project(root)
      environment = {"CRYSTAL" => compiler, "PATH" => ENV["PATH"]? || ""}
      File.write(".amber.yml", "app: hook_app\ntype: web\n")
      File.write("src/app.cr", "class Price\nend\n")
      Dir.mkdir_p("src/pricing")
      path = "src/pricing/parts price.cr"
      File.write(path, "class PartsPrice < Price\nend\n")
      AgentHookSpecHelper.run_hook(fixture, "stop", AgentHookMessages::FIRST_STOP, environment).should eq({0_u8, "", ""})
      File.write(path, "class PartsPrice < MissingBaseClass\nend\n")
      expect_compile_error(fixture, environment, path)
    end
  end

  # `require "./src/**"` in a native or game app would load files for another
  # platform or for a build step that has not run.
  {
    "a native app"          => "type: native\n",
    "a game app"            => nil,
    "a type that names web" => "type: webview\n",
    "a web type in a value" => "app: \"type: web\"\n",
  }.each do |kind, configuration|
    it "A2 checks only what the main file requires in #{kind}" do
      compiler = Process.find_executable("crystal-alpha") || raise "Missing crystal-alpha"
      SpecHelper.within_temp_directory do |root|
        fixture = AgentHookSpecHelper.create_ready_project(root)
        environment = {"CRYSTAL" => compiler, "PATH" => ENV["PATH"]? || ""}
        File.write(".amber.yml", configuration) if configuration
        File.write("src/other_platform.cr", "class OtherPlatform < MissingBaseClass\nend\n")
        AgentHookSpecHelper.run_hook(fixture, "stop", AgentHookMessages::FIRST_STOP, environment).should eq({0_u8, "", ""})

        File.write("src/app.cr", "require \"./other_platform\"\n")
        expect_compile_error(fixture, environment, "src/other_platform.cr")
      end
    end
  end

  ["type: web", "type:   'web'  ", "type: \"web\" # the default"].each do |line|
    it "A2 reads #{line.inspect} as a web app" do
      compiler = Process.find_executable("crystal-alpha") || raise "Missing crystal-alpha"
      SpecHelper.within_temp_directory do |root|
        fixture = AgentHookSpecHelper.create_ready_project(root)
        environment = {"CRYSTAL" => compiler, "PATH" => ENV["PATH"]? || ""}
        File.write(".amber.yml", "app: hook_app\n#{line}\ndatabase: sqlite\n")
        File.write("src/unrequired.cr", "class Unrequired < MissingBaseClass\nend\n")
        expect_compile_error(fixture, environment, "src/unrequired.cr")
      end
    end
  end

  it "A4 stays silent at idle and invokes only one build at Stop" do
    SpecHelper.within_temp_directory do |root|
      fixture = AgentHookSpecHelper.create_ready_project(root)
      compiler = File.join(root, "fake-tools/crystal-alpha")
      File.write(compiler, "#!/bin/sh\necho \"$*\" >> calls\n[ \"$1\" = build ]\n")
      File.chmod(compiler, 0o755)
      AgentHookSpecHelper.run_hook(fixture, "pre").should eq({0, "", ""})
      AgentHookSpecHelper.run_hook(fixture, "stop").should eq({0, "", ""})
      File.read_lines("calls").size.should eq(1)
      File.read("calls").should contain("build --no-codegen")
    end
  end

  it "A3 allows only the recommended Claude subcommands on fresh setup" do
    SpecHelper.within_temp_directory do
      Dir.mkdir_p("src")
      File.write("shard.yml", "name: app\n")
      File.write("src/app.cr", "")
      AmberCLI::Commands::SetupAgentCommand.new("setup:agent").execute
      settings = File.read(".claude/settings.json")
      ["amber-lsp lookup *", "crystal-alpha tool format *", "crystal-alpha watch src/app.cr", "crystal-alpha spec", "amber setup:agent"].each do |rule|
        settings.should contain("Bash(#{rule})")
      end
      settings.scan(/Bash\(/).size.should eq(5)
    end
  end

  it "A5 replaces obsolete instructions in both marked blocks and keeps surrounding text" do
    SpecHelper.within_temp_directory do
      Dir.mkdir_p("src")
      File.write("shard.yml", "name: app\n")
      File.write("src/app.cr", "")
      command = AmberCLI::Commands::SetupAgentCommand.new("setup:agent")
      command.execute
      paths = ["CLAUDE.md", "AGENTS.md"]
      paths.each do |path|
        File.write(path, "before\n<!-- amber-agent-loop:start -->\nRun `crystal-alpha watch build` after edits.\nUse `crystal-alpha spec --affected` when available.\n<!-- amber-agent-loop:end -->\nafter")
      end
      command.execute
      paths.each do |path|
        content = File.read(path)
        content.should start_with("before\n")
        content.should end_with("\nafter")
        content.should contain("`crystal-alpha spec`")
        content.should_not contain("--affected")
        content.should_not contain("watch build")
      end
      File.write("AGENTS.md", "<!-- amber-agent-loop:start -->")
      expect_raises(ArgumentError, "Incomplete Amber agent loop marker in AGENTS.md") { command.execute }
    end
  end

  it "A6 runs a Codex handler before Git, in a worktree subdirectory and fails visibly without execute permission" do
    SpecHelper.within_temp_directory do |root|
      fixture = AgentHookSpecHelper.create_ready_project(root)
      settings = AmberCLI::Agent::HookSettings.from_json(File.read(".codex/hooks.json"))
      events = settings.agent_hook_events || raise "Missing hooks"
      command = events.list_of_session_start_hook_groups.first.list_of_hooks.first.command || raise "Missing command"
      run = ->(directory : String) do
        out_io = IO::Memory.new
        errors = IO::Memory.new
        status = Process.run("sh", ["-c", command], chdir: directory, output: out_io, error: errors, env: fixture.environment)
        {status.exit_code, out_io.to_s, errors.to_s}
      end
      before = run.call(root)
      before[0].should eq(0)
      before[1].should contain("Amber agent setup is OK.")
      SpecHelper.git(Dir.current, "init", "-q")
      run.call("src").should eq(before)
      File.chmod(fixture.hook_path, 0o644)
      missing = run.call("src")
      missing[0].should eq(126)
      missing[2].should contain(".amber/amber-agent-hook")
      missing[2].should contain("Permission denied")
    end
  end
end

describe "agent command list" do
  it "checks each command and option with its tool once for both harnesses" do
    AmberCLI::Agent::AgentSetupGuidance::LIST_OF_COMMANDS.each_value do |pattern|
      command = pattern.rchop(" *").rchop(" __AMBER_MAIN__")
      arguments = command.split
      tool = arguments.shift
      if tool == "amber"
        AmberCLI::Core::CommandRegistry.find_command(arguments.join(" ")).should eq(AmberCLI::Commands::SetupAgentCommand)
        next
      end
      output = IO::Memory.new
      executable = tool == "amber-lsp" && File.file?("bin/amber-lsp") ? "bin/amber-lsp" : tool
      status = Process.run(executable, arguments + ["--help"], output: output, error: output)
      fail "#{command} --help failed: #{output}" unless status.success?
      if tool == "amber-lsp"
        output.to_s.should contain("Usage: #{command} QUERY ")
        output.to_s.should contain("[#{AmberCLI::Agent::AgentSetupGuidance::VERIFY_OPTION}]")
      else
        tool.should eq("crystal-alpha")
        output.to_s.should contain("Usage: crystal #{arguments.join(" ")} [options]")
      end
    end
  end

  it "matches both guides to the list and each harness's settings after a refresh" do
    SpecHelper.within_temp_directory do
      Dir.mkdir_p("src")
      File.write("shard.yml", "name: amber_cli\n")
      File.write("src/amber_cli.cr", "")
      command = AmberCLI::Commands::SetupAgentCommand.new("setup:agent")
      command.execute
      codex = File.read(".codex/hooks.json")
      current_start = %(root=$PWD; while [ -n \\"$root\\" ] && [ ! -f \\"$root/.amber/amber-agent-hook\\" ]; do [ \\"$root\\" = \\"${root%/*}\\" ] && break; root=${root%/*}; done; exec)
      codex.scan(current_start).size.should eq(4_u8)
      # Both forms that earlier versions wrote give way to today's, once each.
      ["", " || pwd"].each do |fallback|
        File.write(".codex/hooks.json", codex.gsub(current_start, "root=$(git rev-parse --show-toplevel 2>/dev/null#{fallback}) && exec"))
        File.read(".codex/hooks.json").should_not eq(codex)
        command.execute
        File.read(".codex/hooks.json").should eq(codex)
      end
      # A command of the person's own stays, also when it begins with a generated one.
      AmberCLI::Agent::MergeAgentHooksIntoSettings::LIST_OF_EARLIER_CODEX_PREFIXES.each do |prefix|
        earlier = AmberCLI::Agent::HookSettings.from_json(codex)
        events = earlier.agent_hook_events || raise "Missing Codex events"
        generated = events.list_of_pre_tool_use_hook_groups.first.list_of_hooks.first
        current_command = generated.command
        generated.command = "#{prefix}pre'"
        own_command = "#{prefix}pre' && echo done"
        events.list_of_pre_tool_use_hook_groups.first.list_of_hooks << AmberCLI::Agent::HookHandler.new("command", own_command)
        File.write(".codex/hooks.json", earlier.to_pretty_json)
        2.times do
          command.execute
          refreshed = AmberCLI::Agent::HookSettings.from_json(File.read(".codex/hooks.json"))
          events = refreshed.agent_hook_events || raise "Missing Codex events"
          events.list_of_pre_tool_use_hook_groups.flat_map(&.list_of_hooks).map(&.command).should eq([own_command, current_command])
        end
      end
      File.write(".codex/hooks.json", codex)
      hook = File.read(".amber/amber-agent-hook")
      hook.should contain(AmberCLI::Agent::AgentSetupGuidance::LIST_OF_COMMANDS[:setup])
      hook.should contain(AmberCLI::Agent::AgentSetupGuidance::LOOKUP)
      hook.should_not match(/__[A-Z_]+__/)
      [{"CLAUDE.md", ".claude/settings.json"}, {"AGENTS.md", ".codex/hooks.json"}].each do |path, config|
        settings = AmberCLI::Agent::HookSettings.from_json(File.read(config))
        guide = File.read(path)
        guide.should contain("`#{AmberCLI::Agent::AgentSetupGuidance::VERIFY_OPTION}`")
        AmberCLI::Agent::AgentSetupGuidance::LIST_OF_COMMANDS.each_value do |pattern|
          rule = pattern.sub("__AMBER_MAIN__", "src/amber_cli.cr")
          guide.should contain("`#{rule.rchop(" *")}")
          if path == "CLAUDE.md"
            permissions = settings.permissions || raise "Missing Claude permissions"
            permissions.list_of_allowed_rules.count("Bash(#{rule})").should eq(1)
          else
            # Codex hooks.json registers events. Its command policy belongs to the user.
            settings.permissions.should be_nil
            events = settings.agent_hook_events || raise "Missing Codex events"
            pre = events.list_of_pre_tool_use_hook_groups.first
            pre.matcher_pattern.should eq("apply_patch|Bash")
            handler = pre.list_of_hooks.first.command || raise "Missing preflight"
            example = rule.sub("lookup *", "lookup 'Array#sum' --verify").sub("format *", "format src/amber_cli.cr")
            payload = %({"tool_name":"Bash","tool_input":{"command":"#{example}"}})
            result = Process.run("sh", ["-c", handler], input: IO::Memory.new(payload), env: {"AMBER_LSP_BIN" => "/missing"})
            result.exit_code.should eq(0)
          end
        end
        # Catch extra recommendations even if every listed command is still present.
        guide.scan(/`([^`]+)`/).each do |match|
          example = match[1]
          next if example.starts_with?(".claude/") || example == AmberCLI::Agent::AgentSetupGuidance::VERIFY_OPTION
          listed = AmberCLI::Agent::AgentSetupGuidance::LIST_OF_COMMANDS.values.any? do |pattern|
            rule = pattern.sub("__AMBER_MAIN__", "src/amber_cli.cr")
            rule.ends_with?(" *") ? example.starts_with?(rule.rchop("*")) : example == rule
          end
          fail "#{path} recommends unlisted command #{example}" unless listed
        end
        guide.should_not contain("watch build")
        guide.should_not contain("--affected")
      end
    end
  end
end
