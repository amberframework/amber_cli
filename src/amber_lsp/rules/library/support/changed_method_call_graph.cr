require "set"

module AmberLSP::Rules::Library::Support
  # Indexes calls between methods declared on a type and its ancestors.
  class ChangedMethodCallGraph
    # Initializes the graph from method definitions and type ancestry across source files.
    def initialize(
      @list_of_method_definitions : ListOfMethodDefinitions,
      @type_inheritance_graph : TypeInheritanceGraph = TypeInheritanceGraph.new,
    )
      @list_of_callers_by_call_key = Hash(String, ListOfMethodDefinitions).new
      @list_of_caller_identities_by_call_key = Hash(String, Set(String)).new
      index_method_callers
    end

    # Returns methods on the same type, and on ancestors for a protected override,
    # that call *method_definition*.
    def callers_for(method_definition : MethodDefinition) : ListOfMethodDefinitions
      list_of_callers = [] of MethodDefinition
      set_of_seen_identities = Set(String).new
      append_callers_for_key(method_definition.method_key, list_of_callers, set_of_seen_identities)

      if method_definition.visibility.protected?
        method_kind = method_definition.class_method? ? "class" : "instance"
        @type_inheritance_graph.ancestors_of(
          method_definition.owner_type_name,
          include_mixins: !method_definition.class_method?,
        ).each do |ancestor_type_name|
          ancestor_key = "#{ancestor_type_name}::#{method_kind}::#{method_definition.method_name}"
          append_callers_for_key(ancestor_key, list_of_callers, set_of_seen_identities)
        end
      end

      list_of_callers
    end

    private def index_method_callers : Nil
      @list_of_method_definitions.each do |caller_definition|
        caller_definition.list_of_called_method_names.each do |called_method_name|
          call_key = call_key_for(caller_definition, called_method_name)
          add_caller(call_key, caller_definition)
        end
      end
    end

    private def call_key_for(method_definition : MethodDefinition, method_name : String) : String
      method_kind = method_definition.class_method? ? "class" : "instance"
      "#{method_definition.owner_type_name}::#{method_kind}::#{method_name}"
    end

    private def add_caller(call_key : String, caller_definition : MethodDefinition) : Nil
      list_of_identities = @list_of_caller_identities_by_call_key[call_key]?
      unless list_of_identities
        list_of_identities = Set(String).new
        @list_of_caller_identities_by_call_key[call_key] = list_of_identities
      end
      return if list_of_identities.includes?(caller_definition.definition_identity)

      list_of_identities << caller_definition.definition_identity
      list_of_callers = @list_of_callers_by_call_key[call_key]?
      unless list_of_callers
        list_of_callers = [] of MethodDefinition
        @list_of_callers_by_call_key[call_key] = list_of_callers
      end
      list_of_callers << caller_definition
    end

    private def append_callers_for_key(
      call_key : String,
      list_of_callers : ListOfMethodDefinitions,
      set_of_seen_identities : Set(String),
    ) : Nil
      return unless callers_for_key = @list_of_callers_by_call_key[call_key]?

      callers_for_key.each do |caller_definition|
        identity = caller_definition.definition_identity
        next if set_of_seen_identities.includes?(identity)

        set_of_seen_identities << identity
        list_of_callers << caller_definition
      end
    end
  end
end
