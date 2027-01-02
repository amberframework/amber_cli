require "../spec_helper"
require "../support/deep_routes_files"
require "../support/list_of_enclosing_pieces"
require "../support/written_forms"

private WRITTEN_FORMS = WrittenForms.read

# Pieces whose parts the reader visits by itself, with %s where macro code stands.
private LIST_OF_PIECES_AROUND_MACRO_CODE = [
  "%s",
  "case a\nwhen 1\n%s\nend",
  "namespace \"/a\" do\n%s\nend",
  "Amber::Server.configure do |app|\n%s\nend",
  "get \"/a\", A, :b, a: shop {\n%s\n}",
  "get \"/a\", A, :b, {\"a\" => shop {\n%s\n}}",
  "constraint(A.new(shop {\n%s\n})) { }",
  "constraint((shop {\n%s\n})) { }",
]

# Counts the pieces around the first `{% if %}` in the stock parser's tree, with
# that one.
private class CountLevelsOfMacroCode < Crystal::Visitor
  getter level_count = 0_u8
  @depth = 0_u8

  def visit_any(node : Crystal::ASTNode) : Bool
    @depth += 1
    @level_count = @depth if node.is_a?(Crystal::MacroIf) && @level_count.zero?
    true
  end

  def end_visit_any(node : Crystal::ASTNode) : Nil
    @depth -= 1
  end

  def visit(node : Crystal::ASTNode) : Bool
    true
  end
end

private def read(source : String) : AmberCLI::Routes::ReadWrittenRoutes
  AmberCLI::Routes::ReadWrittenRoutes.new(source).tap(&.perform)
end

# The probe draws each form inside `routes :web do`, except whole pipelines.
private def reading_of(form : WrittenForm) : WrittenFormReading
  reading = read(form.group == "pipeline" ? form.source : "routes :web do\n#{form.source}\nend")
  rows = reading.list_of_routes.map do |route|
    {route.verb, route.uri_pattern, route.controller_name, route.action_name, route.pipeline_name, route.scope, route.note, route.line_number}
  end
  WrittenFormReading.new(rows, reading.list_of_unread_lines)
rescue ex : AmberCLI::Routes::UnreadableRoutesFileError
  WrittenFormReading.new(nil, nil, ex.message)
end

# Writes a file of pieces inside each other and says what must be read in it.
# After every piece, and in its first branch, stands a route: it shows that a
# piece ends where it ends.
private class NestedFile
  getter source = ""
  getter list_of_expected_rows = [] of {String, String, String, String?, UInt32}
  getter list_of_expected_remarks = [] of String
  @line_number = 0_u32

  def initialize(list_of_pieces : Array(EnclosingPiece)) : Nil
    enclose(list_of_pieces, "", "", [] of String)
  end

  private def enclose(list_of_pieces : Array(EnclosingPiece), scope : String, pipeline_name : String, list_of_notes : Array(String)) : Nil
    unless piece = list_of_pieces.first?
      write_route("/inside", scope, pipeline_name, list_of_notes)
      write("draw_shop")
      remark("draw_shop")
      return
    end

    write(piece.opening)
    list_of_inner_notes = list_of_notes.dup
    if note = piece.note
      list_of_inner_notes << note
    end
    if unread_code = piece.unread_code
      remark(unread_code)
    end
    inner_scope = scope + piece.scope
    inner_pipeline_name = piece.pipeline_name || pipeline_name
    if second_branch = piece.second_branch
      write_route("/first", inner_scope, inner_pipeline_name, list_of_inner_notes)
      write(second_branch)
    end
    enclose(list_of_pieces[1..], inner_scope, inner_pipeline_name, list_of_inner_notes)
    write(piece.closing)
    write_route("/after", scope, pipeline_name, list_of_notes)
  end

  private def write(text : String) : Nil
    @source += "#{text}\n"
    @line_number += text.count('\n') + 1
  end

  private def write_route(path : String, scope : String, pipeline_name : String, list_of_notes : Array(String)) : Nil
    write(%(get "#{path}", PetController, :index))
    note = list_of_notes.empty? ? nil : list_of_notes.uniq.join(", ")
    list_of_expected_rows << {scope + path, scope, pipeline_name, note, @line_number}
  end

  private def remark(name : String) : Nil
    list_of_expected_remarks << "line #{@line_number}: `#{name}` was not read; any routes it draws are missing"
  end
end

# Every list of up to *length* pieces, the empty one first.
private def each_nesting(length : UInt8, & : Array(EnclosingPiece) ->) : Nil
  waiting = [[] of EnclosingPiece]
  while nesting = waiting.pop?
    yield nesting
    LIST_OF_ENCLOSING_PIECES.each { |piece| waiting << nesting + [piece] } if nesting.size < length
  end
end

private def filter_argument(name : String, list_of_actions : Array(String)?) : String
  list_of_actions ? ", #{name}: [#{list_of_actions.join(", ") { |action| ":#{action}" }}] of Symbol" : ""
end

