require "../../src/amber_cli/commands/new_command"

# `amber new` that raises where the real one would end the process, and keeps
# the lines it prints.
class StoppingNewCommand < AmberCLI::Commands::NewCommand
  class Stopped < Exception
  end

  getter list_of_errors = [] of String
  getter list_of_information = [] of String

  protected def error(message : String)
    list_of_errors << message
  end

  protected def info(message : String)
    list_of_information << message
  end

  protected def exit!(message : String = "", error : Bool = false) : NoReturn
    raise Stopped.new(error ? "exit 1" : "exit 0")
  end
end
