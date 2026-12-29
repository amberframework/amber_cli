require "../../src/amber_cli/routes/read_written_routes"

# A piece of a routes file that stands around other lines, and what holds for
# the routes and the calls between its *opening* and its *closing*.
record EnclosingPiece,
  opening : String,
  closing : String = "end",
  scope : String = "",
  pipeline_name : String? = nil,
  note : String? = nil,
  # The call named in a remark, because it may draw routes of its own.
  unknown_call : String? = nil,
  is_a_setup : Bool = false,
  # A second branch of the piece, which stands behind a route in the first.
  second_branch : String? = nil

# Every kind of piece that `AmberCLI::Routes::ReadWrittenRoutes` reads into.
LIST_OF_ENCLOSING_PIECES = [
  EnclosingPiece.new(%(routes :api, "/api" do), scope: "/api", pipeline_name: "api"),
  EnclosingPiece.new(%(namespace "/v1" do), scope: "/v1"),
  EnclosingPiece.new(%(resources "/pets", PetController, only: [] of Symbol do), scope: "/pets"),
  EnclosingPiece.new("Amber::Server.configure do |app|", unknown_call: "configure"),
  EnclosingPiece.new("PETS.each do |pet|", note: "inside a block that was not read", unknown_call: "each"),
  EnclosingPiece.new("class Shop", is_a_setup: true),
  EnclosingPiece.new("if PETS.empty?", note: "inside a condition", second_branch: "else"),
  EnclosingPiece.new("case PETS\nwhen A", note: "inside a condition", second_branch: "else"),
  EnclosingPiece.new("while PETS.empty?", note: "inside a loop"),
  EnclosingPiece.new("{% if A %}", "{% end %}", note: "inside a condition", second_branch: "{% else %}"),
  EnclosingPiece.new("{% unless A %}", "{% end %}", note: "inside a condition", second_branch: "{% else %}"),
  EnclosingPiece.new("{% if A %}", "{% end %}", note: "inside a condition", second_branch: "{% elsif B %}"),
  EnclosingPiece.new("{% for pet in PETS %}", "{% end %}", note: "inside a loop"),
  EnclosingPiece.new("{% verbatim do %}", "{% end %}"),
]
