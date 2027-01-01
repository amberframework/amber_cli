#!/usr/bin/ruby
# frozen_string_literal: true

# Keeps every release `amber new` pins equal to one source,
# scripts/pinned_releases.yml, which names each release by its tag. The three
# releases only a native app pins stand there with all their values: `check`
# compares them, and `write` and `verify` leave them alone.
#
#   ruby scripts/pinned_releases.rb write    # at a release: resolve, record, rewrite, check
#   ruby scripts/pinned_releases.rb check    # CI: the code and the template name the recorded pins
#   ruby scripts/pinned_releases.rb verify   # resolve again and compare, writing nothing
#
# `write` resolves each tag's commit (git ls-remote) and tree (a commit-only
# fetch), and every checksum from `minecart lock` in a scratch app that pins
# the commit releases the way `amber new` does. It records them in
# scripts/pinned_releases.lock.yml, then replaces the old commit, tree,
# checksum and version with the new ones in each file the source lists.
# Ruby 2.6 or later, standard library only; `write` and `verify` need git and
# minecart on PATH.
require 'open3'
require 'tmpdir'
require 'yaml'

class PinnedReleases
  SOURCE_PATH = 'scripts/pinned_releases.yml'
  LOCK_PATH = 'scripts/pinned_releases.lock.yml'
  TEMPLATE_PATH = 'src/amber_cli/templates/app/shard.yml.ecr'
  CRYSTAL_PATHS = %w[src/amber_cli/amber_release.cr src/amber_cli/pinned_releases.cr].freeze
  LOCK_HEADER = <<~TEXT
    # Written by `ruby scripts/pinned_releases.rb write` from the tags in
    # scripts/pinned_releases.yml. Change the tag there, never this file.
  TEXT
  FIELDS = %w[version commit tree checksum].freeze

  class Failure < StandardError; end

  Release = Struct.new(:name, :repo, :pin, :crystal_module, :tag, keyword_init: true) do
    def version
      tag.sub(/\Av/, '')
    end

    def url
      "https://github.com/#{repo}.git"
    end
  end

  # A release of `native_releases`, with the values its module must hold.
  NativeRelease = Struct.new(:name, :crystal_module, :fields)

  def initialize(root)
    @root = root
    source = YAML.safe_load(read(SOURCE_PATH))
    @list_of_releases = source.fetch('releases').map { |entry| Release.new(**entry.transform_keys(&:to_sym)) }
    @list_of_native_releases = source.fetch('native_releases', []).map do |entry|
      NativeRelease.new(entry.fetch('name'), entry.fetch('crystal_module'), FIELDS.to_h { |field| [field, entry.fetch(field)] })
    end
    @list_of_reference_paths = source.fetch('references')
  end

  def write
    old_lock = recorded_lock
    new_lock = resolve
    @list_of_reference_paths.each { |path| rewrite(path, old_lock, new_lock) }
    File.write(File.join(@root, LOCK_PATH), LOCK_HEADER + YAML.dump(new_lock))
    check
  end

  def verify
    resolved = resolve
    recorded = recorded_lock
    list_of_problems = resolved.map do |name, fields|
      "#{name}: recorded #{recorded[name].inspect}, resolved #{fields.inspect}" unless recorded[name] == fields
    end.compact
    raise Failure, list_of_problems.join("\n") unless list_of_problems.empty?

    puts "pinned releases: #{resolved.size} match their tags"
  end

  def check
    lock = recorded_lock
    list_of_problems = []
    crystal = CRYSTAL_PATHS.map { |path| read(path) }.join("\n")
    template = read(TEMPLATE_PATH)
    @list_of_releases.each do |release|
      fields = lock[release.name]
      next list_of_problems << "#{LOCK_PATH}: no entry for #{release.name}" unless fields
      next list_of_problems << "#{LOCK_PATH}: #{release.name} is #{fields['version']}, the tag says #{release.version}" unless fields['version'] == release.version

      list_of_problems.concat(problems_in_module(crystal, release, fields))
      next unless release.pin == 'commit'

      line = "commit: #{fields['commit']}"
      if !template.include?(line)
        list_of_problems << "#{TEMPLATE_PATH}: no `#{line}` for #{release.name}"
      elsif !template.match?(/^[ \t]*#{Regexp.escape(line)} # v?#{Regexp.escape(release.version)}(?:[ \t]|\r?$)/)
        list_of_problems << "#{TEMPLATE_PATH}: expected # v#{release.version} after the commit for #{release.name}"
      end
    end
    @list_of_native_releases.each { |release| list_of_problems.concat(problems_in_module(crystal, release, release.fields)) }
    raise Failure, list_of_problems.join("\n") unless list_of_problems.empty?

    puts "pinned releases: #{@list_of_releases.size} agree with #{LOCK_PATH}"
    puts "native releases: #{@list_of_native_releases.size} agree with #{SOURCE_PATH}" unless @list_of_native_releases.empty?
  end

  # Both web writers support exactly the intersection of the pinned lower bounds.
  def check_web_compiler
    lock = recorded_lock
    floor = @list_of_releases.map do |release|
      version = lock.fetch(release.name).fetch('minimum_crystal')
      raise Failure, "#{release.name}: invalid Crystal floor" unless version.match?(/\A\d+\.\d+\.\d+\z/)

      version.split('.').map(&:to_i)
    end.max.join('.')
    expected = %(crystal: ">= #{floor}, < 2.0")
    [TEMPLATE_PATH, 'src/amber_cli/commands/new_command.cr'].each do |path|
      declarations = read(path).lines.map(&:strip).grep(/\Acrystal:/)
      raise Failure, "#{path}: expected #{expected}" unless declarations == [expected]
    end
    puts "web Crystal minimum: #{floor}"
    floor
  end

  def check_published_web_minimum(floor)
    {
      'README.md' => "New web apps require Crystal #{floor} or later in the 1.x series.",
      'docs/BETA_WEB_APP.md' => "Crystal must be at least #{floor} and earlier than 2.0."
    }.each do |path, sentence|
      next if read(path).split.join(' ').include?(sentence)

      raise Failure, "#{path}: expected web Crystal minimum #{floor}"
    end
  end

  private

  def problems_in_module(crystal, release, fields)
    body = crystal[/module #{release.crystal_module}\n(.*?)\n\s*end/m, 1]
    return ["#{release.crystal_module}: module not found in #{CRYSTAL_PATHS.join(' or ')}"] unless body

    FIELDS.map do |field|
      constant = field.upcase
      next "#{release.crystal_module}::#{constant} is missing" unless body.match?(/^\s*#{constant}\s+=/)
      next if body.match?(/^\s*#{constant}\s+= "#{Regexp.escape(fields[field])}"$/)

      "#{release.crystal_module}::#{constant} is not #{fields[field].inspect}"
    end.compact
  end

  def recorded_lock
    path = File.join(@root, LOCK_PATH)
    File.exist?(path) ? YAML.safe_load(File.read(path)) : {}
  end

  def resolve
    lock = {}
    @list_of_releases.each do |release|
      commit = commit_of(release)
      tree, floor = tree_and_compiler_floor(release, commit)
      lock[release.name] = { 'version' => release.version, 'commit' => commit, 'tree' => tree, 'minimum_crystal' => floor }
    end
    checksums_and_versions = minecart_lock(lock)
    @list_of_releases.each do |release|
      locked = checksums_and_versions[release.name]
      raise Failure, "minecart lock has no entry for #{release.name}" unless locked

      expected = "#{release.version}+git.commit.#{lock.fetch(release.name).fetch('commit')}"
      locked_version = locked.fetch('version')
      unless locked_version == expected || (release.pin == 'version' && locked_version == release.version)
        raise Failure, "minecart locked #{release.name} #{locked_version}, expected #{expected}"
      end

      lock[release.name]['checksum'] = locked.fetch('checksum')
    end
    lock
  end

  def commit_of(release)
    output = run('git', 'ls-remote', release.url, "refs/tags/#{release.tag}", "refs/tags/#{release.tag}^{}")
    by_ref = output.lines.to_h { |line| line.split.reverse }
    by_ref["refs/tags/#{release.tag}^{}"] || by_ref["refs/tags/#{release.tag}"] ||
      raise(Failure, "#{release.repo} has no tag #{release.tag}")
  end

  def tree_and_compiler_floor(release, commit)
    Dir.mktmpdir('pinned-release-') do |dir|
      run('git', 'init', '--quiet', '--bare', dir)
      run('git', '-C', dir, 'fetch', '--quiet', '--depth', '1', '--filter=tree:0', release.url, commit)
      tree = run('git', '-C', dir, 'rev-parse', "#{commit}^{tree}").strip
      manifest = YAML.safe_load(run('git', '-C', dir, 'show', "#{commit}:shard.yml"))
      requirement = manifest.fetch('crystal')
      floor = requirement[/\A>=\s*(\d+\.\d+\.\d+)(?:\s*,|\z)/, 1]
      raise Failure, "#{release.name}: expected a Crystal minimum in #{requirement.inspect}" unless floor

      [tree, floor]
    end
  end

  # Locks a scratch app that pins every commit release the way `amber new`
  # does, so the releases Amber brings in by version are locked as an app
  # locks them.
  def minecart_lock(lock)
    Dir.mktmpdir('pinned-release-app-') do |dir|
      dependencies = @list_of_releases.select { |release| release.pin == 'commit' }.to_h do |release|
        [release.name, { 'github' => release.repo, 'commit' => lock[release.name]['commit'] }]
      end
      manifest = { 'name' => 'pinned_release_probe', 'version' => '0.1.0', 'dependencies' => dependencies }
      File.write(File.join(dir, 'shard.yml'), YAML.dump(manifest))
      run('minecart', 'lock', chdir: dir)
      YAML.safe_load(File.read(File.join(dir, 'shard.lock'))).fetch('shards')
    end
  end

  def rewrite(path, old_lock, new_lock)
    text = read(path)
    new_lock.each do |name, new_fields|
      old_fields = old_lock[name]
      next unless old_fields

      %w[commit tree checksum].each do |field|
        text = text.gsub(old_fields[field], new_fields[field]) unless old_fields[field] == new_fields[field]
      end
      text = text.gsub(standalone_version(old_fields['version']), new_fields['version'])
    end
    File.write(File.join(@root, path), text)
  end

  # The version where it stands alone: after a space, quote, backtick or `v`,
  # and before anything but more of a version (0.10.3 is not 0.10.30).
  def standalone_version(version)
    /(?<![0-9A-Za-uw-z_.+-])#{Regexp.escape(version)}(?![0-9A-Za-z_-]|\.\d)/
  end

  def read(path)
    File.read(File.join(@root, path))
  end

  def run(*command, chdir: @root)
    output, status = Open3.capture2e(*command, chdir: chdir)
    raise Failure, "#{command.join(' ')} failed:\n#{output}" unless status.success?

    output
  end
end

if $PROGRAM_NAME == __FILE__
  command = ARGV.first
  unless %w[write check verify].include?(command)
    warn 'usage: ruby scripts/pinned_releases.rb write|check|verify'
    exit 2
  end
  begin
    PinnedReleases.new(File.expand_path('..', __dir__)).public_send(command)
  rescue PinnedReleases::Failure => e
    warn e.message
    exit 1
  end
end
