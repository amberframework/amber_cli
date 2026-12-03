require "json"

module SampleGame
  # One seat's player: who it is, where its feet stand, in world pixels, and
  # how many times this player used the switch.
  struct Walker
    include JSON::Serializable

    getter player_id : String
    getter feet_x : Float64
    getter feet_y : Float64
    # Saves written before walkers kept their own count read as 0.
    getter use_count : Int64 = 0_i64

    def initialize(@player_id : String, @feet_x : Float64, @feet_y : Float64, @use_count : Int64 = 0_i64)
    end

    def standing_at(feet_x : Float64, feet_y : Float64) : Walker
      Walker.new(player_id, feet_x, feet_y, use_count)
    end

    def having_used_the_switch : Walker
      Walker.new(player_id, feet_x, feet_y, use_count + 1)
    end
  end
end
