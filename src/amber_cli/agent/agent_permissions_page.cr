require "crypto/subtle"
require "ecr"
require "html"
require "http/server"
require "random/secure"
require "./save_agent_permissions"

module AmberCLI::Agent
  # What the page answers to one request. It holds choices only when the
  # person pressed Save on this page; with status 200 they are saved.
  record AgentPermissionsAnswer, status : HTTP::Status, message : String = "", choices : AgentPermissionChoices? = nil

  # Serves the page with the switches on this computer until the person saves.
  class AgentPermissionsPage
    LARGEST_SAVE_IN_BYTES = 1024_u16
    NOT_IN_FULL           = "The choices did not arrive in full."

    @save_lock : Mutex = Mutex.new
    @is_open : Bool = true
    @saved_choices : AgentPermissionChoices? = nil

    # What is left to do when a save wrote the choices but not Claude Code's settings.
    getter unfinished_save_message : String? = nil

    # Takes the folder of the project, the name to show, the switches to start
    # with, and the secret part of the address.
    def initialize(@project_root : String, @project_name : String, @opening_choices : AgentPermissionChoices, @token : String = Random::Secure.hex(32))
      @script_nonce = Random::Secure.hex(16)
    end

    # Opens the page on a free port, yields its address and waits for Save.
    # Returns the saved choices, or nil when *wait_limit* has passed. A save that
    # is under way at that moment still counts.
    def run(wait_limit : Time::Span, & : String ->) : AgentPermissionChoices?
      finished = Channel(Nil).new(1)
      host_and_port = ""
      server = HTTP::Server.new do |context|
        answer = save(answer(context.request, host_and_port))
        begin
          write(answer, context.response)
        ensure
          # The save counts even when the browser has gone.
          finished.send(nil) if answer.status.ok? && answer.choices
        end
      end
      host_and_port = server.bind_tcp("127.0.0.1", 0).to_s
      spawn(name: "agent permissions page") { server.listen }
      yield "http://#{host_and_port}/#{@token}"
      select
      when finished.receive
      when timeout(wait_limit)
      end
      close
    ensure
      server.try(&.close)
    end

    # Saves the choices of *answer*, once for the whole page. A save that fails
    # leaves the page open; after one that worked, or after `#close`, every other
    # save gets status 409.
    def save(answer : AgentPermissionsAnswer) : AgentPermissionsAnswer
      choices = answer.choices
      return answer unless choices

      @save_lock.synchronize do
        if @is_open
          begin
            save_choices(choices)
          rescue ex : UnfinishedSaveError
            @unfinished_save_message = ex.message
            raise ex
          end
          @unfinished_save_message = nil
          @is_open = false
          @saved_choices = choices
          answer
        else
          reason = @saved_choices ? "An earlier save went through and counts." : "The time to choose is over."
          AgentPermissionsAnswer.new(:conflict, "#{reason} Run amber setup:permissions again to change the choices.")
        end
      end
    rescue ex : AgentPermissionsError
      AgentPermissionsAnswer.new(:internal_server_error, ex.message.to_s, answer.choices)
    end

    # Ends the page after any save that is under way. Returns the saved choices,
    # or nil when there are none.
    def close : AgentPermissionChoices?
      @save_lock.synchronize do
        @is_open = false
        @saved_choices
      end
    end

    # Decides what *request* gets from the page at *host_and_port*. It writes nothing.
    def answer(request : HTTP::Request, host_and_port : String) : AgentPermissionsAnswer
      if request.headers["Host"]? != host_and_port
        return AgentPermissionsAnswer.new(:forbidden, "Open the exact address that amber setup:permissions printed.")
      end
      unless Crypto::Subtle.constant_time_compare(request.path, "/#{@token}")
        return AgentPermissionsAnswer.new(:not_found, "Open the exact address that amber setup:permissions printed.")
      end

      case request.method
      when "GET"
        AgentPermissionsAnswer.new(:ok)
      when "POST"
        if request.headers["Origin"]? == "http://#{host_and_port}"
          read_choices(request)
        else
          AgentPermissionsAnswer.new(:forbidden, "Only this page can save the choices.")
        end
      else
        AgentPermissionsAnswer.new(:method_not_allowed, "This page only opens and saves.")
      end
    end

    # Writes the HTML for *answer*: the switches, what was saved, or why not.
    def render(answer : AgentPermissionsAnswer, io : IO) : Nil
      shown_choices = answer.choices || @opening_choices
      ECR.embed("#{__DIR__}/../templates/agent/agent_permissions_page.html.ecr", io)
    end

    private def read_choices(request : HTTP::Request) : AgentPermissionsAnswer
      size_in_bytes = request.content_length
      return AgentPermissionsAnswer.new(:bad_request, NOT_IN_FULL) unless size_in_bytes
      if size_in_bytes > LARGEST_SAVE_IN_BYTES
        return AgentPermissionsAnswer.new(:payload_too_large, "The page sent more than #{LARGEST_SAVE_IN_BYTES} bytes.")
      end

      body = request.body.try(&.gets_to_end) || ""
      if body.bytesize != size_in_bytes
        return AgentPermissionsAnswer.new(:bad_request, NOT_IN_FULL)
      end
      list_of_names = [] of String
      URI::Params.parse(body) do |field, value|
        return AgentPermissionsAnswer.new(:bad_request, "The page sent an unknown field.") if field != "allow"
        list_of_names << value
      end
      AgentPermissionsAnswer.new(:ok, choices: AgentPermissionChoices.from_names(list_of_names))
    rescue ex : AgentPermissionsError
      AgentPermissionsAnswer.new(:bad_request, ex.message.to_s)
    end

    # Writes the choices, then the settings, or raises `AgentPermissionsError`.
    protected def save_choices(choices : AgentPermissionChoices) : Nil
      SaveAgentPermissions.new(@project_root, choices).perform
    end

    # Sends *answer* to the browser.
    protected def write(answer : AgentPermissionsAnswer, response : HTTP::Server::Response) : Nil
      response.status = answer.status
      response.content_type = "text/html; charset=utf-8"
      response.headers["Allow"] = "GET, POST" if answer.status.method_not_allowed?
      response.headers["Cache-Control"] = "no-store"
      response.headers["Connection"] = "close"
      response.headers["Content-Security-Policy"] = "default-src 'none'; style-src 'nonce-#{@script_nonce}'; script-src 'nonce-#{@script_nonce}'; form-action 'self'; frame-ancestors 'none'; base-uri 'none'"
      response.headers["Referrer-Policy"] = "same-origin"
      response.headers["X-Content-Type-Options"] = "nosniff"
      html = String.build { |io| render(answer, io) }
      response.content_length = html.bytesize
      response.print(html)
      # The program may end right after a save, so the page leaves at once.
      response.flush
    end
  end
end
