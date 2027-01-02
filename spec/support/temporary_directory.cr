require "file_utils"

# A directory that exists only for the duration of the block.
def with_temporary_directory(& : String ->) : Nil
  directory = File.join(Dir.tempdir, "amber_cli_spec_#{Random::Secure.hex(8)}")
  Dir.mkdir_p(directory)
  begin
    yield directory
  ensure
    FileUtils.rm_rf(directory)
  end
end
