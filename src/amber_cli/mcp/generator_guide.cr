require "../commands/generate"
require "../generators/exact_amount_field"
require "./amber_names"
require "./grant_model_names"
require "./reserved_words"

module AmberCLI::MCP
  # Says what each generator makes and which `fields` it takes, and checks a call
  # against that before a command starts.
  #
  # `amber generate` prints whatever it is given into source files, and leaves
  # out arguments a generator has no use for without a word. A caller that never
  # sees the files needs the refusal first.
  struct GeneratorGuide
    # How a generator reads `fields`.
    enum FieldsKind
      Columns
      Actions
      JobOptions
      MailerOptions
      Nothing
    end

    # The most entries `fields`, or the `--actions` of a mailer, may have.
    MAXIMUM_ENTRY_COUNT = 100_u8

    # The longest name of a component, in letters. The longest file name made from
    # one, that of a migration, then still fits the 255 bytes a file system takes.
    MAXIMUM_NAME_LENGTH = 200_u8

    COLUMNS_FORMAT = "name:type or name:type:required, with a type from fieldTypes. decimal takes {precision,scale}, " \
                     "money takes {precision,scale}, {CURRENCY} or {precision,scale,CURRENCY}. name:reference makes a name_id column."
    ACTIONS_FORMAT        = "Action names, one per entry. Without any, the controller gets index."
    JOB_OPTIONS_FORMAT    = "--queue=NAME (default) and --max-retries=N (3), each optional."
    MAILER_OPTIONS_FORMAT = "--actions=NAME,NAME, optional, with at most #{MAXIMUM_ENTRY_COUNT} names. Without it, the mailer gets welcome."
    NOTHING_FORMAT        = "Takes no fields."

    COLUMNS_EXAMPLE = ["title:string:required", "body:text", "price:decimal{10,2}", "author:reference"]

    # In the order `amber generate --help` lists them.
    LIST_OF_GUIDES = [
      new("model", "A Grant model, its create-table migration and a spec.", FieldsKind::Columns),
      new("controller", "A controller with the named actions, a view for each and a spec. Its routes are left to you.", FieldsKind::Actions),
      new("scaffold", "A model with migration, a schema, a controller with all seven actions, views, components, specs, and the routes in config/routes.cr.", FieldsKind::Columns),
      new("migration", "A blank SQL migration; with fields, one that creates a table named after the plural of the name.", FieldsKind::Columns),
      new("mailer", "A mailer class (Amber::Mailer::Base), a view for each action and a spec.", FieldsKind::MailerOptions),
      new("job", "A background job class (Amber::Jobs::Job) and a spec.", FieldsKind::JobOptions),
      new("schema", "A schema definition (Amber::Schema::Definition) and a spec.", FieldsKind::Columns),
      new("channel", "A WebSocket channel, its client socket and a spec. Its websocket route is left to you.", FieldsKind::Nothing),
      new("api", "A JSON controller under /api with a model, migration, schema, specs, and the routes in config/routes.cr.", FieldsKind::Columns),
      new("auth", "A user model with a password digest, its migration, login and registration controllers with views, specs, and the routes in config/routes.cr.", FieldsKind::Nothing),
    ]

    # Generators that write a schema with a method for each field.
    LIST_OF_TYPES_THAT_WRITE_A_SCHEMA = %w[scaffold schema api]

    # Generators whose class carries the bare component name, without a suffix
    # such as `Controller`.
    LIST_OF_TYPES_THAT_NAME_A_CLASS = %w[model scaffold job api auth]

    # Generators that add id, created_at and updated_at to the table by themselves.
    LIST_OF_TYPES_THAT_CREATE_A_TABLE = %w[model scaffold migration api]
    LIST_OF_GIVEN_COLUMNS             = %w[id created_at updated_at]

    # Crystal calls this method when it frees an object, so a field or an action
    # of that name would run at any moment.
    NAME_CRYSTAL_CALLS = "finalize"

    # Generators that write a Grant model with a column for each field.
    LIST_OF_TYPES_THAT_WRITE_A_MODEL = %w[model scaffold api]

    COMPONENT_NAME = /\A[A-Za-z][A-Za-z0-9]*(?:_[A-Za-z0-9]+)*\z/
    IDENTIFIER     = /\A[a-z][a-z0-9_]*\z/
    QUEUE_NAME     = /\A[A-Za-z0-9_.:-]+\z/
    WHOLE_NUMBER   = /\A[0-9]+\z/

    getter generator_type : String
    getter summary : String
    getter fields_kind : FieldsKind

    # Describes one generator.
    def initialize(@generator_type : String, @summary : String, @fields_kind : FieldsKind) : Nil
    end

    # The guide for *generator_type*, or nil for a type that does not exist.
    def self.for?(generator_type : String) : GeneratorGuide?
      LIST_OF_GUIDES.find { |guide| guide.generator_type == generator_type }
    end

    # What `fields` holds, in words.
    def fields_format : String
      case fields_kind
      in .columns?        then COLUMNS_FORMAT
      in .actions?        then ACTIONS_FORMAT
      in .job_options?    then JOB_OPTIONS_FORMAT
      in .mailer_options? then MAILER_OPTIONS_FORMAT
      in .nothing?        then NOTHING_FORMAT
      end
    end

    # A value for `fields` that this generator accepts.
    def fields_example : Array(String)
      case fields_kind
      in .columns?        then COLUMNS_EXAMPLE
      in .actions?        then ["index", "show"]
      in .job_options?    then ["--queue=mailers", "--max-retries=5"]
      in .mailer_options? then ["--actions=welcome,notify"]
      in .nothing?        then [] of String
      end
    end

    # Answers why this generator cannot run with *component_name* and
    # *list_of_fields*, or nil when it can.
    def problem_with(component_name : String, list_of_fields : Array(String)) : String?
      problem_with_name(component_name) || problem_with_fields(list_of_fields)
    end

    # The lines the model of `amber generate` has for *list_of_fields*, each up to
    # the last option that decides whether the other files compile.
    def list_of_model_lines(list_of_fields : Array(String)) : Array(String)
      list_of_fields.map do |field|
        next "belongs_to :#{association_name_of(field)}" if reference?(field)

        amount_field = amount_field_of(field)
        crystal_type = Commands::GenerateCommand::FIELD_TYPE_MAP[type_name_of(field)]
        "column #{written_name_of(field)} : #{crystal_type}#{"?" unless required?(field)}#{amount_field.try(&.column_options)}"
      end
    end

    # The lines the schema of `amber generate` has for *list_of_fields*, without
    # the options after the type.
    def list_of_schema_lines(list_of_fields : Array(String)) : Array(String)
      list_of_fields.flat_map do |field|
        list_of_column_names = columns_of(field)
        crystal_type = Commands::GenerateCommand::SCHEMA_TYPE_MAP[type_name_of(field)][:type]
        # The second column of a money field holds its currency.
        ["field :#{list_of_column_names.first}, #{crystal_type}"] + list_of_column_names.skip(1).map { |column_name| "field :#{column_name}, String" }
      end
    end

    private def problem_with_name(component_name : String) : String?
      unless component_name.matches?(COMPONENT_NAME)
        return "`name` must be letters and digits, with single underscores between words, starting with a letter; " \
               "got #{component_name.inspect}."
      end
      return "`name` must have at most #{MAXIMUM_NAME_LENGTH} letters." if component_name.size > MAXIMUM_NAME_LENGTH

      class_name = component_name.camelcase
      if LIST_OF_TYPES_THAT_NAME_A_CLASS.includes?(generator_type) && AmberNames::LIST_OF_TOP_LEVEL_CONSTANTS.includes?(class_name)
        return "`name` #{component_name.inspect} would define #{class_name}, which is already a Crystal or Amber type."
      end
      if list_of_unusable_names.includes?(component_name.underscore)
        "`name` #{component_name.inspect} cannot be used: the #{generator_type} generator writes no source for it that compiles."
      end
    end

    # The names whose source does not compile. `End` gives a variable `end`, and
    # `schema` one that hides the parameters of the request. A migration holds no
    # Crystal.
    private def list_of_unusable_names : Set(String)
      case generator_type
      when "model"      then ReservedWords::LIST_FOR_MODEL_NAME
      when "scaffold"   then ReservedWords::LIST_FOR_SCAFFOLD_NAME
      when "api"        then ReservedWords::LIST_FOR_API_NAME
      when "auth"       then ReservedWords::LIST_FOR_AUTH_NAME
      when "job"        then ReservedWords::LIST_FOR_JOB_NAME
      when "mailer"     then ReservedWords::LIST_FOR_MAILER_NAME
      when "schema"     then ReservedWords::LIST_FOR_SCHEMA_NAME
      when "channel"    then ReservedWords::LIST_FOR_CHANNEL_NAME
      when "controller" then ReservedWords::LIST_FOR_CONTROLLER_NAME
      else                   Set(String).new
      end
    end

    private def problem_with_fields(list_of_fields : Array(String)) : String?
      case fields_kind
      in .columns?
        problem_with_columns(list_of_fields)
      in .actions?
        problem_with_actions(list_of_fields)
      in .job_options?
        problem_with_options(list_of_fields, "queue", "max-retries")
      in .mailer_options?
        problem_with_options(list_of_fields, "actions")
      in .nothing?
        "The #{generator_type} generator takes no `fields`, got #{list_of_fields.first.inspect}." unless list_of_fields.empty?
      end
    end

    private def problem_with_actions(list_of_actions : Array(String)) : String?
      found_actions = Set(String).new(list_of_actions.size)
      list_of_actions.each do |action|
        return "#{action.inspect} cannot name an action. #{expected}" unless action.matches?(IDENTIFIER)
        if problem = problem_with_action_method(action)
          return problem
        end
        return "The action #{action} is given twice." unless found_actions.add?(action)
      end
      nil
    end

    # An action of a controller is a method of that name. An action of a mailer
    # is a method `name_html_body`, which takes the place of nothing.
    private def problem_with_action_method(action : String) : String?
      return "#{action.inspect} #{not_compiling("cannot name an action")}" if list_of_unusable_actions.includes?(action)
      return unless fields_kind.actions?

      if action == NAME_CRYSTAL_CALLS
        "#{action.inspect} cannot name an action: Crystal calls the method #{action} by itself."
      elsif AmberNames::LIST_OF_CONTROLLER_METHODS.includes?(action)
        "#{action.inspect} cannot name an action: every Amber controller already defines #{action}."
      end
    end

    private def list_of_unusable_actions : Set(String)
      fields_kind.actions? ? ReservedWords::LIST_FOR_ACTION : ReservedWords::LIST_FOR_MAILER_ACTION
    end

    private def not_compiling(problem : String) : String
      "#{problem}: the #{generator_type} generator writes no source for it that compiles."
    end

    private def problem_with_options(list_of_options : Array(String), *option_names : String) : String?
      list_of_found_names = [] of String
      list_of_options.each do |option|
        option_name, equals_sign, value = option.lchop("--").partition('=')
        if !option.starts_with?("--") || equals_sign.empty? || !option_names.includes?(option_name)
          return "#{option.inspect} is no option of the #{generator_type} generator. #{expected}"
        end
        return "--#{option_name} is given twice." if list_of_found_names.includes?(option_name)
        if option_name == "actions" && value.count(',') >= MAXIMUM_ENTRY_COUNT
          return "--actions must have at most #{MAXIMUM_ENTRY_COUNT} entries."
        end
        return "#{option.inspect} has a value the #{generator_type} generator cannot use. #{expected}" unless usable_value?(option_name, value)

        list_of_found_names << option_name
      end
      nil
    end

    private def usable_value?(option_name : String, value : String) : Bool
      case option_name
      when "queue"
        value.matches?(QUEUE_NAME)
      when "max-retries"
        value.matches?(WHOLE_NUMBER) && !value.to_i32?.nil?
      else
        list_of_actions = value.split(',')
        problem_with_actions(list_of_actions).nil?
      end
    end

    private def problem_with_columns(list_of_fields : Array(String)) : String?
      found_column_names = Set(String).new(list_of_fields.size)
      list_of_fields.each do |field|
        list_of_column_names = columns_of(field)
        list_of_column_names.each do |column_name|
          if LIST_OF_TYPES_THAT_CREATE_A_TABLE.includes?(generator_type) && LIST_OF_GIVEN_COLUMNS.includes?(column_name)
            return "#{field.inspect} is not needed: every generated table has #{LIST_OF_GIVEN_COLUMNS.join(", ")}."
          end
          return "#{field.inspect} defines the column #{column_name} a second time." unless found_column_names.add?(column_name)
        end
        if problem = problem_with_referenced_class(field) || problem_with_reserved_word(field) || problem_with_defined_names(field, list_of_column_names)
          return problem
        end
      end
      problem_between_columns(list_of_fields)
    rescue ex : UnusableFieldError
      ex.message
    end

    private def problem_with_reserved_word(field : String) : String?
      field_name = written_name_of(field)
      if writes_accessors? && field_name == NAME_CRYSTAL_CALLS
        "#{field.inspect} cannot be a column: Crystal calls the method #{field_name} by itself."
      elsif list_of_reserved_words(field).includes?(field_name)
        "#{field.inspect} #{not_compiling("cannot be a column")}"
      end
    end

    # The words that do not compile where this generator writes the name of
    # *field*. A migration holds no Crystal.
    private def list_of_reserved_words(field : String) : Set(String)
      case generator_type
      when "model"
        reference?(field) ? ReservedWords::LIST_FOR_MODEL_REFERENCE : ReservedWords::LIST_FOR_MODEL_COLUMN
      when "scaffold"
        reference?(field) ? ReservedWords::LIST_FOR_SCAFFOLD_REFERENCE : ReservedWords::LIST_FOR_SCAFFOLD_COLUMN
      when "api"
        reference?(field) ? ReservedWords::LIST_FOR_API_REFERENCE : ReservedWords::LIST_FOR_API_COLUMN
      when "schema"
        ReservedWords::LIST_FOR_SCHEMA_FIELD
      else
        Set(String).new
      end
    end

    private def writes_accessors? : Bool
      LIST_OF_TYPES_THAT_WRITE_A_MODEL.includes?(generator_type) || LIST_OF_TYPES_THAT_WRITE_A_SCHEMA.includes?(generator_type)
    end

    # Whether *field* has the type `reference`.
    private def reference?(field : String) : Bool
      field.split(':', limit: 3)[1]? == "reference"
    end

    private def required?(field : String) : Bool
      field.ends_with?(":required")
    end

    # The type of a usable *field*, without what stands in braces.
    private def type_name_of(field : String) : String
      field.split(':')[1].partition('{').first
    end

    private def amount_field_of(field : String) : Generators::ExactAmountField?
      field_name, type_text = field.split(':')
      field_type, brace, options_text = type_text.partition('{')
      exact_amount_field(field, field_name, field_type, brace, options_text) if Generators::ExactAmountField.kind?(field_type)
    end

    # `belongs_to :file` points at the class File, which is no model. Inside a
    # model a type of Grant comes first: `belongs_to :type` finds the one there.
    private def problem_with_referenced_class(field : String) : String?
      return unless LIST_OF_TYPES_THAT_WRITE_A_MODEL.includes?(generator_type) && reference?(field)

      class_name = association_name_of(field).camelcase
      if AmberNames::LIST_OF_TOP_LEVEL_CONSTANTS.includes?(class_name) || GrantModelNames::LIST_OF_CONSTANTS.includes?(class_name)
        "#{field.inspect} cannot be a reference: #{class_name} is already a type of Crystal, Amber or Grant, not a model."
      end
    end

    # The name that stands in the Crystal source for *field*: a model names the
    # reference, a schema its column.
    private def written_name_of(field : String) : String
      return field.partition(':').first unless reference?(field)

      association_name = association_name_of(field)
      LIST_OF_TYPES_THAT_WRITE_A_MODEL.includes?(generator_type) ? association_name : "#{association_name}_id"
    end

    private def association_name_of(field : String) : String
      field.partition(':').first.chomp("_id")
    end

    private def problem_with_defined_names(field : String, list_of_column_names : Array(String)) : String?
      if LIST_OF_TYPES_THAT_WRITE_A_MODEL.includes?(generator_type)
        if variable_name = list_of_column_names.find { |column_name| GrantModelNames::LIST_OF_VARIABLES.includes?(column_name) }
          return "#{field.inspect} cannot be a column: every Grant model already has @#{variable_name}."
        end
        if method_name = methods_of(field, list_of_column_names).find { |name| GrantModelNames::LIST_OF_METHODS.includes?(name) }
          return "#{field.inspect} cannot be a column: every Grant model already defines #{method_name}."
        end
      end
      return unless LIST_OF_TYPES_THAT_WRITE_A_SCHEMA.includes?(generator_type)

      if method_name = list_of_column_names.find { |column_name| AmberNames::LIST_OF_SCHEMA_METHODS.includes?(column_name) }
        "#{field.inspect} cannot be a field: every Amber schema already defines #{method_name}."
      end
    end

    # A column can also take the place of what another one defines: `title`
    # defines `title_was`.
    private def problem_between_columns(list_of_fields : Array(String)) : String?
      return unless LIST_OF_TYPES_THAT_WRITE_A_MODEL.includes?(generator_type)

      field_by_method_name = {} of String => String
      list_of_fields.each do |field|
        methods_of(field, columns_of(field)).each do |method_name|
          if other_field = field_by_method_name[method_name]?
            return "#{field.inspect} cannot stand beside #{other_field.inspect}: both define #{method_name}."
          end
          field_by_method_name[method_name] = field
        end
      end
      nil
    end

    # The methods a model gets from *field*, as Grant's `column` and
    # `belongs_to` define them.
    private def methods_of(field : String, list_of_column_names : Array(String)) : Array(String)
      list_of_method_names = list_of_column_names.flat_map do |column_name|
        GrantModelNames::LIST_OF_COLUMN_ACCESSORS.map(&.sub("*", column_name))
      end
      if reference?(field)
        association_name = association_name_of(field)
        list_of_method_names.concat(GrantModelNames::LIST_OF_REFERENCE_ACCESSORS.map(&.sub("*", association_name)))
      end
      list_of_method_names
    end

    private class UnusableFieldError < Exception
    end

    # The columns *field* makes. Raises `UnusableFieldError` when the generator
    # would misread it.
    private def columns_of(field : String) : Array(String)
      field_name, type_text, requirement, *rest = field.split(':') + ["", ""]
      is_well_formed = field_name.matches?(IDENTIFIER) &&
                       (field.count(':') == 1 || (field.count(':') == 2 && requirement == "required"))
      raise UnusableFieldError.new("#{field.inspect} is not a usable field. #{expected}") unless is_well_formed

      field_type, brace, options_text = type_text.partition('{')
      unless Commands::GenerateCommand::FIELD_TYPE_MAP.has_key?(field_type)
        raise UnusableFieldError.new(
          "#{field.inspect} has an unknown type. Types: #{Commands::GenerateCommand::FIELD_TYPE_MAP.keys.join(", ")}.")
      end

      return ["#{field_name.chomp("_id")}_id"] if field_type == "reference" && brace.empty?
      return [field_name] if brace.empty? && field_type != "money"

      amount_field = exact_amount_field(field, field_name, field_type, brace, options_text)
      amount_field.has_a_currency_column? ? [field_name, amount_field.currency_column_name] : [field_name]
    end

    private def exact_amount_field(field : String, field_name : String, field_type : String, brace : String,
                                   options_text : String) : Generators::ExactAmountField
      if !brace.empty? && !options_text.ends_with?('}')
        raise UnusableFieldError.new("#{field.inspect} has no closing brace.")
      end
      Generators::ExactAmountField.parse(field_name, field_type, brace.empty? ? nil : options_text.rchop('}'))
    rescue ex : Generators::ExactAmountField::InvalidOptionsError
      raise UnusableFieldError.new("#{ex.message}.")
    end

    private def expected : String
      "Expected: #{fields_format}"
    end
  end
end
