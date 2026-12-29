# Serves the game's page at /sample_game/ (the static pipe serves its files
# but never a directory's index page). Amber's router reads /sample_game and
# /sample_game/ as one path, so `index` answers both and sends /sample_game
# on to /sample_game/ itself.
class GameController < Amber::Controller::Base
  GAME_PAGE = "./public/sample_game/index.html"

  def index
    # The page loads css/ and js/ by relative paths, so the browser has to
    # be at /sample_game/: from /sample_game they would resolve under / and 404.
    return redirect_to_trailing_slash unless request.path.ends_with?("/")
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

  private def redirect_to_trailing_slash
    query = request.query
    redirect_to "#{request.path}/#{query ? "?#{query}" : ""}"
  end
end
