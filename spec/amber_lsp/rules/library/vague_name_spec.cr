require "./spec_helper"

# The names the rule has reported since its first version, written out here so
# that a name lost from the production list, or added to it, fails this spec.
private LIST_OF_REPORTED_NAMES = %w[
  tmp temp val vals res ret retval obj arr ary lst str num idx info
  data item items stuff thing things m x y z
]

describe AmberLSP::Rules::Library::Support::VagueName do
  it "lists exactly the 25 names" do
    AmberLSP::Rules::Library::Support::VagueName::LIST_OF_VAGUE_NAMES.sort.should eq(LIST_OF_REPORTED_NAMES.sort)
  end

  describe ".vague?" do
    it "is true for each of the 25 names" do
      LIST_OF_REPORTED_NAMES.size.should eq(25)
      LIST_OF_REPORTED_NAMES.each do |name|
        AmberLSP::Rules::Library::Support::VagueName.vague?(name).should be_true, name
      end
    end

    it "makes the rule report each of the 25 names of a local variable" do
      source = "def load\n#{LIST_OF_REPORTED_NAMES.map { |name| "  #{name} = 1\n" }.join}end\n"
      list_of_messages = AmberLSP::Rules::Library::VagueInternalName.new.check("src/load.cr", source).map(&.message)
      list_of_messages.should eq(LIST_OF_REPORTED_NAMES.map { |name| "Use a descriptive internal name instead of `#{name}`" })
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
