require "../spec_helper"
require "../support/deep_routes_files"
require "json"

# What the pinned Amber draws for each form, written by
# scripts/probe_written_routes.rb from a compiled application.
private struct DrawnForms
  include JSON::Serializable
  getter amber_commit : String
  getter forms : Array(DrawnForm)
end

private struct DrawnForm
  include JSON::Serializable
  getter group : String
  getter source : String?
  getter routes : Array(Tuple(String, String, String, String, String, String, Bool))?
  getter compiler_error : String?
end

private DRAWN_FORMS = DrawnForms.from_json(File.read(File.join(__DIR__, "../fixtures/written_routes.json")))

# The forms with a part that only the running application knows, and the note
# each gets. Every other form is read exactly.
private NOTE_BY_FORM = {
  %(get "/pets", PetController, "index")                                                                           => "action not read",
  %(get :pets, PetController, :index)                                                                              => "path not read",
  %(get PETS, PetController, :index)                                                                               => "path not read",
  %q(get "/pets/#{PETS}", PetController, :index)                                                                   => "path not read",
  %(get "/pets/" + "all", PetController, :index)                                                                   => "path not read",
  %(websocket PETS, ChatSocket)                                                                                    => "path not read",
  %q(%w[a b].each do |part|) + "\n" + %q(  get "/#{part}", PetController, :index) + "\nend"                        => "inside a block that was not read, path not read",
  "{% for part in %w[a b] %}\n  get \"/{{part.id}}\", PetController, :index\n{% end %}"                            => "inside a loop",
  "{% if true %}\n  get \"/a\", PetController, :index\n{% else %}\n  get \"/b\", PetController, :index\n{% end %}" => "inside a condition",
  "if PETS.empty?\n  get \"/a\", PetController, :index\nelse\n  get \"/b\", PetController, :index\nend"            => "inside a condition",
  %(get "/a", PetController, :index if PETS.empty?)                                                                => "inside a condition",
  "namespace(PETS) do\n  get \"/a\", PetController, :index\nend"                                                   => "scope not read",
  "routes :api, PETS do\n  get \"/pets\", PetController, :index\nend"                                              => "scope not read",
}

private def read(source : String) : AmberCLI::Routes::ReadWrittenRoutes
  AmberCLI::Routes::ReadWrittenRoutes.new(source).tap(&.perform)
end

# The probe draws each form inside `routes :web do`, except whole pipelines.
private def written(form : DrawnForm, source : String) : String
  form.group == "pipeline" ? source : "routes :web do\n#{source}\nend"
end

describe AmberCLI::Routes::ReadWrittenRoutes do
  describe "#visit" do
    it "is compared with the Amber that new applications get" do
      # On a new Amber: ruby scripts/probe_written_routes.rb APPLICATION
      DRAWN_FORMS.amber_commit.should eq(AmberCLI::AmberRelease::COMMIT)
      DRAWN_FORMS.forms.size.should eq(195)
      DRAWN_FORMS.forms.compact_map(&.source).to_set.superset_of?(NOTE_BY_FORM.keys.to_set).should be_true
    end

    DRAWN_FORMS.forms.each do |form|
      next unless source = form.source

      if list_of_drawn_routes = form.routes
        it "reads as Amber draws it: #{source.inspect}" do
          list_of_routes = read(written(form, source)).list_of_routes
          if note = NOTE_BY_FORM[source]?
            list_of_routes.should_not be_empty
            list_of_routes.map(&.note).uniq!.should eq([note])
          else
            list_of_routes.map(&.note).compact.should be_empty
            list_of_routes.map { |route| {route.verb, route.uri_pattern, route.controller_name, route.action_name} }.should eq(
              list_of_drawn_routes.map { |route| {route[0], route[1].squeeze('/'), route[2], route[3]} })
            list_of_routes.each_with_index do |route, index|
              next if route.verb == "websocket" # Amber keeps neither for a socket.
              {route.pipeline_name, route.scope}.should eq({list_of_drawn_routes[index][4], list_of_drawn_routes[index][5]})
            end
          end
          list_of_drawn_routes.all?(&.[6]).should be_true
        end
      elsif form.group == "filter"
        it "guesses nothing for a filter Amber refuses: #{source.inspect}" do
          begin
            list_of_routes = read(written(form, source)).list_of_routes
          rescue AmberCLI::Routes::UnreadableRoutesFileError
            next
          end
          next if source.includes?("Regex") || source.includes?("/\\d+/") # A constraint is refused, not the filter.
          list_of_routes.map(&.action_name).should eq(%w[index new create show edit update update destroy])
          list_of_routes.map(&.note).uniq!.should eq(["filter not read"])
        end
      end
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

      it "names the line of macro code it cannot read" do
        read("\n{% if flag?(:shop) %}\n  get(\n{% end %}").list_of_unread_lines.should eq(["line 2: macro code was not read; any routes it draws are missing"])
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

      it "reads the deepest nesting it accepts" do
        deepest = AmberCLI::Routes::ReadWrittenRoutes::MAXIMUM_BRACKET_DEPTH
        read("#{"(" * deepest}1#{")" * deepest}").list_of_routes.should be_empty
      end

      LIST_OF_DEEP_ROUTES_FILES.each do |shape_name, (link_count, source)|
        it "reads #{shape_name} that is as deep as the limit" do
          read("\n#{source.call(link_count)}").list_of_routes.should_not be_empty
        end
      end

      it "counts no bracket of a comment line" do
        read("# (((\n" * 100).list_of_routes.should be_empty
      end
    end

    context "just past the boundary" do
      it "refuses one open bracket more" do
        too_deep = AmberCLI::Routes::ReadWrittenRoutes::MAXIMUM_BRACKET_DEPTH.to_u32 + 1
        expect_raises(AmberCLI::Routes::UnreadableRoutesFileError, "line 2: more than #{too_deep - 1} brackets are open") do
          read("\n#{"(" * too_deep}1#{")" * too_deep}")
        end
      end

      LIST_OF_DEEP_ROUTES_FILES.each do |shape_name, (link_count, source)|
        it "refuses #{shape_name} one link longer, and one of any length" do
          too_deep = /^line \d+: nested more than #{AmberCLI::Routes::ReadWrittenRoutes::MAXIMUM_TREE_DEPTH} levels deep$/
          expect_raises(AmberCLI::Routes::UnreadableRoutesFileError, too_deep) { read("\n#{source.call(link_count + 1)}") }
          expect_raises(AmberCLI::Routes::UnreadableRoutesFileError, /^line \d+: /) { read("\n#{source.call(20_000_u16)}") }
        end
      end

      it "answers calls inside each other by the tree up to 128, then by the parser" do
        expect_raises(AmberCLI::Routes::UnreadableRoutesFileError, "line 2: nested more than 120 levels deep") { read("\n#{"a " * 127}1") }
        expect_raises(AmberCLI::Routes::UnreadableRoutesFileError, "line 2: syntax nesting too deep (exceeds 128)") { read("\n#{"a " * 128}1") }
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
