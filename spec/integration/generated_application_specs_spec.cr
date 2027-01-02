require "../amber_cli_spec"
require "./spec_helper"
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
    SpecHelper.within_temp_directory do |temp_dir|
      application_path = File.join(temp_dir, "generated_app")
      Integration::InstallApplicationDependencies.create_application(application_path)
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

# Exercises both form parsers in the same generated application and spec binary.
private INVOICE_EXAMPLES = <<-'CRYSTAL'
  describe InvoiceController do
    before_each do
      Invoice.clear
      Components::Cache.configure(&.use_memory_cache)
    end

    {"POST", "PUT"}.each do |verb|
      {"application/x-www-form-urlencoded", "multipart/form-data"}.each do |encoding|
        {
          {"discount", "", nil},
          {"fee", "", nil},
          {"subtotal", "", "Field 'subtotal' is required"},
          {"total", "", "Field 'total' is required"},
          {"total_currency", "", "Field 'total_currency' is required"},
          {"total", nil, "Field 'total' is required"},
          {"subtotal", "1.2.3", "is not an exact decimal number"},
          {"total", "1.2.3", "is not an exact decimal number"},
          {"discount", "1.2.3", "is not an exact decimal number"},
          {"fee", "1.2.3", "is not an exact decimal number"},
        }.each do |field, value, message|
          it "#{verb} #{encoding} with #{field}=#{value.inspect}" do
            values = {"subtotal" => "12.50", "total" => "10.00", "total_currency" => "EUR",
                      "discount" => "2.5", "fee" => "1.20", "fee_currency" => "EUR"}
            value ? (values[field] = value) : values.delete(field)
            saved = create_sample_invoice if verb == "PUT" || message
            form_path = verb == "PUT" && saved ? "/invoices/#{saved.id}/edit" : "/invoices/new"
            if encoding == "multipart/form-data"
              output = IO::Memory.new
              form = HTTP::FormData::Builder.new(output)
              values.each { |key, text| form.field(key, text) }
              form.finish
              headers = csrf_headers(form_path, form.content_type)
              body = output.to_s
            else
              headers = csrf_headers(form_path, encoding)
              body = HTTP::Params.encode(values)
            end
            response = if verb == "PUT" && saved
                         put("/invoices/#{saved.id}", body: body, headers: headers)
                       else
                         post("/invoices", body: body, headers: headers)
                       end

            if message
              response.status_code.should eq(422)
              response.body.should contain("<li>#{field}: #{HTML.escape(message)}</li>")
              response.body.scan("<li>#{field}: ").size.should eq(1)
              fail "Missing initial invoice" unless saved
              Invoice.all.to_a.map { |row| {row.id, row.subtotal, row.total, row.discount, row.fee} }
                .should eq([{saved.id, saved.subtotal, saved.total, saved.discount, saved.fee}])
            else
              assert_response_redirect(response)
              rows = Invoice.all.to_a
              rows.size.should eq(1)
              row = rows.first
              row.id.should eq(saved.id) if saved
              row.subtotal.should eq(Grant::Decimal128.parse("12.50"))
              row.total.should eq(Grant::Money.new(Grant::Decimal128.parse("10.00"), "EUR"))
              row.discount.should eq(field == "discount" ? nil : Grant::Decimal128.parse("2.5"))
              row.fee.should eq(field == "fee" ? nil : Grant::Money.new(Grant::Decimal128.parse("1.20"), "EUR"))
            end
          end
        end
      end
    end
  end
  CRYSTAL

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

# Reads the same inventory used by the generator before it writes a file.
private class ReadReservedNames < AmberCLI::Commands::GenerateCommand
  # Returns the model names, excluding the controller's route action.
  def list_of_photo_names : Array(String)
    list_of_reserved_names("photo") - ["serve_photo"]
  end
end

