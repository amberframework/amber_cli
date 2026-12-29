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

  # The agent setup has its own examples, and needs `amber-lsp`.
  private def setup_project_agent_loop(project_path : String) : Nil
  end
end

module StartGitRepositorySpec
  alias StartGitRepository = AmberCLI::Git::StartGitRepository
  alias Outcome = AmberCLI::Git::StartGitRepository::Outcome
  alias Place = AmberCLI::Git::StartGitRepository::Place
  alias Inclusion = AmberCLI::Git::StartGitRepository::Inclusion
  alias Ending = AmberCLI::Git::StartGitRepository::Ending

  STARTED           = "Started a Git repository. Nothing is committed yet."
  CODEX_WITHOUT_GIT = "Without Git, Codex runs Amber's checks only when you start it in the app's own folder, and `codex exec` also needs `--skip-git-repo-check`. `git init` lifts both limits."

  # Where a real repository is, seen from the application's folder.
  enum Repository
    OwnFolder
    Parent
    Grandparent
    Nowhere
  end

  # What the repository's `.gitignore` says about the application.
  enum Rule
    None
    TheFolder
    EveryFile
    EveryFileButOne

    def text : String
      case self
      in .none?               then ""
      in .the_folder?         then "my_app/\n"
      in .every_file?         then "**/my_app/*\n"
      in .every_file_but_one? then "**/my_app/*\n!**/my_app/shard.yml\n"
      end
    end

    def takes_a_file? : Bool
      none? || every_file_but_one?
    end
  end

  enum GitProgram
    Works
    Missing
    Fails
    FailsAtInit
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

  def self.folder_of(repository : Repository, project_path : String) : String?
    case repository
    in .own_folder?  then project_path
    in .parent?      then File.dirname(project_path)
    in .grandparent? then File.dirname(File.dirname(project_path))
    in .nowhere?     then nil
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
    end
  end

  # The promise in plain words, for a real repository and a real Git program.
  def self.expected_outcome(repository : Repository, rule : Rule, wanted : Bool, program : GitProgram) : Outcome
    is_above = repository.parent? || repository.grandparent?
    can_read = program.works? || program.fails_at_init?
    return Outcome::AlreadyInARepository if repository.own_folder? || (is_above && can_read && rule.takes_a_file?)
    return Outcome::Skipped unless wanted
    return Outcome::GitMissing if program.missing?
    return Outcome::RepositoryUnreadable if is_above && program.fails?

    program.works? ? Outcome::Started : Outcome::GitFailed
  end

  def self.expected_message(outcome : Outcome, repository_path : String?, project_path : String) : String
    case outcome
    in .started?                 then STARTED
    in .already_in_a_repository? then "The app is in the Git repository at #{repository_path}, so no new one was started."
    in .skipped?                 then "Skipped the Git repository (--skip-git)."
    in .repository_unreadable?   then "Git could not tell whether the repository at #{repository_path} takes the app's files: fatal: disk is full. Repair that repository, or run `git init` in #{project_path} for one of its own."
    in .git_missing?             then missing_message(repository_path, project_path)
    in .git_failed?              then "Git could not start a repository: fatal: disk is full. Run `git init` in #{project_path}."
    end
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

              keeps_one = place.own_folder? || (place.above? && inclusion.taken?)
              (outcome == StartGitRepositorySpec::Outcome::AlreadyInARepository).should eq(keeps_one), "rules 1 and 2: #{situation}"
              next if keeps_one

              (outcome == StartGitRepositorySpec::Outcome::Skipped).should eq(!wanted), "rule 3: #{situation}"
              next unless wanted

              if place.above? && inclusion.git_missing?
                outcome.should eq(StartGitRepositorySpec::Outcome::GitMissing), "rule 4: #{situation}"
              elsif place.above? && inclusion.unreadable?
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

    it "does what the rules promise with real Git, wherever a repository is and whatever it ignores" do
      count = 0_u8
      StartGitRepositorySpec::Repository.each do |repository|
        StartGitRepositorySpec::Rule.each do |rule|
          {true, false}.each do |wanted|
            StartGitRepositorySpec::GitProgram.each do |program|
              StartGitRepositorySpec.with_an_application do |project_path|
                repository_path = StartGitRepositorySpec.folder_of(repository, project_path)
                if repository_path
                  StartGitRepositorySpec.git(repository_path, "init", "--quiet")
                  File.write(File.join(repository_path, ".gitignore"), rule.text)
                end
                command = StartGitRepositorySpec.command_for(program, project_path)
                expected = StartGitRepositorySpec.expected_outcome(repository, rule, wanted, program)

                report = AmberCLI::Git::StartGitRepository.new(project_path, wanted, command).perform

                situation = "#{repository}, #{rule}, wanted: #{wanted}, Git #{program}: #{report}"
                report.outcome.should eq(expected), situation
                report.message.should eq(StartGitRepositorySpec.expected_message(expected, repository_path, project_path))
                Dir.exists?(File.join(project_path, ".git")).should eq(expected.started? || repository.own_folder?), situation
                if expected.started? || expected.already_in_a_repository?
                  StartGitRepositorySpec.git_offers_a_file?(project_path).should be_true, situation
                end
                report.has_a_git_folder?.should eq(!StartGitRepositorySpec.repository_git_finds(project_path).nil?), situation
                File.read(File.join(project_path, "shard.yml")).should eq("name: my_app\n")
                File.read(File.join(project_path, "src", "my_app.cr")).should eq("puts 1\n")
                count += 1
              end
            end
          end
        end
      end
      count.should eq(128)
    end

    it "keeps a repository that tracks the app's files, even when a later rule ignores new ones" do
      StartGitRepositorySpec.with_an_application do |project_path|
        parent_path = File.dirname(project_path)
        StartGitRepositorySpec.git(parent_path, "init", "--quiet")
        StartGitRepositorySpec.git(parent_path, "add", "my_app/shard.yml")
        File.write(File.join(parent_path, ".gitignore"), "my_app/\n")

        AmberCLI::Git::StartGitRepository.new(project_path).perform.outcome.already_in_a_repository?.should be_true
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

      it "starts the app's own repository when a Git hook's settings name another one" do
        StartGitRepositorySpec.with_an_application do |project_path|
          other_path = File.join(File.dirname(project_path), "other")
          Dir.mkdir(other_path)
          parent_path = File.dirname(project_path)
          StartGitRepositorySpec.git(parent_path, "init", "--quiet")
          File.write(File.join(parent_path, ".gitignore"), "my_app/\n")
          begin
            ENV["GIT_DIR"] = File.join(other_path, ".git")
            ENV["GIT_WORK_TREE"] = other_path
            AmberCLI::Git::StartGitRepository.new(project_path).perform.outcome.started?.should be_true
          ensure
            ENV.delete("GIT_DIR")
            ENV.delete("GIT_WORK_TREE")
          end

          StartGitRepositorySpec.repository_git_finds(project_path).should eq(project_path)
          Dir.exists?(File.join(other_path, ".git")).should be_false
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

      it "starts nothing below a repository whose store is gone, and repeats Git's words" do
        StartGitRepositorySpec.with_an_application do |project_path|
          parent_path = File.dirname(project_path)
          File.write(File.join(parent_path, ".git"), "gitdir: /no/store/here\n")
          words = IO::Memory.new
          Process.run("git", ["status"], chdir: project_path, output: :close, error: words).success?.should be_false

          report = AmberCLI::Git::StartGitRepository.new(project_path).perform

          report.outcome.repository_unreadable?.should be_true
          report.message.should eq("Git could not tell whether the repository at #{parent_path} takes the app's files: #{words.to_s.strip}. Repair that repository, or run `git init` in #{project_path} for one of its own.")
          # Git 2.41 names the missing store here, newer ones the file that points to it.
          words.to_s.should start_with("fatal: ")
          Dir.exists?(File.join(project_path, ".git")).should be_false
        end
      end
    end

    context "at the boundary: the time limit of one call of Git" do
      it "is 30 seconds" do
        AmberCLI::Git::StartGitRepository::TIME_LIMIT.should eq(30.seconds)
      end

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
      "a new repository"                          => {true, false, [] of String, [] of String},
      "--skip-git"                                => {true, false, ["--skip-git"], ["codex"]},
      "no Git"                                    => {false, false, [] of String, ["missing", "codex"]},
      "no Git and --skip-git"                     => {false, false, ["--skip-git"], ["codex"]},
      "--skip-git below a repository"             => {true, true, ["--skip-git"], [] of String},
      "no Git below a repository"                 => {false, true, [] of String, ["missing below"]},
      "--skip-git and --skip-agent-setup"         => {true, false, ["--skip-git", "--skip-agent-setup"], [] of String},
      "no Git and --skip-agent-setup"             => {false, false, ["--skip-agent-setup"], ["missing"]},
      "no Git, --skip-git and --skip-agent-setup" => {false, false, ["--skip-git", "--skip-agent-setup"], [] of String},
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
            when "codex"   then StartGitRepositorySpec::CODEX_WITHOUT_GIT
            when "missing" then StartGitRepositorySpec.missing_message(nil, project_path)
            else                StartGitRepositorySpec.missing_message(real_path, project_path)
            end
          end)
        end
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
