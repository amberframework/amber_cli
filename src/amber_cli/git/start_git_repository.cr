module AmberCLI::Git
  # Starts a Git repository in a new application's folder, unless a repository
  # around it already takes the application's files.
  #
  # A repository around the folder counts when a parent folder holds `.git` and
  # its ignore rules let the folder in. Nothing is committed. A missing or
  # failing Git leaves the application as it is, and the report says what to do.
  #
  # ```
  # AmberCLI::Git::StartGitRepository.new("/work/my_app").perform.message
  # # => "Started a Git repository. Nothing is committed yet."
  # ```
  class StartGitRepository
    enum Outcome
      Started
      AlreadyInARepository
      Skipped
      GitMissing
      GitFailed

      # Whether the application's files have a repository now.
      def in_a_repository? : Bool
        started? || already_in_a_repository?
      end
    end

    record Report, outcome : Outcome, message : String

    # Takes away the two settings with which a Git hook would point every Git
    # command at its own repository.
    ENVIRONMENT = {"GIT_DIR" => nil, "GIT_WORK_TREE" => nil}

    @project_path : String

    # With *is_wanted* false (`amber new --skip-git`) no repository is started.
    # *git_command* is the Git program, looked up on `PATH` when it is a bare name.
    def initialize(project_path : String, @is_wanted : Bool = true, @git_command : String = "git")
      @project_path = File.realpath(project_path)
    end

    # Starts the repository when one is needed and reports what happened.
    def perform : Report
      repository_path = find_repository_path
      if repository_path && !ignored_by?(repository_path)
        return Report.new(Outcome::AlreadyInARepository, "The app is in the Git repository at #{repository_path}, so no new one was started.")
      end
      return Report.new(Outcome::Skipped, "Skipped the Git repository (--skip-git).") unless @is_wanted

      errors = IO::Memory.new
      status = Process.run(@git_command, ["init", "--quiet"], env: ENVIRONMENT, chdir: @project_path, output: :close, error: errors)
      return Report.new(Outcome::Started, "Started a Git repository. Nothing is committed yet.") if status.success?

      Report.new(Outcome::GitFailed, "Git could not start a repository: #{errors.to_s.strip}. Run `git init` in #{@project_path}.")
    rescue File::NotFoundError
      Report.new(Outcome::GitMissing, "Git was not found, so the app has no repository. Install Git, then run `git init` in #{@project_path}.")
    rescue error : File::Error
      Report.new(Outcome::GitFailed, "Git could not be run: #{error.message}. Run `git init` in #{@project_path}.")
    end

    # The nearest folder, from the application's own upward, that holds `.git`:
    # a folder, or the file that a worktree or a submodule has in its place.
    private def find_repository_path : String?
      list_of_folder_paths = [@project_path] + Path[@project_path].parents.reverse.map(&.to_s)
      list_of_folder_paths.find do |folder_path|
        File.exists?(File.join(folder_path, ".git"))
      end
    end

    private def ignored_by?(repository_path : String) : Bool
      Process.run(
        @git_command,
        ["check-ignore", "--quiet", "--", @project_path],
        env: ENVIRONMENT,
        chdir: repository_path,
      ).success?
    rescue File::Error
      false
    end
  end
end
