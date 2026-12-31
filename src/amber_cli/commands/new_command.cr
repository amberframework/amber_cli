require "../core/base_command"
require "../pinned_releases"
require "../generators/native_app"
require "../generators/game_app"
require "../generators/application_name"
require "../generators/new_app_folder"
require "../generators/yaml_scalar"
require "../static_assets"
require "../git/start_git_repository"
require "./setup_agent_command"
require "./check_amber_agent_setup_command"

# The `new` command creates a new Amber V2 application with a complete directory
# structure, configuration files, and a working home page.
#
# ## Usage
# ```
# amber new [app_name] -d [pg | mysql | sqlite] -t ecr --type [web | native | game] --tls --no-deps
# ```
#
# ## Options
# - `-d, --database` - Database type (pg, mysql, sqlite)
# - `-t, --template` - Template language (ECR is the only V2 engine)
# - `--type` - Application type: web (default), native (cross-platform desktop/mobile) or game (co-op browser game)
# - `--tls` - Serve HTTPS from the app itself: adds `require "amber/tls"` (TLS 1.3 only, on Beryl; no OpenSSL)
# - `--no-deps` - Skip dependency installation
# - `--skip-agent-setup` - Skip Claude Code and Codex hooks
#
# The app goes into a new folder, an empty one, or one that holds only `.git`.
# Any other target is refused before a file is written, also with `-y`.
#
# ## Examples
# ```
# # Create a new web app with SQLite, Grant, and ECR (defaults)
# amber new my_blog
#
# # Create a web app backed by MySQL instead
# amber new my_blog -d mysql
#
# # Create a native cross-platform app (macOS, iOS, Android)
# amber new my_native_app --type native
#
# # Create a co-op browser game on the Amber Game Kit
# amber new my_game --type game
#
# # Create a web app that serves HTTPS itself (server.ssl)
# amber new my_shop --tls
#
# # Create app with SQLite (for development)
# amber new quick_app -d sqlite
# ```
module AmberCLI::Commands
  class NewCommand < AmberCLI::Core::BaseCommand
    VALID_APP_TYPES = %w[web native game]
    VALID_DATABASES = %w[pg mysql sqlite]
    VALID_TEMPLATES = %w[ecr]

    # Starting garbage-collector heap, in MiB, written to `server.gc_initial_heap_mib`
    # in every generated environment file. 8 MiB keeps a generated app under 20 MiB
    # peak memory on its page-cached, JSON and form-post routes at 32 connections
    # (15.2 to 16.8 MiB, against 23.5 to 25.6 MiB at 16 MiB). A 16 MiB heap collects
    # less often, so allocation-heavy routes cost about 18% more CPU per request at
    # 8 MiB; an app that prefers that trade raises the value per environment.
    GC_INITIAL_HEAP_MIB = 8

    # `server.gc_free_space_divisor` in every generated environment file. 0 keeps the
    # collector's own divisor. Divisor 1 cut a game relay's collections by 60% and its
    # p99 by 19 to 61% for 12 to 25 MiB more memory (Round 28, AC5); a web app on a
    # 512 MB host spends that memory on connections instead, about 200 to 400 idle TLS
    # connections' worth, and the gain was measured on a relay, not on HTTP requests.
    GC_FREE_SPACE_DIVISOR = 0

    # `server.listen_backlog`: a burst of new clients overflows Crystal's own 128, and
    # Linux drops the SYNs past it (Round 28, AC1 ran both listeners at 128).
    LISTEN_BACKLOG = 4_096

    # `server.max_connections`, sized for a 1 vCPU, 512 MB droplet serving TLS: each idle
    # TLS connection costs the process about 61 KiB, the droplet has room for about 3,900
    # to 4,300, and a server holding 4,500 was killed for running out of memory a few
    # minutes later (Round 28, AC1). 3,000 leaves the app's own work room.
    MAX_CONNECTIONS = 3_000

    # `server.keep_alive_timeout_seconds`: a keep-alive connection idle this long between
    # requests is closed, so browsers that keep idle sockets (up to about 300 seconds)
    # cannot hold every `max_connections` slot. 150 matches Amber's own default
    # (amberframework/amber#1540) and sits above how long common reverse proxies keep an
    # idle pooled upstream connection (Caddy 2 minutes, nginx `upstream` 60 s, AWS ALB
    # 60 s): a proxy that pools upstream connections must give up an idle one before the
    # app does, or it can answer a client 502. Cloudflare keeps an idle connection to its
    # origin for 900 s and that cannot be changed, so an app Cloudflare reaches directly
    # sets 905 or more; behind Cloudflare and Caddy, the app faces Caddy's 2-minute pool
    # and 150 is safe.
    KEEP_ALIVE_TIMEOUT_SECONDS = 150

    # `server.request_head_timeout_seconds`: a wall-clock deadline for each whole request
    # head, from accept for the first request (TLS handshake included) and from the first
    # byte of a later one, so a client that sends nothing, or trickles its head a byte at a
    # time over HTTP or HTTPS, is closed and gives its slot back.
    REQUEST_HEAD_TIMEOUT_SECONDS = 10

    # `server.request_body_timeout_seconds`: a wall-clock deadline for each whole request
    # body, from the end of its head, so a slow POST gives its slot back.
    REQUEST_BODY_TIMEOUT_SECONDS = 30

    # `server.write_timeout_seconds`: a progress deadline for writing each response. It
    # starts at the response's first write and is extended by 30 seconds each time the
    # client accepts another 64 KiB, so a large download or a stream that keeps moving goes
    # on, while a client that stops reading, or reads slower than 64 KiB per 30 seconds,
    # gives its slot back.
    WRITE_TIMEOUT_SECONDS = 30

    # `server.ssl` in an app made with `--tls`: AES-128-GCM and X25519 first, one
    # session ticket per full handshake (Round 28, AC1's tuned TLS 1.3 settings).
    TLS_CIPHER_SUITES        = ["TLS_AES_128_GCM_SHA256", "TLS_CHACHA20_POLY1305_SHA256", "TLS_AES_256_GCM_SHA384"]
    TLS_KEY_EXCHANGE_GROUPS  = ["x25519", "secp256r1"]
    TLS_SESSION_TICKET_COUNT = 1

    # What Codex does with no `.git` in the app or above it, tried with Codex 0.180.0:
    # it looks for the project's hooks only in the folder it starts in.
    CODEX_WITHOUT_GIT = "Without Git, Codex runs Amber's checks only when you start it in the app's own folder, " \
                        "and `codex exec` also needs `--skip-git-repo-check`. `git init` lifts both limits."

    getter database : String = "sqlite"
    getter template : String = "ecr"
    getter app_type : String = "web"
    getter? should_assume_yes : Bool = false

    # Preserves the command's existing option reader.
    def should_assume_yes : Bool
      should_assume_yes?
    end

    getter? should_skip_dependency_installation : Bool = false

    # Preserves the command's existing option reader.
    def should_skip_dependency_installation : Bool
      should_skip_dependency_installation?
    end

    getter? should_skip_agent_setup : Bool = false

    # Preserves the command's existing option reader.
    def should_skip_agent_setup : Bool
      should_skip_agent_setup?
    end

    getter? should_skip_git : Bool = false
    getter? should_serve_tls : Bool = false

    # Preserves the command's existing option reader.
    def should_serve_tls : Bool
      should_serve_tls?
    end

    getter application_name : String = ""

    # :nodoc:
    def self.find_minecart_executable(path_lookup : Proc(String, String?)) : String?
      path_lookup.call("minecart")
    end

    def help_description : String
      "Generates a new Amber V2 project"
    end

    def setup_command_options
      option_parser.on("-d DATABASE", "--database=DATABASE", "Select the database engine (pg, mysql, sqlite)") do |db|
        unless VALID_DATABASES.includes?(db)
          error "Invalid database '#{db}'. Valid databases: #{VALID_DATABASES.join(", ")}"
          exit(1)
        end
        @parsed_options["database"] = db
        @database = db
      end

      option_parser.on("-t TEMPLATE", "--template=TEMPLATE", "Template engine (ecr; the only V2 engine)") do |tmpl|
        unless VALID_TEMPLATES.includes?(tmpl)
          error "Invalid template '#{tmpl}'. Amber V2 supports ECR only."
          exit(1)
        end
        @parsed_options["template"] = tmpl
        @template = tmpl
      end

      option_parser.on("--type=TYPE", "Application type: web (default), native (cross-platform), game (co-op browser game)") do |type|
        unless VALID_APP_TYPES.includes?(type)
          error "Invalid app type '#{type}'. Valid types: #{VALID_APP_TYPES.join(", ")}"
          exit(1)
        end
        @parsed_options["app_type"] = type
        @app_type = type
      end

      option_parser.on("-y", "--assume-yes", "Assume yes to disable interactive mode") do
        @parsed_options["assume_yes"] = true
        @should_assume_yes = true
      end

      option_parser.on("--tls", "Serve HTTPS from the app itself (adds require \"amber/tls\": TLS 1.3 only, on Beryl, no OpenSSL)") do
        @parsed_options["tls"] = true
        @should_serve_tls = true
      end

      option_parser.on("--no-deps", "Don't install dependencies") do
        @parsed_options["no_deps"] = true
        @should_skip_dependency_installation = true
      end

      option_parser.on("--skip-agent-setup", "Skip Claude Code and Codex agent setup") do
        @parsed_options["skip_agent_setup"] = true
        @should_skip_agent_setup = true
      end

      option_parser.on("--skip-git", "Don't start a Git repository (started by default when Git is installed)") do
        @parsed_options["skip_git"] = true
        @should_skip_git = true
      end

      option_parser.separator ""
      option_parser.separator "Usage: amber new [NAME] [options]"
      option_parser.separator ""
      option_parser.separator "NAME is a name, a path, or . for the current folder. A folder that already"
      option_parser.separator "holds anything besides .git is refused, also with -y, and stays as it is."
      option_parser.separator ""
      option_parser.separator "App types:"
      option_parser.separator "  web     Web application with HTTP server, Grant ORM, SQLite, routes, and views (default)"
      option_parser.separator "  native  Preview: cross-platform native app (macOS, iOS, Android)"
      option_parser.separator "          Uses Asset Pipeline UI, FSDD process managers,"
      option_parser.separator "          crystal-audio, and platform build scripts."
      option_parser.separator "  game    Co-op browser game on the Amber Game Kit: Crystal rules in"
      option_parser.separator "          WebAssembly, an Amber V2 relay, invites, device saves,"
      option_parser.separator "          a performance budget and a 3-minute playtest."
      option_parser.separator ""
      option_parser.separator "Git:"
      option_parser.separator "  By default a new app gets its own Git repository when Git is installed,"
      option_parser.separator "  unless a repository above it tracks the app's shard.yml or would let you"
      option_parser.separator "  add it. Nothing is committed. When Git fails, a warning says what to run,"
      option_parser.separator "  unless --skip-git is given."
      option_parser.separator ""
      option_parser.separator "Examples:"
      option_parser.separator "  amber new my_app"
      option_parser.separator "  amber new my_app -d mysql -t ecr"
      option_parser.separator "  amber new my_shop --tls"
      option_parser.separator "  amber new my_native_app --type native"
      option_parser.separator "  amber new my_game --type game"
      option_parser.separator "  amber new . -d sqlite"
    end

    def validate_arguments
      if remaining_arguments.empty?
        error "Project name is required"
        puts option_parser
        exit(1)
      end
      @application_name = remaining_arguments[0]
    end

    def execute
      if application_name == "."
        project_name = File.basename(Dir.current)
        full_path_name = Dir.current
      else
        project_name = File.basename(application_name)
        full_path_name = File.expand_path(application_name, Dir.current)
      end

      refuse_an_unusable_name(full_path_name, project_name)
      if problem = Generators::NewAppFolder.problem_at(full_path_name)
        refuse(problem)
      end

      if app_type == "native"
        execute_native(full_path_name, project_name)
      elsif app_type == "game"
        execute_game(full_path_name, project_name)
      else
        execute_web(full_path_name, project_name)
      end
    end

    private def execute_native(full_path_name : String, project_name : String)
      info "Creating new Amber V2 native application: #{project_name}"
      warning "Native application generation is a preview surface in this release candidate."
      info "Type: native (cross-platform: macOS, iOS, Android)"
      info "Location: #{full_path_name}"

      generator = AmberCLI::Generators::NativeApp.new(full_path_name, project_name)
      generator.generate

      info "Created native project structure"
      info "Native manifest: config/native.yml"
      info "Generator-owned Apple shell files: mobile/apple/generated/"

      set_up_agents_and_git(full_path_name)

      success "Successfully created #{project_name}!"
      puts ""
      info "To get started:"
      info "  cd #{application_name}" unless application_name == "."
      info "  make setup          # Install shards and verify shard.lock pins"
      info "  make macos          # Build bin/#{project_name} for macOS"
      info "  make run            # Build and open the app window"
      info "  make spec           # Run Crystal specs"
      puts ""
      info "Cross-platform builds:"
      info "  ./mobile/ios/build_crystal_lib.sh simulator    # iOS"
      info "  ./mobile/android/build_crystal_lib.sh          # Android"
      puts ""
      info "Test suite:"
      info "  ./mobile/run_all_tests.sh          # L1 + L2 tests"
      info "  ./mobile/run_all_tests.sh --e2e    # Full E2E tests"
      show_doctor_summary(full_path_name)
    end

    # The options given that only a web app uses, as typed, so `--type game`
    # can say it leaves them out.
    def list_of_options_the_game_ignores : Array(String)
      list_of_options = [] of String
      list_of_options << "-d #{database}" if @parsed_options.has_key?("database")
      list_of_options << "--tls" if @parsed_options.has_key?("tls")
      list_of_options << "--no-deps" if @parsed_options.has_key?("no_deps")
      list_of_options
    end

    # `amber new .` names the app after the current folder, so a refusal of that
    # name says how to give another one.
    private def with_folder_name_advice(message : String) : String
      return message unless application_name == "."

      "#{message} `amber new .` takes the app's name from this folder; to choose the name, " \
      "run `amber new <name>` from the parent folder."
    end

    # Refuses, before anything is written, a web or native app name outside
    # `Generators::ApplicationName`'s rule (a game checks its own, stricter
    # rule) and a path with whitespace in it.
    protected def refuse_an_unusable_name(full_path_name : String, project_name : String) : Nil
      unless app_type == "game"
        if problem = Generators::ApplicationName.problem_with(project_name)
          refuse(with_folder_name_advice(problem))
        end
      end

      if full_path_name =~ /\s+/
        refuse("Path and project name can't contain a space. Replace spaces with underscores or dashes: " \
               "#{full_path_name} should be #{full_path_name.gsub(/\s+/, "_")}")
      end
    end

    # Prints why the command cannot go on and exits 1.
    protected def refuse(message : String) : NoReturn
      error message
      exit(1)
    end

    private def execute_game(full_path_name : String, project_name : String)
      begin
        generator = AmberCLI::Generators::GameApp.new(full_path_name, project_name)
      rescue error : AmberCLI::Generators::GameApp::InvalidGameName
        refuse(with_folder_name_advice("#{error.message}."))
      rescue error : AmberCLI::Generators::GameApp::GenerationRefused
        refuse(error.message.to_s)
      end

      list_of_ignored_options = list_of_options_the_game_ignores
      unless list_of_ignored_options.empty?
        warning "--type game ignores #{list_of_ignored_options.join(", ")}: a game has no database or TLS " \
                "listener of its own, and tooling/first_run.rb installs its shards."
      end

      info "Creating new co-op browser game: #{generator.identity.snake_name}"
      info "Type: game (Amber Game Kit #{AmberCLI::Generators::GameApp::KIT_COMMIT[0, 7]})"
      info "Location: #{full_path_name}"
      generator.generate

      set_up_agents_and_git(full_path_name)

      success "Successfully created #{generator.identity.snake_name}!"
      puts ""
      info "To play it:"
      info "  cd #{application_name}" unless application_name == "."
      info "  /usr/bin/ruby tooling/first_run.rb   # install, build, start, print the link"
      puts ""
      info "README.md says how to install the pinned toolchain, play with a friend,"
      info "change the rules, page, relay messages and budget, and run the 3-minute playtest."
      show_doctor_summary(full_path_name)
    end

    private def execute_web(full_path_name : String, project_name : String)
      info "Creating new Amber V2 application: #{project_name}"
      info "Database: #{database}"
      info "Template: #{template}"
      info "Location: #{full_path_name}"

      create_project_structure(full_path_name, project_name)

      install_dependencies(full_path_name) unless should_skip_dependency_installation

      # Encrypt production.yml by default
      if File.exists?(File.join(full_path_name, "config", "environments", "production.yml"))
        cwd = Dir.current
        Dir.cd(full_path_name)
        # TODO: Call encrypt command when it's updated
        # AmberCLI::Core::CommandRegistry.execute_command("encrypt", ["production", "--noedit"])
        Dir.cd(cwd)
      end

      set_up_agents_and_git(full_path_name)

      success "Successfully created #{project_name}!"
      puts ""
      info "To get started:"
      NewCommand.list_of_getting_started_lines(application_name, should_skip_dependency_installation).each do |line|
        info line
      end
      show_doctor_summary(full_path_name)
    end

    # The commands `amber new` prints after "To get started:", ending with how
    # to make the production secret.
    def self.list_of_getting_started_lines(application_name : String, dependencies_skipped : Bool) : Array(String)
      list_of_lines = [] of String
      list_of_lines << "  cd #{application_name}" unless application_name == "."
      if dependencies_skipped
        list_of_lines << "  minecart install --strict-pinning"
        list_of_lines << "  minecart assistant init"
      end
      list_of_lines << "  minecart install --frozen  # For later installs"
      list_of_lines << "  crystal-alpha spec  # or crystal spec with Crystal 1.22.3 or later"
      list_of_lines << "  amber generate scaffold Pet name:string:required species:string:required"
      list_of_lines << "  amber database migrate"
      list_of_lines << "  amber watch"
      list_of_lines << "  # Choose -d pg or -d mysql when you need a server database."
      list_of_lines << "  # Before production, set AMBER_SERVER_SECRET_KEY_BASE to the output of: openssl rand -hex 32"
      list_of_lines
    end

    # Writes the agents' files, starts the repository, and asks Git about the agents'
    # settings once the app has its repository.
    private def set_up_agents_and_git(project_path : String) : Nil
      agent_setup = AmberCLI::Commands::SetupAgentCommand.new("setup:agent")
      if should_skip_agent_setup
        info "Skipped Claude Code and Codex setup (--skip-agent-setup)."
      else
        Dir.cd(project_path) { agent_setup.write_agent_files }
      end

      start_git_repository(project_path)
      return if should_skip_agent_setup

      Dir.cd(project_path) { agent_setup.list_of_ignore_rule_warnings }.each { |message| warning message }
    end

    private def start_git_repository(project_path : String) : Nil
      report = AmberCLI::Git::StartGitRepository.new(project_path, is_wanted: !should_skip_git?).perform
      if report.outcome.as_wished?
        info report.message
      else
        warning report.message
      end
      warning CODEX_WITHOUT_GIT unless report.has_a_git_folder? || should_skip_agent_setup
    end

    private def show_doctor_summary(project_path : String) : Nil
      Dir.cd(project_path) do
        info ""
        info "Amber doctor summary:"
        puts AmberCLI::Commands::CheckAmberAgentSetupCommand.new("doctor").perform
      end
    end

    # What `amber new` prints when it stops after it wrote files to *path*. A
    # `.git` there may be the person's own, so it stays.
    def self.stopped_message(problem : String, path : String) : String
      "#{problem}; the project files were kept. Once that is solved, delete everything in #{path} " \
      "except .git and run `amber new` again."
    end

    private def stop_and_keep_the_files(problem : String, path : String) : NoReturn
      error self.class.stopped_message(problem, path)
      exit(1)
    end

    private def install_dependencies(path : String)
      minecart = self.class.find_minecart_executable(->(command : String) { Process.find_executable(command) })
      unless minecart
        stop_and_keep_the_files("Minecart is required to create a checksum-verified Amber web app, and is not installed", path)
      end

      info "Installing dependencies with Minecart..."
      run_minecart(minecart, ["install", "--strict-pinning"], path)
      verify_minecart_lock(path)

      info "Installing Minecart assistant files..."
      run_minecart(minecart, ["assistant", "init"], path)
      unless File.exists?(File.join(path, ".claude", "CLAUDE.md"))
        stop_and_keep_the_files("Minecart assistant setup did not create .claude/CLAUDE.md", path)
      end
    rescue File::NotFoundError
      stop_and_keep_the_files("Minecart disappeared during project setup", path)
    end

    private def run_minecart(executable : String, list_of_arguments : Array(String), path : String)
      status = Process.run(
        executable,
        list_of_arguments,
        chdir: path,
        input: Process::Redirect::Inherit,
        output: Process::Redirect::Inherit,
        error: Process::Redirect::Inherit
      )
      return if status.success?

      stop_and_keep_the_files("Minecart #{list_of_arguments.join(" ")} failed", path)
    end

    private def verify_minecart_lock(path : String)
      lock_path = File.join(path, "shard.lock")
      unless File.exists?(lock_path)
        stop_and_keep_the_files("Minecart completed without shard.lock", path)
      end

      if problem = self.class.minecart_lock_problem(File.read(lock_path), database)
        stop_and_keep_the_files(problem, path)
      end
    end

    private LOCK_CHECKSUM_LINE = /^    checksum: (?:sha256-v2:[0-9a-f]{64}|git-tree:[0-9a-f]{40})$/

    # Describes what is wrong with the `shard.lock` of an application generated
    # for `database`, or returns nil when each dependency entry carries exactly
    # one checksum and every release in `list_of_pinned_releases_for(database)`
    # (Amber, Grant, Gemma, asset_pipeline, Beryl and Mica; crystal-mysql as well for
    # `mysql`) is locked at its version and commit with its `sha256-v2:`
    # checksum, or with its `git-tree:` checksum from a Minecart older than
    # 2025.11.25.9. A release that every dependency asks for by version only
    # (Beryl and Mica) is locked at its bare version, and its checksum is then
    # the entry's only pin.
    def self.minecart_lock_problem(lock : String, database : String) : String?
      entries = lock_entries(lock)
      if entries.empty? || entries.values.any? { |entry_lines| entry_lines.count { |line| LOCK_CHECKSUM_LINE.matches?(line) } != 1 }
        return "Minecart did not lock every dependency with exactly one checksum"
      end

      AmberCLI.list_of_pinned_releases_for(database).each do |release|
        if problem = pinned_release_problem(entries, release)
          return problem
        end
      end

      nil
    end

    private def self.pinned_release_problem(entries : Hash(String, Array(String)), release : PinnedRelease) : String?
      entry_lines = entries[release.shard_name]?
      return "Minecart did not lock #{release.display_name}" unless entry_lines

      locks_the_version = entry_lines.includes?(release.version_line_with_commit) ||
                          (release.shard_name != "gemma" && entry_lines.includes?(release.version_line_without_commit))
      return if locks_the_version && records_the_release_checksum?(entry_lines, release)

      "Minecart locked #{release.display_name} at a revision other than v#{release.version} " \
      "(commit #{release.commit}, checksum #{release.checksum})"
    end

    # A Windows checkout can rewrite line endings and has no executable bit, so it
    # hashes differently from the release. There the version line is the pin, and
    # the entry still has to carry exactly one checksum. As in 07e176f, this
    # exception covers checkout bytes only. Gemma always needs its exact commit.
    private def self.records_the_release_checksum?(entry_lines : Array(String), release : PinnedRelease) : Bool
      {% if flag?(:win32) %}
        true
      {% else %}
        entry_lines.includes?("    checksum: #{release.checksum}") ||
          entry_lines.includes?("    checksum: git-tree:#{release.tree}")
      {% end %}
    end

    # Groups a `shard.lock` into its entries: each shard name maps to the
    # indented lines that follow it.
    private def self.lock_entries(lock : String) : Hash(String, Array(String))
      entries = {} of String => Array(String)
      current_entry_lines : Array(String)? = nil
      lock.each_line(chomp: true) do |line|
        if entry_name = line.match(/^  ([^\s:]+):$/).try(&.[1])
          current_entry_lines = entries[entry_name] = [] of String
        elsif line.starts_with?("    ")
          current_entry_lines.try(&.<<(line))
        else
          current_entry_lines = nil
        end
      end
      entries
    end

    private def create_project_structure(path : String, name : String)
      # Create V2 directory structure
      dirs = [
        # Config
        "config", "config/environments", "config/initializers",
        # Database
        "db", "db/migrations",
        # Authored assets and generated public output
        "app", "app/assets", "app/assets/stylesheets", "app/assets/javascript",
        "app/assets/images", "app/assets/fonts", "app/assets/files",
        "bin", "public", "public/assets",
        # Spec directories
        "spec", "spec/controllers", "spec/models", "spec/schemas",
        "spec/jobs", "spec/mailers", "spec/channels", "spec/requests",
        # Source directories
        "src", "src/controllers", "src/models",
        "src/views", "src/views/layouts", "src/views/home", "src/views/components",
        "src/pipes", "src/components",
        "src/schemas", "src/jobs", "src/mailers", "src/channels", "src/sockets",
      ]

      dirs.each do |dir|
        full_dir = File.join(path, dir)
        Dir.mkdir_p(full_dir) unless Dir.exists?(full_dir)
      end

      # Create all project files
      create_shard_yml(path, name)
      create_amber_yml(path, name)
      create_readme(path, name)
      create_gitignore(path)
      create_minecart_policy(path)
      create_main_file(path, name)
      create_config_files(path, name)
      create_assets_config(path)
      create_routes_file(path, name)
      create_environment_files(path, name)
      create_home_controller(path, name)
      create_application_controller(path)
      create_compression_pipe(path)
      create_layout_components(path)
      create_views(path, name)
      create_spec_helper(path, name)
      create_home_controller_spec(path)
      create_route_table_spec(path)
      create_seeds_file(path)
      create_keep_files(path)
      create_public_files(path)

      build_assets(path)

      info "Created project structure"
    end

    private def create_shard_yml(path : String, name : String)
      shard_content = <<-SHARD