# Each kind of bracket with the number it opens, and pieces that leave no bracket
# open or closed behind them.
private LIST_OF_OPEN_BRACKETS = {
  "parentheses"                   => {0_u8, "", ""},
  "a square bracket"              => {1_u8, "[", "]"},
  "a brace"                       => {1_u8, "{", "}"},
  "an interpolation"              => {1_u8, %q("#{), %q(}")},
  "a macro expression"            => {2_u8, "{{", "}}"},
  "a list after an expression"    => {1_u8, "[{{1}}, ", "]"},
  "a list after macro code"       => {1_u8, "[{% if A %}{{1}}{% end %}, ", "]"},
  "a list after an interpolation" => {1_u8, %q(["#{1}#{2}", ), "]"},
}

# Line 2 holds *parenthesis_count* parentheses between *opening* and *closing*.
private def nested_in_brackets(parenthesis_count : UInt8, opening : String, closing : String) : String
  "\n#{opening}#{"(" * parenthesis_count}1#{")" * parenthesis_count}#{closing}"
end

private def remarks_on_line_2(list_of_names : Array(String)) : Array(String)
  list_of_names.map { |name| "line 2: `#{name}` was not read; any routes it draws are missing" }
end

describe AmberCLI::Routes::ReadWrittenRoutes do
  describe "#visit" do
    it "is compared with the Amber that new applications get, one time for each form" do
      # On a new Amber: ruby scripts/probe_written_routes.rb APPLICATION
      WRITTEN_FORMS.amber_commit.should eq(AmberCLI::AmberRelease::COMMIT)
      WRITTEN_FORMS.forms.size.should eq(222)
      WRITTEN_FORMS.forms.map(&.source).tally.select { |_, count| count > 1 }.should be_empty
    end

    it "is compared with one outcome for each form: the routes Amber draws, or what the compiler says" do
      WRITTEN_FORMS.forms.each do |form|
        list_of_outcomes = [("routes" if form.routes), form.compiler_error.try(&.[0, 7])].compact
        {form.source, list_of_outcomes}.should eq({form.source, form.routes ? ["routes"] : ["Error: "]})
      end
    end

    WRITTEN_FORMS.forms.each do |form|
      it "reads #{form.source.inspect} as the table says" do
        reading_of(form).should eq(form.reads_as)
      end
    end

    it "agrees with Amber on every form it reads completely" do
      list_of_complete_forms = WRITTEN_FORMS.forms.select { |form| form.routes && form.reads_as.complete? }
      list_of_complete_forms.size.should eq(161)
      list_of_complete_forms.each do |form|
        # Amber keeps neither pipeline nor scope for a socket.
        list_of_read_routes = form.reads_as.rows.try &.map { |row| {row[0], row[1], row[2], row[3]} + (row[0] == "websocket" ? {"", ""} : {row[4], row[5]}) }
        list_of_drawn_routes = form.routes.try &.map { |route| {route[0], route[1].squeeze('/'), route[2], route[3], route[4], route[5]} }
        {form.source, list_of_read_routes}.should eq({form.source, list_of_drawn_routes})
      end
    end

    it "is held to routes that Amber answers, but for one that stands behind another on its path" do
      list_of_silent_routes = WRITTEN_FORMS.forms.flat_map { |form| (form.routes || [] of WrittenForm::DrawnRoute).reject(&.[6]).map { |route| {form.source, route[2]} } }
      list_of_silent_routes.should eq([{"get \"/a\", PetController, :index\nget \"/a\", ToyController, :show", "ToyController"}])
    end

    it "gives every form that Amber refuses or draws otherwise a note, a remark or an error" do
      WRITTEN_FORMS.forms.reject { |form| form.routes || !form.reads_as.complete? }.map(&.source).should eq([
        # The constraint is refused here, not the filter.
        %q(resources "/pets", PetController, constraints: {"id" => /\d+/}, only: [:index]),
      ])
    end

    it "reads every nesting of up to three pieces by the rules of each piece" do
      count = 0_u16
      each_nesting(3_u8) do |list_of_pieces|
        file = NestedFile.new(list_of_pieces)
        reading = read(file.source)
        list_of_rows = reading.list_of_routes.map { |route| {route.uri_pattern, route.scope, route.pipeline_name, route.note, route.line_number} }
        {file.source, list_of_rows}.should eq({file.source, file.list_of_expected_rows})
        {file.source, reading.list_of_unread_lines}.should eq({file.source, file.list_of_expected_remarks})
        count += 1
      end
      count.should eq(2955) # 1 + 14 + 14 * 14 + 14 * 14 * 14
    end

    it "draws the actions of every pair of only: and except:" do
      list_of_actions = AmberCLI::Routes::ReadWrittenRoutes::LIST_OF_ACTIONS
      list_of_filters = [nil] + (0..list_of_actions.size).flat_map { |size| list_of_actions.combinations(size) }
      count = 0_u16
      list_of_filters.each do |only|
        list_of_filters.each do |except|
          source = %(resources "/pets", PetController#{filter_argument("only", only)}#{filter_argument("except", except)})
          list_of_routes = read(source).list_of_routes
          {source, list_of_routes.map(&.action_name).uniq!}.should eq({source, only || list_of_actions - (except || [] of String)})
          list_of_routes.compact_map(&.note).should be_empty
          count += 1
        end
      end
      count.should eq(16_641) # 129 * 129
    end

    it "keeps the scope and pipeline of a block to that block" do
      reading = read(<<-CRYSTAL)
        routes :api, "/api" do
          namespace "/v1" do
            get "/a", AController, :show
          end
          get "/b", BController, :show
        end
        routes :web do
          get "/c", CController, :show
        end
        CRYSTAL
      reading.list_of_routes.map { |route| {route.uri_pattern, route.pipeline_name, route.scope} }.should eq([
        {"/api/v1/a", "api", "/api/v1"}, {"/api/b", "api", "/api"}, {"/c", "web", ""},
      ])
    end

    it "gives a route inside macro code the line it stands on in the file" do
      reading = read("routes :web do\n  get \"/\", HomeController, :index\n  {% if flag?(:shop) %}\n    get \"/shop\", ShopController, :index\n  {% end %}\nend")
      reading.list_of_routes.map { |route| {route.uri_pattern, route.line_number} }.should eq([{"/", 2}, {"/shop", 4}])
    end

    it "gives the routes and remarks of a second branch the lines they stand on" do
      reading = read("routes :web do\n  {% if flag?(:shop) %}\n    get \"/a\", PetController, :index\n  {% else %}\n    get \"/b\", PetController, :index\n    draw_shop\n  {% end %}\nend")
      reading.list_of_routes.map { |route| {route.uri_pattern, route.line_number} }.should eq([{"/a", 3}, {"/b", 5}])
      reading.list_of_unread_lines.should eq(["line 6: `draw_shop` was not read; any routes it draws are missing"])
    end

    it "counts the lines of tags and of expressions over several lines" do
      reading = read("{% if flag?(:shop) &&\n      flag?(:web) %}\n  get \"/{{\n    PETS\n  }}\", PetController, :index\n  {% if A %}\n    {% end %}\n  draw_shop\n{% end %}")
      reading.list_of_routes.map(&.line_number).should eq([3])
      reading.list_of_unread_lines.should eq(["line 8: `draw_shop` was not read; any routes it draws are missing"])
    end

    it "reads a file with Windows line ends like any other" do
      source = "routes :web do\n  get \"/\", HomeController, :index\n  {% if A %}\n  {% else %}\n    get \"/b\", PetController, :index\n  {% end %}\n  draw_shop\nend\n"
      reading, windows_reading = read(source), read(source.gsub("\n", "\r\n"))
      windows_reading.list_of_routes.should eq(reading.list_of_routes)
      windows_reading.list_of_unread_lines.should eq(reading.list_of_unread_lines)
      reading.list_of_routes.map(&.line_number).should eq([2, 5])
    end

    context "at the boundary" do
      it "names nothing that only sets a setting or plugs a pipe in" do
        read(<<-CRYSTAL).list_of_unread_lines.should be_empty
          require "amber"
          PORT = 3000
          Amber::Server.configure do |app|
            app.port = PORT
            app.session[:key] = "shop"
            app.server.listen_backlog = -128
            pipeline :web, :api do
              plug Amber::Pipe::Error.new
              plug Amber::Pipe::Logger.new unless Amber.env.production?
            end
          end
          CRYSTAL
      end

      it "takes every setting of Amber that holds more settings" do
        %w[csrf database jobs jobs_v2 logging logging_v2 mailer params pipes pubsub pubsub_v2 secrets
          security_headers server session session_v2 smtp static websockets].each do |name|
          {name, read("Amber::Server.configure do |app|\napp.#{name}.port = 1\nend").list_of_unread_lines}.should eq({name, [] of String})
        end
      end

      it "keeps the name of the settings when one configuration follows or holds another" do
        reading = read(<<-CRYSTAL)
          Amber::Server.configure do |app|
            ::Amber::Server.configure do |shop|
              shop.port = 1
            end
            app.port = 2
            Amber::Server.configure do
              routes :web do
              end
            end
            app.port = 3
          end
          Amber::Server.configure do |app|
            app.port = 4
          end
          CRYSTAL
        reading.list_of_unread_lines.should be_empty
      end

      it "reads the routes files that amber new and amber generate write without a remark" do
        sources = [File.read(File.join(__DIR__, "../../src/amber_cli/templates/game/sample_game/relay/config/routes.cr.template"))]
        # Read the file users run, including the added file route.
        folder = File.tempname("written-routes-", nil)
        Dir.mkdir(folder)
        begin
          app = File.join(folder, "shelter")
          AmberCLI::Commands::NewCommand.new("new").parse_and_execute([app, "--no-deps", "--skip-agent-setup", "--skip-git"])
          Dir.cd(app) do
            sources << File.read("config/routes.cr")
            AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(%w[scaffold Pet photo:file])
            routes = File.read("config/routes.cr")
            sources << routes
            read(routes).list_of_routes.map { |route| {route.uri_pattern, route.pipeline_name, route.action_name} }
              .should contain({"/pets/:id/photo", "web", "serve_photo"})
          end
        ensure
          FileUtils.rm_r(folder)
        end
        sources.each do |source|
          reading = read(source)
          {source, reading.list_of_unread_lines, reading.list_of_routes.compact_map(&.note)}.should eq({source, [] of String, [] of String})
          reading.list_of_routes.should_not be_empty
        end
      end

      it "says what it could not tell apart when arguments are passed on" do
        reading = read("routes :web do\n  get *ARGUMENTS\n  resources \"/pets\", PetController, **OPTIONS\n  resources *ARGUMENTS\nend")
        reading.list_of_routes.map { |route| {route.verb, route.note} }.should eq(
          [{"get", "arguments not read"}] +
          %w[get get post get get put patch delete].map { |verb| {verb, "filter not read"} } +
          [{"resources", "arguments not read"}])
        reading.list_of_unread_lines.should eq({2 => "*ARGUMENTS", 3 => "**OPTIONS", 4 => "*ARGUMENTS"}.map do |line_number, code|
          "line #{line_number}: `#{code}` was not read; any routes it draws are missing"
        end)
      end
    end

    context "just past the boundary" do
      it "guesses no route for a line it cannot read" do
        ["draw_shop", "macro shop\n  get \"/shop\", ShopController, :index\nend", "require \"./shop_routes\""].each do |line|
          reading = read(line.starts_with?("draw") ? "routes :web do\n  #{line}\nend" : line)
          reading.list_of_routes.should be_empty
          reading.list_of_unread_lines.size.should eq(1)
        end
      end

      it "names a call inside a routes block that may draw routes of its own, by its line" do
        reading = read("routes :web do\n  draw_shop\n  Shop.draw_all(self)\n  get \"/\", HomeController, :index\nend")
        reading.list_of_routes.map(&.uri_pattern).should eq(["/"])
        reading.list_of_unread_lines.should eq([
          "line 2: `draw_shop` was not read; any routes it draws are missing",
          "line 3: `draw_all` was not read; any routes it draws are missing",
        ])
      end

      it "names a call beside the routes blocks that may draw routes of its own, by its line" do
        reading = read(<<-CRYSTAL)
          install_shop
          Amber::Server.configure do |app|
            admin_routes
            Shop.draw_all(self)
            router.add(SHOP_ROUTE)
            {% if flag?(:shop) %}
              shop_routes
            {% end %}
            other_routes if Amber.env.development?
            routes :web do
              get "/", HomeController, :index
            end
            handler.plug(SHOP_PIPE)
            limit = limit_of(1)
          end
          CRYSTAL
        reading.list_of_routes.map(&.uri_pattern).should eq(["/"])
        reading.list_of_unread_lines.should eq([
          {1, "install_shop"}, {3, "admin_routes"}, {4, "draw_all"}, {5, "add"}, {5, "router"}, {7, "shop_routes"},
          {9, "other_routes"}, {13, "plug"}, {13, "handler"}, {14, "limit_of"},
        ].map { |line_number, code| "line #{line_number}: `#{code}` was not read; any routes it draws are missing" })
      end

      it "names a call on either side of an operator and in a condition" do
        ["install_shop && true", "true && install_shop", "install_shop || true", "!install_shop", "if install_shop\nend", "while install_shop\nend"].each do |code|
          read("routes :web do\n#{code}\nend").list_of_unread_lines.should eq(["line 2: `install_shop` was not read; any routes it draws are missing"])
        end
      end

      it "takes configure and draw for Amber's on Amber's own objects only" do
        reading = read("Shop.configure { true }\nShop.draw(:web) { true }\nServer.configure { true }\nconfigure { true }\nshop.router.draw(:web) { true }\nAmber::Server.configure(1) { true }\nAmber::Server.draw { true }\nrouter(1).draw(:web) { true }\n::router.draw(:web) { true }\nAmber::Server.configure(shop: 1) { true }")
        reading.list_of_unread_lines.should eq([
          {1, "configure"}, {2, "draw"}, {3, "configure"}, {4, "configure"}, {5, "draw"}, {5, "router"}, {5, "shop"}, {6, "configure"}, {7, "draw"},
          {8, "draw"}, {8, "router"}, {9, "draw"}, {9, "router"}, {10, "configure"},
        ].map { |line_number, name| "line #{line_number}: `#{name}` was not read; any routes it draws are missing" })
        read("::Amber::Server.configure { true }\nrouter.draw(:web) { true }").list_of_unread_lines.should be_empty
      end

      it "forgets the name of the settings after the configuration, and when the name gets another value" do
        [
          "Amber::Server.configure do |app| end\napp = Shop.new\nCODE",
          "Amber::Server.configure do |app|\napp = SHOP\nCODE\nend",
          "Amber::Server.configure do |app|\nwhile true\nCODE\napp = SHOP\nend\nend",
          "Amber::Server.configure do |app|\nstock do\nCODE\napp = SHOP\nend\nend",
          "Amber::Server.configure do |app|\napp, shop = SHOP, 1\nCODE\nend",
          "Amber::Server.configure do |app|\nnamespace \"/a\" do |app|\nCODE\nend\nend",
          "Amber::Server.configure do\napp = SHOP\nCODE\nend",
        ].each do |source|
          {"app.port = 1" => "port=", "app.session[:a] = 1" => "[]="}.each do |code, name|
            line_number = source.lines.index!("CODE").to_u32 + 1
            read(source.sub("CODE", code)).list_of_unread_lines.should contain("line #{line_number}: `#{name}` was not read; any routes it draws are missing")
          end
        end
      end

      it "takes only what writes a setting for one" do
        {
          "app.install_shop"              => %w[install_shop],
          "app.shop.port = 1"             => %w[port= shop],
          "app.server(1).port = 1"        => %w[port= server],
          "app.server { true }.port = 1"  => %w[port= server],
          "app == 1"                      => %w[==],
          "app.server >= 1"               => %w[>= server],
          "app.port == 1"                 => %w[== port],
          "app.port >= 1"                 => %w[>= port],
          "app.port != 1"                 => %w[!= port],
          "app[1]"                        => %w([]),
          "shop.port = 1"                 => %w[port= shop],
          "settings.port = 1"             => %w[port= settings],
          "app.port += 1"                 => ["app.port += 1", "port"],
          "app.port = shop(Shop.new)"     => %w[shop new],
          "app.port = Shop.new(Shop.new)" => %w[new],
          "app.session[Shop.new] = 1"     => %w[new],
        }.each do |code, list_of_names|
          {code, read("Amber::Server.configure do |app|\n#{code}\nend").list_of_unread_lines}.should eq({code, remarks_on_line_2(list_of_names)})
        end
      end

      it "takes only a question to Amber.env and an object handed to Amber for harmless" do
        {
          "Amber.env.production"                                  => %w[production env],
          "Amber.env(1).production?"                              => %w[production? env],
          "Shop.env.production?"                                  => %w[production? env],
          "Amber.env.production? { true }"                        => %w[production? env],
          "Amber.env.production?(Shop.new)"                       => %w[new],
          "Amber.production?"                                     => %w[production?],
          "Shop.new"                                              => %w[new],
          %(get "/a", PetController, Shop.new)                    => %w[new],
          "pipeline(:web) { plug Shop.new { true } }"             => %w[new],
          "pipeline(:web) { plug shop.new }"                      => %w[new shop],
          "pipeline(:web) { plug Shop.build }"                    => %w[build],
          "pipeline(:web) { plug SHOP, Shop.new }"                => %w[new],
          "plug Shop.new"                                         => %w[plug new],
          %(get "/a", A, :b, {"a" => A}, Shop.new)                => %w[new],
          "pipeline(:web) { plug Shop.new(&SHOP) }"               => %w[new],
          "pipeline(:web) { }; plug SHOP"                         => %w[plug],
          "constraint(Shop.new) { Shop.new }"                     => %w[new],
          "pipeline(:web) { plug Shop.new(Shop.new) }"            => %w[new],
          "pipeline(:web) { plug Shop.new(a: Shop.new) }"         => %w[new],
          "pipeline(:web) { plug shop(Shop.new) }"                => %w[shop new],
          "pipeline(:web) { plug shop { Shop.new } }"             => %w[shop new],
          "pipeline(:web) { plug((Shop.new; Shop.new)) }"         => %w[new],
          "constraint(shop(Shop.new)) { }"                        => %w[shop new],
          %(get "/a", A, :b, {Shop.new => 1})                     => %w[new],
          %(get "/a", A, :b, {"a" => shop(Shop.new)})             => %w[shop new],
          %(get "/a", A, :b, {"a" => 1} of typeof(Shop.new) => B) => %w[typeof(Shop.new) new],
          %(get "/a", A, :b, Shop{"a" => Shop.new})               => %w[new],
          %(resources "/a", A, only: {"a" => Shop.new})           => %w[new],
        }.each do |code, list_of_names|
          {code, read("\n#{code}").list_of_unread_lines}.should eq({code, remarks_on_line_2(list_of_names)})
        end
        [
          "pipeline(:web) { plug Shop.new }", "pipeline(:web) { plug((Shop.new)) }", "constraint(A.new) { }", %(get "/a", A, :b, {"a" => A.new}),
          %(resources "/a", A, constraints: {"a" => A.new}), "Amber::Server.configure do |app|\napp.port = Shop.new\napp.session[1] = (Shop.new)\nend",
        ].each { |code| {code, read(code).list_of_unread_lines}.should eq({code, [] of String}) }
      end

      it "names a call that only looks like one of the routing DSL, and reads what stands beside and inside it" do
        route = "get(\"/a\", PetController, :index)"
        in_a_block = {"/a", "inside a block that was not read"}
        [
          {"PETS && #{route}", [] of String, [{"/a", "inside a condition"}]},
          {"Shop.#{route}", ["`get`"], [] of {String, String}},
          {"::#{route}", ["`get`"], [] of {String, String}},
          {"Shop.routes(:web) { #{route} }", ["`routes`"], [in_a_block]},
          {"router.shelve(:web) { #{route} }", ["`shelve`", "`router`"], [in_a_block]},
          {"shop.draw(:web) { #{route} }", ["`draw`", "`shop`"], [in_a_block]},
          {"router.draw(:web, namespace: \"/shop\") { #{route} }", [] of String, [{"/shop/a", nil}]},
          {"router.draw(:web)", ["`draw`", "`router`"], [] of {String, String}},
          {"routes :web, &draw_shop", ["the block of `routes`", "`draw_shop`"], [] of {String, String}},
          {"websocket(\"/chat\", ChatSocket) { draw_shop }", ["`draw_shop`"], [{"/chat", nil}]},
          {"get(\"/a\") { draw_shop }", ["`draw_shop`"], [{"/a", "arguments not read"}]},
          {"pipeline(:web) { plug(SHOP) { draw_shop } }", ["`draw_shop`"], [] of {String, String}},
          {"Amber.shop.production?", ["`production?`", "`shop`"], [] of {String, String}},
          {"Amber.env(shop: 1).production?", ["`production?`", "`env`"], [] of {String, String}},
          {"case 1; when .draw_shop; end", ["`draw_shop`"], [] of {String, String}},
        ].each do |code, list_of_subjects, list_of_rows|
          reading = read(code)
          {code, reading.list_of_routes.map { |written| {written.uri_pattern, written.note} }}.should eq({code, list_of_rows})
          {code, reading.list_of_unread_lines}.should eq({code, list_of_subjects.map { |subject| "line 1: #{subject} was not read; any routes it draws are missing" }})
        end
      end

      it "keeps a route whose controller or socket is no type, with a note and a remark" do
        reading = read(<<-CRYSTAL)
          get "/pets", controller_for(SHOP), :index
          get "/pets", Admin::PetController, :index
          resources "/toys", controller_for(SHOP), only: [:index]
          websocket "/chat", socket_for(SHOP)
          websocket "/chat", Admin::ChatSocket
          CRYSTAL
        reading.list_of_routes.map { |route| {route.controller_name, route.note} }.should eq([
          {"controller_for(SHOP)", "controller not read"}, {"Admin::PetController", nil}, {"controller_for(SHOP)", "controller not read"},
          {"socket_for(SHOP)", "socket not read"}, {"Admin::ChatSocket", nil},
        ])
        reading.list_of_unread_lines.should eq({1 => "controller_for", 3 => "controller_for", 4 => "socket_for"}.map do |line_number, name|
          "line #{line_number}: `#{name}` was not read; any routes it draws are missing"
        end)
      end

      it "gives a call in a chain the line of its own name, and names it once" do
        read("shop\n  .stock\n  .draw_all.draw_all").list_of_unread_lines.should eq({3 => "draw_all", 2 => "stock", 1 => "shop"}.map do |line_number, name|
          "line #{line_number}: `#{name}` was not read; any routes it draws are missing"
        end)
      end

      it "names an unknown call with a block by its line, and lists the routes in the block" do
        reading = read("routes :web do\n  install_shop { true }\n  install_shop do\n    get \"/a\", PetController, :index\n  end\nend")
        reading.list_of_routes.map { |route| {route.uri_pattern, route.note, route.line_number} }.should eq([{"/a", "inside a block that was not read", 4}])
        reading.list_of_unread_lines.should eq([
          "line 2: `install_shop` was not read; any routes it draws are missing",
          "line 3: `install_shop` was not read; any routes it draws are missing",
        ])
      end

      it "names a block that is written elsewhere, for each call of the routing DSL that takes one" do
        ["routes :web, &SHOP", "namespace \"/a\", &SHOP", "api_version \"v1\", &SHOP", "constraint A, &SHOP", "resources \"/a\", A, only: [] of Symbol, &SHOP"].each do |line|
          reading = read("\n#{line}")
          reading.list_of_routes.should be_empty
          reading.list_of_unread_lines.should eq(["line 2: the block of `#{line.split.first}` was not read; any routes it draws are missing"])
        end
        read("Amber::Server.configure(&SHOP)").list_of_unread_lines.should eq(["line 1: `configure` was not read; any routes it draws are missing"])
      end

      it "names the line of each branch of macro code it cannot read" do
        reading = read("\n{% if flag?(:shop) %}\n  get(\n{% else %}\n  get[\n{% end %}")
        reading.list_of_routes.should be_empty
        reading.list_of_unread_lines.should eq([2, 4].map { |line_number| "line #{line_number}: macro code was not read; any routes it draws are missing" })
      end

      it "names macro code wherever it stands, and passes over the conditions of macro tags" do
        reading = read("routes :web do\n  {{ SHOP }}\n  {% shop = 1 %}\nend\n{% if flag?(:shop) %}\n{% end %}\n{% for shop in shops %}\n{% end %}")
        reading.list_of_unread_lines.should eq([2, 3].map { |line_number| "line #{line_number}: macro code was not read; any routes it draws are missing" })
      end

      it "names a required file, a macro, a method and a class, and lists the routes in the last two with a note" do
        reading = read(<<-CRYSTAL)
          require "amber"
          require "./shop_routes"
          macro shop
            get "/shop", ShopController, :index
          end
          def helper
            get "/helper", ShopController, :index
          end
          class Shop
            routes :web do
              get "/", HomeController, :index
            end
          end
          CRYSTAL
        reading.list_of_routes.map { |route| {route.uri_pattern, route.note, route.line_number} }.should eq([
          {"/helper", "inside code that was not read", 7}, {"/", "inside code that was not read", 11},
        ])
        reading.list_of_unread_lines.should eq({2 => %(require "./shop_routes"), 3 => "the macro shop", 6 => "`def helper`", 9 => "`class Shop`"}.map do |line_number, code|
          "line #{line_number}: #{code} was not read; any routes it draws are missing"
        end)
      end
    end
  end

  describe "#perform" do
    it "reads the routes in the order they are written" do
      reading = read("routes :web do\n  get \"/b\", BController, :show\n  get \"/a\", AController, :show\nend")
      reading.list_of_routes.map(&.uri_pattern).should eq(["/b", "/a"])
      reading.list_of_unread_lines.should be_empty
    end

    context "at the boundary" do
      it "reads an empty file, and only a comment, as no routes" do
        read("").list_of_routes.should be_empty
        read("# get \"/\", HomeController, :index").list_of_routes.should be_empty
      end

      LIST_OF_DEEP_ROUTES_FILES.each do |shape_name, (link_count, source)|
        it "reads #{shape_name} that is as deep as the limit" do
          read("\n#{source.call(link_count)}").list_of_routes.should_not be_empty
        end
      end

      it "counts no bracket in a comment, a string, a character or a regular expression" do
        brackets = "(" * 101
        route = %(get "/a", PetController, :index)
        read("# #{brackets}\n#{route}").list_of_routes.size.should eq(1)
        read("#{route} # #{brackets}").list_of_routes.size.should eq(1)
        read(%(#{route}, {"id" => "#{brackets}"})).list_of_routes.size.should eq(1)
        read(%(#{route}, {"id" => %q<#{brackets}>})).list_of_routes.size.should eq(1)
        read(%(#{route}, {"id" => [#{"'(', " * 101}]})).list_of_routes.size.should eq(1)
        read(%(#{route}, {"id" => /[#{brackets}]/})).list_of_routes.size.should eq(1)
      end

      it "counts a closed bracket no longer, and one met twice once" do
        read("a\n(1)\n" * 101).list_of_routes.should be_empty
        read("[1]\n{1}\n\"\#{1}\"\n{{1}}\n" * 101).list_of_routes.should be_empty
      end

      LIST_OF_OPEN_BRACKETS.each do |name, (bracket_count, opening, closing)|
        it "reads #{name} as deep as the limit" do
          read(nested_in_brackets(100_u8 - bracket_count, opening, closing)).list_of_routes.should be_empty
        end
      end
    end

    context "just past the boundary" do
      {"a NUL byte" => {"\0", "a NUL byte ends the code"}, "a #<loc:...> directive" => {"#<loc:\"config/routes.cr\",90,1>", "a #<loc:...> directive moves the line numbers"}}.each do |name, (text, message)|
        it "refuses #{name} by the line it stands on, wherever that is" do
          route = %(get "/a", PetController, :index)
          {
            "#{text}\n#{route}"                                      => 1,
            "#{route}\n#{text}"                                      => 2,
            "\r\n\r\n#{route}\r\n#{text}#{route}"                    => 4,
            "#{route}\n{% if A %}\n{% else %}\n\n#{text}\n{% end %}" => 5,
          }.each do |source, line_number|
            expect_raises(AmberCLI::Routes::UnreadableRoutesFileError, /\Aline #{line_number}: #{Regex.escape(message)}\z/) { read(source) }
          end
        end
      end

      it "reads the text of a directive in a comment and in a string like any other" do
        reading = read(%(# a #<loc:push>\nget "/a#<loc:pop>", PetController, :index\ndraw_shop))
        reading.list_of_routes.map { |route| {route.uri_pattern, route.line_number} }.should eq([{"/a#<loc:pop>", 2}])
        reading.list_of_unread_lines.should eq(["line 3: `draw_shop` was not read; any routes it draws are missing"])
      end

      it "counts the brackets and calls around macro code with those in it" do
        brackets = ->(count : UInt8) { "\n#{"(" * 50}{% if A %}\n#{"(" * count}1#{")" * count}\n{% end %}#{")" * 50}" }
        read(brackets.call(50_u8)).list_of_unread_lines.should be_empty
        expect_raises(AmberCLI::Routes::UnreadableRoutesFileError, "line 3: more than 100 brackets are open") { read(brackets.call(51_u8)) }
        calls = ->(count : UInt8) { "#{"if a\n" * 50}{% if A %}\n#{"a " * count}1\n{% end %}#{"\nend" * 50}" }
        expect_raises(AmberCLI::Routes::UnreadableRoutesFileError, "line 52: nested more than 120 levels deep") { read(calls.call(76_u8)) }
        expect_raises(AmberCLI::Routes::UnreadableRoutesFileError, "line 52: syntax nesting too deep (exceeds 127)") { read(calls.call(77_u8)) }
      end

      it "counts the levels of every piece around macro code" do
        LIST_OF_PIECES_AROUND_MACRO_CODE.each do |piece|
          source = ->(call_count : UInt8) { piece % "{% if A %}\na#{".b" * (call_count - 1)}\n{% end %}" }
          levels = CountLevelsOfMacroCode.new
          Crystal::Parser.parse(source.call(1_u8)).accept(levels)
          call_count = AmberCLI::Routes::ReadWrittenRoutes::MAXIMUM_TREE_DEPTH - levels.level_count
          {piece, read(source.call(call_count)).list_of_unread_lines.empty?}.should eq({piece, false})
          expect_raises(AmberCLI::Routes::UnreadableRoutesFileError, /^line \d: nested more than 120 levels deep$/) { read(source.call(call_count + 1)) }
        end
      end

      it "goes back a level after every piece" do
        LIST_OF_PIECES_AROUND_MACRO_CODE.each do |piece|
          source = "#{piece % 1}\n" * 130 + "{% if A %}\ndraw_shop\n{% end %}"
          {piece, read(source).list_of_unread_lines.last}.should eq({piece, "line #{source.lines.size - 1}: `draw_shop` was not read; any routes it draws are missing"})
        end
      end

      it "notes the condition of `{% if %}` unless it is `true` by itself" do
        {"true" => nil, "false" => "inside a condition", "A" => "inside a condition"}.each do |condition, note|
          {condition, read("{% if #{condition} %}\nget \"/a\", A, :b\n{% end %}").list_of_routes.map(&.note)}.should eq({condition, [note]})
        end
      end

      it "takes a name with macro code in it for read only outside macro code" do
        read(%({% if A %}\n{% end %}\nget "/{{id}}", A, :"{%b%}")).list_of_routes.map { |route| {route.uri_pattern, route.action_name, route.note} }
          .should eq([{"/{{id}}", "{%b%}", nil}])
        {
          %(get "/{{id}}", A, :b)                   => "path not read",
          %(get "/{% id %}", A, :b)                 => "path not read",
          %(resources "/a", A, only: [:"{{id}}"])   => "filter not read",
          %(resources "/a", A, except: [:"{{id}}"]) => "filter not read",
        }.each do |code, note|
          {code, read("{% begin %}\n#{code}\n{% end %}").list_of_routes.map(&.note).uniq!}.should eq({code, [note]})
        end
      end

      it "refuses one open bracket more in a line that also has a comment and a string" do
        expect_raises(AmberCLI::Routes::UnreadableRoutesFileError, "line 2: more than 100 brackets are open") do
          read("\n#{"(" * 101}\")\"#{")" * 101} # )")
        end
      end

      LIST_OF_OPEN_BRACKETS.each do |name, (bracket_count, opening, closing)|
        it "refuses #{name} one bracket deeper than the limit" do
          expect_raises(AmberCLI::Routes::UnreadableRoutesFileError, "line 2: more than 100 brackets are open") do
            read(nested_in_brackets(101_u8 - bracket_count, opening, closing))
          end
        end
      end

      it "refuses one open bracket more in macro code, by its line" do
        expect_raises(AmberCLI::Routes::UnreadableRoutesFileError, "line 3: more than 100 brackets are open") do
          read("{% if A %}\n{% else %}\n#{"(" * 101}1#{")" * 101}\n{% end %}")
        end
        read("{% if A %}\n{% else %}\n#{"(" * 100}1#{")" * 100}\n{% end %}").list_of_unread_lines.should be_empty
      end

      it "refuses a closed bracket that was never opened" do
        expect_raises(AmberCLI::Routes::UnreadableRoutesFileError, "line 2: unexpected token: \")\"") { read("\n)") }
      end

      it "names the line with a byte that is not UTF-8" do
        ["get \"/\xFF\"", "# \xFF"].each do |line|
          source = "routes :web do\n  #{line}\nend"
          expect_raises(AmberCLI::Routes::UnreadableRoutesFileError, "line 2: a byte is not UTF-8") { read(source) }
        end
      end

      LIST_OF_DEEP_ROUTES_FILES.each do |shape_name, (link_count, source)|
        it "refuses #{shape_name} one link longer, and one of any length" do
          too_deep = /^line \d+: nested more than #{AmberCLI::Routes::ReadWrittenRoutes::MAXIMUM_TREE_DEPTH} levels deep$/
          expect_raises(AmberCLI::Routes::UnreadableRoutesFileError, too_deep) { read("\n#{source.call(link_count + 1)}") }
          expect_raises(AmberCLI::Routes::UnreadableRoutesFileError, /^line \d+: /) { read("\n#{source.call(20_000_u16)}") }
        end
      end

      {"" => "", "{% if true %}" => "{% end %}", "{% verbatim do %}" => "{% end %}"}.each do |opening, closing|
        it "refuses a call or an operator past the parser's limit after #{opening.inspect}" do
          {
            "#{"a " * 126}1"  => "nested more than 120 levels deep",
            "#{"a " * 127}1"  => "syntax nesting too deep (exceeds 127)",
            "#{"!" * 140}1"   => "syntax nesting too deep (exceeds 128)",
            "#{"1.." * 140}1" => "syntax nesting too deep (exceeds 128)",
          }.each do |code, message|
            expect_raises(AmberCLI::Routes::UnreadableRoutesFileError, /\Aline 2: #{Regex.escape(message)}\z/) { read("#{opening}\n#{code}\n#{closing}") }
          end
        end
      end

      it "refuses macro tags inside each other past the parser's limit" do
        expect_raises(AmberCLI::Routes::UnreadableRoutesFileError, /\Aline \d+: syntax nesting too deep/) { read("{% if true %}\n" * 5000 + "{% end %}\n" * 5000) }
      end

      it "names the line a chain past the limit stands on, in macro code too" do
        chain = "get \"/a\", A#{".b" * 200}, :b"
        expect_raises(AmberCLI::Routes::UnreadableRoutesFileError, /^line 3: nested/) { read("# routes\n\n#{chain}") }
        expect_raises(AmberCLI::Routes::UnreadableRoutesFileError, /^line 4: nested/) { read("\n{% if flag?(:a) %}\n\n#{chain}\n{% end %}") }
      end

      it "names the line of a file that is not Crystal" do
        expect_raises(AmberCLI::Routes::UnreadableRoutesFileError, /^line 2: /) { read("\nroutes :web do") }
      end
    end
  end
end
