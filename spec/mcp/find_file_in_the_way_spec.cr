require "./spec_helper"

# What stands in the way of a generator called `Pet` in an application that has
# *files*, by path.
private def in_the_way(files : Hash(String, String), generator_type : String, list_of_fields : Array(String) = [] of String,
                       component_name : String = "Pet") : String?
  with_mcp_tempdir do |dir|
    files.each do |path, content|
      Dir.mkdir_p(File.dirname(File.join(dir, path)))
      File.write(File.join(dir, path), content)
    end
    guide = AmberCLI::MCP::GeneratorGuide.for?(generator_type) || fail("no generator #{generator_type}")
    return AmberCLI::MCP::FindFileInTheWay.new(dir, guide, component_name, list_of_fields).perform
  end
  fail "nothing was looked for"
end

private MODEL = <<-CRYSTAL
  class Pet < Grant::Base
    column title : String
    column body : String?
    column price : Grant::Decimal128?, precision: 10, scale: 2
    column total : Grant::Money, precision: 18, scale: 4
    belongs_to :author
  end
  CRYSTAL

private SCHEMA = <<-CRYSTAL
  class PetSchema < Amber::Schema::Definition
    content_type "application/json"

    field :title, String, required: true
    field :body, String
    field :price, String
    field :total, String, required: true
    field :total_currency, String, required: true
    field :author_id, Int64, required: true
  end
  CRYSTAL

private LIST_OF_MATCHING_FIELDS = ["title:string:required", "body:text", "price:decimal{10,2}", "total:money:required", "author:reference"]

describe AmberCLI::MCP::FindFileInTheWay do
  describe "#perform" do
    {
      {"controller", "src/controllers/pet_controller.cr"},
      {"scaffold", "src/controllers/pet_controller.cr"},
      {"api", "src/controllers/api/pet_controller.cr"},
      {"mailer", "src/mailers/pet_mailer.cr"},
      {"auth", "src/models/pet.cr"},
      {"auth", "src/controllers/session_controller.cr"},
      {"auth", "src/controllers/registration_controller.cr"},
    }.each do |generator_type, path|
      it "names #{path} when the #{generator_type} generator would skip it" do
        in_the_way({path => ""}, generator_type).should eq(
          "#{path} exists. The #{generator_type} generator would skip it and write the files that belong to it, " \
          "so nothing was written. Choose another name, or change #{path} yourself.")
      end
    end

    it "finds the file of a name in either spelling" do
      ["BlogPost", "blog_post"].each do |component_name|
        in_the_way({"src/controllers/blog_post_controller.cr" => ""}, "controller", component_name: component_name).to_s
          .should start_with("src/controllers/blog_post_controller.cr exists.")
      end
    end

    it "names the job or model that has the class already" do
      in_the_way({"src/models/pet.cr" => MODEL}, "job").should eq("src/models/pet.cr exists and has the class of that name, so nothing was written. Choose another name.")
      ["model", "scaffold", "api", "auth"].each do |generator_type|
        in_the_way({"src/jobs/pet.cr" => ""}, generator_type).should eq("src/jobs/pet.cr exists and has the class of that name, so nothing was written. Choose another name.")
      end
    end

    context "at the boundary" do
      it "lets every generator write into an application without its files" do
        AmberCLI::MCP::GeneratorGuide::LIST_OF_GUIDES.each { |guide| in_the_way({"src/controllers/other_controller.cr" => ""}, guide.generator_type).should be_nil }
      end

      it "lets a generator repeat that only skips its files" do
        in_the_way({"src/models/pet.cr" => ""}, "model").should be_nil
        in_the_way({"src/jobs/pet.cr" => ""}, "job").should be_nil
        in_the_way({"src/schemas/pet_schema.cr" => ""}, "schema").should be_nil
        in_the_way({"src/channels/pet_channel.cr" => ""}, "channel").should be_nil
      end

      it "lets an API use the model and the schema that have its fields" do
        in_the_way({"src/models/pet.cr" => MODEL, "src/schemas/pet_schema.cr" => SCHEMA}, "api", LIST_OF_MATCHING_FIELDS).should be_nil
        in_the_way({"src/models/pet.cr" => MODEL, "src/schemas/pet_schema.cr" => SCHEMA.sub(/ *content_type.*\n/, "")}, "api", LIST_OF_MATCHING_FIELDS).should be_nil
        in_the_way({"src/controllers/pet_controller.cr" => "", "src/models/pet.cr" => MODEL}, "api", LIST_OF_MATCHING_FIELDS).should be_nil
      end
    end

    context "just past the boundary" do
      {
        "name:string"          => "column name : String?",
        "title:string"         => "column title : String?",
        "body:text:required"   => "column body : String",
        "title:int32:required" => "column title : Int32",
        "price:decimal{10,3}"  => "column price : Grant::Decimal128?, precision: 10, scale: 3",
        "total:money{USD}"     => "column total : Grant::Money?, precision: 18, scale: 4, currency: \"USD\"",
        "owner:reference"      => "belongs_to :owner",
      }.each do |field, line|
        it "names the line `#{line}` the model lacks" do
          ["scaffold", "api"].each do |generator_type|
            in_the_way({"src/models/pet.cr" => MODEL}, generator_type, [field]).should eq(
              "src/models/pet.cr exists and lacks the line `#{line}`, which the other files of the #{generator_type} generator need. " \
              "Nothing was written. Add the line, or choose another name.")
          end
        end
      end

      it "names the line the schema lacks" do
        in_the_way({"src/schemas/pet_schema.cr" => SCHEMA}, "api", ["name:string"]).to_s.should contain("lacks the line `field :name, String`,")
        in_the_way({"src/schemas/pet_schema.cr" => SCHEMA}, "api", ["owner:reference"]).to_s.should contain("lacks the line `field :owner_id, Int64`,")
        in_the_way({"src/schemas/pet_schema.cr" => SCHEMA.sub(/ *field :total_currency.*\n/, "")}, "api", ["total:money"]).to_s
          .should contain("lacks the line `field :total_currency, String`,")
      end

      it "refuses a schema that takes the content type of the other controller" do
        in_the_way({"src/schemas/pet_schema.cr" => SCHEMA}, "scaffold", ["title:string"]).should eq(
          "src/schemas/pet_schema.cr exists and takes application/json, but the scaffold generator needs a schema that " \
          "takes application/x-www-form-urlencoded. Nothing was written. Choose another name.")
        in_the_way({"src/schemas/pet_schema.cr" => SCHEMA.sub("json", "x-www-form-urlencoded")}, "api", ["title:string"]).to_s
          .should contain("takes application/x-www-form-urlencoded, but the api generator needs a schema that takes application/json.")
      end
    end
  end
end
