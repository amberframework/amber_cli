module AmberLSP::Lookup
  # The Crystal files the project layer is built from and keyed by.
  class ListProjectSourcePaths
    def initialize(@root_path : String)
    end

    def perform : Array(String)
      list_of_paths = [] of String
      {"src", "config"}.each do |directory_name|
        directory_path = File.join(@root_path, directory_name)
        next unless File.directory?(directory_path)

        list_of_paths.concat(Dir.glob(File.join(directory_path, "**", "*.cr")))
      end
      list_of_paths.sort
    end
  end
end
