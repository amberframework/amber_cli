require "../amber_cli_spec"
require "../../src/amber_cli/generators/new_app_folder"

private alias NewAppFolder = AmberCLI::Generators::NewAppFolder
private alias Finding = AmberCLI::Generators::NewAppFolder::Finding

private ADVICE = "Nothing was changed. Choose another name or an empty folder."

# The entry `.git`, names one step beside it, and ordinary ones.
private LIST_OF_ENTRIES = [".git", ".github", ".gitignore", ".gi", "git", "shard.yml"]

describe NewAppFolder do
  describe ".problem_with" do
    it "lets a new app into 3 of the 68 targets, and names the reason for each other one" do
      list_of_findings = (0..LIST_OF_ENTRIES.size).flat_map do |size|
        LIST_OF_ENTRIES.combinations(size).map { |list_of_entries| Finding.new(:folder, list_of_entries) }
      end
      {NewAppFolder::Kind::Nothing, NewAppFolder::Kind::OtherFile, NewAppFolder::Kind::BrokenLink, NewAppFolder::Kind::Unreadable}
        .each { |kind| list_of_findings << Finding.new(kind) }
      list_of_findings.size.should eq(68)

      list_of_free_findings, list_of_refused_findings = list_of_findings.partition do |finding|
        NewAppFolder.problem_with("/work/blog", finding).nil?
      end

      list_of_free_findings.should eq([Finding.new(:folder), Finding.new(:folder, [".git"]), Finding.new(:nothing)])
      list_of_refused_findings.each do |finding|
        problem = NewAppFolder.problem_with("/work/blog", finding).to_s
        problem.should start_with("/work/blog ")
        problem.should end_with(ADVICE)
        problem.lines.size.should eq(1)
      end
    end

    it "words each reason" do
      {
        Finding.new(:folder, ["src", ".git", "config"]) => %(already exists and is not empty: it holds "config"),
        Finding.new(:folder, ["two\nlines"])            => %(already exists and is not empty: it holds "two\\nlines"),
        Finding.new(:other_file)                        => "is a file, not a folder",
        Finding.new(:broken_link)                       => "is a link to a place that does not exist",
        Finding.new(:unreadable)                        => "cannot be read",
      }.each do |finding, reason|
        NewAppFolder.problem_with("/work/blog", finding).should eq("/work/blog #{reason}. #{ADVICE}")
      end
    end
  end

  describe ".look_at" do
    it "tells a missing path, a file, an empty folder and a full one apart" do
      SpecHelper.within_temp_directory do |temp_dir|
        Dir.mkdir_p("empty")
        Dir.mkdir_p("full/.git")
        File.write("full/.hidden", "")
        File.write("notes", "mine")

        NewAppFolder.look_at(File.join(temp_dir, "missing")).should eq(Finding.new(:nothing))
        NewAppFolder.look_at(File.join(temp_dir, "notes")).should eq(Finding.new(:other_file))
        NewAppFolder.look_at(File.join(temp_dir, "empty")).should eq(Finding.new(:folder))
        full = NewAppFolder.look_at(File.join(temp_dir, "full"))
        {full.kind, full.list_of_entries.sort}.should eq({NewAppFolder::Kind::Folder, [".git", ".hidden"]})
      end
    end

    {% if flag?(:unix) %}
      it "follows a link, and tells one to nowhere and one to itself" do
        SpecHelper.within_temp_directory do
          Dir.mkdir_p("full")
          File.write("full/notes", "mine")
          File.symlink("full", "to_folder")
          File.symlink("full/notes", "to_file")
          File.symlink("missing", "to_nowhere")
          File.symlink("to_itself", "to_itself")

          NewAppFolder.look_at("to_folder").should eq(Finding.new(:folder, ["notes"]))
          NewAppFolder.look_at("to_file").should eq(Finding.new(:other_file))
          NewAppFolder.look_at("to_nowhere").should eq(Finding.new(:broken_link))
          NewAppFolder.look_at("to_itself").should eq(Finding.new(:unreadable))
        end
      end

      it "calls a folder whose entries it may not list unreadable" do
        pending!("root may list every folder") if LibC.getuid == 0
        SpecHelper.within_temp_directory do
          Dir.mkdir("closed", 0o300)
          NewAppFolder.look_at("closed").should eq(Finding.new(:unreadable))
        ensure
          File.chmod("closed", 0o700)
        end
      end
    {% end %}
  end
end
