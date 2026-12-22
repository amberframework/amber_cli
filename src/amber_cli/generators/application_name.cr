module AmberCLI::Generators
  # The rule an application name meets before `amber new` writes anything. The
  # name becomes the shard, its target, its source file, the settings `name`,
  # the session cookie and, as `<name>_development`, `<name>_test` and
  # `<name>_production`, its database names, so it holds only characters each of
  # those accepts.
  module ApplicationName
    ACCEPTED_FORMAT = /\A[A-Za-z][A-Za-z0-9_-]*\z/

    # Answers why *name* cannot name an application, or nil when it can.
    #
    # ```
    # ApplicationName.problem_with("my_blog") # => nil
    # ApplicationName.problem_with("Shop #1") # => %("Shop #1" cannot name an application: ...)
    # ```
    def self.problem_with(name : String) : String?
      return nil if name.matches?(ACCEPTED_FORMAT)

      "#{name.inspect} cannot name an application: use letters, digits, underscores (_) and " \
      "dashes (-), starting with a letter. The name also names the app's databases."
    end
  end
end
