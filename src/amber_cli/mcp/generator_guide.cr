require "../commands/generate"
require "../generators/exact_amount_field"
require "../generators/game_app"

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

    # Generators whose class carries the bare component name, without a suffix
    # such as `Controller`.
    LIST_OF_TYPES_THAT_NAME_A_CLASS = %w[model scaffold job api auth]

    # Generators that add id, created_at and updated_at to the table by themselves.
    LIST_OF_TYPES_THAT_CREATE_A_TABLE = %w[model scaffold migration api]
    LIST_OF_GIVEN_COLUMNS             = %w[id created_at updated_at]

    # Words the Crystal parser takes for itself, so no variable, argument or
    # column can have one as its name (`Parser#invalid_internal_name?`).
    LIST_OF_RESERVED_WORDS = %w[
      abstract alias alignof asm begin break case class def end enum extend false fun if in include
      instance_alignof instance_sizeof lib macro module next nil offsetof out pointerof private protected
      require return select self sizeof struct true typeof unless until while with yield
    ]

    # Generators that write a Grant model.
    LIST_OF_TYPES_THAT_WRITE_A_MODEL = %w[model scaffold api]

    # What every Grant model already defines, from `Grant::Base` down to `Object`:
    # its instance variables and its methods. A column with one of these names
    # stops the application from compiling or takes the method's place. The spec
    # compares this list with the Grant that shard.lock pins.
    LIST_OF_GRANT_MODEL_NAMES = Set{
      "after_commit", "after_create", "after_create_commit", "after_destroy", "after_destroy_commit",
      "after_find", "after_initialize", "after_rollback", "after_save", "after_save_commit", "after_touch",
      "after_update", "after_update_commit", "after_validation", "aggregation_changes", "aggregation_was",
      "assign_attributes", "assign_mass_assignment_column", "assigned_attributes", "association",
      "attribute_before_last_save", "attribute_before_type_cast", "attribute_change_to_be_saved",
      "attribute_in_database", "attribute_names", "attribute_previously_was", "attribute_was", "attributes",
      "attributes_before_type_cast", "attributes_in_database", "baseline_dirty_value", "before_create",
      "before_destroy", "before_save", "before_update", "before_validation", "cache_key",
      "cache_key_with_version", "cache_version", "capture_before_type_cast",
      "capture_column_values_for_transaction", "capture_mutation_baselines", "capture_original_attributes",
      "changed", "changed_attribute_names_to_save", "changed_attributes", "changes", "changes_applied",
      "changes_to_save", "ciphertext_for", "class", "clear_assigned_attributes", "clear_attribute_changes",
      "clear_before_type_cast", "clear_changes_information", "clear_commit_callbacks", "clear_dirty_state",
      "clear_dirty_tracking_for", "clear_encryption_cache", "clear_loaded_associations",
      "clear_nullable_attribute", "clone", "colorize", "content_values", "crystal_type_id",
      "current_attribute_change", "custom_attribute_names", "decrement", "decrypt", "delete", "destroy",
      "destroyed", "destroyed_by_association", "dirty_originals", "dirty_pending", "dirty_tracking_hashes",
      "dirty_tracking_suspended", "discard_before_type_cast", "dispatch_commit_callbacks",
      "dispatch_rollback_callbacks", "dup", "encrypt", "encrypted_attribute_cache",
      "encrypted_attribute_named", "enlist_transaction_record", "ensure_dirty_tracking_initialized",
      "errors", "establish_initial_dirty_baseline", "exec_recursive", "exec_recursive_clone",
      "extra_attribute", "extra_attributes", "forced_change_names", "forced_changes", "from_rs",
      "get_loaded_association", "hash", "id", "id_before_last_save", "id_before_type_cast", "id_change",
      "id_change_to_be_saved", "id_in_database", "id_previously_was", "id_was", "increment", "initialize",
      "inspect", "inspect_attribute_value", "itself", "last_save_failed_validation",
      "last_save_statement_error", "loaded_associations", "mark_destroyed", "mark_for_destruction",
      "mark_readonly", "nested_attributes_data", "new_record", "object_id", "on_to_json", "on_to_yaml",
      "on_unknown_json_attribute", "on_unknown_yaml_attribute", "original_attributes",
      "prepare_serialized_attribute", "pretty_inspect", "pretty_print", "previous_changes",
      "primary_key_value", "primary_key_values", "process_single_nested_attributes",
      "queue_commit_callback", "read_aggregation", "read_attribute", "read_column_value", "readonly",
      "refresh_dirty", "refresh_mutations", "reload", "reload_association", "reload_with_lock",
      "replace_with_locked_row", "reset_association", "reset_destruction", "reset_dirty_state",
      "resolve_commit_action", "resolved_attribute_name", "restore_attributes",
      "restore_column_values_for_transaction", "restore_destroyed_state", "rewrite_encrypted_columns",
      "run_callbacks", "run_commit_callbacks", "run_rollback_callbacks", "save", "save_failure_error",
      "saved_change_to_attribute", "saved_change_to_id", "saved_changes", "set_attributes",
      "set_loaded_association", "set_timestamps", "settle_commit_contribution", "settle_deferred_commit",
      "settle_deferred_rollback", "settle_rollback_contribution", "signed_id", "signed_id_key", "slice",
      "snapshot_dirty_value", "store_extra_attribute", "strict_loading", "strict_loading_mode",
      "sync_mutated_serialization", "sync_mutated_value", "tap", "to_h", "to_json", "to_key", "to_param",
      "to_pretty_json", "to_s", "to_yaml", "toggle", "touch", "track_aggregation_change", "transaction",
      "try", "unconvertible_inputs", "unsafe_as", "update", "update_attribute", "update_column",
      "update_columns", "validate", "validation_context", "validation_contexts", "values_at",
      "virtual_attribute_names", "with_lock", "write_aggregation", "write_attribute",
    }

    # Names an action cannot have: two the parser refuses after `def`, and two
    # that would replace how the controller itself is made and unmade.
    LIST_OF_RESERVED_ACTIONS = %w[as self initialize finalize]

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

    private def problem_with_name(component_name : String) : String?
      unless component_name.matches?(COMPONENT_NAME)
        return "`name` must be letters and digits, with single underscores between words, starting with a letter; " \
               "got #{component_name.inspect}."
      end
      return unless LIST_OF_TYPES_THAT_NAME_A_CLASS.includes?(generator_type)

      class_name = component_name.camelcase
      if taken_class_name?(class_name)
        return "`name` #{component_name.inspect} would define #{class_name}, which is already a Crystal or Amber type."
      end
      if LIST_OF_RESERVED_WORDS.includes?(component_name.underscore)
        "`name` #{component_name.inspect} would name a variable #{component_name.underscore}, which is a word Crystal reserves."
      end
    end

    private def taken_class_name?(class_name : String) : Bool
      Generators::GameApp::LIST_OF_STANDARD_LIBRARY_TOP_LEVEL_CONSTANTS.includes?(class_name) ||
        Generators::GameApp::LIST_OF_GAME_TOP_LEVEL_CONSTANTS.includes?(class_name) || class_name == "Grant"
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
        if !action.matches?(IDENTIFIER) || LIST_OF_RESERVED_ACTIONS.includes?(action)
          return "#{action.inspect} cannot name an action. #{expected}"
        end
        return "The action #{action} is given twice." unless found_actions.add?(action)
      end
      nil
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
        if taken_name = taken_model_name(field, list_of_column_names)
          return "#{field.inspect} cannot be a column: every Grant model already defines #{taken_name}."
        end
      end
      nil
    rescue ex : UnusableFieldError
      ex.message
    end

    # The name in *field*, or the column it makes, that a Grant model has already.
    # A reference makes both `author` and `author_id`.
    private def taken_model_name(field : String, list_of_column_names : Array(String)) : String?
      return unless LIST_OF_TYPES_THAT_WRITE_A_MODEL.includes?(generator_type)

      field_name = field.partition(':').first
      return field_name if LIST_OF_GRANT_MODEL_NAMES.includes?(field_name)
      list_of_column_names.find { |column_name| LIST_OF_GRANT_MODEL_NAMES.includes?(column_name) }
    end

    private class UnusableFieldError < Exception
    end

    # The columns *field* makes. Raises `UnusableFieldError` when the generator
    # would misread it.
    private def columns_of(field : String) : Array(String)
      field_name, type_text, requirement, *rest = field.split(':') + ["", ""]
      is_well_formed = field_name.matches?(IDENTIFIER) && !LIST_OF_RESERVED_WORDS.includes?(field_name) &&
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
