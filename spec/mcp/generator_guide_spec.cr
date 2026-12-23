require "./spec_helper"

private def problem(generator_type : String, component_name : String, fields : Array(String) = [] of String) : String?
  guide = AmberCLI::MCP::GeneratorGuide.for?(generator_type) || fail("no guide for #{generator_type}")
  guide.problem_with(component_name, fields)
end

private RESERVED_COLUMN = "every generated table has id, created_at, updated_at."

private def guide_for(generator_type : String) : AmberCLI::MCP::GeneratorGuide
  AmberCLI::MCP::GeneratorGuide.for?(generator_type) || fail("no guide for #{generator_type}")
end

# A model as the generators write one, to ask Grant itself which names it takes.
class GeneratorGuideProbeModel < Grant::Base
  table probes
  column id : Int64, primary: true
  column probe_column : String?

  # The names the class, or what it inherits, defines. With *only_from_grant*,
  # what Crystal and its shards add to every object is left out.
  def probe_names(only_from_grant : Bool) : Set(String)
    found_names = Set(String).new
    {% for variable in @type.instance_vars %}
      found_names << {{ variable.name.stringify }}
    {% end %}
    {% for owner in [@type] + @type.ancestors %}
      {% for definition in owner.methods %}
        found_names << {{ definition.name.stringify }} if !only_from_grant || {{ owner == @type || owner.name.starts_with?("Grant::") }}
      {% end %}
    {% end %}
    found_names.select! { |defined_name| defined_name.matches?(/\A[a-z][a-z0-9_]*\z/) && !defined_name.includes?("probe") }
    found_names
  end
end

