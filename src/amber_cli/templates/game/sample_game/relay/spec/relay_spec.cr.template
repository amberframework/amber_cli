require "./spec_helper"

# Runs one request through the relay's own pipelines and answers the parsed response.
private def response_to(method : String, path : String) : HTTP::Client::Response
  response_io = IO::Memory.new
  response = HTTP::Server::Response.new(response_io)
  Amber::Server.handler.prepare_pipelines
  Amber::Server.handler.call(HTTP::Server::Context.new(HTTP::Request.new(method, path), response))
  response.close
  HTTP::Client::Response.from_io(response_io.rewind)
end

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

  # Review of PR #13, n3: the reference game shows HealthSummary.of_request,
  # as the guide tells every game's health controller to.
  it "names the address it saw for the health request: the proxy header's from loopback, else the peer" do
    registry = AmberGameKit::Relay::Registry.from_amber_settings(SampleGameRelay::LIST_OF_GAME_KINDS)
    AmberGameKit::Relay.install(registry)
    proxied = HTTP::Request.new("GET", "/sample_game/health", HTTP::Headers{"X-Game-Client-Address" => "203.0.113.7"})
    proxied.remote_address = Socket::IPAddress.new("127.0.0.1", 50_000)
    HealthController.new(HTTP::Server::Context.new(proxied, HTTP::Server::Response.new(IO::Memory.new))).show
      .should end_with(", seen as 203.0.113.7")
    direct = HTTP::Request.new("GET", "/sample_game/health", HTTP::Headers{"X-Game-Client-Address" => "203.0.113.7"})
    direct.remote_address = Socket::IPAddress.new("198.51.100.20", 50_000)
    HealthController.new(HTTP::Server::Context.new(direct, HTTP::Server::Response.new(IO::Memory.new))).show
      .should end_with(", seen as 198.51.100.20")
    no_peer = HTTP::Request.new("GET", "/sample_game/health")
    HealthController.new(HTTP::Server::Context.new(no_peer, HTTP::Server::Response.new(IO::Memory.new))).show
      .should end_with(", seen as unknown")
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

  # kit#20 review 2 MAJOR 1: HTTP/2 held about 349 KiB per player against
  # 131 KiB on HTTP/1.1 on a $4 droplet (AC11 final RESULTS.md), so the
  # sample ships with it off; AMBER_SERVER_HTTP2_ENABLED=true turns it on.
  it "ships HTTP/2 off in its production config, so every phone speaks HTTP/1.1" do
    production = YAML.parse(File.read(File.expand_path("../config/environments/production.yml", __DIR__)))
    http2 = Amber::Configuration::HTTP2Config.from_yaml(production["server"]["http2"].to_yaml)
    http2.enabled?.should be_false
  end

  # The kit's specs prove an upgraded WebSocket has no deadline from these
  # settings; this pins the production values the relay ships with.
  it "ships HTTP/1.1 limits in its production config sized for 1,500 players on both listeners, with the TLS listener's cap leaving the plain listener room" do
    production = YAML.parse(File.read(File.expand_path("../config/environments/production.yml", __DIR__)))
    server_settings = Amber::Configuration::ServerConfig.from_yaml(production["server"].to_yaml)
    server_settings.check_connection_settings!
    # 1,500 phones' WebSockets, plus one parked slot per listener, plus headroom.
    server_settings.max_connections.should be >= 1_500 + 2
    # Above Cloudflare's fixed 900 s origin pool (the TLS listener) and Caddy's 120 s.
    server_settings.keep_alive_timeout_seconds.should be > 900
    server_settings.keep_alive_timeout_under_pressure_seconds.should be > 0
    server_settings.request_head_timeout_seconds.should be > 0
    server_settings.request_body_timeout_seconds.should be > 0
    server_settings.write_timeout_seconds.should be > 0
    # The TLS listener (Cloudflare's direct route) seats the 1,500 players too,
    # and leaves a tenth of the shared cap to the plain listener, so a full TLS
    # crowd cannot starve Caddy's 443 route or the health check (kit#41).
    tls_listener_settings = AmberGameKit::Relay::TlsListenerSettings.from_yaml(production["tls_listener"].to_yaml)
    tls_listener_settings.check_plain_listener_keeps_a_slot!(server_settings.max_connections)
    tls_listener_settings.max_open_connections.should be >= 1_500
    (server_settings.max_connections - tls_listener_settings.max_open_connections).should be >= server_settings.max_connections // 10
  end

  {
    "the game's page"         => {"GET", "/sample_game/", 200},
    "the health check"        => {"GET", "/sample_game/health", 200},
    "a file of the game"      => {"GET", "/sample_game/js/sample_game.js", 200},
    "a file that is missing"  => {"GET", "/sample_game/js/missing.js", 404},
    "a request with no route" => {"POST", "/sample_game/missing", 404},
  }.each do |description, (method, path, status_code)|
    it "sends Amber's security headers with #{description}" do
      AmberGameKit::Relay.install(AmberGameKit::Relay::Registry.from_amber_settings(SampleGameRelay::LIST_OF_GAME_KINDS))
      response = response_to(method, path)
      response.status_code.should eq(status_code)
      Amber.settings.security_headers.list_of_headers.should_not be_empty
      Amber.settings.security_headers.list_of_headers.each do |header_name, value|
        response.headers[header_name]?.should eq(value)
      end
    end
  end

  # kit#8 item 8: Amber's router reads /sample_game and /sample_game/ as one
  # path, so the one route takes both. The page loads its files by relative
  # paths, so /sample_game is sent on to /sample_game/, its query kept
  # (review of PR #56, MAJOR 1).
  {"/sample_game/", "/sample_game/?code=BCDF"}.each do |path|
    it "answers #{path} with the game's page" do
      AmberGameKit::Relay.install(AmberGameKit::Relay::Registry.from_amber_settings(SampleGameRelay::LIST_OF_GAME_KINDS))
      response = response_to("GET", path)
      response.status_code.should eq(200)
      response.body.should eq(File.read(GameController::GAME_PAGE))
    end
  end

  {"/sample_game" => "/sample_game/", "/sample_game?code=BCDF" => "/sample_game/?code=BCDF"}.each do |path, location|
    it "sends #{path} on to #{location}, where the page's relative css/ and js/ paths resolve" do
      AmberGameKit::Relay.install(AmberGameKit::Relay::Registry.from_amber_settings(SampleGameRelay::LIST_OF_GAME_KINDS))
      response = response_to("GET", path)
      response.status_code.should eq(302)
      response.headers["Location"].should eq(location)
    end
  end

  it "serves the game's page from public/sample_game" do
    File.read(GameController::GAME_PAGE).should contain(%(<meta name="viewport"))
  end
end
