require "./index_models"
require "./list_project_source_paths"
require "./parse_api_type_name"
require "./resolve_api_query"

module AmberLSP::Lookup
  # Decides whether a query about a shard or standard library type can be
  # answered without the project's own index.
  #
  # It can when the other layers hold the answer and no project source declares
  # or reopens the type or anything it inherits from. The check reads the sources
  # as they are now. It errs toward building the project layer: any mention of a
  # matching declaration counts, also in a comment or in another namespace, and so
  # does any type declared under a name a macro builds. It reads the project's own
  # sources only, so it does not see a shard's macro reopen a type the project
  # passes to it.
  class DetermineWhetherQueryNeedsProjectLayer
    DECLARATION_KEYWORDS    = "class|struct|module|enum|lib|union|annotation|alias|record|def"
    MACRO_NAMED_DECLARATION = /\b(?:class|struct|module|enum|lib|union|annotation|alias|record)\s+[\w:]*\{[{%]|\bdef\s+[\w:]*\{\{[^}]*\}\}[\w:]*\./

    # *list_of_other_layers* holds the shard and standard library layers that
    # would answer *query* without the project's.
    def initialize(@query : String, @list_of_other_layers : Array(APIIndexLayer), @root_path : String)
    end

    # Returns true when the project layer could change the answer.
    def perform : Bool
      resolution = ResolveAPIQuery.new(@query, @list_of_other_layers).perform
      return true if resolution.resolution_kind.in?("unknown", "bare_method")
      return true if resolution.type_summary.nil? && resolution.list_of_methods.empty?

      project_may_declare?(names_the_answer_depends_on)
    rescue IO::Error
      true
    end

    # The receiver, and everything it inherits from, includes or extends, as far
    # as the other layers record it: a parent in another layer, or a module a
    # parent includes, can hold the method too.
    private def names_the_answer_depends_on : Array(String)
      list_of_types_by_name = types_of_other_layers_by_name
      seen_names = Set(String).new
      list_of_pending_names = [base_name(@query.strip.sub(/[#.][^#.]+\z/, ""))]
      while name = list_of_pending_names.pop?
        next unless seen_names.add?(name)

        list_of_types_by_name[name]?.try &.each do |type|
          {type.list_of_ancestor_names, type.list_of_included_module_names, type.list_of_extended_module_names}.each do |list_of_names|
            list_of_names.each { |related_name| list_of_pending_names << base_name(related_name) }
          end
        end
      end
      seen_names.map { |name| name.split("::").last }.uniq!
    end

    private def types_of_other_layers_by_name : Hash(String, Array(APIIndexType))
      list_of_types_by_name = Hash(String, Array(APIIndexType)).new { |types, name| types[name] = [] of APIIndexType }
      @list_of_other_layers.each do |layer|
        layer.list_of_types.each { |type| list_of_types_by_name[base_name(type.name)] << type }
      end
      list_of_types_by_name
    end

    private def project_may_declare?(list_of_names : Array(String)) : Bool
      declaration = /\b(?:#{DECLARATION_KEYWORDS})\s+(?:::)?(?:\w+::)*(?:#{list_of_names.map { |name| Regex.escape(name) }.join('|')})\b/
      ListProjectSourcePaths.new(@root_path).perform.any? do |path|
        source = File.read(path)
        declaration.matches?(source) || MACRO_NAMED_DECLARATION.matches?(source)
      end
    end

    private def base_name(name : String) : String
      ParseAPITypeName.new(name.lchop("::")).perform.base_name
    end
  end
end
