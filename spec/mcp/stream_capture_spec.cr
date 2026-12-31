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
  describe "#start" do
    it "reads a stream to its end" do
      capture = captured(IO::Memory.new("ready"))
      capture.text.should eq("ready")
      capture.ended?.should be_true
      capture.read_error.should be_nil
    end

    context "at the boundary" do
      it "reads an empty stream to its end" do
        capture = captured(IO::Memory.new(""))
        capture.text.should eq("")
        capture.ended?.should be_true
      end
    end

    context "just past the boundary" do
      it "keeps what arrived before a read failed and names the failure" do
        capture = captured(FailingStream.new("half"))
        capture.text.should eq("half")
        capture.ended?.should be_false
        capture.read_error.should eq("device gone")
      end

      it "holds at most twice the limit in memory" do
        capture = MeasuredCapture.new(IO::Memory.new("x" * 1_000_000), 10_000_u32)
        capture.start
        capture.finish(5.seconds)
        capture.retained_bytes.should be <= 20_000
        capture.omitted_from_text.should eq(990_000_u64)
      end
    end
  end

  describe "#finish" do
    it "waits for a stream that ends late" do
      IO.pipe do |reader, writer|
        spawn(name: "MCP late writer") do
          sleep 100.milliseconds
          writer << "late"
          writer.close
        end
        capture = captured(reader)
        capture.text.should eq("late")
        capture.read_error.should be_nil
      end
    end

    context "at the boundary" do
      it "needs no patience for a stream that has ended" do
        capture = AmberCLI::MCP::StreamCapture.new(IO::Memory.new("ready"))
        capture.start
        eventually { capture.ended? }.should be_true
        capture.finish(Time::Span.zero)
        capture.read_error.should be_nil
      end
    end

    context "just past the boundary" do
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

  describe "#text" do
    it "keeps the end across every move of the buffer" do
      text = String.build { |io| 20_000.times { |number| io << number << ' ' } }
      captured(IO::Memory.new(text), 100_u32).text.should eq(text[-100..])
    end

    context "at the boundary" do
      it "keeps a stream of exactly the limit whole" do
        captured(IO::Memory.new("12345678")).text.should eq("12345678")
      end
    end

    context "just past the boundary" do
      it "leaves out the first byte of a stream one byte longer" do
        text = captured(IO::Memory.new("123456789")).text
        text.should eq("23456789")
        text.should_not contain("1")
      end

      it "starts at a whole character when the cut falls inside one" do
        captured(IO::Memory.new("é234567é")).text.should eq("234567é")
      end
    end
  end

  describe "#omitted_from_text" do
    it "counts what was dropped while reading" do
      captured(IO::Memory.new("x" * 100_000), 100_u32).omitted_from_text.should eq(99_900_u64)
    end

    context "at the boundary" do
      it "counts nothing up to the limit" do
        captured(IO::Memory.new("")).omitted_from_text.should eq(0_u64)
        captured(IO::Memory.new("12345678")).omitted_from_text.should eq(0_u64)
      end
    end

    context "just past the boundary" do
      it "counts one byte too many, and the rest of a cut character" do
        captured(IO::Memory.new("123456789")).omitted_from_text.should_not eq(0_u64)
        captured(IO::Memory.new("123456789")).omitted_from_text.should eq(1_u64)
        captured(IO::Memory.new("é234567é")).omitted_from_text.should eq(2_u64)
      end
    end
  end
end
