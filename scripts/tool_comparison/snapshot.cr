require "digest/sha256"
require "./comparison"

module Comparison
  # Stores the qualifying commands for each input and the pins used to run them.
  struct Snapshot
    include JSON::Serializable
    getter date : String
    getter amber : String
    getter inputs : String
    getter matches : Hash(String, Array(String))
    getter failures : Hash(String, Array(String))

    # Scores only complete runs, in inventory order regardless of worker order.
    def initialize(@date : String, pairs : Array(Pair), results : Array(Result), full : Bool = true)
      @amber = File.read("amber.pin").split.first
      @inputs = Snapshot.fingerprint
      @matches = {} of String => Array(String)
      @failures = {} of String => Array(String)
      by_key = results.to_h { |result| {result.key, result.reports} }
      unless results.size == pairs.size && by_key.size == pairs.size
        raise InvalidReport.new("Missing or duplicate results")
      end
      pairs.each do |pair|
        reports = by_key[pair.key]? || raise InvalidReport.new("Missing #{pair.key}")
        commands = pair.commands(full)
        unless reports.keys.sort == commands.sort
          raise InvalidReport.new("Incomplete commands for #{pair.key}")
        end
        @matches[pair.key] = commands.select { |tool| reports[tool].caught?(pair) }
        failed = commands.select { |tool| reports[tool].bad.any? { |finding| finding.code == "analysis failed" } }
        @failures[pair.key] = failed unless failed.empty?
      end
      validate(pairs)
    end

    # Rejects stale inputs, empty results and unknown columns during rendering.
    def validate(pairs : Array(Pair)) : Nil
      unless date.matches?(/\A\d{4}-\d\d-\d\d\z/) && inputs == Snapshot.fingerprint && amber == File.read("amber.pin").split.first
        raise InvalidReport.new("Snapshot date or pins changed")
      end
      unless !pairs.empty? && matches.keys == pairs.map(&.key) && matches.values.any? { |list| !list.empty? }
        raise InvalidReport.new("Snapshot does not cover the inventory")
      end
      [matches, failures].each do |data|
        data.each do |key, tools|
          unless matches[key]? && tools == COMMANDS.select { |tool| tools.includes?(tool) }
            raise InvalidReport.new("Unknown or repeated command for #{key}")
          end
        end
      end
    end

    # Identifies the full set of input hashes and archive pins.
    def self.fingerprint : String
      Digest::SHA256.hexdigest(File.read("SHA256SUMS") + File.read("amber.pin") + File.read("tools.sh"))
    end
  end
end
