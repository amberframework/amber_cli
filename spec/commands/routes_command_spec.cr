require "../spec_helper"
require "../support/temporary_directory"

private def routes_from(source : String) : Array(Tuple(String, String, String))
  with_temporary_directory do |dir|
    file = File.join(dir, "routes.cr")
    File.write(file, source)
    command = AmberCLI::Commands::RoutesCommand.new("routes")
    command.parse_routes(file)
    return command.routes.map { |route| {route["Verb"], route["URI Pattern"], route["Action"]} }
  end
  fail "the routes were not read"
end

# Runs the command in an application whose routes file is *source*.
private def executed_with(source : String) : AmberCLI::Commands::RoutesCommand
  command = AmberCLI::Commands::RoutesCommand.new("routes")
  with_temporary_directory do |dir|
    Dir.mkdir(File.join(dir, "config"))
    File.write(File.join(dir, "config", "routes.cr"), source)
    Dir.cd(dir) { command.execute }
  end
  command
end

describe AmberCLI::Commands::RoutesCommand do
  describe "#parse_routes" do
    it "draws the seven actions of an unfiltered resource, update twice" do
      routes_from(%(resources "/pets", PetController)).should eq([
        {"get", "/pets", "index"},
        {"get", "/pets/new", "new"},
        {"post", "/pets", "create"},
        {"get", "/pets/:id", "show"},
        {"get", "/pets/:id/edit", "edit"},
        {"put", "/pets/:id", "update"},
        {"patch", "/pets/:id", "update"},
        {"delete", "/pets/:id", "destroy"},
      ])
    end

    it "leaves out what except: names, as the scaffold writes it" do
      routes_from(%(resources "/pets", PetController, except: [:index, :show])).should eq([
        {"get", "/pets/new", "new"},
        {"post", "/pets", "create"},
        {"get", "/pets/:id/edit", "edit"},
        {"put", "/pets/:id", "update"},
        {"patch", "/pets/:id", "update"},
        {"delete", "/pets/:id", "destroy"},
      ])
    end

    it "keeps only what only: names, also after another argument" do
      expected = [{"get", "/pets", "index"}, {"get", "/pets/:id", "show"}]
      routes_from(%(resources "/pets", PetController, only: [:index, :show])).should eq(expected)
      routes_from(%(resources "/pets", PetController, constraints: {"id" => :numeric}, only: [:index, :show])).should eq(expected)
    end

    it "puts the scope of the block in front of every pattern" do
      routes_from(<<-CRYSTAL).should eq([{"get", "/health", "show"}, {"get", "/api/status", "show"}, {"delete", "/api/pets/:id", "destroy"}])
        routes :web do
          get "/health", HealthController, :show
        end
        routes :api, "/api" do
          get "/status", StatusController, :show
          resources "pets", PetController, only: [:destroy]
        end
        CRYSTAL
    end

    {
      %(get "/pets", PetController, :index)                                              => [{"get", "/pets", "index"}],
      %(post "/pets", PetController, :create)                                            => [{"post", "/pets", "create"}],
      %(put "/pets", PetController, :update)                                             => [{"put", "/pets", "update"}],
      %(patch "/pets", PetController, :update)                                           => [{"patch", "/pets", "update"}],
      %(delete "/pets", PetController, :destroy)                                         => [{"delete", "/pets", "destroy"}],
      %(websocket "/chat", ChatSocket)                                                   => [{"websocket", "/chat", ""}],
      %(get("/pets", PetController, :index))                                             => [{"get", "/pets", "index"}],
      %(post("/pets", PetController, :create))                                           => [{"post", "/pets", "create"}],
      %(put("/pets", PetController, :update))                                            => [{"put", "/pets", "update"}],
      %(patch("/pets", PetController, :update))                                          => [{"patch", "/pets", "update"}],
      %(delete("/pets", PetController, :destroy))                                        => [{"delete", "/pets", "destroy"}],
      %(websocket("/chat", ChatSocket))                                                  => [{"websocket", "/chat", ""}],
      %(get "/a#b", PetController, :index)                                               => [{"get", "/a#b", "index"}],
      %(resources "pets", PetController, only: [:index, :create])                        => [{"get", "/pets", "index"}, {"post", "/pets", "create"}],
      %(resources "pets", PetController, only: %i[index create])                         => [{"get", "/pets", "index"}, {"post", "/pets", "create"}],
      %(resources "pets", PetController, except: %i[index show new edit update destroy]) => [{"post", "/pets", "create"}],
      %(resources("pets", PetController, only: [:index]))                                => [{"get", "/pets", "index"}],
      %(resources("pets", PetController, only: %i[index]))                               => [{"get", "/pets", "index"}],
    }.each do |declaration, expected|
      it "reads #{declaration}, also before a comment" do
        routes_from(declaration).should eq(expected)
        routes_from("  #{declaration} # only: [:show]").should eq(expected)
        routes_from("  #{declaration} # except: [:index, :create], it's \"all\"").should eq(expected)
      end
    end

    it "draws all seven actions when only a comment names some" do
      routes_from(%(resources "/pets", PetController # only: [:index])).size.should eq(8)
      routes_from(%(resources("/pets", PetController) # except: [:index])).size.should eq(8)
    end

    it "reads the pipeline and scope of a block in parentheses" do
      routes_from(<<-CRYSTAL).should eq([{"get", "/api/status", "show"}])
        routes(:api, "/api") do # scope: "/v2"
          get "/status", StatusController, :show
        end
        CRYSTAL
    end

    context "at the boundary" do
      it "reads past a quote that is a character or escaped" do
        routes_from(%q(get "/a", PetController, :index, {"id" => '"'} # only: [:show])).should eq([{"get", "/a", "index"}])
        routes_from(%q(resources "/a", PetController, constraints: {"id" => "\"#"}, only: [:index] # only: [:show])).should eq([{"get", "/a", "index"}])
      end

      it "reads a line of 200,000 letters at once" do
        Time.measure { routes_from("a" * 200_000).should be_empty }.should be < 5.seconds
      end

      it "draws nothing for an empty only: and everything for an empty except:" do
        routes_from(%(resources "/pets", PetController, only: [] of Symbol)).should be_empty
        routes_from(%(resources "/pets", PetController, except: [] of Symbol)).size.should eq(8)
      end

      it "notes the line of a declaration that was not read in full, and gives a clean one no note" do
        command = AmberCLI::Commands::RoutesCommand.new("routes")
        with_temporary_directory do |root|
          file = File.join(root, "routes.cr")
          File.write(file, %(get "/", HomeController, :index\nresources "/pets", PetController, only: LIST_OF_ACTIONS))
          command.parse_routes(file)
        end
        command.routes.size.should eq(9)
        command.routes.first.has_key?("Note").should be_false
        command.routes[1..].map(&.["Note"]).uniq!.should eq(["line 2: filter not read"])
      end

      it "retains earlier routes across an empty file and a second declaration" do
        with_temporary_directory do |root|
          file = File.join(root, "routes.cr")
          command = AmberCLI::Commands::RoutesCommand.new("routes")
          File.write(file, %(get "/", HomeController, :index))
          command.parse_routes(file)
          command.routes.size.should eq(1)
          first = command.routes.first
          File.write(file, "")
          command.parse_routes(file)
          command.routes.should eq([first])
          File.write(file, %(get "/posts", PostsController, :index))
          command.parse_routes(file)
          command.routes.size.should eq(2)
          command.routes.first.should be(first)
        end
      end
    end

    context "just past the boundary" do
      it "skips a commented declaration" do
        routes_from(%(# resources "/pets", PetController\n# get "/", HomeController, :index)).should be_empty
      end

      it "leaves the command empty when the routes file is not UTF-8" do
        with_temporary_directory do |root|
          file = File.join(root, "routes.cr")
          File.write(file, "get \"/a\", PetController, :index\r\nget \"/\xFF\", PetController, :index\r\n")
          command = AmberCLI::Commands::RoutesCommand.new("routes")
          expect_raises(AmberCLI::Routes::UnreadableRoutesFileError, "line 2: a byte is not UTF-8") { command.parse_routes(file) }
          command.routes.should be_empty
        end
      end

      it "leaves the command empty when the routes file is missing" do
        with_temporary_directory do |root|
          command = AmberCLI::Commands::RoutesCommand.new("routes")
          expect_raises(File::NotFoundError, /routes.cr/) { command.parse_routes(File.join(root, "routes.cr")) }
          command.routes.should be_empty
        end
      end
    end
  end

  describe "#execute" do
    it "reads config/routes.cr of the working directory without a path" do
      command = executed_with(<<-CRYSTAL)
        Amber::Server.configure do
          pipeline :web do
            plug Amber::Pipe::Logger.new
          end

          routes :web do
            get "/", HomeController, :index
            post "/sessions", SessionsController, :create
            resources "/posts", PostsController
          end
        end
        CRYSTAL
      command.routes.first["Controller"].should eq("HomeController")
      command.routes.size.should eq(10)
      command.list_of_unread_lines.should be_empty
    end

    context "at the boundary" do
      it "lists nothing for an empty file" do
        executed_with("").routes.should be_empty
      end
    end

    # How the program ends, and what it prints where, is in
    # spec/integration/routes_command_spec.cr.
    context "just past the boundary" do
      it "lists nothing for a file whose routes it cannot read, and keeps the line" do
        command = executed_with("routes :web do\n  draw_shop\nend")
        command.routes.should be_empty
        command.list_of_unread_lines.should eq(["line 2: `draw_shop` was not read; any routes it draws are missing"])
      end
    end
  end
end
