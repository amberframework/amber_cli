require "../spec_helper"
require "../../../src/amber_lsp/lookup/build_layered_api_index"
require "../../../src/amber_lsp/lookup/lookup_command"
require "../../../src/amber_lsp/rules/fsdd/story_grammar_rule"

private class MainEntryFailureProbe < AmberLSP::Lookup::BuildLayeredAPIIndex
  def message_for(main_entrypoint : String, error : Exception) : String
    main_entry_failure(main_entrypoint, error).message.to_s
  end
end

# A project, a standard library and a stand-in compiler that logs each `docs`
# run. It reports every class the entry files declare and fails on a file that
# contains BROKEN.
class IndexBuildFixture
  getter project_root : String
  getter cache_root : String
  getter compiler_path : String

  def initialize(@root : String, docs_seconds : Float64 = 0.2)
    @project_root = File.join(@root, "project")
    @cache_root = File.join(@root, "cache")
    @compiler_path = File.join(@root, "compiler")
    @run_log = File.join(@root, "runs.log")
    @standard_library_root = File.join(@root, "crystal", "src")
    Dir.mkdir_p(@standard_library_root)
    File.write(standard_library_entry, "class StandardGrandparent\nend\nclass StandardParent < StandardGrandparent\nend\nclass StandardType < StandardParent\nend\n")
    make_project(@project_root)
    File.write(@compiler_path, <<-SH)
      #!/bin/bash
      case "$1" in
        --version) printf 'Crystal 1.0.0-fixture\\nLLVM: 0.0.0\\n'; exit 0 ;;
        env) echo "lib:#{@standard_library_root}"; exit 0 ;;
      esac
      entries=()
      for argument in "$@"; do case "$argument" in *.cr) entries+=("$argument") ;; esac; done
      echo "start ${entries[*]}" >> #{@run_log}
      sleep #{docs_seconds}
      types=""
      failed=""
      for entry in "${entries[@]}"; do
        if grep -q BROKEN "$entry"; then failed="$entry"; fi
        while read -r name _ parent; do
          ancestors=""
          if [ -n "$parent" ]; then ancestors="{\\"kind\\":\\"class\\",\\"name\\":\\"$parent\\",\\"full_name\\":\\"$parent\\"}"; fi
          types="$types,{\\"kind\\":\\"class\\",\\"name\\":\\"$name\\",\\"full_name\\":\\"$name\\",\\"ancestors\\":[$ancestors],\\"locations\\":[{\\"filename\\":\\"$entry\\",\\"line_number\\":1}]}"
        done < <(sed -n 's/^class //p' "$entry")
      done
      echo "end ${entries[*]}" >> #{@run_log}
      if [ -n "$failed" ]; then echo "Error: $failed is broken" >&2; exit 1; fi
      echo "{\\"repository_name\\":\\"fixture\\",\\"program\\":{\\"kind\\":\\"module\\",\\"name\\":\\"Top\\",\\"full_name\\":\\"Top\\",\\"types\\":[${types#,}]}}"
      SH
    File.chmod(@compiler_path, 0o755)
  end

  def make_project(project_root : String) : Nil
    Dir.mkdir_p(File.join(project_root, "src"))
    File.write(File.join(project_root, "shard.yml"), "name: fixture\nversion: 1.0.0\n")
    write_source("class FirstType\nend\n", project_root)
  end

  def write_source(content : String, project_root : String = @project_root, name : String = "fixture.cr") : Nil
    File.write(File.join(project_root, "src", name), content)
  end

  def standard_library_entry : String
    File.join(@standard_library_root, "docs_main.cr")
  end

  def build(project_root : String = @project_root, longest_wait : Time::Span = 30.seconds) : Array(AmberLSP::Lookup::CachedAPIIndexLayer)
    AmberLSP::Lookup::BuildLayeredAPIIndex.new(
      project_root,
      @cache_root,
      compiler_command: @compiler_path,
      longest_build_wait: longest_wait,
    ).perform
  end

  # The exit code and JSON answer of `amber-lsp lookup QUERY --json`.
  def look_up(query : String) : Tuple(Int32, JSON::Any)
    stdout = IO::Memory.new
    stderr = IO::Memory.new
    exit_code = AmberLSP::Lookup::RunLookupCommand.new(
      [query, "--root", @project_root, "--json"],
      @cache_root,
      @compiler_path,
      stdout,
      stderr,
    ).perform
    raise stderr.to_s if stdout.empty?

    {exit_code, JSON.parse(stdout.to_s)}
  end

  def build_concurrently(list_of_project_roots : Array(String)) : Array(Array(AmberLSP::Lookup::CachedAPIIndexLayer))
    results = Channel(Array(AmberLSP::Lookup::CachedAPIIndexLayer) | Exception).new
    list_of_project_roots.each do |project_root|
      spawn do
        results.send(build(project_root))
      rescue ex
        results.send(ex)
      end
    end
    list_of_project_roots.map do
      result = results.receive
      raise result if result.is_a?(Exception)
      result
    end
  end

  # The entry files of each docs run so far, without the standard library's.
  def project_runs : Array(String)
    runs.reject(&.includes?("docs_main.cr"))
  end

  def standard_library_runs : Array(String)
    runs.select(&.includes?("docs_main.cr"))
  end

  def wait_for_project_run(count : UInt32) : Nil
    started_at = Time.instant
    until project_runs.size >= count
      raise "docs run #{count} did not start" if started_at.elapsed > 20.seconds
      sleep 10.milliseconds
    end
  end

  private def runs : Array(String)
    return [] of String unless File.file?(@run_log)

    File.read_lines(@run_log).select(&.starts_with?("start ")).map(&.lchop("start "))
  end
