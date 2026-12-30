#!/usr/bin/env ruby
# The vision gate: one run proves the zero-native-library end state for the host
# platform.
#
# For each cell (sqlite, sqlite --tls, pg, pg --tls, mysql, mysql --tls) it
#   1. generates an app with the released Amber CLI, runs `minecart install
#      --frozen` before and after `amber generate scaffold Post title:string
#      body:text` and `amber generate mailer User --actions=welcome`, and checks
#      the lock never changes;
#   2. uses --no-debug on pull requests and --release --no-debug otherwise;
#   3. checks its linkage: macOS links only /usr/lib/libSystem.B.dylib; Linux
#      loads only libc, libm, libgcc_s, the loader and the vDSO, through the
#      system loader and with no RPATH or RUNPATH; the binary has a full symbol
#      table, which shows 0 symbols from each of PCRE2, libyaml, zlib, libiconv,
#      GMP, OpenSSL and libsqlite3 (counted separately), imported or linked in;
#   4. migrates its database with `amber database migrate`, starts it with
#      AMBER_ENV=production and drives a Post round trip; --tls apps answer
#      HTTPS over TLS 1.3 with the chain verified against a CA made for the run
#      and refuse a TLS 1.2 handshake;
#      pg and mysql apps hold every pooled connection over TLS 1.3 (read from the
#      server side); sqlite files pass PRAGMA integrity_check.
# It also checks the tool binaries given with --tool (the amber release binaries,
# and amber and minecart as Homebrew bottles install them) and crystal-alpha
# itself, and builds a positive control (a PR fixture or -Duse_pcre2) that the checker must
# report as FAIL.
#
# Standard library only; Ruby 2.6 compatible (macOS runners use system Ruby).
#
# usage:
#   ruby scripts/vision_gate.rb --amber PATH --minecart PATH --crystal PATH \
#     --out DIR [--start-databases docker|native] [options]
# Run with --help for every option. Exit status 0 only when every cell and every
# tool binary passes and every positive control fails as expected.
require "optparse"
require "shellwords"
require "open3"
require "fileutils"
require "digest"
require "etc"
require "tmpdir"

$LOAD_PATH.unshift(File.join(__dir__, "vision_gate"))
require "linkage"
require "certs"
require "databases"
require "probe"

