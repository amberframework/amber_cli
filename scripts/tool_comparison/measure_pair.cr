require "file_utils"
require "./report"

module Comparison
  # Runs one pair in a disposable project with isolated editor dependencies.
  class MeasurePair
    # Selects a reviewed pair and a private working directory.
    def initialize(@pair : Pair, @directory : String, @full : Bool)
    end

    # Collects the two sides before allowing any score.
    def perform : Result
      bad = measure(@pair.bad_path, @pair.bad)
      good = measure(@pair.good_path, @pair.good)
      reports = @pair.commands(@full).to_h { |tool| {tool, Observation.new(bad[tool], good[tool])} }
      Result.new(@pair.key, reports)
    end

    private def measure(path : String, source : String) : Hash(String, Array(Finding))
      root = Dir.current
      Dir.mkdir(@directory)
      begin
        Dir.cd(@directory) do
          Dir.mkdir_p(File.dirname(path))
          File.write(path, source)
          File.write("shard.yml", "name: coverage_sample\nversion: 0.1.0\n")
          findings = {} of String => Array(Finding)
          findings["ameba"] = execute("ameba", flags, path).ameba
          findings["library"] = execute("amber-lsp", %w(check --all --root . --format json), path).library
          {"alpha" => "crystal-alpha", "stock" => "crystal"}.each do |tool, binary|
            build = execute(binary, %w(build --no-color --no-codegen --warnings all), path)
            parsed = build.build
            findings[tool] = parsed.list_of_findings
            rejection = parsed.primary_error
            format = execute(binary, %w(tool format --no-color --check), path, source)
            findings["#{tool}-format"] = format.format(source, @pair.good, rejection)
            if @pair.measure_reach?(@full)
              reach = execute(binary, %w(tool unreachable --no-color --format json), path)
              findings["#{tool}-reach"] = reach.reach(rejection)
            end
          end
          FileUtils.cp("#{root}/shard.yml.fixture", "shard.yml")
          {"amber" => "amber_v2", "grant" => "tenancy"}.each do |library, pack|
            folder = "lib/#{library}/.amber-lsp/packs"
            Dir.mkdir_p(folder)
            FileUtils.cp("#{root}/#{pack}.yml.fixture", "#{folder}/#{pack}.yml")
          end
          findings["editor"] = execute("amber-lsp", ["--check"], path).editor
          raise InvalidReport.new("Tool changed #{path}") unless File.read(path) == source
          findings
        end
      ensure
        FileUtils.rm_r(@directory)
      end
    end

    private def flags : Array(String)
      args = %w(--no-color --format json)
      if @pair.config.empty?
        args << "--ignore-config"
      else
        File.write(".ameba.yml", @pair.config)
        args.concat(["--config", ".ameba.yml"])
      end
      if @pair.rule.starts_with?("Reverse/")
        args << "--all"
      else
        args.concat(["--only", @pair.rule])
      end
      args
    end

    private def execute(binary : String, args : Array(String), path : String, input : String = "") : Report
      output = IO::Memory.new
      error = IO::Memory.new
      args << (args.includes?("format") ? "-" : path)
      File.write("#{@directory}.active", "#{@pair.key} #{binary} #{args.join(' ')}")
      status = Process.run(binary, args, input: IO::Memory.new(input), output: output, error: error)
      failed_byte = @pair.key == "Lint/Syntax/encoding" && args.includes?("--check") && binary == "amber-lsp"
      unless {0, 1}.includes?(status.exit_code) || (failed_byte && status.exit_code == 2)
        raise InvalidReport.new("#{@pair.key} #{binary} #{args}: #{status} #{error}")
      end
      Report.new(path, output.to_s, error.to_s, status.success?)
    end
  end
end
