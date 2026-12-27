# frozen_string_literal: true

require "yaml"

# Read the same pins the release job passes to the shared bottle installer.
module CiCompiler
  SHA = /\A[0-9a-f]{40}\z/
  PINS = {
    "BREW_COMMIT" => SHA, "CORE_COMMIT" => SHA, "TAP_COMMIT" => SHA,
    "COMPILER_VERSION" => /\A\d+\.\d+\.\d+-incremental-\d+(?:_[1-9]\d*)?\z/,
  }.freeze

  def self.arguments(env)
    PINS.map do |key, pattern|
      value = env[key]
      raise ArgumentError, "invalid release pin: #{key}" unless value.is_a?(String) && pattern.match?(value)

      value
    end
  end
end

if $PROGRAM_NAME == __FILE__
  pins = YAML.safe_load(File.read(".github/workflows/release.yml")).fetch("env", {})
  args = CiCompiler.arguments(pins)
  report = File.join(ENV.fetch("RUNNER_TEMP"), "compiler-install.txt")
  ok = system({"HOMEBREW_NO_AUTO_UPDATE" => "1"}, "bash", "scripts/install_released_crystal_alpha.sh", *args, report)
  exit($?.exitstatus || 1) unless ok
  File.open(ENV.fetch("GITHUB_ENV"), "a") { |file| file.puts "CRYSTAL=crystal-alpha" }
end
