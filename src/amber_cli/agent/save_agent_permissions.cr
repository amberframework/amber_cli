require "file_utils"
require "./apply_agent_permissions"
require "./find_project_main_file"

module AmberCLI::Agent
  # When a developer saves the choices, replace the project's file and Claude
  # Code's settings, or leave both as they were.
  class SaveAgentPermissions
    SETTINGS_PATH = ".claude/settings.json"

    # Takes the folder of the project and the choices to save.
    def initialize(@project_root : String, @choices : AgentPermissionChoices)
    end

    # Writes both new files beside the old ones first, then puts them in place.
    # Raises `AgentPermissionsError` when one of the present files cannot be
    # read or a new one cannot be written.
    def perform : Nil
      AgentPermissionChoices.load(@project_root)
      settings_json = merge_settings
      choices_file = destination(AgentPermissionChoices::FILE_PATH)
      settings_file = destination(SETTINGS_PATH)
      new_choices = "#{choices_file}.#{Process.pid}.new"
      new_settings = "#{settings_file}.#{Process.pid}.new"
      earlier_choices = "#{choices_file}.#{Process.pid}.previous"
      list_of_leftovers = [new_choices, new_settings, earlier_choices]

      naming(AgentPermissionChoices::FILE_PATH) do
        write_beside(choices_file, new_choices, @choices.to_pretty_json + "\n")
        write_beside(choices_file, earlier_choices, File.read(choices_file)) if File.exists?(choices_file)
      end
      naming(SETTINGS_PATH) { write_beside(settings_file, new_settings, settings_json) }
      naming(AgentPermissionChoices::FILE_PATH) { rename_file(new_choices, choices_file) }
      begin
        rename_file(new_settings, settings_file)
      rescue ex : IO::Error
        problem = "#{SETTINGS_PATH} cannot be written: #{reason(ex)}."
        if second_problem = put_back(earlier_choices, choices_file)
          list_of_leftovers.delete(earlier_choices)
          raise AgentPermissionsError.new("#{problem} #{second_problem}")
        end
        raise AgentPermissionsError.new("#{problem} Nothing was saved.")
      end
    ensure
      list_of_leftovers.try &.each { |path| remove_leftover(path) }
    end

    # Writes a new file. With `#rename_file` and `#delete_file` it is all that touches the disk.
    protected def write_file(path : String, content : String) : Nil
      File.write(path, content)
    end

    # Puts a finished file in the place of another.
    protected def rename_file(from : String, to : String) : Nil
      File.rename(from, to)
    end

    # Removes a file when it is there.
    protected def delete_file(path : String) : Nil
      File.delete?(path)
    end

    private def merge_settings : String
      settings_file = File.join(@project_root, SETTINGS_PATH)
      settings_json = naming(SETTINGS_PATH, "read") { File.exists?(settings_file) ? File.read(settings_file) : "" }
      main_file = naming("shard.yml", "read") { FindProjectMainFile.new(@project_root).perform }
      ApplyAgentPermissions.new(settings_json, @choices, main_file).perform
    rescue ex : JSON::ParseException
      raise AgentPermissionsError.new("#{SETTINGS_PATH} cannot be read: #{ex.message.to_s.lines.first?}. Repair it and save again. Nothing was saved.")
    rescue ex : YAML::ParseException
      raise AgentPermissionsError.new("shard.yml cannot be read: #{ex.message}. Nothing was saved.")
    end

    # A linked file stays a link: the file it points to is replaced.
    private def destination(path : String) : String
      full_path = File.join(@project_root, path)
      File.exists?(full_path) ? File.realpath(full_path) : full_path
    end

    private def naming(path : String, action : String = "written", &)
      yield
    rescue ex : IO::Error
      raise AgentPermissionsError.new("#{path} cannot be #{action}: #{reason(ex)}. Nothing was saved.")
    end

    private def reason(ex : IO::Error) : String
      ex.os_error.try(&.message) || ex.message.to_s
    end

    # Renaming would replace even a read-only file, so that is refused here.
    private def write_beside(original : String, path : String, content : String) : Nil
      Dir.mkdir_p(File.dirname(path))
      return write_file(path, content) unless File.exists?(original)

      raise IO::Error.new("it is read-only") unless File::Info.writable?(original)
      write_file(path, content)
      File.chmod(path, File.info(original).permissions)
    end

    # Returns nil when the earlier choices are back, or what the person has to know.
    private def put_back(earlier_choices : String, choices_file : String) : String?
      had_choices = File.exists?(earlier_choices)
      had_choices ? rename_file(earlier_choices, choices_file) : delete_file(choices_file)
      nil
    rescue ex : IO::Error
      place = had_choices ? " Your earlier choices are in #{File.basename(earlier_choices)} beside it." : ""
      "#{AgentPermissionChoices::FILE_PATH} holds the new choices and could not be put back: #{reason(ex)}.#{place} Repair the problem and save again."
    end

    # A file that stays behind never turns a good save into a failed one.
    private def remove_leftover(path : String) : Nil
      delete_file(path)
    rescue IO::Error
    end
  end
end
