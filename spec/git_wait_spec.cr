require "spec"
require "../src/amber_cli/git/run_git"

module GitWaitSpec
  # Runs one wait on one scheduler, as `amber` has, so its fibers take turns in a fixed order.
  # The clock says 0, then *elapsed*, then a minute more at each look, and fails at the tenth:
  # a wrong wait ends too.
  # *arrive* comes behind three turns of another fiber.
  # Answers the wait's result and how often it read the clock.
  def self.run(elapsed : Time::Span, arrive : Proc(Nil)?, &wait : Proc(Time::Instant) -> T) : Tuple(T, UInt8) forall T
    started_at = Time.instant
    times_read = 0_u8
    clock = -> do
      times_read += 1
      raise "the wait has not ended after nine looks at the clock" if times_read == 10
      times_read == 1 ? started_at : started_at + elapsed + (times_read - 2).minutes
    end
    results = Channel(T).new(1)
    Fiber::ExecutionContext::Concurrent.new("one scheduler").spawn do
      spawn { 3.times { Fiber.yield }; arrive.try(&.call) }
      results.send(wait.call(clock))
    ensure
      results.close
    end
    {results.receive, times_read}
  end
end

# Proves the stopping and waiting rules of `RunGit` in memory, to the nanosecond: no process is
# started and no real clock is read. spec/commands/run_git_spec.cr stops real processes, also
# when their output ends late. Only this file covers a standstill of this program and a
# Git that is never collected. scripts/lock_decision_faults.rb shows that this file catches
# a changed limit.
describe AmberCLI::Git::RunGit do
  # Times around both limits, and long after them.
  list_of_times = [0.seconds, 1.nanosecond, 10.milliseconds, 100.milliseconds - 1.nanosecond, 100.milliseconds, 100.milliseconds + 1.nanosecond,
                   250.milliseconds + 1.nanosecond, 2.seconds - 1.nanosecond, 2.seconds, 2.seconds + 1.nanosecond, 1.minute, 1.day]

  number_of_cases = 0
  Spec.after_suite { puts "\ngit wait proof: #{number_of_cases} cases" }

  it "calls the output ended when no stream is open, however late that is noticed" do
    list_of_times.each do |elapsed|
      number_of_cases += 1
      AmberCLI::Git::RunGit.next_step_for_streams(elapsed, 0_u8).ended?.should be_true, elapsed.to_s
    end
  end

  it "waits for an open stream up to and including 2 s, and gives up 1 ns later" do
    {1_u8, 2_u8}.each do |open_streams|
      list_of_times.each do |elapsed|
        number_of_cases += 1
        expected = elapsed <= 2.seconds ? "KeepWaiting" : "GiveUp"
        AmberCLI::Git::RunGit.next_step_for_streams(elapsed, open_streams).to_s.should eq(expected), elapsed.to_s
      end
    end
  end

  it "calls Git collected once it is, however late that is noticed" do
    list_of_times.each do |elapsed|
      number_of_cases += 1
      AmberCLI::Git::RunGit.next_step_for_collection(elapsed, true).ended?.should be_true, elapsed.to_s
    end
  end

  it "waits for Git to be collected up to and including 2 s, and gives up 1 ns later" do
    list_of_times.each do |elapsed|
      number_of_cases += 1
      expected = elapsed <= 2.seconds ? "KeepWaiting" : "GiveUp"
      AmberCLI::Git::RunGit.next_step_for_collection(elapsed, false).to_s.should eq(expected), elapsed.to_s
    end
  end

  it "waits after a kill, ends Git alone when it has no group, and reports any other error" do
    # macOS answers EPERM for a group whose programs are all dead and not yet collected.
    expected = {Errno::NONE => "Wait", Errno::EPERM => "Wait", Errno::ESRCH => "EndGitAlone"}
    Errno.each do |error|
      number_of_cases += 1
      AmberCLI::Git::RunGit.step_after_kill(error).to_s.should eq(expected.fetch(error, "Report")), error.to_s
    end
  end

  # An end counts at every time, and only open output is left to explain.
  {
    {0_u8, false} => "",
    {0_u8, true}  => "",
    {1_u8, true}  => " and a program it started still holds its output and may still be running",
    {2_u8, true}  => " and a program it started still holds its output and may still be running",
    {1_u8, false} => " and its output is still open; a program that left Git's group may still be running",
    {2_u8, false} => " and its output is still open; a program that left Git's group may still be running",
  }.each do |(open_streams, is_group_alive), words|
    it "with #{open_streams} open streams and a group that is #{is_group_alive ? "alive" : "empty"} says #{words.empty? ? "nothing more" : words.inspect}" do
      number_of_cases += 1
      leftover = AmberCLI::Git::RunGit.find_leftover(open_streams, is_group_alive)
      AmberCLI::Git::RunGit.words_about(leftover).should eq(words)
    end
  end

  it "counts an end that falls between its two looks, whatever the group said" do
    # The end comes after 0, 1 or 2 looks. Output and group end together.
    {0 => {false, 0_u8}, 1 => {true, 0_u8}, 2 => {true, 2_u8}}.each do |looks_before_the_end, expected|
      number_of_cases += 1
      looks = 0
      ask_group = -> { (looks += 1) <= looks_before_the_end }
      count_open_streams = -> { (looks += 1) <= looks_before_the_end ? 2_u8 : 0_u8 }
      AmberCLI::Git::RunGit.look_at_group_and_output(ask_group, count_open_streams).should eq({expected[0], expected[1]})
    end
  end

  it "calls the group alive only when the system accepts the signal" do
    # So EPERM and ESRCH both mean that nobody is left to end.
    Errno.each do |error|
      number_of_cases += 1
      AmberCLI::Git::RunGit.group_alive?(error).should eq(error == Errno::NONE), error.to_s
    end
  end

  it "gives the other fibers 10 turns before a look counts, and none after the end" do
    (0_u8..12_u8).each do |turns|
      number_of_cases += 2
      AmberCLI::Git::RunGit.another_turn?(turns, false).should eq(turns <= 9), turns.to_s
      AmberCLI::Git::RunGit.another_turn?(turns, true).should be_false, turns.to_s
    end
  end

  # Each wait decides at its first look: the clock is read at the start and once after it.
  {
    {"takes an end that waits behind three turns after a standstill", 1.minute, true},
    {"gives up after a standstill when nothing has arrived", 1.minute, false},
    {"takes the same end at once without a standstill", 0.seconds, true},
  }.each do |rule, elapsed, arrives|
    it "#{rule}: the output" do
      number_of_cases += 1
      stream_ends = Channel(IO::Error?).new(2)
      arrive = arrives ? -> : Nil { 2.times { stream_ends.send(nil) } } : nil
      answer = GitWaitSpec.run(elapsed, arrive) do |clock|
        AmberCLI::Git::RunGit.wait_for_streams(stream_ends, Time.instant, false, clock) { Errno::ESRCH }
      end
      leftover = arrives ? AmberCLI::Git::RunGit::Leftover::Nothing : AmberCLI::Git::RunGit::Leftover::OpenOutput
      answer.should eq({ {leftover, nil}, 2 })
    end

    it "#{rule}: Git itself" do
      number_of_cases += 1
      events = Channel(AmberCLI::Git::RunGit::Answer?).new(3)
      # A reader's word about the output limit comes first and does not count.
      arrive = arrives ? -> : Nil { events.send(nil); events.send(AmberCLI::Git::RunGit::Answer.new(:failed)) } : nil
      GitWaitSpec.run(elapsed, arrive) { |clock| AmberCLI::Git::RunGit.collected?(events, clock) }.should eq({arrives, 2})
    end
  end

  it "sends another KILL up to and including 100 ms after the last, and only asks 1 ns later" do
    list_of_times.each do |elapsed|
      number_of_cases += 1
      AmberCLI::Git::RunGit.kill_again?(elapsed).should eq(elapsed <= 100.milliseconds), elapsed.to_s
    end
    AmberCLI::Git::RunGit::KILL_PAUSE.should eq(10.milliseconds)
  end

  it "allows a Git call 30 seconds, and 1 MiB on each of its two output streams" do
    AmberCLI::Git::RunGit::TIME_LIMIT.should eq(30.seconds)
    AmberCLI::Git::RunGit::STREAM_LIMIT.should eq(1_048_576)
    AmberCLI::Git::RunGit::NUMBER_OF_STREAMS.should eq(2)
  end
end
