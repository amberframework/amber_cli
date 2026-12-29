# Answers the deploy health check with the kit's one-line summary, ending
# with the address the relay saw for this request, so a check after a deploy
# proves the 443 route passes the visitor's address through the proxy header.
class HealthController < Amber::Controller::Base
  def show
    AmberGameKit::Relay::HealthSummary.of_request(AmberGameKit::Relay.registry, "sample_game", request).text
  end
end
