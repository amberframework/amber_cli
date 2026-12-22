module SampleGame::Mac
  # When the app runs with --playtest, then this script plays it through the
  # shell's real input paths, as a person would: it posts key events that
  # reach the view's keyDown:/keyUp:, and it plugs in a simulated
  # GameController pad whose values reach the same snapshot read as a real
  # pad's. It looks at the world only to decide which key to press, then
  # writes the kit's PlaytestReport and quits.
  class PlaytestScript
    enum Stage
      KeyboardWalk
      ControllerWalk
      Use
      ControllerLeaves
      KeepWalking
      Done
    end

    STAGE_COUNT    =        5
    STAGE_LIMIT_MS = 10_000.0
    DISTANCE_GOAL  =     40.0
    TURN_GOAL      =       12
    # The keyboard walker paces between these x positions on its row.
    PACE_LEFT_X  =  40.0
    PACE_RIGHT_X = 150.0
    # The run keeps walking to here, so memory is judged over a long stretch and the frame-1,200 still is written.
    RUN_LENGTH_MS = 75_000.0

    getter list_of_stage_results : Array(AmberGameKit::Mac::Playtest::StageResult) = [] of AmberGameKit::Mac::Playtest::StageResult
    getter memory_sampler : AmberGameKit::Mac::Playtest::MemorySampler = AmberGameKit::Mac::Playtest::MemorySampler.new
    @controller_start_x : Float64? = nil
    @keyboard_start_x : Float64? = nil
    # The direction the last timed key asked for (+1 right, -1 left), until a drawn frame shows the walker moving that way.
    @direction_unanswered : Int32? = nil
    @keyboard_x_before_frame : Float64? = nil
    @pad_x_at_removal : Float64? = nil
    # Read on the first frame, once the shell runs (the constructor runs before it, and in specs).
    @session_locked_at_start : Bool? = nil

    def initialize(@game : PlaySampleGameOnMac)
      @stage = Stage::KeyboardWalk
      @stage_started_at_ms = 0.0
      @list_of_held_keys = Set(UInt16).new
      @controller_slot = -1
      @controller_player = ""
      @use_counts_before = {0_i64, 0_i64, 0_i64}
      @use_step = 0
      @pace_direction = 1
      @turn_count = 0
      @is_quit_asked = false
      @wall_clock_started = Time.instant
    end

    def before_frame : Nil
      return if @is_quit_asked
      @session_locked_at_start = LibGameShell.game_shell_session_locked == 1 if @session_locked_at_start.nil?
      memory_sampler.sample_when_due(@game.elapsed_ms)
      @keyboard_x_before_frame = keyboard_walker.try(&.feet_x)
      case @stage
      when .keyboard_walk?     then keyboard_walk
      when .controller_walk?   then controller_walk
      when .use?               then use
      when .controller_leaves? then controller_leaves
      when .keep_walking?      then keep_walking
      when .done?              then finish
      end
    end

    # After a frame is built: when the keyboard walker moved the way the last
    # timed key asked, the shell is told this frame answers it and times the
    # wall clock from that post to the end of this frame's GPU work.
    def after_frame : Nil
      wanted = @direction_unanswered
      before = @keyboard_x_before_frame
      walker = keyboard_walker
      return unless wanted && before && walker
      moved = walker.feet_x - before
      return unless (wanted > 0 && moved > 0.0) || (wanted < 0 && moved < 0.0)
      LibGameShell.game_shell_playtest_mark_response
      @direction_unanswered = nil
    end

    # --- Stages ---

    private def keyboard_walk : Nil
      pace_keyboard_walker
      walker = keyboard_walker
      start = @keyboard_start_x ||= walker.try(&.feet_x)
      moved = walker && start ? (walker.feet_x - start).abs : 0.0
      if moved >= DISTANCE_GOAL
        pass_stage("the keyboard walker joined on its first key and walked #{moved.round} world px through posted key events")
        next_stage(Stage::ControllerWalk)
      elsif stage_ms > STAGE_LIMIT_MS
        fail_stage(walker ? "the keyboard walker moved #{moved.round} world px in #{STAGE_LIMIT_MS / 1000} s" : "no keyboard walker")
        next_stage(Stage::ControllerWalk)
      end
    end

    private def controller_walk : Nil
      pace_keyboard_walker
      if @controller_slot < 0
        @controller_slot = LibGameShell.game_shell_playtest_add_simulated_controller
        @controller_player = AmberGameKit::Mac::DeviceSeat.controller_player(@controller_slot)
        return
      end
      set_controller(1.0, false)
      walker = @game.walker_for(@controller_player)
      start = walker ? (@controller_start_x ||= walker.feet_x) : nil
      moved = walker && start ? (walker.feet_x - start).abs : 0.0
      if moved >= DISTANCE_GOAL
        set_controller(0.0, false)
        pass_stage("simulated pad seated #{@controller_player}; its walker walked #{moved.round} world px on the left stick")
        next_stage(Stage::Use)
      elsif stage_ms > STAGE_LIMIT_MS
        set_controller(0.0, false)
        fail_stage(walker ? "the pad's walker moved #{moved.round} world px in #{STAGE_LIMIT_MS / 1000} s" : "the pad's walker never appeared")
        next_stage(Stage::Use)
      end
    end

    private def use : Nil
      case @use_step
      when 0
        @use_counts_before = {@game.world.use_count, use_count_of(keyboard_walker), use_count_of(@game.walker_for(@controller_player))}
        press_key(AmberGameKit::Mac::MacKeyCode::SPACE)
        set_controller(0.0, true)
      when 1
        release_key(AmberGameKit::Mac::MacKeyCode::SPACE)
        set_controller(0.0, false)
      else
        if stage_ms > 600.0
          room, keyboard_uses, pad_uses = @use_counts_before
          keyboard_gained = use_count_of(keyboard_walker) - keyboard_uses
          pad_gained = use_count_of(@game.walker_for(@controller_player)) - pad_uses
          detail = "Space used the switch #{keyboard_gained} time(s), pad button A #{pad_gained}, room count +#{@game.world.use_count - room}"
          keyboard_gained == 1 && pad_gained == 1 ? pass_stage(detail) : fail_stage(detail)
          next_stage(Stage::ControllerLeaves)
        end
      end
      @use_step += 1
    end

    private def controller_leaves : Nil
      pace_keyboard_walker
      unless @pad_x_at_removal
        @pad_x_at_removal = @game.walker_for(@controller_player).try(&.feet_x) || 0.0
        LibGameShell.game_shell_playtest_remove_controller(@controller_slot)
        return
      end
      return if stage_ms < 1_000.0
      is_unseated = @game.list_of_seats.none? { |seat| seat.player_identifier == @controller_player }
      is_still = @game.walker_for(@controller_player).try(&.feet_x) == @pad_x_at_removal
      if is_unseated && is_still
        pass_stage("the pad went away; its seat closed and its walker stands where it stopped")
      else
        fail_stage(is_unseated ? "the pad's walker kept moving" : "the pad still has a seat")
      end
      next_stage(Stage::KeepWalking)
    end

    # The keyboard walker keeps pacing to RUN_LENGTH_MS, as a person playing on.
    private def keep_walking : Nil
      pace_keyboard_walker
      return if @game.elapsed_ms < RUN_LENGTH_MS
      detail = "kept walking to #{(RUN_LENGTH_MS / 1000).round} s: #{@turn_count} turns"
      @turn_count >= TURN_GOAL ? pass_stage(detail) : fail_stage(detail)
      next_stage(Stage::Done)
    end

    private def finish : Nil
      @list_of_held_keys.dup.each { |code| release_key(code) }
      @is_quit_asked = true
      LibGameShell.game_shell_quit
    end

    # --- Walking like a person watching the screen ---

    private def keyboard_walker : Walker?
      @game.walker_for(AmberGameKit::Mac::DeviceSeat::KEYBOARD_PLAYER)
    end

    # Holds Right until the walker reaches PACE_RIGHT_X, then Left until
    # PACE_LEFT_X, and so on. Each turn's new key is a timed post.
    private def pace_keyboard_walker : Nil
      walker = keyboard_walker
      if walker
        if @pace_direction > 0 && walker.feet_x >= PACE_RIGHT_X
          @pace_direction = -1
          @turn_count += 1
        elsif @pace_direction < 0 && walker.feet_x <= PACE_LEFT_X
          @pace_direction = 1
          @turn_count += 1
        end
      end
      wanted, other = @pace_direction > 0 ? {AmberGameKit::Mac::MacKeyCode::RIGHT_ARROW, AmberGameKit::Mac::MacKeyCode::LEFT_ARROW} : {AmberGameKit::Mac::MacKeyCode::LEFT_ARROW, AmberGameKit::Mac::MacKeyCode::RIGHT_ARROW}
      release_key(other)
      return if @list_of_held_keys.includes?(wanted)
      LibGameShell.game_shell_playtest_post_timed_key(wanted, 1)
      @list_of_held_keys << wanted
      @direction_unanswered = @pace_direction if walker && @direction_unanswered.nil?
    end

    private def use_count_of(walker : Walker?) : Int64
      walker ? walker.use_count : 0_i64
    end

    # --- Input through the shell ---

    private def release_key(code : UInt16) : Nil
      return unless @list_of_held_keys.includes?(code)
      LibGameShell.game_shell_playtest_post_key(code, 0)
      @list_of_held_keys.delete(code)
    end

    private def press_key(code : UInt16) : Nil
      LibGameShell.game_shell_playtest_post_key(code, 1)
      @list_of_held_keys << code
    end

    private def set_controller(stick_x : Float64, button_a : Bool) : Nil
      values = LibGameShell::SimulatedControllerValues.new(left_x: stick_x.to_f32, left_y: 0.0_f32, right_trigger: 0.0_f32,
        button_a: button_a ? 1 : 0, button_menu: 0)
      LibGameShell.game_shell_playtest_set_simulated_controller(@controller_slot, pointerof(values))
    end

    # --- Bookkeeping ---

    private def stage_ms : Float64
      @game.elapsed_ms - @stage_started_at_ms
    end

    private def next_stage(stage : Stage) : Nil
      @stage = stage
      @stage_started_at_ms = @game.elapsed_ms
    end

    private def pass_stage(detail : String) : Nil
      list_of_stage_results << AmberGameKit::Mac::Playtest::StageResult.new(@stage.to_s.underscore, true, detail, @game.elapsed_ms)
    end

    private def fail_stage(detail : String) : Nil
      list_of_stage_results << AmberGameKit::Mac::Playtest::StageResult.new(@stage.to_s.underscore, false, detail, @game.elapsed_ms)
    end

    def write_report : Nil
      path = @game.options.report_path
      return unless path
      report = AmberGameKit::Mac::Playtest::BuildPlaytestReport.new(
        game: PlaySampleGameOnMac::GAME_IDENTIFIER, list_of_stage_results: list_of_stage_results, expected_stage_count: STAGE_COUNT,
        memory_sampler: memory_sampler, dropped_physics_steps: 0_i64, save_fingerprint: @game.save_fingerprint,
        save_path: @game.save_path, save_writes: @game.save_write_count, elapsed_ms: @game.elapsed_ms,
        wall_clock_seconds: (Time.instant - @wall_clock_started).total_seconds, session_locked_at_start: @session_locked_at_start == true,
        game_facts: {"turns" => @turn_count.to_s, "walkers" => @game.world.list_of_walkers.size.to_s}).perform
      File.write(path, report.to_pretty_json)
    end
  end
end
