require "json"

# Each written form with what the pinned Amber draws for it, or why it does not
# compile, and what `amber routes` reads in it. scripts/probe_written_routes.rb
# reads the same table and writes Amber's part from a compiled application.
struct WrittenForms
  include JSON::Serializable
  getter amber_commit : String
  getter forms : Array(WrittenForm)

  def self.read : self
    from_json(File.read(File.join(__DIR__, "../fixtures/written_routes.json")))
  end
end

struct WrittenForm
  include JSON::Serializable

  # Verb, path, controller, action, pipeline, scope, and whether Amber answers
  # a request for that path with this route.
  alias DrawnRoute = Tuple(String, String, String, String, String, String, Bool)

  getter group : String
  getter source : String
  getter reads_as : WrittenFormReading
  getter routes : Array(DrawnRoute)?
  getter compiler_error : String?
end

# What is read in a form: its rows and remarks, or the error of the whole file.
struct WrittenFormReading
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