module VisionGate
  PG_IMAGE = "postgres:17.12@sha256:87c8b42f423b45d5247e6aa8fdb2e7762fec164c68a50fe3eb07e7bfcaf4dbcf".freeze
  MYSQL_IMAGE = "mysql:8.4.13@sha256:8c233bad33d520a7aae1c1e619c3a9775f4a1ba2d463d692fada04ec7f40be00".freeze
  SECRET_KEY_BASE = "vision-gate-secret-key-base-0123456789abcdef0123456789abcdef".freeze

  # name, database, serves HTTPS itself
  ALL_CELLS = [
    ["sqlite", "sqlite", false],
    ["sqlite_tls", "sqlite", true],
    ["pg", "pg", false],
    ["pg_tls", "pg", true],
    ["mysql", "mysql", false],
    ["mysql_tls", "mysql", true],
  ].freeze

  class Cell
    attr_reader :name, :database, :tls, :facts, :problems
    attr_accessor :app_dir, :binary, :evidence_dir, :port, :linkage

    def initialize(name, database, tls)
      @name = name
      @database = database
      @tls = tls
      @facts = {}
      @problems = []
    end

    def app_name
      "vg_#{name}"
    end

    def label
      tls ? "#{database} --tls" : database
    end

    def fact(key, value)
      @facts[key] = value
    end

    def problem(text)
      @problems << text
    end

    def pass?
      @problems.empty?
    end
  end

  # Only the explicit pull request event selects an ordinary build.
  # A standalone invocation, release or new event gets the full release check.
  APP_FLAGS = {
    "pull_request" => %w[--no-debug].freeze,
  }.freeze
  RELEASE_FLAGS = %w[--release --no-debug].freeze

  def self.build_flags(event)
    APP_FLAGS.fetch(event, RELEASE_FLAGS)
  end

  # A failed process or stripped binary alone cannot prove either check.
  def self.fixture_rejected?(result)
    return false unless result && result[:pass] == false && result.dig(:counts, "pcre2") == 1

    Array(result[:libraries]).any? { |library| File.basename(library) == "libvision.so" } &&
      Array(result[:problems]).include?("1 pcre2 imports") &&
      Array(result[:problems]).any? do |problem|
        prefix = "links disallowed libraries: "
        problem.start_with?(prefix) &&
          problem.delete_prefix(prefix).split(", ").any? { |entry| File.basename(entry) == "libvision.so" }
      end
  end

  class Gate
    def initialize(options)
      @options = options
      @flags = VisionGate.build_flags(options[:event])
      @macos = RUBY_PLATFORM.include?("darwin")
      @out = File.expand_path(options.fetch(:out))
      @work = File.expand_path(options[:work] || File.join(ENV["RUNNER_TEMP"] || Dir.tmpdir, "vision-gate-work"))
      @amber = File.expand_path(options.fetch(:amber))
      @minecart = File.expand_path(options.fetch(:minecart))
      @crystal = options.fetch(:crystal)
      @crystal = which(@crystal) || @crystal unless @crystal.include?("/")
      @crystal = File.expand_path(@crystal)
      selected = options[:cells] || ALL_CELLS.map(&:first)
      unknown = selected - ALL_CELLS.map(&:first)
      raise ArgumentError, "unknown cells: #{unknown.join(", ")}" unless unknown.empty?
      raise ArgumentError, "no cells selected" if selected.empty?
      @cells = ALL_CELLS.select { |name, _, _| selected.include?(name) }.map { |row| Cell.new(*row) }
      @tools = options[:tools] || [[:app, "amber", @amber], [:app, "minecart", @minecart]]
      @tool_results = []
      @control_results = []
      @gate_problems = []
      @log_mutex = Mutex.new
    end

    def log(line)
      @log_mutex.synchronize do
        stamped = "[#{Time.now.utc.strftime("%H:%M:%S")}] #{line}"
        puts stamped
        $stdout.flush
        File.open(File.join(@out, "gate.log"), "a") { |file| file.puts stamped }
      end
    end

    def which(command)
      ENV["PATH"].to_s.split(File::PATH_SEPARATOR).map { |dir| File.join(dir, command) }
                 .find { |path| File.file?(path) && File.executable?(path) }
    end

    def sha256(path)
      Digest::SHA256.file(path).hexdigest
    rescue SystemCallError
      "unreadable"
    end

    # Runs a command with its output in a log file; returns [exit_ok, seconds].
    def step(cell_dir, label, command, chdir:, env: {})
      # Builds start side by side. The compiler falls back to the shared
      # ~/.cache/crystal, without a word, when it cannot create its own folder.
      FileUtils.mkdir_p(env["CRYSTAL_CACHE_DIR"]) if env.key?("CRYSTAL_CACHE_DIR")
      log_path = File.join(cell_dir, "#{label}.log")
      started = Time.now
      File.open(log_path, "w") do |file|
        file.puts "$ #{command.join(" ")}"
        file.puts "# unset: #{SCRUBBED_ENV.join(" ")}; set: #{env.map { |key, value| "#{key}=#{value}" }.join(" ")}"
      end
      pid = Process.spawn(base_env.merge(env), *command, chdir: chdir, [:out, :err] => [log_path, "a"], in: File::NULL)
      Process.wait(pid)
      ok = $?.success?
      seconds = (Time.now - started).round(1)
      File.open(log_path, "a") { |file| file.puts "# exit=#{$?.exitstatus} seconds=#{seconds}" }
      [ok, seconds]
    end

    # Variables that would change a build behind the summary's back ("no other
    # flag"); every command runs with them unset.
    SCRUBBED_ENV = %w[CRYSTAL_OPTS CRYSTAL_PATH CRYSTAL_LIBRARY_PATH LD_RUN_PATH LIBRARY_PATH LD_LIBRARY_PATH LDFLAGS].freeze

    def base_env
      # The generated app and the CLI call minecart and crystal-alpha by name.
      path = [File.dirname(@minecart), File.dirname(@crystal), ENV["PATH"]].join(File::PATH_SEPARATOR)
      env = { "PATH" => path, "CRYSTAL" => @crystal }
      SCRUBBED_ENV.each { |name| env[name] = nil }
      env
    end

    def capture(*command)
      output, status = Open3.capture2e(base_env, *command)
      [output, status.success?]
    rescue SystemCallError => error
      [error.message, false]
    end

    def run
      FileUtils.rm_rf(@out)
      FileUtils.mkdir_p(@out)
      FileUtils.rm_rf(@work)
      FileUtils.mkdir_p(@work)
      log "vision gate: #{@cells.map(&:label).join(", ")} on #{platform_label}; output #{@out}"
      record_toolchain
      @certs = Certs.make(File.join(@out, "tls"))
      databases_needed = @cells.any? { |cell| cell.database != "sqlite" }
      start_databases if databases_needed
      begin
        generate_all
        build_all
        @cells.each { |cell| run_cell(cell) }
        check_tools
      ensure
        if @databases
          @databases.stop
          log "database servers stopped"
        end
      end
      write_summary
      passed = gate_passed?
      log(passed ? "VISION GATE PASS" : "VISION GATE FAIL")
      passed
    end

    def platform_label
      os = @macos ? "macOS" : "Linux"
      "#{os} #{capture("uname", "-m").first.strip}"
    end

    def jobs
      return @options[:jobs] if @options[:jobs]
      cpus = Etc.nprocessors
      memory_gib = if @macos
                     capture("sysctl", "-n", "hw.memsize").first.to_i / (1024.0**3)
                   else
                     File.read("/proc/meminfo")[/MemTotal:\s+(\d+)/, 1].to_i / (1024.0**2)
                   end
      # A release build of a generated app peaks near 2.5 GiB.
      [[cpus, (memory_gib / 3).floor, 6].min, 1].max
    end

    def record_toolchain
      @compiler_paths = Linkage.resolve_executable(@crystal)
      @compiler_binary = @compiler_paths.last
      @compiler_version = capture(@crystal, "--version").first
      lines = []
      lines << "platform=#{platform_label}"
      lines << "uname=#{capture("uname", "-a").first.strip}"
      lines << "cpus=#{Etc.nprocessors} build_jobs=#{jobs}"
      lines << "ruby=#{RUBY_DESCRIPTION}"
      lines << "amber=#{@amber} sha256=#{sha256(@amber)}"
      lines << "amber_version=#{capture(@amber, "--version").first.strip}"
      lines << "minecart=#{@minecart} real=#{File.realpath(@minecart)} sha256=#{sha256(File.realpath(@minecart))}"
      lines << "minecart_version=#{capture(@minecart, "--version").first.strip}"
      lines << "crystal=#{@crystal}"
      lines << "crystal_resolved=#{@compiler_paths.join(" -> ")}"
      lines << "crystal_binary_sha256=#{sha256(@compiler_binary)}"
      lines << "crystal_version=#{@compiler_version.strip.gsub("\n", " | ")}"
      lines << "crystal_library_path=#{capture(@crystal, "env", "CRYSTAL_LIBRARY_PATH").first.strip}"
      lines << "curl=#{capture(@macos ? "/usr/bin/curl" : "curl", "--version").first.lines.first.to_s.strip}"
      lines << "openssl_cli=#{capture("openssl", "version").first.strip}"
      lines << "sqlite3_cli=#{sqlite3_tool} #{capture(sqlite3_tool, "--version").first.strip}" if sqlite3_tool
      File.write(File.join(@out, "toolchain.txt"), lines.join("\n") + "\n")
      log "compiler #{@compiler_binary}: #{@compiler_version.lines.first.to_s.strip}"

      if (expected = @options[:expect_compiler_version])
        base_version = expected.split("-").first
        unless @compiler_version.include?("Crystal #{base_version}")
          @gate_problems << "crystal-alpha --version does not name Crystal #{base_version}: #{@compiler_version.lines.first.to_s.strip}"
        end
        unless @compiler_paths.any? { |path| path.include?("/#{expected}/") }
          @gate_problems << "crystal-alpha does not resolve into a #{expected} keg: #{@compiler_paths.join(" -> ")}"
        end
      end
    end

    def sqlite3_tool
      @sqlite3_tool ||= (@macos ? "/usr/bin/sqlite3" : which("sqlite3"))
    end

    def start_databases
      mode = @options[:start_databases]
      mode ||= :external
      ports = { pg_port: @options[:pg_port], mysql_port: @options[:mysql_port] }
      certs = @certs
      if mode == :external
        raise "external databases need --db-ca" unless @options[:db_ca]
        certs = @certs.merge(ca: File.expand_path(@options[:db_ca]))
      end
      @databases = Databases.new(ports.merge(
        mode: mode, certs: certs, work_dir: File.join(@work, "databases"), evidence_dir: File.join(@out, "databases"),
        pg_image: @options[:pg_image], mysql_image: @options[:mysql_image],
        pg_dir: @options[:pg_dir] && File.expand_path(@options[:pg_dir]),
        mysql_dir: @options[:mysql_dir] && File.expand_path(@options[:mysql_dir]),
        psql: @options[:psql], mysql_client: @options[:mysql_client],
        pg_admin_password: @options[:pg_admin_password], mysql_root_password: @options[:mysql_root_password],
        log: method(:log)
      ))
      log "starting database servers (#{mode})"
      @databases.start
      log "database servers ready: PostgreSQL on #{@databases.pg_port}, MySQL on #{@databases.mysql_port}"
    end

    # ---- generation ----------------------------------------------------------

    def generate_all
      # Generation shares Minecart's cache, so it runs one app at a time.
      @cells.each_with_index do |cell, index|
        cell.evidence_dir = File.join(@out, "cells", cell.name)
        FileUtils.mkdir_p(cell.evidence_dir)
        cell.port = 4601 + index
        generate(cell)
      end
    end

    def generate(cell)
      log "#{cell.name}: generating"
      apps = File.join(@work, "apps")
      FileUtils.mkdir_p(apps)
      cell.app_dir = File.join(apps, cell.app_name)
      FileUtils.rm_rf(cell.app_dir)
      flags = ["new", cell.app_name, "-d", cell.database, "-y", "--skip-agent-setup"]
      flags << "--tls" if cell.tls
      dir = cell.evidence_dir
      ok, = step(dir, "01-amber-new", [@amber, *flags], chdir: apps)
      cell.fact("amber_new", ok ? "ok" : "failed")
      return cell.problem("amber new failed") unless ok && File.directory?(cell.app_dir)
      lock = File.join(cell.app_dir, "shard.lock")
      return cell.problem("amber new wrote no shard.lock") unless File.exist?(lock)
      FileUtils.cp(lock, File.join(dir, "shard.lock.generated"))
      generated_lock = File.read(lock)

      [
        ["02-minecart-frozen-before", [@minecart, "install", "--frozen"]],
        ["03-generate-scaffold", [@amber, "generate", "scaffold", "Post", "title:string", "body:text"]],
        ["04-generate-mailer", [@amber, "generate", "mailer", "User", "--actions=welcome"]],
        ["05-minecart-frozen-after", [@minecart, "install", "--frozen"]],
      ].each do |label, command|
        ok, = step(dir, label, command, chdir: cell.app_dir)
        cell.fact(label.sub(/\A\d+-/, ""), ok ? "ok" : "failed")
        cell.problem("#{label} failed") unless ok
        if label.start_with?("02", "05")
          same = File.exist?(lock) && File.read(lock) == generated_lock
          cell.fact("#{label.sub(/\A\d+-/, "")}_lock", same ? "unchanged" : "CHANGED")
          cell.problem("shard.lock changed by #{label}") unless same
        end
      end
      %w[shard.yml shard.lock config/database.cr].each do |relative|
        path = File.join(cell.app_dir, relative)
        FileUtils.cp(path, File.join(dir, relative.tr("/", "_"))) if File.exist?(path)
      end
      migrations = Dir.glob(File.join(cell.app_dir, "db", "migrations", "*.sql")).sort
      File.write(File.join(dir, "migrations.sql"), migrations.map { |path| "-- #{File.basename(path)}\n#{File.read(path)}" }.join("\n"))
      cell.problem("no Post migration was generated") if migrations.none? { |path| path.include?("create_posts") }
      unless File.exist?(File.join(cell.app_dir, "src", "mailers", "user_mailer.cr"))
        cell.problem("no mailer at src/mailers/user_mailer.cr")
      end
    end

    # ---- builds --------------------------------------------------------------

    def build_all
      queue = Queue.new
      @cells.each { |cell| queue << [:cell, cell] if cell.pass? }
      queue << [:control, nil]
      # The first builds of a new computer share one compiler helper, also with a
      # cache folder each, and can stop with "Permission denied" when they prepare
      # it at the same time: https://github.com/crimson-knight/crystal/issues/764
      # So one program is built alone. Build all at once again when that is repaired.
      workers = [jobs, queue.size - 1].min
      if queue.size == 1
        log "building 1 program"
      else
        log "building #{queue.size} programs: one alone, then #{workers} at a time"
      end
      build_next(*queue.pop)
      threads = Array.new(workers) do
        Thread.new do
          loop do
            next_build = begin
              queue.pop(true)
            rescue ThreadError
              break
            end
            build_next(*next_build)
          end
        end
      end
      threads.each(&:join)
    end

    def build_next(kind, cell)
      kind == :cell ? build(cell) : build_controls
    rescue StandardError => error
      log "#{kind} build raised #{error.class}: #{error.message}"
      cell ? cell.problem("build raised #{error.message}") : @gate_problems << "control build raised #{error.message}"
    end

    def build(cell)
      log "#{cell.name}: building"
      FileUtils.mkdir_p(File.join(cell.app_dir, "bin"))
      cell.binary = File.join(cell.app_dir, "bin", cell.app_name)
      command = [@crystal, "build", *@flags, "src/#{cell.app_name}.cr", "-o", cell.binary]
      env = { "CRYSTAL_CACHE_DIR" => File.join(@work, "cache", cell.name) }
      ok, seconds = step(cell.evidence_dir, "06-build", command, chdir: cell.app_dir, env: env)
      text = File.read(File.join(cell.evidence_dir, "06-build.log"))
      cell.fact("build", ok ? "ok" : "failed")
      cell.fact("build_seconds", seconds)
      cell.fact("build_command", "crystal-alpha build #{@flags.join(" ")} src/#{cell.app_name}.cr")
      cell.fact("crystal_warnings", text.scan(/Warning:/).size)
      cell.fact("linker_warnings", text.scan(/^\S*ld\S*: warning/i).size)
      log "#{cell.name}: build #{ok ? "ok" : "FAILED"} in #{seconds}s"
      cell.problem("build failed") unless ok && File.exist?(cell.binary)
    end

    # PRs check a controlled import. Release and manual runs exercise real PCRE2.
    def build_controls
      return build_fixture if VisionGate::APP_FLAGS.key?(@options[:event])

      dir = File.join(@out, "controls")
      FileUtils.mkdir_p(dir)
      source = File.expand_path(File.join(__dir__, "linkage", "regex_control.cr"))
      binary = File.join(@work, "controls", "pcre2_control")
      FileUtils.mkdir_p(File.dirname(binary))
      env = { "CRYSTAL_CACHE_DIR" => File.join(@work, "cache", "controls") }
      ok, = step(dir, "pcre2_control-build", [@crystal, "build", *@flags, "-Duse_pcre2", source, "-o", binary], chdir: File.dirname(binary), env: env)
      result = ok ? Linkage.check(binary, :app, dir) : nil
      expected = !result.nil? && !result[:pass] && result[:counts]["pcre2"] > 0
      @control_results << {
        name: "pcre2_control (-Duse_pcre2)", built: ok, result: result,
        as_expected: expected,
      }
      log "control pcre2_control: #{ok ? (result[:pass] ? "checker said PASS (bad)" : "checker said FAIL (expected)") : "did not build"}"
    end

    # The fixture exports a single symbol. The ordinary Crystal consumer has
    # a full symbol table so the stripped-binary check remains independent.
    def build_fixture
      dir = File.join(@out, "controls")
      work = File.join(@work, "controls")
      FileUtils.mkdir_p([dir, work])
      library = File.join(work, "libvision.so")
      binary = File.join(work, "fixture")
      source = File.expand_path("vision_gate/forbidden", __dir__)
      args = ["cc", @macos ? "-dynamiclib" : "-shared", "-fPIC", "#{source}.c", "-o", library]
      ok, = step(dir, "fixture-library", args, chdir: work, env: {})
      if ok
        command = [@crystal, "build", *@flags, "--link-flags", Shellwords.escape(library), "#{source}.cr", "-o", binary]
        env = { "CRYSTAL_CACHE_DIR" => File.join(@work, "cache", "controls") }
        ok, = step(dir, "fixture-build", command, chdir: work, env: env)
      end
      result = ok && File.file?(binary) ? Linkage.check(binary, :app, dir) : nil
      expected = VisionGate.fixture_rejected?(result)
      @control_results << {name: "libvision.so", built: ok, result: result, as_expected: expected}
      log "control libvision.so: #{expected ? "checker rejected library and import" : "FAILED"}"
    end

    # ---- run -----------------------------------------------------------------

    def run_cell(cell)
      return unless cell.pass?
      dir = cell.evidence_dir
      cell.linkage = Linkage.check(cell.binary, :app, dir)
      cell.fact("binary_bytes", File.size(cell.binary))
      cell.fact("binary_sha256", sha256(cell.binary))
      cell.fact("libraries", cell.linkage[:libraries].join(", "))
      cell.fact("imports", Linkage.counts_text(cell.linkage[:counts]))
      cell.linkage[:problems].each { |problem| cell.problem("linkage: #{problem}") }

      database_name = cell.app_name
      url = case cell.database
            when "sqlite" then "sqlite3:./db/#{cell.app_name}_production.db"
            when "pg" then @databases.pg_url(database_name)
            when "mysql" then @databases.mysql_url(database_name)
            end
      cell.fact("database_url", url)
      @databases.create_database(cell.database, database_name) if cell.database != "sqlite"
      env = {
        "AMBER_ENV" => "production",
        "DATABASE_URL" => url,
        "AMBER_DATABASE_URL" => url,
      }
      ok, = step(dir, "07-amber-database-migrate", [@amber, "database", "migrate"], chdir: cell.app_dir, env: env)
      cell.fact("migrate", ok ? "ok" : "failed")
      return cell.problem("amber database migrate failed") unless ok

      title = "Vision gate post #{cell.name} #{Time.now.to_i}"
      cell.fact("title", title)
      env = env.merge(
        "AMBER_SERVER_PORT" => cell.port.to_s,
        "AMBER_SERVER_HOST" => "127.0.0.1",
        "AMBER_SERVER_SECRET_KEY_BASE" => SECRET_KEY_BASE,
        "AMBER_LOGGING_SEVERITY" => "info",
        "AMBER_LOGGING_COLORIZE" => "false"
      )
      if cell.tls
        env["AMBER_SERVER_SSL_CERT_FILE"] = @certs[:app_chain]
        env["AMBER_SERVER_SSL_KEY_FILE"] = @certs[:app_key]
      end
      server_log = File.join(dir, "server.log")
      log "#{cell.name}: starting the app on port #{cell.port}"
      pid = Process.spawn(env, cell.binary, chdir: cell.app_dir, [:out, :err] => [server_log, "w"], in: File::NULL)
      begin
        probe = Probe.new(scheme: cell.tls ? "https" : "http", port: cell.port, ca_file: @certs[:ca],
                          evidence_dir: dir, title: title)
        probe.run.each { |key, value| cell.fact(key, value) }
        judge_http(cell, probe.facts)
        judge_database_sessions(cell, database_name, title) if cell.database != "sqlite"
      ensure
        stop_process(pid)
      end
      judge_sqlite(cell, title) if cell.database == "sqlite"
      server_text = File.exist?(server_log) ? File.read(server_log) : ""
      error_lines = server_text.lines.grep(/error|exception/i).size
      cell.fact("server_log_error_lines", error_lines)
      cell.problem("the server log has #{error_lines} error or exception lines") if error_lines > 0
      log "#{cell.name}: #{cell.pass? ? "PASS" : "FAIL (#{cell.problems.join("; ")})"}"
    end

    def stop_process(pid)
      Process.kill("INT", pid)
      20.times do
        return if Process.wait(pid, Process::WNOHANG)
        sleep 0.25
      end
      Process.kill("KILL", pid)
      Process.wait(pid)
    rescue Errno::ESRCH, Errno::ECHILD
      nil
    end

    def judge_http(cell, facts)
      return cell.problem("the app never answered GET / with 200") unless facts["ready"] == "yes"
      if cell.tls
        cell.problem("HTTPS GET / answered #{facts["https_status"].inspect}") unless facts["https_status"] == "200"
        cell.problem("HTTPS negotiated #{facts["https_version"].inspect}, not TLSv1.3") unless facts["https_version"] == "TLSv1.3"
        cell.problem("openssl s_client -tls1_3 negotiated #{facts["s_client_protocol"].inspect}, not TLSv1.3") unless facts["s_client_protocol"] == "TLSv1.3"
        unless facts["s_client_verify"].to_s.start_with?("0 (ok)")
          cell.problem("openssl s_client -tls1_3 verify return code #{facts["s_client_verify"].inspect}, not 0 (ok)")
        end
        cell.problem("the app accepted a TLS 1.2 handshake (#{facts["tls12_detail"]})") unless facts["tls12_handshake"] == "refused"
      end
      cell.problem("GET /posts/new answered #{facts["posts_new_status"]}") unless facts["posts_new_status"] == "200"
      cell.problem("no CSRF token on /posts/new") unless facts["csrf_token_found"] == "yes"
      cell.problem("no session cookie from /posts/new") unless facts["session_cookie_found"] == "yes"
      cell.problem("POST /posts answered #{facts["create_status"]}") unless facts["create_status"].to_s =~ /\A(?:20[01]|30[23])\z/
      cell.problem("GET /posts answered #{facts["index_status"]}") unless facts["index_status"] == "200"
      cell.problem("GET /posts does not show the title") unless facts["index_title_count"].to_i >= 1
    end

    def judge_database_sessions(cell, database_name, title)
      text, sessions = @databases.app_sessions(cell.database, database_name)
      File.write(File.join(cell.evidence_dir, "server-tls-sessions.txt"), text)
      versions = sessions.map { |session| session[:version] }.uniq
      ciphers = sessions.map { |session| session[:cipher] }.uniq
      tls13 = sessions.count { |session| session[:ssl] && session[:version] == "TLSv1.3" }
      cell.fact("db_sessions", sessions.size)
      cell.fact("db_sessions_tls13", tls13)
      cell.fact("db_tls_versions", versions.join(","))
      cell.fact("db_tls_ciphers", ciphers.join(","))
      cell.problem("the server shows no connection from the app") if sessions.empty?
      cell.problem("#{sessions.size - tls13} app connections are not TLS 1.3") if tls13 != sessions.size
      count = @databases.row_count(cell.database, database_name, title)
      cell.fact("db_row_count", count)
      cell.problem("the database holds #{count.inspect} rows with the title, not 1") unless count == "1"
    end

    def judge_sqlite(cell, title)
      file = File.join(cell.app_dir, "db", "#{cell.app_name}_production.db")
      return cell.problem("no SQLite database at #{file}") unless File.exist?(file)
      return cell.problem("no sqlite3 tool to check the database") unless sqlite3_tool
      integrity, = capture(sqlite3_tool, "-readonly", file, "PRAGMA integrity_check")
      count, = capture(sqlite3_tool, "-readonly", file, "SELECT count(*) FROM posts WHERE title = '#{title.gsub("'", "''")}'")
      contents, = capture(sqlite3_tool, "-readonly", file, ".schema", "SELECT * FROM posts")
      File.write(File.join(cell.evidence_dir, "sqlite-contents.txt"), contents)
      cell.fact("sqlite_integrity_check", integrity.strip)
      cell.fact("db_row_count", count.strip)
      cell.problem("PRAGMA integrity_check said #{integrity.strip.inspect}") unless integrity.strip == "ok"
      cell.problem("the database holds #{count.strip.inspect} rows with the title, not 1") unless count.strip == "1"
    end

    # ---- tools ---------------------------------------------------------------

    def check_tools
      dir = File.join(@out, "tools")
      (@tools + [[:compiler, "crystal-alpha", @crystal]]).each do |kind, name, path|
        walked = Linkage.resolve_executable(path)
        tool_dir = File.join(dir, name.gsub(/[^A-Za-z0-9_.-]+/, "_"))
        result = Linkage.check(walked.last, kind, tool_dir)
        result[:name] = name
        result[:walked] = walked
        result[:sha256] = sha256(walked.last)
        File.open(File.join(tool_dir, "resolved.txt"), "w") { |file| file.puts walked }
        if kind == :compiler
          closure, text = load_closure(walked.last)
          File.write(File.join(tool_dir, "load-closure.txt"), text)
          direct = result[:direct_libraries].map { |library| File.basename(library) }
          result[:closure] = closure
          result[:llvm_libraries] = closure.reject { |library| direct.include?(File.basename(library)) || Linkage.library_allowed?(library, :app) }
        end
        @tool_results << result
        log "tool #{name}: #{result[:pass] ? "PASS" : "FAIL (#{result[:problems].join("; ")})"}"
      end
      stripped_control
    end

    # A binary without a symbol table reports 0 of every family, so the checker
    # must refuse it: a stripped copy of the compiler binary has to FAIL, and for
    # its symbol table.
    def stripped_control
      dir = File.join(@out, "controls")
      FileUtils.mkdir_p(dir)
      source = Linkage.resolve_executable(@crystal).last
      copy = File.join(@work, "controls", "stripped_#{File.basename(source)}")
      FileUtils.mkdir_p(File.dirname(copy))
      FileUtils.cp(source, copy)
      File.chmod(0o755, copy)
      output, stripped = capture("strip", copy)
      File.write(File.join(dir, "stripped_control-strip.log"), "$ strip #{copy}\n#{output}")
      result = stripped ? Linkage.check(copy, :compiler, dir) : nil
      table_problem = result && result[:problems].any? { |problem| problem =~ /stripped|symbol table/ }
      @control_results << {
        name: "stripped copy of the compiler binary", built: stripped, result: result,
        as_expected: !result.nil? && !result[:pass] && table_problem,
      }
      log "control stripped: #{result ? (result[:pass] ? "checker said PASS (bad)" : "checker said FAIL (expected): #{result[:problems].join("; ")}") : "strip failed"}"
    end

    # Every library the process loads: ldd on Linux; on macOS a walk of otool -L
    # through each library that names further libraries.
    def load_closure(binary)
      unless @macos
        text, = capture("ldd", binary)
        names = text.lines.map { |line| File.basename(line.strip.split(/\s+/).first.to_s) }.reject(&:empty?)
        return [names, text]
      end
      seen = []
      texts = []
      pending = [binary]
      until pending.empty?
        current = pending.shift
        output, = capture("otool", "-L", current)
        texts << output
        output.lines.drop(1).map { |line| line.strip.split(" (").first }.compact.each do |library|
          next if library.nil? || library.empty? || seen.include?(library) || library == current
          seen << library
          pending << library if File.file?(library)
        end
      end
      [seen, texts.join("\n")]
    end

    # ---- verdict -------------------------------------------------------------

    def gate_passed?
      @gate_problems.empty? &&
        @cells.all?(&:pass?) &&
        @tool_results.all? { |result| result[:pass] } &&
        !@control_results.empty? && @control_results.all? { |control| control[:as_expected] }
    end

    def write_summary
      @cells.each do |cell|
        lines = ["cell=#{cell.name}", "label=#{cell.label}", "platform=#{platform_label}"]
        cell.facts.each { |key, value| lines << "#{key}=#{value}" }
        cell.problems.each { |problem| lines << "problem=#{problem}" }
        lines << "result=#{cell.pass? ? "PASS" : "FAIL"}"
        File.write(File.join(cell.evidence_dir, "result.txt"), lines.join("\n") + "\n")
      end

      md = []
      md << "# Vision gate: #{platform_label}"
      md << ""
      md << "Result: **#{gate_passed? ? "PASS" : "FAIL"}**. #{Time.now.utc.strftime("%Y-%m-%d %H:%M UTC")}."
      md << ""
      md << "- Amber CLI (generates the apps): `#{capture(@amber, "--version").first.strip}` at `#{@amber}`, sha256 `#{sha256(@amber)}`"
      md << "- Compiler: `#{@compiler_binary}` (#{@compiler_version.lines.first.to_s.strip}), sha256 `#{sha256(@compiler_binary)}`"
      md << "- Minecart: `#{capture(@minecart, "--version").first.strip}`"
      md << "- Build: `crystal-alpha build #{@flags.join(" ")}` and no other flag, with #{SCRUBBED_ENV.join(", ")} unset"
      @gate_problems.each { |problem| md << "- Gate problem: #{problem}" }
      md << ""
      md << "## Apps"
      md << ""
      header = ["App", "Libraries", *Linkage::FAMILIES.map(&:first), "Migrate", "HTTPS (client)", "DB TLS (server side)", "Round trip", "DB rows", "Warnings", "Bytes", "Result"]
      md << "| #{header.join(" | ")} |"
      md << "|#{header.map { "---" }.join("|")}|"
      @cells.each do |cell|
        counts = cell.linkage ? cell.linkage[:counts] : {}
        libraries = cell.linkage ? (cell.linkage[:static] ? "static" : cell.linkage[:libraries].map { |name| File.basename(name) }.join(", ")) : "n/a"
        https = if cell.tls
                  "#{cell.facts["https_status"]}, #{cell.facts["https_tls"]}".strip
                else
                  "n/a (plain HTTP behind a proxy)"
                end
        db = case cell.database
             when "sqlite" then "file; integrity_check #{cell.facts["sqlite_integrity_check"]}"
             else "#{cell.facts["db_sessions_tls13"]}/#{cell.facts["db_sessions"]} TLSv1.3 (#{cell.facts["db_tls_ciphers"]})"
             end
        round_trip = "new #{cell.facts["posts_new_status"]}, create #{cell.facts["create_status"]}, index #{cell.facts["index_status"]} (title x#{cell.facts["index_title_count"]})"
        row = [cell.label, libraries, *Linkage::FAMILIES.map { |name, _| counts[name] }, cell.facts["migrate"], https, db,
               round_trip, cell.facts["db_row_count"], cell.facts["crystal_warnings"], cell.facts["binary_bytes"],
               cell.pass? ? "PASS" : "FAIL"]
        md << "| #{row.map { |value| value.to_s.gsub("|", "/") }.join(" | ")} |"
      end
      failing = @cells.reject(&:pass?)
      unless failing.empty?
        md << ""
        failing.each { |cell| md << "- #{cell.label}: #{cell.problems.join("; ")}" }
      end
      md << ""
      md << "## Tool binaries"
      md << ""
      md << "Each binary: libraries as listed, a full symbol table, and 0 symbols from each family, imported or linked in. " \
            "Release and app binaries on Linux also need the system loader and no RPATH/RUNPATH; " \
            "Homebrew bottles may carry a search path into the Homebrew prefix. " \
            "crystal-alpha is checked as a binary: the libraries it names itself may be LLVM, the C++ runtime and the OS layer, " \
            "and the binary holds 0 symbols from the seven families."
      md << ""
      header = ["Tool", "Kind", "Binary", "sha256", "Libraries", "Defined symbols", *Linkage::FAMILIES.map(&:first), "Result"]
      md << "| #{header.join(" | ")} |"
      md << "|#{header.map { "---" }.join("|")}|"
      @tool_results.each do |result|
        libraries = result[:static] ? "static (no shared libraries)" : result[:libraries].join(", ")
        row = [result[:name], result[:kind], result[:binary], result[:sha256], libraries, result[:defined_symbol_count],
               *Linkage::FAMILIES.map { |name, _| result[:counts] && result[:counts][name] },
               result[:pass] ? "PASS" : "FAIL"]
        md << "| #{row.map { |value| value.to_s.gsub("|", "/") }.join(" | ")} |"
      end
      @tool_results.each do |result|
        md << ""
        md << "- #{result[:name]}: #{result[:problems].empty? ? "no problems" : result[:problems].join("; ")}"
        md << "  - resolved: #{result[:walked].join(" -> ")}" if result[:walked] && result[:walked].size > 1
        md << "  - C library symbols linked in statically: #{Linkage.counts_text(result[:embedded_counts])}" if result[:embedded_counts]
      end
      @tool_results.select { |result| result[:llvm_libraries] }.each do |result|
        md << ""
        md << "### Known exception: LLVM's own libraries"
        md << ""
        md << "#{result[:name]} links libLLVM, which in turn loads the libraries below. They are not judged by this gate; " \
              "they are listed so the exception stays visible."
        md << ""
        md << "- #{result[:llvm_libraries].join(", ")}"
        md << "- full load closure: #{result[:closure].join(", ")}"
      end
      md << ""
      md << "## Positive controls (must FAIL)"
      md << ""
      @control_results.each do |control|
        result = control[:result]
        detail = if result
                   "checker said #{result[:pass] ? "PASS" : "FAIL"}; libraries #{result[:libraries].map { |name| File.basename(name) }.join(", ")}; imports #{Linkage.counts_text(result[:counts])}; " \
                   "defined symbols #{result[:defined_symbol_count]}; problems: #{result[:problems].join("; ")}"
                 else
                   "did not build or strip (see controls/)"
                 end
        md << "- #{control[:name]}: #{detail} -> #{control[:as_expected] ? "as expected" : "NOT AS EXPECTED"}"
      end
      md << "- no control ran" if @control_results.empty?
      File.write(File.join(@out, "summary.md"), md.join("\n") + "\n")
    end
  end

  def self.parse(argv)
    options = {
      event: ENV["GITHUB_EVENT_NAME"],
      crystal: "crystal-alpha", pg_port: 55433, mysql_port: 53307,
      pg_image: PG_IMAGE, mysql_image: MYSQL_IMAGE,
    }
    parser = OptionParser.new do |opts|
      opts.banner = "usage: ruby scripts/vision_gate.rb --amber PATH --minecart PATH --crystal PATH --out DIR [options]"
      opts.on("--amber PATH", "released amber binary") { |value| options[:amber] = value }
      opts.on("--minecart PATH", "minecart binary") { |value| options[:minecart] = value }
      opts.on("--crystal PATH", "crystal-alpha command (default: crystal-alpha on PATH)") { |value| options[:crystal] = value }
      opts.on("--out DIR", "evidence directory (replaced)") { |value| options[:out] = value }
      opts.on("--work DIR", "scratch directory for apps and builds") { |value| options[:work] = value }
      opts.on("--cells LIST", "comma-separated subset of #{ALL_CELLS.map(&:first).join(",")}") { |value| options[:cells] = value.split(",") }
      opts.on("--jobs N", Integer, "parallel builds (default: from CPUs and memory)") do |value|
        abort "--jobs must be at least 1, got #{value}" if value < 1
        options[:jobs] = value
      end
      opts.on("--tool KIND:LABEL=PATH", "a tool binary to check (KIND app or homebrew); repeatable") do |value|
        kind, rest = value.split(":", 2)
        label, path = rest.to_s.split("=", 2)
        abort "--tool takes app:LABEL=PATH or homebrew:LABEL=PATH, got #{value}" unless %w[app homebrew].include?(kind) && label && path
        (options[:tools] ||= []) << [kind.to_sym, label, File.expand_path(path)]
      end
      opts.on("--expect-compiler-version VERSION", "e.g. 1.22.3-incremental-8_2") { |value| options[:expect_compiler_version] = value }
      opts.on("--start-databases MODE", %w[docker native], "start TLS 1.3-only servers: docker or native") { |value| options[:start_databases] = value.to_sym }
      opts.on("--pg-image REF", "PostgreSQL image (docker mode)") { |value| options[:pg_image] = value }
      opts.on("--mysql-image REF", "MySQL image (docker mode)") { |value| options[:mysql_image] = value }
      opts.on("--pg-dir DIR", "unpacked PostgreSQL binaries, holding bin/ (native mode)") { |value| options[:pg_dir] = value }
      opts.on("--mysql-dir DIR", "unpacked MySQL binaries, holding bin/ (native mode)") { |value| options[:mysql_dir] = value }
      opts.on("--pg-port PORT", Integer) { |value| options[:pg_port] = value }
      opts.on("--mysql-port PORT", Integer) { |value| options[:mysql_port] = value }
      opts.on("--db-ca FILE", "CA that signed external database servers") { |value| options[:db_ca] = value }
      opts.on("--psql PATH", "psql for external servers (user app)") { |value| options[:psql] = value }
      opts.on("--mysql-client PATH", "mysql client for external servers (user root)") { |value| options[:mysql_client] = value }
      opts.on("--pg-admin-password PASSWORD") { |value| options[:pg_admin_password] = value }
      opts.on("--mysql-root-password PASSWORD") { |value| options[:mysql_root_password] = value }
    end
    parser.parse!(argv)
    missing = [:amber, :minecart, :out].reject { |key| options[key] }
    abort "#{parser.banner}\nmissing: #{missing.map { |key| "--#{key}" }.join(", ")}" unless missing.empty?
    options
  end
end

if $PROGRAM_NAME == __FILE__
  options = VisionGate.parse(ARGV)
  begin
    gate = VisionGate::Gate.new(options)
  rescue ArgumentError => error
    abort "vision gate: #{error.message}"
  end
  exit(gate.run ? 0 : 1)
end
