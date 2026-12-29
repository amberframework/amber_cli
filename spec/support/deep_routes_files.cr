# Routes files with one route in a source of a given number of links, and the
# most links whose tree is not deeper than
# `AmberCLI::Routes::ReadWrittenRoutes::MAXIMUM_TREE_DEPTH`.
LIST_OF_DEEP_ROUTES_FILES = {
  "a call chain"     => {118_u16, ->(link_count : UInt16) { "get \"/a\", A#{".b" * link_count}, :b" }},
  "a + chain"        => {118_u16, ->(link_count : UInt16) { "get \"/a\"#{" + b" * link_count}, A, :b" }},
  "an if with elsif" => {118_u16, ->(link_count : UInt16) { "if a\nget \"/a\", A, :b\n#{"elsif a\n" * link_count}end" }},
  # A tag counts one level and the block in it two.
  "blocks in macro tags" => {39_u16, ->(link_count : UInt16) { "#{"{% if a %}\nnamespace \"/a\" do\n" * link_count}get \"/a\", A, :b#{"\nend\n{% end %}" * link_count}" }},
  "nested blocks"        => {59_u16, ->(link_count : UInt16) { "#{"namespace \"/a\" do\n" * link_count}get \"/a\", A, :b#{"\nend" * link_count}" }},
}
