# frozen_string_literal: true

# ruby scripts/check_kept_uploads.rb ./amber
# DATABASE_URL adds a local PostgreSQL server with CREATEDB. GEMMA_SOURCE accepts
# a git URL followed by # and a full commit, e.g. file:///path/gemma.git#...
require "base64"
require "cgi"
require "open3"
require "securerandom"
require "socket"
require "timeout"
require "tmpdir"
require "uri"

# Exercises the generated upload form and checks the database independently.
class CheckKeptUploads
  ReportMissingUpload = Class.new(StandardError)
  HOST = "127.0.0.1"
  SQLITE = "sqlite3:./db/gallery_development.db"
  ORIGINAL = Base64.strict_decode64("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=")
  REPLACEMENT = Base64.strict_decode64("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC")

  # Drops only the first successful COMMIT after the upload's INSERT on
  # the same socket. A TCP read can split or combine PostgreSQL messages.
  class LoseCommitAnswer
    # CommandComplete tags move each connection from idle through one save.
    MOVES = {
      [:idle, "INSERT 0 1\0"] => :inserted,
      [:inserted, "ROLLBACK\0"] => :idle,
      [:inserted, "COMMIT\0"] => :lost
    }.freeze

    def initialize(port)
      @port = port
      @answer_lost = false
    end

    # Reports whether the server confirmed the commit and the relay hid it.
    def answer_lost?
      @answer_lost
    end

    # Runs a plaintext loopback relay for the duration of the app.
    def with_relay
      TCPServer.open(HOST, 0) do |listener|
        worker = Thread.new { relay_connections(listener) }
        yield listener.addr[1]
      ensure
        worker.kill.join
      end
    end

    # Reads one complete backend message, including its length word.
    def self.read_reply(source)
      header = source.read(5) || raise(EOFError)
      length = header.unpack1("@1N")
      raise IOError, "invalid PostgreSQL reply length" unless (4..1_048_576).cover?(length)
      reply = header + source.read(length - 4).to_s
      raise IOError, "short PostgreSQL reply" unless reply.bytesize == length + 1
      reply
    end

    private

    def relay_connections(listener)
      state = Hash.new(:idle)
      peers = {}
      loop do
        IO.select([listener] + peers.keys).first.each do |source|
          next if source.closed?
          if source == listener
            client = listener.accept
            peers[client] = nil
            server = peers[client] = TCPSocket.new(HOST, @port)
            peers[server] = client
            next
          end
          target = peers.fetch(source)
          if source.peeraddr[1] != @port
            target.write(source.readpartial(16_384))
            next
          end
          reply = self.class.read_reply(source)
          if !answer_lost? && reply.start_with?("C")
            state[source] = MOVES.fetch([state[source], reply.byteslice(5..-1)], state[source])
            if state[source] == :lost
              @answer_lost = true
              raise EOFError
            end
          end
          target.write(reply)
        rescue EOFError, Errno::ECONNRESET, Errno::EPIPE
          other = peers.delete(source)
          peers.delete(other)
          state.delete(source)
          state.delete(other)
          source.close
          other.close
        end
      end
    ensure
      peers.each_key(&:close)
    end
  end

  # Checks every independent way the picture can be lost, including stale pointers.
  def self.check_photo(expected, png, record:, disk:, page:, served:)
    raise ReportMissingUpload, "missing permanent file #{record} (wanted #{expected})" unless disk
    raise ReportMissingUpload, "record names #{record} instead of #{expected}" unless record == expected
    raise ReportMissingUpload, "wrong permanent bytes for #{expected}" unless disk == png
    raise ReportMissingUpload, "record page missing #{expected}" unless page
    raise ReportMissingUpload, "photo response missing #{expected}" unless served == png
  end

  # Accepts only a fully pinned override before touching the temporary manifest.
  def self.gemma_source(value)
    return unless value
    match = %r{\A((?:https|file|ssh)://[^\s#]+)#([0-9a-f]{40})\z}.match(value)
    raise ArgumentError, "expected GEMMA_SOURCE=git-url#full-commit" unless match
    match.captures
  end

  # Limits the relay and the disposable database to a local TCP server.
  def self.postgres_url(value)
    url = URI.parse(value)
    return url if %w[postgres postgresql].include?(url.scheme) && url.host == HOST &&
                  (1..65_535).cover?(url.port) && !url.query && !url.fragment

    raise ArgumentError, "expected DATABASE_URL=postgres://user@127.0.0.1:port/database"
  end

  # Returns the same server address on another port. Newer Rubies drop the user
  # and password when the port changes, so both are set again.
  def self.address_on_port(url, port)
    url.dup.tap do |address|
      address.port = port
      address.userinfo = url.userinfo
    end
  end

  def initialize(binary)
    @cli = File.expand_path(binary)
    @gemma = self.class.gemma_source(ENV["GEMMA_SOURCE"])
    @list_of_failures = []
  end

  # Runs the server-free cases everywhere and all five cases on PostgreSQL hosts.
  def run_checks
    with_postgres(ENV["DATABASE_URL"]) { check_database("pg") } if ENV.key?("DATABASE_URL")
    check_database("sqlite")
    abort @list_of_failures.join("\n") unless @list_of_failures.empty?
  end

  private

  def run_command(*command)
    output, status = Open3.capture2(*command)
    raise "#{command.grep(String).first} failed (#{status}): #{output}" unless status.success?
    output
  end

  def with_postgres(value)
    url = self.class.postgres_url(value)
    database = "kept_#{SecureRandom.hex(6)}"
    run_command("psql", "-Xw", value, "-c", "CREATE DATABASE #{database}")
    begin
      url.path = "/#{database}"
      @postgres = url
      yield
    ensure
      @postgres = nil
      run_command("psql", "-Xw", value, "-c", "DROP DATABASE #{database} WITH (FORCE)")
    end
  end

  def replace_once(path, pattern, replacement)
    source = File.read(path)
    raise "expected one #{pattern} in #{path}" unless source.scan(pattern).size == 1
    File.write(path, source.sub(pattern) { replacement })
  end

  # The Gemma commit in the new app's lock. A Gemma chosen with GEMMA_SOURCE is not the
  # release this CLI pins: the lock is decided before that Gemma takes its place, and
  # then again, with every other release still held to its pin.
  def gemma_commit(adapter, compiler = "crystal-alpha")
    commit = commit_in_lock(["commit-of", "gemma"], adapter, compiler)
    return commit unless @gemma

    choose_gemma
    commit = commit_in_lock(["commit-of-chosen-gemma"], adapter, compiler)
    raise "wrong Gemma pin" unless commit == @gemma.last
    commit
  end

  # The commit as the program that accepts the lock prints it.
  def commit_in_lock(form, adapter, compiler)
    answer = run_command(compiler, "run", File.join(__dir__, "verify_release_lock.cr"), "--", *form, "shard.lock", adapter)
    answer[/\A(\h{40})\r?\n\z/, 1] || raise("shard.lock gives no Gemma commit: #{answer}")
  end

  def choose_gemma
    url, commit = @gemma
    replace_once("shard.yml", /^  gemma:\n    github: .*\n    commit: .*$/, "  gemma:\n    git: #{url}\n    commit: #{commit}")
    run_command("minecart", "lock", "--update", "gemma", "--strict-pinning")
  end

  def prepare_app(adapter)
    commit = gemma_commit(adapter)
    run_command("minecart", "install", "--frozen", "--skip-ai-docs")
    puts "#{adapter} gemma #{commit}"
    run_command(@cli, "generate", "scaffold", "Post", "title:string:required", "photo:file:required")
    run_command({"DATABASE_URL" => (@postgres || SQLITE).to_s}, @cli, "database", "migrate")
    run_command(@cli, "assets", "build")
    File.binwrite("first.png", ORIGINAL)
    File.binwrite("second.png", REPLACEMENT)

    # The form POST loads a fresh row. Pause only the title editor after
    # that read. The marker proves which photo the request actually saw.
    replace_once("src/controllers/post_controller.cr", /^      if post\.save$/, <<-'CRYSTAL'.chomp)
      if post.title == "Renamed"
        if photo = post.photo
          File.write("loaded", photo.storage_location)
          while File.exists?("loaded")
            sleep 20.milliseconds
          end
        end
      end
      if post.save
    CRYSTAL
  end

  def check_database(adapter)
    Dir.mktmpdir do |root|
      path = File.join(root, "gallery")
      run_command(@cli, "new", path, "--type", "web", "-d", adapter)
      Dir.chdir(path) do
        prepare_app(adapter)
        ["generated", "every column"].each do |mode|
          replace_once("src/models/post.cr", "  table posts", "  table posts\n  partial_updates false") if mode == "every column"
          run_command("crystal-alpha", "build", "src/gallery.cr", "-Dwithout_mt", "--error-on-warnings", "--no-debug", "-o", "gallery")
          check_lost_answer if @postgres && mode == "generated"
          with_server((@postgres || SQLITE).to_s) { check_case("#{adapter} #{mode}") { check_title_save } }
        end
      end
    end
  end

  def check_lost_answer
    relay = LoseCommitAnswer.new(@postgres.port)
    relay.with_relay do |port|
      with_server(self.class.address_on_port(@postgres, port).to_s) do
        check_case("pg lost COMMIT") do
          save_form(nil, "Stored", "first.png")
          raise "COMMIT reply never reached relay" unless relay.answer_lost?
          check_upload(1, ORIGINAL)
        end
      end
    end
  end

  def check_case(label)
    puts "Checking #{label}"
    yield
    puts "PASS #{label}"
  rescue ReportMissingUpload => error
    @list_of_failures << "FAIL #{label}: #{error.message}"
  end

  def with_server(database)
    port = TCPServer.open(HOST, 0) { |socket| socket.addr[1] }
    @origin = "http://#{HOST}:#{port}"
    env = {"DATABASE_URL" => database, "AMBER_SERVER_PORT" => port.to_s}
    pid = spawn(env, "./gallery", out: "server.log", err: [:child, :out], pgroup: true)
    begin
      Timeout.timeout(30) do
        loop do
          TCPSocket.open(HOST, port, &:close)
          break
        rescue Errno::ECONNREFUSED
          sleep 0.1
        end
      end
      yield
    rescue StandardError
      warn File.readlines("server.log").last(25).join
      raise
    ensure
      stop_server(pid)
    end
  end

  def stop_server(pid)
    Process.kill("TERM", -pid)
    Timeout.timeout(5) { Process.wait(pid) }
  rescue Timeout::Error
    Process.kill("KILL", -pid)
    Process.wait(pid)
  rescue Errno::ESRCH
    Process.wait(pid)
  end

  def http_request(path, *arguments)
    output = run_command("curl", "-sS", "--max-time", "25", "-w", "\n%{http_code} %{redirect_url}", *arguments, @origin + path)
    body, _, result = output.rpartition("\n")
    status, redirect = result.split
    [status, body.b, redirect]
  end

  def page_text(body)
    html = body.gsub(/<(script|style)\b.*?<\/\1>/mi, "")
    CGI.unescapeHTML(html.gsub(/<[^>]*>/, " ").split.join(" "))
  end

  def save_form(id, title, file)
    path = id ? "/posts/#{id}" : "/posts"
    jar = "#{title}.cookies"
    status, form = http_request(path + (id ? "/edit" : "/new"), "-c", jar)
    token = form[/name="_csrf" value="([^"]+)"/, 1]
    raise "form #{status} missing CSRF" unless status == "200" && token
    fields = ["-b", jar, "-F", "_csrf=#{token}", "-F", "title=#{title}"]
    fields.push("-F", "_method=PATCH") if id
    fields.push("-F", "photo=@#{file};type=image/png") if file
    status, body, redirect = http_request(path + (id ? "?_method=PATCH" : ""), *fields)
    puts "#{title} HTTP #{status} #{redirect || page_text(body)}"
    return unless file && title != "Stored"
    record_id = redirect.to_s[%r{/posts/([1-9]\d*)\z}, 1]
    raise "save of #{title} failed" unless status == "302" && record_id
    record_id.to_i
  end

  def read_row(id)
    column = @postgres ? "photo_data::json" : "photo_data"
    query = "SELECT title, #{column}->>'storage_key', #{column}->>'id' FROM posts WHERE id = #{id}"
    output = if @postgres
      run_command("psql", "-XwAt", @postgres.to_s, "-c", query)
    else
      run_command("sqlite3", "-readonly", SQLITE.delete_prefix("sqlite3:"), query)
    end
    title, storage, file = output.strip.split("|")
    raise "missing record #{id}" unless title
    raise ReportMissingUpload, "post #{id} missing permanent photo #{file}" unless storage == "permanent" && file
    [title, file]
  end

  def check_upload(id, expected_bytes, expected_file = nil)
    title, actual = read_row(id)
    expected_file ||= actual
    path = "/posts/#{id}"
    status, body = http_request(path)
    response, photo = http_request("#{path}/photo")
    text = page_text(body)
    puts "#{path} HTTP #{status} #{text}, photo HTTP #{response}, file #{actual}"
    disk = "uploads/permanent/#{actual}"
    bytes = File.binread(disk, expected_bytes.bytesize + 1) if File.file?(disk)
    page = status == "200" && text.include?(title) && body.include?("src=\"#{path}/photo\"")
    self.class.check_photo(expected_file, expected_bytes, record: actual, disk: bytes, page: page,
                           served: response == "200" && photo)
    actual
  end

  def check_title_save
    id = save_form(nil, "First", "first.png")
    original = check_upload(id, ORIGINAL)
    editor = Thread.new { save_form(id, "Renamed", nil) }
    begin
      Timeout.timeout(15) { sleep 0.02 until File.file?("loaded") && File.read("loaded") == original }
      save_form(id, "First", "second.png")
      replacement = check_upload(id, REPLACEMENT)
      raise "replacement reused #{original}" if replacement == original
      raise "title request ended before release" unless editor.alive?
    ensure
      File.delete("loaded") if File.exist?("loaded")
      editor.value
    end
    check_upload(id, REPLACEMENT, replacement)
  end
end

if __FILE__ == $PROGRAM_NAME
  abort "usage: ruby scripts/check_kept_uploads.rb AMBER_BINARY" unless ARGV.size == 1
  STDOUT.sync = true
  CheckKeptUploads.new(ARGV.first).run_checks
end
