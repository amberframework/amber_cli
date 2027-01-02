module AmberCLI
  # Decides whether a `shard.lock` records the releases that an app is pinned to.
  #
  # It reads no file and asks nothing about the machine: the caller hands over the
  # texts and names the platform. `amber new`, the release smoke tests and
  # `make verify-lock` in a generated native app all ask it, so a lock gets the
  # same answer and the same words everywhere. A native app carries this file as
  # it stands, so it needs nothing but Crystal's core library.
  #
  # ```
  # refusal = AmberCLI::LockDecision.new(File.read("shard.lock"), required, platform: :linux).perform
  # puts refusal.message if refusal
  # ```
  class LockDecision
    # The platform the lock was written on. A checkout on Windows hashes
    # differently (path separators, `core.autocrlf` and no executable bit), so its
    # checksums must be well formed and their values stay uncompared.
    enum Platform
      MacOS
      Linux
      Windows

      # The platform this program is compiled for.
      def self.of_this_program : Platform
        {% if flag?(:win32) %}
          Windows
        {% elsif flag?(:darwin) %}
          MacOS
        {% else %}
          Linux
        {% end %}
      end

      # Whether the lock of this platform is held to the checksum values of our releases.
      def compares_checksum_values? : Bool
        !windows?
      end
    end

    # Why a lock was refused.
    enum Reason
      UnreadableText
      UnreadableLine
      ValueReadDifferently
      MissingHeading
      NoEntries
      RepeatedEntry
      RepeatedField
      MissingVersion
      MissingChecksum
      MalformedChecksum
      MissingSource
      SeveralSources
      UnreadableManifest
      ReleaseNotLocked
      OtherVersion
      OtherChecksum
      OtherSource
    end

    # One release that a lock is held to. A release that is not *pinned_by_commit*
    # is asked for by version, so the lock may leave its commit out.
    record Release,
      shard_name : String,
      display_name : String,
      version : String,
      commit : String,
      tree : String,
      checksum : String,
      pinned_by_commit : Bool

    # An Amber commit tested in place of the pinned release, with the text of the
    # `shard.yml` at that commit.
    record SelectedAmber, commit : String, manifest : String

    # Why the lock was refused, for which shard, and what to tell the person.
    record Refusal, reason : Reason, shard_name : String?, message : String

    # One dependency in the lock: its name and its fields.
    private record Entry, shard_name : String, values : Hash(String, String)

    private class Refused < Exception
      getter refusal : Refusal

      def initialize(@refusal : Refusal)
        super(@refusal.message)
      end
    end

    private OVERRIDE_NOTICE = /\A# NOTICE: This lockfile contains some overrides from [^\x00-\x1f\x7f]*[^\s\x00-\x1f\x7f]\z/
    private VERSION_HEADING = "version: 2.0"
    private SHARDS_HEADING  = "shards:"
    private EMPTY_SHARDS    = "shards: {}"
    private ENTRY_LINE      = /\A  ([A-Za-z0-9_.-]+):(?: # Overridden)?\z/
    private FIELD_LINE      = /\A    ([a-z][a-z0-9_]*): ([^\s\x00-\x1f\x7f](?:[^\x00-\x1f\x7f]*[^\s\x00-\x1f\x7f])?)\z/

    # A value in which YAML finds a comment, a quotation or another mark, so that
    # Minecart reads something other than what stands in the lock.
    private READ_DIFFERENTLY = /\A[!"#%&'*,>@\[\]`{|}]|\A[-?](?: |\z)|: |:\z| #|[\x{80}-\x{9f}\x{2028}\x{2029}\x{fffe}\x{ffff}]/

    private CHECKSUM    = /\A(?:sha256-v2:[0-9a-f]{64}|git-tree:[0-9a-f]{40})\z/
    private SOURCE_KEYS = {"git", "path", "hg", "fossil"}

    private RECORDED_COMMIT = /\+git\.commit\.([0-9a-f]{40})\z/

    # What Minecart 2025.11.25.8 and earlier wrote. Later ones verify such a
    # checksum and keep it as it stands.
    private EARLIER_CHECKSUM = /\Asha256:[0-9a-f]{64}\z/

    private MANIFEST_VERSION_KEY  = /\Aversion[ \t]*:/
    private MANIFEST_VERSION_LINE = /\Aversion:[ \t]+(?:"([^\s"'#]+)"|'([^\s"'#]+)'|([^\s"'#]+))[ \t]*(?:[ \t]#.*)?\z/

    # The most characters of somebody else's text that a message repeats.
    private LONGEST_QUOTE = 80_u8

    # *optional* releases are checked when the lock carries them. *expected_sources*
    # gives the exact Git address for each shard name it holds.
    def initialize(
      @lock : String,
      @required : Array(Release),
      @optional : Array(Release) = [] of Release,
      *,
      @platform : Platform,
      @selected_amber : SelectedAmber? = nil,
      @expected_sources : Hash(String, String) = {} of String => String,
    )
    end

    # Answers `nil` when the lock is accepted, and why it is refused otherwise.
    def perform : Refusal?
      entries = read_entries
      entries.each_value { |entry| check_fields(entry) }
      (@required + @optional).each do |release|
        entry = entries[release.shard_name]?
        if entry
          check_release(entry, release)
        elsif @required.includes?(release)
          refuse(:release_not_locked, release.shard_name, release_sentence(release, version_of(release), commit_of(release)))
        end
      end
      nil
    rescue refused : Refused
      refused.refusal
    end

    # The commit that the lock records for *shard_name*, read as `perform` reads it.
    # `nil` when it records none, or when the lock is no text that Minecart writes.
    def recorded_commit(shard_name : String) : String?
      entry = read_entries[shard_name]?
      entry.values["version"]?.try(&.[RECORDED_COMMIT, 1]?) if entry
    rescue Refused
      nil
    end

    # Reads the lock line by line. Every line must be one that Minecart writes, and
    # each value one that it reads back as it stands.
    private def read_entries : Hash(String, Entry)
      refuse(:unreadable_text, nil, "shard.lock is not valid UTF-8 text") unless @lock.valid_encoding?

      entries = {} of String => Entry
      entry : Entry? = nil
      list_of_awaited_headings = [VERSION_HEADING, SHARDS_HEADING]
      lines_of(@lock).each_with_index(1_u32) do |line, number|
        next if line.empty? || (number == 1 && OVERRIDE_NOTICE.matches?(line))

        if heading = list_of_awaited_headings.first?
          refuse_empty_lock if heading == SHARDS_HEADING && line == EMPTY_SHARDS
          refuse(:missing_heading, nil, "shard.lock line #{number} must be #{heading.inspect}, and it is #{quote(line)}") unless line == heading
          list_of_awaited_headings.shift
        elsif match = ENTRY_LINE.match(line)
          shard_name = match[1]
          refuse(:repeated_entry, shard_name, "shard.lock has more than one entry for #{quote(shard_name)}") if entries.has_key?(shard_name)
          entry = entries[shard_name] = Entry.new(shard_name, {} of String => String)
        elsif entry && (match = FIELD_LINE.match(line))
          refuse(:repeated_field, entry.shard_name, "shard.lock has more than one #{match[1]} line for #{quote(entry.shard_name)}") if entry.values.has_key?(match[1])
          refuse(:value_read_differently, entry.shard_name, "shard.lock line #{number} has a value that YAML reads differently: #{quote(line)}") if READ_DIFFERENTLY.matches?(match[2])
          entry.values[match[1]] = match[2]
        else
          refuse(:unreadable_line, entry.try(&.shard_name), "shard.lock line #{number} is not a line that Minecart writes: #{quote(line)}")
        end
      end

      if heading = list_of_awaited_headings.first?
        refuse(:missing_heading, nil, "shard.lock has no #{heading.inspect} line")
      end
      refuse_empty_lock if entries.empty?
      entries
    end

    # Each line without its line ending, LF or CRLF. A carriage return anywhere
    # else stays in its line, which then matches no line that Minecart writes.
    private def lines_of(text : String) : Array(String)
      lines = text.split('\n')
      last_line = lines.pop
      lines.map!(&.rchop('\r'))
      lines << last_line
    end

    # Holds an entry to its form. An entry whose one source is `path` and that is
    # no release we pin may leave its checksum out, because Minecart can lock a
    # local folder without one. Every other entry has a checksum, and every one is
    # well formed.
    private def check_fields(entry : Entry) : Nil
      name = entry.shard_name
      pinned = (@required + @optional).any? { |release| release.shard_name == name }
      list_of_sources = SOURCE_KEYS.select { |key| entry.values.has_key?(key) }
      refuse(:missing_version, name, "shard.lock records no version for #{quote(name)}") unless entry.values.has_key?("version")

      if checksum = entry.values["checksum"]?
        check_checksum_form(name, checksum, pinned)
      elsif pinned || list_of_sources != ["path"]
        refuse(:missing_checksum, name, "shard.lock records no checksum for #{quote(name)}")
      end

      refuse(:missing_source, name, "shard.lock records no source for #{quote(name)}") if list_of_sources.empty?
      refuse(:several_sources, name, "shard.lock records more than one source for #{quote(name)}") if list_of_sources.size > 1
    end

    # A release we pin is recorded with a current checksum or its Git tree. Any
    # other entry may also keep an earlier checksum.
    private def check_checksum_form(name : String, checksum : String, pinned : Bool) : Nil
      return if CHECKSUM.matches?(checksum)
      return if !pinned && EARLIER_CHECKSUM.matches?(checksum)

      sixty_four_digits = pinned ? "sha256-v2:" : "sha256-v2: or sha256:"
      refuse(:malformed_checksum, name, "shard.lock records a checksum for #{quote(name)} that is neither #{sixty_four_digits} with 64 lowercase hex digits nor git-tree: with 40: #{quote(checksum)}")
    end

    # Holds one entry to its release: version and commit, then source, then checksum.
    private def check_release(entry : Entry, release : Release) : Nil
      version = version_of(release)
      commit = commit_of(release)
      accepted_versions = ["#{version}+git.commit.#{commit}"]
      accepted_versions << version unless release.pinned_by_commit
      unless accepted_versions.includes?(entry.values["version"])
        refuse(:other_version, release.shard_name, release_sentence(release, version, commit))
      end

      if address = @expected_sources[release.shard_name]?
        unless entry.values["git"]? == address
          refuse(:other_source, release.shard_name, "shard.lock does not take #{release.display_name} from #{address}")
        end
      end

      return if !@platform.compares_checksum_values? || selected(release)
      unless {release.checksum, "git-tree:#{release.tree}"}.includes?(entry.values["checksum"]?)
        refuse(:other_checksum, release.shard_name, "shard.lock does not record the #{release.display_name} checksum #{release.checksum}")
      end
    end

    private def selected(release : Release) : SelectedAmber?
      @selected_amber if release.shard_name == "amber"
    end

    private def commit_of(release : Release) : String
      selected(release).try(&.commit) || release.commit
    end

    private def version_of(release : Release) : String
      selected = selected(release)
      selected ? manifest_version(selected.manifest) : release.version
    end

    # The version in a `shard.yml`: one unindented `version:` line, plain or quoted.
    private def manifest_version(manifest : String) : String
      if manifest.valid_encoding?
        version_lines = lines_of(manifest).select { |line| MANIFEST_VERSION_KEY.matches?(line) }
        if version_lines.size == 1 && (match = MANIFEST_VERSION_LINE.match(version_lines.first))
          version = match[1]? || match[2]? || match[3]?
          return version if version
        end
      end
      refuse(:unreadable_manifest, "amber", "Amber's shard.yml must have exactly one readable version line")
    end

    private def release_sentence(release : Release, version : String, commit : String) : String
      "shard.lock does not lock #{release.display_name} at v#{version} (commit #{commit})"
    end

    private def refuse_empty_lock : NoReturn
      refuse(:no_entries, nil, "shard.lock locks no dependency")
    end

    # Repeats text from a file safely: escaped, and cut to a fixed length.
    private def quote(text : String) : String
      quoted = text.inspect
      quoted.size > LONGEST_QUOTE ? "#{quoted[0, LONGEST_QUOTE]}..." : quoted
    end

    private def refuse(reason : Reason, shard_name : String?, message : String) : NoReturn
      raise Refused.new(Refusal.new(reason, shard_name, message))
    end
  end
end
