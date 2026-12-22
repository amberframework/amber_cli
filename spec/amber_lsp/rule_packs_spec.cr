require "./spec_helper"
require "../../src/amber_lsp/check_file_for_diagnostics"

GRANT_TENANCY_PACK_FIXTURE_PATH = File.join(
  Dir.current,
  "spec",
  "fixtures",
  "rule_pack_apps",
  "row_app",
  "lib",
  "grant",
  ".amber-lsp",
  "packs",
  "tenancy.yml",
)

GRANT_TENANCY_REQUEST_PATHS = [
  "src/controllers/invoices_controller.cr",
  "src/channels/invoice_channel.cr",
  "src/sockets/invoice_socket.cr",
  "src/pipes/tenant_pipe.cr",
]

def install_tenancy_fixture_app(root : String, fixture_name : String) : Nil
  fixture_root = File.join(Dir.current, "spec", "fixtures", "rule_pack_apps", fixture_name)

  ["src", "config", "lib"].each do |directory_name|
    FileUtils.rm_rf(File.join(root, directory_name))
  end

  File.write(File.join(root, "shard.yml"), "name: #{fixture_name}\nversion: 0.1.0\n")

  ["src", "config"].each do |source_directory_name|
    source_directory = File.join(fixture_root, source_directory_name)
    next unless Dir.exists?(source_directory)

    FileUtils.cp_r(source_directory, root)
  end

  pack_path = File.join(root, "lib", "grant", ".amber-lsp", "packs", "tenancy.yml")
  Dir.mkdir_p(File.dirname(pack_path))
  File.write(pack_path, File.read(GRANT_TENANCY_PACK_FIXTURE_PATH))
end

def analyze_tenancy_fixture_source(
  root : String,
  relative_file_path : String,
  content : String,
) : Array(AmberLSP::Rules::Diagnostic)
  file_path = File.join(root, relative_file_path)
  Dir.mkdir_p(File.dirname(file_path))
  File.write(file_path, content)

  project_context = AmberLSP::ProjectContext.detect(root)
  analyzer = AmberLSP::Analyzer.new
  analyzer.configure(project_context)
  analyzer.analyze(file_path, content)
end

describe "the always mode" do
  it "runs a pack's rules in a project with no detected tenancy" do
    with_tempdir do |root|
      File.write(File.join(root, "shard.yml"), "name: plain_app\nversion: 0.1.0\n")
      pack_path = File.join(root, "lib", "amber", ".amber-lsp", "packs", "amber_v2.yml")
      Dir.mkdir_p(File.dirname(pack_path))
      File.write(pack_path, <<-YAML)
        pack: amber/v2
        library: amber
        version: 1.0.0
        modes:
          always:
            context: Build it this way.
        rules:
          - id: amber/narrow-nil
            modes: [always]
            severity: warning
            applies_to: ["src/**"]
            message: Narrow it.
            check:
              kind: line_regex
              pattern: 'not_nil!'
        YAML

      diagnostics = analyze_tenancy_fixture_source(root, "src/models/note.cr", "x.not_nil!\n")
      diagnostics.map(&.code).should contain("amber/narrow-nil")
    end
  end
end

def has_tenancy_diagnostic_code?(diagnostics : Array(AmberLSP::Rules::Diagnostic), code : String) : Bool
  diagnostics.any? { |diagnostic| diagnostic.code == code }
end

def tenancy_diagnostic_codes(diagnostics : Array(AmberLSP::Rules::Diagnostic)) : Array(String)
  diagnostics.map(&.code)
end

class UnexpectedRulePackReadError < Exception
end

class RaiseUnexpectedRulePackReadError < AmberLSP::LibraryRulePacks::LoadRulePacksForProject
  protected def read_rule_pack_contents(pack_path : String) : String
    raise UnexpectedRulePackReadError.new("unexpected read failure")
  end
end

