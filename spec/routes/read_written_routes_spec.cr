require "../spec_helper"
require "../support/deep_routes_files"
require "../support/list_of_enclosing_pieces"
require "json"

# Each written form with what the pinned Amber draws for it, or why it does not
# compile, and what `amber routes` reads in it. scripts/probe_written_routes.rb
# reads the same table and writes Amber's part from a compiled application.
private struct WrittenForms
  include JSON::Serializable
  getter amber_commit : String
  getter forms : Array(WrittenForm)
end

# What is read in a form: its rows and remarks, or the error of the whole file.
private struct Reading
  include JSON::Serializable
  getter rows : Array(Tuple(String, String, String, String, String, String, String?, UInt32))?
  getter remarks : Array(String)?
  getter error : String?

  def initialize(@rows, @remarks, @error = nil) : Nil
  end

  # Whether every route of the form is listed, and none with a note.
  def complete? : Bool
    return false unless rows = @rows
    @remarks == [] of String && rows.all?(&.[6].nil?)
  end
end

private struct WrittenForm
  include JSON::Serializable
  getter group : String
  getter source : String
  getter reads_as : Reading
  getter routes : Array(Tuple(String, String, String, String, String, String, Bool))?
  getter compiler_error : String?
end

private WRITTEN_FORMS = WrittenForms.from_json(File.read(File.join(__DIR__, "../fixtures/written_routes.json")))

private def read(source : String) : AmberCLI::Routes::ReadWrittenRoutes
  AmberCLI::Routes::ReadWrittenRoutes.new(source).tap(&.perform)
end

# The probe draws each form inside `routes :web do`, except whole pipelines.
private def reading_of(form : WrittenForm) : Reading
  reading = read(form.group == "pipeline" ? form.source : "routes :web do\n#{form.source}\nend")
  rows = reading.list_of_routes.map do |route|
    {route.verb, route.uri_pattern, route.controller_name, route.action_name, route.pipeline_name, route.scope, route.note, route.line_number}
  end
  Reading.new(rows, reading.list_of_unread_lines)
rescue ex : AmberCLI::Routes::UnreadableRoutesFileError
  Reading.new(nil, nil, ex.message)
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
    enclose(list_of_pieces, "", "", [] of String, is_inside_routes: false, is_inside_a_setup: false)
  end

  private def enclose(list_of_pieces : Array(EnclosingPiece), scope : String, pipeline_name : String, list_of_notes : Array(String), is_inside_routes : Bool, is_inside_a_setup : Bool) : Nil
    unless piece = list_of_pieces.first?
      write_route("/inside", scope, pipeline_name, list_of_notes)
      write("draw_shop")
      remark("draw_shop") if is_inside_routes || !is_inside_a_setup
      return
    end

    write(piece.opening)
    list_of_inner_notes = list_of_notes.dup
    if note = piece.note
      list_of_inner_notes << note
    end
    if unknown_call = piece.unknown_call
      # Only outside the routes blocks is `configure` known to run its block once.
      is_the_configuration = unknown_call == "configure" && !is_inside_routes
      remark(unknown_call) if !is_the_configuration && (is_inside_routes || !is_inside_a_setup)
      list_of_inner_notes << "inside a block that was not read" if unknown_call == "configure" && is_inside_routes
    end
    inner_scope = scope + piece.scope
    inner_pipeline_name = piece.pipeline_name || pipeline_name
    if second_branch = piece.second_branch
      write_route("/first", inner_scope, inner_pipeline_name, list_of_inner_notes)
      write(second_branch)
    end
    enclose(list_of_pieces[1..], inner_scope, inner_pipeline_name, list_of_inner_notes,
      is_inside_routes || !piece.pipeline_name.nil?, is_inside_a_setup || piece.is_a_setup)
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

