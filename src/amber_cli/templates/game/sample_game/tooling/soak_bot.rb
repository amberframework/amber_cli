# The sample game's soak bot for the kit's tap soak:
#
#   /usr/bin/ruby ../tooling/tap_soak.rb --game-root . --minutes 3 --serve
#
# It walks with the arrow keys, taps the floor and flips the lamp; each
# minute it proves the walker still moves, the Invite panel still opens and
# closes, and a tap on Use still reaches the rules.
require_relative "room_floor"

class SampleGameSoakBot < AmberGameKit::Tooling::SoakBot
  LIST_OF_ARROWS = [%w[ArrowRight ArrowRight], %w[ArrowDown ArrowDown], %w[ArrowLeft ArrowLeft], %w[ArrowUp ArrowUp]].freeze
  LIST_OF_FLOOR_TILES = [[2, 2], [9, 2], [9, 7], [2, 7], [6, 6]].freeze
  TILE = 16
  # check_move holds an arrow this long; at 64 world px a second the walker
  # covers 25.6 px, so the way must be open for that and one slow frame more.
  MOVE_HOLD_SECONDS = 0.4
  OPEN_WORLD_PX_NEEDED = 32
  # A walker that moved this little did not walk.
  STUCK_WORLD_PX = 4
  # Time for a walk a tap started to finish: the longest crosses the room in under 4 s.
  REST_SECONDS = 10
  # Counts the page's frames in window.soakFrameCount.
  FRAME_COUNTER_SCRIPT = <<~JS.freeze
    (() => {
      if (window.soakFrameCount !== undefined) return;
      window.soakFrameCount = 0;
      const count = () => { window.soakFrameCount += 1; requestAnimationFrame(count); };
      requestAnimationFrame(count);
    })()
  JS

  def initialize(soak)
    super
    @step = 0
  end

  def start_as_host
    wait_until("the room opens") { phone.eval("Boolean(window.sampleGame && sampleGame.isReady && sampleGame.role === 'host' && sampleGame.code.length === 4)") }
    phone.eval("sampleGame.code")
  end

  def join_as_guest(code)
    phone.navigate("#{phone.eval("new URL('.', document.baseURI).href")}?join=#{code}")
    wait_until("the guest joins #{code}") { phone.eval("Boolean(window.sampleGame && sampleGame.role === 'guest' && sampleGame.isLinkOpen)") }
  end

  def play_a_little
    code, key_name = LIST_OF_ARROWS[@step % LIST_OF_ARROWS.size]
    phone.hold_key(code, key_name, 0.3)
    soak.note_input("key", code)
    column, row = LIST_OF_FLOOR_TILES[@step % LIST_OF_FLOOR_TILES.size]
    point = phone.eval("sampleGame.worldToPage(#{column * TILE + TILE / 2}, #{row * TILE + TILE / 2})")
    phone.tap(point["x"], point["y"])
    soak.note_input("tap", "#{column},#{row}")
    if (@step % 3).zero?
      phone.press_key("Space", " ")
      soak.note_input("key", "Space")
    end
    @step += 1
    sleep 0.4
  end

  # Walks from where the walker really stands, with the arrow that has the
  # most open floor ahead, so a wall never ends the hold early. The walker must
  # move that way: a page that no longer hears the keys fails even when an
  # earlier tap still walks it somewhere else.
  def check_move
    from = feet_at_rest
    return failed("the page has no walker") unless from
    return failed("the walker was still walking #{REST_SECONDS} s after the last input") if from == :walking
    arrow = room_floor.most_open_arrow(from["x"], from["y"])
    open_world_px = room_floor.open_distance(from["x"], from["y"], arrow)
    details = { "arrow" => arrow, "from" => from, "open_world_px" => open_world_px, "wall_ahead" => room_floor.wall_ahead(from["x"], from["y"], arrow) }
    return failed("the walker stands where no arrow has #{OPEN_WORLD_PX_NEEDED} open world px ahead", details) if open_world_px < OPEN_WORLD_PX_NEEDED
    phone.eval(FRAME_COUNTER_SCRIPT)
    frames_before = phone.eval("window.soakFrameCount")
    phone.hold_key(arrow, arrow, MOVE_HOLD_SECONDS)
    to = phone.eval("sampleGame.feet")
    frames_after = phone.eval("window.soakFrameCount")
    details = details.merge("to" => to, "frames" => frames_after && frames_after - frames_before)
    # A page that reloaded has no frame count, and no walker until it is ready.
    return failed("the page lost its walker or reloaded during a #{MOVE_HOLD_SECONDS} s #{arrow}", details) unless to && frames_after
    step_x, step_y = SampleGameRoomFloor::STEP_BY_ARROW.fetch(arrow)
    moved = (to["x"] - from["x"]) * step_x + (to["y"] - from["y"]) * step_y
    details = details.merge("moved_world_px" => moved.round(1))
    return { "ok" => true }.merge(details) if moved > STUCK_WORLD_PX
    failed("the walker moved #{moved.round(1)} world px on a #{MOVE_HOLD_SECONDS} s #{arrow} with #{open_world_px} px open ahead", details)
  end

  def check_panel_tap
    phone.tap_element("#invite-button")
    is_open = poll(5) { phone.eval("!document.getElementById('invite-panel').hidden && document.getElementById('invite-code').textContent === sampleGame.code") }
    return failed("the Invite panel did not open with the room code") unless is_open
    phone.tap_element("#invite-close")
    is_closed = poll(5) { phone.eval("document.getElementById('invite-panel').hidden") }
    is_closed ? { "ok" => true } : failed("the Invite panel did not close")
  end

  # The room's use count is shared: in co-op the other player's uses land in it
  # too. So the check reads this player's own count, which the host's rules
  # keep on this player's walker; a guest's rises only when the host's world
  # comes back, so the check covers the trip to the host and back.
  def check_rules_tap
    return failed("the page has no walker of its own to count a use on") unless phone.eval("sampleGame.ownUseCount")
    # The Space presses of play may still be on their way to the host: wait
    # until each use this page sent is counted, so the tap's +1 is its own.
    is_settled = poll(5) { phone.eval("sampleGame.areOwnUsesAnswered") }
    unless is_settled
      return failed("this player's earlier uses were not all counted by the host within 5 s " \
                    "(own count #{phone.eval("sampleGame.ownUseCount")}, sent #{phone.eval("sampleGame.ownUsesSent").inspect})")
    end
    before = phone.eval("sampleGame.ownUseCount")
    room_before = phone.eval("sampleGame.useCount")
    phone.tap_element("#use-button")
    soak.note_input("tap", "use-button")
    is_counted = poll(5) { phone.eval("sampleGame.ownUseCount") == before + 1 }
    return { "ok" => true, "own_use_count" => before + 1, "room_use_count_rose_by" => phone.eval("sampleGame.useCount") - room_before } if is_counted
    failed("a tap on Use left this player's use count at #{phone.eval("sampleGame.ownUseCount")}, expected #{before + 1} " \
           "(room use count #{room_before} -> #{phone.eval("sampleGame.useCount")})")
  end

  def progress_count
    phone.eval("sampleGame.useCount")
  end

  def stall_minutes
    5
  end

  private

  def failed(reason, details = {})
    { "ok" => false, "reason" => reason }.merge(details)
  end

  def room_floor
    @room_floor ||= SampleGameRoomFloor.new
  end

  # The feet once two reads 0.2 s apart agree; nil without a walker, :walking
  # when they never do.
  def feet_at_rest
    last = phone.eval("sampleGame.feet")
    (REST_SECONDS / 0.2).round.times do
      return nil unless last
      pause(0.2)
      now = phone.eval("sampleGame.feet")
      return now if now == last
      last = now
    end
    :walking
  end

  # The specs answer it without waiting.
  def pause(seconds)
    sleep seconds
  end

  def poll(seconds)
    deadline = Time.now + seconds
    loop do
      return true if yield
      return false if Time.now > deadline
      sleep 0.1
    end
  end

  def wait_until(what)
    raise AmberGameKit::Tooling::Refusal, "#{what}: not within 30 s" unless poll(30) { yield rescue false }
  end
end
