module AmberLSP::Rules::Library::Support
  # Decides which names say too little about what they hold. The rule
  # `library/vague-internal-name` reports them, and `amber generate` keeps them
  # out of the code it writes.
  module VagueName
    LIST_OF_VAGUE_NAMES = %w[tmp temp val vals res ret retval obj arr ary lst str num idx info data item items stuff thing things m x y z]

    # The one-letter names that are clear, as the counters of loops.
    LIST_OF_LOOP_COUNTERS = %w[i j k]

    # Returns whether *name* is a vague name. A name that starts with an
    # underscore marks a value nobody uses, so it is not one.
    def self.vague?(name : String) : Bool
      return false if name.starts_with?("_")
      return true if LIST_OF_VAGUE_NAMES.includes?(name)

      name.size == 1 && !LIST_OF_LOOP_COUNTERS.includes?(name)
    end
  end
end
