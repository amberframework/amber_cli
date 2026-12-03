# Answers the deploy health check with the kit's one-line summary.
class HealthController < Amber::Controller::Base
  def show
    AmberGameKit::Relay::HealthSummary.new(AmberGameKit::Relay.registry, "sample_game").text
  end
end
