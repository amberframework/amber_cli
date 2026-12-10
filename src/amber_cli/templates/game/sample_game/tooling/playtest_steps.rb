# The sample game's playtest steps for the kit's playtest runner:
#
#   /usr/bin/ruby ../tooling/playtest.rb --game-root . --minutes 3 --runner local --serve
#
# Each play cycle drives every declared action kind once: an arrow key
# (axis2), a tilt through the accelerometer override (axis1), Space and a
# finger on the Use button in turn (button) and a finger tap on the floor
# (tap_target), so a 3-minute run gathers well over 30 samples of each. The
# steps also check the invite link and its QR code, a guest joining through
# that link, a host handoff (in a second room: the guest is promoted when its
# host leaves and continues the same world from the party copy), a former
# guest that comes back to its room after the host left and hosts the room's
# world, not a fresh one of its own (a third room), the device
# save round trip, and that the host keeps its room and its save after a
# dropped socket and after a reload. After the measured stretch they also
# check one browser with several tabs (the host's second window joins as a
# second player; the host window reloads with it seated and stays host; a
# plain tab takes the host seat and the window it left stops; the host window
# returns to its room as a proven guest while the promoted second window
# hosts; a guest's second tab takes its seat and the first tab is told; a
# reopened tab gets its seat back, proven), a phone that keeps its own world
# after being promoted in a friend's room, and a relay restart with
# every phone connected, where a guest reaches the new relay before its host
# and waits for it (design 5.4), a phone promoted in a friend's room that
# reopens that room from the invite link after the relay forgot it, and the
# copy exchange (design 5.4 "Copies never replace each other without a tap";
# review 7, R7-1): the friend reopens first from an older save, the phone
# that played further joins as a guest, and the friend is asked whether to
# play from the phone's save, once accepting and once declining.
class SampleGamePlaytestSteps < AmberGameKit::Tooling::PlaytestSteps
  LIST_OF_ARROWS = [%w[ArrowRight ArrowRight], %w[ArrowDown ArrowDown], %w[ArrowLeft ArrowLeft], %w[ArrowUp ArrowUp]].freeze
  # Open floor tiles (column, row) the finger taps, away from the inner wall.
  LIST_OF_FLOOR_TILES = [[2, 2], [9, 2], [9, 7], [2, 7], [6, 6], [4, 5], [8, 4]].freeze
  TILE = 16
  STANDING_GRAVITY = { gravity_x: 0.0, gravity_y: 9.8, gravity_z: 0.0 }.freeze
  # What a missed reload check records about the page.
  RELOAD_STATE_SCRIPT = "JSON.stringify({ ready: sampleGame.isReady, link: sampleGame.isLinkOpen, role: sampleGame.role, " \
                        "code: sampleGame.code, use_count: sampleGame.useCount, save_id: sampleGame.saveId, status: sampleGame.statusText })"

  def list_of_declared_action_kinds
    %w[axis2 axis1 button tap_target]
  end

  def start(phone)
    # The sensor override goes on before the page listens for motion.
    phone.tilt(**STANDING_GRAVITY)
    playtest.eventually("the host phone opens a room", timeout: 30) { phone.eval("sampleGame.isReady && sampleGame.role === 'host' && sampleGame.code.length === 4") }
    @room_code = phone.eval("sampleGame.code")
    phone.tap_element("#tilt-button")
    playtest.eventually("tilt steering starts from the sensor", timeout: 5) { phone.eval("sampleGame.tiltAnswer") == "tilt" }
    check_invite(phone)
    check_guest_joins_by_the_invite_link(phone)
  end

  # The handoff and the return each open their own room with two or three
  # more phones, so they run once the measured play and resumes are over.
  def after_measurement(phone)
    check_security_headers(phone)
    check_host_handoff
    check_former_guest_returns_to_a_hostless_room
    check_second_window_of_the_hosts_browser(phone)
    check_host_window_returns_while_its_second_window_hosts
    check_phone_keeps_its_own_world_after_a_promotion_elsewhere
    check_guest_tabs_share_one_seat
    check_relay_restart_with_a_guest_back_first(phone)
    check_promoted_join_page_reopens_its_room_after_a_relay_restart
    check_host_plays_from_a_guests_newer_save_on_a_tap
    check_declined_newer_save_stays_as_an_other_branch
  end

  def play(phone, seconds)
    deadline = Time.now + seconds
    cycle = 0
    while Time.now < deadline
      drive_one_cycle(phone, cycle)
      cycle += 1
    end
    playtest.check("play ran #{cycle} input cycles in #{seconds} s", "each cycle drives axis2, axis1, button and tap_target once") { cycle >= seconds / 3 }
    playtest.check("the use button changed the world", "use_count #{phone.eval("sampleGame.useCount")}") { phone.eval("sampleGame.useCount").to_i >= cycle / 2 }
    round_trip = phone.eval("sampleGame.checkSaveRoundTrip()")
    playtest.check("the device save round trip keeps the world", round_trip["detail"]) { round_trip["ok"] }
    refused = phone.eval("sampleGame.checkRefusedOffers()")
    playtest.check("an accepted copy the host's rules refuse leaves the host hosting and writing its save, and says why (R8-1)", refused["detail"]) { refused["ok"] }
    # The use count the reload check expects is read right after that change,
    # before the frame loop has run again; it must be the saved one, not the
    # page's drawn copy a frame behind (the CI flake of 2026-12-01).
    @use_count_before_resume = phone.eval("sampleGame.useCount")
    playtest.check("right after a change the page's use count is the one it saved", "page #{@use_count_before_resume}, saved #{refused["savedUseCount"]}") do
      @use_count_before_resume == refused["savedUseCount"]
    end
    phone.eval("sampleGame.flushSave()")
  end

  def drop_link(phone)
    welcomes_before = phone.eval("sampleGame.welcomeCount")
    dropped = phone.drop_sockets
    playtest.eventually("the host reopens room #{@room_code} after the dropped link", timeout: 10) do
      phone.eval("sampleGame.isLinkOpen && sampleGame.welcomeCount > #{welcomes_before.to_i} && sampleGame.role === 'host' && sampleGame.code === #{@room_code.to_json}")
    end
    dropped
  end

  def after_reload(phone)
    seen = -> { "expected use count #{@use_count_before_resume}, page #{phone.eval(RELOAD_STATE_SCRIPT)}" }
    playtest.eventually("after a reload the host continues its device save in room #{@room_code}", timeout: 15, detail: seen) do
      phone.eval("sampleGame.isReady && sampleGame.isLinkOpen && sampleGame.role === 'host' && sampleGame.code === #{@room_code.to_json} && sampleGame.useCount === #{@use_count_before_resume.to_i}")
    end
  end

  private

  def drive_one_cycle(phone, cycle)
    code, key_name = LIST_OF_ARROWS[cycle % LIST_OF_ARROWS.size]
    phone.hold_key(code, key_name, 0.25)
    tap_floor(phone, LIST_OF_FLOOR_TILES[cycle % LIST_OF_FLOOR_TILES.size])
    sleep 0.15
    if cycle.even?
      phone.press_key("Space", " ")
    else
      phone.tap_element("#use-button")
    end
    sleep 0.1
    phone.tilt(gravity_x: cycle.even? ? 4.0 : -4.0, gravity_y: 9.0, gravity_z: 0.0)
    sleep 0.25
    phone.tilt(**STANDING_GRAVITY)
    sleep 0.2
  end

  def tap_floor(phone, tile)
    column, row = tile
    point = phone.eval("sampleGame.worldToPage(#{column * TILE + TILE / 2}, #{row * TILE + TILE / 2})")
    phone.tap(point["x"], point["y"])
  end

  def check_invite(phone)
    phone.tap_element("#invite-button")
    playtest.eventually("the Invite panel opens with the room code", timeout: 5) do
      phone.eval("!document.getElementById('invite-panel').hidden && document.getElementById('invite-code').textContent === #{@room_code.to_json}")
    end
    expected_link = phone.eval("new URL('?join=' + #{@room_code.to_json}, document.baseURI).href")
    link = phone.eval("document.getElementById('invite-link').textContent")
    playtest.check("the invite link is #{expected_link}", "the panel shows #{link}") { link == expected_link && phone.eval("sampleGame.inviteUrl") == expected_link }
    qr = phone.eval(<<~JS)
      (() => {
        const canvas = document.getElementById("invite-qr");
        const pixels = canvas.getContext("2d").getImageData(0, 0, canvas.width, canvas.height).data;
        let dark = 0;
        for (let index = 0; index < pixels.length; index += 4) if (pixels[index] < 128) dark += 1;
        return { modules: sampleGame.inviteQrModules(), darkShare: dark / (pixels.length / 4) };
      })()
    JS
    playtest.check("the QR code of the invite link is painted", "#{qr["modules"]} modules, #{(qr["darkShare"] * 100).round(1)}% dark") do
      qr["modules"] >= 21 && qr["darkShare"] > 0.2 && qr["darkShare"] < 0.7
    end
    phone.tap_element("#invite-close")
    playtest.eventually("the Invite panel closes", timeout: 5) { phone.eval("document.getElementById('invite-panel').hidden") }
    @invite_link = link
  end

  def check_guest_joins_by_the_invite_link(phone)
    guest = playtest.open_phone("guest")
    guest.navigate(@invite_link)
    playtest.eventually("a guest joins room #{@room_code} through the invite link", timeout: 20) do
      guest.eval("sampleGame.isReady && sampleGame.isLinkOpen && sampleGame.role === 'guest' && sampleGame.code === #{@room_code.to_json}")
    end
    playtest.eventually("the host sees the guest's walker", timeout: 10) { phone.eval("sampleGame.walkerCount") == 2 }
    before = phone.eval("sampleGame.useCount")
    guest.tap_element("#use-button")
    playtest.eventually("the guest's Use reaches the host's world", timeout: 10) { phone.eval("sampleGame.useCount") == before + 1 }
    guest.close
  end

  # The page this run loaded, joined by its invite link and played came with
  # Amber's security headers, and so do its files.
  def check_security_headers(phone)
    ["./", "js/sample_game.js"].each do |path|
      headers = phone.eval(<<~JS)
        fetch(new URL(#{path.to_json}, document.baseURI), { cache: "no-store" }).then((response) => ({
          sniffing: response.headers.get("x-content-type-options"),
          framing: response.headers.get("x-frame-options"),
          policy: response.headers.get("content-security-policy"),
        }))
      JS
      playtest.check("#{path} is served with Amber's security headers", headers.to_json) do
        headers["sniffing"] == "nosniff" && !headers["framing"].to_s.empty? && headers["policy"].to_s.include?("frame-ancestors")
      end
    end
  end

  # Design 5.4 handoff, in a room of its own so the measured host plays on:
  # a guest holding the party copy is promoted when its host leaves, adopts
  # the room's world id and history, and saves that world under its own save.
  def check_host_handoff
    game_url = @invite_link.sub(/\?join=.*\z/, "")
    leaving_host = playtest.open_phone("handoff-host")
    leaving_host.navigate(game_url)
    playtest.eventually("a second host opens its own room for the handoff", timeout: 30) do
      leaving_host.eval("sampleGame.isReady && sampleGame.isLinkOpen && sampleGame.role === 'host' && sampleGame.code.length === 4")
    end
    handoff_code = leaving_host.eval("sampleGame.code")
    world_identifier = leaving_host.eval("sampleGame.worldIdentifier")
    staying_guest = playtest.open_phone("handoff-guest")
    staying_guest.navigate("#{game_url}?join=#{handoff_code}")
    playtest.eventually("the handoff guest joins room #{handoff_code} and holds a party copy", timeout: 20) do
      staying_guest.eval("sampleGame.isLinkOpen && sampleGame.role === 'guest' && sampleGame.hasPartyCopy")
    end
    leaving_host.tap_element("#use-button")
    playtest.eventually("the handoff guest sees the host's Use", timeout: 10) { staying_guest.eval("sampleGame.useCount") == 1 }
    leaving_host.close
    playtest.eventually("the guest takes the host role when its host leaves, adopting world #{world_identifier}", timeout: 20) do
      staying_guest.eval("sampleGame.role === 'host' && sampleGame.adoption === 'from_party_copy' && sampleGame.worldIdentifier === #{world_identifier.to_json}")
    end
    playtest.check("the promoted host keeps the world it was shown", "use_count #{staying_guest.eval("sampleGame.useCount")}") do
      staying_guest.eval("sampleGame.useCount") == 1
    end
    # The role turns host before the adoption's IndexedDB reads finish; the
    # promoted host saves once its writer is made.
    playtest.eventually("the promoted host starts writing its save", timeout: 10) { staying_guest.eval("sampleGame.isSaveWriting") }
    promoted_save = staying_guest.eval("sampleGame.checkPromotedSave()")
    playtest.check("the promoted host saves the room's world with its own hosting stint", promoted_save["detail"]) { promoted_save["ok"] }
    staying_guest.close
  end

  # A guest seated under a host leaves, its host leaves, and the guest comes
  # back (same tab, so it still holds its seat token): the relay seats it as
  # host through its welcome, and the page adopts the room's world instead of
  # sending the fresh world it loaded as the room's snapshot.
  def check_former_guest_returns_to_a_hostless_room
    game_url = @invite_link.sub(/\?join=.*\z/, "")
    first_host = playtest.open_phone("return-host")
    first_host.navigate(game_url)
    playtest.eventually("a third host opens its own room for the return", timeout: 30) do
      first_host.eval("sampleGame.isReady && sampleGame.isLinkOpen && sampleGame.role === 'host' && sampleGame.code.length === 4")
    end
    return_code = first_host.eval("sampleGame.code")
    world_identifier = first_host.eval("sampleGame.worldIdentifier")
    join_url = "#{game_url}?join=#{return_code}"
    returning_guest = playtest.open_phone("return-guest")
    returning_guest.navigate(join_url)
    playtest.eventually("the returning guest joins room #{return_code} under its host", timeout: 20) do
      returning_guest.eval("sampleGame.isLinkOpen && sampleGame.role === 'guest' && sampleGame.code === #{return_code.to_json}")
    end
    first_host.tap_element("#use-button")
    playtest.eventually("the returning guest sees the host's Use", timeout: 10) { returning_guest.eval("sampleGame.useCount") == 1 }
    returning_guest.navigate("about:blank")
    first_host.close
    sleep 1
    returning_guest.navigate(join_url)
    playtest.eventually("the former guest is welcomed as host of room #{return_code} and adopts world #{world_identifier}", timeout: 20) do
      returning_guest.eval("sampleGame.isLinkOpen && sampleGame.role === 'host' && sampleGame.worldIdentifier === #{world_identifier.to_json} && sampleGame.adoption !== null && sampleGame.adoption !== 'refused'")
    end
    playtest.check("the returning host keeps the room's world, not a fresh one", "use_count #{returning_guest.eval("sampleGame.useCount")}") do
      returning_guest.eval("sampleGame.useCount") == 1
    end
    watcher = playtest.open_phone("return-watcher")
    watcher.navigate(join_url)
    playtest.eventually("a guest joining after the return sees the room's world", timeout: 20) do
      watcher.eval("sampleGame.isLinkOpen && sampleGame.role === 'guest' && sampleGame.useCount === 1")
    end
    watcher.close
    returning_guest.close
  end

  # README's quick start: a second window of the host's own browser (same
  # profile, so the same localStorage) opens the invite link and sits down as
  # a second player under a guest id of its own (review 4, R4-1).
  def check_second_window_of_the_hosts_browser(phone)
    host_player_id = phone.eval("sampleGame.playerId")
    walkers_before = phone.eval("sampleGame.walkerCount").to_i
    second_window = phone.open_tab(label: "host-second-window")
    second_window.navigate(@invite_link)
    playtest.eventually("a second window of the host's browser joins room #{@room_code} as a guest", timeout: 20) do
      second_window.eval("sampleGame.isReady && sampleGame.isLinkOpen && sampleGame.role === 'guest' && sampleGame.code === #{@room_code.to_json} && sampleGame.playerId !== #{host_player_id.to_json}")
    end
    playtest.eventually("the host sees the second window's walker and still hosts", timeout: 10) do
      phone.eval("sampleGame.walkerCount").to_i == walkers_before + 1 && phone.eval("sampleGame.role === 'host' && sampleGame.isLinkOpen")
    end
    second_window.close
  end

  # One browser hosting its own room (review 5), in a room of its own so the
  # measured room plays on:
  # - the host window reloads with its second window seated and is host again
  #   (the relay holds the host role through the handoff grace, R5-m1);
  # - a plain tab of the same browser takes the host seat, and the window it
  #   moved from stops: a Use there changes no world (R5-m2);
  # - every host page of the browser leaves, the second window is promoted
  #   and adopts the room's world, and the host window, opened again, sits
  #   down in its room under its own player id with its seat proven while the
  #   second window hosts, its own save untouched (R5-1, scenario 1).
  def check_host_window_returns_while_its_second_window_hosts
    game_url = @invite_link.sub(/\?join=.*\z/, "")
    host_window = playtest.open_phone("window-host")
    host_window.navigate(game_url)
    playtest.eventually("a browser opens its own room for the host-window checks", timeout: 30) do
      host_window.eval("sampleGame.isReady && sampleGame.isLinkOpen && sampleGame.role === 'host' && sampleGame.code.length === 4")
    end
    code = host_window.eval("sampleGame.code")
    host_player_id = host_window.eval("sampleGame.playerId")
    host_save_id = host_window.eval("sampleGame.saveId")
    world_identifier = host_window.eval("sampleGame.worldIdentifier")
    second_window = host_window.open_tab(label: "window-second")
    second_window.navigate("#{game_url}?join=#{code}")
    playtest.eventually("the browser's second window sits down in room #{code} as a guest with a party copy", timeout: 20) do
      second_window.eval("sampleGame.isLinkOpen && sampleGame.role === 'guest' && sampleGame.hasPartyCopy && sampleGame.playerId !== #{host_player_id.to_json}")
    end
    host_window.reload
    playtest.eventually("the host window reloads with a guest seated and is host of room #{code} again", timeout: 15) do
      host_window.eval("sampleGame.isLinkOpen && sampleGame.welcomeCount > 0 && sampleGame.role === 'host' && sampleGame.code === #{code.to_json}") rescue false
    end
    playtest.check("the second window stays a guest through the host's reload", second_window.eval("sampleGame.role")) do
      second_window.eval("sampleGame.role === 'guest' && sampleGame.isLinkOpen")
    end
    plain_tab = host_window.open_tab(label: "window-plain-tab")
    plain_tab.navigate(game_url)
    playtest.eventually("a plain tab of the browser takes the host seat of room #{code}", timeout: 20) do
      plain_tab.eval("sampleGame.isLinkOpen && sampleGame.welcomeCount > 0 && sampleGame.role === 'host' && sampleGame.code === #{code.to_json}")
    end
    playtest.eventually("the window the seat moved from stops", timeout: 10) do
      host_window.eval("sampleGame.isStopped && sampleGame.role === null && !sampleGame.isSaveWriting && !sampleGame.isLinkOpen")
    end
    use_count = plain_tab.eval("sampleGame.useCount")
    stopped_use_count = host_window.eval("sampleGame.useCount")
    host_window.tap_element("#use-button")
    host_window.press_key("Space", " ")
    sleep 1.5
    playtest.check("a Use in the stopped window changes no world", "stopped #{host_window.eval("sampleGame.useCount")}, live #{plain_tab.eval("sampleGame.useCount")}") do
      host_window.eval("sampleGame.useCount") == stopped_use_count && plain_tab.eval("sampleGame.useCount") == use_count
    end
    host_window.navigate("about:blank")
    closed_at = Time.now.utc
    plain_tab.close
    playtest.eventually("the second window is promoted after the handoff grace and adopts world #{world_identifier}", timeout: 30,
                        detail: -> { promotion_state_of(second_window, closed_at) }) do
      second_window.eval("sampleGame.role === 'host' && sampleGame.adoption !== null && sampleGame.adoption !== 'refused' && sampleGame.worldIdentifier === #{world_identifier.to_json}")
    end
    host_window.navigate(game_url)
    playtest.eventually("the host window comes back into room #{code} with its proven seat while its second window hosts", timeout: 20) do
      host_window.eval("sampleGame.isLinkOpen && sampleGame.role === 'guest' && sampleGame.code === #{code.to_json} && sampleGame.isSeatProven && sampleGame.playerId === #{host_player_id.to_json}") rescue false
    end
    playtest.check("the host window opened its own save and writes none of the room's world as a guest", host_window.eval("sampleGame.saveId")) do
      host_window.eval("sampleGame.saveId") == host_save_id && !host_window.eval("sampleGame.isSaveWriting") && !host_window.eval("sampleGame.statusText").start_with?("The relay refused")
    end
    playtest.check("the second window still hosts room #{code}") { second_window.eval("sampleGame.role === 'host' && sampleGame.isLinkOpen") }
    second_window.close
    host_window.close
  end

  # What a screen that missed its promotion looks like, and when the host's tab
  # was closed. Beside the relay's room log (build/serve.log, which CI prints
  # after a miss) it tells a close the relay heard late (still a guest) from a
  # world this screen did not take over (host, with the adoption it recorded).
  def promotion_state_of(screen, closed_at)
    state = screen.eval("JSON.stringify({ role: sampleGame.role, adoption: sampleGame.adoption, isSaveWriting: sampleGame.isSaveWriting, isLinkOpen: sampleGame.isLinkOpen, status: sampleGame.statusText })")
    "host tab closed at #{closed_at.strftime("%H:%M:%S.%L")} UTC; #{state}"
  end

  # A phone that hosts its own world joins a friend's room from an invite and
  # is promoted there when the friend leaves; opened again as the plain page,
  # it finds its own world, not the friend's (review 5, R5-1, scenario 2).
  def check_phone_keeps_its_own_world_after_a_promotion_elsewhere
    game_url = @invite_link.sub(/\?join=.*\z/, "")
    own_phone = playtest.open_phone("own-world-phone")
    own_phone.navigate(game_url)
    playtest.eventually("a phone opens its own world", timeout: 30) do
      own_phone.eval("sampleGame.isReady && sampleGame.isLinkOpen && sampleGame.role === 'host' && sampleGame.code.length === 4")
    end
    own_code = own_phone.eval("sampleGame.code")
    own_world = own_phone.eval("sampleGame.worldIdentifier")
    own_phone.eval("sampleGame.flushSave()")
    friend = playtest.open_phone("own-world-friend")
    friend.navigate(game_url)
    playtest.eventually("a friend opens a room of its own", timeout: 30) do
      friend.eval("sampleGame.isReady && sampleGame.isLinkOpen && sampleGame.role === 'host' && sampleGame.code.length === 4")
    end
    friend_code = friend.eval("sampleGame.code")
    friend_world = friend.eval("sampleGame.worldIdentifier")
    own_phone.navigate("#{game_url}?join=#{friend_code}")
    playtest.eventually("the phone joins the friend's room #{friend_code} and holds a party copy", timeout: 20) do
      own_phone.eval("sampleGame.isLinkOpen && sampleGame.role === 'guest' && sampleGame.code === #{friend_code.to_json} && sampleGame.hasPartyCopy") rescue false
    end
    friend.close
    playtest.eventually("the phone is promoted in room #{friend_code} and adopts the friend's world", timeout: 30) do
      own_phone.eval("sampleGame.role === 'host' && sampleGame.worldIdentifier === #{friend_world.to_json} && sampleGame.adoption !== 'refused'")
    end
    own_phone.eval("sampleGame.flushSave()")
    own_phone.navigate(game_url)
    playtest.eventually("the plain page opens the phone's own world #{own_world} in room #{own_code} again", timeout: 20) do
      own_phone.eval("sampleGame.isLinkOpen && sampleGame.welcomeCount > 0 && sampleGame.role === 'host' && sampleGame.worldIdentifier === #{own_world.to_json} && sampleGame.code === #{own_code.to_json}") rescue false
    end
    own_phone.close
  end

  # One guest's browser: a second tab of the invite link takes the seat with
  # the seat token the first tab kept (proven), the first tab is told the
  # game is open in another tab and stops (R4-m3), and a tab reopened after
  # the last one closed gets the seat back, proven (R4-1).
  def check_guest_tabs_share_one_seat
    guest = playtest.open_phone("tabs-guest")
    guest.navigate(@invite_link)
    playtest.eventually("a guest joins room #{@room_code} in its first tab", timeout: 20) do
      guest.eval("sampleGame.isLinkOpen && sampleGame.role === 'guest' && sampleGame.code === #{@room_code.to_json}")
    end
    guest_player_id = guest.eval("sampleGame.playerId")
    second_tab = guest.open_tab(label: "tabs-guest-second")
    second_tab.navigate(@invite_link)
    playtest.eventually("the guest's second tab takes its seat in room #{@room_code} with its seat token", timeout: 20) do
      second_tab.eval("sampleGame.isLinkOpen && sampleGame.role === 'guest' && sampleGame.isSeatProven && sampleGame.playerId === #{guest_player_id.to_json}")
    end
    playtest.eventually("the first tab says the game is open in another tab", timeout: 10) do
      guest.eval("!sampleGame.isLinkOpen && document.getElementById('status-line').textContent === 'This game is open in another tab'")
    end
    sleep 2
    playtest.check("the first tab stays stopped (no reconnect loop)", guest.eval("document.getElementById('status-line').textContent")) do
      guest.eval("!sampleGame.isLinkOpen && document.getElementById('status-line').textContent === 'This game is open in another tab'")
    end
    guest.navigate("about:blank")
    second_tab.close
    sleep 1
    reopened_tab = guest.open_tab(label: "tabs-guest-reopened")
    reopened_tab.navigate(@invite_link)
    playtest.eventually("a reopened tab gets the guest's seat back, proven", timeout: 20) do
      reopened_tab.eval("sampleGame.isLinkOpen && sampleGame.role === 'guest' && sampleGame.isSeatProven && sampleGame.playerId === #{guest_player_id.to_json}")
    end
    reopened_tab.close
    guest.close
  end

  # Design 5.4 and section 9a: every phone connected, the relay restarts,
  # and a guest reaches the new relay before its host. The host's network is
  # held offline across the restart so the guest's rejoin lands first and is
  # answered no_room; the guest waits for the host instead of giving up, and
  # is back in the room with the host's world within the 3 s resume budget
  # of the host's reopen. The guest's seat is proven: the host's reopen named
  # the players of its save (R4-m1).
  def check_relay_restart_with_a_guest_back_first(phone)
    unless playtest.serving?
      playtest.check("the relay restart step runs (it needs --serve)") { false }
      return
    end
    guest = playtest.open_phone("restart-guest")
    guest.navigate(@invite_link)
    playtest.eventually("a guest joins room #{@room_code} before the relay restart", timeout: 20) do
      guest.eval("sampleGame.isLinkOpen && sampleGame.role === 'guest' && sampleGame.code === #{@room_code.to_json}")
    end
    phone.tap_element("#use-button")
    playtest.eventually("the guest sees the host's world before the restart", timeout: 10) do
      guest.eval("sampleGame.useCount") == phone.eval("sampleGame.useCount")
    end
    phone.eval("sampleGame.flushSave()")
    use_count = phone.eval("sampleGame.useCount")
    phone.emulate_network("offline")
    playtest.restart_server
    playtest.eventually("the guest reaches the restarted relay first and waits for the host", timeout: 20) do
      guest.eval("document.getElementById('status-line').textContent") == "Waiting for the host to come back"
    end
    phone.emulate_network("fast_4g")
    host_back_at = nil
    guest_back_at = nil
    deadline = Time.now + 30
    until (host_back_at && guest_back_at) || Time.now > deadline
      # A page between loads cannot answer; that poll counts as not back yet.
      host_back_at ||= Time.now if (phone.eval("sampleGame.isLinkOpen && sampleGame.role === 'host' && sampleGame.code === #{@room_code.to_json}") rescue false)
      guest_back_at ||= Time.now if (guest.eval("sampleGame.isLinkOpen && sampleGame.role === 'guest' && sampleGame.code === #{@room_code.to_json} && sampleGame.useCount === #{use_count.to_i} && document.getElementById('status-line').textContent.startsWith('Room ')") rescue false)
      sleep 0.1
    end
    playtest.check("the host reopens room #{@room_code} after the relay restart") { host_back_at }
    lag = host_back_at && guest_back_at ? (guest_back_at - host_back_at).round(2) : nil
    playtest.check("the waiting guest is back in room #{@room_code} with the host's world within 3 s of the host", "#{lag.inspect} s after the host") do
      lag && lag <= 3.0
    end
    playtest.check("the guest's seat is proven after the restart (the reopen named the save's players)") { guest.eval("sampleGame.isSeatProven") }
    guest.close
  end

  # A phone joins a friend's room from the invite link, is promoted when the
  # friend leaves, plays on and closes its page. The relay restarts, so the
  # room is gone from its memory, and the invite link opened again on that
  # phone reopens the room as its host with the adopted world at its newest
  # use count (design 5.4 "Opening a save later"; review 6, R6-1).
  def check_promoted_join_page_reopens_its_room_after_a_relay_restart
    unless playtest.serving?
      playtest.check("the promoted reopen step runs (it needs --serve)") { false }
      return
    end
    game_url = @invite_link.sub(/\?join=.*\z/, "")
    friend = playtest.open_phone("reopen-friend")
    friend.navigate(game_url)
    playtest.eventually("a friend opens a room for the promoted reopen", timeout: 30) do
      friend.eval("sampleGame.isReady && sampleGame.isLinkOpen && sampleGame.role === 'host' && sampleGame.code.length === 4")
    end
    code = friend.eval("sampleGame.code")
    world_identifier = friend.eval("sampleGame.worldIdentifier")
    join_url = "#{game_url}?join=#{code}"
    promoted = playtest.open_phone("reopen-promoted")
    promoted.navigate(join_url)
    playtest.eventually("a phone joins room #{code} from the invite link and holds a party copy", timeout: 20) do
      promoted.eval("sampleGame.isLinkOpen && sampleGame.role === 'guest' && sampleGame.code === #{code.to_json} && sampleGame.hasPartyCopy")
    end
    friend.tap_element("#use-button")
    playtest.eventually("the joined phone sees the friend's Use", timeout: 10) { promoted.eval("sampleGame.useCount") == 1 }
    friend.close
    playtest.eventually("the joined phone is promoted in room #{code} and adopts world #{world_identifier}", timeout: 30) do
      promoted.eval("sampleGame.role === 'host' && sampleGame.worldIdentifier === #{world_identifier.to_json} && sampleGame.adoption !== null && sampleGame.adoption !== 'refused'")
    end
    playtest.eventually("the promoted phone starts writing its save", timeout: 10) { promoted.eval("sampleGame.isSaveWriting") }
    2.times do
      promoted.tap_element("#use-button")
      sleep 0.3
    end
    playtest.eventually("the promoted phone plays on in room #{code}", timeout: 10) { promoted.eval("sampleGame.useCount") == 3 }
    use_count = promoted.eval("sampleGame.useCount")
    promoted.eval("sampleGame.flushSave()")
    promoted.navigate("about:blank")
    playtest.restart_server
    promoted.navigate(join_url)
    playtest.eventually("the invite link reopens room #{code} on the promoted phone with world #{world_identifier} at use count #{use_count}", timeout: 20) do
      promoted.eval("sampleGame.isLinkOpen && sampleGame.welcomeCount > 0 && sampleGame.role === 'host' && sampleGame.code === #{code.to_json} && sampleGame.worldIdentifier === #{world_identifier.to_json} && sampleGame.useCount === #{use_count.to_i}") rescue false
    end
    promoted.close
  end

  # R7-1, accepted: the friend's page is asked about the phone's newer save
  # and, on the tap, the room continues from the phone's use count; the
  # friend's own copy stays as an other-branch entry.
  def check_host_plays_from_a_guests_newer_save_on_a_tap
    setting = promoted_phone_ahead_of_a_friend_who_reopens_first("copy-accept")
    return unless setting
    friend, phone, code = setting
    friend.tap_element("#copy-accept")
    playtest.eventually("on the tap, room #{code} continues from the phone's newer save at use count 2", timeout: 20) do
      friend.eval("sampleGame.role === 'host' && sampleGame.useCount === 2 && sampleGame.copyQuestion === null") &&
        phone.eval("sampleGame.role === 'guest' && sampleGame.useCount === 2")
    end
    friend.tap_element("#use-button")
    playtest.eventually("the room plays on from the newer count (use count 3 on both phones)", timeout: 10) do
      friend.eval("sampleGame.useCount") == 3 && phone.eval("sampleGame.useCount") == 3
    end
    friend.eval("sampleGame.flushSave()")
    branches = friend.eval("sampleGame.otherBranchUseCounts()")
    playtest.check("the friend's own older copy is kept as an other-branch entry", "other branches at use counts #{branches.inspect}") { branches == [0] }
    playtest.eventually("the phone's newer-save line goes away once the room descends from its save", timeout: 40) { !phone.eval("sampleGame.hasNewerCopyNote") }
    friend.close
    phone.close
  end

  # R7-1, declined: the room stays on the friend's copy, the phone keeps its
  # newer save as an other-branch entry it lists, and when the friend leaves
  # and the phone is promoted in the room again, that save still holds use
  # count 2 (before this fix the promotion wrote the room's older world over it).
  def check_declined_newer_save_stays_as_an_other_branch
    setting = promoted_phone_ahead_of_a_friend_who_reopens_first("copy-decline")
    return unless setting
    friend, phone, code = setting
    friend.tap_element("#copy-decline")
    playtest.eventually("on the decline, the phone keeps its newer save as an other branch it lists", timeout: 20) do
      phone.eval("sampleGame.otherBranchUseCounts()") == [2] && phone.eval("sampleGame.otherBranchesShown()").length == 1
    end
    playtest.check("the room stays on the friend's copy", "use counts #{friend.eval("sampleGame.useCount")} / #{phone.eval("sampleGame.useCount")}") do
      friend.eval("sampleGame.useCount") == 0 && phone.eval("sampleGame.useCount") == 0
    end
    friend.close
    playtest.eventually("the phone is promoted in room #{code} again", timeout: 30) do
      phone.eval("sampleGame.role === 'host' && sampleGame.isSaveWriting")
    end
    phone.tap_element("#use-button")
    playtest.eventually("the promoted phone plays the room's world", timeout: 10) { phone.eval("sampleGame.useCount") == 1 }
    phone.eval("sampleGame.flushSave()")
    branches = phone.eval("sampleGame.otherBranchUseCounts()")
    playtest.check("after the promotion the phone's newer save still holds use count 2", "other branches at use counts #{branches.inspect}") { branches.include?(2) }
    phone.close
  end

  # A friend hosts a room from a tab of its browser and a phone joins it from
  # the invite link. The friend's tab closes (its browser storage stays); the
  # phone is promoted, plays to use count 2 and closes its page. The relay
  # restarts, so the room leaves its memory; the friend's plain page reopens
  # the room first from its own save, two Uses behind, and the phone opens the
  # invite link again and is seated as a guest. Answers [friend, phone, code]
  # once the friend's page asks about the phone's save, or nil without --serve.
  def promoted_phone_ahead_of_a_friend_who_reopens_first(label)
    unless playtest.serving?
      playtest.check("the #{label} step runs (it needs --serve)") { false }
      return nil
    end
    game_url = @invite_link.sub(/\?join=.*\z/, "")
    friend = playtest.open_phone("#{label}-friend")
    friend_tab = friend.open_tab(label: "#{label}-friend-tab")
    friend_tab.navigate(game_url)
    playtest.eventually("a friend opens a room for the #{label} step", timeout: 30) do
      friend_tab.eval("sampleGame.isReady && sampleGame.isLinkOpen && sampleGame.role === 'host' && sampleGame.code.length === 4")
    end
    code = friend_tab.eval("sampleGame.code")
    join_url = "#{game_url}?join=#{code}"
    phone = playtest.open_phone("#{label}-phone")
    phone.navigate(join_url)
    playtest.eventually("a phone joins room #{code} from the invite link and holds a party copy", timeout: 20) do
      phone.eval("sampleGame.isLinkOpen && sampleGame.role === 'guest' && sampleGame.code === #{code.to_json} && sampleGame.hasPartyCopy")
    end
    friend_tab.eval("sampleGame.flushSave()")
    closed_at = Time.now.utc
    friend_tab.close
    playtest.eventually("the phone is promoted in room #{code} and saves", timeout: 30, detail: -> { promotion_state_of(phone, closed_at) }) do
      phone.eval("sampleGame.role === 'host' && sampleGame.isSaveWriting")
    end
    2.times do
      phone.tap_element("#use-button")
      sleep 0.3
    end
    playtest.eventually("the promoted phone plays ahead to use count 2", timeout: 10) { phone.eval("sampleGame.useCount") == 2 }
    phone.eval("sampleGame.flushSave()")
    phone.navigate("about:blank")
    playtest.restart_server
    friend.navigate(game_url)
    playtest.eventually("the friend reopens room #{code} first, from its own save at use count 0", timeout: 20) do
      friend.eval("sampleGame.isLinkOpen && sampleGame.welcomeCount > 0 && sampleGame.role === 'host' && sampleGame.code === #{code.to_json} && sampleGame.useCount === 0") rescue false
    end
    phone.navigate(join_url)
    playtest.eventually("the phone opens the invite link again and is seated as a guest in the older world", timeout: 20) do
      phone.eval("sampleGame.isLinkOpen && sampleGame.role === 'guest' && sampleGame.code === #{code.to_json} && sampleGame.useCount === 0") rescue false
    end
    # The change count counts every applied action (each step a walker takes
    # too), so the check reads the question's shape, not a number of changes.
    playtest.eventually("the friend is asked whether to play from the phone's save", timeout: 15) do
      question = friend.eval("sampleGame.copyQuestion") || ""
      question.start_with?("Player ") && question.include?(" has a ") && question.end_with?("Play from theirs?")
    end
    playtest.eventually("the phone says it has a newer save of this game, with Save to file", timeout: 40) { phone.eval("sampleGame.hasNewerCopyNote") }
    [friend, phone, code]
  end
end
