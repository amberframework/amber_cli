require "json"

module SampleGame
  # The whole game state the host runs and sends out: every walker, the lamp
  # and how often the switch was used.
  class World
    include JSON::Serializable
    include AmberGameKit::Rules::World(PlayerAction)

    MAX_WALKERS = 8
    # A walker is moved by the page through the kit's step export, so a
    # "stand" more than this far from where it stood is refused.
    MAX_STRIDE = 48.0

    getter list_of_walkers : Array(Walker) = [] of Walker
    getter? lamp_lit : Bool = false
    getter use_count : Int64 = 0_i64
    getter elapsed_ms : Float64 = 0.0

    def initialize
    end

    def self.action_set : AmberGameKit::Input::ActionSet
      AmberGameKit::Input::ActionSet.new.axis2(:move).axis1(:steer).button(:use).tap_target(:walk_to)
    end

    def advance(elapsed_ms : Float64) : Nil
      @elapsed_ms += elapsed_ms
    end

    def apply(action : PlayerAction) : PlayerActionResult
      return PlayerActionResult.new(false, "No player named") if action.player_id.empty?
      if action.use?
        flip_lamp(action.player_id)
      elsif action.stand?
        place_walker(action)
      else
        PlayerActionResult.new(false, "Unknown act #{action.act}")
      end
    end

    def refusal_for_an_unreadable_action : PlayerActionResult
      PlayerActionResult.new(false, "That action could not be read")
    end

    def walker_for(player_id : String) : Walker?
      list_of_walkers.find { |walker| walker.player_id == player_id }
    end

    # The room counts every use; the seated player who used the switch also
    # counts it on its own walker, so a page can tell its own use from
    # another player's.
    private def flip_lamp(player_id : String) : PlayerActionResult
      @lamp_lit = !lamp_lit?
      @use_count += 1
      if index = list_of_walkers.index { |walker| walker.player_id == player_id }
        @list_of_walkers = list_of_walkers.dup.tap { |list| list[index] = list[index].having_used_the_switch }
      end
      PlayerActionResult.new(true)
    end

    private def place_walker(action : PlayerAction) : PlayerActionResult
      index = list_of_walkers.index { |walker| walker.player_id == action.player_id }
      return seat_new_walker(action.player_id) unless index
      room = Atlas::ROOM
      return PlayerActionResult.new(false, "That spot is inside a wall") if room.blocked?(room.column_at(action.feet_x), room.row_at(action.feet_y))
      walker = list_of_walkers[index]
      stride = Math.hypot(action.feet_x - walker.feet_x, action.feet_y - walker.feet_y)
      return PlayerActionResult.new(false, "That stride is too long") if stride > MAX_STRIDE
      @list_of_walkers = list_of_walkers.dup.tap { |list| list[index] = walker.standing_at(action.feet_x, action.feet_y) }
      PlayerActionResult.new(true)
    end

    # A player the room has not seen yet stands on its seat's spot, whatever spot it asked for.
    private def seat_new_walker(player_id : String) : PlayerActionResult
      return PlayerActionResult.new(false, "The room is full") if list_of_walkers.size >= MAX_WALKERS
      start = Atlas::ROOM.standing_point_for_seat(list_of_walkers.size)
      @list_of_walkers = list_of_walkers + [Walker.new(player_id, start.x, start.y)]
      PlayerActionResult.new(true)
    end
  end
end
