# Serves the game's page at /sample_game/ (the static pipe serves its files
# but never a directory's index page).
class GameController < Amber::Controller::Base
  GAME_PAGE = "./public/sample_game/index.html"

  def index
    response.headers["Cache-Control"] = "no-cache"
    response.content_type = "text/html; charset=utf-8"
    File.read(GAME_PAGE)
  end

  # 204 No Content for a browser's /favicon.ico, so asking for it is not
  # an error (Amber's static pipe would log a 404 with a stack trace).
  def no_icon
    response.status_code = 204
    ""
  end

  def bare_path
    redirect_to "/sample_game/#{request.query ? "?#{request.query}" : ""}"
  end
end
