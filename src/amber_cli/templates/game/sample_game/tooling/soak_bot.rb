# The sample game's soak bot for the kit's tap soak:
#
#   /usr/bin/ruby ../tooling/tap_soak.rb --game-root . --minutes 3 --serve
#
# It walks with the arrow keys, taps the floor and flips the lamp; each
# minute it proves the walker still moves, the Invite panel still opens and
# closes, and a tap on Use still reaches the rules.
class SampleGameSoakBot < AmberGameKit::Tooling::SoakBot
  LIST_OF_ARROWS = [%w[ArrowRight ArrowRight], %w[ArrowDown ArrowDown], %w[ArrowLeft ArrowLeft], %w[ArrowUp ArrowUp]].freeze
  LIST_OF_FLOOR_TILES = [[2, 2], [9, 2], [9, 7], [2, 7], [6, 6]].freeze
  TILE = 16
  # The room's open floor in world pixels; check_move walks toward its middle.
  ROOM_MIDDLE = { "x" => 96.0, "y" => 100.0 }.freeze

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

  def check_move
    before = phone.eval("sampleGame.feet")
    return failed("the page has no walker") unless before
    code, key_name = before["x"] < ROOM_MIDDLE["x"] ? %w[ArrowRight ArrowRight] : %w[ArrowLeft ArrowLeft]
    phone.hold_key(code, key_name, 0.4)
    after = phone.eval("sampleGame.feet")
    distance = Math.hypot(after["x"] - before["x"], after["y"] - before["y"])
    distance > 4 ? { "ok" => true, "moved_world_px" => distance.round(1) } : failed("the walker moved #{distance.round(1)} world px on a 0.4 s #{code}")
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

  def failed(reason)
    { "ok" => false, "reason" => reason }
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
