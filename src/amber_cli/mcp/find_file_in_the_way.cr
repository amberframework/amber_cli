require "../commands/generate"
require "./generator_guide"

module AmberCLI::MCP
  # Finds the file of an application that stops a generator from finishing.
  #
  # `amber generate` skips a file that is there and writes the others. When the
  # skipped file is the one the others are written for, the result does not
  # compile or does not work: views whose controller has no such action, or a
  # controller that reads a column its model does not have.
  class FindFileInTheWay
    CONTROLLER_FILE = "src/controllers/%s_controller.cr"
    MODEL_FILE      = "src/models/%s.cr"
    JOB_FILE        = "src/jobs/%s.cr"
    SCHEMA_FILE     = "src/schemas/%s_schema.cr"

    # The files each generator has to write itself, with the name in place of `%s`.
    LIST_OF_MAIN_FILES_BY_TYPE = {
      "controller" => [CONTROLLER_FILE],
      "scaffold"   => [CONTROLLER_FILE],
      "api"        => ["src/controllers/api/%s_controller.cr"],
      "mailer"     => ["src/mailers/%s_mailer.cr"],
      "auth"       => [MODEL_FILE, "src/controllers/session_controller.cr", "src/controllers/registration_controller.cr"],
    }

    # The content type each controller asks its schema for. A schema without one
    # takes JSON.
    SCHEMA_CONTENT_TYPES = {"scaffold" => "application/x-www-form-urlencoded", "api" => "application/json"}
    DEFAULT_CONTENT_TYPE = "application/json"

    # Looks in the application at *root* on behalf of the generator *guide*
    # describes, which `problem_with` has found nothing wrong with.
    def initialize(@root : String, @guide : GeneratorGuide, component_name : String, @list_of_fields : Array(String)) : Nil
      @file_name = component_name.underscore
    end

    # Answers what stands in the way and in which file, or nil when nothing does.
    def perform : String?
      problem_with_main_files || problem_with_class_of_another_kind || problem_with_reused_files
    end

    private def problem_with_main_files : String?
      list_of_main_files = LIST_OF_MAIN_FILES_BY_TYPE[@guide.generator_type]? || return
      path = list_of_main_files.map { |pattern| path_of(pattern) }.find { |main_path| exists?(main_path) }
      return unless path

      "#{path} exists. The #{@guide.generator_type} generator would skip it and write the files that belong to it, so nothing was " \
      "written. Choose another name, or change #{path} yourself."
    end

    # A job and a model carry the bare name, so both would define one class.
    private def problem_with_class_of_another_kind : String?
      return unless GeneratorGuide::LIST_OF_TYPES_THAT_NAME_A_CLASS.includes?(@guide.generator_type)

      path = path_of(@guide.generator_type == "job" ? MODEL_FILE : JOB_FILE)
      "#{path} exists and has the class of that name, so nothing was written. Choose another name." if exists?(path)
    end

    # A scaffold and an API go on with a model and a schema that are there, when
    # these have what the controller reads.
    private def problem_with_reused_files : String?
      return unless content_type = SCHEMA_CONTENT_TYPES[@guide.generator_type]?

      problem_with_content_type(path_of(SCHEMA_FILE), content_type) ||
        problem_with_lines(path_of(MODEL_FILE), @guide.list_of_model_lines(@list_of_fields)) ||
        problem_with_lines(path_of(SCHEMA_FILE), @guide.list_of_schema_lines(@list_of_fields))
    end

    private def problem_with_content_type(path : String, content_type : String) : String?
      return unless exists?(path)

      list_of_content_types = lines_of(path).compact_map(&.match(/\Acontent_type "([^"]*)"/).try(&.[1]))
      list_of_content_types << DEFAULT_CONTENT_TYPE if list_of_content_types.empty?
      return if list_of_content_types.includes?(content_type)

      "#{path} exists and takes #{list_of_content_types.join(", ")}, but the #{@guide.generator_type} generator needs a schema that " \
      "takes #{content_type}. Nothing was written. Choose another name."
    end

    private def problem_with_lines(path : String, list_of_needed_lines : Array(String)) : String?
      return unless exists?(path)

      list_of_lines = lines_of(path)
      missing_line = list_of_needed_lines.find do |needed_line|
        list_of_lines.none? { |line| line == needed_line || line.starts_with?("#{needed_line},") || line.starts_with?("#{needed_line} ") }
      end
      return unless missing_line

      "#{path} exists and lacks the line `#{missing_line}`, which the other files of the #{@guide.generator_type} generator need. " \
      "Nothing was written. Add the line, or choose another name."
    end

    private def path_of(pattern : String) : String
      pattern.sub("%s", @file_name)
    end

    private def exists?(path : String) : Bool
      File.exists?(File.join(@root, path))
    end

    private def lines_of(path : String) : Array(String)
      File.read(File.join(@root, path)).lines.map(&.strip)
    end
  end
end
