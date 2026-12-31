# Writes src/amber_cli/mcp/grant_model_names.cr from the Grant in lib/, which
# shard.lock pins. Run it from the repository root after a new Grant:
#
#   crystal-alpha run scripts/write_grant_model_names.cr
require "colorize"
require "json"
require "log"
require "yaml"
require "../spec/support/probe_grant_model_names"

def written_list(list_of_names : Array(String)) : String
  lines = [""] of String
  list_of_names.each do |name|
    lines << "" if lines.last.size + name.size > 110
    lines[-1] += "#{lines.last.empty? ? "      " : " "}#{name}"
  end
  lines.join('\n')
end

File.write(File.join(__DIR__, "../src/amber_cli/mcp/grant_model_names.cr"), <<-CRYSTAL)
module AmberCLI::MCP
  # What the pinned Grant defines, written by scripts/write_grant_model_names.cr
  # and compared with Grant itself in the spec.
  module GrantModelNames
    # The methods `column NAME` defines, with `*` for the name.
    LIST_OF_COLUMN_ACCESSORS = %w[
#{written_list(ProbeGrantModelNames.accessors_of_a_column)}
    ]

    # The methods `belongs_to :NAME` defines besides those of its `NAME_id` column.
    LIST_OF_REFERENCE_ACCESSORS = %w[
#{written_list(ProbeGrantModelNames.accessors_of_a_reference)}
    ]

    # The methods every generated model already has that answer the same call as
    # an accessor: without a block and without an argument, or one for `name=`.
    LIST_OF_METHODS = Set.new(%w[
#{written_list(ProbeGrantModelNames.methods_of_a_model.map(&.first).uniq!.sort!)}
    ])

    # The instance variables every generated model already has.
    LIST_OF_VARIABLES = Set.new(%w[
#{written_list(ProbeGrantModelNames.variables_of_a_model.reject(&.starts_with?('_')).sort!)}
    ])

    # The constants that a name inside a model means before a model of the application.
    LIST_OF_CONSTANTS = Set.new(%w[
#{written_list(ProbeGrantModelNames.constants_of_a_model)}
    ])
  end
end

CRYSTAL
