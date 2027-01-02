require "file_utils"
require "spec"
require "yaml"
require "../../src/amber_cli/generators/native_app"

# Runs `make verify-lock` of new native apps. The rules for a lock are proved in
# spec/lock_decision_spec.cr; this file shows that the app's own check holds its
# lock to the releases its shard.yml names, in whatever folder the app stands. What
# those releases are comes from scripts/pinned_releases.yml, its lock and the
# values written here.
module NativeLockProof
  # Only the native rows carry the name and repository beside the pin.
  struct Release
    include YAML::Serializable

    getter name = ""
    getter repo = ""
    getter version : String
    getter commit : String
    getter tree : String
    getter checksum : String

    def with_commit : String
      "#{version}+git.commit.#{commit}"
    end

    def lock_entry : String
      "  #{name}:\n    git: https://github.com/#{repo}.git\n    version: #{with_commit}\n    checksum: #{checksum}\n\n"
    end
  end

  struct Declared
    include YAML::Serializable

    getter native_releases : Array(Release)
  end

  RELEASES      = Declared.from_yaml(File.read(File.join(__DIR__, "..", "..", "scripts", "pinned_releases.yml"))).native_releases
  DISPLAY_NAMES = {"crystal-audio" => "crystal-audio", "pg" => "crystal-pg", "sqlite3" => "crystal-sqlite3"}
  ACCEPTED      = "shard.lock records the pinned Amber, Grant, asset_pipeline, Beryl, Mica and db releases, " \
                  "and the pinned crystal-audio, crystal-mysql, crystal-pg and crystal-sqlite3 when it records them\n"

  # A new native app in a folder of its own, *folder_name*.
  def self.with_app(folder_name : String, & : String, String -> Nil) : Nil
    work_folder = File.tempname("native_lock_check")
    app = File.join(work_folder, folder_name, "my_app")
    Dir.mkdir_p(File.dirname(app))
    AmberCLI::Generators::NativeApp.new(app, "my_app").generate
    yield app, work_folder
  ensure
    FileUtils.rm_rf(work_folder) if work_folder
  end

  # Whether `make verify-lock` accepts *lock*, and what it prints.
  def self.verify(app : String, lock : String?, list_of_arguments : Array(String) = [] of String) : {Bool, String}
    path = File.join(app, "shard.lock")
    lock ? File.write(path, lock) : File.delete(path)
    output = IO::Memory.new
    errors = IO::Memory.new
    status = Process.run("make", ["verify-lock"] + list_of_arguments, chdir: app, output: output, error: errors)
    # Exit status 75 means "try again later" (EX_TEMPFAIL): a busy machine refused to start
    # the compiler. That says nothing about the lock, so it is no answer.
    raise "make verify-lock could not start its compiler: #{errors}" if errors.to_s.includes?("Error 75")
    {status.success?, output.to_s}
  end

  def self.change_last(text : String) : String
    text[0...-1] + (text.ends_with?('0') ? "1" : "0")
  end
end

