# Writes src/amber_cli/mcp/reserved_words.cr: the words of Crystal that a
# generator cannot use as a name, and the class names that do not work. Each
# word goes through the real `amber generate` into a copy of a generated
# application, once for every place a generator puts a name in, and a word is
# listed when the generator fails or the application then does not compile. Run
# it from the repository root after a new Amber or Crystal, with one web
# application whose dependencies are installed:
#
#   ruby scripts/probe_reserved_words.rb APPLICATION bin/amber [JOBS]
require "fileutils"
require "json"
require "open3"
require "tmpdir"

# Words that are no keywords for the parser but mean something in a class body.
OTHER_WORDS = %w[allocate finalize initialize previous_def super type]

# Names a class can have: a word above, a letter that generic code uses for a
# type, or a method of a controller, which a variable of the same name hides.
CONTROLLER_METHODS = File.read("src/amber_cli/mcp/amber_names.cr")[/LIST_OF_CONTROLLER_METHODS = .*?\[(.*?)\]/m, 1].split
OTHER_NAMES = ("a".."z").to_a + CONTROLLER_METHODS

# Crystal looks into a method only when something calls it.
USE_OF_A_MODEL = <<~CODE
  thing = Thing.new
  thing.save
  thing.update({"title" => "a"})
  thing.valid?
  thing.reload
  thing.to_json
  thing.to_h
  thing.destroy
  Thing.find(1)
CODE
USE_OF_A_SCHEMA = <<~CODE
  thing_schema = ThingSchema.new({} of String => JSON::Any)
  thing_schema.validate
  thing_schema.to_h
CODE

