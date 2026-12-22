module SampleGame::Mac
  # When the Mac app runs, then every frame the keyboard and each controller
  # walk their own walker through the room (the page's walk speed, sliding
  # along walls with the kit's movement), `use` flips the lamp, each use is
  # kept in the device save, and the frame is drawn. The Mac is the room's host.
  class PlaySampleGameOnMac < AmberGameKit::Mac::GameOnMac
    GAME_IDENTIFIER = "sample_game"
    # World pixels a second, as web/game_config.js walkSpeed.
    WALK_SPEED = 64.0
    # A --check-save run quits after this long.
    CHECK_SAVE_RUN_MS = 1_500.0
    BACKGROUND        = AmberGameKit::Mac::Color.from_hex("#0e1014")

    getter world : World = World.new
    getter history : AmberGameKit::Saves::WorldHistory = AmberGameKit::Saves::WorldHistory.begin_new_world
    getter save_message : String = ""
    getter save_write_count : Int32 = 0
    getter elapsed_ms : Float64 = 0.0
    getter list_of_seats : Array(AmberGameKit::Mac::DeviceSeat) = [] of AmberGameKit::Mac::DeviceSeat
    getter options : AmberGameKit::Mac::RunOptions
    getter save_path : AmberGameKit::Mac::DeviceSavePath
    # The save fingerprint of the world loaded at launch ("" when none was).
    getter loaded_save_fingerprint : String = ""

    def initialize(@settings : AmberGameKit::Mac::AppSettings, @options : AmberGameKit::Mac::RunOptions)
      @save_path = @options.save_path_for(@settings.bundle_identifier)
      @keyboard_bindings = @settings.keyboard_bindings_for(World.action_set)
      @clock = AmberGameKit::Mac::FrameClock.new
      @frame_list = AmberGameKit::Mac::DrawList.new(4096)
      @list_of_buttons_held_last_frame = {} of String => Array(String)
      @playtest = @options.playtest? ? PlaytestScript.new(self) : nil
      read_save
    end

    def perform : Nil
      AmberGameKit::Mac::RunGameShell.new(AmberGameKit::Mac::ShellSettings.new(
        title: @settings.display_name, world_width: Atlas::ROOM.width, world_height: Atlas::ROOM.height,
        window_scale: @settings.window_scale, frames_per_second: @settings.frames_per_second,
        playtest: @options.playtest?, recording_path: @options.recording_path,
        clear_color: BACKGROUND, hud_band_height: Room::TILE_SIZE.to_f64), self).perform
    end

    def frame(elapsed_ms : Float64) : Nil
      ms = @clock.elapsed_ms_from(elapsed_ms)
      @elapsed_ms += ms
      if playtest = @playtest
        playtest.before_frame
      end
      apply_device_input(ms)
      world.advance(ms)
      draw
      if playtest = @playtest
        playtest.after_frame
      end
      LibGameShell.game_shell_quit if @options.check_save? && @elapsed_ms >= CHECK_SAVE_RUN_MS
    end

    def will_quit : Nil
      write_save unless @options.check_save?
      if playtest = @playtest
        playtest.write_report
      end
      write_save_check_report if @options.check_save?
    end

    def walker_for(player_identifier : String) : Walker?
      world.walker_for(player_identifier)
    end

    # What identifies the saved world: the --check-save run must load the same.
    def save_fingerprint : String
      "uses=#{world.use_count} lamp=#{world.lamp_lit? ? "lit" : "dark"}"
    end

    # One player's controls for one frame: its first input seats its walker,
    # `move` walks it, a `use` press flips the lamp (and is saved).
    def apply_player_input(input : AmberGameKit::Mac::PlayerInput, ms : Float64) : Nil
      player = input.player_identifier
      move_x, move_y = input.vector_value_by_action["move"]? || {0.0, 0.0}
      walker = walker_for(player)
      if walker.nil?
        return if move_x == 0.0 && move_y == 0.0 && !input.pressed?("use")
        apply(PlayerAction.new(player, "stand"))
        walker = walker_for(player)
      end
      if walker && (move_x != 0.0 || move_y != 0.0)
        stride = WALK_SPEED * ms / 1000.0
        step = AmberGameKit::Movement::SlideAlongWalls.new(Atlas::ROOM, walker.feet_x, walker.feet_y, move_x * stride, move_y * stride).perform
        apply(PlayerAction.new(player, "stand", step.x, step.y)) unless step.x == walker.feet_x && step.y == walker.feet_y
      end
      if input.pressed?("use")
        apply(PlayerAction.new(player, "use"))
        write_save
      end
    end

    # --- Input ---

    private def apply_device_input(ms : Float64) : Nil
      keyboard = LibGameShell::Keyboard.new
      LibGameShell.game_shell_keyboard_snapshot(pointerof(keyboard))
      controller_by_slot = {} of Int32 => LibGameShell::Controller
      LibGameShell::CONTROLLER_SLOTS.times do |slot|
        controller = LibGameShell::Controller.new
        controller_by_slot[slot] = controller if LibGameShell.game_shell_controller_snapshot(slot, pointerof(controller)) == 1
      end
      seats = AmberGameKit::Mac::SeatMacDevices.new(controller_by_slot.keys).perform
      @list_of_seats = seats
      inputs = AmberGameKit::Mac::MapMacDevicesToActions.new(World.action_set, keyboard, controller_by_slot, seats,
        @list_of_buttons_held_last_frame, @keyboard_bindings).perform
      @list_of_buttons_held_last_frame = inputs.to_h { |input| {input.player_identifier, input.list_of_held_buttons} }
      inputs.each { |input| apply_player_input(input, ms) }
    end

    private def apply(action : PlayerAction) : Nil
      result = world.apply(action)
      @history = history.after_one_change if result.accepted?
    end

    # --- Drawing ---

    private def draw : Nil
      @frame_list.clear
      BuildRoomDrawList.new(@frame_list, world).perform
      LibGameShell.game_shell_set_hud_text("Arrows or WASD to walk · Space to use the switch", 0)
      LibGameShell.game_shell_set_hud_text(save_message.empty? ? "Lamp #{world.lamp_lit? ? "lit" : "dark"} · used #{world.use_count} times" : save_message, 1)
      LibGameShell.game_shell_set_hud_text(seats_line, 2)
      LibGameShell.game_shell_submit_triangles(@frame_list.list_of_vertices.to_unsafe, @frame_list.size)
    end

    private def seats_line : String
      @list_of_seats.map do |seat|
        name = seat.keyboard? ? "Keyboard" : "Pad #{seat.controller_slot + 1}"
        "#{name}: #{walker_for(seat.player_identifier) ? "walking" : "joining"}"
      end.join("  ·  ")
    end

    # --- Device save ---

    private def read_save : Nil
      result = AmberGameKit::Mac::ReadDeviceSave.new(@save_path, GAME_IDENTIFIER, World.save_format_migration).perform
      @save_message = result.message
      envelope = result.envelope
      return unless envelope
      @world = World.from_json(envelope.world_json)
      @history = AmberGameKit::Saves::WorldHistory.continue_from(envelope)
      @loaded_save_fingerprint = save_fingerprint
    end

    private def write_save : Nil
      AmberGameKit::Mac::WriteDeviceSave.new(@save_path, GAME_IDENTIFIER, World.save_format_migration.current_version,
        history, world.to_json).perform
      @save_write_count += 1
    rescue error : IO::Error | File::Error
      @save_message = "The save could not be written: #{error.message}"
    end

    private def write_save_check_report : Nil
      path = @options.report_path
      return unless path
      File.write(path, AmberGameKit::Mac::Playtest::SaveCheckReport.new(@loaded_save_fingerprint, save_message, @save_path.file.to_s).to_pretty_json)
    end
  end
end
