# frozen_string_literal: true

# ruby scripts/release_assets.rb TAG ARTIFACT_ROOT
# Exit 0 complete, 1 incomplete, 2 invalid arguments, 3 unreadable.
# The release workflow verifies the source archive separately before upload.
require "digest"
require "open3"
require "tmpdir"

module ReleaseAssets
  ARCHIVES = %w[darwin-arm64 linux-arm64 linux-x86_64].map { |os| "amber_cli-#{os}.tar.gz" }.freeze

  # Every published file must match the build. An archive and a replacement
  # checksum can agree with each other while both differ from the release.
  def self.verdict(built, published)
    bad = []
    ARCHIVES.each do |file|
      sum = built.fetch(file)
      bad << file unless published[file] == sum
      checksum = "#{file}.sha256"
      bad << checksum unless published[checksum] == "#{sum}  #{file}\n"
    end
    bad.empty? ? [0, "complete"] : [1, "incomplete: #{bad.join(', ')}"]
  end

  def self.check(root, list, fetch)
    input = "release assets"
    names = list.call
    return [3, "unreadable: release assets"] unless names

    built = {}
    published = {}
    Dir.mktmpdir do |dir|
      ARCHIVES.each do |archive|
        input = archive
        built_path = File.join(root, archive.delete_suffix(".tar.gz"), archive)
        built[archive] = Digest::SHA256.file(built_path).hexdigest
        [archive, "#{archive}.sha256"].each do |file|
          next unless names.include?(file)

          input = file
          download_path = File.join(dir, file)
          return [3, "unreadable: #{file}"] unless fetch.call(file, download_path)

          # Read beyond the longest valid line (96 bytes) to catch trailing data.
          published[file] = file == archive ? Digest::SHA256.file(download_path).hexdigest : File.binread(download_path, 256)
        end
      end
    end
    verdict(built, published)
  rescue SystemCallError, IOError
    [3, "unreadable: #{input}"]
  end
end

if $PROGRAM_NAME == __FILE__
  if ARGV.size != 2 || ARGV.any?(&:empty?) || ARGV.first.start_with?("-")
    puts "usage: release_assets.rb TAG ARTIFACT_ROOT"
    exit 2
  end
  tag, root = ARGV
  repository = ENV["GITHUB_REPOSITORY"].to_s
  repo = repository.empty? ? [] : ["-R", repository]
  list = lambda do
    output, status = Open3.capture2("gh", "release", "view", tag, "--json", "assets", "--jq", ".assets[].name", *repo, err: File::NULL)
    output.lines(chomp: true) if status.success?
  end
  fetch = lambda do |file, path|
    system("gh", "release", "download", tag, "--pattern", file, "--output", path, *repo, out: File::NULL, err: File::NULL)
  end
  status, message = ReleaseAssets.check(root, list, fetch)
  puts message
  exit status
end
