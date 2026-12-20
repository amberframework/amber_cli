module AmberLSP::Lookup
  # Creates a folder that other processes may be creating at the same moment.
  #
  # `Dir.mkdir_p` looks for each folder before making it, so when another
  # process makes one in between, it raises `File::AlreadyExistsError`.
  class CreateSharedDirectory
    # *path* is the folder to create, along with every missing folder above it.
    def initialize(@path : String)
    end

    # Returns once the folder exists. Raises `File::Error` when it cannot be
    # made, for example because a file has its name.
    def perform : Nil
      # Each pass another process wins leaves one more folder in place, so as
      # many passes as the path has parts are enough.
      Path[@path].parts.size.times do
        return create_missing_folders
      rescue File::AlreadyExistsError
        next
      end
      create_missing_folders
    end

    protected def create_missing_folders : Nil
      Dir.mkdir_p(@path)
    end
  end
end
