# :nodoc:
require "json"

module AmberCLI::MCP
  # The documentation corpus `search_docs` and `read_doc` serve.
  #
  # The documents are read into the binary at compile time. `amber` is distributed
  # as a single binary through Homebrew, so anything resolved from disk at runtime
  # would be absent on every installed copy — the docs directory only exists in a
  # source checkout.
  module DocumentIndex
    # Document id => contents. Ids are the repository-relative paths, so a result
    # can be traced back to the file it came from.
    DOCUMENTS = {
      "README.md"                                      => {{ read_file("#{__DIR__}/../../../README.md") }},
      "docs/BETA_WEB_APP.md"                           => {{ read_file("#{__DIR__}/../../../docs/BETA_WEB_APP.md") }},
      "docs/GENERATOR_SUPPORT.md"                      => {{ read_file("#{__DIR__}/../../../docs/GENERATOR_SUPPORT.md") }},
      "docs/RELEASE_CHECKLIST.md"                      => {{ read_file("#{__DIR__}/../../../docs/RELEASE_CHECKLIST.md") }},
      "docs/adr/README.md"                             => {{ read_file("#{__DIR__}/../../../docs/adr/README.md") }},
      "docs/adr/0001-homebrew-release-distribution.md" => {{ read_file("#{__DIR__}/../../../docs/adr/0001-homebrew-release-distribution.md") }},
    }

    # Lines of context returned on either side of a match.
    CONTEXT_LINES = 2_u8

    # Ceiling on the matches one search reports, so a one-letter query cannot
    # return the corpus. A search that asks for no limit gets this one.
    MAXIMUM_MATCH_LIMIT = 25_u8

    # One document of the catalog. *lines* and *bytes* are its size.
    record Entry, id : String, title : String, lines : UInt32, bytes : UInt32 do
      include JSON::Serializable
    end

    # One matching line, with the lines around it.
    struct Match
      include JSON::Serializable
      getter document : String
      @[JSON::Field(key: "lineNumber")]
      getter line_number : UInt32
      getter line : String
      getter context : String

      # Records a one-based line number and its surrounding text.
      def initialize(@document : String, @line_number : UInt32, @line : String, @context : String) : Nil
      end
    end

    # Lists document titles and sizes.
    def self.catalog : Array(Entry)
      DOCUMENTS.map do |id, body|
        Entry.new(id, title_of(body, id), body.lines.size.to_u32, body.bytesize.to_u32)
      end
    end

    # Lists the IDs available for lookup.
    def self.ids : Array(String)
      DOCUMENTS.keys.to_a
    end

    # Finds the text of a bundled document by ID.
    def self.document?(id : String) : String?
      DOCUMENTS[id]?
    end

    # Finds up to *limit* case-insensitive matches across the corpus.
    def self.search(query : String, limit : UInt8 = MAXIMUM_MATCH_LIMIT) : Array(Match)
      needle = query.downcase
      matches = [] of Match
      return matches if needle.blank? || limit.zero?

      DOCUMENTS.each do |id, body|
        lines = body.lines
        lines.each_with_index do |line, index|
          next unless line.downcase.includes?(needle)

          matches << Match.new(
            document: id,
            line_number: index.to_u32 + 1_u32,
            line: line.strip,
            context: context_around(lines, index.to_u32),
          )
          return matches if matches.size >= limit
        end
      end

      matches
    end

    private def self.context_around(lines : Array(String), index : UInt32) : String
      first = index - Math.min(index, CONTEXT_LINES)
      last = Math.min(lines.size.to_u32 - 1_u32, index + CONTEXT_LINES)
      lines[first..last].join("\n")
    end

    # The first Markdown heading, falling back to the id.
    private def self.title_of(body : String, id : String) : String
      heading = body.lines.find(&.starts_with?("#"))
      return id unless heading
      heading.lstrip('#').strip
    end
  end
end
