require "../amber_cli_spec"
require "../../src/amber_cli/commands/new_command"
require "../../src/amber_cli/commands/generate"
require "../../src/amber_cli/database/run_database_task"
require "../amber_lsp/spec_helper"

# The specs `amber generate` writes must compile and pass against the pinned
# Amber and Grant. These examples make a new application, generate code into
# it, migrate its test database and run its own spec suite, so the generators
# and the framework cannot drift apart.
module GeneratedApplicationSpecs
  # How a program ended and what it printed. The status is nil when a signal ended it.
  record ProgramResult, exit_status : Int32?, output : String

  # What `amber-lsp check` answers when it has nothing to report.
  CLEAN_CHECK = ProgramResult.new(0, "0 issues (0 blocking, 0 advisory)\n")

  # The compiler that builds the generated application.
  def self.crystal_executable : String
    if compiler = ENV["CRYSTAL"]?
      return compiler
    end
    Process.find_executable("crystal-alpha") || Process.find_executable("crystal") ||
      raise "a Crystal compiler is required to run the generated specs"
  end

  # Makes a new SQLite application with its dependencies installed and yields
  # with its folder as the current directory.
  def self.within_new_application(& : -> Nil) : Nil
    fail "Minecart is required to install the pinned Amber for this spec" unless Process.find_executable("minecart")

    SpecHelper.within_temp_directory do |temp_dir|
      application_path = File.join(temp_dir, "generated_app")
      AmberCLI::Commands::NewCommand.new("new").parse_and_execute([application_path, "--type=web", "--skip-agent-setup"])
      Dir.cd(application_path) { yield }
    end
  end

  # Runs `amber generate` with *list_of_arguments* in the current directory.
  def self.generate(list_of_arguments : Array(String)) : Nil
    AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(list_of_arguments)
  end

  # Applies every migration to the application's test database.
  def self.migrate_test_database : Nil
    run_database_task("migrate")
  end

  # Runs one `amber database` action on the application's test database.
  def self.run_database_task(action : String) : Nil
    AmberCLI::Database::RunDatabaseTask.new(action, "sqlite3:./db/generated_app_test.db", "test", output: IO::Memory.new).perform
  end

  # Adds *list_of_routes* to the session routes, as the generators tell a developer to.
  def self.add_web_routes(list_of_routes : Array(String)) : Nil
    anchor = "  routes :web do\n"
    routes = File.read("config/routes.cr")
    raise "config/routes.cr has no web routes" unless routes.includes?(anchor)
    File.write("config/routes.cr", routes.sub(anchor, anchor + list_of_routes.map { |route| "    #{route}\n" }.join))
  end

  # What `amber-lsp check --all` answers for the application.
  def self.check_application : ProgramResult
    output = IO::Memory.new
    exit_status = AmberLSP::LibraryLint::RunLibraryLintCheck.new(["--all", "--root", Dir.current], output, output).perform
    ProgramResult.new(exit_status, output.to_s)
  end

  # Compiles the application itself, without its specs.
  def self.compile_application : ProgramResult
    output = IO::Memory.new
    status = Process.run(crystal_executable, ["build", "--no-codegen", "--no-color", "src/generated_app.cr"], output: output, error: output)
    ProgramResult.new(status.exit_code?, output.to_s)
  end

  # Compiles and runs the spec files named by *list_of_spec_paths*.
  def self.run_specs(list_of_spec_paths : Array(String)) : ProgramResult
    output = IO::Memory.new
    status = Process.run(crystal_executable, ["spec", "--no-color"] + list_of_spec_paths,
      env: {"AMBER_ENV" => "test"}, output: output, error: output)
    ProgramResult.new(status.exit_code?, output.to_s)
  end

  # Runs the spec files named by *list_of_spec_paths* and fails with what they
  # printed unless they exit with 0 and *summary* is their one summary line.
  def self.expect_specs_to_end_with(summary : String, list_of_spec_paths : Array(String)) : Nil
    result = run_specs(list_of_spec_paths)
    list_of_summaries = result.output.lines.select(/\A\d+ examples, /)
    return if result.exit_status == 0 && list_of_summaries == [summary]

    fail "expected exit status 0 and #{summary.inspect}, got #{result.exit_status.inspect} and #{list_of_summaries}:\n#{result.output}"
  end