name: #{yaml_scalar(name)}
version: 0.1.0

authors:
  - Your Name <your.email@example.com>

crystal: ">= 1.22.3, < 2.0"

license: UNLICENSED

targets:
  #{yaml_scalar(name)}:
    main: #{yaml_scalar("src/#{name}.cr")}

dependencies:
  amber:
    github: amberframework/amber
    commit: #{AmberRelease::COMMIT} # v#{AmberRelease::VERSION}
  grant:
    github: crimson-knight/grant
    commit: #{GrantRelease::COMMIT} # v#{GrantRelease::VERSION}
  gemma:
    github: crimson-knight/gemma
    commit: #{GemmaRelease::COMMIT} # v#{GemmaRelease::VERSION}
  asset_pipeline:
    github: amberframework/asset_pipeline
    commit: #{AssetPipelineRelease::COMMIT} # v#{AssetPipelineRelease::VERSION}
#{database_shard_dependency}
SHARD

      write_text(File.join(path, "shard.yml"), shard_content)
    end

    private def create_amber_yml(path : String, name : String)
      amber_content = <<-AMBER
app: #{yaml_scalar(name)}
type: web
author: Your Name
email: your.email@example.com
database: #{database}
language: crystal
model: grant
template: ecr
AMBER

      write_text(File.join(path, ".amber.yml"), amber_content)
    end

    private def create_readme(path : String, name : String)
      readme_content = <<-README
