# frozen_string_literal: true

require "yaml"

# Check the release defaults before installing the matching archive pair.
module CiCompiler
  SHA = /\A[0-9a-f]{40}\z/
  PINS = {
    "BREW_COMMIT" => SHA, "CORE_COMMIT" => SHA, "TAP_COMMIT" => SHA,
    "COMPILER_VERSION" => /\A\d+\.\d+\.\d+-incremental-\d+(?:_[1-9]\d*)?\z/,
  }.freeze

  # Only full Mac suites build the standard library API index. The release
  # archive bundles LLVM's runtime, while src/docs_main.cr needs llvm-config.
  def self.needs_llvm_config?(job)
    %w[test-macos build-macos].include?(job)
  end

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
  %w[RUNNER_TEMP GITHUB_PATH GITHUB_ENV].each do |field|
    abort "missing #{field}" if ENV.fetch(field, "").empty?
  end
  if CiCompiler.needs_llvm_config?(ENV["GITHUB_JOB"])
    install = <<~'SH'
      set -euo pipefail
      # Publish the single verified llvm-config path. Keep Homebrew's own
      # shell environment and search paths in this subprocess.
      docs_env="$GITHUB_ENV"
      unset GITHUB_PATH GITHUB_ENV
      source scripts/homebrew_pinned.sh
      # Keep errexit active inside both sourced functions.
      trap 'echo "Homebrew setup failed" >&2; exit 1' EXIT
      homebrew_setup "$1" "$2"
      trap 'echo "Homebrew llvm@21 install failed" >&2; exit 1' EXIT
      homebrew_install_pinned llvm@21
      trap - EXIT
      config="$HOMEBREW_PINNED_PREFIX/opt/llvm@21/bin/llvm-config"
      if [[ ! -x "$config" ]] || ! version=$("$config" --version) || [[ "$version" != 21.1.8 ]]; then
        echo "expected llvm-config 21.1.8" >&2
        exit 1
      fi
      echo "LLVM_CONFIG=$config" >> "$docs_env"
    SH
    exit($?&.exitstatus || 1) unless system("bash", "-c", install, "install-docs-llvm", args[0], args[1])
  end
  exec "bash", "scripts/install_archives.sh"
end
