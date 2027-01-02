require "../spec_helper"
require "../support/list_of_kinds_of_code"
require "../../src/amber_cli/routes/read_written_routes"

private alias ReadWrittenRoutes = AmberCLI::Routes::ReadWrittenRoutes

# Reads the stock parser's tree beside the reader, and collects the pieces that
# a remark must name: every call, and every other piece that is on neither list
# of the reader and has no reason to be left out.
private class CollectPiecesToName < Crystal::Visitor
  # Each call by its line and name, and each other piece by its line and source.
  getter list_of_calls = Set(DeclaredRemark).new
  getter list_of_other_pieces = Set(DeclaredRemark).new
  # The name of every class met in the tree.
  getter list_of_node_classes = Set(String).new
  @list_of_line_numbers = [1_u32]

  def visit_any(node : Crystal::ASTNode) : Bool
    list_of_node_classes << node.class.name.lchop("Crystal::")
    @list_of_line_numbers << line_of(node)
    true
  end

  def end_visit_any(node : Crystal::ASTNode) : Nil
    @list_of_line_numbers.pop
  end

  def visit(node : Crystal::ASTNode) : Bool
    node_class = node.class.name.lchop("Crystal::")
    is_silent = ReadWrittenRoutes::LIST_OF_SILENT_NODES.includes?(node_class) ||
                ReadWrittenRoutes::LIST_OF_NODES_READ_THROUGH.includes?(node_class) ||
                LIST_OF_NODE_CLASSES_WITHOUT_A_REMARK.has_key?(node_class)
    list_of_other_pieces << {line_of(node), node.to_s} unless is_silent
    true
  end

  def visit(node : Crystal::Call) : Bool
    list_of_calls << {line_of(node), "`#{node.name}`"}
    true
  end

  # The annotations of a parameter are none of its children.
  def visit(node : Crystal::Arg) : Bool
    node.parsed_annotations.try(&.each(&.accept(self)))
    true
  end

  # The text of a macro is named as a whole.
  def visit(node : Crystal::Macro) : Bool
    list_of_other_pieces << {line_of(node), node.to_s}
    (node.args + [node.double_splat, node.block_arg].compact).each(&.accept(self))
    false
  end

  # A `when` of `case` is read with it; one of `select` is named.
  def visit(node : Crystal::Case) : Bool
    node.cond.try(&.accept(self))
    node.whens.each do |branch|
      visit_any(branch)
      branch.accept_children(self)
      end_visit_any(branch)
    end
    node.else.try(&.accept(self))
    false
  end

  # A shard is left out by design.
  def visit(node : Crystal::Require) : Bool
    list_of_other_pieces << {line_of(node), node.to_s} if node.string.starts_with?('.')
    false
  end

  # The conditions of macro tags are left out by design.
  def visit(node : Crystal::MacroIf) : Bool
    node.then.accept(self)
    node.else.accept(self)
    false
  end

  def visit(node : Crystal::MacroFor) : Bool
    node.body.accept(self)
    false
  end

  # The stock parser keeps the code between macro tags as text.
  def visit(node : Crystal::MacroLiteral) : Bool
    parser = Crystal::Parser.new(node.value)
    parser.line_number = line_of(node).to_i32
    parser.parse.accept(self)
    false
  end

  private def line_of(node : Crystal::ASTNode) : UInt32
    location = (node.name_location if node.is_a?(Crystal::Call)) || node.location
    location ? location.line_number.to_u32 : @list_of_line_numbers.last
  end
end

private def pieces_to_name(source : String) : CollectPiecesToName
  CollectPiecesToName.new.tap { |pieces| Crystal::Parser.parse(source).accept(pieces) }
end

private def list_of_remarks(source : String) : Array(String)
  ReadWrittenRoutes.new(source).tap(&.perform).list_of_unread_lines
end

# What tells the remarks read from the declared ones: the sentences that are
# missing and those that nothing declares, a repeated one too. Nil when both say
# the same.
private def difference(declared : Array(DeclaredRemark), remarks : Array(String)) : {Array(String), Array(String)}?
  expected = declared.map { |line_number, subject| "line #{line_number}: #{subject} was not read; any routes it draws are missing" }.sort!
  return if remarks.sort == expected

  {expected - remarks, (remarks - expected) + remarks.tally.select { |_, count| count > 1 }.keys}
end

private def each_kind_of_code(& : String, Array(DeclaredRemark) ->) : Nil
  LIST_OF_CODE_BY_NODE_CLASS.each_value(&.each { |code, declared| yield code, declared })
end

