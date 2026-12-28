require "./spec_helper"

# Everything a caller can ask *config*, for a rule named in the file and one that is not.
private def answers(config : AmberLSP::Configuration)
  rules = ["a/b", "other"].map { |id| {config.rule_enabled?(id), config.rule_severity(id, :warning)} }
  own = config.custom_rules.map do |rule|
    {rule.id, rule.pattern, rule.description, rule.severity, rule.message, rule.negate?, rule.applies_to}
  end
  {rules, config.exclude_patterns, own}
end

private def same_answers(mixed : String, filled : String) : Nil
  difference = "#{mixed.inspect} and #{filled.inspect} give different answers"
  answers(AmberLSP::Configuration.parse(mixed)).should eq(answers(AmberLSP::Configuration.parse(filled))), difference
end

# Yields each choice of missing, empty or filled per setting: the lines of the
# whole choice, and the filled lines alone.
private def each_mix(empty : Array(String), filled : Array(String), & : Array(String), Array(String) ->) : Nil
  (3_u32 ** empty.size).times do |number|
    mixed, kept = [] of String, [] of String
    empty.each_index do |index|
      case (number // 3_u32 ** index) % 3
      when 1 then mixed << empty[index]
      when 2
        mixed << filled[index]
        kept << filled[index]
      end
    end
    yield mixed, kept
  end
end

describe AmberLSP::Configuration do
  describe ".parse" do
    it "parses rule enabled/disabled settings" do
      yaml = <<-YAML
      rules:
        amber/model-naming:
          enabled: false
        amber/route-naming:
          enabled: true
      YAML

      config = AmberLSP::Configuration.parse(yaml)
      config.rule_enabled?("amber/model-naming").should be_false
      config.rule_enabled?("amber/route-naming").should be_true
    end

    it "parses rule severity overrides" do
      yaml = <<-YAML
      rules:
        amber/model-naming:
          enabled: true
          severity: error
      YAML

      config = AmberLSP::Configuration.parse(yaml)
      config.rule_severity("amber/model-naming", AmberLSP::Rules::Severity::Warning).should eq(AmberLSP::Rules::Severity::Error)
    end

    it "returns default severity when no override is set" do
      yaml = <<-YAML
      rules:
        amber/model-naming:
          enabled: true
      YAML

      config = AmberLSP::Configuration.parse(yaml)
      config.rule_severity("amber/model-naming", AmberLSP::Rules::Severity::Warning).should eq(AmberLSP::Rules::Severity::Warning)
    end

    it "parses custom exclude patterns" do
      yaml = <<-YAML
      exclude:
        - vendor/
        - generated/
      YAML

      config = AmberLSP::Configuration.parse(yaml)
      config.exclude_patterns.should eq(["vendor/", "generated/"])
    end

    it "uses default exclude patterns when none specified" do
      yaml = <<-YAML
      rules:
        amber/model-naming:
          enabled: true
      YAML

      config = AmberLSP::Configuration.parse(yaml)
      config.exclude_patterns.should eq(["lib/", "tmp/", "db/migrations/"])
    end

    it "raises for invalid YAML so coverage can report the failure" do
      expect_raises(YAML::ParseException) do
        AmberLSP::Configuration.parse("{{invalid")
      end
    end

    context "at the boundary: a setting without a value" do
      ["", "# comment\n", "---\n", "~\n", "{}\n", "rules:\n  # none yet\n", "exclude:\n", "custom_rules:\n"].each do |yaml|
        it "gives the defaults for #{yaml.inspect}" do
          answers(AmberLSP::Configuration.parse(yaml)).should eq answers(AmberLSP::Configuration.new)
        end
      end

      it "keeps an empty list, which leaves nothing out" do
        AmberLSP::Configuration.parse("exclude: []\n").exclude_patterns.should be_empty
      end

      it "leaves out a rule of your own without an id or a pattern" do
        yaml = "custom_rules:\n  - id:\n    pattern: a\n  - id: project/a\n    pattern:\n"
        AmberLSP::Configuration.parse(yaml).custom_rules.should be_empty
      end
    end

    context "just past the boundary: a value of another kind" do
      {
        {"rules: 7", "Cast from Int64 to Hash(K, V) failed"},
        {"rules: {a/b: {enabled: 7}}", "Cast from Int64 to Bool failed"},
        {"rules: {a/b: {severity: 7}}", "Cast from Int64 to String failed"},
        {"exclude: lib/", "Cast from String to Array(T) failed"},
        {"custom_rules: 7", "Cast from Int64 to Array(T) failed"},
        {"custom_rules: [7]", "Cast from Int64 to Hash(K, V) failed"},
        {"custom_rules: [[1, 2]]", "Cast from Array(YAML::Any) to Hash(K, V) failed"},
        {"custom_rules:\n  -", "Cast from Nil to Hash(K, V) failed"},
        {"custom_rules: [{id: 7, pattern: a}]", "Cast from Int64 to String failed"},
        {"custom_rules: [{id: p/q, pattern: 7}]", "Cast from Int64 to String failed"},
        {"custom_rules: [{id: p/q, pattern: a, description: 7}]", "Cast from Int64 to String failed"},
        {"custom_rules: [{id: p/q, pattern: a, severity: 7}]", "Cast from Int64 to String failed"},
        {"custom_rules: [{id: p/q, pattern: a, message: 7}]", "Cast from Int64 to String failed"},
        {"custom_rules: [{id: p/q, pattern: a, negate: 7}]", "Cast from Int64 to Bool failed"},
        {"custom_rules: [{id: p/q, pattern: a, applies_to: z}]", "Cast from String to Array(T) failed"},
      }.each do |yaml, message|
        it "refuses #{yaml.inspect}" do
          expect_raises(TypeCastError, message) { AmberLSP::Configuration.parse(yaml) }
        end
      end

      it "leaves out a rule of your own without a pattern, whatever its id is" do
        AmberLSP::Configuration.parse("custom_rules: [{id: 7}]").custom_rules.should be_empty
      end
    end

    # Rule: a setting without a value answers exactly like a setting that is not
    # there. Walks every mix of missing, empty and filled settings and compares
    # each file with the same file without its empty lines.
    it "reads every mix of empty and filled settings like the file without the empty ones" do
      compared = 0_u32
      each_mix(["rules:", "exclude:", "custom_rules:"], ["rules: {a/b: {enabled: false}}", "exclude: [x/]", "custom_rules: [{id: p/q, pattern: a}]"]) do |mixed, filled|
        same_answers(mixed.join('\n'), filled.join('\n'))
        compared += 1
      end
      each_mix(["a/b: ", "other: "], ["a/b: {enabled: false}", "other: {severity: hint}"]) do |mixed, filled|
        same_answers("rules: {#{mixed.join(", ")}}", "rules: {#{filled.join(", ")}}")
        compared += 1
      end
      each_mix(["enabled: ", "severity: "], ["enabled: false", "severity: hint"]) do |mixed, filled|
        same_answers("rules: {a/b: {#{mixed.join(", ")}}}", "rules: {a/b: {#{filled.join(", ")}}}")
        compared += 1
      end
      fields = ["id: p/q", "pattern: a", "description: d", "severity: hint", "message: m", "negate: true", "applies_to: [z]"]
      each_mix(fields.map { |field| "#{field.partition(' ').first} " }, fields) do |mixed, filled|
        same_answers("custom_rules: [{#{mixed.join(", ")}}]", "custom_rules: [{#{filled.join(", ")}}]")
        compared += 1
      end
      compared.should eq 27 + 9 + 9 + 2187
    end
  end

  describe "#rule_enabled?" do
    it "returns true for unconfigured rules" do
      config = AmberLSP::Configuration.new
      config.rule_enabled?("unknown-rule").should be_true
    end
  end

  describe "#rule_severity" do
    it "returns default for unconfigured rules" do
      config = AmberLSP::Configuration.new
      config.rule_severity("unknown-rule", AmberLSP::Rules::Severity::Hint).should eq(AmberLSP::Rules::Severity::Hint)
    end
  end

  describe "#excluded?" do
    it "excludes files matching default patterns" do
      config = AmberLSP::Configuration.new
      config.excluded?("lib/some_shard/src/foo.cr").should be_true
      config.excluded?("tmp/cache/bar.cr").should be_true
      config.excluded?("db/migrations/001_create_users.cr").should be_true
    end

    it "does not exclude normal project files" do
      config = AmberLSP::Configuration.new
      config.excluded?("src/controllers/home_controller.cr").should be_false
      config.excluded?("src/models/user.cr").should be_false
    end
  end

  describe ".load" do
    it "loads configuration from .amber-lsp.yml in project root" do
      with_tempdir do |dir|
        yaml = <<-YAML
        rules:
          amber/model-naming:
            enabled: false
        YAML

        File.write(File.join(dir, ".amber-lsp.yml"), yaml)

        config = AmberLSP::Configuration.load(dir)
        config.rule_enabled?("amber/model-naming").should be_false
      end
    end

    it "returns default configuration when no config file exists" do
      with_tempdir do |dir|
        config = AmberLSP::Configuration.load(dir)
        config.rule_enabled?("any-rule").should be_true
        config.exclude_patterns.should eq(["lib/", "tmp/", "db/migrations/"])
      end
    end
  end
end
