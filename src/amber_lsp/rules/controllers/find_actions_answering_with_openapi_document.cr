require "compiler/crystal/syntax"

module AmberLSP::Rules::Controllers
  # Finds the methods that return the document of `Amber::Schema::OpenAPI.generate`.
  #
  # Amber's schema guide answers with this document, which is a String:
  # docs/guides/schema-api.md, "Generate OpenAPI from the same contract". It counts
  # as an answer when it is the last value of the method, of one of the method's
  # branches, or of an explicit `return`.
  class FindActionsAnsweringWithOpenAPIDocument < Crystal::Visitor
    DOCUMENT_RECEIVER = ["Amber", "Schema", "OpenAPI"]
    DOCUMENT_METHOD   = "generate"

    @list_of_line_numbers = [] of Int32
    @list_of_enclosing_methods = [] of Crystal::Def

    # Reads *content*, the source of one controller file.
    def initialize(@content : String)
    end

    # Returns the lines, counted from 1, on which these methods start. A file that
    # does not parse has none.
    def perform : Array(Int32)
      return @list_of_line_numbers unless @content.includes?("OpenAPI")

      Crystal::Parser.new(@content).parse.accept(self)
      @list_of_line_numbers
    rescue Crystal::SyntaxException
      [] of Int32
    end

    # :nodoc:
    # collar: none, `#perform` walks through it and its specs cover every form
    def visit(node : Crystal::ASTNode) : Bool
      true
    end

    # Notes the method when its last value is the document.
    # collar: none, `#perform` walks through it and its specs cover every form
    def visit(node : Crystal::Def) : Bool
      @list_of_enclosing_methods << node
      add(node) if ends_with_document?(node.body)
      true
    end

    # Returns to the method around this one.
    # :nodoc:
    # collar: none, `#perform` walks through it and its specs cover every form
    def end_visit(node : Crystal::Def) : Nil
      @list_of_enclosing_methods.pop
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
      if returned_node && (method = @list_of_enclosing_methods.last?)
        add(method) if ends_with_document?(returned_node)
      end
      true
    end

    # collar: none, `#perform` walks through it and its specs cover every form
    private def add(method : Crystal::Def) : Nil
      line_number = method.location.try(&.line_number)
      @list_of_line_numbers << line_number if line_number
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
