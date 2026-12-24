# Writes src/amber_cli/mcp/reserved_words.cr: the names a generated application
# does not compile with, by the place a generator puts them in. Run it from the
# repository root after a new Amber, a new Crystal or a change of a generator
# template, with new applications whose dependencies are installed, the web
# application first:
#
#   ruby scripts/probe_reserved_words.rb bin/amber WEB_APPLICATION [NATIVE_APPLICATION GAME ...]
#
# Nobody chooses the candidates. They are every identifier of the generators'
# source and of what they write, every method, macro and constant of the
# generated classes and of what these inherit, every file and class of a new
# application, Crystal's keywords, the letters, and scripts/ordinary_words.txt.
# From an identifier such as `list_of_things` in the source written for `thing`,
# the name that would collide with it is worked out too.
#
# Each candidate goes through the real `amber generate`, many into one copy of
# the application, which is then compiled. When it does not compile, the
# candidates in whose files the error stands are taken out and the rest is
# compiled again, until everything left compiles. Each one taken out is then
# tried alone, and only a name that fails alone is listed.
#
# JOBS (8) is the number of compilers at once. EVIDENCE (tmp/reserved_words.jsonl)
# keeps a line for every result; a second run goes on from there.
require "fileutils"
require "json"
require "open3"
require "set"
require "tmpdir"

AMBER, *APPLICATIONS = ARGV.map { |path| File.expand_path(path) }
abort "usage: ruby scripts/probe_reserved_words.rb AMBER WEB_APPLICATION [APPLICATION ...]" if APPLICATIONS.empty?
WEB_APPLICATION = APPLICATIONS.first
JOB_COUNT = Integer(ENV.fetch("JOBS", "8"))
EVIDENCE = File.expand_path(ENV.fetch("EVIDENCE", "tmp/reserved_words.jsonl"))
LIST_OF_GENERATOR_SOURCES = ["src/amber_cli/commands/generate.cr"] + Dir["src/amber_cli/generators/*.cr"]
# Written once for the whole application, so a second generator skips it.
SHARED_FILE = "spec/support/csrf_helpers.cr"

def class_name_of(name)
  name.split("_").map(&:capitalize).join
end

def underscored(identifier)
  identifier.gsub(/([A-Z]+)([A-Z][a-z])/, '\1_\2').gsub(/([a-z\d])([A-Z])/, '\1_\2').downcase
end

# Crystal looks into a method only when something calls it.
def use_of_a_model(class_name)
  <<~CODE
    #{class_name}.new.tap do |thing|
      thing.save
      thing.update({"title" => "a"})
      thing.valid?
      thing.reload
      thing.to_json
      thing.to_h
      thing.destroy
      #{class_name}.find(1)
      %s
    end
  CODE
end

def use_of_a_schema(class_name)
  <<~CODE
    #{class_name}Schema.new({} of String => JSON::Any).tap do |thing_schema|
      thing_schema.validate
      thing_schema.to_h
      %s
    end
  CODE
end

def use_of_a_route(declaration)
  "Amber::Server.configure do\n  routes :web do\n    #{declaration}\n  end\nend\n"
end

# A place a generator puts a name in: what a name is there, the arguments of
# `amber generate`, and the source that uses what was written. A candidate that
# is not the name of the component gets a component of its own, `host`.
Place = Struct.new(:key, :description, :list_of_candidates, :batch_size, :arguments, :use)

# The evidence, a line for each finished candidate.
class Evidence
  attr_reader :list_of_rows

  def initialize(path)
    @path = path
    @lock = Mutex.new
    @list_of_rows = File.file?(path) ? File.readlines(path).map { |line| JSON.parse(line) } : []
    FileUtils.mkdir_p(File.dirname(path))
  end

  def add(place, name, error)
    @lock.synchronize do
      @list_of_rows << [place.key, name, error]
      File.write(@path, "#{JSON.generate(@list_of_rows.last)}\n", mode: "a")
    end
  end

  def names_done(place)
    list_of_rows.select { |key, _, _| key == place.key }.map { |_, name, _| name }
  end
end

