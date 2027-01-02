require "spec"
require "yaml"
require "../src/amber_cli/pinned_releases"

# Proves `AmberCLI::LockDecision` in memory. Each example is one rule in plain words,
# walked through every kind of app, platform and line ending, and every refusal is
# compared whole: reason, shard and message. What a release must be comes from
# scripts/pinned_releases.yml and scripts/pinned_releases.lock.yml, never from the
# code under test. The Windows job runs this file too.
module LockProof
  alias Decision = AmberCLI::LockDecision
  alias Reason = AmberCLI::LockDecision::Reason
  alias Platform = AmberCLI::LockDecision::Platform
  # What a refusal says. Nil stands for an accepted lock.
  alias Said = Tuple(Reason, String?, String)

  struct Declared
    include YAML::Serializable

    struct Row
      include YAML::Serializable

      getter name : String
      getter repo : String
      getter pin : String
    end

    getter releases : Array(Row)
    getter native_releases : Array(Row)
  end

  struct Recorded
    include YAML::Serializable

    # Only the native rows carry their name beside their values.
    getter name = ""
    getter version : String
    getter commit : String
    getter tree : String
    getter checksum : String
  end

  # The releases that only native apps pin: pinned_releases.yml holds their values too.
  struct NativeRecords
    include YAML::Serializable

    getter native_releases : Array(Recorded)
  end

  SCRIPTS  = File.join(__DIR__, "..", "scripts")
  PINS     = File.read(File.join(SCRIPTS, "pinned_releases.yml"))
  DECLARED = Declared.from_yaml(PINS).releases + Declared.from_yaml(PINS).native_releases
  RECORDED = Hash(String, Recorded).from_yaml(File.read(File.join(SCRIPTS, "pinned_releases.lock.yml")))
    .merge!(NativeRecords.from_yaml(PINS).native_releases.to_h { |recorded| {recorded.name, recorded} })

  # The name a person reads for each shard.
  DISPLAY_NAMES = {
    "amber" => "Amber", "grant" => "Grant", "gemma" => "Gemma", "asset_pipeline" => "asset_pipeline",
    "mysql" => "crystal-mysql", "beryl" => "Beryl", "mica" => "Mica", "db" => "crystal-db",
    "crystal-audio" => "crystal-audio", "pg" => "crystal-pg", "sqlite3" => "crystal-sqlite3",
  }

  # The shards each kind of app must lock, and those it is held to only when its lock
  # records them.
  SHARED   = %w[amber grant asset_pipeline beryl mica db]
  REQUIRED = {
    "sqlite" => SHARED + %w[gemma],
    "pg"     => SHARED + %w[gemma],
    "mysql"  => SHARED + %w[gemma mysql],
    "native" => SHARED,
  }
  OPTIONAL = {
    "sqlite" => %w[mysql],
    "pg"     => %w[mysql],
    "mysql"  => [] of String,
    "native" => %w[mysql crystal-audio pg sqlite3],
  }

  LINE_ENDINGS = %w[LF CRLF mixed]
  WRONG_COMMIT = "0" * 40
  UNPINNED     = "  zebra:\n    git: https://github.com/example/zebra.git\n    version: 1.0.0\n    checksum: sha256-v2:#{"a" * 64}\n\n"

  # A local library as Minecart first locks it, without a checksum.
  LOCAL_LIBRARY = "  helper:\n    path: ../helper\n    version: 0.1.0\n\n"
  NOTICE        = "# NOTICE: This lockfile contains some overrides from /work/my_app/shard.override.yml\n"

  # Every kind of source and version that Minecart v2025.11.25.15 writes for a shard we
  # do not pin. A release keeps its bare version; a branch, a tag asked for by name and a
  # commit all become the version with the commit behind it. The line numbers are those of
  # its src/ folder. Minecart writes each value as it stands, without quotes around it.
  WRITTEN_FORMS = {
    "a git release (resolvers/git.cr:189)"                        => {"git: https://github.com/example/zebra.git", "1.2.0"},
    "a git prerelease (resolvers/git.cr:189)"                     => {"git: https://github.com/example/zebra.git", "1.2.0-rc.1"},
    "a git branch, tag or commit (resolvers/git.cr:204)"          => {"git: https://gitlab.com/example/zebra.git", "1.2.0+git.commit.#{"c" * 40}"},
    "a git address over SSH (resolvers/git.cr:131)"               => {"git: git@example.com:team/zebra.git", "1.2.0"},
    "an hg release (resolvers/hg.cr:143)"                         => {"hg: https://hg.example.com/zebra", "1.2.0"},
    "an hg branch, bookmark, tag or commit (resolvers/hg.cr:204)" => {"hg: https://hg.example.com/zebra", "1.2.0+hg.commit.#{"c" * 40}"},
    "a fossil release (resolvers/fossil.cr:109)"                  => {"fossil: https://fossil.example.com/zebra", "1.2.0"},
    "a fossil branch, tag or commit (resolvers/fossil.cr:196)"    => {"fossil: https://fossil.example.com/zebra", "1.2.0+fossil.commit.#{"c" * 64}"},
    "a path (resolvers/path.cr:6)"                                => {"path: ../zebra", "1.2.0"},
    "a path with spaces and quotes (lock.cr:82)"                  => {"path: ../Zoe's \"striped\" zebra", "1.2.0"},
  }

  # Minecart writes each value as it stands (lock.cr:82-85) and reads the lock back as
  # YAML (lock.cr:20, dependency.cr:25). For these values YAML takes a part as a comment,
  # a quotation or another mark, reads an empty text, or reads nothing at all. Minecart
  # then refuses its own lock with --frozen, so the decision refuses it too.
  READ_DIFFERENTLY = {
    "\"\"", "''", "../zebra #2", "#zebra", "# zebra", "\"../zebra\"", "'../zebra'", "[zebra]", "{zebra}", "]zebra", "}zebra",
    "&zebra", "*zebra", "!zebra", "|", ">", "%zebra", "@zebra", "`zebra`", ",zebra", "zebra: striped", "zebra:", ":", ": zebra", "-",
    "- zebra", "?", "? zebra", "a\u{80}b", "a\u{85}b", "a\u{9f}b", "a\u{2028}b", "a\u{2029}b", "a\u{fffe}b", "a\u{ffff}b",
  }
  READ_AS_WRITTEN = {
    "../zebra#2", "./#zebra", "../Zoe's \"striped\" zebra", "-zebra", "?zebra", ":zebra", "C:\\zebra", "~/zebra", "~", "../[zebra]",
    "a,b", ".", "a\u{a0}b", "a\u{2027}b", "a\u{202a}b", "a\u{feff}b", "a\u{fffd}b", "../zébra", "../\u{1f993}",
  }

  # One kind of app on one platform, with one way of ending lines.
  record World, app : String, platform : Platform, line_ending : String do
    def compares_values? : Bool
      platform != Platform::Windows
    end

    def text_of(lock : String) : String
      case line_ending
      when "LF"   then lock
      when "CRLF" then lock.gsub("\n", "\r\n")
      else
        number = 0_u8
        lock.gsub("\n") { (number += 1).odd? ? "\r\n" : "\n" }
      end
    end
  end

  WORLDS = REQUIRED.keys.flat_map do |app|
    Platform.values.flat_map { |platform| LINE_ENDINGS.map { |line_ending| World.new(app, platform, line_ending) } }
  end

  class_property number_of_cases = 0_u32

  def self.pinned_by_commit?(shard : String) : Bool
    DECLARED.find! { |row| row.name == shard }.pin == "commit"
  end

  def self.address(shard : String) : String
    "https://github.com/#{DECLARED.find! { |row| row.name == shard }.repo}.git"
  end

  def self.with_commit(shard : String) : String
    "#{RECORDED[shard].version}+git.commit.#{RECORDED[shard].commit}"
  end

  # The version Minecart writes: with the commit only where the app pins the commit.
  def self.usual_version(shard : String) : String
    pinned_by_commit?(shard) ? with_commit(shard) : RECORDED[shard].version
  end

  def self.entry(shard : String, version : String = usual_version(shard), checksum : String = RECORDED[shard].checksum, source : String = "git: #{address(shard)}", note : String = "") : String
    "  #{shard}:#{note}\n    #{source}\n    version: #{version}\n    checksum: #{checksum}\n\n"
  end

  # A whole lock in which *changes* replace the entries of the shards they name.
  def self.lock(shards : Array(String), changes : Hash(String, String) = {} of String => String, extra : String = "") : String
    String.build do |text|
      text << "version: 2.0\nshards:\n"
      shards.sort.each { |shard| text << (changes[shard]? || entry(shard)) }
      text << extra
    end
  end

  def self.releases(app : String) : Array(Decision::Release)
    list = app == "native" ? AmberCLI::LIST_OF_PINNED_RELEASES : AmberCLI.list_of_pinned_releases_for(app)
    list.map(&.for_the_lock)
  end

  def self.optional_releases(app : String) : Array(Decision::Release)
    list = app == "native" ? AmberCLI::LIST_OF_OPTIONAL_NATIVE_RELEASES : AmberCLI::LIST_OF_MYSQL_PINNED_RELEASES
    list.map(&.for_the_lock)
  end

  # Answers `nil` for a database the CLI does not know, so that it can be compared too.
  def self.names_of_releases(app : String) : Array(String)?
    releases(app).map(&.shard_name)
  rescue AmberCLI::UnknownDatabaseError
    nil
  end

  # Asks the decision and compares its whole answer.
  def self.expect(world : World, lock : String, expected : Said?, selected_amber : Decision::SelectedAmber? = nil, expected_sources : Hash(String, String) = {} of String => String) : Nil
    expect_exactly(world, world.text_of(lock), expected, selected_amber, expected_sources)
  end

  # The same, for a text whose line endings are part of the case.
  def self.expect_exactly(world : World, lock : String, expected : Said?, selected_amber : Decision::SelectedAmber? = nil, expected_sources : Hash(String, String) = {} of String => String) : Nil
    self.number_of_cases += 1
    refusal = Decision.new(lock, releases(world.app), optional_releases(world.app),
      platform: world.platform, selected_amber: selected_amber, expected_sources: expected_sources).perform
    said = refusal ? {refusal.reason, refusal.shard_name, refusal.message} : nil
    return if said == expected

    fail "#{world.app}, #{world.platform}, #{world.line_ending}: expected #{expected.inspect}, got #{said.inspect} for\n#{lock.inspect}"
  end

  # Walks every world with the shards its lock may carry: the required ones, and the
  # optional ones on top.
  def self.each_world(& : World, Array(String) -> Nil) : Nil
    WORLDS.each do |world|
      required = REQUIRED[world.app]
      yield world, required
      optional = OPTIONAL[world.app]
      yield world, required + optional unless optional.empty?
    end
  end

  def self.each_entry(& : World, Array(String), String -> Nil) : Nil
    each_world { |world, shards| shards.each { |shard| yield world, shards, shard } }
  end

  def self.not_locked(shard : String) : Tuple(String?, String)
    {shard, "shard.lock does not lock #{DISPLAY_NAMES[shard]} at v#{RECORDED[shard].version} (commit #{RECORDED[shard].commit})"}
  end

  def self.other_version(shard : String) : Said
    {Reason::OtherVersion, *not_locked(shard)}
  end

  def self.other_checksum(shard : String) : Said
    {Reason::OtherChecksum, shard, "shard.lock does not record the #{DISPLAY_NAMES[shard]} checksum #{RECORDED[shard].checksum}"}
  end

  def self.repeated_field(shard : String, key : String) : Said
    {Reason::RepeatedField, shard, "shard.lock has more than one #{key} line for #{shard.inspect}"}
  end

  def self.malformed(shard : String, checksum : String) : Said
    quoted = checksum.inspect
    quoted = "#{quoted[0, 80]}..." if quoted.size > 80
    sixty_four_digits = RECORDED.has_key?(shard) ? "sha256-v2:" : "sha256-v2: or sha256:"
    {Reason::MalformedChecksum, shard, "shard.lock records a checksum for #{shard.inspect} that is neither #{sixty_four_digits} with 64 lowercase hex digits nor git-tree: with 40: #{quoted}"}
  end

  def self.missing_checksum(shard : String) : Said
    {Reason::MissingChecksum, shard, "shard.lock records no checksum for #{shard.inspect}"}
  end

  def self.unreadable(number : UInt8, line : String, shard : String? = nil) : Said
    {Reason::UnreadableLine, shard, "shard.lock line #{number} is not a line that Minecart writes: #{line.inspect}"}
  end

  # The refusal for *line*, which stands in *lock* once.
  def self.read_differently(lock : String, line : String, shard : String) : Said
    quoted = line.inspect
    quoted = "#{quoted[0, 80]}..." if quoted.size > 80
    {Reason::ValueReadDifferently, shard, "shard.lock line #{lock.split('\n').index!(line) + 1} has a value that YAML reads differently: #{quoted}"}
  end

  # What YAML itself reads for a value written without quotes, or nil when it reads no text.
  def self.read_by_yaml(value : String) : String?
    fields = YAML::Nodes.parse("zebra: #{value}\nversion: 1.0.0\n").nodes.first?
    return unless fields.is_a?(YAML::Nodes::Mapping) && fields.nodes.size == 4

    scalar = fields.nodes[1]
    scalar.value if scalar.is_a?(YAML::Nodes::Scalar)
  rescue YAML::ParseException
    nil
  end

  # Every text of up to three of these characters, and every one of four of the first five.
  def self.each_short_value(& : String -> Nil) : Nil
    characters = ['a', ' ', '#', ':', '-', '"', '\'', '?', ',', '[', ']', '{', '}', '&', '*', '!', '|', '>', '%', '@', '`', '~', '.', '\\']
    (0..3).each { |size| characters.each_repeated_permutation(size) { |value| yield value.join } }
    characters.first(5).each_repeated_permutation(4) { |value| yield value.join }
  end

  def self.change_last(text : String) : String
    text[0...-1] + (text.ends_with?('0') ? "1" : "0")
  end
