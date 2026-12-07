require "yaml"

module AmberCLI::Generators
  # Writes one value into generated YAML text through the YAML library, so the
  # value reads back as itself: a `: `, `#`, quote or line break in it stays
  # part of the one value.
  #
  # ```
  # "name: #{YAMLScalar.quote("my_blog")}"         # => name: "my_blog"
  # "name: #{YAMLScalar.quote("Shop #1")}"         # => name: "Shop #1"
  # "name: #{YAMLScalar.quote("My App: Staging")}" # => name: "My App: Staging"
  # ```
  module YAMLScalar
    # Answers *value* as a double-quoted YAML scalar, ready to follow a `key: `
    # in a generated file.
    def self.quote(value : String) : String
      document = YAML.build do |yaml|
        yaml.scalar(value, style: YAML::ScalarStyle::DOUBLE_QUOTED)
      end
      document.lchop("--- ").chomp
    end
  end
end
