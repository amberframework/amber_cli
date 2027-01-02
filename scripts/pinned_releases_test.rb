#!/usr/bin/ruby
# frozen_string_literal: true

# ruby scripts/pinned_releases_test.rb
#
# ThisRepositoryTest runs `check` on this repository. The other tests build a
# small project of their own, so `check` and `rewrite` meet each failure on
# purpose. Nothing here touches the network: `write` and `verify` resolve tags
# with git and minecart, and these tests stop short of that.
require 'fileutils'
require 'minitest/autorun'
require 'tmpdir'
require 'yaml'
require_relative 'pinned_releases'

module BuildsAProject
  COMMIT = 'a' * 40
  TREE = 'b' * 40
  CHECKSUM = "sha256-v2:#{'c' * 64}"

  SOURCE = <<~YAML
    releases:
    - name: grant
      repo: crimson-knight/grant
      pin: commit
      crystal_module: GrantRelease
      tag: v0.31.3
    - name: mica
      repo: amberframework/mica
      pin: version
      crystal_module: MicaRelease
      tag: v0.10.4
    references:
    - README.md
  YAML

  def setup
    @root = Dir.mktmpdir
    put(PinnedReleases::SOURCE_PATH, SOURCE)
    put_lock(lock_entries)
    put('src/amber_cli/amber_release.cr', "module AmberCLI\nend\n")
    put('src/amber_cli/pinned_releases.cr', crystal_modules)
    put(PinnedReleases::TEMPLATE_PATH, "  grant:\n    github: crimson-knight/grant\n    commit: #{COMMIT} # v0.31.3\n")
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def lock_entries
    {
      'grant' => { 'version' => '0.31.3', 'commit' => COMMIT, 'tree' => TREE, 'checksum' => CHECKSUM },
      'mica' => { 'version' => '0.10.4', 'commit' => 'd' * 40, 'tree' => 'e' * 40, 'checksum' => "sha256-v2:#{'f' * 64}" }
    }
  end

  def crystal_modules(grant_version: '0.31.3', grant_lines: nil)
    grant_lines ||= <<~CRYSTAL
      VERSION  = "#{grant_version}"
      COMMIT   = "#{COMMIT}"
      TREE     = "#{TREE}"
      CHECKSUM = "#{CHECKSUM}"
    CRYSTAL
    <<~CRYSTAL
      module AmberCLI
        module GrantRelease
      #{grant_lines.gsub(/^/, '    ')}  end

        module MicaRelease
          VERSION  = "0.10.4"
          COMMIT   = "#{'d' * 40}"
          TREE     = "#{'e' * 40}"
          CHECKSUM = "sha256-v2:#{'f' * 64}"
        end
      end
    CRYSTAL
  end

  def put(path, text)
    FileUtils.mkdir_p(File.dirname(File.join(@root, path)))
    File.write(File.join(@root, path), text)
  end

  def get(path)
    File.read(File.join(@root, path))
  end

  def put_lock(entries)
    put(PinnedReleases::LOCK_PATH, PinnedReleases::LOCK_HEADER + YAML.dump(entries))
  end

  def pinned_releases
    PinnedReleases.new(@root)
  end

  def check_failure
    error = assert_raises(PinnedReleases::Failure) { capture_io { pinned_releases.check } }
    error.message
  end
end

class ThisRepositoryTest < Minitest::Test
  def test_check_passes_on_this_repository
    output, = capture_io { PinnedReleases.new(File.expand_path('..', __dir__)).check }

    assert_match(/agree with scripts\/pinned_releases\.lock\.yml/, output)
  end
end

