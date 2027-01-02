require "../amber_cli_spec"
require "../support/agent_hook_messages"
require "../../src/amber_cli/commands/setup_agent_command"

class RecordSetupAgentMessages < AmberCLI::Commands::SetupAgentCommand
  getter list_of_info_messages : Array(String) = [] of String
  getter list_of_warning_messages : Array(String) = [] of String

  protected def info(message : String)
    @list_of_info_messages << message
  end

  protected def warning(message : String)
    @list_of_warning_messages << message
  end
end

describe "amber setup:agent" do
  it "registers the setup command and short alias" do
    AmberCLI::Core::CommandRegistry.find_command("setup:agent").should_not be_nil
    AmberCLI::Core::CommandRegistry.find_command("agent").should eq(AmberCLI::Core::CommandRegistry.find_command("setup:agent"))
  end

  it "resolves CRYSTAL, then crystal-alpha, then stock crystal" do
    calls = [] of String
    lookup = ->(command : String) do
      calls << command
      {"crystal-alpha" => "/tools/crystal-alpha", "crystal" => "/tools/crystal"}[command]?
    end

    override = AmberCLI::Agent::ResolveCompilerForAgentLoop.new(" /custom/alpha\n", lookup)
    override.perform.should eq("/custom/alpha")
    override.stock_compiler?.should be_false
    calls.should be_empty

    blank_override = AmberCLI::Agent::ResolveCompilerForAgentLoop.new("  ", lookup)
    blank_override.perform.should eq("/tools/crystal-alpha")
    blank_override.stock_compiler?.should be_false
    calls.should eq(["crystal-alpha"])

    stock = AmberCLI::Agent::ResolveCompilerForAgentLoop.new(nil, ->(command : String) { command == "crystal" ? "/tools/crystal" : nil })
    stock.perform.should eq("/tools/crystal")
    stock.stock_compiler?.should be_true

    no_compiler = AmberCLI::Agent::ResolveCompilerForAgentLoop.new(nil, ->(command : String) { command == "acrystal" ? "/tools/acrystal" : nil })
    no_compiler.perform.should be_nil
  end

  it "merges hooks while preserving unrelated settings and remains idempotent" do
    existing = %({"permissions":{"allow":["Bash(git status)"]},"hooks":{"PreToolUse":[{"matcher":"Edit|Write|MultiEdit|NotebookEdit","extra":"stay","hooks":[{"type":"command","command":"bin/existing-hook","timeout":42}]}],"SessionStart":[{"hooks":[{"type":"command","command":"bin/start-hook"}]}]}})
    first = AmberCLI::Agent::MergeAgentHooksIntoSettings.new(existing).perform
    second = AmberCLI::Agent::MergeAgentHooksIntoSettings.new(first).perform

    second.should eq(first)
    first.should contain("Bash(git status)")
    first.should contain("bin/existing-hook")
    first.should contain("bin/start-hook")
    first.should contain(%("extra": "stay"))
    first.should contain(%("timeout": 42))
    ["session", "pre", "post", "stop"].each do |event|
      first.scan(/\.amber\/amber-agent-hook #{event}/).size.should eq(1)
    end
    first.should contain(%("Edit|Write|Bash"))
  end

  it "anchors every generated command to the project root for its agent" do
    claude = AmberCLI::Agent::MergeAgentHooksIntoSettings.new("", true).perform
    codex = AmberCLI::Agent::MergeAgentHooksIntoSettings.new("", false).perform

    %w[session pre post stop].each do |mode|
      claude.should contain("\\\"$CLAUDE_PROJECT_DIR\\\"/.amber/amber-agent-hook #{mode}")
      codex.should contain("sh -c 'root=$PWD; while [ -n \\\"$root\\\" ] && [ ! -f \\\"$root/.amber/amber-agent-hook\\\" ]; do [ \\\"$root\\\" = \\\"${root%/*}\\\" ] && break; root=${root%/*}; done; exec \\\"$root/.amber/amber-agent-hook\\\" #{mode}'")
    end
  end

  it "uses Codex tool names in its pre-edit matcher" do
    settings = AmberCLI::Agent::MergeAgentHooksIntoSettings.new("", false).perform

    settings.should contain(%("apply_patch|Bash"))
    settings.should_not contain("git rev-parse")
    settings.should contain(".amber/amber-agent-hook\\\" session")
    settings.should contain(".amber/amber-agent-hook\\\" pre")
  end

  it "matches the PostToolUse tools used by each agent" do
    claude = AmberCLI::Agent::HookSettings.from_json(AmberCLI::Agent::MergeAgentHooksIntoSettings.new("", true).perform)
    codex = AmberCLI::Agent::HookSettings.from_json(AmberCLI::Agent::MergeAgentHooksIntoSettings.new("", false).perform)

    if claude_events = claude.agent_hook_events
      claude_events.list_of_post_tool_use_hook_groups.first.list_of_hooks.first.additional_context_limit.should be_nil
      claude_events.list_of_post_tool_use_hook_groups.map(&.matcher_pattern).should eq(["Edit|Write"])
    else
      fail "Claude hooks were not generated"
    end
    if codex_events = codex.agent_hook_events
      codex_events.list_of_post_tool_use_hook_groups.first.list_of_hooks.first.additional_context_limit.should eq(0_u32)
      codex_events.list_of_pre_tool_use_hook_groups.first.list_of_hooks.first.additional_context_limit.should be_nil
      codex_events.list_of_post_tool_use_hook_groups.map(&.matcher_pattern).should eq(["apply_patch|Bash"])
    else
      fail "Codex hooks were not generated"
    end
  end

  it "installs the loop into a project without changing existing instructions twice" do
    SpecHelper.within_temp_directory do
      Dir.mkdir_p("src")
      File.write("src/custom_entry.cr", "puts :ok\n")
      File.write("shard.yml", "name: amber_cli\ntargets:\n  app_entry:\n    main: src/custom_entry.cr\n")
      File.write("CLAUDE.md", "# Existing Claude instructions\n")
      File.write("AGENTS.md", "# Existing Codex instructions\n")
      Dir.mkdir_p(".claude")
      Dir.mkdir_p(".codex")
      File.write(".claude/settings.json", %({"permissions":{"allow":["Read"],"deny":["Bash(git push *)"],"ask":["Bash(git pull *)"]}}))
      File.write(".codex/hooks.json", %({"description":"keep this","hooks":{"SessionStart":[]}}))

      command = RecordSetupAgentMessages.new("setup:agent")
      command.execute
      first_claude = File.read(".claude/settings.json")
      first_codex = File.read(".codex/hooks.json")
      first_instructions = File.read("CLAUDE.md")
      first_script = File.read(".amber/amber-agent-hook")
      command.execute

      File.read(".claude/settings.json").should eq(first_claude)
      File.read(".codex/hooks.json").should eq(first_codex)
      first_claude.should contain(%("allow": [))
      first_claude.should contain(%("Read"))
      first_claude.should contain("Bash(git push *)")
      first_claude.should contain("Bash(git pull *)")
      first_claude.should contain(".amber/amber-agent-hook session")
      first_codex.should contain("keep this")
      first_codex.scan("root=$PWD; while").size.should eq(4_u8)
      first_codex.should contain(%("apply_patch|Bash"))
      File.read("CLAUDE.md").should eq(first_instructions)
      File.read("AGENTS.md").scan(/amber-agent-loop:start/).size.should eq(1)
      first_instructions.should contain("# Existing Claude instructions")
      first_instructions.should contain("crystal-alpha spec")
      first_instructions.should contain("Before writing code that calls Grant, Amber, asset_pipeline, or Crystal standard library methods, list each method you will call and run `amber-lsp lookup 'Type.method'` (class method) or `amber-lsp lookup 'Type#method'` (instance method) for each one, adding `--verify` when the answer is unknown. Use exactly the signatures and return types it reports, and follow any card note it prints.")
      first_instructions.should contain("run `amber setup:agent` before editing")
      first_script.should contain("MAIN_FILE='src/custom_entry.cr'")
      setup_manifest = AmberCLI::Agent::AgentSetupManifest.from_json(File.read(".amber/agent_setup.json"))
      setup_manifest.amber_cli_version.should eq(AmberCli::VERSION)
      setup_manifest.minimum_amber_lsp_version.should eq("1.0.0")
      setup_manifest.generated_hook_version.should eq("9")
      File.file?(".amber/claude-marketplace/amber-lsp/.lsp.json").should be_true
      File.file?(".lsp.json").should be_false
      File.info(".amber/amber-agent-hook").permissions.to_i.&(0o111).should_not eq(0)
      command.list_of_info_messages.count("Updated: .amber/amber-agent-hook").should eq(1)
    end
  end

  it "reports ignore rules that keep tracked hook settings out of worktrees" do
    SpecHelper.within_temp_directory do
      File.write("shard.yml", "name: my_app\n")
      Dir.mkdir_p("src")
      File.write("src/my_app.cr", "puts :ok\n")
      Dir.mkdir_p(".git/info")
      File.write(".gitignore", "/.claude/\n")
      File.write(".git/info/exclude", ".codex/\n")

      command = RecordSetupAgentMessages.new("setup:agent")
      command.execute

      command.list_of_warning_messages.size.should eq(2)
      command.list_of_warning_messages.should contain("Git ignore rule .git/info/exclude:1:.codex/ matches .codex/hooks.json; agent worktrees will run without those hooks.")
      command.list_of_warning_messages.should contain("Git ignore rule .gitignore:1:/.claude/ matches .claude/settings.json; agent worktrees will run without those hooks.")
    end
  end

  it "honors a later ignore negation for hook settings" do
    SpecHelper.within_temp_directory do
      File.write("shard.yml", "name: my_app\n")
      Dir.mkdir_p("src")
      File.write("src/my_app.cr", "puts :ok\n")
      File.write(".gitignore", "/.claude/\n!/.claude/\n")

      command = RecordSetupAgentMessages.new("setup:agent")
      command.execute

      command.list_of_warning_messages.should_not contain("Git ignore rule .gitignore:1:/.claude/")
    end
  end

  it "runs pre, post, and stop against a fake compiler and LSP" do
    SpecHelper.within_temp_directory do |project|
      Dir.mkdir_p("src")
      File.write("src/my app.cr", "puts :ok\n")
      File.write("shard.yml", "name: my_app\ntargets:\n  my_app:\n    main: src/my_app.cr\n")
      File.write("src/my_app.cr", "puts :ok\n")
      AmberCLI::Commands::SetupAgentCommand.new("setup:agent").execute

      tools = File.join(project, "fake-tools")
      Dir.mkdir_p(tools)
      compiler = File.join(tools, "crystal-alpha")
      lsp = File.join(tools, "amber-lsp")
      log = File.join(project, "calls.log")
      File.write(compiler, "#!/bin/sh\nprintf 'compiler %s\\n' \"$*\" >> \"$TEST_COMMAND_LOG\"\n[ \"${TEST_BUILD_EXIT:-0}\" -eq 0 ] || echo 'build failed' >&2\nexit \"${TEST_BUILD_EXIT:-0}\"\n")
      File.write(lsp, "#!/bin/sh\nprintf 'lsp %s\\n' \"$*\" >> \"$TEST_COMMAND_LOG\"\nif [ \"${TEST_LSP_EXIT:-0}\" -ne 0 ]; then\n  echo 'lsp violation'\n  exit \"$TEST_LSP_EXIT\"\nfi\n")
      File.chmod(compiler, 0o755)
      File.chmod(lsp, 0o755)
      File.write(".lsp.json", {"amber" => {"command" => lsp}}.to_pretty_json + "\n")
      path = "#{tools}:/usr/bin:/bin"
      hook = File.join(project, ".amber/amber-agent-hook")

      run_hook = ->(event : String, payload : String, build_exit : String) do
        output = IO::Memory.new
        errors = IO::Memory.new
        # This fixture exercises PATH discovery, including the stock-only fallback.
        status = Process.run(hook, [event], input: IO::Memory.new(payload), output: output, error: errors,
          env: {"PATH" => path, "CRYSTAL" => nil, "TEST_COMMAND_LOG" => log, "TEST_BUILD_EXIT" => build_exit})
        {status.exit_code, output.to_s, errors.to_s}
      end

      run_hook.call("pre", "{}", "0")[0].should eq(0)
      edited_file = File.join(project, "src/my app.cr")
      run_hook.call("post", {"tool_name" => "Edit", "tool_input" => {"file_path" => edited_file}}.to_json, "0")[0].should eq(0)
      calls = File.read(log)
      calls.should_not contain("compiler watch")
      calls.should contain("compiler tool format #{edited_file}")
      calls.should contain("lsp --check #{edited_file}")
      calls.should_not contain("compiler watch build")

      quoted_file = File.join(project, %(src/odd"file.cr))
      File.write(quoted_file, "puts :ok\n")
      run_hook.call("post", {"tool_name" => "Edit", "tool_input" => {"file_path" => quoted_file}}.to_json, "0")[0].should eq(0)
      File.read(log).should contain("compiler tool format #{quoted_file}")

      previous_calls = File.read(log)
      run_hook.call("post", {"tool_name" => "Edit", "tool_input" => {"file_path" => "README.md"}}.to_json, "0")[0].should eq(0)
      File.read(log).should eq(previous_calls)

      another_file = File.join(project, "src/another_file.cr")
      File.write(another_file, "puts :ok\n")
      patch = "*** Begin Patch\n*** Update File: src/my app.cr\n*** Update File: src/another_file.cr\n*** End Patch"
      codex_payload = {"tool_name" => "apply_patch", "tool_input" => {"command" => patch}}.to_json
      run_hook.call("post", codex_payload, "0")[0].should eq(0)
      codex_calls = File.read(log)
      codex_calls.should match(/compiler tool format .*\/src\/another_file\.cr/)
      codex_calls.should match(/lsp --check .*\/src\/another_file\.cr/)

      added_file = File.join(File.realpath(project), "src/added_by_patch.cr")
      File.write(added_file, "puts :added_by_patch\n")
      add_patch = "*** Begin Patch\n*** Add File: src/added_by_patch.cr\n+puts :added_by_patch\n*** End Patch"
      add_payload = {"tool_name" => "apply_patch", "tool_input" => {"command" => add_patch}}.to_json
      run_hook.call("post", add_payload, "0")[0].should eq(0)
      add_calls = File.read(log)
      add_calls.should contain("compiler tool format #{added_file}")
      add_calls.should contain("lsp --check #{added_file}")

      bash_file = File.join(File.realpath(project), "src/bash_write.cr")
      File.write(bash_file, "puts :bash_write\n")
      bash_payload = {"tool_name" => "Bash", "tool_input" => {"command" => "cat > src/bash_write.cr <<'EOF'\nputs :bash_write\nEOF"}}.to_json
      run_hook.call("post", bash_payload, "0")[0].should eq(0)
      bash_calls = File.read(log)
      bash_calls.should contain("compiler tool format #{bash_file}")
      bash_calls.should contain("lsp --check #{bash_file}")

      tee_file = File.join(File.realpath(project), "src/tee_write.cr")
      File.write(tee_file, "puts :tee_write\n")
      tee_payload = {"tool_name" => "Bash", "tool_input" => {"command" => "printf 'puts :tee_write' | tee src/tee_write.cr"}}.to_json
      run_hook.call("post", tee_payload, "0")[0].should eq(0)
      tee_calls = File.read(log)
      tee_calls.should contain("compiler tool format #{tee_file}")
      tee_calls.should contain("lsp --check #{tee_file}")

      diagnostic_output = IO::Memory.new
      diagnostic_errors = IO::Memory.new
      diagnostic_status = Process.run(hook, ["post"], input: IO::Memory.new({"tool_name" => "Edit", "tool_input" => {"file_path" => edited_file}}.to_json),
        output: diagnostic_output, error: diagnostic_errors,
        env: {"PATH" => path, "CRYSTAL" => nil, "TEST_COMMAND_LOG" => log, "TEST_LSP_EXIT" => "1"})
      diagnostic_status.exit_code.should eq(2)
      diagnostic_errors.to_s.should contain("lsp violation")

      failed = run_hook.call("stop", AgentHookMessages::FIRST_STOP, "1")
      failed.should eq({2_u8, "", "build failed\n\n#{AgentHookMessages::REPAIR}"})
      run_hook.call("errors", "", "1").should eq({1_u8, "", "build failed\n"})
      run_hook.call("stop", "{}", "0").should eq({0_u8, "", ""})
      File.read(log).should contain("compiler build --no-codegen --stdin-filename amber-agent-check.cr")
      run_hook.call("pre", "{}", "2")[0].should eq(0)

      File.rename(compiler, File.join(tools, "crystal"))
      inherited_compiler = ENV["CRYSTAL"]?
      stock_result = begin
        ENV["CRYSTAL"] = compiler
        run_hook.call("stop", "{}", "0")
      ensure
        ENV["CRYSTAL"] = inherited_compiler
      end
      stock_result.should eq({0_u8, "", ""})
      run_hook.call("errors", "", "0").should eq({0_u8, "", ""})
      run_hook.call("pre", "{}", "0").should eq({0_u8, "", "amber-agent-hook: fast rebuilds need crystal-alpha; using stock crystal\n"})

      override_compiler = File.join(tools, "custom-alpha")
      File.write(override_compiler, "#!/bin/sh\nprintf 'override %s\\n' \"$*\" >> \"$TEST_COMMAND_LOG\"\n")
      File.chmod(override_compiler, 0o755)
      override_status = Process.run(hook, ["stop"], input: IO::Memory.new("{}"), output: IO::Memory.new,
        error: IO::Memory.new, env: {"PATH" => path, "CRYSTAL" => "  #{override_compiler} ", "TEST_COMMAND_LOG" => log})
      override_status.exit_code.should eq(0)
      File.read(log).should contain("override build --no-codegen")
    end
  end

  it "uses the no-targets shard name as the main file" do
    SpecHelper.within_temp_directory do
      Dir.mkdir_p("src")
      File.write("shard.yml", "name: fallback_app\nversion: 0.1.0\n")
      File.write("src/fallback_app.cr", "puts :ok\n")

      AmberCLI::Commands::SetupAgentCommand.new("setup:agent").execute

      File.read(".amber/amber-agent-hook").should contain("MAIN_FILE='src/fallback_app.cr'")
    end
  end

  it "sets up plain Crystal without adding Amber configuration or dependencies" do
    SpecHelper.within_temp_directory do
      Dir.mkdir_p("src")
      File.write("shard.yml", "name: plain_app\nversion: 0.1.0\n")
      File.write("src/plain_app.cr", "puts :ok\n")

      command = RecordSetupAgentMessages.new("setup:agent")
      command.execute

      Dir.exists?("config").should be_false
      File.exists?(".amber-lsp.yml").should be_false
      File.read("shard.yml").should_not contain("dependencies:")
      File.file?(".amber/amber-agent-hook").should be_true
      File.file?(".amber/agent_setup.json").should be_true
      File.file?(".amber/claude-marketplace/.claude-plugin/marketplace.json").should be_true
      File.file?(".amber/claude-marketplace/amber-lsp/.claude-plugin/plugin.json").should be_true
      File.file?(".claude/settings.json").should be_true
      File.file?(".codex/hooks.json").should be_true
      File.read("CLAUDE.md").should contain("Before writing code that calls Crystal standard library methods or methods from this project's own shards")
      File.read("AGENTS.md").should contain("Before writing code that calls Crystal standard library methods or methods from this project's own shards")
      File.read("CLAUDE.md").should_not contain("Before writing code that calls Grant, Amber, asset_pipeline")
    end
  end

  it "corrects older marked agent instructions on rerun" do
    SpecHelper.within_temp_directory do
      Dir.mkdir_p("src")
      File.write("shard.yml", "name: amber_cli\n")
      File.write("src/amber_cli.cr", "puts :ok\n")
      older_instructions = "# Keep this\n\n<!-- amber-agent-loop:start -->\n## Agent loop\n\nUse `crystal spec --affected` when available.\nBefore using a library API you are not sure of, run\n`amber-lsp lookup 'Type.method'` or use the LSP tool's workspaceSymbol/hover.\nThe SessionStart hook reports whether setup is complete.\n<!-- amber-agent-loop:end -->\n"
      File.write("CLAUDE.md", older_instructions)
      File.write("AGENTS.md", older_instructions)

      command = AmberCLI::Commands::SetupAgentCommand.new("setup:agent")
      command.execute
      first_instructions = File.read("CLAUDE.md")
      first_instructions.should contain("# Keep this")
      first_instructions.should contain("Use `crystal-alpha spec`")
      first_instructions.should_not contain("Use `crystal spec --affected`")
      first_instructions.should contain("Before writing code that calls Grant, Amber, asset_pipeline, or Crystal standard library methods, list each method you will call and run `amber-lsp lookup 'Type.method'` (class method) or `amber-lsp lookup 'Type#method'` (instance method) for each one, adding `--verify` when the answer is unknown. Use exactly the signatures and return types it reports, and follow any card note it prints.")
      first_instructions.should_not contain("Before using a library API you are not sure of")
      File.read("AGENTS.md").should eq(first_instructions)

      command.execute
      File.read("CLAUDE.md").should eq(first_instructions)
    end
  end

  it "treats the installed alpha without watch coordination as a build-only compiler" do
    SpecHelper.within_temp_directory do |project|
      Dir.mkdir_p("src")
      File.write("shard.yml", "name: my_app\ntargets:\n  my_app:\n    main: src/my_app.cr\n")
      File.write("src/my_app.cr", "puts :ok\n")
      AmberCLI::Commands::SetupAgentCommand.new("setup:agent").execute

      tools = File.join(project, "fake-tools")
      Dir.mkdir_p(tools)
      compiler = File.join(tools, "crystal-alpha")
      log = File.join(project, "calls.log")
      File.write(compiler, "#!/bin/sh\nprintf 'compiler %s\\n' \"$*\" >> \"$TEST_COMMAND_LOG\"\ncase \"$1\" in\n  watch) echo 'Usage: crystal watch [options] [programfile]'; exit 1 ;;\n  build) exit 0 ;;\nesac\n")
      File.chmod(compiler, 0o755)
      hook = File.join(project, ".amber/amber-agent-hook")
      environment = {"PATH" => "#{tools}:/usr/bin:/bin", "CRYSTAL" => nil, "TEST_COMMAND_LOG" => log}

      pre_output = IO::Memory.new
      pre_errors = IO::Memory.new
      pre_status = Process.run(hook, ["pre"], input: IO::Memory.new("{}"), output: pre_output, error: pre_errors, env: environment)
      pre_status.exit_code.should eq(0)
      pre_output.to_s.should_not contain("Usage:")

      stop_output = IO::Memory.new
      stop_errors = IO::Memory.new
      stop_status = Process.run(hook, ["stop"], input: IO::Memory.new("{}"), output: stop_output, error: stop_errors, env: environment)
      stop_status.exit_code.should eq(0)
      stop_errors.to_s.should_not contain("Usage:")
      calls = File.read(log)
      calls.should_not contain("compiler watch status")
      stop_errors.to_s.should eq("")
      calls.should_not contain("compiler watch hold")
      calls.should_not contain("compiler watch release")
      calls.should_not contain("compiler watch build")
      calls.should contain("compiler build --no-codegen --stdin-filename amber-agent-check.cr")
    end
  end

  it "blocks post without an LSP and finds a configured LSP when one is available" do
    SpecHelper.within_temp_directory do |project|
      Dir.mkdir_p("src")
      File.write("shard.yml", "name: my_app\ntargets:\n  my_app:\n    main: src/my_app.cr\n")
      File.write("src/my_app.cr", "puts :ok\n")
      AmberCLI::Commands::SetupAgentCommand.new("setup:agent").execute
      File.write(".lsp.json", {"amber" => {"command" => "/missing/amber-lsp"}}.to_pretty_json + "\n")

      tools = File.join(project, "fake-tools")
      Dir.mkdir_p(tools)
      compiler = File.join(tools, "crystal-alpha")
      log = File.join(project, "calls.log")
      File.write(compiler, "#!/bin/sh\nprintf 'compiler %s\\n' \"$*\" >> \"$TEST_COMMAND_LOG\"\nif [ \"${TEST_FORMAT_EXIT:-0}\" -ne 0 ]; then\n  echo 'format failed'\n  exit \"$TEST_FORMAT_EXIT\"\nfi\n")
      File.chmod(compiler, 0o755)
      hook = File.join(project, ".amber/amber-agent-hook")
      payload = {"tool_name" => "Edit", "tool_input" => {"file_path" => "src/my_app.cr"}}.to_json
      File.write("src/other.cr", "puts :other\n")
      patch = "*** Begin Patch\n*** Update File: src/my_app.cr\n*** Update File: src/other.cr\n*** End Patch"
      multiple_files_payload = {"tool_name" => "apply_patch", "tool_input" => {"command" => patch}}.to_json
      environment = {"PATH" => "#{tools}:/usr/bin:/bin", "CRYSTAL" => nil, "TEST_COMMAND_LOG" => log}

      errors = IO::Memory.new
      missing_status = Process.run(hook, ["post"], input: IO::Memory.new(multiple_files_payload), output: IO::Memory.new, error: errors, env: environment)
      missing_status.exit_code.should eq(2)
      errors.to_s.should contain("The amber-lsp binary was not found at amber-lsp or on PATH.")
      errors.to_s.should contain("Tell the user to run `amber setup:agent` in this project, then continue.")
      errors.to_s.should_not contain("amber-lsp unavailable")
      File.file?(log).should be_false

      project_lsp = File.join(project, "bin/amber-lsp")
      Dir.mkdir_p("bin")
      File.write(project_lsp, "#!/bin/sh\nprintf 'project-lsp %s\\n' \"$*\" >> \"$TEST_COMMAND_LOG\"\n")
      File.chmod(project_lsp, 0o755)
      errors = IO::Memory.new
      project_status = Process.run(hook, ["post"], input: IO::Memory.new(payload), output: IO::Memory.new, error: errors, env: environment)
      project_status.exit_code.should eq(0)
      errors.to_s.should be_empty
      File.read(log).should contain("project-lsp --check ")

      path_lsp = File.join(tools, "amber-lsp")
      File.write(path_lsp, "#!/bin/sh\nprintf 'path-lsp %s\\n' \"$*\" >> \"$TEST_COMMAND_LOG\"\n")
      File.chmod(path_lsp, 0o755)
      File.write(".lsp.json", {"amber" => {"command" => "amber-lsp"}}.to_pretty_json + "\n")
      project_calls_before = File.read(log).scan(/project-lsp --check /).size
      project_priority = Process.run(hook, ["post"], input: IO::Memory.new(payload), output: IO::Memory.new,
        error: IO::Memory.new, env: environment)
      project_priority.exit_code.should eq(0)
      File.read(log).scan(/project-lsp --check /).size.should eq(project_calls_before + 1)
      File.read(log).should_not contain("path-lsp --check ")

      File.delete(project_lsp)
      File.write(".lsp.json", {"amber" => {"command" => "/missing/amber-lsp"}}.to_pretty_json + "\n")
      path_status = Process.run(hook, ["post"], input: IO::Memory.new(payload), output: IO::Memory.new,
        error: IO::Memory.new, env: environment)
      path_status.exit_code.should eq(0)
      File.read(log).should contain("path-lsp --check ")

      configured_lsp = File.join(tools, "configured-lsp")
      File.write(configured_lsp, "#!/bin/sh\nprintf 'configured-lsp %s\\n' \"$*\" >> \"$TEST_COMMAND_LOG\"\n")
      File.chmod(configured_lsp, 0o755)
      File.write(".lsp.json", {"amber" => {"command" => configured_lsp}}.to_pretty_json + "\n")
      configured_status = Process.run(hook, ["post"], input: IO::Memory.new(payload), output: IO::Memory.new,
        error: IO::Memory.new, env: environment)
      configured_status.exit_code.should eq(0)
      File.read(log).should contain("configured-lsp --check ")

      format_errors = IO::Memory.new
      failed_format = Process.run(hook, ["post"], input: IO::Memory.new(payload), output: IO::Memory.new,
        error: format_errors, env: environment.merge({"TEST_FORMAT_EXIT" => "1"}))
      failed_format.exit_code.should eq(2)
      format_errors.to_s.should contain("format failed")
    end
  end
end

describe AmberCLI::Agent::MergeAgentHooksIntoSettings do
  describe ".generated_command_for" do
    it "uses the root that Claude names, and for Codex the nearest folder that holds the hook" do
      AmberCLI::Agent::MergeAgentHooksIntoSettings.generated_command_for("post", true).should contain("$CLAUDE_PROJECT_DIR")
      AmberCLI::Agent::MergeAgentHooksIntoSettings.generated_command_for("post", false).should contain("root=$PWD; while ")
    end

    # Runs the text that `amber setup:agent` gives Codex, in a real shell.
    {
      "in its own repository"              => {"my_app", ""},
      "below a repository that takes it"   => {"outer", ""},
      "below a repository that ignores it" => {"outer", "my_app/\n"},
      "without any repository"             => {nil, ""},
    }.each do |situation, (repository, ignore_rule)|
      ["", "src"].each do |start_folder|
        it "runs the app's hook for Codex #{situation}, from #{start_folder.empty? ? "its root" : start_folder}" do
          SpecHelper.within_temp_directory do |temp_dir|
            outer_path = File.join(File.realpath(temp_dir), "outer folder")
            project_path = File.join(outer_path, "my_app")
            Dir.mkdir_p(File.join(project_path, ".amber"))
            Dir.mkdir_p(File.join(project_path, "src"))
            hook_path = File.join(project_path, ".amber", "amber-agent-hook")
            File.write(hook_path, "#!/bin/sh\nprintf '%s ' \"$0\" \"$@\"\n", perm: 0o755)
            if repository
              SpecHelper.git(repository == "outer" ? outer_path : project_path, "init", "--quiet")
              File.write(File.join(outer_path, ".gitignore"), ignore_rule)
            end
            output = IO::Memory.new
            errors = IO::Memory.new
            command = AmberCLI::Agent::MergeAgentHooksIntoSettings.generated_command_for("pre", false)

            status = Process.run("sh", ["-c", command], chdir: File.join(project_path, start_folder), output: output, error: errors)

            errors.to_s.should eq("")
            output.to_s.should eq("#{hook_path} pre ")
            status.exit_code.should eq(0)
          end
        end
      end
    end

    context "at the boundary with the final Stop event" do
      it "invokes Stop in the Codex project" do
        AmberCLI::Agent::MergeAgentHooksIntoSettings.generated_command_for("stop", false).should contain("amber-agent-hook\" stop")
      end
    end

    context "just past the boundary" do
      it "fails visibly for Codex when no folder upward holds a hook" do
        SpecHelper.within_temp_directory do |temp_dir|
          errors = IO::Memory.new
          command = AmberCLI::Agent::MergeAgentHooksIntoSettings.generated_command_for("pre", false)

          status = Process.run("sh", ["-c", command], chdir: temp_dir, error: errors)

          # `sh` answers 126 on macOS and 127 on Linux when `exec` finds no program.
          [126, 127].should contain(status.exit_code)
          errors.to_s.should contain("/.amber/amber-agent-hook")
        end
      end

      # `C:/x` is how a shell on Windows may write its folder: no step up ends at "".
      it "fails visibly for Codex when the last step up leaves the folder as it was" do
        SpecHelper.within_temp_directory do |temp_dir|
          command = AmberCLI::Agent::MergeAgentHooksIntoSettings.generated_command_for("pre", false)
          command.should contain("root=$PWD;")

          answer = AmberCLI::Git::RunGit.new(temp_dir, ["-c", command.sub("root=$PWD;", "root=C:/x;")], "sh", 20.seconds).perform

          [126, 127].should contain(answer.exit_code)
          answer.words.should contain("C:/.amber/amber-agent-hook")
        end
      end

      it "keeps Claude variables out of Codex" do
        AmberCLI::Agent::MergeAgentHooksIntoSettings.generated_command_for("post", false).should_not contain("$CLAUDE_PROJECT_DIR")
      end
    end
  end

  describe ".post_matcher_for" do
    it "selects the tools that report each editor's changed paths" do
      AmberCLI::Agent::MergeAgentHooksIntoSettings.post_matcher_for(true).should eq("Edit|Write")
      AmberCLI::Agent::MergeAgentHooksIntoSettings.post_matcher_for(false).should eq("apply_patch|Bash")
    end

    context "at the boundary with a shell write" do
      it "checks Codex shell edits" do
        AmberCLI::Agent::MergeAgentHooksIntoSettings.post_matcher_for(false).should contain("Bash")
      end
    end

    context "just past the boundary" do
      it "excludes Codex patch events in Claude" do
        AmberCLI::Agent::MergeAgentHooksIntoSettings.post_matcher_for(true).should_not contain("apply_patch")
      end
    end
  end

  describe "#perform" do
    it "binds watch to the declared target" do
      settings = AmberCLI::Agent::MergeAgentHooksIntoSettings.new("", true, "bin/custom.cr").perform
      settings.should contain("Bash(crystal-alpha watch bin/custom.cr)")
    end

    context "at the boundary with one existing matching rule" do
      it "keeps a single copy across refreshes" do
        existing = %({"permissions":{"allow":["Bash(crystal-alpha spec)"]}})
        settings = AmberCLI::Agent::MergeAgentHooksIntoSettings.new(existing, true, "src/app.cr").perform
        settings.scan("Bash(crystal-alpha spec)").size.should eq(1)
      end
    end

    context "just past the boundary with malformed settings" do
      it "refuses to overwrite a non-array allow list" do
        settings = AmberCLI::Agent::MergeAgentHooksIntoSettings.new(%({"permissions":{"allow":false}}), true, "src/app.cr")
        expect_raises(JSON::ParseException, /allow/) { settings.perform }
      end
    end
  end
end

describe AmberCLI::Agent::AgentSetupGuidance do
  describe ".uses_amber_v2_stack?" do
    it "recognizes a project with a direct Grant dependency" do
      SpecHelper.within_temp_directory do |root|
        File.write("shard.yml", "name: library\ndependencies:\n  grant: {}\n")
        AmberCLI::Agent::AgentSetupGuidance.uses_amber_v2_stack?(root).should be_true
      end
    end

    context "at the boundary with the CLI shard itself" do
      it "recognizes Amber CLI by its exact name" do
        SpecHelper.within_temp_directory do
          File.write("shard.yml", "name: amber_cli\n")
          AmberCLI::Agent::AgentSetupGuidance.uses_amber_v2_stack?(Dir.current).should be_true
        end
      end
    end

    context "just past the boundary" do
      it "rejects a similar shard name" do
        SpecHelper.within_temp_directory do
          File.write("shard.yml", "name: amber_cli_extra\n")
          AmberCLI::Agent::AgentSetupGuidance.uses_amber_v2_stack?(Dir.current).should be_false
        end
      end
    end
  end

  describe ".required_lookup_instruction_for" do
    it "selects plain Crystal guidance for an independent shard" do
      SpecHelper.within_temp_directory do |root|
        File.write("shard.yml", "name: library\n")
        AmberCLI::Agent::AgentSetupGuidance.required_lookup_instruction_for(root).should contain("project's own shards")
      end
    end

    context "at the boundary with an Amber dependency" do
      it "includes the framework APIs" do
        SpecHelper.within_temp_directory do
          File.write("shard.yml", "name: app\ndependencies:\n  amber: {}\n")
          AmberCLI::Agent::AgentSetupGuidance.required_lookup_instruction_for(Dir.current).should contain("Grant, Amber")
        end
      end
    end

    context "just past the boundary" do
      it "omits Amber APIs when the manifest is missing" do
        SpecHelper.within_temp_directory do
          AmberCLI::Agent::AgentSetupGuidance.required_lookup_instruction_for(Dir.current).should_not contain("Grant, Amber")
        end
      end
    end
  end

  describe ".instructions" do
    it "renders the selected lookup instruction and the exact watch target" do
      guide = AmberCLI::Agent::AgentSetupGuidance.instructions("bin/custom.cr", "Look up each call.")
      guide.should contain("`crystal-alpha watch bin/custom.cr`")
      guide.should contain("Look up each call.")
      guide.should_not contain("__AMBER_MAIN__")
    end

    it "names Gemma only in an app that has its initializer" do
      SpecHelper.within_temp_directory do
        AmberCLI::Agent::AgentSetupGuidance.instructions("main.cr", "Lookup").should_not contain("Gemma")
        Dir.mkdir_p("config/initializers")
        File.write("config/initializers/gemma.cr", "")
        AmberCLI::Agent::AgentSetupGuidance.instructions("main.cr", "Lookup").should contain("Use Gemma for file fields, keep uploads/ private")
      end
    end

    context "at the boundary with a target outside src/" do
      it "uses the root target verbatim" do
        AmberCLI::Agent::AgentSetupGuidance.instructions("main.cr", "Lookup").should contain("`crystal-alpha watch main.cr`")
      end
    end

    context "just past the boundary" do
      it "excludes unsupported spec options" do
        AmberCLI::Agent::AgentSetupGuidance.instructions("main.cr", "Lookup").should_not contain("--affected")
      end
    end
  end
end

describe AmberCLI::Commands::SetupAgentCommand do
  describe "#execute" do
    it "installs a setup with an explicit target" do
      SpecHelper.within_temp_directory do
        File.write("shard.yml", "name: lib_app\ntargets:\n  app:\n    main: main.cr\n")
        File.write("main.cr", "")
        AmberCLI::Commands::SetupAgentCommand.new("setup:agent").execute
        File.read("AGENTS.md").should contain("crystal-alpha watch main.cr")
      end
    end

    context "at the boundary with only a shard name" do
      it "uses the matching source file" do
        SpecHelper.within_temp_directory do
          Dir.mkdir_p("src")
          File.write("shard.yml", "name: lib_app\n")
          File.write("src/lib_app.cr", "")
          AmberCLI::Commands::SetupAgentCommand.new("setup:agent").execute
          File.read("AGENTS.md").should contain("crystal-alpha watch src/lib_app.cr")
        end
      end
    end

    context "just past the boundary without a manifest or entry file" do
      it "names each missing input before writing settings" do
        SpecHelper.within_temp_directory do
          command = AmberCLI::Commands::SetupAgentCommand.new("setup:agent")
          expect_raises(ArgumentError, "Run amber setup:agent from a Crystal project with shard.yml") { command.execute }
          File.write("shard.yml", "name: lib_app\n")
          expect_raises(ArgumentError, "shard.yml must declare an existing targets.<name>.main or src/<name>.cr Crystal file") { command.execute }
          File.exists?(".claude/settings.json").should be_false
        end
      end
    end
  end
end

describe AmberCLI::Commands::SetupAgentCommand do
  describe "#write_agent_files" do
    it "writes the settings, the hook and the instructions of both agents" do
      SpecHelper.within_temp_directory do
        Dir.mkdir("src")
        File.write("shard.yml", "name: my_app\n")
        File.write("src/my_app.cr", "")

        AmberCLI::Commands::SetupAgentCommand.new("setup:agent").write_agent_files

        [".claude/settings.json", ".codex/hooks.json", ".amber/amber-agent-hook", ".amber/agent_setup.json", "CLAUDE.md", "AGENTS.md"].each do |path|
          File.file?(path).should be_true, path
        end
      end
    end

    context "at the boundary: Git would ignore what it writes" do
      it "leaves that to the warnings, which name each settings file" do
        SpecHelper.within_temp_directory do |temp_dir|
          Dir.mkdir("src")
          File.write("shard.yml", "name: my_app\n")
          File.write("src/my_app.cr", "")
          SpecHelper.git(temp_dir, "init", "--quiet")
          File.write(".gitignore", ".codex/\n")
          command = AmberCLI::Commands::SetupAgentCommand.new("setup:agent")

          command.write_agent_files

          command.list_of_ignore_rule_warnings.should eq(["Git ignore rule .gitignore:1:.codex/ matches .codex/hooks.json; agent worktrees will run without those hooks."])
        end
      end
    end

    context "just past the boundary: no project in the folder" do
      it "refuses, and writes nothing" do
        SpecHelper.within_temp_directory do |temp_dir|
          expect_raises(ArgumentError, "Run amber setup:agent from a Crystal project with shard.yml") do
            AmberCLI::Commands::SetupAgentCommand.new("setup:agent").write_agent_files
          end

          Dir.children(temp_dir).should be_empty
        end
      end
    end
  end
end
