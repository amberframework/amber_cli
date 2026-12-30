require "./run_git"

module AmberCLI::Git
  # Starts a Git repository in a new application's folder, unless the application
  # is already part of one.
  #
  # An application is part of a repository when Git, asked in the application's
  # folder, lists its `shard.yml` as tracked or addable; an application without that
  # file cannot be built from a clone. Write `shard.yml` before calling this. Nothing
  # is committed. When Git is missing, fails or does not finish, the application stays
  # as it is, and the report says what to do.
  #
  # Git's answer is taken as it is. A repository's history and objects are not checked;
  # `git fsck` does that.
  #
  # ```
  # AmberCLI::Git::StartGitRepository.new("/work/my_app").perform.message
  # # => "Started a Git repository. Nothing is committed yet."
  # ```
  class StartGitRepository
    # Where the nearest name `.git` stands, seen from the application's folder.
    enum Place
      Nowhere
      OwnFolder
      Above
    end

    # What Git says about the repository and the application's `shard.yml`. The
    # application's own repository takes it when Git can read that repository.
    enum Inclusion
      Taken
      NotTaken
      GitMissing
      Unreadable
    end

    # What came of it. After `AlreadyInARepository` the application is part of a
    # repository that was there before; after `Started` it has a new, empty one of its
    # own, which Git can read.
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
    # 2. A repository above that takes the application's `shard.yml` is kept.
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
      marker_path = find_marker_path
      place = place_of(marker_path)
      inclusion, words, root_path = ask_about(place)

      outcome = self.class.outcome_for(place, inclusion, @is_wanted, nil)
      unless outcome
        answer = run_git(["init", "--quiet"])
        words = answer.words
        outcome = self.class.outcome_for(place, inclusion, @is_wanted, answer.ending) || Outcome::GitFailed
        if outcome.started?
          # `git init` also ends well when Git cannot read what it made, so the new
          # repository answers the question that every own repository answers.
          marker_path = @project_path
          inclusion, words = ask_about(Place::OwnFolder)
          kept_outcome = self.class.outcome_for(Place::OwnFolder, inclusion, @is_wanted, nil)
          outcome = kept_outcome if kept_outcome && !kept_outcome.already_in_a_repository?
        end
      end
      Report.new(outcome, message_for(outcome, marker_path, root_path, words), !find_marker_path.nil?)
    end

    # The nearest folder, from the application's own upward, in which the name `.git`
    # stands: a folder, the file of a worktree or a submodule, or a link, also one to
    # nowhere.
    private def find_marker_path : String?
      list_of_folder_paths = [@project_path] + Path[@project_path].parents.reverse.map(&.to_s)
      list_of_folder_paths.find do |folder_path|
        File.info?(File.join(folder_path, ".git"), follow_symlinks: false)
      end
    end

    private def place_of(marker_path : String?) : Place
      return Place::Nowhere unless marker_path

      marker_path == @project_path ? Place::OwnFolder : Place::Above
    end

    # Asks Git for `shard.yml`, which also reads the index, and then for the repository
    # that gave the answer: its words when it failed, and its top folder. In that folder
    # the way up is an empty line, elsewhere only `../` steps, so no folder's name can
    # change the first line. Git passes over a `.git` folder without content and may
    # then answer from a repository farther up.
    private def ask_about(place : Place) : Tuple(Inclusion, String, String?)
      return {Inclusion::NotTaken, "", nil} if place.nowhere?

      listing = run_git(["ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", "shard.yml"])
      top = listing.ending.worked? ? run_git(["rev-parse", "--show-cdup", "--show-toplevel"]) : listing
      return {Inclusion::GitMissing, "", nil} if top.ending.missing?
      return {Inclusion::Unreadable, top.words, nil} unless top.ending.worked?

      way_up, _, root_path = top.output.rchop('\n').partition('\n')
      if place.own_folder?
        return {Inclusion::Taken, "", root_path} if way_up.empty?
        return {Inclusion::NotTaken, "it reads a repository above instead", root_path}
      end

      # The pathspec also finds indexed descendants of a former shard.yml directory.
      takes_manifest = listing.output.split('\0').includes?("shard.yml")
      {takes_manifest ? Inclusion::Taken : Inclusion::NotTaken, "", root_path}
    end

    private def run_git(list_of_arguments : Array(String)) : RunGit::Answer
      RunGit.new(@project_path, list_of_arguments, @git_command, @time_limit).perform
    end

    private def message_for(outcome : Outcome, marker_path : String?, root_path : String?, words : String) : String
      case outcome
      in .started?
        "Started a Git repository. Nothing is committed yet."
      in .already_in_a_repository?
        "The app is in the Git repository at #{root_path}, so no new one was started."
      in .skipped?
        "Skipped the Git repository (--skip-git)."
      in .repository_unreadable?
        if marker_path == @project_path
          return "Git could not read the app's own repository in #{@project_path}: #{words}. " \
                 "Repair its `.git`, or move `.git` away and run `git init` there."
        end

        "Git could not tell whether the repository at #{marker_path} takes the app's files: #{words}. " \
        "Repair that repository, or run `git init` in #{@project_path} for one of its own."
      in .git_missing?
        if marker_path
          "Git was not found, so nothing could tell whether the repository at #{marker_path} takes the app's files. " \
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
