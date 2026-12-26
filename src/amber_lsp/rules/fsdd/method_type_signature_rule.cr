module AmberLSP::Rules::FSDD
  # Crystal lifecycle methods that conventionally omit return type annotations.
  SKIP_METHODS = {"initialize", "finalize"}

  # Checks that method definitions declare parameter types and an explicit return type.
  class MethodTypeSignatureRule < AmberLSP::Rules::BaseRule
    DEF_PATTERN         = /^(\s*def\s+)((?:(?:self|[A-Z]\w*(?:::[A-Z]\w*)*)\.)?\w+[!?=]?)(.*)/
    RETURN_TYPE_PATTERN = /\A\s*:\s*[^#\s]/

    # Returns the rule's stable identifier.
    def id : String
      "fsdd/method-type-signature"
    end

    # Describes the method type signature convention.
    def description : String
      "All method definitions must have fully typed signatures: typed parameters and an explicit return type (FSDD verbose + fully-typed standard)"
    end

    # Returns the default diagnostic severity.
    def default_severity : AmberLSP::Rules::Severity
      Severity::Warning
    end

    # Selects source files checked by this rule.
    def applies_to : Array(String)
      ["src/**"]
    end

    # Applies to any Crystal file in the Amber stack.
    def requires_amber_project? : Bool
      false
    end

    # Scans *content* for method definitions missing parameter or return types.
    def check(file_path : String, content : String) : Array(Diagnostic)
      diagnostics = [] of Diagnostic

      content.each_line.with_index do |line, line_number|
        match = DEF_PATTERN.match(line)
        next unless match

        method_name = match[2]
        rest = match[3]

        next if SKIP_METHODS.includes?(method_name)

        has_untyped_params = false
        has_return_type = false

        if rest.lstrip.starts_with?('(')
          paren_start = rest.index('(')
          next unless paren_start

          open_index = paren_start.to_u32
          paren_end = closing_paren_index(rest, open_index)
          # Multi-line signatures (no matching closing ) on this line) are skipped — known limitation
          next unless paren_end

          params_str = rest[(open_index + 1_u32)...paren_end]
          after_paren = rest[(paren_end + 1_u32)..]

          has_return_type = RETURN_TYPE_PATTERN.matches?(after_paren)
          has_untyped_params = untyped_params?(params_str)
        else
          # A controller action has no parameters and Amber's router consumes its
          # result, so render, redirect and halt! can share one action.
          next if file_path.includes?("/controllers/") || file_path.starts_with?("controllers/")

          # No parameter list: "def foo : ReturnType" or "def foo"
          has_return_type = RETURN_TYPE_PATTERN.matches?(rest)
        end

        issues = [] of String
        issues << "untyped parameter(s)" if has_untyped_params
        issues << "missing return type" unless has_return_type
        next if issues.empty?

        name_start = (match.begin(2) || 0).to_i32
        name_end = (match.end(2) || line.size).to_i32

        diagnostics << Diagnostic.new(
          range: TextRange.new(
            Position.new(line_number.to_i32, name_start),
            Position.new(line_number.to_i32, name_end)
          ),
          severity: default_severity,
          code: id,
          message: "Method '#{method_name}' has incomplete type signature: #{issues.join(", ")}"
        )
      end

      diagnostics
    end

    private def closing_paren_index(text : String, open_index : UInt32) : UInt32?
      depth = 0_u32
      in_double_quote = false
      in_single_quote = false
      escaped = false

      text.each_char_with_index do |char, index|
        char_index = index.to_u32
        next if char_index < open_index

        if escaped
          escaped = false
          next
        end
        if in_double_quote
          if char == '\\'
            escaped = true
          elsif char == '"'
            in_double_quote = false
          end
          next
        end
        if in_single_quote
          if char == '\\'
            escaped = true
          elsif char == '\''
            in_single_quote = false
          end
          next
        end

        case char
        when '#'  then return nil
        when '"'  then in_double_quote = true
        when '\'' then in_single_quote = true
        when '('  then depth += 1_u32
        when ')'
          return nil if depth == 0_u32
          depth -= 1_u32
          return char_index if depth == 0_u32
        end
      end

      nil
    end

    private def untyped_params?(params_str : String) : Bool
      return false if params_str.strip.empty?

      split_top_level_params(params_str).any? do |raw_param|
        param = raw_param.strip
        next false if param.empty?
        # Splat/double-splat/block params are exempt (typed differently in Crystal)
        next false if param.starts_with?("*") || param.starts_with?("&")

        !parameter_typed?(param)
      end
    end

    private def split_top_level_params(params_str : String) : Array(String)
      list_of_params = [] of String
      current = String::Builder.new
      paren_depth = 0_u32
      bracket_depth = 0_u32
      brace_depth = 0_u32
      in_double_quote = false
      in_single_quote = false
      escaped = false

      params_str.each_char do |char|
        if escaped
          current << char
          escaped = false
          next
        end
        if in_double_quote
          current << char
          if char == '\\'
            escaped = true
          elsif char == '"'
            in_double_quote = false
          end
          next
        end
        if in_single_quote
          current << char
          if char == '\\'
            escaped = true
          elsif char == '\''
            in_single_quote = false
          end
          next
        end

        case char
        when '"'  then in_double_quote = true
        when '\'' then in_single_quote = true
        when '('  then paren_depth += 1_u32
        when ')'  then paren_depth -= 1_u32 if paren_depth > 0_u32
        when '['  then bracket_depth += 1_u32
        when ']'  then bracket_depth -= 1_u32 if bracket_depth > 0_u32
        when '{'  then brace_depth += 1_u32
        when '}'  then brace_depth -= 1_u32 if brace_depth > 0_u32
        when ','
          if paren_depth == 0_u32 && bracket_depth == 0_u32 && brace_depth == 0_u32
            list_of_params << current.to_s
            current = String::Builder.new
            next
          end
        end
        current << char
      end

      list_of_params << current.to_s
      list_of_params
    end

    private def parameter_typed?(param : String) : Bool
      in_double_quote = false
      in_single_quote = false
      escaped = false

      param.each_char do |char|
        if escaped
          escaped = false
          next
        end
        if in_double_quote
          if char == '\\'
            escaped = true
          elsif char == '"'
            in_double_quote = false
          end
          next
        end
        if in_single_quote
          if char == '\\'
            escaped = true
          elsif char == '\''
            in_single_quote = false
          end
          next
        end

        case char
        when '"'  then in_double_quote = true
        when '\'' then in_single_quote = true
        when ':'  then return true
        when '='  then return false
        end
      end

      false
    end
  end
end

AmberLSP::Rules::RuleRegistry.register(AmberLSP::Rules::FSDD::MethodTypeSignatureRule.new)
