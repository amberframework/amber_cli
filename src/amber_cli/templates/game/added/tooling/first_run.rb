#!/usr/bin/ruby
# Builds Sample Game on this machine and starts it, from a fresh checkout:
#
#   /usr/bin/ruby tooling/first_run.rb [--build-only]
#
# Step 1. installs the game's shards with `minecart install --frozen`;
# Step 2. installs the relay's shards the same way (both shard.lock files pin
#         the same Amber Game Kit commit);
# Step 3. fetches the pinned WASI toolchain (lib/amber_game_kit/tooling/fetch_wasm_toolchain.rb);
# Step 4. builds the rules to WebAssembly (build_wasm.rb);
# Step 5. copies the kit's page modules into web/kit/ (build_web.rb);
# Step 6. builds the relay with crystal-alpha into relay/bin/relay;
# Step 7. starts the relay and the kit's dev server (dev_server.rb --relay),
#         then prints the link to open in two browser windows and a QR code.
#
# --build-only stops after step 6. The script stops with a plain message and
# exit status 1 at the first step that fails, and passes on the dev server's
# failure. INT (Control-C) or TERM stops it with exit status 130 or 143: during
# a build step the signal is passed to the running command (minecart,
# crystal-alpha) and first_run waits for it to stop; while the game runs the
# signal is passed to the dev server, which stops the relay, and the dev server
# gets KILL if it has not stopped within DEV_SERVER_STOP_SECONDS. It needs only
# Ruby's standard library to start, so it runs on the /usr/bin/ruby every Mac
# ships (2.6).
require "fileutils"
require "json"
require "net/http"
require "uri"

# Each line reaches a log or a pipe as it is printed, not when the run ends.
$stdout.sync = true

