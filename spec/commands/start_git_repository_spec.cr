require "../amber_cli_spec"
require "../../src/amber_cli/commands/new_command"

# Keeps what `amber new` says, sorted into notes and warnings.
class RecordingNewCommand < AmberCLI::Commands::NewCommand
  class Refused < Exception
  end

  getter list_of_notes = [] of String
  getter list_of_warnings = [] of String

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
    IgnoresAllButOneOrdinaryFile
    IgnoresAllButOneAgentFile
    TracksAPresentFile
    TracksADeletedFile
    TracksADeletedAndAPresentFile

    def ignore_rules : String
      case self
      in .takes_them?                                                                                                  then ""
      in .ignores_every_file?                                                                                          then "**/my_app/*\n"
      in .ignores_all_but_one_ordinary_file?                                                                           then "**/my_app/*\n!**/my_app/shard.yml\n"
      in .ignores_all_but_one_agent_file?                                                                              then "**/my_app/*\n!**/my_app/AGENTS.md\n"
      in .ignores_the_folder?, .tracks_a_present_file?, .tracks_a_deleted_file?, .tracks_a_deleted_and_a_present_file? then "my_app/\n"
      end
    end

    def list_of_tracked_paths : Array(String)
      list_of_paths = [] of String
      list_of_paths << "shard.yml" if tracks_a_present_file? || tracks_a_deleted_and_a_present_file?
      list_of_paths << "old.md" if tracks_a_deleted_file? || tracks_a_deleted_and_a_present_file?
      list_of_paths
    end

    def takes_a_file?(has_agent_files : Bool) : Bool
      return has_agent_files if ignores_all_but_one_agent_file?

      takes_them? || ignores_all_but_one_ordinary_file? || tracks_a_present_file? || tracks_a_deleted_and_a_present_file?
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

  def self.git(folder_path : String, *arguments : String) : Nil
    Process.run("git", arguments, chdir: folder_path, output: :close, error: :close).success?.should be_true
  end

  # The folder Git itself says the application's files belong to.
  def self.repository_git_finds(project_path : String) : String?
    answer = IO::Memory.new
    status = Process.run("git", ["rev-parse", "--show-toplevel"], chdir: project_path, output: answer, error: :close)
    status.success? ? answer.to_s.strip : nil
  end

  # Whether an ordinary `git add` in the application's folder would find a file.
  def self.git_offers_a_file?(project_path : String) : Bool
    answer = IO::Memory.new
    status = Process.run("git", ["status", "--porcelain", "--untracked-files=all", "--", "."], chdir: project_path, output: answer, error: :close)
    status.success? && !answer.empty?
  end

  # Git's own answer, taken from a throwaway copy of the repository above: which files of
  # the application does it hold after an ordinary `git add`?
  def self.git_takes_a_file?(repository_path : String, project_path : String) : Bool
    copy_path = "#{repository_path}-copy"
    Process.run("cp", ["-R", repository_path, copy_path]).success?.should be_true
    application_path = Path[project_path].relative_to(repository_path).to_s
    FileUtils.rm_rf(File.join(copy_path, application_path, ".git"))
    answer = IO::Memory.new
    # `git add` ends with status 1 when a rule ignores the whole folder.
    Process.run("git", ["add", "-A", "--", application_path], chdir: copy_path, output: :close, error: :close)
    Process.run("git", ["ls-files", "-z", "--", application_path], chdir: copy_path, output: answer, error: :close).success?.should be_true
    FileUtils.rm_rf(copy_path)
    !answer.empty?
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

    git(repository_path, "init", "--quiet")
    rule.list_of_tracked_paths.each do |file_path|
      full_path = File.join(project_path, file_path)
      is_deleted = !File.exists?(full_path)
      File.write(full_path, "old\n") if is_deleted
      git(repository_path, "add", full_path)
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
  def self.words_of_git(project_path : String) : String
    words = IO::Memory.new
    Process.run("git", ["status"], chdir: project_path, output: :close, error: words).success?.should be_false
    words.to_s.strip.tap(&.should(start_with("fatal: ")))
  end

  # A second repository with an index and a rule of its own, for settings that point to it.
  def self.make_other_repository(project_path : String) : String
    other_path = File.join(File.dirname(File.dirname(File.dirname(project_path))), "other")
    Dir.mkdir(other_path)
    git(other_path, "init", "--quiet")
    File.write(File.join(other_path, "every-file"), "*\n")
    git(other_path, "add", "every-file")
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
    when "GIT_IMPLICIT_WORK_TREE"                                   then {name => "0"}
    when "GIT_NO_REPLACE_OBJECTS"                                   then {name => "1"}
    when "GIT_REPLACE_REF_BASE"                                     then {name => "refs/other/"}
    when "GIT_PREFIX", "GIT_INTERNAL_SUPER_PREFIX"                  then {name => "other/"}
    else                                                                 raise ArgumentError.new("No other repository for #{name}")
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
  def self.expected_outcome(marker : Marker, git_takes_a_file : Bool, wanted : Bool, program : GitProgram) : Outcome
    is_read = program.answers_questions? && (marker.own? || marker.readable_above?)
    return Outcome::AlreadyInARepository if is_read && (marker.own? || git_takes_a_file)
    return Outcome::Skipped unless wanted
    return Outcome::GitMissing if program.missing?
    return Outcome::RepositoryUnreadable unless is_read || marker.nowhere?

    program.works? ? Outcome::Started : Outcome::GitFailed
  end

  def self.expected_message(outcome : Outcome, repository_path : String?, project_path : String, words : String) : String
    case outcome
    in .started?                 then STARTED
    in .already_in_a_repository? then "The app is in the Git repository at #{repository_path}, so no new one was started."
    in .skipped?                 then "Skipped the Git repository (--skip-git)."
    in .repository_unreadable?
      return own_unreadable_message(project_path, words) if repository_path == project_path

      "Git could not tell whether the repository at #{repository_path} takes the app's files: #{words}. Repair that repository, or run `git init` in #{project_path} for one of its own."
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
      count.should eq(96)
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
        Process.run("git", ["rev-parse", "--verify", "HEAD"], chdir: project_path, output: :close, error: :close).success?.should be_false
        Process.run("git", ["diff", "--cached", "--quiet"], chdir: project_path).success?.should be_true
      end
    end

    it "does what the rules promise and what Git itself takes, for every repository, file rule, agent setting, wish and Git program" do
      count = 0_u16
      count_of_fixtures = 0_u8
      StartGitRepositorySpec::Marker.each do |marker|
        # A repository that Git cannot read, or that is not above the app, has no file rule.
        list_of_rules = marker.readable_above? ? StartGitRepositorySpec::Rule.values : [StartGitRepositorySpec::Rule::TakesThem]
        list_of_rules.each do |rule|
          (marker.readable_above? ? [true, false] : [true]).each do |has_agent_files|
            StartGitRepositorySpec.with_an_application do |project_path|
              count_of_fixtures += 1
              StartGitRepositorySpec.write_agent_files(project_path) if has_agent_files
              StartGitRepositorySpec.make_repository(marker, rule, project_path)
              repository_path = StartGitRepositorySpec.folder_of(marker, project_path)
              fixture = "#{marker}, #{rule}, agent files: #{has_agent_files}"
              git_takes_a_file = false
              if marker.readable_above? && repository_path
                git_takes_a_file = StartGitRepositorySpec.git_takes_a_file?(repository_path, project_path)
                git_takes_a_file.should eq(rule.takes_a_file?(has_agent_files)), fixture
              end
              is_broken = marker.own_broken? || marker.parent_broken? || marker.parent_store_deleted?
              words_of_git = is_broken ? StartGitRepositorySpec.words_of_git(project_path) : ""
              contents = StartGitRepositorySpec.contents_of(project_path)

              StartGitRepositorySpec::GitProgram.each do |program|
                {true, false}.each do |wanted|
                  command = StartGitRepositorySpec.command_for(program, project_path)
                  expected = StartGitRepositorySpec.expected_outcome(marker, git_takes_a_file, wanted, program)
                  time_limit = program.sleeps? ? 100.milliseconds : 20.seconds

                  report = AmberCLI::Git::StartGitRepository.new(project_path, wanted, command, time_limit).perform

                  situation = "#{fixture}, wanted: #{wanted}, Git #{program}: #{report}"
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
                    StartGitRepositorySpec.git_offers_a_file?(project_path).should be_true, situation
                    FileUtils.rm_rf(File.join(project_path, ".git"))
                  end
                  count += 1
                end
              end
            end
          end
        end
      end
      count_of_fixtures.should eq(37)
      count.should eq(370)
    end

    it "decides the same when a cleared setting points at another repository, and leaves that one alone" do
      count = 0_u8
      {
        {StartGitRepositorySpec::Marker::Nowhere, StartGitRepositorySpec::Rule::TakesThem},
        {StartGitRepositorySpec::Marker::Own, StartGitRepositorySpec::Rule::TakesThem},
        {StartGitRepositorySpec::Marker::Parent, StartGitRepositorySpec::Rule::TakesThem},
        {StartGitRepositorySpec::Marker::Parent, StartGitRepositorySpec::Rule::IgnoresTheFolder},
        {StartGitRepositorySpec::Marker::Parent, StartGitRepositorySpec::Rule::TracksAPresentFile},
      }.each do |marker, rule|
        StartGitRepositorySpec.with_an_application do |project_path|
          StartGitRepositorySpec.make_repository(marker, rule, project_path)
          other_path = StartGitRepositorySpec.make_other_repository(project_path)
          other_contents = StartGitRepositorySpec.contents_of(File.join(other_path, ".git"))
          repository_path = StartGitRepositorySpec.folder_of(marker, project_path)
          git_takes_a_file = marker.parent? && !repository_path.nil? && StartGitRepositorySpec.git_takes_a_file?(repository_path, project_path)
          expected = StartGitRepositorySpec.expected_outcome(marker, git_takes_a_file, true, :works)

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
      count.should eq(80)
    end

    it "agrees with Git about a file, a link and a folder that one ignore rule leaves" do
      # Each situation: the name in the app that the parent takes or tracks, how it is made, and whether the parent takes it.
      {
        {"a link to nowhere", "link", "", true},
        {"a name that Git quotes", "caf\u{e9}\nmenu.md", "text", true},
        {"a folder where the parent tracks a file", "docs", nil, false},
      }.each do |situation, name, text, is_taken|
        StartGitRepositorySpec.with_an_application do |project_path|
          parent_path = File.dirname(project_path)
          full_path = File.join(project_path, name)
          StartGitRepositorySpec.git(parent_path, "init", "--quiet")
          if text.nil?
            File.write(full_path, "text")
            StartGitRepositorySpec.git(parent_path, "add", full_path)
            File.delete(full_path)
            Dir.mkdir(full_path)
            File.write(File.join(full_path, "guide.md"), "text")
          elsif text.empty?
            File.symlink("/no/file/here", full_path)
          else
            File.write(full_path, text)
          end
          File.write(File.join(parent_path, ".gitignore"), is_taken ? "my_app/*\n!my_app/#{name[0, 3]}*\n" : "my_app/\n")
          StartGitRepositorySpec.git_takes_a_file?(parent_path, project_path).should eq(is_taken), situation

          report = AmberCLI::Git::StartGitRepository.new(project_path).perform

          report.outcome.already_in_a_repository?.should eq(is_taken), situation
          report.outcome.started?.should eq(!is_taken), situation
        end
      end
    end

    context "at the boundary: the app's folder is the repository itself, or a file stands for `.git`" do
      it "leaves the app's own repository and its history as they are" do
        StartGitRepositorySpec.with_an_application do |project_path|
          StartGitRepositorySpec.git(project_path, "init", "--quiet", "--initial-branch=kept")

          AmberCLI::Git::StartGitRepository.new(project_path).perform.outcome.already_in_a_repository?.should be_true

          File.read(File.join(project_path, ".git", "HEAD")).should eq("ref: refs/heads/kept\n")
        end
      end

      it "takes the `.git` file of a worktree or submodule for a repository" do
        StartGitRepositorySpec.with_an_application do |project_path|
          parent_path = File.dirname(project_path)
          StartGitRepositorySpec.git(parent_path, "init", "--quiet", "--separate-git-dir=#{File.join(File.dirname(File.dirname(project_path)), "store")}")
          File.file?(File.join(parent_path, ".git")).should be_true

          report = AmberCLI::Git::StartGitRepository.new(project_path).perform

          report.message.should eq("The app is in the Git repository at #{parent_path}, so no new one was started.")
        end
      end

      it "takes the nearest of two repositories around the app" do
        StartGitRepositorySpec.with_an_application do |project_path|
          parent_path = File.dirname(project_path)
          StartGitRepositorySpec.git(File.dirname(parent_path), "init", "--quiet")
          StartGitRepositorySpec.git(parent_path, "init", "--quiet")

          report = AmberCLI::Git::StartGitRepository.new(project_path).perform

          report.message.should eq("The app is in the Git repository at #{parent_path}, so no new one was started.")
        end
      end

      it "names the real folder when the app is reached through a link" do
        StartGitRepositorySpec.with_an_application do |project_path|
          link_path = File.join(File.dirname(File.dirname(File.dirname(project_path))), "link")
          File.symlink(project_path, link_path)
          StartGitRepositorySpec.git(File.dirname(project_path), "init", "--quiet")

          report = AmberCLI::Git::StartGitRepository.new(link_path).perform

          report.message.should eq("The app is in the Git repository at #{File.dirname(project_path)}, so no new one was started.")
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
          StartGitRepositorySpec.git(File.dirname(project_path), "init", "--quiet")
          Dir.mkdir(File.join(project_path, ".git"))

          report = AmberCLI::Git::StartGitRepository.new(project_path).perform

          report.outcome.repository_unreadable?.should be_true
          report.message.should eq(StartGitRepositorySpec.own_unreadable_message(project_path, "it reads a repository above instead"))
          Dir.children(File.join(project_path, ".git")).should be_empty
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
            StartGitRepositorySpec.git(parent_path, "init", "--quiet") if is_below_a_repository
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
          StartGitRepositorySpec.git(parent_path, "init", "--quiet")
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
      help.should contain("By default a new app gets its own Git repository when Git is installed")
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
          Process.run("git", ["rev-parse", "--verify", "HEAD"], chdir: project_path, output: :close, error: :close).success?.should be_false, app_type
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
          command.list_of_notes.count(StartGitRepositorySpec::STARTED).should eq(git_is_installed ? 1 : 0)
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
            StartGitRepositorySpec.git(real_path, "init", "--quiet")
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

    # The parent takes only a file that the agent setup writes last.
    {"web" => ["--no-deps"], "native" => [] of String, "game" => [] of String}.each do |app_type, options|
      {"my_app" => "a new folder", "." => "the current folder"}.each do |name, place|
        {true => "with", false => "without"}.each do |has_agent_files, description|
          it "agrees with Git about a finished #{app_type} app in #{place} #{description} agent files" do
            SpecHelper.within_temp_directory do |temp_dir|
              parent_path = File.join(File.realpath(temp_dir), "parent")
              project_path = File.join(parent_path, "my_app")
              Dir.mkdir_p(name == "." ? project_path : parent_path)
              StartGitRepositorySpec.git(parent_path, "init", "--quiet")
              File.write(File.join(parent_path, ".gitignore"), "my_app/*\n!my_app/AGENTS.md\n")
              command = RecordingNewCommand.new("new")

              Dir.cd(name == "." ? project_path : parent_path) do
                command.parse_and_execute([name, "--type=#{app_type}"] + options + (has_agent_files ? [] of String : ["--skip-agent-setup"]))
              end

              File.exists?(File.join(project_path, "AGENTS.md")).should eq(has_agent_files)
              StartGitRepositorySpec.git_takes_a_file?(parent_path, project_path).should eq(has_agent_files)
              Dir.exists?(File.join(project_path, ".git")).should eq(!has_agent_files)
              command.list_of_notes.count(StartGitRepositorySpec::STARTED).should eq(has_agent_files ? 0 : 1)
              command.list_of_notes.count("The app is in the Git repository at #{parent_path}, so no new one was started.").should eq(has_agent_files ? 1 : 0)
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
            command.list_of_notes.count("Skipped the Git repository (--skip-git).").should eq(1)
            command.list_of_notes.should_not contain(StartGitRepositorySpec::STARTED)
            command.list_of_warnings.should eq(app_type == "native" ? ["Native application generation is a preview surface in this beta."] : [] of String)
          end
        end
      end

      it "keeps quiet about Codex's limits when --skip-git meets a repository around the app" do
        SpecHelper.within_temp_directory do |temp_dir|
          StartGitRepositorySpec.git(temp_dir, "init", "--quiet")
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
