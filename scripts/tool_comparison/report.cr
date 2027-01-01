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
    def build : Array(Finding)
      text = @output + @error
      return [] of Finding if success? && text.empty?
      if !success? && text.chomp == "Error: file '#{@path}' is not a valid Crystal source file: #{BYTE_ERROR}"
        check(File.read(@path) == "1\n# caf\xff\n")
        return [Finding.new(2_u8, "syntax")]
      end
      lines = text.lines
      location = lines.find(&.starts_with?("In ")) || invalid
      match = location.match(/^In (.+\.cr):(\d+):\d+/) || invalid
      check(match[1] == @path)
      message = lines.find { |line| line.starts_with?("Error: ") || line.starts_with?("Warning: ") } || invalid
      diagnostic = message.match(/^(Error|Warning): (.+)/) || invalid
      check(success? == (diagnostic[1] == "Warning"))
      code = case diagnostic[2]
             when /strict file:/                                         then "strict warning"
             when /@\[Override\]|already defined at/                     then "override"
             when /expected argument #1 to 'String#includes\?'/          then "argument type"
             when /must return|expected to return/                       then "return type"
             when /can't cast/                                           then "invalid cast"
             when /is not a (class|struct)/                              then "class conflict"
             when /duplicate when|unexpected token|expecting identifier/ then "syntax"
             else                                                             invalid
             end
      [located(match[2].to_u8 { invalid }, code)]
    end

    # Requires the exact correction and attributes it to the first changed line.
    def format(source : String, control : String, rejected : Bool) : Array(Finding)
      if success?
        check(@error.empty? && @output == source)
        return [] of Finding
      end
      if rejected && (@error.starts_with?("syntax error in ") || @error.includes?(BYTE_ERROR))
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
    def reach(rejected : Bool) : Array(Finding)
      return [Finding.new(0_u8, "build failed")] if rejected && !success? && @error.includes?(@path)
      check(success? && @error.empty?)
      Array(MethodReport).from_json(@output).map do |report|
        fields = report.location.match(/\A(.+\.cr):(\d+):\d+\z/) || invalid
        check(fields[1] == @path)
        located(fields[2].to_u8 { invalid }, "uncalled")
      end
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
