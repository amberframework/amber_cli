# frozen_string_literal: true

require "yaml"

# Check the release defaults before installing the matching archive pair.
module CiCompiler
  SHA = /\A[0-9a-f]{40}\z/
  PINS = {
    "BREW_COMMIT" => SHA, "CORE_COMMIT" => SHA, "TAP_COMMIT" => SHA,
    "COMPILER_VERSION" => /\A\d+\.\d+\.\d+-incremental-\d+(?:_[1-9]\d*)?\z/,
  }.freeze

  def self.arguments(env)
    PINS.map do |key, pattern|
      value = env.is_a?(Hash) ? env[key] : nil
      raise ArgumentError, "invalid release pin: #{key}" unless value.is_a?(String) && pattern.match?(value)

      value
    end
  end
end

if $PROGRAM_NAME == __FILE__
  begin
    doc = YAML.safe_load(File.read(".github/workflows/release.yml"))
    args = CiCompiler.arguments(doc.is_a?(Hash) ? doc["env"] : nil)
  rescue ArgumentError => error
    abort error.message
  rescue SystemCallError, Psych::Exception
    abort "cannot read release compiler pins"
  end
  abort "unsupported archive version: #{args.last}" unless args.last == "1.22.3-incremental-12"
  exec "bash", "scripts/install_archives.sh"
end