end

describe AmberCLI::LockDecision do
  # Only the examples of this file, because other files' examples run between them.
  time_of_the_walk = Time::Span.zero
  around_each do |example|
    started_at = Time.instant
    example.run
    time_of_the_walk += Time.instant - started_at
  end
  Spec.after_suite do
    puts "\nlock decision proof: #{LockProof.number_of_cases} cases in #{time_of_the_walk.total_seconds.round(2)} s"
  end

  describe "the releases it is given" do
    it "are the recorded ones, field by field" do
      list_of_releases = (AmberCLI.list_of_pinned_releases_for("mysql") + AmberCLI::LIST_OF_OPTIONAL_NATIVE_RELEASES).uniq
      list_of_releases.map(&.shard_name).sort!.should eq(LockProof::DECLARED.map(&.name).sort!)
      LockProof::RECORDED.keys.sort!.should eq(LockProof::DECLARED.map(&.name).sort!)
      list_of_releases.each do |release|
        recorded = LockProof::RECORDED[release.shard_name]
        {release.display_name, release.version, release.commit, release.tree, release.checksum, release.pin.to_s.downcase}
          .should eq({LockProof::DISPLAY_NAMES[release.shard_name], recorded.version, recorded.commit, recorded.tree, recorded.checksum,
                      LockProof::DECLARED.find! { |row| row.name == release.shard_name }.pin})
        release.for_the_lock.should eq(LockProof::Decision::Release.new(release.shard_name, release.display_name, recorded.version,
          recorded.commit, recorded.tree, recorded.checksum, LockProof.pinned_by_commit?(release.shard_name)))
      end
    end

    it "are all of those that each kind of app needs, and no other" do
      LockProof::REQUIRED.each { |app, shards| {app, LockProof.names_of_releases(app)}.should eq({app, shards}) }
      AmberCLI::LIST_OF_MYSQL_PINNED_RELEASES.map(&.shard_name).should eq(["mysql"])
      AmberCLI::LIST_OF_OPTIONAL_NATIVE_RELEASES.map(&.shard_name).should eq(LockProof::OPTIONAL["native"])
      expect_raises(AmberCLI::UnknownDatabaseError) { AmberCLI.list_of_pinned_releases_for("oracle") }
    end
  end

  describe "a lock with every release" do
    it "is accepted as Minecart writes it, with or without the last newline and with blank lines" do
      LockProof.each_world do |world, shards|
        lock = LockProof.lock(shards)
        LockProof.expect(world, lock, nil)
        LockProof.expect(world, lock.rstrip, nil)
        LockProof.expect(world, lock.gsub("\n\n", "\n"), nil)
        LockProof.expect(world, lock.gsub("\n", "\n\n"), nil)
        LockProof.expect(world, lock + LockProof::UNPINNED, nil)
      end
    end

    it "may record a version-pinned release by its commit, and any release by its Git tree" do
      LockProof.each_entry do |world, shards, shard|
        LockProof.expect(world, LockProof.lock(shards, {shard => LockProof.entry(shard, version: LockProof.with_commit(shard))}), nil)
        LockProof.expect(world, LockProof.lock(shards, {shard => LockProof.entry(shard, checksum: "git-tree:#{LockProof::RECORDED[shard].tree}")}), nil)
      end
    end
  end

  describe "a lock without a release" do
    it "is refused when the app needs the release, and accepted without an optional one" do
      LockProof.each_entry do |world, shards, shard|
        required = LockProof::REQUIRED[world.app].includes?(shard)
        expected = required ? {LockProof::Reason::ReleaseNotLocked, *LockProof.not_locked(shard)} : nil
        LockProof.expect(world, LockProof.lock(shards - [shard]), expected)
      end
    end
  end

  describe "a lock with another release" do
    it "is refused for another version, another commit or a commit of another length" do
      LockProof.each_entry do |world, shards, shard|
        version = LockProof::RECORDED[shard].version
        commit = LockProof::RECORDED[shard].commit
        [
          "9.9.9", "9.9.9+git.commit.#{commit}", LockProof.change_last(version), "v#{version}",
          "#{version}+git.commit.#{LockProof::WRONG_COMMIT}", "#{version}+git.commit.#{LockProof.change_last(commit)}",
          "#{version}+git.commit.#{commit.rchop}", "#{version}+git.commit.#{commit}0", "#{version}+git.commit.#{commit.upcase}",
          "#{version}+git.commit.", "#{version}+#{commit}", commit,
        ].each do |recorded|
          LockProof.expect(world, LockProof.lock(shards, {shard => LockProof.entry(shard, version: recorded)}), LockProof.other_version(shard))
        end
      end
    end

    it "is refused for a bare version where the app pins the commit" do
      LockProof.each_entry do |world, shards, shard|
        expected = LockProof.pinned_by_commit?(shard) ? LockProof.other_version(shard) : nil
        LockProof.expect(world, LockProof.lock(shards, {shard => LockProof.entry(shard, version: LockProof::RECORDED[shard].version)}), expected)
      end
    end

    it "is refused for another checksum value on macOS and Linux, and accepted on Windows" do
      LockProof.each_entry do |world, shards, shard|
        recorded = LockProof::RECORDED[shard]
        expected = world.compares_values? ? LockProof.other_checksum(shard) : nil
        {LockProof.change_last(recorded.checksum), "sha256-v2:#{"0" * 64}", "git-tree:#{LockProof.change_last(recorded.tree)}", "git-tree:#{recorded.commit}"}.each do |checksum|
          LockProof.expect(world, LockProof.lock(shards, {shard => LockProof.entry(shard, checksum: checksum)}), expected)
        end
      end
    end
  end

  describe "every entry, pinned or not" do
    it "has a well-formed checksum when it has one: 64 or 40 lowercase hex digits after its algorithm" do
      LockProof.each_world do |world, shards|
        {"a" * 64, "0123456789abcdef" * 4}.each do |digits|
          LockProof.expect(world, LockProof.lock(shards, extra: LockProof::UNPINNED.sub("a" * 64, digits)), nil)
        end
        LockProof.expect(world, LockProof.lock(shards, extra: LockProof::UNPINNED.sub("sha256-v2:#{"a" * 64}", "git-tree:#{"b" * 40}")), nil)
        [
          "sha256-v2:#{"a" * 63}", "sha256-v2:#{"a" * 65}", "sha256-v2:#{"A" * 64}", "sha256-v2:#{"g" * 64}", "sha256-v2:#{"a" * 63}F", "sha256-v2:a",
          "git-tree:#{"b" * 39}", "git-tree:#{"b" * 41}", "git-tree:#{"B" * 40}", "git-tree:#{"a" * 64}", "sha256-v2:#{"b" * 40}",
          "sha256:#{"a" * 63}", "sha256:#{"a" * 65}", "sha256:#{"A" * 64}", "sha256:#{"b" * 40}", "sha256-v1:#{"a" * 64}",
          "SHA256-v2:#{"a" * 64}", "a" * 64,
        ].each do |checksum|
          LockProof.expect(world, LockProof.lock(shards, extra: LockProof::UNPINNED.sub("sha256-v2:#{"a" * 64}", checksum)), LockProof.malformed("zebra", checksum))
          shards.each do |shard|
            LockProof.expect(world, LockProof.lock(shards, {shard => LockProof.entry(shard, checksum: checksum)}), LockProof.malformed(shard, checksum))
          end
        end
      end
    end

    it "may keep the sha256: checksum of an earlier Minecart when we do not pin it" do
      checksum = "sha256:#{"a" * 64}"
      LockProof.each_world do |world, shards|
        LockProof.expect(world, LockProof.lock(shards, extra: LockProof::UNPINNED.sub("sha256-v2:#{"a" * 64}", checksum)), nil)
        LockProof.expect(world, LockProof.lock(shards, extra: LockProof::LOCAL_LIBRARY.rstrip + "\n    checksum: #{checksum}\n"), nil)
        shards.each do |shard|
          LockProof.expect(world, LockProof.lock(shards, {shard => LockProof.entry(shard, checksum: checksum)}), LockProof.malformed(shard, checksum))
        end
      end
    end

    it "has each of its lines once, whatever the second one says" do
      LockProof.each_world do |world, shards|
        (shards + ["zebra"]).each do |shard|
          good = shard == "zebra" ? LockProof::UNPINNED : LockProof.entry(shard)
          {"git" => "https://github.com/other/fork.git", "version" => "9.9.9", "checksum" => "broken"}.each do |key, other_value|
            line = good.lines.find! { |candidate| candidate.starts_with?("    #{key}: ") }
            other_line = "    #{key}: #{other_value}"
            {"#{line}\n#{line}", "#{line}\n#{other_line}", "#{other_line}\n#{line}"}.each do |two_lines|
              entry = good.sub(line, two_lines)
              lock = shard == "zebra" ? LockProof.lock(shards, extra: entry) : LockProof.lock(shards, {shard => entry})
              LockProof.expect(world, lock, LockProof.repeated_field(shard, key))
            end
          end
        end
      end
    end

    it "has a version, a source and, unless it is a local folder, a checksum" do
      LockProof.each_world do |world, shards|
        (shards + ["zebra"]).each do |shard|
          good = shard == "zebra" ? LockProof::UNPINNED : LockProof.entry(shard)
          {
            "version"  => {LockProof::Reason::MissingVersion, shard, "shard.lock records no version for #{shard.inspect}"},
            "checksum" => LockProof.missing_checksum(shard),
            "git"      => {LockProof::Reason::MissingSource, shard, "shard.lock records no source for #{shard.inspect}"},
          }.each do |key, expected|
            entry = good.lines.reject(&.starts_with?("    #{key}: ")).join("\n") + "\n"
            lock = shard == "zebra" ? LockProof.lock(shards, extra: entry) : LockProof.lock(shards, {shard => entry})
            LockProof.expect(world, lock, expected)
          end
        end
      end
    end

    it "has exactly one source: git, path, hg or fossil" do
      list_of_keys = %w[git path hg fossil]
      LockProof.each_world do |world, shards|
        source = "    git: https://github.com/example/zebra.git\n"
        list_of_keys.each do |key|
          LockProof.expect(world, LockProof.lock(shards, extra: LockProof::UNPINNED.sub(source, "    #{key}: ../zebra\n")), nil)
          (list_of_keys - [key]).each do |second_key|
            LockProof.expect(world, LockProof.lock(shards, extra: LockProof::UNPINNED.sub(source, "    #{key}: ../zebra\n    #{second_key}: ../other\n")),
              {LockProof::Reason::SeveralSources, "zebra", "shard.lock records more than one source for \"zebra\""})
          end
        end
        LockProof.expect(world, LockProof.lock(shards, extra: LockProof::UNPINNED.sub(source, "    svn: ../zebra\n")),
          {LockProof::Reason::MissingSource, "zebra", "shard.lock records no source for \"zebra\""})
      end
    end

    it "may have a further field once" do
      LockProof.each_entry do |world, shards, shard|
        entry = LockProof.entry(shard).sub("    version:", "    license: MIT\n    version:")
        LockProof.expect(world, LockProof.lock(shards, {shard => entry}), nil)
        LockProof.expect(world, LockProof.lock(shards, {shard => entry.sub("    version:", "    license: MIT\n    version:")}), LockProof.repeated_field(shard, "license"))
      end
    end

    it "stands in the lock once, whatever the second entry says" do
      LockProof.each_world do |world, shards|
        (shards + ["zebra"]).each do |shard|
          good = shard == "zebra" ? LockProof::UNPINNED : LockProof.entry(shard)
          other = good.sub(/version: .*/, "version: 9.9.9")
          overridden = good.sub("  #{shard}:\n", "  #{shard}: # Overridden\n")
          {good + good, good + other, other + good, good + overridden, overridden + good, good + "  #{shard}:\n"}.each do |two_entries|
            lock = shard == "zebra" ? LockProof.lock(shards, extra: two_entries) : LockProof.lock(shards, {shard => two_entries})
            LockProof.expect(world, lock, {LockProof::Reason::RepeatedEntry, shard, "shard.lock has more than one entry for #{shard.inspect}"})
          end
        end
      end
    end
  end

  describe "a local folder, which Minecart can lock without a checksum" do
    it "may leave its checksum out when we do not pin it" do
      LockProof.each_world do |world, shards|
        {LockProof::LOCAL_LIBRARY, LockProof::LOCAL_LIBRARY.sub("  helper:", "  helper: # Overridden")}.each do |entry|
          LockProof.expect(world, LockProof.lock(shards, extra: entry), nil)
          LockProof.expect(world, LockProof.lock(shards, extra: entry + entry.gsub("helper", "other_helper")), nil)
          LockProof.expect(world, LockProof::NOTICE + LockProof.lock(shards, extra: entry), nil)
        end
      end
    end

    it "has one well-formed checksum when it has one" do
      LockProof.each_world do |world, shards|
        with_checksums = ->(list_of_checksums : Array(String)) do
          LockProof.lock(shards, extra: LockProof::LOCAL_LIBRARY.rstrip + "\n" + list_of_checksums.join { |checksum| "    checksum: #{checksum}\n" })
        end
        good = "sha256-v2:#{"a" * 64}"
        LockProof.expect(world, with_checksums.call([good]), nil)
        LockProof.expect(world, with_checksums.call(["git-tree:#{"b" * 40}"]), nil)
        ["broken", "sha256-v2:#{"a" * 63}", "git-tree:#{"B" * 40}"].each do |checksum|
          LockProof.expect(world, with_checksums.call([checksum]), LockProof.malformed("helper", checksum))
        end
        [[good, good], [good, "broken"], ["broken", good]].each do |two_checksums|
          LockProof.expect(world, with_checksums.call(two_checksums), LockProof.repeated_field("helper", "checksum"))
        end
      end
    end

    it "still needs a version and no second source" do
      LockProof.each_world do |world, shards|
        LockProof.expect(world, LockProof.lock(shards, extra: LockProof::LOCAL_LIBRARY.sub("    version: 0.1.0\n", "")),
          {LockProof::Reason::MissingVersion, "helper", "shard.lock records no version for \"helper\""})
        {"git", "hg", "fossil"}.each do |key|
          two_sources = LockProof::LOCAL_LIBRARY.sub("    version:", "    #{key}: ../other\n    version:")
          LockProof.expect(world, LockProof.lock(shards, extra: two_sources), LockProof.missing_checksum("helper"))
        end
      end
    end

    it "is the only source that may: git, hg and fossil need a checksum" do
      LockProof.each_world do |world, shards|
        {"git", "hg", "fossil"}.each do |key|
          LockProof.expect(world, LockProof.lock(shards, extra: LockProof::LOCAL_LIBRARY.sub("path:", "#{key}:")), LockProof.missing_checksum("helper"))
        end
      end
    end

    it "needs a checksum when it stands for a release we pin, required or optional" do
      LockProof.each_entry do |world, shards, shard|
        {"", " # Overridden"}.each do |note|
          entry = LockProof.entry(shard, source: "path: ../#{shard}", note: note).sub(/    checksum: .*\n/, "")
          LockProof.expect(world, LockProof.lock(shards, {shard => entry}), LockProof.missing_checksum(shard))
        end
      end
    end
  end

  describe "a dependency as Minecart v2025.11.25.15 writes it" do
    LockProof::WRITTEN_FORMS.each do |form, (source, version)|
      it "is accepted, plain and overridden: #{form}" do
        LockProof.each_world do |world, shards|
          plain = LockProof.entry("zebra", version: version, checksum: "sha256-v2:#{"a" * 64}", source: source)
          LockProof.expect(world, LockProof.lock(shards, extra: plain), nil)
          LockProof.expect(world, LockProof::NOTICE + LockProof.lock(shards, extra: plain.sub("  zebra:", "  zebra: # Overridden")), nil)
        end
      end
    end

    it "is accepted under any name that Minecart's manual allows" do
      LockProof.each_world do |world, shards|
        {"z", "mysql2", "battery-horse", "under_score", "z" * 50}.each do |name|
          LockProof.expect(world, LockProof.lock(shards, extra: LockProof::UNPINNED.sub("zebra", name)), nil)
        end
      end
    end

    it "is refused under a name outside that manual, which Minecart would write unchecked" do
      LockProof.each_world do |world, shards|
        {"my helper", "team/helper", "zébra"}.each do |name|
          lock = LockProof.lock(shards)
          LockProof.expect(world, lock + LockProof::UNPINNED.sub("zebra", name), LockProof.unreadable(lock.count('\n').to_u8 + 1, "  #{name}:", shards.max))
        end
      end
    end
  end

  describe "a value that YAML does not read as it is written" do
    it "is refused as the source of a shard we do not pin, with and without a checksum" do
      LockProof.each_world do |world, shards|
        {"path", "git", "hg", "fossil"}.each do |key|
          LockProof::READ_DIFFERENTLY.each do |value|
            line = "    #{key}: #{value}"
            with_checksum = LockProof.lock(shards, extra: "  zebra:\n#{line}\n    version: 1.0.0\n    checksum: sha256-v2:#{"a" * 64}\n")
            without_checksum = LockProof.lock(shards, extra: "  zebra:\n#{line}\n    version: 1.0.0\n")
            LockProof.expect(world, with_checksum, LockProof.read_differently(with_checksum, line, "zebra"))
            LockProof.expect(world, without_checksum, LockProof.read_differently(without_checksum, line, "zebra"))
          end
        end
      end
    end

    it "is refused in every line of a release we pin, with and without a checksum" do
      LockProof.each_entry do |world, shards, shard|
        good = LockProof.entry(shard)
        {"\"\"", "../zebra #2", "#zebra"}.each do |value|
          line = "    path: #{value}"
          with_checksum = good.sub(/    git: .*/, line)
          {with_checksum, with_checksum.sub(/    checksum: .*\n/, "")}.each do |entry|
            lock = LockProof.lock(shards, {shard => entry})
            LockProof.expect(world, lock, LockProof.read_differently(lock, line, shard))
          end
        end
        # The right value with a comment behind it is not the right value.
        good.lines.select(&.starts_with?("    ")).each do |good_line|
          line = "#{good_line} # good"
          lock = LockProof.lock(shards, {shard => good.sub(good_line, line)})
          LockProof.expect(world, lock, LockProof.read_differently(lock, line, shard))
        end
        # A checksum without its digits ends in a colon.
        line = "    checksum: sha256-v2:"
        lock = LockProof.lock(shards, {shard => good.sub(/    checksum: .*/, line)})
        LockProof.expect(world, lock, LockProof.read_differently(lock, line, shard))
      end
    end

    it "is no empty path either: Minecart writes none, and we accept none" do
      LockProof.each_world do |world, shards|
        {"    path: ", "    path:"}.each do |line|
          {"", "    checksum: sha256-v2:#{"a" * 64}\n"}.each do |checksum|
            (shards + ["zebra"]).each do |shard|
              entry = "  #{shard}:\n#{line}\n    version: 1.0.0\n#{checksum}"
              lock = shard == "zebra" ? LockProof.lock(shards, extra: entry) : LockProof.lock(shards, {shard => entry})
              LockProof.expect(world, lock, LockProof.unreadable(lock.split('\n').index!(line).to_u8 + 1, line, shard))
            end
          end
        end
      end
    end

    it "is not to be confused with one that only looks unusual" do
      LockProof.each_world do |world, shards|
        LockProof::READ_AS_WRITTEN.each do |value|
          entry = "  zebra:\n    path: #{value}\n    version: 1.0.0\n"
          LockProof.expect(world, LockProof.lock(shards, extra: entry), nil)
          LockProof.expect(world, LockProof.lock(shards, extra: "#{entry}    checksum: sha256-v2:#{"a" * 64}\n"), nil)
        end
      end
    end

    it "is found by the rule exactly where YAML itself finds it" do
      LockProof::READ_DIFFERENTLY.each { |value| {value, LockProof.read_by_yaml(value) == value}.should eq({value, false}) }
      LockProof::READ_AS_WRITTEN.each { |value| {value, LockProof.read_by_yaml(value)}.should eq({value, value}) }

      world = LockProof::WORLDS.first
      shards = LockProof::REQUIRED[world.app]
      number = LockProof.lock(shards).count('\n').to_u8 + 2
      LockProof.each_short_value do |value|
        line = "    path: #{value}"
        lock = LockProof.lock(shards, extra: "  zebra:\n#{line}\n    version: 1.0.0\n")
        expected =
          if value.empty? || value.starts_with?(' ') || value.ends_with?(' ')
            LockProof.unreadable(number, line, "zebra")
          elsif LockProof.read_by_yaml(value) != value
            LockProof.read_differently(lock, line, "zebra")
          end
        LockProof.expect(world, lock, expected)
      end
    end
  end

  describe "an overridden dependency" do
    notice = LockProof::NOTICE

    it "that we pin is held to our release like any other" do
      LockProof.each_entry do |world, shards, shard|
        overridden = ->(version : String, checksum : String) do
          notice + LockProof.lock(shards, {shard => LockProof.entry(shard, version: version, checksum: checksum, note: " # Overridden")})
        end
        version = LockProof.usual_version(shard)
        checksum = LockProof::RECORDED[shard].checksum
        LockProof.expect(world, overridden.call(version, checksum), nil)
        LockProof.expect(world, overridden.call("9.9.9", checksum), LockProof.other_version(shard))
        LockProof.expect(world, overridden.call(version, "sha256-v2:#{"0" * 64}"), world.compares_values? ? LockProof.other_checksum(shard) : nil)
        LockProof.expect(world, overridden.call(version, "broken"), LockProof.malformed(shard, "broken"))
      end
    end

    it "that we do not pin and fetch from a repository needs its checksum like any other" do
      LockProof.each_world do |world, shards|
        overridden = LockProof::UNPINNED.sub("  zebra:", "  zebra: # Overridden")
        LockProof.expect(world, notice + LockProof.lock(shards, extra: overridden), nil)
        LockProof.expect(world, notice + LockProof.lock(shards, extra: overridden.sub(/    checksum: .*\n/, "")),
          LockProof.missing_checksum("zebra"))
        LockProof.expect(world, notice + LockProof.lock(shards, extra: overridden.sub("a" * 64, "a" * 63)), LockProof.malformed("zebra", "sha256-v2:#{"a" * 63}"))
      end
    end

    it "is announced by a notice that changes nothing by itself and stands on the first line only" do
      LockProof.each_world do |world, shards|
        lock = LockProof.lock(shards)
        LockProof.expect(world, notice + lock, nil)
        LockProof.expect(world, "# NOTICE: This lockfile contains some overrides from shard.override.yml\n" + lock, nil)
        must_be_version = "must be \"version: 2.0\", and it is"
        LockProof.expect(world, notice + notice + lock, {LockProof::Reason::MissingHeading, nil, "shard.lock line 2 #{must_be_version} #{notice.chomp.inspect[0, 80]}..."})
        LockProof.expect(world, "\n" + notice + lock, {LockProof::Reason::MissingHeading, nil, "shard.lock line 2 #{must_be_version} #{notice.chomp.inspect[0, 80]}..."})
        LockProof.expect(world, "# NOTICE: another notice\n" + lock, {LockProof::Reason::MissingHeading, nil, "shard.lock line 1 #{must_be_version} \"# NOTICE: another notice\""})
        LockProof.expect(world, lock + "# Overridden\n", LockProof.unreadable(lock.count('\n').to_u8 + 1, "# Overridden", shards.max))
      end
    end
  end

  describe "a text that Minecart does not write" do
    it "is refused at the first line it cannot be" do
      LockProof.each_world do |world, shards|
        lock = LockProof.lock(shards)
        # After the heading there is no entry yet; after the last entry there is one.
        {
          "\tzebra:", " zebra:", "   zebra:", "zebra:", "  zebra: ", "  zebra", "  zebra: 1.0.0", "  zebra:  # Overridden", "  zebra: # overridden",
          "  zebra: # Overridden ", "  ze bra:", "  \"zebra\":", "  :", "version: 2.0", "version: 1.0", "shards:", "packages:", "# a comment", "  # a comment", " ", "    ",
          "\t", "---", "\u{feff}  zebra:", "  zebra:\r  yak:", "  zebra:\u{0}", "- zebra",
        }.each do |line|
          LockProof.expect(world, lock.sub("shards:\n", "shards:\n#{line}\n"), LockProof.unreadable(3, line))
          LockProof.expect(world, lock + line + "\n", LockProof.unreadable(lock.count('\n').to_u8 + 1, line, shards.max))
        end
      end
    end

    it "is refused at the first field line it cannot be" do
      LockProof.each_world do |world, shards|
        lock = LockProof.lock(shards, extra: LockProof::UNPINNED.rstrip + "\n")
        number = lock.count('\n').to_u8 + 1
        {
          "\tlicense: MIT", "   license: MIT", "     license: MIT", "      license: MIT", "    license:", "    license: ", "    license:MIT", "    license:  MIT",
          "    license: MIT ", "    license: MIT\t", "    license: M\tIT", "    license: M\rIT", "    License: MIT", "    my license: MIT", "    my-license: MIT",
          "    1license: MIT", "    license : MIT", "    - MIT", "    license: M\u{1b}[31mIT", "    license: MIT\u{7f}", "    # MIT",
        }.each do |line|
          LockProof.expect(world, lock + line + "\n", LockProof.unreadable(number, line, "zebra"))
        end
        LockProof.expect(world, LockProof.lock(shards).sub("shards:\n", "shards:\n    license: MIT\n"), LockProof.unreadable(3, "    license: MIT"))
      end
    end

    it "is refused for a carriage return that ends no line" do
      LockProof.each_world do |world, shards|
        lock = LockProof.lock(shards)
        LockProof.expect_exactly(world, lock.sub("shards:\n", "shards:\n  zebra:\r\r\n"), LockProof.unreadable(3, "  zebra:\r"))
        LockProof.expect_exactly(world, lock + "  zebra:\r", LockProof.unreadable(lock.count('\n').to_u8 + 1, "  zebra:\r", shards.max))
        LockProof.expect_exactly(world, lock + "\r", LockProof.unreadable(lock.count('\n').to_u8 + 1, "\r", shards.max))
        LockProof.expect_exactly(world, lock.gsub("\n", "\r"), {LockProof::Reason::MissingHeading, nil,
                                                                "shard.lock line 1 must be \"version: 2.0\", and it is #{lock.gsub("\n", "\r").inspect[0, 80]}..."})
      end
    end

    it "is refused without its two headings, in their order" do
      LockProof.each_world do |world, shards|
        entries = LockProof.lock(shards).lchop("version: 2.0\nshards:\n")
        missing = ->(message : String) { {LockProof::Reason::MissingHeading, nil.as(String?), message} }
        first_entry = "  #{shards.min}:".inspect
        LockProof.expect(world, "", missing.call("shard.lock has no \"version: 2.0\" line"))
        LockProof.expect(world, "\n\n", missing.call("shard.lock has no \"version: 2.0\" line"))
        LockProof.expect(world, "version: 2.0\n", missing.call("shard.lock has no \"shards:\" line"))
        LockProof.expect(world, entries, missing.call("shard.lock line 1 must be \"version: 2.0\", and it is #{first_entry}"))
        LockProof.expect(world, "version: 2.0\n" + entries, missing.call("shard.lock line 2 must be \"shards:\", and it is #{first_entry}"))
        LockProof.expect(world, "shards:\n" + entries, missing.call("shard.lock line 1 must be \"version: 2.0\", and it is \"shards:\""))
        LockProof.expect(world, "shards:\nversion: 2.0\n" + entries, missing.call("shard.lock line 1 must be \"version: 2.0\", and it is \"shards:\""))
        LockProof.expect(world, "version: 2.0\nversion: 2.0\nshards:\n" + entries, missing.call("shard.lock line 2 must be \"shards:\", and it is \"version: 2.0\""))
        {"version: 1.0", "version: 2.1", "version: 2", "version: \"2.0\"", "version:  2.0", "version: 2.0 ", "\u{feff}version: 2.0"}.each do |line|
          LockProof.expect(world, "#{line}\nshards:\n" + entries, missing.call("shard.lock line 1 must be \"version: 2.0\", and it is #{line.inspect}"))
        end
      end
    end

    it "is refused when it locks nothing or is no text" do
      LockProof::WORLDS.each do |world|
        nothing = {LockProof::Reason::NoEntries, nil, "shard.lock locks no dependency"}
        LockProof.expect(world, "version: 2.0\nshards:\n", nothing)
        LockProof.expect(world, "version: 2.0\nshards: {}\n", nothing)
        LockProof.expect_exactly(world, LockProof.lock(LockProof::REQUIRED[world.app]) + String.new(Bytes[0xff, 0x0a]),
          {LockProof::Reason::UnreadableText, nil, "shard.lock is not valid UTF-8 text"})
      end
    end

    it "is quoted in a message up to 80 characters" do
      world = LockProof::WORLDS.first
      lock = LockProof.lock(LockProof::REQUIRED[world.app])
      number = lock.count('\n').to_u8 + 1
      # The two quotation marks count.
      {77 => false, 78 => false, 79 => true, 5000 => true}.each do |size, is_cut|
        line = "x" * size
        quoted = is_cut ? "\"#{"x" * 79}..." : "\"#{line}\""
        LockProof.expect(world, lock + line + "\n", {LockProof::Reason::UnreadableLine, LockProof::REQUIRED[world.app].max, "shard.lock line #{number} is not a line that Minecart writes: #{quoted}"})
      end
    end
  end

  describe "expected sources" do
    it "hold each release to its exact Git address" do
      addresses = LockProof::DECLARED.to_h { |row| {row.name, LockProof.address(row.name)} }
      LockProof.each_entry do |world, shards, shard|
        LockProof.expect(world, LockProof.lock(shards), nil, expected_sources: addresses)
        address = addresses[shard]
        {
          "git: https://github.com/other/fork.git", "git: #{address}/", "git: #{address.rchop(".git")}", "git: #{address.sub("https", "http")}",
          "path: #{address}", "hg: #{address}", "fossil: #{address}",
        }.each do |source|
          lock = LockProof.lock(shards, {shard => LockProof.entry(shard, source: source)})
          LockProof.expect(world, lock, {LockProof::Reason::OtherSource, shard, "shard.lock does not take #{LockProof::DISPLAY_NAMES[shard]} from #{address}"}, expected_sources: addresses)
          LockProof.expect(world, lock, nil)
        end
      end
    end
  end

  describe "the commit that a lock records for a shard" do
    it "is the one in the version of its own entry, whatever else the lock holds" do
      LockProof.each_entry do |world, shards, shard|
        commit_in = ->(lock : String) do
          LockProof.number_of_cases += 1
          LockProof::Decision.new(world.text_of(lock), LockProof.releases(world.app), platform: world.platform).recorded_commit(shard)
        end
        commit = LockProof::RECORDED[shard].commit
        good = LockProof.entry(shard, version: LockProof.with_commit(shard))
        other = "    license: extra+git.commit.#{LockProof::WRONG_COMMIT}\n"
        lock_with = ->(entry : String) { LockProof.lock(shards, {shard => entry}) }
        {
          good, good.gsub("\n", "\n\n"), good.sub("    git:", "#{other}    git:"), good.sub("    checksum:", "#{other}    checksum:"),
          good.sub("  #{shard}:", "  #{shard}: # Overridden"),
        }.each { |entry| {entry, commit_in.call(lock_with.call(entry))}.should eq({entry, commit}) }

        version = LockProof::RECORDED[shard].version
        [
          version, "#{version}+git.commit.#{commit.rchop}", "#{version}+git.commit.#{commit}0", "#{version}+git.commit.#{commit.upcase}", "#{version}+hg.commit.#{commit}",
        ].each do |recorded|
          next if recorded.ends_with?("git.commit.#{commit}")
          {recorded, commit_in.call(lock_with.call(LockProof.entry(shard, version: recorded)))}.should eq({recorded, nil})
        end
        commit_in.call(LockProof.lock(shards - [shard])).should be_nil
        commit_in.call(lock_with.call(good + good)).should be_nil
      end
    end
  end

  describe "a selected Amber" do
    chosen = "b" * 40
    selected_with = ->(manifest : String) { LockProof::Decision::SelectedAmber.new(chosen, manifest) }
    selected = selected_with.call("name: amber\nversion: 2.1.0\n")
    entry_with = ->(version : String, checksum : String) { LockProof.entry("amber", version: version, checksum: checksum) }
    any_checksum = "sha256-v2:#{"c" * 64}"
    not_chosen = ->(reason : LockProof::Reason) { {reason, "amber".as(String?), "shard.lock does not lock Amber at v2.1.0 (commit #{chosen})"} }

    it "takes the place of the pinned Amber, with any well-formed checksum" do
      LockProof.each_world do |world, shards|
        ask = ->(version : String, checksum : String, expected : LockProof::Said?) do
          LockProof.expect(world, LockProof.lock(shards, {"amber" => entry_with.call(version, checksum)}), expected, selected)
        end
        ask.call("2.1.0+git.commit.#{chosen}", any_checksum, nil)
        ask.call("2.1.0+git.commit.#{chosen}", "git-tree:#{"d" * 40}", nil)
        ask.call("2.1.0+git.commit.#{chosen}", "sha256-v2:#{"c" * 63}", LockProof.malformed("amber", "sha256-v2:#{"c" * 63}"))
        {"2.1.0", "2.1.1+git.commit.#{chosen}", "2.1.0+git.commit.#{LockProof.change_last(chosen)}", LockProof.with_commit("amber")}.each do |version|
          ask.call(version, any_checksum, not_chosen.call(LockProof::Reason::OtherVersion))
        end
        LockProof.expect(world, LockProof.lock(shards - ["amber"]), not_chosen.call(LockProof::Reason::ReleaseNotLocked), selected)
      end
    end

    it "leaves every other release held to its own rule" do
      LockProof.each_entry do |world, shards, shard|
        next if shard == "amber"
        amber = entry_with.call("2.1.0+git.commit.#{chosen}", any_checksum)
        LockProof.expect(world, LockProof.lock(shards, {"amber" => amber, shard => LockProof.entry(shard, version: "9.9.9")}), LockProof.other_version(shard), selected)
        LockProof.expect(world, LockProof.lock(shards, {"amber" => amber, shard => LockProof.entry(shard, checksum: any_checksum)}),
          world.compares_values? ? LockProof.other_checksum(shard) : nil, selected)
      end
    end

    it "has its version from one unindented version line of its shard.yml, plain or quoted" do
      unreadable_manifest = {LockProof::Reason::UnreadableManifest, "amber", "Amber's shard.yml must have exactly one readable version line"}
      LockProof::WORLDS.each do |world|
        lock = LockProof.lock(LockProof::REQUIRED[world.app], {"amber" => entry_with.call("2.1.0+git.commit.#{chosen}", any_checksum)})
        {
          "version: 2.1.0\n", "version: 2.1.0", "version: \"2.1.0\"\n", "version: '2.1.0'\n", "version: 2.1.0 # next\n", "version: \"2.1.0\" # next\n", "version: '2.1.0' #next\n",
          "version:\t2.1.0\n", "version:  2.1.0  \n", "version: \"2.1.0\"  \n", "name: amber\nversion: 2.1.0\ndependencies:\n  grant:\n    version: 0.1.0\n", "# version: 9.9.9\nversion: 2.1.0\n",
        }.each { |manifest| LockProof.expect(world, lock, nil, selected_with.call(world.text_of(manifest))) }

        {
          "", "name: amber\n", "  version: 2.1.0\n", "version:\n", "version: \n", "version:2.1.0\n", "version : 2.1.0\n", "Version: 2.1.0\n", "version: 2.1.0\nversion: 2.1.0\n",
          "version: 2.1.0\nversion: 2.1.1\n", "version: 2.1.0\nversion:\n", "version: \"2.1.0\n", "version: 2.1.0\"\n", "version: '2.1.0\"\n", "version: 2.1.0#next\n", "version: 2.1.0 next\n",
          "version: 2.1.0\rname: amber\n", "version: # 2.1.0\n",
        }.each { |manifest| LockProof.expect(world, lock, unreadable_manifest, selected_with.call(world.text_of(manifest))) }

        # Joined after its line endings are set, because `gsub` replaces invalid bytes.
        LockProof.expect(world, lock, unreadable_manifest, selected_with.call(String.new(Bytes[0xff, 0x0a]) + world.text_of("version: 2.1.0\n")))
      end
    end
  end

  it "takes its platform from the program it is compiled into" do
    expected = {% if flag?(:win32) %} "Windows" {% elsif flag?(:darwin) %} "MacOS" {% else %} "Linux" {% end %}
    AmberCLI::LockDecision::Platform.of_this_program.to_s.should eq(expected)
  end
end
