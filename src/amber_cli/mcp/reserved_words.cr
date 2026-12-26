module AmberCLI::MCP
  # The names a generated application does not compile with, written by
  # scripts/probe_reserved_words.rb from generated applications: words of
  # Crystal, and for a class also what a controller defines.
  module ReservedWords
    # Every word that was tried in every place.
    LIST_OF_PROBED_WORDS = Set.new(%w[
      abstract alias alignof allocate annotation as asm begin break case class def do else elsif end ensure
      enum extend false finalize for fun if in include initialize instance_alignof instance_sizeof is_a lib
      macro module next nil of offsetof out pointerof previous_def private protected require rescue responds_to
      return select self sizeof struct super then true type typeof uninitialized union unless until verbatim
      when while with yield
    ])

    # What was tried as the name of a class besides those words.
    LIST_OF_OTHER_PROBED_NAMES = Set.new(%w[
      a accepts_request_type action_name b c class client_ip colorize context controller_name
      controller_name_no_underscore cookies crystal_type_id csrf_metatag csrf_tag csrf_token d dup e
      extension_request_type f favicon_tag filters flash format g h hash i inspect itself j k l legacy_params
      link_back m merge_request_data n names_answered_only_from_validated_data o object_id original_params p
      params parse_request_body port pretty_inspect q r raw_params redirect_back request request_data
      requested_url respond_with response route route_params_of_this_request route_resource route_scope s
      session submit_button t tag_attributes to_json to_pretty_json to_s to_yaml u v validate_request
      validated_params validated_schema validation_result valve w x y z
    ])

    # Cannot be a column of a model.
    LIST_FOR_MODEL_COLUMN = Set(String).new(%w[
      abstract alias alignof annotation as asm begin break case class def enum extend false fun if include
      initialize instance_alignof instance_sizeof is_a lib macro module next nil offsetof out pointerof
      previous_def private protected require responds_to return select self sizeof struct super true typeof
      unless until while with yield
    ])

    # Cannot be a column of a scaffold or an API.
    LIST_FOR_SCAFFOLD_COLUMN = Set(String).new(%w[
      abstract alias alignof annotation as asm begin break case class def enum extend false fun if include
      initialize instance_alignof instance_sizeof is_a lib macro module next nil offsetof out pointerof
      previous_def private protected require responds_to return select self sizeof struct super true typeof
      unless until while with yield
    ])

    # Cannot be a reference of a model.
    LIST_FOR_MODEL_REFERENCE = Set(String).new(%w[
      abstract alias alignof annotation as asm begin break case class def do else elsif end ensure enum extend
      fun if in include initialize instance_alignof instance_sizeof lib macro module next nil offsetof out
      pointerof previous_def private protected require rescue return select sizeof struct super then type
      typeof union unless until when while with
    ])

    # Cannot be a reference of a scaffold or an API.
    LIST_FOR_SCAFFOLD_REFERENCE = Set(String).new(%w[
      abstract alias alignof annotation as asm begin break case class def do else elsif end ensure enum extend
      fun if in include initialize instance_alignof instance_sizeof lib macro module next nil offsetof out
      pointerof previous_def private protected require rescue return select sizeof struct super then type
      typeof union unless until when while with
    ])

    # Cannot be a field of a schema.
    LIST_FOR_SCHEMA_FIELD = Set(String).new(%w[
      as class initialize
    ])

    # Cannot be an action of a controller.
    LIST_FOR_ACTION = Set(String).new(%w[
      as class initialize
    ])

    # Cannot be an action of a mailer.
    LIST_FOR_MAILER_ACTION = Set(String).new

    # Cannot be the name of what `amber generate model` writes.
    LIST_FOR_MODEL_NAME = Set(String).new(%w[
      a abstract alias alignof annotation as asm begin break case class colorize def do else elsif end ensure
      enum extend false fun hash if in include instance_alignof instance_sizeof lib macro module next nil
      offsetof pointerof private protected require rescue return select self sizeof struct t then true typeof
      union unless until when while with y yield
    ])

    # Cannot be the name of what `amber generate scaffold` writes.
    LIST_FOR_SCAFFOLD_NAME = Set(String).new(%w[
      a abstract alias alignof annotation as asm begin break case class colorize context def do else elsif end
      ensure enum extend false filters flash fun hash if in include instance_alignof instance_sizeof lib macro
      module next nil offsetof original_params out params pointerof private protected request_data require
      rescue response return select self sizeof struct super t then true typeof uninitialized union unless
      until validated_schema validation_result when while with y yield
    ])

    # Cannot be the name of what `amber generate api` writes.
    LIST_FOR_API_NAME = Set(String).new(%w[
      a abstract alias alignof annotation as asm begin break case class colorize def do else elsif end ensure
      enum extend false fun hash if in include instance_alignof instance_sizeof lib macro module next nil
      offsetof out params pointerof private protected require rescue return select self sizeof struct t then
      true typeof union unless until when while with y yield
    ])

    # Cannot be the name of what `amber generate auth` writes.
    LIST_FOR_AUTH_NAME = Set(String).new(%w[
      a abstract alias alignof annotation as asm begin break case class colorize context def do else elsif end
      ensure enum extend false flash fun hash if in include instance_alignof instance_sizeof lib macro module
      next nil offsetof out params pointerof private protected require rescue response return select self
      sizeof struct t then true typeof uninitialized union unless until when while with y yield
    ])

    # Cannot be the name of what `amber generate job` writes.
    LIST_FOR_JOB_NAME = Set(String).new(%w[
      class colorize enum hash nil struct t union
    ])
  end
end
