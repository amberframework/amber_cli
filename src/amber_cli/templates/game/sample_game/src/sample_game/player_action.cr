require "json"

module SampleGame
  # What a phone asks the world to do. `act` is "stand" (the walker's feet
  # moved to feet_x, feet_y) or "use" (flip the lamp switch).
  struct PlayerAction
    include JSON::Serializable

    getter player_id : String
    getter act : String
    getter feet_x : Float64 = 0.0
    getter feet_y : Float64 = 0.0

    def initialize(@player_id : String, @act : String, @feet_x : Float64 = 0.0, @feet_y : Float64 = 0.0)
    end

    def use? : Bool
      act == "use"
    end

    def stand? : Bool
      act == "stand"
    end
  end

  # The world's answer to one action.
  struct PlayerActionResult
    include JSON::Serializable
    include AmberGameKit::Rules::ActionResult

    getter? accepted : Bool
    getter reason : String

    def initialize(@accepted : Bool, @reason : String = "")
    end
  end
end
