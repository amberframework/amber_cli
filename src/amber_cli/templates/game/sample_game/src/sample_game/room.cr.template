module SampleGame
  # The one room: walls around the edge, a short wall inside, and the lamp
  # switch on the floor ('S'). The page draws the same rows.
  class Room
    include AmberGameKit::Movement::TileGrid

    LIST_OF_ROWS = [
      "############",
      "#..........#",
      "#..........#",
      "#...####...#",
      "#..........#",
      "#.....S....#",
      "#..........#",
      "#..........#",
      "#..........#",
      "############",
    ]
    TILE_SIZE = 16

    def tile_size : Int32
      TILE_SIZE
    end

    def columns : Int32
      LIST_OF_ROWS.first.size
    end

    def rows : Int32
      LIST_OF_ROWS.size
    end

    def blocked?(column : Int32, row : Int32) : Bool
      return true unless (0...rows).includes?(row) && (0...columns).includes?(column)
      LIST_OF_ROWS[row][column] == '#'
    end

    # The room has no doorways.
    def doorway_at(column : Int32, row : Int32) : AmberGameKit::Movement::Doorway?
      nil
    end

    # Where a new walker stands: the open tiles near the top-left corner, one per seat.
    def standing_point_for_seat(seat_index : Int32) : AmberGameKit::Movement::Point
      standing_point_on(2 + seat_index % 8, 2 + seat_index // 8)
    end
  end

  # The place lookup the bridge's step and route exports use.
  module Atlas
    ROOM = Room.new

    def self.place(place_index : Int32) : AmberGameKit::Movement::TileGrid
      ROOM
    end
  end
end
