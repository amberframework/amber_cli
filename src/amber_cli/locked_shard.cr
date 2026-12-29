module AmberCLI
  # One entry of a `shard.lock` that `amber new` writes.
  # :nodoc:
  record LockedShard,
    shard_name : String,
    git : String,
    version : String,
    checksum : String

  # Raised when a `shard.lock` is asked for without a shard to lock.
  # :nodoc:
  class EmptyShardLockError < Exception
  end

  # The text of a `shard.lock` that holds *list_of_locked_shards*, byte for byte
  # as Minecart writes it: entries by shard name, a blank line after each.
  # Raises `EmptyShardLockError` for an empty list.
  def self.shard_lock_content(list_of_locked_shards : Array(LockedShard)) : String
    raise EmptyShardLockError.new("A shard.lock needs at least one locked shard") if list_of_locked_shards.empty?

    String.build do |lock|
      lock << "version: 2.0\nshards:\n"
      list_of_locked_shards.sort_by(&.shard_name).each do |shard|
        lock << "  " << shard.shard_name << ":\n"
        lock << "    git: " << shard.git << '\n'
        lock << "    version: " << shard.version << '\n'
        lock << "    checksum: " << shard.checksum << "\n\n"
      end
    end
  end
end
