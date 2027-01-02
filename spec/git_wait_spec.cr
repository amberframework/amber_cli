require "spec"
require "../src/amber_cli/git/run_git"

module GitWaitSpec
  # A clock that a test sets: 0 at the start, then each of *list_of_times*, then a minute
  # more at each look. It fails at the tenth look: a wrong wait ends too.
  class Clock
    getter started_at : Time::Instant = Time.instant
    getter times_read : UInt8 = 0_u8

    def initialize(@list_of_times : Array(Time::Span))
      @standstill = 0.seconds
    end

    # From here on every time is *duration* later, as after a standstill of this program.
    def stand_still(duration : Time::Span) : Nil
      @standstill += duration
    end

    def read : Time::Instant
      @times_read += 1
      raise "the wait has not ended after nine looks at the clock" if times_read == 10
      return started_at if times_read == 1
      listed = @list_of_times[times_read - 2]?
      started_at + @standstill + (listed || @list_of_times.last + (times_read - 1 - @list_of_times.size).minutes)
    end
  end

  # A time that leaves a pause of a minute after the look. A wait that then misses what ends the
  # pause has not ended after 20 seconds.
  LONG_BEFORE = -1.minute

  # Gives the other fibers *turns* turns. A look has 10: three fall within it, and 45 end in
  # the pause after it, or several looks later when there is no pause.
  def self.let_others_run(turns : UInt8) : Nil
    turns.times { Fiber.yield }
  end

  # Runs one wait on one scheduler, as `amber` has, so its fibers take turns in a fixed order.
  # *meanwhile* runs in another fiber. Answers the wait's result. A wait that stands still, or
  # ends with an exception, fails the example by name.
  def self.run(clock : Clock, meanwhile : Proc(Nil)?, &wait : Proc(Time::Instant) -> T) : T forall T
    results = Channel(T).new(1)
    Fiber::ExecutionContext::Concurrent.new("one scheduler").spawn do
      spawn { meanwhile.try(&.call) }
      results.send(wait.call(-> { clock.read }))
    ensure
      results.close
    end
    select
    when result = results.receive?
      fail "the wait ended without an answer" if result.nil?
      result
    when timeout(20.seconds)
      fail "the wait has not ended after 20 seconds"
    end
  end
end

