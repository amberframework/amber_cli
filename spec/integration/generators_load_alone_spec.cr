require "../amber_cli_spec"

# Every other spec loads the whole CLI first, which hides a missing require.
describe "The generators that write a shard.lock" do
  %w[game_app native_app web_app_dependency_plan].each do |file_name|
    it "compiles #{file_name}.cr with nothing loaded before it" do
      SpecHelper.within_temp_directory do |temp_dir|
        entry_path = File.join(temp_dir, "entry.cr")
        generator_path = File.expand_path("../../src/amber_cli/generators/#{file_name}", __DIR__)
        relative_path = Path["#{generator_path}.cr"].relative_to(File.realpath(temp_dir))
        # The compiler looks at LockedShard only because this line uses it.
        File.write(entry_path, "require #{relative_path.to_s.inspect}\nputs AmberCLI::LockedShard.new(\"a\", \"b\", \"c\", \"d\").shard_name\n")

        output = IO::Memory.new
        compiler = Process.find_executable("crystal-alpha") || "crystal"
        # The shards are in lib/ of this repository, so the compiler starts there.
        status = Process.run(compiler, ["build", "--no-codegen", "--no-color", entry_path],
          chdir: File.expand_path("../..", __DIR__), output: output, error: output)

        output.to_s.should eq("")
        status.success?.should be_true
      end
    end
  end
end
