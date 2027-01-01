# frozen_string_literal: true

require "open3"

# The shard.lock of a generated web app, for the scripts that need a value from it.
# scripts/verify_release_lock.cr decides first whether the lock is the one this CLI
# pins. Only an accepted lock is read.
#
#   ReleaseLock.new("shard.lock", "sqlite").entry("gemma")
class ReleaseLock
  Refused = Class.new(StandardError)
  CHECK = File.join(__dir__, "verify_release_lock.cr")

  # The text of the one entry of *shard_name* in *lock*, with plain line endings.
  def self.entry_in(lock, shard_name)
    entries = lock.gsub("\r\n", "\n").scan(/^  #{Regexp.escape(shard_name)}:.*\n(?:    .*(?:\n|\z))+/)
    raise Refused, "shard.lock has #{entries.size} entries for #{shard_name}" unless entries.size == 1

    entries.first.chomp
  end

  def initialize(path, database, compiler: ENV.fetch("CRYSTAL", "crystal-alpha"))
    @path = path
    @database = database
    @compiler = compiler
  end

  def entry(shard_name)
    check
    self.class.entry_in(File.binread(@path).force_encoding(Encoding::UTF_8), shard_name)
  end

  # Returns only when the decision answers exit 0 and exactly LOCK_OK.
  def check
    output, errors, status = Open3.capture3(@compiler, "run", CHECK, "--", @path, @database)
    return if status.exitstatus.zero? && output.gsub("\r\n", "\n") == "LOCK_OK\n"

    refusal = errors[/^LOCK_REFUSED .*$/]
    raise Refused, refusal.chomp if status.exitstatus == 10 && refusal

    raise Refused, "the lock check itself failed (exit #{status.exitstatus})\n#{errors}"
  end
end
