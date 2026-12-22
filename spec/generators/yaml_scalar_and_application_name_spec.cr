require "../amber_cli_spec"
require "../../src/amber_cli/generators/application_name"
require "../../src/amber_cli/generators/yaml_scalar"

describe AmberCLI::Generators::YAMLScalar do
  describe ".quote" do
    it "writes a value that reads back as itself, alone or nested in a mapping" do
      ["my_blog", "My App: Staging", "Shop #1", %(a'b"c), "two\nlines", "yes", "123", "", "x" * 60 + " " + "y" * 60].each do |value|
        quoted = AmberCLI::Generators::YAMLScalar.quote(value)
        document = YAML.parse("name: #{quoted}\nsession:\n  key: #{quoted}\n")

        document["name"].as_s.should eq(value)
        document["session"]["key"].as_s.should eq(value)
      end
    end

    it "keeps a long value on one line, so it also works as a key" do
      ["word " * 60, "  two  spaces " * 30, %(a "quote" \\ and\ta\nbreak ) * 20].each do |value|
        quoted = AmberCLI::Generators::YAMLScalar.quote(value)

        quoted.lines.size.should eq(1)
        YAML.parse("#{quoted}: #{quoted}\n").as_h.should eq({YAML::Any.new(value) => YAML::Any.new(value)})
      end
    end
  end
end

describe AmberCLI::Generators::ApplicationName do
  describe ".problem_with" do
    it "accepts letters, digits, underscores and dashes, starting with a letter, and the database names made from them" do
      ["my_blog", "MyBlog", "my-blog-2", "a"].each do |name|
        AmberCLI::Generators::ApplicationName.problem_with(name).should be_nil
        {"development", "test", "production"}.each do |environment|
          AmberCLI::Generators::ApplicationName.problem_with("#{name}_#{environment}").should be_nil
        end
      end
    end

    it "names the accepted characters for any other name" do
      ["My App: Staging", "Shop #1", %(a'b"c), "two\nlines", "2fast", "_blog", "-blog", "blog.app", ""].each do |name|
        problem = AmberCLI::Generators::ApplicationName.problem_with(name)

        problem.should_not be_nil
        problem.to_s.should contain("use letters, digits, underscores (_) and dashes (-), starting with a letter")
      end
    end
  end
end
