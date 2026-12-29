# frozen_string_literal: true

require "fileutils"
require "minitest/autorun"
require "open3"
require "rbconfig"
require "tmpdir"
require_relative "check_macos_minimum"

# Exercise Mach-O inputs and packed programs on every host, including Linux.
class CheckMacMinimumTest < Minitest::Test
  LIMIT = File.read(File.join(__dir__, "macos_minimum")).strip
  FLOOR = MacMinimum.version(LIMIT)

  def setup
    @dir = Dir.mktmpdir
    @input = File.join(@dir, "release")
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def build_command(target = FLOOR, platform = 1)
    [0x32, 24, platform, target, 0x1A0500, 0].pack("L<6")
  end

  def binary(target = FLOOR, kind: 2, commands: [build_command(target)])
    body = commands.join
    [0xFEEDFACF, 0x0100000C, 0, kind, commands.length, body.bytesize, 0, 0].pack("L<8") + body
  end

  def bytes_written
    stream = StringIO.new(String.new)
    yield stream
    stream.string
  end

  def tar(entries, mode = 0o755)
    bytes_written do |stream|
      Gem::Package::TarWriter.new(stream) do |writer|
        entries.each { |name, payload| writer.add_file_simple(name, mode, payload.bytesize) { |io| io.write(payload) } }
      end
    end
  end

  def gzip(bytes)
    bytes_written do |stream|
      writer = Zlib::GzipWriter.new(stream)
      writer.write(bytes)
      writer.finish
    end
  end

  def pack(entries, mode = 0o755)
    File.binwrite(@input, gzip(tar(entries, mode)))
  end

  def member(name, payload)
    body = name.b + payload.b
    "#1/#{name.bytesize}".ljust(16).b + "0".ljust(12) + "0".ljust(6) * 2 + "100644".ljust(8) + body.bytesize.to_s.ljust(10) + "`\n" + body + "\n" * (body.bytesize % 2)
  end

  def assert_check(status, message, mode, *names)
    out = StringIO.new
    result = MacMinimum.main([LIMIT, mode, @input, *names], out, out)
    assert_equal [status, "#{message}\n"], [result, out.string]
  end

  def test_both_sides_of_the_supported_floor_and_known_bad_release
    [0x010000, 0x0E0000, FLOOR].each do |value|
      pack([["amber", binary(value)]])
      assert_check(0, "amber: macOS #{MacMinimum.display(value)}", "archive", "amber")
    end
    [FLOOR + 1, 0x1A0700].each do |value|
      pack([["amber", binary(value)]])
      assert_check(1, "#{@input}: amber: macOS #{MacMinimum.display(value)} exceeds #{LIMIT}", "archive", "amber")
    end
  end

  def test_every_shipped_program_is_required_once_and_executable
    pack([["amber", binary]])
    assert_check(1, "#{@input}: missing program: amber-lsp", "archive", "amber-lsp")
    assert_check(1, "#{@input}: duplicate program request", "archive", "amber", "amber")
    pack([["amber", binary], ["amber", binary]])
    assert_check(1, "amber: macOS #{LIMIT}\n#{@input}: amber: expected one executable file", "archive", "amber")
    pack([["amber", binary], ["amber-lsp", binary(FLOOR + 1)]])
    assert_check(1, "amber: macOS #{LIMIT}\n#{@input}: amber-lsp: macOS #{LIMIT}.1 exceeds #{LIMIT}",
                 "archive", "amber", "amber-lsp")
    pack([["./amber", binary], ["./amber-lsp", binary], ["checksums.txt", "text"]])
    assert_check(0, "amber: macOS #{LIMIT}\namber-lsp: macOS #{LIMIT}", "archive", "amber", "amber-lsp")
    # The person who unpacks the archive owns the files, so the owner's bit decides.
    { 0o744 => true, 0o100 => true, 0o645 => false, 0o654 => false, 0o644 => false }.each do |mode, accepted|
      pack([["amber", binary]], mode)
      expected = accepted ? [0, "amber: macOS #{LIMIT}"] : [1, "#{@input}: amber: expected one executable file"]
      assert_check(*expected, "archive", "amber")
    end
    pack([["amber", ""]])
    assert_check(1, "#{@input}: amber: missing Mach-O header", "archive", "amber")
  end

  def test_a_linked_program_is_refused
    linked = bytes_written do |stream|
      Gem::Package::TarWriter.new(stream) { |writer| writer.add_symlink("amber", "amber-lsp", 0o755) }
    end
    File.binwrite(@input, gzip(linked))
    assert_check(1, "#{@input}: amber: expected one executable file", "archive", "amber")
  end

  def test_a_damaged_archive_is_refused_before_any_program_is_read
    bytes = tar([["amber", binary]])
    [bytes, ""].each do |raw|
      File.binwrite(@input, raw)
      assert_check(1, "#{@input}: not in gzip format", "archive", "amber")
    end

    whole = gzip(bytes)
    {
      whole[0...-8] => "footer is not found",
      whole[0...-1] => "footer is not found",
      whole[0...-8] + "\0".b * 8 => "invalid compressed data -- crc error"
    }.each do |damaged, reason|
      File.binwrite(@input, damaged)
      assert_check(1, "#{@input}: #{reason}", "archive", "amber")
    end

    File.binwrite(@input, gzip(bytes[0, 512]))
    assert_check(1, "#{@input}: amber: truncated member", "archive", "amber")
    [200, 512 + 200, bytes.bytesize - 1].each do |cut|
      File.binwrite(@input, gzip(bytes[0, cut]))
      assert_check(1, "#{@input}: truncated archive", "archive", "amber")
    end
  end

  # Cut the archive after each of its blocks: a header, the member's data, and the
  # two empty blocks at the end. Data of empty bytes looks like those two blocks.
  def assert_every_cut_is_refused(entries, refusals_by_block)
    bytes = tar(entries)
    assert_equal refusals_by_block.length * 512, bytes.bytesize
    refusals_by_block.each_with_index do |(programs, refusal), blocks|
      File.binwrite(@input, gzip(bytes[0, blocks * 512]))
      checked = %w[amber amber-lsp].first(programs).map { |name| "#{name}: macOS #{LIMIT}" }
      assert_check(1, [*checked, "#{@input}: #{refusal}"].join("\n"), "archive", "amber", "amber-lsp")
    end
    File.binwrite(@input, gzip(bytes))
    assert_check(0, "amber: macOS #{LIMIT}\namber-lsp: macOS #{LIMIT}", "archive", "amber", "amber-lsp")
  end

  def test_an_archive_cut_between_blocks_is_refused_at_every_block
    ["x", "\0"].each do |byte|
      assert_every_cut_is_refused(
        [["amber", binary], ["amber-lsp", binary], ["checksums.txt", byte * 600]],
        [
          [0, "truncated archive"], [0, "amber: truncated member"],
          [1, "truncated archive"], [1, "amber-lsp: truncated member"],
          [2, "truncated archive"], [2, "checksums.txt: truncated member"], [2, "checksums.txt: truncated member"],
          [2, "truncated archive"], [2, "truncated archive"]
        ]
      )
    end
  end

  def test_a_cut_after_a_program_that_ends_in_empty_bytes_is_refused
    assert_every_cut_is_refused(
      [["amber", binary], ["amber-lsp", binary + "\0".b * 1024], ["checksums.txt", "x" * 512]],
      [
        [0, "truncated archive"], [0, "amber: truncated member"],
        [1, "truncated archive"], [1, "amber-lsp: truncated member"],
        [1, "amber-lsp: truncated member"], [1, "amber-lsp: truncated member"],
        [2, "truncated archive"], [2, "checksums.txt: truncated member"],
        [2, "truncated archive"], [2, "truncated archive"]
      ]
    )
  end

  # Tar readers skip the rest of a member's last block, whatever it holds.
  def test_the_rest_of_a_members_last_block_may_hold_any_bytes
    bytes = tar([["amber", binary], ["checksums.txt", "text"]])
    bytes.setbyte(3 * 512 + 4, 1)
    File.binwrite(@input, gzip(bytes))
    assert_check(0, "amber: macOS #{LIMIT}", "archive", "amber")
  end

  def test_a_changed_tar_header_is_refused
    bytes = tar([["amber", binary], ["checksums.txt", "text"]])
    second = 512 + 512
    [0, second].product([136, 511]).each do |start, offset|
      changed = bytes.dup
      changed.setbyte(start + offset, changed.getbyte(start + offset) ^ 1)
      File.binwrite(@input, gzip(changed))
      accepted = start.zero? ? "" : "amber: macOS #{LIMIT}\n"
      assert_check(1, "#{accepted}#{@input}: bad tar header checksum", "archive", "amber")
    end
  end

  # Release archives come from `tar`, which rounds the file up with more empty blocks.
  def test_the_end_is_found_after_members_of_every_length
    [0, 1, 511, 512, 513].each do |size|
      bytes = tar([["amber", binary], ["checksums.txt", "x" * size]])
      [bytes, bytes + "\0".b * 512 * 9].each do |whole|
        File.binwrite(@input, gzip(whole))
        assert_check(0, "amber: macOS #{LIMIT}", "archive", "amber")
      end
    end
    File.binwrite(@input, gzip("\0".b * 1024))
    assert_check(1, "#{@input}: missing program: amber", "archive", "amber")
  end

  # Unpacked, an archive is whole blocks of 512 bytes. What follows its end is not read as members.
  def test_data_after_the_end_is_accepted_only_in_whole_blocks
    bytes = tar([["amber", binary]])
    [511, 512, 513].each do |extra|
      File.binwrite(@input, gzip(bytes + "x" * extra))
      whole = extra == 512
      assert_check(whole ? 0 : 1, whole ? "amber: macOS #{LIMIT}" : "#{@input}: truncated archive", "archive", "amber")
    end
    File.binwrite(@input, gzip(bytes + "x"))
    assert_check(1, "#{@input}: truncated archive", "archive", "amber")
    File.binwrite(@input, gzip(bytes) + "x")
    assert_check(0, "amber: macOS #{LIMIT}", "archive", "amber")
  end

  def test_a_header_with_a_size_that_is_no_number_is_refused
    bytes = tar([["amber", binary]])
    bytes[124, 12] = "not a number"
    File.binwrite(@input, gzip(bytes))
    assert_check(1, "#{@input}: \"not a number\" is not an octal string", "archive", "amber")
  end

  # The archive itself is good: it passes until its owner may no longer read it.
  def test_an_archive_that_may_not_be_read_is_refused
    pack([["amber", binary]])
    assert_check(0, "amber: macOS #{LIMIT}", "archive", "amber")
    File.chmod(0, @input)
    assert_check(1, "#{@input}: Permission denied @ rb_sysopen - #{@input}", "archive", "amber")
  end

  def test_library_checks_the_last_object_and_declines_an_empty_library
    prefix = "!<arch>\n".b + member("__.SYMDEF SORTED\0", "index")
    File.binwrite(@input, prefix)
    assert_check(1, "#{@input}: empty static library", "library")
    first = prefix + member("first.o\0", binary(kind: 1))
    File.binwrite(@input, first)
    assert_check(0, "release(first.o): macOS #{LIMIT}", "library")
    File.binwrite(@input, first + member("next.o\0", binary(0x1A0700, kind: 1)))
    assert_check(1, "release(first.o): macOS #{LIMIT}\n#{@input}: release(next.o): macOS 26.7 exceeds #{LIMIT}", "library")
    {
      "x" => "expected a static library",
      prefix + "!" => "invalid library header",
      first.sub("`\n", "`!") => "invalid library header",
      first.sub(" 64 ", " 6x ") => "invalid library header",
      first[0...-1] => "truncated library member",
      (prefix + member("odd", binary(kind: 1)))[0...-1] => "truncated library member",
      prefix + member("x", "").sub("#1/1", "#1/2") => "invalid library name",
      prefix + member("x", "").sub("#1/1", "#1/0") => "invalid library name",
      prefix + member("\xFF", binary(kind: 1)) => "invalid library name"
    }.each do |raw, reason|
      File.binwrite(@input, raw)
      assert_check(1, "#{@input}: #{reason}", "library")
    end
  end

  # An odd member is followed by one more byte. A short name stands in the header itself.
  def test_library_finds_each_member_whatever_its_name_and_length
    names = ["n", "odd", "a" * 10, "b" * 19, "c" * 34, "d" * 44, "e" * 53, "f" * 90]
    objects = names.map { |name| member(name, binary(kind: 1)) }
    lines = names.map { |name| "release(#{name}): macOS #{LIMIT}" }
    File.binwrite(@input, "!<arch>\n".b + objects.join)
    assert_check(0, lines.join("\n"), "library")

    in_header = %w[fifteen_letters sixteen__letters].map { |name| name.ljust(48) + "56".ljust(10) + "`\n" + binary(kind: 1) }
    File.binwrite(@input, "!<arch>\n".b + in_header.join)
    assert_check(0, "release(fifteen_letters): macOS #{LIMIT}\nrelease(sixteen__letters): macOS #{LIMIT}", "library")

    # The first object ends inside its load commands; the next member's bytes are not its own.
    File.binwrite(@input, "!<arch>\n".b + member("short", binary(kind: 1)[0...-8]) + member("next", binary(kind: 1)))
    assert_check(1, "#{@input}: release(short): truncated load commands", "library")
  end

  def test_missing_wrong_and_ambiguous_load_commands
    File.binwrite(@input, binary(kind: 1))
    assert_check(0, "release: macOS #{LIMIT}", "object")
    legacy = [0x24, 16, FLOOR, 0].pack("L<4")
    assert_equal FLOOR, MacMinimum.minimum(binary(commands: [legacy]), 2)
    [1, 2].each do |tools|
      command = [0x32, 24 + 8 * tools, 1, FLOOR, 0x1A0500, tools, *[3, 0x04CE0000] * tools].pack("L<*")
      assert_equal FLOOR, MacMinimum.minimum(binary(commands: [command]), 2)
    end
    [
      [[], "expected one macOS minimum"],
      [[build_command(0)], "expected one macOS minimum"],
      [[build_command(0xFFFF)], "expected one macOS minimum"],
      [[legacy, build_command], "expected one macOS minimum"],
      [[build_command(FLOOR, 2)], "unexpected platform"],
      [[[0x25, 8].pack("L<2")], "unexpected platform"],
      [[[0x2F, 8].pack("L<2")], "unexpected platform"],
      [[[0x30, 8].pack("L<2")], "unexpected platform"],
      [[[0x24, 8].pack("L<2")], "invalid minimum version command"],
      [[[0x32, 8].pack("L<2")], "short build version"],
      [[[0x32, 0].pack("L<2")], "invalid load command size"],
      [[[0x32, 32].pack("L<2") + "\0" * 16], "invalid load command size"],
      [[build_command, "\0" * 7], "missing load command"],
      [[build_command[0...-4] + [1].pack("L<")], "invalid build tool list"]
    ].each do |commands, reason|
      File.binwrite(@input, binary(kind: 1, commands: commands))
      assert_check(1, "#{@input}: release: #{reason}", "object")
    end
    valid = binary(kind: 1)
    [
      ["", "missing Mach-O header"],
      [valid[0, 31], "missing Mach-O header"],
      [binary, "unexpected Mach-O architecture or kind"],
      [valid[0, 4] + [0].pack("L<") + valid[8..-1], "unexpected Mach-O architecture or kind"],
      [valid[0, 16] + [0].pack("L<") + valid[20..-1], "inconsistent load command count"],
      [valid[0, 16] + [2].pack("L<") + valid[20..-1], "missing load command"],
      [valid[0...-1], "truncated load commands"]
    ].each do |raw, reason|
      File.binwrite(@input, raw)
      assert_check(1, "#{@input}: release: #{reason}", "object")
    end
  end

  def test_inputs_and_numeric_limits
    [[], [LIMIT], [LIMIT, "archive", @input], [LIMIT, "object", "x", "y"], [LIMIT, "bad", "x"]].each do |args|
      err = StringIO.new
      assert_equal 64, MacMinimum.main(args, StringIO.new, err)
      assert_equal "#{MacMinimum::USAGE}\n", err.string
    end
    assert_check(1, "#{@input}: missing or linked input", "object")
    File.symlink(__FILE__, @input)
    assert_check(1, "#{@input}: missing or linked input", "object")
    assert_equal 0x0001_0000, MacMinimum.version("1.0")
    assert_equal 0xFFFF_FF00, MacMinimum.version("65535.255")
    assert_equal [0x0009_0A00, 0x000A_0900, 0x0063_6300], %w[9.10 10.9 99.99].map { |raw| MacMinimum.version(raw) }
    ["", "0.0", "1", "1.00", "65536.0", "15.256", "-1.0", "15.0.0", "15.0\n"].each do |raw|
      error = assert_raises(MacMinimum::Refusal, raw.inspect) { MacMinimum.version(raw) }
      assert_equal "invalid macOS minimum", error.message
    end
  end

  def test_the_command_returns_the_status_its_callers_stop_on
    script = File.join(__dir__, "check_macos_minimum.rb")
    {
      FLOOR => ["release: macOS #{LIMIT}\n", "", 0],
      FLOOR + 1 => ["", "#{@input}: release: macOS #{LIMIT}.1 exceeds #{LIMIT}\n", 1]
    }.each do |target, expected|
      File.binwrite(@input, binary(target, kind: 1))
      out, err, result = Open3.capture3(RbConfig.ruby, script, LIMIT, "object", @input)
      assert_equal expected, [out, err, result.exitstatus]
    end
    _, err, result = Open3.capture3(RbConfig.ruby, script)
    assert_equal [64, "#{MacMinimum::USAGE}\n"], [result.exitstatus, err]
  end
end
