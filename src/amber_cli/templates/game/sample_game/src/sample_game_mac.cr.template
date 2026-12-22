# The sample game as a native Mac app: the same rules the page runs as
# WebAssembly, compiled natively under the kit's Mac shell. Built by the
# kit's tooling/build_mac_app.rb, which writes build/mac/mac_app_settings.cr
# from config/mac_app.json (and config/bindings.json when there is one).
#
#   Sample Game.app/Contents/MacOS/sample_game [--playtest] [--record PATH] [--report PATH] [--check-save] [--save-root FOLDER]
require "./sample_game"
require "amber_game_kit/mac"
require "../build/mac/mac_app_settings"
require "../mac/sample_game/*"

# AppKit owns the main thread, so log lines are written at once, never by a fiber.
Log.setup(:info, Log::IOBackend.new(dispatcher: :sync))

SampleGame::Mac::PlaySampleGameOnMac.new(SampleGame::Mac::APP_SETTINGS, AmberGameKit::Mac::RunOptions.from_arguments(ARGV)).perform
# Nothing may follow perform: Cmd-Q, logout and the playtest's quit end the
# process inside AppKit's loop (after the game's will_quit), so perform never
# returns on those paths and code here would never run.
