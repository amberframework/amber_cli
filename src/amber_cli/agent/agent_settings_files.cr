require "json"
require "./agent_permission_choices"

module AmberCLI::Agent
  # One of the files could not be read, locked or written.
  class AgentSettingsFileError < AgentPermissionsError
  end

  # The project's files that say what an agent may do. A command that changes
  # them holds the lock meanwhile, and a changed file appears in one step.
  class AgentSettingsFiles
    CHOICES_PATH = AgentPermissionChoices::FILE_PATH
    # Claude Code reads the entries from here.
    SETTINGS_PATH = ".claude/settings.json"
    LOCK_PATH     = ".amber/agent_settings.lock"
    private MANAGED_PATHS = [CHOICES_PATH, SETTINGS_PATH, LOCK_PATH]

    # Readable for everyone and writable for its owner, as Git stores a file.
    MODE_OF_A_NEW_FILE = 0o644_u16

    # The files that `#stage` wrote and `#put_in_place` has not moved: path => staged file.
    @map_of_staged_files_by_path : Hash(String, String) = {} of String => String

    # Takes the folder of the project.
    def initialize(@project_root : String)
    end

    # Raises `AgentSettingsFileError` unless both folders and the three files are
    # absent or ordinary ones of this project. A link or a second hard link would
    # let one of them stand for another file. The project folder may be a link.
    def check_places : Nil
      MANAGED_PATHS.each do |path|
        folder = File.dirname(path)
        folder_info = info_of(folder)
        next unless folder_info
        unless folder_info.directory?
          raise AgentSettingsFileError.new("#{folder} must be an ordinary folder, not a link: put one there and try again.")
        end

        file_info = info_of(path)
        next if file_info.nil? || (file_info.file? && has_no_second_hard_link?(path))
        raise AgentSettingsFileError.new("#{path} must be an ordinary file, not a link and without a second hard link: put one there and try again.")
      end
    end

    # Checks all destinations before any merge. A later write through a link
    # could otherwise undo a settings rename. The two guides may share a file.
    # Compares where the paths lead, which stays the same when another command
    # puts a new file in the place of an old one meanwhile.
    def check_output_paths(list_of_paths : Array(String)) : Nil
      check_places
      list_of_paths.each do |path|
        place = full_path(path)
        unless File.exists?(place)
          # A dangling link could become live when setup creates the settings.
          if File.symlink?(place)
            raise AgentSettingsFileError.new("#{path} cannot be written: it is not a file that you may change.")
          end
          next
        end
        real_path = real_path_of(path)
        MANAGED_PATHS.each do |managed_path|
          if is_there?(full_path(managed_path)) && real_path == real_path_of(managed_path)
            raise AgentSettingsFileError.new("#{path} resolves to #{managed_path}. Give each file its own path and try again.")
          end
        end
      end
    end

    # Raises `AgentSettingsFileError` unless each of *list_of_paths* is a file that
    # this person may change, or is absent, in a folder that takes new files.
    def check_writable(list_of_paths : Array(String)) : Nil
      list_of_paths.each do |path|
        place = full_path(path)
        if is_there?(place) && !(File.file?(place) && File::Info.writable?(place))
          raise AgentSettingsFileError.new("#{path} cannot be written: it is not a file that you may change.")
        end
        folder = File.dirname(place)
        until is_there?(folder)
          folder = File.dirname(folder)
        end
        unless File.directory?(folder) && File::Info.writable?(folder)
          raise AgentSettingsFileError.new("#{path} cannot be written: #{folder} is not a folder that you may change.")
        end
      end
    end

    # Returns the paths of *map_of_texts_by_path* whose file is absent or differs.
    def list_of_changed_paths(map_of_texts_by_path : Hash(String, String)) : Array(String)
      list_of_changes = map_of_texts_by_path.reject do |path, text|
        naming(path, "read") { File.file?(full_path(path)) && File.read(full_path(path)) == text }
      end
      list_of_changes.keys
    end

    # Writes those of *map_of_texts_by_path* that change, one after the other and
    # without the lock, and returns their paths. The choices and the settings go
    # through `#stage` instead.
    def write_changed_texts(map_of_texts_by_path : Hash(String, String)) : Array(String)
      map_of_texts_by_path.compact_map do |path, text|
        next if list_of_changed_paths({path => text}).empty?
        naming(path, "written") do
          Dir.mkdir_p(File.dirname(full_path(path)))
          File.write(full_path(path), text)
        end
        path
      end
    end

    # Checks the places, waits for any other command that changes these files and
    # checks the places again, then yields and returns what the block returns.
    # Staged files that are left are removed at the end.
    def lock(& : -> T) : T forall T
      check_places
      lock_file = naming(LOCK_PATH, "written") do
        Dir.mkdir_p(File.dirname(full_path(LOCK_PATH)))
        File.open(full_path(LOCK_PATH), "a")
      end
      begin
        naming(LOCK_PATH, "locked") { take_lock(lock_file) }
        check_places
        yield
      ensure
        @map_of_staged_files_by_path.each_value { |staged_file| remove_leftover(staged_file) }
        @map_of_staged_files_by_path.clear
        # Closing the file frees the lock.
        lock_file.close
      end
    end

    # Yields the text of the file at *path*, empty when there is none. Returns
    # that text and the new one from the block. JSON that cannot be read raises
    # `AgentSettingsFileError` with the file, the key and the reason.
    def merge(path : String, & : String -> String) : {String, String}
      naming(path, "read") do
        place = full_path(path)
        existing_text = ""
        if is_there?(place)
          unless File.file?(place)
            raise AgentSettingsFileError.new("#{path} cannot be read: it must resolve to a regular file.")
          end
          existing_text = File.read(place)
        end
        {existing_text, yield existing_text}
      end
    rescue ex : JSON::ParseException
      raise AgentSettingsFileError.new("#{path} cannot be read: #{reason_of(ex)}.")
    end

    # Writes *content* to a new file beside *path*, so that a place that cannot be
    # written is found while the file itself is still as it was.
    def stage(path : String, content : String) : Nil
      naming(path, "written") do
        place = full_path(path)
        check_writable([path])
        Dir.mkdir_p(File.dirname(place))
        mode = File.info?(place).try(&.permissions) || File::Permissions.new(MODE_OF_A_NEW_FILE)
        staged_file = start_file(place)
        @map_of_staged_files_by_path[path] = staged_file
        File.chmod(staged_file, mode)
        write_file(staged_file, content)
      end
    end

    # Puts the staged file in the place of the one at *path*.
    def put_in_place(path : String) : Nil
      staged_file = @map_of_staged_files_by_path[path]
      naming(path, "written") { rename_file(staged_file, full_path(path)) }
      @map_of_staged_files_by_path.delete(path)
    end

    # Waits until no other command holds the lock.
    protected def take_lock(lock_file : File) : Nil
      lock_file.flock_exclusive
    end

    # Makes an empty file under a name that nothing has, and returns its place.
    protected def start_file(place : String) : String
      File.tempfile("#{File.basename(place)}.", ".new", dir: File.dirname(place)) { }.path
    end

    # Fills a file that `#start_file` made.
    protected def write_file(staged_file : String, content : String) : Nil
      File.write(staged_file, content)
    end

    # Puts a finished file in the place of another.
    protected def rename_file(staged_file : String, place : String) : Nil
      File.rename(staged_file, place)
    end

    # Removes a file that `#start_file` made.
    protected def delete_file(staged_file : String) : Nil
      File.delete?(staged_file)
    end

    private def full_path(path : String) : String
      File.join(@project_root, path)
    end

    private def info_of(path : String) : File::Info?
      naming(path, "read") { File.info?(full_path(path), follow_symlinks: false) }
    end

    private def real_path_of(path : String) : String
      naming(path, "read") { File.realpath(full_path(path)) }
    end

    # Crystal does not offer the number of hard links on Windows, so it is not checked there.
    # A file that another command has just replaced has no link left.
    private def has_no_second_hard_link?(path : String) : Bool
      {% if flag?(:windows) %}
        true
      {% else %}
        naming(path, "read") do
          raise IO::Error.from_errno("lstat") unless LibC.lstat(full_path(path), out stat) == 0
          stat.st_nlink < 2
        end
      {% end %}
    end

    # A link that leads nowhere is there too.
    private def is_there?(place : String) : Bool
      File.exists?(place) || File.symlink?(place)
    end

    # A file that stays behind never turns a good save into a failed one.
    private def remove_leftover(staged_file : String) : Nil
      delete_file(staged_file)
    rescue IO::Error
    end

    # The keys that lead to the problem, such as `permissions.allow`, then the reason.
    private def reason_of(problem : JSON::ParseException) : String
      list_of_keys = [] of String
      while problem.is_a?(JSON::SerializableError)
        attribute = problem.attribute
        list_of_keys << attribute if attribute
        cause = problem.cause
        break unless cause.is_a?(JSON::ParseException)
        problem = cause
      end
      reason = problem.message.to_s.lines.first? || ""
      list_of_keys.empty? ? reason : "#{list_of_keys.join('.')}: #{reason}"
    end

    private def naming(path : String, action : String, &)
      yield
    rescue ex : IO::Error
      raise AgentSettingsFileError.new("#{path} cannot be #{action}: #{ex.os_error.try(&.message) || ex.message}.")
    end
  end
end
