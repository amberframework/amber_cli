require "../amber_cli_spec"
require "../../src/amber_cli/generators/choose_next_migration_version"

private GENERATED_AT = Time.utc(2026, 1, 2, 3, 4, 5, nanosecond: 999_000_000)

private def with_migrations_directory(list_of_file_names : Array(String), &)
  directory = File.join(Dir.tempdir, "amber_migration_version_spec_#{Random::Secure.hex(6)}")
  Dir.mkdir_p(directory)
  list_of_file_names.each { |file_name| File.write(File.join(directory, file_name), "-- +micrate Up\n") }
  yield directory
ensure
  FileUtils.rm_rf(directory) if directory
end

private def next_version(list_of_file_names : Array(String), generated_at : Time = GENERATED_AT) : String
  with_migrations_directory(list_of_file_names) do |directory|
    return AmberCLI::Generators::ChooseNextMigrationVersion.new(directory, generated_at).perform
  end
  raise "unreachable"
end

describe AmberCLI::Generators::ChooseNextMigrationVersion do
  describe "#perform" do
    it "writes the 14-digit second the time names, without milliseconds" do
      next_version([] of String).should eq("20260102030405")
    end

    it "writes the second in UTC" do
      next_version([] of String, Time.local(2026, 1, 2, 5, 4, 5, location: Time::Location.fixed(2 * 3600))).should eq("20260102030405")
    end

    it "writes the second the time names when the directory does not exist" do
      directory = File.join(Dir.tempdir, "amber_missing_#{Random::Secure.hex(6)}")
      AmberCLI::Generators::ChooseNextMigrationVersion.new(directory, GENERATED_AT).perform.should eq("20260102030405")
    end

    context "at the boundary: a 14-digit migration already names this second" do
      it "takes the next second" do
        next_version(["20260102030405_create_posts.sql"]).should eq("20260102030406")
      end
    end

    context "at the boundary: a 17-digit migration already names this second" do
      it "takes the next second" do
        next_version(["20260102030405999_create_posts.sql"]).should eq("20260102030406")
      end
    end

    context "just past the boundary: the latest migration names the second before" do
      it "takes the second the time names" do
        version = next_version(["20260102030404_create_posts.sql", "20260102030404999_create_tags.sql"])
        version.should_not eq("20260102030406")
        version.should eq("20260102030405")
      end
    end

    context "when several migrations were generated within this second and after it" do
      it "takes the second after the latest one, carrying into the next day and year" do
        next_version(["20260102030405_a.sql", "20260102030406_b.sql"]).should eq("20260102030407")
        next_version(["20261231235959_a.sql"], Time.utc(2026, 12, 31, 23, 59, 59)).should eq("20270101000000")
      end
    end

    context "at the boundary: the latest migration names 99991231235958" do
      it "takes 99991231235959, the latest second a version can name" do
        next_version(["99991231235958_create_posts.sql"]).should eq("99991231235959")
      end
    end

    context "just past the boundary: the latest migration names 99991231235959" do
      it "raises NoLaterVersionError naming the migration" do
        ["99991231235959_create_posts.sql", "99991231235959999_create_posts.sql"].each do |file_name|
          error = expect_raises(AmberCLI::Generators::ChooseNextMigrationVersion::NoLaterVersionError) do
            next_version([file_name])
          end
          error.message.to_s.should eq("No 14-digit migration version is later than 99991231235959, which " \
                                       "#{file_name} already names. Rename that migration to the " \
                                       "second it was written, then generate again")
        end
      end
    end

    context "at the boundary: 14-digit and 17-digit versions naming a later second" do
      it "reads each" do
        next_version(["20270102030405_create_posts.sql"]).should eq("20270102030406")
        next_version(["20270102030405123_create_posts.sql"]).should eq("20270102030406")
      end
    end

    context "just past the boundary: versions of 13, 15, 16 and 18 digits" do
      it "passes each over" do
        ["2027010203040", "202701020304051", "2027010203040512", "202701020304051234"].each do |written_version|
          version = next_version(["#{written_version}_create_posts.sql"])
          version.should_not eq("20270102030406")
          version.should eq("20260102030405")
        end
      end
    end

    context "when a file name is not a timestamp version" do
      it "passes it over" do
        next_version(["001_init.sql", "99999999999999_not_a_date.sql", "20260102030405_note.txt"]).should eq("20260102030405")
      end
    end
  end
end