end

private def with_index_build_fixture(docs_seconds : Float64 = 0.2, &)
  with_tempdir do |root|
    yield IndexBuildFixture.new(File.realpath(root), docs_seconds)
  end
end

private def layer_of(list_of_layers : Array(AmberLSP::Lookup::CachedAPIIndexLayer), kind : String) : AmberLSP::Lookup::CachedAPIIndexLayer
  list_of_layers.find { |layer| layer.layer_kind == kind } || raise "Expected a #{kind} layer"
end

private def type_names(cached_layer : AmberLSP::Lookup::CachedAPIIndexLayer) : Array(String)
  cached_layer.layer.try(&.list_of_types.map(&.name)) || [] of String
end

# Holds the lock the project layer uses from another process, and reports
# through *output* once it has it.
private def hold_project_lock(fixture : IndexBuildFixture) : Process
  identity = ["project", "fixture", fixture.project_root].join('\0')
  lock_path = File.join(fixture.cache_root, "locks", "#{Digest::SHA256.hexdigest(identity)}.lock")
  Dir.mkdir_p(File.dirname(lock_path))
  holder = Process.new(
    "perl",
    ["-e", %(use Fcntl ":flock"; open(F, ">>", $ARGV[0]) or die; flock(F, LOCK_EX) or die; $| = 1; print "held\\n"; sleep 60), lock_path],
    output: Process::Redirect::Pipe,
  )
  holder.output.gets.should eq("held")
  holder
end