describe AmberCLI::Routes::ReadWrittenRoutes do
  describe "#visit" do
    it "is compared with the Amber that new applications get, one time for each form" do
      # On a new Amber: ruby scripts/probe_written_routes.rb APPLICATION
      WRITTEN_FORMS.amber_commit.should eq(AmberCLI::AmberRelease::COMMIT)
      WRITTEN_FORMS.forms.size.should eq(202)
      WRITTEN_FORMS.forms.map(&.source).tally.select { |_, count| count > 1 }.should be_empty
    end

    WRITTEN_FORMS.forms.each do |form|
      it "reads #{form.source.inspect} as the table says" do
        reading_of(form).should eq(form.reads_as)
      end
    end

    it "agrees with Amber on every form it reads completely" do
      list_of_complete_forms = WRITTEN_FORMS.forms.select { |form| form.routes && form.reads_as.complete? }
      list_of_complete_forms.size.should eq(153)
      list_of_complete_forms.each do |form|
        # Amber keeps neither pipeline nor scope for a socket.
        list_of_read_routes = form.reads_as.rows.try &.map { |row| {row[0], row[1], row[2], row[3]} + (row[0] == "websocket" ? {"", ""} : {row[4], row[5]}) }
        list_of_drawn_routes = form.routes.try &.map { |route| {route[0], route[1].squeeze('/'), route[2], route[3], route[4], route[5]} }
        {form.source, list_of_read_routes}.should eq({form.source, list_of_drawn_routes})
      end
    end

    it "is held to routes that Amber answers" do
      WRITTEN_FORMS.forms.compact_map(&.routes).flatten.all?(&.[6]).should be_true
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
          list_of_routes.map(&.note).compact.should be_empty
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
      it "names nothing that only configures the application" do
        read(<<-CRYSTAL).list_of_unread_lines.should be_empty
          PORT = port_from(ENV)
          class Shop
            include JSON::Serializable
            getter shelf : String
          end
          Amber::Server.configure do |app|
            app.port = PORT
            app.session.merge!(secure)
            settings.name = shop_name
            settings.session[:key] = "shop"
            settings.logging.filter.concat(LIST_OF_FILTERS)
            Amber.settings.port = PORT
            Colorize.enabled = false
            LIST_OF_SHOPS.first.port = PORT
            Amber.settings.logging.filter.concat(LIST_OF_FILTERS)
            handler.plug(Amber::Pipe::Error.new)
            router
            limit = limit_of(app)
            limit += extra_limit
            first, last = both_limits
            count : Int32 = count_of(app)
            pipeline :web, :api do
              plug Amber::Pipe::Error.new
              shop_pipes
            end
          end
          CRYSTAL
      end

      it "names a call that follows an assignment and a class" do
        reading = read("Amber::Server.configure do\n  limit = limit_of(1)\n  admin_routes\nend\nclass Shop\n  getter shelf : String\nend\nshop_routes")
        reading.list_of_unread_lines.should eq([
          "line 3: `admin_routes` was not read; any routes it draws are missing",
          "line 8: `shop_routes` was not read; any routes it draws are missing",
        ])
      end

      it "says what it could not tell apart when arguments are passed on" do
        reading = read("routes :web do\n  get *ARGUMENTS\n  resources \"/pets\", PetController, **OPTIONS\n  resources *ARGUMENTS\nend")
        reading.list_of_routes.map { |route| {route.verb, route.note} }.should eq(
          [{"get", "arguments not read"}] +
          %w[get get post get get put patch delete].map { |verb| {verb, "filter not read"} } +
          [{"resources", "arguments not read"}])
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
          end
          CRYSTAL
        reading.list_of_routes.map(&.uri_pattern).should eq(["/"])
        reading.list_of_unread_lines.should eq({1 => "install_shop", 3 => "admin_routes", 4 => "draw_all", 5 => "add", 7 => "shop_routes", 9 => "other_routes"}.map do |line_number, name|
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

      it "names a macro expression that may write routes, and no other macro code" do
        reading = read("routes :web do\n  {{ SHOP }}\n  {% shop = 1 %}\nend\n{{ SHOP }}\nclass Shop\n  {{ SHELF }}\n  routes :web do\n    {{ SHOP }}\n  end\nend")
        reading.list_of_unread_lines.should eq([2, 5, 9].map { |line_number| "line #{line_number}: macro code was not read; any routes it draws are missing" })
      end

      it "names a required file and a macro, and reads past a pipeline and a method" do
        reading = read(<<-CRYSTAL)
          require "amber"
          require "./shop_routes"
          macro shop
            get "/shop", ShopController, :index
          end
          def helper
            get "/helper"
          end
          Amber::Server.configure do
            pipeline :web do
              plug Amber::Pipe::Logger.new
            end
            routes :web do
              get "/", HomeController, :index
            end
          end
          CRYSTAL
        reading.list_of_routes.map { |route| {route.uri_pattern, route.note, route.line_number} }.should eq([{"/", nil, 14}])
        reading.list_of_unread_lines.should eq([
          %(line 2: require "./shop_routes" was not read; any routes it draws are missing),
          "line 3: the macro shop was not read; any routes it draws are missing",
        ])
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

      it "answers calls inside each other by the tree up to 127, then by the parser" do
        expect_raises(AmberCLI::Routes::UnreadableRoutesFileError, "line 2: nested more than 120 levels deep") { read("\n#{"a " * 126}1") }
        expect_raises(AmberCLI::Routes::UnreadableRoutesFileError, "line 2: syntax nesting too deep (exceeds 127)") { read("\n#{"a " * 127}1") }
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
