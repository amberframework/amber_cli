require "../git/run_git"

module AmberCLI::Agent
  record IgnoredAgentHookSetting, path : String, matching_line : String

  # Finds ignore rules that keep an agent hook settings file out of Git worktrees. A
  # file that Git tracks already, or that a rule with `!` keeps, is in them.
  class FindAgentHookIgnoreRules
    LIST_OF_SETTINGS_PATHS = [".claude/settings.json", ".codex/hooks.json"]

    # *git_command* and *time_limit* are those of `AmberCLI::Git::RunGit`. When Git gives
    # no answer, the project's own ignore files are read instead.
    def initialize(@project_root : String, @git_command : String = "git", @time_limit : Time::Span = AmberCLI::Git::RunGit::TIME_LIMIT)
    end

    # Returns each excluded settings path with its source, line number and pattern.
    def perform : Array(IgnoredAgentHookSetting)
      perform { }
    end

    # Reports interrupted checks before falling back to local rules.
    def perform(& : String ->) : Array(IgnoredAgentHookSetting)
      answer = AmberCLI::Git::RunGit.new(
        @project_root,
        ["check-ignore", "-v", "-z", "--stdin"],
        @git_command,
        @time_limit,
        input: "#{LIST_OF_SETTINGS_PATHS.join('\0')}\0",
      ).perform
      return [] of IgnoredAgentHookSetting if answer.exit_code == 1 && answer.output.empty?
      unless answer.ending.worked?
        if answer.ending.failed? && !answer.exit_code && !answer.words.empty?
          yield "Git could not check ignore rules: #{answer.words}. Checked only the project's ignore files."
        end
        return read_ignore_files
      end

      # Only NUL separates fields reliably. A source path can contain a line feed or :1:!.
      list_of_matches = [] of IgnoredAgentHookSetting
      answer.output.split('\0').each_slice(4) do |fields|
        next unless fields.size == 4
        source, line_number, pattern, matching_path = fields
        next if pattern.starts_with?('!')

        list_of_matches << IgnoredAgentHookSetting.new(matching_path, "#{source}:#{line_number}:#{pattern}")
      end
      list_of_matches
    end

    private def read_ignore_files : Array(IgnoredAgentHookSetting)
      list_of_rules = {} of String => String?
      [
        {File.join(@project_root, ".git/info/exclude"), ".git/info/exclude"},
        {File.join(@project_root, ".gitignore"), ".gitignore"},
      ].each do |file_path, display_path|
        next unless File.file?(file_path)

        line_number = 0
        File.each_line(file_path) do |raw_line|
          line_number += 1
          rule = raw_line.rstrip
          next if rule.empty? || rule.starts_with?('#')

          is_negation = rule.starts_with?('!')
          pattern = is_negation ? rule.lchop('!') : rule
          LIST_OF_SETTINGS_PATHS.each do |settings_path|
            directory = File.dirname(settings_path)
            next unless pattern.includes?(directory)
            next unless may_match_agent_settings?(pattern, settings_path, directory)

            if is_negation
              list_of_rules[directory] = nil
            else
              list_of_rules[directory] = "#{display_path}:#{line_number}:#{rule}"
            end
          end
        end
      end

      LIST_OF_SETTINGS_PATHS.compact_map do |settings_path|
        directory = File.dirname(settings_path)
        if matching_line = list_of_rules[directory]?
          IgnoredAgentHookSetting.new(settings_path, matching_line)
        end
      end
    end

    private def may_match_agent_settings?(pattern : String, settings_path : String, directory : String) : Bool
      normalized_pattern = pattern.lchop('/')
      normalized_pattern = normalized_pattern[3..] if normalized_pattern.starts_with?("**/")
      if normalized_pattern.ends_with?('/')
        normalized_pattern = normalized_pattern[0...normalized_pattern.size - 1]
      end
      return true if normalized_pattern == directory || normalized_pattern == settings_path
      return true if normalized_pattern == "#{directory}/**"
      return false if normalized_pattern.includes?('/')

      normalized_pattern == directory || normalized_pattern == "#{directory}*"
    end
  end
end
