require "../mcp/spec_helper"

private def routes_from(source : String) : Array(Tuple(String, String, String))
  with_mcp_tempdir do |dir|
    file = File.join(dir, "routes.cr")
    File.write(file, source)
    command = AmberCLI::Commands::RoutesCommand.new("routes")
    command.parse_routes(file)
    return command.routes.map { |route| {route["Verb"], route["URI Pattern"], route["Action"]} }
  end
  fail "the routes were not read"
end

describe AmberCLI::Commands::RoutesCommand do
  describe "#parse_routes" do
    it "draws the seven actions of an unfiltered resource, update twice" do
      routes_from(%(resources "/pets", PetController)).should eq([
        {"get", "/pets", "index"},
        {"get", "/pets/:id", "show"},
        {"get", "/pets/new", "new"},
        {"get", "/pets/:id/edit", "edit"},
        {"post", "/pets", "create"},
        {"patch", "/pets/:id", "update"},
        {"put", "/pets/:id", "update"},
        {"delete", "/pets/:id", "destroy"},
      ])
    end

    it "leaves out what except: names, as the scaffold writes it" do
      routes_from(%(resources "/pets", PetController, except: [:index, :show])).should eq([
        {"get", "/pets/new", "new"},
        {"get", "/pets/:id/edit", "edit"},
        {"post", "/pets", "create"},
        {"patch", "/pets/:id", "update"},
        {"put", "/pets/:id", "update"},
        {"delete", "/pets/:id", "destroy"},
      ])
    end

    it "keeps only what only: names, also after another argument" do
      expected = [{"get", "/pets", "index"}, {"get", "/pets/:id", "show"}]
      routes_from(%(resources "/pets", PetController, only: [:index, :show])).should eq(expected)
      routes_from(%(resources "/pets", PetController, constraints: {"id" => :numeric}, only: [:show, :index])).should eq(expected)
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

    context "at the boundary" do
      it "draws nothing for an empty only: and everything for an empty except:" do
        routes_from(%(resources "/pets", PetController, only: [])).should be_empty
        routes_from(%(resources "/pets", PetController, except: [])).size.should eq(8)
      end

      it "retains earlier routes across an empty file and a second declaration" do
        with_mcp_tempdir do |root|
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

      it "leaves the command empty when the routes file is missing" do
        with_mcp_tempdir do |root|
          command = AmberCLI::Commands::RoutesCommand.new("routes")
          expect_raises(File::NotFoundError, /routes.cr/) { command.parse_routes(File.join(root, "routes.cr")) }
          command.routes.should be_empty
        end
      end
    end
  end

  describe "without a path" do
    it "reads config/routes.cr of the working directory without a path" do
      with_fixture_app do |app|
        Dir.cd(app) do
          command = AmberCLI::Commands::RoutesCommand.new("routes")
          command.execute
          command.routes.first["Controller"].should eq("HomeController")
          command.routes.size.should eq(10)
        end
      end
    end
  end
end