module FirstRun
  GAME_ROOT = File.expand_path("..", __dir__)
  KIT_TOOLING = File.join(GAME_ROOT, "lib", "amber_game_kit", "tooling")
  RUBY = "/usr/bin/ruby"
  SERVE_TIMEOUT_SECONDS = 30
  # How long the dev server has to stop after INT or TERM before it gets KILL.
  DEV_SERVER_STOP_SECONDS = 10
  LIST_OF_STOP_SIGNALS = %w[INT TERM].freeze

  # Raised for a failed step; its message is what the player reads.
  class StepFailed < StandardError; end

  # Runs one command in a directory and stops the run when it fails. The
  # command runs directly, never through a shell, so a signal passed to it
  # reaches the tool itself.
  class RunStep
    def initialize(number:, description:, list_of_words:, directory: GAME_ROOT, output_directory: nil)
      @number = number
      @description = description
      @list_of_words = list_of_words
      @directory = directory
      @output_directory = output_directory
    end

    # An INT or TERM that reaches first_run alone (not its whole process
    # group, as Control-C in a terminal does) is passed to the command, so it
    # is not left running; first_run waits for it, then stops with that signal.
    # The handlers go in before the command starts, so a signal that arrives
    # while it is starting is passed on as soon as its pid is known.
    def perform
      puts "", "== Step #{@number}: #{@description}"
      FileUtils.mkdir_p(File.join(@directory, @output_directory)) if @output_directory
      pid = nil
      received_signal = nil
      list_of_previous_handlers = LIST_OF_STOP_SIGNALS.map do |signal|
        [signal, trap(signal) do
          received_signal = signal
          pass_signal(signal, pid) if pid
        end]
      end
      begin
        pid = Process.spawn(*@list_of_words, chdir: @directory)
        pass_signal(received_signal, pid) if received_signal
        _, status = Process.wait2(pid)
      ensure
        list_of_previous_handlers.each { |signal, handler| trap(signal, handler) }
      end
      raise SignalException, received_signal if received_signal
      return if status.success?

      shown = @list_of_words.join(" ")
      raise StepFailed, "step #{@number} (#{@description}) failed: `#{shown}` in #{@directory}. " \
        "Fix what it printed above, then run /usr/bin/ruby tooling/first_run.rb again."
    end

    private

    def pass_signal(signal, pid)
      Process.kill(signal, pid)
    rescue SystemCallError
      nil
    end
  end

  # Checks that crystal-alpha and minecart are on PATH before anything runs.
  class CheckToolchainIsInstalled
    def perform
      list_of_missing = %w[crystal-alpha minecart].reject { |tool| on_path?(tool) }
      return if list_of_missing.empty?

      raise StepFailed, "#{list_of_missing.join(" and ")} not found on PATH. Install the pinned toolchain " \
        "first (README.md, \"Install the pinned toolchain\"), then run /usr/bin/ruby tooling/first_run.rb again."
    end

    private

    def on_path?(tool)
      ENV.fetch("PATH", "").split(File::PATH_SEPARATOR).any? do |directory|
        path = File.join(directory, tool)
        File.file?(path) && File.executable?(path)
      end
    end
  end

  # Starts the relay and the dev server, waits until the game answers, prints
  # the link and its QR code, then waits until Control-C.
  class StartGameAndShowLink
    def initialize(number:, stop_seconds: DEV_SERVER_STOP_SECONDS)
      @number = number
      @stop_seconds = stop_seconds
    end

    def perform
      link = game_link
      puts "", "== Step #{@number}: start the relay and the dev server"
      @pid = nil
      @is_reaped = false
      @stop_signal = "TERM"
      @received_signal = nil
      # From here on INT or TERM stops first_run with that signal; on the way
      # out the dev server gets the same signal, so it stops the relay it
      # started, and first_run waits for it. The handlers go in before the dev
      # server starts; a signal that arrives while it is starting is acted on
      # once its pid is known.
      LIST_OF_STOP_SIGNALS.each do |signal|
        trap(signal) do
          @stop_signal = signal
          @received_signal = signal
          raise SignalException, signal if @pid
        end
      end
      begin
        @pid = Process.spawn(RUBY, File.join(KIT_TOOLING, "dev_server.rb"), "--relay", chdir: GAME_ROOT)
        raise SignalException, @received_signal if @received_signal
        wait_until_served(link)
        show_link(link)
        _, status = Process.wait2(@pid)
        @is_reaped = true
        check_dev_server_status(status)
      ensure
        stop_dev_server if @pid && !@is_reaped
      end
    end

    private

    def game_link
      config = JSON.parse(File.read(File.join(GAME_ROOT, "config", "tooling.json")))
      config.fetch("url") { raise StepFailed, "config/tooling.json has no url" }
    end

    def wait_until_served(link)
      deadline = Time.now + SERVE_TIMEOUT_SECONDS
      until answers?(link)
        if Process.waitpid(@pid, Process::WNOHANG)
          @is_reaped = true
          raise StepFailed, "step #{@number} (start the relay and the dev server) failed: the dev server " \
            "stopped before #{link} answered. Its output is above."
        end
        if Time.now > deadline
          raise StepFailed, "step #{@number} (start the relay and the dev server) failed: #{link} did not " \
            "answer with a page within #{SERVE_TIMEOUT_SECONDS} s."
        end
        sleep 0.5
      end
    end

    # Only a page or a redirect counts: a 404 means the relay is up but is not
    # serving the game (for example a missing relay/public/<game> link).
    def answers?(link)
      response = Net::HTTP.get_response(URI(link))
      (200..399).cover?(response.code.to_i)
    rescue SystemCallError, IOError, Net::OpenTimeout, Net::ReadTimeout
      false
    end

    # Stopped on its own: its failure is ours.
    def check_dev_server_status(status)
      return if status.success?

      raise StepFailed, "step #{@number} (start the relay and the dev server) failed: the dev server " \
        "stopped with status #{status.exitstatus || status.termsig}. Its output is above."
    end

    # Sends the dev server the stop signal, waits up to @stop_seconds for it
    # to exit, then sends KILL. A second INT or TERM while it stops is ignored,
    # so the dev server is always reaped.
    def stop_dev_server
      LIST_OF_STOP_SIGNALS.each { |signal| trap(signal) { nil } }
      send_signal(@stop_signal)
      deadline = Time.now + @stop_seconds
      until reaped?
        if Time.now > deadline
          send_signal("KILL")
          Process.wait(@pid) rescue nil
          break
        end
        sleep 0.1
      end
      @is_reaped = true
    end

    def send_signal(signal)
      Process.kill(signal, @pid)
    rescue SystemCallError
      nil
    end

    def reaped?
      !Process.waitpid(@pid, Process::WNOHANG).nil?
    rescue SystemCallError
      true
    end

    def show_link(link)
      puts "", "Sample Game is running. Open this link in two browser windows:", "", "  #{link}", ""
      puts "The first window opens a room and hosts it. Press Invite there and open the join"
      puts "link it shows in the second window: you are now two players in one room."
      qr_text = link_as_terminal_qr(link)
      puts "", qr_text if qr_text
      puts "", "Phones join once the game is deployed: /usr/bin/ruby lib/amber_game_kit/tooling/deploy.rb"
      puts "(config/deploy.json). Joining from a phone on your own network during development is"
      puts "tracked in https://github.com/amberframework/amber_game_kit/issues/6."
      puts "", "Press Control-C to stop the relay and the dev server."
    end

    # The kit's QR encoder, installed with the kit in step 1.
    def link_as_terminal_qr(link)
      require File.join(KIT_TOOLING, "qr_code")
      AmberGameKit::Tooling::EncodeLinkAsQrCode.new(link).perform.terminal_text
    rescue LoadError, StandardError => e
      puts "(no QR code: #{e.message})"
      nil
    end
  end

  # The whole first run, step by step.
  class BuildAndStartGame
    def initialize(is_build_only:)
      @is_build_only = is_build_only
    end

    def perform
      CheckToolchainIsInstalled.new.perform
      list_of_steps.each(&:perform)
      if @is_build_only
        puts "", "Built. Start it with: /usr/bin/ruby tooling/first_run.rb"
        return
      end
      StartGameAndShowLink.new(number: list_of_steps.size + 1).perform
    end

    private

    def list_of_steps
      relay = File.join(GAME_ROOT, "relay")
      @list_of_steps ||= [
        ["install the game's shards", %w[minecart install --frozen], GAME_ROOT],
        ["install the relay's shards", %w[minecart install --frozen], relay],
        ["fetch the pinned WASI toolchain", [RUBY, File.join(KIT_TOOLING, "fetch_wasm_toolchain.rb")], GAME_ROOT],
        ["build the rules to WebAssembly", [RUBY, File.join(KIT_TOOLING, "build_wasm.rb")], GAME_ROOT],
        ["copy the kit's page modules into web/kit/", [RUBY, File.join(KIT_TOOLING, "build_web.rb")], GAME_ROOT],
        ["build the relay", %w[crystal-alpha build src/relay.cr -o bin/relay], relay, "bin"],
      ].each_with_index.map do |(description, list_of_words, directory, output_directory), index|
        RunStep.new(number: index + 1, description: description, list_of_words: list_of_words,
                    directory: directory, output_directory: output_directory)
      end
    end
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    FirstRun::BuildAndStartGame.new(is_build_only: ARGV.include?("--build-only")).perform
  rescue FirstRun::StepFailed => e
    warn "", "first_run: #{e.message}"
    exit 1
  rescue SignalException => e
    warn "", "first_run: stopped."
    exit 128 + e.signo
  end
end
