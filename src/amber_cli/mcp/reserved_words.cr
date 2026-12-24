module AmberCLI::MCP
  # The names a generated application does not compile with, by the place a
  # generator puts them in. scripts/probe_reserved_words.rb wrote this file: it
  # tried 5302 names in generated applications, and each name here failed alone.
  module ReservedWords
    # Cannot be the name of a model.
    LIST_FOR_MODEL_NAME = Set(String).new(%w[
      a abstract alia alias alignof annotation as asm begin break case class colorize container def dirty_value
      do else elsif end ensure enum extend false fun hash if in include instance_alignof instance_sizeof lib
      macro module next nil offsetof pointerof private protected require rescue return select self sizeof
      struct t then true typeof union unless until when while with y yield
    ])

    # Cannot be the name of a scaffold.
    LIST_FOR_SCAFFOLD_NAME = Set(String).new(%w[
      a abstract alia alias alignof annotation as asm begin break build case class colorize container content
      context csrf_spec_helpers csrf_token_not_found def dirty_value do else elsif end ensure enum errors
      extend false filters flash fun has_next_page hash held_render if in include instance_alignof
      instance_sizeof lib list_of_save_error_messages list_page_number macro module next nil offsetof
      original_params out page_cache page_number params pointerof private proc_type protected record_id
      request_data request_data_by_declared_source require rescue response return schema select self sizeof
      struct super t then true typeof uninitialized union unless until validated_schema validation_result
      warm_report when while with y yield
    ])

    # Cannot be the name of an API.
    LIST_FOR_API_NAME = Set(String).new(%w[
      a abstract alia alias alignof annotation api as asm begin break case class colorize container content def
      dirty_value do else elsif end ensure enum extend false fun hash if in include instance_alignof
      instance_sizeof lib macro module next nil offsetof out params pointerof private proc_type protected
      request_data_by_declared_source require rescue return schema select self sizeof struct t then true typeof
      union unless until when while with y yield
    ])

    # Cannot be the name of the user model of `auth`.
    LIST_FOR_AUTH_NAME = Set(String).new(%w[
      a abstract alia alias alignof annotation as asm authentication_controller be_false be_true begin break
      case class colorize container content context csrf_spec_helpers csrf_token_not_found def dirty_value do
      else elsif email end ensure enum extend false flash fun hash if in include instance_alignof
      instance_sizeof lib macro module next nil offsetof out params password pointerof private proc_type
      protected registration_controller request_data_by_declared_source require rescue response return select
      self session_controller sizeof struct t then true typeof uninitialized union unless until when while with
      y yield
    ])

    # Cannot be the name of a job.
    LIST_FOR_JOB_NAME = Set(String).new(%w[
      class colorize enum hash nil struct t union
    ])

    # Cannot be the name of a mailer.
    LIST_FOR_MAILER_NAME = Set(String).new

    # Cannot be the name of a schema.
    LIST_FOR_SCHEMA_NAME = Set(String).new

    # Cannot be the name of a channel.
    LIST_FOR_CHANNEL_NAME = Set(String).new

    # Cannot be the name of a controller.
    LIST_FOR_CONTROLLER_NAME = Set(String).new(%w[
      y
    ])

    # Cannot be an action of a controller.
    LIST_FOR_ACTION = Set(String).new(%w[
      as initialize render render_template
    ])

    # Cannot be an action of a mailer.
    LIST_FOR_MAILER_ACTION = Set(String).new

    # Cannot be a column of a model.
    LIST_FOR_MODEL_COLUMN = Set(String).new(%w[
      abstract alias alignof annotation as asm begin break case def enum ex extend false fields fun if include
      initialize instance_alignof instance_sizeof is_a lib macro module next nil offsetof out pointerof
      previous_def private protected require responds_to return select self sizeof struct super true typeof
      unless until while with yield
    ])

    # Cannot be a reference of a model.
    LIST_FOR_MODEL_REFERENCE = Set(String).new(%w[
      abstract alias alignof annotation as asm begin break case def do else elsif end ensure enum extend fun if
      in include initialize instance_alignof instance_sizeof lib macro module next nil offsetof out pointerof
      previous_def private protected require rescue return select sizeof struct super then type typeof union
      unless until when while with
    ])

    # Cannot be a column of a scaffold.
    LIST_FOR_SCAFFOLD_COLUMN = Set(String).new(%w[
      abstract alias alignof annotation as asm begin break case created_at_came_from_user created_at_changed
      decode_field_value def enum ex extend false fields fun if include initialize instance_alignof
      instance_sizeof is_a lib macro module next nil offsetof out pointerof previous_def private protected
      require responds_to return select self sizeof struct super true typeof unless until
      updated_at_came_from_user updated_at_changed while will_save_change_to_created_at
      will_save_change_to_updated_at with yield
    ])

    # Cannot be a reference of a scaffold.
    LIST_FOR_SCAFFOLD_REFERENCE = Set(String).new(%w[
      abstract alias alignof annotation as asm begin break case def do else elsif end ensure enum extend fun if
      in include initialize instance_alignof instance_sizeof lib macro module next nil offsetof out pointerof
      previous_def private protected require rescue return select sizeof struct super then type typeof union
      unless until when while with
    ])

    # Cannot be a column of an API.
    LIST_FOR_API_COLUMN = Set(String).new(%w[
      abstract alias alignof annotation as asm begin break case created_at_came_from_user created_at_changed
      decode_field_value def enum ex extend false fields fun if include instance_alignof instance_sizeof lib
      macro module offsetof out pointerof previous_def private protected require return select self sizeof
      struct super true typeof unless until updated_at_came_from_user updated_at_changed while
      will_save_change_to_created_at will_save_change_to_updated_at with yield
    ])

    # Cannot be a reference of an API.
    LIST_FOR_API_REFERENCE = Set(String).new

    # Cannot be a field of a schema.
    LIST_FOR_SCHEMA_FIELD = Set(String).new(%w[
      as initialize
    ])
  end
end
