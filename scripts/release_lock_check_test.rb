# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "open3"
require "rbconfig"
require "tmpdir"
require "yaml"
require_relative "check_kept_uploads"
require_relative "probe_written_routes"

# Runs scripts/verify_release_lock.cr as the smoke tests call it, and holds both
# smoke tests to accepting nothing but exit 0 with exactly LOCK_OK. The rules for
# a lock are proved in spec/lock_decision_spec.cr. The scripts that read a value from
# a lock take it from the same program. The PowerShell half needs `pwsh`: the Windows job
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

  # The lock that Minecart writes for a new SQLite app, and with *mysql* for a MySQL app.
  def lock(amber_repository: "amberframework/amber", mysql: false)
    RELEASES.reject { |release| release["name"] == "mysql" && !mysql }.sort_by { |release| release["name"] }
            .each_with_object(+"version: 2.0\nshards:\n") do |release, text|
      record = RECORDS.fetch(release["name"])
      repository = release["name"] == "amber" ? amber_repository : release["repo"]
      commit = "+git.commit.#{record["commit"]}" if release["pin"] == "commit"
      text << "  #{release["name"]}:\n    git: https://github.com/#{repository}.git\n"
      text << "    version: #{record["version"]}#{commit}\n    checksum: #{record["checksum"]}\n\n"
    end
  end

  def verify(text, *arguments, form: [])
    Dir.mktmpdir do |folder|
      path = File.join(folder, "shard.lock")
      File.binwrite(path, text)
      output, errors, status = Open3.capture3(PROGRAM, *form, path, *arguments)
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

  def test_crystal_mysql_is_required_by_a_mysql_app_and_held_to_its_release_wherever_it_stands
    mysql = RECORDS.fetch("mysql")
    other_version = "shard.lock does not lock crystal-mysql at v#{mysql["version"]} (commit #{mysql["commit"]})\n"
    other_checksum = [10, "", "LOCK_REFUSED other_checksum mysql: shard.lock does not record the crystal-mysql checksum #{mysql["checksum"]}\n"]
    address = "https://github.com/crimson-knight/crystal-mysql.git"
    text = lock(mysql: true)
    %w[sqlite pg mysql].each do |database|
      assert_equal [0, "LOCK_OK\n", ""], verify(text, database)
      assert_equal [10, "", "LOCK_REFUSED other_version mysql: #{other_version}"], verify(text.sub(mysql["commit"], "0" * 40), database)
      assert_equal WINDOWS ? [0, "LOCK_OK\n", ""] : other_checksum, verify(text.sub(mysql["checksum"], "sha256-v2:#{"0" * 64}"), database)
      assert_equal [10, "", "LOCK_REFUSED other_source mysql: shard.lock does not take crystal-mysql from #{address}\n"],
                   verify(text.sub(address, "https://github.com/other/fork.git"), database)
    end
    assert_equal [10, "", "LOCK_REFUSED release_not_locked mysql: #{other_version}"], verify(lock, "mysql")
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

  # The same lock with blank lines between the fields, and with a further field that ends
  # in a commit before the version of Amber and of Gemma.
  def unusual_lock
    lock.gsub("\n", "\n\n").gsub(/^(  (?:amber|gemma):\n)/, "\\1    license: extra+git.commit.#{"0" * 40}\n")
  end

  def test_the_commit_comes_from_the_entry_that_was_accepted
    %w[amber gemma].each do |shard|
      accepted = [0, "#{RECORDS.fetch(shard).fetch("commit")}\n", ""]
      [lock, lock.gsub("\n", "\r\n"), unusual_lock].each do |text|
        assert_equal accepted, verify(text, "sqlite", form: ["commit-of", shard])
        assert_equal accepted, verify(text, "sqlite", form: ["commit-of-chosen-gemma"]) if shard == "gemma"
      end
      refusal = "LOCK_REFUSED repeated_entry #{shard}: shard.lock has more than one entry for \"#{shard}\"\n"
      assert_equal [10, "", refusal], verify(lock + lock[/^  #{shard}:\n.*?\n\n/m], "sqlite", form: ["commit-of", shard])
    end
    assert_equal [10, "", "LOCK_REFUSED no_commit beryl: shard.lock records no commit for beryl\n"], verify(lock, "sqlite", form: %w[commit-of beryl])
    assert_usage(*verify(lock, "sqlite", form: %w[commit-for gemma]))
  end

  def test_only_gemma_can_be_chosen_and_the_form_takes_no_shard_name
    usage = "LOCK_USAGE: verify_release_lock [commit-of SHARD | commit-of-chosen-gemma] LOCK DATABASE, or LOCK DATABASE AMBER_COMMIT AMBER_REPOSITORY AMBER_MANIFEST\n"
    [%w[commit-of-chosen gemma], %w[commit-of-chosen mysql], %w[commit-of-chosen-gemma gemma]].each do |form|
      assert_equal [64, "", usage], verify(lock(mysql: true), "mysql", form: form)
    end
  end

  def test_a_chosen_gemma_is_free_and_its_neighbors_are_held_to_their_pins
    gemma, grant = RECORDS.values_at("gemma", "grant")
    chosen = lock_with_a_chosen_gemma
    form = ["commit-of-chosen-gemma"]
    assert_equal [0, "#{"b" * 40}\n", ""], verify(chosen, "sqlite", form: form)
    assert_equal [10, "", "LOCK_REFUSED other_version gemma: shard.lock does not lock Gemma at v#{gemma["version"]} (commit #{gemma["commit"]})\n"],
                 verify(chosen, "sqlite", form: %w[commit-of gemma])
    other_grant = "LOCK_REFUSED other_version grant: shard.lock does not lock Grant at v#{grant["version"]} (commit #{grant["commit"]})\n"
    assert_equal [10, "", other_grant], verify(chosen.sub(grant["commit"], "0" * 40), "sqlite", form: form)
    without_gemma = chosen.sub(/^  gemma:\n.*?\n\n/m, "")
    assert_equal [10, "", "LOCK_REFUSED no_commit gemma: shard.lock records no commit for gemma\n"], verify(without_gemma, "sqlite", form: form)
  end

  def lock_with_a_chosen_gemma
    gemma = RECORDS.fetch("gemma")
    lock.sub("#{gemma["version"]}+git.commit.#{gemma["commit"]}", "0.9.0+git.commit.#{"b" * 40}")
        .sub(gemma["checksum"], "sha256-v2:#{"c" * 64}").sub("crimson-knight/gemma.git", "example/gemma.git")
  end

  # GEMMA_SOURCE, with a file written where Minecart would lock the chosen Gemma.
  def test_the_upload_check_holds_the_neighbors_of_a_chosen_gemma_to_their_pins
    commit_beside = lambda do |chosen|
      Dir.mktmpdir do |app|
        Dir.chdir(app) do
          File.binwrite("shard.lock", lock)
          check = CheckKeptUploads.new("amber")
          check.instance_variable_set(:@gemma, ["https://github.com/example/gemma.git", "b" * 40])
          check.define_singleton_method(:choose_gemma) { File.binwrite("shard.lock", chosen) }
          check.send(:gemma_commit, "sqlite", COMPILER)
        end
      end
    end
    assert_equal "b" * 40, commit_beside.call(lock_with_a_chosen_gemma)
    assert_equal "wrong Gemma pin", assert_raises(RuntimeError) { commit_beside.call(lock) }.message
    assert_grant_refusal("gemma") do |grant|
      commit_beside.call(lock_with_a_chosen_gemma.sub(grant.fetch("commit"), "0" * 40))
    end
  end

  private def assert_grant_refusal(shard)
    grant = RECORDS.fetch("grant")
    _, errors = capture_subprocess_io do
      assert_reader_refusal(shard, COMPILER, 10, "") { yield grant }
    end
    assert_equal "LOCK_REFUSED other_version grant: shard.lock does not lock Grant at v#{grant["version"]} (commit #{grant["commit"]})\n",
                 errors.gsub("\r\n", "\n")
  end

  # Only the process number in Ruby's status changes from run to run.
  private def assert_reader_refusal(shard, compiler, exit_code, output, &read)
    message = assert_raises(RuntimeError, &read).message
    if shard == "amber" || !exit_code.zero?
      pid = message[/\(pid (\d+) exit /, 1]
      refute_nil pid
      status = "pid #{pid} exit #{exit_code}"
    end
    expected = if shard == "amber"
                 "shard.lock gives no Amber commit (#{status})"
               elsif exit_code.zero?
                 "shard.lock gives no Gemma commit: #{output}"
               else
                 "#{compiler} failed (#{status}): #{output}"
               end
    assert_equal expected, message
  end

  # The two scripts that take a commit from a lock, each as a function of the app's folder.
  READERS = {
    "gemma" => ->(app, compiler) { Dir.chdir(app) { CheckKeptUploads.new("amber").send(:gemma_commit, "sqlite", compiler) } },
    "amber" => ->(app, compiler) { pinned_amber_commit(app, compiler: compiler) }
  }.freeze

  def read_from(shard, compiler = COMPILER)
    Dir.mktmpdir do |app|
      File.write(File.join(app, ".amber.yml"), "database: sqlite\n")
      yield File.join(app, "shard.lock")
      READERS.fetch(shard).call(app, compiler)
    end
  end

  def test_each_script_takes_the_commit_of_an_accepted_lock_only
    READERS.each_key do |shard|
      assert_equal RECORDS.fetch(shard).fetch("commit"), read_from(shard) { |path| File.binwrite(path, unusual_lock) }
      assert_grant_refusal(shard) do |grant|
        read_from(shard) { |path| File.binwrite(path, lock.sub(grant.fetch("commit"), "0" * 40)) }
      end
    end
  end

  # The lock is a pipe that gives the accepted lock to its first reader, and one with
  # another commit to each later reader, who waits the second that the first has to finish.
  def test_a_lock_replaced_after_its_first_reading_changes_nothing
    skip "a named pipe stands for the lock, which Windows has no file for" if WINDOWS
    READERS.each_key do |shard|
      commit = RECORDS.fetch(shard).fetch("commit")
      writer = nil
      answer = read_from(shard) do |path|
        File.mkfifo(path)
        writer = Thread.new do
          File.write(path, lock)
          loop { sleep 1; File.write(path, lock.sub(commit, "1" * 40)) }
        end
      end
      assert_equal commit, answer
    ensure
      writer&.kill
    end
  end

  # What a program in place of the compiler prints instead of an accepted commit.
  def test_each_script_refuses_an_answer_that_is_no_commit
    commit = "b" * 40
    {
      ["#{commit}\n", 0] => commit, ["", 0] => nil, ["LOCK_OK\n", 0] => nil, ["#{commit}\nmore\n", 0] => nil,
      ["more\n#{commit}\n", 0] => nil, ["#{commit}0\n", 0] => nil, ["#{commit}\n", 1] => nil, ["#{commit}\n", 10] => nil
    }.each do |(output, exit_code), expected|
      with_stand_in(output, "", exit_code) do |compiler|
        READERS.each_key do |shard|
          answer = -> { read_from(shard, compiler) { |path| File.binwrite(path, lock) } }
          if expected
            assert_equal expected, answer.call
          else
            assert_reader_refusal(shard, compiler, exit_code, output, &answer)
          end
        end
      end
    end
  end

  # Puts a program that answers like this in place of the compiler.
  def with_stand_in(output, errors, exit_code)
    Dir.mktmpdir do |folder|
      program = File.join(folder, "answer.rb")
      File.write(program, "STDOUT.write(#{output.inspect}); STDERR.write(#{errors.inspect}); exit #{exit_code}\n")
      stand_in = File.join(folder, WINDOWS ? "crystal.cmd" : "crystal")
      File.write(stand_in, WINDOWS ? "@\"#{RbConfig.ruby}\" \"#{program}\" %*\r\n" : "#!/bin/sh\nexec '#{RbConfig.ruby}' --disable-gems '#{program}' \"$@\"\n")
      File.chmod(0o755, stand_in)
      yield stand_in, folder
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
      with_stand_in(output, errors, exit_code) do |_, folder|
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
