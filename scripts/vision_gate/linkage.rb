# Linkage checks for the vision gate: which shared libraries a binary links and
# how many symbols it imports from each of the seven C library families.
#
# Standard library only, and Ruby 2.6 compatible (macOS runners use system Ruby).
#
# Run it on its own:
#   ruby scripts/vision_gate/linkage.rb --kind app|tool|compiler BINARY [EVIDENCE_DIR]
# It prints the report and exits 0 when the binary passes, 1 when it fails.
require "open3"
require "fileutils"

module VisionGate
  module Linkage
    # Each family is counted separately. Patterns match the start of the symbol
    # name; on macOS every C symbol carries one extra leading underscore.
    FAMILIES = [
      ["pcre2", "pcre2_"],
      ["libyaml", "yaml_"],
      ["zlib", "(?:inflate|deflate|crc32|adler32|gz)"],
      ["libiconv", "(?:libiconv|iconv)"],
      ["gmp", "__gmp"],
      ["openssl", "(?:SSL_|EVP_|OPENSSL_|CRYPTO_|ERR_)"],
      ["libsqlite3", "sqlite3_"],
    ].freeze

    MACOS_APP_LIBRARIES = ["/usr/lib/libSystem.B.dylib"].freeze

    # Linux libraries an app may link: libc, libm, libgcc_s, the loader and the vDSO.
    LINUX_APP_LIBRARY_PATTERNS = [
      /\Alinux-vdso\.so\.\d+\z/,
      /\Alibc\.so\.6\z/,
      /\Alibm\.so\.6\z/,
      /\Alibgcc_s\.so\.1\z/,
      /\Ald-linux(?:-[a-z0-9_-]+)?\.so\.\d+\z/,
    ].freeze

    # The compiler may also link LLVM, the C++ runtime and libffi. Nothing else:
    # in particular libz, even when it is there for LLVM's sake, is a failure.
    COMPILER_EXTRA_LIBRARY_PATTERNS = [
      /\AlibLLVM(?:[-.].*)?\.(?:so|dylib)(?:\.[0-9.]+)?\z/,
      /\AlibLLVM\.so(?:\.[0-9.]+)?\z/,
      /\Alibc\+\+(?:abi)?\.(?:1\.)?(?:so|dylib)(?:\.[0-9.]+)?\z/,
      /\Alibc\+\+\.1\.dylib\z/,
      /\Alibstdc\+\+\.so(?:\.[0-9.]+)?\z/,
      /\Alibffi(?:\.\d+)?\.(?:so|dylib)(?:\.[0-9.]+)?\z/,
    ].freeze

    module_function

    def macos?
      RUBY_PLATFORM.include?("darwin")
    end

    def run(*command)
      output, status = Open3.capture2e(*command)
      [output, status.success?]
    rescue SystemCallError => error
      ["#{command.first}: #{error.message}", false]
    end

    # Follows symlinks and wrapper scripts (`exec "/path/to/binary"`) to the real
    # executable, and returns the list of paths walked.
    def resolve_executable(path)
      walked = []
      current = path
      12.times do
        current = File.realpath(current)
        walked << current
        head = File.open(current, "rb") { |file| file.read(4096) } || ""
        break unless head.start_with?("#!")
        text = File.read(current)
        target = text[/exec\s+"([^"]+)"/, 1] || text[/exec\s+'([^']+)'/, 1] || text[/exec\s+(\/\S+)/, 1]
        break unless target
        current = target
      end
      walked
    end

    def file_description(binary)
      run("file", "-b", binary).first.strip
    end

    def statically_linked?(binary)
      return false if macos?
      description = file_description(binary)
      description.include?("statically linked") || description.include?("static-pie linked")
    end

    # Libraries the binary itself names (otool -L, or the ELF NEEDED entries).
    def direct_libraries(binary)
      if macos?
        output, ok = run("otool", "-L", binary)
        lines = output.lines.drop(1).map(&:strip).reject(&:empty?)
        [lines.map { |line| line.split(" (").first }, output, ok]
      else
        output, ok = run("readelf", "-d", binary)
        names = output.lines.map { |line| line[/\(NEEDED\).*\[(.+)\]/, 1] }.compact
        [names, output, ok]
      end
    end

    # On Linux, the libraries the loader maps (ldd: the whole closure).
    def loaded_libraries(binary)
      output, ok = run("ldd", binary)
      if output.include?("not a dynamic executable") || output.include?("statically linked")
        return [[], output, true]
      end
      names = output.lines.map do |line|
        token = line.strip.split(/\s+/).first
        next nil if token.nil? || token.empty?
        File.basename(token)
      end.compact
      [names, output, ok]
    end

    def undefined_symbols(binary)
      output, ok = run("nm", "-u", binary)
      symbols = output.lines.map { |line| line.strip.split(/\s+/).last }.compact
      symbols = symbols.map { |symbol| symbol.sub(/@.*\z/, "") }.reject(&:empty?)
      [symbols, output, ok]
    end

    def defined_symbols(binary)
      output, = run("nm", binary)
      output.lines.map do |line|
        fields = line.strip.split(/\s+/)
        next nil if fields.size < 3 || fields[-2] == "U"
        fields.last.sub(/@.*\z/, "")
      end.compact
    end

    def family_regex(pattern)
      prefix = macos? ? "_" : ""
      Regexp.new("\\A#{prefix}#{pattern}")
    end

    def family_counts(symbols)
      FAMILIES.map do |name, pattern|
        regex = family_regex(pattern)
        [name, symbols.count { |symbol| symbol =~ regex }]
      end.to_h
    end

    def library_allowed?(name, kind)
      if macos?
        return true if MACOS_APP_LIBRARIES.include?(name)
        return false unless kind == :compiler
        COMPILER_EXTRA_LIBRARY_PATTERNS.any? { |pattern| File.basename(name) =~ pattern }
      else
        base = File.basename(name)
        return true if LINUX_APP_LIBRARY_PATTERNS.any? { |pattern| base =~ pattern }
        return false unless kind == :compiler
        COMPILER_EXTRA_LIBRARY_PATTERNS.any? { |pattern| base =~ pattern }
      end
    end

    # kind: :app (generated apps, amber, minecart) or :compiler (crystal-alpha).
    # Returns a hash with :pass, :libraries, :counts, :problems and evidence text.
    def check(binary, kind, evidence_dir = nil)
      kind = :app if kind == :tool
      result = { binary: binary, kind: kind, problems: [] }
      unless File.file?(binary)
        result[:problems] << "no binary at #{binary}"
        result[:pass] = false
        return result
      end
      result[:description] = file_description(binary)
      result[:static] = statically_linked?(binary)
      direct, direct_text, direct_ok = direct_libraries(binary)
      result[:direct_libraries] = direct
      result[:problems] << "could not list libraries" unless direct_ok

      if macos?
        result[:libraries] = direct
        if kind == :app && direct != MACOS_APP_LIBRARIES
          result[:problems] << "links #{direct.join(", ")}; only /usr/lib/libSystem.B.dylib is allowed"
        end
        if kind == :compiler && !direct.include?("/usr/lib/libSystem.B.dylib")
          result[:problems] << "does not link /usr/lib/libSystem.B.dylib"
        end
        listing_text = direct_text
      else
        loaded, listing_text, = loaded_libraries(binary)
        result[:libraries] = result[:static] ? [] : loaded
        if kind == :compiler
          # The compiler is judged by the libraries it names itself; ldd's closure
          # (what LLVM pulls in) is kept as evidence.
          result[:libraries] = direct
        end
      end
      disallowed = result[:libraries].reject { |name| library_allowed?(name, kind) }
      unless disallowed.empty?
        result[:problems] << "links disallowed libraries: #{disallowed.join(", ")}"
      end
      if result[:libraries].any? { |name| File.basename(name) =~ /\Alibz\b/ }
        result[:problems] << "links libz"
      end

      # On Linux a binary must load its libraries from the system: no RPATH or
      # RUNPATH (the Homebrew compiler wrapper can write one pointing into
      # Homebrew), and the system loader as its interpreter. The compiler is
      # exempt: it ships only as a Homebrew bottle, which links that way.
      unless macos? || result[:static] || kind == :compiler
        dynamic_text, = run("readelf", "-d", binary)
        search_paths = dynamic_text.lines.map { |line| line[/\((?:RPATH|RUNPATH)\).*\[(.+)\]/, 1] }.compact
        result[:search_paths] = search_paths
        result[:problems] << "carries a library search path: #{search_paths.join(", ")}" unless search_paths.empty?
        headers_text, = run("readelf", "-l", binary)
        interpreter = headers_text[/program interpreter: ([^\]]+)\]/, 1]
        result[:interpreter] = interpreter
        unless interpreter && interpreter =~ %r{\A/lib(?:64)?/ld-linux[-a-z0-9_]*\.so\.\d+\z}
          result[:problems] << "interpreter #{interpreter.inspect} is not the system loader"
        end
      end

      symbols, nm_text, nm_ok = undefined_symbols(binary)
      result[:problems] << "nm -u failed" unless nm_ok
      result[:counts] = family_counts(symbols)
      result[:counts].each do |family, count|
        result[:problems] << "#{count} #{family} imports" if count > 0
      end
      # A C library linked statically shows up as defined symbols, not imports
      # (a static binary imports nothing at all). The bar is zero native
      # libraries, linked dynamically or statically, so any count above 0 fails.
      result[:embedded_counts] = family_counts(defined_symbols(binary))
      result[:embedded_counts].each do |family, count|
        result[:problems] << "#{count} #{family} symbols linked in statically" if count > 0
      end
      result[:pass] = result[:problems].empty?

      if evidence_dir
        FileUtils.mkdir_p(evidence_dir)
        name = File.basename(binary)
        File.write(File.join(evidence_dir, "#{name}.libraries.txt"), macos? ? direct_text : "#{listing_text}\n# readelf -d NEEDED\n#{direct.join("\n")}\n")
        File.write(File.join(evidence_dir, "#{name}.nm-u.txt"), nm_text)
        File.write(File.join(evidence_dir, "#{name}.linkage.txt"), report(result))
      end
      result
    end

    def counts_text(counts)
      counts.map { |family, count| "#{family}=#{count}" }.join(" ")
    end

    def report(result)
      lines = []
      lines << "binary=#{result[:binary]}"
      lines << "kind=#{result[:kind]}"
      lines << "file=#{result[:description]}"
      lines << "static=#{result[:static] ? "yes" : "no"}"
      lines << "libraries=#{(result[:libraries] || []).join(", ")}"
      lines << "direct_libraries=#{(result[:direct_libraries] || []).join(", ")}"
      lines << "interpreter=#{result[:interpreter]}" if result[:interpreter]
      lines << "search_paths=#{result[:search_paths].join(", ")}" if result[:search_paths]
      lines << "imports #{counts_text(result[:counts] || {})}"
      lines << "embedded_symbols #{counts_text(result[:embedded_counts])}" if result[:embedded_counts]
      result[:problems].each { |problem| lines << "problem=#{problem}" }
      lines << "linkage=#{result[:pass] ? "PASS" : "FAIL"}"
      lines.join("\n") + "\n"
    end
  end
end

if $PROGRAM_NAME == __FILE__
  kind = :app
  arguments = ARGV.dup
  if (index = arguments.index("--kind"))
    kind = arguments[index + 1].to_sym
    arguments.slice!(index, 2)
  end
  abort "usage: linkage.rb [--kind app|compiler] BINARY [EVIDENCE_DIR]" if arguments.empty?
  binary = VisionGate::Linkage.resolve_executable(arguments[0]).last
  result = VisionGate::Linkage.check(binary, kind, arguments[1])
  print VisionGate::Linkage.report(result)
  exit(result[:pass] ? 0 : 1)
end
