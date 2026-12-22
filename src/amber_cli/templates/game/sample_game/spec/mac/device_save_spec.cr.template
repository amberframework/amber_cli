require "./spec_helper"

describe "the sample game's Mac device save" do
  it "writes the kit's SaveEnvelope that a phone's RulesHost loads, and the phone's later save descends from it" do
    with_save_folder do |folder|
      path = AmberGameKit::Mac::DeviceSavePath.new("spec.sample-game", folder)
      world = SampleGame::World.new
      history = AmberGameKit::Saves::WorldHistory.begin_new_world
      history = history.after_one_change if world.apply(SampleGame::PlayerAction.new("mac-keyboard", "stand")).accepted?
      AmberGameKit::Mac::WriteDeviceSave.new(path, "sample_game", 1, history, world.to_json).perform
      File.info(path.file).permissions.value.should eq 0o600
      mac_copy = AmberGameKit::Saves::SaveEnvelope.from_json(File.read(path.file))

      host = AmberGameKit::Bridge::RulesHost(SampleGame::World, SampleGame::PlayerAction, SampleGame::Atlas).new("sample_game")
      length = host.input_buffer.write(File.read(path.file))
      host.load_save(length).should eq AmberGameKit::Saves::LoadOutcome::Loaded
      2.times do |index|
        length = host.input_buffer.write(SampleGame::PlayerAction.new("phone-#{index}", "use").to_json)
        host.apply(length)
      end
      length = host.input_buffer.write("")
      phone_copy = AmberGameKit::Saves::SaveEnvelope.from_json(host.save_json(length))

      AmberGameKit::Saves::CompareCopies.new(mac_copy, phone_copy).perform.should eq AmberGameKit::Saves::CopyRelation::Ancestor
      AmberGameKit::Saves::CompareCopies.new(phone_copy, mac_copy).perform.should eq AmberGameKit::Saves::CopyRelation::Descendant
    end
  end

  it "reads its own save back and refuses another game's" do
    with_save_folder do |folder|
      path = AmberGameKit::Mac::DeviceSavePath.new("spec.sample-game", folder)
      migration = SampleGame::World.save_format_migration
      AmberGameKit::Mac::ReadDeviceSave.new(path, "sample_game", migration).perform.envelope.should be_nil
      AmberGameKit::Mac::WriteDeviceSave.new(path, "sample_game", 1, AmberGameKit::Saves::WorldHistory.begin_new_world, SampleGame::World.new.to_json).perform
      AmberGameKit::Mac::ReadDeviceSave.new(path, "sample_game", migration).perform.envelope.should_not be_nil
      refused = AmberGameKit::Mac::ReadDeviceSave.new(path, "another_game", migration).perform
      refused.envelope.should be_nil
      refused.message.should eq AmberGameKit::Saves::LoadSave::OTHER_GAME_MESSAGE
    end
  end
end
