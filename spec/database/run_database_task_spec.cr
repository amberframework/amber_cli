require "../spec_helper"

private CREATE_POSTS_MIGRATION = <<-SQL
  -- +micrate Up
  CREATE TABLE posts (id INTEGER NOT NULL PRIMARY KEY, title VARCHAR);

  -- +micrate Down
  DROP TABLE IF EXISTS posts;
  SQL

private CREATE_COMMENTS_MIGRATION = <<-SQL
  -- +micrate Up
  -- +micrate StatementBegin
  CREATE TABLE comments (id INTEGER NOT NULL PRIMARY KEY, body TEXT);
  -- +micrate StatementEnd
  INSERT INTO comments (id, body) VALUES (1, 'first; with a semicolon');

  -- +micrate Down
  DROP TABLE IF EXISTS comments;
  SQL

private REPLACE_WITH_DELETE_TRIGGER_MIGRATION = <<-SQL
  -- +micrate Up
  CREATE TABLE codes (code UNIQUE);
  -- +micrate StatementBegin
  CREATE TRIGGER restore_code AFTER DELETE ON codes BEGIN INSERT INTO codes VALUES (old.code); END;
  -- +micrate StatementEnd
  PRAGMA recursive_triggers = ON;
  INSERT INTO codes VALUES (1);
  INSERT OR REPLACE INTO codes VALUES (1);

  -- +micrate Down
  DROP TABLE codes;
  SQL

# The table Micrate (amberframework/micrate 56afd560) creates on SQLite, and
# the rows it writes: `src/micrate/db/sqlite3.cr`.
private MICRATE_SQLITE_TABLE = <<-SQL
  CREATE TABLE micrate_db_version (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    version_id INTEGER NOT NULL,
    is_applied INTEGER NOT NULL,
    tstamp TIMESTAMP
  );
  SQL

private POSTS_VERSION    = 20240101120000_i64
private COMMENTS_VERSION = 20240102120000_i64

private def with_migrations_directory(&)
  root = File.join(Dir.tempdir, "amber_db_spec_#{Random::Secure.hex(6)}")
  migrations_directory = File.join(root, "db", "migrations")
  Dir.mkdir_p(migrations_directory)
  File.write(File.join(migrations_directory, "#{POSTS_VERSION}_create_posts.sql"), CREATE_POSTS_MIGRATION)
  File.write(File.join(migrations_directory, "#{COMMENTS_VERSION}_create_comments.sql"), CREATE_COMMENTS_MIGRATION)
  yield root, migrations_directory, "sqlite3:#{File.join(root, "db", "app_development.db")}"
ensure
  FileUtils.rm_rf(root) if root
end

# A project whose posts migration carries *posts_version* and whose comments
# migration carries *comments_version* (none when nil).
private def with_mixed_length_migrations(posts_version : String, comments_version : String?, &)
  root = File.join(Dir.tempdir, "amber_db_spec_#{Random::Secure.hex(6)}")
  migrations_directory = File.join(root, "db", "migrations")
  Dir.mkdir_p(migrations_directory)
  File.write(File.join(migrations_directory, "#{posts_version}_create_posts.sql"), CREATE_POSTS_MIGRATION)
  if comments_version
    File.write(File.join(migrations_directory, "#{comments_version}_create_comments.sql"), CREATE_COMMENTS_MIGRATION)
  end
  yield migrations_directory, "sqlite3:#{File.join(root, "db", "app_development.db")}"
ensure
  FileUtils.rm_rf(root) if root
end

private def run_database_task(action : String, database_url : String, migrations_directory : String,
                              environment : String = "development") : String
  output = IO::Memory.new
  AmberCLI::Database::RunDatabaseTask.new(action, database_url, environment, migrations_directory, output).perform
  output.to_s
end

private def list_of_tables(database_url : String) : Array(String)
  DB.open(database_url) do |database|
    database.query_all("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY name", as: String)
  end
end

