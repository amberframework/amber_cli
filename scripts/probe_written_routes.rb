#!/usr/bin/env ruby
# frozen_string_literal: true

# Draws every form of route line in spec/fixtures/written_routes.json with the
# Amber that `amber new` pins, and writes what its router really holds beside
# the form: "routes", or "compiler_error" when the form does not compile.
#
# The table is written by hand but for these two and "amber_commit". A form has
# its "group", its "source" and what `amber routes` reads in it, "reads_as":
# "rows" and "remarks", or the "error" of a text that is not Crystal. The text
# stands inside `routes :web do ... end`, except in the group "pipeline".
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
require "yaml"

ROOT = File.expand_path("..", __dir__)
TABLE = File.join(ROOT, "spec/fixtures/written_routes.json")
COMPILER = ENV.fetch("CRYSTAL", "crystal-alpha")
JOBS = 6

# The generated program numbers its forms with a UInt8.
MAXIMUM_FORM_INDEX = 255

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

  struct OrderSocket < Amber::WebSockets::ClientSocket
  end

  def controller_for(path : String) : PetController.class
    PetController
  end

  def socket_for(path : String) : ChatSocket.class
    ChatSocket
  end

  # Keeps the type of each socket where Amber receives it: a socket route holds
  # only its path and a handler that does not name the type.
  module Amber::WebSockets::Server
    class_getter list_of_socket_types = [] of String

    def create_endpoint(path, app_socket)
      Amber::WebSockets::Server.list_of_socket_types << app_socket.name
      previous_def
    end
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

  macro draw_shop
    get "/shop", PetController, :index
    {{yield}}
  end

  class Amber::Server
    setter router : Amber::Router::Router
  end

  def report_routes(index : UInt8, json : JSON::Builder, &) : Nil
    router = Amber::Router::Router.new
    Amber::Server.instance.router = router
    Amber::WebSockets::Server.list_of_socket_types.clear
    yield
    json.object do
      json.field "index", index
      json.field "routes" do
        json.array do
          router.list_of_drawn_routes.each do |drawn|
            next if drawn.drawn_as_companion?
            route = drawn.route
            answered_path = "\#{route.scope}\#{route.resource}".squeeze('/')
            answer = router.match(route.verb, answered_path.gsub(/\\/:\\w+/, "/1")).payload?
            is_answered = !answer.nil? && {answer.verb, answer.controller, answer.action} == {route.verb, route.controller, route.action}
            [route.verb.downcase, "\#{route.scope}\#{route.resource}", route.controller, route.action.to_s, route.valve.to_s, route.scope.to_s, is_answered].to_json(json)
          end
          router.socket_routes.zip(Amber::WebSockets::Server.list_of_socket_types) do |route, socket_type|
            is_answered = router.get_socket_handler(HTTP::Request.new("GET", route[:path])) == route[:handler]
            ["websocket", route[:path], socket_type, "", "", "", is_answered].to_json(json)
          end
        end
      end
    end
  end
CRYSTAL

# The first line of the program's part for the form at *index*.
def report_call(index)
  raise ArgumentError, "form #{index} is past #{MAXIMUM_FORM_INDEX}, the last a UInt8 numbers" if index > MAXIMUM_FORM_INDEX

  "report_routes(#{index}_u8, json) do\n"
end

# The forms of *table* with their places in it. A source stands there once.
def numbered_forms(table)
  list_of_sources = table["forms"].map { |form| form["source"] }
  repeated = list_of_sources.find { |source| list_of_sources.count(source) > 1 }
  raise ArgumentError, "the table holds this form twice: #{repeated}" if repeated

  table["forms"].each_with_index.map { |form, index| [index, form["group"], form["source"]] }
end

def program(list_of_forms)
  body = list_of_forms.map do |index, group, source|
    source = "routes :web do\n#{source}\nend" unless group == "pipeline"
    "#{report_call(index)}Amber::Server.configure do\n#{source}\nend\nend\n"
  end
  "#{PREAMBLE}\ntext = JSON.build do |json|\njson.array do\n#{body.join}end\nend\nFile.write(ARGV[0], text)\n"
end

# What the compiler says against the form at *index*, or nil when it takes it.
# A compiler that was stopped says nothing about the form, and ends the probe.
def compiler_error_of(index, output, status)
  return if status.success?

  diagnostic = output[/^Error: .*/]
  raise "the compiler was interrupted at form #{index}: #{output.lines.last}" unless diagnostic && status.exitstatus == 1

  diagnostic
end

# The commit of the pinned Amber that the lock of *app* records, as the program that
# accepts the lock prints it.
def pinned_amber_commit(app, compiler: COMPILER)
  database = YAML.safe_load(File.read(File.join(app, ".amber.yml"))).fetch("database")
  answer, status = Open3.capture2(compiler, "run", File.join(__dir__, "verify_release_lock.cr"), "--",
                                  "commit-of", "amber", File.join(app, "shard.lock"), database)
  (status.success? && answer[/\A(\h{40})\r?\n\z/, 1]) || raise("shard.lock gives no Amber commit (#{status})")
end

return unless $PROGRAM_NAME == __FILE__ # Its spec requires the file.

abort "usage: probe_written_routes.rb PATH_OF_A_GENERATED_APP" unless ARGV.size == 1
app = File.expand_path(ARGV[0])
commit = pinned_amber_commit(app)
table = JSON.parse(File.read(TABLE))
forms = numbered_forms(table)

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
        if (error = compiler_error_of(form[0], output, status))
          errors[form[0]] = error
        end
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

  rows = table["forms"].each_with_index.map do |form, index|
    answer = errors.key?(index) ? { "compiler_error" => errors[index] } : { "routes" => routes.fetch(index) }
    { "group" => form["group"], "source" => form["source"], "reads_as" => form["reads_as"] }.merge(answer)
  end
  lines = rows.map { |row| "    #{JSON.generate(row)}" }
  File.write(TABLE, "{\n  \"amber_commit\": #{commit.to_json},\n  \"forms\": [\n#{lines.join(",\n")}\n  ]\n}\n")
  puts "#{rows.size} forms, #{errors.size} do not compile, written to #{TABLE}"
end
