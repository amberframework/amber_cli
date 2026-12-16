require "./spec_helper"

describe AmberLSP::Rules::Library::UnparsedFile do
  describe "#check" do
    it "reports nothing for a file that parses" do
      source_code = "module Sample\n  def ready : Nil\n    work\n  end\nend\n"
      issues = library_rule_diagnostics(AmberLSP::Rules::Library::UnparsedFile.new, source_code)
      issues.should be_empty
    end

    it "reports nothing for a constant set from a macro expression that runs a command" do
      source_code = "module Sample\n  VERSION = {{ `shards version \#{__DIR__}`.strip.stringify }}\nend\n"
      issues = library_rule_diagnostics(AmberLSP::Rules::Library::UnparsedFile.new, source_code)
      issues.should be_empty
    end

    context "at the boundary: the file holds no code" do
      it "reports nothing for an empty file" do
        issues = library_rule_diagnostics(AmberLSP::Rules::Library::UnparsedFile.new, "")
        issues.should be_empty
      end

      it "reports nothing for a file of blank lines and a comment" do
        issues = library_rule_diagnostics(AmberLSP::Rules::Library::UnparsedFile.new, "\n  \n# only a comment\n")
        issues.should be_empty
      end
    end

    context "just past the boundary: the file has one parse error" do
      it "reports exactly one finding naming the error and its line" do
        source_code = "def ready : Nil\n  work\n"
        issues = library_rule_diagnostics(AmberLSP::Rules::Library::UnparsedFile.new, source_code)

        issues.size.should eq(1)
        issue = issues.first
        issue.code.should eq("library/unparsed-file")
        issue.severity.should eq(AmberLSP::Rules::Severity::Error)
        issue.message.should eq("File could not be parsed, so no other rule checked it: expecting identifier 'end', not 'EOF' (line 3)")
        issue.range.start.line.should eq(2)
        issue.range.start.character.should eq(0)
      end

      it "reports one finding at the first error when the file has two" do
        source_code = "x = )\ny = )\n"
        issues = library_rule_diagnostics(AmberLSP::Rules::Library::UnparsedFile.new, source_code)

        issues.size.should eq(1)
        issues.first.message.should eq("File could not be parsed, so no other rule checked it: unexpected token: \")\" (line 1)")
        issues.first.range.start.line.should eq(0)
        issues.first.range.start.character.should eq(4)
        issues.first.range.end.character.should eq(5)
      end
    end

    context "when the path is not a Crystal file" do
      it "reports nothing" do
        issues = library_rule_diagnostics(AmberLSP::Rules::Library::UnparsedFile.new, "def ready\n", "src/notes.txt")
        issues.should be_empty
      end
    end
  end
end
