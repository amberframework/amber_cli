require "../amber_cli_spec"
require "../support/remember_every_file"

private LIST_OF_APP_TYPES = {"web", "native", "game"}

private def run_new(*list_of_arguments : String) : Nil
  RefusalRecordingNewCommand.new("new").parse_and_execute([*list_of_arguments, "--no-deps", "--skip-agent-setup"])
end

private def refusal_of(*list_of_arguments : String) : String
  expect_raises(RefusalRecordingNewCommand::Refused) { run_new(*list_of_arguments) }.message.to_s
end

describe "amber new and what its target already holds" do
  it "keeps every file of an existing folder, for each app type, with and without -y" do
    SpecHelper.within_temp_directory do |temp_dir|
      Dir.mkdir_p("blog/config")
      File.write("blog/config/routes.cr", "# mine\n")
      files_before = remember_every_file(temp_dir)

      LIST_OF_APP_TYPES.each do |app_type|
        [[] of String, ["-y"]].each do |list_of_answers|
          expect_raises(RefusalRecordingNewCommand::Refused, %(#{temp_dir}/blog already exists and is not empty: it holds "config". Nothing was changed. Choose another name or an empty folder.)) do
            RefusalRecordingNewCommand.new("new").parse_and_execute(["#{temp_dir}/blog", "--type=#{app_type}", "--no-deps", "--skip-agent-setup"] + list_of_answers)
          end
          remember_every_file(temp_dir).should eq(files_before)
        end
      end
    end
  end

  it "writes each app type into an empty folder and into one that holds only .git, a folder or a file" do
    SpecHelper.within_temp_directory do
      LIST_OF_APP_TYPES.each do |app_type|
        Dir.mkdir_p("#{app_type}_empty")
        Dir.mkdir_p("#{app_type}_cloned/.git")
        File.write("#{app_type}_cloned/.git/HEAD", "ref: refs/heads/main\n")
        Dir.mkdir_p("#{app_type}_worktree")
        File.write("#{app_type}_worktree/.git", "gitdir: ../elsewhere\n")

        run_new("#{app_type}_empty", "--type=#{app_type}")
        run_new("#{app_type}_cloned", "--type=#{app_type}")
        run_new("#{app_type}_worktree", "--type=#{app_type}")

        File.exists?("#{app_type}_empty/shard.yml").should be_true
        File.exists?("#{app_type}_cloned/shard.yml").should be_true
        File.read("#{app_type}_cloned/.git/HEAD").should eq("ref: refs/heads/main\n")
        File.exists?("#{app_type}_worktree/shard.yml").should be_true
        File.read("#{app_type}_worktree/.git").should eq("gitdir: ../elsewhere\n")
      end
    end
  end

  it "says how to go on after it stopped, and leaves .git alone" do
    AmberCLI::Commands::NewCommand.stopped_message("Minecart install failed", "/work/blog").should eq(
      "Minecart install failed; the project files were kept. Once that is solved, " \
      "delete everything in /work/blog except .git and run `amber new` again."
    )
  end

  it "takes a new relative path, and . for an empty current folder" do
    SpecHelper.within_temp_directory do
      run_new("apps/blog")
      File.exists?("apps/blog/shard.yml").should be_true

      Dir.mkdir_p("shop")
      Dir.cd("shop") { run_new(".") }
      File.exists?("shop/shard.yml").should be_true
    end
  end

  it "refuses . when the current folder holds a file" do
    SpecHelper.within_temp_directory do |temp_dir|
      Dir.mkdir_p("shop")
      File.write("shop/notes", "mine")
      files_before = remember_every_file(temp_dir)

      Dir.cd("shop") { refusal_of(".") }.should contain(%(it holds "notes"))
      remember_every_file(temp_dir).should eq(files_before)
    end
  end

  it "refuses a plain file and keeps it" do
    SpecHelper.within_temp_directory do |temp_dir|
      File.write("blog", "mine")
      files_before = remember_every_file(temp_dir)

      refusal_of("blog").should contain("blog is a file, not a folder.")
      remember_every_file(temp_dir).should eq(files_before)
    end
  end

  {% if flag?(:unix) %}
    it "follows a link to a folder, and refuses a full folder, a file or nothing behind it" do
      SpecHelper.within_temp_directory do |temp_dir|
        Dir.mkdir_p("empty")
        Dir.mkdir_p("full")
        File.write("full/notes", "mine")
        {"to_empty" => "empty", "to_full" => "full", "to_file" => "full/notes", "to_nowhere" => "missing"}
          .each { |link, target| File.symlink(target, link) }
        files_before = remember_every_file(temp_dir)

        refusal_of("to_full").should contain(%(it holds "notes"))
        refusal_of("to_file").should contain("is a file, not a folder.")
        refusal_of("to_nowhere").should contain("is a link to a place that does not exist.")
        remember_every_file(temp_dir).should eq(files_before)

        run_new("to_empty")
        File.exists?("empty/shard.yml").should be_true
        File.symlink?("to_empty").should be_true
      end
    end
  {% end %}
end
