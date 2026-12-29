require "yaml"

module AmberCLI::Agent
  # Finds the file that `amber setup:agent` lets an agent build and watch.
  class FindProjectMainFile
    # Takes the folder of the project.
    def initialize(@project_root : String)
    end

    # Returns the main file of the first target in `shard.yml`, or `src/NAME.cr`
    # when there are no targets. Returns nil when that is not an existing
    # Crystal file with a plain path inside the project.
    def perform : String?
      manifest_path = File.join(@project_root, "shard.yml")
      return unless File.file?(manifest_path)

      manifest = YAML.parse(File.read(manifest_path))
      return unless manifest.as_h?

      if first_target = manifest["targets"]?.try(&.as_h?).try(&.first_value?)
        main_file = first_target["main"]?.try(&.as_s?) if first_target.as_h?
      elsif project_name = manifest["name"]?.try(&.as_s?)
        main_file = "src/#{project_name}.cr"
      end

      return if !main_file || !main_file.matches?(/\A(?:src\/)?[A-Za-z0-9_\/.-]+\.cr\z/) || main_file.includes?("..")

      main_file if File.file?(File.join(@project_root, main_file))
    end
  end
end