describe AmberCLI::Routes::ReadWrittenRoutes do
  describe "#visit" do
    it "is walked with code for every class of the pinned compiler's syntax tree" do
      list_of_classes = {{ Crystal::ASTNode.all_subclasses.map(&.name.stringify).select(&.starts_with?("Crystal::")) }}.map(&.lchop("Crystal::")) + ["ASTNode"]
      (LIST_OF_CODE_BY_NODE_CLASS.keys + LIST_OF_NODE_CLASSES_WITHOUT_CODE.keys).sort!.should eq(list_of_classes.sort!)
      LIST_OF_CODE_BY_NODE_CLASS.each do |node_class, list_of_code|
        list_of_code.each { |code, _| {code, pieces_to_name(code).list_of_node_classes.includes?(node_class)}.should eq({code, true}) }
      end
    end

    it "is held to a remark for every piece the stock parser finds, and to no other" do
      count = 0_u16
      list_of_templates = LIST_OF_PLACES.values.map { |place| {place.source_with("nil"), place.remarks_with("nil", SILENT)} }
      (LIST_OF_CODE_BY_NODE_CLASS.values.flatten + list_of_templates).each do |code, declared|
        pieces = pieces_to_name(code)
        list_of_calls = LIST_OF_CALLS_LEFT_OUT.reduce(pieces.list_of_calls.to_a) { |calls, name| calls.reject(&.[1].==("`#{name}`")) }
        {code, list_of_calls - declared}.should eq({code, SILENT})
        {code, (declared - list_of_calls).map(&.first).sort!}.should eq({code, pieces.list_of_other_pieces.map(&.first).sort!})
        count += declared.size
      end
      count.should eq(302)
    end

    context "at the boundary" do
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
          declared = [] of DeclaredRemark
          %w[app shop].each_with_index(1) do |name, place|
            line_number = steps.size.to_u32 + place
            declared << {line_number, "`port=`"} unless means_the_settings?(steps, name)
            declared << {line_number, "`#{name}`"} unless a_variable?(steps, name)
          end
          {source, difference(declared, list_of_remarks(source))}.should eq({source, nil})
          count += 1
        end
        count.should eq(1135)
      end
    end

    context "just past the boundary" do
      it "names every piece it does not know, and nothing else, for every kind of code in every place" do
        read_count, remark_count = 0_u16, 0_u16
        list_of_refused_code = [] of {String, String, String}
        LIST_OF_PLACES.each do |place_name, place|
          each_kind_of_code do |code, declared_for_the_code|
            source = place.source_with(code)
            if message = refusal_of(source)
              list_of_refused_code << {message, place_name, code}
              next
            end

            declared = place.remarks_with(code, declared_for_the_code)
            remarks = list_of_remarks(source)
            {source, difference(declared, remarks)}.should eq({source, nil})
            remarks.each { |remark| {source, remark, difference(declared, remarks - [remark])}.should eq({source, remark, {[remark], [] of String}}) }
            read_count += 1
            remark_count += remarks.size
          end
        end
        list_of_declared_refusals = LIST_OF_REFUSED_CODE.flat_map do |message, (list_of_place_names, list_of_code)|
          list_of_place_names.flat_map { |place_name| list_of_code.map { |code| {message, place_name, code} } }
        end
        list_of_refused_code.sort!.should eq(list_of_declared_refusals.sort!)
        {read_count, remark_count, list_of_refused_code.size}.should eq({5699, 13_906, 106})
      end

      it "is compared so that no mistake in a remark passes" do
        source = "shelve(\ndraw_shop\n)\n::shelve"
        declared = [{1_u32, "`shelve`"}, {2_u32, "`draw_shop`"}, {4_u32, "`shelve`"}]
        remarks = list_of_remarks(source)
        outer, inner, global = remarks
        difference(declared, remarks).should be_nil
        difference(declared, remarks.reverse).should be_nil
        {
          "the outer call is missing"   => { {[outer], [] of String}, [inner, global] },
          "the global call is missing"  => { {[global], [] of String}, [outer, inner] },
          "a subject has another name"  => { {[inner], ["#{inner}s"]}, [outer, "#{inner}s", global] },
          "a line is one too far"       => { {[inner], [inner.sub("line 2", "line 3")]}, [outer, inner.sub("line 2", "line 3"), global] },
          "a remark is not declared"    => { {[] of String, ["line 5: `stock`"]}, remarks + ["line 5: `stock`"] },
          "a remark stands there twice" => { {[] of String, [inner]}, remarks + [inner] },
        }.each { |mistake, (expected, list_of_wrong_remarks)| {mistake, difference(declared, list_of_wrong_remarks)}.should eq({mistake, expected}) }
      end

      it "refuses an unknown piece with more open brackets than the limit" do
        expect_raises(AmberCLI::Routes::UnreadableRoutesFileError, "line 2: more than 100 brackets are open") do
          list_of_remarks("class Shop\n#{"(" * 101}1#{")" * 101}\nend")
        end
      end
    end

    it "recognizes only the settings variable outside, inside and twice inside macro code" do
      [0_u8, 1_u8, 2_u8].each do |depth|
        opening = "{% begin %}\n" * depth
        closing = "{% end %}\n" * depth
        place = PlaceForCode.new("Amber::Server.configure do |app|\n#{opening}CODE\n#{closing}end")
        {
          "app.port = 80"                 => SILENT,
          "app = Shop.new\napp.port = 80" => [{1_u32, "`new`"}, {2_u32, "`port=`"}],
          "shop.port = 80"                => [{1_u32, "`port=`"}, {1_u32, "`shop`"}],
          "app().port = 80"               => [{1_u32, "`port=`"}, {1_u32, "`app`"}],
        }.each do |code, declared|
          source = place.source_with(code)
          {source, difference(place.remarks_with(code, declared), list_of_remarks(source))}.should eq({source, nil})
        end
      end
    end

    it "forgets the enclosing settings name when nested macro code assigns it" do
      source = <<-CRYSTAL
        Amber::Server.configure do |settings|
          settings.port = 80
          {% begin %}
            {% begin %}
              settings.server.port = 80
              settings = nil
              settings.port = 81
            {% end %}
            settings.port = 82
          {% end %}
          settings.port = 83
        end
        CRYSTAL
      declared = [{7_u32, "`port=`"}, {9_u32, "`port=`"}, {11_u32, "`port=`"}]
      difference(declared, list_of_remarks(source)).should be_nil
    end

    it "passes only the current settings name to each new macro body" do
      source = <<-CRYSTAL
        Amber::Server.configure do |app|
          Amber::Server.configure do |shop|
            {% begin %}
              shop.port = 80
            {% end %}
          end
          {% begin %}
            app.port = 81
          {% end %}
          app = nil
          {% begin %}
            app.port = 82
          {% end %}
        end
        CRYSTAL
      declared = [{12_u32, "`port=`"}, {12_u32, "`app`"}]
      difference(declared, list_of_remarks(source)).should be_nil
    end
  end

  describe "#visit_any" do
    it "gives a call the line it stands on, not the line of the piece around it" do
      line_after_a_piece_on_line_7(place_on(30_u32)).should eq("line 30")
    end

    context "at the boundary" do
      it "leaves a piece with a line of its own on that line" do
        line_after_a_piece_on_line_7(place_on(8_u32)).should eq("line 8")
      end
    end

    context "just past the boundary" do
      it "gives a piece without a line of its own the line of the piece around it" do
        line_after_a_piece_on_line_7(nil).should eq("line 7")
        line_after_a_piece_on_line_7(nil).should_not eq("line 1")
      end
    end
  end

  describe "#end_visit_any" do
    it "gives a piece without a line of its own the line of the piece around it again" do
      line_after_a_piece_on_line_7(nil, list_of_ended_pieces: [Crystal::Nop.new.at(place_on(8_u32))]).should eq("line 7")
    end

    context "at the boundary" do
      it "goes back past a piece that had no line either" do
        line_after_a_piece_on_line_7(nil, list_of_ended_pieces: [Crystal::Nop.new]).should eq("line 7")
      end
    end

    context "just past the boundary" do
      it "gives a piece without a line of its own the first line when no piece is open" do
        reader = ReadWrittenRoutes.new("")
        reader.visit_any(Crystal::Nop.new.at(place_on(7_u32)))
        reader.end_visit_any(Crystal::Nop.new)
        reader.visit(Crystal::Call.new("draw_shop"))
        reader.list_of_unread_lines.should eq(["line 1: `draw_shop` was not read; any routes it draws are missing"])
        reader.list_of_unread_lines.should_not eq(["line 7: `draw_shop` was not read; any routes it draws are missing"])
      end
    end
  end
