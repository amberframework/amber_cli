module AmberCLI::Git
  # Starts a Git repository in a new application's folder, unless a repository
  # around it already takes the application's files.
  #
  # A repository around the folder counts when it tracks, or would let you add, at
  # least one file of the application. Nothing is committed. When Git is missing,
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

    # What Git says about a repository above and the application's files.
    enum Inclusion
      Taken
      NotTaken
      GitMissing
      Unreadable
    end

    # How one call of Git ended.
    enum Ending
      Worked
      Missing
      Failed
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

    # The end of one call of Git with what it wrote. *words* say what went wrong.
    private record Answer, ending : Ending, output : String = "", words : String = ""

    # Takes away the two settings with which a Git hook would point every Git
    # command at its own repository.
    ENVIRONMENT = {"GIT_DIR" => nil, "GIT_WORK_TREE" => nil}

    # Every call of Git is ended after this time.
    TIME_LIMIT = 30.seconds

    @project_path : String

    # With *is_wanted* false (`amber new --skip-git`) no repository is started.
    # *git_command* is the Git program, looked up on `PATH` when it is a bare name.
    def initialize(project_path : String, @is_wanted : Bool = true, @git_command : String = "git", @time_limit : Time::Span = TIME_LIMIT)
      @project_path = File.realpath(project_path)
    end

    # The whole decision, from values to a value. Without the *ending* of
    # `git init` it answers `nil` when that command is what comes next.
    #
    # 1. The application's own repository stays as it is.
    # 2. A repository above that takes the application's files is kept.
    # 3. Otherwise an unwanted repository is not started.
    # 4. Nothing is started below a repository that Git could not ask or read.
    # 5. In every other case the end of `git init` decides.
    def self.outcome_for(place : Place, inclusion : Inclusion, is_wanted : Bool, ending : Ending?) : Outcome?
      return Outcome::AlreadyInARepository if place.own_folder? || (place.above? && inclusion.taken?)
      return Outcome::Skipped unless is_wanted

      if place.above?
        return Outcome::GitMissing if inclusion.git_missing?
        return Outcome::RepositoryUnreadable if inclusion.unreadable?
      end
      return if ending.nil?
      return Outcome::Started if ending.worked?

      ending.missing? ? Outcome::GitMissing : Outcome::GitFailed
    end

    # Starts the repository when one is needed and reports what happened.
    def perform : Report
      repository_path = find_repository_path
      place = place_of(repository_path)
      inclusion, words = place.above? ? ask_whether_files_are_taken : {Inclusion::NotTaken, ""}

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

    # Git lists the application's files that it tracks or would let you add.
    private def ask_whether_files_are_taken : Tuple(Inclusion, String)
      answer = run_git(["ls-files", "--cached", "--others", "--exclude-standard"])
      inclusion = case answer.ending
                  in .worked?  then answer.output.empty? ? Inclusion::NotTaken : Inclusion::Taken
                  in .missing? then Inclusion::GitMissing
                  in .failed?  then Inclusion::Unreadable
                  end
      {inclusion, answer.words}
    end

    # Runs Git in the application's folder, for no longer than the time limit.
    private def run_git(list_of_arguments : Array(String)) : Answer
      output = IO::Memory.new
      errors = IO::Memory.new
      process = Process.new(@git_command, list_of_arguments, env: ENVIRONMENT, chdir: @project_path, output: output, error: errors)
      finished = Channel(Process::Status).new(1)
      spawn { finished.send(process.wait) }

      select
      when status = finished.receive
        return Answer.new(Ending::Worked, output.to_s) if status.success?

        Answer.new(Ending::Failed, words: errors.to_s.strip)
      when timeout(@time_limit)
        process.terminate(graceful: false)
        Answer.new(Ending::Failed, words: "it did not finish within #{@time_limit.total_seconds.to_u32} s and was ended")
      end
    rescue File::NotFoundError
      Answer.new(Ending::Missing)
    rescue error : File::Error
      Answer.new(Ending::Failed, words: error.message || error.class.name)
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
