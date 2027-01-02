require "uuid"
require "../amber_cli_spec"
require "../../src/amber_cli/amber_release"
require "../../src/amber_cli/commands/generate"

# A generate command that raises where the real one ends the process, so an
# example can read how it ended.
private class ExitRaisingGenerateCommand < AmberCLI::Commands::GenerateCommand
  # Raised in place of `exit`; its message holds the status and the last error shown.
  class ExitError < Exception
  end

  @last_error_message = ""
  getter list_of_warnings = [] of String

  protected def warning(message : String) : Nil
    list_of_warnings << message
  end

  protected def error(message : String) : Nil
    @last_error_message = message
  end

  private def exit(status : Int32 = 0) : NoReturn
    raise ExitError.new("exit #{status}: #{@last_error_message}")
  end
end

describe AmberCLI::Commands::GenerateCommand do
  describe "#execute" do
    guide_root = "https://github.com/amberframework/amber/blob/v#{AmberCLI::AmberRelease::VERSION}/docs/guides"

    it "links jobs and mailers to the pinned framework guides" do
      SpecHelper.within_temp_directory do
        AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["job", "Publish"])
        AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["mailer", "Digest"])
        File.read("src/jobs/publish.cr").should contain("#{guide_root}/background-jobs.md")
        File.read("src/mailers/digest_mailer.cr").should contain("#{guide_root}/mailer.md")
      end
    end

    context "at the boundary when both WebSocket files are missing" do
      it "links both files to the pinned WebSocket guide" do
        SpecHelper.within_temp_directory do
          AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["channel", "Chat"])
          File.read("src/channels/chat_channel.cr").should contain("#{guide_root}/websockets.md")
          File.read("src/sockets/chat_socket.cr").should contain("#{guide_root}/websockets.md")
        end
      end
    end

    {
      "Pet"  => "pet = Pet.new",
      "Item" => "item_record = Item.new",
      "y"    => "y_record = Y.new",
      "Re"   => "re_record = Re.new", # its plural, res, is the vague one
      "Case" => "case_record = Case.new",
      "Alia" => "alia_record = Alia.new", # its plural, alias, is the keyword
      "Cast" => "cast = Cast.new",
    }.each do |name, assignment|
      it "names the record of #{name} so that the compiler and library/vague-internal-name accept it" do
        SpecHelper.within_temp_directory do
          AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["model", name])
          File.read("spec/models/#{name.downcase}_spec.cr").should contain("    #{assignment}\n")
        end
      end
    end

    it "names the record of every Crystal keyword so that the parser reads a variable" do
      list_of_keywords = Crystal::Keyword.values.map(&.to_s).reject(&.ends_with?('?'))
      list_of_keywords.should contain("case")
      SpecHelper.within_temp_directory do
        list_of_keywords.each do |keyword|
          model_name = keyword.camelcase
          AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["model", model_name])
          record_name = File.read("spec/models/#{keyword}_spec.cr")[/^ +(\w+) = #{model_name}\.new$/m, 1]
          Crystal::Parser.parse("#{record_name} = 1").as(Crystal::Assign).target.should eq(Crystal::Var.new(record_name))
          Crystal::Parser.parse("[1].each { |#{record_name}| #{record_name}.to_s }").should be_a(Crystal::Call)
        end
      end
    end

    {"uuid", "uuid:required"}.each do |field_type|
      it "gives a #{field_type} field a sample that Amber reads as a UUID" do
        SpecHelper.within_temp_directory do
          AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["schema", "Entry", "email:string:required", "token:#{field_type}"])
          schema_spec = File.read("spec/schemas/entry_schema_spec.cr")
          sample = schema_spec.match!(/"token" => JSON::Any\.new\("([^"]*)"\)/)[1]
          UUID.parse?(sample).to_s.should eq(sample)
        end
      end
    end

    AmberCLI::Commands::GenerateCommand::SCHEMA_TYPE_MAP.each do |field_type, schema_field|
      it "gives a #{field_type} field of a schema a sample of the type #{schema_field[:type]}" do
        SpecHelper.within_temp_directory do
          AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["schema", "Entry", "subject:#{field_type}"])
          sample = File.read("spec/schemas/entry_schema_spec.cr").match!(/"subject(?:_id)?" +=> JSON::Any\.new\((.+)\),\n/)[1]
          form = {"Int32" => /\A1\z/, "Int64" => /\A1_i64\z/, "Float64" => /\A1\.0\z/, "Bool" => /\Afalse\z/}[schema_field[:type]]? || /\A"[^"]+"\z/
          sample.should match(form)
        end
      end
    end

    it "names the list of an API's records so that library/vague-internal-name accepts it" do
      SpecHelper.within_temp_directory do
        AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["api", "Re"])
        File.read("src/controllers/api/re_controller.cr").should contain("    re_records = Re.order(id: :desc).to_a\n")
      end
    end

    {
      [] of String                           => %(schema = EntrySchema.new({"undeclared" => JSON::Any.new("sample")})\n    schema.validate.success?.should be_true),
      ["age:int32"]                          => %(schema = EntrySchema.new({} of String => JSON::Any)\n    schema.validate.success?.should be_true),
      ["email:string:required", "age:int32"] => %(result.failure?.should be_true\n    result.errors.map(&.field).should eq(["email"])),
      ["fee:money:required", "note:string"]  => %(result.failure?.should be_true\n    result.errors.map(&.field).should eq(["fee", "fee_currency"])),
      ["fee:money{USD}:required"]            => %(result.failure?.should be_true\n    result.errors.map(&.field).should eq(["fee"])),
      ["price:decimal:required"]             => %(result.failure?.should be_true\n    result.errors.map(&.field).should eq(["price"])),
    }.each do |list_of_fields, assertion|
      it "writes a schema spec that says what the fields #{list_of_fields} require" do
        SpecHelper.within_temp_directory do
          AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["schema", "Entry"] + list_of_fields)
          schema_spec = File.read("spec/schemas/entry_schema_spec.cr")
          schema_spec.should contain("    #{assertion}\n  end\n")
          Crystal::Parser.parse(schema_spec).should be_a(Crystal::Expressions)
        end
      end
    end

    it "gives the channel hooks that return Nil, as Amber declares them" do
      SpecHelper.within_temp_directory do
        AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["channel", "Chat"])
        list_of_hooks = File.read_lines("src/channels/chat_channel.cr").select(/def handle_/)
        list_of_hooks.should eq [
          "  def handle_joined(client_socket, message) : Nil",
          "  def handle_leave(client_socket : Amber::WebSockets::ClientSocket) : Nil",
          "  def handle_message(client_socket, msg) : Nil",
        ]
      end
    end

    {
      "job"     => {"spec/jobs/pet_spec.cr", ["#perform"]},
      "channel" => {"spec/channels/pet_channel_spec.cr", ["#handle_joined", "#handle_leave", "#handle_message"]},
      "auth"    => {"spec/models/pet_spec.cr", ["#password=", ".authenticate"]},
    }.each do |generator_type, (spec_path, list_of_selectors)|
      it "writes a spec for each public method of a new #{generator_type}" do
        SpecHelper.within_temp_directory do
          AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute([generator_type, "Pet"])
          File.read(spec_path).scan(/describe "([#.][^"]+)" do/).map(&.[1]).should eq(list_of_selectors)
        end
      end
    end

    it "gives a job's perform the return type Nil" do
      SpecHelper.within_temp_directory do
        AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["job", "Publish"])
        File.read_lines("src/jobs/publish.cr").should contain("  def perform : Nil")
      end
    end

    {
      {"controller", "src/controllers/pet_controller.cr", %w[index archive]},
      {"scaffold", "src/controllers/pet_controller.cr", %w[index show new create edit update destroy]},
      {"api", "src/controllers/api/pet_controller.cr", %w[index show create update destroy]},
      {"auth", "src/controllers/session_controller.cr", %w[new create destroy]},
      {"auth", "src/controllers/registration_controller.cr", %w[new create]},
    }.each do |generator_type, controller_path, list_of_actions|
      it "gives every action in #{controller_path} from the #{generator_type} generator one return type" do
        SpecHelper.within_temp_directory do
          list_of_arguments = [generator_type, "Pet"]
          list_of_arguments.concat(list_of_actions) if generator_type == "controller"
          AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(list_of_arguments)

          list_of_definitions = File.read_lines(controller_path).map(&.strip).select(&.starts_with?("def "))
          list_of_definitions.should eq(list_of_actions.map { |action| "def #{action} : String | Int32 | Nil" })
        end
      end
    end

    context "just past the boundary when a channel already exists" do
      it "adds the guide only to the missing socket" do
        SpecHelper.within_temp_directory do
          Dir.mkdir_p("src/channels")
          File.write("src/channels/chat_channel.cr", "# Custom channel\n")
          AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["channel", "Chat"])
          File.read("src/channels/chat_channel.cr").should_not contain(guide_root)
          File.read("src/sockets/chat_socket.cr").should contain("#{guide_root}/websockets.md")
        end
      end
    end
  end

  it "uses ECR and does not double-pluralize controller route guidance" do
    SpecHelper.within_temp_directory do
      File.write(".amber.yml", "template: ecr\n")

      command = AmberCLI::Commands::GenerateCommand.new("generate")
      command.parse_and_execute(["controller", "Posts", "index", "show"])

      File.exists?("src/views/posts/index.ecr").should be_true
      spec = File.read("spec/controllers/posts_controller_spec.cr")
      spec.should contain("GET /posts")
      spec.should contain("GET /posts/1")
      spec.should_not contain("postses")
    end
  end

  it "generates mailer ECR rendering against the Amber V2 mailer API" do
    SpecHelper.within_temp_directory do
      command = AmberCLI::Commands::GenerateCommand.new("generate")
      command.parse_and_execute(["mailer", "Digest", "--actions=weekly"])

      mailer = File.read("src/mailers/digest_mailer.cr")
      mailer.should contain(%(ECR.render("src/views/digest_mailer/weekly.ecr")))
      mailer.should_not contain("    render(\"src/views")
      File.exists?("src/views/digest_mailer/weekly.ecr").should be_true
    end
  end

  it "generates a database-backed ECR scaffold that is ready to migrate" do
    SpecHelper.within_temp_directory do
      File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")
      Dir.mkdir_p("config")
      File.write("config/routes.cr", <<-CRYSTAL)
        Amber::Server.configure do |app|
          routes :web do
          end
        end
        CRYSTAL

      command = AmberCLI::Commands::GenerateCommand.new("generate")
      command.parse_and_execute([
        "scaffold",
        "Pet",
        "name:string:required",
        "species:string:required",
        "adopted:bool",
      ])

      File.read("src/models/pet.cr").should contain("class Pet < Grant::Base")
      File.read("src/models/pet.cr").should contain("column adopted : Bool?")

      migration = Dir.glob("db/migrations/*_create_pets.sql").first
      File.read(migration).should contain("-- +micrate Up")
      File.read(migration).should contain(%(CREATE TABLE IF NOT EXISTS "pets"))
      File.read(migration).should contain("-- +micrate Down")

      File.read("config/routes.cr").should contain(%(resources "/pets", PetController))
      schema = File.read("src/schemas/pet_schema.cr")
      schema.should contain("https://github.com/amberframework/amber/blob/v#{AmberCLI::AmberRelease::VERSION}/docs/guides/schema-api.md")
      schema.should contain(%(content_type "application/x-www-form-urlencoded", "multipart/form-data"\n))
      File.read("spec/controllers/pet_controller_spec.cr").should contain(%(it "accepts the form when a browser sends files with it" do))

      controller = File.read("src/controllers/pet_controller.cr")
      controller.should contain("schema :create, PetSchema")
      controller.should contain("schema :update, PetSchema")
      controller.should contain("validated_as(PetSchema)")
      controller.should contain("schema.adopted")
      controller.should_not contain("schema.adopted.not_nil!")
      controller.should contain("handle_schema_validation_failure")
      controller.should contain(%(context.content = render("new.ecr")))
      controller.should_not contain("PetSchema.new(merge_request_data)")
      File.read("src/views/pet/new.ecr").should contain(%(render(partial: "_form.ecr")))
      File.read("src/views/pet/_form.ecr").should contain(%(hidden_field("_method", "PATCH")))
      File.read("src/views/pet/_form.ecr").should contain(%(checkbox("adopted", checked: @pet.adopted? || false, value: "true")))
    end
  end

  it "generates schemas with the executable controller contract as the primary path" do
    SpecHelper.within_temp_directory do
      command = AmberCLI::Commands::GenerateCommand.new("generate")
      command.parse_and_execute(["schema", "Post", "title:string:required"])

      schema = File.read("src/schemas/post_schema.cr")
      schema.should contain("https://github.com/amberframework/amber/blob/v#{AmberCLI::AmberRelease::VERSION}/docs/guides/schema-api.md")
      schema.should contain("schema :create, PostSchema")
      schema.should contain("validated_as(PostSchema)")
      schema.should_not contain("PostSchema.new(data)")

      spec = File.read("spec/schemas/post_schema_spec.cr")
      spec.should contain("PostSchema.new(data)")
    end
  end

  it "generates API writes with automatically enforced JSON schemas" do
    SpecHelper.within_temp_directory do
      File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")

      command = ExitRaisingGenerateCommand.new("generate")
      command.parse_and_execute([
        "api",
        "Pet",
        "name:string:required",
        "adopted:bool",
      ])
      command.list_of_warnings.should contain("api generation is a preview surface in this release candidate.")

      schema = File.read("src/schemas/pet_schema.cr")
      schema.should contain(%(content_type "application/json"\n))

      controller = File.read("src/controllers/api/pet_controller.cr")
      controller.should contain("schema :create, PetSchema")
      controller.should contain("schema :update, PetSchema")
      controller.should contain("validated_as(PetSchema)")
      controller.should_not contain("PetSchema.new(merge_request_data)")
    end
  end

  it "adds scaffold routes to Windows-style route files" do
    SpecHelper.within_temp_directory do
      File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")
      Dir.mkdir_p("config")
      File.write("config/routes.cr", "Amber::Server.configure do |app|\r\n  routes :web do\r\n  end\r\nend\r\n")

      command = AmberCLI::Commands::GenerateCommand.new("generate")
      command.parse_and_execute([
        "scaffold",
        "Pet",
        "name:string:required",
      ])

      routes = File.read("config/routes.cr")
      routes.should contain("  routes :web do\r\n    resources \"/pets\", PetController\r\n")
    end
  end

  it "lists scaffold and API records newest first with an explicit order" do
    SpecHelper.within_temp_directory do
      File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")

      AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["scaffold", "Pet", "name:string"])
      AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["api", "Toy", "name:string"])

      File.read("src/controllers/pet_controller.cr").should contain("Pet.order(id: :desc).limit(ROWS_PER_PAGE + 1)")
      File.read("src/controllers/pet_controller.cr").should_not contain("Pet.all.to_a")
      File.read("src/controllers/api/toy_controller.cr").should contain("Toy.order(id: :desc).to_a")
      File.read("src/controllers/api/toy_controller.cr").should_not contain("Toy.all.to_a")
    end
  end

  it "answers scaffold reads from the page cache and clears exactly what a write changed" do
    SpecHelper.within_temp_directory do
      File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")

      AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["scaffold", "Pet", "name:string:required", "adopted:bool"])

      controller = File.read("src/controllers/pet_controller.cr")
      controller.should contain(%(page_cache.answer(context, list_page_key(page_number))))
      controller.should contain(%(page_cache.answer(context, show_page_key(record_id))))
      controller.should contain("clear_pages_after_create")
      controller.should contain("clear_pages_after_update(pet)")
      controller.should contain("clear_pages_after_destroy(pet, list_page_number)")
      controller.should contain("clear_pages_numbered_from")
      controller.should contain("clear_fragments(fragment_keys_of(pet))")
      controller.should contain("per-visitor")

      row = File.read("src/views/pet/_row.ecr")
      row.should contain("escape_text(@pet.name)")
      row.should contain("escape_text(@pet.adopted)")
      File.read("src/views/pet/_details.ecr").should contain("escape_text(@pet.name)")
      File.read("src/components/pet_row.cr").should contain("struct PetRow < Components::StatelessView")
      File.read("src/components/pet_details.cr").should contain(%("details:pet:\#{@pet.id}"))

      spec = File.read("spec/controllers/pet_controller_spec.cr")
      spec.should contain("Components::Cache.configure(&.use_memory_cache)")
      spec.should contain("shows the change on the next read of a stored page")
    end
  end

  it "puts scaffold reads on the lean read routes of a tuned application" do
    SpecHelper.within_temp_directory do
      File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")
      Dir.mkdir_p("config")
      File.write("config/routes.cr", <<-CRYSTAL)
        Amber::Server.configure do
          routes :lean_read do
          end

          routes :web do
          end
        end
        CRYSTAL

      AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["scaffold", "Pet", "name:string"])

      routes = File.read("config/routes.cr")
      routes.should contain(%(get "/pets", PetController, :index))
      routes.should contain(%(get "/pets/:id", PetController, :show, constraints: {"id" => :numeric}))
      routes.should contain(%(resources "/pets", PetController, except: [:index, :show]))
      routes.index!(%(get "/pets", PetController)).should be < routes.index!("routes :web do")
    end
  end

  describe "names at the edges of the plural rule" do
    {
      "y"  => "ys",
      "by" => "bies",
      "ay" => "ays",
    }.each do |singular, plural|
      {
        "model"      => {"src/models/#{singular}.cr", "  table #{plural}\n"},
        "scaffold"   => {"src/controllers/#{singular}_controller.cr", %(redirect_to("/#{plural}"))},
        "migration"  => {"db/migrations/*_#{singular}.sql", "-- Create #{plural} table\n"},
        "api"        => {"spec/controllers/api_#{singular}_controller_spec.cr", %(get("/api/#{plural}"))},
        "auth"       => {"src/models/#{singular}.cr", "  table #{plural}\n"},
        "controller" => {"spec/controllers/#{singular}_controller_spec.cr", "GET /#{plural} "},
      }.each do |generator_type, (file_pattern, expected_text)|
        it "names #{plural} in the #{generator_type} of #{singular}" do
          SpecHelper.within_temp_directory do
            File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")

            arguments = [generator_type, singular]
            arguments << "first_name:string" unless generator_type.in?("auth", "controller")
            AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(arguments)

            File.read(Dir.glob(file_pattern).first).should contain(expected_text)
          end
        end
      end
    end

    it "names Ays in the scaffold view heading for ay" do
      SpecHelper.within_temp_directory do
        File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")
        AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["scaffold", "ay", "first_name:string"])
        index_view = File.read("src/views/ay/index.ecr")
        index_view.should contain("<h1>Ays</h1>")
        index_view.should_not contain("Aies")
      end
    end

    it "names Bies in the scaffold view heading for by" do
      SpecHelper.within_temp_directory do
        File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")
        AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["scaffold", "by", "first_name:string"])
        File.read("src/views/by/index.ecr").should contain("<h1>Bies</h1>")
      end
    end
  end

  describe "file fields" do
    it "keeps two independent file routes in the plain web group" do
      SpecHelper.within_temp_directory do
        Dir.mkdir("config")
        File.write("config/routes.cr", "  routes :lean_read do\n  end\n  # routes(:web, \"/account\") do\n  routes :web do\n  end\n")
        ExitRaisingGenerateCommand.new("generate").parse_and_execute(%w[scaffold Album owner:reference cover:file receipt:file cover_detail:string])
        routes = File.read("config/routes.cr").split("  routes :web do").last
        routes.should contain(%(resources "/albums", AlbumController))
        %w[cover receipt].each do |field|
          routes.should contain(%(get "/albums/:id/#{field}", AlbumController, :serve_#{field}))
        end
        controller = File.read("src/controllers/album_controller.cr")
        controller.scan(/record_for_visitor/).size.should eq(8)
        controller.should_not contain("Album.find(params[:id])")
      end
    end

    it "checks the stored replacement on each side of removal for each upload" do
      SpecHelper.within_temp_directory do
        Dir.mkdir("config")
        File.write("config/routes.cr", "  routes :web do\n  end\n")
        ExitRaisingGenerateCommand.new("generate").parse_and_execute(%w[scaffold Album cover:file receipt:file])
        examples = File.read("spec/controllers/album_controller_spec.cr")
        %w[cover receipt].each do |field|
          examples.should contain(%(replaced = Album.find!(saved.id).#{field} || fail "Missing replacement"))
          examples.should contain(%(replaced.exists_in_storage?.should be_true\n      assert_response_redirect(submit_album(form_values, "#{field}", png, saved.id, remove_file: true))))
          examples.should contain("Album.find!(saved.id).#{field}.should be_nil\n      replaced.exists_in_storage?.should be_false")
        end
      end
    end

    plain = "  routes :web do\n  end\n"
    {
      "missing"       => "",
      "comment"       => "  #  routes :web do\n",
      "mounted"       => "  routes :web, \"/account\" do\n  end\n",
      "mixed"         => plain + "  routes :web, \"/account\" do\n  end\n",
      "parenthesized" => plain + "  routes(:web, \"/account\") do\n  end\n",
      "spaced"        => plain + "  routes( :web , \"/account\") do\n  end\n",
    }.each do |kind, group|
      it "refuses a #{kind} web group before editing any files" do
        SpecHelper.within_temp_directory do
          Dir.mkdir("config")
          original = "  routes :lean_read do\n  end\n#{group}"
          File.write("config/routes.cr", original)
          expect_raises(ExitRaisingGenerateCommand::ExitError,
            "exit 1: Add an unprefixed web group in config/routes.cr before generating Pet:\n  routes :web do\n  end") do
            ExitRaisingGenerateCommand.new("generate").parse_and_execute(%w[scaffold Pet photo:file])
          end
          Dir.children(".").should eq(["config"])
          File.read("config/routes.cr").should eq(original)
        end
      end
    end

    it "preserves a routes file the reader cannot finish" do
      SpecHelper.within_temp_directory do
        Dir.mkdir("config")
        original = "  routes :web do\n  end\n\0"
        File.write("config/routes.cr", original)
        error = expect_raises(ExitRaisingGenerateCommand::ExitError) do
          ExitRaisingGenerateCommand.new("generate").parse_and_execute(%w[scaffold Pet photo:file])
        end
        error.message.should eq("exit 1: Cannot read config/routes.cr: line 3: a NUL byte ends the code")
        Dir.glob("**/*").sort.should eq(["config", "config/routes.cr"])
        File.read("config/routes.cr").should eq(original)
      end
    end

    [%("pets"), ":pets", %("/pets"), %("/pets/")].each do |resource|
      it "refuses resources #{resource} before writing the Pet scaffold" do
        SpecHelper.within_temp_directory do
          Dir.mkdir("config")
          original = "  routes :web do\n    resources #{resource}, PetController\n  end\n"
          File.write("config/routes.cr", original)
          before = Dir.glob("**/*").sort
          error = expect_raises(ExitRaisingGenerateCommand::ExitError) do
            ExitRaisingGenerateCommand.new("generate").parse_and_execute(%w[scaffold Pet photo:file])
          end
          error.message.should eq("exit 1: Pet already has config/routes.cr (/pets). Use amber generate migration to add a field.")
          Dir.glob("**/*").sort.should eq(before)
          File.read("config/routes.cr").should eq(original)
        end
      end
    end

    [%(resources "/shop/pets", PetController), %(resources "petshop", PetController), "# resources :pets, PetController"].each do |neighbor|
      it "adds the Pet scaffold beside #{neighbor}" do
        SpecHelper.within_temp_directory do
          Dir.mkdir("config")
          File.write("config/routes.cr", "  routes :web do\n    #{neighbor}\n  end\n")
          ExitRaisingGenerateCommand.new("generate").parse_and_execute(%w[scaffold Pet photo:file])
          routes = File.read("config/routes.cr")
          routes.should contain(neighbor)
          routes.should contain(%(resources "/pets", PetController))
        end
      end
    end

    %w[src/models/pet.cr spec/models/pet_spec.cr src/schemas/pet_schema.cr src/controllers/pet_controller.cr
      spec/controllers/pet_controller_spec.cr src/components/pet_row.cr src/components/pet_details.cr
      src/views/pet/index.ecr src/views/pet/show.ecr src/views/pet/edit.ecr src/views/pet/new.ecr
      src/views/pet/_form.ecr src/views/pet/_row.ecr src/views/pet/_details.ecr db/migrations/20000101000000_create_pets.sql route].each do |path|
      it "preserves an existing #{path} and refuses the whole scaffold" do
        SpecHelper.within_temp_directory do
          Dir.mkdir("config")
          route = path == "route" ? "    get \"/pets/:id/photo\", PetController, :serve_photo\n" : ""
          original = "  routes :web do\n#{route}  end\n"
          File.write("config/routes.cr", original)
          if route.empty?
            Dir.mkdir_p(File.dirname(path))
            File.write(path, "old")
          end
          conflict = route.empty? ? path : "config/routes.cr (/pets)"
          before = Dir.glob("**/*").sort
          expect_raises(ExitRaisingGenerateCommand::ExitError,
            "exit 1: Pet already has #{conflict}. Use amber generate migration to add a field.") do
            ExitRaisingGenerateCommand.new("generate").parse_and_execute(%w[scaffold Pet photo:file])
          end
          Dir.glob("**/*").sort.should eq(before)
          File.read("config/routes.cr").should eq(original)
          File.read(path).should eq("old") if route.empty?
        end
      end
    end

    it "refuses the whole scaffold without a routes file that it can read" do
      {
        nil                               => "Add an unprefixed web group in config/routes.cr before generating Pet:\n  routes :web do\n  end",
        "  routes :web do\n\xFF\n  end\n" => "Cannot read config/routes.cr: line 2: a byte is not UTF-8",
      }.each do |routes, problem|
        SpecHelper.within_temp_directory do
          if routes
            Dir.mkdir("config")
            File.write("config/routes.cr", routes)
          end
          before = Dir.glob("**/*").sort
          expect_raises(ExitRaisingGenerateCommand::ExitError, "exit 1: #{problem}") do
            ExitRaisingGenerateCommand.new("generate").parse_and_execute(%w[scaffold Pet photo:file])
          end
          Dir.glob("**/*").sort.should eq(before)
        end
      end
    end

    it "refuses the whole scaffold when one of its files is a link to nowhere, and leaves the link" do
      SpecHelper.within_temp_directory do
        Dir.mkdir_p("config")
        File.write("config/routes.cr", "  routes :web do\n  end\n")
        Dir.mkdir_p("src/models")
        File.symlink("../../nowhere.cr", "src/models/pet.cr")
        expect_raises(ExitRaisingGenerateCommand::ExitError, "exit 1: Pet already has src/models/pet.cr.") do
          ExitRaisingGenerateCommand.new("generate").parse_and_execute(%w[scaffold Pet photo:file])
        end
        File.readlink("src/models/pet.cr").should eq("../../nowhere.cr")
        File.exists?("nowhere.cr").should be_false
      end
    end

    %w[src/models/pet.cr spec/models/pet_spec.cr db/migrations/20000101000000_create_pets.sql].each do |path|
      it "refuses a file model when only #{path} exists" do
        SpecHelper.within_temp_directory do
          Dir.mkdir_p(File.dirname(path))
          File.write(path, "old")
          before = Dir.glob("**/*").sort
          expect_raises(ExitRaisingGenerateCommand::ExitError,
            "exit 1: Pet already has #{path}. Use amber generate migration to add a field.") do
            ExitRaisingGenerateCommand.new("generate").parse_and_execute(%w[model Pet photo:file])
          end
          Dir.glob("**/*").sort.should eq(before)
          File.read(path).should eq("old")
        end
      end
    end

    %w[first_name:string photo:file].each do |original|
      it "refuses a file model after generating #{original} and preserves all three outputs" do
        SpecHelper.within_temp_directory do
          ExitRaisingGenerateCommand.new("generate").parse_and_execute(["model", "Pet", original])
          migration = Dir.glob("db/migrations/*_create_pets.sql").first
          list_of_paths = ["src/models/pet.cr", "spec/models/pet_spec.cr", migration]
          before = list_of_paths.map { |path| File.read(path) }
          expect_raises(ExitRaisingGenerateCommand::ExitError,
            "exit 1: Pet already has #{list_of_paths.join(", ")}. Use amber generate migration to add a field.") do
            ExitRaisingGenerateCommand.new("generate").parse_and_execute(%w[model Pet photo:file])
          end
          Dir.glob("db/migrations/*").should eq([migration])
          list_of_paths.map { |path| File.read(path) }.should eq(before)
        end
      end
    end

    it "allows neighboring names and a model without a web group" do
      SpecHelper.within_temp_directory do
        ExitRaisingGenerateCommand.new("generate").parse_and_execute(%w[model Pet photo:file photo_urls:string photo_changed_at:time])
        File.read("src/models/pet.cr").should contain("has_one_attached_file :photo")
      end
    end

    %w[model scaffold].each do |generator|
      %w[photo photo_data remove_photo url_of_photo serve_photo _photo_attachment _prepare__photo_attachment _gemma_files_for_photo has_photo_changed photo_url photo_changed].each do |reserved|
        list_of_types = reserved == "photo_changed" ? %w[string bool file] : %w[string file]
        list_of_types.each do |type|
          other = "#{reserved}:#{type}"
          [["photo:file", other], [other, "photo:file"]].each do |pair|
            it "protects #{reserved} in #{generator} #{pair.join(" ")}" do
              SpecHelper.within_temp_directory do
                expect_raises(ExitRaisingGenerateCommand::ExitError,
                  "exit 1: photo:file needs #{reserved}, which conflicts with another field.") do
                  ExitRaisingGenerateCommand.new("generate").parse_and_execute([generator, "Pet"] + pair)
                end
                Dir.children(".").should be_empty
              end
            end
          end
        end
      end
    end

    it "reserves the resource edit path" do
      SpecHelper.within_temp_directory do
        expect_raises(ExitRaisingGenerateCommand::ExitError,
          "exit 1: edit:file conflicts with the resource path /pets/:id/edit.") do
          ExitRaisingGenerateCommand.new("generate").parse_and_execute(%w[scaffold Pet edit:file])
        end
        Dir.children(".").should be_empty
      end
    end

    %w[sqlite pg mysql].each do |database|
      %w[model scaffold].each do |generator|
        it "maps a required file to one nullable TEXT attachment in a #{database} #{generator}" do
          SpecHelper.within_temp_directory do
            File.write(".amber.yml", "template: ecr\ndatabase: #{database}\nmodel: grant\n")
            Dir.mkdir("config")
            File.write("config/routes.cr", "  routes :web do\n  end\n")
            AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(
              [generator, "Pet", "first_name:string:required", "photo:file:required", "fee:money", "price:decimal", "owner:reference"])
            model = File.read("src/models/pet.cr")
            model.should contain("has_one_attached_file :photo")
            model.should contain("validates_attached_file_presence_of :photo, on: :create")
            model.should_not contain("column photo")
            migration = File.read(Dir.glob("db/migrations/*_create_pets.sql").first)
            migration.lines.select(&.includes?("photo")).should eq([database == "mysql" ? "  `photo_data` TEXT," : %(  "photo_data" TEXT,)])
            next if generator == "model"

            File.read("src/schemas/pet_schema.cr").should_not contain("field :photo")
            form = File.read("src/views/pet/_form.ecr")
            form.should contain(%(enctype="multipart/form-data"))
            form.should contain(%(type="file" name="photo"))
            form.should contain("Remove photo")
            examples = File.read("spec/controllers/pet_controller_spec.cr")
            examples.should contain("10_000_000_u32 - png.bytesize.to_u32")
            examples.should contain("[1_u32, 1_000_000_u32]")
            examples.should contain("refuses a missing owner")
            examples.should contain("deletes the record and its files")
            File.read("src/views/pet/_details.ecr").should contain("/photo")
          end
        end
      end
    end

    (AmberCLI::Commands::GenerateCommand::VALID_TYPES - %w[model scaffold]).each do |generator|
      it "stops #{generator} before writing a file field" do
        SpecHelper.within_temp_directory do
          expect_raises(ExitRaisingGenerateCommand::ExitError,
            "exit 1: Use photo:file with generate model or an HTML scaffold.") do
            ExitRaisingGenerateCommand.new("generate").parse_and_execute([generator, "Pet", "first_name:string", "photo:file"])
          end
          Dir.children(".").should be_empty
        end
      end
    end
  end

  describe "#validate_arguments" do
    it "accepts a valid generator name" do
      SpecHelper.within_temp_directory do
        File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")
        AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["model", "Pet"])
        File.exists?("src/models/pet.cr").should be_true
      end
    end

    context "at the boundary: a single-letter name" do
      it "accepts the single-letter name y" do
        SpecHelper.within_temp_directory do
          File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")
          AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["model", "y"])
          File.read("src/models/y.cr").should contain("  table ys\n")
        end
      end
    end

    context "just past the boundary: an empty or blank name" do
      AmberCLI::Commands::GenerateCommand::VALID_TYPES.each do |generator_type|
        it "refuses an empty name for the #{generator_type} generator and writes nothing" do
          SpecHelper.within_temp_directory do
            ["", " "].each do |empty_name|
              expect_raises(ExitRaisingGenerateCommand::ExitError,
                "exit 1: The name is empty; write one after the generator type, such as: amber generate model Pet") do
                ExitRaisingGenerateCommand.new("generate").parse_and_execute([generator_type, empty_name])
              end
            end
            Dir.children(".").should eq([] of String)
          end
        end
      end
    end
  end

  describe "quoted names in migrations" do
    {
      "pg" => <<-SQL,
        -- +micrate Up
        -- Create pets table
        CREATE TABLE IF NOT EXISTS "pets" (
          "id" BIGSERIAL PRIMARY KEY,
          "order" VARCHAR(255),
          "group" NUMERIC(18,4),
          "group_currency" VARCHAR(3),
          "owner_id" BIGINT NOT NULL,
          "created_at" TIMESTAMP,
          "updated_at" TIMESTAMP
        );
        CREATE INDEX IF NOT EXISTS "index_pets_on_owner_id" ON "pets" ("owner_id");

        -- +micrate Down
        DROP TABLE IF EXISTS "pets";

        SQL
      "mysql" => <<-SQL,
        -- +micrate Up
        -- Create pets table
        CREATE TABLE IF NOT EXISTS `pets` (
          `id` BIGINT NOT NULL AUTO_INCREMENT PRIMARY KEY,
          `order` VARCHAR(255),
          `group` DECIMAL(18,4),
          `group_currency` VARCHAR(3),
          `owner_id` BIGINT NOT NULL,
          `created_at` TIMESTAMP,
          `updated_at` TIMESTAMP
        );
        CREATE INDEX `index_pets_on_owner_id` ON `pets` (`owner_id`);

        -- +micrate Down
        DROP TABLE IF EXISTS `pets`;

        SQL
      "sqlite" => <<-SQL,
        -- +micrate Up
        -- Create pets table
        CREATE TABLE IF NOT EXISTS "pets" (
          "id" INTEGER PRIMARY KEY AUTOINCREMENT,
          "order" VARCHAR(255),
          "group" INTEGER,
          "group_currency" TEXT,
          "owner_id" BIGINT NOT NULL,
          "created_at" TIMESTAMP,
          "updated_at" TIMESTAMP
        );
        CREATE INDEX IF NOT EXISTS "index_pets_on_owner_id" ON "pets" ("owner_id");

        -- +micrate Down
        DROP TABLE IF EXISTS "pets";

        SQL
    }.each do |database, expected_migration|
      %w[model scaffold api migration].each do |generator_type|
        it "quotes every table, column and index name for #{database} in the #{generator_type} generator" do
          SpecHelper.within_temp_directory do
            File.write(".amber.yml", "template: ecr\ndatabase: #{database}\nmodel: grant\n")

            AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute([generator_type, "Pet", "order:string", "group:money", "owner:reference"])

            File.read(Dir.glob("db/migrations/*.sql").first).should eq(expected_migration)
          end
        end
      end
    end

    {
      "pg"     => [%("users"), %("email" VARCHAR(255) NOT NULL), %("password_digest" VARCHAR(255) NOT NULL)],
      "mysql"  => ["`users`", "`email` VARCHAR(255) NOT NULL", "`password_digest` VARCHAR(255) NOT NULL"],
      "sqlite" => [%("users"), %("email" VARCHAR(255) NOT NULL), %("password_digest" VARCHAR(255) NOT NULL)],
    }.each do |database, (table, email_column, password_column)|
      it "quotes the names of the authentication migration for #{database}" do
        SpecHelper.within_temp_directory do
          File.write(".amber.yml", "template: ecr\ndatabase: #{database}\nmodel: grant\n")

          AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["auth"])

          migration = File.read(Dir.glob("db/migrations/*_create_users.sql").first)
          migration.should contain("CREATE TABLE IF NOT EXISTS #{table} (\n")
          migration.should contain("  #{email_column},\n  #{password_column},\n")
          migration.should contain("DROP TABLE IF EXISTS #{table};\n")
        end
      end
    end

    {
      "sqlite" => %(  "a""b`c" VARCHAR(255),\n),
      "mysql"  => %(  `a"b``c` VARCHAR(255),\n),
    }.each do |database, column_line|
      it "doubles the quote character inside a name for #{database}" do
        SpecHelper.within_temp_directory do
          File.write(".amber.yml", "template: ecr\ndatabase: #{database}\nmodel: grant\n")

          AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["migration", "Pet", %(a"b`c:string)])

          File.read(Dir.glob("db/migrations/*_pet.sql").first).should contain(column_line)
        end
      end
    end
  end

  it "indexes the foreign key column of a reference field" do
    SpecHelper.within_temp_directory do
      File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")

      AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["scaffold", "Comment", "post:reference"])

      migration = File.read(Dir.glob("db/migrations/*_create_comments.sql").first)
      migration.should contain(%(CREATE INDEX IF NOT EXISTS "index_comments_on_post_id" ON "comments" ("post_id");))
    end
  end

  it "generates a belongs_to and a foreign key for reference fields" do
    SpecHelper.within_temp_directory do
      File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")

      command = AmberCLI::Commands::GenerateCommand.new("generate")
      command.parse_and_execute(["scaffold", "Comment", "post:reference", "body:text"])

      model = File.read("src/models/comment.cr")
      model.should contain("belongs_to :post")
      model.should_not contain("column post ")
      model.should_not contain("column post_id")

      migration = File.read(Dir.glob("db/migrations/*_create_comments.sql").first)
      migration.should contain(%("post_id" BIGINT))

      # Grant requires the parent of a belongs_to, so the schema and column do too.
      migration.should contain(%("post_id" BIGINT NOT NULL))
      File.read("src/schemas/comment_schema.cr").should contain("field :post_id, Int64, required: true")
      File.read("src/controllers/comment_controller.cr").should contain("comment.post_id = schema.post_id")
      form = File.read("src/views/comment/_form.ecr")
      form.should contain(%(number_field("post_id", value: @comment.post_id?, required: true, min: 1)))
      form.should_not contain(%(text_field("post")))

      spec = File.read("spec/controllers/comment_controller_spec.cr")
      spec.should contain("def create_parent_post : Post")
      spec.should contain("saved.post_id = create_parent_post.id")
      spec.should contain(%(it "refuses a post that does not exist"))
      spec.should contain(%("post_id" => "0"))
      spec.should contain("assert_response_status(response, 422)")
    end
  end

  it "answers a refused save with 422 and shows the record errors on the form" do
    SpecHelper.within_temp_directory do
      File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")

      AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["scaffold", "Comment", "post:reference"])

      controller = File.read("src/controllers/comment_controller.cr")
      controller.should contain("@list_of_save_error_messages = [] of String")
      create_action = controller[controller.index!("  def create")...controller.index!("  def edit")]
      create_action.should contain("@list_of_save_error_messages = comment.errors.full_messages")
      create_action.should contain("response.status_code = 422")
      update_action = controller[controller.index!("  def update")...controller.index!("  def destroy")]
      update_action.should contain("@list_of_save_error_messages = comment.errors.full_messages")
      update_action.should contain("response.status_code = 422")

      form = File.read("src/views/comment/_form.ecr")
      form.should contain("<% unless @errors.empty? && @list_of_save_error_messages.empty? %>")
      form.should contain("<% @list_of_save_error_messages.each do |message| %>")
    end
  end

  it "fills required parent columns in reference specs from the parent model" do
    SpecHelper.within_temp_directory do
      File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")

      AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["scaffold", "Post", "title:string:required"])
      AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["scaffold", "Comment", "post:reference"])

      File.read("spec/controllers/comment_controller_spec.cr").should contain(%(parent.title = "Sample"))
    end
  end

  it "responds from API controllers with respond_with and routes them under /api" do
    SpecHelper.within_temp_directory do
      File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")
      Dir.mkdir_p("config")
      File.write("config/routes.cr", <<-CRYSTAL)
        Amber::Server.configure do
          routes :web do
          end

          # routes :api do
          # end

          routes :static do
            get "/*", Amber::Controller::Static, :index
          end
        end
        CRYSTAL

      command = AmberCLI::Commands::GenerateCommand.new("generate")
      command.parse_and_execute(["api", "Product", "name:string"])

      controller = File.read("src/controllers/api/product_controller.cr")
      controller.should_not contain("render json:")
      controller.should contain("respond_with { json products.to_json }")
      controller.should contain("respond_with(201) { json product.to_json }")
      controller.should contain("respond_with(404)")

      routes = File.read("config/routes.cr")
      routes.should contain(%(routes :api, "/api" do))
      routes.should contain(%(resources "/products", Api::ProductController, except: [:new, :edit]))
      # The wildcard static route must come last.
      (routes.index!(%(routes :api, "/api")) < routes.index!("routes :static")).should be_true

      spec = File.read("spec/controllers/api_product_controller_spec.cr")
      spec.should contain(%(post_json("/api/products", {name: "Sample"})))
      spec.should contain("assert_response_status(response, 201)")
    end
  end

  describe "the type a generated API spec reads its responses into" do
    {
      "a required text field"  => {["adopted:bool", "name:string:required"], "  getter id : Int64\n  getter name : String\nend\n"},
      "an optional text field" => {["adopted:bool", "name:string"], "  getter id : Int64\n  getter name : String?\nend\n"},
      "no text field"          => {["adopted:bool"], "  getter id : Int64\nend\n"},
      "no fields"              => {[] of String, "  getter id : Int64\nend\n"},
    }.each do |description, (list_of_fields, expected_getters)|
      it "holds the id and the updated field with #{description}" do
        SpecHelper.within_temp_directory do
          File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")

          AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["api", "Pet"] + list_of_fields)

          File.read("spec/controllers/api_pet_controller_spec.cr").should contain(
            "struct PetApiRecord\n  include JSON::Serializable\n\n#{expected_getters}")
        end
      end
    end

    it "writes typed empty JSON bodies and checks the returned id for an API without fields" do
      SpecHelper.within_temp_directory do
        File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")

        AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["api", "Ping"])

        spec = File.read("spec/controllers/api_ping_controller_spec.cr")
        spec.should contain(%(post_json("/api/pings", {} of String => String)))
        spec.should contain(%(put_json("/api/pings/\#{saved.id}", {} of String => String)))
        spec.should_not contain(%(post_json("/api/pings", {})))
        spec.should_not contain(%(put_json("/api/pings/\#{saved.id}", {})))
        spec.should contain("response.json(PingApiRecord).id.should be > 0")
        put_block = spec[spec.index!(%(describe "PUT /api/pings/:id"))...spec.index!(%(describe "DELETE /api/pings/:id"))]
        put_block.should contain("assert_json_content_type(response)")
        put_block.should contain("response.json(PingApiRecord).id.should eq(saved.id)")
      end
    end

    it "updates an email field to a different valid email address and keeps Updated for string and text" do
      {
        {"email", "updated@example.com"},
        {"string", "Updated"},
        {"text", "Updated"},
      }.each do |field_type, expected_value|
        SpecHelper.within_temp_directory do
          File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")

          AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["api", "Contact", "address:#{field_type}:required"])

          spec = File.read("spec/controllers/api_contact_controller_spec.cr")
          spec.should contain(%(put_json("/api/contacts/\#{saved.id}", {address: #{expected_value.inspect}})))
          spec.should contain(%(response.json(ContactApiRecord).address.should eq(#{expected_value.inspect})))
          put_block = spec[spec.index!(%(describe "PUT /api/contacts/:id"))...spec.index!(%(describe "DELETE /api/contacts/:id"))]
          put_block.should contain("assert_json_content_type(response)")
        end
      end
    end

    it "generates valid model and scaffold files when given no fields" do
      SpecHelper.within_temp_directory do
        File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")

        AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["model", "Stamp"])
        AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["scaffold", "Marker"])

        File.read("src/models/stamp.cr").should contain("column id : Int64, primary: true")
        File.read(Dir.glob("db/migrations/*_create_stamps.sql").first).should contain(%(CREATE TABLE IF NOT EXISTS "stamps"))
        scaffold_spec = File.read("spec/controllers/marker_controller_spec.cr")
        scaffold_spec.should contain("HTTP::Params.encode({} of String => String)")
      end
    end
  end

  it "generates exercised write specs that send a CSRF token" do
    SpecHelper.within_temp_directory do
      File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")

      command = AmberCLI::Commands::GenerateCommand.new("generate")
      command.parse_and_execute(["scaffold", "Pet", "name:string"])

      spec = File.read("spec/controllers/pet_controller_spec.cr")
      spec.should contain(%(require "../support/csrf_helpers"))
      spec.should contain(%(csrf_headers("/pets/new")))
      spec.should contain("post(\"/pets\", body:")
      spec.should contain("put(\"/pets/\#{saved.id}\", body:")
      spec.should contain(%(delete("/pets/\#{saved.id}", headers: headers)))
      spec.should contain("assert_response_status(response, 403)")
      spec.should_not contain("# assert_response")

      helpers = File.read("spec/support/csrf_helpers.cr")
      helpers.should contain("X-CSRF-TOKEN")
      helpers.should contain(%(name="_csrf"))
    end
  end

  it "updates a scaffold email field to updated@example.com while keeping Updated for string and text" do
    {
      {"email", "updated@example.com"},
      {"string", "Updated"},
      {"text", "Updated"},
    }.each do |field_type, expected_value|
      SpecHelper.within_temp_directory do
        File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")

        AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["scaffold", "Contact", "email:#{field_type}"])

        spec = File.read("spec/controllers/contact_controller_spec.cr")
        expected_form = %({"email" => #{expected_value.inspect}} of String => String)
        spec.should contain(%(put("/contacts/\#{saved.id}", body: HTTP::Params.encode(#{expected_form}), headers: headers)))
        spec.should contain(%(reloaded.email.should eq(#{expected_value.inspect})))
        spec.should contain(%(get("/contacts/\#{saved.id}").body.should contain(#{expected_value.inspect})))
        spec.should_not contain(%("Updated")) if field_type == "email"
      end
    end
  end

  it "generates an authentication system with a working model, views, and routes" do
    SpecHelper.within_temp_directory do
      File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")
      Dir.mkdir_p("config")
      File.write("config/routes.cr", "Amber::Server.configure do\n  routes :web do\n  end\nend\n")

      command = ExitRaisingGenerateCommand.new("generate")
      command.parse_and_execute(["auth"])
      command.list_of_warnings.should contain("auth generation is a preview surface in this release candidate.")

      model = File.read("src/models/user.cr")
      model.should contain(%(require "crypto/bcrypt/password"))
      model.should contain("column password_digest : String?")
      model.should contain("def password=(value : String)")
      model.should contain("  MINIMUM_PASSWORD_LENGTH = 8\n")
      model.should contain("def self.authenticate(email : String?, password : String?) : User?")
      model.should contain("Crypto::Bcrypt::Password.create(value)")

      migration = File.read(Dir.glob("db/migrations/*_create_users.sql").first)
      migration.should contain(%("email" VARCHAR(255) NOT NULL))
      migration.should contain(%("password_digest" VARCHAR(255) NOT NULL))
      migration.should_not contain("hashed_password")

      session_controller = File.read("src/controllers/session_controller.cr")
      session_controller.should contain("User.authenticate(")
      session_controller.should contain("context.regenerate_session!\n      session[:user_id] = user.id.to_s")
      session_controller.should contain("session.destroy")
      File.read("src/controllers/registration_controller.cr").should contain("context.regenerate_session!\n      session[:user_id] = user.id.to_s")
      File.read("src/controllers/registration_controller.cr").should contain("user.password = password")
      ["src/views/session/new.ecr", "src/views/registration/new.ecr"].each do |view|
        contents = File.read(view)
        contents.should contain("<form ")
        contents.should contain("<%= csrf_tag %>")
        contents.should_not contain("form_for")
        contents.should_not contain("{ %>")
      end

      user_spec = File.read("spec/models/user_spec.cr")
      sample_phrase = "correct horse"
      user_spec.should contain(%(def create_user(email : String = "person@example.com", password : String = "#{sample_phrase}") : User))
      File.read("spec/controllers/authentication_controller_spec.cr").should contain("csrf_headers")

      routes = File.read("config/routes.cr")
      routes.should contain(%(post "/register", RegistrationController, :create))
      routes.should contain(%(delete "/session", SessionController, :destroy))
    end
  end

  it "tells a generated socket to authenticate in on_connect, since a handshake runs no pipes" do
    SpecHelper.within_temp_directory do
      AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["channel", "Chat"])

      socket = File.read("src/sockets/chat_socket.cr")
      socket.should contain("A WebSocket handshake runs no pipes")
      socket.should contain(%(#   !session["user_id"]?.nil?\n  def on_connect : Bool\n    true\n))
    end
  end

  it "names the authentication model after the argument when one is given" do
    SpecHelper.within_temp_directory do
      File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")

      command = AmberCLI::Commands::GenerateCommand.new("generate")
      command.parse_and_execute(["auth", "Member"])

      File.read("src/models/member.cr").should contain("class Member < Grant::Base")
      File.read("src/controllers/session_controller.cr").should contain("Member.authenticate(")
      File.exists?("src/models/user.cr").should be_false
    end
  end

  it "gives an account named with a vague word a local name with _record and keeps its table and session key" do
    SpecHelper.within_temp_directory do
      File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")

      AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["auth", "Item"])

      File.read("src/models/item.cr").should contain("do |item_record|\n    plain_text = item_record.password\n")
      File.read("src/models/item.cr").should contain("  table items\n")
      %w[session registration].each do |controller|
        File.read("src/controllers/#{controller}_controller.cr").should contain("      session[:item_id] = item_record.id.to_s\n")
      end
    end
  end

  describe "an app made before ApplicationController loaded first" do
    it "adds the explicit require ahead of each controllers glob, once" do
      SpecHelper.within_temp_directory do
        File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")
        Dir.mkdir_p("src/controllers")
        Dir.mkdir_p("spec")
        Dir.mkdir_p("db")
        File.write("src/controllers/application_controller.cr", "class ApplicationController < Amber::Controller::Base\nend\n")
        File.write("src/shop.cr", %(require "../config/*"\nrequire "./controllers/**"\nrequire "./models/**"\n))
        File.write("spec/spec_helper.cr", %(require "spec"\nrequire "../src/controllers/**"\n))
        File.write("db/seeds.cr", %(require "../src/controllers/**"\n))

        2.times do |index|
          AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["controller", "Account#{index}", "index"])
        end

        File.read("src/shop.cr").should eq(%(require "../config/*"\nrequire "./controllers/application_controller"\nrequire "./controllers/**"\nrequire "./models/**"\n))
        File.read("spec/spec_helper.cr").should eq(%(require "spec"\nrequire "../src/controllers/application_controller"\nrequire "../src/controllers/**"\n))
        File.read("db/seeds.cr").should eq(%(require "../src/controllers/application_controller"\nrequire "../src/controllers/**"\n))
      end
    end

    it "leaves the entry files alone when generating a model" do
      SpecHelper.within_temp_directory do
        File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")
        Dir.mkdir_p("src/controllers")
        File.write("src/controllers/application_controller.cr", "class ApplicationController < Amber::Controller::Base\nend\n")
        File.write("src/shop.cr", %(require "./controllers/**"\n))

        AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["model", "Account", "first_name:string"])

        File.read("src/shop.cr").should eq(%(require "./controllers/**"\n))
      end
    end
  end

  describe "exact amount fields" do
    it "lists money and the brace options in the help text" do
      help = AmberCLI::Commands::GenerateCommand.new("generate").help_description
      help.should contain("decimal, money, bool")
      help.should contain("'price:decimal{12,2}'")
      help.should contain("On SQLite, sorting, ranges and comparisons are right up to 18 digits.")
      help.should contain("total:money{USD}")
    end

    it "generates Decimal128 and Money columns for a scaffold" do
      SpecHelper.within_temp_directory do
        File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")

        AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["scaffold", "Product", "price:decimal", "total:money"])

        model = File.read("src/models/product.cr")
        model.should contain("column price : Grant::Decimal128?, precision: 18, scale: 4")
        model.should contain("column total : Grant::Money?, precision: 18, scale: 4")
        model.should_not contain("Float64")
        model.should_not contain("column total_currency")
      end
    end

    it "writes each database's exact storage into the migration" do
      {
        "pg"     => [%("price" NUMERIC(18,4)), %("total" NUMERIC(18,4)), %("total_currency" VARCHAR(3)), %("wide" NUMERIC(38,10))],
        "mysql"  => ["`price` DECIMAL(18,4)", "`total` DECIMAL(18,4)", "`total_currency` VARCHAR(3)", "`wide` DECIMAL(38,10)"],
        "sqlite" => [%("price" INTEGER), %("total" INTEGER), %("total_currency" TEXT), %("wide" TEXT)],
      }.each do |database, expected_columns|
        SpecHelper.within_temp_directory do
          File.write(".amber.yml", "template: ecr\ndatabase: #{database}\nmodel: grant\n")

          AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["model", "Product", "price:decimal", "total:money", "wide:decimal{38,10}"])

          migration = File.read(Dir.glob("db/migrations/*_create_products.sql").first)
          expected_columns.each { |column_sql| migration.should contain("  #{column_sql},") }
          migration.should_not contain("DECIMAL(10,2)")
        end
      end
    end

    it "shows how to quote a field whose braces the shell expanded" do
      {"price:decimal12", "total:money18"}.each do |argument|
        SpecHelper.within_temp_directory do
          File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")
          field_name, _, type_text = argument.partition(':')

          error = expect_raises(ExitRaisingGenerateCommand::ExitError) do
            ExitRaisingGenerateCommand.new("generate").parse_and_execute(["model", "Product", argument])
          end
          error.message.to_s.should contain(
            "#{field_name}: #{type_text} is not a field type; the shell expanded the braces, " \
            "so quote the field: 'price:decimal{12,2}'")
          Dir.glob("db/migrations/*").should be_empty
        end
      end
    end

    it "notes a column wider than 18 digits on SQLite and still generates it" do
      {"sqlite" => 1, "pg" => 0, "mysql" => 0}.each do |database, expected_notes|
        SpecHelper.within_temp_directory do
          File.write(".amber.yml", "template: ecr\ndatabase: #{database}\nmodel: grant\n")

          command = ExitRaisingGenerateCommand.new("generate")
          command.parse_and_execute(["model", "Ledger", "small:decimal{18,2}", "large:decimal{19,2}"])

          list_of_notes = command.list_of_warnings.select(&.includes?("digits"))
          list_of_notes.size.should eq(expected_notes)
          list_of_notes.each(&.should(start_with("large has 19 digits.")))
          File.read(Dir.glob("db/migrations/*_create_ledgers.sql").first).should contain("large")
        end
      end
    end

    it "stores 18 digits as an INTEGER and 19 as TEXT on SQLite" do
      SpecHelper.within_temp_directory do
        File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")

        AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["model", "Ledger", "small:decimal{18,2}", "large:decimal{19,2}"])

        migration = File.read(Dir.glob("db/migrations/*_create_ledgers.sql").first)
        migration.should contain(%(  "small" INTEGER,))
        migration.should contain(%(  "large" TEXT,))
        File.read("src/models/ledger.cr").should contain("column large : Grant::Decimal128?, precision: 19, scale: 2")
      end
    end

    it "fixes a money currency in the model and drops the currency column" do
      SpecHelper.within_temp_directory do
        File.write(".amber.yml", "template: ecr\ndatabase: pg\nmodel: grant\n")

        AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["scaffold", "Order", "total:money{18,2,usd}:required", "fee:money{EUR}"])

        model = File.read("src/models/order.cr")
        model.should contain(%(column total : Grant::Money, precision: 18, scale: 2, currency: "USD"))
        model.should contain(%(column fee : Grant::Money?, precision: 18, scale: 4, currency: "EUR"))

        migration = File.read(Dir.glob("db/migrations/*_create_orders.sql").first)
        migration.should contain(%(  "total" NUMERIC(18,2) NOT NULL,))
        migration.should_not contain("_currency")

        controller = File.read("src/controllers/order_controller.cr")
        controller.should contain(%(order.total = exact_money(submitted_text("total"), "USD") || raise(ArgumentError.new("total is required"))))
        controller.should contain(%(order.fee = exact_money(submitted_text("fee"), "EUR")))
        File.read("src/schemas/order_schema.cr").should_not contain("_currency")
      end
    end

    it "requires the currency column of a required money field" do
      SpecHelper.within_temp_directory do
        File.write(".amber.yml", "template: ecr\ndatabase: mysql\nmodel: grant\n")

        AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["scaffold", "Order", "total:money:required"])

        migration = File.read(Dir.glob("db/migrations/*_create_orders.sql").first)
        migration.should contain("  `total` DECIMAL(18,4) NOT NULL,\n  `total_currency` VARCHAR(3) NOT NULL,")
        schema = File.read("src/schemas/order_schema.cr")
        schema.should contain("field :total, String, required: true\n  field :total_currency, String, required: true")
      end
    end

    it "checks amounts as text in the schema and reads them from the posted text" do
      SpecHelper.within_temp_directory do
        File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")

        AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["scaffold", "Product", "price:decimal", "total:money"])

        schema = File.read("src/schemas/product_schema.cr")
        schema.should contain("field :price, String\n")
        schema.should contain("field :total, String\n")
        schema.should contain("field :total_currency, String\n")
        schema.should contain("validate :check_exact_amounts")
        schema.should contain("%w[price total].each do |field_name|")
        schema.should contain("Grant::Decimal128.parse?(amount_text)")
        schema.should contain("%w[total_currency].each do |field_name|")
        schema.should contain("Grant::Currency.find?(currency_code)")

        controller = File.read("src/controllers/product_controller.cr")
        controller.should contain(%(product.price = exact_decimal(submitted_text("price"))))
        controller.should contain(%(product.total = exact_money(submitted_text("total"), submitted_text("total_currency"))))
        controller.should contain("form = request.params.url_encoded_form? ? request.params.form_params : request.params.multipart_form_params")
        controller.should contain("form[field_name]?")
        controller.should contain("Grant::Decimal128.parse(trimmed_text)")
        controller.should contain("Grant::Money.new(amount, currency_code.strip.upcase)")
      end
    end

    it "checks required and optional amounts after both form submissions" do
      SpecHelper.within_temp_directory do
        File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")
        AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute([
          "scaffold", "Invoice", "subtotal:decimal:required", "discount:decimal{2,1}", "total:money:required", "fee:money{3,2}",
        ])
        spec = File.read("spec/controllers/invoice_controller_spec.cr")
        ordinary, _, multipart = spec.partition(%(it "accepts the form when a browser sends files with it"))
        [ordinary, multipart.partition(%(it "rejects a request without a CSRF token")).first].each do |submission|
          submission.should contain(%(created.subtotal.should eq(Grant::Decimal128.parse("19.99"))))
          submission.should contain(%(created.discount.should eq(Grant::Decimal128.parse("9.9"))))
          submission.should contain(%(created.total.should eq(Grant::Money.new(Grant::Decimal128.parse("19.99"), "USD"))))
          submission.should contain(%(created.fee.should eq(Grant::Money.new(Grant::Decimal128.parse("9.99"), "USD"))))
        end
      end
    end

    it "leaves only the example of a form with files pending, and only on Windows" do
      SpecHelper.within_temp_directory do
        File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")
        AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["scaffold", "Pet", "name:string"])
        spec = File.read("spec/controllers/pet_controller_spec.cr")

        everywhere, _, from_condition = spec.partition("    {% unless flag?(:win32) %}\n")
        off_windows, _, from_windows = from_condition.partition("    {% else %}\n")
        on_windows, _, after_condition = from_windows.partition("    {% end %}\n")

        off_windows.scan(/^ *(?:it|pending) ".+"/).map(&.[0]).should eq([%(      it "accepts the form when a browser sends files with it")])
        on_windows.should eq(%(      pending "accepts the form when a browser sends files with it (Windows: https://github.com/amberframework/amber/issues/2519)"\n))
        "#{everywhere}#{after_condition}".should_not match(/pending|flag\?|\{%/)
      end
    end

    it "keeps the file part separate from similarly named text columns" do
      SpecHelper.within_temp_directory do
        File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")
        AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute([
          "scaffold", "Memo", "attached_note:string", "attached_note_:string",
        ])
        spec = File.read("spec/controllers/memo_controller_spec.cr")
        spec.should contain("form.file(\"attached_note__\",")
        spec.should contain(%(created.attached_note.should eq("Sample")))
      end
    end

    it "reads API amounts from the JSON schema strings" do
      SpecHelper.within_temp_directory do
        File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")

        AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["api", "Invoice", "amount:decimal{38,10}:required", "total:money"])

        File.read("src/schemas/invoice_schema.cr").should contain(%(content_type "application/json"))
        controller = File.read("src/controllers/api/invoice_controller.cr")
        controller.should contain(%(invoice.amount = exact_decimal(schema.amount) || raise(ArgumentError.new("amount is required"))))
        controller.should contain("invoice.total = exact_money(schema.total, schema.total_currency)")
        controller.should_not contain("submitted_text")

        spec = File.read("spec/controllers/api_invoice_controller_spec.cr")
        spec.should contain(%(post_json("/api/invoices", {amount: "19.99", total: "19.99", total_currency: "USD"})))
        spec.should contain(%(saved.amount = Grant::Decimal128.parse("19.99")))
      end
    end

    it "renders a number input stepped to the scale, and a currency input for money" do
      SpecHelper.within_temp_directory do
        File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")

        AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["scaffold", "Product", "price:decimal{10,2}:required", "total:money"])

        form = File.read("src/views/product/_form.ecr")
        form.should contain(%(<input type="number" name="price" id="price" step="0.01" value="<%= HTML.escape(@product.price?.to_s) %>" required />))
        form.should contain(%(<input type="number" name="total" id="total" step="0.0001" value="<%= HTML.escape(@product.total?.try(&.amount).to_s) %>" />))
        form.should contain(%(text_field("total_currency", value: @product.total?.try(&.currency.code) || "USD", maxlength: 3, required: false)))
        form.should_not contain(%(number_field("price")))
      end
    end

    it "uses exact sample strings in generated specs, never floats" do
      SpecHelper.within_temp_directory do
        File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")

        AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["scaffold", "Product", "price:decimal", "total:money"])

        spec = File.read("spec/controllers/product_controller_spec.cr")
        spec.should contain(%(saved.price = Grant::Decimal128.parse("19.99")))
        spec.should contain(%(saved.total = Grant::Money.new(Grant::Decimal128.parse("19.99"), "USD")))
        spec.should contain(%({"price" => "19.99", "total" => "19.99", "total_currency" => "USD"} of String => String))
        spec.should contain(%(it "keeps every digit of the submitted amounts"))
        spec.should contain(%(created.price.should eq(Grant::Decimal128.parse("19.99"))))
        spec.should_not contain("1.5")
      end
    end

    it "uses exact sample strings in schema specs" do
      SpecHelper.within_temp_directory do
        AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["schema", "Payment", "amount:money", "fee:decimal"])

        schema = File.read("src/schemas/payment_schema.cr")
        schema.should contain("field :amount, String\n  field :amount_currency, String\n  field :fee, String")
        spec = File.read("spec/schemas/payment_schema_spec.cr")
        spec.should contain(%("amount"          => JSON::Any.new("19.99")))
        spec.should contain(%("amount_currency" => JSON::Any.new("USD")))
        spec.should contain(%("fee"             => JSON::Any.new("19.99")))
      end
    end

    it "fills a parent's required amount columns in reference specs" do
      SpecHelper.within_temp_directory do
        File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")
        Dir.mkdir_p("src/models")
        File.write("src/models/account.cr", <<-CRYSTAL)
          class Account < Grant::Base
            column balance : Grant::Decimal128, precision: 18, scale: 4
            column limit_amount : Grant::Money, precision: 18, scale: 2, currency: "EUR"
            column note : Grant::Decimal128?, precision: 18, scale: 4
          end
          CRYSTAL

        AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["scaffold", "Payment", "account:reference"])

        spec = File.read("spec/controllers/payment_controller_spec.cr")
        spec.should contain(%(parent.balance = Grant::Decimal128.parse("1")))
        spec.should contain(%(parent.limit_amount = Grant::Money.new(Grant::Decimal128.parse("1"), "EUR")))
        spec.should_not contain("parent.note")
      end
    end
  end

  it "writes 14-digit migration versions, each generated migration after the one before it" do
    SpecHelper.within_temp_directory do
      File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")
      Dir.mkdir_p("db/migrations")
      latest_version = Time.utc.to_s("%Y%m%d%H%M%S")
      File.write("db/migrations/#{latest_version}000_create_tags.sql", "-- +micrate Up\n")

      AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["migration", "AddStatusToPets"])
      AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["migration", "AddNameToPets"])

      first_name = File.basename(Dir.glob("db/migrations/*_add_status_to_pets.sql").first)
      second_name = File.basename(Dir.glob("db/migrations/*_add_name_to_pets.sql").first)
      first_version = first_name.split('_', 2).first
      second_version = second_name.split('_', 2).first

      first_version.size.should eq(14)
      second_version.size.should eq(14)
      first_version.should be > latest_version
      second_version.should be > first_version
    end
  end
end
