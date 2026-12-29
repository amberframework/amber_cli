require "http/client"
require "../amber_cli_spec"
require "../../src/amber_cli/commands/setup_agent_command"
require "../../src/amber_cli/commands/setup_permissions_command"

private alias Choices = AmberCLI::Agent::AgentPermissionChoices
private alias Page = AmberCLI::Agent::AgentPermissionsPage
private alias PageAnswer = AmberCLI::Agent::AgentPermissionsAnswer
private alias PermissionsError = AmberCLI::Agent::AgentPermissionsError

private HOST       = "127.0.0.1:4000"
private NAMES_HELP = "is not one of: lookup, watch, format, tests, generate, migrate, install. You can also write all or none by itself."

private class StoppedWithFailure < Exception
end

# Records what the person reads and acts as the browser.
private class RecordPermissionsMessages < AmberCLI::Commands::SetupPermissionsCommand
  getter list_of_messages : Array(String) = [] of String
  getter list_of_opened_addresses : Array(String) = [] of String
  property act_as_browser : Proc(String, Nil) = ->(_address : String) { }

  protected def info(message : String)
    list_of_messages << message
  end

  protected def success(message : String)
    list_of_messages << message
  end

  protected def error(message : String)
    list_of_messages << "Error: #{message}"
  end

  protected def stop_with_failure : Nil
    raise StoppedWithFailure.new("status 1")
  end

  protected def open_in_browser(address : String) : Nil
    list_of_opened_addresses << address
    act_as_browser.call(address)
  end
end

private def within_project(&)
  SpecHelper.within_temp_directory do |root|
    File.write("shard.yml", "name: home_garage\n")
    yield root
  end
end

private def run_command(arguments : Array(String), wait_limit : Time::Span = 10.seconds) : RecordPermissionsMessages
  command = RecordPermissionsMessages.new("setup:permissions", Dir.current, wait_limit)
  command.parse_and_execute(arguments)
  command
end

private def failed_messages(arguments : Array(String), wait_limit : Time::Span = 10.seconds) : Array(String)
  command = RecordPermissionsMessages.new("setup:permissions", Dir.current, wait_limit)
  expect_raises(StoppedWithFailure, "status 1") { command.parse_and_execute(arguments) }
  command.list_of_messages
end

private def page(root : String = Dir.current) : Page
  Page.new(root, "home_garage", Choices.at_first, "secret")
end

private def post(body : String, path : String = "/secret", host : String = HOST, origin : String? = "http://#{HOST}") : HTTP::Request
  headers = HTTP::Headers{"Host" => host, "Content-Length" => body.bytesize.to_s}
  headers["Origin"] = origin if origin
  HTTP::Request.new("POST", path, headers, body)
end

private def saved_allow_list : Array(String)
  JSON.parse(File.read(".claude/settings.json"))["permissions"]["allow"].as_a.map(&.as_s)
end

describe AmberCLI::Agent::AgentPermission do
  it "writes the command as a Claude Code entry" do
    AmberCLI::Agent::LIST_OF_AGENT_PERMISSIONS.first.rule.should eq("Bash(amber-lsp lookup *)")
  end
end

