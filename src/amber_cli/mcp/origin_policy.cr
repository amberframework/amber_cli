require "uri"

module AmberCLI::MCP
  # Decides which browser origins may call the server.
  #
  # A request without an `Origin` header does not come from a web page and is
  # let through. A request that has one must come from the server's own address
  # or from an origin the operator named with `--allow-origin`. The bind option
  # has no part in this: `--allow-remote` opens the port, not the policy.
  #
  # A named origin is one a proxy serves both the page and the endpoint under.
  # Pages on another origin than the endpoint are not supported, because the
  # server answers no preflight.
  class OriginPolicy
    # Raised for an `--allow-origin` value that names no web origin.
    class InvalidOriginError < Exception
    end

    DEFAULT_PORTS = {"http" => 80_u16, "https" => 443_u16}

    @approved_origins : Set(String)

    # Accepts *list_of_origins* beside the server's own address.
    def initialize(list_of_origins : Array(String) = [] of String) : Nil
      @approved_origins = list_of_origins.map { |origin| self.class.canonical(origin) }.to_set
    end

    # Answers *origin* as `scheme://host:port` in lower case, so two spellings of
    # one origin compare equal. Raises `InvalidOriginError` for anything that is
    # not a bare `http` or `https` origin (RFC 6454, section 6.2).
    def self.canonical(origin : String) : String
      uri = URI.parse(origin)
      scheme = uri.scheme.to_s.downcase
      host = uri.host.to_s.downcase
      default_port = DEFAULT_PORTS[scheme]?
      has_other_parts = uri.user || uri.password || uri.query || uri.fragment || !uri.path.empty?
      if default_port.nil? || host.empty? || has_other_parts || origin.matches?(/[\s,]/)
        raise InvalidOriginError.new("Invalid origin #{origin.inspect}. Expected http://HOST[:PORT] or https://HOST[:PORT].")
      end

      "#{scheme}://#{host}:#{uri.port || default_port}"
    rescue URI::Error
      raise InvalidOriginError.new("Invalid origin #{origin.inspect}. Expected http://HOST[:PORT] or https://HOST[:PORT].")
    end

    # Whether a request carrying *origin* may go on to a server that is bound to
    # *host* and *port*.
    def allows?(origin : String?, host : String, port : UInt16) : Bool
      return true unless origin

      requested = self.class.canonical(origin)
      @approved_origins.includes?(requested) || own_address?(URI.parse(requested), host, port)
    rescue InvalidOriginError
      false
    end

    private def own_address?(origin : URI, host : String, port : UInt16) : Bool
      return false unless origin.scheme == "http" && origin.port == port

      origin_host = origin.hostname.to_s
      origin_host == host.downcase || Server.loopback?(origin_host)
    end
  end
end
