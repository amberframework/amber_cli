require "compiler/crystal/syntax"
require "./find_nesting_past_limit"
require "./written_route"

module AmberCLI::Routes
  # Raised when the routes file is not Crystal, or is nested too deeply, so no
  # line of it can be read.
  class UnreadableRoutesFileError < Exception
  end

  # Reads the routes written out in a routes file without running it. Crystal's
  # own parser reads the file, and each declaration is then taken as the macros
  # of Amber's routing DSL take it: `spec/fixtures/written_routes.json` holds
  # what the pinned Amber draws for each form, and the spec compares the two.
  #
  # What only the running application can know is never guessed. A route with
  # such a part is listed with a note. The code this class understands is a
  # closed list: the `LIST_OF_...` constants, a `visit` for each piece that
  # stands around others, and the calls that `visit(Crystal::Call)` names. Each
  # child of each piece is read, and a line with anything else on it, wherever
  # it stands, is named in `#list_of_unread_lines`. Only the conditions of
  # `{% if %}` and `{% for %}` are passed over, which run in the compiler, and
  # the text of a macro, which is named as a whole.
  #
  # A line number is always one of the file itself, so code that moves or ends
  # the parser's lines is refused: a `#<loc:...>` directive and a NUL byte.
  #
  # ```
  # reading = AmberCLI::Routes::ReadWrittenRoutes.new(File.read("config/routes.cr"))
  # reading.perform
  # reading.list_of_routes.map(&.uri_pattern) # => ["/pets", "/pets/:id"]
  # ```
  class ReadWrittenRoutes < Crystal::Visitor
    FILTER_NOT_READ     = "filter not read"
    PATH_NOT_READ       = "path not read"
    SCOPE_NOT_READ      = "scope not read"
    PIPELINE_NOT_READ   = "pipeline not read"
    CONTROLLER_NOT_READ = "controller not read"
    SOCKET_NOT_READ     = "socket not read"
    ACTION_NOT_READ     = "action not read"
    ARGUMENTS_NOT_READ  = "arguments not read"
    INSIDE_A_CONDITION  = "inside a condition"
    INSIDE_A_LOOP       = "inside a loop"
    INSIDE_A_BLOCK      = "inside a block that was not read"
    INSIDE_UNREAD_CODE  = "inside code that was not read"

    # The pieces of Crystal's syntax tree that draw nothing and hold no other.
    LIST_OF_SILENT_NODES = %w[
      Nop NilLiteral BoolLiteral NumberLiteral CharLiteral StringLiteral SymbolLiteral
      Path Var ImplicitObj
    ]

    # The pieces that draw nothing of their own: what their children draw counts.
    LIST_OF_NODES_READ_THROUGH = %w[
      Expressions StringInterpolation RegexLiteral ArrayLiteral HashLiteral NamedTupleLiteral TupleLiteral RangeLiteral
      Not NamedArgument
    ]

    LIST_OF_VERBS = %w[get post put patch delete options head trace connect]

    # In the order Amber draws them.
    LIST_OF_ACTIONS = %w[index new create show edit update destroy]

    # What `resources` draws for each action, as `define_action` does.
    VERBS_AND_PATH_BY_ACTION = {
      "index"   => { {"get"}, "" },
      "new"     => { {"get"}, "/new" },
      "create"  => { {"post"}, "" },
      "show"    => { {"get"}, "/:id" },
      "edit"    => { {"get"}, "/:id/edit" },
      "update"  => { {"put", "patch"}, "/:id" },
      "destroy" => { {"delete"}, "/:id" },
    }

    VERB_PARAMETERS        = %w[resource controller action constraints route_name file line]
    ROUTE_PARAMETERS       = %w[verb resource controller action constraints route_name file line companion]
    RESOURCES_PARAMETERS   = %w[resource controller only except constraints file line]
    API_VERSION_PARAMETERS = %w[version strategy prefix header media_type]

    # The deepest nesting of brackets that is read. The parser calls itself for
    # each level, and not every Crystal release stops before the stack is used up.
    MAXIMUM_BRACKET_DEPTH = 100_u8

    # The deepest syntax tree that is read, in levels: a call in a chain, an
    # operator, a bracket and an `elsif` are one each, a block is two or three.
    # Code between macro tags counts from the level the tags stand on.
    # Without the limit, a debug build runs out of stack at about 3,800 levels
    # and a release build at 16,000, on the main fiber.
    MAXIMUM_TREE_DEPTH = 120_u8

    # The readers of Amber's settings that answer more settings: `app.server.port = 80`.
    LIST_OF_SETTINGS_READERS = %w[
      csrf database jobs jobs_v2 logging logging_v2 mailer params pipes pubsub pubsub_v2 secrets
      security_headers server session session_v2 smtp static websockets
    ]

    # What the parser's own guards against nesting say. One of them stands
    # around each place where the parser calls itself.
    NESTING_ERROR = "syntax nesting too deep"

    # The code between two macro tags as text, with what is open around it.
    private class MacroText < Crystal::MacroLiteral
      getter call_depth : UInt8
      getter open_bracket_count : UInt8

      def initialize(text : String, @call_depth : UInt8, @open_bracket_count : UInt8) : Nil
        super(text)
      end
    end

    # Crystal's parser with an end to how deeply it calls itself: a block in a
    # block, a call in a call. crystal-alpha's own parser stops one call later;
    # that of a stock Crystal runs out of stack below 1,000 blocks.
    #
    # It counts open brackets as it meets them, so a bracket in a comment, a
    # string, a character or a regular expression is none.
    private class BoundedParser < Crystal::Parser
      MAXIMUM_CALL_DEPTH = 127_u8

      @call_depth : UInt8
      @open_bracket_count : UInt8
      # The end of the last piece counted, in bytes: the parser looks ahead and
      # comes back, and meets the same bracket twice.
      @counted_position = 0_u32

      # Takes *source*, whose first line is line *first_line_number* of the file,
      # and how many calls and brackets are open around it.
      def initialize(source : String, first_line_number : UInt32, @call_depth : UInt8, @open_bracket_count : UInt8) : Nil
        super(source)
        self.line_number = first_line_number.to_i32
      end

      # Reads the next piece of code and counts it when it is a bracket.
      def next_token : Crystal::Token
        super.tap { |token| count_bracket(token) }
      end

      # Reads the next piece of a string and counts it when it is `#{`.
      def next_string_token(delimiter_state : Crystal::Token::DelimiterState) : Crystal::Token
        super.tap { |token| count_bracket(token) }
      end

      # Refuses `#<loc:...>`, which gives the lines behind it other numbers.
      def consume_loc_pragma : NoReturn
        ::raise UnreadableRoutesFileError.new("line #{@line_number}: a #<loc:...> directive moves the line numbers")
      end

      # Reads the code up to the next macro tag and answers it as one piece with
      # the text and the line it has in the file. Its brackets are counted when
      # that text is read.
      def parse_macro_body(start_location : Crystal::Location, macro_state : Crystal::Token::MacroState = Crystal::Token::MacroState.default) : {Crystal::ASTNode, Crystal::Location?}
        start_position = current_pos
        start_line_number = @line_number
        open_bracket_count = @open_bracket_count
        _, end_location = super
        @open_bracket_count = open_bracket_count
        text = string_range(start_position).rpartition("{%").first
        # The call that is open here is the one that reads the tags themselves.
        {MacroText.new(text, @call_depth - 1, open_bracket_count).at(Crystal::Location.new(@filename, start_line_number, 1)), end_location}
      end

      private def count_bracket(token : Crystal::Token) : Nil
        return if current_pos <= @counted_position

        @counted_position = current_pos.to_u32
        case token.type
        when .op_lparen?, .op_lsquare?, .op_lcurly?, .interpolation_start?
          open_brackets(1_u8, token)
        when .op_lcurly_lcurly?
          open_brackets(2_u8, token)
        when .op_rparen?, .op_rsquare?, .op_rcurly?
          @open_bracket_count -= 1 if @open_bracket_count > 0
        end
      end

      private def open_brackets(count : UInt8, token : Crystal::Token) : Nil
        @open_bracket_count += count
        return if @open_bracket_count <= MAXIMUM_BRACKET_DEPTH

        ::raise UnreadableRoutesFileError.new("line #{token.line_number}: more than #{MAXIMUM_BRACKET_DEPTH} brackets are open")
      end

      # Parses one expression, and every expression inside it by calling itself.
      def parse_op_assign(allow_ops : Bool = true, allow_suffix : Bool = true) : Crystal::ASTNode
        if @call_depth == MAXIMUM_CALL_DEPTH
          ::raise UnreadableRoutesFileError.new("line #{@token.line_number}: #{NESTING_ERROR} (exceeds #{MAXIMUM_CALL_DEPTH})")
        end

        @call_depth += 1
        begin
          super
        ensure
          @call_depth -= 1
        end
      end
    end

    getter list_of_routes = [] of WrittenRoute
    @list_of_unread_lines = Set(String).new
    @scope = ""
    @pipeline_name = ""
    @is_inside_a_pipeline = false
    # Whether `{{ ... }}` in a string is macro code.
    @is_inside_macro_code = false
    # The name each open `configure do |app|` gives the settings, the innermost
    # last, or nil where that name is not known to mean them.
    @list_of_settings_names = [] of String?
    @list_of_notes = [] of String
    # The line of each piece that is being read, the innermost last.
    @list_of_line_numbers = [] of UInt32

    # Takes the text of a routes file.
    def initialize(@source : String) : Nil
    end

    # One sentence for each line that may draw routes and was not read.
    def list_of_unread_lines : Array(String)
      @list_of_unread_lines.to_a
    end

    # Reads every declaration. Raises `UnreadableRoutesFileError` for a text
    # that is not Crystal, is not UTF-8, is nested too deeply, or holds a NUL
    # byte or a `#<loc:...>` directive.
    def perform : Nil
      if nul_position = @source.byte_index(0)
        line_number = @source.to_slice[0, nul_position].count('\n'.ord).to_u32 + 1
        raise UnreadableRoutesFileError.new("line #{line_number}: a NUL byte ends the code")
      end
      parse(@source, 1_u32, 0_u8, 0_u8).accept(self)
    rescue ex : Crystal::SyntaxException
      raise UnreadableRoutesFileError.new("line #{ex.line_number}: #{ex.message.to_s.lines.first?}")
    rescue InvalidByteSequenceError
      line_number = @source.each_line.index!(&.valid_encoding?.!).to_u32 + 1
      raise UnreadableRoutesFileError.new("line #{line_number}: a byte is not UTF-8")
    end

    # Parses *source*, whose first line is line *first_line_number* of the file,
    # inside the pieces, calls and brackets that are open around it.
    # A text nested past a limit is refused here, so macro code that is too deep
    # is not taken for code that is not Crystal.
    private def parse(source : String, first_line_number : UInt32, call_depth : UInt8, open_bracket_count : UInt8) : Crystal::ASTNode
      parser = BoundedParser.new(source, first_line_number, call_depth, open_bracket_count)
      # A fresh parser for macro text would read the enclosing block variable as a call.
      if settings_name = @list_of_settings_names.last?
        parser.push_var_name(settings_name)
      end
      node = parser.parse
      if line_number = FindNestingPastLimit.new(node, MAXIMUM_TREE_DEPTH - @list_of_line_numbers.size).perform
        raise UnreadableRoutesFileError.new("line #{line_number}: nested more than #{MAXIMUM_TREE_DEPTH} levels deep")
      end
      node
    rescue ex : Crystal::SyntaxException
      raise ex unless ex.message.to_s.starts_with?(NESTING_ERROR)
      raise UnreadableRoutesFileError.new("line #{ex.line_number}: #{ex.message}")
    end

    # Keeps the line of *node* for the pieces inside it that have none.
    def visit_any(node : Crystal::ASTNode) : Bool
      @list_of_line_numbers << line_of(node)
      true
    end

    # Goes back to the line of the piece around *node*.
    def end_visit_any(node : Crystal::ASTNode) : Nil
      @list_of_line_numbers.pop
    end

    # Names a piece that is not on the list and reads every child of it.
    def visit(node : Crystal::ASTNode) : Bool
      leave_unread(node, "`#{first_line_with_a_word(node)}`")
      read_children_of_unread(node)
    end

    {% for name in LIST_OF_SILENT_NODES %}
      # Draws nothing.
      def visit(node : Crystal::{{ name.id }}) : Bool
        false
      end
    {% end %}

    {% for name in LIST_OF_NODES_READ_THROUGH %}
      # Draws what its children draw.
      def visit(node : Crystal::{{ name.id }}) : Bool
        true
      end
    {% end %}

    # Draws what its annotations, its default value and its type draw.
    def visit(node : Crystal::Arg) : Bool
      node.parsed_annotations.try(&.each(&.accept(self)))
      true
    end

    # Names a method by its name: calls of it may draw what it holds.
    def visit(node : Crystal::Def) : Bool
      leave_unread(node, "`def #{node.name}`")
      read_children_of_unread(node)
    end

    # Reads the value. The name does not mean the settings from here on.
    def visit(node : Crystal::Assign) : Bool
      node.accept_children(self)
      target = node.target
      forget_settings_name(target.name) if target.is_a?(Crystal::Var)
      false
    end

    # Names a macro of the file: what a call of it draws was not read.
    def visit(node : Crystal::Macro) : Bool
      leave_unread(node, "the macro #{node.name}")
      node.args.each(&.accept(self))
      node.double_splat.try(&.accept(self))
      node.block_arg.try(&.accept(self))
      false
    end

    # Names `{{ ... }}` and `{% ... %}` where a declaration or a value stands.
    def visit(node : Crystal::MacroExpression) : Bool
      leave_unread(node, "macro code")
      read_children_of_unread(node)
    end

    # Names a file of the application that is required here; a shard draws nothing.
    def visit(node : Crystal::Require) : Bool
      leave_unread(node, node.to_s) if node.string.starts_with?('.')
      false
    end

    # Reads the condition, then both branches, whose routes get a note.
    def visit(node : Crystal::If | Crystal::Unless) : Bool
      node.cond.accept(self)
      with_note(INSIDE_A_CONDITION) do
        node.then.accept(self)
        node.else.accept(self)
      end
      false
    end

    # Reads the value, then every `when` and branch, whose routes get a note.
    def visit(node : Crystal::Case) : Bool
      node.cond.try(&.accept(self))
      with_note(INSIDE_A_CONDITION) do
        node.whens.each { |branch| inside(branch) { branch.accept_children(self) } }
        node.else.try(&.accept(self))
      end
      false
    end

    # Reads `condition && get(...)` as a route inside a condition.
    def visit(node : Crystal::And | Crystal::Or) : Bool
      node.left.accept(self)
      with_note(INSIDE_A_CONDITION) { node.right.accept(self) }
      false
    end

    # Reads the condition and the body once and notes the loop with every route.
    # The body may give the name of the settings another value for the next round.
    def visit(node : Crystal::While | Crystal::Until) : Bool
      forget_every_settings_name
      with_note(INSIDE_A_LOOP) { node.accept_children(self) }
      false
    end

    # Reads both branches of `{% if %}`, in the order of the file, and notes the
    # condition with every route. The parser swaps the branches of `{% unless %}`
    # and reads `{% begin %}` as `{% if true %}`, whose code always stands there.
    def visit(node : Crystal::MacroIf) : Bool
      condition = node.cond
      always_holds = condition.is_a?(Crystal::BoolLiteral) && condition.value && node.else.nop?
      first_branch, second_branch = node.is_unless? ? {node.else, node.then} : {node.then, node.else}
      with_note(always_holds ? nil : INSIDE_A_CONDITION) do
        read_macro_code(first_branch)
        read_macro_code(second_branch)
      end
      false
    end

    # Reads the body of `{% for %}` once and notes the loop with every route.
    def visit(node : Crystal::MacroFor) : Bool
      with_note(INSIDE_A_LOOP) { read_macro_code(node.body) }
      false
    end

    # Reads the code of `{% verbatim do %}`. The compiler prints a `{{ }}` in it
    # with spaces of its own, so a string that holds one is not known here either.
    def visit(node : Crystal::MacroVerbatim) : Bool
      read_macro_code(node.exp)
      false
    end

    # Reads a call of the routing DSL or of the configuration, and names any
    # other. The arguments of each are read before its block.
    def visit(node : Crystal::Call) : Bool
      if draws_on_the_router?(node)
        read_routes_block(node, "valve", "namespace")
      elsif opens_the_configuration?(node)
        read_configuration(node)
      elsif sets_a_setting?(node)
        read_arguments(node, node.args.last?)
      elsif asks_for_the_environment?(node)
        read_arguments(node)
      elsif node.obj || node.global?
        read_unknown_call(node)
      else
        read_call_by_name(node)
      end
      false
    end

    private def read_call_by_name(call : Crystal::Call) : Nil
      case call.name
      when "routes"      then read_routes_block(call, "valve", "scope")
      when "resources"   then read_resources(call)
      when "websocket"   then read_websocket(call)
      when "namespace"   then read_namespace(call)
      when "api_version" then read_api_version(call)
      when "constraint"  then read_constraint(call)
      when "route"       then read_route(call)
      when "pipeline"    then read_pipeline(call)
      when .in?(LIST_OF_VERBS)
        read_verb(call)
      else
        @is_inside_a_pipeline && call.name == "plug" ? read_plug(call) : read_unknown_call(call)
      end
    end

    # `router.draw :api do`, on the router of `Amber::Server`.
    private def draws_on_the_router?(call : Crystal::Call) : Bool
      return false unless call.name == "draw" && call.block

      router = call.obj
      router.is_a?(Crystal::Call) && router.name == "router" && stands_alone?(router)
    end

    # `Amber::Server.configure do ... end`, which runs its block once and stands
    # around the routes blocks.
    private def opens_the_configuration?(call : Crystal::Call) : Bool
      call.name == "configure" && !call.block.nil? && call.args.empty? && call.named_args.nil? && names?(call.obj, %w[Amber Server])
    end

    # `app.port = 80`, `app.server.backlog = 80` or `app.session[:key] = "shop"`,
    # on the name that the innermost configuration block gives the settings.
    private def sets_a_setting?(call : Crystal::Call) : Bool
      return false unless call.name == "[]=" || call.name.matches?(/\A\w+=\z/)

      receiver = call.obj
      while receiver.is_a?(Crystal::Call) && LIST_OF_SETTINGS_READERS.includes?(receiver.name) && takes_nothing?(receiver)
        receiver = receiver.obj
      end
      receiver.is_a?(Crystal::Var) && receiver.name == @list_of_settings_names.last?
    end

    # `Amber.env.production?`
    private def asks_for_the_environment?(call : Crystal::Call) : Bool
      environment = call.obj
      call.name.ends_with?('?') && has_no_block?(call) && environment.is_a?(Crystal::Call) &&
        environment.name == "env" && takes_nothing?(environment) && names?(environment.obj, %w[Amber])
    end

    # `Amber::Pipe::Static.new("./public")`: a constructor is taken to draw no route.
    private def builds_an_object?(call : Crystal::Call) : Bool
      call.name == "new" && has_no_block?(call) && call.obj.is_a?(Crystal::Path)
    end

    private def names?(node : Crystal::ASTNode?, list_of_names : Array(String)) : Bool
      node.is_a?(Crystal::Path) && node.names == list_of_names
    end

    private def stands_alone?(call : Crystal::Call) : Bool
      call.obj.nil? && !call.global? && takes_nothing?(call)
    end

    private def takes_nothing?(call : Crystal::Call) : Bool
      call.args.empty? && call.named_args.nil? && has_no_block?(call)
    end

    private def has_no_block?(call : Crystal::Call) : Bool
      call.block.nil? && call.block_arg.nil?
    end

    # Reads every argument of *call* but its block. *object* is the one that
    # takes an object, *constraints* the one that takes a hash of them.
    private def read_arguments(call : Crystal::Call, object : Crystal::ASTNode? = nil, constraints : Crystal::ASTNode? = nil) : Nil
      call.args.each { |argument| read_argument(argument, object, constraints) }
      call.named_args.try(&.each { |argument| inside(argument) { read_argument(argument.value, object, constraints) } })
    end

    private def read_argument(argument : Crystal::ASTNode, object : Crystal::ASTNode?, constraints : Crystal::ASTNode?) : Nil
      if argument.same?(object)
        read_object(argument)
      elsif argument.same?(constraints) && argument.is_a?(Crystal::HashLiteral) && argument.name.nil? && argument.of.nil?
        inside(argument) do
          argument.entries.each do |entry|
            entry.key.accept(self)
            read_object(entry.value)
          end
        end
      else
        argument.accept(self)
      end
    end

    # Reads `Type.new(...)`, also in parentheses, as an object handed to Amber.
    # In its own arguments an object is code like any other.
    private def read_object(node : Crystal::ASTNode) : Nil
      if node.is_a?(Crystal::Call) && builds_an_object?(node)
        inside(node) { read_arguments(node) }
      elsif node.is_a?(Crystal::Expressions) && node.expressions.size == 1
        inside(node) { read_object(node.expressions.first) }
      else
        node.accept(self)
      end
    end

    # Reads the block of the configuration, whose argument names the settings.
    private def read_configuration(call : Crystal::Call) : Nil
      call.block.try do |block|
        @list_of_settings_names << block.args.first?.try(&.name)
        inside(block) { block.body.accept(self) }
        @list_of_settings_names.pop
      end
    end

    private def forget_settings_name(name : String) : Nil
      @list_of_settings_names.map! { |settings_name| settings_name unless settings_name == name }
    end

    private def forget_every_settings_name : Nil
      @list_of_settings_names.fill(nil)
    end

    # `pipeline :web do`, whose block plugs pipes in and may ask first.
    private def read_pipeline(call : Crystal::Call) : Nil
      read_arguments(call)
      was_inside_a_pipeline, @is_inside_a_pipeline = @is_inside_a_pipeline, true
      read_block(call)
      @is_inside_a_pipeline = was_inside_a_pipeline
    end

    private def read_plug(call : Crystal::Call) : Nil
      read_arguments(call, call.args.first?)
      read_unknown_block(call)
    end

    private def read_constraint(call : Crystal::Call) : Nil
      read_arguments(call, call.args.first?)
      read_block(call)
    end

    # `routes :api, "/api" do` and `router.draw :api, "/api" do`.
    private def read_routes_block(call : Crystal::Call, valve_name : String, scope_name : String) : Nil
      arguments = arguments_of(call, [valve_name, scope_name])
      valve = arguments.try(&.[valve_name]?)
      scope = arguments.try(&.[scope_name]?)
      read_arguments(call)
      pipeline_name = symbol_of(valve)
      outer_pipeline_name, @pipeline_name = @pipeline_name, pipeline_name || valve.to_s
      with_note(pipeline_name ? nil : PIPELINE_NOT_READ) do
        read_scoped_block(call, scope ? string_of(scope) : "", scope)
      end
      @pipeline_name = outer_pipeline_name
    end

    private def read_namespace(call : Crystal::Call) : Nil
      read_arguments(call)
      scope = arguments_of(call, ["scoped_namespace"]).try(&.["scoped_namespace"]?)
      read_scoped_block(call, scope && string_of(scope), scope)
    end

    private def read_api_version(call : Crystal::Call) : Nil
      read_arguments(call)
      arguments = arguments_of(call, API_VERSION_PARAMETERS)
      version = arguments.try(&.["version"]?)
      strategy = arguments.try(&.["strategy"]?)
      return read_scoped_block(call, nil, version) unless arguments && version
      strategy_name = symbol_of(strategy)
      return read_block(call) if strategy_name.in?("header", "media_type")

      prefix = arguments["prefix"]?
      prefix_text = prefix ? id_of(prefix) : ""
      version_text = id_of(version)
      takes_the_url = strategy.nil? || strategy_name == "url"
      scope = "#{prefix_text}/#{version_text}" if prefix_text && version_text && takes_the_url
      read_scoped_block(call, scope, version)
    end

    # Reads the block of *call* with *scope* behind the scope around it. Without
    # a *scope* the source of *scope_node* stands in for it, and a note says so.
    private def read_scoped_block(call : Crystal::Call, scope : String?, scope_node : Crystal::ASTNode?) : Nil
      outer_scope = @scope
      @scope += scope || (scope_node ? source_of(scope_node) : "")
      with_note(scope ? nil : SCOPE_NOT_READ) { read_block(call) }
      @scope = outer_scope
    end

    # Reads the block of *call*, which runs once, and names one that is written
    # elsewhere.
    private def read_block(call : Crystal::Call) : Nil
      if block = call.block
        block.args.each { |argument| forget_settings_name(argument.name) }
        inside(block) { block.accept_children(self) }
      elsif block_argument = call.block_arg
        leave_unread(call, "the block of `#{call.name}`")
        block_argument.accept(self)
      end
    end

    # A call that is not on the list. It may be a macro or a method of the
    # application that draws routes, whether or not it takes a block.
    private def read_unknown_call(call : Crystal::Call) : Nil
      leave_unread(call, "`#{call.name}`")
      call.obj.try(&.accept(self))
      read_arguments(call)
      read_unknown_block(call)
    end

    # Any call but the DSL and the configuration may run its block often or never.
    private def read_unknown_block(call : Crystal::Call) : Nil
      call.block_arg.try(&.accept(self))
      return unless call.block

      forget_every_settings_name
      with_note(INSIDE_A_BLOCK) { read_block(call) }
    end

    private def read_verb(call : Crystal::Call) : Nil
      read_drawn_route(call, call.name, arguments_of(call, VERB_PARAMETERS))
    end

    private def read_route(call : Crystal::Call) : Nil
      arguments = arguments_of(call, ROUTE_PARAMETERS)
      verb = arguments.try(&.["verb"]?)
      verb_text = verb && id_of(verb)
      with_note(verb_text ? nil : ARGUMENTS_NOT_READ) do
        read_drawn_route(call, (verb_text || verb.to_s).downcase, arguments)
      end
    end

    private def read_drawn_route(call : Crystal::Call, verb : String, arguments : Hash(String, Crystal::ASTNode)?) : Nil
      read_arguments(call, constraints: arguments.try(&.["constraints"]?))
      path = arguments.try(&.["resource"]?)
      controller = arguments.try(&.["controller"]?)
      action = arguments.try(&.["action"]?)
      return list_unread_route(call, verb) unless path && controller && action

      path_text = string_of(path)
      with_note(path_text ? nil : PATH_NOT_READ) do
        with_note(controller.is_a?(Crystal::Path) ? nil : CONTROLLER_NOT_READ) do
          with_note(symbol_of(action) ? nil : ACTION_NOT_READ) do
            list_route(call, verb, "#{@scope}#{path_text || source_of(path)}", controller.to_s, id_of(action) || action.to_s)
          end
        end
      end
      read_unknown_block(call)
    end

    private def read_websocket(call : Crystal::Call) : Nil
      arguments = arguments_of(call, ["path", "app_socket"])
      read_arguments(call)
      path = arguments.try(&.["path"]?)
      socket = arguments.try(&.["app_socket"]?)
      return list_unread_route(call, "websocket") unless path && socket

      path_text = string_of(path)
      separator = @scope.empty? ? "" : "/"
      with_note(path_text ? nil : PATH_NOT_READ) do
        with_note(socket.is_a?(Crystal::Path) ? nil : SOCKET_NOT_READ) do
          list_route(call, "websocket", "#{@scope}#{separator}#{path_text || source_of(path)}", socket.to_s, "")
        end
      end
      read_unknown_block(call)
    end

    private def read_resources(call : Crystal::Call) : Nil
      arguments = arguments_of(call, RESOURCES_PARAMETERS)
      read_arguments(call, constraints: arguments.try(&.["constraints"]?))
      list_of_first_arguments = call.args.first(2).reject { |argument| argument.is_a?(Crystal::Splat | Crystal::DoubleSplat) }
      path = arguments ? arguments["resource"]? : list_of_first_arguments[0]?
      controller = arguments ? arguments["controller"]? : list_of_first_arguments[1]?
      return list_unread_route(call, "resources") unless path && controller

      path_text = id_of(path)
      with_note(path_text ? nil : PATH_NOT_READ) do
        path_text ||= source_of(path)
        base = resource_base_of(path_text)
        read_scoped_block(call, base, path)

        list_of_actions = arguments && actions_left_by(arguments["only"]?, arguments["except"]?)
        with_note(controller.is_a?(Crystal::Path) ? nil : CONTROLLER_NOT_READ) do
          with_note(list_of_actions ? nil : FILTER_NOT_READ) do
            (list_of_actions || LIST_OF_ACTIONS).each do |action|
              list_of_verbs, path_end = VERBS_AND_PATH_BY_ACTION[action]
              route_path = "#{base}#{path_end}"
              list_of_verbs.each do |verb|
                list_route(call, verb, "#{@scope}#{route_path.empty? ? "/" : route_path}", controller.to_s, action)
              end
            end
          end
        end
      end
    end

    # What Amber's `ResourceNameRule.base_path` makes of a `resources` name: one
    # slash before each part of it, and none behind the last.
    private def resource_base_of(name : String) : String
      name.split('/', remove_empty: true).join { |part| "/#{part}" }
    end

    # The actions `resources` draws, or nil for a filter that cannot be read.
    # As in Amber's macro, `only:` wins, `nil` and `false` are no filter, and an
    # entry of `except:` that is no symbol leaves nothing out.
    private def actions_left_by(only : Crystal::ASTNode?, except : Crystal::ASTNode?) : Array(String)?
      if filters?(only)
        list_of_entries = entries_of(only)
        return unless list_of_entries

        list_of_names = list_of_entries.compact_map { |entry| entry.value if entry.is_a?(Crystal::SymbolLiteral) }
        return unless list_of_names.size == list_of_entries.size
        return unless list_of_names.all?(&.in?(LIST_OF_ACTIONS))
        return list_of_names
      end
      return LIST_OF_ACTIONS unless filters?(except)
      return if except.is_a?(Crystal::HashLiteral)

      entries_of(except).try do |list_of_entries|
        return if list_of_entries.any? { |entry| entry.is_a?(Crystal::SymbolLiteral) && symbol_of(entry).nil? }

        LIST_OF_ACTIONS.reject do |action|
          list_of_entries.any? { |entry| entry.is_a?(Crystal::SymbolLiteral) && entry.value == action }
        end
      end
    end

    private def filters?(filter : Crystal::ASTNode?) : Bool
      return false if filter.nil? || filter.is_a?(Crystal::NilLiteral)
      !(filter.is_a?(Crystal::BoolLiteral) && !filter.value)
    end

    private def entries_of(filter : Crystal::ASTNode?) : Array(Crystal::ASTNode)?
      case filter
      when Crystal::ArrayLiteral then filter.elements unless filter.name
      when Crystal::TupleLiteral then filter.elements
      when Crystal::HashLiteral  then filter.entries.map(&.key) unless filter.name
      end
    end

    # The arguments of *call* by parameter name, or nil when some of them
    # cannot be told apart before the program runs.
    private def arguments_of(call : Crystal::Call, list_of_parameter_names : Array(String)) : Hash(String, Crystal::ASTNode)?
      return if call.args.size > list_of_parameter_names.size
      return if call.args.any? { |argument| argument.is_a?(Crystal::Splat | Crystal::DoubleSplat) }

      arguments = {} of String => Crystal::ASTNode
      call.args.each_with_index { |argument, index| arguments[list_of_parameter_names[index]] = argument }
      call.named_args.try &.each do |named_argument|
        return if arguments.has_key?(named_argument.name) || !list_of_parameter_names.includes?(named_argument.name)
        arguments[named_argument.name] = named_argument.value
      end
      arguments
    end

    private def string_of(node : Crystal::ASTNode) : String?
      node.value if node.is_a?(Crystal::StringLiteral) && !holds_macro_code?(node.value)
    end

    private def symbol_of(node : Crystal::ASTNode?) : String?
      node.value if node.is_a?(Crystal::SymbolLiteral) && !holds_macro_code?(node.value)
    end

    # Whether the compiler puts something else into *text* before it is read.
    private def holds_macro_code?(text : String) : Bool
      @is_inside_macro_code && (text.includes?("{{") || text.includes?("{%"))
    end

    # What `node.id` is in a macro, for the nodes that name something.
    private def id_of(node : Crystal::ASTNode) : String?
      case node
      when Crystal::StringLiteral then string_of(node)
      when Crystal::SymbolLiteral then symbol_of(node)
      when Crystal::NumberLiteral then node.value
      when Crystal::Path          then node.to_s
      end
    end

    # The source of *node*, without the quotes of a string.
    private def source_of(node : Crystal::ASTNode) : String
      return node.value if node.is_a?(Crystal::StringLiteral)
      node.is_a?(Crystal::StringInterpolation) ? node.to_s.lchop('"').rchop('"') : node.to_s
    end

    # Amber answers `//pets` at `/pets`.
    private def list_route(call : Crystal::Call, verb : String, path : String, controller_name : String, action_name : String) : Nil
      list_of_routes << WrittenRoute.new(verb, path.squeeze('/'), controller_name, action_name, @pipeline_name, @scope,
        @list_of_notes.empty? ? nil : @list_of_notes.uniq.join(", "), line_of(call))
    end

    private def list_unread_route(call : Crystal::Call, verb : String) : Nil
      with_note(ARGUMENTS_NOT_READ) do
        list_route(call, verb, call.args.first?.try { |path| "#{@scope}#{source_of(path)}" } || "", "", "")
      end
      read_unknown_block(call)
    end

    private def leave_unread(node : Crystal::ASTNode, subject : String) : Nil
      @list_of_unread_lines << "line #{line_of(node)}: #{subject} was not read; any routes it draws are missing"
    end

    # What a person finds *node* by: its first line. Where that is only `begin`,
    # an opening bracket or another sign, the first line with a word stands in.
    private def first_line_with_a_word(node : Crystal::ASTNode) : String
      list_of_lines = node.to_s.lines.map(&.strip)
      first_line = list_of_lines.first? || ""
      return first_line if first_line != "begin" && first_line.matches?(/\w/)

      list_of_lines.skip(1).find(&.matches?(/[a-z_]/i)) || first_line
    end

    # Reads a part of *node* without a visit of *node* itself, on its line and
    # one level deeper.
    private def inside(node : Crystal::ASTNode, & : ->) : Nil
      visit_any(node)
      yield
      end_visit_any(node)
    end

    # What runs in *node*, how often, and what its names mean there is not known.
    private def read_children_of_unread(node : Crystal::ASTNode) : Bool
      forget_every_settings_name
      with_note(INSIDE_UNREAD_CODE) { node.accept_children(self) }
      false
    end

    private def with_note(note : String?, & : ->) : Nil
      @list_of_notes << note if note
      yield
      @list_of_notes.pop if note
    end

    # The text between two macro tags is read when it is Crystal as it stands.
    # The branch of an `{% elsif %}` is a condition of its own.
    private def read_macro_code(body : Crystal::ASTNode) : Nil
      return body.accept(self) unless body.is_a?(MacroText)

      code = parse(body.value, line_of(body), body.call_depth, body.open_bracket_count)
      was_inside_macro_code, @is_inside_macro_code = @is_inside_macro_code, true
      code.accept(self)
      @is_inside_macro_code = was_inside_macro_code
    rescue Crystal::SyntaxException
      leave_unread(body, "macro code")
    end

    # The line of *node*, or of the piece around it. A call in a chain over
    # several lines stands where its name stands.
    private def line_of(node : Crystal::ASTNode) : UInt32
      location = (node.name_location if node.is_a?(Crystal::Call)) || node.location
      location ? location.line_number.to_u32 : @list_of_line_numbers.last? || 1_u32
    end
  end
end