# #{name}

An ECR web application generated by Amber CLI for the Amber V2 release candidate `#{AmberRelease::VERSION}`
with Grant `#{GrantRelease::VERSION}`.

Add a photo:file field to a scaffold to store a Gemma attachment under uploads/
and serve it through the record’s controller.

## Run it

```bash
minecart install --frozen
amber assets build
amber assets check
crystal-alpha spec  # or crystal spec with Crystal 1.22.3 or later
amber generate scaffold Pet name:string:required species:string:required adopted:bool
amber database migrate
amber watch
```

`amber new` uses Minecart to write a `shard.lock` with `sha256-v2:` checksums and
install `.claude/` assistant files. It also starts a Git repository when Git is
installed, unless a repository above the app tracks its `shard.yml` or would let you
add it, or `--skip-git` is given. The first commit is yours. Commit the lock and
`.minecart-policy.yml`.
For later installs, use `minecart install --frozen`. If the project was created
with `--no-deps`, first run `minecart install --strict-pinning` and
`minecart assistant init`, then commit the lock.

Minecart also installs each dependency's assistant guides under `.claude/skills/`.

Open <http://127.0.0.1:3000> for the starter page or
<http://127.0.0.1:3000/pets/new> after generating the example scaffold.

Write CSS in `app/assets/stylesheets/`, browser modules in
`app/assets/javascript/`, images in `app/assets/images/`, fonts in
`app/assets/fonts/`, and other downloads in `app/assets/files/`. The asset build
fingerprints those sources into the generated, gitignored `public/assets/`
directory and writes `public/assets/manifest.json`. Edit the `app/assets/`
sources, never the compiled copies. `amber watch` rebuilds assets before it
recompiles the application.

