#!/usr/bin/ruby
# Builds Sample Game on this machine and starts it, from a fresh checkout:
#
#   /usr/bin/ruby tooling/first_run.rb [--build-only]
#
# 1. installs the root and relay/ shards with `minecart install --frozen`
#    (both shard.lock files pin the same Amber Game Kit commit);
# 2. fetches the pinned WASI toolchain (lib/amber_game_kit/tooling/fetch_wasm_toolchain.rb);
# 3. builds the rules to WebAssembly (build_wasm.rb) and copies the kit's page
#    modules into web/kit/ (build_web.rb);
# 4. builds the relay with crystal-alpha into relay/bin/relay;
# 5. starts the relay and the kit's dev server (dev_server.rb --relay), then
#    prints the link to open in two browser windows and a QR code of it.
#
# --build-only stops after step 4. The script stops with a plain message and
# exit status 1 at the first step that fails. It needs only Ruby's standard
# library to start, so it runs on the /usr/bin/ruby every Mac ships (2.6).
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

  # Raised for a failed step; its message is what the player reads.
  class StepFailed < StandardError; end

  # Runs one command in a directory and stops the run when it fails.
  class RunStep
    def initialize(number:, description:, list_of_words:, directory: GAME_ROOT)
      @number = number
      @description = description
      @list_of_words = list_of_words
      @directory = directory
    end

    def perform
      puts "", "== Step #{@number}: #{@description}"
      is_success = system(*@list_of_words, chdir: @directory)
      return if is_success

      shown = @list_of_words.join(" ")
      raise StepFailed, "step #{@number} (#{@description}) failed: `#{shown}` in #{@directory}. " \
        "Fix what it printed above, then run /usr/bin/ruby tooling/first_run.rb again."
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
    def initialize(number:)
      @number = number
    end

    def perform
      link = game_link
      puts "", "== Step #{@number}: start the relay and the dev server"
      pid = Process.spawn(RUBY, File.join(KIT_TOOLING, "dev_server.rb"), "--relay", chdir: GAME_ROOT)
      wait_until_served(link, pid)
      show_link(link)
      trap("INT") { Process.kill("INT", pid) rescue nil }
      trap("TERM") { Process.kill("TERM", pid) rescue nil }
      Process.wait(pid)
    end

    private

    def game_link
      config = JSON.parse(File.read(File.join(GAME_ROOT, "config", "tooling.json")))
      config.fetch("url") { raise StepFailed, "config/tooling.json has no url" }
    end

    def wait_until_served(link, pid)
      deadline = Time.now + SERVE_TIMEOUT_SECONDS
      until answers?(link)
        if Process.waitpid(pid, Process::WNOHANG)
          raise StepFailed, "step #{@number} (start the relay and the dev server) failed: the dev server " \
            "stopped before #{link} answered. Its output is above."
        end
        if Time.now > deadline
          Process.kill("TERM", pid) rescue nil
          raise StepFailed, "step #{@number} (start the relay and the dev server) failed: #{link} did not " \
            "answer within #{SERVE_TIMEOUT_SECONDS} s."
        end
        sleep 0.5
      end
    end

    def answers?(link)
      response = Net::HTTP.get_response(URI(link))
      response.code.to_i < 500
    rescue SystemCallError, IOError, Net::OpenTimeout, Net::ReadTimeout
      false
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
        ["build the relay", %w[/bin/sh -c] + ["mkdir -p bin && crystal-alpha build src/relay.cr -o bin/relay"], relay],
      ].each_with_index.map do |(description, list_of_words, directory), index|
        RunStep.new(number: index + 1, description: description, list_of_words: list_of_words, directory: directory)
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
  end
end
