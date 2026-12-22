module SampleGame::Mac
  # When a frame is drawn, then the room and every walker are drawn as
  # simple shapes: wall and floor tiles, the lamp switch (bright while the
  # lamp is lit, with a glow), and each walker as a shadow, an outlined body
  # in its seat's color and a head.
  struct BuildRoomDrawList
    FLOOR               = AmberGameKit::Mac::Color.from_hex("#2b2f3a")
    WALL                = AmberGameKit::Mac::Color.from_hex("#14161c")
    SWITCH_DARK         = AmberGameKit::Mac::Color.from_hex("#6b5a1e")
    SWITCH_LIT          = AmberGameKit::Mac::Color.from_hex("#ffd23f")
    GLOW                = AmberGameKit::Mac::Color.from_hex("#ffd23f", 0.18)
    SHADOW              = AmberGameKit::Mac::Color.from_hex("#000000", 0.3)
    OUTLINE             = AmberGameKit::Mac::Color.from_hex("#1a1a1a")
    HEAD                = AmberGameKit::Mac::Color.from_hex("#f1d3b3")
    LIST_OF_SEAT_COLORS = ["#ff4d4d", "#2f8cff", "#3ddc84", "#ff8c1a", "#b05cff", "#ff5fb8", "#f5f5f5", "#ffd23f"].map { |hex| AmberGameKit::Mac::Color.from_hex(hex) }
    BODY_RADIUS         = 5.0

    def self.color_for_seat(seat_index : Int32) : AmberGameKit::Mac::Color
      LIST_OF_SEAT_COLORS[seat_index % LIST_OF_SEAT_COLORS.size]
    end

    def initialize(@list : AmberGameKit::Mac::DrawList, @world : World)
    end

    def perform : Nil
      draw_tiles
      @world.list_of_walkers.each_with_index { |walker, seat_index| draw_walker(walker, seat_index) }
    end

    private def draw_tiles : Nil
      room = Atlas::ROOM
      size = room.tile_size.to_f64
      Room::LIST_OF_ROWS.each_with_index do |row_text, row|
        row_text.each_char_with_index do |tile, column|
          left, top = column * size, row * size
          color = if tile == '#'
                    WALL
                  elsif tile == 'S'
                    @world.lamp_lit? ? SWITCH_LIT : SWITCH_DARK
                  else
                    FLOOR
                  end
          @list.fill_rect(left, top, size, size, color)
          @list.fill_circle(left + size / 2, top + size / 2, size * 1.5, GLOW) if tile == 'S' && @world.lamp_lit?
        end
      end
    end

    private def draw_walker(walker : Walker, seat_index : Int32) : Nil
      x, y = walker.feet_x, walker.feet_y
      @list.fill_circle(x + 1.0, y + 1.0, BODY_RADIUS, SHADOW, segments: 16)
      @list.fill_circle(x, y - 3.0, BODY_RADIUS + 0.75, OUTLINE, segments: 16)
      @list.fill_circle(x, y - 3.0, BODY_RADIUS, BuildRoomDrawList.color_for_seat(seat_index), segments: 16)
      @list.fill_circle(x, y - 9.0, 2.5, HEAD, segments: 12)
    end
  end
end
