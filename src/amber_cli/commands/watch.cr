require "yaml"
require "../core/base_command"
require "../helpers/process_runner"
require "../helpers/resolve_crystal_compiler_command"
require "../helpers/sentry"
require "../static_assets"

# The `watch` command starts a development server that automatically reloads
# your application when source files change.
#
# ## Usage
# ```
# amber watch [options]
# ```
#
# ## Options
# - `-p, --port` - Port to run the server on (default: 3000)
# - `-e, --env` - Environment to run in (development, production)
# - `-v, --verbose` - Enable verbose output
#
# ## Examples
# ```
# # Start development server with auto-reload
# amber watch
#
# # Run on specific port
# amber watch -p 8080
#
# # Watch with verbose output
# amber watch -v
# ```
module AmberCLI::Commands
  # Runs the development server and rebuilds it when watched files change.
  class WatchCommand < AmberCLI::Core::BaseCommand
    getter name : String = ""
    getter build_command : String = ""
    getter run_command : String = ""
    private alias FilePatterns = Array(String)

    @list_of_watch_files : FilePatterns = [] of String
    getter? show_info : Bool = false

    # Returns the file patterns that trigger a rebuild.
    def watch_files : FilePatterns
      @list_of_watch_files
    end

    # Describes the command in the CLI help.
    def help_description : String
      "Starts Amber development server and rebuilds on file changes"
    end

    # Registers the watch options.
    def setup_command_options : Nil
      option_parser.on("-n NAME", "--name=NAME", "Sets the name of the app process") do |app_name|
        @parsed_options["name"] = app_name
        @name = app_name
      end

      option_parser.on("-b BUILD", "--build=BUILD", "Overrides the default build command") do |build|
        @parsed_options["build"] = build
        @build_command = build
      end

      option_parser.on("-r RUN", "--run=RUN", "Overrides the default run command") do |run|
        @parsed_options["run"] = run
        @run_command = run
      end

      option_parser.on("-w FILES", "--watch=FILES", "Overrides default files to watch (comma-separated)") do |files|
        @parsed_options["watch"] = files
        @list_of_watch_files = files.split(",").map(&.strip)
      end

      option_parser.on("-i", "--info", "Shows the values for build/run commands, and watched files") do
        @parsed_options["info"] = true
        @show_info = true
      end

      option_parser.separator ""
      option_parser.separator "Usage: amber watch [options]"
      option_parser.separator ""
      option_parser.separator "Examples:"
      option_parser.separator "  amber watch"
      option_parser.separator "  amber watch --name my_app"
      option_parser.separator "  amber watch --info"
      option_parser.separator "  amber watch --build 'crystal-alpha build src/my_app.cr' --run './my_app'  # or crystal build with Crystal 1.22.3 or later"
    end

    # Prints the configuration or runs the watcher.
    def execute : Nil
      # Load defaults from config if available
      load_defaults

      if show_info?
        print_info
        return
      end

      info "Starting watch mode..."
      start_watch_process
    end

    private def load_defaults
      # Set defaults if not provided
      if @name.empty?
        @name = get_app_name
      end

      if @build_command.empty?
        @build_command = get_default_build_command
      end

      if @run_command.empty?
        @run_command = get_default_run_command
      end

      if @list_of_watch_files.empty?
        @list_of_watch_files = get_default_watch_files
      end
    end

    # The keys of `.amber.yml` (`app`) and `shard.yml` (`name`) that name the app.
    # :nodoc:
    struct ProjectFile
      include YAML::Serializable

      getter app : String?
      getter name : String?
    end

    private def read_project_file(path : String) : ProjectFile?
      return unless File.exists?(path)

      ProjectFile.from_yaml(File.read(path))
    rescue ex : YAML::ParseException
      warning "Could not read the app name from #{path}: #{ex.message}"
      nil
    end

    private def get_app_name : String
      if app_name = read_project_file(".amber.yml").try(&.app).presence
        return app_name
      end

      if shard_name = read_project_file("shard.yml").try(&.name).presence
        return shard_name
      end

      File.basename(Dir.current)
    end

    private def get_default_build_command
      "#{Process.quote(Amber::CLI.crystal_compiler_command)} build #{Process.quote("src/#{@name}.cr")} -o #{Process.quote("bin/#{@name}")}"
    end

    private def get_default_run_command
      Process.quote("./bin/#{@name}")
    end

    private def get_default_watch_files : FilePatterns
      [
        "src/**/*.cr",
        "src/**/*.ecr",
        "config/**/*.cr",
        "config/**/*.yml",
        "config/**/*.yaml",
        "app/assets/**/*",
      ]
    end

    private def print_info(output : IO = STDOUT) : Nil
      output.puts <<-INFO
        Watch Configuration:
          name:       #{@name}
          build:      #{@build_command}
          run:        #{@run_command}
          assets:     amber assets build (runs in-process before application compile)
          files:      #{@list_of_watch_files.join(", ")}
        INFO
    end

    private def start_watch_process
      build_commands = {"run" => @build_command}
      run_commands = {"run" => @run_command}
      includes = {"run" => @list_of_watch_files}
      excludes = Hash(String, Array(String)).new

      process_runner = Sentry::ProcessRunner.new(
        process_name: @name,
        before_build: ->build_static_assets,
        build_commands: build_commands,
        run_commands: run_commands,
        includes: includes,
        excludes: excludes
      )

      info "Watching files: #{@list_of_watch_files.join(", ")}"
      info "Asset step: amber assets build (before application compile)"
      info "Build command: #{@build_command}"
      info "Run command: #{@run_command}"
      info "Press Ctrl+C to stop"

      # Git ignores bin/, so a fresh clone has none, and the compiler does not
      # create it.
      Dir.mkdir_p("bin")

      {% if flag?(:win32) %}
        Process.on_terminate { process_runner.request_stop }
      {% else %}
        Signal::INT.trap { process_runner.request_stop }
        Signal::TERM.trap { process_runner.request_stop }
      {% end %}
      process_runner.run
    end

    private def build_static_assets : Bool
      manifest = AmberCLI::StaticAssets.build
      info "Compiled #{manifest.assets.size} fingerprinted static assets"
      true
    rescue ex : AssetPipeline::StaticAssets::Error
      error ex.message || "Static asset build failed"
      false
    end
  end
end

# Register the command
AmberCLI::Core::CommandRegistry.register("watch", ["w"], AmberCLI::Commands::WatchCommand)
