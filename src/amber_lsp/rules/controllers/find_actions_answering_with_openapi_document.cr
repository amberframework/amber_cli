require "compiler/crystal/syntax"
require "set"

module AmberLSP::Rules::Controllers
  # Finds the methods that return the document of `Amber::Schema::OpenAPI.generate`.
  #
  # Amber's schema guide answers with this document, which is a String:
  # docs/guides/schema-api.md, "Generate OpenAPI from the same contract". It counts
  # as an answer when it is the last value of the method, of one of the method's
  # branches, or of an explicit `return`. A method declared `: Nil` or `: Void`
  # returns nothing, whatever its last value is, so it answers with no document.
  class FindActionsAnsweringWithOpenAPIDocument < Crystal::Visitor
    DOCUMENT_RECEIVER  = ["Amber", "Schema", "OpenAPI"]
    DOCUMENT_METHOD    = "generate"
    EMPTY_RETURN_TYPES = [["Nil"], ["Void"]]

    @set_of_line_numbers = Set(UInt32).new
    @current_method : Crystal::Def? = nil

    # Reads *content*, the source of one controller file.
    def initialize(@content : String)
    end

    # Returns the lines, counted from 1, on which these methods start. A file that
    # does not parse has none. A `#<loc:"file",line,column>` pragma can number a
    # line itself: line 0 is no line, and a number past the largest Int32, which
    # the parser cannot hold, gives none for the file.
    def perform : Set(UInt32)
      return @set_of_line_numbers unless @content.includes?("OpenAPI")

      Crystal::Parser.new(@content).parse.accept(self)
      @set_of_line_numbers
    rescue Crystal::SyntaxException | OverflowError
      Set(UInt32).new
    end

    # :nodoc:
    # collar: none, `#perform` walks through it and its specs cover every form
    def visit(node : Crystal::ASTNode) : Bool
      true
    end

    # Notes the method when its last value is the document.
    # collar: none, `#perform` walks through it and its specs cover every form
    def visit(node : Crystal::Def) : Bool
      return true if returns_nothing?(node)

      @current_method = node
      add(node) if ends_with_document?(node.body)
      true
    end

    # Leaves the method: a `return` after it belongs to none.
    # :nodoc:
    # collar: none, `#perform` walks through it and its specs cover every form
    def end_visit(node : Crystal::Def) : Nil
      @current_method = nil
    end

    # Skips a proc, whose `return` leaves the proc and not the method.
    # collar: none, `#perform` walks through it and its specs cover every form
    def visit(node : Crystal::ProcLiteral) : Bool
      false
    end

    # Notes the method around an explicit `return` of the document.
    # collar: none, `#perform` walks through it and its specs cover every form
    def visit(node : Crystal::Return) : Bool
      returned_node = node.exp
      if returned_node && (method = @current_method)
        add(method) if ends_with_document?(returned_node)
      end
      true
    end

    # collar: none, `#perform` walks through it and its specs cover every form
    private def add(method : Crystal::Def) : Nil
      line_number = method.location.try(&.line_number)
      @set_of_line_numbers << line_number.to_u32 if line_number && line_number > 0
    end

    # Whether *method* is declared to return nothing, so that its value is dropped.
    # collar: none, `#perform` walks through it and its specs cover every form
    private def returns_nothing?(method : Crystal::Def) : Bool
      return_type = method.return_type.as?(Crystal::Path)
      return false unless return_type

      EMPTY_RETURN_TYPES.includes?(return_type.names)
    end

    # Whether the last value of *node*, or of one of its branches, is the document.
    # collar: none, `#perform` walks through it and its specs cover every form
    private def ends_with_document?(node : Crystal::ASTNode) : Bool
      case node
      when Crystal::Expressions
        ends_with_document?(node.last)
      when Crystal::If, Crystal::Unless
        ends_with_document?(node.then) || ends_with_document?(node.else)
      when Crystal::Case
        branches_end_with_document?(node.whens.map(&.body), node.else)
      when Crystal::ExceptionHandler
        list_of_rescue_bodies = node.rescues.try(&.map(&.body)) || [] of Crystal::ASTNode
        branches_end_with_document?([node.else || node.body] + list_of_rescue_bodies, nil)
      when Crystal::Call
        document?(node)
      else
        false
      end
    end

    # collar: none, `#perform` walks through it and its specs cover every form
    private def branches_end_with_document?(list_of_branches : Array(Crystal::ASTNode), last_branch : Crystal::ASTNode?) : Bool
      return true if last_branch && ends_with_document?(last_branch)

      list_of_branches.any? { |branch| ends_with_document?(branch) }
    end

    # collar: none, `#perform` walks through it and its specs cover every form
    private def document?(node : Crystal::Call) : Bool
      receiver = node.obj.as?(Crystal::Path)
      return false unless receiver

      receiver.names == DOCUMENT_RECEIVER && node.name == DOCUMENT_METHOD
    end
  end
end