describe AmberLSP::Lookup::BuildLayeredAPIIndex do
  describe "#initialize" do
    context "at the boundary: a wait of zero" do
      it "accepts it" do
        AmberLSP::Lookup::BuildLayeredAPIIndex.new("project", "cache", longest_build_wait: 0.seconds).should be_a(AmberLSP::Lookup::BuildLayeredAPIIndex)
      end
    end

    context "just past the boundary: a wait below zero" do
      it "raises ArgumentError before it reads anything" do
        expect_raises(ArgumentError, "The longest wait must not be negative, got -00:00:00.000000001") do
          AmberLSP::Lookup::BuildLayeredAPIIndex.new("project", "cache", longest_build_wait: -1.nanosecond)
        end
      end
    end
  end

  describe "#perform" do
    it "builds each layer once for concurrent lookups in one checkout" do
      with_index_build_fixture do |fixture|
        results = fixture.build_concurrently(Array.new(6, fixture.project_root))

        fixture.project_runs.should eq(["src/fixture.cr"])
        fixture.standard_library_runs.size.should eq(1)
        results.each do |layers|
          layers.map(&.freshness).should eq(["fresh", "fresh"])
          type_names(layer_of(layers, "project")).should eq(["FirstType"])
          type_names(layer_of(layers, "stdlib")).should eq(["StandardGrandparent", "StandardParent", "StandardType"])
        end
      end
    end

    it "builds the standard library once for concurrent lookups in different checkouts" do
      with_index_build_fixture do |fixture|
        second_root = "#{fixture.project_root}_2"
        fixture.make_project(second_root)
        fixture.build_concurrently([fixture.project_root, second_root])

        fixture.project_runs.size.should eq(2)
        fixture.standard_library_runs.size.should eq(1)
      end
    end

    it "rebuilds only the project layer, once, after a source file changes" do
      with_index_build_fixture do |fixture|
        fixture.build
        fixture.write_source("class ChangedType\nend\n")
        results = fixture.build_concurrently(Array.new(4, fixture.project_root))

        fixture.project_runs.size.should eq(2)
        fixture.standard_library_runs.size.should eq(1)
        results.each do |layers|
          layer_of(layers, "project").freshness.should eq("fresh")
          type_names(layer_of(layers, "project")).should eq(["ChangedType"])
        end
      end
    end

    it "answers waiting lookups for the sources as they are when their turn comes" do
      with_index_build_fixture(docs_seconds: 0.6) do |fixture|
        results = Channel(Array(AmberLSP::Lookup::CachedAPIIndexLayer)).new
        spawn { results.send(fixture.build) }
        fixture.wait_for_project_run(1_u32)
        spawn { results.send(fixture.build) }
        sleep 100.milliseconds
        fixture.write_source("class ChangedType\nend\n")
        builder, waiter = results.receive, results.receive

        [builder, waiter].map { |layers| layer_of(layers, "project").freshness }.sort.should eq(["fresh", "stale"])
        fresh = [builder, waiter].find! { |layers| layer_of(layers, "project").freshness == "fresh" }
        type_names(layer_of(fresh, "project")).should eq(["ChangedType"])
        fixture.project_runs.size.should eq(2)
      end
    end

    it "leaves a build that overlapped an edit out of the cache, for either version" do
      with_index_build_fixture(docs_seconds: 0.4) do |fixture|
        original = "class FirstType\nend\n"
        result = Channel(Array(AmberLSP::Lookup::CachedAPIIndexLayer)).new
        fixture.write_source("class BROKEN\nend\n")
        spawn { result.send(fixture.build) }
        fixture.wait_for_project_run(1_u32)
        fixture.write_source(original)
        overlapped = layer_of(result.receive, "project")

        overlapped.freshness.should_not eq("fresh")
        layer_of(fixture.build, "project").freshness.should eq("fresh")
        type_names(layer_of(fixture.build, "project")).should eq(["FirstType"])
        fixture.project_runs.size.should eq(2)
        fixture.write_source("class BROKEN\nend\n")
        layer_of(fixture.build, "project").freshness.should eq("stale")
        fixture.project_runs.size.should eq(3)
      end
    end

    it "shares one failed standard library build, and reports why" do
      with_index_build_fixture do |fixture|
        File.write(fixture.standard_library_entry, "BROKEN\n")
        results = fixture.build_concurrently(Array.new(3, fixture.project_root)) << fixture.build

        fixture.standard_library_runs.size.should eq(1)
        results.each do |layers|
          layer_of(layers, "stdlib").freshness.should eq("unavailable")
          layer_of(layers, "stdlib").failure_reason.to_s.should contain("is broken")
        end
      end
    end

    it "indexes a file added while a lookup waited, and leaves out one deleted meanwhile" do
      with_index_build_fixture(docs_seconds: 0.6) do |fixture|
        fixture.write_source("class RemovedType\nend\n", name: "removed.cr")
        results = Channel(Array(AmberLSP::Lookup::CachedAPIIndexLayer)).new
        spawn { results.send(fixture.build) }
        fixture.wait_for_project_run(1_u32)
        spawn { results.send(fixture.build) }
        sleep 100.milliseconds
        fixture.write_source("class AddedType\nend\n", name: "added.cr")
        File.delete(File.join(fixture.project_root, "src", "removed.cr"))
        list_of_project_layers = [results.receive, results.receive].map { |layers| layer_of(layers, "project") }

        list_of_project_layers.map(&.freshness).sort.should eq(["fresh", "stale"])
        type_names(list_of_project_layers.find! { |layer| layer.freshness == "fresh" }).sort.should eq(["AddedType", "FirstType"])
        fixture.project_runs.should eq(["src/fixture.cr src/removed.cr", "src/fixture.cr src/added.cr"])
        type_names(layer_of(fixture.build, "project")).sort.should eq(["AddedType", "FirstType"])
        fixture.project_runs.size.should eq(2)
      end
    end

    it "shares one failed standard library build between checkouts" do
      with_index_build_fixture do |fixture|
        second_root = "#{fixture.project_root}_2"
        fixture.make_project(second_root)
        File.write(fixture.standard_library_entry, "BROKEN\n")
        results = fixture.build_concurrently([fixture.project_root, second_root])

        fixture.standard_library_runs.size.should eq(1)
        results.each { |layers| layer_of(layers, "stdlib").failure_reason.to_s.should contain("is broken") }
      end
    end

    it "returns the older layer, or none, when another process builds past the longest wait" do
      with_index_build_fixture do |fixture|
        holder = hold_project_lock(fixture)
        begin
          without_older = layer_of(fixture.build(longest_wait: 0.seconds), "project")
          without_older.freshness.should eq("unavailable")
          without_older.failure_reason.to_s.should contain("still building the fixture index after 0.0 seconds")
          holder.terminate
          holder.wait
          layer_of(fixture.build(longest_wait: 0.seconds), "project").freshness.should eq("fresh")

          fixture.write_source("class ChangedType\nend\n")
          holder = hold_project_lock(fixture)
          with_older = layer_of(fixture.build(longest_wait: 200.milliseconds), "project")
          with_older.freshness.should eq("stale")
          with_older.failure_reason.to_s.should contain("index after 0.2 seconds")
          type_names(with_older).should eq(["FirstType"])
          fixture.project_runs.size.should eq(1)
        ensure
          holder.terminate unless holder.terminated?
          holder.wait
        end
      end
    end

    it "builds as soon as a killed holder's lock is released" do
      with_index_build_fixture do |fixture|
        holder = hold_project_lock(fixture)
        result = Channel(Array(AmberLSP::Lookup::CachedAPIIndexLayer)).new
        spawn { result.send(fixture.build) }
        sleep 200.milliseconds
        fixture.project_runs.should be_empty
        holder.signal(Signal::KILL)
        holder.wait

        layer_of(result.receive, "project").freshness.should eq("fresh")
        fixture.project_runs.size.should eq(1)
      end
    end

    it "builds again when the cached pointer file is damaged" do
      with_index_build_fixture do |fixture|
        fixture.build
        fixture.write_source("class ChangedType\nend\n")
        Dir.glob(File.join(fixture.cache_root, "projects", "**", "latest.json")).each { |path| File.write(path, "{") }

        type_names(layer_of(fixture.build, "project")).should eq(["ChangedType"])
      end
    end

    it "stops after the main entry when that entry is what failed" do
      with_index_build_fixture(docs_seconds: 0.0) do |fixture|
        %w[a b c d].each { |name| fixture.write_source("class Type#{name.upcase}\nend\n", name: "#{name}.cr") }
        fixture.write_source("class BROKEN\nend\n")
        project_layer = layer_of(fixture.build, "project")

        project_layer.failure_reason.to_s.should start_with("Main docs entry src/fixture.cr failed")
        fixture.project_runs.should eq(["src/fixture.cr src/a.cr src/b.cr src/c.cr src/d.cr", "src/fixture.cr"])
      end
    end

    it "runs a single failing entry once" do
      with_index_build_fixture(docs_seconds: 0.0) do |fixture|
        fixture.write_source("class BROKEN\nend\n")

        layer_of(fixture.build, "project").failure_reason.to_s.should start_with("Main docs entry src/fixture.cr failed")
        fixture.project_runs.should eq(["src/fixture.cr"])
      end
    end

    it "keeps every other entry's types when one entry fails" do
      with_index_build_fixture(docs_seconds: 0.0) do |fixture|
        names = ("a".."h").to_a
        names.each { |name| fixture.write_source("class Type#{name.upcase}\nend\n", name: "#{name}.cr") }
        fixture.write_source("class BROKEN\nend\n", name: "c.cr")
        project_layer = layer_of(fixture.build, "project")

        project_layer.freshness.should eq("fresh")
        type_names(project_layer).sort.should eq(["FirstType"] + (names - ["c"]).map { |name| "Type#{name.upcase}" })
        failures = project_layer.layer.try(&.list_of_entry_failures) || raise "Expected a project API layer"
        failures.map(&.entry_path).should eq(["src/c.cr"])
        fixture.project_runs.size.should eq(10)
      end
    end

    it "gives each entry its own failure when every other entry fails" do
      with_index_build_fixture(docs_seconds: 0.0) do |fixture|
        %w[a b c].each { |name| fixture.write_source("class BROKEN\nend\n", name: "#{name}.cr") }
        project_layer = layer_of(fixture.build, "project")

        type_names(project_layer).should eq(["FirstType"])
        failures = project_layer.layer.try(&.list_of_entry_failures) || raise "Expected a project API layer"
        failures.map(&.entry_path).should eq(["src/a.cr", "src/b.cr", "src/c.cr"])
      end
    end
  end

  describe "#perform_for" do
    it "answers a standard library type after a project edit without a project build" do
      with_index_build_fixture(docs_seconds: 0.0) do |fixture|
        fixture.build
        fixture.write_source("class ChangedType\nend\n")
        exit_code, answer = fixture.look_up("StandardType")

        exit_code.should eq(0)
        answer["freshness"].should eq("fresh")
        answer["layers"].as_a.map(&.["layer_kind"].as_s).should eq(["stdlib"])
        fixture.project_runs.size.should eq(1)
        fixture.standard_library_runs.size.should eq(1)
      end
    end

    it "keeps the project layer in the answer when it is already current" do
      with_index_build_fixture(docs_seconds: 0.0) do |fixture|
        fixture.build
        _, answer = fixture.look_up("StandardType")

        answer["layers"].as_a.map(&.["layer_kind"].as_s).should eq(["project", "stdlib"])
        fixture.project_runs.size.should eq(1)
      end
    end

    {
      "reopens the type"                      => "class StandardType\nend\n",
      "reopens it inside another namespace"   => "module Other\n  class ::StandardType\n  end\nend\n",
      "reopens a type it inherits from"       => "class StandardParent\nend\n",
      "reopens its parent's parent"           => "class StandardGrandparent\nend\n",
      "adds a method from outside the type"   => "def StandardType.extra\nend\n",
      "adds a method to a type a macro names" => "macro add(name)\n  def {{name.id}}.extra\n  end\nend\nadd StandardType\n",
      "declares a type named by a macro"      => "macro reopen(name)\n  class {{name.id}}\n  end\nend\nreopen StandardType\n",
      "declares a type named inside a macro"  => "{% for name in %w[Type] %}\nclass Standard{{name.id}}\nend\n{% end %}\n",
    }.each do |change, source|
      it "builds the project layer when the project #{change}" do
        with_index_build_fixture(docs_seconds: 0.0) do |fixture|
          fixture.build
          fixture.write_source(source)
          _, answer = fixture.look_up("StandardType")

          answer["layers"].as_a.map(&.["layer_kind"].as_s).should eq(["project", "stdlib"])
          fixture.project_runs.size.should eq(2)
        end
      end
    end

    it "builds the project layer for its own types, unknown methods and bare method names" do
      with_index_build_fixture(docs_seconds: 0.0) do |fixture|
        {"ChangedType" => 0, "StandardType#missing" => 4, "missing" => 4}.each_with_index do |(query, expected_exit_code), index|
          fixture.write_source("class ChangedType\nend\n# edit #{index}\n")
          exit_code, _ = fixture.look_up(query)

          exit_code.should eq(expected_exit_code)
          fixture.project_runs.size.should eq(index + 1)
        end
      end
    end

    context "at the boundary: remembered project failure when a standard library type is queried" do
      it "answers a standard library type as fresh without the project layer and with no docs run" do
        with_index_build_fixture(docs_seconds: 0.0) do |fixture|
          fixture.write_source("class BROKEN\nend\n")
          layer_of(fixture.build, "project").freshness.should eq("unavailable")
          fixture.project_runs.size.should eq(1)

          exit_code, answer = fixture.look_up("StandardType")

          exit_code.should eq(0)
          answer["freshness"].should eq("fresh")
          answer["layers"].as_a.map(&.["layer_kind"].as_s).should eq(["stdlib"])
          fixture.project_runs.size.should eq(1)
          fixture.standard_library_runs.size.should eq(1)
        end
      end

      it "answers a standard library type as fresh even when an older project cache exists" do
        with_index_build_fixture(docs_seconds: 0.0) do |fixture|
          fixture.build
          fixture.write_source("class BROKEN\nend\n")
          layer_of(fixture.build, "project").freshness.should eq("stale")
          fixture.project_runs.size.should eq(2)

          exit_code, answer = fixture.look_up("StandardType")

          exit_code.should eq(0)
          answer["freshness"].should eq("fresh")
          answer["layers"].as_a.map(&.["layer_kind"].as_s).should eq(["stdlib"])
          fixture.project_runs.size.should eq(2)
          fixture.standard_library_runs.size.should eq(1)
        end
      end
    end

    context "just past the boundary: remembered project failure when a project type is queried" do
      it "still reports the remembered project failure for a project query with no new docs run" do
        with_index_build_fixture(docs_seconds: 0.0) do |fixture|
          fixture.write_source("class BROKEN\nend\n")
          layer_of(fixture.build, "project").freshness.should eq("unavailable")
          fixture.project_runs.size.should eq(1)

          exit_code, answer = fixture.look_up("FirstType")

          exit_code.should eq(4)
          answer["freshness"].should_not eq("fresh")
          answer["freshness"].should eq("unavailable")
          answer["layers"].as_a.map(&.["layer_kind"].as_s).should eq(["project", "stdlib"])
          project_layer = answer["layers"].as_a.find! { |layer| layer["layer_kind"].as_s == "project" }
          project_layer["failure_reason"].as_s.should contain("is broken")
          fixture.project_runs.size.should eq(1)
        end
      end

      it "still reports the remembered stale failure for a project query when an older cache exists" do
        with_index_build_fixture(docs_seconds: 0.0) do |fixture|
          fixture.build
          fixture.write_source("class BROKEN\nend\n")
          layer_of(fixture.build, "project").freshness.should eq("stale")
          fixture.project_runs.size.should eq(2)

          exit_code, answer = fixture.look_up("FirstType")

          exit_code.should eq(0)
          answer["freshness"].should_not eq("fresh")
          answer["freshness"].should eq("stale")
          answer["layers"].as_a.map(&.["layer_kind"].as_s).should eq(["project", "stdlib"])
          project_layer = answer["layers"].as_a.find! { |layer| layer["layer_kind"].as_s == "project" }
          project_layer["failure_reason"].as_s.should contain("is broken")
          fixture.project_runs.size.should eq(2)
        end
      end
    end
  end

  describe "main entry failure fallback" do
    it "falls back to the entry failure text when the error has no message" do
      with_tempdir do |root|
        probe = MainEntryFailureProbe.new(root, File.join(root, "cache"))
        probe.message_for("src/app.cr", Exception.new(nil)).should eq(
          "Main docs entry src/app.cr failed: crystal-alpha docs failed for src/app.cr"
        )
        probe.message_for("src/app.cr", Exception.new("syntax error")).should eq(
          "Main docs entry src/app.cr failed: syntax error"
        )
      end
    end
  end

  describe "lookup doc comments" do
    it "produces no fsdd/story-grammar warnings on build_layered_api_index.cr, index_cache.cr, and list_project_source_paths.cr" do
      rule = AmberLSP::Rules::FSDD::StoryGrammarRule.new
      [
        "src/amber_lsp/lookup/build_layered_api_index.cr",
        "src/amber_lsp/lookup/index_cache.cr",
        "src/amber_lsp/lookup/list_project_source_paths.cr",
      ].each do |relative_path|
        rule.check(relative_path, File.read(relative_path)).should be_empty
      end
    end

    it "starts ListProjectSourcePaths's class doc comment with a verb" do
      list_of_lines = File.read_lines("src/amber_lsp/lookup/list_project_source_paths.cr")
      class_line_index = list_of_lines.index { |line| line.strip == "class ListProjectSourcePaths" } || raise "Expected class ListProjectSourcePaths"
      list_of_lines[class_line_index - 1].strip.should start_with("# Lists ")
    end
  end