# One copy of the web application, in which a list of candidates is generated
# and compiled.
class Workshop
  # What became of a list of candidates: whether it compiled, the error, and the
  # candidates that have to be tried alone.
  Outcome = Struct.new(:error, :list_of_suspects)

  def initialize(folder)
    @folder = folder
    @cache = "#{folder}-cache"
  end

  def try(place, list_of_names)
    start_over
    @name_by_file = {}
    list_of_suspects = []
    list_of_errors = []
    list_of_names.each_with_index do |name, index|
      host = "Thing#{(index / 26 + 97).chr}#{(index % 26 + 97).chr}"
      error = generate(place, name, host, index)
      next unless error

      list_of_errors << error
      list_of_suspects << name
    end
    return Outcome.new(list_of_errors.first, list_of_suspects) if list_of_errors.any?

    error = compile
    Outcome.new(error, error ? suspects_in(error) : [])
  end

  private

  def start_over
    FileUtils.rm_rf(@folder)
    FileUtils.mkdir_p("#{@folder}/db")
    (Dir.children(WEB_APPLICATION) - %w[lib bin db]).each { |entry| FileUtils.cp_r("#{WEB_APPLICATION}/#{entry}", @folder) }
    FileUtils.ln_s("#{WEB_APPLICATION}/lib", "#{@folder}/lib")
    @main_file = Dir["#{@folder}/src/*.cr"].fetch(0)
    File.write("#{@folder}/src/probe.cr", %(require "./#{File.basename(@main_file)}"\n))
  end

  def generate(place, name, host, index)
    arguments = place.arguments.call(name, host)
    write_referenced_model(name) if arguments.last == "#{name}:reference"
    output, status = Open3.capture2e(AMBER, "generate", *arguments, chdir: @folder)
    output = output.gsub(/\e\[[0-9;]*m/, "")
    return "amber generate #{arguments.join(" ")} failed: #{output}" unless status.success?

    list_of_skipped_files = output.scan(/^\s*Skipped \(exists\): (\S+)/).flatten - [SHARED_FILE]
    return "amber generate #{arguments.join(" ")} skipped #{list_of_skipped_files.join(", ")}" if list_of_skipped_files.any?

    list_of_files = output.scan(/^\s*Created: (\S+)$/).flatten
    list_of_files = give_controllers_their_own_names(list_of_files, index) if place.key == "AUTH_NAME"
    # The spec of an API does not compile with the pinned Amber, whatever its name.
    list_of_specs = arguments.first == "api" ? [] : list_of_files.grep(/^spec\/.*_spec\.cr$/)
    use_file = "src/probe_use_#{index}.cr"
    use = list_of_specs.map { |path| %(require "../#{path}"\n) }.join + place.use.call(name, host)
    File.write("#{@folder}/#{use_file}", use)
    File.write("#{@folder}/src/probe.cr", %(require "./probe_use_#{index}"\n), mode: "a")
    (list_of_files + [use_file]).each { |path| @name_by_file[path] = name }
    nil
  end

  # A reference needs the model it points at.
  def write_referenced_model(name)
    FileUtils.mkdir_p("#{@folder}/src/models")
    File.write("#{@folder}/src/models/#{name}.cr", <<~CODE)
      class #{class_name_of(name)} < Grant::Base
        connection primary
        table referenced_things
        column id : Int64, primary: true
      end
    CODE
  end

  # Every `auth` writes the same two controllers. With a number in their names,
  # those of many users fit into one application.
  def give_controllers_their_own_names(list_of_files, index)
    renamed = lambda { |text| text.gsub(/\b(Session|Registration|Authentication)Controller\b/, "\\1#{index}Controller") }
    routes_file = "#{@folder}/config/routes.cr"
    File.write(routes_file, renamed.call(File.read(routes_file)))
    list_of_files.map do |path|
      File.write("#{@folder}/#{path}", renamed.call(File.read("#{@folder}/#{path}"))) if path.match?(/_controller(_spec)?\.cr$/)
      new_path = path.sub(%r{(controllers|views)/(session|registration|authentication)}, "\\1/\\2#{index}")
      if new_path != path
        FileUtils.mkdir_p(File.dirname("#{@folder}/#{new_path}"))
        FileUtils.mv("#{@folder}/#{path}", "#{@folder}/#{new_path}")
      end
      new_path
    end
  end

  def compile
    output, status = Open3.capture2e({"CRYSTAL_CACHE_DIR" => @cache, "CRYSTAL_WORKERS" => "1"},
      "crystal-alpha", "build", "--no-codegen", "--no-color", "--error-trace", "src/probe.cr", chdir: @folder)
    status.success? ? nil : output
  end

  # The candidates in whose files *error* stands.
  def suspects_in(error)
    error.scan(%r{(?:src|spec)/[\w/.]+\.(?:cr|ecr)}).map { |path| @name_by_file[path] }.compact.uniq
  end
end

# What the script runs over: the source of the generators, new applications, and
# one component of each kind, all named `thing`.
class CollectCandidates
  LIST_OF_SAMPLES = [
    %w[scaffold Thing title:string:required thing:reference], %w[api ThingApi title:string], %w[auth ThingUser],
    %w[job ThingJob], %w[mailer Thing], %w[channel Thing], %w[controller ThingPage index], %w[schema ThingForm title:string],
  ].freeze
  LIST_OF_SAMPLE_CLASSES = %w[ThingController Thing ThingSchema Api::ThingApiController ThingUser ThingJob ThingMailer ThingChannel ThingSocket ThingRow ThingDetails].freeze

  def initialize(folder)
    @folder = folder
  end

  # Every candidate as an identifier in lower case.
  def perform
    list_of_written_files = write_the_samples
    list_of_written_identifiers = list_of_written_files.flat_map { |path| identifiers_in(File.read(path)) + identifiers_in(path.delete_prefix(@folder)) }
    list_of_identifiers = (LIST_OF_GENERATOR_SOURCES.flat_map { |path| identifiers_in(File.read(path)) } + list_of_written_identifiers +
      names_of_the_classes + names_of_the_applications).map { |identifier| underscored(identifier) }.uniq
    list_of_identifiers |= names_inside(list_of_identifiers, list_of_written_identifiers.map { |identifier| underscored(identifier) }.uniq)
    list_of_identifiers |= list_of_identifiers.flat_map { |identifier| [identifier.sub(/s\z/, ""), identifier.sub(/es\z/, ""), identifier.sub(/ies\z/, "y")] }
    (list_of_identifiers | keywords | ("a".."z").to_a | %w[a1 pet2 pet_2] | File.read("scripts/ordinary_words.txt").split)
      .grep(/\A[a-z][a-z0-9_]*\z/).sort
  end

  private

  def identifiers_in(text)
    text.scan(/[A-Za-z_][A-Za-z0-9_]*/).uniq
  end

  def write_the_samples
    (Dir.children(WEB_APPLICATION) - %w[lib bin]).each { |entry| FileUtils.cp_r("#{WEB_APPLICATION}/#{entry}", @folder) }
    FileUtils.ln_s("#{WEB_APPLICATION}/lib", "#{@folder}/lib")
    LIST_OF_SAMPLES.each do |arguments|
      output, status = Open3.capture2e(AMBER, "generate", *arguments, chdir: @folder)
      abort output unless status.success?
    end
    Dir["#{@folder}/{config,db,spec,src}/**/*.{cr,ecr,sql}"]
  end

  # `list_of_things` in the source written for `thing` collides with the name
  # `x` when the source also says `list_of_xs`, so every identifier is taken
  # apart the way each written one is put together.
  def names_inside(list_of_identifiers, list_of_written_identifiers)
    list_of_patterns = list_of_written_identifiers.grep(/thing/).flat_map do |identifier|
      before, _, after = identifier.partition("thing")
      [/\A#{before}(.+)#{after}\z/]
    end.uniq
    list_of_identifiers.flat_map { |identifier| list_of_patterns.map { |pattern| identifier[pattern, 1] }.compact }
  end

  # The methods and constants of the sample classes and of everything they
  # inherit, and the macros of the libraries they come from.
  def names_of_the_classes
    main_file = Dir["#{@folder}/src/*.cr"].fetch(0)
    File.write(main_file, File.read(main_file).sub(/^Amber::Server.start$/, ""))
    File.write("#{@folder}/src/names.cr", <<~CODE)
      require "./#{File.basename(main_file)}"
      macro names_of(*list_of_types)
        {% for type in list_of_types %}
          {% for owner in [type.resolve] + type.resolve.ancestors %}
            {% for name in owner.methods.map(&.name) + owner.class.methods.map(&.name) + owner.constants + owner.instance_vars.map(&.name) %}
              puts {{name.stringify}}
            {% end %}
          {% end %}
        {% end %}
      end
      def print_names
        names_of(#{LIST_OF_SAMPLE_CLASSES.join(", ")})
      end
      print_names
    CODE
    output, errors, status = Open3.capture3("crystal-alpha", "run", "src/names.cr", chdir: @folder)
    abort output + errors unless status.success?
    list_of_macros = Dir["#{WEB_APPLICATION}/lib/{amber,grant,asset_pipeline}/src/**/*.cr"].flat_map { |path| File.read(path).scan(/^\s*(?:private |protected )?macro (\w+)/).flatten }
    output.lines.map { |line| line.strip.sub(/[?!=]\z/, "") } + list_of_macros
  end

  def names_of_the_applications
    APPLICATIONS.flat_map do |application|
      Dir["#{application}/**/*"].reject { |path| path.start_with?("#{application}/lib/", "#{application}/bin/") }.flat_map do |path|
        name = File.basename(path).sub(/\..*/, "")
        list_of_types = path.end_with?(".cr") ? File.read(path).scan(/^\s*(?:abstract )?(?:class|module|struct|enum|alias|annotation|record) ([\w:]+)/).flatten : []
        [name, name.tr("-", "_")] + list_of_types.flat_map { |type_name| type_name.split("::") }
      end
    end
  end

  def keywords
    File.write("#{@folder}/src/keywords.cr", %(require "compiler/crystal/syntax"\nputs Crystal::Keyword.values.map(&.to_s.chomp("?").chomp("_question")).uniq.join(' ')\n))
    output, errors, status = Open3.capture3("crystal-alpha", "run", "#{@folder}/src/keywords.cr")
    abort errors unless status.success?
    # Not keywords for the parser, but they mean something in a class body.
    output.split | %w[allocate finalize initialize previous_def super type]
  end
end

# The names the lists of scripts/probe_amber_names.rb and
# scripts/write_grant_model_names.cr already refuse.
def written_names(file, constant)
  File.read("src/amber_cli/mcp/#{file}.cr")[/#{constant} = .*?\[(.*?)\]/m, 1].split
end

TOP_LEVEL_CONSTANTS = written_names("amber_names", "LIST_OF_TOP_LEVEL_CONSTANTS").to_set

def places_for(list_of_candidates)
  list_of_names = list_of_candidates.grep(/\A[a-z][a-z0-9]*(?:_[a-z0-9]+)*\z/)
  list_of_class_names = list_of_names.reject { |name| TOP_LEVEL_CONSTANTS.include?(class_name_of(name)) }
  list_of_model_names = written_names("grant_model_names", "LIST_OF_METHODS") | written_names("grant_model_names", "LIST_OF_VARIABLES")
  list_of_columns = list_of_candidates - list_of_model_names - %w[id created_at updated_at]
  list_of_schema_fields = list_of_candidates - written_names("amber_names", "LIST_OF_SCHEMA_METHODS")
  list_of_types_in_a_model = written_names("grant_model_names", "LIST_OF_CONSTANTS").to_set
  list_of_references = (list_of_columns & list_of_class_names).reject { |name| list_of_types_in_a_model.include?(class_name_of(name)) || name.end_with?("_id") }
  list_of_actions = list_of_candidates - written_names("amber_names", "LIST_OF_CONTROLLER_METHODS")
  accessor = lambda { |name| "thing.#{name} = thing.#{name}" }

  [
    Place.new("MODEL_NAME", "the name of a model", list_of_class_names, 60, ->(name, _) { ["model", name, "title:string"] }, ->(name, _) { format(use_of_a_model(class_name_of(name)), "") }),
    Place.new("SCAFFOLD_NAME", "the name of a scaffold", list_of_class_names, 30, ->(name, _) { ["scaffold", name, "title:string"] }, ->(name, _) { format(use_of_a_model(class_name_of(name)), "") }),
    Place.new("API_NAME", "the name of an API", list_of_class_names, 40, ->(name, _) { ["api", name, "title:string"] }, ->(name, _) { format(use_of_a_model(class_name_of(name)), "") }),
    Place.new("AUTH_NAME", "the name of the user model of `auth`", list_of_class_names, 40, ->(name, _) { ["auth", name] }, ->(name, _) { format(use_of_a_model(class_name_of(name)), "") }),
    Place.new("JOB_NAME", "the name of a job", list_of_class_names, 60, ->(name, _) { ["job", name] }, ->(_, _) { "" }),
    Place.new("MAILER_NAME", "the name of a mailer", list_of_names, 60, ->(name, _) { ["mailer", name] }, ->(_, _) { "" }),
    Place.new("SCHEMA_NAME", "the name of a schema", list_of_names, 60, ->(name, _) { ["schema", name, "title:string"] }, ->(name, _) { format(use_of_a_schema(class_name_of(name)), "") }),
    Place.new("CHANNEL_NAME", "the name of a channel", list_of_names, 60, ->(name, _) { ["channel", name] }, ->(name, _) { use_of_a_route(%(websocket "/#{name}", #{class_name_of(name)}Socket)) }),
    Place.new("CONTROLLER_NAME", "the name of a controller", list_of_names, 60, ->(name, _) { ["controller", name, "index", "show"] },
      ->(name, _) { use_of_a_route(%w[index show].map { |action| %(get "/#{name}/#{action}", #{class_name_of(name)}Controller, :#{action}) }.join("\n    ")) }),
    Place.new("ACTION", "an action of a controller", list_of_actions, 60, ->(name, host) { ["controller", host, name] }, ->(name, host) { use_of_a_route(%(get "/#{host}", #{host}Controller, :#{name})) }),
    Place.new("MAILER_ACTION", "an action of a mailer", list_of_candidates, 60, ->(name, host) { ["mailer", host, "--actions=#{name}"] }, ->(_, _) { "" }),
    Place.new("MODEL_COLUMN", "a column of a model", list_of_columns, 60, ->(name, host) { ["model", host, "#{name}:string"] }, ->(name, host) { format(use_of_a_model(host), accessor.call(name)) }),
    Place.new("MODEL_REFERENCE", "a reference of a model", list_of_references, 60, ->(name, host) { ["model", host, "#{name}:reference"] }, ->(name, host) { format(use_of_a_model(host), "thing.#{name}") }),
    Place.new("SCAFFOLD_COLUMN", "a column of a scaffold", list_of_columns & list_of_schema_fields, 30, ->(name, host) { ["scaffold", host, "#{name}:string:required"] },
      ->(name, host) { format(use_of_a_model(host), accessor.call(name)) + format(use_of_a_schema(host), "thing_schema.#{name}") }),
    Place.new("SCAFFOLD_REFERENCE", "a reference of a scaffold", list_of_references & list_of_schema_fields, 30, ->(name, host) { ["scaffold", host, "#{name}:reference"] },
      ->(name, host) { format(use_of_a_model(host), "thing.#{name}") + format(use_of_a_schema(host), "") }),
    Place.new("API_COLUMN", "a column of an API", list_of_columns & list_of_schema_fields, 40, ->(name, host) { ["api", host, "#{name}:string:required"] },
      ->(name, host) { format(use_of_a_model(host), accessor.call(name)) + format(use_of_a_schema(host), "thing_schema.#{name}") }),
    Place.new("API_REFERENCE", "a reference of an API", list_of_references & list_of_schema_fields, 40, ->(name, host) { ["api", host, "#{name}:reference"] },
      ->(name, host) { format(use_of_a_model(host), "thing.#{name}") + format(use_of_a_schema(host), "") }),
    Place.new("SCHEMA_FIELD", "a field of a schema", list_of_schema_fields, 60, ->(name, host) { ["schema", host, "#{name}:string:required"] }, ->(name, host) { format(use_of_a_schema(host), "thing_schema.#{name}") }),
  ]
end

# Runs every place over its candidates, JOB_COUNT compilers at once.
class ProbePlaces
  # The most candidates taken out of a batch one after the other before the rest
  # is halved: one candidate can break the files of all others.
  MAXIMUM_SUSPECT_COUNT = 8

  def initialize(list_of_places, evidence, folder)
    @list_of_places = list_of_places
    @evidence = evidence
    @folder = folder
    @lock = Mutex.new
    @list_of_batches = []
    @working_count = 0
  end

  def perform
    @list_of_places.each do |place|
      list_of_names = place.list_of_candidates - @evidence.names_done(place)
      @list_of_batches.concat(list_of_names.each_slice(place.batch_size).map { |batch| [place, batch] })
    end
    Array.new(JOB_COUNT) { |number| Thread.new { work(Workshop.new("#{@folder}/copy#{number}")) } }.each(&:join)
  end

  private

  def work(workshop)
    until finished?
      place, list_of_names = @lock.synchronize { @list_of_batches.shift.tap { |batch| @working_count += 1 if batch } }
      next sleep(1) unless place

      list_of_names.size == 1 ? try_alone(workshop, place, list_of_names.first) : try_together(workshop, place, list_of_names)
      @lock.synchronize { @working_count -= 1 }
    end
  end

  def finished?
    @lock.synchronize { @list_of_batches.empty? && @working_count.zero? }
  end

  def add(place, *list_of_batches)
    @lock.synchronize { @list_of_batches.concat(list_of_batches.reject(&:empty?).map { |batch| [place, batch] }) }
  end

  def try_alone(workshop, place, name)
    error = workshop.try(place, [name]).error
    @evidence.add(place, name, error && error[0, 2000] + error[-1500..].to_s)
  end

  def try_together(workshop, place, list_of_names)
    suspect_count = 0
    while (outcome = workshop.try(place, list_of_names)).error
      list_of_names -= outcome.list_of_suspects
      suspect_count += outcome.list_of_suspects.size
      add(place, *outcome.list_of_suspects.map { |name| [name] })
      if outcome.list_of_suspects.empty? || suspect_count > MAXIMUM_SUSPECT_COUNT
        return add(place, *list_of_names.each_slice([(list_of_names.size / 2.0).ceil, 1].max))
      end
      return if list_of_names.empty?
    end
    list_of_names.each { |name| @evidence.add(place, name, nil) }
  end
end

def written_list(list_of_names)
  list_of_names.uniq.sort.each_with_object([+"     "]) do |name, lines|
    lines << +"     " if lines.last.size + name.size > 110
    lines.last << " " << name
  end.join("\n")
end

evidence = Evidence.new(EVIDENCE)
list_of_candidates = []
list_of_places = []
Dir.mktmpdir("reserved-words") do |folder|
  FileUtils.mkdir_p("#{folder}/samples")
  list_of_candidates = CollectCandidates.new("#{folder}/samples").perform
  list_of_places = places_for(list_of_candidates)
  list_of_places.select! { |place| ENV["PLACES"].split(",").include?(place.key) } if ENV["PLACES"]
  puts "#{list_of_candidates.size} candidates; #{list_of_places.map { |place| "#{place.key} #{place.list_of_candidates.size}" }.join(", ")}"
  exit if ENV["COUNT_ONLY"]

  # An ordinary word has to work everywhere before a failure means anything.
  list_of_places.each do |place|
    error = Workshop.new("#{folder}/copy0").try(place, ["quilt"]).error
    abort "#{place.key} does not compile with an ordinary word:\n#{error}" if error
  end
  ProbePlaces.new(list_of_places, evidence, folder).perform
end
exit if ENV["PLACES"]

# A name whose file a new application already has says nothing about the name:
# FindFileInTheWay refuses it for as long as the file is there.
SKIPPED = /\Aamber generate .* skipped /
rows_by_place = evidence.list_of_rows.group_by(&:first)
lists = list_of_places.map do |place|
  list_of_taken, list_of_failing = rows_by_place.fetch(place.key).select { |_, _, error| error }.partition { |_, _, error| error.match?(SKIPPED) }
    .map { |rows| rows.map { |_, name, _| name } }
  puts "#{place.key}: #{list_of_failing.size} do not compile; already there: #{list_of_taken.join(" ")}"
  words = list_of_failing.empty? ? "" : "(%w[\n#{written_list(list_of_failing)}\n    ])"
  "\n    # Cannot be #{place.description}.\n    LIST_FOR_#{place.key} = Set(String).new#{words}\n"
end
File.write("src/amber_cli/mcp/reserved_words.cr", <<~CRYSTAL)
  module AmberCLI::MCP
    # The names a generated application does not compile with, by the place a
    # generator puts them in. scripts/probe_reserved_words.rb wrote this file: it
    # tried #{list_of_candidates.size} names in generated applications, and each name here failed alone.
    module ReservedWords
  #{lists.join.gsub(/^/, "  ").gsub(/^ +$/, "").gsub(/^  /, "").delete_prefix("\n")}  end
  end
CRYSTAL
amber_commit = File.read("src/amber_cli/amber_release.cr")[/COMMIT\s+= "(\h+)"/, 1]
File.write("spec/fixtures/probed_names.txt", "#{amber_commit}\n#{written_list(list_of_candidates).gsub(/^ +/, "")}\n")
puts "DONE"
