require "spec"
require "../src/amber_cli/git/run_git"

# Proves the stopping and waiting rules of `RunGit` in memory, to the nanosecond: no process is
# started and no clock is read. spec/commands/run_git_spec.cr shows the same rules on
# real processes. scripts/lock_decision_faults.rb shows that this file catches a
# changed limit.
describe AmberCLI::Git::RunGit do
  # Times around both limits, and long after them.
  list_of_times = [0.seconds, 1.nanosecond, 249.milliseconds, 250.milliseconds - 1.nanosecond, 250.milliseconds, 250.milliseconds + 1.nanosecond,
                   251.milliseconds, 2.seconds - 1.nanosecond, 2.seconds, 2.seconds + 1.nanosecond, 1.minute, 1.day]

  number_of_cases = 0
  Spec.after_suite { puts "\ngit wait proof: #{number_of_cases} cases" }

  it "calls the output ended when no stream is open, however late that is noticed" do
    list_of_times.each do |elapsed|
      number_of_cases += 1
      AmberCLI::Git::RunGit.next_step_for_streams(elapsed, 0_u8).ended?.should be_true, elapsed.to_s
    end
  end

  it "waits for an open stream up to and including 250 ms, and gives up 1 ns later" do
    {1_u8, 2_u8}.each do |open_streams|
      list_of_times.each do |elapsed|
        number_of_cases += 1
        expected = elapsed <= 250.milliseconds ? "KeepWaiting" : "GiveUp"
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

  it "allows a Git call 30 seconds, and 1 MiB on each of its two output streams" do
    AmberCLI::Git::RunGit::TIME_LIMIT.should eq(30.seconds)
    AmberCLI::Git::RunGit::STREAM_LIMIT.should eq(1_048_576)
    AmberCLI::Git::RunGit::NUMBER_OF_STREAMS.should eq(2)
  end
end