end

# Saves a record through the model of a table with a column named `order` and
# finds it again, by its id and by that column.
private ORDER_COLUMN_SPEC = <<-CRYSTAL
  require "../spec_helper"

  describe Pet do
    it "saves and finds a record by its order column" do
      Pet.clear
      Owner.clear
      owner = Owner.new
      owner.save.should be_true
      pet = Pet.new
      pet.order = "first"
      pet.owner_id = owner.id
      pet.save.should be_true

      Pet.find!(pet.id).order.should eq("first")
      Pet.where(order: "first").to_a.map(&.id).should eq([pet.id])
    end
  end
  CRYSTAL

# Asks each action of `ANSWERING_ACTIONS` for its answer.
private ANSWERING_ACTIONS_SPEC = <<-CRYSTAL
  require "../spec_helper"

  describe AnswersController do
    it "answers from render, redirect_to, respond_with and an early halt" do
      rendered = get("/rendered")
      rendered.status_code.should eq(200)
      rendered.body.should contain("This is the rendered action")

      redirected = get("/redirected")
      redirected.status_code.should eq(302)
      redirected.redirect_url.should eq("/")
      redirected.body.should eq("Redirecting to /")

      responded = get("/responded")
      responded.status_code.should eq(200)
      responded.body.should eq(%({"ready":true}))

      opened = get("/halted?open=yes")
      opened.status_code.should eq(200)
      opened.body.should contain("This is the halted action")

      refused = get("/halted")
      refused.status_code.should eq(403)
      refused.body.should eq("Closed")
    end
  end
  CRYSTAL

# What a developer writes into three generated actions; `rendered` stays as generated.
private ANSWERING_ACTIONS = {
  "redirected" => %(    redirect_to "/"),
  "responded"  => %(    respond_with { json({ready: true}.to_json) }),
  "halted"     => %(    return halt!(403, "Closed") unless params["open"]?\n    render("halted.ecr")),
}

# Runs beside the generated channel spec: a visitor that something else connected
# stays in the lobby, and the lobby has room for this visitor and two more. Every
# example of the generated spec has to leave exactly that behind.
private VISITOR_SPEC = <<-CRYSTAL
  require "../spec_helper"

  Amber.settings.websockets.max_subscribers_per_channel = 3
  visitor = ChatSocket.new(HTTP::WebSocket.new(IO::Memory.new), Amber::Testing::ContextBuilder.new.path("/chat").build)

  Spec.before_suite do
    Amber::WebSockets::ClientSockets.add_client_socket(visitor)
    visitor.on_text_bytes(%({"event":"join","topic":"chat:lobby"}).to_slice)
  end

  Spec.after_each do
    visitor.socket.closed?.should be_false
    Amber::WebSockets::ClientSockets.client_sockets.values.map(&.connection_id).should eq([visitor.connection_id])
    Amber::WebSockets::ClientSockets.get_subscribers_for_topic("chat:lobby").values.map(&.connection_id).should eq([visitor.connection_id])
    Amber::WebSockets::ChannelSubscriberCounts.count("chat:lobby").should eq(1)
    Amber::WebSockets::ChannelSubscriberCounts.count("chat:office").should eq(0)
  end

  Spec.after_suite do
    visitor.on_text_bytes(%({"event":"leave","topic":"chat:lobby"}).to_slice)
    Amber::WebSockets::ClientSockets.remove_client_socket(visitor)
    visitor.socket.close
  end

  describe ChatSocket do
    it "refuses a join past the room this suite allows" do
      list_of_streams = Array.new(3) { IO::Memory.new }
      list_of_guests = list_of_streams.map do |stream|
        ChatSocket.new(HTTP::WebSocket.new(stream), Amber::Testing::ContextBuilder.new.path("/chat").build)
      end
      list_of_guests.each { |guest| Amber::WebSockets::ClientSockets.add_client_socket(guest) }
      # The visitor holds the first place: two guests join, the third is refused.
      list_of_members_after_each_join = list_of_guests.map do |guest|
        guest.on_text_bytes(%({"event":"join","topic":"chat:lobby"}).to_slice)
        Amber::WebSockets::ClientSockets.get_subscribers_for_topic("chat:lobby").values.map(&.connection_id).sort
      end
      first_id, second_id, _ = list_of_guests.map(&.connection_id)
      list_of_members_after_each_join.should eq([
        [visitor.connection_id, first_id].sort,
        [visitor.connection_id, first_id, second_id].sort,
        [visitor.connection_id, first_id, second_id].sort,
      ])
      Amber::WebSockets::ChannelSubscriberCounts.count("chat:lobby").should eq(3)
      refusal = %({"event":"join_refused","topic":"chat:lobby","reason":"channel_full"})
      list_of_streams.map(&.to_s.includes?(refusal)).should eq([false, false, true])
    ensure
      list_of_guests.try &.each do |guest|
        guest.on_text_bytes(%({"event":"leave","topic":"chat:lobby"}).to_slice)
        Amber::WebSockets::ClientSockets.remove_client_socket(guest)
        guest.socket.close
      end
    end
  end
  CRYSTAL

