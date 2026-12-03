require "../config/*"
require "./controllers/*"

# Every Log source logs at logging.severity from config/environments/<env>.yml
# (or AMBER_LOGGING_SEVERITY).
Amber.settings.logging.apply_severity_to_log

# The registry reads the kit's settings sections, which the initializer
# registered before config/environments/<env>.yml was read.
AmberGameKit::Relay.install(AmberGameKit::Relay::Registry.from_amber_settings(SampleGameRelay::LIST_OF_GAME_KINDS))
AmberGameKit::Relay.serve
