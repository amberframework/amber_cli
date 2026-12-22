# TLS 1.3-only PostgreSQL 17 and MySQL 8.4 servers for the vision gate.
#
#   PostgreSQL: ssl = on, ssl_min_protocol_version = TLSv1.3, and a pg_hba that
#               allows only `hostssl ... scram-sha-256` over TCP (local socket
#               connections are trusted for the gate's own admin queries).
#   MySQL:      --tls-version=TLSv1.3, --require-secure-transport=ON, and the app
#               user is created REQUIRE SSL.
#
# Modes:
#   docker   starts the pinned images with `docker run` (Linux runners)
#   native   starts official binary archives already unpacked on disk (macOS runners)
#   external uses servers someone else started; admin queries go over TLS with
#            the given psql and mysql clients
require "open3"
require "fileutils"
require "tmpdir"
require "socket"

module VisionGate
  class Databases
    APP_USER = "app".freeze
    APP_PASSWORD = "app-password".freeze
    MYSQL_ROOT_PASSWORD = "root-password".freeze
    PG_CONTAINER = "vision-gate-pg".freeze
    MYSQL_CONTAINER = "vision-gate-mysql".freeze

    attr_reader :mode, :pg_port, :mysql_port, :ca_file, :evidence_dir

    # options: :mode, :pg_port, :mysql_port, :pg_image, :mysql_image, :pg_dir,
    #          :mysql_dir, :psql, :mysql_client, :pg_admin_password,
    #          :mysql_root_password, :certs (hash from Certs.make), :work_dir,
    #          :evidence_dir, :log (lambda)
    def initialize(options)
      @options = options
      @mode = options.fetch(:mode)
      @pg_port = options.fetch(:pg_port)
      @mysql_port = options.fetch(:mysql_port)
      @certs = options.fetch(:certs)
      @ca_file = @certs[:ca]
      @work_dir = options.fetch(:work_dir)
      @evidence_dir = options.fetch(:evidence_dir)
      @log = options[:log] || ->(line) { puts line }
      @started = []
      FileUtils.mkdir_p(@work_dir)
      FileUtils.mkdir_p(@evidence_dir)
      # Unix socket paths must stay short (104 bytes on macOS).
      @socket_dir = Dir.mktmpdir("vg")
    end

    def run(*command, stdin: nil)
      output, status = Open3.capture2e(*command, stdin_data: stdin.to_s)
      [output, status.success?]
    rescue SystemCallError => error
      ["#{command.first}: #{error.message}", false]
    end

    def pg_url(database)
      "postgres://#{APP_USER}:#{APP_PASSWORD}@127.0.0.1:#{pg_port}/#{database}?sslmode=verify-full&sslrootcert=#{ca_file}"
    end

    def mysql_url(database)
      "mysql://#{APP_USER}:#{APP_PASSWORD}@127.0.0.1:#{mysql_port}/#{database}?ssl-mode=verify_identity&ssl-ca=#{ca_file}"
    end

    # ---- admin queries -------------------------------------------------------

    def pg_admin(sql, database = "postgres")
      flags = ["-v", "ON_ERROR_STOP=1", "-X", "-A", "-t", "-F", "|", "-c", sql]
      case mode
      when :docker
        run("docker", "exec", "-i", PG_CONTAINER, "psql", "-U", APP_USER, "-d", database, *flags)
      when :native
        run(File.join(@options[:pg_dir], "bin", "psql"), "-h", @socket_dir, "-p", pg_port.to_s, "-U", APP_USER, "-d", database, *flags)
      else
        url = "postgres://#{APP_USER}:#{@options[:pg_admin_password] || APP_PASSWORD}@127.0.0.1:#{pg_port}/#{database}?sslmode=verify-full&sslrootcert=#{ca_file}"
        run(@options[:psql] || "psql", url, *flags)
      end
    end

    def mysql_admin(sql)
      flags = ["-N", "-B", "-e", sql]
      case mode
      when :docker
        run("docker", "exec", "-i", MYSQL_CONTAINER, "mysql", "-uroot", "-p#{MYSQL_ROOT_PASSWORD}", *flags)
      when :native
        run(File.join(@options[:mysql_dir], "bin", "mysql"), "--no-defaults", "-uroot", "--socket=#{mysql_socket}", *flags)
      else
        run(@options[:mysql_client] || "mysql", "--no-defaults", "-uroot", "-p#{@options[:mysql_root_password] || MYSQL_ROOT_PASSWORD}",
            "-h", "127.0.0.1", "-P", mysql_port.to_s, "--ssl-mode=VERIFY_IDENTITY", "--ssl-ca=#{ca_file}", *flags)
      end
    end

    def mysql_socket
      File.join(@socket_dir, "mysql.sock")
    end

    # ---- lifecycle -----------------------------------------------------------

    def start
      case mode
      when :docker then start_docker
      when :native then start_native
      end
      wait_until_ready
      setup_app_user
      record_settings
    end

    def stop
      case mode
      when :docker
        [PG_CONTAINER, MYSQL_CONTAINER].each do |name|
          output, = run("docker", "logs", name)
          File.write(File.join(evidence_dir, "#{name}.log"), output)
          run("docker", "rm", "-f", name)
        end
      when :native
        if @started.include?(:pg)
          run(File.join(@options[:pg_dir], "bin", "pg_ctl"), "-D", pg_data_dir, "-m", "fast", "-w", "stop")
          FileUtils.cp(pg_log_file, File.join(evidence_dir, "postgres.log")) if File.exist?(pg_log_file)
        end
        if @started.include?(:mysql)
          run(File.join(@options[:mysql_dir], "bin", "mysqladmin"), "--no-defaults", "-uroot", "--socket=#{mysql_socket}", "shutdown")
          Process.wait(@mysql_pid) rescue nil
          FileUtils.cp(mysql_log_file, File.join(evidence_dir, "mysql.log")) if File.exist?(mysql_log_file)
        end
      end
    ensure
      FileUtils.rm_rf(@socket_dir)
    end

    def start_docker
      # The containers read the certificates from a copy whose key is readable by
      # the server's own user inside the image.
      mount = File.join(@work_dir, "docker-certs")
      FileUtils.mkdir_p(mount)
      FileUtils.cp(@certs[:ca], File.join(mount, "ca.pem"))
      FileUtils.cp(@certs[:db_cert], File.join(mount, "server.pem"))
      FileUtils.cp(@certs[:db_key], File.join(mount, "server.key"))
      Dir.glob(File.join(mount, "*")).each { |path| File.chmod(0o644, path) }
      [PG_CONTAINER, MYSQL_CONTAINER].each { |name| run("docker", "rm", "-f", name) }

      pg_script = [
        "mkdir -p /tls && cp /certs/server.pem /certs/server.key /tls/",
        "printf 'local all all trust\\nhostssl all all all scram-sha-256\\n' > /tls/pg_hba.conf",
        "chown -R postgres:postgres /tls && chmod 600 /tls/server.key",
        "exec docker-entrypoint.sh postgres -c ssl=on -c ssl_cert_file=/tls/server.pem -c ssl_key_file=/tls/server.key " \
        "-c ssl_min_protocol_version=TLSv1.3 -c hba_file=/tls/pg_hba.conf",
      ].join(" && ")
      output, ok = run("docker", "run", "-d", "--name", PG_CONTAINER, "-p", "127.0.0.1:#{pg_port}:5432",
                       "-v", "#{mount}:/certs:ro", "-e", "POSTGRES_USER=#{APP_USER}", "-e", "POSTGRES_PASSWORD=#{APP_PASSWORD}",
                       "-e", "POSTGRES_DB=postgres", "-e", "POSTGRES_INITDB_ARGS=--auth-host=scram-sha-256",
                       "--entrypoint", "bash", @options.fetch(:pg_image), "-c", pg_script)
      raise "docker run postgres failed: #{output}" unless ok
      output, ok = run("docker", "run", "-d", "--name", MYSQL_CONTAINER, "-p", "127.0.0.1:#{mysql_port}:3306",
                       "-e", "MYSQL_ROOT_PASSWORD=#{MYSQL_ROOT_PASSWORD}", "-v", "#{mount}:/certs:ro", @options.fetch(:mysql_image),
                       "--ssl-ca=/certs/ca.pem", "--ssl-cert=/certs/server.pem", "--ssl-key=/certs/server.key",
                       "--tls-version=TLSv1.3", "--require-secure-transport=ON")
      raise "docker run mysql failed: #{output}" unless ok
      @started.push(:pg, :mysql)
    end

    def pg_data_dir
      File.join(@work_dir, "pg-data")
    end

    def pg_log_file
      File.join(@work_dir, "postgres.log")
    end

    def mysql_log_file
      File.join(@work_dir, "mysql.log")
    end

    def start_native
      pg_bin = File.join(@options.fetch(:pg_dir), "bin")
      FileUtils.rm_rf(pg_data_dir)
      password_file = File.join(@work_dir, "pg-password")
      File.write(password_file, APP_PASSWORD + "\n")
      output, ok = run(File.join(pg_bin, "initdb"), "-D", pg_data_dir, "-U", APP_USER, "--pwfile=#{password_file}",
                       "--auth-local=trust", "--auth-host=scram-sha-256", "-E", "UTF8", "--locale=C")
      File.write(File.join(evidence_dir, "initdb.log"), output)
      raise "initdb failed: #{output}" unless ok
      tls_dir = File.join(@work_dir, "pg-tls")
      FileUtils.mkdir_p(tls_dir)
      FileUtils.cp(@certs[:db_cert], File.join(tls_dir, "server.pem"))
      FileUtils.cp(@certs[:db_key], File.join(tls_dir, "server.key"))
      File.chmod(0o600, File.join(tls_dir, "server.key"))
      File.open(File.join(pg_data_dir, "postgresql.conf"), "a") do |conf|
        conf.puts "port = #{pg_port}"
        conf.puts "listen_addresses = '127.0.0.1'"
        conf.puts "unix_socket_directories = '#{@socket_dir}'"
        conf.puts "ssl = on"
        conf.puts "ssl_cert_file = '#{File.join(tls_dir, "server.pem")}'"
        conf.puts "ssl_key_file = '#{File.join(tls_dir, "server.key")}'"
        conf.puts "ssl_min_protocol_version = 'TLSv1.3'"
      end
      File.write(File.join(pg_data_dir, "pg_hba.conf"), "local all all trust\nhostssl all all all scram-sha-256\n")
      output, ok = run(File.join(pg_bin, "pg_ctl"), "-D", pg_data_dir, "-l", pg_log_file, "-w", "-t", "120", "start")
      raise "pg_ctl start failed: #{output}\n#{File.exist?(pg_log_file) ? File.read(pg_log_file) : ""}" unless ok
      @started << :pg

      mysql_dir = @options.fetch(:mysql_dir)
      mysql_data = File.join(@work_dir, "mysql-data")
      FileUtils.rm_rf(mysql_data)
      output, ok = run(File.join(mysql_dir, "bin", "mysqld"), "--no-defaults", "--initialize-insecure",
                       "--basedir=#{mysql_dir}", "--datadir=#{mysql_data}", "--log-error=#{File.join(@work_dir, "mysql-init.log")}")
      raise "mysqld --initialize-insecure failed: #{output}\n#{File.read(File.join(@work_dir, "mysql-init.log")) rescue ""}" unless ok
      @mysql_pid = Process.spawn(File.join(mysql_dir, "bin", "mysqld"), "--no-defaults", "--basedir=#{mysql_dir}",
                                 "--datadir=#{mysql_data}", "--port=#{mysql_port}", "--bind-address=127.0.0.1",
                                 "--socket=#{mysql_socket}", "--mysqlx=OFF", "--log-error=#{mysql_log_file}",
                                 "--pid-file=#{File.join(@work_dir, "mysqld.pid")}",
                                 "--ssl-ca=#{@certs[:ca]}", "--ssl-cert=#{@certs[:db_cert]}", "--ssl-key=#{@certs[:db_key]}",
                                 "--tls-version=TLSv1.3", "--require-secure-transport=ON",
                                 [:out, :err] => [File.join(@work_dir, "mysqld.stdout"), "w"])
      @started << :mysql
    end

    def wait_until_ready
      deadline = Time.now + 240
      pg_ready = mysql_ready = false
      until (pg_ready && mysql_ready) || Time.now > deadline
        unless pg_ready
          # In Docker, the entrypoint's first (socket-only) server must be gone:
          # wait for TCP inside the container.
          pg_ready = if mode == :docker
                       run("docker", "exec", PG_CONTAINER, "pg_isready", "-h", "127.0.0.1", "-U", APP_USER)[1]
                     else
                       pg_admin("SELECT 1")[1]
                     end
        end
        unless mysql_ready
          mysql_ready = if mode == :docker
                          run("docker", "exec", MYSQL_CONTAINER, "mysql", "-uroot", "-p#{MYSQL_ROOT_PASSWORD}", "-h", "127.0.0.1",
                              "--ssl-mode=REQUIRED", "-N", "-e", "SELECT 1")[1]
                        else
                          mysql_admin("SELECT 1")[1]
                        end
        end
        sleep 2 unless pg_ready && mysql_ready
      end
      raise "PostgreSQL did not become ready" unless pg_ready
      raise "MySQL did not become ready" unless mysql_ready
      sleep 2
    end

    def setup_app_user
      return if mode == :external
      output, ok = mysql_admin("CREATE USER IF NOT EXISTS '#{APP_USER}'@'%' IDENTIFIED BY '#{APP_PASSWORD}' REQUIRE SSL; " \
                               "GRANT ALL ON *.* TO '#{APP_USER}'@'%'; FLUSH PRIVILEGES;")
      raise "could not create the MySQL app user: #{output}" unless ok
    end

    def record_settings
      lines = ["mode=#{mode}", "pg_port=#{pg_port}", "mysql_port=#{mysql_port}", "ca=#{ca_file}"]
      lines << "pg_image=#{@options[:pg_image]}" << "mysql_image=#{@options[:mysql_image]}" if mode == :docker
      lines << "pg_dir=#{@options[:pg_dir]}" << "mysql_dir=#{@options[:mysql_dir]}" if mode == :native
      output, = pg_admin("SELECT version(); SHOW ssl; SHOW ssl_min_protocol_version; SHOW ssl_max_protocol_version; SHOW hba_file;")
      lines << "# postgres" << output
      output, = pg_admin("SELECT type, database, user_name, address, auth_method FROM pg_hba_file_rules ORDER BY rule_number;")
      lines << "# pg_hba_file_rules (type|database|user|address|method)" << output
      output, = mysql_admin("SELECT VERSION(), @@tls_version, @@require_secure_transport, @@ssl_ca; " \
                            "SELECT user, host, ssl_type FROM mysql.user WHERE user = '#{APP_USER}';")
      lines << "# mysql (version, tls_version, require_secure_transport, ssl_ca / user, host, ssl_type)" << output
      File.write(File.join(evidence_dir, "db-servers.txt"), lines.join("\n") + "\n")
    end

    # ---- per-cell helpers ----------------------------------------------------

    def create_database(kind, name)
      case kind
      when "pg"
        pg_admin("DROP DATABASE IF EXISTS #{name}")
        pg_admin("CREATE DATABASE #{name}")
      when "mysql"
        mysql_admin("DROP DATABASE IF EXISTS #{name}; CREATE DATABASE #{name};")
      end
    end

    # Server-side view of the app's own connections: [sessions, raw text].
    # Each session is {version:, cipher:, ssl:}.
    def app_sessions(kind, database)
      case kind
      when "pg"
        sql = "SELECT a.pid, a.usename, a.datname, a.client_addr, s.ssl, s.version, s.cipher, s.bits " \
              "FROM pg_stat_ssl s JOIN pg_stat_activity a USING (pid) " \
              "WHERE a.datname = '#{database}' AND a.backend_type = 'client backend' AND a.pid <> pg_backend_pid()"
        output, = pg_admin(sql)
        sessions = output.lines.map(&:strip).reject(&:empty?).map do |line|
          fields = line.split("|")
          { ssl: fields[4] == "t", version: fields[5].to_s, cipher: fields[6].to_s }
        end
        ["pid|user|database|client|ssl|version|cipher|bits\n#{output}", sessions]
      when "mysql"
        sql = "SELECT t.PROCESSLIST_ID, t.PROCESSLIST_USER, t.PROCESSLIST_HOST, t.PROCESSLIST_DB, " \
              "v.VARIABLE_VALUE, c.VARIABLE_VALUE FROM performance_schema.threads t " \
              "JOIN performance_schema.status_by_thread v ON v.THREAD_ID = t.THREAD_ID AND v.VARIABLE_NAME = 'Ssl_version' " \
              "JOIN performance_schema.status_by_thread c ON c.THREAD_ID = t.THREAD_ID AND c.VARIABLE_NAME = 'Ssl_cipher' " \
              "WHERE t.PROCESSLIST_USER = '#{APP_USER}' AND t.PROCESSLIST_DB = '#{database}'"
        output, = mysql_admin(sql)
        sessions = output.lines.map(&:chomp).reject { |line| line.strip.empty? || line.start_with?("mysql:") }.map do |line|
          fields = line.split("\t")
          { ssl: !fields[4].to_s.empty?, version: fields[4].to_s, cipher: fields[5].to_s }
        end
        ["id\tuser\thost\tdb\tssl_version\tssl_cipher\n#{output}", sessions]
      end
    end

    def row_count(kind, database, title)
      quoted = title.gsub("'", "''")
      output = case kind
               when "pg" then pg_admin("SELECT count(*) FROM posts WHERE title = '#{quoted}'", database).first
               when "mysql" then mysql_admin("SELECT count(*) FROM #{database}.posts WHERE title = '#{quoted}'").first
               end
      output.lines.map(&:strip).reject { |line| line.empty? || line.start_with?("mysql:") }.last.to_s
    end
  end
end
