module AmberLSP::Rules::Library
  # Reports a checked Crystal file that the parser cannot read, since no other rule checks it.
  class UnparsedFile < AmberLSP::Rules::BaseRule
    # Returns this rule's stable identifier.
    def id : String
      "library/unparsed-file"
    end

    # Describes the unparsed file policy.
    def description : String
      "Reports a checked Crystal file that fails to parse, so no other rule read it"
    end

    # Returns the default blocking severity.
    def default_severity : AmberLSP::Rules::Severity
      AmberLSP::Rules::Severity::Error
    end

    # Selects every checked file.
    def applies_to : Support::ListOfStrings
      ["**"]
    end

    # Keeps the rule out of editor diagnostics for Amber applications.
    def requires_amber_project? : Bool
      false
    end

    # Reports one finding at the parse error's line and column when *content* fails to parse.
    def check(file_path : String, content : String) : Support::ListOfDiagnostics
      list_of_diagnostics = [] of AmberLSP::Rules::Diagnostic
      return list_of_diagnostics unless file_path.ends_with?(".cr")
      return list_of_diagnostics unless syntax_error = Support::DetectCrystalSyntaxError.new(content).perform

      list_of_diagnostics << diagnostic_for(syntax_error, content)
      list_of_diagnostics
    end

    private def diagnostic_for(syntax_error : Crystal::SyntaxException, content : String) : AmberLSP::Rules::Diagnostic
      # The parser counts lines and columns from 1; diagnostics count from 0.
      line_index = {syntax_error.line_number - 1, 0}.max
      start_character = {syntax_error.column_number - 1, 0}.max
      end_character = start_character + 1
      if source_line = content.lines[line_index]?
        end_character = {end_character, source_line.size}.min
        start_character = {start_character, end_character}.min
      end

      range = AmberLSP::Rules::TextRange.new(
        AmberLSP::Rules::Position.new(line_index, start_character),
        AmberLSP::Rules::Position.new(line_index, end_character),
      )
      message = "File could not be parsed, so no other rule checked it: #{syntax_error.message} (line #{syntax_error.line_number})"
      AmberLSP::Rules::Diagnostic.new(range, default_severity, id, message)
    end
  end
end
