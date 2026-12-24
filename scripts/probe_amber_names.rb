# Writes src/amber_cli/mcp/amber_names.cr: the names an application on the pinned
# Amber already has, read from generated applications while they compile. Run it
# from the repository root after a new Amber, with one web application for each
# database that `amber new` offers, their dependencies installed:
#
#   ruby scripts/probe_amber_names.rb APPLICATION [APPLICATION ...]
#
# A new method takes the place of another when both answer the same call, so a
# method is listed when it can be called as an action or a schema field is:
# without an argument and without a block.
require "json"
require "open3"
require "tmpdir"

PROBE = <<~'CRYSTAL'
  # The specs of the application load these two as well.
  require "spec"
  require "../config/*"
  require "../src/pipes/**"
  require "../src/components/**"
  require "../src/controllers/application_controller"
  require "../src/controllers/**"
  require "../src/channels/**"
  require "../src/sockets/**"

  require "amber/testing/testing"

  class ProbedSchema < Amber::Schema::Definition
  end

  macro write_methods(json, type)
    {% list_of_names = [] of StringLiteral %}
    {% for owner in [type.resolve] + type.resolve.ancestors %}
      {% for definition in owner.methods %}
        {% required_count = 0 %}
        {% for argument, index in definition.args %}
          {% required_count += 1 if argument.default_value.is_a?(Nop) && index != definition.splat_index %}
        {% end %}
        {% if required_count == 0 && !definition.accepts_block? && definition.name =~ /\A[a-z][a-z0-9_]*\z/ && !%w[should should_not].includes?(definition.name.stringify) %}
          {% list_of_names << definition.name.stringify %}
        {% end %}
      {% end %}
    {% end %}
    {{json}}.field({{type.stringify}}, {{list_of_names.uniq}} of String)
  end

  names = JSON.build do |json|
    json.object do
      write_methods(json, ApplicationController)
      write_methods(json, ProbedSchema)
      json.field("constants", {{@top_level.constants.map(&.stringify)}})
    end
  end
  STDOUT.puts "NAMES #{names}"
CRYSTAL

abort "usage: ruby scripts/probe_amber_names.rb APPLICATION [APPLICATION ...]" if ARGV.empty?

amber_commits = []
probes = ARGV.map do |argument|
  application = File.expand_path(argument)
  amber_commits << File.read("#{application}/shard.lock")[/^  amber:\n.*?git\.commit\.(\h{40})$/m, 1]
  Dir.mktmpdir("amber-names", application) do |directory|
    source = File.join(directory, "names.cr")
    File.write(source, PROBE)
    output, errors, status = Open3.capture3("crystal-alpha", "run", source, chdir: application)
    abort "#{application} did not compile:\n#{errors}#{output}" unless status.success?
    JSON.parse(output[/^NAMES (.*)$/, 1])
  end
end
abort "The applications are on different Ambers: #{amber_commits.inspect}" unless amber_commits.uniq.size == 1 && amber_commits.first

def written_list(names)
  names.uniq.sort.each_with_object([+"     "]) do |name, lines|
    lines << +"     " if lines.last.size + name.size > 110
    lines.last << " " << name
  end.join("\n")
end

constants = probes.flat_map { |probe| probe["constants"] } - ["ProbedSchema"]
File.write("src/amber_cli/mcp/amber_names.cr", <<~CRYSTAL)
  module AmberCLI::MCP
    # What an application on the pinned Amber already has, written by
    # scripts/probe_amber_names.rb from generated applications.
    module AmberNames
      # The Amber these names were read from.
      AMBER_COMMIT = "#{amber_commits.first}"

      # The methods of a controller that answer the same call as an action.
      LIST_OF_CONTROLLER_METHODS = Set.new(%w[
  #{written_list(probes.flat_map { |probe| probe["ApplicationController"] })}
      ])

      # The methods of a schema that answer the same call as one of its fields.
      LIST_OF_SCHEMA_METHODS = Set.new(%w[
  #{written_list(probes.flat_map { |probe| probe["ProbedSchema"] })}
      ])

      # The top-level constants, of Crystal and the shards a generated
      # application and its specs require, and of the application itself.
      LIST_OF_TOP_LEVEL_CONSTANTS = Set.new(%w[
  #{written_list(constants.grep(/\A[A-Z][A-Za-z0-9]*\z/))}
      ])
    end
  end
CRYSTAL
