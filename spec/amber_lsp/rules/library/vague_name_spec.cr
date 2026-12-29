require "./spec_helper"

describe AmberLSP::Rules::Library::Support::VagueName do
  describe ".vague?" do
    it "reports each listed name" do
      AmberLSP::Rules::Library::Support::VagueName::LIST_OF_VAGUE_NAMES.each do |name|
        AmberLSP::Rules::Library::Support::VagueName.vague?(name).should be_true, name
      end
    end

    context "at the boundary: a name of one letter" do
      it "reports every letter except the loop counters i, j and k" do
        list_of_clear_letters = ('a'..'z').map(&.to_s).reject { |name| AmberLSP::Rules::Library::Support::VagueName.vague?(name) }
        list_of_clear_letters.should eq(%w[i j k])
      end
    end

    context "just past the boundary: a name that says a little more" do
      it "accepts two letters, a longer word around a listed one, and an unused value" do
        %w[id ab item_record data_source _ _item _x].each do |name|
          AmberLSP::Rules::Library::Support::VagueName.vague?(name).should be_false, name
        end
      end
    end
  end
end
