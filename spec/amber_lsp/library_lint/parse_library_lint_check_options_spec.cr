require "./spec_helper"

describe AmberLSP::LibraryLint::ParseLibraryLintCheckOptions do
  describe "#perform" do
    it "keeps explicit paths for the selected scope" do
      parser = AmberLSP::LibraryLint::ParseLibraryLintCheckOptions.new(%w[--all src])
      parser.perform.list_of_paths.should eq(["src"])
    end

    context "at the boundary" do
      it "requires a scope before expanding globs" do
        parser = AmberLSP::LibraryLint::ParseLibraryLintCheckOptions.new(["*.cr"])
        expect_raises(AmberLSP::LibraryLint::InvalidArguments, "Provide --since REF or --all") do
          parser.perform
        end
      end

      it "requires a scope for an existing path under the supplied root" do
        with_tempdir do |root|
          File.write(File.join(root, "sample.cr"), "")
          parser = AmberLSP::LibraryLint::ParseLibraryLintCheckOptions.new(["sample.cr", "--root", root])
          expect_raises(AmberLSP::LibraryLint::InvalidArguments, "Provide --since REF or --all") do
            parser.perform
          end
        end
      end
    end

    context "just past the boundary" do
      it "reports a missing path before the missing scope" do
        with_tempdir do |root|
          parser = AmberLSP::LibraryLint::ParseLibraryLintCheckOptions.new(["src", "--root", root])
          expect_raises(AmberLSP::LibraryLint::InvalidArguments, "Path does not exist: src") do
            parser.perform
          end
        end
      end
    end
  end
end
