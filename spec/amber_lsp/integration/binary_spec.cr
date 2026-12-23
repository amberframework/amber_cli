require "../spec_helper"

# Helper to format a JSON message as an LSP-framed message (Content-Length header + body)
private def lsp_frame(message) : String
  json = message.to_json
  "Content-Length: #{json.bytesize}\r\n\r\n#{json}"
end

# Helper to read a single LSP response from an IO.
# Returns the parsed JSON, or nil if no more data is available.
private def read_lsp_response(io : IO) : JSON::Any?
  content_length = -1

  loop do
    line = io.gets
    return nil if line.nil?

    line = line.chomp
    break if line.empty?

    if line.starts_with?("Content-Length:")
      content_length = line.split(":")[1].strip.to_i
    end
  end

  return nil if content_length < 0

  body = Bytes.new(content_length)
  io.read_fully(body)
  JSON.parse(String.new(body))
rescue IO::EOFError
  nil
end

# Helper to collect all LSP responses from a process output until EOF.
private def collect_responses(io : IO) : Array(JSON::Any)
  responses = [] of JSON::Any
  loop do
    response = read_lsp_response(io)
    break if response.nil?
    responses << response
  end
  responses
end

BINARY_PATH = File.join(Dir.current, "bin", "amber-lsp")

# Keeps the write end alive until the child exits so a server fallback cannot
# mistake EOF for a successful command. Drain both output streams concurrently.
private def run_binary(list_of_arguments : Array(String), keep_stdin_open : Bool, input : String = "") : Tuple(Process::Status, String, String)
  output = IO::Memory.new
  error_output = IO::Memory.new
  deadline = Time.instant + 5.seconds
  process = Process.new(BINARY_PATH, list_of_arguments, input: :pipe, output: output, error: error_output)
  process.input.print(input)
  process.input.flush
  process.input.close unless keep_stdin_open

  until process.terminated?
    if Time.instant >= deadline
      process.terminate(graceful: false)
      process.wait
      fail "amber-lsp #{list_of_arguments.join(' ')} did not exit within 5 seconds"
    end
    sleep 5.milliseconds
  end
  {process.wait, output.to_s, error_output.to_s}
end

