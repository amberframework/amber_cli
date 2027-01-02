require "json"
require "base64"

# Compares diagnostics from independent commands on the same two inputs.
module Comparison
  # Identifies a failure of the measurement itself.
  class InvalidReport < Exception
  end

  # Describes a faulty file, a control and the reviewed diagnostic locations.
  struct Pair
    include JSON::Serializable
    getter key : String
    getter rule : String
    getter description : String
    getter at : Array(UInt8)
    getter bad_path : String = "src/probe.cr"
    getter good_path : String = "src/probe.cr"
    getter config : String = ""
    getter good : String
    @bad : String = ""
    @bad_base64 : String = ""

    # Preserves the single invalid UTF-8 sample byte for byte.
    def bad : String
      @bad_base64.empty? ? @bad : Base64.decode_string(@bad_base64)
    end

    # A renewal measures every subcommand. Checks repeat the supplemental
    # method search on its target and the two statement-level neighbors.
    def measure_reach?(full : Bool) : Bool
      full || {UNCALLED, "Lint/UnreachableCode", "Reverse/ReturningAbort"}.includes?(rule)
    end

    # Specifies exactly which reports must arrive for this pair.
    def commands(full : Bool) : Array(String)
      measure_reach?(full) ? COMMANDS : COMMANDS.reject(&.ends_with?("-reach"))
    end

    # Checks paths before writing any files.
    def validate : Nil
      [bad_path, good_path].each do |path|
        unless path.matches?(/\A(src|spec)\/([a-z]+\/)?\.?[A-Za-z_]+\.cr\z/)
          raise InvalidReport.new("Invalid fixture path for #{key}")
        end
      end
      if at.empty? || at.includes?(0_u8) || !key.starts_with?("#{rule}/")
        raise InvalidReport.new("Invalid target for #{key}")
      end
    end
  end

  # Loads the entire inventory, including probes where both files are valid.
  def self.inventory : Array(Pair)
    pairs = Array(Pair).from_json(File.read("pairs.json"))
    unless pairs.size == 440 && pairs.map(&.key).uniq.size == pairs.size
      raise InvalidReport.new("Expected 440 distinct pairs")
    end
    pairs.each(&.validate)
    pairs
  end

  # Splits the stable inventory before assigning each half to local workers.
  def self.partition(pairs : Array(Pair), mode : String) : Array(Pair)
    parity = case mode
             when "even"           then 0_u8
             when "odd"            then 1_u8
             when "check", "renew" then return pairs
             else                       raise InvalidReport.new("Invalid measurement partition")
             end
    selected = [] of Pair
    pairs.each_with_index do |pair, index|
      selected << pair if index % 2 == parity
    end
    selected
  end

  # Records a tool's one-based location and the diagnostic it reported.
  struct Finding
    include JSON::Serializable
    getter line : UInt8
    getter code : String
    getter message : String
    getter? rejection : Bool

    # Constructs one normalized diagnostic.
    def initialize(@line : UInt8, @code : String, @message : String = "", @rejection : Bool = false)
    end
  end

  # Keeps unrelated findings visible without treating them as hits.
  struct Observation
    include JSON::Serializable
    getter bad : Array(Finding)
    getter good : Array(Finding)

    # Associates both responses from one command.
    def initialize(@bad : Array(Finding), @good : Array(Finding))
    end

    # Credits a relevant diagnostic at a target line only with a quiet control.
    def caught?(pair : Pair) : Bool
      good.empty? && bad.any? do |finding|
        pair.at.includes?(finding.line) && relevant?(pair.rule, finding.code)
      end
    end

    private def relevant?(rule : String, code : String) : Bool
      return true if rule == code || code == "exact edit"
      case code
      when "amber/narrow-nil"                                   then {"Lint/NotNil", "Lint/NotNilAfterNoBang", "Reverse/NotNilString"}.includes?(rule)
      when "library/process-output", "amber/output-through-log" then {"Lint/DebugCalls", "Reverse/Output"}.includes?(rule)
      when "library/unparsed-file", "crystal/syntax-error"      then rule == "Lint/Syntax"
      when "fsdd/doc-block-required"                            then rule == "Documentation/Documentation"
      when "amber/file-naming"                                  then rule == "Naming/Filename"
      when "library/vague-internal-name"                        then rule == "Naming/BlockParameterName"
      when "library/public-return-type"                         then {"Typing/MethodReturnTypeRestriction", "Typing/ProcLiteralReturnTypeRestriction"}.includes?(rule)
      when "fsdd/method-type-signature/parameter"               then rule == "Typing/MethodParameterTypeRestriction"
      when "fsdd/method-type-signature/return"                  then rule == "Typing/MethodReturnTypeRestriction"
      when "library/disabled-certificate-verification"          then rule == "Reverse/Certificate"
      when "library/stdlib-reopen"                              then rule == "Reverse/CoreReopen"
      when "library/environment-read"                           then rule == "Reverse/EnvironmentRead"
      when "library/log-setup"                                  then rule == "Reverse/LogSetup"
      when "library/swallowed-rescue"                           then rule == "Reverse/SwallowedRescue"
      when "library/typed-raise"                                then rule == "Reverse/TypedRaise"
      when "library/unchecked-cast"                             then rule == "Reverse/UncheckedCast"
      when "Lint/ShadowingOuterLocalVar"                        then rule == "Reverse/VariableShadowCheck"
      when "Lint/UnreachableCode"                               then rule == "Reverse/ReturningAbort"
      when "uncalled"                                           then rule == UNCALLED
      when "strict parameter"                                   then rule == "Typing/MethodParameterTypeRestriction"
      when "strict return"                                      then rule == "Typing/MethodReturnTypeRestriction"
      when "override"                                           then {"Lint/DuplicateMethodSignature", "Reverse/StrictOverride"}.includes?(rule)
      when "argument type"                                      then rule == "Lint/RequireParentheses"
      when "return type"                                        then rule == "Reverse/TypeMismatch"
      when "invalid cast"                                       then rule == "Reverse/UncheckedCast"
      when "class conflict"                                     then rule == "Reverse/CompilerReopen"
      when "syntax"                                             then rule == "Lint/Syntax"
      else                                                           false
      end
    end
  end

  # Names the only fault that a list of uncalled methods can establish.
  UNCALLED = "Reverse/UncalledMethod"

  # Orders the nine commands within the five tool columns.
  COMMANDS = %w(ameba library editor alpha alpha-format alpha-reach stock stock-format stock-reach)

  # Links observations to the original pair by its stable identifier.
  struct Result
    include JSON::Serializable
    getter key : String
    getter reports : Hash(String, Observation)

    # Records both inputs for every command.
    def initialize(@key : String, @reports : Hash(String, Observation))
    end
  end
end
