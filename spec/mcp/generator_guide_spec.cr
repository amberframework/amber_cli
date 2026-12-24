require "./spec_helper"

private def problem(generator_type : String, component_name : String, fields : Array(String) = [] of String) : String?
  guide = AmberCLI::MCP::GeneratorGuide.for?(generator_type) || fail("no guide for #{generator_type}")
  guide.problem_with(component_name, fields)
end

private RESERVED_COLUMN = "every generated table has id, created_at, updated_at."

private def guide_for(generator_type : String) : AmberCLI::MCP::GeneratorGuide
  AmberCLI::MCP::GeneratorGuide.for?(generator_type) || fail("no guide for #{generator_type}")
end

# The generated lists, by the call each of them is about.
private LIST_OF_WORD_PLACES = {
  "a column of a model"       => {AmberCLI::MCP::ReservedWords::LIST_FOR_MODEL_COLUMN, ->(word : String) { problem("model", "Thing", ["#{word}:string"]) }},
  "a column of a scaffold"    => {AmberCLI::MCP::ReservedWords::LIST_FOR_SCAFFOLD_COLUMN, ->(word : String) { problem("scaffold", "Thing", ["#{word}:string:required"]) }},
  "a column of an API"        => {AmberCLI::MCP::ReservedWords::LIST_FOR_API_COLUMN, ->(word : String) { problem("api", "Thing", ["#{word}:string:required"]) }},
  "a reference of a model"    => {AmberCLI::MCP::ReservedWords::LIST_FOR_MODEL_REFERENCE, ->(word : String) { problem("model", "Thing", ["#{word}:reference"]) }},
  "a reference of a scaffold" => {AmberCLI::MCP::ReservedWords::LIST_FOR_SCAFFOLD_REFERENCE, ->(word : String) { problem("scaffold", "Thing", ["#{word}:reference"]) }},
  "a reference of an API"     => {AmberCLI::MCP::ReservedWords::LIST_FOR_API_REFERENCE, ->(word : String) { problem("api", "Thing", ["#{word}:reference"]) }},
  "a field of a schema"       => {AmberCLI::MCP::ReservedWords::LIST_FOR_SCHEMA_FIELD, ->(word : String) { problem("schema", "Thing", ["#{word}:string:required"]) }},
  "an action of a controller" => {AmberCLI::MCP::ReservedWords::LIST_FOR_ACTION, ->(word : String) { problem("controller", "Things", [word]) }},
  "an action of a mailer"     => {AmberCLI::MCP::ReservedWords::LIST_FOR_MAILER_ACTION, ->(word : String) { problem("mailer", "Things", ["--actions=#{word}"]) }},
  "the name of a model"       => {AmberCLI::MCP::ReservedWords::LIST_FOR_MODEL_NAME, ->(word : String) { problem("model", word) }},
  "the name of a scaffold"    => {AmberCLI::MCP::ReservedWords::LIST_FOR_SCAFFOLD_NAME, ->(word : String) { problem("scaffold", word) }},
  "the name of an API"        => {AmberCLI::MCP::ReservedWords::LIST_FOR_API_NAME, ->(word : String) { problem("api", word) }},
  "the name of a user model"  => {AmberCLI::MCP::ReservedWords::LIST_FOR_AUTH_NAME, ->(word : String) { problem("auth", word) }},
  "the name of a job"         => {AmberCLI::MCP::ReservedWords::LIST_FOR_JOB_NAME, ->(word : String) { problem("job", word) }},
  "the name of a mailer"      => {AmberCLI::MCP::ReservedWords::LIST_FOR_MAILER_NAME, ->(word : String) { problem("mailer", word) }},
  "the name of a schema"      => {AmberCLI::MCP::ReservedWords::LIST_FOR_SCHEMA_NAME, ->(word : String) { problem("schema", word) }},
  "the name of a channel"     => {AmberCLI::MCP::ReservedWords::LIST_FOR_CHANNEL_NAME, ->(word : String) { problem("channel", word) }},
  "the name of a controller"  => {AmberCLI::MCP::ReservedWords::LIST_FOR_CONTROLLER_NAME, ->(word : String) { problem("controller", word) }},
}

# The Amber commit and the names scripts/probe_reserved_words.rb tried in every place.
private LIST_OF_PROBED_WORDS = File.read(File.join(__DIR__, "..", "fixtures", "probed_names.txt")).split
private PROBED_AMBER_COMMIT  = LIST_OF_PROBED_WORDS.first
private PROBED_NAMES         = LIST_OF_PROBED_WORDS.skip(1).to_set

