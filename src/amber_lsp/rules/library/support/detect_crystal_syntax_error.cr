require "compiler/crystal/syntax"

module AmberLSP::Rules::Library::Support
  # Parses Crystal source and returns the syntax error that stopped the parser.
  class DetectCrystalSyntaxError
    def initialize(@content : String)
    end

    # Returns the parser's syntax error, or nil when *content* parses.
    def perform : Crystal::SyntaxException?
      Crystal::Parser.new(@content).parse
      nil
    rescue syntax_error : Crystal::SyntaxException
      syntax_error
    end
  end
end
