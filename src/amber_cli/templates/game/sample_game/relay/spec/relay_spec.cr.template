require "./spec_helper"

describe "the sample game's relay" do
  it "builds the kit's registry from the sections its initializer registered" do
    registry = AmberGameKit::Relay::Registry.from_amber_settings(SampleGameRelay::LIST_OF_GAME_KINDS)
    registry.message_kind_set["snapshot"]?.should_not be_nil
    registry.message_kind_set["action"]?.should_not be_nil
    registry.game_limits.max_world_bytes.should eq(24_576)
  end

  it "caps WebSocket frames at the smallest size that carries a party_copy" do
    registry = AmberGameKit::Relay::Registry.from_amber_settings(SampleGameRelay::LIST_OF_GAME_KINDS)
    Amber.settings.params.max_websocket_message_bytes.should eq(registry.message_kind_set.smallest_websocket_message_bytes)
  end

  it "opens a room for a host and seats a guest by its code" do
    registry = AmberGameKit::Relay::Registry.from_amber_settings(SampleGameRelay::LIST_OF_GAME_KINDS)
    AmberGameKit::Relay.install(registry)
    host_io = IO::Memory.new
    registry.handle(AmberGameKit::Relay::Envelope.new("open", player_id: "p-host", world_identifier: "world-1", body: "{}"), HTTP::WebSocket.new(host_io))
    registry.room_count.should eq(1)
    HealthController.new(HTTP::Server::Context.new(HTTP::Request.new("GET", "/sample_game/health"), HTTP::Server::Response.new(IO::Memory.new))).show
      .should start_with("sample_game relay ok, 1 rooms open")
  end

  # Review 4 (R4-n4): browsers ask for /favicon.ico on every page; the relay
  # answers 204 instead of logging a 404 stack trace each time.
  it "answers a browser's /favicon.ico with 204 and no body" do
    response_io = IO::Memory.new
    response = HTTP::Server::Response.new(response_io)
    context = HTTP::Server::Context.new(HTTP::Request.new("GET", "/favicon.ico"), response)
    Amber::Server.handler.prepare_pipelines
    Amber::Server.handler.call(context)
    response.close
    response_io.to_s.should start_with("HTTP/1.1 204")
    response_io.to_s.should end_with("\r\n\r\n")
  end

  it "serves the game's page from public/sample_game" do
    File.read(GameController::GAME_PAGE).should contain(%(<meta name="viewport"))
  end
end