describe "make verify-lock in a new native app" do
  it "refuses a missing or changed lock when the compiler skips execution" do
    NativeLockProof.with_app("apps") do |app, _|
      lock = File.read(File.join(app, "shard.lock"))
      changed = lock.sub(NativeLockProof::RELEASES.first.commit, "0" * 40)
      NativeLockProof.verify(app, lock).should eq({true, NativeLockProof::ACCEPTED})
      {nil, changed}.each do |text|
        NativeLockProof.verify(app, text, ["CRYSTAL_OPTS=--no-codegen"]).should eq({false, "The lock check did not run.\n"})
      end
    end
  end

  it "requires both the exact answer and a successful exit" do
    NativeLockProof.with_app("apps") do |app, _|
      lock = File.read(File.join(app, "shard.lock"))
      accepted = NativeLockProof::ACCEPTED
      { {accepted, 1_u8}, {"one line more\n" + accepted, 0_u8}, {"another answer\n", 0_u8} }.each do |answer, status|
        File.write(File.join(app, "compiler"), "#!/bin/sh\nprintf '%s' '#{answer}'\nexit #{status}\n", perm: 0o755)
        NativeLockProof.verify(app, lock, ["CRYSTAL=./compiler"]).should eq({false, answer})
      end
    end
  end

  it "requires each shared release and checks every release's checksum or Git tree" do
    NativeLockProof.with_app("apps") do |app, _|
      lock_path = File.join(app, "shard.lock")
      lock = File.read(lock_path)
      checker = File.join(app, "verify_lock")
      Process.run("crystal-alpha", ["build", "tooling/verify_lock/verify_lock.cr", "--no-debug", "-o", checker],
        chdir: app, error: STDERR).success?.should be_true
      check = ->(text : String) do
        File.write(lock_path, text)
        output = IO::Memory.new
        status = Process.run(checker, ["shard.lock"], chdir: app, output: output)
        {status.exit_code?, output.to_s}
      end
      accepted = {0, NativeLockProof::ACCEPTED}
      check.call(lock).should eq(accepted)
      check.call(lock.gsub("\n", "\r\n")).should eq(accepted)
      local_library = "  helper:\n    path: ../helper\n    version: 0.1.0\n\n"
      check.call(lock + local_library).should eq(accepted)
      check.call(lock + local_library.sub("path:", "git:")).should eq({1, %(shard.lock records no checksum for "helper"\n)})

      shared = {"amber" => "Amber", "grant" => "Grant", "asset_pipeline" => "asset_pipeline", "beryl" => "Beryl", "mica" => "Mica", "db" => "crystal-db"}
      records = Hash(String, NativeLockProof::Release).from_yaml(File.read(File.join(__DIR__, "..", "..", "scripts", "pinned_releases.lock.yml")))
      NativeLockProof::RELEASES.each { |release| records[release.name] = release }
      shared.merge(NativeLockProof::DISPLAY_NAMES).merge({"mysql" => "crystal-mysql"}).each do |name, display|
        release = records[name]
        if shared.has_key?(name)
          without_release = lock.sub(/\n  #{name}:\n(    .+\n)+/, "\n")
          check.call(without_release).should eq({1, "shard.lock does not lock #{display} at v#{release.version} (commit #{release.commit})\n"})
        end
        checksum = release.checksum
        tree = "git-tree:#{release.tree}"
        check.call(lock.sub(checksum, tree)).should eq(accepted), name
        wrong = {1, "shard.lock does not record the #{display} checksum #{checksum}\n"}
        {checksum, tree}.each do |value|
          check.call(lock.sub(checksum, NativeLockProof.change_last(value))).should eq(wrong), name
        end
        check.call(lock.sub("    checksum: #{checksum}\n", "")).should eq({1, "shard.lock records no checksum for #{name.inspect}\n"})
      end
    end
  end

  it "works in a folder whose path has a space, and leaves nothing beside the app" do
    NativeLockProof.with_app("my apps") do |app, work_folder|
      lock = File.read(File.join(app, "shard.lock"))
      NativeLockProof.verify(app, lock).should eq({true, NativeLockProof::ACCEPTED})
      NativeLockProof.verify(app, lock.sub("  amber:\n", "  amber:\n    license: MIT\n    license: MIT\n"))
        .should eq({false, "shard.lock has more than one license line for \"amber\"\n"})
      {Dir.children(work_folder), Dir.children(File.join(work_folder, "my apps"))}.should eq({["my apps"], ["my_app"]})
    end
  end

  it "answers with the pins as they are now, also when pins.cr keeps an older file time" do
    NativeLockProof.with_app("apps") do |app, _|
      pins_path = File.join(app, "tooling", "verify_lock", "pins.cr")
      pins = File.read(pins_path)
      file_time = File.info(pins_path).modification_time
      lock = File.read(File.join(app, "shard.lock"))
      NativeLockProof.verify(app, lock).should eq({true, NativeLockProof::ACCEPTED})

      checksum = NativeLockProof::RELEASES.first.checksum
      other_checksum = NativeLockProof.change_last(checksum)
      File.write(pins_path, pins.sub(checksum, other_checksum))
      File.utime(file_time, file_time, pins_path)
      NativeLockProof.verify(app, lock).should eq({false, "shard.lock does not record the crystal-audio checksum #{other_checksum}\n"})
      NativeLockProof.verify(app, lock.sub(checksum, other_checksum)).should eq({true, NativeLockProof::ACCEPTED})
    end
  end

  it "holds crystal-audio, crystal-pg and crystal-sqlite3 to the releases that shard.yml names, and lets each be left out" do
    NativeLockProof::RELEASES.map(&.name).should eq(NativeLockProof::DISPLAY_NAMES.keys)
    NativeLockProof.with_app("apps") do |app, _|
      shard_yml = File.read(File.join(app, "shard.yml"))
      lock = File.read(File.join(app, "shard.lock"))
      without_any = lock
      NativeLockProof::RELEASES.each do |release|
        shard_yml.should contain("  #{release.name}:\n    github: #{release.repo}\n    commit: #{release.commit}")
        lock.should contain(release.lock_entry)
        without_any = without_any.sub(release.lock_entry, "")

        not_locked = "shard.lock does not lock #{NativeLockProof::DISPLAY_NAMES[release.name]} at v#{release.version} (commit #{release.commit})\n"
        NativeLockProof.verify(app, lock.sub(release.commit, NativeLockProof.change_last(release.commit))).should eq({false, not_locked})
      end
      NativeLockProof.verify(app, without_any).should eq({true, NativeLockProof::ACCEPTED})
    end
  end
end

describe "the iOS build script of a new native app" do
  it "fetches Boehm GC 8.2.12 and holds it to its checksum" do
    NativeLockProof.with_app("apps") do |app, _|
      script = File.read(File.join(app, "mobile", "ios", "build_crystal_lib.sh"))
      script.should contain(%(GC_VERSION="8.2.12"\n))
      script.should contain(%(GC_ARCHIVE_SHA256="42e5194ad06ab6ffb806c83eb99c03462b495d979cda782f3c72c08af833cd4e"\n))
    end
  end
end
