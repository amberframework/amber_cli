require "./spec_helper"

private def print_contexts(list_of_arguments : Array(String)) : Tuple(Int32, String, String)
  output = IO::Memory.new
  error_output = IO::Memory.new
  status = AmberLSP::LibraryRulePacks::PrintDetectedRulePackContexts.new(list_of_arguments, output, error_output).perform
  {status, output.to_s, error_output.to_s}
end

describe AmberLSP::LibraryRulePacks::PrintDetectedRulePackContexts do
  describe "#perform" do
    it "says on stdout when no rule pack applies to the given root" do
      with_tempdir do |root|
        File.write(File.join(root, "shard.yml"), "name: plain\nversion: 0.1.0\n")
        print_contexts(["--root", root]).should eq({0, "No library rule packs apply to this project.\n", ""})
      end
    end

    context "at the boundary" do
      it "prints its usage for either help flag" do
        ["--help", "-h"].each do |flag|
          print_contexts([flag]).should eq({0, "#{AmberLSP::LibraryRulePacks::PrintDetectedRulePackContexts::USAGE}\n", ""})
        end
      end
    end

    context "just past the boundary" do
      it "names the refused argument on stderr with exit status 1" do
        {
          ["--unexpected"] => %(unexpected argument "--unexpected"),
          [""]             => %(unexpected argument ""),
          ["--root"]       => "--root requires a directory",
        }.each do |list_of_arguments, message|
          status, output, error_output = print_contexts(list_of_arguments)
          status.should eq(1)
          output.should be_empty
          error_output.should eq("amber-lsp context failed: ArgumentError: #{message}\n")
        end
      end
    end
  end
end
