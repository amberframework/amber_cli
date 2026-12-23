require "./spec_helper"

private def problem(generator_type : String, component_name : String, fields : Array(String) = [] of String) : String?
  guide = AmberCLI::MCP::GeneratorGuide.for?(generator_type) || fail("no guide for #{generator_type}")
  guide.problem_with(component_name, fields)
end

private RESERVED_COLUMN = "every generated table has id, created_at, updated_at."

describe AmberCLI::MCP::GeneratorGuide do
  it "describes every generator the command has, in its order" do
    AmberCLI::MCP::GeneratorGuide::LIST_OF_GUIDES.map(&.generator_type).should eq(AmberCLI::Commands::GenerateCommand::VALID_TYPES)
    AmberCLI::MCP::GeneratorGuide.for?("widget").should be_nil
  end

  it "publishes the format of fields for each kind of generator" do
    {
      "model"      => {AmberCLI::MCP::GeneratorGuide::COLUMNS_FORMAT, ["title:string:required", "body:text", "price:decimal{10,2}", "author:reference"]},
      "scaffold"   => {AmberCLI::MCP::GeneratorGuide::COLUMNS_FORMAT, ["title:string:required", "body:text", "price:decimal{10,2}", "author:reference"]},
      "controller" => {"Action names, one per entry. Without any, the controller gets index.", ["index", "show"]},
      "job"        => {"--queue=NAME (default) and --max-retries=N (3), each optional.", ["--queue=mailers", "--max-retries=5"]},
      "mailer"     => {"--actions=NAME,NAME, optional. Without it, the mailer gets welcome.", ["--actions=welcome,notify"]},
      "channel"    => {"Takes no fields.", [] of String},
      "auth"       => {"Takes no fields.", [] of String},
    }.each do |generator_type, published|
      guide = AmberCLI::MCP::GeneratorGuide.for?(generator_type) || fail("no guide for #{generator_type}")
      {guide.fields_format, guide.fields_example}.should eq(published)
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
    end

    context "just past the boundary" do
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
        mailer = "Expected: --actions=NAME,NAME, optional. Without it, the mailer gets welcome."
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