The scaffold writes its Grant model to `src/models/pet.cr`, request schema to
`src/schemas/pet_schema.cr`, controller to `src/controllers/pet_controller.cr`,
ECR views to `src/views/pet/`, SQL migration to `db/migrations/`, specs to
`spec/`, and resource route to `config/routes.cr`.

This application uses #{database} through `config/database.cr`. SQLite is the
zero-setup default; generate the app with `-d pg` or `-d mysql` to select a
server database. Set `DATABASE_URL` to override the environment YAML URL.

## Production configuration

The server needs a secret to sign login cookies. Make one once:

```bash
openssl rand -hex 32
```

Set the result as `AMBER_SERVER_SECRET_KEY_BASE` before the first production
start, the same value for every process and host of this app. Keep it out of
version control. Amber reads the secret from that exact name. See the
[Amber V2 guide](https://github.com/amberframework/amber/blob/v2.0.0-beta.26.1/docs/release-candidate-1/first-app.md).

## What is on by default

This application starts tuned. Each setting below is on from the first run, and
each one says where to change it.

The connection pool holds 4 connections. It is set in `config/database.cr` through
Grant's connection registry; set `DB_POOL_SIZE` to change it.

#{production_database_note(name)}

Public read pages run through the `lean_read` pipeline in `config/routes.cr`, with
only the error and security-header pipes. Forms and anything else that needs a
session stay on the `web` pipeline, with the session, flash and CSRF pipes. To
give a page a session, move its route to `routes :web`.

The garbage collector starts with a #{GC_INITIAL_HEAP_MIB} MiB heap (`server.gc_initial_heap_mib`
in `config/environments/*.yml`, or `AMBER_SERVER_GC_INITIAL_HEAP_MIB`), so a busy server
does not collect over and over while its heap grows. 0 keeps the collector's own size.
A larger value trades memory for less collector work: at 16 MiB the app peaks near
24 MiB under load instead of 16 MiB, and JSON and form posts use less CPU per request.
`server.gc_free_space_divisor` stays at #{GC_FREE_SPACE_DIVISOR}, the collector's own pace: 1 collects
less often for 12 to 25 MiB more memory, which this app keeps for connections instead.

The server fits the smallest droplet (1 vCPU, 512 MB) as generated. It holds at most
#{MAX_CONNECTIONS} connections at once (`server.max_connections`, or `AMBER_SERVER_MAX_CONNECTIONS`):
an idle TLS connection costs about 61 KiB, and past about 4,000 of them a 512 MB host
runs out of memory. Further clients wait in a listen backlog of #{LISTEN_BACKLOG}
(`server.listen_backlog`) until a connection closes, and the server raises its open
file limit to fit. Slow and idle clients give their slot back, over HTTP and HTTPS
alike. Each connection has one wall-clock deadline at a time, and the server closes
any connection past it, checking about every 250 ms; sending a byte at a time does
not stretch it:
- each request head must arrive whole within #{REQUEST_HEAD_TIMEOUT_SECONDS} seconds (`server.request_head_timeout_seconds`),
  from the start of the connection (its TLS handshake included) or from the first
  byte of a later request;
- each request body must arrive whole within #{REQUEST_BODY_TIMEOUT_SECONDS} seconds of its head (`server.request_body_timeout_seconds`);
- each response must keep moving: the client has #{WRITE_TIMEOUT_SECONDS} seconds from the first write to accept
  64 KiB, and another #{WRITE_TIMEOUT_SECONDS} seconds for each 64 KiB after that (`server.write_timeout_seconds`),
  so a large download or a stream goes on for as long as it moves, and a client that
  stops reading is closed;
- a keep-alive connection may wait #{KEEP_ALIVE_TIMEOUT_SECONDS} seconds for its next request (`server.keep_alive_timeout_seconds`).

The app's own work on a request has no deadline, and a WebSocket keeps its connection
past all four. The server logs these settings when it starts. Raise `max_connections`
on a bigger host; 0 removes the limit.
#{tls_readme_note}
Production writes no per-request log line. The edge proxy keeps access logs. The
`Amber::Pipe::Logger` lines in `config/routes.cr` show where to turn it back on.

Whole pages come from memory. A scaffold's `index` and `show` actions answer through
`Components::Cache.page_cache`, and its write actions clear exactly the pages they
changed. The first request for a page stores it; the second stores a gzip copy and
an ETag, and later requests are answered from those bytes with a `304` when the
browser already has the page. `config/initializers/page_cache.cr` sets the memory
limit, 32 MiB unless `PAGE_CACHE_MB` says otherwise.

The page cache lives inside one process, so a write clears it at once. Keep
`server.process_count` at 1, its default, or a write in one process leaves the
other processes showing the old page.

Pages in the page cache are the same for every visitor, so per-visitor content
stays out of them. To mark a page per-visitor, move its route to `routes :web` and
replace its `answer` block with a plain `render`; nothing is stored for it then.

Layout pieces with no runtime state, such as `SiteHeader` and `SiteFooter` in
`src/components/`, are `Components::StatelessView` structs. They are rendered once
at boot, before the server accepts traffic, and the boot log reports how many.

HTML on the `web` pipeline and static files are gzipped for clients that accept it
by `CompressedResponsePipe` in `src/pipes/`. Remove its `plug` line from a pipeline
in `config/routes.cr` to turn that off. Fingerprinted files under `/assets` are sent
with `Cache-Control: public, max-age=31536000, immutable`; other static files use
the `static.headers` setting in `config/environments/`.
README

      write_text(File.join(path, "README.md"), readme_content)
    end

    private def create_gitignore(path : String)
      gitignore_content = <<-GITIGNORE
# Crystal
/docs/
/lib/
/bin/
/.shards/
*.dwarf

# OS files
.DS_Store
Thumbs.db

# Editor files
*.swp
*.swo
*~
.idea/
.vscode/

