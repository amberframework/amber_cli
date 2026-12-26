#!/usr/bin/env ruby
# frozen_string_literal: true

# Draws every form of route line with the Amber that `amber new` pins, and
# writes what its router really holds to spec/fixtures/written_routes.json.
# spec/routes/read_written_routes_spec.cr holds `amber routes` to that table and
# fails when `amber new` pins another Amber than the table was drawn with.
#
#   amber new /tmp/shop --assume-yes --skip-agent-setup
#   ruby scripts/probe_written_routes.rb /tmp/shop
#
# CRYSTAL names the compiler (crystal-alpha when unset).

require "json"
require "open3"
require "tmpdir"

ROOT = File.expand_path("..", __dir__)
OUTPUT = File.join(ROOT, "spec/fixtures/written_routes.json")
COMPILER = ENV.fetch("CRYSTAL", "crystal-alpha")
JOBS = 6

def resources(rest)
  %(resources "/pets", PetController#{rest})
end

ALL = "index show new edit create update destroy"

# One entry per form; the text stands inside `routes :web do ... end`.
FILTERS = [
  "",
  ", only: [:index, :show]", ", only: %i[index show]", ", only: %i(index show)", ", only: %i{index show}",
  ", only: %i<index show>", ", only: %i|index show|", ", only: {:index, :show}", ", only: [:index, :show] of Symbol",
  ", only: [:\"index\"]", ", only: [:show, :index]", ", only: [:update]", ", only: [:index,]",
  ", only: %w[index show]", ", only: [\"index\"]", ", only: [\"index\", :show]", ", only: :index", ", only: \"index\"",
  ", only: []", ", only: %i[]", ", only: [] of Symbol", ", only: nil", ", only: false", ", only: true",
  ", only: LIST_OF_ACTIONS", ", only: [:index] + [:show]", ", only: [:index, :unknown]", ", only: [index]",
  ", only: [*LIST_OF_ACTIONS]", ", only: ([:index])", ", only: {index: 1}", ", only: {:index => 1}",
  ", except: [:index, :show]", ", except: %i[index show]", ", except: %i(index show)", ", except: {:index, :show}",
  ", except: %w[index show]", ", except: [\"index\"]", ", except: [\"index\", :show]", ", except: :index",
  ", except: \"index\"", ", except: []", ", except: %i[]", ", except: nil", ", except: false", ", except: true",
  ", except: LIST_OF_ACTIONS", ", except: [:unknown]", ", except: [index]", ", except: [*LIST_OF_ACTIONS]",
  ", except: ([:index])", ", except: %i[#{ALL}]", ", except: {index: 1}", ", except: {:index => 1}",
  ", except: [:index, :show, :new, :edit, :create, :update, :destroy]",
  ", only: [:index], except: [:show]", ", except: [:show], only: [:index]", ", only: [:index], except: [:index]",
  ", except: [:index], only: [:index]", ", only: [], except: [:show]", ", only: nil, except: [:show]",
  ", except: [:show], only: nil", ", only: false, except: [:show]",
  ", only: %w[index], except: [:show]", ", only: [:index], except: %w[show]",
  ", only: [:index], except: LIST_OF_ACTIONS", ", only: LIST_OF_ACTIONS, except: [:show]",
  ", [:index]", ", %i[index show]", ", %w[index]", ", :index", ", []", ", nil", ", nil, [:index]",
  ", nil, except: [:index]", ", [:index], [:show]", ", [:index], except: [:show]", ", nil, %w[index]",
  ", nil, nil, {\"id\" => :numeric}", ", [:index], nil, {\"id\" => :numeric}", ", only: [:index], only: [:show]",
  ", constraints: {\"id\" => :numeric}, only: [:show, :index]", ", constraints: {\"id\" => /\\d+/}, only: [:index]",
  ", only: [:index], constraints: {\"id\" => :numeric}",
  ", constraints: {\"only: [:show]\" => :numeric}, only: [:index]",
].map { |rest| ["filter", resources(rest)] }

PLACES = [
  %(resources "/pets", PetController,\n  only: [:index]),
  %(resources "/pets",\n  PetController,\n  except: [\n    :index, # the lean pipeline draws it\n    :show,\n  ]),
  %(resources(\n  "/pets",\n  PetController,\n  only: [:index]\n)),
  %(resources("/pets", PetController, only: [:index])),
  %(resources( "/pets", PetController, only: %i(index) )),
  %(resources "/pets", PetController, \\\n  only: [:index]),
  %(resources "/pets", PetController # only: [:index]),
  %(resources "/pets", PetController, only: [:index] # except: [:index]),
  %(# resources "/pets", PetController),
  %(resources "/pets", PetController, constraints: {"id" => Unhashed.new(/[^#]+/)}, only: [:index]),
  %(resources "/pets", PetController, constraints: {"id" => Unhashed.new(%r{[^#"]+})}, only: [:index]),
  %(resources "/pets", PetController, constraints: {"id" => Unhashed.new(/"/)}, only: [:index] # "),
  %(resources "/pets", PetController, only: [:index]; get "/a", PetController, :show),
  %(resources "pets", PetController, only: [:index, :show]),
  %(resources :pets, PetController, only: [:index, :show]),
  %(resources PETS, PetController, only: [:index]),
  %(resources "/shop/pets", PetController, only: [:show]),
  %(resources "/pets/", PetController, only: [:index, :show]),
  %(resources "/pets", Admin::PetController, only: [:index]),
  %(resources "/pets", ::PetController, only: [:index]),
  %(resources resource: "/pets", controller: PetController, only: [:index]),
  %(resources "/pets", controller: PetController, only: [:index]),
  %(resources only: [:index], controller: PetController, resource: "/pets"),
  %(resources "/pets", PetController, only: [:index] do\n  get "/profile", PetController, :show\nend),
  %(resources "pets", PetController, only: [:index] do\n  resources "toys", ToyController, only: [:show]\nend),
  %(resources("/pets", PetController, only: [:index]) { get "/profile", PetController, :show }),
  %(resources :pets, PetController, only: [:index] do\n  get "/profile", PetController, :show\nend),
].map { |source| ["resources", source] }

VERB_LINES = %w[get post put patch delete options head trace connect].flat_map do |verb|
  [%(#{verb} "/pets", PetController, :index), %(#{verb}("/pets", PetController, :index))]
end

VERBS = (VERB_LINES + [
  %(get "/pets/:id", PetController, :show, constraints: {"id" => :numeric}),
  %(get "/pets/:id", PetController, :show, {"id" => :numeric}, :pet),
  %(get "/pets", PetController, :index, route_name: :all_pets),
  %(get "/pets",\n  PetController,\n  :index),
  %(get(\n  "/pets", PetController, :index\n)),
  %(get "/pets", controller: PetController, action: :index),
  %(get action: :index, controller: PetController, resource: "/pets"),
  %(get "/pets", PetController, "index"),
  %(get "/pets", PetController, :"index"),
  %(get :pets, PetController, :index),
  %(get "pets", PetController, :index),
  %(get "/", PetController, :index),
  %(get "", PetController, :index),
  %(get "/a#b", PetController, :index),
  %(get "/a//b", PetController, :index),
  %(get PETS, PetController, :index),
  %(get "/pets/\#{PETS}", PetController, :index),
  %(get "/pets/" + "all", PetController, :index),
  %(get %(/pets), PetController, :index),
  %(get "/pets/\\"all\\"", PetController, :index # get "/b", PetController, :show),
  %(get "/pets", Admin::PetController, :index),
  %(get "/a", PetController, :index; get "/b", PetController, :show),
  %(route :get, "/pets", PetController, :index),
  %(route "get", "/pets", PetController, :index),
  %(%w[a b].each do |part|\n  get "/\#{part}", PetController, :index\nend),
  %({% for part in %w[a b] %}\n  get "/{{part.id}}", PetController, :index\n{% end %}),
  %({% if true %}\n  get "/a", PetController, :index\n{% else %}\n  get "/b", PetController, :index\n{% end %}),
  %(if PETS.empty?\n  get "/a", PetController, :index\nelse\n  get "/b", PetController, :index\nend),
  %(get "/a", PetController, :index if PETS.empty?),
  %(puts "get \\"/a\\", PetController, :index" if PETS.empty?),
  %(websocket "/chat", ChatSocket),
  %(websocket("/chat", ChatSocket)),
  %(websocket "chat", ChatSocket),
  %(websocket path: "/chat", app_socket: ChatSocket),
  %(websocket PETS, ChatSocket),
]).map { |source| ["verb", source] }

BLOCKS = [
  %(namespace "/admin" do\n  get "/pets", PetController, :index\nend\nget "/a", PetController, :show),
  %(namespace "admin" do\n  get "/pets", PetController, :index\nend),
  %(namespace "/admin" do\n  namespace "/v1" do\n    resources "/pets", PetController, only: [:show]\n  end\n  get "/a", PetController, :index\nend),
  %(namespace(PETS) do\n  get "/a", PetController, :index\nend),
  %(namespace "/admin" do\n  websocket "/chat", ChatSocket\nend),
  %(api_version "v1" do\n  get "/pets", PetController, :index\nend),
  %(api_version :v1 do\n  get "/pets", PetController, :index\nend),
  %(api_version "v1", prefix: "/api" do\n  get "/pets", PetController, :index\nend),
  %(api_version "v1", :url, "/api" do\n  get "/pets", PetController, :index\nend),
  %(api_version "v1", strategy: :header do\n  get "/pets", PetController, :index\nend),
  %(api_version "v1", strategy: :media_type do\n  get "/pets", PetController, :index\nend),
  %(api_version PETS do\n  get "/pets", PetController, :index\nend),
  %(constraint(Amber::Router::Constraints::Header.new("a", "b")) do\n  get "/pets", PetController, :index\nend),
].map { |source| ["block", source] }

# These stand on their own, inside `Amber::Server.configure`.
PIPELINES = [
  %(routes :api, "/api" do\n  get "/pets", PetController, :index\nend\nroutes :web do\n  get "/a", PetController, :show\nend),
  %(routes(:api, "/api") do # scope: "/v2"\n  get "/pets", PetController, :index\nend),
  %(routes :api, scope: "/api" do\n  get "/pets", PetController, :index\nend),
  %(routes valve: :api, scope: "/api" do\n  get "/pets", PetController, :index\nend),
  %(routes scope: "/api", valve: :api do\n  get "/pets", PetController, :index\nend),
  %(routes :api,\n  "/api" do\n  get "/pets", PetController, :index\nend),
  %(routes :api, "" do\n  get "/pets", PetController, :index\nend),
  %(routes :api, "/" do\n  get "/pets", PetController, :index\nend),
  %(routes :api, "/api/" do\n  get "/pets", PetController, :index\nend),
  %(routes :api, PETS do\n  get "/pets", PetController, :index\nend),
  %(routes :api { get "/pets", PetController, :index }),
  %(routes(:api) { get "/pets", PetController, :index }),
  %(routes(:api, "/api") { get "/pets", PetController, :index }),
  %(routes :api, "/api" do\n  websocket "/chat", ChatSocket\nend),
  %(routes :api, "/api" do\nend\nroutes :web do\n  get "/a", PetController, :show\nend),
  %(router.draw :api, "/api" do\n  get "/pets", PetController, :index\nend),
  %(router.draw(:api) do\n  get "/pets", PetController, :index\nend),
].map { |source| ["pipeline", source] }

PREAMBLE = <<~CRYSTAL
  require "amber"

  LIST_OF_ACTIONS = [:index, :show]
  PETS = "/pets"

  class PetController < Amber::Controller::Base
    {% for action in %w[index show new edit create update destroy] %}
      def {{action.id}}
        ""
      end
    {% end %}
  end

  class ToyController < PetController
  end

  class Admin::PetController < PetController
  end

  struct ChatSocket < Amber::WebSockets::ClientSocket
  end

  class Unhashed
    include Amber::Router::ParamConstraint

    def initialize(@pattern : Regex)
    end

    def matches?(segment : String) : Bool
      segment.matches?(@pattern)
    end

    def to_s(io : IO) : Nil
      io << @pattern.source
    end
  end

  class Amber::Server
    setter router : Amber::Router::Router
  end

  def report_routes(index : Int32, json : JSON::Builder, &) : Nil
    router = Amber::Router::Router.new
    Amber::Server.instance.router = router
    yield
    json.object do
      json.field "index", index
      json.field "routes" do
        json.array do
          router.list_of_drawn_routes.each do |drawn|
            next if drawn.drawn_as_companion?
            route = drawn.route
            answered_path = "\#{route.scope}\#{route.resource}".squeeze('/')
            is_answered = router.match(route.verb, answered_path.gsub(/:\\w+/, "1")).found?
            [route.verb.downcase, "\#{route.scope}\#{route.resource}", route.controller, route.action.to_s, route.valve.to_s, route.scope.to_s, is_answered].to_json(json)
          end
          router.socket_routes.each { |route| ["websocket", route[:path], "ChatSocket", "", "", "", true].to_json(json) }
        end
      end
    end
  end
CRYSTAL

def program(list_of_forms)
  body = list_of_forms.map do |index, group, source|
    source = "routes :web do\n#{source}\nend" unless group == "pipeline"
    "report_routes(#{index}, json) do\nAmber::Server.configure do\n#{source}\nend\nend\n"
  end
  "#{PREAMBLE}\ntext = JSON.build do |json|\njson.array do\n#{body.join}end\nend\nFile.write(ARGV[0], text)\n"
end

abort "usage: probe_written_routes.rb PATH_OF_A_GENERATED_APP" unless ARGV.size == 1
app = File.expand_path(ARGV[0])
lock = File.read(File.join(app, "shard.lock"))
commit = lock[/amberframework\/amber\.git\n\s+version: \S+\+git\.commit\.(\h{40})/, 1] or abort "no pinned amber in shard.lock"
forms = (FILTERS + PLACES + VERBS + BLOCKS + PIPELINES).each_with_index.map { |(group, source), index| [index, group, source] }

Dir.mktmpdir("written-routes") do |work|
  waiting = Queue.new
  forms.each { |form| waiting << form }
  errors = {}
  Array.new(JOBS) do
    Thread.new do
      while (form = (waiting.pop(true) rescue nil))
        file = File.join(work, "form_#{form[0]}.cr")
        File.write(file, program([form]))
        output, status = Open3.capture2e(COMPILER, "build", "--no-codegen", "--no-color", file, chdir: app)
        errors[form[0]] = output[/Error: .*/] || output.lines.last(2).join unless status.success?
        print "."
      end
    end
  end.each(&:join)
  puts
  abort "the first form must compile: #{errors[0]}" if errors.key?(0)

  drawn = forms.reject { |form| errors.key?(form[0]) }
  file = File.join(work, "drawn.cr")
  File.write(file, program(drawn))
  result = File.join(work, "drawn.json")
  system(COMPILER, "run", "--no-debug", file, "--", result, chdir: app, exception: true)
  routes = JSON.parse(File.read(result)).to_h { |entry| [entry["index"], entry["routes"]] }

  rows = forms.map do |index, group, source|
    row = { "group" => group, "source" => source }
    errors.key?(index) ? row.merge("compiler_error" => errors[index]) : row.merge("routes" => routes.fetch(index))
  end
  lines = rows.map { |row| "    #{JSON.generate(row)}" }
  File.write(OUTPUT, "{\n  \"amber_commit\": #{commit.to_json},\n  \"forms\": [\n#{lines.join(",\n")}\n  ]\n}\n")
  puts "#{rows.size} forms, #{errors.size} do not compile, written to #{OUTPUT}"
end