end

private def api_type(
  name : String,
  ancestors : Array(String) = [] of String,
  included : Array(String) = [] of String,
  extended : Array(String) = [] of String,
) : AmberLSP::Lookup::APIIndexType
  AmberLSP::Lookup::APIIndexType.new(
    name, "class", false, ancestors, included, extended, "src/library.cr", 1, "library",
    [] of AmberLSP::Lookup::APIIndexMethod, [] of AmberLSP::Lookup::APIIndexMethod, [] of AmberLSP::Lookup::APIIndexMethod,
  )
end

private def api_layer(*types : AmberLSP::Lookup::APIIndexType) : AmberLSP::Lookup::APIIndexLayer
  AmberLSP::Lookup::APIIndexLayer.new("library", "library", "key", ".", [] of String, types.to_a, [] of AmberLSP::Lookup::APIIndexEntryFailure)
end

private def needs_project_layer?(
  query : String,
  list_of_layers : Array(AmberLSP::Lookup::APIIndexLayer),
  source : String = "class Unrelated\nend\n",
) : Bool
  with_tempdir do |root|
    Dir.mkdir_p(File.join(root, "src"))
    File.write(File.join(root, "src", "app.cr"), source)
    return AmberLSP::Lookup::DetermineWhetherQueryNeedsProjectLayer.new(query, list_of_layers, root).perform
  end
  raise "with_tempdir did not yield"
