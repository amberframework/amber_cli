require "digest/sha256"

require "./create_shared_directory"
require "./index_cache"

module AmberLSP::Lookup
  # Lets one caller at a time build an API index layer, across processes and
  # inside one. The others wait, then read what the first one cached.
  #
  # The lock is an advisory lock on an empty file under the cache root. The
  # system releases it when the caller's process ends for any reason, so a
  # killed lookup leaves nothing to clean up. The files stay: deleting one
  # while another caller waits on it would let two callers build.
  class LockAPIIndexBuild
    LONGEST_WAIT   = 10.minutes
    CHECK_INTERVAL = 50.milliseconds

    # *list_of_identity_parts* names the layer: callers with the same parts take
    # turns. Raises `ArgumentError` when *longest_wait* is negative.
    def initialize(
      @cache_root : String,
      @list_of_identity_parts : Array(String),
      @longest_wait : Time::Span = LONGEST_WAIT,
    )
      raise ArgumentError.new("The longest wait must not be negative, got #{@longest_wait}") if @longest_wait.negative?
    end

    # Yields while holding the lock and returns true. Returns false, without
    # yielding, when another caller still held it after the longest wait.
    def perform(& : ->) : Bool
      CreateSharedDirectory.new(File.dirname(lock_path)).perform
      File.open(lock_path, "a") do |lock_file|
        return false unless took_lock?(lock_file)

        yield
      end
      true
    end

    private def lock_path : String
      File.join(@cache_root, "locks", "#{Digest::SHA256.hexdigest(@list_of_identity_parts.join('\0'))}.lock")
    end

    private def took_lock?(lock_file : File) : Bool
      started_at = Time.instant
      loop do
        begin
          lock_file.flock_exclusive(blocking: false)
          return true
        rescue ex : IO::Error
          raise ex unless held_by_another_caller?(ex)
        end
        return false if started_at.elapsed >= @longest_wait

        sleep CHECK_INTERVAL
      end
    end

    private def held_by_another_caller?(error : IO::Error) : Bool
      case error.os_error
      when Errno::EWOULDBLOCK, Errno::EAGAIN, WinError::ERROR_LOCK_VIOLATION, WinError::ERROR_IO_PENDING
        true
      else
        false
      end
    end
  end
end
