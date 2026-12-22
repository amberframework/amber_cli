require "./spec_helper"

describe AmberLSP::LibraryLint::ResolveLibraryLintPaths do
  describe "#perform" do
    it "resolves a requested file relative to its project" do
      with_tempdir do |root|
        File.write(File.join(root, "sample.cr"), "")
        resolver = AmberLSP::LibraryLint::ResolveLibraryLintPaths.new(root, ["sample.cr"], true)
        resolver.perform.should eq(["sample.cr"])
      end
    end

    context "at the boundary" do
      it "allows missing implicit directories" do
        with_tempdir do |root|
          resolver = AmberLSP::LibraryLint::ResolveLibraryLintPaths.new(root, %w[src spec], false)
          resolver.perform.should be_empty
        end
      end
    end

    context "just past the boundary" do
      it "names the explicit path before normalization or root containment checks" do
        with_tempdir do |root|
          ["./missing.cr", "../missing_#{File.basename(root)}.cr", "/does/not/exist"].each do |path|
            resolver = AmberLSP::LibraryLint::ResolveLibraryLintPaths.new(root, [path], true)
            expect_raises(AmberLSP::LibraryLint::InvalidArguments, "Path does not exist: #{path}") do
              resolver.perform
            end
          end
        end
      end
    end
  end
end