describe AmberCLI::MCP::GeneratorGuide do
  it "knows every name the pinned Grant defines in a model" do
    list_of_names = AmberCLI::MCP::GeneratorGuide::LIST_OF_GRANT_MODEL_NAMES
    model = GeneratorGuideProbeModel.allocate
    (model.probe_names(only_from_grant: true) - list_of_names).should be_empty
    (list_of_names - model.probe_names(only_from_grant: false)).should be_empty
  end

  it "describes every generator the command has, in its order" do
    AmberCLI::MCP::GeneratorGuide::LIST_OF_GUIDES.map(&.generator_type).should eq(AmberCLI::Commands::GenerateCommand::VALID_TYPES)
  end

  describe ".for?" do
    it "finds the guide of a generator" do
      AmberCLI::MCP::GeneratorGuide.for?("model").try(&.generator_type).should eq("model")
    end

    context "at the boundary" do
      it "finds the last one of the list" do
        AmberCLI::MCP::GeneratorGuide.for?("auth").try(&.generator_type).should eq("auth")
      end
    end

    context "just past the boundary" do
      it "answers nil for another word" do
        ["", "Model", "widget"].each { |generator_type| AmberCLI::MCP::GeneratorGuide.for?(generator_type).should be_nil }
      end
    end
  end

  describe "#fields_format" do
    it "says what the generator reads from fields" do
      guide_for("model").fields_format.should eq(AmberCLI::MCP::GeneratorGuide::COLUMNS_FORMAT)
      guide_for("scaffold").fields_format.should eq(AmberCLI::MCP::GeneratorGuide::COLUMNS_FORMAT)
      guide_for("controller").fields_format.should eq("Action names, one per entry. Without any, the controller gets index.")
      guide_for("job").fields_format.should eq("--queue=NAME (default) and --max-retries=N (3), each optional.")
    end

    context "at the boundary" do
      it "names the single option of a mailer" do
        guide_for("mailer").fields_format.should eq("--actions=NAME,NAME, optional, with at most 100 names. Without it, the mailer gets welcome.")
      end
    end

    context "just past the boundary" do
      it "promises nothing where fields have no use" do
        ["channel", "auth"].each do |generator_type|
          guide_for(generator_type).fields_format.should eq("Takes no fields.")
          guide_for(generator_type).fields_format.should_not contain("name")
        end
      end
    end
  end

  describe "#fields_example" do
    it "gives columns, actions or options" do
      guide_for("model").fields_example.should eq(["title:string:required", "body:text", "price:decimal{10,2}", "author:reference"])
      guide_for("controller").fields_example.should eq(["index", "show"])
      guide_for("job").fields_example.should eq(["--queue=mailers", "--max-retries=5"])
    end

    context "at the boundary" do
      it "gives the single option of a mailer" do
        guide_for("mailer").fields_example.should eq(["--actions=welcome,notify"])
      end
    end

    context "just past the boundary" do
      it "is empty where fields have no use" do
        ["channel", "auth"].each { |generator_type| guide_for(generator_type).fields_example.should be_empty }
      end
    end
  end

  describe "#problem_with" do
    it "accepts its own example for every generator" do
      AmberCLI::MCP::GeneratorGuide::LIST_OF_GUIDES.each do |guide|
        guide.problem_with("BlogPost", guide.fields_example).should be_nil
        guide.problem_with("blog_post", [] of String).should be_nil
      end
    end

    context "at the boundary" do
      it "accepts the shortest name, every field type and both exact-amount extremes" do
        problem("model", "a").should be_nil
        columns = AmberCLI::Commands::GenerateCommand::FIELD_TYPE_MAP.keys.map_with_index { |type, index| "column_#{index}:#{type}" }
        problem("scaffold", "Post", columns).should be_nil
        problem("model", "Post", ["a:decimal{1,0}", "b:decimal{38,38}", "c:money{USD}", "d:money{18,2,USD}", "e:money"]).should be_nil
        problem("job", "Send", ["--max-retries=0"]).should be_nil
        problem("job", "Send", ["--max-retries=#{Int32::MAX}"]).should be_nil
        problem("controller", "Class", ["new", "select"]).should be_nil
        problem("schema", "Post", ["id:int64"]).should be_nil
      end

      it "accepts 100 fields, 100 actions and 100 actions of a mailer" do
        list_of_actions = (1..100).map { |number| "action#{number}" }
        problem("model", "Post", list_of_actions.map { |action| "#{action}:string" }).should be_nil
        problem("controller", "Post", list_of_actions).should be_nil
        problem("mailer", "Post", ["--actions=#{list_of_actions.join(",")}"]).should be_nil
      end

      it "accepts a Grant name where no model is written, and names close to one" do
        ["migration", "schema"].each { |generator_type| problem(generator_type, "Post", ["errors:string"]).should be_nil }
        problem("model", "Post", ["error:string", "error_count:int32", "name:string", "status:string", "position:int32"]).should be_nil
      end
    end

    context "just past the boundary" do
      it "refuses the 101st action of a mailer" do
        ["a" + ",a" * 100, "a" + ",a" * 400_000].each do |value|
          problem("mailer", "Post", ["--actions=#{value}"]).should eq("--actions must have at most 100 entries.")
        end
      end

      it "refuses a column that every Grant model already defines" do
        {
          "errors:string"             => "errors",
          "new_record:bool"           => "new_record",
          "save:bool"                 => "save",
          "attributes:text"           => "attributes",
          "before_save:string"        => "before_save",
          "validate:bool:required"    => "validate",
          "hash:string"               => "hash",
          "errors:reference"          => "errors",
          "saved_change_to:reference" => "saved_change_to_id",
          "transaction:decimal{8,2}"  => "transaction",
        }.each do |field, taken_name|
          ["model", "scaffold", "api"].each do |generator_type|
            problem(generator_type, "Post", ["title:string", field]).should eq(
              "#{field.inspect} cannot be a column: every Grant model already defines #{taken_name}.")
          end
        end
      end

      it "refuses a name that is no Crystal identifier" do
        ["", " ", "order-item", "9lives", "_post", "post_", "post__item", "Post Item", "../Post", "..\\Post", "--help", "Pöst", "Post\n"].each do |component_name|
          problem("model", component_name).should eq(
            "`name` must be letters and digits, with single underscores between words, starting with a letter; got #{component_name.inspect}.")
        end
      end

      it "refuses a class or variable that Crystal already has, where the generator would define it" do
        problem("model", "string").should eq(%(`name` "string" would define String, which is already a Crystal or Amber type.))
        problem("job", "Process").should eq(%(`name` "Process" would define Process, which is already a Crystal or Amber type.))
        problem("scaffold", "End").should eq(%(`name` "End" would name a variable end, which is a word Crystal reserves.))
        problem("mailer", "String").should be_nil
      end

      it "refuses a column the generator would misread or repeat" do
        expected = "Expected: #{AmberCLI::MCP::GeneratorGuide::COLUMNS_FORMAT}"
        types = AmberCLI::Commands::GenerateCommand::FIELD_TYPE_MAP.keys.join(", ")
        {
          ["title"]                                => %("title" is not a usable field. #{expected}),
          [""]                                     => %("" is not a usable field. #{expected}),
          ["Title:string"]                         => %("Title:string" is not a usable field. #{expected}),
          ["show details:string"]                  => %("show details:string" is not a usable field. #{expected}),
          ["class:string"]                         => %("class:string" is not a usable field. #{expected}),
          ["title:string:optional"]                => %("title:string:optional" is not a usable field. #{expected}),
          ["title:string:required:unique"]         => %("title:string:required:unique" is not a usable field. #{expected}),
          ["--help"]                               => %("--help" is not a usable field. #{expected}),
          ["count:integeer"]                       => %("count:integeer" has an unknown type. Types: #{types}.),
          ["count:"]                               => %("count:" has an unknown type. Types: #{types}.),
          ["price:decimal{39,2}"]                  => "price: precision 39 is outside 1 to 38.",
          ["price:decimal{10,2"]                   => %("price:decimal{10,2" has no closing brace.),
          ["title:string{5}"]                      => "title: string is not an exact-amount type.",
          ["id:int64"]                             => %("id:int64" is not needed: #{RESERVED_COLUMN}),
          ["title:string", "title:text"]           => %("title:text" defines the column title a second time.),
          ["author:reference", "author_id:int64"]  => %("author_id:int64" defines the column author_id a second time.),
          ["total:money", "total_currency:string"] => %("total_currency:string" defines the column total_currency a second time.),
        }.each do |fields, message|
          problem("model", "Post", fields).should eq(message)
        end
      end

      it "refuses an action no controller method can have" do
        expected = "Expected: Action names, one per entry. Without any, the controller gets index."
        ["show details", "../edit", "Show", "", "show:string", "--help", "self", "initialize"].each do |action|
          problem("controller", "Posts", [action]).should eq("#{action.inspect} cannot name an action. #{expected}")
        end
        problem("controller", "Posts", ["show", "show"]).should eq("The action show is given twice.")
      end

      it "refuses an option the generator lacks, repeats or cannot read" do
        job = "Expected: --queue=NAME (default) and --max-retries=N (3), each optional."
        mailer = "Expected: --actions=NAME,NAME, optional, with at most 100 names. Without it, the mailer gets welcome."
        problem("job", "Send", ["--queue"]).should eq(%("--queue" is no option of the job generator. #{job}))
        problem("job", "Send", ["queue=a"]).should eq(%("queue=a" is no option of the job generator. #{job}))
        problem("job", "Send", ["--actions=a"]).should eq(%("--actions=a" is no option of the job generator. #{job}))
        problem("job", "Send", ["--queue=a", "--queue=b"]).should eq("--queue is given twice.")
        [%(--queue=a"b), "--queue=", "--max-retries=-1", "--max-retries=many", "--max-retries=2147483648"].each do |option|
          problem("job", "Send", [option]).should eq("#{option.inspect} has a value the job generator cannot use. #{job}")
        end
        ["--actions=", "--actions=a,", "--actions=a,a", "--actions=Welcome"].each do |option|
          problem("mailer", "User", [option]).should eq("#{option.inspect} has a value the mailer generator cannot use. #{mailer}")
        end
      end

      it "refuses fields where they would be left out without a word" do
        problem("channel", "Chat", ["--topics=a"]).should eq(%(The channel generator takes no `fields`, got "--topics=a".))
        problem("auth", "Account", ["name:string"]).should eq(%(The auth generator takes no `fields`, got "name:string".))
      end
    end
  end
end
