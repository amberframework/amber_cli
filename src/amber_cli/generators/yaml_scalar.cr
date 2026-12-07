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
    # Answers *value* as a double-quoted YAML scalar on one line, ready to be a
    # key or to follow a `key: ` in a generated file.
    #
    # The YAML library folds a long scalar, and only at a space, so each run of
    # text between spaces is written by itself and the runs are joined again.
    def self.quote(value : String) : String
      %("#{value.split(' ').join(' ') { |text| escape(text) }}")
    end

    private def self.escape(text : String) : String
      document = YAML.build do |yaml|
        yaml.scalar(text, style: YAML::ScalarStyle::DOUBLE_QUOTED)
      end
      document.lchop("--- ").chomp.lchop('"').rchop('"')
    end
  end
end
