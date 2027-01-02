require "../amber_cli_spec"
require "../../src/amber_cli/commands/new_command"

# Keeps what `amber new` says, sorted into notes and warnings.
class RecordingNewCommand < AmberCLI::Commands::NewCommand
  class Refused < Exception
  end

  getter list_of_notes = [] of String
  getter list_of_warnings = [] of String

  # Every note that names a Git repository.
  def list_of_notes_on_git : Array(String)
    list_of_notes.select(&.includes?("Git repository"))
  end

  protected def info(message : String)
    list_of_notes << message
  end

  protected def warning(message : String)
    list_of_warnings << message
  end

  protected def refuse(message : String) : NoReturn
    raise Refused.new(message)
  end

  # The doctor has its own examples, and needs `amber-lsp`.
  private def show_doctor_summary(project_path : String) : Nil
  end
end

module StartGitRepositorySpec
  alias StartGitRepository = AmberCLI::Git::StartGitRepository
  alias Outcome = AmberCLI::Git::StartGitRepository::Outcome
  alias Place = AmberCLI::Git::StartGitRepository::Place
  alias Inclusion = AmberCLI::Git::StartGitRepository::Inclusion
  alias Ending = AmberCLI::Git::RunGit::Ending

  STARTED           = "Started a Git repository. Nothing is committed yet."
  CODEX_WITHOUT_GIT = "Without Git, Codex runs Amber's checks only when you start it in the app's own folder, and `codex exec` also needs `--skip-git-repo-check`. `git init` lifts both limits."

  LIST_OF_AGENT_FILE_PATHS = ["AGENTS.md", ".claude/settings.json", ".codex/hooks.json"]

  # Where a real `.git` is, seen from the application's folder, and whether Git can read it.
  enum Marker
    Nowhere
    Own
    OwnBroken
    Parent
    ParentBroken
    ParentStoreDeleted
    Grandparent

    def own_folder? : Bool
      own? || own_broken?
    end

    def readable_above? : Bool
      parent? || grandparent?
    end
  end

  # What the repository above does with the application's files.
  enum Rule
    TakesThem
    IgnoresTheFolder
    IgnoresEveryFile
    IgnoresAllButShardYml
    IgnoresAllButOneAgentFile
    IgnoresYmlFiles
    TracksShardYml
    TracksADeletedFile
    TracksShardYmlAndADeletedFile

    def ignore_rules : String
      case self
      in .takes_them?                                                                                             then ""
      in .ignores_every_file?                                                                                     then "**/my_app/*\n"
      in .ignores_all_but_shard_yml?                                                                              then "**/my_app/*\n!**/my_app/shard.yml\n"
      in .ignores_all_but_one_agent_file?                                                                         then "**/my_app/*\n!**/my_app/AGENTS.md\n"
      in .ignores_yml_files?                                                                                      then "*.yml\n"
      in .ignores_the_folder?, .tracks_shard_yml?, .tracks_a_deleted_file?, .tracks_shard_yml_and_a_deleted_file? then "my_app/\n"
      end
    end

    def list_of_tracked_paths : Array(String)
      list_of_paths = [] of String
      list_of_paths << "shard.yml" if tracks_shard_yml? || tracks_shard_yml_and_a_deleted_file?
      list_of_paths << "old.md" if tracks_a_deleted_file? || tracks_shard_yml_and_a_deleted_file?
      list_of_paths
    end

    # The promise, written by hand: the app is part of the repository when that one
    # tracks its `shard.yml` or would let you add it.
    def takes_the_app? : Bool
      takes_them? || ignores_all_but_shard_yml? || tracks_shard_yml? || tracks_shard_yml_and_a_deleted_file?
    end
  end

  enum GitProgram
    Works
    Missing
    Fails
    FailsAtInit
    Sleeps

    def answers_questions? : Bool
      works? || fails_at_init?
    end
  end

  # A folder three deep, `grandparent/parent/my_app`, away from any repository,
  # with one file of the application at its root and one in `src`.
  def self.with_an_application(& : String ->) : Nil
    SpecHelper.within_temp_directory do |temp_dir|
      project_path = File.join(File.realpath(temp_dir), "grandparent", "parent", "my_app")
      Dir.mkdir_p(File.join(project_path, "src"))
      File.write(File.join(project_path, "shard.yml"), "name: my_app\n")
      File.write(File.join(project_path, "src", "my_app.cr"), "puts 1\n")
      yield project_path
    end
  end

  # The folder Git itself says the application's files belong to.
  def self.repository_git_finds(project_path : String) : String
    SpecHelper.git(project_path, "rev-parse", "--show-toplevel").chomp
  end

  # Git's own answer, taken from a throwaway copy of the repository above: does it hold
  # the application's `shard.yml` after an ordinary `git add`?
  def self.git_takes_shard_yml?(repository_path : String, project_path : String) : Bool
    copy_path = "#{repository_path}-copy"
    Process.run("cp", ["-R", repository_path, copy_path]).success?.should be_true
    application_path = Path[project_path].relative_to(repository_path).to_s
    FileUtils.rm_rf(File.join(copy_path, application_path, ".git"))
    SpecHelper.git(copy_path, "add", "--all")
    list_of_files = SpecHelper.git(copy_path, "ls-files", "--", File.join(application_path, "shard.yml"))
    FileUtils.rm_rf(copy_path)
    !list_of_files.empty?
  end

  # What stands under the name `.git` in the application's folder.
  def self.marker_in(project_path : String) : String
    marker_path = File.join(project_path, ".git")
    details = File.info?(marker_path, follow_symlinks: false)
    return "nothing" unless details
    return "a link to #{File.readlink(marker_path)}" if details.symlink?
    return File.read(marker_path) if details.file?

    Dir.children(marker_path).empty? ? "an empty folder" : "a folder with content"
  end

  # Runs Amber in the application's folder and compares all that a person sees of it:
  # the outcome, the message and the application's `.git` afterward.
  def self.expect_report(project_path : String, outcome : Outcome, message : String, marker : String, git_command : String = "git") : Nil
    report = StartGitRepository.new(project_path, git_command: git_command).perform

    report.message.should eq(message)
    report.outcome.should eq(outcome)
    marker_in(project_path).should eq(marker)
    report.has_a_git_folder?.should be_true
  end

  def self.kept_message(repository_path : String) : String
    "The app is in the Git repository at #{repository_path}, so no new one was started."
  end

  def self.unreadable_above_message(repository_path : String, project_path : String, words : String) : String
    "Git could not tell whether the repository at #{repository_path} takes the app's files: #{words}. Repair that repository, or run `git init` in #{project_path} for one of its own."
  end

  # A repository with one commit, which a worktree or a submodule needs.
  def self.make_repository_with_a_commit(repository_path : String) : Nil
    Dir.mkdir_p(repository_path)
    SpecHelper.git(repository_path, "init", "--quiet")
    SpecHelper.git(repository_path, "-c", "user.name=Spec", "-c", "user.email=spec@example.com", "commit", "--quiet", "--allow-empty", "--message=first")
  end

  # The application's folder in another place, with its `shard.yml`.
  def self.make_application_in(folder_path : String) : String
    project_path = File.join(folder_path, "my_app")
    Dir.mkdir_p(project_path)
    File.write(File.join(project_path, "shard.yml"), "name: my_app\n")
    project_path
  end

  def self.folder_of(marker : Marker, project_path : String) : String?
    case marker
    in .nowhere?                                         then nil
    in .own?, .own_broken?                               then project_path
    in .parent?, .parent_broken?, .parent_store_deleted? then File.dirname(project_path)
    in .grandparent?                                     then File.dirname(File.dirname(project_path))
    end
  end

  def self.make_repository(marker : Marker, rule : Rule, project_path : String) : Nil
    return unless repository_path = folder_of(marker, project_path)

    if marker.own_broken? || marker.parent_broken?
      File.write(File.join(repository_path, ".git"), "gitdir: /no/store/here\n")
      return
    end

    SpecHelper.git(repository_path, "init", "--quiet")
    rule.list_of_tracked_paths.each do |file_path|
      full_path = File.join(project_path, file_path)
      is_deleted = !File.exists?(full_path)
      File.write(full_path, "old\n") if is_deleted
      SpecHelper.git(repository_path, "add", full_path)
      File.delete(full_path) if is_deleted
    end
    File.write(File.join(repository_path, ".gitignore"), rule.ignore_rules) unless marker.own?
    File.delete(File.join(repository_path, ".git", "HEAD")) if marker.parent_store_deleted?
  end

  def self.write_agent_files(project_path : String) : Nil
    LIST_OF_AGENT_FILE_PATHS.each do |file_path|
      full_path = File.join(project_path, file_path)
      Dir.mkdir_p(File.dirname(full_path))
      File.write(full_path, "written by the agent setup\n")
    end
  end

  # Every file of the application with its content, an own `.git` file included.
  def self.contents_of(project_path : String) : Hash(String, String)
    contents = {} of String => String
    Dir.glob(File.join(project_path, "**", "*"), match: File::MatchOptions::DotFiles) do |path|
      contents[path] = File.read(path) if File.file?(path) && !path.starts_with?(File.join(project_path, ".git/"))
    end
    contents
  end

  # What Git itself says about a repository that it cannot read.
  def self.words_of_git(project_path : String, settings : Hash(String, String) = {} of String => String) : String
    SpecHelper.refusal_of_git(project_path, "status", settings: settings)
  end

  # A second repository with an index and a rule of its own, for settings that point to it.
  def self.make_other_repository(project_path : String) : String
    other_path = File.join(File.dirname(File.dirname(File.dirname(project_path))), "other")
    Dir.mkdir(other_path)
    SpecHelper.git(other_path, "init", "--quiet")
    File.write(File.join(other_path, "every-file"), "*\n")
    SpecHelper.git(other_path, "add", "every-file")
    other_path
  end

  # The settings with which *name* leads Git away from the application's repository.
  def self.settings_for(name : String, other_path : String) : Hash(String, String)
    store_path = File.join(other_path, ".git")
    ignore_everything = File.join(other_path, "every-file")
    case name
    when "GIT_DIR", "GIT_COMMON_DIR"                                then {name => store_path}
    when "GIT_WORK_TREE"                                            then {name => other_path}
    when "GIT_INDEX_FILE"                                           then {name => File.join(store_path, "index")}
    when "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES" then {name => File.join(store_path, "objects")}
    when "GIT_CONFIG"                                               then {name => File.join(store_path, "config")}
    when "GIT_CONFIG_PARAMETERS"                                    then {name => "'core.excludesfile=#{ignore_everything}'"}
    when "GIT_CONFIG_COUNT"                                         then {name => "1", "GIT_CONFIG_KEY_0" => "core.excludesfile", "GIT_CONFIG_VALUE_0" => ignore_everything}
    when "GIT_GRAFT_FILE", "GIT_SHALLOW_FILE"                       then {name => File.join(store_path, "shallow")}
    else                                                                 settings_without_a_path(name)
    end
  end

  private def self.settings_without_a_path(name : String) : Hash(String, String)
    case name
    when "GIT_IMPLICIT_WORK_TREE"                  then {name => "0"}
    when "GIT_NO_REPLACE_OBJECTS"                  then {name => "1"}
    when "GIT_REPLACE_REF_BASE"                    then {name => "refs/other/"}
    when "GIT_PREFIX", "GIT_INTERNAL_SUPER_PREFIX" then {name => "other/"}
    else                                                raise ArgumentError.new("No other repository for #{name}")
    end
  end

  # Sets environment values for one block and gives the earlier ones back.
  def self.with_environment(settings : Hash(String, String), &) : Nil
    earlier = settings.keys.to_h { |name| {name, ENV[name]?} }
    begin
      settings.each { |name, value| ENV[name] = value }
      yield
    ensure
      earlier.each { |name, value| ENV[name] = value }
    end
  end

  def self.script(project_path : String, text : String) : String
    script_path = File.join(File.dirname(File.dirname(File.dirname(project_path))), "stand-in-git")
    File.write(script_path, "#!/bin/sh\n#{text}\n", perm: 0o755)
    script_path
  end

  def self.command_for(program : GitProgram, project_path : String) : String
    failure = "echo 'fatal: disk is full' >&2; exit 128"
    case program
    in .works?         then "git"
    in .missing?       then File.join(File.dirname(project_path), "no-git-here")
    in .fails?         then script(project_path, failure)
    in .fails_at_init? then script(project_path, %([ "$1" = init ] || exec git "$@"\n#{failure}))
    in .sleeps?        then script(project_path, "exec sleep 60")
    end
  end

  # The promise in plain words, for a real repository and a real Git program.
  def self.expected_outcome(marker : Marker, git_takes_the_app : Bool, wanted : Bool, program : GitProgram) : Outcome
    is_read = program.answers_questions? && (marker.own? || marker.readable_above?)
    return Outcome::AlreadyInARepository if is_read && (marker.own? || git_takes_the_app)
    return Outcome::Skipped unless wanted
    return Outcome::GitMissing if program.missing?
    return Outcome::RepositoryUnreadable unless is_read || marker.nowhere?

    program.works? ? Outcome::Started : Outcome::GitFailed
  end

  def self.expected_message(outcome : Outcome, repository_path : String?, project_path : String, words : String) : String
    case outcome
    in .started?                 then STARTED
    in .already_in_a_repository? then kept_message(repository_path.to_s)
    in .skipped?                 then "Skipped the Git repository (--skip-git)."
    in .repository_unreadable?
      return own_unreadable_message(project_path, words) if repository_path == project_path

      unreadable_above_message(repository_path.to_s, project_path, words)
    in .git_missing? then missing_message(repository_path, project_path)
    in .git_failed?  then "Git could not start a repository: #{words}. Run `git init` in #{project_path}."
    end
  end

  def self.own_unreadable_message(project_path : String, words : String) : String
    "Git could not read the app's own repository in #{project_path}: #{words}. Repair its `.git`, or move `.git` away and run `git init` there."
  end

  def self.missing_message(repository_path : String?, project_path : String) : String
    return "Git was not found, so the app has no repository. Install Git, then run `git init` in #{project_path}." unless repository_path

    "Git was not found, so nothing could tell whether the repository at #{repository_path} takes the app's files. Install Git, then run `git status` in #{project_path}."
  end

  # The operating system takes a moment to collect a program that was ended.
  def self.wait_until_gone(process_id : Int64) : Bool
    100.times do
      return true unless Process.exists?(process_id)
      sleep 20.milliseconds
    end
    false
  end
end

describe AmberCLI::Git::StartGitRepository do
  describe ".outcome_for" do
    it "keeps its five rules in every combination of place, files, wish and end of `git init`" do
      count = 0_u8
      StartGitRepositorySpec::Place.each do |place|
        StartGitRepositorySpec::Inclusion.each do |inclusion|
          {true, false}.each do |wanted|
            [nil, StartGitRepositorySpec::Ending::Worked, StartGitRepositorySpec::Ending::Missing, StartGitRepositorySpec::Ending::Failed].each do |ending|
              outcome = AmberCLI::Git::StartGitRepository.outcome_for(place, inclusion, wanted, ending)
              situation = "#{place}, #{inclusion}, wanted: #{wanted}, init: #{ending.inspect}: #{outcome.inspect}"
              count += 1

              keeps_one = !place.nowhere? && inclusion.taken?
              (outcome == StartGitRepositorySpec::Outcome::AlreadyInARepository).should eq(keeps_one), "rules 1 and 2: #{situation}"
              next if keeps_one

              (outcome == StartGitRepositorySpec::Outcome::Skipped).should eq(!wanted), "rule 3: #{situation}"
              next unless wanted

              if !place.nowhere? && inclusion.git_missing?
                outcome.should eq(StartGitRepositorySpec::Outcome::GitMissing), "rule 4: #{situation}"
              elsif place.own_folder? || (place.above? && inclusion.unreadable?)
                outcome.should eq(StartGitRepositorySpec::Outcome::RepositoryUnreadable), "rule 4: #{situation}"
              else
                outcome.should eq({
                  nil                                     => nil,
                  StartGitRepositorySpec::Ending::Worked  => StartGitRepositorySpec::Outcome::Started,
                  StartGitRepositorySpec::Ending::Missing => StartGitRepositorySpec::Outcome::GitMissing,
                  StartGitRepositorySpec::Ending::Failed  => StartGitRepositorySpec::Outcome::GitFailed,
                }[ending]), "rule 5: #{situation}"
              end
            end
          end
        end
      end
      count.should eq(96_u8)
    end

    context "at the boundary: `git init` has not run yet" do
      it "answers nothing when that command is what comes next" do
        AmberCLI::Git::StartGitRepository.outcome_for(:nowhere, :not_taken, true, nil).should be_nil
      end
    end

    context "just past the boundary: `git init` has run" do
      it "never leaves its end without an outcome" do
        StartGitRepositorySpec::Ending.each do |ending|
          AmberCLI::Git::StartGitRepository.outcome_for(:nowhere, :not_taken, true, ending).should_not be_nil
        end
      end
    end
  end

  describe "#perform" do
    it "starts a repository without a commit in an app outside any repository" do
      StartGitRepositorySpec.with_an_application do |project_path|
        report = AmberCLI::Git::StartGitRepository.new(project_path).perform

        report.outcome.should eq(AmberCLI::Git::StartGitRepository::Outcome::Started)
        report.message.should eq(StartGitRepositorySpec::STARTED)
        StartGitRepositorySpec.repository_git_finds(project_path).should eq(project_path)
        SpecHelper.git(project_path, "for-each-ref").should eq("")
        SpecHelper.git(project_path, "ls-files").should eq("")
      end
    end

    # Folders with real repositories, times Git programs, times the wish. Two of the five
    # programs ask the real Git; the other three are stand-ins that never answer.
    it "does what the rules promise and what Git itself takes, for every repository, file rule, Git program and wish" do
      count = 0_u16
      count_of_folders = 0_u8
      StartGitRepositorySpec::Marker.each do |marker|
        # A repository that Git cannot read, or that is not above the app, has no file rule.
        list_of_rules = marker.readable_above? ? StartGitRepositorySpec::Rule.values : [StartGitRepositorySpec::Rule::TakesThem]
        list_of_rules.each do |rule|
          StartGitRepositorySpec.with_an_application do |project_path|
            count_of_folders += 1
            StartGitRepositorySpec.write_agent_files(project_path)
            StartGitRepositorySpec.make_repository(marker, rule, project_path)
            repository_path = StartGitRepositorySpec.folder_of(marker, project_path)
            folder = "#{marker}, #{rule}"
            git_takes_the_app = false
            if marker.readable_above? && repository_path
              git_takes_the_app = StartGitRepositorySpec.git_takes_shard_yml?(repository_path, project_path)
              git_takes_the_app.should eq(rule.takes_the_app?), folder
            end
            is_broken = marker.own_broken? || marker.parent_broken? || marker.parent_store_deleted?
            words_of_git = is_broken ? StartGitRepositorySpec.words_of_git(project_path) : ""
            contents = StartGitRepositorySpec.contents_of(project_path)

            StartGitRepositorySpec::GitProgram.each do |program|
              {true, false}.each do |wanted|
                command = StartGitRepositorySpec.command_for(program, project_path)
                expected = StartGitRepositorySpec.expected_outcome(marker, git_takes_the_app, wanted, program)
                time_limit = program.sleeps? ? 100.milliseconds : 20.seconds

                report = AmberCLI::Git::StartGitRepository.new(project_path, wanted, command, time_limit).perform

                situation = "#{folder}, wanted: #{wanted}, Git #{program}: #{report}"
                report.outcome.should eq(expected), situation
                words = case program
                        when .sleeps?        then "it did not finish within 0 s and was ended"
                        when .works?         then words_of_git
                        when .fails_at_init? then is_broken ? words_of_git : "fatal: disk is full"
                        else                      "fatal: disk is full"
                        end
                report.message.should eq(StartGitRepositorySpec.expected_message(expected, repository_path, project_path, words)), situation
                report.has_a_git_folder?.should eq(expected.started? || !marker.nowhere?), situation
                StartGitRepositorySpec.contents_of(project_path).should eq(contents), situation
                Dir.exists?(File.join(project_path, ".git")).should eq(expected.started? || marker.own?), situation
                if expected.started?
                  StartGitRepositorySpec.repository_git_finds(project_path).should eq(project_path), situation
                  SpecHelper.git(project_path, "status", "--porcelain", "--", "shard.yml").should eq("?? shard.yml\n"), situation
                  FileUtils.rm_rf(File.join(project_path, ".git"))
                end
                count += 1
              end
            end
          end
        end
      end
      count_of_folders.should eq(23_u8)
      count.should eq(230_u16)
    end

    it "decides the same when a cleared setting points at another repository, and leaves that one alone" do
      count = 0_u8
      {
        {StartGitRepositorySpec::Marker::Nowhere, StartGitRepositorySpec::Rule::TakesThem},
        {StartGitRepositorySpec::Marker::Own, StartGitRepositorySpec::Rule::TakesThem},
        {StartGitRepositorySpec::Marker::Parent, StartGitRepositorySpec::Rule::TakesThem},
        {StartGitRepositorySpec::Marker::Parent, StartGitRepositorySpec::Rule::IgnoresTheFolder},
        {StartGitRepositorySpec::Marker::Parent, StartGitRepositorySpec::Rule::TracksShardYml},
      }.each do |marker, rule|
        StartGitRepositorySpec.with_an_application do |project_path|
          StartGitRepositorySpec.make_repository(marker, rule, project_path)
          other_path = StartGitRepositorySpec.make_other_repository(project_path)
          other_contents = StartGitRepositorySpec.contents_of(File.join(other_path, ".git"))
          repository_path = StartGitRepositorySpec.folder_of(marker, project_path)
          git_takes_the_app = marker.parent? && !repository_path.nil? && StartGitRepositorySpec.git_takes_shard_yml?(repository_path, project_path)
          expected = StartGitRepositorySpec.expected_outcome(marker, git_takes_the_app, true, :works)

          AmberCLI::Git::RunGit::ENVIRONMENT.each_key do |name|
            StartGitRepositorySpec.with_environment(StartGitRepositorySpec.settings_for(name, other_path)) do
              AmberCLI::Git::StartGitRepository.new(project_path).perform.outcome.should eq(expected), "#{marker}, #{rule}, #{name}"
            end
            StartGitRepositorySpec.contents_of(File.join(other_path, ".git")).should eq(other_contents), name
            if expected.started?
              StartGitRepositorySpec.repository_git_finds(project_path).should eq(project_path), name
              FileUtils.rm_rf(File.join(project_path, ".git"))
            end
            count += 1
          end
        end
      end
      count.should eq(80_u8)
    end

    context "at the boundary: the app's folder is the repository itself, or a file stands for `.git`" do
      it "leaves the app's own repository and its history as they are" do
        StartGitRepositorySpec.with_an_application do |project_path|
          SpecHelper.git(project_path, "init", "--quiet", "--initial-branch=kept")

          AmberCLI::Git::StartGitRepository.new(project_path).perform.outcome.already_in_a_repository?.should be_true

          File.read(File.join(project_path, ".git", "HEAD")).should eq("ref: refs/heads/kept\n")
        end
      end

      it "takes the `.git` file of a worktree or submodule for a repository" do
        StartGitRepositorySpec.with_an_application do |project_path|
          parent_path = File.dirname(project_path)
          SpecHelper.git(parent_path, "init", "--quiet", "--separate-git-dir=#{File.join(File.dirname(File.dirname(project_path)), "store")}")
          File.file?(File.join(parent_path, ".git")).should be_true

          report = AmberCLI::Git::StartGitRepository.new(project_path).perform

          report.message.should eq(StartGitRepositorySpec.kept_message(parent_path))
        end
      end

      it "takes the nearest of two repositories around the app" do
        StartGitRepositorySpec.with_an_application do |project_path|
          parent_path = File.dirname(project_path)
          SpecHelper.git(File.dirname(parent_path), "init", "--quiet")
          SpecHelper.git(parent_path, "init", "--quiet")

          report = AmberCLI::Git::StartGitRepository.new(project_path).perform

          report.message.should eq(StartGitRepositorySpec.kept_message(parent_path))
        end
      end

      it "names the real folder when the app is reached through a link" do
        StartGitRepositorySpec.with_an_application do |project_path|
          link_path = File.join(File.dirname(File.dirname(File.dirname(project_path))), "link")
          File.symlink(project_path, link_path)
          SpecHelper.git(File.dirname(project_path), "init", "--quiet")

          report = AmberCLI::Git::StartGitRepository.new(link_path).perform

          report.message.should eq(StartGitRepositorySpec.kept_message(File.dirname(project_path)))
        end
      end
    end

    context "at the boundary: Git reads the repository, and Amber names the folder that Git names" do
      it "keeps the app's own repository also when it ignores `shard.yml`" do
        StartGitRepositorySpec.with_an_application do |project_path|
          SpecHelper.git(project_path, "init", "--quiet")
          File.write(File.join(project_path, ".gitignore"), "*.yml\n")

          StartGitRepositorySpec.expect_report(project_path, :already_in_a_repository, StartGitRepositorySpec.kept_message(project_path), "a folder with content")
        end
      end

      it "keeps the app in a repository that ignores its folder and tracks its `shard.yml`" do
        StartGitRepositorySpec.with_an_application do |project_path|
          StartGitRepositorySpec.make_repository(:parent, :tracks_shard_yml, project_path)

          StartGitRepositorySpec.expect_report(project_path, :already_in_a_repository, StartGitRepositorySpec.kept_message(File.dirname(project_path)), "nothing")
        end
      end

      it "names the outer repository when an empty `.git` stands between it and the app" do
        StartGitRepositorySpec.with_an_application do |project_path|
          outer_path = File.dirname(File.dirname(project_path))
          SpecHelper.git(outer_path, "init", "--quiet")
          Dir.mkdir(File.join(outer_path, "parent", ".git"))

          StartGitRepositorySpec.expect_report(project_path, :already_in_a_repository, StartGitRepositorySpec.kept_message(outer_path), "nothing")
        end
      end

      it "starts one when that outer repository ignores the app" do
        StartGitRepositorySpec.with_an_application do |project_path|
          StartGitRepositorySpec.make_repository(:grandparent, :ignores_the_folder, project_path)
          Dir.mkdir(File.join(File.dirname(project_path), ".git"))

          StartGitRepositorySpec.expect_report(project_path, :started, StartGitRepositorySpec::STARTED, "a folder with content")
        end
      end

      it "names the linked worktree around the app" do
        StartGitRepositorySpec.with_an_application do |other_path|
          grandparent_path = File.dirname(File.dirname(other_path))
          main_path = File.join(grandparent_path, "main")
          worktree_path = File.join(grandparent_path, "worktree")
          StartGitRepositorySpec.make_repository_with_a_commit(main_path)
          SpecHelper.git(main_path, "worktree", "add", "--quiet", worktree_path)
          project_path = StartGitRepositorySpec.make_application_in(worktree_path)

          StartGitRepositorySpec.expect_report(project_path, :already_in_a_repository, StartGitRepositorySpec.kept_message(worktree_path), "nothing")
        end
      end

      it "names the submodule around the app" do
        StartGitRepositorySpec.with_an_application do |other_path|
          grandparent_path = File.dirname(File.dirname(other_path))
          library_path = File.join(grandparent_path, "library")
          outer_path = File.join(grandparent_path, "outer")
          StartGitRepositorySpec.make_repository_with_a_commit(library_path)
          StartGitRepositorySpec.make_repository_with_a_commit(outer_path)
          SpecHelper.git(outer_path, "-c", "protocol.file.allow=always", "submodule", "--quiet", "add", library_path, "module")
          project_path = StartGitRepositorySpec.make_application_in(File.join(outer_path, "module"))

          StartGitRepositorySpec.expect_report(project_path, :already_in_a_repository, StartGitRepositorySpec.kept_message(File.join(outer_path, "module")), "nothing")
        end
      end

      it "starts one when the parent only tracks a file in a folder that has become a link" do
        StartGitRepositorySpec.with_an_application do |project_path|
          parent_path = File.dirname(project_path)
          SpecHelper.git(parent_path, "init", "--quiet")
          Dir.mkdir(File.join(project_path, "docs"))
          File.write(File.join(project_path, "docs", "old.md"), "old\n")
          SpecHelper.git(parent_path, "add", "my_app/docs/old.md")
          File.rename(File.join(project_path, "docs"), File.join(parent_path, "shared"))
          File.symlink("../shared", File.join(project_path, "docs"))
          File.write(File.join(parent_path, ".gitignore"), "my_app/\n")

          StartGitRepositorySpec.expect_report(project_path, :started, StartGitRepositorySpec::STARTED, "a folder with content")
        end
      end

      context "when the parent still tracks shard.yml/old after the folder becomes a file" do
        {
          "starts a repository for an ignored manifest" => {"my_app/\n", ["shard.yml/old"], false},
          "keeps the parent when both names appear"     => {"", ["shard.yml", "shard.yml/old"], true},
        }.each do |situation, (ignore_rules, list_of_paths, takes_manifest)|
          it situation do
            StartGitRepositorySpec.with_an_application do |project_path|
              parent_path = File.dirname(project_path)
              SpecHelper.git(parent_path, "init", "--quiet")
              manifest = File.join(project_path, "shard.yml")
              File.delete(manifest)
              Dir.mkdir(manifest)
              File.write(File.join(manifest, "old"), "old\n")
              SpecHelper.git(parent_path, "add", "my_app/shard.yml/old")
              File.rename(manifest, File.join(parent_path, "shared"))
              File.write(manifest, "name: my_app\n")
              File.write(File.join(parent_path, ".gitignore"), ignore_rules)

              listing = SpecHelper.git(project_path, "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", "shard.yml")
              listing.rchop('\0').split('\0').sort!.should eq(list_of_paths)
              StartGitRepositorySpec.git_takes_shard_yml?(parent_path, project_path).should eq(takes_manifest)
              if takes_manifest
                StartGitRepositorySpec.expect_report(project_path, :already_in_a_repository, StartGitRepositorySpec.kept_message(parent_path), "nothing")
              else
                StartGitRepositorySpec.expect_report(project_path, :started, StartGitRepositorySpec::STARTED, "a folder with content")
              end
            end
          end
        end
      end
    end

    context "just past the boundary: Git cannot read the repository, and everything stays as it is" do
      it "names the nearer of two repositories when Git is missing" do
        StartGitRepositorySpec.with_an_application do |project_path|
          inner_path = File.dirname(project_path)
          SpecHelper.git(File.dirname(inner_path), "init", "--quiet")
          SpecHelper.git(inner_path, "init", "--quiet")
          missing_git = StartGitRepositorySpec.command_for(:missing, project_path)
          message = StartGitRepositorySpec.missing_message(inner_path, project_path)

          StartGitRepositorySpec.expect_report(project_path, :git_missing, message, "nothing", missing_git)
        end
      end

      it "names the nearer of two repositories when Git cannot tell whether it takes the app" do
        StartGitRepositorySpec.with_an_application do |project_path|
          inner_path = File.dirname(project_path)
          SpecHelper.git(File.dirname(inner_path), "init", "--quiet")
          SpecHelper.git(inner_path, "init", "--quiet")
          failing_git = StartGitRepositorySpec.command_for(:fails, project_path)
          message = StartGitRepositorySpec.unreadable_above_message(inner_path, project_path, "fatal: disk is full")

          StartGitRepositorySpec.expect_report(project_path, :repository_unreadable, message, "nothing", failing_git)
        end
      end

      it "gives Git's words about the app's own index when that is damaged" do
        StartGitRepositorySpec.with_an_application do |project_path|
          SpecHelper.git(project_path, "init", "--quiet")
          index_path = File.join(project_path, ".git", "index")
          File.write(index_path, "x")
          words = StartGitRepositorySpec.words_of_git(project_path)
          words.should end_with("index file smaller than expected")

          StartGitRepositorySpec.expect_report(project_path, :repository_unreadable, StartGitRepositorySpec.own_unreadable_message(project_path, words), "a folder with content")
          File.read(index_path).should eq("x")
        end
      end

      it "gives Git's words about the index above when that is damaged" do
        StartGitRepositorySpec.with_an_application do |project_path|
          parent_path = File.dirname(project_path)
          SpecHelper.git(parent_path, "init", "--quiet")
          File.write(File.join(parent_path, ".git", "index"), "x")
          words = StartGitRepositorySpec.words_of_git(project_path)
          words.should end_with("index file smaller than expected")

          StartGitRepositorySpec.expect_report(project_path, :repository_unreadable, StartGitRepositorySpec.unreadable_above_message(parent_path, project_path, words), "nothing")
        end
      end

      it "gives Git's words when Git lists the file and then cannot name the repository" do
        StartGitRepositorySpec.with_an_application do |project_path|
          parent_path = File.dirname(project_path)
          SpecHelper.git(parent_path, "init", "--quiet")
          failing_git = StartGitRepositorySpec.script(project_path, %([ "$1" = rev-parse ] || exec git "$@"\necho 'fatal: disk is full' >&2; exit 128))

          StartGitRepositorySpec.expect_report(project_path, :repository_unreadable, StartGitRepositorySpec.unreadable_above_message(parent_path, project_path, "fatal: disk is full"), "nothing", failing_git)
        end
      end

      it "keeps a `.git` link to nowhere in the app, and creates nothing where it points" do
        StartGitRepositorySpec.with_an_application do |project_path|
          File.symlink("../gone", File.join(project_path, ".git"))
          words = StartGitRepositorySpec.words_of_git(project_path)

          StartGitRepositorySpec.expect_report(project_path, :repository_unreadable, StartGitRepositorySpec.own_unreadable_message(project_path, words), "a link to ../gone")
          File.exists?(File.join(File.dirname(project_path), "gone")).should be_false
        end
      end

      it "keeps a `.git` link to nowhere above the app" do
        StartGitRepositorySpec.with_an_application do |project_path|
          parent_path = File.dirname(project_path)
          File.symlink("../gone", File.join(parent_path, ".git"))
          words = StartGitRepositorySpec.words_of_git(project_path)

          StartGitRepositorySpec.expect_report(project_path, :repository_unreadable, StartGitRepositorySpec.unreadable_above_message(parent_path, project_path, words), "nothing")
          StartGitRepositorySpec.marker_in(parent_path).should eq("a link to ../gone")
        end
      end

      it "gives Git's words about a repository of another owner: above the app, its own, and a new one" do
        # GitHub's runners trust every folder in the system settings (`safe.directory = *`), so
        # Git reads neither the system's nor the person's settings here.
        other_owner = {
          "GIT_TEST_ASSUME_DIFFERENT_OWNER" => "1",
          "GIT_CONFIG_NOSYSTEM"             => "1",
          "GIT_CONFIG_GLOBAL"               => File::NULL,
        }
        {"above", "own", "new"}.each do |repository|
          StartGitRepositorySpec.with_an_application do |project_path|
            parent_path = File.dirname(project_path)
            SpecHelper.git(repository == "above" ? parent_path : project_path, "init", "--quiet")
            words = StartGitRepositorySpec.words_of_git(project_path, other_owner)
            words.should start_with("fatal: detected dubious ownership in repository at ")
            FileUtils.rm_rf(File.join(project_path, ".git")) if repository == "new"

            StartGitRepositorySpec.with_environment(other_owner) do
              if repository == "above"
                StartGitRepositorySpec.expect_report(project_path, :repository_unreadable, StartGitRepositorySpec.unreadable_above_message(parent_path, project_path, words), "nothing")
              else
                StartGitRepositorySpec.expect_report(project_path, :repository_unreadable, StartGitRepositorySpec.own_unreadable_message(project_path, words), "a folder with content")
              end
            end
          end
        end
      end

      it "gives Git's words when a template leaves a new repository that Git cannot read" do
        StartGitRepositorySpec.with_an_application do |project_path|
          template_path = File.join(File.dirname(project_path), "template")
          Dir.mkdir(template_path)
          File.write(File.join(template_path, "index"), "x")
          template = {"GIT_TEMPLATE_DIR" => template_path}
          SpecHelper.git(project_path, "init", "--quiet", settings: template)
          words = StartGitRepositorySpec.words_of_git(project_path)
          FileUtils.rm_rf(File.join(project_path, ".git"))

          StartGitRepositorySpec.with_environment(template) do
            StartGitRepositorySpec.expect_report(project_path, :repository_unreadable, StartGitRepositorySpec.own_unreadable_message(project_path, words), "a folder with content")
          end
        end
      end

      it "gives Git's words when `git init` refuses its settings, and tells of the `.git` that Git leaves" do
        StartGitRepositorySpec.with_an_application do |project_path|
          settings_path = File.join(File.dirname(project_path), "settings")
          File.write(settings_path, "[init]\n\tdefaultBranch = bad..name\n")
          settings = {"GIT_CONFIG_GLOBAL" => settings_path}
          words = SpecHelper.refusal_of_git(project_path, "init", "--quiet", settings: settings)
          left_by_git = StartGitRepositorySpec.marker_in(project_path)
          left_by_git.should eq("a folder with content")
          FileUtils.rm_rf(File.join(project_path, ".git"))

          StartGitRepositorySpec.with_environment(settings) do
            StartGitRepositorySpec.expect_report(project_path, :git_failed, "Git could not start a repository: #{words}. Run `git init` in #{project_path}.", left_by_git)
          end
        end
      end
    end

    context "just past the boundary: no folder, or a Git program that may not run" do
      it "raises for an app folder that does not exist" do
        StartGitRepositorySpec.with_an_application do |project_path|
          missing_path = File.join(project_path, "missing")
          expect_raises(File::NotFoundError, "Error resolving real path: '#{missing_path}'") do
            AmberCLI::Git::StartGitRepository.new(missing_path)
          end
        end
      end

      it "reports a Git program without the right to run, and creates nothing" do
        StartGitRepositorySpec.with_an_application do |project_path|
          locked_path = File.join(File.dirname(project_path), "locked-git")
          File.write(locked_path, "#!/bin/sh\n", perm: 0o644)

          report = AmberCLI::Git::StartGitRepository.new(project_path, git_command: locked_path).perform

          report.outcome.git_failed?.should be_true
          report.message.should eq("Git could not start a repository: Error executing process: '#{locked_path}': Permission denied. Run `git init` in #{project_path}.")
          Dir.exists?(File.join(project_path, ".git")).should be_false
        end
      end

      it "keeps the app's own emptied `.git` folder when Git passes over it to a repository above" do
        StartGitRepositorySpec.with_an_application do |project_path|
          SpecHelper.git(File.dirname(project_path), "init", "--quiet")
          Dir.mkdir(File.join(project_path, ".git"))

          report = AmberCLI::Git::StartGitRepository.new(project_path).perform

          report.outcome.repository_unreadable?.should be_true
          report.message.should eq(StartGitRepositorySpec.own_unreadable_message(project_path, "it reads a repository above instead"))
          Dir.children(File.join(project_path, ".git")).should be_empty
        end
      end

      {"a line feed at its start" => "\nlead", "a line feed inside" => "a\nb", "a carriage return at its end" => "end\r"}.each do |situation, folder_name|
        context "when the folder above the app has #{situation} in its name" do
          it "warns that Git passes over the app's own emptied `.git` folder" do
            StartGitRepositorySpec.with_an_application do |first_path|
              outer_path = File.dirname(first_path)
              SpecHelper.git(outer_path, "init", "--quiet")
              File.write(File.join(outer_path, ".gitignore"), "my_app/\n")
              Dir.mkdir(File.join(outer_path, folder_name))
              project_path = File.join(outer_path, folder_name, "my_app")
              File.rename(first_path, project_path)
              Dir.mkdir(File.join(project_path, ".git"))
              File.symlink(folder_name, File.join(outer_path, "alias"))

              report = AmberCLI::Git::StartGitRepository.new(File.join(outer_path, "alias", "my_app")).perform

              report.outcome.repository_unreadable?.should be_true
              report.message.should eq(StartGitRepositorySpec.own_unreadable_message(project_path, "it reads a repository above instead"))
            end
          end

          it "names the whole path of the repository above that takes the app" do
            StartGitRepositorySpec.with_an_application do |first_path|
              outer_path = File.dirname(first_path)
              inner_path = File.join(outer_path, folder_name)
              project_path = File.join(inner_path, "my_app")
              Dir.mkdir(inner_path)
              File.rename(first_path, project_path)
              [inner_path, outer_path].each do |repository_path|
                SpecHelper.git(repository_path, "init", "--quiet")

                StartGitRepositorySpec.expect_report(project_path, :already_in_a_repository, StartGitRepositorySpec.kept_message(repository_path), "nothing")
                FileUtils.rm_r(File.join(repository_path, ".git"))
              end
            end
          end
        end
      end
    end

    context "at the boundary: the time limit of one call of Git" do
      it "waits for a slow Git that finishes within it" do
        StartGitRepositorySpec.with_an_application do |project_path|
          slow_git = StartGitRepositorySpec.script(project_path, %(sleep 1; exec git "$@"))

          AmberCLI::Git::StartGitRepository.new(project_path, git_command: slow_git, time_limit: 20.seconds).perform.outcome.started?.should be_true
        end
      end
    end

    context "just past the boundary: Git is still running at the time limit" do
      {
        "`git init`"          => {false, "Git could not start a repository"},
        "the question to Git" => {true, "Git could not tell whether the repository at PARENT takes the app's files"},
      }.each do |call, (is_below_a_repository, start_of_message)|
        it "ends #{call} and reports it" do
          StartGitRepositorySpec.with_an_application do |project_path|
            parent_path = File.dirname(project_path)
            SpecHelper.git(parent_path, "init", "--quiet") if is_below_a_repository
            process_id_path = File.join(parent_path, "process-id")
            stalled_git = StartGitRepositorySpec.script(project_path, "echo $$ > #{process_id_path}\nexec sleep 60")

            started_at = Time.instant
            report = AmberCLI::Git::StartGitRepository.new(project_path, git_command: stalled_git, time_limit: 2.seconds).perform

            (2.seconds..20.seconds).should contain(Time.instant - started_at)
            advice = is_below_a_repository ? "Repair that repository, or run `git init` in #{project_path} for one of its own." : "Run `git init` in #{project_path}."
            report.message.should eq("#{start_of_message.sub("PARENT", parent_path)}: it did not finish within 2 s and was ended. #{advice}")
            StartGitRepositorySpec.wait_until_gone(File.read(process_id_path).strip.to_i64).should be_true
          end
        end
      end
    end
  end
end

describe AmberCLI::Git::StartGitRepository::Outcome do
  describe "#as_wished?" do
    it "is true for a repository that was started" do
      AmberCLI::Git::StartGitRepository::Outcome::Started.as_wished?.should be_true
    end

    context "at the boundary: nothing had to be started" do
      it "is true for a repository that was there before, and for a skipped one" do
        AmberCLI::Git::StartGitRepository::Outcome::AlreadyInARepository.as_wished?.should be_true
        AmberCLI::Git::StartGitRepository::Outcome::Skipped.as_wished?.should be_true
      end
    end

    context "just past the boundary: the app is left without the repository it wanted" do
      it "is false, whatever the reason" do
        AmberCLI::Git::StartGitRepository::Outcome::RepositoryUnreadable.as_wished?.should_not be_true
        AmberCLI::Git::StartGitRepository::Outcome::GitMissing.as_wished?.should_not be_true
        AmberCLI::Git::StartGitRepository::Outcome::GitFailed.as_wished?.should_not be_true
      end
    end
  end
end

describe AmberCLI::Git::StartGitRepository::Report do
  describe "#has_a_git_folder?" do
    it "is true once a repository was started" do
      StartGitRepositorySpec.with_an_application do |project_path|
        AmberCLI::Git::StartGitRepository.new(project_path).perform.has_a_git_folder?.should be_true
      end
    end

    context "at the boundary: only a folder above has one, and it ignores the app" do
      it "is true with --skip-git" do
        StartGitRepositorySpec.with_an_application do |project_path|
          parent_path = File.dirname(project_path)
          SpecHelper.git(parent_path, "init", "--quiet")
          File.write(File.join(parent_path, ".gitignore"), "my_app/\n")

          AmberCLI::Git::StartGitRepository.new(project_path, is_wanted: false).perform.has_a_git_folder?.should be_true
        end
      end
    end

    context "just past the boundary: no folder has one" do
      it "is false with --skip-git" do
        StartGitRepositorySpec.with_an_application do |project_path|
          AmberCLI::Git::StartGitRepository.new(project_path, is_wanted: false).perform.has_a_git_folder?.should_not be_true
        end
      end
    end
  end
end

describe AmberCLI::Commands::NewCommand do
  describe "#setup_command_options" do
    it "says in its help that a repository is started by default and how to opt out" do
      command = AmberCLI::Commands::NewCommand.new("new")
      help = command.option_parser.to_s

      help.should contain("--skip-git")
      help.should contain("Don't start a Git repository (started by default when Git is installed)")
      help.should contain("By default a new app gets its own Git repository when Git is installed,")
      help.should contain("unless a repository above it tracks the app's shard.yml or would let you")
    end

    context "at the boundary: the option itself" do
      it "reads --skip-git" do
        command = AmberCLI::Commands::NewCommand.new("new")
        command.should_skip_git?.should be_false

        command.option_parser.parse(["--skip-git"])

        command.should_skip_git?.should be_true
      end
    end

    context "just past the boundary: one letter more" do
      it "refuses --skip-gits" do
        command = AmberCLI::Commands::NewCommand.new("new")

        expect_raises(OptionParser::InvalidOption, "Invalid option: --skip-gits") do
          command.option_parser.parse(["--skip-gits"])
        end
      end
    end
  end

  describe "#execute" do
    it "gives a new web, native or game app its own Git repository, with nothing committed" do
      {"web" => ["--no-deps"], "native" => [] of String, "game" => [] of String}.each do |app_type, options|
        SpecHelper.within_temp_directory do |temp_dir|
          project_path = File.join(File.realpath(temp_dir), "my_app")

          AmberCLI::Commands::NewCommand.new("new").parse_and_execute([project_path, "--type=#{app_type}", "--skip-agent-setup"] + options)

          StartGitRepositorySpec.repository_git_finds(project_path).should eq(project_path), app_type
          SpecHelper.git(project_path, "for-each-ref").should eq(""), app_type
        end
      end
    end

    {true => "a note when the repository was started", false => "a warning, and still makes the app, when Git is missing"}.each do |git_is_installed, description|
      it "gives #{description}" do
        SpecHelper.within_temp_directory do |temp_dir|
          project_path = File.join(File.realpath(temp_dir), "my_app")
          command = RecordingNewCommand.new("new")
          usual_path = ENV["PATH"]
          begin
            ENV["PATH"] = temp_dir unless git_is_installed
            command.parse_and_execute([project_path, "--type=web", "--no-deps", "--skip-agent-setup"])
          ensure
            ENV["PATH"] = usual_path
          end

          missing = "Git was not found, so the app has no repository. Install Git, then run `git init` in #{project_path}."
          command.list_of_notes_on_git.should eq(git_is_installed ? [StartGitRepositorySpec::STARTED] : [] of String)
          command.list_of_warnings.should eq(git_is_installed ? [] of String : [missing])
          File.exists?(File.join(project_path, "config", "routes.cr")).should be_true
        end
      end
    end

    # Each situation: whether Git is installed, whether a repository that ignores the
    # app is above it, the options, and which warnings follow.
    {
      "a new repository"                            => {true, false, [] of String, [] of String},
      "--skip-git"                                  => {true, false, ["--skip-git"], ["codex"]},
      "no Git"                                      => {false, false, [] of String, ["missing", "codex"]},
      "no Git and --skip-git"                       => {false, false, ["--skip-git"], ["codex"]},
      "a new repository below a repository"         => {true, true, [] of String, [] of String},
      "--skip-git below a repository"               => {true, true, ["--skip-git"], ["claude ignored", "codex ignored"]},
      "only the app's own files below a repository" => {true, true, ["--skip-git", "--skip-agent-setup"], [] of String},
      "no Git below a repository"                   => {false, true, [] of String, ["missing below"]},
      "--skip-git and --skip-agent-setup"           => {true, false, ["--skip-git", "--skip-agent-setup"], [] of String},
      "no Git and --skip-agent-setup"               => {false, false, ["--skip-agent-setup"], ["missing"]},
      "no Git, --skip-git and --skip-agent-setup"   => {false, false, ["--skip-git", "--skip-agent-setup"], [] of String},
    }.each do |situation, (git_is_installed, is_below_a_repository, options, list_of_warnings)|
      it "gives exactly the warnings #{list_of_warnings} with #{situation}" do
        SpecHelper.within_temp_directory do |temp_dir|
          real_path = File.realpath(temp_dir)
          project_path = File.join(real_path, "my_app")
          if is_below_a_repository
            SpecHelper.git(real_path, "init", "--quiet")
            File.write(File.join(real_path, ".gitignore"), "my_app/\n")
          end
          command = RecordingNewCommand.new("new")
          usual_path = ENV["PATH"]
          begin
            ENV["PATH"] = temp_dir unless git_is_installed
            command.parse_and_execute([project_path, "--type=web", "--no-deps"] + options)
          ensure
            ENV["PATH"] = usual_path
          end

          command.list_of_warnings.should eq(list_of_warnings.map do |name|
            case name
            when "codex"          then StartGitRepositorySpec::CODEX_WITHOUT_GIT
            when "missing"        then StartGitRepositorySpec.missing_message(nil, project_path)
            when "claude ignored" then "Git ignore rule .gitignore:1:my_app/ matches .claude/settings.json; agent worktrees will run without those hooks."
            when "codex ignored"  then "Git ignore rule .gitignore:1:my_app/ matches .codex/hooks.json; agent worktrees will run without those hooks."
            else                       StartGitRepositorySpec.missing_message(real_path, project_path)
            end
          end)
        end
      end
    end

    # Each kind of app writes the `shard.yml` that Git is asked about.
    {"web" => ["--no-deps"], "native" => [] of String, "game" => [] of String}.each do |app_type, options|
      {"my_app" => "a new folder", "." => "the current folder"}.each do |name, place|
        {"shard.yml" => true, "AGENTS.md" => false}.each do |taken_file, is_taken|
          it "agrees with Git about a finished #{app_type} app in #{place} when the parent takes only #{taken_file}" do
            SpecHelper.within_temp_directory do |temp_dir|
              parent_path = File.join(File.realpath(temp_dir), "parent")
              project_path = File.join(parent_path, "my_app")
              Dir.mkdir_p(name == "." ? project_path : parent_path)
              SpecHelper.git(parent_path, "init", "--quiet")
              File.write(File.join(parent_path, ".gitignore"), "my_app/*\n!my_app/#{taken_file}\n")
              command = RecordingNewCommand.new("new")

              Dir.cd(name == "." ? project_path : parent_path) do
                command.parse_and_execute([name, "--type=#{app_type}"] + options)
              end

              File.file?(File.join(project_path, "shard.yml")).should be_true
              File.file?(File.join(project_path, "AGENTS.md")).should be_true
              StartGitRepositorySpec.git_takes_shard_yml?(parent_path, project_path).should eq(is_taken)
              command.list_of_notes_on_git.should eq([is_taken ? StartGitRepositorySpec.kept_message(parent_path) : StartGitRepositorySpec::STARTED])
              Dir.exists?(File.join(project_path, ".git")).should eq(!is_taken)
            end
          end
        end
      end
    end

    it "keeps a broken `.git` in the current folder and gives one warning with the repair" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(File.realpath(temp_dir), "my_app")
        Dir.mkdir(project_path)
        File.write(File.join(project_path, ".git"), "gitdir: /no/store/here\n")
        words = StartGitRepositorySpec.words_of_git(project_path)
        command = RecordingNewCommand.new("new")

        Dir.cd(project_path) { command.parse_and_execute([".", "--type=web", "--no-deps"]) }

        command.list_of_warnings.should eq([StartGitRepositorySpec.own_unreadable_message(project_path, words)])
        File.read(File.join(project_path, ".git")).should eq("gitdir: /no/store/here\n")
        File.exists?(File.join(project_path, "config", "routes.cr")).should be_true
      end
    end

    it "starts one through the short command `amber n` as well" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(File.realpath(temp_dir), "my_app")

        AmberCLI::Core::CommandRegistry.execute_command("n", [project_path, "--type=web", "--no-deps", "--skip-agent-setup"])

        StartGitRepositorySpec.repository_git_finds(project_path).should eq(project_path)
      end
    end

    context "at the boundary: no repository is wanted" do
      {"web" => ["--no-deps"], "native" => [] of String, "game" => [] of String}.each do |app_type, options|
        it "starts no repository for a new #{app_type} app with --skip-git, and says so" do
          SpecHelper.within_temp_directory do |temp_dir|
            project_path = File.join(File.realpath(temp_dir), "my_app")
            command = RecordingNewCommand.new("new")

            command.parse_and_execute([project_path, "--type=#{app_type}", "--skip-agent-setup", "--skip-git"] + options)

            Dir.exists?(File.join(project_path, ".git")).should be_false
            command.list_of_notes_on_git.should eq(["Skipped the Git repository (--skip-git)."])
            command.list_of_warnings.should eq(app_type == "native" ? ["Native application generation is a preview surface in this release candidate."] : [] of String)
          end
        end
      end

      it "keeps quiet about Codex's limits when --skip-git meets a repository around the app" do
        SpecHelper.within_temp_directory do |temp_dir|
          SpecHelper.git(temp_dir, "init", "--quiet")
          command = RecordingNewCommand.new("new")

          command.parse_and_execute([File.join(temp_dir, "my_app"), "--type=web", "--no-deps", "--skip-git"])

          command.list_of_notes.should contain("The app is in the Git repository at #{File.realpath(temp_dir)}, so no new one was started.")
          command.list_of_warnings.should be_empty
          Dir.exists?(File.join(temp_dir, "my_app", ".git")).should be_false
        end
      end
    end

    context "just past the boundary: the app is refused" do
      it "starts no repository in a folder whose name cannot be an app's" do
        SpecHelper.within_temp_directory do |temp_dir|
          project_path = File.join(File.realpath(temp_dir), "9lives")
          Dir.mkdir(project_path)
          command = RecordingNewCommand.new("new")

          expect_raises(RecordingNewCommand::Refused, "starting with a letter") do
            command.parse_and_execute([project_path, "--type=web", "--no-deps"])
          end

          Dir.children(project_path).should be_empty
        end
      end
    end
  end
end
