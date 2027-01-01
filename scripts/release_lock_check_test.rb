# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "open3"
require "rbconfig"
require "tmpdir"
require "yaml"
require_relative "check_kept_uploads"
require_relative "probe_written_routes"
require_relative "release_lock"

# Runs scripts/verify_release_lock.cr as the smoke tests call it, and holds both
# smoke tests to accepting nothing but exit 0 with exactly LOCK_OK. The rules for
# a lock are proved in spec/lock_decision_spec.cr. The scripts that read a value from
# a lock ask the same program first. The PowerShell half needs `pwsh`: the Windows job
# fails without it, and another machine names what it skips.
class ReleaseLockCheckTest < Minitest::Test
  WINDOWS = RbConfig::CONFIG["host_os"].match?(/mswin|mingw|cygwin/)
  RECORDS = YAML.load_file(File.join(__dir__, "pinned_releases.lock.yml"))
  RELEASES = YAML.load_file(File.join(__dir__, "pinned_releases.yml")).fetch("releases")

  def self.command?(name)
    ENV.fetch("PATH").split(File::PATH_SEPARATOR).any? do |folder|
      ["", ".exe"].any? { |ending| File.file?(File.join(folder, name + ending)) }
    end
  end

  COMPILER = command?("crystal-alpha") ? "crystal-alpha" : "crystal"

  # Builds the program once for all examples.
  PROGRAM = begin
    folder = Dir.mktmpdir("release-lock-check")
    Minitest.after_run { FileUtils.remove_entry(folder) }
    path = File.join(folder, "verify_release_lock#{".exe" if WINDOWS}")
    source = File.join(__dir__, "verify_release_lock.cr")
    system(COMPILER, "build", source, "--no-debug", "-o", path) || abort("verify_release_lock.cr does not compile")
    path
  end

  # The lock that Minecart writes for a new SQLite app.
  def lock(amber_repository: "amberframework/amber")
    RELEASES.reject { |release| release["name"] == "mysql" }.sort_by { |release| release["name"] }
            .each_with_object(+"version: 2.0\nshards:\n") do |release, text|
      record = RECORDS.fetch(release["name"])
      repository = release["name"] == "amber" ? amber_repository : release["repo"]
      commit = "+git.commit.#{record["commit"]}" if release["pin"] == "commit"
      text << "  #{release["name"]}:\n    git: https://github.com/#{repository}.git\n"
      text << "    version: #{record["version"]}#{commit}\n    checksum: #{record["checksum"]}\n\n"
    end
  end

  def verify(text, *arguments)
    Dir.mktmpdir do |folder|
      path = File.join(folder, "shard.lock")
      File.binwrite(path, text)
      output, errors, status = Open3.capture3(PROGRAM, path, *arguments)
      [status.exitstatus, output.gsub("\r\n", "\n"), errors.gsub("\r\n", "\n")]
    end
  end

  def test_an_accepted_lock_answers_lock_ok_and_nothing_else
    assert_equal [0, "LOCK_OK\n", ""], verify(lock, "sqlite")
    assert_equal [0, "LOCK_OK\n", ""], verify(lock.gsub("\n", "\r\n"), "pg")
  end

  def test_a_refused_lock_names_the_reason_the_shard_and_the_message
    grant = RECORDS.fetch("grant")
    assert_equal [10, "", "LOCK_REFUSED other_version grant: shard.lock does not lock Grant at v#{grant["version"]} (commit #{grant["commit"]})\n"],
                 verify(lock.sub(grant["commit"], "0" * 40), "sqlite")
    assert_equal [10, "", "LOCK_REFUSED missing_heading -: shard.lock has no \"version: 2.0\" line\n"], verify("", "sqlite")
  end

  def test_every_release_comes_from_the_repository_in_pinned_releases_yml
    RELEASES.reject { |release| release["name"] == "mysql" }.each do |release|
      address = "https://github.com/#{release["repo"]}.git"
      status, output, errors = verify(lock.sub("    git: #{address}\n", "    git: https://github.com/other/fork.git\n"), "sqlite")
      assert_equal [10, ""], [status, output]
      assert_match(/\ALOCK_REFUSED other_source #{release["name"]}: shard\.lock does not take \S+ from #{Regexp.escape(address)}\n\z/, errors)
    end
  end

  def test_a_chosen_amber_is_held_to_its_commit_repository_and_manifest
    record = RECORDS.fetch("amber")
    chosen = "b" * 40
    text = lock(amber_repository: "example/amber").sub("#{record["version"]}+git.commit.#{record["commit"]}", "2.1.0+git.commit.#{chosen}")
    Dir.mktmpdir do |folder|
      manifest = File.join(folder, "shard.yml")
      File.write(manifest, "name: amber\nversion: 2.1.0\n")
      assert_equal [0, "LOCK_OK\n", ""], verify(text, "sqlite", chosen, "example/amber", manifest)
      assert_equal [10, "", "LOCK_REFUSED other_source amber: shard.lock does not take Amber from https://github.com/other/amber.git\n"],
                   verify(text, "sqlite", chosen, "other/amber", manifest)
      assert_equal [10, "", "LOCK_REFUSED other_version amber: shard.lock does not lock Amber at v2.1.0 (commit #{"c" * 40})\n"],
                   verify(text, "sqlite", "c" * 40, "example/amber", manifest)
      assert_usage(*verify(text, "sqlite", chosen, "example/amber", File.join(folder, "no-shard.yml")))
    end
  end

  def test_a_wrong_call_and_an_unreadable_file_are_usage_errors
    assert_usage(*verify(lock))
    assert_usage(*verify(lock, "sqlite", "b" * 40))
    assert_usage(*verify(lock, "oracle"))
    output, errors, status = Open3.capture3(PROGRAM, File.join(__dir__, "no-such.lock"), "sqlite")
    assert_usage(status.exitstatus, output, errors)
  end

  def assert_usage(status, output, errors)
    assert_equal [64, ""], [status, output]
    assert_match(/\ALOCK_USAGE: [^\n]+\n\z/, errors.gsub("\r\n", "\n"))
  end

  # The two scripts that read a value from a lock, each as a function of the app's folder.
  READERS = {
    "gemma" => ->(app) { Dir.chdir(app) { CheckKeptUploads.new("amber").send(:gemma_entry, "sqlite", COMPILER) } },
    "amber" => ->(app) { pinned_amber_commit(app, compiler: COMPILER) }
  }.freeze

  def test_each_script_asks_for_the_decision_before_it_reads_a_value
    gemma = RECORDS.fetch("gemma")
    values = {
      "gemma" => "  gemma:\n    git: https://github.com/crimson-knight/gemma.git\n    version: #{gemma["version"]}+git.commit.#{gemma["commit"]}\n    checksum: #{gemma["checksum"]}",
      "amber" => RECORDS.fetch("amber").fetch("commit")
    }
    values.each do |shard, value|
      assert_equal value, read_from(shard, lock)
      assert_equal value, read_from(shard, lock.gsub("\n", "\r\n"))
      {
        lock + lock[/^  #{shard}:\n.*?\n\n/m] => "LOCK_REFUSED repeated_entry #{shard}: shard.lock has more than one entry for \"#{shard}\"",
        lock.sub(RECORDS.fetch("grant").fetch("commit"), "0" * 40) => "LOCK_REFUSED other_version grant: shard.lock does not lock Grant at ",
        lock.sub(RECORDS.fetch(shard).fetch("checksum"), "broken") => "LOCK_REFUSED malformed_checksum #{shard}: "
      }.each do |text, refusal|
        error = assert_raises(ReleaseLock::Refused, refusal) { read_from(shard, text) }
        assert error.message.start_with?(refusal), error.message
      end
    end
  end

  def read_from(shard, text)
    Dir.mktmpdir do |app|
      File.binwrite(File.join(app, "shard.lock"), text)
      File.write(File.join(app, ".amber.yml"), "database: sqlite\n")
      READERS.fetch(shard).call(app)
    end
  end

  def test_an_entry_is_read_only_when_it_stands_in_the_lock_once
    assert_equal "  a:\n    git: b", ReleaseLock.entry_in("shards:\n  a:\r\n    git: b\r\n\r\n  c:\n    git: d\n", "a")
    { "shards:\n" => 0, "  a:\n    git: b\n  a:\n    git: b\n" => 2 }.each do |text, number|
      error = assert_raises(ReleaseLock::Refused) { ReleaseLock.entry_in(text, "a") }
      assert_equal "shard.lock has #{number} entries for a", error.message
    end
  end

  # What a program in place of the compiler prints, and what the smoke test says.
  # A nil means that the lock is accepted.
  REFUSAL = "LOCK_REFUSED other_version grant: shard.lock does not lock Grant"
  ANSWERS = {
    "accepted" => ["LOCK_OK\n", "", 0, nil],
    "refused" => ["", "#{REFUSAL}\n", 10, REFUSAL],
    "a crash" => ["", "Unhandled exception\n", 1, "the lock check itself failed (exit 1)"],
    "a wrong call" => ["", "LOCK_USAGE: no file\n", 64, "the lock check itself failed (exit 64)"],
    "an empty answer" => ["", "", 0, "the lock check itself failed (exit 0)"],
    "an extra line" => ["LOCK_OK\nmore\n", "", 0, "the lock check itself failed (exit 0)"],
    "a line before it" => ["more\nLOCK_OK\n", "", 0, "the lock check itself failed (exit 0)"],
    "another case" => ["lock_ok\n", "", 0, "the lock check itself failed (exit 0)"],
    "LOCK_OK with a failing exit" => ["LOCK_OK\n", "", 1, "the lock check itself failed (exit 1)"],
    "exit 10 without a refusal" => ["LOCK_OK\n", "", 10, "the lock check itself failed (exit 10)"]
  }.freeze

  def smoke_answers(list_of_commands)
    ANSWERS.each do |name, (output, errors, exit_code, expected)|
      Dir.mktmpdir do |folder|
        program = File.join(folder, "answer.rb")
        File.write(program, "STDOUT.write(#{output.inspect}); STDERR.write(#{errors.inspect}); exit #{exit_code}\n")
        stand_in = File.join(folder, WINDOWS ? "crystal.cmd" : "crystal")
        File.write(stand_in, WINDOWS ? "@\"#{RbConfig.ruby}\" \"#{program}\" %*\r\n" : "#!/bin/sh\nexec '#{RbConfig.ruby}' --disable-gems '#{program}' \"$@\"\n")
        File.chmod(0o755, stand_in)
        environment = { "PATH" => "#{folder}#{File::PATH_SEPARATOR}#{ENV.fetch("PATH")}", "TMPDIR" => folder }
        said, status = Open3.capture2e(environment, *list_of_commands.call(folder))
        if expected
          assert_equal 1, status.exitstatus, "#{name}: #{said}"
          assert_includes said, expected, name
          refute_includes said, "the lock check itself failed", name if name == "refused"
        else
          assert_equal [0, "shard.lock records every pinned release"], [status.exitstatus, said.strip], name
        end
      end
    end
  end

  def function_in(file_name, heading)
    text = File.read(File.join(__dir__, file_name)).gsub("\r\n", "\n")
    text[/^#{Regexp.escape(heading)}.*?^}\n/m] || flunk("#{file_name} has no #{heading}")
  end

  def test_the_shell_smoke_accepts_nothing_but_lock_ok
    skip "the shell smoke runs on macOS and Linux" if WINDOWS
    function = function_in("smoke_generated_web.sh", "check_release_lock() {")
    smoke_answers(lambda do |folder|
      ["bash", "-c", "set -euo pipefail\nsmoke_root=$1 script_dir=$1 crystal_command=crystal\n#{function}check_release_lock shard.lock sqlite\n", "smoke", folder]
    end)
  end

  def test_the_scripts_that_read_a_lock_accept_nothing_but_lock_ok
    code = <<~RUBY
      begin
        ReleaseLock.new("shard.lock", "sqlite", compiler: "crystal").check
        puts "shard.lock records every pinned release"
      rescue ReleaseLock::Refused => error
        warn error.message
        exit 1
      end
    RUBY
    smoke_answers(->(_) { [RbConfig.ruby, "-r", File.join(__dir__, "release_lock.rb"), "-e", code] })
  end

  # What to do with the PowerShell half on a machine.
  def self.powershell_half(windows:, installed:)
    return :run if installed

    windows ? :fail : :skip
  end

  def test_only_a_machine_without_windows_may_skip_the_powershell_half
    answers = [true, false].product([true, false]).to_h do |windows, installed|
      [[windows, installed], self.class.powershell_half(windows: windows, installed: installed)]
    end
    assert_equal({ [true, true] => :run, [true, false] => :fail, [false, true] => :run, [false, false] => :skip }, answers)
  end

  def test_the_windows_smoke_accepts_nothing_but_lock_ok
    case self.class.powershell_half(windows: WINDOWS, installed: self.class.command?("pwsh"))
    when :fail then flunk "pwsh is missing, and the Windows job has to run Assert-ReleaseLock of smoke_generated_web.ps1"
    when :skip
      message = "SKIPPED: Assert-ReleaseLock of smoke_generated_web.ps1, because pwsh is not installed here"
      puts message
      skip message
    end
    function = function_in("smoke_generated_web.ps1", "function Assert-ReleaseLock(")
    smoke_answers(lambda do |folder|
      script = File.join(folder, "ask.ps1")
      File.write(script, "$ErrorActionPreference = 'Stop'\n#{function}try { Assert-ReleaseLock @('shard.lock', 'sqlite') } catch { [Console]::Error.WriteLine($_.Exception.Message); exit 1 }\n")
      ["pwsh", "-NoProfile", "-File", script]
    end)
  end
end