# Local secrets
.env
.encryption_key
/config/environments/*.local.yml

# Dependencies
/node_modules/

# Build artifacts
/tmp/
/public/assets/
/uploads/

# SQLite databases (WAL mode also writes -wal and -shm files, a migration leaves a lock file)
*.db
*.db-wal
*.db-shm
*.db.grant-lock-*
GITIGNORE

      write_text(File.join(path, ".gitignore"), gitignore_content)
    end

    private def create_minecart_policy(path : String)
      policy_content = <<-POLICY
version: 1
rules:
  dependencies:
    require_exact: true
POLICY

      write_text(File.join(path, ".minecart-policy.yml"), policy_content)
    end

    private def create_main_file(path : String, name : String)
      main_content = <<-'MAIN'
require "../config/*"
require "./pipes/**"
require "./components/**"
# Glob requires load files in name order, so a controller named Account or
# Address would load before the class it inherits from. Load it first.
require "./controllers/application_controller"
require "./controllers/**"
require "./models/**"
require "./schemas/**"
require "./jobs/**"
require "./mailers/**"
require "./channels/**"
require "./sockets/**"

# Every Log source logs at logging.severity from config/environments/<env>.yml
# (or AMBER_LOGGING_SEVERITY): debug in development, info in production.
Amber.settings.logging.apply_severity_to_log

# Stateless views render once here, before the server accepts traffic.
warm_report = Components::StatelessView.warm_all
Log.for("boot").info do
  "warmed #{warm_report.list_of_warmed_view_names.size} stateless views (#{warm_report.held_bytes} bytes, #{warm_report.list_of_failed_view_names.size} failed)"
end

FormUploads.start_cleanup if Amber::Cluster.master?
Amber::Server.start
MAIN

      write_text(File.join(path, "src/#{name}.cr"), main_content)
    end

    private def create_config_files(path : String, name : String)
      app_config = <<-CONFIG
require "amber"
#{tls_require}

# Initializers load here, before config/database.cr and config/routes.cr:
# `require "../config/*"` reaches this file first.
require "./initializers/*"
require "./assets"
CONFIG

      write_text(File.join(path, "config/application.cr"), app_config)

      database_config = <<-CONFIG
require "amber"
require "grant"
require "grant/adapter/#{database_adapter_require}"
#{database_engine_note}
# One app process gains nothing from a large pool, and each connection costs
# memory on the database server. DB_POOL_SIZE changes it.
connections_in_pool = (ENV["DB_POOL_SIZE"]? || "4").to_i

#{connection_url_source}Grant::ConnectionRegistry.establish_connection(
  database: "primary",
  adapter: Grant::Adapter::#{database_adapter_class},
  url: connection_url,
  pool_size: connections_in_pool,
  initial_pool_size: connections_in_pool,
  max_idle_pool_size: connections_in_pool
)
CONFIG

      write_text(File.join(path, "config/database.cr"), database_config)

      write_text(File.join(path, "config/initializers/gemma.cr"), {{ read_file("#{__DIR__}/../templates/app/config/initializers/gemma.cr.ecr") }})

      page_cache_config = <<-CONFIG
require "asset_pipeline/components/base/stateless_view"
require "asset_pipeline/components/cache/configuration"

# Whole pages, their gzip copies and ETags live in this process's memory, up to this
# many bytes; the least recently used pages leave first. PAGE_CACHE_MB changes it.
Components::Cache.configure do |config|
  config.use_memory_cache((ENV["PAGE_CACHE_MB"]? || "32").to_i64 * 1_048_576)
end
CONFIG

      write_text(File.join(path, "config/initializers/page_cache.cr"), page_cache_config)
    end

    # TLS is opt-in in Amber: only an app made with `--tls` requires `amber/tls`,
    # which serves TLS 1.3 on Beryl. Every other app gets a comment that says
    # how to add it.
    private def tls_require : String
      if should_serve_tls
        <<-TLS
        # This app serves HTTPS itself (server.ssl) and may send mail over SMTP
        # TLS; amber/tls adds both. TLS 1.3 is required: clients and mail servers
        # that cannot speak TLS 1.3 are refused. It runs on Beryl, Amber's own
        # TLS, and links no OpenSSL.
        require "amber/tls"
        TLS
      else
        <<-TLS
        # TLS is opt-in. An app that serves HTTPS itself (server.ssl) or sends mail
        # over SMTP TLS adds `require "amber/tls"` here. Amber's TLS is TLS 1.3
        # only.
        TLS
      end
    end

    private def create_assets_config(path : String)
      assets_config = <<-CONFIG
Amber::Assets.configure(manifest_path: "public/assets/manifest.json")
CONFIG

      write_text(File.join(path, "config/assets.cr"), assets_config)
    end

    private def create_compression_pipe(path : String)
      pipe_content = <<-PIPE
# Gzips a pipeline's responses for clients that accept it. Amber::Pipe::Compression compresses
# with Mica's DEFLATE, in Crystal, so it works in a build made with -Dwithout_zlib, answers a
# range request uncompressed, and adds `Vary: Accept-Encoding`.
class CompressedResponsePipe < Amber::Pipe::Compression
end
PIPE

      write_text(File.join(path, "src/pipes/compressed_response_pipe.cr"), pipe_content)
    end

    private def create_application_controller(path : String)
      controller_content = <<-CONTROLLER
class ApplicationController < Amber::Controller::Base
  LAYOUT = "application.#{template}"

  # Add shared before_action filters, helpers, etc.
  # All controllers inherit from this class.
  #
  # An action returns String | Int32 | Nil: the body from `render` or `respond_with`,
  # the status from `redirect_to` or `halt!`, or nil after the page cache has answered.
end
CONTROLLER

      write_text(File.join(path, "src/controllers/application_controller.cr"), controller_content)
    end

    private def create_routes_file(path : String, name : String)
      routes_content = <<-ROUTES
Amber::Server.configure do
  # Public read pages: no session, no flash, no CSRF token, nothing per visitor.
  pipeline :lean_read do
    plug Amber::Pipe::Error.new
    plug Amber::Pipe::SecurityHeaders.new
  end

  # Forms and anything else that needs a session.
  pipeline :web do
    plug CompressedResponsePipe.new
    plug Amber::Pipe::Error.new
    plug Amber::Pipe::SecurityHeaders.new
    plug Amber::Pipe::Logger.new unless Amber.env.production? # the edge proxy keeps production access logs
    plug Amber::Pipe::Session.new
    plug Amber::Pipe::Flash.new
    plug Amber::Pipe::CSRF.new
  end

  pipeline :static do
    plug CompressedResponsePipe.new
    plug Amber::Pipe::Error.new
    plug Amber::Pipe::SecurityHeaders.new
    plug Amber::Pipe::Static.new("./public")
  end

  pipeline :api do
    plug Amber::Pipe::Error.new
    plug Amber::Pipe::SecurityHeaders.new
    plug Amber::Pipe::Logger.new unless Amber.env.production?
  end

  routes :lean_read do
    get "/", HomeController, :index
  end

  routes :web do
  end

  # API routes must stay above the static block, whose wildcard GET route
  # would otherwise answer /api/... requests.
  # routes :api do
  # end

  routes :static do
    get "/*", Amber::Controller::Static, :index
  end
end
ROUTES

      write_text(File.join(path, "config/routes.cr"), routes_content)
    end

    private def create_environment_files(path : String, name : String)
      database_urls = case database
                      when "mysql"
                        {"mysql://localhost:3306/#{name}_development", "mysql://localhost:3306/#{name}_test"}
                      when "sqlite"
                        {"sqlite3:./db/#{name}_development.db", "sqlite3:./db/#{name}_test.db"}
                      else
                        {"postgres://localhost:5432/#{name}_development", "postgres://localhost:5432/#{name}_test"}
                      end

      dev_config = environment_config(name, database_urls[0], "debug")
      test_config = environment_config(name, database_urls[1], "warn")
      prod_config = environment_config(name, production_database_url(name), "info", host: "0.0.0.0", secret: "")

      write_text(File.join(path, "config/environments/development.yml"), dev_config)
      write_text(File.join(path, "config/environments/test.yml"), test_config)
      write_text(File.join(path, "config/environments/production.yml"), prod_config)
    end

    private def environment_config(name : String, database_url : String, severity : String,
                                   host : String = "127.0.0.1",
                                   secret : String = Random::Secure.hex(32)) : String
      <<-YML
name: #{yaml_scalar(name)}

server:
  host: #{yaml_scalar(host)}
  port: 3000
#{secret_key_base_setting(secret)}
  # The garbage collector starts with this much heap (MiB), so a busy server does not
  # collect over and over while its heap grows. 0 keeps the collector's own few hundred KiB.
  gc_initial_heap_mib: #{GC_INITIAL_HEAP_MIB}
  # How often the collector runs: 0 keeps its own divisor (3). 1 collects about 60% less
  # often for 12 to 25 MiB more memory; a web app keeps that memory for connections.
  gc_free_space_divisor: #{GC_FREE_SPACE_DIVISOR}
  # Connections the kernel queues before the server accepts them (Crystal's own is 128).
  listen_backlog: #{LISTEN_BACKLOG}
  # The most connections this process holds open; the rest wait in the backlog. Sized for
  # a 1 vCPU, 512 MB host serving TLS (about 61 KiB per idle connection). Raise it on a
  # bigger host; 0 removes the limit.
  max_connections: #{MAX_CONNECTIONS}
  # Wall-clock deadlines in seconds, so slow and idle clients give their slot back; the
  # server closes a connection past its deadline, over HTTP and HTTPS alike. The app's own
  # work on a request has none, and a WebSocket keeps its connection past all four.
  # Each request head must arrive whole within this, from the start of the connection
  # or from the first byte of a later request.
  request_head_timeout_seconds: #{REQUEST_HEAD_TIMEOUT_SECONDS}
  # Each request body must arrive whole within this, from the end of its head.
  request_body_timeout_seconds: #{REQUEST_BODY_TIMEOUT_SECONDS}
  # Each response must keep moving: the client has this long from the first write to
  # accept 64 KiB, and this long again for each 64 KiB after that.
  write_timeout_seconds: #{WRITE_TIMEOUT_SECONDS}
  # A keep-alive connection may wait this long for its next request. Behind a proxy
  # that pools upstream connections, keep it above the proxy's upstream idle timeout.
  # Cloudflare proxying straight to this app holds idle connections 900 s: set 905 or
  # more. Behind Cloudflare and Caddy, the app faces Caddy's 2 minutes, so 150 is safe.
  keep_alive_timeout_seconds: #{KEEP_ALIVE_TIMEOUT_SECONDS}
#{ssl_settings}
database:
  url: #{yaml_scalar(database_url)}

session:
  key: #{yaml_scalar("#{name}.session")}
  # signed_cookie and encrypted_cookie keep the session in the visitor's cookie
  # (4,096 bytes at most) and nothing on the server; the visitor can read, but not
  # change, a signed_cookie session. adapter and redis keep it on the server through
  # `adapter`, so signing out also ends every copy of the visitor's cookie.
  store: "signed_cookie"
  # memory, or an adapter the app registers with Amber::Adapters::AdapterFactory.
  # The memory adapter keeps at most session.max_memory_sessions (10,000 by default)
  # and drops the session used longest ago.
  adapter: "memory"
  # Seconds a session lasts after its last change (two weeks). 0 makes the cookie end
  # when the browser closes; a server-side session with 0 never expires.
  expires: 1209600

static:
  # Fingerprinted files under /assets get `public, max-age=31536000, immutable` from
  # Amber::Pipe::Static. This value applies to every other file in public/.
  headers:
    Cache-Control: "no-cache"

logging:
  severity: #{yaml_scalar(severity)}
  colorize: true
YML
    end

    # The `server.secret_key_base` line. Production ships without a secret, so a
    # comment above its line says where the secret comes from.
    private def secret_key_base_setting(secret : String) : String
      setting = "  secret_key_base: #{yaml_scalar(secret)}"
      return setting unless secret.empty?

      "  # Signs login cookies. Run `openssl rand -hex 32` once and set the result as\n" \
      "  # AMBER_SERVER_SECRET_KEY_BASE, the same value for every process and host.\n" \
      "#{setting}"
    end

    # The `server.ssl` block of an app made with `--tls`: TLS 1.3 preferences tuned for
    # a small server, ending in a blank line. An app without `--tls` gets only the
    # blank line.
    private def ssl_settings : String
      return "" unless should_serve_tls

      <<-YML
        ssl:
          # The HTTPS listener runs when AMBER_SERVER_SSL_KEY_FILE and
          # AMBER_SERVER_SSL_CERT_FILE name a PEM key and certificate chain.
          # AES-128-GCM and X25519 first cost the least CPU per record and per handshake.
          cipher_suites: [#{TLS_CIPHER_SUITES.map(&.inspect).join(", ")}]
          key_exchange_groups: [#{TLS_KEY_EXCHANGE_GROUPS.map(&.inspect).join(", ")}]
          # One ticket lets a returning client resume without a full handshake.
          session_ticket_count: #{TLS_SESSION_TICKET_COUNT}

      YML
    end

    # What the README says about `server.ssl` in an app made with `--tls`.
    private def tls_readme_note : String
      return "" unless should_serve_tls

      <<-NOTE

      This app serves HTTPS itself, TLS 1.3 only, when `AMBER_SERVER_SSL_KEY_FILE` and
      `AMBER_SERVER_SSL_CERT_FILE` name a PEM key and certificate chain. `server.ssl` in
      `config/environments/*.yml` prefers AES-128-GCM and X25519, the cheapest cipher and
      key exchange, and sends one session ticket per full handshake.

      NOTE
    end

    private def create_home_controller(path : String, name : String)
      home_controller = <<-CONTROLLER
class HomeController < ApplicationController
  # The page is the same for every visitor, so it comes from the page cache.
  def index : String | Int32 | Nil
    Components::Cache.page_cache.answer(context, "home") do
      render("index.#{template}")
    end
  end
end
CONTROLLER

      write_text(File.join(path, "src/controllers/home_controller.cr"), home_controller)
    end

    private def create_views(path : String, name : String)
      layout_content = <<-LAYOUT
<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>#{name}</title>
  <%= favicon_tag("images/favicon.svg") %>
  <%= stylesheet_link_tag("stylesheets/app.css") %>
</head>
<body>
  <%= SiteHeader.new.cached_html %>
  <%= content %>
  <%= SiteFooter.new.cached_html %>
  <%= javascript_importmap_tag({"app" => "javascript/app.js"}, preload: ["javascript/app.js"]) %>
  <script type="module">import "app";</script>
</body>
</html>
LAYOUT
      write_text(File.join(path, "src/views/layouts/application.ecr"), layout_content)

      index_content = <<-VIEW
<div class="amber-starter">
  <main class="starter-main">
    <section class="starter-hero" aria-labelledby="starter-title">
      <p class="starter-eyebrow">Amber V2 · Web application</p>
      <h1 id="starter-title">Your new idea<br><em>starts here.</em></h1>
      <p class="starter-intro"><strong><%= Amber.settings.name %></strong> is running. Your first route, view, and locally served CSS and JavaScript are ready to shape.</p>
      <div class="starter-proof" aria-label="Application status">
        <span><b>◆</b> Server rendered</span>
        <span><b>◇</b> Crystal powered</span>
        <span><b>✓</b> Ready to customize</span>
      </div>
    </section>

    <section class="starter-next" aria-labelledby="starter-next-title">
      <div class="starter-section-heading">
        <p>First edits</p>
        <h2 id="starter-next-title">Make it yours.</h2>
      </div>
      <ol class="starter-steps">
        <li><span>01</span><div><strong>Edit the page</strong><code>src/views/home/index.ecr</code></div></li>
        <li><span>02</span><div><strong>Add a route</strong><code>config/routes.cr</code></div></li>
        <li><span>03</span><div><strong>Generate a controller</strong><code>amber generate controller Posts</code></div></li>
      </ol>
    </section>
  </main>
</div>
VIEW
      write_text(File.join(path, "src/views/home/index.ecr"), index_content)
    end

    private def create_layout_components(path : String)
      header_component = <<-COMPONENT
# The site header. It reads only build-time settings, so it renders once at boot.
struct SiteHeader < Components::StatelessView
  include Amber::Controller::Helpers::AssetHelpers

  ECR.def_to_s "src/views/components/site_header.ecr"
end
COMPONENT
      write_text(File.join(path, "src/components/site_header.cr"), header_component)

      footer_component = <<-COMPONENT
# The site footer. It has no runtime state, so it renders once at boot.
struct SiteFooter < Components::StatelessView
  ECR.def_to_s "src/views/components/site_footer.ecr"
end
COMPONENT
      write_text(File.join(path, "src/components/site_footer.cr"), footer_component)

      header_view = <<-VIEW
<header class="starter-nav">
  <a class="starter-brand" href="/" aria-label="<%= escape_text(Amber.settings.name) %> home">
    <%= image_tag("images/amber-crystal.svg", class: "starter-crystal", alt: "") %>
    <span><%= escape_text(Amber.settings.name) %></span>
  </a>
  <span class="starter-status"><span aria-hidden="true"></span> Amber V2 release candidate</span>
</header>
VIEW
      write_text(File.join(path, "src/views/components/site_header.ecr"), header_view)

      footer_view = <<-VIEW
<footer class="starter-footer">
  <span>Generated by Amber CLI</span>
  <span>Built with Crystal</span>
</footer>
VIEW
      write_text(File.join(path, "src/views/components/site_footer.ecr"), footer_view)
    end

    private def create_spec_helper(path : String, name : String)
      spec_helper = <<-SPEC
# Specs use the test database. This must run before config/ reads the
# environment, or specs write to the development database.
ENV["AMBER_ENV"] ||= "test"

require "spec"
require "../config/*"
require "../src/pipes/**"
require "../src/components/**"
# Glob requires load files in name order, so a controller named Account or
# Address would load before the class it inherits from. Load it first.
require "../src/controllers/application_controller"
require "../src/controllers/**"
require "../src/models/**"
require "../src/schemas/**"
require "../src/jobs/**"
require "../src/mailers/**"
require "../src/channels/**"
require "../src/sockets/**"

# Amber Testing Framework
require "amber/testing/testing"

# Include test helpers globally
include Amber::Testing::RequestHelpers
include Amber::Testing::Assertions
SPEC

      write_text(File.join(path, "spec/spec_helper.cr"), spec_helper)
    end

    private def create_home_controller_spec(path : String)
      spec_content = <<-SPEC
require "../spec_helper"

describe HomeController do
  describe "GET /" do
    it "responds successfully" do
      response = get("/")
      assert_response_success(response)
    end
  end
end
SPEC

      write_text(File.join(path, "spec/controllers/home_controller_spec.cr"), spec_content)
    end

    # The CI gate `amber routes --check` also runs, as a spec in the new
    # app: it fails when a route is a duplicate, is shadowed by earlier
    # routes, or never matches. It is pending on an Amber without the audit.
    def self.route_table_spec_content : String
      <<-SPEC
require "./spec_helper"

# Every route here can be reached: none repeats an earlier route, none is
# hidden behind an earlier route that matches all its requests, and none was
# dropped from the router's tree. `amber routes --check` prints the details.
describe "Route table" do
  {% if Amber::Router.has_constant?("RouteAudit") %}
    it "has no duplicate, shadowed or dropped routes" do
      report = Amber::Router::RouteAudit::AuditRouteTable.new(Amber::Server.router).perform
      report.list_of_findings.select(&.error?).map(&.to_s).should eq [] of String
    end
  {% else %}
    pending "has no duplicate, shadowed or dropped routes (needs Amber 2.0.0-beta.18 or later)" do
    end
  {% end %}
end
SPEC
    end

    private def create_route_table_spec(path : String)
      write_text(File.join(path, "spec/route_table_spec.cr"), NewCommand.route_table_spec_content)
    end

    private def create_seeds_file(path : String)
      seeds_content = <<-SEEDS
require "../config/*"
require "../src/pipes/**"
require "../src/components/**"
# Glob requires load files in name order, so a controller named Account or
# Address would load before the class it inherits from. Load it first.
require "../src/controllers/application_controller"
require "../src/controllers/**"
require "../src/models/**"
require "../src/schemas/**"
require "../src/jobs/**"
require "../src/mailers/**"
require "../src/channels/**"
require "../src/sockets/**"

# Database seed file
#
# Use this file to populate your database with initial data.
#
# Example:
#   User.create(name: "Admin", email: "admin@example.com")
#
# Run seeds with:
#   amber database seed

puts "Seeding database..."

# Add your seed data here

puts "Done!"
SEEDS

      write_text(File.join(path, "db/seeds.cr"), seeds_content)
    end

    private def create_keep_files(path : String)
      keep_dirs = [
        "config/initializers",
        "spec/models", "spec/schemas", "spec/jobs",
        "spec/mailers", "spec/channels", "spec/requests",
        "src/models", "src/schemas", "src/jobs",
        "src/mailers", "src/channels", "src/sockets",
      ]

      keep_dirs.each do |dir|
        keep_file = File.join(path, dir, ".keep")
        File.write(keep_file, "") unless File.exists?(keep_file)
      end
    end

    private def create_public_files(path : String)
      # CSS
      css_content = <<-CSS
/* Amber V2 starter styles */

