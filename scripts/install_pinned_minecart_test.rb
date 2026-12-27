#!/usr/bin/ruby
# frozen_string_literal: true

# ruby scripts/install_pinned_minecart_test.rb
#
# Runs scripts/install_pinned_minecart.sh with releases and repositories made
# here, so each refusal happens on purpose and without the network.
require 'digest'
require 'fileutils'
require 'minitest/autorun'
require 'open3'
require 'tmpdir'

class InstallPinnedMinecartTest < Minitest::Test
  SCRIPT = File.expand_path('install_pinned_minecart.sh', __dir__)
  WORKFLOWS = Dir[File.expand_path('../.github/workflows/*.{yml,yaml}', __dir__)]

  PINS = {
    'minecart-linux-x86_64.tar.gz' => '6e588ab8a1e0a1c2981f4108f73e6ce6f7daee7ddfe4182d73836bae12d234f4',
    'minecart-linux-arm64.tar.gz' => 'a6c9419fc74f415e8fc9de575e90769cbce8ea0aea57e8b30ef8c239e2b73afa',
    'minecart-darwin-arm64.tar.gz' => 'ceeabb2dfafaaea68f29efb73379c9ac827ef26b33e3421a7cafd8e9f0480d8b'
  }.freeze

  def setup
    @root = Dir.mktmpdir('pinned-minecart')
    @github_path = File.join(@root, 'github_path')
    FileUtils.touch(@github_path)
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def install(platform, runtime = 'glibc 2.38', script = SCRIPT)
    File.write("#{@root}/getconf", "#!/bin/sh\necho '#{runtime}'\n")
    File.chmod(0755, "#{@root}/getconf")
    Open3.capture2e({
      'PATH' => "#{@root}:#{ENV.fetch('PATH')}",
      'RUNNER_TEMP' => @root, 'GITHUB_PATH' => @github_path, 'MINECART_PLATFORM' => platform,
      'MINECART_RELEASE_URL' => "file://#{@root}/release",
      'MINECART_SOURCE_REPOSITORY' => File.join(@root, 'source')
    }, 'bash', script)
  end

  def assert_nothing_installed
    assert_empty File.read(@github_path)
    assert_empty Dir[File.join(@root, 'amber-pinned-minecart/bin/*')]
  end

  def publish(archive)
    FileUtils.mkdir_p(File.join(@root, 'release'))
    File.write(File.join(@root, 'release', archive), 'another archive')
  end

  { 'Linux-x86_64' => 'minecart-linux-x86_64.tar.gz',
    'Linux-arm64' => 'minecart-linux-arm64.tar.gz',
    'Linux-aarch64' => 'minecart-linux-arm64.tar.gz',
    'Darwin-arm64' => 'minecart-darwin-arm64.tar.gz' }.each do |platform, archive|
    define_method("test_an_archive_with_another_sha256_is_refused_on_#{platform}") do
      publish(archive)
      output, status = install(platform)
      assert_equal 1, status.exitstatus
      actual = Digest::SHA256.hexdigest('another archive')
      assert_equal "#{archive} has sha256 #{actual}, expected #{PINS.fetch(archive)}\n", output
      assert_nothing_installed
      refute File.exist?(File.join(@root, 'amber-pinned-minecart', archive))
    end

    define_method("test_a_missing_archive_is_refused_on_#{platform}") do
      output, status = install(platform)
      refute status.success?
      assert_equal "#{archive} could not be downloaded from file://#{@root}/release", output.lines.last.chomp
      assert_nothing_installed
    end
  end

  def test_arm64_accepts_the_dot_prefixed_members_at_the_glibc_floor
    archive = 'minecart-linux-arm64.tar.gz'
    FileUtils.mkdir_p("#{@root}/release")
    path = "#{@root}/release/#{archive}"
    version = 'Minecart 2025.11.25.14 [fixture]'
    %w[minecart shards-alpha].each do |tool|
      File.write("#{@root}/#{tool}", "#!/bin/sh\necho '#{version}'\n")
      File.chmod(0755, "#{@root}/#{tool}")
    end
    assert system('tar', 'czf', path, '-C', @root, './minecart', './shards-alpha')
    # Replace only the test copy's pin with the digest of the local fixture.
    fixture = "#{@root}/install.sh"
    File.write(fixture, File.read(SCRIPT).sub(PINS.fetch(archive), Digest::SHA256.file(path).hexdigest))
    FileUtils.cp(File.join(__dir__, 'install_archives.sh'), @root)
    output, status = install('Linux-aarch64', 'glibc 2.38', fixture)
    assert_equal 0, status.exitstatus, output
    assert_equal [version, version], output.lines.map(&:chomp)
    assert_equal "#{@root}/amber-pinned-minecart/bin\n", File.read(@github_path)
    assert_equal %w[minecart shards-alpha], Dir.children("#{@root}/amber-pinned-minecart/bin").sort
  end

  def test_arm64_refuses_an_old_or_missing_runtime_before_fetch
    %w[Linux-aarch64 Linux-arm64].each do |platform|
      ['glibc 2.37', ''].each do |runtime|
        output, status = install(platform, runtime)
        assert_equal 1, status.exitstatus
        assert_equal "release archives require glibc 2.38 or newer\n", output
        assert_nothing_installed
      end
    end
  end

  def test_a_machine_without_a_release_binary_asks_for_the_source
    output, status = install('Linux-riscv64')
    refute status.success?
    assert_includes output, "fatal: '#{@root}/source' does not appear to be a git repository"
    assert_nothing_installed
  end

  def test_a_source_with_another_commit_is_refused
    source = File.join(@root, 'source')
    git = ['git', '-C', source, '-c', 'user.name=Test', '-c', 'user.email=test@example.org']
    assert system('git', 'init', '-q', source)
    assert system(*git, 'commit', '-q', '--allow-empty', '--no-verify', '-m', 'Another commit')
    assert system(*git, 'tag', 'v2025.11.25.14')
    output, status = install('Linux-riscv64')
    refute status.success?
    assert_match(/\AThe Minecart source is commit \h{40}, tree \h{40}, expected commit \h{40}, tree \h{40}\n\z/,
                 output.lines.last)
    assert_nothing_installed
  end

  def test_an_empty_platform_means_this_machine
    this_machine = "#{`uname -s`.chomp}-#{`uname -m`.chomp}"
    assert_equal install(this_machine).first.lines.last, install('').first.lines.last
  end

  # The pinned Minecart fetches only the locked commits, in seconds. A stored
  # library folder took 1 GB for each branch and tag, over GitHub's 10 GB.
  def test_no_workflow_stores_the_library_folder
    refute_empty WORKFLOWS
    assert_empty(WORKFLOWS.select { |file| File.read(file).include?('.cache/shards') })
  end
end
