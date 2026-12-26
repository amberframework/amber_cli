require "set"

module AmberLSP::Rules::Library::Support
  # Holds one unresolved superclass or included-module reference from source.
  struct TypeAncestorReference
    getter owner_type_name : String
    getter referenced_name : String
    getter? global = false
    getter list_of_enclosing_scopes : ListOfStrings

    # Initializes the reference with its owner type, raw path, and lexical scope.
    def initialize(
      @owner_type_name : String,
      @referenced_name : String,
      @global : Bool,
      @list_of_enclosing_scopes : ListOfStrings,
    )
    end
  end

  # Resolves superclass and mixin ancestry across source files in one project.
  class TypeInheritanceGraph
    # Initializes an empty inheritance graph.
    def initialize
      @list_of_superclasses_by_type = Hash(String, ListOfStrings).new
      @list_of_mixins_by_type = Hash(String, ListOfStrings).new
    end

    # Initializes the graph by resolving *list_of_superclass_references* and
    # *list_of_mixin_references* against *set_of_type_names*.
    def initialize(
      set_of_type_names : Set(String),
      list_of_superclass_references : Array(TypeAncestorReference),
      list_of_mixin_references : Array(TypeAncestorReference),
    )
      @list_of_superclasses_by_type = Hash(String, ListOfStrings).new
      @list_of_mixins_by_type = Hash(String, ListOfStrings).new
      record_references(@list_of_superclasses_by_type, set_of_type_names, list_of_superclass_references)
      record_references(@list_of_mixins_by_type, set_of_type_names, list_of_mixin_references)
    end

    # Returns all reachable ancestor type names of *type_name* in breadth-first order.
    def ancestors_of(type_name : String, include_mixins : Bool) : ListOfStrings
      list_of_ancestors = [] of String
      set_of_visited_types = Set(String).new
      set_of_visited_types << type_name
      list_of_pending_types = [type_name]
      queue_index = 0_u32

      while queue_index < list_of_pending_types.size.to_u32
        current_type_name = list_of_pending_types[queue_index]
        queue_index += 1_u32

        direct_ancestors_for(current_type_name, include_mixins).each do |ancestor_type_name|
          next if set_of_visited_types.includes?(ancestor_type_name)

          set_of_visited_types << ancestor_type_name
          list_of_ancestors << ancestor_type_name
          list_of_pending_types << ancestor_type_name
        end
      end

      list_of_ancestors
    end

    private def direct_ancestors_for(type_name : String, include_mixins : Bool) : ListOfStrings
      list_of_direct_ancestors = [] of String
      if list_of_superclasses = @list_of_superclasses_by_type[type_name]?
        list_of_direct_ancestors.concat(list_of_superclasses)
      end
      if include_mixins
        if list_of_mixins = @list_of_mixins_by_type[type_name]?
          list_of_direct_ancestors.concat(list_of_mixins)
        end
      end
      list_of_direct_ancestors
    end

    private def record_references(
      target_map : Hash(String, ListOfStrings),
      set_of_type_names : Set(String),
      list_of_references : Array(TypeAncestorReference),
    ) : Nil
      list_of_references.each do |reference|
        resolved_name = resolve_reference_name(reference, set_of_type_names)
        next if resolved_name == reference.owner_type_name

        list_of_parents = target_map[reference.owner_type_name]?
        unless list_of_parents
          list_of_parents = [] of String
          target_map[reference.owner_type_name] = list_of_parents
        end
        list_of_parents << resolved_name unless list_of_parents.includes?(resolved_name)
      end
    end

    private def resolve_reference_name(
      reference : TypeAncestorReference,
      set_of_type_names : Set(String),
    ) : String
      raw_name = reference.referenced_name
      return raw_name if reference.global?

      current_scope = reference.list_of_enclosing_scopes.last?
      if current_scope && !current_scope.empty?
        prefix = current_scope
        loop do
          candidate_name = "#{prefix}::#{raw_name}"
          return candidate_name if set_of_type_names.includes?(candidate_name)

          separator_index = prefix.rindex("::")
          break unless separator_index && separator_index > 0

          prefix = prefix[0, separator_index]
        end
      end

      return raw_name if set_of_type_names.includes?(raw_name)
      return raw_name unless current_scope && !current_scope.empty?

      raw_name.starts_with?("#{current_scope}::") ? raw_name : "#{current_scope}::#{raw_name}"
    end
  end
end
