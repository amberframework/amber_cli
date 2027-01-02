require "compiler/crystal/syntax"

module AmberCLI::Routes
  # Finds the first line of a syntax tree that is nested deeper than a limit.
  #
  # Reading or printing a tree calls a method for each level, and a line such as
  # `a.b.b.b` or `a + b + b` gets one level for each link, however long it is. So
  # the tree is measured before anything reads it, and without going deeper
  # itself: `#visit` keeps each part of a node for later and returns false.
  class FindNestingPastLimit < Crystal::Visitor
    # *depth* has a number for one level more than the largest limit, 255.
    private record WaitingNode, node : Crystal::ASTNode, depth : UInt16, line_number : UInt32

    @list_of_waiting_nodes = [] of WaitingNode
    @depth = 1_u16
    @line_number = 1_u32

    # Takes the *root* of the tree, which is its first level.
    def initialize(@root : Crystal::ASTNode, @maximum_depth : UInt8) : Nil
    end

    # Answers the line of a node past the limit, or nil when there is none.
    def perform : UInt32?
      @root.accept(self)
      while waiting_node = @list_of_waiting_nodes.pop?
        return waiting_node.line_number if waiting_node.depth > @maximum_depth

        @depth = waiting_node.depth + 1
        @line_number = waiting_node.line_number
        keep_children_of(waiting_node.node)
      end
    end

    # Keeps *node* for later. One without a place of its own stands on the line
    # of the node around it.
    def visit(node : Crystal::ASTNode) : Bool
      line_number = node.location.try(&.line_number.to_u32) || @line_number
      @list_of_waiting_nodes << WaitingNode.new(node, @depth, line_number)
      false
    end

    # The annotations of a parameter stand inside it, and `Crystal::Arg` does not
    # count them among its children.
    private def keep_children_of(node : Crystal::ASTNode) : Nil
      node.accept_children(self)
      node.parsed_annotations.try(&.each(&.accept(self))) if node.is_a?(Crystal::Arg)
    end
  end
end
