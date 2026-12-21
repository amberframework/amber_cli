# Linkage checks for the vision gate: which shared libraries a binary links and
# how many symbols it imports from each of the seven C library families. A binary
# that runs on the system's C SQLite library (c_sqlite: a generated SQLite app, and
# amber from 2.0.29 on) must link it, and may import its symbols; every other
# binary must stay free of it.
#
# Standard library only, and Ruby 2.6 compatible (macOS runners use system Ruby).
#
# Run it on its own:
#   ruby scripts/vision_gate/linkage.rb --kind app|tool|homebrew|compiler [--c-sqlite] BINARY [EVIDENCE_DIR]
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
      ["zlib", "(?:inflate|deflate|crc32|adler32|gz|compress|uncompress|zlibVersion|zError)"],
      ["libiconv", "(?:libiconv|iconv)"],
      ["gmp", "__gmp"],
      ["openssl", "(?:SSL_|EVP_|OPENSSL_|CRYPTO_|ERR_|TLS_|X509_|BIO_|PEM_|RAND_|HMAC|PKCS|OSSL_|d2i_|i2d_)"],
      ["libsqlite3", "sqlite3_"],
    ].freeze

    MACOS_APP_LIBRARIES = ["/usr/lib/libSystem.B.dylib"].freeze

    # The system's C SQLite library, which only a c_sqlite binary may link.
    MACOS_SQLITE_LIBRARY = "/usr/lib/libsqlite3.dylib".freeze
    LINUX_SQLITE_LIBRARY = "libsqlite3.so.0".freeze

    LINUX_HOMEBREW_PREFIX = "/home/linuxbrew/.linuxbrew".freeze

    # Linux libraries an app may link: libc, libm, libgcc_s, the loader and the vDSO.
    LINUX_APP_LIBRARY_PATTERNS = [
      /\Alinux-vdso\.so\.\d+\z/,
      /\Alibc\.so\.6\z/,
      /\Alibm\.so\.6\z/,
      /\Alibgcc_s\.so\.1\z/,
      /\Ald-linux(?:-[a-z0-9_-]+)?\.so\.\d+\z/,
    ].freeze

    # What is checked for the compiler (crystal-alpha's agent-crystal-bin) is the
    # binary itself: the libraries it names (ELF NEEDED entries, or otool -L) may be
    # LLVM, the C++ runtime and the OS layer and nothing else (crystal-alpha has linked
    # no libffi since incremental-9 removed the interpreter), and the
    # binary holds 0 symbols from the seven families, imported or linked in.
    #
    # Known exception: LLVM's own libraries. libLLVM in turn loads libz, libzstd,
    # libxml2, libedit and ncurses (the exact set depends on the platform). They are
    # not judged; the summary lists them under "Known exception: LLVM's own
    # libraries" with the full load closure as evidence.
    COMPILER_EXTRA_LIBRARY_PATTERNS = [
      /\AlibLLVM(?:[-.].*)?\.(?:so|dylib)(?:\.[0-9.]+)?\z/,
      /\AlibLLVM\.so(?:\.[0-9.]+)?\z/,
      /\Alibc\+\+(?:abi)?\.(?:1\.)?(?:so|dylib)(?:\.[0-9.]+)?\z/,
      /\Alibc\+\+\.1\.dylib\z/,
      /\Alibstdc\+\+\.so(?:\.[0-9.]+)?\z/,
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

    # Imports from the symbol table (nm -u) and, on Linux, from the dynamic
    # symbol table as well (nm -D --undefined-only), which is what the loader
    # resolves and what survives `strip`.
    def undefined_symbols(binary, static)
      commands = [["nm", "-u", binary]]
      commands << ["nm", "-D", "--undefined-only", binary] unless macos? || static
      texts = []
      ok = true
      symbols = []
      commands.each do |command|
        output, success = run(*command)
        texts << "$ #{command.join(" ")}\n#{output}"
        ok &&= success
        symbols.concat(output.lines.map { |line| line.strip.split(/\s+/).last }.compact)
      end
      symbols = symbols.map { |symbol| symbol.sub(/@.*\z/, "") }.reject(&:empty?).uniq
      [symbols, texts.join("\n"), ok]
    end

    # Defined symbols from the full symbol table. Returns [symbols, ok].
    def defined_symbols(binary)
      output, ok = run("nm", binary)
      symbols = output.lines.map do |line|
        fields = line.strip.split(/\s+/)
        next nil if fields.size < 3 || fields[-2] == "U"
        fields.last.sub(/@.*\z/, "")
      end.compact
      [symbols, ok]
    end

    # Counting symbols proves nothing on a binary without a symbol table: a
    # stripped binary reports 0 of everything. Below this many defined symbols, or
    # without `main`, the binary is refused. A Crystal hello world defines
    # thousands; a stripped one keeps one or none.
    MINIMUM_DEFINED_SYMBOLS = 500

    def symbol_table_problems(description, defined, nm_ok)
      problems = []
      problems << "nm failed to read the symbol table" unless nm_ok
      problems << "the binary is stripped (#{description})" if description =~ /(?<!not )stripped/
      main = macos? ? "_main" : "main"
      problems << "the symbol table has no #{main}: stripped or empty" unless defined.include?(main)
      if defined.size < MINIMUM_DEFINED_SYMBOLS
        problems << "the symbol table lists #{defined.size} defined symbols (fewer than #{MINIMUM_DEFINED_SYMBOLS}): stripped or empty"
      end
      problems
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
        # Homebrew's loader link (lib/ld.so), which a poured bottle may name.
        return true if kind != :app && base == "ld.so"
        return false unless kind == :compiler
        COMPILER_EXTRA_LIBRARY_PATTERNS.any? { |pattern| base =~ pattern }
      end
    end

    def sqlite_library
      macos? ? MACOS_SQLITE_LIBRARY : LINUX_SQLITE_LIBRARY
    end

    # kind: :app (generated apps and release binaries), :homebrew (a binary a
    # Homebrew bottle installs, such as amber or minecart from
    # amberframework/homebrew-amber_cli) or :compiler (crystal-alpha).
    # c_sqlite: the binary runs on the system's C SQLite library, so it must link it.
    # Returns a hash with :pass, :libraries, :counts, :problems and evidence text.
    def check(binary, kind, evidence_dir = nil, c_sqlite: false)
      kind = :app if kind == :tool
      kind = kind.to_sym
      raise ArgumentError, "the compiler may not link the C SQLite library" if c_sqlite && kind == :compiler
      # Each kind other than :app is more lenient, so an unknown kind is refused
      # rather than judged as one of them.
      raise ArgumentError, "unknown linkage kind #{kind.inspect}" unless [:app, :homebrew, :compiler].include?(kind)
      result = { binary: binary, kind: kind, problems: [] }
      unless File.file?(binary)
        result[:problems] << "no binary at #{binary}"
        result[:pass] = false
        return result
      end
      result[:description] = file_description(binary)
      result[:static] = statically_linked?(binary)
      # The release recipe and generated apps link dynamically against the system
      # libc; a static result means the recipe changed, and a static binary would
      # skip the library, search-path and interpreter checks below.
      result[:problems] << "statically linked; expected a dynamic binary on the system libc" if result[:static]
      direct, direct_text, direct_ok = direct_libraries(binary)
      result[:direct_libraries] = direct
      result[:problems] << "could not list libraries" unless direct_ok

      if macos?
        result[:libraries] = direct
        allowed = c_sqlite ? MACOS_APP_LIBRARIES + [MACOS_SQLITE_LIBRARY] : MACOS_APP_LIBRARIES
        if kind != :compiler && direct.sort != allowed.sort
          result[:problems] << "links #{direct.join(", ")}; expected exactly #{allowed.join(", ")}"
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
      result[:problems] << "does not link #{sqlite_library}" if c_sqlite && !direct.include?(sqlite_library)
      disallowed = result[:libraries].reject { |name| library_allowed?(name, kind) || (c_sqlite && name == sqlite_library) }
      unless disallowed.empty?
        result[:problems] << "links disallowed libraries: #{disallowed.join(", ")}"
      end
      if result[:libraries].any? { |name| File.basename(name) =~ /\Alibz\b/ }
        result[:problems] << "links libz"
      end

      # On Linux an app or release binary must load its libraries from the
      # system: no RPATH or RUNPATH (the Homebrew compiler wrapper exports
      # LD_RUN_PATH, which the linker writes in as RUNPATH), and the system loader
      # as its interpreter. A Homebrew bottle (:homebrew, and the compiler, which
      # ships only as a bottle) is relocated by Homebrew when it is poured: its
      # search path may point only into the Homebrew prefix and its interpreter
      # may be the system loader or Homebrew's lib/ld.so.
      unless macos? || result[:static]
        dynamic_text, = run("readelf", "-d", binary)
        search_paths = dynamic_text.lines.map { |line| line[/\((?:RPATH|RUNPATH)\).*\[(.+)\]/, 1] }.compact
        result[:search_paths] = search_paths
        headers_text, = run("readelf", "-l", binary)
        interpreter = headers_text[/program interpreter: ([^\]]+)\]/, 1]
        result[:interpreter] = interpreter
        system_loader = !interpreter.nil? && interpreter =~ %r{\A/lib(?:64)?/ld-linux[-a-z0-9_]*\.so\.\d+\z}
        if kind == :app
          result[:problems] << "carries a library search path: #{search_paths.join(", ")}" unless search_paths.empty?
          result[:problems] << "interpreter #{interpreter.inspect} is not the system loader" unless system_loader
        else
          outside = search_paths.flat_map { |entry| entry.split(":") }.reject { |entry| entry.start_with?(LINUX_HOMEBREW_PREFIX + "/") }
          result[:problems] << "library search path outside Homebrew: #{outside.join(", ")}" unless outside.empty?
          unless system_loader || interpreter == "#{LINUX_HOMEBREW_PREFIX}/lib/ld.so"
            result[:problems] << "interpreter #{interpreter.inspect} is neither the system loader nor Homebrew's"
          end
        end
      end

      symbols, nm_text, nm_ok = undefined_symbols(binary, result[:static])
      result[:problems] << "nm failed to list imports" unless nm_ok
      defined, defined_ok = defined_symbols(binary)
      result[:defined_symbol_count] = defined.size
      result[:problems].concat(symbol_table_problems(result[:description], defined, defined_ok))
      result[:counts] = family_counts(symbols)
      result[:counts].each do |family, count|
        next if c_sqlite && family == "libsqlite3"
        result[:problems] << "#{count} #{family} imports" if count > 0
      end
      # A C library linked statically shows up as defined symbols, not imports
      # (a static binary imports nothing at all). The bar is zero native
      # libraries, linked dynamically or statically, so any count above 0 fails.
      result[:embedded_counts] = family_counts(defined)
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
      lines << "defined_symbols=#{result[:defined_symbol_count]}" if result[:defined_symbol_count]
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
  c_sqlite = !arguments.delete("--c-sqlite").nil?
  abort "usage: linkage.rb [--kind app|homebrew|compiler] [--c-sqlite] BINARY [EVIDENCE_DIR]" if arguments.empty?
  binary = VisionGate::Linkage.resolve_executable(arguments[0]).last
  result = VisionGate::Linkage.check(binary, kind, arguments[1], c_sqlite: c_sqlite)
  print VisionGate::Linkage.report(result)
  exit(result[:pass] ? 0 : 1)
end