private def micrate_rows(database_url : String) : Array({Int64, Int64})
  DB.open(database_url) do |database|
    database.query_all("SELECT version_id, is_applied FROM micrate_db_version ORDER BY id", as: {Int64, Int64})
  end
end

describe AmberCLI::Database::RunDatabaseTask do
  describe ".version_with_milliseconds" do
    it "reads a 14-digit version as its second with 000 milliseconds" do
      AmberCLI::Database::RunDatabaseTask.version_with_milliseconds(20220906195432_i64).should eq(20220906195432000_i64)
    end

    it "keeps a 17-digit version as written" do
      AmberCLI::Database::RunDatabaseTask.version_with_milliseconds(20220907021800909_i64).should eq(20220907021800909_i64)
    end

    context "at the boundary: the smallest and largest 14-digit versions" do
      it "adds 000 milliseconds" do
        AmberCLI::Database::RunDatabaseTask.version_with_milliseconds(10_000_000_000_000_i64).should eq(10_000_000_000_000_000_i64)
        AmberCLI::Database::RunDatabaseTask.version_with_milliseconds(99_999_999_999_999_i64).should eq(99_999_999_999_999_000_i64)
      end
    end

    context "just past the boundary: 13 and 15 digits" do
      it "keeps the version as written" do
        AmberCLI::Database::RunDatabaseTask.version_with_milliseconds(9_999_999_999_999_i64).should_not eq(9_999_999_999_999_000_i64)
        AmberCLI::Database::RunDatabaseTask.version_with_milliseconds(9_999_999_999_999_i64).should eq(9_999_999_999_999_i64)
        AmberCLI::Database::RunDatabaseTask.version_with_milliseconds(100_000_000_000_000_i64).should eq(100_000_000_000_000_i64)
      end
    end

    context "just past the boundary: a negative version whose text is 14 characters" do
      it "keeps it as written instead of reading it as 14 digits" do
        AmberCLI::Database::RunDatabaseTask.version_with_milliseconds(-2022090619543_i64).should_not eq(-2022090619543000_i64)
        AmberCLI::Database::RunDatabaseTask.version_with_milliseconds(-2022090619543_i64).should eq(-2022090619543_i64)
      end
    end
  end

  describe ".handles?" do
    it "runs the migration and maintenance actions" do
      %w[create drop migrate rollback redo status version].each do |action|
        AmberCLI::Database::RunDatabaseTask.handles?(action).should be_true
      end
    end

    it "leaves seed, connect, and unknown actions to the command" do
      %w[seed connect upgrade].each do |action|
        AmberCLI::Database::RunDatabaseTask.handles?(action).should be_false
      end
    end
  end

  describe "the SQLite engine" do
    it "is the C library, with Grant's own engine left out of the CLI" do
      Grant::SQLite3::Engine.libsqlite3_compiled_in?.should be_true
      Grant::SQLite3::Engine.grant_engine_compiled_in?.should be_false
      Grant.settings.sqlite_engine.should eq(:libsqlite3)
    end

    # Grant's engine commits this duplicate (crimson-knight/grant#352).
    it "refuses a migration whose INSERT OR REPLACE would store a duplicate" do
      with_migrations_directory do |_root, migrations_directory, database_url|
        run_database_task("migrate", database_url, migrations_directory)
        File.write(File.join(migrations_directory, "20240103120000_replace_codes.sql"), REPLACE_WITH_DELETE_TRIGGER_MIGRATION)

        expect_raises(Exception, "UNIQUE constraint failed: codes.code") do
          run_database_task("migrate", database_url, migrations_directory)
        end

        run_database_task("version", database_url, migrations_directory).strip.should eq(COMMENTS_VERSION.to_s)
        DB.open(database_url) { |database| database.scalar("PRAGMA integrity_check").should eq("ok") }
      end
    end
  end

  describe "#perform" do
    it "raises for an unknown action" do
      expect_raises(AmberCLI::Database::UnknownDatabaseActionError, "Unknown command: upgrade") do
        AmberCLI::Database::RunDatabaseTask.new("upgrade", "sqlite3:./db/never.db", "development").perform
      end
    end

    it "creates and drops a SQLite database file" do
      with_migrations_directory do |root, migrations_directory, database_url|
        path = File.join(root, "db", "app_development.db")

        run_database_task("create", database_url, migrations_directory).should contain("Created database")
        File.exists?(path).should be_true
        run_database_task("create", database_url, migrations_directory).should contain("already exists")

        run_database_task("drop", database_url, migrations_directory).should contain("Dropped database")
        File.exists?(path).should be_false
      end
    end

    it "refuses to drop a production database" do
      with_migrations_directory do |root, migrations_directory, database_url|
        run_database_task("create", database_url, migrations_directory, "production")

        expect_raises(Grant::Schema::ProtectedEnvironmentError) do
          run_database_task("drop", database_url, migrations_directory, "production")
        end
        File.exists?(File.join(root, "db", "app_development.db")).should be_true
      end
    end

    it "lists 14-digit and 17-digit migrations in status by the moment they name" do
      root = File.join(Dir.tempdir, "amber_db_spec_#{Random::Secure.hex(6)}")
      migrations_directory = File.join(root, "db", "migrations")
      Dir.mkdir_p(migrations_directory)
      begin
        File.write(File.join(migrations_directory, "20220908000000_create_comments.sql"), CREATE_COMMENTS_MIGRATION)
        File.write(File.join(migrations_directory, "20220907021800909_create_posts.sql"), CREATE_POSTS_MIGRATION)
        database_url = "sqlite3:#{File.join(root, "db", "app_development.db")}"

        status = run_database_task("status", database_url, migrations_directory)

        status.lines.select(&.starts_with?("Pending")).should eq([
          "Pending                  -- 20220907021800909_create_posts.sql",
          "Pending                  -- 20220908000000_create_comments.sql",
        ])
      ensure
        FileUtils.rm_rf(root)
      end
    end

    it "migrates, reports status and version, rolls back, and redoes Micrate .sql files" do
      with_migrations_directory do |_root, migrations_directory, database_url|
        status = run_database_task("status", database_url, migrations_directory)
        status.should contain(AmberCLI::Database::RunDatabaseTask::STATUS_HEADER)
        status.should contain("Pending                  -- #{POSTS_VERSION}_create_posts.sql")

        run_database_task("migrate", database_url, migrations_directory)
        list_of_tables(database_url).should contain("comments")
        DB.open(database_url) { |database| database.scalar("SELECT body FROM comments").should eq("first; with a semicolon") }
        run_database_task("version", database_url, migrations_directory).strip.should eq(COMMENTS_VERSION.to_s)
        run_database_task("migrate", database_url, migrations_directory).should contain("No migrations to run")

        status = run_database_task("status", database_url, migrations_directory)
        status.should_not contain("Pending")
        status.should contain("-- #{COMMENTS_VERSION}_create_comments.sql")

        run_database_task("rollback", database_url, migrations_directory)
        list_of_tables(database_url).should_not contain("comments")
        run_database_task("version", database_url, migrations_directory).strip.should eq(POSTS_VERSION.to_s)
        run_database_task("status", database_url, migrations_directory).should contain("Pending                  -- #{COMMENTS_VERSION}_create_comments.sql")

        run_database_task("migrate", database_url, migrations_directory)
        run_database_task("redo", database_url, migrations_directory)
        list_of_tables(database_url).should contain("comments")
        micrate_rows(database_url).last(3).should eq([{COMMENTS_VERSION, 1_i64}, {COMMENTS_VERSION, 0_i64}, {COMMENTS_VERSION, 1_i64}])
      end
    end

    context "with a 17-digit migration and a later 14-digit one (amberframework/micrate#82)" do
      it "runs them in time order, reports the 14-digit version, and rolls it back first" do
        with_mixed_length_migrations("20220907021800909", "20220908195432") do |migrations_directory, database_url|
          run_database_task("migrate", database_url, migrations_directory)
          micrate_rows(database_url).map(&.first).should eq([20220907021800909_i64, 20220908195432_i64])
          run_database_task("version", database_url, migrations_directory).strip.should eq("20220908195432")

          run_database_task("rollback", database_url, migrations_directory)
          list_of_tables(database_url).should contain("posts")
          list_of_tables(database_url).should_not contain("comments")
          run_database_task("version", database_url, migrations_directory).strip.should eq("20220907021800909")
        end
      end

      it "runs a 14-digit migration added after the 17-digit one was applied, and rolls it back first" do
        with_mixed_length_migrations("20220907021800909", nil) do |migrations_directory, database_url|
          run_database_task("migrate", database_url, migrations_directory)
          File.write(File.join(migrations_directory, "20220908195432_create_comments.sql"), CREATE_COMMENTS_MIGRATION)

          run_database_task("migrate", database_url, migrations_directory)
          list_of_tables(database_url).should contain("comments")
          run_database_task("version", database_url, migrations_directory).strip.should eq("20220908195432")

          run_database_task("rollback", database_url, migrations_directory)
          list_of_tables(database_url).should contain("posts")
          list_of_tables(database_url).should_not contain("comments")
        end
      end

      context "at the boundary: the 17-digit version one millisecond after the 14-digit one" do
        it "runs the 14-digit migration first" do
          with_mixed_length_migrations("20220908195432001", "20220908195432") do |migrations_directory, database_url|
            run_database_task("migrate", database_url, migrations_directory)
            micrate_rows(database_url).map(&.first).should eq([20220908195432_i64, 20220908195432001_i64])
          end
        end
      end

      context "just past the boundary: the 17-digit version names the same moment as the 14-digit one" do
        it "refuses to migrate and changes nothing" do
          with_mixed_length_migrations("20220908195432000", "20220908195432") do |migrations_directory, database_url|
            expect_raises(Grant::Schema::InvalidMigration, /name the same moment/) do
              run_database_task("migrate", database_url, migrations_directory)
            end
            list_of_tables(database_url).should_not contain("posts")
            list_of_tables(database_url).should_not contain("comments")
          end
        end
      end
    end

    it "continues a database Micrate migrated without running its versions again" do
      with_migrations_directory do |_root, migrations_directory, database_url|
        # The state Micrate leaves after `amber db migrate` ran the first
        # migration: its version table with its seed row and one applied row.
        Dir.mkdir_p(File.dirname(database_url.lchop("sqlite3:")))
        DB.open(database_url) do |database|
          database.exec MICRATE_SQLITE_TABLE
          database.exec "INSERT INTO micrate_db_version (version_id, is_applied, tstamp) VALUES (0, 1, '2026-11-01 09:30:00.000')"
          database.exec "CREATE TABLE posts (id INTEGER NOT NULL PRIMARY KEY, title VARCHAR)"
          database.exec "INSERT INTO posts (id, title) VALUES (7, 'kept')"
          database.exec "INSERT INTO micrate_db_version (version_id, is_applied, tstamp) VALUES (#{POSTS_VERSION}, 1, '2026-11-01 09:30:01.000')"
        end

        status = run_database_task("status", database_url, migrations_directory)
        status.should contain("2026-11-01 09:30:01.000  -- #{POSTS_VERSION}_create_posts.sql")
        status.should contain("Pending                  -- #{COMMENTS_VERSION}_create_comments.sql")

        output = run_database_task("migrate", database_url, migrations_directory)
        output.should contain("CreateComments")
        output.should_not contain("CreatePosts")

        DB.open(database_url) { |database| database.scalar("SELECT title FROM posts WHERE id = 7").should eq("kept") }
        list_of_tables(database_url).should_not contain("schema_migrations")
        micrate_rows(database_url).should eq([{0_i64, 1_i64}, {POSTS_VERSION, 1_i64}, {COMMENTS_VERSION, 1_i64}])
        run_database_task("version", database_url, migrations_directory).strip.should eq(COMMENTS_VERSION.to_s)
      end
    end
  end
end
