require "spec"
require "file_utils"
require "../../src/sample_game"
require "amber_game_kit/mac"
require "../../mac/sample_game/*"

# A key table with the given macOS key codes held.
def keyboard_holding(*list_of_codes : UInt16) : LibGameShell::Keyboard
  keyboard = LibGameShell::Keyboard.new
  list_of_codes.each { |code| keyboard.held[code] = 1_u8 }
  keyboard
end

# A fresh folder for one spec's device save, removed after the block.
def with_save_folder(&)
  folder = File.join(Dir.tempdir, "sample-game-mac-#{Random::Secure.hex(6)}")
  yield folder
ensure
  FileUtils.rm_rf(folder) if folder
end

def spec_settings : AmberGameKit::Mac::AppSettings
  AmberGameKit::Mac::AppSettings.new("spec.sample-game", "Sample Game", 3.0, 60)
end
