require "../../amber_lsp/project_context"

module AmberCLI::Agent::AgentSetupGuidance
  GENERATED_HOOK_VERSION       = "8"
  DOCUMENT_START               = "<!-- amber-agent-loop:start -->"
  DOCUMENT_END                 = "<!-- amber-agent-loop:end -->"
  PLAIN_CRYSTAL_READINESS_ITEM = "plain Crystal project: Amber rules do not apply; lookup and Crystal hints are active"

  # Decides what the agent may do, so it stays out of `LIST_OF_COMMANDS`: Claude Code
  # asks the developer before the agent runs it.
  CHOOSE_PERMISSIONS = "amber setup:permissions"

  # Only queries and format paths vary. Watch is bound to the validated target.
  LIST_OF_COMMANDS = {
    :lookup => "amber-lsp lookup *",
    :format => "crystal-alpha tool format *",
    :watch  => "crystal-alpha watch __AMBER_MAIN__",
    :spec   => "crystal-alpha spec",
    :setup  => "amber setup:agent",
  }
  VERIFY_OPTION                             = "--verify"
  LOOKUP                                    = LIST_OF_COMMANDS[:lookup].rchop(" *")
  LOOKUP_STEPS                              = "list each method you will call and run `#{LOOKUP} 'Type.method'` (class method) or `#{LOOKUP} 'Type#method'` (instance method) for each one, adding `#{VERIFY_OPTION}` when the answer is unknown. Use exactly the signatures and return types it reports, and follow any card note it prints."
  REQUIRED_LOOKUP_INSTRUCTION               = "Before writing code that calls Grant, Amber, asset_pipeline, or Crystal standard library methods, #{LOOKUP_STEPS}"
  PLAIN_CRYSTAL_REQUIRED_LOOKUP_INSTRUCTION = "Before writing code that calls Crystal standard library methods or methods from this project's own shards, #{LOOKUP_STEPS}"

  # Returns the `permissions.allow` entries for these commands. Without a main
  # file there is no entry for watch.
  def self.list_of_rules(main_file : String?) : Array(String)
    LIST_OF_COMMANDS.compact_map do |purpose, command|
      next "Bash(#{command})" unless purpose == :watch
      watch_rule(main_file) if main_file
    end
  end

  # Returns the entry that lets Claude Code build and run *main_file* on every change.
  def self.watch_rule(main_file : String) : String
    "Bash(#{LIST_OF_COMMANDS[:watch].sub("__AMBER_MAIN__", main_file)})"
  end

  # Returns whether *rule* is a watch entry as `.watch_rule` writes it.
  def self.watch_rule?(rule : String) : Bool
    rule.starts_with?(watch_rule("").rchop) && rule.ends_with?(".cr)")
  end

  # Renders the managed block for both agent instruction files.
  def self.instructions(main_file : String, lookup_instruction : String) : String
    <<-MARKDOWN
      #{DOCUMENT_START}
      ## Agent loop

      Use `#{LIST_OF_COMMANDS[:spec]}` to run the tests. Format changed files with
      `#{LIST_OF_COMMANDS[:format].rchop(" *")} FILE.cr`. For continuous builds, start
      `#{LIST_OF_COMMANDS[:watch].sub("__AMBER_MAIN__", main_file)}` once if needed.
      The hooks format and check edits, then type-check the app at Stop. In a web app that covers every Crystal file under src/.
      #{lookup_instruction}
      Each dependency's guides are in `.claude/skills/<shard>--*`. Read them before using that library.
      The SessionStart hook reports readiness. When setup is missing, stop and tell the user to run `#{LIST_OF_COMMANDS[:setup]}` before editing Crystal files.
      When the user wants to change what Claude Code may run without asking, agree on the choices in the chat, then run `#{CHOOSE_PERMISSIONS} --allow NAMES`. `#{CHOOSE_PERMISSIONS} --list` shows the names.
      #{DOCUMENT_END}
      MARKDOWN
  end

  def self.uses_amber_v2_stack?(project_root : String) : Bool
    AmberLSP::ProjectContext.detect(project_root).stack_project?
  end

  def self.required_lookup_instruction_for(project_root : String) : String
    if uses_amber_v2_stack?(project_root)
      REQUIRED_LOOKUP_INSTRUCTION
    else
      PLAIN_CRYSTAL_REQUIRED_LOOKUP_INSTRUCTION
    end
  end
end