# Follows the generated channel spec in its file and asks what its helper leaves
# behind, also when the second of two clients fails while it connects.
private CHANNEL_CLIENTS_SPEC = <<-CRYSTAL

  module Amber::WebSockets::ClientSockets
    class ConnectError < Exception
    end

    # Only the failure example records connections and interrupts the second registration.
    class_property list_of_connections_before_failure : Array(HTTP::WebSocket)? = nil

    def add_client_socket(client_socket)
      previous_def
      return unless list_of_connections = @@list_of_connections_before_failure

      list_of_connections << client_socket.socket
      return unless list_of_connections.size == 2

      list_of_connections.map(&.closed?).should eq([false, false])
      raise ConnectError.new("this client failed while it connected")
    end
  end

  describe ChatChannel do
    it "closes the connection of its client" do
      list_of_connections = [] of HTTP::WebSocket
      with_chat_clients(1_u8) { |list_of_clients| list_of_connections << list_of_clients[0][0].socket }
      list_of_connections.map(&.closed?).should eq([true])
    end

    it "releases both clients when the second one fails while it connects" do
      list_of_connections = [] of HTTP::WebSocket
      Amber::WebSockets::ClientSockets.list_of_connections_before_failure = list_of_connections
      error = expect_raises(Amber::WebSockets::ClientSockets::ConnectError) do
        with_chat_clients(2_u8) { |_| fail "the second client connected" }
      end
      error.message.should eq("this client failed while it connected")
      list_of_connections.map(&.closed?).should eq([true, true])
      list_of_connections[0].same?(list_of_connections[1]).should be_false
    ensure
      Amber::WebSockets::ClientSockets.list_of_connections_before_failure = nil
    end
  end
  CRYSTAL

private def list_of_table_and_index_names : Array(String)
  DB.open("sqlite3:./db/generated_app_test.db") do |database|
    database.query_all("SELECT name FROM sqlite_master WHERE tbl_name = 'pets' AND sql IS NOT NULL ORDER BY name", as: String)
  end
end

