# frozen_string_literal: true

require "digest"
require "fileutils"
require "minitest/autorun"
require "open3"
require "tmpdir"
require "yaml"

class ReleaseMacTest < Minitest::Test
  ROOT = File.expand_path("..", __dir__)
  SCRIPT = File.join(ROOT, "scripts/release_macos.sh")
  VERSION = "2.0.34"
  COMMIT = "123456789abc"

  def setup
    @dir = Dir.mktmpdir
    @env = {"PATH" => "#{@dir}:#{ENV.fetch('PATH')}"}
  end

  def teardown
    FileUtils.remove_entry(@dir)
  end

  def program(name, output, status = 0)
    path = File.join(@dir, name)
    File.write(path, "#!/bin/sh\nprintf '%s\\n' '#{output}'\nexit #{status}\n")
    File.chmod(0755, path)
  end

  def run_step(*args)
    out, err, result = Open3.capture3(@env, "bash", SCRIPT, *args, chdir: @dir)
    [result.exitstatus, out, err]
  end

  def assert_refusal(reason, *args)
    status, _, err = run_step(*args)
    assert_equal [1, "#{reason}\n"], [status, err]
  end

  def test_each_archived_command_must_identify_this_release_and_start_successfully
    program("sw_vers", "15.0")
    program("uname", "arm64")
    expected = {"amber" => "Amber CLI v#{VERSION}", "amber-lsp" => "amber-lsp 1.0.0 (amber_cli #{VERSION}, commit #{COMMIT})"}
    expected.each { |name, value| program(name, value) }
    args = ["start", @dir, VERSION, COMMIT]
    assert_equal 0, run_step(*args).first
    expected.each do |name, value|
      [value.sub(VERSION, "2.0.35"), "", value + " extra"].each do |bad|
        program(name, bad)
        assert_refusal("unexpected #{name} version", *args)
      end
      program(name, value, 1)
      assert_refusal("failed to start #{name}", *args)
      File.unlink(File.join(@dir, name))
      assert_refusal("missing command #{name}", *args)
      program(name, value)
      assert_equal 0, run_step(*args).first
    end
    assert_refusal("unexpected amber-lsp version", "start", @dir, VERSION, "abcdef123456")
    ["14.9", "16.0", "26.7", ""].each do |os|
      program("sw_vers", os)
      assert_refusal("expected the macOS 15 arm64 runner", *args)
    end
    program("sw_vers", "15.8.3")
    program("uname", "x86_64")
    assert_refusal("expected the macOS 15 arm64 runner", *args)
  end

  def test_both_object_digests_are_checked_before_linking
    pins = %w[amber amber-lsp].map do |name|
      File.write(File.join(@dir, "#{name}.o"), name)
      Digest::SHA256.hexdigest(name)
    end
    %w[amber amber-lsp].each_with_index do |name, index|
      path = File.join(@dir, "#{name}.o")
      ["", "a" * 63, "a" * 65, pins[1-index]].each do |bad|
        args = pins.dup
        args[index] = bad
        assert_refusal("checksum mismatch #{name}.o", "link", @dir, *args)
      end
      File.unlink(path)
      assert_refusal("missing input #{name}.o", "link", @dir, *pins)
      File.symlink("missing", path)
      assert_refusal("missing input #{name}.o", "link", @dir, *pins)
      File.unlink(path)
      File.write(path, name)
    end
  end

  def test_archive_hash_is_required_before_reading_members
    path = File.join(@dir, "release.tar.gz")
    assert_refusal("missing input release.tar.gz", "verify", path, "a" * 64)
    File.write(path, "changed")
    ["", "x" * 64, Digest::SHA256.hexdigest("original")].each do |pin|
      assert_refusal("checksum mismatch release.tar.gz", "verify", path, pin)
    end
  end

  def test_release_requires_the_split_build_and_the_existing_smoke_tests
    jobs = YAML.load_file(File.join(ROOT, ".github/workflows/release.yml")).fetch("jobs")
    linux = jobs.fetch("build")
    assert_equal %w[linux-arm64 linux-x86_64], linux.dig("strategy", "matrix", "include").map { |row| row["target"] }.sort
    assert linux["steps"].any? { |s| s["run"] == "scripts/smoke_generated_web.sh ./amber" }
    objects = jobs.fetch("macos-objects")
    assert_equal "macos-26", objects["runs-on"]
    assert_includes objects["steps"].map { |r| r["run"] }.join("\n"), "bash scripts/build_release_binaries.sh objects macos-objects"
    package = jobs.fetch("macos-link")
    assert_equal ["macos-15", "macos-objects"], package.values_at("runs-on", "needs")
    steps = package["steps"].map { |s| s["run"] || s["uses"] }.join("\n")
    names = ["actions/download-artifact@", "release_macos.sh link", "linkage.rb", "package_binaries.sh", "release_macos.sh start", "actions/upload-artifact@"]
    order = names.map { |name| steps.index(name) }
    assert_equal names, names.select.with_index { |_, i| order[i] }
    assert_equal order.sort, order
    smoke = jobs.fetch("macos-smoke")
    assert_equal ["macos-26", "macos-link"], smoke.values_at("runs-on", "needs")
    scripts = smoke["steps"].map { |s| s["run"] }.join("\n")
    assert_operator scripts.index("release_macos.sh verify"), :<, scripts.index("scripts/smoke_generated_web.sh ./amber")
    publish = jobs.fetch("upload-assets")
    assert_equal %w[build macos-link macos-smoke package-source], publish.fetch("needs").sort
    assert publish.fetch("steps").any? { |s| s["run"].to_s.include?("release_macos.sh verify") }
  end
end