:root {
  color-scheme: light;
  --amber-paper: #fffaf2;
  --amber-paper-deep: #f7ead7;
  --amber-ink: #261913;
  --amber-muted: #745e52;
  --amber-line: #dec9b4;
  --amber-accent: #e96918;
  --amber-accent-deep: #a93d08;
  --amber-gold: #f3a348;
  --amber-green: #377a55;
  --amber-shadow: 0 22px 70px rgba(74, 42, 23, 0.13);
  font-family: ui-sans-serif, -apple-system, BlinkMacSystemFont, "Segoe UI", sans-serif;
  line-height: 1.5;
  color: var(--amber-ink);
  background: var(--amber-paper);
}

* {
  box-sizing: border-box;
}

html,
body {
  min-height: 100%;
  margin: 0;
}

body {
  color: var(--amber-ink);
  background: var(--amber-paper);
}

a {
  color: inherit;
}

.amber-starter {
  position: relative;
  min-height: calc(100vh - 146px);
  overflow: hidden;
  background:
    radial-gradient(circle at 78% 21%, rgba(243, 163, 72, 0.22), transparent 22rem),
    radial-gradient(circle at 12% 78%, rgba(233, 105, 24, 0.09), transparent 26rem),
    linear-gradient(145deg, #fffdf9 0%, var(--amber-paper) 48%, var(--amber-paper-deep) 100%);
}

.amber-starter::before,
.amber-starter::after {
  position: absolute;
  z-index: 0;
  content: "";
  pointer-events: none;
}

.amber-starter::before {
  top: 8rem;
  right: -13rem;
  width: 38rem;
  height: 38rem;
  border: 1px solid rgba(169, 61, 8, 0.12);
  border-radius: 50%;
}

.amber-starter::after {
  top: 15rem;
  right: 9%;
  width: 4.5rem;
  height: 6rem;
  opacity: 0.17;
  background: center / contain no-repeat url("../images/amber-crystal.svg");
  transform: rotate(14deg);
}

.starter-nav,
.starter-main,
.starter-footer {
  position: relative;
  z-index: 1;
  width: min(1120px, calc(100% - 40px));
  margin-inline: auto;
}

.starter-nav {
  display: flex;
  min-height: 78px;
  align-items: center;
  justify-content: space-between;
  border-bottom: 1px solid var(--amber-line);
}

.starter-brand {
  display: inline-flex;
  align-items: center;
  gap: 11px;
  font-family: ui-serif, Georgia, Cambria, "Times New Roman", serif;
  font-size: 1.06rem;
  font-weight: 800;
  text-decoration: none;
}

.starter-crystal {
  display: inline-block;
  width: 23px;
  height: 31px;
  flex: 0 0 auto;
  object-fit: contain;
  filter: drop-shadow(0 4px 6px rgba(169, 61, 8, 0.24));
}

.starter-status {
  display: inline-flex;
  align-items: center;
  gap: 7px;
  padding: 7px 11px;
  border: 1px solid var(--amber-line);
  border-radius: 999px;
  color: var(--amber-muted);
  background: rgba(255, 253, 249, 0.7);
  font-size: 0.7rem;
  font-weight: 800;
  letter-spacing: 0.08em;
  text-transform: uppercase;
}

.starter-status > span {
  width: 7px;
  height: 7px;
  border-radius: 50%;
  background: var(--amber-green);
  box-shadow: 0 0 0 4px rgba(55, 122, 85, 0.12);
}

.starter-main {
  display: grid;
  align-items: end;
  grid-template-columns: minmax(0, 1.12fr) minmax(320px, 0.88fr);
  gap: clamp(44px, 8vw, 112px);
  padding-block: clamp(80px, 11vw, 150px) clamp(88px, 12vw, 160px);
}

.starter-eyebrow,
.starter-section-heading p {
  margin: 0 0 17px;
  color: var(--amber-accent-deep);
  font-size: 0.72rem;
  font-weight: 850;
  letter-spacing: 0.15em;
  text-transform: uppercase;
}

.starter-eyebrow::before {
  display: inline-block;
  width: 30px;
  height: 1px;
  margin-right: 10px;
  background: currentColor;
  content: "";
  vertical-align: 0.28em;
}

.starter-hero h1,
.starter-section-heading h2 {
  margin: 0;
  font-family: ui-serif, Georgia, Cambria, "Times New Roman", serif;
  letter-spacing: -0.045em;
}

.starter-hero h1 {
  max-width: 760px;
  font-size: clamp(3.7rem, 8.4vw, 7.4rem);
  line-height: 0.84;
}

.starter-hero h1 em {
  color: var(--amber-accent);
  font-weight: 650;
}

.starter-intro {
  max-width: 620px;
  margin: 34px 0 0;
  color: var(--amber-muted);
  font-size: clamp(1rem, 1.7vw, 1.2rem);
}

.starter-intro strong {
  color: var(--amber-ink);
}

.starter-proof {
  display: flex;
  flex-wrap: wrap;
  gap: 9px;
  margin-top: 28px;
}

.starter-proof span {
  padding: 8px 11px;
  border: 1px solid var(--amber-line);
  border-radius: 999px;
  background: rgba(255, 253, 249, 0.76);
  color: var(--amber-muted);
  font-size: 0.72rem;
  font-weight: 750;
}

.starter-proof b {
  margin-right: 5px;
  color: var(--amber-accent);
}

.starter-next {
  padding: clamp(28px, 4vw, 44px);
  border: 1px solid var(--amber-line);
  border-radius: 22px;
  background: rgba(255, 253, 249, 0.78);
  box-shadow: var(--amber-shadow);
  backdrop-filter: blur(12px);
}

.starter-section-heading h2 {
  font-size: clamp(2rem, 4vw, 3.2rem);
  line-height: 0.98;
}

.starter-steps {
  display: grid;
  gap: 0;
  margin: 30px 0 0;
  padding: 0;
  list-style: none;
}

.starter-steps li {
  display: grid;
  align-items: start;
  grid-template-columns: 34px minmax(0, 1fr);
  gap: 15px;
  padding-block: 17px;
  border-top: 1px solid var(--amber-line);
}

.starter-steps li > span {
  color: var(--amber-accent-deep);
  font: 800 0.68rem/1.5 ui-monospace, SFMono-Regular, Consolas, monospace;
}

.starter-steps strong {
  display: block;
  margin-bottom: 6px;
  font-size: 0.88rem;
}

.starter-steps code {
  display: inline-block;
  max-width: 100%;
  overflow-wrap: anywhere;
  color: var(--amber-muted);
  font: 0.76rem/1.55 ui-monospace, SFMono-Regular, Consolas, monospace;
}

.starter-footer {
  display: flex;
  min-height: 68px;
  align-items: center;
  justify-content: space-between;
  border-top: 1px solid var(--amber-line);
  color: var(--amber-muted);
  font-size: 0.72rem;
}

@media (max-width: 780px) {
  .starter-main {
    grid-template-columns: 1fr;
    padding-block: 72px 92px;
  }

  .starter-hero h1 {
    font-size: clamp(3.5rem, 17vw, 5.5rem);
  }

  .starter-next {
    padding: 28px 24px;
  }
}

@media (max-width: 480px) {
  .starter-nav,
  .starter-main,
  .starter-footer {
    width: min(100% - 28px, 1120px);
  }

  .starter-status {
    padding: 6px 8px;
    font-size: 0.61rem;
  }

  .starter-hero h1 {
    font-size: 3.45rem;
  }

  .starter-footer {
    align-items: flex-start;
    flex-direction: column;
    justify-content: center;
    gap: 3px;
  }
}

.form-group {
  margin-bottom: 1em;
}

.form-group label {
  display: block;
  margin-bottom: 0.25em;
  font-weight: bold;
}

.form-group input,
.form-group textarea,
.form-group select {
  width: 100%;
  padding: 0.5em;
  border: 1px solid #ccc;
  border-radius: 3px;
  box-sizing: border-box;
}

table {
  width: 100%;
  border-collapse: collapse;
  margin: 1em 0;
}

th, td {
  padding: 0.75em;
  text-align: left;
  border-bottom: 1px solid #ddd;
}

th {
  background: #f4f4f4;
  font-weight: bold;
}

.flash {
  padding: 1em;
  margin-bottom: 1em;
  border-radius: 4px;
}

.flash-success {
  background: #d4edda;
  color: #155724;
  border: 1px solid #c3e6cb;
}

.flash-danger {
  background: #f8d7da;
  color: #721c24;
  border: 1px solid #f5c6cb;
}

.flash-info {
  background: #d1ecf1;
  color: #0c5460;
  border: 1px solid #bee5eb;
}
CSS

      write_text(File.join(path, "app/assets/stylesheets/app.css"), css_content)

      # JavaScript
      js_content = <<-JS
// Application JavaScript entry point.
// Add local modules under app/assets/javascript and map stable names in the ECR layout.
document.documentElement.dataset.javascript = "ready";
JS

      write_text(File.join(path, "app/assets/javascript/app.js"), js_content)

      logo_svg = <<-SVG
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 128" role="img" aria-labelledby="amber-crystal-title">
  <title id="amber-crystal-title">Amber crystal</title>
  <path fill="#f7a13b" d="M64 5 111 36 96 105 64 123 32 105 17 36Z"/>
  <path fill="#e96918" d="m64 5 15 48-15 70-32-18 11-52Z"/>
  <path fill="#ffca6e" d="m64 5 47 31-32 17Z"/>
  <path fill="#a93d08" d="m79 53 32-17-15 69-32 18Z"/>
</svg>
SVG
      write_text(File.join(path, "app/assets/images/amber-crystal.svg"), logo_svg)

      favicon_svg = <<-SVG
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 64 64">
  <path fill="#e96918" d="M32 3 56 19 48 53 32 62 16 53 8 19Z"/>
  <path fill="#ffbd5a" d="m32 3 8 24-8 35-16-9 6-26Z"/>
</svg>
SVG
      write_text(File.join(path, "app/assets/images/favicon.svg"), favicon_svg)

      # robots.txt
      robots_content = <<-ROBOTS
User-agent: *
Disallow:
ROBOTS

      write_text(File.join(path, "public/robots.txt"), robots_content)

      %w[app/assets/fonts app/assets/files].each do |directory|
        File.write(File.join(path, directory, ".gitkeep"), "")
      end
    end

    private def build_assets(path : String)
      manifest = AmberCLI::StaticAssets.build(path)
      info "Compiled #{manifest.assets.size} fingerprinted static assets"
    rescue ex : AssetPipeline::StaticAssets::Error
      stop_and_keep_the_files(ex.message || "Asset compilation failed", path)
    end

    # Writes a name, host, secret, URL or key through the YAML library, so it
    # reads back as the one value it was.
    private def yaml_scalar(value : String) : String
      Generators::YAMLScalar.quote(value)
    end

    private def write_text(path : String, content : String)
      File.write(path, content.ends_with?("\n") ? content : "#{content}\n")
    end

    # Grant ships its own Postgres and SQLite drivers; only MySQL needs a shard.
    private def database_shard_dependency : String
      return "" unless database == "mysql"

      <<-YAML
        mysql:
          github: crimson-knight/crystal-mysql
          commit: #{CrystalMysqlRelease::COMMIT} # #{CrystalMysqlRelease::VERSION} (Beryl #{BerylRelease::VERSION}, TLS 1.3)
      YAML
    end

    private def production_database_url(name : String) : String
      case database
      when "pg"     then "postgres:///#{name}_production?host=/var/run/postgresql"
      when "sqlite" then "sqlite3:./db/#{name}_production.db"
      else               ""
      end
    end

    private def production_database_note(name : String) : String
      case database
      when "pg"
        "Production connects to Postgres on this machine through its Unix socket\n" \
        "(`#{production_database_url(name)}` in `config/environments/production.yml`).\n" \
        "Set `DATABASE_URL` to use a database on another machine."
      when "sqlite"
        "SQLite gets an 8 MiB page cache per connection (`cache_size=-8000`). It is set in\n" \
        "`config/database.cr`; a `cache_size` written in the URL takes its place.\n\n" \
        "Every commit is written through to storage before it is reported as saved\n" \
        "(`synchronous=full`, also in `config/database.cr`), so that a power cut does not\n" \
        "undo a saved record whose old upload is already gone. Keep it in an app that takes files."
      else
        "Set `DATABASE_URL` to the production MySQL server."
      end
    end

    private def connection_url_source : String
      unless database == "sqlite"
        return %(connection_url = ENV["DATABASE_URL"]? || Amber.settings.database_url\n\n)
      end

      <<-SOURCE
      # An 8 MiB page cache per connection. With synchronous=full a commit reaches storage
      # before it counts as saved, which an app that keeps uploads needs in a power cut.
      # A cache_size or synchronous in the URL takes the place of the value here.
      connection_url = Grant::Adapter::Sqlite.url_with_pragmas(
        ENV["DATABASE_URL"]? || Amber.settings.database_url,
        {"cache_size" => "-8000", "synchronous" => "full"}
      )


      SOURCE
    end

    # SQLite apps run on Grant's own engine, so the app links no C SQLite
    # library; `grant/adapter/sqlite` brings the C library back.
    private def database_adapter_require : String
      database == "sqlite" ? "sqlite/grant_engine" : database
    end

    private def database_engine_note : String
      return "" unless database == "sqlite"

      <<-NOTE

      # SQLite runs on Grant's own engine, written in Crystal: the app links no C
      # SQLite library and its database files open in the sqlite3 tool. To run on
      # the system's C SQLite library instead, require "grant/adapter/sqlite" above.

      NOTE
    end

    private def database_adapter_class : String
      case database
      when "pg"    then "Pg"
      when "mysql" then "Mysql"
      else              "Sqlite"
      end
    end
  end
end

# Register the command
AmberCLI::Core::CommandRegistry.register("new", ["n"], AmberCLI::Commands::NewCommand)
