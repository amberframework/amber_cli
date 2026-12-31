module AmberCLI::MCP
  # Reads one output stream of a command to its end and keeps the last part.
  #
  # The stream is always read on, so a command never blocks on a full pipe. Only
  # the last *retention_limit* bytes stay in memory, because a command reports
  # what went wrong at the end.
  class StreamCapture
    # How much of a stream one command may add to a tool result.
    DEFAULT_RETENTION_LIMIT = 65_536_u32

    # Bytes read and dropped because newer output took their place.
    @omitted_bytes : UInt64 = 0_u64

    # Why reading stopped before the end of the stream, if it did.
    getter read_error : String?

    # Whether the stream was read to its end.
    getter? ended : Bool = false

    @retained = IO::Memory.new
    @finished = Channel(Nil).new(1)

    # Prepares to read *source*.
    def initialize(@source : IO, @retention_limit : UInt32 = DEFAULT_RETENTION_LIMIT) : Nil
    end

    # Starts reading in a fiber of its own.
    def start : Nil
      spawn(name: "MCP command output") do
        read_to_end
        @finished.send(nil)
      end
    end

    # Waits for the end of the stream, at most for *patience*, and stops reading
    # there. The text read so far is kept either way.
    def finish(patience : Time::Span) : Nil
      select
      when @finished.receive
      when timeout(patience)
        @read_error ||= "a program that left the command's process group still held it open"
        @source.close
      end
    end

    # The retained output, starting at a whole character.
    def text : String
      String.new(@retained.to_slice[first_reported_byte..]).scrub
    end

    # How many bytes of the stream `text` leaves out.
    def omitted_from_text : UInt64
      @omitted_bytes + first_reported_byte
    end

    private def first_reported_byte : UInt32
      bytes = @retained.to_slice
      first = bytes.size.to_u32 - Math.min(bytes.size.to_u32, @retention_limit)
      return first if @omitted_bytes + first == 0

      while first < bytes.size && bytes[first] & 0xC0 == 0x80
        first += 1
      end
      first
    end

    private def read_to_end : Nil
      chunk = Bytes.new(8_192)
      while (size = @source.read(chunk)) > 0
        retain(chunk[0, size])
      end
      @ended = true
    rescue ex : IO::Error
      @read_error ||= ex.message || "the read failed"
    end

    # Lets the buffer grow to twice the limit before it moves, so the cost of
    # moving stays below one copy of each byte.
    private def retain(bytes : Bytes) : Nil
      @retained.write(bytes)
      return if @retained.bytesize <= 2_u64 * @retention_limit

      kept = @retained.to_slice[@retained.bytesize - @retention_limit.to_i32..].dup
      @omitted_bytes += @retained.bytesize - kept.size
      @retained.clear
      @retained.write(kept)
    end
  end
end
