module AmberCLI::Generators
  # The rule a target folder meets before `amber new` writes anything:
  #
  # 1. A path with nothing at it is free.
  # 2. A folder is free when it is empty or holds only `.git`, as a clone of an
  #    empty repository does. A link to a folder counts as that folder.
  # 3. Everything else is refused, and keeps every byte it has. That includes a
  #    path that runs through a file or through a link to nowhere.
  module NewAppFolder
    # What stands at the target path, after following links.
    enum Kind
      Nothing
      Folder
      OtherFile
      BrokenLink
      Unreadable
      BelowAFile
      BelowABrokenLink
    end

    # What was found at the target path. Only a `Folder` has entries, and only
    # the two `Below...` kinds name what is in the way.
    record Finding, kind : Kind, list_of_entries : Array(String) = [] of String, place_in_the_way : String = ""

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
               in .below_a_file?
                 "is below #{finding.place_in_the_way}, which is a file, not a folder"
               in .below_a_broken_link?
                 "is below #{finding.place_in_the_way}, which is a link to a place that does not exist"
               in .folder?
                 held_entry = finding.list_of_entries.reject(GIT_ENTRY).min?
                 return unless held_entry
                 "already exists and is not empty: it holds #{held_entry.inspect}"
               end

      "#{path} #{reason}. Nothing was changed. Choose another name or an empty folder."
    end

    # Reads what stands at *path* and answers `problem_with` for it. Slashes at
    # the end change nothing: the system finds no `notes.txt/`, even where
    # `notes.txt` is in the way.
    def self.problem_at(path : String) : String?
      target = path.rstrip('/')
      target = "/" if target.empty?
      problem_with(target, look_at(target))
    end

    # Reads what stands at *path*, without changing it. *path* ends in no slash,
    # unless it is `/`.
    def self.look_at(path : String) : Finding
      if info = File.info?(path)
        return Finding.new(:other_file) unless info.directory?
        return Finding.new(:folder, Dir.children(path))
      end

      return Finding.new(:broken_link) if File.info?(path, follow_symlinks: false)

      look_above(path)
    rescue File::Error
      Finding.new(:unreadable)
    end

    # Looks for the nearest thing that stands above the missing *path*. A folder
    # there can hold the new app.
    private def self.look_above(path : String) : Finding
      Path[path].parents.reverse_each do |parent|
        place = parent.to_s
        if info = File.info?(place)
          return Finding.new(:nothing) if info.directory?
          return Finding.new(:below_a_file, place_in_the_way: place)
        end
        return Finding.new(:below_a_broken_link, place_in_the_way: place) if File.info?(place, follow_symlinks: false)
      end

      Finding.new(:nothing)
    end
  end
end
