require "../spec_helper"
require "../../../src/amber_lsp/lookup/create_shared_directory"

# Makes one more folder of the path before each of the first passes, as another
# process would between the check and the creation.
private class CreateDirectoryWhileOthersDo < AmberLSP::Lookup::CreateSharedDirectory
  getter passes = 0_u8

  def initialize(path : String, @list_of_folders_others_make : Array(String))
    super(path)
  end

  protected def create_missing_folders : Nil
    @passes += 1
    if folder = @list_of_folders_others_make.shift?
      Dir.mkdir(folder)
      raise File::AlreadyExistsError.new("Unable to create directory", file: folder)
    end
    super
  end
end

describe AmberLSP::Lookup::CreateSharedDirectory do
  describe "#perform" do
    it "creates every missing folder, and accepts one that exists" do
      with_tempdir do |root|
        path = File.join(root, "a", "b")
        2.times { AmberLSP::Lookup::CreateSharedDirectory.new(path).perform }
        Dir.exists?(path).should be_true
      end
    end

    it "goes on when other processes make each folder of the path first" do
      with_tempdir do |root|
        list_of_folders = [File.join(root, "a"), File.join(root, "a", "b"), File.join(root, "a", "b", "c")]
        creation = CreateDirectoryWhileOthersDo.new(File.join(root, "a", "b", "c", "d"), list_of_folders)
        creation.perform
        Dir.exists?(File.join(root, "a", "b", "c", "d")).should be_true
        creation.passes.should eq(4)
      end
    end

    context "just past the boundary: a path that cannot become a folder" do
      it "raises when a file has the folder's name" do
        with_tempdir do |root|
          File.write(File.join(root, "taken"), "")
          expect_raises(File::AlreadyExistsError, "Unable to create directory") do
            AmberLSP::Lookup::CreateSharedDirectory.new(File.join(root, "taken")).perform
          end
        end
      end

      it "raises when the path is empty" do
        expect_raises(File::NotFoundError, "Unable to create directory") { AmberLSP::Lookup::CreateSharedDirectory.new("").perform }
      end
    end
  end
end