class CheckTest < Minitest::Test
  include BuildsAProject

  def test_both_web_writers_follow_the_highest_numeric_compiler_floor
    entries = lock_entries
    entries['grant']['minimum_crystal'] = '1.22.9'
    entries['mica']['minimum_crystal'] = '1.22.10'
    put_lock(entries)
    command = 'src/amber_cli/commands/new_command.cr'
    [command, PinnedReleases::TEMPLATE_PATH].each { |path| put(path, 'crystal: ">= 1.22.10, < 2.0"') }
    output, = capture_io { pinned_releases.check_web_compiler }
    assert_equal "web Crystal minimum: 1.22.10\n", output
    [command, PinnedReleases::TEMPLATE_PATH].each do |path|
      put(path, 'crystal: ">= 1.22.9, < 2.0"')
      error = assert_raises(PinnedReleases::Failure) { pinned_releases.check_web_compiler }
      assert_equal %(#{path}: expected crystal: ">= 1.22.10, < 2.0"), error.message
      put(path, 'crystal: ">= 1.22.10, < 2.0"')
    end
  end

  def test_the_two_web_guides_publish_the_manifest_minimum
    {
      'README.md' => "New web apps require Crystal\n1.22.3 or later in the 1.x series.",
      'docs/BETA_WEB_APP.md' => 'Crystal must be at least 1.22.3 and earlier than 2.0.'
    }.each { |path, text| put(path, text) }
    releases = pinned_releases
    releases.check_published_web_minimum('1.22.3')
    %w[README.md docs/BETA_WEB_APP.md].each do |path|
      original = get(path)
      put(path, original.sub('1.22.3', '1.22'))
      error = assert_raises(PinnedReleases::Failure) { releases.check_published_web_minimum('1.22.3') }
      assert_equal "#{path}: expected web Crystal minimum 1.22.3", error.message
      put(path, original)
    end
  end

  def test_writer_requires_the_manifest_commit_and_checks_any_recorded_commit
    releases = pinned_releases
    lock = lock_entries
    lock['grant']['version'] += "+git.commit.#{COMMIT}"
    releases.stub(:commit_of, ->(release) { lock[release.name]['commit'] }) do
      releases.stub(:tree_and_compiler_floor, [TREE, '1.22.3']) do
        releases.stub(:minecart_lock, lock) do
          assert_equal CHECKSUM, releases.send(:resolve)['grant']['checksum']
          %w[grant mica].each do |name|
            original = lock[name]['version']
            expected = "#{lock_entries[name]['version']}+git.commit.#{lock[name]['commit']}"
            wrong = "#{expected[0...-1]}0"
            lock[name]['version'] = expected
            assert_equal lock[name]['checksum'], releases.send(:resolve)[name]['checksum']
            [wrong, '9.9.9', (name == 'grant' ? '0.31.3' : nil)].compact.each do |bad|
              lock[name]['version'] = bad
              error = assert_raises(PinnedReleases::Failure) { releases.send(:resolve) }
              assert_equal "minecart locked #{name} #{bad}, expected #{expected}", error.message
            end
            lock[name]['version'] = original
          end
        end
      end
    end
  end

  def test_passes_when_code_template_and_lock_agree
    output, = capture_io { pinned_releases.check }

    assert_equal "pinned releases: 2 agree with #{PinnedReleases::LOCK_PATH}\n", output
  end

  def test_holds_the_native_releases_to_the_values_beside_their_names
    fields = { 'version' => '0.32.0', 'commit' => '1' * 40, 'tree' => '2' * 40, 'checksum' => "sha256-v2:#{'3' * 64}" }
    row = { 'name' => 'pg', 'repo' => 'will/crystal-pg', 'pin' => 'commit', 'crystal_module' => 'PgRelease' }.merge(fields)
    put(PinnedReleases::SOURCE_PATH, YAML.dump(YAML.safe_load(SOURCE).merge('native_releases' => [row])))
    module_of = lambda do |values|
      constants = values.map { |field, value| "    #{field.upcase} = \"#{value}\"\n" }.join
      put('src/amber_cli/amber_release.cr', "module AmberCLI\n  module PgRelease\n#{constants}  end\nend\n")
    end
    module_of.call(fields)
    output, = capture_io { pinned_releases.check }
    assert_equal "pinned releases: 2 agree with #{PinnedReleases::LOCK_PATH}\nnative releases: 1 agree with #{PinnedReleases::SOURCE_PATH}\n", output

    fields.each do |field, value|
      module_of.call(fields.merge(field => "#{value[0...-1]}9"))
      assert_equal "PgRelease::#{field.upcase} is not #{value.inspect}", check_failure
    end
    put('src/amber_cli/amber_release.cr', "module AmberCLI\nend\n")
    assert_match(/\APgRelease: module not found in /, check_failure)
  end

  def test_fails_when_the_lock_has_no_entry_for_a_release
    put_lock(lock_entries.reject { |name, _| name == 'mica' })

    assert_equal "#{PinnedReleases::LOCK_PATH}: no entry for mica", check_failure
  end

  def test_fails_when_the_lock_version_differs_from_the_tag
    entries = lock_entries
    entries['grant']['version'] = '0.31.2'
    put_lock(entries)

    assert_equal "#{PinnedReleases::LOCK_PATH}: grant is 0.31.2, the tag says 0.31.3", check_failure
  end

  def test_fails_when_a_constant_holds_another_value
    put('src/amber_cli/pinned_releases.cr', crystal_modules(grant_version: '0.31.2'))

    assert_equal 'GrantRelease::VERSION is not "0.31.3"', check_failure
  end

  def test_fails_when_a_constant_is_deleted
    lines = "VERSION  = \"0.31.3\"\nCOMMIT   = \"#{BuildsAProject::COMMIT}\"\nTREE     = \"#{BuildsAProject::TREE}\"\n"
    put('src/amber_cli/pinned_releases.cr', crystal_modules(grant_lines: lines))

    assert_equal 'GrantRelease::CHECKSUM is missing', check_failure
  end

  def test_fails_when_a_module_is_missing
    put('src/amber_cli/pinned_releases.cr', crystal_modules.sub('module MicaRelease', 'module MicaReleases'))

    assert_equal 'MicaRelease: module not found in src/amber_cli/amber_release.cr or src/amber_cli/pinned_releases.cr',
                 check_failure
  end

  def test_fails_when_the_template_lacks_a_commit_pin
    put(PinnedReleases::TEMPLATE_PATH, "  grant:\n    commit: #{'0' * 40} # v0.31.3\n")

    assert_equal "#{PinnedReleases::TEMPLATE_PATH}: no `commit: #{BuildsAProject::COMMIT}` for grant", check_failure
  end

  def test_rejects_incomplete_or_longer_release_comments
    version = '2.0.0-rc.1'
    put(PinnedReleases::SOURCE_PATH, SOURCE.sub('v0.31.3', "v#{version}"))
    put_lock(lock_entries.tap { |lock| lock['grant']['version'] = version })
    put('src/amber_cli/pinned_releases.cr', crystal_modules(grant_version: version))
    template = get(PinnedReleases::TEMPLATE_PATH)
    [' # v2.0.0', ' # v2.0.0-rc.10', ' # v2.0.0-rc.1.1', ''].each do |comment|
      put(PinnedReleases::TEMPLATE_PATH, template.sub(' # v0.31.3', comment))
      assert_equal "#{PinnedReleases::TEMPLATE_PATH}: expected # v#{version} after the commit for grant", check_failure, comment.inspect
    end
  end

  def test_accepts_a_bare_version_with_a_note_and_crlf
    template = get(PinnedReleases::TEMPLATE_PATH)
    ["0.31.3 (note)\n", "v0.31.3\r\n"].each do |ending|
      put(PinnedReleases::TEMPLATE_PATH, template.sub("v0.31.3\n", ending))
      output, = capture_io { pinned_releases.check }
      assert_equal "pinned releases: 2 agree with #{PinnedReleases::LOCK_PATH}\n", output
    end
  end
end

class StandaloneVersionTest < Minitest::Test
  def pattern(version)
    PinnedReleases.allocate.send(:standalone_version, version)
  end

  def test_matches_the_version_where_it_stands_alone
    ['0.10.3', ' 0.10.3', '"0.10.3"', '`0.10.3`', 'v0.10.3', 'Mica 0.10.3.', 'version: 0.10.3+git'].each do |text|
      assert_match pattern('0.10.3'), text, text
    end
  end

  def test_refuses_a_longer_version_on_either_side
    ['0.10.30', '10.10.3', '0.10.3.1', '0.10.3-beta', '1.0.10.3', 'x0.10.3', '0.10.3a'].each do |text|
      refute_match pattern('0.10.3'), text, text
    end
  end

  def test_matches_a_prerelease_version_whole
    assert_match pattern('2.0.0-beta.22'), 'v2.0.0-beta.22'
    refute_match pattern('2.0.0-beta.2'), 'v2.0.0-beta.22'
  end
end

class RewriteTest < Minitest::Test
  include BuildsAProject

  BEFORE = <<~TEXT
    Grant 0.31.2 at commit #{'1' * 40}, tree #{'2' * 40}.
    Checksum sha256-v2:#{'3' * 64}; Grant v0.31.2 is not 0.31.20.
  TEXT

  AFTER = <<~TEXT
    Grant 0.31.3 at commit #{'a' * 40}, tree #{'b' * 40}.
    Checksum sha256-v2:#{'c' * 64}; Grant v0.31.3 is not 0.31.20.
  TEXT

  def test_replaces_commit_tree_checksum_and_standalone_version
    put('README.md', BEFORE)
    old_lock = { 'grant' => { 'version' => '0.31.2', 'commit' => '1' * 40, 'tree' => '2' * 40,
                              'checksum' => "sha256-v2:#{'3' * 64}" } }
    new_lock = { 'grant' => lock_entries['grant'] }

    pinned_releases.send(:rewrite, 'README.md', old_lock, new_lock)

    assert_equal AFTER, get('README.md')
  end

  def test_leaves_a_release_the_old_lock_lacks
    put('README.md', BEFORE)

    pinned_releases.send(:rewrite, 'README.md', {}, { 'grant' => lock_entries['grant'] })

    assert_equal BEFORE, get('README.md')
  end
end