# What a name is there, the arguments of `amber generate` for a word, and the
# source that uses what was generated, by place.
PLACES = {
  "MODEL_COLUMN" => ["a column of a model", lambda { |word| ["model", "Thing", "#{word}:string"] }, lambda { |word| USE_OF_A_MODEL + "thing.#{word} = thing.#{word}\n" }],
  "SCAFFOLD_COLUMN" => ["a column of a scaffold or an API", lambda { |word| ["scaffold", "Thing", "#{word}:string:required"] }, lambda { |word| USE_OF_A_MODEL + USE_OF_A_SCHEMA + "thing.#{word} = thing.#{word}\n" }],
  "MODEL_REFERENCE" => ["a reference of a model", lambda { |word| ["model", "Thing", "#{word}:reference"] }, lambda { |word| USE_OF_A_MODEL + "thing.#{word}\n" }],
  "SCAFFOLD_REFERENCE" => ["a reference of a scaffold or an API", lambda { |word| ["scaffold", "Thing", "#{word}:reference"] }, lambda { |word| USE_OF_A_MODEL + USE_OF_A_SCHEMA + "thing.#{word}\n" }],
  "SCHEMA_FIELD" => ["a field of a schema", lambda { |word| ["schema", "Thing", "#{word}:string:required"] }, lambda { |word| USE_OF_A_SCHEMA + "thing_schema.#{word}\n" }],
  "ACTION" => ["an action of a controller", lambda { |word| ["controller", "Things", word] }, lambda { |word| %(Amber::Server.configure do\n  routes :web do\n    get "/probe", ThingsController, :#{word}\n  end\nend\n) }],
  "MAILER_ACTION" => ["an action of a mailer", lambda { |word| ["mailer", "Things", "--actions=#{word}"] }, lambda { |_word| "" }],
}

# The generators whose class carries the bare name.
LIST_OF_NAMED_GENERATORS = %w[model scaffold api auth job]
LIST_OF_NAMED_GENERATORS.each do |generator|
  use = generator == "job" ? lambda { |_word| "" } : lambda { |word| USE_OF_A_MODEL.gsub("Thing", word.split("_").map(&:capitalize).join) }
  PLACES["#{generator.upcase}_NAME"] = ["the name of what `amber generate #{generator}` writes", lambda { |word| [generator, word] + (%w[model scaffold api].include?(generator) ? ["title:string"] : []) }, use]
end

application = File.expand_path(ARGV.fetch(0) { abort "usage: ruby scripts/probe_reserved_words.rb APPLICATION AMBER [JOBS]" })
amber = File.expand_path(ARGV.fetch(1))
job_count = Integer(ARGV.fetch(2, "4"))

# A reference needs the model it points at.
def write_referenced_model(copy, name)
  return unless name

  FileUtils.mkdir_p("#{copy}/src/models")
  File.write("#{copy}/src/models/#{name}.cr", <<~CODE)
    class #{name.split("_").map(&:capitalize).join} < Grant::Base
      connection primary
      table referenced_things
      column id : Int64, primary: true
    end
  CODE
end

# Answers the error of the generator or the first one of the compiler, or nil
# when the application compiles.
def error_with(arguments, use, application, amber, copy, cache)
  FileUtils.rm_rf(copy)
  FileUtils.mkdir_p("#{copy}/db")
  (Dir.children(application) - %w[lib bin db]).each { |entry| FileUtils.cp_r("#{application}/#{entry}", copy) }
  FileUtils.ln_s("#{application}/lib", "#{copy}/lib")
  write_referenced_model(copy, arguments.last[/\A(\w+):reference\z/, 1])
  output, status = Open3.capture2e(amber, "generate", *arguments, chdir: copy)
  return "amber generate #{arguments.join(" ")} failed: #{output}" unless status.success?

  created = output.gsub(/\e\[[0-9;]*m/, "").scan(/^\s*Created: (\S+\.cr)$/).flatten
  abort "amber generate #{arguments.join(" ")} created no source:\n#{output}" if created.empty?
  main_file = Dir["#{copy}/src/*.cr"].fetch(0)
  source = "#{copy}/src/reserved_words_probe.cr"
  # The spec of an API does not compile with the pinned Amber, whatever its name.
  created_specs = arguments.first == "api" ? [] : created.grep(/^spec\/.*_spec\.cr$/)
  File.write(source, ([%(require "./#{File.basename(main_file)}")] + created_specs.map { |path| %(require "../#{path}") }).join("\n") + "\n" + use)
  output, status = Open3.capture2e({"CRYSTAL_CACHE_DIR" => cache}, "crystal-alpha", "build", "--no-codegen", "--no-color", source, chdir: copy)
  status.success? ? nil : (output[/^Error: .*/] || output)
end

results = Queue.new
Dir.mktmpdir("reserved-words") do |directory|
  listing = "#{directory}/keywords.cr"
  File.write(listing, %(require "compiler/crystal/syntax"\nputs Crystal::Keyword.values.map(&.to_s.chomp("?").chomp("_question")).uniq.join(' ')\n))
  keywords, errors, status = Open3.capture3("crystal-alpha", "run", listing)
  abort errors unless status.success?

  # An ordinary word has to work everywhere before a failure means anything.
  PLACES.each do |place, (_, arguments, use)|
    error = error_with(arguments.call("title"), use.call("title"), application, amber, "#{directory}/copy0", "#{directory}/cache0")
    abort "#{place} does not compile with an ordinary word:\n#{error}" if error
  end

  jobs = Queue.new
  words = (keywords.split + OTHER_WORDS).uniq
  names = words | OTHER_NAMES
  PLACES.each { |place, (_, arguments, use)| (place.end_with?("_NAME") ? names : words).each { |word| jobs << [place, word, arguments.call(word), use.call(word)] } }
  Array.new(job_count) do |number|
    Thread.new do
      loop do
        place, word, arguments, use = jobs.pop(true)
        results << [place, word, error_with(arguments, use, application, amber, "#{directory}/copy#{number}", "#{directory}/cache#{number}")]
      rescue ThreadError
        break
      end
    end
  end.each(&:join)
end

rows = []
rows << results.pop until results.empty?
File.write(ENV["EVIDENCE"], JSON.pretty_generate(rows.sort_by { |place, word, _| [place, word] })) if ENV["EVIDENCE"]
def written_list(names)
  names.uniq.sort.each_with_object([+"     "]) do |name, lines|
    lines << +"     " if lines.last.size + name.size > 110
    lines.last << " " << name
  end.join("\n")
end

lists = PLACES.map do |place, (description, *)|
  failing = rows.select { |row_place, _, error| row_place == place && error }.map { |_, word, _| word }
  words = failing.empty? ? "" : "(%w[\n#{written_list(failing)}\n    ])"
  "\n    # Cannot be #{description}.\n    LIST_FOR_#{place} = Set(String).new#{words}\n"
end
File.write("src/amber_cli/mcp/reserved_words.cr", <<~CRYSTAL)
  module AmberCLI::MCP
    # The names a generated application does not compile with, written by
    # scripts/probe_reserved_words.rb from generated applications: words of
    # Crystal, and for a class also what a controller defines.
    module ReservedWords
      # Every word that was tried in every place.
      LIST_OF_PROBED_WORDS = Set.new(%w[
  #{written_list(rows.select { |place, _, _| place == "ACTION" }.map { |_, word, _| word })}
      ])

      # What was tried as the name of a class besides those words.
      LIST_OF_OTHER_PROBED_NAMES = Set.new(%w[
  #{written_list(OTHER_NAMES)}
      ])
  #{lists.join.gsub(/^/, "  ").gsub(/^ +$/, "").gsub(/^  /, "")}  end
  end
CRYSTAL
puts "DONE"
