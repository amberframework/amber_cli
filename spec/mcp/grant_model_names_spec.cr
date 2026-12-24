require "./spec_helper"
require "../support/models_with_taken_names"
require "../../src/amber_cli/helpers/resolve_crystal_compiler_command"

private alias Names = AmberCLI::MCP::GrantModelNames

private REGENERATE = "crystal-alpha run scripts/write_grant_model_names.cr"

# The answer of the model generator to one *field*.
private def refusal_of(field : String) : String?
  AmberCLI::MCP::GeneratorGuide.for?("model").try(&.problem_with("Post", [field]))
end

# Compiles a model with *declaration* against the Grant of this repository and
# returns whether it compiled, with what the compiler said.
private def compile_model_with(declaration : String, other_model : String = "") : {Bool, String}
  with_mcp_tempdir do |dir|
    program = File.join(dir, "probe.cr")
    File.write(program, <<-CRYSTAL)
      require "grant"

      #{other_model}
      class Probe < Grant::Base
        connection primary
        table probes
        column id : Int64, primary: true
        #{declaration}
        timestamps
      end

      Probe.new.valid?
      CRYSTAL
    output = IO::Memory.new
    status = Process.run(Amber::CLI.crystal_compiler_command, ["build", "--no-codegen", "--no-color", program],
      chdir: File.expand_path("../..", __DIR__), output: output, error: output)
    return {status.success?, output.to_s}
  end
end

describe AmberCLI::MCP::GrantModelNames do
  it "holds what the pinned Grant defines (after a new Grant: #{REGENERATE})" do
    methods_of_a_model = ProbeGrantModelNames.methods_of_a_model
    methods_of_grant = methods_of_a_model.compact_map { |method_name, comes_from_grant| method_name if comes_from_grant }
    (methods_of_grant.to_set - Names::LIST_OF_METHODS).should be_empty
    # What Crystal and its shards add to every object depends on the compiler,
    # so a name of the list has to exist somewhere in a model.
    (Names::LIST_OF_METHODS - methods_of_a_model.map(&.first).to_set).should be_empty

    Names::LIST_OF_VARIABLES.should eq(ProbeGrantModelNames.variables_of_a_model.reject(&.starts_with?('_')).to_set)
    Names::LIST_OF_COLUMN_ACCESSORS.should eq(ProbeGrantModelNames.accessors_of_a_column)
    Names::LIST_OF_REFERENCE_ACCESSORS.should eq(ProbeGrantModelNames.accessors_of_a_reference)
    Names::LIST_OF_CONSTANTS.should eq(ProbeGrantModelNames.constants_of_a_model.to_set)
  end

  # Each group shows a plain model first, then the same call on a model with the
  # refused field.
  describe "what a refused field would do" do
    it "NAME takes the place of a method: attributes stops listing the columns" do
      GrantModelNamesPlain.new.attributes.has_key?("created_at").should be_true
      GrantModelNamesTakenReader.new.attributes.should be_nil
      refusal_of("attributes:string").should eq(%("attributes:string" cannot be a column: every Grant model already defines attributes.))
    end

    it "NAME? takes the place of a method: a loaded record says it is not stored" do
      plain = GrantModelNamesPlain.new
      plain.new_record = false
      plain.persisted?.should be_true
      taken = GrantModelNamesTakenQuestion.new
      taken.new_record = false
      taken.persisted?.should_not be_true
      refusal_of("persisted:bool").should eq(%("persisted:bool" cannot be a column: every Grant model already defines persisted?.))
      refusal_of("valid:bool").should eq(%("valid:bool" cannot be a column: every Grant model already defines valid?.))
    end

    it "NAME! takes the place of a method: not_nil! raises on a model that is there" do
      GrantModelNamesPlain.new.not_nil!.should be_a(GrantModelNamesPlain)
      expect_raises(Exception, /not_nil/) { GrantModelNamesTakenBang.new.not_nil! }
      refusal_of("not_nil:string").should eq(%("not_nil:string" cannot be a column: every Grant model already defines not_nil!.))
      refusal_of("lock:bool").should eq(%("lock:bool" cannot be a column: every Grant model already defines lock!.))
    end

    it "NAME= never stands alone: each such name is refused for its reader or variable too" do
      setters = Names::LIST_OF_METHODS.select(&.ends_with?('=')).map(&.rchop('='))
      setters.should contain("attributes")
      setters.reject { |name| Names::LIST_OF_METHODS.includes?(name) || Names::LIST_OF_VARIABLES.includes?(name) }.should be_empty
    end

    it "a derived name takes the place of a method: the change of the id becomes a foreign key" do
      GrantModelNamesPlain.new.saved_change_to_id.should be_nil
      taken = GrantModelNamesTakenDerivedName.new
      taken.saved_change_to_id = 7_i64
      taken.saved_change_to_id.should eq(7_i64)
      refusal_of("saved_change_to:reference").should eq(
        %("saved_change_to:reference" cannot be a column: every Grant model already defines saved_change_to_id.))
    end

    it "finalize becomes the method Crystal calls when it frees a record" do
      GrantModelNamesPlain.new.responds_to?(:finalize).should be_false
      GrantModelNamesTakenFinalizer.new.responds_to?(:finalize).should be_true
      refusal_of("finalize:string").should eq(%("finalize:string" cannot be a column: Crystal calls the method finalize by itself.))
    end

    it "one field takes the place of what another defines: title_was no longer tells the old title" do
      model = GrantModelNamesTakenTwice.new
      model.title_was = "a column of its own"
      model.title_was.should eq("a column of its own")
      model.title.should be_nil
      AmberCLI::MCP::GeneratorGuide.for?("model").try(&.problem_with("Post", ["title:string", "title_was:string"])).should eq(
        %("title_was:string" cannot stand beside "title:string": both define title_was.))
    end

    it "NAME takes the place of a variable: the model does not compile" do
      compile_model_with("column title : String?").should eq({true, ""})
      is_compiled, message = compile_model_with("column errors : String?")
      is_compiled.should be_false
      message.should contain("instance variable '@errors' of Grant::Base")
      refusal_of("errors:string").should eq(%("errors:string" cannot be a column: every Grant model already has @errors.))
    end

    it "a reference finds a type of Grant before the model: the model does not compile" do
      model = "class ::Type < Grant::Base\nconnection primary\ntable types\ncolumn id : Int64, primary: true\nend\n"
      compile_model_with("belongs_to :kind, class_name: ::Type", model).should eq({true, ""})
      compile_model_with("belongs_to :type", model).first.should be_false
      refusal_of("type:reference").should eq(%("type:reference" cannot be a reference: Type is already a type of Crystal, Amber or Grant, not a model.))
    end
  end

  it "leaves the references free that take the place of nothing" do
    model = GrantModelNamesFreeReferences.new
    model.new_record = false
    model.persisted?.should be_true
    model.persisted_id = 3_i64
    model.transaction_id = 4_i64
    {model.persisted_id, model.transaction_id}.should eq({3_i64, 4_i64})
    refusal_of("persisted:reference").should be_nil
    refusal_of("transaction:reference").should be_nil
  end
end