private UPLOAD_EXAMPLES = <<-'CRYSTAL'
  require "log/spec"

  # Subtract the helpers Grant adds to any such column. Keep the column itself.
  class CompareOrdinaryColumn < Grant::Base
    connection primary
    include Gemma::Grant::ModelWithAttachedFiles
    column id : Int64, primary: true
    column photo_data : Gemma::StoredFile?, converter: Gemma::Grant::ConvertAttachedFileForDatabaseColumn, column_type: "TEXT"
  end

  class CompareAttachedFile < Grant::Base
    connection primary
    include Gemma::Grant::ModelWithAttachedFiles
    column id : Int64, primary: true
    has_one_attached_file :photo
  end

  it "reserves exactly the names declared by the pinned single-file macro" do
    list_of_methods = {{ CompareAttachedFile.methods.map(&.name.stringify) }}
    list_of_column_methods = {{ CompareOrdinaryColumn.methods.map(&.name.stringify) }}
    list_of_names = list_of_methods - (list_of_column_methods - ["photo_data"])
    list_of_names.map(&.rstrip("?=")).uniq.sort.should eq(RESERVED_PHOTO_NAMES)
  end

  private def sample_pet_values : Hash(String, String)
    {"first_name" => "Sample", "owner_id" => create_parent_owner.id.to_s, "fee" => "19.99", "fee_currency" => "USD", "price" => "19.99"}
  end

  describe "Two uploads on one record" do
    before_each do
      Pet.clear
      Owner.clear
      Components::Cache.configure(&.use_memory_cache)
    end

    it "checks the visitor even after the owner warms show" do
      form = sample_pet_values
      form["first_name"] = "Restricted"
      assert_response_redirect(submit_pet(form, "photo", pet_png))
      pet = Pet.all.to_a.first
      path = "/pets/#{pet.id}"
      [path, "#{path}/photo", "#{path}/receipt"].each do |url|
        get(url, HTTP::Headers{"X-Test-Owner" => form["owner_id"]}).status_code.should eq(200)
        refused = url == path ? 302 : 404
        get(url, HTTP::Headers{"X-Test-Owner" => "0"}).status_code.should eq(refused)
        get(url).status_code.should eq(refused)
      end
    end

    ["0", nil].each do |visitor|
      %w[edit remove replace invalid destroy].each do |action|
        it "refuses #{action} for #{visitor ? "another owner" : "an anonymous visitor"} and keeps both files" do
          form = sample_pet_values
          form["first_name"] = "Restricted"
          assert_response_redirect(submit_pet(form, "photo", pet_png))
          pet = Pet.all.to_a.first
          path = "/pets/#{pet.id}"
          owner = HTTP::Headers{"X-Test-Owner" => form["owner_id"]}
          get("#{path}/edit", owner).body.should contain("sample.png")

          # Use a public form for a valid session even when edit is private.
          body = IO::Memory.new
          upload = HTTP::FormData::Builder.new(body)
          form["first_name"] = "Changed"
          form["fee"] = "invalid" if action == "invalid"
          form.each { |key, value| upload.field(key, value) }
          upload.field("remove_photo", "1") if action == "remove"
          if action == "replace"
            upload.file("photo", IO::Memory.new("GIF89achanged"), HTTP::FormData::FileMetadata.new(filename: "new.gif"))
          end
          upload.finish
          headers = action == "destroy" ? csrf_headers("/pets/new") : csrf_headers("/pets/new", upload.content_type)
          headers["X-Test-Owner"] = visitor if visitor
          refused = case action
                    when "edit"    then get("#{path}/edit", headers)
                    when "destroy" then delete(path, headers)
                    else                patch(path, body.to_s, headers)
                    end
          refused.status_code.should eq(302)
          refused.redirect_url.should eq("/pets")
          refused.body.should_not contain("sample.png")
          preserved = Pet.find(pet.id) || fail "A refused #{action} deleted the record"
          preserved.first_name.should eq("Restricted")
          get("#{path}/photo", owner).body.should eq(pet_png)
          get("#{path}/receipt", owner).body.should eq("GIF89areceipt")
        end
      end
    end

    it "keeps both attachments and their pages on an invalid parent edit" do
      form = sample_pet_values
      assert_response_redirect(submit_pet(form, "photo", pet_png))
      pet = Pet.all.to_a.first
      path = "/pets/#{pet.id}"
      pages = ["/pets", path]
      original = pages.map { |url| get(url).body }
      form["owner_id"] = "0"
      refused = submit_pet(form, "photo", nil, pet.id, remove_file: true)
      refused.status_code.should eq(422)
      refused.body.should contain("must exist")
      get("#{path}/photo").body.should eq(pet_png)
      get("#{path}/receipt").body.should eq("GIF89areceipt")
      pages.map { |url| get(url).body }.should eq(original)
      Components::Cache.configure(&.use_memory_cache)
      pages.map { |url| get(url).body }.should eq(original)
    end

    it "uses bytes for every supported signature and rejects a truncated or empty file" do
      form = sample_pet_values
      assert_response_redirect(submit_pet(form, "photo", pet_png))
      pet = Pet.all.to_a.first
      url = "/pets/#{pet.id}/photo"
      {pet_png => "image/png", "\xff\xd8\xff" => "image/jpeg", "GIF87a" => "image/gif",
       "RIFF1234WEBP" => "image/webp", "%PDF-1.5" => "application/octet-stream"}.each do |bytes, expected|
        assert_response_redirect(submit_pet(form, "photo", bytes, pet.id))
        response = get(url)
        response.body.should eq(bytes)
        response.headers["Content-Type"].should eq(expected)
        response.headers["Content-Disposition"].should start_with(expected == "application/octet-stream" ? "attachment;" : "inline;")
        ["", "\x89PNG\r\n\x1a"].each do |invalid|
          refused = submit_pet(form, "photo", invalid, pet.id)
          refused.status_code.should eq(422)
          refused.body.should contain("has an invalid content type")
          get(url).body.should eq(bytes)
        end
      end
    end

    it "preserves the extension and quotes at 255 and 256 UTF-8 bytes" do
      form = sample_pet_values
      assert_response_redirect(submit_pet(form, "photo", pet_png))
      pet = Pet.all.to_a.first
      stem = "\"" + "a" * 248_u32
      {stem + "é.png" => stem + "é.png", stem + "aé.png" => stem + "a.png"}.each do |sent, expected|
        assert_response_redirect(submit_pet(form, "photo", pet_png, pet.id, client_filename: sent))
        attachment = Pet.find!(pet.id).photo || fail "Missing photo"
        attachment.original_filename.should eq(expected)
        response = get("/pets/#{pet.id}/photo")
        response.body.should eq(pet_png)
        ascii = expected.gsub(/[^a-zA-Z0-9._-]/, "_")
        response.headers["Content-Disposition"].should eq(%(inline; filename="#{ascii}"; filename*=UTF-8''#{URI.encode_path_segment(expected)}))
      end
    end

    it "returns private misses through the Int64 boundary" do
      assert_response_redirect(submit_pet(sample_pet_values, "photo", pet_png))
      %w[0 9223372036854775807 9223372036854775808].each do |id|
        response = get("/pets/#{id}/photo")
        response.status_code.should eq(404)
        response.headers["Cache-Control"].should eq("private")
        response.headers["X-Content-Type-Options"].should eq("nosniff")
      end
      get("/pets//photo").status_code.should eq(404)
      get("/pets/-9223372036854775809/photo").status_code.should eq(404)
    end

    it "applies preconditions before streaming and changes the validator on replacement" do
      form = sample_pet_values
      assert_response_redirect(submit_pet(form, "photo", pet_png))
      pet = Pet.all.to_a.first
      url = "/pets/#{pet.id}/photo"
      original = get(url)
      tag = original.headers["ETag"]
      date = original.headers["Last-Modified"]
      old = "Thu, 01 Jan 1970 00:00:00 GMT"
      head(url).headers["ETag"].should eq(tag)
      head(url).body.should be_empty
      {
        HTTP::Headers{"If-None-Match" => "*"}                                          => 304,
        HTTP::Headers{"If-None-Match" => %("other", W/#{tag})}                        => 304,
        HTTP::Headers{"If-Modified-Since" => date}                                     => 304,
        HTTP::Headers{"If-None-Match" => %("old"), "If-Modified-Since" => date}        => 200,
        HTTP::Headers{"If-Match" => "W/#{tag}"}                                        => 412,
        HTTP::Headers{"If-Match" => %("other"), "If-None-Match" => "*"}                 => 412,
        HTTP::Headers{"If-Unmodified-Since" => old}                                    => 412,
        HTTP::Headers{"If-Match" => tag, "If-Unmodified-Since" => old}                 => 200,
        HTTP::Headers{"If-Match" => "*", "If-Modified-Since" => "invalid"}             => 200,
      }.each do |headers, status|
        response = get(url, headers)
        response.status_code.should eq(status)
        response.body.should eq(status == 200 ? pet_png : "")
        response.headers["Cache-Control"].should eq("private")
        response.headers["X-Content-Type-Options"].should eq("nosniff")
        head(url, headers).status_code.should eq(status)
        head(url, headers).body.should be_empty
      end
      assert_response_redirect(submit_pet(form, "photo", "GIF89a", pet.id))
      replacement = get(url, HTTP::Headers{"If-None-Match" => tag})
      replacement.headers["ETag"].should_not eq(tag)
      replacement.body.should eq("GIF89a")
    end

    it "enforces the multipart parser budget before model validation" do
      limits = Amber::Configuration::ParamsConfig.new
      limits.max_file_bytes.should eq(67_108_864_i64)
      limits.max_multipart_body_bytes.should eq(134_217_728_i64)
      limits.max_file_bytes = 6_i64
      ["GIF89a", "GIF89a!"].each do |bytes|
        body = IO::Memory.new
        form = HTTP::FormData::Builder.new(body)
        form.file("photo", IO::Memory.new(bytes), HTTP::FormData::FileMetadata.new(filename: "p.gif"))
        form.finish
        request = HTTP::Request.new("POST", "/", HTTP::Headers{"Content-Type" => form.content_type}, body.to_s)
        request.param_budget = Amber::Router::Parsers::ParamBudget.new(limits)
        begin
          if bytes == "GIF89a"
            request.params.files["photo"]?.should_not be_nil
          else
            expect_raises(Amber::Exceptions::ParameterLimitExceeded, "Request parameters exceed the max_file_bytes limit of 6.") do
              request.params.files
            end
          end
        ensure
          request.params.delete_uploaded_files
        end
      end
    end
  end

  # ENOTDIR counts as a missing path in Crystal. Use a definite disk error.
  private class UnavailableUploadStore < Gemma::Storage::FileSystem
    def delete_files_modified_before(cutoff : Time) : UInt64
      raise File::Error.new("Temporary store unavailable", file: absolute_storage_directory)
    end
  end

  describe FormUploads do
    it "chooses each field independently for every pair of edits" do
      edits = {
        {nil, false} => FormUploads::Edit::Keep,
        {nil, true}  => FormUploads::Edit::Replace,
        {"1", false} => FormUploads::Edit::Remove,
        {"1", true}  => FormUploads::Edit::Remove,
        {"0", false} => FormUploads::Edit::Keep,
        {"0", true}  => FormUploads::Edit::Replace,
      }
      edits.each do |left, expected_left|
        edits.each do |right, expected_right|
          {FormUploads.edit_action(*left), FormUploads.edit_action(*right)}.should eq({expected_left, expected_right})
        end
      end
    end

    it "secures old and fresh directories and both stored files" do
      {% unless flag?(:win32) %}
        root = File.tempname("mode-check-", nil)
        begin
          %w[temporary permanent].each do |folder|
            path = File.join(root, folder)
            FormUploads.private_store(root, folder)
            File.info(path).permissions.value.should eq(0o700)
            File.chmod(root, 0o755)
            File.chmod(path, 0o755)
            store = FormUploads.private_store(root, folder)
            File.info(root).permissions.value.should eq(0o700)
            File.info(path).permissions.value.should eq(0o700)
            store.write_file(IO::Memory.new("bytes"), "folder/test")
            File.info(File.join(path, "folder")).permissions.value.should eq(0o700)
            File.info(File.join(path, "folder/test")).permissions.value.should eq(0o600)
          end
        ensure
          FileUtils.rm_r(root)
        end
      {% end %}
    end

    it "refuses a root that is a link, and leaves the folder behind it as it was" do
      {% unless flag?(:win32) %}
        folder = File.tempname("linked-root-", nil)
        Dir.mkdir(folder)
        File.chmod(folder, 0o755)
        link = "#{folder}-link"
        File.symlink(folder, link)
        begin
          expect_raises(ArgumentError, "Upload root #{link} is a symlink") { FormUploads.private_store(link, "permanent") }
          Dir.children(folder).should be_empty
          File.info(folder).permissions.value.should eq(0o755)
        ensure
          File.delete(link)
          Dir.delete(folder)
        end
      {% end %}
    end

    it "sweeps at startup and on each tick with a strict two-day cutoff" do
      store = Gemma.find_storage_named("temporary")
      permanent = Gemma.find_storage_named("permanent")
      unless store.is_a?(Gemma::Storage::FileSystem) && permanent.is_a?(Gemma::Storage::FileSystem)
        fail "Expected the two configured disk stores"
      end
      folder = store.absolute_storage_directory
      saved = File.join(permanent.absolute_storage_directory, "keep")
      stamp = Time.utc(2020, 1, 1)
      File.touch(saved, stamp)
      startup = File.join(folder, "startup")
      File.touch(startup, stamp)
      FormUploads.start_cleanup
      File.exists?(startup).should be_false
      File.exists?(saved).should be_true

      older = File.join(folder, "older")
      exact = File.join(folder, "exact")
      younger = File.join(folder, "younger")
      File.touch(older, stamp - 1.second)
      File.touch(exact, stamp)
      File.touch(younger, stamp + 1.second)
      ticks = [stamp + 2.days, stamp + 3.days]
      FormUploads.run_daily_cleanup do |interval|
        interval.should eq(1.day)
        if ticks.size == 1
          File.exists?(older).should be_false
          File.exists?(exact).should be_true
          File.exists?(younger).should be_true
        end
        ticks.shift?
      end
      File.exists?(exact).should be_false
      File.exists?(younger).should be_false
      File.exists?(saved).should be_true
    end

    it "reports a file error and sweeps again the next day" do
      store = Gemma.find_storage_named("temporary")
      fail "Expected a disk store" unless store.is_a?(Gemma::Storage::FileSystem)
      folder = store.absolute_storage_directory
      path = File.join(folder, "retry")
      stamp = Time.utc(2020, 1, 1)
      File.touch(path, stamp)
      ticks = [stamp + 3.days, stamp + 4.days]
      unavailable = UnavailableUploadStore.new(folder)
      begin
        Gemma.settings.temporary_storage = unavailable
        Log.capture(:error) do |logs|
          FormUploads.run_daily_cleanup do |_interval|
            if ticks.size == 1
              logs.check(:error, "Could not clean temporary uploads")
              File.exists?(path).should be_true
              Gemma.settings.temporary_storage = store
            end
            ticks.shift?
          end
        end
        File.exists?(path).should be_false
      ensure
        Gemma.settings.temporary_storage = store
      end
    end
  end
  CRYSTAL

describe "A generated application" do
  it "serves two independent uploads with one record policy and a daily sweep" do
    GeneratedApplicationSpecs.within_new_application do
      GeneratedApplicationSpecs.generate(%w[model Owner first_name:string:required])
      GeneratedApplicationSpecs.generate(%w[scaffold Pet first_name:string:required owner:reference fee:money price:decimal photo:file:required receipt:file])
      GeneratedApplicationSpecs.migrate_test_database
      controller_path = "src/controllers/pet_controller.cr"
      controller = File.read(controller_path)
      lookup = "Pet.find(record_id) if record_id"
      controller.should contain(lookup)
      visitor_policy = <<-POLICY
        pet = Pet.find(record_id) if record_id
            return unless pet
            return if pet.first_name == "Restricted" && request.headers["X-Test-Owner"]? != pet.owner_id.to_s
            pet
        POLICY
      File.write(controller_path, controller.sub(lookup, visitor_policy))
      path = "spec/controllers/pet_controller_spec.cr"
      list_of_names = ReadReservedNames.new("generate").list_of_photo_names.sort
      File.write(path, "\nprivate RESERVED_PHOTO_NAMES = #{list_of_names.inspect}\n" + UPLOAD_EXAMPLES, mode: "a")
      GeneratedApplicationSpecs.expect_specs_to_end_with("41 examples, 0 failures, 0 errors, 0 pending", [path])
    end
  end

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

  it "refuses a present blank required amount in a JSON resource and a standalone schema" do
    GeneratedApplicationSpecs.within_new_application do
      GeneratedApplicationSpecs.generate(["api", "Charge", "amount:decimal:required"])
      GeneratedApplicationSpecs.generate(["schema", "Payment", "amount:decimal:required"])
      GeneratedApplicationSpecs.migrate_test_database
      File.write("spec/blank_amount_spec.cr", <<-CRYSTAL)
        require "./spec_helper"

        private struct AmountErrors
          include JSON::Serializable
          getter errors : Array(NamedTuple(field: String, code: String, message: String))
        end

        describe "A present blank required amount" do
          expected = [{field: "amount", code: "required_field_missing", message: "Field 'amount' is required"}]

          it "rejects the JSON request before saving" do
            Charge.clear
            response = post_json("/api/charges", {amount: ""})
            assert_response_status(response, 422)
            response.json(AmountErrors).errors.should eq(expected)
            Charge.all.to_a.should be_empty
          end

          it "reports one required field error from the standalone schema" do
            result = PaymentSchema.new({"amount" => JSON::Any.new("")}).validate
            result.errors.map { |error| {field: error.field, code: error.code, message: error.message} }.should eq(expected)
          end
        end
        CRYSTAL
      GeneratedApplicationSpecs.expect_specs_to_end_with("2 examples, 0 failures, 0 errors, 0 pending", ["spec/blank_amount_spec.cr"])
    end
  end

  it "save required and optional decimals and money with and without a file" do
    GeneratedApplicationSpecs.within_new_application do
      GeneratedApplicationSpecs.generate([
        "scaffold", "Invoice", "subtotal:decimal:required", "discount:decimal{2,1}", "total:money:required", "fee:money{3,2}",
      ])
      GeneratedApplicationSpecs.migrate_test_database
      path = "spec/controllers/invoice_controller_spec.cr"
      File.open(path, "a", &.puts("\n#{INVOICE_EXAMPLES}"))
      GeneratedApplicationSpecs.expect_specs_to_end_with("51 examples, 0 failures, 0 errors, 0 pending", [path])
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
