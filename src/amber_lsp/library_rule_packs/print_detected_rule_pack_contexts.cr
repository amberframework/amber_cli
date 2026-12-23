require "yaml"

module AmberLSP::LibraryRulePacks
  class PrintDetectedRulePackContexts
    USAGE = "Usage: amber-lsp context [--root DIR]\nPrints the library rule packs that apply to this project and the mode each one detected."

    def initialize(@list_of_arguments : Array(String), @output : IO = STDOUT, @error_output : IO = STDERR)
    end

    # Prints the detected contexts. A failure goes to stderr with exit status 1.
    def perform : Int32
      if @list_of_arguments.includes?("--help") || @list_of_arguments.includes?("-h")
        @output.puts(USAGE)
        return 0
      end

      project_context = AmberLSP::ProjectContext.detect(project_root_from_arguments)
      list_of_rule_packs = LoadRulePacksForProject.new(project_context).load_rule_packs
      list_of_output_lines = [] of String

      list_of_rule_packs.each do |rule_pack|
        project_state = DetermineProjectRulePackState.new(project_context, rule_pack, "", "")
        next unless project_state.has_any_applicable_mode?

        append_detected_mode_contexts(list_of_output_lines, rule_pack, project_state)
      end

      if list_of_output_lines.empty?
        @output.puts("No library rule packs apply to this project.")
      else
        @output.puts(list_of_output_lines.join('\n'))
      end
      0
    rescue ex : ArgumentError | YAML::ParseException | IO::Error
      @error_output.puts("amber-lsp context failed: #{ex.class}: #{ex.message}")
      1
    end

    private def project_root_from_arguments : String
      project_root = Dir.current
      arguments = @list_of_arguments.dup

      until arguments.empty?
        argument = arguments.shift
        case argument
        when "--root"
          root_argument = arguments.shift?
          raise ArgumentError.new("--root requires a directory") unless root_argument
          project_root = File.expand_path(root_argument)
        else
          raise ArgumentError.new("unexpected argument #{argument.inspect}")
        end
      end

      find_project_root(project_root)
    end

    private def find_project_root(start_path : String) : String
      current_path = File.expand_path(start_path)
      current_path = File.dirname(current_path) unless File.directory?(current_path)

      loop do
        return current_path if File.file?(File.join(current_path, "shard.yml"))

        parent_path = File.dirname(current_path)
        return current_path if parent_path == current_path
        current_path = parent_path
      end
    end

    private def append_detected_mode_contexts(
      list_of_output_lines : Array(String),
      rule_pack : DescribeLibraryRulePack,
      project_state : DetermineProjectRulePackState,
    ) : Nil
      rule_pack.modes_by_name.each do |mode_name, mode|
        next unless project_state.mode_detected?(mode_name)
        next if mode.guidance_text.strip.empty?

        list_of_output_lines << "#{rule_pack.pack_id} (#{mode_name})"
        list_of_output_lines.concat(mode.guidance_text.lines.map(&.rstrip))
      end
    end
  end
end
