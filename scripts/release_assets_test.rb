# frozen_string_literal: true

require "minitest/autorun"
require_relative "release_assets"

class ReleaseAssetsTest < Minitest::Test
  FILES = ReleaseAssets::ARCHIVES
  DIGESTS = FILES.to_h { |file| [file, Digest::SHA256.hexdigest(file)] }.freeze
  VALID = DIGESTS.flat_map { |file, sum| [[file, sum], ["#{file}.sha256", "#{sum}  #{file}\n"]] }.to_h.freeze

  def test_every_published_file_matches_the_build
    assert_equal %w[darwin-arm64 linux-arm64 linux-x86_64].map { |os| "amber_cli-#{os}.tar.gz" }, FILES
    cases = 0
    [:present, :missing, :wrong].repeated_permutation(VALID.size) do |states|
      actual = VALID.dup
      bad = []
      VALID.keys.zip(states).each do |file, state|
        next if state == :present

        bad << file
        state == :missing ? actual.delete(file) : actual[file] = VALID.fetch(file).sub(/./, "x")
      end
      expected = bad.empty? ? [0, "complete"] : [1, "incomplete: #{bad.join(', ')}"]
      assert_equal expected, ReleaseAssets.verdict(DIGESTS, actual), "Every published file must match the build: #{states}"
      cases += 1
    end
    assert_equal 729, cases
  end

  def test_wrong_checksum_subject_and_extra_line
    file = FILES.first
    checksum = "#{file}.sha256"
    ["", "#{DIGESTS[file]}  other\n", VALID[checksum] * 2, "#{'0' * 64}  #{file}\n"].each do |line|
      assert_equal [1, "incomplete: #{checksum}"], ReleaseAssets.verdict(DIGESTS, VALID.merge(checksum => line))
    end
  end

  def test_downloads
    Dir.mktmpdir do |dir|
      FILES.each do |file|
        folder = File.join(dir, file.delete_suffix(".tar.gz"))
        Dir.mkdir(folder)
        File.write(File.join(folder, file), file)
      end
      published = VALID.merge(FILES.to_h { |file| [file, file] })
      list = -> { published.keys }
      fetch = ->(file, path) { File.write(path, published.fetch(file)) }
      assert_equal [0, "complete"], ReleaseAssets.check(dir, list, fetch)
      published.delete(FILES.last)
      assert_equal [1, "incomplete: #{FILES.last}"], ReleaseAssets.check(dir, list, fetch)
      assert_equal [3, "unreadable: release assets"], ReleaseAssets.check(dir, -> { nil }, fetch)
      assert_equal [3, "unreadable: #{FILES.first}"], ReleaseAssets.check(dir, list, ->(*) { false })
    end
  end
end
