require "../../library_lint/spec_helper"

private COMMENTED_SOURCE = <<-CRYSTAL
  module Sample
    class Widget
      def process(value : Int32) : String
        label = "item#1" # label keeps its hash
        if value > 0 # positive branch
          label
        else
          value.to_s
        end
        label + "!" # step
      end
    end
  end
  CRYSTAL

private UNCOLLARED_SPEC_SOURCE = "describe \"#process\" do\n  it \"handles a value\" do\n    process(5).should eq(\"item#1\")\n  end\nend"

private def run_commented_method_check(source_after : String) : Tuple(Int32, String, String)
  run_library_lint_with_git_changes(
    {"src/widget.cr" => COMMENTED_SOURCE, "spec/widget_spec.cr" => UNCOLLARED_SPEC_SOURCE},
    {"src/widget.cr" => source_after},
  )
end

describe AmberLSP::Rules::Library::ChangedMethodCollar do
  describe "check-project behavior" do
    context "golden: a changed public method has all three collars" do
      it "passes" do
        source_before = "module Sample\n  class Widget\n    def process(value : Int32) : Int32\n      if value > 0\n        value\n      else\n        value\n      end\n      value + 1\n    end\n  end\nend"
        source_after = source_before.sub("value + 1", "value + 2")
        spec_source = <<-CRYSTAL
          describe "#process" do
            context "at the boundary: last accepted value" do
              it "accepts the value" do
                process(10).should eq(10)
              end
            end
            context "just past the boundary: first rejected value" do
              it "rejects the value" do
                expect_raises(ArgumentError) { raise ArgumentError.new("outside") }
              end
            end
            it "handles a typical value" do
              process(5).should eq(5)
            end
          end
          CRYSTAL
        base_files = {
          "src/widget.cr"       => source_before,
          "spec/widget_spec.cr" => spec_source,
        }
        changed_files = {"src/widget.cr" => source_after}
        exit_code, output, error_output = run_library_lint_with_git_changes(base_files, changed_files)

        exit_code.should eq(0)
        error_output.should be_empty
        output.should contain("0 issues (0 blocking, 0 advisory)")
      end
    end

    context "at the boundary: a changed method body line" do
      it "reports at the public def line when its describe has no collars" do
        source_before = "module Sample\n  class Widget\n    def process(value : Int32) : Int32\n      if value > 0\n        value\n      else\n        value\n      end\n      value + 1\n    end\n  end\nend"
        source_after = source_before.sub("value + 1", "value + 2")
        spec_source = "describe \"#process\" do\n  it \"handles a value\" do\n    process(5).should eq(5)\n  end\nend"
        base_files = {
          "src/widget.cr"       => source_before,
          "spec/widget_spec.cr" => spec_source,
        }
        changed_files = {"src/widget.cr" => source_after}
        exit_code, output, error_output = run_library_lint_with_git_changes(base_files, changed_files)

        exit_code.should eq(1)
        error_output.should be_empty
        output.should contain("src/widget.cr:3:")
        output.should contain("library/changed-method-collar")
        output.should contain("Method #process is missing:")
      end
    end

    context "golden: a changed method whose describe has no collars" do
      it "is reported when one code token changes on a line that also carries a comment" do
        exit_code, output, error_output = run_commented_method_check(COMMENTED_SOURCE.sub(%(label + "!" # step), %(label + "?" # step)))

        exit_code.should eq(1)
        error_output.should be_empty
        output.should contain("src/widget.cr:3:5 [blocking] library/changed-method-collar: Method #process is missing:")
      end
    end

    context "at the boundary: an edit that changes only comments" do
      it "is not a change when only a trailing comment is edited" do
        exit_code, output, error_output = run_commented_method_check(COMMENTED_SOURCE.sub("# step", "# final step"))

        exit_code.should eq(0)
        error_output.should be_empty
        output.should contain("0 issues (0 blocking, 0 advisory)")
      end

      it "is not a change when a whole-line comment is added inside the body" do
        source_after = COMMENTED_SOURCE.sub(%(      label + "!"), %(      # The label ends with a mark.\n      label + "!"))
        exit_code, output, error_output = run_commented_method_check(source_after)

        exit_code.should eq(0)
        error_output.should be_empty
        output.should contain("0 issues (0 blocking, 0 advisory)")
      end

      it "is not a change when every comment in the body is reworded" do
        source_after = COMMENTED_SOURCE.sub("# label keeps its hash", "# hash stays").sub("# positive branch", "# above zero").sub("# step", "# done")
        exit_code, output, error_output = run_commented_method_check(source_after)

        exit_code.should eq(0)
        error_output.should be_empty
        output.should contain("0 issues (0 blocking, 0 advisory)")
      end
    end

    context "just past the boundary: an edit that changes code next to a comment" do
      it "is a change when a string literal holding # changes after the #" do
        exit_code, output, error_output = run_commented_method_check(COMMENTED_SOURCE.sub(%("item#1"), %("item#2")))

        exit_code.should eq(1)
        error_output.should be_empty
        output.should contain("src/widget.cr:3:5 [blocking] library/changed-method-collar: Method #process is missing:")
      end

      it "is a change when two code lines swap places" do
        source_after = COMMENTED_SOURCE.sub(%(        label\n      else\n        value.to_s), %(        value.to_s\n      else\n        label))
        exit_code, output, error_output = run_commented_method_check(source_after)

        exit_code.should eq(1)
        error_output.should be_empty
        output.should contain("library/changed-method-collar: Method #process is missing:")
      end

      it "is a change when a comment edit comes with a visibility change" do
        source_after = COMMENTED_SOURCE.sub("    def process", "    protected def process").sub("# step", "# final step")
        exit_code, output, error_output = run_commented_method_check(source_after)

        exit_code.should eq(1)
        error_output.should be_empty
        output.should contain("library/changed-method-collar")
      end
    end

    context "inherited callers of protected overrides" do
      base_source = <<-CRYSTAL
        module Sample
          class Base
            def set_attribute(name : String, value : String) : self
              validate_attribute(name, value)
              self
            end

            protected def validate_attribute(name : String, value : String) : Nil
            end
          end

          class Intermediate < Base
          end

          class Child < Intermediate
            protected def validate_attribute(name : String, value : String) : Nil
              if value.empty?
                raise ArgumentError.new("empty")
              end
              check_loading(name, value)
            end

            private def check_loading(name : String, value : String) : Nil
              if name == "loading" && value == "bad"
                raise ArgumentError.new("invalid loading")
              end
            end

            protected def orphan_check(value : String) : Nil
              if value.empty?
                raise ArgumentError.new("orphan")
              end
            end
          end

          class Sibling < Base
            protected def validate_attribute(name : String, value : String) : Nil
            end
          end

          class Unrelated
            def set_attribute(name : String, value : String) : self
              validate_attribute(name, value)
              self
            end

            protected def validate_attribute(name : String, value : String) : Nil
            end
          end

          class Standalone
            protected def validate_attribute(name : String, value : String) : Nil
              if value.empty?
                raise ArgumentError.new("standalone")
              end
            end
          end
        end
        CRYSTAL

      child_collared_spec = <<-CRYSTAL
        describe Sample::Child do
          describe "#set_attribute" do
            it "accepts a typical loading value" do
              Sample::Child.new.set_attribute("loading", "lazy").should be_a(Sample::Child)
            end

            context "at the boundary: accepted edge" do
              it "accepts eager" do
                Sample::Child.new.set_attribute("loading", "eager").should be_a(Sample::Child)
              end
            end

            context "just past the boundary: rejected edge" do
              it "rejects an empty value" do
                expect_raises(ArgumentError, "empty") { Sample::Child.new.set_attribute("loading", "") }
              end
            end
          end
        end
        CRYSTAL

      it "passes when a child-specific describe covers the inherited parent setter" do
        source_after = base_source.sub(%("empty"), %("must not be empty"))
        exit_code, output, error_output = run_library_lint_with_git_changes(
          {"src/elements.cr" => base_source, "spec/elements_spec.cr" => child_collared_spec},
          {"src/elements.cr" => source_after},
        )

        exit_code.should eq(0)
        error_output.should be_empty
        output.should contain("0 issues (0 blocking, 0 advisory)")
      end

      context "at the boundary: private helper reached through an inherited protected override" do
        it "passes when the child override's inherited public caller is collared" do
          source_after = base_source.sub(%("invalid loading"), %("unknown loading"))
          exit_code, output, error_output = run_library_lint_with_git_changes(
            {"src/elements.cr" => base_source, "spec/elements_spec.cr" => child_collared_spec},
            {"src/elements.cr" => source_after},
          )

          exit_code.should eq(0)
          error_output.should be_empty
          output.should contain("0 issues (0 blocking, 0 advisory)")
        end
      end

      context "just past the boundary: missing edge assertion, sibling spec, unrelated class, or unreachable method" do
        it "reports missing coverage when the refused-edge assertion is removed" do
          source_after = base_source.sub(%("empty"), %("must not be empty"))
          spec_without_refused_edge = child_collared_spec.sub(
            %(expect_raises(ArgumentError, "empty") { Sample::Child.new.set_attribute("loading", "") }),
            %(Sample::Child.new.set_attribute("loading", "lazy").should be_a(Sample::Child)),
          )
          exit_code, output, error_output = run_library_lint_with_git_changes(
            {"src/elements.cr" => base_source, "spec/elements_spec.cr" => spec_without_refused_edge},
            {"src/elements.cr" => source_after},
          )

          exit_code.should eq(1)
          error_output.should be_empty
          output.should contain("library/changed-method-collar")
          output.should contain("Changed method #validate_attribute is called by public callers #set_attribute")
          output.should contain("Add an expected-failure assertion to the just-past-the-boundary context")
        end

        it "fails when only a sibling type has a collared describe for the inherited setter" do
          source_after = base_source.sub(%("empty"), %("must not be empty"))
          sibling_spec = child_collared_spec.gsub("Sample::Child", "Sample::Sibling")
          exit_code, output, error_output = run_library_lint_with_git_changes(
            {"src/elements.cr" => base_source, "spec/elements_spec.cr" => sibling_spec},
            {"src/elements.cr" => source_after},
          )

          exit_code.should eq(1)
          error_output.should be_empty
          output.should contain("library/changed-method-collar")
          output.should contain("Changed method #validate_attribute is called by public callers #set_attribute")
          output.should contain("Add a matching describe for #set_attribute")
        end

        it "fails when only the parent type has a collared describe for the inherited setter" do
          source_after = base_source.sub(%("empty"), %("must not be empty"))
          parent_spec = child_collared_spec.gsub("Sample::Child", "Sample::Base")
          exit_code, output, error_output = run_library_lint_with_git_changes(
            {"src/elements.cr" => base_source, "spec/elements_spec.cr" => parent_spec},
            {"src/elements.cr" => source_after},
          )

          exit_code.should eq(1)
          error_output.should be_empty
          output.should contain("library/changed-method-collar")
          output.should contain("Changed method #validate_attribute is called by public callers #set_attribute")
          output.should contain("Add a matching describe for #set_attribute")
        end

        it "keeps type identity when an unrelated class defines the same selector" do
          source_after = base_source.sub(%("standalone"), %("still standalone"))
          unrelated_spec = child_collared_spec.gsub("Sample::Child", "Sample::Unrelated")
          exit_code, output, error_output = run_library_lint_with_git_changes(
            {"src/elements.cr" => base_source, "spec/elements_spec.cr" => unrelated_spec},
            {"src/elements.cr" => source_after},
          )

          exit_code.should eq(1)
          error_output.should be_empty
          output.should contain("library/changed-method-collar")
          output.should contain("Changed method #validate_attribute has no public caller in this type")
        end

        it "still fails for a genuinely unreachable protected method" do
          source_after = base_source.sub(%("orphan"), %("still orphan"))
          exit_code, output, error_output = run_library_lint_with_git_changes(
            {"src/elements.cr" => base_source, "spec/elements_spec.cr" => child_collared_spec},
            {"src/elements.cr" => source_after},
          )

          exit_code.should eq(1)
          error_output.should be_empty
          output.should contain("library/changed-method-collar")
          output.should contain("Changed method #orphan_check has no public caller in this type")
          output.should_not contain("0 issues")
        end
      end

      context "compound and three-level namespaces" do
        compound_source = <<-CRYSTAL
          module Elements
            module Base
              class HTMLElement
                def set_attribute(name : String, value : String) : self
                  validate_attribute(name, value)
                  self
                end

                protected def validate_attribute(name : String, value : String) : Nil
                end
              end
            end
          end

          module Elements::Embedded
            class Img < Base::HTMLElement
              protected def validate_attribute(name : String, value : String) : Nil
                if value.empty?
                  raise ArgumentError.new("empty")
                end
              end
            end
          end
          CRYSTAL

        img_collared_spec = <<-CRYSTAL
          describe Elements::Embedded::Img do
            describe "#set_attribute" do
              it "accepts a typical loading value" do
                Elements::Embedded::Img.new.set_attribute("loading", "lazy").should be_a(Elements::Embedded::Img)
              end

              context "at the boundary: accepted edge" do
                it "accepts eager" do
                  Elements::Embedded::Img.new.set_attribute("loading", "eager").should be_a(Elements::Embedded::Img)
                end
              end

              context "just past the boundary: rejected edge" do
                it "rejects an empty value" do
                  expect_raises(ArgumentError, "empty") { Elements::Embedded::Img.new.set_attribute("loading", "") }
                end
              end
            end
          end
          CRYSTAL

        it "passes when a subclass inside module A::B inherits from an outer prefix" do
          source_after = compound_source.sub(%("empty"), %("must not be empty"))
          exit_code, output, error_output = run_library_lint_with_git_changes(
            {"src/elements.cr" => compound_source, "spec/elements_spec.cr" => img_collared_spec},
            {"src/elements.cr" => source_after},
          )

          exit_code.should eq(0)
          error_output.should be_empty
          output.should contain("0 issues (0 blocking, 0 advisory)")
        end

        it "passes when a class inside module A::B includes a mixin from an outer prefix" do
          mixin_source = <<-CRYSTAL
            module Sample
              module Mix
                def set_value(value : String) : self
                  validate_value(value)
                  self
                end
              end
            end

            module Sample::Nested
              class Child
                include Mix

                protected def validate_value(value : String) : Nil
                  if value.empty?
                    raise ArgumentError.new("empty")
                  end
                end
              end
            end
            CRYSTAL
          mixin_spec = <<-CRYSTAL
            describe Sample::Nested::Child do
              describe "#set_value" do
                it "accepts text" do
                  Sample::Nested::Child.new.set_value("ok").should be_a(Sample::Nested::Child)
                end

                context "at the boundary: accepted edge" do
                  it "accepts one character" do
                    Sample::Nested::Child.new.set_value("a").should be_a(Sample::Nested::Child)
                  end
                end

                context "just past the boundary: rejected edge" do
                  it "rejects empty" do
                    expect_raises(ArgumentError, "empty") { Sample::Nested::Child.new.set_value("") }
                  end
                end
              end
            end
            CRYSTAL
          source_after = mixin_source.sub(%("empty"), %("must not be empty"))
          exit_code, output, error_output = run_library_lint_with_git_changes(
            {"src/sample.cr" => mixin_source, "spec/sample_spec.cr" => mixin_spec},
            {"src/sample.cr" => source_after},
          )

          exit_code.should eq(0)
          error_output.should be_empty
          output.should contain("0 issues (0 blocking, 0 advisory)")
        end

        it "reports the inherited caller instead of no public caller when the child spec is missing" do
          source_after = compound_source.sub(%("empty"), %("must not be empty"))
          exit_code, output, error_output = run_library_lint_with_git_changes(
            {"src/elements.cr" => compound_source},
            {"src/elements.cr" => source_after},
          )

          exit_code.should eq(1)
          error_output.should be_empty
          expected_message = "src/elements.cr:17:15 [blocking] library/changed-method-collar: Changed method #validate_attribute is called by public callers #set_attribute; missing collar parts: #set_attribute: Add a matching describe for #set_attribute; Add a direct golden `it` or `context` case; Add a context starting with `at the boundary`; Add a context starting with `just past the boundary`; Add an expected-failure assertion to the just-past-the-boundary context"
          output.lines.should contain(expected_message)
        end
      end
    end
  end
end

describe AmberLSP::Rules::Library::Support::TypeInheritanceGraph do
  describe ".new" do
    it "resolves lexical superclass and mixin references" do
      graph = AmberLSP::Rules::Library::Support::TypeInheritanceGraph.new(
        Set{"Sample::Base", "Sample::Mixin", "Sample::Child"},
        [AmberLSP::Rules::Library::Support::TypeAncestorReference.new("Sample::Child", "Base", false, ["Sample"])],
        [AmberLSP::Rules::Library::Support::TypeAncestorReference.new("Sample::Child", "Mixin", false, ["Sample", "Sample::Child"])],
      )
      graph.ancestors_of("Sample::Child", include_mixins: true).should eq(["Sample::Base", "Sample::Mixin"])
    end

    it "resolves compound two-level module A::B prefixes for superclasses and mixins" do
      graph = AmberLSP::Rules::Library::Support::TypeInheritanceGraph.new(
        Set{"Base", "Mix", "A::Base", "A::Base::Parent", "A::Mix", "A::B::Child", "A::B::Sub", "A::B::Specific", "A::B::Base"},
        [
          AmberLSP::Rules::Library::Support::TypeAncestorReference.new("A::B::Child", "Base", false, ["A::B"]),
          AmberLSP::Rules::Library::Support::TypeAncestorReference.new("A::B::Sub", "Base::Parent", false, ["A::B"]),
        ],
        [AmberLSP::Rules::Library::Support::TypeAncestorReference.new("A::B::Child", "Mix", false, ["A::B", "A::B::Child"])],
      )
      graph.ancestors_of("A::B::Child", include_mixins: true).should eq(["A::B::Base", "A::Mix"])
      graph.ancestors_of("A::B::Sub", include_mixins: false).should eq(["A::Base::Parent"])

      outer_only_graph = AmberLSP::Rules::Library::Support::TypeInheritanceGraph.new(
        Set{"Base", "A::Base", "A::B::Child"},
        [AmberLSP::Rules::Library::Support::TypeAncestorReference.new("A::B::Child", "Base", false, ["A::B"])],
        [] of AmberLSP::Rules::Library::Support::TypeAncestorReference,
      )
      outer_only_graph.ancestors_of("A::B::Child", include_mixins: false).should eq(["A::Base"])
    end

    it "resolves three-level compound and nested namespaces from innermost prefix outward" do
      graph_with_ab = AmberLSP::Rules::Library::Support::TypeInheritanceGraph.new(
        Set{"A::Base", "A::B::Base", "A::Mix", "A::B::Mix", "A::B::C::Child", "A::B::C::NestedChild"},
        [
          AmberLSP::Rules::Library::Support::TypeAncestorReference.new("A::B::C::Child", "Base", false, ["A::B::C"]),
          AmberLSP::Rules::Library::Support::TypeAncestorReference.new("A::B::C::NestedChild", "Base", false, ["A", "A::B", "A::B::C"]),
        ],
        [AmberLSP::Rules::Library::Support::TypeAncestorReference.new("A::B::C::Child", "Mix", false, ["A::B::C", "A::B::C::Child"])],
      )
      graph_with_ab.ancestors_of("A::B::C::Child", include_mixins: true).should eq(["A::B::Base", "A::B::Mix"])
      graph_with_ab.ancestors_of("A::B::C::NestedChild", include_mixins: false).should eq(["A::B::Base"])

      graph_with_a_only = AmberLSP::Rules::Library::Support::TypeInheritanceGraph.new(
        Set{"A::Base", "A::Mix", "A::B::C::Child"},
        [AmberLSP::Rules::Library::Support::TypeAncestorReference.new("A::B::C::Child", "Base", false, ["A::B::C"])],
        [AmberLSP::Rules::Library::Support::TypeAncestorReference.new("A::B::C::Child", "Mix", false, ["A::B::C", "A::B::C::Child"])],
      )
      graph_with_a_only.ancestors_of("A::B::C::Child", include_mixins: true).should eq(["A::Base", "A::Mix"])
    end

    it "does not search outer modules past a global :: reset or inside a top-level compound class header" do
      reset_graph = AmberLSP::Rules::Library::Support::TypeInheritanceGraph.new(
        Set{"A::Base", "A::OnlyInA", "C::Base", "C::D::Child", "C::D::Other"},
        [
          AmberLSP::Rules::Library::Support::TypeAncestorReference.new("C::D::Child", "Base", false, ["A", "C::D"]),
          AmberLSP::Rules::Library::Support::TypeAncestorReference.new("C::D::Other", "OnlyInA", false, ["A", "C::D"]),
        ],
        [] of AmberLSP::Rules::Library::Support::TypeAncestorReference,
      )
      reset_graph.ancestors_of("C::D::Child", include_mixins: false).should eq(["C::Base"])
      reset_graph.ancestors_of("C::D::Other", include_mixins: false).should eq(["C::D::OnlyInA"])

      header_graph = AmberLSP::Rules::Library::Support::TypeInheritanceGraph.new(
        Set{"A::B::Base", "A::Base", "A::B::Child"},
        [AmberLSP::Rules::Library::Support::TypeAncestorReference.new("A::B::Child", "Base", false, [] of String)],
        [] of AmberLSP::Rules::Library::Support::TypeAncestorReference,
      )
      header_graph.ancestors_of("A::B::Child", include_mixins: false).should eq(["Base"])
    end

    context "at the boundary: global path and empty enclosing scope" do
      it "resolves a global path without prefixing the enclosing namespace" do
        graph = AmberLSP::Rules::Library::Support::TypeInheritanceGraph.new(
          Set{"GlobalBase", "Sample::Child"},
          [AmberLSP::Rules::Library::Support::TypeAncestorReference.new("Sample::Child", "GlobalBase", true, ["Sample"])],
          [] of AmberLSP::Rules::Library::Support::TypeAncestorReference,
        )
        graph.ancestors_of("Sample::Child", include_mixins: false).should eq(["GlobalBase"])
      end
    end

    context "just past the boundary: self-reference edge" do
      it "ignores a type naming itself as its own parent" do
        graph = AmberLSP::Rules::Library::Support::TypeInheritanceGraph.new(
          Set{"Sample::Loop"},
          [AmberLSP::Rules::Library::Support::TypeAncestorReference.new("Sample::Loop", "Loop", false, ["Sample"])],
          [] of AmberLSP::Rules::Library::Support::TypeAncestorReference,
        )
        graph.ancestors_of("Sample::Loop", include_mixins: true).should be_empty
      end
    end
  end

  describe "#ancestors_of" do
    it "returns transitive superclasses and included modules in breadth-first order" do
      graph = AmberLSP::Rules::Library::Support::TypeInheritanceGraph.new(
        Set{"Sample::Root", "Sample::Middle", "Sample::Mixin", "Sample::Child"},
        [
          AmberLSP::Rules::Library::Support::TypeAncestorReference.new("Sample::Middle", "Root", false, ["Sample"]),
          AmberLSP::Rules::Library::Support::TypeAncestorReference.new("Sample::Child", "Middle", false, ["Sample"]),
        ],
        [AmberLSP::Rules::Library::Support::TypeAncestorReference.new("Sample::Child", "Mixin", false, ["Sample", "Sample::Child"])],
      )
      graph.ancestors_of("Sample::Child", include_mixins: true).should eq(["Sample::Middle", "Sample::Mixin", "Sample::Root"])
    end

    context "at the boundary: class-method lookup excludes mixins" do
      it "omits included modules when include_mixins is false" do
        graph = AmberLSP::Rules::Library::Support::TypeInheritanceGraph.new(
          Set{"Sample::Root", "Sample::Mixin", "Sample::Child"},
          [AmberLSP::Rules::Library::Support::TypeAncestorReference.new("Sample::Child", "Root", false, ["Sample"])],
          [AmberLSP::Rules::Library::Support::TypeAncestorReference.new("Sample::Child", "Mixin", false, ["Sample", "Sample::Child"])],
        )
        graph.ancestors_of("Sample::Child", include_mixins: false).should eq(["Sample::Root"])
      end
    end

    context "just past the boundary: cyclic or unknown type" do
      it "terminates on a cycle and returns empty for an unknown type" do
        graph = AmberLSP::Rules::Library::Support::TypeInheritanceGraph.new(
          Set{"Sample::First", "Sample::Second"},
          [
            AmberLSP::Rules::Library::Support::TypeAncestorReference.new("Sample::First", "Second", false, ["Sample"]),
            AmberLSP::Rules::Library::Support::TypeAncestorReference.new("Sample::Second", "First", false, ["Sample"]),
          ],
          [] of AmberLSP::Rules::Library::Support::TypeAncestorReference,
        )
        graph.ancestors_of("Sample::First", include_mixins: true).should eq(["Sample::Second"])
        graph.ancestors_of("Sample::Unknown", include_mixins: true).should be_empty
      end
    end
  end
end

describe AmberLSP::Rules::Library::Support::ChangedMethodCallGraph do
  sample_source = <<-CRYSTAL
    module Sample
      class Base
        def set_value(value : String) : self
          validate_value(value)
          self
        end
      end

      class Child < Base
        protected def validate_value(value : String) : Nil
          raise ArgumentError.new("empty") if value.empty?
        end

        private def local_only(value : String) : Nil
          raise ArgumentError.new("local") if value.empty?
        end
      end
    end
    CRYSTAL

  describe ".new" do
    it "indexes method calls across types and their ancestors" do
      syntax_tree = AmberLSP::Rules::Library::Support::ParseCrystalSource.new(sample_source).perform || raise "Expected syntax tree"
      indexer = AmberLSP::Rules::Library::Support::IndexMethodsFromSource.new(
        syntax_tree,
        "src/sample.cr",
        sample_source,
        AmberLSP::Rules::Library::Support::GitChangedLines.new(".", "HEAD"),
      )
      methods = indexer.perform
      graph = AmberLSP::Rules::Library::Support::ChangedMethodCallGraph.new(
        methods,
        AmberLSP::Rules::Library::Support::TypeInheritanceGraph.new(
          indexer.set_of_type_names,
          indexer.list_of_superclass_references,
          indexer.list_of_mixin_references,
        ),
      )
      validate_method = methods.find! { |method| method.owner_type_name == "Sample::Child" && method.method_name == "validate_value" }
      graph.callers_for(validate_method).map(&.selector).should eq(["#set_value"])
    end

    context "at the boundary: empty method list" do
      it "builds an empty call graph" do
        graph = AmberLSP::Rules::Library::Support::ChangedMethodCallGraph.new([] of AmberLSP::Rules::Library::Support::MethodDefinition)
        graph.should be_a(AmberLSP::Rules::Library::Support::ChangedMethodCallGraph)
      end
    end

    context "just past the boundary: default empty inheritance graph" do
      it "does not link a child protected method to a parent caller without ancestry" do
        syntax_tree = AmberLSP::Rules::Library::Support::ParseCrystalSource.new(sample_source).perform || raise "Expected syntax tree"
        methods = AmberLSP::Rules::Library::Support::IndexMethodsFromSource.new(
          syntax_tree,
          "src/sample.cr",
          sample_source,
          AmberLSP::Rules::Library::Support::GitChangedLines.new(".", "HEAD"),
        ).perform
        graph = AmberLSP::Rules::Library::Support::ChangedMethodCallGraph.new(methods)
        validate_method = methods.find! { |method| method.owner_type_name == "Sample::Child" && method.method_name == "validate_value" }
        graph.callers_for(validate_method).should be_empty
      end
    end
  end

  describe "#callers_for" do
    it "returns inherited callers for a protected override" do
      syntax_tree = AmberLSP::Rules::Library::Support::ParseCrystalSource.new(sample_source).perform || raise "Expected syntax tree"
      indexer = AmberLSP::Rules::Library::Support::IndexMethodsFromSource.new(
        syntax_tree,
        "src/sample.cr",
        sample_source,
        AmberLSP::Rules::Library::Support::GitChangedLines.new(".", "HEAD"),
      )
      methods = indexer.perform
      graph = AmberLSP::Rules::Library::Support::ChangedMethodCallGraph.new(
        methods,
        AmberLSP::Rules::Library::Support::TypeInheritanceGraph.new(
          indexer.set_of_type_names,
          indexer.list_of_superclass_references,
          indexer.list_of_mixin_references,
        ),
      )
      validate_method = methods.find! { |method| method.owner_type_name == "Sample::Child" && method.method_name == "validate_value" }
      graph.callers_for(validate_method).map(&.owner_type_name).should eq(["Sample::Base"])
    end

    context "at the boundary: same-type caller without inheritance" do
      it "returns callers declared on the same type" do
        source = "class Box\n  def run\n    step\n  end\n  private def step\n    1\n  end\nend\n"
        syntax_tree = AmberLSP::Rules::Library::Support::ParseCrystalSource.new(source).perform || raise "Expected syntax tree"
        methods = AmberLSP::Rules::Library::Support::IndexMethodsFromSource.new(
          syntax_tree,
          "src/box.cr",
          source,
          AmberLSP::Rules::Library::Support::GitChangedLines.new(".", "HEAD"),
        ).perform
        graph = AmberLSP::Rules::Library::Support::ChangedMethodCallGraph.new(methods)
        step_method = methods.find! { |method| method.method_name == "step" }
        graph.callers_for(step_method).map(&.selector).should eq(["#run"])
      end
    end

    context "just past the boundary: private method with no same-type caller" do
      it "returns an empty list even when an ancestor exists" do
        syntax_tree = AmberLSP::Rules::Library::Support::ParseCrystalSource.new(sample_source).perform || raise "Expected syntax tree"
        indexer = AmberLSP::Rules::Library::Support::IndexMethodsFromSource.new(
          syntax_tree,
          "src/sample.cr",
          sample_source,
          AmberLSP::Rules::Library::Support::GitChangedLines.new(".", "HEAD"),
        )
        methods = indexer.perform
        graph = AmberLSP::Rules::Library::Support::ChangedMethodCallGraph.new(
          methods,
          AmberLSP::Rules::Library::Support::TypeInheritanceGraph.new(
            indexer.set_of_type_names,
            indexer.list_of_superclass_references,
            indexer.list_of_mixin_references,
          ),
        )
        local_method = methods.find! { |method| method.owner_type_name == "Sample::Child" && method.method_name == "local_only" }
        graph.callers_for(local_method).should be_empty
      end
    end
  end
end

describe AmberLSP::Rules::Library::Support::IndexMethodsFromSource do
  describe "#visit" do
    it "records superclass and included module references alongside methods" do
      source = "module Sample\n  module Mixin\n  end\n  class Base(T)\n  end\n  class Child < Base(String)\n    include Mixin\n    def run : Nil\n    end\n  end\nend\n"
      syntax_tree = AmberLSP::Rules::Library::Support::ParseCrystalSource.new(source).perform || raise "Expected syntax tree"
      indexer = AmberLSP::Rules::Library::Support::IndexMethodsFromSource.new(
        syntax_tree,
        "src/sample.cr",
        source,
        AmberLSP::Rules::Library::Support::GitChangedLines.new(".", "HEAD"),
      )
      indexer.perform
      indexer.list_of_superclass_references.map(&.referenced_name).should eq(["Base"])
      indexer.list_of_mixin_references.map(&.referenced_name).should eq(["Mixin"])
    end

    context "at the boundary: generic mixin inside a nested module" do
      it "extracts the base path from a generic include" do
        source = "module Sample\n  class Child\n    include GenericMixin(Int32)\n  end\nend\n"
        syntax_tree = AmberLSP::Rules::Library::Support::ParseCrystalSource.new(source).perform || raise "Expected syntax tree"
        indexer = AmberLSP::Rules::Library::Support::IndexMethodsFromSource.new(
          syntax_tree,
          "src/sample.cr",
          source,
          AmberLSP::Rules::Library::Support::GitChangedLines.new(".", "HEAD"),
        )
        indexer.perform
        indexer.list_of_mixin_references.map(&.referenced_name).should eq(["GenericMixin"])
      end
    end

    context "just past the boundary: top-level include outside any type" do
      it "records no mixin reference" do
        source = "include TopMixin\n"
        syntax_tree = AmberLSP::Rules::Library::Support::ParseCrystalSource.new(source).perform || raise "Expected syntax tree"
        indexer = AmberLSP::Rules::Library::Support::IndexMethodsFromSource.new(
          syntax_tree,
          "src/sample.cr",
          source,
          AmberLSP::Rules::Library::Support::GitChangedLines.new(".", "HEAD"),
        )
        indexer.perform
        indexer.list_of_mixin_references.should be_empty
      end
    end
  end
end

describe AmberLSP::Rules::Library::Support::AnalyzeChangedMethodCollars do
  describe "#perform" do
    it "passes when a changed protected override is collared on its inherited caller" do
      base = "module Sample\n  class Base\n    def set_value(value : String) : self\n      validate_value(value)\n      self\n    end\n  end\n  class Child < Base\n    protected def validate_value(value : String) : Nil\n      raise ArgumentError.new(\"empty\") if value.empty?\n    end\n  end\nend\n"
      spec = "describe Sample::Child do\n  describe \"#set_value\" do\n    it \"accepts text\" do\n      Sample::Child.new.set_value(\"ok\")\n    end\n    context \"at the boundary\" do\n      it \"accepts one character\" do\n        Sample::Child.new.set_value(\"a\")\n      end\n    end\n    context \"just past the boundary\" do\n      it \"rejects empty\" do\n        expect_raises(ArgumentError, \"empty\") { Sample::Child.new.set_value(\"\") }\n      end\n    end\n  end\nend\n"
      exit_code, output, _ = run_library_lint_with_git_changes(
        {"src/sample.cr" => base, "spec/sample_spec.cr" => spec},
        {"src/sample.cr" => base.sub(%("empty"), %("blank"))},
      )
      exit_code.should eq(0)
      output.should contain("0 issues (0 blocking, 0 advisory)")
    end

    context "at the boundary: multi-level inheritance" do
      it "follows an inherited caller through an empty intermediate class" do
        base = "module Sample\n  class Base\n    def set_value(value : String) : self\n      validate_value(value)\n      self\n    end\n  end\n  class Middle < Base\n  end\n  class Child < Middle\n    protected def validate_value(value : String) : Nil\n      raise ArgumentError.new(\"empty\") if value.empty?\n    end\n  end\nend\n"
        spec = "describe Sample::Child do\n  describe \"#set_value\" do\n    it \"accepts text\" do\n      Sample::Child.new.set_value(\"ok\")\n    end\n    context \"at the boundary\" do\n      it \"accepts one character\" do\n        Sample::Child.new.set_value(\"a\")\n      end\n    end\n    context \"just past the boundary\" do\n      it \"rejects empty\" do\n        expect_raises(ArgumentError, \"empty\") { Sample::Child.new.set_value(\"\") }\n      end\n    end\n  end\nend\n"
        exit_code, output, _ = run_library_lint_with_git_changes(
          {"src/sample.cr" => base, "spec/sample_spec.cr" => spec},
          {"src/sample.cr" => base.sub(%("empty"), %("blank"))},
        )
        exit_code.should eq(0)
        output.should contain("0 issues (0 blocking, 0 advisory)")
      end
    end

    context "just past the boundary: unrelated class with same selector" do
      it "still reports no public caller" do
        base = "module Sample\n  class Other\n    def set_value(value : String) : self\n      validate_value(value)\n      self\n    end\n  end\n  class Standalone\n    protected def validate_value(value : String) : Nil\n      raise ArgumentError.new(\"empty\") if value.empty?\n    end\n  end\nend\n"
        exit_code, output, _ = run_library_lint_with_git_changes(
          {"src/sample.cr" => base},
          {"src/sample.cr" => base.sub(%("empty"), %("blank"))},
        )
        exit_code.should eq(1)
        output.should_not contain("0 issues")
        output.should contain("has no public caller in this type")
      end
    end
  end
end
