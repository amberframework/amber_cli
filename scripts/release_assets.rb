# frozen_string_literal: true

# ruby scripts/release_assets.rb TAG ARTIFACT_ROOT
# Exit 0 complete, 1 incomplete with filenames, 3 unreadable on GitHub failure.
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
    names = list.call
    return [3, "unreadable: release assets"] unless names

    built = {}
    published = {}
    Dir.mktmpdir do |dir|
      ARCHIVES.each do |archive|
        path = File.join(root, archive.delete_suffix(".tar.gz"), archive)
        built[archive] = Digest::SHA256.file(path).hexdigest
        [archive, "#{archive}.sha256"].each do |file|
          next unless names.include?(file)

          path = File.join(dir, file)
          return [3, "unreadable: #{file}"] unless fetch.call(file, path)

          published[file] = file == archive ? Digest::SHA256.file(path).hexdigest : File.binread(path, 256)
        end
      end
    end
    verdict(built, published)
  end
end

if $PROGRAM_NAME == __FILE__
  tag, root = ARGV
  list = lambda do
    output, status = Open3.capture2("gh", "release", "view", tag, "--json", "assets", "--jq", ".assets[].name")
    output.lines(chomp: true) if status.success?
  end
  fetch = lambda do |file, path|
    system("gh", "release", "download", tag, "--pattern", file, "--output", path)
  end
  status, message = ReleaseAssets.check(root, list, fetch)
  puts message
  exit status
end
