# The kit's settings sections (:game_limits, :tls_listener, :webrtc,
# :game_cost, :client_address), read from config/environments/<env>.yml and
# the matching AMBER_* variables.
AmberGameKit::Relay.register_settings

module SampleGameRelay
  # The sample game sends only the kit's own message kinds (snapshot, action,
  # position, invite, party_copy, ...), so it adds none of its own.
  LIST_OF_GAME_KINDS = [] of AmberGameKit::Relay::MessageKind
end
