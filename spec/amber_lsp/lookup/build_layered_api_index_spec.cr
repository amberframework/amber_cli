require "../spec_helper"
require "../../../src/amber_lsp/lookup/build_layered_api_index"

describe "AmberLSP::Lookup::BuildLayeredAPIIndex#perform" do
  it "builds project and standard library layers, then reuses their fresh cache" do
    with_tempdir do |root|
      project_root = File.join(root, "project")
      cache_root = File.join(root, "cache")
      Dir.mkdir_p(File.join(project_root, "src"))
      Dir.mkdir_p(File.join(project_root, "lib", "tiny", "src"))
      Dir.mkdir_p(File.join(project_root, "lib", "sibling", "src"))
      Dir.mkdir_p(File.join(project_root, ".amber-lsp", "api"))
      Dir.mkdir_p(File.join(project_root, "lib", "tiny", ".amber-lsp", "api"))
      File.write(
        File.join(project_root, "shard.yml"),
        "name: lookup_fixture\nversion: 1.0.0\ndependencies:\n  tiny:\n    github: example/tiny\ntargets:\n  app:\n    main: src/lookup_fixture.cr\n",
      )
      File.write(
        File.join(project_root, "shard.lock"),
        "version: 2.0\nshards:\n  sibling:\n    git: https://example.test/sibling.git\n    version: 1.0.0+git.commit.abcd\n  tiny:\n    git: https://example.test/tiny.git\n    version: 1.2.3+git.commit.abcd\n",
      )
      File.write(
        File.join(project_root, "lib", "tiny", "shard.yml"),
        "name: tiny\nversion: 1.2.3\n",
      )
      File.write(
        File.join(project_root, "lib", "tiny", "src", "tiny.cr"),
        "require \"sibling\"\nmodule Tiny\n  class Client\n    def ping : Bool\n      true\n    end\n\n    def sibling_token : Sibling::Token\n      Sibling::Token.new\n    end\n  end\nend\n",
      )
      File.write(
        File.join(project_root, "lib", "tiny", "src", "ui.cr"),
        "module Tiny\n  module UI\n    class Label\n      def text=(new_text : String) : String\n        new_text\n      end\n    end\n  end\nend\n",
      )
      File.write(
        File.join(project_root, "lib", "tiny", "src", "components.cr"),
        "module Tiny\n  class FrameworkRegistry\n  end\n\n  class Client\n    def ping : Bool\n      true\n    end\n  end\nend\n",
      )
      File.write(File.join(project_root, "lib", "tiny", "src", "broken.cr"), "module Tiny\n  class Broken\n")
      File.write(
        File.join(project_root, "lib", "sibling", "src", "sibling.cr"),
        "module Sibling\n  class Token\n  end\nend\n",
      )
      File.write(
        File.join(project_root, "src", "lookup_fixture.cr"),
        "require \"tiny\"\nclass FixtureUser\n  def id : Int64?\n    1_i64\n  end\nend\n",
      )
      File.write(
        File.join(project_root, ".amber-lsp", "api", "lookup_fixture.yml"),
        "card_version: 1\nlibrary: lookup_fixture\napplies_to: 1.0.0\ndocs_flags:\n  - fixture_docs\n",
      )
      File.write(
        File.join(project_root, "lib", "tiny", ".amber-lsp", "api", "tiny.yml"),
        "card_version: 1\nlibrary: tiny\napplies_to: '~> 1.2.0'\ndocs_flags:\n  - tiny_docs\n",
      )

      builder = AmberLSP::Lookup::BuildLayeredAPIIndex.new(project_root, cache_root)
      first_build = builder.perform
      second_build = builder.perform

      project_layer = first_build.find { |cached| cached.layer.try(&.layer_kind) == "project" }
      library_layer = first_build.find do |cached|
        cached.layer.try(&.layer_kind) == "library" && cached.layer.try(&.layer_name) == "tiny"
      end
      standard_library_layer = first_build.find { |cached| cached.layer.try(&.layer_kind) == "stdlib" }
      project_layer.should_not be_nil
      library_layer.should_not be_nil
      standard_library_layer.should_not be_nil
      project_layer.not_nil!.freshness.should eq("fresh")
      library_layer.not_nil!.freshness.should eq("fresh")
      standard_library_layer.not_nil!.freshness.should eq("fresh")
      project_layer.not_nil!.layer.not_nil!.docs_flags.should eq(["fixture_docs"])
      library_layer.not_nil!.layer.not_nil!.docs_flags.should eq(["tiny_docs"])

      fixture_user = project_layer.not_nil!.layer.not_nil!.list_of_types.find { |type| type.name == "FixtureUser" }
      fixture_user.should_not be_nil
      fixture_user.not_nil!.list_of_instance_methods.first.return_type.should eq("Int64 | ::Nil")

      tiny_client = library_layer.not_nil!.layer.not_nil!.list_of_types.find { |type| type.name == "Tiny::Client" }
      tiny_client.should_not be_nil
      tiny_client.not_nil!.list_of_instance_methods.first.name.should eq("ping")
      if client = tiny_client
        client.list_of_instance_methods.find { |method| method.name == "sibling_token" }.should_not be_nil
        client.list_of_instance_methods.count { |method| method.name == "ping" }.should eq(1)
        client.location_path.should eq(File.join(project_root, "lib", "tiny", "src", "tiny.cr"))
      end
      tiny_types = library_layer.not_nil!.layer.not_nil!.list_of_types
      tiny_types.any? { |type| type.name == "Tiny::UI::Label" }.should be_true
      tiny_types.any? { |type| type.name == "Tiny::FrameworkRegistry" }.should be_true
      failed_entries = library_layer.not_nil!.layer.not_nil!.to_json
      failed_entries.should contain("src/broken.cr")
      failed_entries.should contain("entry_failures")
      failed_entries.should contain("crystal-alpha docs failed")

      standard_types = standard_library_layer.not_nil!.layer.not_nil!.list_of_types
      dir_type = standard_types.find { |type| type.name == "Dir" }
      file_type = standard_types.find { |type| type.name == "File" }
      dir_type.should_not be_nil
      file_type.should_not be_nil
      dir_type.not_nil!.list_of_class_methods.any? { |method| method.name == "mkdir_p" }.should be_true
      file_type.not_nil!.list_of_class_methods.any? { |method| method.name == "mkdir_p" }.should be_false

      second_build.size.should eq(4)
      second_build.each { |cached| cached.freshness.should eq("fresh") }
      Dir.children(File.join(cache_root, "docs-workspaces")).should be_empty
    end
  end

  it "names a locked shard whose folder under lib/ is absent as not installed" do
    with_tempdir do |project_root|
      Dir.mkdir_p(File.join(project_root, "src"))
      File.write(File.join(project_root, "shard.yml"), "name: fixture_app\nversion: 1.0.0\ndependencies:\n  tiny:\n    github: example/tiny\n")
      File.write(File.join(project_root, "shard.lock"),
        "version: 2.0\nshards:\n  tiny:\n    git: https://example.test/tiny.git\n    version: 1.2.3+git.commit.abcd\n")
      File.write(File.join(project_root, "src", "fixture_app.cr"), "class FixtureApp\nend\n")

      list_of_layers = AmberLSP::Lookup::BuildLayeredAPIIndex.new(project_root, File.join(project_root, "cache")).perform

      list_of_library_layers = list_of_layers.select { |cached| cached.layer_kind == "library" }
      list_of_library_layers.map { |cached| {cached.layer_name, cached.freshness, cached.failure_reason} }
        .should eq([{"tiny", "unavailable", "Locked shard tiny is not installed under lib/"}])
    end
  end

  it "uses API-card docs entries instead of automatic library entries" do
    with_tempdir do |root|
      source_root = File.join(root, "src")
      Dir.mkdir_p(File.join(source_root, "nested"))
      ["tiny.cr", "ui.cr", "components.cr"].each do |filename|
        File.write(File.join(source_root, filename), "module Tiny\nend\n")
      end

      automatic_entries = AmberLSP::Lookup::ResolveAPIIndexDocsEntries.new(root, "tiny").perform
      explicit_entries = AmberLSP::Lookup::ResolveAPIIndexDocsEntries.new(
        root,
        "tiny",
        ["src/ui.cr", "src/tiny.cr"],
      ).perform

      automatic_entries.should eq(["src/tiny.cr", "src/components.cr", "src/ui.cr"])
      explicit_entries.should eq(["src/tiny.cr", "src/ui.cr"])
    end
  end

  it "indexes all top-level source entries in a project library without a targets main" do
    with_tempdir do |project_root|
      cache_root = File.join(project_root, "cache")
      source_root = File.join(project_root, "src")
      Dir.mkdir_p(source_root)
      File.write(File.join(project_root, "shard.yml"), "name: fixture_library\nversion: 1.0.0\n")
      File.write(
        File.join(source_root, "fixture_library.cr"),
        "module FixtureLibrary\n  class Client\n    def ping : Bool\n      true\n    end\n  end\nend\n",
      )
      File.write(
        File.join(source_root, "ui.cr"),
        "module FixtureLibrary\n  module UI\n    class Label\n      def text=(new_text : String) : String\n        new_text\n      end\n    end\n  end\nend\n",
      )
      File.write(File.join(source_root, "components.cr"), "module FixtureLibrary\n  class FrameworkRegistry\n  end\nend\n")

      list_of_layers = AmberLSP::Lookup::BuildLayeredAPIIndex.new(project_root, cache_root).perform
      project_layer = list_of_layers.find { |cached| cached.layer_kind == "project" } || raise "Expected a project API layer"
      project_layer.freshness.should eq("fresh")
      project_api_layer = project_layer.layer || raise "Expected project docs to produce an API layer"
      project_types = project_api_layer.list_of_types
      project_types.any? { |type| type.name == "FixtureLibrary::UI::Label" }.should be_true
      project_types.any? { |type| type.name == "FixtureLibrary::FrameworkRegistry" }.should be_true
    end
  end

  it "uses the project API card docs entries for a project library and keys that selection" do
    with_tempdir do |project_root|
      cache_root = File.join(project_root, "cache")
      source_root = File.join(project_root, "src")
      card_root = File.join(project_root, ".amber-lsp", "api")
      Dir.mkdir_p(source_root)
      Dir.mkdir_p(card_root)
      File.write(File.join(project_root, "shard.yml"), "name: fixture_library\nversion: 1.0.0\n")
      File.write(File.join(source_root, "fixture_library.cr"), "module FixtureLibrary\n  class Client\n  end\nend\n")
      File.write(File.join(source_root, "ui.cr"), "module FixtureLibrary\n  class UIComponent\n  end\nend\n")
      File.write(File.join(source_root, "components.cr"), "module FixtureLibrary\n  class FrameworkRegistry\n  end\nend\n")
      card_path = File.join(card_root, "fixture_library.yml")
      File.write(
        card_path,
        "card_version: 1\nlibrary: fixture_library\napplies_to: 1.0.0\ndocs_entries:\n  - src/ui.cr\n  - src/fixture_library.cr\n",
      )

      first_layers = AmberLSP::Lookup::BuildLayeredAPIIndex.new(project_root, cache_root).perform
      first_project_layer = first_layers.find { |cached| cached.layer_kind == "project" } || raise "Expected a project API layer"
      first_project_layer.freshness.should eq("fresh")
      first_api_layer = first_project_layer.layer || raise "Expected project docs to produce an API layer"
      first_types = first_api_layer.list_of_types
      first_types.any? { |type| type.name == "FixtureLibrary::UIComponent" }.should be_true
      first_types.any? { |type| type.name == "FixtureLibrary::FrameworkRegistry" }.should be_false

      File.write(
        card_path,
        "card_version: 1\nlibrary: fixture_library\napplies_to: 1.0.0\ndocs_entries:\n  - src/fixture_library.cr\n",
      )
      second_layers = AmberLSP::Lookup::BuildLayeredAPIIndex.new(project_root, cache_root).perform
      second_project_layer = second_layers.find { |cached| cached.layer_kind == "project" } || raise "Expected a project API layer"
      second_project_layer.freshness.should eq("fresh")
      second_project_layer.layer_key.should_not eq(first_project_layer.layer_key)
      second_api_layer = second_project_layer.layer || raise "Expected updated project docs to produce an API layer"
      second_types = second_api_layer.list_of_types
      second_types.any? { |type| type.name == "FixtureLibrary::UIComponent" }.should be_false
    end
  end
end
