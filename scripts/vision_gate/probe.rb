# Probes one running app with curl: readiness, HTTPS over TLS 1.3 only (for
# --tls apps: openssl s_client must complete TLS 1.3 with the chain verified and
# be refused at TLS 1.2), and the Post scaffold round trip (GET /posts/new for the CSRF token and
# session cookie, POST /posts, GET /posts shows the title).
#
# On macOS the system curl is built with several TLS backends; its default,
# SecureTransport, has no TLS 1.3, so CURL_SSL_BACKEND=openssl selects its
# LibreSSL backend. That curl refuses --tlsv1.3 (error 4) while negotiating
# TLS 1.3, so on macOS the option is left off and the negotiated version is read
# from `curl -v`; Linux curl (OpenSSL 3) takes --tlsv1.3.
require "open3"
require "fileutils"

module VisionGate
  class Probe
    attr_reader :facts

    def initialize(scheme:, port:, ca_file:, evidence_dir:, title:)
      @scheme = scheme
      @port = port
      @ca_file = ca_file
      @dir = evidence_dir
      @title = title
      @facts = {}
      @macos = RUBY_PLATFORM.include?("darwin")
      @curl = @macos ? "/usr/bin/curl" : "curl"
      @env = @macos ? { "CURL_SSL_BACKEND" => "openssl" } : {}
      FileUtils.mkdir_p(@dir)
    end

    def https?
      @scheme == "https"
    end

    def base
      https? ? "https://localhost:#{@port}" : "http://127.0.0.1:#{@port}"
    end

    # Plain-HTTP apps sit behind a TLS proxy in production: Amber issues the
    # session cookie only to HTTPS requests and trusts loopback proxies.
    def transport_flags
      if https?
        ["--cacert", @ca_file, "--resolve", "localhost:#{@port}:127.0.0.1"]
      else
        ["-H", "X-Forwarded-Proto: https"]
      end
    end

    def curl(*arguments)
      output, status = Open3.capture2e(@env, @curl, "-sS", "--max-time", "20", *transport_flags, *arguments)
      [output, status.success?]
    end

    def wait_until_ready(seconds = 90)
      deadline = Time.now + seconds
      while Time.now < deadline
        code, = curl("-o", "/dev/null", "-w", "%{http_code}", "#{base}/")
        return true if code.strip == "200"
        sleep 0.25
      end
      false
    end

    def run
      @facts["curl_version"] = Open3.capture2e(@curl, "--version").first.lines.first.to_s.strip
      @facts["ready"] = wait_until_ready ? "yes" : "no"
      return @facts if @facts["ready"] == "no"
      probe_tls if https?
      round_trip
      @facts
    end

    def probe_tls
      flags = @macos ? [] : ["--tlsv1.3"]
      output, = curl("-v", *flags, "-o", "/dev/null", "-w", "status=%{http_code}\n", "#{base}/")
      File.write(File.join(@dir, "curl-https.txt"), output)
      @facts["https_status"] = output[/^status=(\d+)/, 1].to_s
      connection = output[/SSL connection using ([^\n]+)/, 1].to_s.strip
      @facts["https_tls"] = connection
      @facts["https_version"] = connection.split(" / ").first.to_s
      @facts["https_cipher"] = connection.split(" / ")[1].to_s
      @facts["https_verify"] = output[/SSL certificate verify ([^\n]+)/, 1].to_s.strip
      @facts["https_alpn"] = output[/ALPN[^\n]*accepted[^\n]*/i].to_s.sub(/\A\*\s*/, "").strip

      # A second client, openssl s_client, judged twice: limited to TLS 1.3 it must
      # complete the handshake with the chain verified against the run CA
      # (verify return code 0), and limited to TLS 1.2 it must be refused.
      output = s_client("-tls1_3", "openssl-s_client-tls1_3.txt")
      @facts["s_client_protocol"] = (output[/^\s*Protocol\s*:\s*(\S+)/, 1] || output[/New, (TLSv[0-9.]+)/, 1]).to_s
      @facts["s_client_cipher"] = (output[/^\s*Cipher\s*:\s*(\S+)/, 1] || output[/Cipher is (\S+)/, 1]).to_s
      @facts["s_client_verify"] = output[/Verify return code: ([^\n]+)/, 1].to_s.strip

      output = s_client("-tls1_2", "openssl-s_client-tls1_2.txt")
      negotiated = (output[/^\s*Protocol\s*:\s*(\S+)/, 1] || output[/New, (TLSv[0-9.]+)/, 1]).to_s
      cipher = (output[/^\s*Cipher\s*:\s*(\S+)/, 1] || output[/Cipher is (\S+)/, 1]).to_s
      # A refused handshake ends with "Cipher is (NONE)" (or no cipher line); a
      # completed TLS 1.2 handshake names TLSv1.2 and a cipher, whatever s_client's
      # exit status after it.
      accepted = negotiated == "TLSv1.2" && !cipher.empty? && cipher != "(NONE)" && cipher != "0000"
      @facts["tls12_handshake"] = accepted ? "accepted" : "refused"
      @facts["tls12_detail"] = "exit=#{@last_s_client_ok ? 0 : "nonzero"} protocol=#{negotiated.empty? ? "none" : negotiated} cipher=#{cipher.empty? ? "none" : cipher}"
    end

    def s_client(version_flag, evidence_name)
      command = ["openssl", "s_client", "-connect", "127.0.0.1:#{@port}", "-servername", "localhost",
                 version_flag, "-CAfile", @ca_file, "-verify_return_error"]
      begin
        output, status = Open3.capture2e(*command, stdin_data: "")
        @last_s_client_ok = status.success?
      rescue SystemCallError => error
        output = error.message
        @last_s_client_ok = false
      end
      @facts["openssl_version"] ||= Open3.capture2e("openssl", "version").first.strip rescue "unknown"
      File.write(File.join(@dir, evidence_name), "$ #{command.join(" ")}\n#{output}\n# exit_ok=#{@last_s_client_ok}\n")
      output
    end

    def round_trip
      headers = File.join(@dir, "new.headers")
      body = File.join(@dir, "new.html")
      code, = curl("-D", headers, "-o", body, "-w", "%{http_code}", "#{base}/posts/new")
      @facts["posts_new_status"] = code.strip
      page = File.exist?(body) ? File.read(body) : ""
      token = page[/<input[^>]*name="_csrf"[^>]*value="([^"]*)"/, 1] ||
              page[/<input[^>]*value="([^"]*)"[^>]*name="_csrf"/, 1] ||
              page[/<meta[^>]*name="csrf-token"[^>]*content="([^"]*)"/, 1]
      @facts["csrf_token_found"] = token.to_s.empty? ? "no" : "yes"
      header_text = File.exist?(headers) ? File.read(headers) : ""
      cookies = header_text.lines.grep(/\Aset-cookie:/i).map { |line| line.sub(/\A[^:]*:\s*/, "").split(";").first.strip }
      @facts["session_cookie_found"] = cookies.empty? ? "no" : "yes"

      create_headers = File.join(@dir, "create.headers")
      code, = curl("-H", "Cookie: #{cookies.join("; ")}",
                   "--data-urlencode", "_csrf=#{token}",
                   "--data-urlencode", "title=#{@title}",
                   "--data-urlencode", "body=Written through the app over its database connection.",
                   "-D", create_headers, "-o", File.join(@dir, "create.html"), "-w", "%{http_code}", "#{base}/posts")
      @facts["create_status"] = code.strip
      create_text = File.exist?(create_headers) ? File.read(create_headers) : ""
      @facts["create_location"] = create_text[/^location:\s*([^\r\n]+)/i, 1].to_s

      index = File.join(@dir, "index.html")
      code, = curl("-o", index, "-w", "%{http_code}", "#{base}/posts")
      @facts["index_status"] = code.strip
      @facts["index_title_count"] = (File.exist?(index) ? File.read(index).scan(@title).size : 0).to_s
    end
  end
end