end

describe AmberLSP::Lookup::DetermineWhetherQueryNeedsProjectLayer do
  describe "#perform" do
    # Child is in one layer and its parent in another; only the parent names its modules.
    list_of_layers = [
      api_layer(api_type("Shard::Child", ancestors: ["Parent(Int32)"])),
      api_layer(
        api_type("Parent(T)", ancestors: ["Grandparent"], included: ["Included(T)"], extended: ["Extended"]),
        api_type("Grandparent"),
        api_type("Included(T)", included: ["Nested"]),
        api_type("Extended"),
        api_type("Nested"),
      ),
    ]

    it "returns false when the project declares nothing the answer depends on" do
      needs_project_layer?("Shard::Child", list_of_layers).should be_false
    end

    %w[Child Parent Grandparent Included Extended Nested].each do |name|
      it "returns true when the project reopens #{name}, which the answer depends on" do
        needs_project_layer?("Shard::Child", list_of_layers, "module #{name}\nend\n").should be_true
      end
    end

    it "ends when types name each other" do
      list_of_cyclic_layers = [api_layer(api_type("First", ancestors: ["Second"]), api_type("Second", ancestors: ["First"]))]
      needs_project_layer?("First", list_of_cyclic_layers).should be_false
    end

    context "at the boundary: nothing to answer from" do
      it "returns true for an empty query, a blank query and no other layers" do
        needs_project_layer?("", list_of_layers).should be_true
        needs_project_layer?("   ", list_of_layers).should be_true
        needs_project_layer?("Shard::Child", [] of AmberLSP::Lookup::APIIndexLayer).should be_true
      end
    end
  end
