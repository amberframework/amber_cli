# frozen_string_literal: true

# Refuses an install guide that holds a Homebrew tap at a fixed revision. Such a
# revision grows old unnoticed; the formulae already pin each release and its
# checksums.
#
#   ruby scripts/fixed_tap_revisions.rb GUIDE...
#
# It reads whole commands (a line ending in a backslash goes on) and whole
# paragraphs, and names each one that has
#   * a tap's folder, unless it is a line that returns a tap to `main`
#   * a Git checkout, switch or reset to a commit, a tag or an older revision
#   * a tap together with a commit, in words or in a link
class FixedTapRevisions
  TAPS = %w[crimson-knight/agent-crystal amberframework/amber_cli].freeze
  RECOVERY = TAPS.map { |tap| %(git -C "$(brew --repo #{tap})" checkout main) }.freeze
  FOLDER = %r{--repo(?:sitory)?\b|Library/Taps}i.freeze
  TAP = %r{\btaps?\b|homebrew-(?:amber_cli|agent-crystal)|#{Regexp.union(TAPS)}}i.freeze
  # 7 to 40 hex digits, at least one a digit, so `defaced` and a SHA-256 are not commits.
  COMMIT = /(?<![0-9a-z])(?=[a-f]*\d)[0-9a-f]{7,40}(?![0-9a-z])/i.freeze
  TAG = /(?<![\w.])v?\d+\.\d+(?:\.\d+)?/.freeze
  MOVE = /\bgit\b[^|;&]*?\b(?:checkout|switch|reset)\b(?<target>[^|;&]*)/i.freeze
  ADVICE = "these guide lines hold a tap at a fixed revision; install the released packages instead:"

  def initialize(paths)
    @paths = paths
  end

  # "path:line:text" for each command or paragraph that names a fixed revision.
  def problems
    @paths.flat_map do |path|
      passages(File.readlines(path, chomp: true)).select { |_, text| fixed?(text) }.map { |line, text| "#{path}:#{line}:#{text}" }
    end
  end

  private

  def fixed?(text)
    return false if RECOVERY.include?(text)
    return true if text.match?(FOLDER) || (text.match?(TAP) && text.match?(COMMIT))

    target = text[MOVE, :target]
    !target.nil? && (target.match?(COMMIT) || target.match?(TAG) || target.match?(/--detach\b|[~^]/))
  end

  # [number of the first line, text]: one for each command in a code block, one for each paragraph outside.
  def passages(lines)
    found = []
    code = open = false
    lines.each.with_index(1) do |line, number|
      if line.lstrip.start_with?("```")
        code = !code
        open = false
      elsif line.strip.empty?
        open = false
      else
        open ? found.last[1] += " #{line.strip}" : found << [number, line.dup]
        open = code ? found.last[1].end_with?("\\") : true
        found.last[1] = found.last[1].chomp("\\").rstrip if code
      end
    end
    found
  end
end

if $PROGRAM_NAME == __FILE__
  abort "usage: fixed_tap_revisions.rb GUIDE..." if ARGV.empty?
  problems = FixedTapRevisions.new(ARGV).problems
  abort [FixedTapRevisions::ADVICE, *problems].join("\n") unless problems.empty?
end
