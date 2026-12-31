require "grant"

# Models as the generators write them, to ask Grant itself which names a column
# or a reference defines and which names a model has already.
class GrantModelNamesOwner < Grant::Base
  connection primary
  table grant_model_names_owners
  column id : Int64, primary: true
end

class GrantModelNamesPlain < Grant::Base
  connection primary
  table grant_model_names_plains
  column id : Int64, primary: true
  timestamps
end

class GrantModelNamesColumns < Grant::Base
  connection primary
  table grant_model_names_columns
  column id : Int64, primary: true
  column probed : String?
  column required_probed : String
  timestamps
end

class GrantModelNamesReferences < Grant::Base
  connection primary
  table grant_model_names_references
  column id : Int64, primary: true
  belongs_to :probed, class_name: GrantModelNamesOwner
  timestamps
end

# A method takes the place of another when both answer the same call, so each
# name is kept with its ending, and only when it can be called as a column's
# accessors are: without an argument or, for `name=`, with one; never with a
# block.
module ProbeGrantModelNames
  # The methods of a generated model without fields, as `{name, comes from Grant}`.
  def self.methods_of_a_model : Array({String, Bool})
    found_methods = [] of {String, Bool}
    {% for owner in [GrantModelNamesPlain] + GrantModelNamesPlain.ancestors %}
      {% for definition in owner.methods %}
        {% required_count = 0 %}
        {% for argument, index in definition.args %}
          {% required_count += 1 if argument.default_value.is_a?(Nop) && index != definition.splat_index %}
        {% end %}
        {% if definition.name.ends_with?("=") ? required_count == 1 : required_count == 0 %}
          {% if !definition.accepts_block? && !owner.name.starts_with?("Spec::") && definition.name =~ /\A[a-z]\w*[?!=]?\z/ && !(definition.name =~ /\Ashould(_not)?\z/) %}
            found_methods << { {{definition.name.stringify}}, {{owner == GrantModelNamesPlain || owner.name.starts_with?("Grant::")}} }
          {% end %}
        {% end %}
      {% end %}
    {% end %}
    found_methods.uniq!
  end

  # The instance variables of a generated model without fields.
  def self.variables_of_a_model : Array(String)
    {{ GrantModelNamesPlain.instance_vars.map(&.name.stringify) }}
  end

  # The constants that a name inside a model means before one of the
  # application: `belongs_to :type` finds the `Type` of Grant.
  def self.constants_of_a_model : Array(String)
    {{ ([GrantModelNamesPlain] + GrantModelNamesPlain.ancestors).map(&.constants.map(&.stringify)).reduce([] of StringLiteral) { |all, names| all + names }.uniq }}
      .select(&.matches?(/\A[A-Z][A-Za-z0-9]*\z/)).sort!
  end

  # What `column NAME` defines, with `*` for the name.
  def self.accessors_of_a_column : Array(String)
    (accessors_in({{ GrantModelNamesColumns.methods.map(&.name.stringify) }})).uniq!.sort!
  end

  # What `belongs_to :NAME` defines besides its `NAME_id` column.
  def self.accessors_of_a_reference : Array(String)
    accessors_in({{ GrantModelNamesReferences.methods.map(&.name.stringify) }}).reject!(&.includes?("*_id")).uniq!.sort!
  end

  private def self.accessors_in(list_of_names : Array(String)) : Array(String)
    list_of_names.compact_map do |method_name|
      next if method_name.starts_with?('_') || !method_name.includes?("probed")
      method_name.sub("required_probed", "*").sub("probed", "*")
    end
  end
end
