require "../amber_cli_spec"
require "../../src/amber_cli/generators/game_app"

# Runs the generated tooling/soak_bot.rb against a pretend page whose walker
# follows the room's walls, from every spot on a 2 px grid where it can stand.
# Prints how many spots it tried and each one the bot judged wrongly.
private WALK_EVERY_SPOT = <<-'RUBY'
  # Stands in for the kit class the bot inherits from; the kit is not installed here.
  module AmberGameKit
    module Tooling
      SoakBot = Struct.new(:soak) do
        def phone
          soak.phone
        end
      end
    end
  end

  require File.join(ARGV[0], "tooling", "soak_bot")

  class PretendPhone
    def initialize(floor, x, y, hears_keys)
      @floor = floor
      @feet = { "x" => x, "y" => y }
      @hears_keys = hears_keys
      @frames = 0
    end

    def eval(expression)
      case expression
      when "spaceRace.feet" then @feet.dup
      when "window.soakFrameCount" then @frames
      end
    end

    def hold_key(arrow, _key_name, seconds)
      step_x, step_y = SpaceRaceRoomFloor::STEP_BY_ARROW.fetch(arrow)
      (seconds * 60).round.times do
        @frames += 1
        x = @feet["x"] + step_x * 64 / 60.0
        y = @feet["y"] + step_y * 64 / 60.0
        @feet = { "x" => x, "y" => y } if @hears_keys && @floor.feet_fit?(x, y)
      end
    end
  end

  class UnhurriedSoakBot < SpaceRaceSoakBot
    private

    def pause(_seconds); end
  end

  Soak = Struct.new(:phone)
  floor = SpaceRaceRoomFloor.new
  spots = (16..176).step(2).to_a.product((16..144).step(2).to_a).select { |x, y| floor.feet_fit?(x, y) }
  wrong = spots.reject do |x, y|
    walks, stuck = [true, false].map { |hears_keys| UnhurriedSoakBot.new(Soak.new(PretendPhone.new(floor, x, y, hears_keys))).check_move["ok"] }
    walks && !stuck
  end
  puts "spots: #{spots.size}, judged wrongly: #{wrong.inspect}"
  RUBY

describe "the generated tooling/soak_bot.rb" do
  it "passes a walker that walks and fails one that is stuck, from every spot in the room" do
    ruby = File::Info.executable?("/usr/bin/ruby") ? "/usr/bin/ruby" : Process.find_executable("ruby")
    next pending!("no ruby on PATH") unless ruby

    SpecHelper.within_temp_directory do |temp_dir|
      project_path = File.join(temp_dir, "space_race")
      AmberCLI::Generators::GameApp.new(project_path, "space_race").generate
      output = IO::Memory.new
      status = Process.run(ruby, ["-e", WALK_EVERY_SPOT, project_path], output: output, error: output)

      status.success?.should be_true, output.to_s
      output.to_s.should match(/\Aspots: [1-9]\d{3}, judged wrongly: \[\]\n\z/)
    end
  end
end
