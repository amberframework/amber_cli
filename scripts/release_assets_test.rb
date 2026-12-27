# frozen_string_literal: true

require "minitest/autorun"
require "yaml"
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

  def with_build
    Dir.mktmpdir do |dir|
      FILES.each do |file|
        folder = File.join(dir, file.delete_suffix(".tar.gz"))
        Dir.mkdir(folder)
        File.write(File.join(folder, file), file)
      end
      published = VALID.merge(FILES.to_h { |file| [file, file] })
      yield dir, published
    end
  end

  def test_downloads
    with_build do |dir, published|
      list = -> { published.keys }
      fetch = ->(file, path) { File.write(path, published.fetch(file)) }
      assert_equal [0, "complete"], ReleaseAssets.check(dir, list, fetch)
      published.delete(FILES.last)
      assert_equal [1, "incomplete: #{FILES.last}"], ReleaseAssets.check(dir, list, fetch)
      assert_equal [3, "unreadable: release assets"], ReleaseAssets.check(dir, -> { nil }, fetch)
      assert_equal [3, "unreadable: #{FILES.first}"], ReleaseAssets.check(dir, list, ->(*) { false })
    end
  end

  def test_downloaded_bytes_must_match_the_build
    with_build do |dir, published|
      list = -> { published.keys }
      fetch = ->(file, path) { File.binwrite(path, published.fetch(file)) }
      assert_equal [1, "incomplete: #{VALID.keys.join(', ')}"], ReleaseAssets.check(dir, -> { [] }, fetch)
      published["amber_cli-source-2.0.33.tar.gz"] = "source"
      published["amber_cli-source-2.0.33.tar.gz.sha256"] = "other"
      assert_equal [0, "complete"], ReleaseAssets.check(dir, list, fetch)
      FILES.each do |file|
        published[file] = "corrupted"
        assert_equal [1, "incomplete: #{file}"], ReleaseAssets.check(dir, list, fetch), "Inspect downloaded bytes"
        published[file] = file
        checksum = "#{file}.sha256"
        line = VALID.fetch(checksum)
        assert_includes [95, 96], line.bytesize
        ["", "\xff\x00".b, "#{'0' * 64}  #{file}\n", line.chop, line + " ", line.ljust(255),
         line.ljust(256), line.ljust(257)].each do |bytes|
          published[checksum] = bytes
          assert_equal [1, "incomplete: #{checksum}"], ReleaseAssets.check(dir, list, fetch), "Inspect downloaded checksums"
        end
        published[checksum] = line
        assert_equal [0, "complete"], ReleaseAssets.check(dir, list, fetch)
        assert_equal [3, "unreadable: #{checksum}"], ReleaseAssets.check(dir, -> { [checksum] }, ->(*) { false })
      end
      assert_equal [3, "unreadable: #{FILES.first}"], ReleaseAssets.check(dir, list, ->(*) { true })
      assert_equal [3, "unreadable: #{FILES.first}"], ReleaseAssets.check("#{dir}/absent", list, fetch)
    end
  end

  def cli(dir, args, env = {})
    out, err, status = Open3.capture3({"PATH" => dir, "GITHUB_REPOSITORY" => "owner/project"}.merge(env),
                                     RbConfig.ruby, File.join(__dir__, "release_assets.rb"), *args)
    assert_empty err
    [status.exitstatus, out]
  end

  def test_command
    with_build do |dir, published|
      args = ["v1", dir]
      File.symlink("/usr/bin/uname", File.join(dir, "uname"))
      [[], ["v1"], ["", dir], ["v1", ""], ["-x", dir], args + ["extra"]].each do |input|
        assert_equal [2, "usage: release_assets.rb TAG ARTIFACT_ROOT\n"], cli(dir, input)
      end
      assert_equal [3, "unreadable: release assets\n"], cli(dir, args)
      published.each { |name, content| File.write(File.join(dir, name), content) }
      gh = File.join(dir, "gh")
      File.write(gh, <<~'SH')
        #!/bin/sh
        set -eu
        test "$1" = release && test "$3" = v1 || exit 9
        case "$2" in
          view)
            test "$4 $5 $6 $7" = '--json assets --jq .assets[].name' || exit 8
            for file in "$PATH"/*.tar.gz*; do echo "${file##*/}"; done ;;
          download)
            test "$4 $6" = '--pattern --output' || exit 7
            echo "download progress"
            /bin/cp "$PATH/$5" "$7" ;;
          *) exit 6 ;;
        esac
        shift 7
        test "$*" = "${EXPECTED_REPO:--R owner/project}" || test "$#" = 0 -a "${EXPECTED_REPO:-}" = local
      SH
      File.chmod(0755, gh)
      assert_equal [0, "complete\n"], cli(dir, args)
      assert_equal [0, "complete\n"], cli(dir, args, "GITHUB_REPOSITORY" => "", "EXPECTED_REPO" => "local")
      File.write(File.join(dir, FILES.first), "different")
      assert_equal [1, "incomplete: #{FILES.first}\n"], cli(dir, args)
      assert_equal [3, "unreadable: release assets\n"], cli(dir, args, "EXPECTED_REPO" => "other")
    end
  end

  def test_verification_follows_upload_and_runs_in_ci
    workflows = File.expand_path("../.github/workflows", __dir__)
    steps = YAML.safe_load(File.read("#{workflows}/release.yml"), aliases: true).fetch("jobs").fetch("upload-assets").fetch("steps")
    assert_match(%r{^softprops/action-gh-release@}, steps[-2]["uses"])
    assert_equal 'ruby scripts/release_assets.rb "$RELEASE_TAG" artifacts', steps.last["run"]
    assert_equal "${{ github.event.release.tag_name }}", steps.last.dig("env", "RELEASE_TAG")
    assert_equal "${{ github.token }}", steps.last.dig("env", "GH_TOKEN")
    jobs = YAML.safe_load(File.read("#{workflows}/ci.yml"), aliases: true).fetch("jobs")
    assert jobs.values.any? { |job| Array(job["steps"]).any? { |s| s["run"] == "ruby scripts/release_assets_test.rb" } }
  end
end
