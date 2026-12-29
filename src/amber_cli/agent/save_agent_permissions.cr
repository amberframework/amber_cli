require "file_utils"
require "./apply_agent_permissions"

module AmberCLI::Agent
  # When a developer saves the choices, write the project's file and Claude
  # Code's settings, or leave both as they were.
  class SaveAgentPermissions
    SETTINGS_PATH = ".claude/settings.json"

    # Takes the folder of the project and the choices to save.
    def initialize(@project_root : String, @choices : AgentPermissionChoices)
    end

    # Raises `AgentPermissionsError` when the settings cannot be read or a file
    # cannot be written.
    def perform : Nil
      settings_json = ApplyAgentPermissions.new(read(SETTINGS_PATH) || "", @choices).perform
      previous_choices_json = read(AgentPermissionChoices::FILE_PATH)
      write(AgentPermissionChoices::FILE_PATH, @choices.to_pretty_json + "\n")
      begin
        write(SETTINGS_PATH, settings_json)
      rescue ex : IO::Error
        put_back(previous_choices_json)
        raise ex
      end
    rescue ex : JSON::ParseException
      raise AgentPermissionsError.new("#{SETTINGS_PATH} cannot be read: #{ex.message.to_s.lines.first?}. Repair it and save again. Nothing was saved.")
    rescue ex : IO::Error
      raise AgentPermissionsError.new("#{ex.message}. Nothing was saved.")
    end

    private def read(path : String) : String?
      full_path = File.join(@project_root, path)
      File.read(full_path) if File.exists?(full_path)
    end

    private def write(path : String, content : String) : Nil
      full_path = File.join(@project_root, path)
      Dir.mkdir_p(File.dirname(full_path))
      File.write(full_path, content)
    end

    private def put_back(previous_choices_json : String?) : Nil
      if previous_choices_json
        write(AgentPermissionChoices::FILE_PATH, previous_choices_json)
      else
        File.delete(File.join(@project_root, AgentPermissionChoices::FILE_PATH))
      end
    end
  end
end
