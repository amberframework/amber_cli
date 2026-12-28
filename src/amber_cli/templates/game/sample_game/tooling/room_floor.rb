# The sample game's room as the soak bot walks it: where a walker's feet fit
# and how far each arrow key can carry them before a wall. LIST_OF_ROWS is the
# room of src/sample_game/room.cr, and the feet box is the kit's default
# (src/amber_game_kit/movement/feet_box.cr); the kit's
# tooling/spec/sample_game_soak_bot_spec.rb compares both.
class SampleGameRoomFloor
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
  ].freeze
  TILE = 16
  FEET_HALF_WIDTH = 5.0
  FEET_TOP = 4.0
  FEET_BOTTOM = 3.0
  STEP_BY_ARROW = { "ArrowRight" => [1, 0], "ArrowDown" => [0, 1], "ArrowLeft" => [-1, 0], "ArrowUp" => [0, -1] }.freeze

  # True when the feet box at (x, y) overlaps no wall tile.
  def feet_fit?(x, y)
    list_of_wall_tiles_under(x, y).empty?
  end

  # Whole world pixels the feet can walk with this arrow before a wall stops them.
  def open_distance(x, y, arrow)
    return 0 unless feet_fit?(x, y)
    step_x, step_y = STEP_BY_ARROW.fetch(arrow)
    distance = 0
    distance += 1 while feet_fit?(x + step_x * (distance + 1), y + step_y * (distance + 1))
    distance
  end

  # The [column, row] of the wall tile that ends the walk with this arrow.
  def wall_ahead(x, y, arrow)
    step_x, step_y = STEP_BY_ARROW.fetch(arrow)
    reach = feet_fit?(x, y) ? open_distance(x, y, arrow) + 1 : 0
    list_of_wall_tiles_under(x + step_x * reach, y + step_y * reach).first
  end

  # The arrow with the most open floor ahead of these feet.
  def most_open_arrow(x, y)
    STEP_BY_ARROW.keys.max_by { |arrow| open_distance(x, y, arrow) }
  end

  private

  def list_of_wall_tiles_under(x, y)
    list_of_rows = (tile_at(y - FEET_TOP)..tile_at(y + FEET_BOTTOM - 0.01)).to_a
    list_of_columns = (tile_at(x - FEET_HALF_WIDTH)..tile_at(x + FEET_HALF_WIDTH - 0.01)).to_a
    list_of_columns.product(list_of_rows).select { |column, row| wall?(column, row) }
  end

  def wall?(column, row)
    return true unless (0...LIST_OF_ROWS.size).cover?(row) && (0...LIST_OF_ROWS.first.size).cover?(column)
    LIST_OF_ROWS[row][column] == "#"
  end

  def tile_at(world_pixel)
    (world_pixel / TILE).floor
  end
end
