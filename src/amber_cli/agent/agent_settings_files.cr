require "file_utils"
require "./agent_permission_choices"

module AmberCLI::Agent
  # One of the files could not be read, locked or written.
  class AgentSettingsFileError < AgentPermissionsError
  end

  # The project's files that say what an agent may do. Every command that changes
  # them holds the same lock, and a changed file appears in one step.
  class AgentSettingsFiles
    CHOICES_PATH      = AgentPermissionChoices::FILE_PATH
    SETTINGS_PATH     = ".claude/settings.json"
    CODEX_HOOKS_PATH  = ".codex/hooks.json"
    LOCK_PATH         = ".amber/agent_settings.lock"
    MOST_LINKS_IN_ROW = 40_u8

    # The files that `#prepare` started and `#replace` has not finished: path => place on the disk.
    @map_of_places_by_path : Hash(String, String) = {} of String => String

    # Takes the folder of the project.
    def initialize(@project_root : String)
    end

    # Waits for any other command that changes these files, then yields and
    # returns what the block returns. Unfinished new files are removed at the end.
    def lock(&)
      lock_file = naming(LOCK_PATH, "written") do
        Dir.mkdir_p(File.dirname(full_path(LOCK_PATH)))
        File.open(full_path(LOCK_PATH), "a")
      end
      begin
        naming(LOCK_PATH, "locked") { take_lock(lock_file) }
        begin
          yield
        ensure
          @map_of_places_by_path.each_value { |place| remove_leftover(new_file_beside(place)) }
          @map_of_places_by_path.clear
        end
      ensure
        # Closing the file frees the lock.
        lock_file.close
      end
    end

    # Returns the text of the file at *path*, empty when there is none.
    def read(path : String) : String
      naming(path, "read") { File.exists?(full_path(path)) ? File.read(full_path(path)) : "" }
    end

    # Starts an empty new file beside each of *list_of_paths*, so that a place
    # that cannot be written is found while every file is still as it was.
    def prepare(list_of_paths : Array(String)) : Nil
      list_of_paths.each do |path|
        naming(path, "written") do
          Dir.mkdir_p(File.dirname(full_path(path)))
          place = place_of(path)
          is_replacing = File.exists?(place)
          # Renaming would replace even a read-only file, so that is refused here.
          raise IO::Error.new("it is read-only") if is_replacing && !File::Info.writable?(place)

          @map_of_places_by_path[path] = place
          write_file(new_file_beside(place), "")
          File.chmod(new_file_beside(place), File.info(place).permissions) if is_replacing
        end
      end
    end

    # Puts *content* in the place of a file that `#prepare` was called for.
    def replace(path : String, content : String) : Nil
      place = @map_of_places_by_path[path]
      naming(path, "written") do
        write_file(new_file_beside(place), content)
        rename_file(new_file_beside(place), place)
      end
      @map_of_places_by_path.delete(path)
    end

    # Waits until no other command holds the lock.
    protected def take_lock(lock_file : File) : Nil
      lock_file.flock_exclusive
    end

    # Writes a new file. With `#rename_file` and `#delete_file` it is all that changes a file.
    protected def write_file(place : String, content : String) : Nil
      File.write(place, content)
    end

    # Puts a finished file in the place of another.
    protected def rename_file(from : String, to : String) : Nil
      File.rename(from, to)
    end

    # Removes a file when it is there.
    protected def delete_file(place : String) : Nil
      File.delete?(place)
    end

    private def full_path(path : String) : String
      File.join(@project_root, path)
    end

    private def new_file_beside(place : String) : String
      "#{place}.#{Process.pid}.new"
    end

    # A link stays a link: its file is replaced, or made when it is absent.
    private def place_of(path : String) : String
      place = full_path(path)
      MOST_LINKS_IN_ROW.times do
        return place unless File.symlink?(place)
        target = File.readlink(place)
        place = Path[target].absolute? ? target : File.join(File.dirname(place), target)
      end
      raise IO::Error.new("its links lead back to themselves")
    end

    # A file that stays behind never turns a good save into a failed one.
    private def remove_leftover(place : String) : Nil
      delete_file(place)
    rescue IO::Error
    end

    private def naming(path : String, action : String, &)
      yield
    rescue ex : IO::Error
      raise AgentSettingsFileError.new("#{path} cannot be #{action}: #{ex.os_error.try(&.message) || ex.message}.")
    end
  end
end
