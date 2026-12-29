Amber::Server.configure do
  pipeline :api do
    plug Amber::Pipe::Error.new
    plug Amber::Pipe::SecurityHeaders.new
    plug Amber::Pipe::Logger.new unless Amber.env.production?
  end

  # The game's files live under public/sample_game, so the whole game is
  # served at /sample_game/.
  pipeline :static do
    plug Amber::Pipe::Error.new
    plug Amber::Pipe::SecurityHeaders.new
    plug Amber::Pipe::Static.new("./public")
  end

  routes :api do
    get "/sample_game/health", HealthController, :show
    # Amber's router reads /sample_game and /sample_game/ as one path, so
    # this route takes both; GameController#index sends /sample_game on to
    # /sample_game/.
    get "/sample_game/", GameController, :index
    # Browsers ask for it on every page; the game has no icon.
    get "/favicon.ico", GameController, :no_icon
    websocket "/sample_game/ws", AmberGameKit::Relay::GameSocket
  end

  routes :static do
    get "/*", Amber::Controller::Static, :index
  end
end
