require "./spec_helper"

# Delivers its text and then fails, as a stream whose device goes away does.
private class FailingStream < IO
  def initialize(text : String) : Nil
    @source = IO::Memory.new(text)
  end

  def read(slice : Bytes) : Int32
    size = @source.read(slice)
    raise IO::Error.new("device gone") if size.zero?
    size
  end

  def write(slice : Bytes) : Nil
    raise IO::Error.new("read only")
  end
end

# Shows how much of the stream is held in memory.
private class MeasuredCapture < AmberCLI::MCP::StreamCapture
  def retained_bytes : UInt32
    @retained.bytesize.to_u32
  end
end

private def captured(source : IO, retention_limit : UInt32 = 8_u32, patience : Time::Span = 5.seconds) : AmberCLI::MCP::StreamCapture
  capture = AmberCLI::MCP::StreamCapture.new(source, retention_limit)
  capture.start
  within(20.seconds) { capture.finish(patience) }
  capture
end

describe AmberCLI::MCP::StreamCapture do
  it "keeps a short stream whole" do
    capture = captured(IO::Memory.new("ready"))
    capture.text.should eq("ready")
    capture.omitted_from_text.should eq(0_u64)
    capture.ended?.should be_true
    capture.read_error.should be_nil
  end

  context "at the boundary" do
    it "keeps an empty stream and one of exactly the limit" do
      captured(IO::Memory.new("")).text.should eq("")
      capture = captured(IO::Memory.new("12345678"))
      capture.text.should eq("12345678")
      capture.omitted_from_text.should eq(0_u64)
    end
  end

  context "just past the boundary" do
    it "leaves out the first byte of a stream one byte longer than the limit" do
      capture = captured(IO::Memory.new("123456789"))
      capture.text.should eq("23456789")
      capture.omitted_from_text.should eq(1_u64)
      capture.ended?.should be_true
    end

    it "keeps the end across every move of the buffer" do
      text = String.build { |io| 20_000.times { |number| io << number << ' ' } }
      capture = captured(IO::Memory.new(text), 100_u32)
      capture.text.should eq(text[-100..])
      capture.omitted_from_text.should eq(text.bytesize - 100)
    end

    it "holds at most twice the limit in memory" do
      capture = MeasuredCapture.new(IO::Memory.new("x" * 1_000_000), 10_000_u32)
      capture.start
      capture.finish(5.seconds)
      capture.retained_bytes.should be <= 20_000
      capture.omitted_from_text.should eq(990_000_u64)
    end

    it "starts at a whole character when the cut falls inside one" do
      capture = captured(IO::Memory.new("é234567é"))
      capture.text.should eq("234567é")
      capture.omitted_from_text.should eq(2_u64)
    end

    it "keeps what arrived before a read failed and names the failure" do
      capture = captured(FailingStream.new("half"))
      capture.text.should eq("half")
      capture.ended?.should be_false
      capture.read_error.should eq("device gone")
    end

    it "stops waiting for a stream that never ends" do
      IO.pipe do |reader, writer|
        writer << "so far"
        writer.flush
        capture = captured(reader, patience: 200.milliseconds)
        capture.text.should eq("so far")
        capture.ended?.should be_false
        capture.read_error.should eq("a program that left the command's process group still held it open")
      end
    end
  end
end
