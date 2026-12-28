# frozen_string_literal: true

require "open3"

module VisionRecipe
  # Each file can change the release command, installed toolchain or frozen graph.
  INPUTS = %w[
    shard.yml shard.lock scripts/build_release_binaries.sh scripts/build_release.sh
    scripts/release_macos.sh scripts/package_binaries.sh scripts/check_macos_minimum.py scripts/macos_minimum
    scripts/install_released_crystal_alpha.sh scripts/install_pinned_minecart.sh
    scripts/install_ci_compiler.rb scripts/install_archives.sh scripts/homebrew_pinned.sh scripts/vision_gate/install_homebrew_amber_cli.sh
    scripts/vision_gate/recipe.rb .github/workflows/release.yml .github/workflows/vision-gate.yml
  ].freeze

  def self.mode(event, paths)
    return "release" unless event == "pull_request" && paths && !paths.empty?
    return "release" if paths.any? { |path| path.empty? || INPUTS.include?(path) }

    "ordinary"
  end

  # A depth-two checkout contains the tested merge and both parents. Reading
  # the trees covers deletions and both sides of renames without API pagination.
  def self.changed_paths(base)
    return unless base && base.match?(/\A[0-9a-f]{40}\z/)

    parents, status = Open3.capture2("git", "show", "-s", "--format=%P", "HEAD")
    return unless status.success? && parents.split.length == 2 && parents.split.first == base

    names, status = Open3.capture2("git", "diff", "--no-renames", "--name-only", "-z", base, "HEAD", "--")
    names.split("\0") if status.success? && names.end_with?("\0")
  end
end

if $PROGRAM_NAME == __FILE__
  puts VisionRecipe.mode(ENV["GITHUB_EVENT_NAME"], VisionRecipe.changed_paths(ARGV.first))
end
