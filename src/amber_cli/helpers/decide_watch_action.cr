# :nodoc:
module Sentry::DecideWatchAction
  enum Phase
    Building
    Running
    Restarting
    Stopping
    Stopped
  end

  enum Event
    Signal
    BuildFinished
    AppEnded
    Tick
  end

  enum Action
    Wait
    Terminate
    Kill
    Start
    Finish
  end

  # Chooses the next phase and the one action the runner may take.
  # AppEnded means the last owned process has left its group.
  def self.next_step(phase : Phase, event : Event, elapsed : Time::Span = Time::Span.zero) : {Phase, Action}
    case event
    in .signal?
      # A stop cancels a pending launch and preserves any existing TERM deadline.
      case phase
      in .building?, .running? then return {Phase::Stopping, Action::Terminate}
      in .restarting?          then return {Phase::Stopping, Action::Wait}
      in .stopping?, .stopped?
      end
    in .build_finished?
      # Drain the previous app before letting the new build bind its port.
      return {Phase::Restarting, Action::Terminate} if phase.building?
    in .app_ended?
      return {Phase::Stopped, Action::Finish} if phase.stopping?
      return {Phase::Running, Action::Start} if phase.running? || phase.restarting?
    in .tick?
      # Only an outstanding TERM can expire.
      if (phase.stopping? || phase.restarting?) && elapsed >= 5.seconds
        return {phase, Action::Kill}
      end
    end
    {phase, Action::Wait}
  end
end
