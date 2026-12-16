require "../spec_helper"
require "file_utils"
require "../../src/amber_cli/database/find_database_client"

# A temporary folder holding a bin/ for PATH and a stand-in Homebrew prefix.
private def with_client_folders(&)
  root = File.tempname("amber_find_database_client")
  path_bin = File.join(root, "bin")
  prefix = File.join(root, "brew")
  Dir.mkdir_p(path_bin)
  Dir.mkdir_p(File.join(prefix, "opt", "libpq", "bin"))
  begin
    yield path_bin, prefix
  ensure
    FileUtils.rm_rf(root)
  end
end

private def place_program(folder : String, program : String, executable : Bool = true) : String
  path = File.join(folder, program)
  File.write(path, "#!/bin/sh\nexit 0\n")
  File.chmod(path, executable ? 0o755 : 0o644)
  path
end

private def keg_bin(prefix : String) : String
  File.join(prefix, "opt", "libpq", "bin")
end

describe AmberCLI::Database::FindDatabaseClient do
  describe "psql for a PostgreSQL app" do
    it "takes the first psql on PATH, ahead of the libpq keg" do
      with_client_folders do |path_bin, prefix|
        on_path = place_program(path_bin, "psql")
        place_program(keg_bin(prefix), "psql")

        AmberCLI::Database::FindDatabaseClient.new("pg", path_bin, prefix).perform.should eq(on_path)
      end
    end

    it "takes psql from <prefix>/opt/libpq/bin when PATH has none" do
      with_client_folders do |path_bin, prefix|
        in_keg = place_program(keg_bin(prefix), "psql")

        AmberCLI::Database::FindDatabaseClient.new("pg", path_bin, prefix).perform.should eq(in_keg)
      end
    end

    context "at the boundary: PATH is empty or unset" do
      it "still finds psql in the libpq keg" do
        with_client_folders do |_path_bin, prefix|
          in_keg = place_program(keg_bin(prefix), "psql")

          AmberCLI::Database::FindDatabaseClient.new("pg", "", prefix).perform.should eq(in_keg)
          AmberCLI::Database::FindDatabaseClient.new("pg", nil, prefix).perform.should eq(in_keg)
        end
      end
    end

    context "just past the boundary: psql in the keg is not executable" do
      it "raises DatabaseClientNotFoundError naming both places and the install command" do
        with_client_folders do |path_bin, prefix|
          place_program(keg_bin(prefix), "psql", executable: false)

          error = expect_raises(AmberCLI::Database::DatabaseClientNotFoundError) do
            AmberCLI::Database::FindDatabaseClient.new("pg", path_bin, prefix).perform
          end
          error.message.should eq("psql not found: looked on PATH and in #{keg_bin(prefix)}. " \
                                  "Install it with `brew install libpq`, or add the folder that holds psql to PATH.")
        end
      end
    end

    it "raises DatabaseClientNotFoundError when neither PATH nor the keg has psql" do
      with_client_folders do |path_bin, prefix|
        expect_raises(AmberCLI::Database::DatabaseClientNotFoundError, "looked on PATH and in #{keg_bin(prefix)}") do
          AmberCLI::Database::FindDatabaseClient.new("pg", path_bin, prefix).perform
        end
      end
    end
  end

  describe "mysql for a MySQL app" do
    it "takes mysql from PATH" do
      with_client_folders do |path_bin, prefix|
        on_path = place_program(path_bin, "mysql")

        AmberCLI::Database::FindDatabaseClient.new("mysql", path_bin, prefix).perform.should eq(on_path)
      end
    end

    it "does not look in the libpq keg, and names PATH when mysql is missing" do
      with_client_folders do |path_bin, prefix|
        place_program(keg_bin(prefix), "mysql")

        expect_raises(AmberCLI::Database::DatabaseClientNotFoundError,
          "mysql not found on PATH. Install a MySQL client and add the folder that holds mysql to PATH.") do
          AmberCLI::Database::FindDatabaseClient.new("mysql", path_bin, prefix).perform
        end
      end
    end
  end

  describe "sqlite3 for a SQLite app" do
    it "takes sqlite3 from PATH" do
      with_client_folders do |path_bin, prefix|
        on_path = place_program(path_bin, "sqlite3")

        AmberCLI::Database::FindDatabaseClient.new("sqlite", path_bin, prefix).perform.should eq(on_path)
      end
    end

    it "names the tool to install when sqlite3 is missing" do
      with_client_folders do |path_bin, prefix|
        expect_raises(AmberCLI::Database::DatabaseClientNotFoundError,
          "sqlite3 not found on PATH. Install it with `brew install sqlite` or your system's sqlite3 package.") do
          AmberCLI::Database::FindDatabaseClient.new("sqlite", path_bin, prefix).perform
        end
      end
    end
  end

  it "raises ArgumentError for a database type with no client" do
    expect_raises(ArgumentError, %(No database client for database type "oracle")) do
      AmberCLI::Database::FindDatabaseClient.new("oracle", nil, "/nowhere").perform
    end
  end
end
