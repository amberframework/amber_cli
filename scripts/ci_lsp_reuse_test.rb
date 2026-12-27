# frozen_string_literal: true

# Exercise the two job definitions, including the actual shell step that supplies
# the binary the integration specs launch. A release compile has different flags.
require "yaml"
require "tmpdir"
require "open3"

jobs = YAML.safe_load(File.read(File.expand_path("../.github/workflows/ci.yml", __dir__)), aliases: true).fetch("jobs")

def check_steps(job, steps)
  commands = steps.map { |step| step["run"].to_s }
  ordinary = commands.flat_map(&:lines).select do |line|
    line.include?("crystal-alpha build src/amber_lsp.cr ") && !line.include?("--release")
  end
  expected = "crystal-alpha build src/amber_lsp.cr --no-debug -o amber-lsp"
  raise "#{job} needs one regular LSP build" unless ordinary.map(&:strip) == [expected]

  prepare = steps.index { |step| step["name"] == "Prepare the compiled LSP for integration specs" }
  tests = commands.index("crystal-alpha spec")
  build = commands.index { |cmd| cmd.strip == expected }
  raise "LSP steps out of order" unless build && prepare && tests && build < prepare && prepare < tests
  if job == "test" && !commands.any? { |line| line.include?("crystal-alpha build src/amber_lsp.cr --release --no-debug -o amber_lsp") }
    raise "missing release LSP build"
  end

  commands.fetch(prepare)
end

def rejects(job, steps, reason)
  check_steps(job, steps)
  raise "unexpectedly accepted #{reason}"
rescue RuntimeError => error
  raise unless error.message == reason
end

def exercise(command, failure = nil, env = {})
  _, err, status = Open3.capture3(env, "/bin/bash", "-e", "-c", command)
  if failure
    raise "expected #{failure}, got #{status}: #{err}" unless status.exitstatus == 1 && err.lines.last.to_s.strip == failure
  else
    raise "preparation failed: #{err}" unless status.success?
    raise "copy differs" unless File.binread("bin/amber-lsp") == File.binread("amber-lsp")
    raise "lost executable" unless File.executable?("bin/amber-lsp") && File.executable?("amber-lsp")
  end
end

%w[test test-macos].each do |job|
  steps = jobs.fetch(job).fetch("steps")
  command = check_steps(job, steps)
  build = steps.find { |s| s["name"] == "Compile LSP" }
  rejects(job, steps + [build], "#{job} needs one regular LSP build")
  rejects(job, steps - [build], "#{job} needs one regular LSP build")
  prepare = steps.find { |s| s["run"] == command }
  rejects(job, steps - [prepare], "LSP steps out of order")
  rejects(job, steps - [prepare] + [prepare], "LSP steps out of order")
  if job == "test"
    rejects(job, steps.reject { |s| s["name"] == "Build release binaries" }, "missing release LSP build")
  end

  Dir.mktmpdir do |dir|
    Dir.chdir(dir) do
      source = "amber-lsp"
      target = "bin/amber-lsp"
      invalid = "missing or unusable amber-lsp"
      failed = "cannot prepare bin/amber-lsp"
      exercise(command, invalid)
      File.write(source, "")
      File.chmod(0o755, source)
      exercise(command, invalid)
      File.write(source, "#!/bin/sh\nexit 0\n")
      File.chmod(0o644, source)
      exercise(command, invalid)
      raise "published invalid input" if File.exist?(target)
      File.chmod(0o755, source)
      exercise(command)
      File.write(target, "stale")
      exercise(command)
      File.unlink(target)
      Dir.mkdir(target)
      exercise(command, failed)
      Dir.rmdir(target)
      # A broken copy utility must not let the integration specs run.
      ["printf x >> bin/amber-lsp", "chmod -x bin/amber-lsp"].each do |fault|
        File.write("install", "#!/bin/sh\n/bin/cp amber-lsp bin/amber-lsp\n#{fault}\n")
        File.chmod(0o755, "install")
        exercise(command, failed, "PATH" => "#{dir}:#{ENV.fetch("PATH")}")
      end
    end
  end
  puts "#{job} reuses the compiled LSP"
end
