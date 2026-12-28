module AmberCLI
  # What the first word after `amber` asks for.
  enum FirstWord : UInt8
    Help
    Version
    Command

    # Reads the first word of *args*. No word at all asks for the help.
    def self.of(args : Array(String)) : FirstWord
      case args.first?
      when nil, "--help", "-h", "help"  then Help
      when "--version", "-v", "version" then Version
      else                                   Command
      end
    end
  end
end
