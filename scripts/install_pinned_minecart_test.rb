#!/usr/bin/ruby
# frozen_string_literal: true

# ruby scripts/install_pinned_minecart_test.rb
#
# Runs scripts/install_pinned_minecart.sh with releases and repositories made
# here, so each refusal happens on purpose and without the network.
require 'fileutils'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'

class InstallPinnedMinecartTest < Minitest::Test
  SCRIPT = File.expand_path('install_pinned_minecart.sh', __dir__)
  WORKFLOWS = Dir[File.expand_path('../.github/workflows/*.yml', __dir__)]

  def setup
    @root = Dir.mktmpdir('pinned-minecart')
    @github_path = File.join(@root, 'github_path')
    FileUtils.touch(@github_path)
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def install(platform)
    Open3.capture2e({
      'RUNNER_TEMP' => @root, 'GITHUB_PATH' => @github_path, 'MINECART_PLATFORM' => platform,
      'MINECART_RELEASE_URL' => "file://#{@root}/release",
      'MINECART_SOURCE_REPOSITORY' => File.join(@root, 'no-such-repository')
    }, 'bash', SCRIPT)
  end

  def publish(archive)
    FileUtils.mkdir_p(File.join(@root, 'release'))
    File.write(File.join(@root, 'release', archive), 'another archive')
  end

  { 'Linux-x86_64' => 'minecart-linux-x86_64.tar.gz',
    'Darwin-arm64' => 'minecart-darwin-arm64.tar.gz' }.each do |platform, archive|
    define_method("test_an_archive_with_another_sha256_is_refused_on_#{platform}") do
      publish(archive)
      output, status = install(platform)
      refute status.success?
      assert_match(/\A#{Regexp.escape(archive)} has sha256 \h{64}, expected \h{64}\n\z/, output)
      assert_empty File.read(@github_path)
      assert_empty Dir[File.join(@root, 'amber-pinned-minecart/bin/*')]
    end

    define_method("test_a_missing_archive_is_refused_on_#{platform}") do
      _, status = install(platform)
      refute status.success?
      assert_empty File.read(@github_path)
    end
  end

  def test_a_machine_without_a_release_binary_takes_the_source_commit
    output, status = install('Linux-aarch64')
    refute status.success?
    assert_includes output, 'no-such-repository'
    assert_empty File.read(@github_path)
  end

  # The pinned Minecart fetches only the locked commits, in seconds. A stored
  # library folder took 1 GB for each branch and tag, over GitHub's 10 GB.
  def test_no_workflow_stores_the_library_folder
    refute_empty WORKFLOWS
    assert_empty(WORKFLOWS.select { |file| File.read(file).include?('.cache/shards') })
  end
end