describe AmberCLI::MCP::GeneratorGuide do
  it "holds names read from the Amber that `amber new` pins (after a new Amber: scripts/probe_amber_names.rb)" do
    AmberCLI::MCP::AmberNames::AMBER_COMMIT.should eq(AmberCLI::AmberRelease::COMMIT)
  end

  describe "the names that do not compile (after a new Amber or Crystal, or a new template: scripts/probe_reserved_words.rb)" do
    it "were looked for in the Amber that `amber new` pins" do
      PROBED_AMBER_COMMIT.should eq(AmberCLI::AmberRelease::COMMIT)
    end

    it "were looked for among every keyword, method of a controller, letter and name in a generator" do
      keywords = Crystal::Keyword.values.map(&.to_s.chomp('?').chomp("_question")).to_set
      list_of_identifiers = File.read(File.join(__DIR__, "../../src/amber_cli/commands/generate.cr")).scan(/\b[a-z][a-z0-9_]*\b/).map(&.[0]).to_set
      {keywords, AmberCLI::MCP::AmberNames::LIST_OF_CONTROLLER_METHODS, ('a'..'z').map(&.to_s).to_set, list_of_identifiers}.each do |names|
        (names.to_set - PROBED_NAMES).should be_empty
      end
    end

    it "were looked for among at least a thousand ordinary words" do
      ordinary_words = File.read(File.join(__DIR__, "../../scripts/ordinary_words.txt")).split.to_set
      ordinary_words.size.should be >= 1_000
      (ordinary_words - PROBED_NAMES).should be_empty
    end

    LIST_OF_WORD_PLACES.each do |place, (list_of_words, problem_of)|
      it "are refused as #{place} when the application would not compile" do
        list_of_words.select { |word| problem_of.call(word).nil? }.should be_empty
      end
    end

    it "include what the templates themselves use, with the generator that cannot take it" do
      {
        "scaffold" => ["schema", "build", "errors", "page_number", "record_id", "page_cache"],
        "api"      => ["schema"],
      }.each do |generator_type, list_of_names|
        list_of_names.each do |name|
          problem(generator_type, name, ["title:string"]).should eq("`name` #{name.inspect} cannot be used: the #{generator_type} generator writes no source for it that compiles.")
        end
      end
      problem("controller", "things", ["index", "render"]).should eq(%("render" cannot name an action: the controller generator writes no source for it that compiles.))
      problem("controller", "things", ["index", "show"]).should be_nil
    end

    it "stay free in a migration, which holds no Crystal" do
      (PROBED_NAMES - AmberCLI::MCP::GeneratorGuide::LIST_OF_GIVEN_COLUMNS).select { |word| problem("migration", "AddThings", ["#{word}:string"]) }.should be_empty
    end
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
        problem("model", "b").should be_nil
        columns = AmberCLI::Commands::GenerateCommand::FIELD_TYPE_MAP.keys.map_with_index { |type, index| "column_#{index}:#{type}" }
        problem("scaffold", "Post", columns).should be_nil
        problem("model", "Post", ["a:decimal{1,0}", "b:decimal{38,38}", "c:money{USD}", "d:money{18,2,USD}", "e:money"]).should be_nil
        problem("job", "Send", ["--max-retries=0"]).should be_nil
        problem("job", "Send", ["--max-retries=#{Int32::MAX}"]).should be_nil
        problem("controller", "Class", ["new", "select"]).should be_nil
        problem("schema", "Post", ["id:int64"]).should be_nil
      end

      it "accepts a name of 200 letters" do
        AmberCLI::Commands::GenerateCommand::VALID_TYPES.each { |generator_type| problem(generator_type, "a" * 200).should be_nil }
      end

      it "accepts 100 fields, 100 actions and 100 actions of a mailer" do
        list_of_actions = (1..100).map { |number| "action#{number}" }
        problem("model", "Post", list_of_actions.map { |action| "#{action}:string" }).should be_nil
        problem("controller", "Post", list_of_actions).should be_nil
        problem("mailer", "Post", ["--actions=#{list_of_actions.join(",")}"]).should be_nil
      end

      it "accepts a Grant name where no model is written, and names close to one" do
        problem("migration", "Post", ["errors:string"]).should be_nil
        problem("schema", "Post", ["save:string", "persisted:bool", "error:string"]).should be_nil
        problem("model", "Post", ["error:string", "error_count:int32", "name:string", "status:string", "position:int32"]).should be_nil
      end

      it "accepts a name whose Grant method answers another call, with an argument or a block" do
        ["transaction:string", "transaction:reference", "increment:int32", "toggle:bool", "persisted:reference", "valid:reference"].each do |field|
          ["model", "scaffold", "api"].each { |generator_type| problem(generator_type, "Post", ["title:string", field]).should be_nil }
        end
      end

      it "accepts names that only another place reserves" do
        problem("controller", "Posts", ["errors", "save", "end"]).should be_nil
        problem("mailer", "Post", ["--actions=session,class"]).should be_nil
        problem("job", "End").should be_nil
        problem("schema", "Post", ["class:reference"]).should be_nil
      end
    end

    context "just past the boundary" do
      it "refuses a name of 201 letters" do
        ["a" * 201, "A" * 201, "a" * 900_000].each { |component_name| problem("migration", component_name).should eq("`name` must have at most 200 letters.") }
      end

      it "refuses the 101st action of a mailer" do
        ["a" + ",a" * 100, "a" + ",a" * 400_000].each do |value|
          problem("mailer", "Post", ["--actions=#{value}"]).should eq("--actions must have at most 100 entries.")
        end
      end

      it "refuses a column that every Grant model already defines" do
        {
          "errors:string"             => "has @errors",
          "new_record:bool"           => "has @new_record",
          "save:bool"                 => "defines save",
          "attributes:text"           => "defines attributes",
          "before_save:string"        => "defines before_save",
          "validate:bool:required"    => "defines validate",
          "hash:string"               => "defines hash",
          "persisted:bool"            => "defines persisted?",
          "valid:bool"                => "defines valid?",
          "lock:bool"                 => "defines lock!",
          "saved_changes:money"       => "defines saved_changes",
          "errors:reference"          => "defines errors",
          "errors_id:reference"       => "defines errors",
          "saved_change_to:reference" => "defines saved_change_to_id",
        }.each do |field, what_is_taken|
          ["model", "scaffold", "api"].each do |generator_type|
            problem(generator_type, "Post", ["title:string", field]).should eq(
              "#{field.inspect} cannot be a column: every Grant model already #{what_is_taken}.")
          end
        end
      end

      it "refuses two columns that define the same method" do
        expected = %("title_was:string" cannot stand beside "title:string": both define title_was.)
        ["model", "scaffold", "api"].each { |generator_type| problem(generator_type, "Post", ["title:string", "title_was:string"]).should eq(expected) }
        problem("migration", "Post", ["title:string", "title_was:string"]).should be_nil
        problem("schema", "Post", ["title:string", "title_was:string"]).should be_nil
      end

      it "refuses a field that every schema already defines" do
        problem("schema", "Post", ["errors:string"]).should eq(%("errors:string" cannot be a field: every Amber schema already defines errors.))
        ["scaffold", "api"].each do |generator_type|
          problem(generator_type, "Post", ["parse:string"]).should eq(%("parse:string" cannot be a field: every Amber schema already defines parse.))
        end
        problem("model", "Post", ["parse:string"]).should be_nil
      end

      it "refuses a reference to a class that is no model" do
        {"file" => "File", "type" => "Type"}.each do |name, class_name|
          problem("model", "Post", ["#{name}:reference"]).should eq(
            %("#{name}:reference" cannot be a reference: #{class_name} is already a type of Crystal, Amber or Grant, not a model.))
        end
        problem("schema", "Post", ["file:reference"]).should be_nil
        problem("model", "Post", ["file:string"]).should be_nil
      end

      it "refuses a name that Crystal calls by itself" do
        ["model", "scaffold", "api", "schema"].each do |generator_type|
          problem(generator_type, "Post", ["finalize:string"]).should eq(%("finalize:string" cannot be a column: Crystal calls the method finalize by itself.))
        end
        problem("controller", "Posts", ["finalize"]).should eq(%("finalize" cannot name an action: Crystal calls the method finalize by itself.))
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
        {"scaffold" => ["End", "end", "Flash", "params"], "api" => ["End", "Params"], "auth" => ["End"], "model" => ["End", "T", "a", "Y"]}.each do |generator_type, list_of_names|
          list_of_names.each do |component_name|
            problem(generator_type, component_name).should eq(
              "`name` #{component_name.inspect} cannot be used: the #{generator_type} generator writes no source for it that compiles.")
          end
        end
        problem("model", "Flash").should be_nil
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
          ["class:string"]                         => %("class:string" cannot be a column: every Grant model already defines class.),
          ["as:string"]                            => %("as:string" cannot be a column: the model generator writes no source for it that compiles.),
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
        ["show details", "../edit", "Show", "", "show:string", "--help"].each do |action|
          problem("controller", "Posts", [action]).should eq("#{action.inspect} cannot name an action. #{expected}")
        end
        ["as", "initialize"].each do |action|
          problem("controller", "Posts", [action]).should eq("#{action.inspect} cannot name an action: the controller generator writes no source for it that compiles.")
        end
        ["session", "request", "redirect_back"].each do |action|
          problem("controller", "Posts", [action]).should eq("#{action.inspect} cannot name an action: every Amber controller already defines #{action}.")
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