describe "amber-lsp binary" do
  [false, true].each do |keep_stdin_open|
    context "with #{keep_stdin_open ? "open" : "empty"} stdin" do
      {
        %w[lint]                                    => "unknown command 'lint' (use 'amber-lsp check' to lint)",
        %w[lint --profile library /does/not/exist]  => "unknown command 'lint' (use 'amber-lsp check' to lint)",
        %w[bogus]                                   => "unknown command 'bogus'",
        %w[bogus --version]                         => "unknown command 'bogus'",
        %w[--nonsense]                              => "unknown option '--nonsense'",
        %w[-x]                                      => "unknown option '-x'",
        %w[-z]                                      => "unknown option '-z'",
        %w[--stdio extra]                           => "unexpected argument 'extra' after '--stdio'",
        %w[--stdio --stdio]                         => "repeated argument '--stdio'",
        %w[--stdio --clientProcessId=1 --stdio]     => "repeated argument '--stdio'",
        %w[--clientProcessId=1 --clientProcessId=2] => "repeated argument '--clientProcessId=2'",
        %w[--check src/amber_lsp/version.cr extra]  => "unexpected argument 'extra' after 'src/amber_lsp/version.cr'",
        %w[--check --version]                       => "unexpected argument '--version' after '--check'",
        %w[--stdio --version]                       => "unexpected argument '--version' after '--stdio'",
        %w[--version --bad]                         => "unexpected argument '--bad' after '--version'",
        %w[-h --bad]                                => "unexpected argument '--bad' after '-h'",
        %w[help --bad]                              => "unexpected argument '--bad' after 'help'",
        %w[--help --bad]                            => "unexpected argument '--bad' after '--help'",
      }.each do |list_of_arguments, message|
        it "rejects #{list_of_arguments.join(' ')}" do
          status, output, error_output = run_binary(list_of_arguments, keep_stdin_open)
          status.exit_code.should eq(2)
          output.should be_empty
          error_output.should eq("amber-lsp: #{message}\n#{AmberLSP::USAGE}\n")
        end
      end

      [%w[check], %w[check --all], %w[check --since HEAD]].each do |prefix|
        ["/does/not/exist", "does/not/exist.cr", "missing_file.cr"].each do |path|
          it "names the missing path for #{prefix.join(' ')} #{path}" do
            status, output, error_output = run_binary(prefix + [path], keep_stdin_open)
            status.exit_code.should eq(2)
            output.should be_empty
            error_output.should eq("Path does not exist: #{path}\n")
          end
        end
      end

      %w[lookup hint check context].each do |command|
        it "forwards --help to #{command}" do
          status, output, error_output = run_binary([command, "--help"], keep_stdin_open)
          status.success?.should be_true
          output.should start_with("Usage: amber-lsp #{command} ")
          error_output.should be_empty
        end
      end

      it "checks a single file with --check" do
        status, output, error_output = run_binary(%w[--check src/amber_lsp/version.cr], keep_stdin_open)
        status.success?.should be_true
        output.should eq("amber-lsp: covered no diagnostics\n")
        error_output.should be_empty
      end

      it "keeps stdout empty when context refuses a later --version" do
        status, output, error_output = run_binary(%w[context --version], keep_stdin_open)
        status.exit_code.should eq(1)
        output.should be_empty
        error_output.should eq(%(amber-lsp context failed: ArgumentError: unexpected argument "--version"\n))
      end

      it "requires a path after --check" do
        status, output, error_output = run_binary(["--check"], keep_stdin_open)
        status.exit_code.should eq(2)
        output.should be_empty
        error_output.should eq("Usage: amber-lsp --check FILE.cr\n")
      end

      %w[--help -h help --version].each do |argument|
        it "prints #{argument} to stdout" do
          status, output, error_output = run_binary([argument], keep_stdin_open)
          status.success?.should be_true
          output.should eq("#{argument == "--version" ? AmberLSP.version_line : AmberLSP::USAGE}\n")
          error_output.should be_empty
        end
      end
    end
  end

  it "binary exists and is executable" do
    File.exists?(BINARY_PATH).should be_true
    File.info(BINARY_PATH).permissions.owner_execute?.should be_true
  end

  it "responds to initialize and produces diagnostics via stdio" do
    with_tempdir do |dir|
      # Create an Amber project
      shard_content = <<-YAML
      name: test_project
      version: 0.1.0
      dependencies:
        amber:
          github: amberframework/amber
      YAML
      File.write(File.join(dir, "shard.yml"), shard_content)
      Dir.mkdir_p(File.join(dir, "src", "controllers"))

      root_uri = "file://#{dir}"
      file_uri = "file://#{dir}/src/controllers/bad_handler.cr"

      bad_controller = <<-CRYSTAL
      class BadHandler < ApplicationController
        def index
          # TODO: implement
        end
      end
      CRYSTAL

      # Build the sequence of LSP messages
      messages = [
        lsp_frame({
          "jsonrpc" => "2.0",
          "id"      => 1,
          "method"  => "initialize",
          "params"  => {
            "rootUri"      => root_uri,
            "capabilities" => {} of String => String,
          },
        }),
        lsp_frame({
          "jsonrpc" => "2.0",
          "method"  => "initialized",
          "params"  => {} of String => String,
        }),
        lsp_frame({
          "jsonrpc" => "2.0",
          "method"  => "textDocument/didOpen",
          "params"  => {
            "textDocument" => {
              "uri"        => file_uri,
              "languageId" => "crystal",
              "version"    => 1,
              "text"       => bad_controller,
            },
          },
        }),
        lsp_frame({
          "jsonrpc" => "2.0",
          "id"      => 2,
          "method"  => "shutdown",
        }),
        lsp_frame({
          "jsonrpc" => "2.0",
          "method"  => "exit",
        }),
      ]

      input_data = messages.join

      # Spawn the binary process
      process = Process.new(
        BINARY_PATH,
        input: Process::Redirect::Pipe,
        output: Process::Redirect::Pipe,
        error: Process::Redirect::Close
      )

      # Write all LSP messages to the process stdin
      process.input.print(input_data)
      process.input.close

      # Read all responses from stdout
      responses = collect_responses(process.output)
      process.output.close

      # Wait for the process to finish
      status = process.wait
      status.success?.should be_true

      # Verify we got responses
      responses.size.should be >= 3

      # First response: initialize result
      init_response = responses[0]
      init_response["id"].as_i.should eq(1)
      init_response["result"]["serverInfo"]["name"].as_s.should eq("amber-lsp")
      init_response["result"]["serverInfo"]["version"].as_s.should eq(AmberLSP::VERSION)

      # Second response: publishDiagnostics notification
      diag_notification = responses[1]
      diag_notification["method"].as_s.should eq("textDocument/publishDiagnostics")
      diag_notification["params"]["uri"].as_s.should eq(file_uri)

      diagnostics = diag_notification["params"]["diagnostics"].as_a
      codes = diagnostics.map { |d| d["code"].as_s }

      # BadHandler triggers controller-naming; missing response method triggers action-return-type
      codes.should contain("amber/controller-naming")
      codes.should contain("amber/action-return-type")

      # Verify proper LSP diagnostic structure
      diagnostics.each do |diag|
        diag["source"].as_s.should eq("amber-lsp")
        diag["range"]["start"]["line"].as_i.should be >= 0
        diag["range"]["start"]["character"].as_i.should be >= 0
        diag["severity"].as_i.should be >= 1
        diag["severity"].as_i.should be <= 4
      end

      # Last response: shutdown with null result
      shutdown_response = responses.find { |r| r["id"]?.try(&.as_i?) == 2 }
      shutdown_response.should_not be_nil
      shutdown_response.not_nil!["result"].raw.should be_nil
    end
  end

  it "produces no diagnostics for non-Amber projects via stdio" do
    with_tempdir do |dir|
      # Create a non-Amber project
      shard_content = <<-YAML
      name: plain_project
      version: 0.1.0
      dependencies:
        kemal:
          github: kemalcr/kemal
      YAML
      File.write(File.join(dir, "shard.yml"), shard_content)
      Dir.mkdir_p(File.join(dir, "src", "controllers"))

      root_uri = "file://#{dir}"
      file_uri = "file://#{dir}/src/controllers/bad_handler.cr"

      bad_controller = <<-CRYSTAL
      class BadHandler < HTTP::Server
        def index
        end
      end
      CRYSTAL

      messages = [
        lsp_frame({
          "jsonrpc" => "2.0",
          "id"      => 1,
          "method"  => "initialize",
          "params"  => {
            "rootUri"      => root_uri,
            "capabilities" => {} of String => String,
          },
        }),
        lsp_frame({
          "jsonrpc" => "2.0",
          "method"  => "initialized",
          "params"  => {} of String => String,
        }),
        lsp_frame({
          "jsonrpc" => "2.0",
          "method"  => "textDocument/didSave",
          "params"  => {
            "textDocument" => {"uri" => file_uri},
            "text"         => bad_controller,
          },
        }),
        lsp_frame({
          "jsonrpc" => "2.0",
          "id"      => 2,
          "method"  => "shutdown",
        }),
        lsp_frame({
          "jsonrpc" => "2.0",
          "method"  => "exit",
        }),
      ]

      input_data = messages.join

      process = Process.new(
        BINARY_PATH,
        input: Process::Redirect::Pipe,
        output: Process::Redirect::Pipe,
        error: Process::Redirect::Close
      )

      process.input.print(input_data)
      process.input.close

      responses = collect_responses(process.output)
      process.output.close

      status = process.wait
      status.success?.should be_true

      # Should have initialize and shutdown responses only (no publishDiagnostics)
      diag_notifications = responses.select { |r| r["method"]?.try(&.as_s?) == "textDocument/publishDiagnostics" }
      diag_notifications.should be_empty
    end
  end

  it "handles job rule violations via stdio" do
    with_tempdir do |dir|
      shard_content = <<-YAML
      name: test_project
      version: 0.1.0
      dependencies:
        amber:
          github: amberframework/amber
      YAML
      File.write(File.join(dir, "shard.yml"), shard_content)
      Dir.mkdir_p(File.join(dir, "src", "jobs"))

      root_uri = "file://#{dir}"
      file_uri = "file://#{dir}/src/jobs/bad_job.cr"

      bad_job = <<-CRYSTAL
      class BadJob < Amber::Jobs::Job
      end
      CRYSTAL

      messages = [
        lsp_frame({
          "jsonrpc" => "2.0",
          "id"      => 1,
          "method"  => "initialize",
          "params"  => {
            "rootUri"      => root_uri,
            "capabilities" => {} of String => String,
          },
        }),
        lsp_frame({
          "jsonrpc" => "2.0",
          "method"  => "initialized",
          "params"  => {} of String => String,
        }),
        lsp_frame({
          "jsonrpc" => "2.0",
          "method"  => "textDocument/didOpen",
          "params"  => {
            "textDocument" => {
              "uri"        => file_uri,
              "languageId" => "crystal",
              "version"    => 1,
              "text"       => bad_job,
            },
          },
        }),
        lsp_frame({
          "jsonrpc" => "2.0",
          "id"      => 2,
          "method"  => "shutdown",
        }),
        lsp_frame({
          "jsonrpc" => "2.0",
          "method"  => "exit",
        }),
      ]

      input_data = messages.join

      process = Process.new(
        BINARY_PATH,
        input: Process::Redirect::Pipe,
        output: Process::Redirect::Pipe,
        error: Process::Redirect::Close
      )

      process.input.print(input_data)
      process.input.close

      responses = collect_responses(process.output)
      process.output.close

      status = process.wait
      status.success?.should be_true

      diag_notifications = responses.select { |r| r["method"]?.try(&.as_s?) == "textDocument/publishDiagnostics" }
      diag_notifications.size.should be >= 1

      codes = diag_notifications[0]["params"]["diagnostics"].as_a.map { |d| d["code"].as_s }
      codes.should contain("amber/job-perform")
      codes.should contain("amber/job-serializable")
    end
  end

  it "ends by itself with exit 0 when stdin is already empty" do
    [([] of String), ["--stdio"], ["--clientProcessId=1"], ["--stdio", "--clientProcessId=1"]].each do |list_of_arguments|
      status, output, error_output = run_binary(list_of_arguments, keep_stdin_open: false)
      status.exit_code.should eq(0)
      output.should be_empty
      error_output.should be_empty
    end
  end

  it "initializes and shuts down with or without --stdio, even before EOF" do
    with_tempdir do |dir|
      shard_content = <<-YAML
      name: test_project
      version: 0.1.0
      dependencies:
        amber:
          github: amberframework/amber
      YAML
      File.write(File.join(dir, "shard.yml"), shard_content)

      root_uri = "file://#{dir}"

      messages = [
        lsp_frame({
          "jsonrpc" => "2.0",
          "id"      => 1,
          "method"  => "initialize",
          "params"  => {
            "rootUri"      => root_uri,
            "capabilities" => {} of String => String,
          },
        }),
        lsp_frame({
          "jsonrpc" => "2.0",
          "method"  => "initialized",
          "params"  => {} of String => String,
        }),
        lsp_frame({
          "jsonrpc" => "2.0",
          "id"      => 2,
          "method"  => "shutdown",
        }),
        lsp_frame({
          "jsonrpc" => "2.0",
          "method"  => "exit",
        }),
      ]

      initialize_frame = lsp_frame(AmberLSP::InitializeResponse.new(1_i64))
      shutdown_frame = lsp_frame(AmberLSP::ShutdownResponse.new(2_i64))
      [([] of String), ["--stdio"], ["--stdio", "--clientProcessId=1"]].each do |list_of_arguments|
        [false, true].each do |keep_stdin_open|
          status, output, error_output = run_binary(list_of_arguments, keep_stdin_open, messages.join)
          status.success?.should be_true
          error_output.should be_empty
          output.should eq("#{initialize_frame}#{shutdown_frame}")
        end
      end
    end
  end
end
