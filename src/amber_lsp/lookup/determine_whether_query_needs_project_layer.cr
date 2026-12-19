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
    MACRO_NAMED_DECLARATION = /\b(?:class|struct|module|enum|lib|union|annotation|alias|record)\s+[\w:]*\{[{%]/

    def initialize(@query : String, @list_of_other_layers : Array(APIIndexLayer), @root_path : String)
    end

    def perform : Bool
      resolution = ResolveAPIQuery.new(@query, @list_of_other_layers).perform
      return true if resolution.resolution_kind.in?("unknown", "bare_method")
      return true if resolution.type_summary.nil? && resolution.list_of_methods.empty?

      project_may_declare?(names_the_answer_depends_on)
    rescue IO::Error
      true
    end

    private def names_the_answer_depends_on : Array(String)
      receiver_name = base_name(@query.strip.sub(/[#.][^#.]+\z/, ""))
      list_of_names = [receiver_name]
      @list_of_other_layers.each do |layer|
        layer.list_of_types.each do |type|
          next unless base_name(type.name) == receiver_name

          list_of_names.concat(type.list_of_ancestor_names)
          list_of_names.concat(type.list_of_included_module_names)
          list_of_names.concat(type.list_of_extended_module_names)
        end
      end
      list_of_names.map { |name| base_name(name).split("::").last }.uniq!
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