describe "AmberLSP Grant tenancy rule pack v2" do
  before_each do
    AmberLSP::Rules::RuleRegistry.clear
  end

  it "loads the library pack from the harness-neutral dependency path" do
    with_tempdir do |root|
      install_tenancy_fixture_app(root, "row_app")

      project_context = AmberLSP::ProjectContext.detect(root)
      list_of_rule_packs = AmberLSP::LibraryRulePacks::LoadRulePacksForProject.new(project_context).load_rule_packs

      list_of_rule_packs.map(&.pack_id).should eq(["grant/tenancy"])
      File.exists?(File.join(root, "lib", "grant", ".amber-lsp", "packs", "tenancy.yml")).should be_true
      File.exists?(File.join(root, "lib", "grant", ".claude", "rules", "tenancy.yml")).should be_false
    end
  end

  it "loads and runs the Grant pack in the library's own repository" do
    with_tempdir do |root|
      install_tenancy_fixture_app(root, "row_app")
      File.write(File.join(root, "shard.yml"), "name: grant\nversion: 0.1.0\n")
      FileUtils.rm_rf(File.join(root, "lib"))

      own_repository_pack_path = File.join(root, ".amber-lsp", "packs", "tenancy.yml")
      Dir.mkdir_p(File.dirname(own_repository_pack_path))
      File.write(own_repository_pack_path, File.read(GRANT_TENANCY_PACK_FIXTURE_PATH))

      file_path = File.join(root, "src", "controllers", "invoices_controller.cr")
      content = "Invoice.unscoped.all\n"
      coverage = AmberLSP::AnalyzeFileWithCoverage.new(file_path, content).perform

      coverage.should be_a(AmberLSP::Coverage::Covered)
      if covered = coverage.as?(AmberLSP::Coverage::Covered)
        covered.list_of_diagnostics.map(&.code).should contain("grant/chained-unscoped-in-request-code")
      end
    end
  end

  it "records malformed, invalid, and unreadable pack files" do
    with_tempdir do |root|
      pack_directory = File.join(root, "lib", "grant", ".amber-lsp", "packs")
      Dir.mkdir_p(pack_directory)
      File.write(File.join(pack_directory, "malformed.yml"), "pack: [\n")
      File.write(File.join(pack_directory, "invalid.yml"), "pack: test\n")
      Dir.mkdir(File.join(pack_directory, "unreadable.yml"))

      project_context = AmberLSP::ProjectContext.new(root)
      loader = AmberLSP::LibraryRulePacks::LoadRulePacksForProject.new(project_context)
      list_of_rule_packs = loader.load_rule_packs

      list_of_rule_packs.should be_empty
      loader.list_of_load_failures.size.should eq(3)
      loader.list_of_load_failures.map(&.pack_path).should contain(File.join(pack_directory, "malformed.yml"))
      loader.list_of_load_failures.map(&.pack_path).should contain(File.join(pack_directory, "invalid.yml"))
      loader.list_of_load_failures.map(&.pack_path).should contain(File.join(pack_directory, "unreadable.yml"))
    end
  end

  it "fails coverage and --check when a library rule pack cannot be loaded" do
    with_tempdir do |root|
      install_tenancy_fixture_app(root, "row_app")
      File.write(
        File.join(root, "shard.yml"),
        "name: malformed_pack_app\nversion: 0.1.0\ndependencies:\n  grant:\n    github: amberframework/grant\n",
      )
      pack_path = File.join(root, "lib", "grant", ".amber-lsp", "packs", "tenancy.yml")
      File.write(pack_path, "pack: [\n")
      file_path = File.join(root, "src", "controllers", "invoices_controller.cr")
      content = "Invoice.unscoped.all\n"
      Dir.mkdir_p(File.dirname(file_path))
      File.write(file_path, content)

      coverage = AmberLSP::AnalyzeFileWithCoverage.new(file_path, content).perform
      coverage.should be_a(AmberLSP::Coverage::Failed)
      if failed = coverage.as?(AmberLSP::Coverage::Failed)
        failed.error.should contain(pack_path)
        failed.error.should contain("line")
      end

      output = IO::Memory.new
      exit_code = AmberLSP::CheckFileForDiagnostics.new(file_path, output).perform
      exit_code.should eq(2)
      output.to_s.should contain("amber-lsp: failed")
      output.to_s.should contain(pack_path)
    end
  end

  it "reports a syntax error on the broken file and keeps checking valid files when another project source fails to parse" do
    with_tempdir do |root|
      install_tenancy_fixture_app(root, "row_app")
      File.write(
        File.join(root, "shard.yml"),
        "name: malformed_model_app\nversion: 0.1.0\ndependencies:\n  amber:\n    github: amberframework/amber\n  grant:\n    github: amberframework/grant\n",
      )
      model_file_path = File.join(root, "src", "models", "invoice.cr")
      model_content = "class Invoice < Grant::Base\n  multitenant :account_id\n  column account_id : Int64\n"
      File.write(model_file_path, model_content)
      valid_model_path = File.join(root, "src", "models", "order.cr")
      File.write(
        valid_model_path,
        "class Order < Grant::Base\n  multitenant :account_id\n  column account_id : Int64\nend\n",
      )
      controller_file_path = File.join(root, "src", "controllers", "orders_controller.cr")
      controller_content = "Order.unscoped.all\n"
      Dir.mkdir_p(File.dirname(controller_file_path))
      File.write(controller_file_path, controller_content)

      # Checking the broken file reports an ordinary syntax diagnostic, not a rule-pack crash.
      broken_coverage = AmberLSP::AnalyzeFileWithCoverage.new(model_file_path, model_content).perform
      broken_coverage.should be_a(AmberLSP::Coverage::Covered)
      if covered = broken_coverage.as?(AmberLSP::Coverage::Covered)
        syntax_diag = covered.list_of_diagnostics.find { |diagnostic| diagnostic.code == "crystal/syntax-error" }
        syntax_diag.should_not be_nil
        if diag = syntax_diag
          diag.severity.should eq(AmberLSP::Rules::Severity::Error)
          diag.range.start.line.should eq(3)
        end
        covered.list_of_diagnostics.none? { |diagnostic| diagnostic.code == "grant/unparseable-project-source" }.should be_true
      end

      broken_output = IO::Memory.new
      broken_exit = AmberLSP::CheckFileForDiagnostics.new(model_file_path, broken_output).perform
      broken_exit.should eq(1)
      broken_output.to_s.should contain("amber-lsp: covered")
      broken_output.to_s.should contain("#{model_file_path}:4: error: crystal/syntax-error:")
      broken_output.to_s.should_not contain("ProjectSourceParseError")

      # Checking a valid file still catches real Grant tenancy findings on valid models
      # and reports the unparseable sibling file as a separate warning diagnostic.
      valid_coverage = AmberLSP::AnalyzeFileWithCoverage.new(controller_file_path, controller_content).perform
      valid_coverage.should be_a(AmberLSP::Coverage::Covered)
      if covered = valid_coverage.as?(AmberLSP::Coverage::Covered)
        codes = covered.list_of_diagnostics.map(&.code)
        codes.should contain("grant/chained-unscoped-in-request-code")
        codes.should contain("grant/unparseable-project-source")
        warning_diag = covered.list_of_diagnostics.find { |diagnostic| diagnostic.code == "grant/unparseable-project-source" }
        warning_diag.should_not be_nil
        if warn = warning_diag
          warn.severity.should eq(AmberLSP::Rules::Severity::Warning)
          warn.message.should contain("src/models/invoice.cr:4:")
        end
      end

      valid_output = IO::Memory.new
      valid_exit = AmberLSP::CheckFileForDiagnostics.new(controller_file_path, valid_output).perform
      valid_exit.should eq(1)
      valid_output.to_s.should contain("grant/chained-unscoped-in-request-code")
      valid_output.to_s.should contain("warning: grant/unparseable-project-source:")
      valid_output.to_s.should_not contain("amber-lsp: failed")
    end
  end

  it "warns and exits 0 for a controller whose own model is broken, until the code is an error or the model is fixed" do
    with_tempdir do |root|
      install_tenancy_fixture_app(root, "row_app")
      File.write(
        File.join(root, "shard.yml"),
        "name: broken_dependency_app\nversion: 0.1.0\ndependencies:\n  grant:\n    github: amberframework/grant\n",
      )
      model_file_path = File.join(root, "src", "models", "invoice.cr")
      broken_model = "class Invoice < Grant::Base\n  multitenant :account_id\n  column account_id : Int64\n"
      File.write(model_file_path, broken_model)
      controller_file_path = File.join(root, "src", "controllers", "invoices_controller.cr")
      Dir.mkdir_p(File.dirname(controller_file_path))
      File.write(controller_file_path, "Invoice.unscoped.all\n")

      warned_output = IO::Memory.new
      AmberLSP::CheckFileForDiagnostics.new(controller_file_path, warned_output).perform.should eq(0)
      warned_output.to_s.should contain("warning: grant/unparseable-project-source: Skipped unparseable project source src/models/invoice.cr:4:")
      warned_output.to_s.should_not contain("grant/chained-unscoped-in-request-code")

      configuration_path = File.join(root, ".amber-lsp.yml")
      File.write(configuration_path, "rules:\n  grant/unparseable-project-source:\n    severity: error\n")
      strict_output = IO::Memory.new
      AmberLSP::CheckFileForDiagnostics.new(controller_file_path, strict_output).perform.should eq(1)
      strict_output.to_s.should contain("error: grant/unparseable-project-source:")

      File.delete(configuration_path)
      File.write(model_file_path, "#{broken_model}end\n")
      fixed_output = IO::Memory.new
      AmberLSP::CheckFileForDiagnostics.new(controller_file_path, fixed_output).perform.should eq(1)
      fixed_output.to_s.should contain("grant/chained-unscoped-in-request-code")
      fixed_output.to_s.should_not contain("grant/unparseable-project-source")
    end
  end

  it "runs path-based rules on a controller symlinked from outside the project" do
    with_tempdir do |outer|
      root = File.join(outer, "app")
      Dir.mkdir_p(root)
      install_tenancy_fixture_app(root, "row_app")
      File.write(
        File.join(root, "shard.yml"),
        "name: linked_controller_app\nversion: 0.1.0\ndependencies:\n  grant:\n    github: amberframework/grant\n",
      )
      shared_file_path = File.join(outer, "shared_invoices.cr")
      File.write(shared_file_path, "Invoice.unscoped.all\n")
      controller_file_path = File.join(root, "src", "controllers", "invoices_controller.cr")
      Dir.mkdir_p(File.dirname(controller_file_path))
      File.symlink(shared_file_path, controller_file_path)

      output = IO::Memory.new
      AmberLSP::CheckFileForDiagnostics.new(controller_file_path, output).perform.should eq(1)
      output.to_s.should contain("grant/chained-unscoped-in-request-code")
    end
  end

  it "keeps checking a clean file and reports syntax_repro.cr without failing coverage (#102)" do
    with_tempdir do |root|
      install_tenancy_fixture_app(root, "row_app")
      File.write(
        File.join(root, "shard.yml"),
        "name: syntax_repro_app\nversion: 0.1.0\ndependencies:\n  amber:\n    github: amberframework/amber\n  grant:\n    github: amberframework/grant\n",
      )
      broken_path = File.join(root, "src", "syntax_repro.cr")
      ok_path = File.join(root, "src", "syntax_ok.cr")
      File.write(broken_path, "p(begin\n\"abc\nend)\n")
      File.write(ok_path, "x = 1\n")

      broken_output = IO::Memory.new
      broken_exit = AmberLSP::CheckFileForDiagnostics.new(broken_path, broken_output).perform
      broken_exit.should eq(1)
      broken_output.to_s.should contain("amber-lsp: covered 1 diagnostic, 1 error")
      broken_output.to_s.should contain("#{broken_path}:4: error: crystal/syntax-error: Unterminated string literal")

      ok_output = IO::Memory.new
      ok_exit = AmberLSP::CheckFileForDiagnostics.new(ok_path, ok_output).perform
      ok_exit.should eq(0)
      ok_output.to_s.should contain("amber-lsp: covered 1 diagnostic, 0 errors")
      ok_output.to_s.should contain("warning: grant/unparseable-project-source:")
      ok_output.to_s.should contain("src/syntax_repro.cr:4:1")

      context_output = IO::Memory.new
      AmberLSP::LibraryRulePacks::PrintDetectedRulePackContexts.new(["--root", root], context_output).perform.should eq(0)
      context_output.to_s.should contain("grant/tenancy (row)")
    end
  end

  it "does not scan project sources or emit unparseable warnings for always-mode line_regex packs or non-Crystal targets" do
    with_tempdir do |root|
      install_tenancy_fixture_app(root, "row_app")
      amber_pack_dir = File.join(root, "lib", "amber", ".amber-lsp", "packs")
      Dir.mkdir_p(amber_pack_dir)
      File.write(File.join(amber_pack_dir, "amber_v2.yml"), <<-YAML)
        pack: amber/v2
        library: amber
        version: 2.0.0
        modes:
          always:
            context: "Amber V2 rules."
        rules:
          - id: amber/no-legacy-render
            modes: [always]
            severity: warning
            applies_to: ["**/*.cr"]
            message: "Avoid render json:"
            check:
              kind: line_regex
              pattern: "render json:"
      YAML
      File.write(
        File.join(root, "shard.yml"),
        "name: dual_pack_app\nversion: 0.1.0\ndependencies:\n  amber:\n    github: amberframework/amber\n  grant:\n    github: amberframework/grant\n",
      )
      File.write(File.join(root, "src", "syntax_repro.cr"), "p(begin\n\"abc\nend)\n")
      ok_path = File.join(root, "src", "syntax_ok.cr")
      File.write(ok_path, "render json: \"ok\"\n")
      ecr_path = File.join(root, "src", "views", "index.ecr")
      Dir.mkdir_p(File.dirname(ecr_path))
      File.write(ecr_path, "<h1>Hello</h1>\n")

      ok_coverage = AmberLSP::AnalyzeFileWithCoverage.new(ok_path).perform
      ok_coverage.should be_a(AmberLSP::Coverage::Covered)
      if covered = ok_coverage.as?(AmberLSP::Coverage::Covered)
        codes = covered.list_of_diagnostics.map(&.code)
        codes.should contain("amber/no-legacy-render")
        codes.should contain("grant/unparseable-project-source")
        codes.should_not contain("amber/unparseable-project-source")
      end

      ecr_coverage = AmberLSP::AnalyzeFileWithCoverage.new(ecr_path).perform
      ecr_coverage.should be_a(AmberLSP::Coverage::Covered)
      if covered = ecr_coverage.as?(AmberLSP::Coverage::Covered)
        covered.list_of_diagnostics.should be_empty
      end
    end
  end

  it "canonicalizes symlinked roots, relative paths, unsaved buffers, and rule overrides for unparseable project sources" do
    with_tempdir do |outer|
      real_root = File.join(outer, "real_app")
      link_root = File.join(outer, "link_app")
      Dir.mkdir_p(real_root)
      install_tenancy_fixture_app(real_root, "row_app")
      File.write(
        File.join(real_root, "shard.yml"),
        "name: symlink_app\nversion: 0.1.0\ndependencies:\n  amber:\n    github: amberframework/amber\n  grant:\n    github: amberframework/grant\n",
      )
      broken_disk_path = File.join(real_root, "src", "syntax_repro.cr")
      File.write(broken_disk_path, "p(begin\n\"abc\nend)\n")
      File.symlink(real_root, link_root)

      # Symlinked project root + realpath file suppresses self-warning on the broken file.
      broken_coverage = AmberLSP::AnalyzeFileWithCoverage.new(broken_disk_path, File.read(broken_disk_path), link_root).perform
      broken_coverage.should be_a(AmberLSP::Coverage::Covered)
      if covered = broken_coverage.as?(AmberLSP::Coverage::Covered)
        codes = covered.list_of_diagnostics.map(&.code)
        codes.should contain("crystal/syntax-error")
        codes.should_not contain("grant/unparseable-project-source")
      end

      # Fixing the broken file in an unsaved LSP buffer clears both syntax and sibling warnings.
      fixed_coverage = AmberLSP::AnalyzeFileWithCoverage.new(broken_disk_path, "x = 1\n", link_root).perform
      fixed_coverage.should be_a(AmberLSP::Coverage::Covered)
      if covered = fixed_coverage.as?(AmberLSP::Coverage::Covered)
        covered.list_of_diagnostics.should be_empty
      end

      # Relative file_path when Dir.current != project_root still suppresses self-warning.
      analyzer = AmberLSP::Analyzer.new
      analyzer.configure(AmberLSP::ProjectContext.detect(real_root))
      rel_diagnostics = analyzer.analyze("src/syntax_repro.cr", File.read(broken_disk_path))
      rel_diagnostics.map(&.code).should contain("crystal/syntax-error")
      rel_diagnostics.map(&.code).should_not contain("grant/unparseable-project-source")

      # Disabling grant/unparseable-project-source via .amber-lsp.yml suppresses the sibling warning.
      File.write(File.join(real_root, ".amber-lsp.yml"), "rules:\n  grant/unparseable-project-source:\n    enabled: false\n")
      ok_path = File.join(real_root, "src", "syntax_ok.cr")
      File.write(ok_path, "x = 1\n")
      disabled_coverage = AmberLSP::AnalyzeFileWithCoverage.new(ok_path).perform
      disabled_coverage.should be_a(AmberLSP::Coverage::Covered)
      if covered = disabled_coverage.as?(AmberLSP::Coverage::Covered)
        covered.list_of_diagnostics.should be_empty
      end
    end
  end

  it "propagates unexpected pack read errors" do
    with_tempdir do |root|
      pack_path = File.join(root, "lib", "grant", ".amber-lsp", "packs", "tenancy.yml")
      Dir.mkdir_p(File.dirname(pack_path))
      File.write(pack_path, "pack: test\n")

      project_context = AmberLSP::ProjectContext.new(root)

      expect_raises(UnexpectedRulePackReadError, "unexpected read failure") do
        RaiseUnexpectedRulePackReadError.new(project_context).load_rule_packs
      end
    end
  end

  it "logs the exception class when the context command rejects its arguments" do
    log_backend = Log::MemoryBackend.new
    Log.setup(:error, log_backend)

    begin
      result = AmberLSP::LibraryRulePacks::PrintDetectedRulePackContexts.new(["--unexpected"]).perform

      result.should eq(1)
      log_backend.entries.last.message.should contain("ArgumentError")
    ensure
      Log.setup
    end
  end

  it "gives agents the Grant runtime context for detected modes" do
    with_tempdir do |root|
      install_tenancy_fixture_app(root, "row_app")
      project_context = AmberLSP::ProjectContext.detect(root)
      rule_pack = AmberLSP::LibraryRulePacks::LoadRulePacksForProject.new(project_context).load_rule_packs.first

      rule_pack.should_not be_nil
      if loaded_rule_pack = rule_pack
        row_context = loaded_rule_pack.modes_by_name["row"].guidance_text
        row_context.should contain("detected from the app's `multitenant` model macros")
        row_context.should contain("ScopedRawSqlError")
        row_context.should contain("fiber-local")
        schema_context = loaded_rule_pack.modes_by_name["schema"].guidance_text
        schema_context.should contain("default search path without an error")
        schema_context.should contain("PostgreSQL")
      end
    end
  end

  it "loads exactly ten rules with only the two intended errors" do
    with_tempdir do |root|
      install_tenancy_fixture_app(root, "row_app")
      project_context = AmberLSP::ProjectContext.detect(root)
      loaded_rule_pack = AmberLSP::LibraryRulePacks::LoadRulePacksForProject.new(project_context).load_rule_packs.first

      loaded_rule_pack.should_not be_nil
      if rule_pack = loaded_rule_pack
        rule_pack.list_of_rules.size.should eq(10)
        rule_pack.list_of_rules.count { |rule| rule.severity_name == "error" }.should eq(2)
        rule_pack.list_of_rules.count { |rule| rule.severity_name == "warning" }.should eq(8)
      end
    end
  end

  it "runs a pack in a non-Amber app and detects the account_id macro argument" do
    with_tempdir do |root|
      install_tenancy_fixture_app(root, "row_app")
      project_context = AmberLSP::ProjectContext.detect(root)
      project_context.amber_project?.should be_false

      diagnostics = analyze_tenancy_fixture_source(
        root,
        "src/controllers/invoices_controller.cr",
        "Invoice.unscoped.all\n",
      )

      has_tenancy_diagnostic_code?(diagnostics, "grant/chained-unscoped-in-request-code").should be_true
      diagnostics.any? do |diagnostic|
        diagnostic.code == "grant/chained-unscoped-in-request-code" &&
          diagnostic.severity == AmberLSP::Rules::Severity::Error
      end.should be_true
    end
  end

  it "reports chainable unscoped calls in each request path and allows block-form unscoped" do
    with_tempdir do |root|
      install_tenancy_fixture_app(root, "row_app")

      GRANT_TENANCY_REQUEST_PATHS.each do |relative_path|
        diagnostics = analyze_tenancy_fixture_source(root, relative_path, "Invoice.unscoped.all\n")
        has_tenancy_diagnostic_code?(diagnostics, "grant/chained-unscoped-in-request-code").should be_true

        block_diagnostics = analyze_tenancy_fixture_source(
          root,
          relative_path,
          "Invoice.unscoped { Invoice.all }\n",
        )
        has_tenancy_diagnostic_code?(block_diagnostics, "grant/chained-unscoped-in-request-code").should be_false
      end
    end
  end

  it "reports unscoped bulk writes and leaves scoped writes clean" do
    with_tempdir do |root|
      install_tenancy_fixture_app(root, "row_app")

      bulk_write_diagnostics = analyze_tenancy_fixture_source(
        root,
        "src/jobs/delete_invoices_job.cr",
        "Invoice.unscoped.delete_all\n",
      )
      has_tenancy_diagnostic_code?(bulk_write_diagnostics, "grant/chained-unscoped-bulk-write").should be_true
      bulk_write_diagnostics.any? do |diagnostic|
        diagnostic.code == "grant/chained-unscoped-bulk-write" && diagnostic.severity == AmberLSP::Rules::Severity::Error
      end.should be_true

      scoped_write_diagnostics = analyze_tenancy_fixture_source(
        root,
        "src/jobs/delete_invoices_job.cr",
        "Invoice.where(id: 1).delete_all\n",
      )
      has_tenancy_diagnostic_code?(scoped_write_diagnostics, "grant/chained-unscoped-bulk-write").should be_false

      spec_diagnostics = analyze_tenancy_fixture_source(
        root,
        "spec/delete_invoices_spec.cr",
        "Invoice.unscoped.update_all({\"status\" => \"archived\"})\n",
      )
      has_tenancy_diagnostic_code?(spec_diagnostics, "grant/chained-unscoped-bulk-write").should be_false

      db_diagnostics = analyze_tenancy_fixture_source(
        root,
        "db/backfill.cr",
        "Invoice.unscoped.delete_all\n",
      )
      has_tenancy_diagnostic_code?(db_diagnostics, "grant/chained-unscoped-bulk-write").should be_false
    end
  end

  it "warns about chainable unscoped reads outside request code and excludes bulk writes" do
    with_tempdir do |root|
      install_tenancy_fixture_app(root, "row_app")

      read_diagnostics = analyze_tenancy_fixture_source(root, "src/jobs/read_invoices_job.cr", "Invoice.unscoped.all\n")
      has_tenancy_diagnostic_code?(read_diagnostics, "grant/chained-unscoped-on-tenant-model").should be_true

      request_diagnostics = analyze_tenancy_fixture_source(
        root,
        "src/controllers/invoices_controller.cr",
        "Invoice.unscoped.all\n",
      )
      has_tenancy_diagnostic_code?(request_diagnostics, "grant/chained-unscoped-on-tenant-model").should be_false

      write_diagnostics = analyze_tenancy_fixture_source(
        root,
        "src/jobs/delete_invoices_job.cr",
        "Invoice.unscoped.delete_all\n",
      )
      has_tenancy_diagnostic_code?(write_diagnostics, "grant/chained-unscoped-on-tenant-model").should be_false

      scoped_read_diagnostics = analyze_tenancy_fixture_source(root, "src/jobs/read_invoices_job.cr", "Invoice.all\n")
      has_tenancy_diagnostic_code?(scoped_read_diagnostics, "grant/chained-unscoped-on-tenant-model").should be_false
    end
  end

  it "warns about block-form unscoped in request code and allows the default scope" do
    with_tempdir do |root|
      install_tenancy_fixture_app(root, "row_app")

      unsafe_diagnostics = analyze_tenancy_fixture_source(
        root,
        "src/controllers/invoices_controller.cr",
        "Invoice.unscoped { Invoice.all }\n",
      )
      has_tenancy_diagnostic_code?(unsafe_diagnostics, "grant/unscoped-block-in-request-code").should be_true

      safe_diagnostics = analyze_tenancy_fixture_source(
        root,
        "src/controllers/invoices_controller.cr",
        "Invoice.all\n",
      )
      has_tenancy_diagnostic_code?(safe_diagnostics, "grant/unscoped-block-in-request-code").should be_false
    end
  end

  it "warns when spawn is inside either tenant block and allows spawn outside" do
    with_tempdir do |root|
      install_tenancy_fixture_app(root, "row_app")
      row_diagnostics = analyze_tenancy_fixture_source(
        root,
        "src/jobs/invoice_job.cr",
        "Grant::Tenant.with(7) { spawn { Invoice.all } }\n",
      )
      has_tenancy_diagnostic_code?(row_diagnostics, "grant/spawn-inside-tenant-block").should be_true

      outside_diagnostics = analyze_tenancy_fixture_source(
        root,
        "src/jobs/invoice_job.cr",
        "spawn { Invoice.all }\n",
      )
      has_tenancy_diagnostic_code?(outside_diagnostics, "grant/spawn-inside-tenant-block").should be_false

      install_tenancy_fixture_app(root, "schema_app")
      schema_diagnostics = analyze_tenancy_fixture_source(
        root,
        "src/jobs/invoice_job.cr",
        "Grant::SchemaTenant.with(\"acme\") { spawn { Invoice.all } }\n",
      )
      has_tenancy_diagnostic_code?(schema_diagnostics, "grant/spawn-inside-tenant-block").should be_true
    end
  end

  it "uses captured tenant columns and skips a model whose table the column references" do
    with_tempdir do |root|
      install_tenancy_fixture_app(root, "row_app")

      missing_macro = File.read(File.join(
        Dir.current,
        "spec",
        "fixtures",
        "rule_pack_apps",
        "row_app",
        "src",
        "models",
        "invoice_export.cr",
      ))
      missing_diagnostics = analyze_tenancy_fixture_source(root, "src/models/invoice_export.cr", missing_macro)
      has_tenancy_diagnostic_code?(missing_diagnostics, "grant/tenant-column-without-multitenant").should be_true
      missing_diagnostics.any? do |diagnostic|
        diagnostic.code == "grant/tenant-column-without-multitenant" && diagnostic.message.includes?("account_id")
      end.should be_true

      declared_macro = missing_macro.sub("column account_id : Int64", "column account_id : Int64\n  multitenant :account_id")
      declared_diagnostics = analyze_tenancy_fixture_source(root, "src/models/invoice_export.cr", declared_macro)
      has_tenancy_diagnostic_code?(declared_diagnostics, "grant/tenant-column-without-multitenant").should be_false

      referenced_table = File.read(File.join(
        Dir.current,
        "spec",
        "fixtures",
        "rule_pack_apps",
        "row_app",
        "src",
        "models",
        "account.cr",
      ))
      referenced_diagnostics = analyze_tenancy_fixture_source(root, "src/models/account.cr", referenced_table)
      has_tenancy_diagnostic_code?(referenced_diagnostics, "grant/tenant-column-without-multitenant").should be_false

      unrelated_column = missing_macro.sub("account_id", "owner_id")
      unrelated_diagnostics = analyze_tenancy_fixture_source(root, "src/models/invoice_export.cr", unrelated_column)
      has_tenancy_diagnostic_code?(unrelated_diagnostics, "grant/tenant-column-without-multitenant").should be_false
    end
  end

  it "finds raw connection SQL naming a row tenant table but ignores model raw SQL" do
    with_tempdir do |root|
      install_tenancy_fixture_app(root, "row_app")

      connection_sql = <<-CRYSTAL
        Invoice.adapter.open do |db|
          db.exec("SELECT * FROM invoices WHERE account_id = 7")
        end
        CRYSTAL
      connection_diagnostics = analyze_tenancy_fixture_source(root, "src/jobs/raw_report_job.cr", connection_sql)
      has_tenancy_diagnostic_code?(connection_diagnostics, "grant/raw-connection-sql-on-tenant-table").should be_true

      model_raw_sql = <<-CRYSTAL
        Invoice.unscoped do
          Invoice.exec("SELECT * FROM invoices")
        end
        CRYSTAL
      model_diagnostics = analyze_tenancy_fixture_source(root, "src/jobs/raw_report_job.cr", model_raw_sql)
      has_tenancy_diagnostic_code?(model_diagnostics, "grant/raw-connection-sql-on-tenant-table").should be_false

      other_table_sql = <<-CRYSTAL
        Invoice.adapter.open do |db|
          db.exec("SELECT * FROM audit_events")
        end
        CRYSTAL
      other_table_diagnostics = analyze_tenancy_fixture_source(root, "src/jobs/raw_report_job.cr", other_table_sql)
      has_tenancy_diagnostic_code?(other_table_diagnostics, "grant/raw-connection-sql-on-tenant-table").should be_false

      default_table_model = File.read(File.join(
        Dir.current,
        "spec",
        "fixtures",
        "rule_pack_apps",
        "row_app",
        "src",
        "models",
        "ledger_entry.cr",
      ))
      analyze_tenancy_fixture_source(root, "src/models/ledger_entry.cr", default_table_model)
      default_table_sql = <<-CRYSTAL
        Grant::Connections["primary"][:writer].open do |db|
          db.scalar("SELECT COUNT(*) FROM ledger_entry")
        end
        CRYSTAL
      default_table_diagnostics = analyze_tenancy_fixture_source(root, "src/jobs/raw_report_job.cr", default_table_sql)
      has_tenancy_diagnostic_code?(default_table_diagnostics, "grant/raw-connection-sql-on-tenant-table").should be_true

      annotated_table_model = File.read(File.join(
        Dir.current,
        "spec",
        "fixtures",
        "rule_pack_apps",
        "row_app",
        "src",
        "models",
        "custom_document.cr",
      ))
      analyze_tenancy_fixture_source(root, "src/models/custom_document.cr", annotated_table_model)
      annotated_table_sql = <<-CRYSTAL
        Grant::Connections["primary"][:writer].open do |db|
          db.query("SELECT * FROM custom_documents") { }
        end
        CRYSTAL
      annotated_table_diagnostics = analyze_tenancy_fixture_source(root, "src/jobs/raw_report_job.cr", annotated_table_sql)
      has_tenancy_diagnostic_code?(annotated_table_diagnostics, "grant/raw-connection-sql-on-tenant-table").should be_true
    end
  end

  it "warns about Tenant.clear outside specs and allows it in specs" do
    with_tempdir do |root|
      install_tenancy_fixture_app(root, "row_app")

      app_diagnostics = analyze_tenancy_fixture_source(
        root,
        "src/jobs/reset_tenant_job.cr",
        "Grant::Tenant.clear\n",
      )
      has_tenancy_diagnostic_code?(app_diagnostics, "grant/tenant-clear-in-app-code").should be_true

      spec_diagnostics = analyze_tenancy_fixture_source(
        root,
        "spec/reset_tenant_spec.cr",
        "Grant::Tenant.clear\n",
      )
      has_tenancy_diagnostic_code?(spec_diagnostics, "grant/tenant-clear-in-app-code").should be_false

      other_clear = analyze_tenancy_fixture_source(root, "src/jobs/reset_tenant_job.cr", "Grant::SchemaTenant.clear\n")
      has_tenancy_diagnostic_code?(other_clear, "grant/tenant-clear-in-app-code").should be_false
    end
  end

  it "warns about schema queries outside a tenant block and skips excluded models" do
    with_tempdir do |root|
      install_tenancy_fixture_app(root, "schema_app")

      unsafe_diagnostics = analyze_tenancy_fixture_source(root, "src/jobs/rebuild_invoice_job.cr", "Invoice.all\n")
      has_tenancy_diagnostic_code?(unsafe_diagnostics, "grant/schema-query-outside-tenant").should be_true

      scoped_diagnostics = analyze_tenancy_fixture_source(
        root,
        "src/jobs/rebuild_invoice_job.cr",
        "Grant::SchemaTenant.with(\"acme\") { Invoice.all }\n",
      )
      has_tenancy_diagnostic_code?(scoped_diagnostics, "grant/schema-query-outside-tenant").should be_false

      excluded_diagnostics = analyze_tenancy_fixture_source(root, "src/jobs/rebuild_invoice_job.cr", "Country.all\n")
      has_tenancy_diagnostic_code?(excluded_diagnostics, "grant/schema-query-outside-tenant").should be_false

      request_diagnostics = analyze_tenancy_fixture_source(
        root,
        "src/controllers/invoices_controller.cr",
        "Invoice.all\n",
      )
      has_tenancy_diagnostic_code?(request_diagnostics, "grant/schema-query-outside-tenant").should be_false
    end
  end

  it "detects schema mode from schema_tenant_excluded without requiring a with call" do
    with_tempdir do |root|
      install_tenancy_fixture_app(root, "schema_app")
      File.delete(File.join(root, "config", "tenant_scope.cr"))

      diagnostics = analyze_tenancy_fixture_source(root, "src/jobs/rebuild_invoice_job.cr", "Invoice.all\n")

      has_tenancy_diagnostic_code?(diagnostics, "grant/schema-query-outside-tenant").should be_true
    end
  end

  it "warns when both source-detected modes appear and leaves either mode alone" do
    with_tempdir do |root|
      install_tenancy_fixture_app(root, "mixed_app")

      mixed_diagnostics = analyze_tenancy_fixture_source(root, "src/jobs/check_tenant_job.cr", "Invoice.all\n")
      has_tenancy_diagnostic_code?(mixed_diagnostics, "grant/tenancy-modes-mixed").should be_true
      mixed_diagnostics.any? do |diagnostic|
        diagnostic.code == "grant/tenancy-modes-mixed" && diagnostic.message.includes?("docs/schema_tenancy.md")
      end.should be_true

      install_tenancy_fixture_app(root, "row_app")
      row_diagnostics = analyze_tenancy_fixture_source(root, "src/jobs/check_tenant_job.cr", "Invoice.all\n")
      has_tenancy_diagnostic_code?(row_diagnostics, "grant/tenancy-modes-mixed").should be_false

      install_tenancy_fixture_app(root, "schema_app")
      schema_diagnostics = analyze_tenancy_fixture_source(root, "src/jobs/check_tenant_job.cr", "Invoice.all\n")
      has_tenancy_diagnostic_code?(schema_diagnostics, "grant/tenancy-modes-mixed").should be_false
    end
  end

  it "ignores tenancy keys in shard.yml and reports no diagnostics for an app with no tenancy" do
    with_tempdir do |root|
      install_tenancy_fixture_app(root, "no_tenancy_app")
      File.write(
        File.join(root, "shard.yml"),
        "name: no_tenancy_app\nversion: 0.1.0\ngrant:\n  tenancy: row\n",
      )
      Dir.mkdir_p(File.join(root, "spec"))
      File.write(File.join(root, "spec", "fake_tenancy.cr"), "Grant::SchemaTenant.with(\"spec\") { nil }\n")
      Dir.mkdir_p(File.join(root, "lib", "other"))
      File.write(File.join(root, "lib", "other", "fake_tenancy.cr"), "Grant::SchemaTenant.with(\"lib\") { nil }\n")
      File.write(
        File.join(root, "src", "models", "commented_macro.cr"),
        "# multitenant :account_id\nMESSAGE = \"schema_tenant_excluded\"\nclass Invoice\n  def configure\n    multitenant :account_id\n  end\nend\n",
      )

      diagnostics = analyze_tenancy_fixture_source(root, "src/jobs/clean_job.cr", "Grant::Tenant.clear\nInvoice.all\n")

      diagnostics.should be_empty
      File.read(File.join(root, "shard.yml")).should contain("grant:")
    end
  end

  it "keeps coverage and warns when a config Crystal file has a syntax error" do
    with_tempdir do |root|
      install_tenancy_fixture_app(root, "row_app")
      File.write(
        File.join(root, "shard.yml"),
        "name: malformed_source_app\nversion: 0.1.0\ndependencies:\n  grant:\n    github: amberframework/grant\n",
      )
      Dir.mkdir_p(File.join(root, "config"))
      broken_file_path = File.join(root, "config", "broken.cr")
      File.write(broken_file_path, "Grant::SchemaTenant.with(\"broken\") do\n")
      file_path = File.join(root, "src", "jobs", "clean_job.cr")
      content = "Invoice.all\n"
      Dir.mkdir_p(File.dirname(file_path))
      File.write(file_path, content)

      coverage = AmberLSP::AnalyzeFileWithCoverage.new(file_path, content).perform

      coverage.should be_a(AmberLSP::Coverage::Covered)
      if covered = coverage.as?(AmberLSP::Coverage::Covered)
        warning_diag = covered.list_of_diagnostics.find { |diagnostic| diagnostic.code == "grant/unparseable-project-source" }
        warning_diag.should_not be_nil
        if warn = warning_diag
          warn.severity.should eq(AmberLSP::Rules::Severity::Warning)
          warn.message.should contain("config/broken.cr:2:")
        end
      end
    end
  end
end
