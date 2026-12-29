# frozen_string_literal: true

require "rubygems/package"
require "stringio"
require "zlib"

# Check the arm64 macOS minimum on linked inputs or on programs inside a release tarball.
module MacMinimum
  # Apple SDK, mach/machine.h and mach-o/loader.h. Releases are thin arm64.
  MAGIC_64 = 0xFEEDFACF
  ARM64 = 0x0100000C
  OBJECT = 1
  EXECUTABLE = 2
  BUILD_VERSION = 0x32
  VERSION_MIN_MACOSX = 0x24
  VERSION_MIN_OTHER_PLATFORMS = [0x25, 0x2F, 0x30].freeze
  MACOS = 1
  SYMBOL_TABLES = ["__.SYMDEF SORTED", "__.SYMDEF", "/"].freeze
  USAGE = "usage: check_macos_minimum.rb LIMIT (object FILE | library FILE | archive FILE PROGRAM...)"

  class Refusal < StandardError; end

  def self.require_that(condition, message)
    raise Refusal, message unless condition
  end

  def self.version(raw)
    match = /\A([1-9][0-9]{0,4})\.(0|[1-9][0-9]{0,2})\z/.match(raw)
    require_that(match, "invalid macOS minimum")
    major, minor = match.captures.map(&:to_i)
    require_that(major <= 65_535 && minor <= 255, "invalid macOS minimum")
    (major << 16) | (minor << 8)
  end

  def self.display(value)
    patch = value & 255
    "#{value >> 16}.#{(value >> 8) & 255}#{".#{patch}" if patch > 0}"
  end

  # Read the deployment version, independently of the SDK used to link.
  def self.minimum(mach_o, kind)
    require_that(mach_o.bytesize >= 32, "missing Mach-O header")
    magic, cpu, _, file_type, count, size = mach_o.unpack("L<6")
    require_that([magic, cpu, file_type] == [MAGIC_64, ARM64, kind], "unexpected Mach-O architecture or kind")
    pos = 32
    stop = 32 + size
    require_that(stop <= mach_o.bytesize, "truncated load commands")
    found = []
    count.times do
      require_that(pos + 8 <= stop, "missing load command")
      command, length = mach_o.unpack("@#{pos}L<2")
      require_that(length >= 8 && length % 8 == 0 && pos + length <= stop, "invalid load command size")
      if command == BUILD_VERSION
        require_that(length >= 24, "short build version")
        platform, release, _, tools = mach_o.unpack("@#{pos + 8}L<4")
        require_that(platform == MACOS, "unexpected platform")
        require_that(length == 24 + 8 * tools, "invalid build tool list")
        found << release
      elsif command == VERSION_MIN_MACOSX
        require_that(length == 16, "invalid minimum version command")
        found << mach_o.unpack("@#{pos + 8}L<").first
      elsif VERSION_MIN_OTHER_PLATFORMS.include?(command)
        raise Refusal, "unexpected platform"
      end
      pos += length
    end
    require_that(pos == stop, "inconsistent load command count")
    require_that(found.length == 1 && found.first >= 0x10000, "expected one macOS minimum")
    found.first
  end

  def self.check(mach_o, name, kind, limit, out)
    actual = minimum(mach_o, kind)
    require_that(actual <= limit, "macOS #{display(actual)} exceeds #{display(limit)}")
    out.puts "#{name}: macOS #{display(actual)}"
  rescue Refusal => error
    raise Refusal, "#{name}: #{error.message}"
  end

  # Inspect every BSD ar object, including extended member names.
  def self.check_library(library, name, limit, out)
    require_that(library.start_with?("!<arch>\n"), "expected a static library")
    pos = 8
    objects = 0
    while pos < library.bytesize
      header = library.byteslice(pos, 60)
      size_field = header.byteslice(48, 10).to_s
      require_that(header.byteslice(58, 2) == "`\n" && size_field.match?(/\A *[0-9]+ *\z/), "invalid library header")
      size = size_field.to_i
      pos += 60
      stop = pos + size
      require_that(stop + size % 2 <= library.bytesize, "truncated library member")
      member = header.byteslice(0, 16).sub(/ +\z/n, "")
      if member.start_with?("#1/")
        name_length = member[/\A#1\/([0-9]+)\z/n, 1].to_i
        require_that(name_length.between?(1, size), "invalid library name")
        member = library.byteslice(pos, name_length).sub(/\0+\z/n, "")
        pos += name_length
      end
      unless SYMBOL_TABLES.include?(member)
        member = member.dup.force_encoding(Encoding::UTF_8)
        require_that(member.valid_encoding?, "invalid library name")
        check(library.byteslice(pos, stop - pos), "#{name}(#{member})", OBJECT, limit, out)
        objects += 1
      end
      pos = stop + size % 2
    end
    require_that(objects > 0, "empty static library")
  end

  # RubyGems reads tar headers without comparing their checksums.
  def self.require_intact_tar_header(archive, start)
    header = archive.byteslice(start, 512)
    stored = header.byteslice(148, 8)
    actual = header.sum(32) - stored.sum(32) + 8 * 32
    require_that(stored[/[0-7]+/n].to_s.to_i(8) == actual, "bad tar header checksum")
  end

  # Check the files as shipped, without unpacking paths into a workspace.
  # Reading the stream to its end first makes gzip verify its length and CRC.
  def self.check_archive(path, names, limit, out)
    remaining = names.uniq
    require_that(remaining.length == names.length, "duplicate program request")
    packed = Zlib::GzipReader.open(path, &:read)
    require_that(packed.bytesize % 512 == 0, "truncated archive")
    archive = StringIO.new(packed)
    end_of_files = 0
    Gem::Package::TarReader.new(archive).each do |entry|
      require_intact_tar_header(packed, archive.pos - 512)
      name = entry.full_name.sub(%r{\A\./}, "")
      require_that(entry.header.size <= packed.bytesize - archive.pos, "#{name}: truncated member")
      end_of_files = archive.pos + (entry.header.size + 511) / 512 * 512
      next unless names.include?(name)

      require_that(remaining.include?(name) && entry.file? && entry.header.mode & 0o100 != 0,
                   "#{name}: expected one executable file")
      check(entry.read.to_s, name, EXECUTABLE, limit, out)
      remaining.delete(name)
    end
    # Two empty blocks follow the last member; without them, whole members may be missing.
    # They are read at their own place, because a member's data can be empty bytes too.
    require_that(packed.byteslice(end_of_files, 1024) == "\0".b * 1024, "truncated archive")
    require_that(remaining.empty?, "missing program: #{remaining.sort.join(', ')}")
  end

  def self.usage_error?(args)
    return args.length < 4 if args[1] == "archive"

    args.length != 3 || !%w[object library].include?(args[1])
  end

  def self.main(args, out = $stdout, err = $stderr)
    if usage_error?(args)
      err.puts USAGE
      return 64
    end
    raw_limit, mode, path, *names = args
    begin
      limit = version(raw_limit)
      require_that(File.file?(path) && !File.symlink?(path), "missing or linked input")
      case mode
      when "archive" then check_archive(path, names, limit, out)
      when "library" then check_library(File.binread(path), File.basename(path), limit, out)
      else check(File.binread(path), File.basename(path), OBJECT, limit, out)
      end
      0
    rescue Refusal, SystemCallError, IOError, Zlib::Error, ArgumentError, Gem::Package::Error => error
      err.puts "#{path}: #{error.message}"
      1
    end
  end
end

exit MacMinimum.main(ARGV) if $PROGRAM_NAME == __FILE__
