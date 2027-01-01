require "file_utils"
require "spec"
require "yaml"
require "../../src/amber_cli/generators/native_app"

# Runs `make verify-lock` of new native apps. The rules for a lock are proved in
# spec/lock_decision_spec.cr; this file shows that the app's own check holds its
# lock to the releases its shard.yml names, in whatever folder the app stands. What
# those releases are comes from scripts/pinned_releases.yml and from the values
# written here, never from the code under test. scripts/lock_decision_faults.rb shows
# that it catches a changed value.
module NativeLockProof
  # A release that only a native app pins, and that it may leave out.
  struct Release
    include YAML::Serializable

    getter name : String
    getter repo : String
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
  def self.verify(app : String, lock : String) : {Bool, String}
    File.write(File.join(app, "shard.lock"), lock)
    output = IO::Memory.new
    errors = IO::Memory.new
    status = Process.run("make", ["verify-lock"], chdir: app, output: output, error: errors)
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
  it "works in a folder whose path has a space, and leaves nothing beside the app" do
    NativeLockProof.with_app("my apps") do |app, work_folder|
      lock = File.read(File.join(app, "shard.lock"))
      NativeLockProof.verify(app, lock).should eq({true, "Building the shard.lock check\n#{NativeLockProof::ACCEPTED}"})
      NativeLockProof.verify(app, lock.sub("  amber:\n", "  amber:\n    license: MIT\n    license: MIT\n"))
        .should eq({false, "shard.lock has more than one license line for \"amber\"\n"})
      NativeLockProof.verify(app, lock).should eq({true, NativeLockProof::ACCEPTED})
      {Dir.children(work_folder), Dir.children(File.join(work_folder, "my apps"))}.should eq({["my apps"], ["my_app"]})
    end
  end

  it "holds crystal-audio, crystal-pg and crystal-sqlite3 to the releases that shard.yml names" do
    NativeLockProof::RELEASES.map(&.name).should eq(NativeLockProof::DISPLAY_NAMES.keys)
    NativeLockProof.with_app("apps") do |app, _|
      shard_yml = File.read(File.join(app, "shard.yml"))
      lock = File.read(File.join(app, "shard.lock"))
      NativeLockProof.verify(app, lock).first.should be_true
      NativeLockProof::RELEASES.each do |release|
        shard_yml.should contain("  #{release.name}:\n    github: #{release.repo}\n    commit: #{release.commit}")
        lock.should contain(release.lock_entry)

        display_name = NativeLockProof::DISPLAY_NAMES[release.name]
        not_locked = "shard.lock does not lock #{display_name} at v#{release.version} (commit #{release.commit})\n"
        {
          "9.9.9+git.commit.#{release.commit}",
          "#{release.version}+git.commit.#{NativeLockProof.change_last(release.commit)}",
          release.version,
        }.each do |version|
          {version, NativeLockProof.verify(app, lock.sub(release.with_commit, version))}.should eq({version, {false, not_locked}})
        end

        other_checksum = "shard.lock does not record the #{display_name} checksum #{release.checksum}\n"
        {NativeLockProof.change_last(release.checksum), "git-tree:#{release.commit}"}.each do |checksum|
          {checksum, NativeLockProof.verify(app, lock.sub(release.checksum, checksum))}.should eq({checksum, {false, other_checksum}})
        end
        with_tree = lock.sub(release.checksum, "git-tree:#{release.tree}")
        {release.name, NativeLockProof.verify(app, with_tree)}.should eq({release.name, {true, NativeLockProof::ACCEPTED}})
      end
    end
  end

  it "accepts a lock that leaves crystal-audio, crystal-pg or crystal-sqlite3 out" do
    NativeLockProof.with_app("apps") do |app, _|
      lock = File.read(File.join(app, "shard.lock"))
      NativeLockProof.verify(app, lock).first.should be_true
      NativeLockProof::RELEASES.each do |release|
        without = lock.sub(release.lock_entry, "")
        without.should_not contain("  #{release.name}:\n")
        {release.name, NativeLockProof.verify(app, without)}.should eq({release.name, {true, NativeLockProof::ACCEPTED}})
      end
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