end

describe AmberLSP::Lookup::ListProjectSourcePaths do
  describe "#perform" do
    it "lists the Crystal files under src and config, sorted, and nothing else" do
      with_tempdir do |root|
        %w[src/b/c.cr src/a.cr config/app.cr lib/shard/src/shard.cr spec/a_spec.cr src/a.txt].each do |name|
          Dir.mkdir_p(File.dirname(File.join(root, name)))
          File.write(File.join(root, name), "")
        end
        AmberLSP::Lookup::ListProjectSourcePaths.new(root).perform.should eq(%w[config/app.cr src/a.cr src/b/c.cr].map { |name| File.join(root, name) })
      end
    end

    it "returns an empty list for a project with neither folder" do
      with_tempdir { |root| AmberLSP::Lookup::ListProjectSourcePaths.new(root).perform.should be_empty }
    end
  end
end

describe AmberLSP::Lookup::LockAPIIndexBuild do
  describe "#initialize" do
    context "just past the boundary: a wait below zero" do
      it "raises ArgumentError" do
        expect_raises(ArgumentError, "The longest wait must not be negative, got -00:00:00.000000001") do
          AmberLSP::Lookup::LockAPIIndexBuild.new("cache", ["layer"], -1.nanosecond)
        end
      end
    end
  end

  describe "#perform" do
    context "at the boundary: a wait of zero" do
      it "takes a free lock" do
        with_tempdir do |root|
          ran = false
          AmberLSP::Lookup::LockAPIIndexBuild.new(root, ["layer"], 0.seconds).perform { ran = true }.should be_true
          ran.should be_true
        end
      end
    end

    it "raises at once, without yielding, when the lock file cannot be used" do
      with_tempdir do |root|
        lock_path = File.join(root, "locks", "#{Digest::SHA256.hexdigest("layer")}.lock")
        Dir.mkdir_p(lock_path)
        ran = false
        expect_raises(IO::Error, "Error opening file") { AmberLSP::Lookup::LockAPIIndexBuild.new(root, ["layer"]).perform { ran = true } }
        ran.should be_false
      end
    end
  end
end
