require "../spec_helper"
require "../support/list_of_kinds_of_code"
require "../../src/amber_cli/routes/read_written_routes"

private alias ReadWrittenRoutes = AmberCLI::Routes::ReadWrittenRoutes

# Collects the class and the line of every piece of a syntax tree.
private class ListPieces < Crystal::Visitor
  getter list_of_pieces = [] of {String, Int32?}

  def visit(node : Crystal::ASTNode) : Bool
    list_of_pieces << {node.class.name.lchop("Crystal::"), node.location.try(&.line_number)}
    true
  end
end

# The classes the reader has a rule of its own for, beside its two lists.
private LIST_OF_CLASSES_WITH_A_RULE = %w[Assign If Unless Case When And Or While Until MacroIf MacroFor MacroVerbatim MacroLiteral Call Block Require]

private def pieces_of(source : String) : Array({String, Int32?})?
  tree = Crystal::Parser.new(source).parse
  ListPieces.new.tap { |pieces| tree.accept(pieces) }.list_of_pieces
rescue Crystal::SyntaxException
end

private def list_of_named_lines(source : String) : Set(Int32)
  reading = ReadWrittenRoutes.new(source).tap(&.perform)
  reading.list_of_unread_lines.map { |remark| remark.split(':').first.lchop("line ").to_i }.to_set
end

private def list_of_marked_lines(source : String) : Set(Int32)
  source.lines.each_with_index(1).compact_map { |line, number| number if line.includes?("draw_shop") }.to_set
end

describe AmberCLI::Routes::ReadWrittenRoutes do
  describe "#visit" do
    it "is walked with code for every class of the pinned compiler's syntax tree" do
      list_of_classes = {{ Crystal::ASTNode.all_subclasses.map(&.name.stringify) }}.map(&.lchop("Crystal::")) + ["ASTNode"]
      (LIST_OF_CODE_BY_NODE_CLASS.keys + LIST_OF_NODE_CLASSES_WITHOUT_CODE.keys).sort!.should eq(list_of_classes.sort!)
      LIST_OF_CODE_BY_NODE_CLASS.each do |node_class, list_of_sources|
        list_of_sources.each do |source|
          {node_class, source, pieces_of(source).try(&.any?(&.first.==(node_class)))}.should eq({node_class, source, true})
        end
      end
    end

    context "at the boundary" do
      it "is silent about each piece of its first list" do
        ReadWrittenRoutes::LIST_OF_SILENT_NODES.each do |node_class|
          next if node_class == "ImplicitObj" # Stands only in front of a call.

          source = LIST_OF_CODE_BY_NODE_CLASS[node_class].first
          {source, list_of_named_lines(source)}.should eq({source, Set(Int32).new})
        end
      end

      it "forgets the name of the settings in every order of up to four steps" do
        list_of_steps = [
          "Amber::Server.configure do |app|", "Amber::Server.configure do |shop|", "Amber::Server.configure do", "end",
          "app = nil", "shop = nil",
        ]
        count = 0_u16
        waiting = [[] of String]
        while steps = waiting.pop?
          open_count = steps.count(&.includes?("configure")) - steps.count("end")
          next if open_count < 0

          waiting.concat(list_of_steps.map { |step| steps + [step] }) if steps.size < 4
          source = "#{steps.map { |step| "#{step}\n" }.join}app.port = 1\nshop.port = 1#{"\nend" * open_count}"
          expected = %w[app shop].map_with_index(1) { |name, place| steps.size + place unless means_the_settings?(steps, name) }.compact.to_set
          {source, list_of_named_lines(source)}.should eq({source, expected})
          count += 1
        end
        count.should eq(1135)
      end
    end

    context "just past the boundary" do
      it "names every line with a call it does not know, whatever stands around it, in every place" do
        read_count, refused_count = 0_u16, 0_u16
        LIST_OF_PLACES.each_value do |place|
          LIST_OF_CODE_BY_NODE_CLASS.each_value do |list_of_sources|
            list_of_sources.each do |code|
              source = place.sub("CODE", code)
              next refused_count += 1 unless pieces_of(source)

              {source, list_of_marked_lines(source) - list_of_named_lines(source)}.should eq({source, Set(Int32).new})
              read_count += 1
            end
          end
        end
        {read_count, refused_count}.should eq({5254, 101})
      end

      it "names the line of every piece that is not on its lists" do
        list_of_known_classes = ReadWrittenRoutes::LIST_OF_SILENT_NODES + ReadWrittenRoutes::LIST_OF_NODES_READ_THROUGH + LIST_OF_CLASSES_WITH_A_RULE
        count = 0_u16
        LIST_OF_CODE_BY_NODE_CLASS.each_value(&.each do |source|
          list_of_lines = pieces_of(source).try(&.compact_map { |node_class, line| line unless list_of_known_classes.includes?(node_class) }) || [] of Int32
          {source, list_of_lines.to_set - list_of_named_lines(source)}.should eq({source, Set(Int32).new})
          count += list_of_lines.size
        end)
        count.should eq(123)
      end

      it "refuses an unknown piece with more open brackets than the limit" do
        expect_raises(AmberCLI::Routes::UnreadableRoutesFileError, "line 2: more than 100 brackets are open") do
          list_of_named_lines("class Shop\n#{"(" * 101}1#{")" * 101}\nend")
        end
      end
    end
  end

  describe "#visit_any" do
    it "gives a call the line it stands on, not the line of the piece around it" do
      line_after_a_piece_on_line_7(Crystal::Location.new("config/routes.cr", 30, 1)).should eq("line 30")
    end

    context "at the boundary" do
      it "leaves a piece with a line of its own on that line" do
        line_after_a_piece_on_line_7(Crystal::Location.new("config/routes.cr", 8, 1)).should eq("line 8")
      end
    end

    context "just past the boundary" do
      it "gives a piece without a line of its own the line of the piece around it" do
        line_after_a_piece_on_line_7(nil).should eq("line 7")
      end

      it "refuses macro code without a line of its own by the line of the piece around it" do
        reader = ReadWrittenRoutes.new("")
        reader.visit_any(Crystal::Nop.new.at(Crystal::Location.new("config/routes.cr", 7, 1)))
        expect_raises(AmberCLI::Routes::UnreadableRoutesFileError, "line 7: more than 100 brackets are open") do
          reader.visit(Crystal::MacroVerbatim.new(Crystal::MacroLiteral.new("(" * 101)))
        end
      end
    end
  end
end

# Whether *name* means the settings after *steps*: the innermost configuration
# still open gives them this name, and nothing assigned it since.
private def means_the_settings?(steps : Array(String), name : String) : Bool
  end_count = 0_u8
  steps.reverse_each do |step|
    return false if step.starts_with?("#{name} =")
    next end_count += 1 if step == "end"
    next unless step.includes?("configure")
    return step.ends_with?("|#{name}|") if end_count == 0
    end_count -= 1
  end
  false
end

# The line of the remark about a call at *location* inside a piece on line 7.
private def line_after_a_piece_on_line_7(location : Crystal::Location?) : String
  call = Crystal::Call.new("draw_shop").at(location)
  reader = ReadWrittenRoutes.new("")
  [Crystal::Nop.new.at(Crystal::Location.new("config/routes.cr", 7, 1)), call].each { |node| reader.visit_any(node) }
  reader.visit(call)
  reader.list_of_unread_lines.first.split(':').first
end
