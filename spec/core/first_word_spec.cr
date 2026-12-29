require "spec"
require "../../src/amber_cli/first_word"

# Every word that `amber` answers itself, with what it asks for.
WORDS_AMBER_ANSWERS = {
  "--help"    => AmberCLI::FirstWord::Help,
  "-h"        => AmberCLI::FirstWord::Help,
  "help"      => AmberCLI::FirstWord::Help,
  "--version" => AmberCLI::FirstWord::Version,
  "-v"        => AmberCLI::FirstWord::Version,
  "version"   => AmberCLI::FirstWord::Version,
}

# What may follow the first word: nothing, one word, or two.
LIST_OF_FOLLOWING_WORDS = [[] of String, ["routes"], ["--extra"], ["--help"], ["--version"], ["new", "shop"]]

describe AmberCLI::FirstWord do
  describe ".of" do
    it "reads each word that amber answers itself, whatever follows it" do
      WORDS_AMBER_ANSWERS.each do |word, asked_for|
        LIST_OF_FOLLOWING_WORDS.each do |following|
          AmberCLI::FirstWord.of([word] + following).should eq(asked_for), "#{word} #{following}"
        end
      end
    end

    it "leaves an option after a command to that command" do
      WORDS_AMBER_ANSWERS.each_key do |word|
        AmberCLI::FirstWord.of(["routes", word]).should eq(AmberCLI::FirstWord::Command), word
      end
    end

    context "at the boundary" do
      it "reads no word at all as a request for the help" do
        AmberCLI::FirstWord.of([] of String).should eq(AmberCLI::FirstWord::Help)
      end
    end

    context "just past the boundary" do
      it "leaves an empty word to the commands" do
        AmberCLI::FirstWord.of([""]).should_not eq(AmberCLI::FirstWord::Help)
        AmberCLI::FirstWord.of([""]).should eq(AmberCLI::FirstWord::Command)
      end

      it "leaves every other word to the commands, one letter away included" do
        list_of_other_words = ["--", "routes", "new"]
        WORDS_AMBER_ANSWERS.each_key { |word| list_of_other_words << word.rchop << "#{word}s" << word.upcase }
        list_of_other_words = list_of_other_words.uniq - WORDS_AMBER_ANSWERS.keys
        list_of_other_words.size.should eq(20)
        list_of_other_words.each do |word|
          AmberCLI::FirstWord.of([word]).should eq(AmberCLI::FirstWord::Command), word
        end
      end
    end
  end
end