describe AmberCLI::Agent::AgentPermissionChoices do
  it "orders the entries like the page" do
    permissions = AmberCLI::Agent::LIST_OF_AGENT_PERMISSIONS
    Choices.new([permissions[3], permissions[0]]).list_of_allowed_rules.should eq(["Bash(amber-lsp lookup *)", "Bash(crystal-alpha spec *)"])
  end

  it "starts with looking up, building, tidying and testing" do
    Choices.at_first.list_of_allowed_rules.should eq([
      "Bash(amber-lsp lookup *)", "Bash(crystal-alpha watch *)", "Bash(crystal-alpha tool format *)", "Bash(crystal-alpha spec *)",
    ])
  end

  describe ".from_names" do
    it "reads a name that comes twice once" do
      Choices.from_names(["tests", "tests"]).list_of_allowed_rules.should eq(["Bash(crystal-alpha spec *)"])
    end

    context "at the boundary with no name" do
      it "allows nothing" do
        Choices.from_names([] of String).list_of_allowed_rules.should be_empty
      end
    end

    context "just past the boundary with an eighth name" do
      it "names the seven" do
        expect_raises(PermissionsError, "'deploy' #{NAMES_HELP}") { Choices.from_names(["tests", "deploy"]) }
      end
    end
  end

  describe ".from_option" do
    it "reads names around commas and spaces" do
      Choices.from_option("lookup, tests").list_of_allowed_rules.should eq(["Bash(amber-lsp lookup *)", "Bash(crystal-alpha spec *)"])
    end

    context "at the boundary with all and none" do
      it "switches seven and zero on" do
        Choices.from_option("all").list_of_allowed_rules.size.should eq(7)
        Choices.from_option("none").list_of_allowed_rules.size.should eq(0)
      end
    end

    context "just past the boundary with an empty list, or all beside a name" do
      it "names the seven" do
        expect_raises(PermissionsError, "'' #{NAMES_HELP}") { Choices.from_option("") }
        expect_raises(PermissionsError, "'all' #{NAMES_HELP}") { Choices.from_option("all,tests") }
      end
    end
  end

  describe ".load" do
    it "reads entries in any order" do
      within_project do |root|
        Dir.mkdir(".amber")
        File.write(Choices::FILE_PATH, %({"allow":["Bash(minecart install *)","Bash(amber-lsp lookup *)"]}))
        Choices.load(root).list_of_allowed_rules.should eq(["Bash(amber-lsp lookup *)", "Bash(minecart install *)"])
      end
    end

    context "at the boundary with an empty list or no file" do
      it "keeps everything off, or starts with four on" do
        within_project do |root|
          Choices.load(root).list_of_allowed_rules.size.should eq(4)
          Dir.mkdir(".amber")
          File.write(Choices::FILE_PATH, %({"allow":[]}))
          Choices.load(root).list_of_allowed_rules.should be_empty
        end
      end
    end

    context "just past the boundary with content that is not a choice" do
      it "names the file and the problem" do
        within_project do |root|
          Dir.mkdir(".amber")
          {
            %({"allow":["Bash(rm *)"]}) => "#{Choices::FILE_PATH} holds an entry this page does not know: Bash(rm *). Remove it and try again.",
            %({"allow":[],"deny":[]})   => "#{Choices::FILE_PATH} cannot be read: Unknown JSON attribute: deny. Repair or delete it and try again.",
            %({})                       => "#{Choices::FILE_PATH} cannot be read: Missing JSON attribute: allow. Repair or delete it and try again.",
            %({"allow":["Bash)          => "#{Choices::FILE_PATH} cannot be read: Unterminated string at line 1, column 16. Repair or delete it and try again.",
          }.each do |content, message|
            File.write(Choices::FILE_PATH, content)
            expect_raises(PermissionsError, message) { Choices.load(root) }
          end
          File.delete(Choices::FILE_PATH)
          Dir.mkdir(Choices::FILE_PATH)
          expect_raises(PermissionsError, "#{Choices::FILE_PATH} cannot be read: ") { Choices.load(root) }
        end
      end
    end
  end

  describe "#allows?" do
    it "finds a switch that is on" do
      Choices.at_first.allows?(AmberCLI::Agent::LIST_OF_AGENT_PERMISSIONS.first).should be_true
    end

    context "at the boundary with the last switch that starts on" do
      it "finds it" do
        Choices.at_first.allows?(AmberCLI::Agent::LIST_OF_AGENT_PERMISSIONS[3]).should be_true
      end
    end

    context "just past the boundary with the first switch that starts off" do
      it "does not find it" do
        Choices.at_first.allows?(AmberCLI::Agent::LIST_OF_AGENT_PERMISSIONS[4]).should be_false
      end
    end
  end
end

describe AmberCLI::Agent::ApplyAgentPermissions do
  describe ".decided_by_a_switch?" do
    it "knows the entries of the switches and of setup:agent" do
      ["Bash(minecart install *)", "Bash(crystal-alpha spec)", "Bash(crystal-alpha watch src/app.cr)", "Bash(amber setup:agent)"].each do |rule|
        AmberCLI::Agent::ApplyAgentPermissions.decided_by_a_switch?(rule).should be_true
      end
    end

    context "at the boundary with the shortest file name" do
      it "still belongs to the switch" do
        AmberCLI::Agent::ApplyAgentPermissions.decided_by_a_switch?("Bash(crystal-alpha watch a.cr)").should be_true
      end
    end

    context "just past the boundary with an option, a wildcard or another file" do
      it "belongs to the owner" do
        ["Bash(crystal-alpha watch a.cr --run b.cr)", "Bash(crystal-alpha watch src/*.cr)", "Bash(crystal-alpha watch a.txt)", "Bash(crystal-alpha spec a.cr)", "Read"].each do |rule|
          AmberCLI::Agent::ApplyAgentPermissions.decided_by_a_switch?(rule).should be_false
        end
      end
    end
  end

  describe "#perform" do
    it "replaces the entries of setup:agent and keeps the owner's" do
      settings = %({"permissions":{"allow":["Read","Bash(crystal-alpha spec)","Bash(amber setup:agent)"],"deny":["Write"]}})
      JSON.parse(AmberCLI::Agent::ApplyAgentPermissions.new(settings, Choices.from_names(["tests"])).perform)
        .should eq(JSON.parse(%({"permissions":{"allow":["Read","Bash(crystal-alpha spec *)"],"deny":["Write"]}})))
    end

    context "at the boundary without settings" do
      it "starts a file" do
        AmberCLI::Agent::ApplyAgentPermissions.new("", Choices.from_names(["tests"])).perform
          .should eq(%({\n  "permissions": {\n    "allow": [\n      "Bash(crystal-alpha spec *)"\n    ]\n  }\n}\n))
      end
    end

    context "just past the boundary with settings that are cut off" do
      it "raises instead of starting over" do
        expect_raises(JSON::ParseException, "Unterminated string at line 1, column 10") do
          AmberCLI::Agent::ApplyAgentPermissions.new(%({"permiss), Choices.at_first).perform
        end
      end
    end
  end
end

describe AmberCLI::Agent::SaveAgentPermissions do
  describe "#perform" do
    it "writes the project's file and Claude Code's settings" do
      within_project do |root|
        AmberCLI::Agent::SaveAgentPermissions.new(root, Choices.from_names(["tests"])).perform
        File.read(Choices::FILE_PATH).should eq(%({\n  "allow": [\n    "Bash(crystal-alpha spec *)"\n  ]\n}\n))
        saved_allow_list.should eq(["Bash(crystal-alpha spec *)"])
      end
    end

    context "at the boundary with nothing switched on" do
      it "takes back what an earlier save allowed" do
        within_project do |root|
          AmberCLI::Agent::SaveAgentPermissions.new(root, Choices.from_option("all")).perform
          saved_allow_list.size.should eq(7)
          AmberCLI::Agent::SaveAgentPermissions.new(root, Choices.from_option("none")).perform
          saved_allow_list.should be_empty
        end
      end
    end

    context "just past the boundary with settings that cannot be read" do
      it "names the file and saves nothing" do
        within_project do |root|
          Dir.mkdir(".claude")
          File.write(".claude/settings.json", %({"permissions":{"allow":false}}))
          expect_raises(PermissionsError, ".claude/settings.json cannot be read: Expected BeginArray but was Bool at line 1, column 30. Repair it and save again. Nothing was saved.") do
            AmberCLI::Agent::SaveAgentPermissions.new(root, Choices.at_first).perform
          end
          File.exists?(Choices::FILE_PATH).should be_false
        end
      end
    end

    context "just past the boundary with settings that cannot be written" do
      it "puts the project's file back" do
        within_project do |root|
          File.write(".claude", "a file where the folder should be")
          2.times do |round|
            previous_content = round == 0 ? nil : %({"allow":[]})
            File.write(Choices::FILE_PATH, previous_content) if previous_content
            expect_raises(PermissionsError, ". Nothing was saved.") do
              AmberCLI::Agent::SaveAgentPermissions.new(root, Choices.at_first).perform
            end
            (File.read(Choices::FILE_PATH) if File.exists?(Choices::FILE_PATH)).should eq(previous_content)
          end
        end
      end
    end
  end
end

describe AmberCLI::Agent::AgentPermissionsPage do
  describe "#answer" do
    it "reads the switches the page sends" do
      answer = page.answer(post("allow=lookup&allow=install"), HOST)
      answer.status.should eq(HTTP::Status::OK)
      answer.choices.try(&.list_of_allowed_rules).should eq(["Bash(amber-lsp lookup *)", "Bash(minecart install *)"])
    end

    it "opens with the secret address" do
      page.answer(HTTP::Request.new("GET", "/secret", HTTP::Headers{"Host" => HOST}), HOST).should eq(PageAnswer.new(:ok))
    end

    context "at the boundary with no switch on, and with 1,024 bytes" do
      it "reads both" do
        page.answer(post(""), HOST).choices.try(&.list_of_allowed_rules).should eq([] of String)
        longest_body = "allow=tests&".ljust(1024, '&')
        page.answer(post(longest_body), HOST).choices.try(&.list_of_allowed_rules).should eq(["Bash(crystal-alpha spec *)"])
      end
    end

    context "just past the boundary" do
      it "refuses each request that the page itself never sends, with its reason" do
        exact_address = "Open the exact address that amber setup:permissions printed."
        only_this_page = "Only this page can save the choices."
        cut_off = HTTP::Request.from_io(IO::Memory.new("POST /secret HTTP/1.1\r\nHost: #{HOST}\r\nOrigin: http://#{HOST}\r\nContent-Length: 12\r\n\r\nallow=tes")).as(HTTP::Request)
        without_a_size = post("allow=tests")
        without_a_size.headers.delete("Content-Length")
        {
          post("allow=tests", host: "evil.example:4000") => PageAnswer.new(:forbidden, exact_address),
          post("allow=tests", host: "localhost:4000") => PageAnswer.new(:forbidden, exact_address),
          post("allow=tests", path: "/secreT") => PageAnswer.new(:not_found, exact_address),
          post("allow=tests", path: "/") => PageAnswer.new(:not_found, exact_address),
          post("allow=tests", origin: "https://evil.example") => PageAnswer.new(:forbidden, only_this_page),
          post("allow=tests", origin: "null") => PageAnswer.new(:forbidden, only_this_page),
          post("allow=tests", origin: nil) => PageAnswer.new(:forbidden, only_this_page),
          HTTP::Request.new("PUT", "/secret", HTTP::Headers{"Host" => HOST}) => PageAnswer.new(:method_not_allowed, "This page only opens and saves."),
          post("allow=tests&".ljust(1025, '&')) => PageAnswer.new(:payload_too_large, "The page sent more than 1024 bytes."),
          cut_off => PageAnswer.new(:bad_request, "The choices did not arrive in full."),
          without_a_size => PageAnswer.new(:bad_request, "The choices did not arrive in full."),
          post("deny=tests") => PageAnswer.new(:bad_request, "The page sent an unknown field."),
          post("allow=deploy") => PageAnswer.new(:bad_request, "'deploy' #{NAMES_HELP}"),
        }.each do |request, expected|
          answer = page.answer(request, HOST)
          answer.should eq(expected)
          answer.choices.should be_nil
        end
      end
    end
  end

  describe "#render" do
    it "shows the name of the project, each switch with its command, and the first four on" do
      html = String.build { |io| page.render(PageAnswer.new(:ok), io) }
      html.should contain("<title>home_garage: what may your agent do without asking?</title>")
      html.should contain("<span>Install libraries</span><code>minecart install *</code>")
      html.scan(" checked>").size.should eq(4)
    end

    context "at the boundary with a save that failed" do
      it "keeps the person's switches and says why" do
        html = String.build { |io| page.render(PageAnswer.new(:internal_server_error, "Disk <full>", Choices.from_names(["install"])), io) }
        html.should contain(%(<p class="problem" role="alert">Disk &lt;full&gt;</p>))
        html.scan(/value="([a-z]+)"[^>]* checked>/).map(&.[1]).should eq(["install"])
      end
    end

    context "just past the boundary for a stranger" do
      it "shows neither the switches nor the name in its raw form" do
        page = Page.new(Dir.current, "<b>x", Choices.at_first, "secret")
        [HTTP::Status::FORBIDDEN, HTTP::Status::NOT_FOUND, HTTP::Status::METHOD_NOT_ALLOWED].each do |status|
          html = String.build { |io| page.render(PageAnswer.new(status, "Why"), io) }
          html.should contain("<p>Why</p>")
          html.should_not contain("<form")
          html.should_not contain("<b>x")
          html.should_not contain("secret")
        end
      end
    end
  end

  describe "#run" do
    it "serves on this computer, saves once and ends" do
      within_project do |root|
        page_address = ""
        choices = page(root).run(10.seconds) do |address|
          page_address = address
          address.should match(/\Ahttp:\/\/127\.0\.0\.1:\d+\/secret\z/)
          opened = HTTP::Client.get(address)
          opened.status_code.should eq(200)
          opened.headers["Cache-Control"].should eq("no-store")
          opened.headers["Referrer-Policy"].should eq("same-origin")
          opened.headers["X-Content-Type-Options"].should eq("nosniff")
          opened.headers["Content-Security-Policy"].should contain("default-src 'none'")
          opened.headers["Content-Security-Policy"].should contain("frame-ancestors 'none'")
          HTTP::Client.put(address).headers["Allow"].should eq("GET, POST")
          HTTP::Client.post(address, body: "allow=install").status_code.should eq(403)
          File.exists?(Choices::FILE_PATH).should be_false
          saved = HTTP::Client.post(address, HTTP::Headers{"Origin" => address.rchop("/secret")}, "allow=tests")
          saved.status_code.should eq(200)
          saved.body.should contain("Saved. You can close this page.")
        end
        choices.try(&.list_of_allowed_rules).should eq(["Bash(crystal-alpha spec *)"])
        saved_allow_list.should eq(["Bash(crystal-alpha spec *)"])
        expect_raises(Socket::ConnectError, "Error connecting to '127.0.0.1:") { HTTP::Client.get(page_address) }
      end
    end

    context "at the boundary with a save after one that failed" do
      it "stays open until the settings are repaired" do
        within_project do |root|
          Dir.mkdir(".claude")
          File.write(".claude/settings.json", "{")
          choices = page(root).run(10.seconds) do |address|
            headers = HTTP::Headers{"Origin" => address.rchop("/secret")}
            failed = HTTP::Client.post(address, headers, "allow=install")
            failed.status_code.should eq(500)
            failed.body.scan(/value="([a-z]+)"[^>]* checked>/).map(&.[1]).should eq(["install"])
            failed.body.should contain(".claude/settings.json cannot be read")
            File.write(".claude/settings.json", "{}")
            HTTP::Client.post(address, headers, "allow=tests").status_code.should eq(200)
          end
          choices.try(&.list_of_allowed_rules).should eq(["Bash(crystal-alpha spec *)"])
        end
      end
    end

    context "just past the boundary when nobody saves in time" do
      it "returns nil and leaves the project as it was" do
        within_project do |root|
          page(root).run(20.milliseconds) { |address| HTTP::Client.get(address) }.should be_nil
          Dir.children(root).should eq(["shard.yml"])
        end
      end
    end
  end
end

describe AmberCLI::Commands::SetupPermissionsCommand do
  it "is found by both names" do
    AmberCLI::Core::CommandRegistry.find_command("setup:permissions").should eq(AmberCLI::Commands::SetupPermissionsCommand)
    AmberCLI::Core::CommandRegistry.find_command("permissions").should eq(AmberCLI::Commands::SetupPermissionsCommand)
  end

  it "lists the seven names" do
    help = AmberCLI::Commands::SetupPermissionsCommand.new("setup:permissions").help_description
    AmberCLI::Agent::LIST_OF_AGENT_PERMISSIONS.each { |permission| help.should contain("\n  #{permission.choice_name} ") }
  end

  describe "#setup_command_options" do
    it "takes names for --allow" do
      within_project { run_command(["--allow", "tests"]) && saved_allow_list.should eq(["Bash(crystal-alpha spec *)"]) }
    end

    context "at the boundary with a single name" do
      it "allows only that one" do
        within_project { run_command(["--allow", "lookup"]) && saved_allow_list.should eq(["Bash(amber-lsp lookup *)"]) }
      end
    end

    context "just past the boundary with --allow and no names" do
      it "shows how to write them" do
        within_project do
          command = RecordPermissionsMessages.new("setup:permissions")
          expect_raises(StoppedWithFailure, "status 1") { command.parse_and_execute(["--allow"]) }
          command.list_of_messages.should eq(["Error: --allow needs names, such as --allow lookup,tests"])
        end
      end
    end
  end

  describe "#perform" do
    it "opens the page, saves what the person chose and reports it" do
      within_project do
        command = RecordPermissionsMessages.new("setup:permissions", Dir.current, 10.seconds)
        command.act_as_browser = ->(address : String) do
          HTTP::Client.get(address).body.should contain("home_garage")
          HTTP::Client.post(address, HTTP::Headers{"Origin" => address.rpartition('/').first}, "allow=tests")
          nil
        end
        command.perform.should be_true
        command.list_of_messages.should eq([
          "Choose on this page, then press Save:\n  #{command.list_of_opened_addresses.first}",
          "Saved in .amber/agent_permissions.json and .claude/settings.json.",
          "  asks     lookup    amber-lsp lookup *",
          "  asks     watch     crystal-alpha watch *",
          "  asks     format    crystal-alpha tool format *",
          "  allowed  tests     crystal-alpha spec *",
          "  asks     generate  amber generate *",
          "  asks     migrate   amber database migrate *",
          "  asks     install   minecart install *",
        ])
      end
    end

    it "shows what the page starts with, and what was chosen" do
      within_project do
        first_list = run_command(["--list"]).list_of_messages
        first_list.first.should eq("Nothing is chosen yet. The page starts with:")
        first_list.count(&.starts_with?("  allowed")).should eq(4)
        Dir.children(".").should eq(["shard.yml"])
        run_command(["--allow", "none"])
        second_list = run_command(["--list"]).list_of_messages
        second_list.first.should eq("Chosen for this project:")
        second_list.count(&.starts_with?("  allowed")).should eq(0)
      end
    end

    context "at the boundary with a project that has no name" do
      it "shows the name of its folder" do
        SpecHelper.within_temp_directory do |root|
          File.write("shard.yml", "version: 0.1.0\n")
          command = RecordPermissionsMessages.new("setup:permissions", Dir.current, 20.milliseconds)
          command.act_as_browser = ->(address : String) { HTTP::Client.get(address).body.should contain(%(<div class="project">#{File.basename(root)}</div>)); nil }
          command.perform.should be_false
        end
      end
    end

    context "just past the boundary with a saved file that cannot be read" do
      it "opens no page and names the file" do
        within_project do
          Dir.mkdir(".amber")
          File.write(Choices::FILE_PATH, "[]")
          command = RecordPermissionsMessages.new("setup:permissions", Dir.current, 10.seconds)
          command.perform.should be_false
          command.list_of_opened_addresses.should be_empty
          command.list_of_messages.first.should start_with("Error: .amber/agent_permissions.json cannot be read: ")
        end
      end
    end
  end

  describe "#execute" do
    it "leaves the browser closed with --no-open" do
      within_project do
        command = RecordPermissionsMessages.new("setup:permissions", Dir.current, 20.milliseconds)
        expect_raises(StoppedWithFailure, "status 1") { command.parse_and_execute(["--no-open"]) }
        command.list_of_opened_addresses.should be_empty
        command.list_of_messages.first.should start_with("Choose on this page, then press Save:\n  http://127.0.0.1:")
      end
    end

    context "at the boundary with the time a person has" do
      it "waits 30 minutes" do
        AmberCLI::Commands::SetupPermissionsCommand.new("setup:permissions").wait_limit.should eq(30.minutes)
      end
    end

    context "just past the boundary" do
      it "ends with status 1 and the reason" do
        within_project do
          expect_raises(StoppedWithFailure, "status 1") { run_command(["--list", "--allow", "deploy"]) }
          failed_messages([] of String, 20.milliseconds).last.should eq("Error: Nobody pressed Save within 0 minutes. Nothing was saved.")
          failed_messages(["tests"]).should eq(["Error: Unknown argument tests. Write names after --allow, such as --allow lookup,tests."])
          failed_messages(["--allow", "deploy"]).should eq(["Error: 'deploy' #{NAMES_HELP}"])
          File.write("shard.yml", "name: [")
          failed_messages(["--list"]).first.should start_with("Error: shard.yml cannot be read: ")
          File.delete("shard.yml")
          failed_messages(["--list"]).should eq(["Error: Run amber setup:permissions in the folder of your project, the one with shard.yml."])
          Dir.children(".").should be_empty
        end
      end
    end
  end
end

describe "amber setup:agent after a choice" do
  it "adds no entry, while a project without a choice gets its five" do
    within_project do
      Dir.mkdir("src")
      File.write("src/home_garage.cr", "")
      AmberCLI::Commands::SetupAgentCommand.new("setup:agent").execute
      saved_allow_list.should eq([
        "Bash(amber-lsp lookup *)", "Bash(crystal-alpha tool format *)", "Bash(crystal-alpha watch src/home_garage.cr)",
        "Bash(crystal-alpha spec)", "Bash(amber setup:agent)",
      ])

      run_command(["--allow", "none"])
      saved_allow_list.should be_empty
      AmberCLI::Commands::SetupAgentCommand.new("setup:agent").execute
      saved_allow_list.should be_empty
      File.read(".claude/settings.json").should contain("amber-agent-hook")
    end
  end

  it "tells the agent how to fill in the choices" do
    AmberCLI::Agent::AgentSetupGuidance.instructions("src/app.cr", "Lookup").should contain("`amber setup:permissions --allow NAMES`")
  end
end