describe "A generated application" do
  it "has no finding of amber-lsp check --all before anything is generated" do
    SpecHelper.within_temp_directory do |temp_dir|
      application_path = File.join(temp_dir, "generated_app")
      AmberCLI::Commands::NewCommand.new("new").parse_and_execute([application_path, "--no-deps", "--skip-agent-setup"])
      Dir.cd(application_path) do
        GeneratedApplicationSpecs.check_application.should eq(GeneratedApplicationSpecs::CLEAN_CHECK)
      end
    end
  end

  it "has no finding, compiles and passes its specs after every generator" do
    GeneratedApplicationSpecs.within_new_application do
      {
        ["model", "Owner", "first_name:string"],
        ["scaffold", "Pet", "first_name:string", "owner:reference"],
        ["api", "Toy", "title:string", "price:money"],
        ["controller", "Pages", "index", "show"],
        ["auth", "Member"],
        ["job", "SendDigest", "--queue=mailers"],
        ["mailer", "Digest", "--actions=welcome,notify"],
        ["schema", "Signup", "email:string:required", "age:int32", "fee:money:required", "token:uuid", "owner:reference"],
        ["channel", "Chat"],
        ["migration", "AddStatusToPets"],
      }.each { |list_of_arguments| GeneratedApplicationSpecs.generate(list_of_arguments) }
      GeneratedApplicationSpecs.check_application.should eq(GeneratedApplicationSpecs::CLEAN_CHECK)

      GeneratedApplicationSpecs.add_web_routes([
        %(get "/pages", PagesController, :index),
        %(get "/pages/:id", PagesController, :show),
        %(websocket "/chat", ChatSocket),
      ])
      GeneratedApplicationSpecs.migrate_test_database
      application = GeneratedApplicationSpecs.compile_application
      fail "the application did not compile:\n#{application.output}" unless application.exit_status == 0

      GeneratedApplicationSpecs.expect_specs_to_end_with("58 examples, 0 failures, 0 errors, 2 pending", ["spec"])
    end
  end

  it "keeps the return type of a generated action with a redirect, respond_with or an early halt" do
    GeneratedApplicationSpecs.within_new_application do
      GeneratedApplicationSpecs.generate(["controller", "Answers", "rendered"] + ANSWERING_ACTIONS.keys)
      controller = File.read("src/controllers/answers_controller.cr")
      ANSWERING_ACTIONS.each do |action, body|
        signature = "  def #{action} : String | Int32 | Nil\n"
        generated_action = %(#{signature}    render("#{action}.ecr"))
        controller.should contain(generated_action)
        controller = controller.sub(generated_action, signature + body)
      end
      File.write("src/controllers/answers_controller.cr", controller)
      File.write("spec/controllers/answers_controller_spec.cr", ANSWERING_ACTIONS_SPEC)
      GeneratedApplicationSpecs.add_web_routes(%w[rendered redirected responded halted].map do |action|
        %(get "/#{action}", AnswersController, :#{action})
      end)

      GeneratedApplicationSpecs.expect_specs_to_end_with("1 examples, 0 failures, 0 errors, 0 pending", ["spec/controllers/answers_controller_spec.cr"])
    end
  end
end

describe "The specs of a generated application" do
  it "leave a connected client and the channel's places as they were" do
    GeneratedApplicationSpecs.within_new_application do
      GeneratedApplicationSpecs.generate(["channel", "Chat"])
      File.write("spec/channels/visitor_spec.cr", VISITOR_SPEC)
      File.write("spec/channels/chat_channel_spec.cr", CHANNEL_CLIENTS_SPEC, mode: "a")

      GeneratedApplicationSpecs.expect_specs_to_end_with("8 examples, 0 failures, 0 errors, 0 pending", ["spec/channels"])
    end
  end

  it "have no finding, compile and pass for scaffolds named Item and Case, an API named y and a job named Data" do
    GeneratedApplicationSpecs.within_new_application do
      GeneratedApplicationSpecs.generate(["scaffold", "Item", "first_name:string"])
      GeneratedApplicationSpecs.generate(["scaffold", "Case", "title:string"])
      GeneratedApplicationSpecs.generate(["api", "y", "first_name:string"])
      GeneratedApplicationSpecs.generate(["job", "Data"])
      GeneratedApplicationSpecs.check_application.should eq(GeneratedApplicationSpecs::CLEAN_CHECK)
      File.read("src/controllers/item_controller.cr").should contain("item_record = Item.new")
      File.read("src/controllers/case_controller.cr").should contain("case_record = Case.new")
      File.read("src/controllers/api/y_controller.cr").should contain("y_record = Y.new")
      GeneratedApplicationSpecs.migrate_test_database

      GeneratedApplicationSpecs.expect_specs_to_end_with("36 examples, 0 failures, 0 errors, 0 pending", ["spec"])
    end
  end

  it "compile and pass for an API, and for one named with the single letter y" do
    GeneratedApplicationSpecs.within_new_application do
      GeneratedApplicationSpecs.generate(["api", "Pet", "name:string:required", "adopted:bool"])
      GeneratedApplicationSpecs.generate(["api", "y", "first_name:string"])
      GeneratedApplicationSpecs.migrate_test_database

      GeneratedApplicationSpecs.expect_specs_to_end_with("13 examples, 0 failures, 0 errors, 0 pending", ["spec/controllers"])
    end
  end

  it "compile and pass for a scaffold with a column named order" do
    GeneratedApplicationSpecs.within_new_application do
      GeneratedApplicationSpecs.generate(["model", "Owner", "first_name:string"])
      GeneratedApplicationSpecs.generate(["scaffold", "Pet", "order:string", "owner:reference"])
      File.write("spec/models/pet_order_spec.cr", ORDER_COLUMN_SPEC)

      GeneratedApplicationSpecs.migrate_test_database
      list_of_table_and_index_names.should eq(["index_pets_on_owner_id", "pets"])

      GeneratedApplicationSpecs.expect_specs_to_end_with("15 examples, 0 failures, 0 errors, 0 pending", ["spec/controllers/pet_controller_spec.cr", "spec/models"])

      GeneratedApplicationSpecs.run_database_task("rollback")
      list_of_table_and_index_names.should eq([] of String)
    end
  end

  it "compile and pass for an API, scaffold, model, and schema without fields" do
    GeneratedApplicationSpecs.within_new_application do
      GeneratedApplicationSpecs.generate(["api", "Ping"])
      GeneratedApplicationSpecs.generate(["model", "Stamp"])
      GeneratedApplicationSpecs.generate(["scaffold", "Marker"])
      GeneratedApplicationSpecs.generate(["schema", "Empty"])
      GeneratedApplicationSpecs.check_application.should eq(GeneratedApplicationSpecs::CLEAN_CHECK)
      GeneratedApplicationSpecs.migrate_test_database

      GeneratedApplicationSpecs.expect_specs_to_end_with("22 examples, 0 failures, 0 errors, 0 pending", ["spec/controllers", "spec/models", "spec/schemas"])
    end
  end

  it "compile and pass for an API with only an email field" do
    GeneratedApplicationSpecs.within_new_application do
      GeneratedApplicationSpecs.generate(["api", "Contact", "email:email:required"])
      GeneratedApplicationSpecs.migrate_test_database

      GeneratedApplicationSpecs.expect_specs_to_end_with("7 examples, 0 failures, 0 errors, 0 pending", ["spec/controllers/api_contact_controller_spec.cr", "spec/models"])
    end
  end

  it "save required and optional decimals and money with and without a file" do
    GeneratedApplicationSpecs.within_new_application do
      GeneratedApplicationSpecs.generate([
        "scaffold", "Invoice", "subtotal:decimal:required", "discount:decimal{2,1}", "total:money:required", "fee:money{3,2}",
      ])
      GeneratedApplicationSpecs.migrate_test_database
      GeneratedApplicationSpecs.expect_specs_to_end_with("11 examples, 0 failures, 0 errors, 0 pending", ["spec/controllers/invoice_controller_spec.cr"])
    end
  end

  it "compile and pass for a scaffold with an email field" do
    GeneratedApplicationSpecs.within_new_application do
      GeneratedApplicationSpecs.generate(["scaffold", "Contact", "email:email"])
      GeneratedApplicationSpecs.migrate_test_database

      GeneratedApplicationSpecs.expect_specs_to_end_with("12 examples, 0 failures, 0 errors, 0 pending", ["spec/controllers/contact_controller_spec.cr", "spec/models"])
    end
  end
end
