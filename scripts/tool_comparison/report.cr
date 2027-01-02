require "./comparison"

module Comparison
  # Models the JSON returned by the selected Ameba rule.
  private struct AmebaReport
    include JSON::Serializable
    getter sources : Array(Source)
    getter summary : Summary

    struct Summary
      include JSON::Serializable
      getter target_sources_count : UInt8
      getter issues_count : UInt16
    end

    struct Source
      include JSON::Serializable
      getter path : String
      getter issues : Array(Issue)
    end

    struct Issue
      include JSON::Serializable
      getter rule_name : String
      getter location : Location
    end

    struct Location
      include JSON::Serializable
      getter line : UInt8
    end
  end

  # Models library diagnostics independently of editor output.
  private struct LibraryReport
    include JSON::Serializable
    getter blocking_count : UInt16
    getter advisory_count : UInt16
    getter issues : Array(Issue)

    struct Issue
      include JSON::Serializable
      getter path : String
      getter line : UInt8
      getter rule : String
    end
  end

  # Carries the first source location of an uncalled method.
  private struct MethodReport
    include JSON::Serializable
    getter location : String
  end

  # Describes a compiler rejection repeated by the method search.
  private struct Rejection
    include JSON::Serializable
    getter file : String
    getter line : UInt8
    getter message : String
  end

  # Keeps warnings alongside the sole primary error of a rejected build.
  struct BuildResult
    getter list_of_findings : Array(Finding)
    getter primary_error : Finding?

    # Keeps the selected cause for both secondary reports.
    def initialize(@list_of_findings : Array(Finding), @primary_error : Finding?)
    end
  end

  # Decodes each protocol and rejects incomplete or inconsistent output.
  struct Report
    getter? success : Bool

    # Binds a response to the file passed to that command.
    def initialize(@path : String, @output : String, @error : String, @success : Bool)
    end

    # Checks that Ameba inspected the file even when it found nothing.
    def ameba : Array(Finding)
      report = AmebaReport.from_json(@output)
      findings = report.sources.flat_map do |source|
        check(source.path == @path)
        source.issues.map { |issue| located(issue.location.line, issue.rule_name) }
      end
      check(report.summary.target_sources_count == 1 && report.summary.issues_count == findings.size)
      check(@error.empty? && success? == findings.empty?)
      findings
    end

    # Distinguishes warnings from blocking library diagnostics.
    def library : Array(Finding)
      return failed_encoding if @error.starts_with?("Unhandled exception: #{BYTE_ERROR} (InvalidByteSequenceError)")
      report = LibraryReport.from_json(@output)
      check(@error.empty? && success? == (report.blocking_count == 0))
      check(report.issues.size == report.blocking_count + report.advisory_count)
      report.issues.map do |issue|
        check(issue.path == @path)
        located(issue.line, issue.rule)
      end
    end

    # Checks editor coverage and parses every reported location.
    def editor : Array(Finding)
      return failed_encoding if @error.chomp == "amber-lsp: failed InvalidByteSequenceError: #{BYTE_ERROR}"
      check(@error.empty?)
      lines = @output.lines
      return [] of Finding if success? && lines == ["amber-lsp: covered no diagnostics"]
      check(!lines.empty?)
      header = lines.first.match(/\Aamber-lsp: covered (\d+) diagnostics?, (\d+) errors?\z/) || invalid
      check(header[1].to_u16 == lines.size - 1 && header[1] != "0")
      check(success? == (header[2] == "0"))
      lines.skip(1).map do |line|
        fields = line.match(/\A(.+\.cr):(\d+): [a-z]+: ([^:]+): (.+)\z/) || invalid
        check(fields[1] == File.realpath(@path) || fields[1] == File.expand_path(@path))
        code = fields[3]
        if code == "fsdd/method-type-signature"
          code += "/parameter" if fields[4].includes?("untyped parameter")
          code += "/return" if fields[4].includes?("missing return type")
        end
        located(fields[2].to_u8 { invalid }, code)
      end
    end

    # Converts a compiler byte offset only for the exact invalid input.
    BYTE_ERROR = "Unexpected byte 0xff at position 7, malformed UTF-8"

    private def failed_encoding : Array(Finding)
      check(!success? && @output.empty? && File.read(@path) == "1\n# caf\xff\n")
      [Finding.new(0_u8, "analysis failed")]
    end

    # Requires a compiler diagnostic for this source, including strict warnings.
    def build : BuildResult
      text = @output + @error
      return checked_build([] of Finding) if success? && text.empty?
      if !success? && text.chomp == "Error: file '#{@path}' is not a valid Crystal source file: #{BYTE_ERROR}"
        check(File.read(@path) == "1\n# caf\xff\n")
        return checked_build([Finding.new(2_u8, "syntax", BYTE_ERROR, rejection: true)])
      end
      findings = [] of Finding
      line = 0_u8
      lines = text.lines
      lines.each_with_index do |row, index|
        if location = row.match(/\AIn (.+\.cr):(\d+):\d+/)
          check(line == 0 && location[1] == @path)
          line = location[2].to_u8 { invalid }
          check(line > 0)
        elsif diagnostic = row.match(/\A(Error|Warning): (.+)/)
          check(line > 0)
          message = diagnostic[2]
          if diagnostic[1] == "Warning"
            findings << Finding.new(line, warning_code(message), message)
          else
            # Overload lists are part of the error. The next source frame
            # begins a separate diagnostic, possibly just a warning.
            detail = lines.skip(index + 1).take_while { |part| !part.starts_with?("In ") }
            complete = ([message] + detail).join("\n").strip
            findings << Finding.new(line, error_code(message), complete, rejection: true)
          end
          line = 0_u8
        end
      end
      check(line == 0 && !findings.empty?)
      checked_build(findings)
    end

    private def checked_build(findings : Array(Finding)) : BuildResult
      errors = findings.select(&.rejection?)
      check(success? ? errors.empty? : errors.size == 1)
      BuildResult.new(findings, errors.first?)
    end

    private def warning_code(message : String) : String
      if message.starts_with?("strict file:")
        return "strict parameter" if message.includes?("write the type of parameter")
        return "strict return" if message.includes?("write the return type")
      end
      "other warning"
    end

    private def error_code(message : String) : String
      case message
      when /@\[Override\]|already defined at/                     then "override"
      when /expected argument #1 to 'String#includes\?'/          then "argument type"
      when /must return|expected to return/                       then "return type"
      when /can't cast/                                           then "invalid cast"
      when /is not a (class|struct)/                              then "class conflict"
      when /duplicate when|unexpected token|expecting identifier/ then "syntax"
      else                                                             invalid
      end
    end

    # Requires the exact correction and attributes it to the first changed line.
    def format(source : String, control : String, rejection : Finding?) : Array(Finding)
      if success?
        check(@error.empty? && @output == source)
        return [] of Finding
      end
      if rejection && rejection.code == "syntax"
        check(@output.empty?)
        if rejection.message == BYTE_ERROR
          check(@error.chomp == "file 'STDIN' is not a valid Crystal source file: #{BYTE_ERROR}")
        else
          syntax = @error.chomp.match(/\Asyntax error in 'STDIN:(\d+):\d+': (.+)\z/) || invalid
          check(syntax[1].to_u8 { invalid } == rejection.line && syntax[2] == rejection.message)
        end
        return [Finding.new(0_u8, "parse failed")]
      end
      check(@error.chomp == "formatting 'STDIN' produced changes")
      expected = control.lines(chomp: false)
      source.lines(chomp: false).each_with_index do |line, index|
        if line != expected[index]?
          code = @output == control ? "exact edit" : "other edit"
          return [Finding.new((index + 1).to_u8, code)]
        end
      end
      [Finding.new(0_u8, "other edit")]
    end

    # Counts uncalled methods separately from compiler errors.
    def reach(rejection : Finding?) : Array(Finding)
      if rejection && !success?
        check(@output.empty?)
        if rejection.message == BYTE_ERROR
          check(@error.chomp == "Error: file '#{@path}' is not a valid Crystal source file: #{BYTE_ERROR}")
        else
          check(@error.starts_with?("["))
          chain = Array(Rejection).from_json(@error)
          check(!chain.empty?)
          check(chain.all? { |frame| frame.file == File.expand_path(@path) && frame.line > 0 })
          last = chain.pop
          # The compiler can prefix the cause with same-file call frames.
          chain.each { |frame| check(frame.message.matches?(/\Ainstantiating '[^'\r\n]+'\z/)) }
          check(last.line == rejection.line && last.message.strip == rejection.message)
        end
        return [Finding.new(0_u8, "build failed")]
      end
      check(success? && @error.empty?)
      Array(MethodReport).from_json(@output).map do |report|
        fields = report.location.match(/\A(.+\.cr):(\d+):\d+\z/) || invalid
        check(fields[1] == @path)
        located(fields[2].to_u8 { invalid }, "uncalled")
      end
    rescue JSON::ParseException
      invalid
    end

    # Zero is reserved for failures produced by this adapter.
    private def located(line : UInt8, code : String) : Finding
      check(line > 0 && !code.empty?)
      Finding.new(line, code)
    end

    private def check(valid : Bool) : Nil
      invalid unless valid
    end

    private def invalid : NoReturn
      raise InvalidReport.new("Inconsistent report for #{@path}: #{@output}#{@error}")
    end
  end
end
