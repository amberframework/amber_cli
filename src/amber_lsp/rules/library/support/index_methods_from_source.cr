require "compiler/crystal/syntax"
require "set"

module AmberLSP::Rules::Library::Support
  # Indexes method definitions, visibility, behavior, and calls from one source file.
  class IndexMethodsFromSource < Crystal::Visitor
    getter list_of_method_definitions = [] of MethodDefinition
    getter set_of_type_names = Set(String).new
    getter list_of_superclass_references = [] of TypeAncestorReference
    getter list_of_mixin_references = [] of TypeAncestorReference

    # Initializes the indexer with source, path, and changed-line information.
    # *set_of_base_method_code* holds the code identities of the file's methods at
    # the merge base; it is empty when there is no base file to compare against.
    def initialize(
      @root_node : Crystal::ASTNode,
      @relative_path : String,
      @source_code : String,
      @changed_lines : GitChangedLines,
      @set_of_base_method_code : SetOfMethodCode = SetOfMethodCode.new,
    )
      @source_annotations = ReadSourceAnnotations.new(@source_code)
      @list_of_enclosing_type_names = [] of String
      @list_of_type_visibility = [] of Bool
      @list_of_type_nodoc = [] of Bool
    end

    # Collects method definitions from *root_node*.
    def perform : ListOfMethodDefinitions
      @root_node.accept(self)
      list_of_method_definitions
    end

    # :nodoc:
    def visit(node : Crystal::ASTNode) : Bool
      true
    end

    # Applies explicit visibility before visiting its declaration.
    def visit(node : Crystal::VisibilityModifier) : Bool
      expression = node.exp
      if expression.is_a?(Crystal::Def) || expression.is_a?(Crystal::ClassDef) ||
         expression.is_a?(Crystal::ModuleDef) || expression.is_a?(Crystal::EnumDef)
        expression.visibility = node.modifier
      end
      true
    end

    # Tracks class and module names, inheritance edges, visibility, and nodoc state.
    def visit(node : Crystal::ClassDef | Crystal::ModuleDef | Crystal::EnumDef) : Bool
      enclosing_scopes = @list_of_enclosing_type_names.dup
      type_name = full_type_name(node.name)
      @set_of_type_names << type_name
      if node.is_a?(Crystal::ClassDef)
        if superclass_path = ancestor_path_from(node.superclass)
          @list_of_superclass_references << TypeAncestorReference.new(
            type_name,
            superclass_path.names.join("::"),
            superclass_path.global?,
            enclosing_scopes,
          )
        end
      end
      @list_of_enclosing_type_names << type_name
      @list_of_type_visibility << node.visibility.public?
      has_nodoc = node.location.try { |location| @source_annotations.has_nodoc_comment_at?(location.line_number) } || false
      @list_of_type_nodoc << has_nodoc
      true
    end

    # Records an included module as a mixin ancestor of the current type.
    def visit(node : Crystal::Include) : Bool
      if owner_type_name = @list_of_enclosing_type_names.last?
        if included_path = ancestor_path_from(node.name)
          @list_of_mixin_references << TypeAncestorReference.new(
            owner_type_name,
            included_path.names.join("::"),
            included_path.global?,
            @list_of_enclosing_type_names.dup,
          )
        end
      end
      true
    end

    # Leaves the current type after its definitions are indexed.
    def end_visit(node : Crystal::ClassDef | Crystal::ModuleDef | Crystal::EnumDef) : Nil
      @list_of_enclosing_type_names.pop
      @list_of_type_visibility.pop
      @list_of_type_nodoc.pop
    end

    # Indexes a method and its receiverless or self calls.
    def visit(method_node : Crystal::Def) : Bool
      list_of_method_definitions << method_definition_for(method_node)
      true
    end

    private def method_definition_for(method_node : Crystal::Def) : MethodDefinition
      location = method_node.location
      end_location = method_node.end_location
      method_changed = if location && end_location
                         @changed_lines.includes_any?(
                           @relative_path,
                           location.line_number,
                           end_location.line_number,
                         )
                       else
                         false
                       end
      owner_type_name = @list_of_enclosing_type_names.last? || "Object"
      method_changed = false if method_changed && same_code_at_base?(owner_type_name, method_node)
      has_nodoc_method = location.try { |method_location| @source_annotations.has_nodoc_comment_at?(method_location.line_number) } || false
      has_public_type = @list_of_type_visibility.all? { |has_public_visibility| has_public_visibility }
      has_nodoc_type = @list_of_type_nodoc.any? { |type_has_nodoc| type_has_nodoc }
      list_of_called_method_names = CollectCallsWithinMethodBody.new(method_node.body).perform
      method_has_behavior = CheckMethodForBehavior.new(method_node.body).perform?

      MethodDefinition.new(
        owner_type_name,
        method_node.name,
        method_node.visibility,
        @relative_path,
        @source_code,
        method_node,
        list_of_called_method_names,
        !method_node.receiver.nil?,
        method_changed,
        method_has_behavior,
        has_public_type,
        has_nodoc_type,
        has_nodoc_method,
      )
    end

    # An added line inside the method changed only comments or layout when the
    # base file has a method with the same identity and parsed code.
    private def same_code_at_base?(owner_type_name : String, method_node : Crystal::Def) : Bool
      @set_of_base_method_code.includes?(MethodDefinition.code_identity_for(owner_type_name, method_node))
    end

    private def ancestor_path_from(node : Crystal::ASTNode?) : Crystal::Path?
      return node if node.is_a?(Crystal::Path)
      if node.is_a?(Crystal::Generic)
        name_node = node.name
        return name_node if name_node.is_a?(Crystal::Path)
      end
      nil
    end

    private def full_type_name(name_path : Crystal::Path) : String
      path_name = name_path.names.join("::")
      return path_name if name_path.global?
      return path_name if @list_of_enclosing_type_names.empty?

      enclosing_type_name = @list_of_enclosing_type_names.last
      return path_name if path_name.starts_with?("#{enclosing_type_name}::")

      "#{enclosing_type_name}::#{path_name}"
    end
  end
end