# Proves the stopping and waiting rules of `RunGit` in memory, to the nanosecond: no process is
# started and no wait looks at a real clock. spec/commands/run_git_spec.cr stops real processes, also
# when their output ends late. Only this file covers a standstill of this program and a
# Git that is never collected.
describe AmberCLI::Git::RunGit do
  number_of_cases = 0_u8
  Spec.after_suite { puts "\ngit wait proof: #{number_of_cases} cases" }

  it "waits up to and including 2 s, and has no time left 1 ns later" do
    {
      0.seconds                => 2.seconds + 1.nanosecond,
      1.nanosecond             => 2.seconds,
      2.seconds - 1.nanosecond => 2.nanoseconds,
      2.seconds                => 1.nanosecond,
      2.seconds + 1.nanosecond => nil,
      1.minute                 => nil,
      1.day                    => nil,
    }.each do |elapsed, remaining|
      number_of_cases += 1
      AmberCLI::Git::RunGit.remaining_wait(elapsed).should eq(remaining), elapsed.to_s
    end
  end

  # Every order of answers: accepted, all dead (macOS, before Git is collected), one the
  # system should not give, and gone.
  it "sends three KILLs with a pause between them, and ends early only when the group is gone" do
    list_of_answers = [Errno::NONE, Errno::EPERM, Errno::EINVAL, Errno::ESRCH]
    Array.each_product(Array.new(3, list_of_answers)) do |answers|
      number_of_cases += 1
      steps = [] of String
      remaining = answers.dup
      is_gone = AmberCLI::Git::RunGit.send_kills(-> { steps << "KILL"; remaining.shift }, -> : Nil { steps << "pause" })
      expected = case answers.index(Errno::ESRCH)
                 when 0 then ["KILL"]
                 when 1 then ["KILL", "pause", "KILL"]
                 else        ["KILL", "pause", "KILL", "pause", "KILL"]
                 end
      {steps, is_gone}.should eq({expected, answers.includes?(Errno::ESRCH)}), answers.to_s
    end
    AmberCLI::Git::RunGit::KILL_PAUSE.should eq(10.milliseconds)
  end

  # Each wait decides at its first look: the clock is read at the start and once after it. A look
  # has 10 turns; what arrives behind 9 of them comes on the last one.
  {
    {"takes an end that waits behind 3 turns after a standstill", 1.minute, 3_u8},
    {"takes an end that arrives on the last turn after a standstill", 1.minute, 9_u8},
    {"takes the same end at once without a standstill", 0.seconds, 3_u8},
    {"gives up after a standstill when nothing has arrived", 1.minute, nil},
  }.each do |rule, elapsed, turns|
    it "#{rule}: the output" do
      number_of_cases += 1
      clock = GitWaitSpec::Clock.new([elapsed])
      stream_ends = Channel(IO::Error?).new(2)
      arrive = turns ? -> : Nil { GitWaitSpec.let_others_run(turns); 2.times { stream_ends.send(nil) } } : nil
      answer = GitWaitSpec.run(clock, arrive) { |time| AmberCLI::Git::RunGit.wait_for_output(stream_ends, time) }
      {answer, clock.times_read}.should eq({ {!turns.nil?, nil}, 2 })
    end

    # A reader's word about the output limit (nil) comes right before the end.
    it "#{rule}: Git itself" do
      number_of_cases += 1
      clock = GitWaitSpec::Clock.new([elapsed])
      events = Channel(AmberCLI::Git::RunGit::Answer?).new(3)
      arrive = turns ? -> : Nil { GitWaitSpec.let_others_run(turns); events.send(nil); events.send(AmberCLI::Git::RunGit::Answer.new(:failed)) } : nil
      answer = GitWaitSpec.run(clock, arrive) { |time| AmberCLI::Git::RunGit.collected?(events, time) }
      {answer, clock.times_read}.should eq({!turns.nil?, 2})
    end
  end

  it "gives up when only one of the two streams ends on the last turn" do
    number_of_cases += 1
    clock = GitWaitSpec::Clock.new([1.minute])
    stream_ends = Channel(IO::Error?).new(2)
    arrive = -> : Nil { GitWaitSpec.let_others_run(9_u8); stream_ends.send(nil) }
    answer = GitWaitSpec.run(clock, arrive) { |time| AmberCLI::Git::RunGit.wait_for_output(stream_ends, time) }
    {answer, clock.times_read}.should eq({ {false, nil}, 2 })
  end

  it "gives up when only a reader's word about the output limit arrives on the last turn" do
    number_of_cases += 1
    clock = GitWaitSpec::Clock.new([1.minute])
    events = Channel(AmberCLI::Git::RunGit::Answer?).new(3)
    arrive = -> : Nil { GitWaitSpec.let_others_run(9_u8); events.send(nil) }
    answer = GitWaitSpec.run(clock, arrive) { |time| AmberCLI::Git::RunGit.collected?(events, time) }
    {answer, clock.times_read}.should eq({false, 2})
  end

  # The time of a look is the time before it. So a standstill within the look leaves the pause
  # after it, and the end comes in that pause.
  it "waits on after a standstill within a look" do
    number_of_cases += 1
    clock = GitWaitSpec::Clock.new([GitWaitSpec::LONG_BEFORE])
    stream_ends = Channel(IO::Error?).new(2)
    meanwhile = -> : Nil do
      GitWaitSpec.let_others_run(3_u8)
      clock.stand_still(2.minutes)
      GitWaitSpec.let_others_run(42_u8)
      2.times { stream_ends.send(nil) }
    end
    GitWaitSpec.run(clock, meanwhile) { |time| AmberCLI::Git::RunGit.wait_for_output(stream_ends, time) }.should eq({true, nil})
  end

  # The word comes in the first pause. The look after it is 2 s late, so 1 ns is left.
  it "waits only for the rest of its 2 s after a reader's word about the output limit" do
    number_of_cases += 1
    clock = GitWaitSpec::Clock.new([0.seconds, 2.seconds])
    events = Channel(AmberCLI::Git::RunGit::Answer?).new(3)
    meanwhile = -> : Nil { GitWaitSpec.let_others_run(45_u8); events.send(nil) }
    started_at = Time.instant
    GitWaitSpec.run(clock, meanwhile) { |time| AmberCLI::Git::RunGit.collected?(events, time) }.should be_false
    (Time.instant - started_at).should be < 1.second
    clock.times_read.should eq(4)
  end

  {3_u8 => "within a look", 45_u8 => "in the pause after a look"}.each do |turns, moment|
    it "keeps the first error of a reader that arrives #{moment}" do
      number_of_cases += 1
      clock = GitWaitSpec::Clock.new([0.seconds])
      stream_ends = Channel(IO::Error?).new(2)
      meanwhile = -> : Nil do
        GitWaitSpec.let_others_run(turns)
        {"first", "second"}.each { |words| stream_ends.send(IO::Error.new(words)) }
      end
      is_ended, error = GitWaitSpec.run(clock, meanwhile) { |time| AmberCLI::Git::RunGit.wait_for_output(stream_ends, time) }
      {is_ended, error.try(&.message)}.should eq({true, "first"})
    end
  end

  it "allows a Git call 30 seconds, and 1 MiB on each of its two output streams" do
    AmberCLI::Git::RunGit::TIME_LIMIT.should eq(30.seconds)
    AmberCLI::Git::RunGit::STREAM_LIMIT.should eq(1_048_576)
    AmberCLI::Git::RunGit::NUMBER_OF_STREAMS.should eq(2)
  end
end
