module AmberCLI::Generators
  # The rule a target folder meets before `amber new` writes anything:
  #
  # 1. A path with nothing at it is free.
  # 2. A folder is free when it is empty or holds only `.git`, as a clone of an
  #    empty repository does. A link to a folder counts as that folder.
  # 3. Everything else is refused, and keeps every byte it has.
  module NewAppFolder
    # What stands at the target path, after following links.
    enum Kind
      Nothing
      Folder
      OtherFile
      BrokenLink
      Unreadable
    end

    # What was found at the target path. Only a `Folder` has entries.
    record Finding, kind : Kind, list_of_entries : Array(String) = [] of String

    # The one entry a new app may join: a repository's folder, or the file that
    # stands for it in a worktree.
    GIT_ENTRY = ".git"

    # Answers why *path*, where *finding* was found, cannot take a new app, or
    # nil when it can. It reads nothing itself.
    #
    # ```
    # empty = NewAppFolder::Finding.new(:folder)
    # NewAppFolder.problem_with("/work/blog", empty) # => nil
    # ```
    def self.problem_with(path : String, finding : Finding) : String?
      reason = case finding.kind
               in .nothing?     then return
               in .other_file?  then "is a file, not a folder"
               in .broken_link? then "is a link to a place that does not exist"
               in .unreadable?  then "cannot be read"
               in .folder?
                 held_entry = finding.list_of_entries.reject(GIT_ENTRY).min?
                 return unless held_entry
                 "already exists and is not empty: it holds #{held_entry.inspect}"
               end

      "#{path} #{reason}. Nothing was changed. Choose another name or an empty folder."
    end

    # Reads what stands at *path* and answers `problem_with` for it.
    def self.problem_at(path : String) : String?
      problem_with(path, look_at(path))
    end

    # Reads what stands at *path*, without changing it.
    def self.look_at(path : String) : Finding
      if info = File.info?(path)
        return Finding.new(:other_file) unless info.directory?
        return Finding.new(:folder, Dir.children(path))
      end

      Finding.new(File.info?(path, follow_symlinks: false) ? Kind::BrokenLink : Kind::Nothing)
    rescue File::Error
      Finding.new(:unreadable)
    end
  end
end
