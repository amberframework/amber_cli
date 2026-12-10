require "./spec_helper"

private def input(player : String, move : {Float64, Float64} = {0.0, 0.0}, pressed : Array(String) = [] of String) : AmberGameKit::Mac::PlayerInput
  AmberGameKit::Mac::PlayerInput.new(player, {} of String => Float64, {"move" => move}, pressed, pressed)
end

describe SampleGame::Mac::PlaySampleGameOnMac do
  it "seats a walker on its player's first input and walks it at the page's speed, sliding along walls" do
    with_save_folder do |folder|
      game = SampleGame::Mac::PlaySampleGameOnMac.new(spec_settings, AmberGameKit::Mac::RunOptions.new(save_root: folder))
      game.apply_player_input(input("mac-keyboard"), 16.0)
      game.walker_for("mac-keyboard").should be_nil
      game.apply_player_input(input("mac-keyboard", {1.0, 0.0}), 500.0)
      walker = game.walker_for("mac-keyboard").should_not be_nil
      walker.feet_x.should be_close(40.0 + 32.0, 0.0001)
      walker.feet_y.should eq 42.0
      20.times { game.apply_player_input(input("mac-keyboard", {0.0, -1.0}), 100.0) }
      top = game.walker_for("mac-keyboard").should_not be_nil
      top.feet_y.should be < 42.0
      top.feet_y.should be >= 20.0 # the wall row above stops the feet box (top 4 px) at y 20
    end
  end

  it "flips the lamp on a use press, saves it, and a relaunch loads the same fingerprint" do
    with_save_folder do |folder|
      game = SampleGame::Mac::PlaySampleGameOnMac.new(spec_settings, AmberGameKit::Mac::RunOptions.new(save_root: folder))
      game.apply_player_input(input(AmberGameKit::Mac::DeviceSeat.controller_player(0), pressed: ["use"]), 16.0)
      game.world.lamp_lit?.should be_true
      game.save_write_count.should eq 1
      game.save_fingerprint.should eq "uses=1 lamp=lit"
      relaunched = SampleGame::Mac::PlaySampleGameOnMac.new(spec_settings, AmberGameKit::Mac::RunOptions.new(check_save: true, save_root: folder))
      relaunched.loaded_save_fingerprint.should eq "uses=1 lamp=lit"
    end
  end
end

describe SampleGame::Mac::BuildRoomDrawList do
  it "draws every tile as two triangles and each walker as fans" do
    world = SampleGame::World.new
    list = AmberGameKit::Mac::DrawList.new
    SampleGame::Mac::BuildRoomDrawList.new(list, world).perform
    tile_count = SampleGame::Room::LIST_OF_ROWS.sum(&.size)
    list.size.should eq tile_count * 6
    world.apply(SampleGame::PlayerAction.new("host", "stand"))
    list.clear
    SampleGame::Mac::BuildRoomDrawList.new(list, world).perform
    list.size.should eq tile_count * 6 + (14 + 14 + 14 + 10) * 3
  end

  it "lights the switch tile and adds a glow while the lamp is lit" do
    world = SampleGame::World.new
    dark = AmberGameKit::Mac::DrawList.new
    SampleGame::Mac::BuildRoomDrawList.new(dark, world).perform
    world.apply(SampleGame::PlayerAction.new("host", "use"))
    lit = AmberGameKit::Mac::DrawList.new
    SampleGame::Mac::BuildRoomDrawList.new(lit, world).perform
    lit.size.should eq dark.size + (24 - 2) * 3
    lit.list_of_vertices.any? { |vertex| vertex.g == SampleGame::Mac::BuildRoomDrawList::SWITCH_LIT.green }.should be_true
  end
end
