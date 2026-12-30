require "../spec_helper"
require "../../src/amber_cli/helpers/decide_watch_action"

private alias Watch = Sentry::DecideWatchAction
private alias Phase = Watch::Phase
private alias Event = Watch::Event
private alias Action = Watch::Action

describe Sentry::DecideWatchAction do
  describe ".next_step" do
    it "permits only the expected moves at every phase and clock boundary" do
      # Each row states the expected result for a signal, a finished build,
      # the last child exiting and the deadline. Earlier ticks always wait.
      list_of_steps = {
        Phase::Building => {
          Event::Signal        => {Phase::Stopping, Action::Terminate},
          Event::BuildFinished => {Phase::Restarting, Action::Terminate},
        },
        Phase::Running => {
          Event::Signal   => {Phase::Stopping, Action::Terminate},
          Event::AppEnded => {Phase::Running, Action::Start},
        },
        Phase::Restarting => {
          Event::Signal   => {Phase::Stopping, Action::Wait},
          Event::AppEnded => {Phase::Running, Action::Start},
          Event::Tick     => {Phase::Restarting, Action::Kill},
        },
        Phase::Stopping => {
          Event::AppEnded => {Phase::Stopped, Action::Finish},
          Event::Tick     => {Phase::Stopping, Action::Kill},
        },
        Phase::Stopped => {} of Event => {Phase, Action},
      }
      Phase.values.each do |phase|
        Event.values.each do |event|
          {5.seconds - 1.nanoseconds, 5.seconds, 5.seconds + 1.nanoseconds}.each do |elapsed|
            expected = list_of_steps[phase][event]? || {phase, Action::Wait}
            expected = {phase, Action::Wait} if event.tick? && elapsed < 5.seconds
            rule = "#{phase} + #{event} at #{elapsed} must yield #{expected}"
            Watch.next_step(phase, event, elapsed).should eq(expected), rule
          end
        end
      end
    end

    context "at the boundary: a build completes as the stop begins" do
      it "waits for the old app even when the build finishes after TERM" do
        phase, action = Watch.next_step(:building, :signal)
        {phase, action}.should eq({Phase::Stopping, Action::Terminate})
        phase, action = Watch.next_step(phase, :build_finished)
        {phase, action}.should eq({Phase::Stopping, Action::Wait})
        Watch.next_step(phase, :app_ended).should eq({Phase::Stopped, Action::Finish})
      end
    end

    context "just past the boundary: a second signal arrives during the restart" do
      it "keeps one deadline and cancels the replacement on repeated signals" do
        phase, action = Watch.next_step(:building, :build_finished)
        action.should eq(Action::Terminate)
        2.times do
          phase, action = Watch.next_step(phase, :signal)
          {phase, action}.should eq({Phase::Stopping, Action::Wait})
        end
        Watch.next_step(phase, :app_ended)[1].should_not eq(Action::Start)
        Watch.next_step(phase, :tick, 5.seconds).should eq({Phase::Stopping, Action::Kill})
        phase, action = Watch.next_step(phase, :app_ended)
        {phase, action}.should eq({Phase::Stopped, Action::Finish})
        Watch.next_step(phase, :signal).should eq({Phase::Stopped, Action::Wait})
      end
    end
  end
end
