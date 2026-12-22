require "./spec_helper"

def stand(player_id : String, feet_x : Float64, feet_y : Float64) : SampleGame::PlayerAction
  SampleGame::PlayerAction.new(player_id, "stand", feet_x, feet_y)
end

describe SampleGame::World do
  it "declares one action of each kind the page binds" do
    manifest = SampleGame::World.action_set.manifest.to_json
    manifest.should eq(%({"manifest_version":1,"list_of_actions":[{"action_identifier":"move","action_kind":"axis2"},) +
                       %({"action_identifier":"steer","action_kind":"axis1"},{"action_identifier":"use","action_kind":"button"},) +
                       %({"action_identifier":"walk_to","action_kind":"tap_target"}]}))
  end

  it "seats a new walker on its seat's standing point" do
    world = SampleGame::World.new
    world.apply(stand("host", 0.0, 0.0)).accepted?.should be_true
    walker = world.walker_for("host").should_not be_nil
    {walker.feet_x, walker.feet_y}.should eq({40.0, 42.0})
  end

  it "moves a walker by a short stride and refuses a long one or a wall" do
    world = SampleGame::World.new
    world.apply(stand("host", 0.0, 0.0))
    world.apply(stand("host", 50.0, 42.0)).accepted?.should be_true
    world.apply(stand("host", 150.0, 42.0)).reason.should eq("That stride is too long")
    world.apply(stand("host", 50.0, 4.0)).reason.should eq("That spot is inside a wall")
    world.walker_for("host").try(&.feet_x).should eq(50.0)
  end

  it "flips the lamp and counts each use" do
    world = SampleGame::World.new
    world.apply(SampleGame::PlayerAction.new("guest", "use")).accepted?.should be_true
    world.lamp_lit?.should be_true
    world.apply(SampleGame::PlayerAction.new("host", "use"))
    world.lamp_lit?.should be_false
    world.use_count.should eq(2)
  end

  it "counts a use on the walker of the player who used the switch, and only on that walker" do
    world = SampleGame::World.new
    world.apply(stand("host", 0.0, 0.0))
    world.apply(stand("guest", 0.0, 0.0))
    world.apply(SampleGame::PlayerAction.new("guest", "use"))
    world.apply(SampleGame::PlayerAction.new("guest", "use"))
    world.apply(SampleGame::PlayerAction.new("host", "use"))
    seated_guest = world.walker_for("guest").should_not be_nil
    world.apply(stand("guest", seated_guest.feet_x + 4.0, seated_guest.feet_y)).accepted?.should be_true
    world.use_count.should eq(3)
    host = world.walker_for("host").should_not be_nil
    host.use_count.should eq(1)
    guest = world.walker_for("guest").should_not be_nil
    guest.use_count.should eq(2)
    guest.feet_x.should eq(seated_guest.feet_x + 4.0)
  end

  it "reads a walker saved before walkers kept their own use count as having used the switch 0 times" do
    world = SampleGame::World.from_json(%({"list_of_walkers":[{"player_id":"host","feet_x":40.0,"feet_y":42.0}],"lamp_lit":true,"use_count":5,"elapsed_ms":0.0}))
    saved_host = world.walker_for("host").should_not be_nil
    saved_host.use_count.should eq(0)
    world.apply(SampleGame::PlayerAction.new("host", "use"))
    host = world.walker_for("host").should_not be_nil
    host.use_count.should eq(1)
    world.use_count.should eq(6)
  end

  it "refuses an act it does not know and an action with no player" do
    world = SampleGame::World.new
    world.apply(SampleGame::PlayerAction.new("host", "jump")).accepted?.should be_false
    world.apply(SampleGame::PlayerAction.new("", "use")).accepted?.should be_false
  end

  it "keeps the world through the JSON round trip the bridge uses" do
    world = SampleGame::World.new
    world.apply(stand("host", 0.0, 0.0))
    world.apply(SampleGame::PlayerAction.new("host", "use"))
    world.advance(16.5)
    copy = SampleGame::World.from_json(world.to_json)
    copy.to_json.should eq(world.to_json)
    copy.lamp_lit?.should be_true
  end
end

describe SampleGame::Room do
  it "walls the edge and the inner wall and leaves the switch tile open" do
    room = SampleGame::Room.new
    room.blocked?(0, 0).should be_true
    room.blocked?(5, 3).should be_true
    room.blocked?(6, 5).should be_false
    room.blocked?(-1, 4).should be_true
    room.doorway_at(6, 5).should be_nil
  end
end

describe AmberGameKit::Bridge do
  it "runs the sample world through the rules host the exports wrap" do
    host = AmberGameKit::Bridge::RulesHost(SampleGame::World, SampleGame::PlayerAction, SampleGame::Atlas).new("sample")
    text = %({"player_id":"host","act":"use"})
    host.input_buffer.to_unsafe.copy_from(text.to_unsafe, text.bytesize)
    host.apply(text.bytesize).should eq(%({"accepted":true,"reason":""}))
    host.history.change_count.should eq(1)
    route = host.route(0, 40.0, 42.0, 9, 7)
    route.should start_with("[{")
  end
end
