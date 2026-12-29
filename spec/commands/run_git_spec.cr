require "../amber_cli_spec"
require "../../src/amber_cli/git/run_git"
require "../../src/amber_cli/agent/find_agent_hook_ignore_rules"

module RunGitSpec
  # A stand-in for Git that writes its process id and then waits.
  def self.stalled_git(folder_path : String) : String
    script_path = File.join(folder_path, "stalled-git")
    File.write(script_path, "#!/bin/sh\necho $$ > #{File.join(folder_path, "process-id")}\nexec sleep 60\n", perm: 0o755)
    script_path
  end

  # The operating system takes a moment to collect a program that was ended.
  def self.was_ended?(folder_path : String) : Bool
    process_id = File.read(File.join(folder_path, "process-id")).strip.to_i64
    100.times do
      return true unless Process.exists?(process_id)
      sleep 20.milliseconds
    end
    false
  end
end

describe AmberCLI::Git::RunGit do
  it "limits each Git call to 30 seconds" do
    AmberCLI::Git::RunGit::TIME_LIMIT.should eq(30.seconds)
  end

  it "clears every name that the installed Git calls local to a repository" do
    list_of_names = `git rev-parse --local-env-vars`.lines
    list_of_names.should contain("GIT_INDEX_FILE")

    (list_of_names - AmberCLI::Git::RunGit::ENVIRONMENT.keys).should be_empty
    AmberCLI::Git::RunGit::ENVIRONMENT.values.compact.should be_empty
    AmberCLI::Git::RunGit::ENVIRONMENT.has_key?("GIT_INTERNAL_SUPER_PREFIX").should be_true
  end

  it "leaves the person's own two choices about the upward search" do
    AmberCLI::Git::RunGit::ENVIRONMENT.has_key?("GIT_CEILING_DIRECTORIES").should be_false
    AmberCLI::Git::RunGit::ENVIRONMENT.has_key?("GIT_DISCOVERY_ACROSS_FILESYSTEM").should be_false
  end

  describe "#perform" do
    it "keeps what Git wrote, its words and its status, in the folder it is given" do
      SpecHelper.within_temp_directory do |temp_dir|
        speaking_git = File.join(temp_dir, "speaking-git")
        File.write(speaking_git, "#!/bin/sh\npwd -P\necho ' words ' >&2\nexit $1\n", perm: 0o755)
        folder_path = File.join(File.realpath(temp_dir), "folder")
        Dir.mkdir(folder_path)
        {"0" => AmberCLI::Git::RunGit::Ending::Worked, "1" => AmberCLI::Git::RunGit::Ending::Failed}.each do |status, ending|
          AmberCLI::Git::RunGit.new(folder_path, [status], speaking_git).perform
            .should eq(AmberCLI::Git::RunGit::Answer.new(ending, "#{folder_path}\n", "words", status.to_i32))
        end
      end
    end

    context "at the boundary: Git ends shortly before the time limit" do
      it "waits for its answer" do
        SpecHelper.within_temp_directory do |temp_dir|
          slow_git = File.join(temp_dir, "slow-git")
          File.write(slow_git, "#!/bin/sh\nsleep 1\necho late\n", perm: 0o755)

          AmberCLI::Git::RunGit.new(temp_dir, ["status"], slow_git, 20.seconds).perform.output.should eq("late\n")
        end
      end
    end

    context "just past the boundary: Git stalls, is ended by a signal, or is not there" do
      it "ends a stalled Git at the time limit" do
        SpecHelper.within_temp_directory do |temp_dir|
          answer = AmberCLI::Git::RunGit.new(temp_dir, ["status"], RunGitSpec.stalled_git(temp_dir), 2.seconds).perform

          answer.ending.worked?.should be_false
          answer.should eq(AmberCLI::Git::RunGit::Answer.new(:failed, words: "it did not finish within 2 s and was ended"))
          RunGitSpec.was_ended?(temp_dir).should be_true
        end
      end

      it "answers without a status" do
        SpecHelper.within_temp_directory do |temp_dir|
          ended_git = File.join(temp_dir, "ended-git")
          File.write(ended_git, "#!/bin/sh\nkill -9 $$\n", perm: 0o755)

          AmberCLI::Git::RunGit.new(temp_dir, ["status"], ended_git).perform.should eq(AmberCLI::Git::RunGit::Answer.new(:failed))
          AmberCLI::Git::RunGit.new(temp_dir, ["status"], File.join(temp_dir, "no-git")).perform.should eq(AmberCLI::Git::RunGit::Answer.new(:missing))
        end
      end
    end
  end
end

describe AmberCLI::Agent::FindAgentHookIgnoreRules do
  describe "#perform" do
    it "takes Git's answer about the given folder, from a rule in Git's own exclude file" do
      SpecHelper.within_temp_directory do |temp_dir|
        project_path = File.join(temp_dir, "my_app")
        Dir.mkdir(project_path)
        Process.run("git", ["init", "--quiet"], chdir: project_path).success?.should be_true
        File.write(File.join(project_path, ".git", "info", "exclude"), "*.json\n")

        AmberCLI::Agent::FindAgentHookIgnoreRules.new(project_path).perform.map(&.matching_line)
          .should eq([".git/info/exclude:1:*.json", ".git/info/exclude:1:*.json"])
      end
    end

    context "at the boundary: Git says that no rule matches" do
      it "takes that answer too, and reads the files alone only without one" do
        SpecHelper.within_temp_directory do |temp_dir|
          File.write(File.join(temp_dir, ".gitignore"), ".codex/\n")
          {"1" => 0, "128" => 1}.each do |status, count_of_rules|
            git_command = File.join(temp_dir, "git-#{status}")
            File.write(git_command, "#!/bin/sh\nexit #{status}\n", perm: 0o755)

            AmberCLI::Agent::FindAgentHookIgnoreRules.new(temp_dir, git_command).perform.size.should eq(count_of_rules)
          end
        end
      end
    end

    context "just past the boundary: Git is still running at the time limit" do
      it "ends Git and reads the project's own ignore files" do
        SpecHelper.within_temp_directory do |temp_dir|
          File.write(File.join(temp_dir, ".gitignore"), ".codex/\n")
          started_at = Time.instant

          list_of_settings = AmberCLI::Agent::FindAgentHookIgnoreRules.new(temp_dir, RunGitSpec.stalled_git(temp_dir), 2.seconds).perform

          (Time.instant - started_at < 2.seconds).should be_false
          (Time.instant - started_at < 20.seconds).should be_true
          list_of_settings.should eq([AmberCLI::Agent::IgnoredAgentHookSetting.new(".codex/hooks.json", ".gitignore:1:.codex/")])
          RunGitSpec.was_ended?(temp_dir).should be_true
        end
      end
    end
  end
end
