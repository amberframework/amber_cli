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

  STARTED = "Started a Git repository. Nothing is committed yet."

  # Where the nearest `.git` is, seen from the application's folder.
  enum Place
    OwnFolder
    Parent
    Grandparent
    Nowhere
  end

  enum GitProgram
    Works
    Missing
    Fails
  end

  # A folder three deep, `grandparent/parent/my_app`, away from any repository.
  def self.with_an_application(& : String ->) : Nil
    SpecHelper.within_temp_directory do |temp_dir|
      project_path = File.join(File.realpath(temp_dir), "grandparent", "parent", "my_app")
      Dir.mkdir_p(project_path)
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

  def self.folder_at(place : Place, project_path : String) : String?
    case place
    in .own_folder?  then project_path
    in .parent?      then File.dirname(project_path)
    in .grandparent? then File.dirname(File.dirname(project_path))
    in .nowhere?     then nil
    end
  end

  def self.command_for(program : GitProgram, project_path : String) : String
    case program
    in .works?   then "git"
    in .missing? then File.join(File.dirname(File.dirname(File.dirname(project_path))), "no-git-here")
    in .fails?
      script_path = File.join(File.dirname(File.dirname(File.dirname(project_path))), "failing-git")
      File.write(script_path, "#!/bin/sh\necho 'fatal: disk is full' >&2\nexit 128\n", perm: 0o755)
      script_path
    end
  end

  # The rule in plain words: a repository around the app that takes its files is
  # kept; otherwise a new one starts if it is wanted, or the report says why not.
  def self.expected_outcome(place : Place, ignored : Bool, wanted : Bool, program : GitProgram) : Outcome
    around_the_app = place.parent? || place.grandparent?
    return Outcome::AlreadyInARepository if place.own_folder?
    return Outcome::AlreadyInARepository if around_the_app && !(ignored && program.works?)
    return Outcome::Skipped unless wanted

    case program
    in .works?   then Outcome::Started
    in .missing? then Outcome::GitMissing
    in .fails?   then Outcome::GitFailed
    end
  end
end

describe AmberCLI::Git::StartGitRepository do
  describe "#perform" do
    it "starts a repository without a commit in an app outside any repository" do
      StartGitRepositorySpec.with_an_application do |project_path|
        File.write(File.join(project_path, "shard.yml"), "name: my_app\n")

        report = AmberCLI::Git::StartGitRepository.new(project_path).perform

        report.outcome.should eq(AmberCLI::Git::StartGitRepository::Outcome::Started)
        report.message.should eq(StartGitRepositorySpec::STARTED)
        StartGitRepositorySpec.repository_git_finds(project_path).should eq(project_path)
        Process.run("git", ["rev-parse", "--verify", "HEAD"], chdir: project_path, output: :close, error: :close).success?.should be_false
        Process.run("git", ["diff", "--cached", "--quiet"], chdir: project_path).success?.should be_true
      end
    end

    it "answers every combination of repository place, ignore rule, wish and Git program" do
      count = 0_u8
      StartGitRepositorySpec::Place.each do |place|
        [false, true].each do |ignored|
          {true, false}.each do |wanted|
            StartGitRepositorySpec::GitProgram.each do |program|
              StartGitRepositorySpec.with_an_application do |project_path|
                repository_path = StartGitRepositorySpec.folder_at(place, project_path)
                if repository_path
                  StartGitRepositorySpec.git(repository_path, "init", "--quiet")
                  File.write(File.join(repository_path, ".gitignore"), "my_app/\n") if ignored
                end
                command = StartGitRepositorySpec.command_for(program, project_path)
                expected = StartGitRepositorySpec.expected_outcome(place, ignored, wanted, program)

                report = AmberCLI::Git::StartGitRepository.new(project_path, wanted, command).perform

                report.outcome.should eq(expected), "#{place}, ignored: #{ignored}, wanted: #{wanted}, Git #{program}: #{report}"
                report.message.should eq(case expected
                in .started?                 then StartGitRepositorySpec::STARTED
                in .already_in_a_repository? then "The app is in the Git repository at #{repository_path}, so no new one was started."
                in .skipped?                 then "Skipped the Git repository (--skip-git)."
                in .git_missing?             then "Git was not found, so the app has no repository. Install Git, then run `git init` in #{project_path}."
                in .git_failed?              then "Git could not start a repository: fatal: disk is full. Run `git init` in #{project_path}."
                end)
                own_repository = expected.started? || place.own_folder?
                Dir.exists?(File.join(project_path, ".git")).should eq(own_repository)
                count += 1
              end
            end
          end
        end
      end
      count.should eq(48)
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
          report.message.should start_with("Git could not be run: ")
          report.message.should end_with("Run `git init` in #{project_path}.")
          Dir.exists?(File.join(project_path, ".git")).should be_false
        end
      end
    end
  end
end

describe AmberCLI::Git::StartGitRepository::Outcome do
  describe "#in_a_repository?" do
    it "is true for a repository that was started" do
      AmberCLI::Git::StartGitRepository::Outcome::Started.in_a_repository?.should be_true
    end

    context "at the boundary: a repository that was there before" do
      it "is true" do
        AmberCLI::Git::StartGitRepository::Outcome::AlreadyInARepository.in_a_repository?.should be_true
      end
    end

    context "just past the boundary: none was started" do
      it "is false, whatever the reason" do
        AmberCLI::Git::StartGitRepository::Outcome::Skipped.in_a_repository?.should_not be_true
        AmberCLI::Git::StartGitRepository::Outcome::GitMissing.in_a_repository?.should_not be_true
        AmberCLI::Git::StartGitRepository::Outcome::GitFailed.in_a_repository?.should_not be_true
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
        command.should_skip_git.should be_false

        command.option_parser.parse(["--skip-git"])

        command.should_skip_git.should be_true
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

    {
      "a repository"          => {true, [] of String, 0},
      "--skip-git"            => {true, ["--skip-git"], 1},
      "no Git"                => {false, [] of String, 1},
      "no Git and --skip-git" => {false, ["--skip-git"], 1},
    }.each do |situation, (git_is_installed, options, count)|
      [false, true].each do |without_agent_setup|
        expected_count = without_agent_setup ? 0 : count
        it "tells of Codex's limits #{expected_count} times with #{situation}#{" and --skip-agent-setup" if without_agent_setup}" do
          SpecHelper.within_temp_directory do |temp_dir|
            command = RecordingNewCommand.new("new")
            usual_path = ENV["PATH"]
            begin
              ENV["PATH"] = temp_dir unless git_is_installed
              options += ["--skip-agent-setup"] if without_agent_setup
              command.parse_and_execute([File.join(temp_dir, "my_app"), "--type=web", "--no-deps"] + options)
            ensure
              ENV["PATH"] = usual_path
            end

            command.list_of_warnings.count("Without Git, Codex runs Amber's checks only when you start it in the app's own folder, and `codex exec` also needs `--skip-git-repo-check`. `git init` lifts both limits.").should eq(expected_count)
          end
        end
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
