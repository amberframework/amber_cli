require "./run_git"

module AmberCLI::Git
  # Starts a Git repository in a new application's folder, unless a repository
  # around it already takes the application's files.
  #
  # A repository around the folder counts when it tracks, or would let you add, at
  # least one file that the application has now, so the application's files are all
  # written first. Nothing is committed. When Git is missing,
  # fails or does not finish, the application stays as it is, and the report says
  # what to do.
  #
  # ```
  # AmberCLI::Git::StartGitRepository.new("/work/my_app").perform.message
  # # => "Started a Git repository. Nothing is committed yet."
  # ```
  class StartGitRepository
    # Where the nearest `.git` is, seen from the application's folder.
    enum Place
      Nowhere
      OwnFolder
      Above
    end

    # What Git says about the repository and the application's files. The application's
    # own repository takes them when Git can read it.
    enum Inclusion
      Taken
      NotTaken
      GitMissing
      Unreadable
    end

    # What came of it. After `AlreadyInARepository` a repository that was there
    # before holds the application or takes at least one of its files; after
    # `Started` the application has a new, empty one of its own.
    enum Outcome
      Started
      AlreadyInARepository
      Skipped
      RepositoryUnreadable
      GitMissing
      GitFailed

      # Whether this is nothing to act on: the wish was carried out.
      def as_wished? : Bool
        started? || already_in_a_repository? || skipped?
      end
    end

    record Report, outcome : Outcome, message : String, has_a_git_folder : Bool do
      # Whether `.git` stands in the application's folder or above it now. Codex
      # looks for that name, and asks neither Git nor its ignore rules.
      def has_a_git_folder? : Bool
        has_a_git_folder
      end
    end

    @project_path : String

    # With *is_wanted* false (`amber new --skip-git`) no repository is started.
    # *git_command* is the Git program, looked up on `PATH` when it is a bare name.
    def initialize(project_path : String, @is_wanted : Bool = true, @git_command : String = "git", @time_limit : Time::Span = RunGit::TIME_LIMIT)
      @project_path = File.realpath(project_path)
    end

    # The whole decision, from values to a value. Without the *ending* of
    # `git init` it answers `nil` when that command is what comes next.
    #
    # 1. The application's own repository stays as it is when Git can read it.
    # 2. A repository above that takes the application's files is kept.
    # 3. Otherwise an unwanted repository is not started.
    # 4. Nothing is started in or below a repository that Git could not ask or read.
    # 5. In every other case the end of `git init` decides.
    def self.outcome_for(place : Place, inclusion : Inclusion, is_wanted : Bool, ending : RunGit::Ending?) : Outcome?
      return Outcome::AlreadyInARepository if !place.nowhere? && inclusion.taken?
      return Outcome::Skipped unless is_wanted

      unless place.nowhere?
        return Outcome::GitMissing if inclusion.git_missing?
        return Outcome::RepositoryUnreadable if inclusion.unreadable? || place.own_folder?
      end
      return if ending.nil?
      return Outcome::Started if ending.worked?

      ending.missing? ? Outcome::GitMissing : Outcome::GitFailed
    end

    # Starts the repository when one is needed and reports what happened.
    def perform : Report
      repository_path = find_repository_path
      place = place_of(repository_path)
      inclusion, words = ask_about(place)

      outcome = self.class.outcome_for(place, inclusion, @is_wanted, nil)
      unless outcome
        answer = run_git(["init", "--quiet"])
        words = answer.words
        outcome = self.class.outcome_for(place, inclusion, @is_wanted, answer.ending) || Outcome::GitFailed
      end
      Report.new(outcome, message_for(outcome, repository_path, words), outcome.started? || !place.nowhere?)
    end

    # The nearest folder, from the application's own upward, that holds `.git`:
    # a folder, or the file that a worktree or a submodule has in its place.
    private def find_repository_path : String?
      list_of_folder_paths = [@project_path] + Path[@project_path].parents.reverse.map(&.to_s)
      list_of_folder_paths.find do |folder_path|
        File.exists?(File.join(folder_path, ".git"))
      end
    end

    private def place_of(repository_path : String?) : Place
      return Place::Nowhere unless repository_path

      repository_path == @project_path ? Place::OwnFolder : Place::Above
    end

    private def ask_about(place : Place) : Tuple(Inclusion, String)
      case place
      in .nowhere?    then {Inclusion::NotTaken, ""}
      in .own_folder? then ask_whether_own_repository_is_read
      in .above?      then ask_whether_files_are_taken
      end
    end

    # In the top folder of a repository Git prints an empty prefix. It passes over a
    # `.git` folder that lost its content and may then read a repository above.
    private def ask_whether_own_repository_is_read : Tuple(Inclusion, String)
      inclusion, words = ask_git(["rev-parse", "--show-prefix"], &.strip.empty?)
      {inclusion, inclusion.not_taken? ? "it reads a repository above instead" : words}
    end

    # Git lists the application's files that it tracks or would let you add. A tracked
    # file stays on that list after it is deleted, so only files that are there count.
    private def ask_whether_files_are_taken : Tuple(Inclusion, String)
      ask_git(["ls-files", "-z", "--cached", "--others", "--exclude-standard"]) do |output|
        output.split('\0').any? { |file_path| has_the_file?(file_path) }
      end
    end

    # Whether the application has this file or link, also a link to nowhere.
    private def has_the_file?(file_path : String) : Bool
      return false if file_path.empty?

      file_details = File.info?(File.join(@project_path, file_path), follow_symlinks: false)
      !file_details.nil? && !file_details.directory?
    end

    # Asks Git one question. The block reads the answer of a Git that worked.
    private def ask_git(list_of_arguments : Array(String), & : String -> Bool) : Tuple(Inclusion, String)
      answer = run_git(list_of_arguments)
      inclusion = case answer.ending
                  in .worked?  then yield(answer.output) ? Inclusion::Taken : Inclusion::NotTaken
                  in .missing? then Inclusion::GitMissing
                  in .failed?  then Inclusion::Unreadable
                  end
      {inclusion, answer.words}
    end

    private def run_git(list_of_arguments : Array(String)) : RunGit::Answer
      RunGit.new(@project_path, list_of_arguments, @git_command, @time_limit).perform
    end

    private def message_for(outcome : Outcome, repository_path : String?, words : String) : String
      case outcome
      in .started?
        "Started a Git repository. Nothing is committed yet."
      in .already_in_a_repository?
        "The app is in the Git repository at #{repository_path}, so no new one was started."
      in .skipped?
        "Skipped the Git repository (--skip-git)."
      in .repository_unreadable?
        if repository_path == @project_path
          return "Git could not read the app's own repository in #{@project_path}: #{words}. " \
                 "Repair its `.git`, or move `.git` away and run `git init` there."
        end

        "Git could not tell whether the repository at #{repository_path} takes the app's files: #{words}. " \
        "Repair that repository, or run `git init` in #{@project_path} for one of its own."
      in .git_missing?
        if repository_path
          "Git was not found, so nothing could tell whether the repository at #{repository_path} takes the app's files. " \
          "Install Git, then run `git status` in #{@project_path}."
        else
          "Git was not found, so the app has no repository. Install Git, then run `git init` in #{@project_path}."
        end
      in .git_failed?
        "Git could not start a repository: #{words}. Run `git init` in #{@project_path}."
      end
    end
  end
end
