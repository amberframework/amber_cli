require "../amber_cli_spec"
require "../../src/amber_cli/commands/generate"

# The scaffold's `_form.ecr` lists validation and save errors. A message can
# repeat what a visitor sent (Amber's 415 text names the request's
# Content-Type), so each field and message must be HTML-escaped. These
# examples cut the error list out of a generated form, compile it with ECR the
# way the app's view is compiled, and render it with markup in every value.
module ScaffoldErrorListEscapingSpec
  MARKUP         = "<b>x</b>"
  ESCAPED_MARKUP = "&lt;b&gt;x&lt;/b&gt;"

  PROBE_SOURCE = <<-CRYSTAL
    require "ecr"
    require "html"

    record FieldError, field : String, message : String?

    class ErrorList
      def initialize(@errors : Array(FieldError), @list_of_save_error_messages : Array(String))
      end

      ECR.def_to_s "error_list.ecr"
    end

    print ErrorList.new(
      [FieldError.new(#{MARKUP.inspect}, #{MARKUP.inspect}), FieldError.new(#{MARKUP.inspect}, nil)],
      [#{MARKUP.inspect}]
    )
    CRYSTAL

  def self.crystal_executable : String
    if compiler = ENV["CRYSTAL"]?
      return compiler
    end
    Process.find_executable("crystal-alpha") || Process.find_executable("crystal") ||
      raise "a Crystal compiler is required to render the generated error list"
  end

  # The part of a generated form from `<% unless @errors` up to the form tag.
  def self.error_list_of(form : String) : String
    form[form.index!("<% unless @errors.empty?")...form.index!("<form ")]
  end

  # Compiles the error list in `directory` and returns what it renders.
  def self.render(error_list : String, directory : String) : String
    File.write(File.join(directory, "error_list.ecr"), error_list)
    probe_path = File.join(directory, "probe_error_list.cr")
    File.write(probe_path, PROBE_SOURCE)
    binary_path = File.join(directory, "probe_error_list")
    build_output = IO::Memory.new
    status = Process.run(crystal_executable, ["build", "--no-debug", probe_path, "-o", binary_path],
      chdir: directory, output: build_output, error: build_output)
    fail "the generated error list did not compile:\n#{build_output}" unless status.success?

    output = IO::Memory.new
    status = Process.run(binary_path, chdir: directory, output: output, error: Process::Redirect::Inherit)
    fail "the generated error list did not render" unless status.success?
    output.to_s
  end
end

describe "the scaffold form's error list" do
  it "escapes each error field and message, and each save error" do
    SpecHelper.within_temp_directory do |temp_dir|
      File.write(".amber.yml", "template: ecr\ndatabase: sqlite\nmodel: grant\n")
      AmberCLI::Commands::GenerateCommand.new("generate").parse_and_execute(["scaffold", "Pet", "name:string"])

      error_list = ScaffoldErrorListEscapingSpec.error_list_of(File.read("src/views/pet/_form.ecr"))
      rendered = ScaffoldErrorListEscapingSpec.render(error_list, temp_dir)

      rendered.should contain("<li>#{ScaffoldErrorListEscapingSpec::ESCAPED_MARKUP}: #{ScaffoldErrorListEscapingSpec::ESCAPED_MARKUP}</li>")
      rendered.should contain("<li>#{ScaffoldErrorListEscapingSpec::ESCAPED_MARKUP}: is invalid</li>")
      rendered.scan("<li>#{ScaffoldErrorListEscapingSpec::ESCAPED_MARKUP}</li>").size.should eq(1)
      rendered.should_not contain(ScaffoldErrorListEscapingSpec::MARKUP)
    end
  end
end