end

# What the stock parser says to *source*, or nil when it takes it.
private def refusal_of(source : String) : String?
  Crystal::Parser.parse(source)
  nil
rescue ex : Crystal::SyntaxException
  ex.message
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

# Whether *name* is a variable after *steps*, and no call: a block still open
# names it, or it was assigned in one that is, or outside of all.
private def a_variable?(steps : Array(String), name : String) : Bool
  list_of_scopes = [false]
  steps.each do |step|
    if step == "end"
      list_of_scopes.pop
    elsif step.includes?("configure")
      list_of_scopes << step.ends_with?("|#{name}|")
    elsif step.starts_with?("#{name} =")
      list_of_scopes[-1] = true
    end
  end
  list_of_scopes.includes?(true)
end

private def place_on(line_number : UInt32) : Crystal::Location
  Crystal::Location.new("config/routes.cr", line_number.to_i32, 1)
end

# The line of the remark about a call at *location* inside a piece on line 7,
# after *list_of_ended_pieces* in it.
private def line_after_a_piece_on_line_7(location : Crystal::Location?, list_of_ended_pieces : Array(Crystal::Nop) = [] of Crystal::Nop) : String
  call = Crystal::Call.new("draw_shop").at(location)
  reader = ReadWrittenRoutes.new("")
  reader.visit_any(Crystal::Nop.new.at(place_on(7_u32)))
  list_of_ended_pieces.each do |piece|
    reader.visit_any(piece)
    reader.end_visit_any(piece)
  end
  reader.visit_any(call)
  reader.visit(call)
  reader.list_of_unread_lines.first.split(':').first
end
