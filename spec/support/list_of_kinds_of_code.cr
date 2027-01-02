# What a remark names, and the line of the code that it stands on.
alias DeclaredRemark = {UInt32, String}

# Code that draws nothing itself and holds nothing that may.
SILENT = [] of DeclaredRemark

# For each class of the pinned compiler's syntax tree, code that the parser
# reads as it, with `draw_shop` on a line of its own in each place of it that
# holds code, and every remark `amber routes` promises for it. The remarks are
# written by hand: a call is named by its name, a method and a macro by theirs,
# any other piece by its first line that holds a word.
LIST_OF_CODE_BY_NODE_CLASS = {
  "Nop"                 => [{"", SILENT}],
  "Expressions"         => [{"1\ndraw_shop\n2", [{2_u32, "`draw_shop`"}]}],
  "NilLiteral"          => [{"nil", SILENT}],
  "BoolLiteral"         => [{"true", SILENT}],
  "NumberLiteral"       => [{"1", SILENT}],
  "CharLiteral"         => [{"'a'", SILENT}],
  "StringLiteral"       => [{"\"a\"", SILENT}],
  "StringInterpolation" => [{"\"a\#{\ndraw_shop\n}\"", [{2_u32, "`draw_shop`"}]}],
  "SymbolLiteral"       => [{":a", SILENT}],
  "ArrayLiteral"        => [
    {"[\ndraw_shop\n]", [{2_u32, "`draw_shop`"}]},
    {"[1] of typeof(\ndraw_shop\n)", [{1_u32, "`typeof(draw_shop)`"}, {2_u32, "`draw_shop`"}]},
    {"Shelf{\ndraw_shop\n}", [{2_u32, "`draw_shop`"}]},
  ],
  "HashLiteral" => [
    {"{1 =>\ndraw_shop\n}", [{2_u32, "`draw_shop`"}]},
    {"{(\ndraw_shop\n) => 1}", [{2_u32, "`draw_shop`"}]},
    {"{} of typeof(\ndraw_shop\n) => typeof(\ndraw_shop\n)", [{1_u32, "`typeof(draw_shop)`"}, {2_u32, "`draw_shop`"}, {3_u32, "`typeof(draw_shop)`"}, {4_u32, "`draw_shop`"}]},
  ],
  "NamedTupleLiteral" => [{"{a: (\ndraw_shop\n)}", [{2_u32, "`draw_shop`"}]}],
  "TupleLiteral"      => [{"{(\ndraw_shop\n), 1}", [{2_u32, "`draw_shop`"}]}],
  "RangeLiteral"      => [{"(\ndraw_shop\n)..(\ndraw_shop\n)", [{2_u32, "`draw_shop`"}, {4_u32, "`draw_shop`"}]}],
  "RegexLiteral"      => [
    {"/a/", SILENT},
    {"/\#{\ndraw_shop\n}/", [{2_u32, "`draw_shop`"}]},
  ],
  "Var"   => [{"(a = 1; a)", SILENT}],
  "Block" => [
    {"shelve do |a|\ndraw_shop\nend", [{1_u32, "`shelve`"}, {2_u32, "`draw_shop`"}]},
    {"shelve do |(a, b)|\ndraw_shop\nend", [{1_u32, "`shelve`"}, {2_u32, "`draw_shop`"}]},
  ],
  "Call" => [
    {"shelve", [{1_u32, "`shelve`"}]},
    {"(\ndraw_shop\n).shelve", [{2_u32, "`draw_shop`"}, {3_u32, "`shelve`"}]},
    {"shelve(\ndraw_shop\n)", [{1_u32, "`shelve`"}, {2_u32, "`draw_shop`"}]},
    {"shelve(&(\ndraw_shop\n))", [{1_u32, "`shelve`"}, {2_u32, "`draw_shop`"}]},
    {"shelve(a:\ndraw_shop\n)", [{1_u32, "`shelve`"}, {2_u32, "`draw_shop`"}]},
    {"A\n.draw_shop", [{2_u32, "`draw_shop`"}]},
    {"::shelve", [{1_u32, "`shelve`"}]},
    {"a = (\ndraw_shop\n).b = 1", [{2_u32, "`draw_shop`"}, {3_u32, "`b=`"}]},
    {"Shop.new", [{1_u32, "`new`"}]},
    {"Shop.new(\ndraw_shop\n)", [{1_u32, "`new`"}, {2_u32, "`draw_shop`"}]},
    {"shelve(\nShop.new\n)", [{1_u32, "`shelve`"}, {2_u32, "`new`"}]},
    {"shelve do\nShop.new\nend", [{1_u32, "`shelve`"}, {2_u32, "`new`"}]},
  ],
  "NamedArgument" => [{"shelve a:\ndraw_shop\n", [{1_u32, "`shelve`"}, {2_u32, "`draw_shop`"}]}],
  "If"            => [
    {"if (\ndraw_shop\n)\ndraw_shop\nelse\ndraw_shop\nend", [{2_u32, "`draw_shop`"}, {4_u32, "`draw_shop`"}, {6_u32, "`draw_shop`"}]},
    {"true ? (\ndraw_shop\n) : (\ndraw_shop\n)", [{2_u32, "`draw_shop`"}, {4_u32, "`draw_shop`"}]},
  ],
  "Unless"   => [{"unless (\ndraw_shop\n)\ndraw_shop\nelse\ndraw_shop\nend", [{2_u32, "`draw_shop`"}, {4_u32, "`draw_shop`"}, {6_u32, "`draw_shop`"}]}],
  "Assign"   => [{"a = (\ndraw_shop\n)", [{2_u32, "`draw_shop`"}]}],
  "OpAssign" => [
    {"(a = 1; a += (\ndraw_shop\n))", [{1_u32, "`a += (`"}, {2_u32, "`draw_shop`"}]},
    {"A[(\ndraw_shop\n)] ||= (\ndraw_shop\n)", [{1_u32, "`A[(`"}, {1_u32, "`[]`"}, {2_u32, "`draw_shop`"}, {4_u32, "`draw_shop`"}]},
  ],
  "MultiAssign" => [
    {"a, b = (\ndraw_shop\n), (\ndraw_shop\n)", [{1_u32, "`a, b = (`"}, {2_u32, "`draw_shop`"}, {4_u32, "`draw_shop`"}]},
    {"A[(\ndraw_shop\n)], b = 1, 2", [{1_u32, "`A[(`"}, {1_u32, "`[]`"}, {2_u32, "`draw_shop`"}]},
  ],
  "InstanceVar"     => [{"@a", [{1_u32, "`@a`"}]}],
  "ReadInstanceVar" => [{"(\ndraw_shop\n).@a", [{1_u32, "`draw_shop`"}, {2_u32, "`draw_shop`"}]}],
  "ClassVar"        => [{"@@a", [{1_u32, "`@@a`"}]}],
  "Global"          => [{"$~", [{1_u32, "`$~`"}]}],
  "And"             => [{"(\ndraw_shop\n) && (\ndraw_shop\n)", [{2_u32, "`draw_shop`"}, {4_u32, "`draw_shop`"}]}],
  "Or"              => [{"(\ndraw_shop\n) || (\ndraw_shop\n)", [{2_u32, "`draw_shop`"}, {4_u32, "`draw_shop`"}]}],
  "Arg"             => [
    {"def shelve(a = (\ndraw_shop\n))\nend", [{1_u32, "`def shelve`"}, {2_u32, "`draw_shop`"}]},
    {"def shelve(@[A(\ndraw_shop\n)] a)\nend", [{1_u32, "`def shelve`"}, {1_u32, "`@[A(draw_shop)]`"}, {2_u32, "`draw_shop`"}]},
  ],
  "ProcNotation" => [{"a = uninitialized A -> typeof(\ndraw_shop\n)", [{1_u32, "`a = uninitialized (A -> typeof(draw_shop))`"}, {1_u32, "`(A -> typeof(draw_shop))`"}, {1_u32, "`typeof(draw_shop)`"}, {2_u32, "`draw_shop`"}]}],
  "Def"          => [
    {"def shelve\ndraw_shop\nend", [{1_u32, "`def shelve`"}, {2_u32, "`draw_shop`"}]},
    {"def shelve(a, b = (\ndraw_shop\n), **c : typeof(\ndraw_shop\n))\nend", [{1_u32, "`def shelve`"}, {2_u32, "`draw_shop`"}, {3_u32, "`typeof(draw_shop)`"}, {4_u32, "`draw_shop`"}]},
    {"def shelve(&a : typeof(\ndraw_shop\n)) : typeof(\ndraw_shop\n)\nend", [{1_u32, "`def shelve`"}, {1_u32, "`typeof(draw_shop)`"}, {2_u32, "`draw_shop`"}, {3_u32, "`typeof(draw_shop)`"}, {4_u32, "`draw_shop`"}]},
  ],
  "Macro" => [
    {"macro shelve\nend", [{1_u32, "the macro shelve"}]},
    {"macro shelve(a = (\ndraw_shop\n))\nend", [{1_u32, "the macro shelve"}, {2_u32, "`draw_shop`"}]},
    {"macro shelve(@[A(\ndraw_shop\n)] **a)\nend", [{1_u32, "the macro shelve"}, {1_u32, "`@[A(draw_shop)]`"}, {2_u32, "`draw_shop`"}]},
    {"macro shelve(&a : typeof(\ndraw_shop\n))\nend", [{1_u32, "the macro shelve"}, {1_u32, "`typeof(draw_shop)`"}, {2_u32, "`draw_shop`"}]},
  ],
  "Not"                => [{"!(\ndraw_shop\n)", [{2_u32, "`draw_shop`"}]}],
  "PointerOf"          => [{"pointerof(@a)", [{1_u32, "`pointerof(@a)`"}, {1_u32, "`@a`"}]}],
  "SizeOf"             => [{"sizeof(typeof(\ndraw_shop\n))", [{1_u32, "`sizeof(typeof(draw_shop))`"}, {1_u32, "`typeof(draw_shop)`"}, {2_u32, "`draw_shop`"}]}],
  "InstanceSizeOf"     => [{"instance_sizeof(typeof(\ndraw_shop\n))", [{1_u32, "`instance_sizeof(typeof(draw_shop))`"}, {1_u32, "`typeof(draw_shop)`"}, {2_u32, "`draw_shop`"}]}],
  "AlignOf"            => [{"alignof(typeof(\ndraw_shop\n))", [{1_u32, "`alignof(typeof(draw_shop))`"}, {1_u32, "`typeof(draw_shop)`"}, {2_u32, "`draw_shop`"}]}],
  "InstanceAlignOf"    => [{"instance_alignof(typeof(\ndraw_shop\n))", [{1_u32, "`instance_alignof(typeof(draw_shop))`"}, {1_u32, "`typeof(draw_shop)`"}, {2_u32, "`draw_shop`"}]}],
  "Out"                => [{"shelve(out a)", [{1_u32, "`shelve`"}, {1_u32, "`out a`"}]}],
  "OffsetOf"           => [{"offsetof(typeof(\ndraw_shop\n), @a)", [{1_u32, "`offsetof(typeof(draw_shop), @a)`"}, {1_u32, "`typeof(draw_shop)`"}, {2_u32, "`draw_shop`"}, {3_u32, "`@a`"}]}],
  "VisibilityModifier" => [{"private def shelve\ndraw_shop\nend", [{1_u32, "`private def shelve`"}, {1_u32, "`def shelve`"}, {2_u32, "`draw_shop`"}]}],
  "IsA"                => [{"(\ndraw_shop\n).is_a?(typeof(\ndraw_shop\n))", [{1_u32, "`draw_shop`"}, {2_u32, "`draw_shop`"}, {3_u32, "`typeof(draw_shop)`"}, {4_u32, "`draw_shop`"}]}],
  "RespondsTo"         => [{"(\ndraw_shop\n).responds_to?(:a)", [{1_u32, "`draw_shop`"}, {2_u32, "`draw_shop`"}]}],
  "Require"            => [
    {"require \"./a\"", [{1_u32, %(require "./a")}]},
    {"require \"a\"", SILENT},
  ],
  "When" => [{"case 1\nwhen (\ndraw_shop\n), (\ndraw_shop\n)\ndraw_shop\nend", [{3_u32, "`draw_shop`"}, {5_u32, "`draw_shop`"}, {7_u32, "`draw_shop`"}]}],
  "Case" => [
    {"case (\ndraw_shop\n)\nwhen 1\ndraw_shop\nelse\ndraw_shop\nend", [{2_u32, "`draw_shop`"}, {5_u32, "`draw_shop`"}, {7_u32, "`draw_shop`"}]},
    {"case\nwhen (\ndraw_shop\n)\n1\nend", [{3_u32, "`draw_shop`"}]},
  ],
  "Select"      => [{"select\nwhen shelve(\ndraw_shop\n)\ndraw_shop\nelse\ndraw_shop\nend", [{1_u32, "`select`"}, {2_u32, "`when shelve(draw_shop)`"}, {2_u32, "`shelve`"}, {3_u32, "`draw_shop`"}, {5_u32, "`draw_shop`"}, {7_u32, "`draw_shop`"}]}],
  "ImplicitObj" => [{"case 1\nwhen .shelve(\ndraw_shop\n)\nend", [{2_u32, "`shelve`"}, {3_u32, "`draw_shop`"}]}],
  "Path"        => [{"A::B", SILENT}],
  "ClassDef"    => [
    {"class Shelf\ndraw_shop\nend", [{1_u32, "`class Shelf`"}, {2_u32, "`draw_shop`"}]},
    {"class Shelf < A(typeof(\ndraw_shop\n))\nend", [{1_u32, "`class Shelf < A(typeof(draw_shop))`"}, {1_u32, "`A(typeof(draw_shop))`"}, {1_u32, "`typeof(draw_shop)`"}, {2_u32, "`draw_shop`"}]},
  ],
  "ModuleDef"     => [{"module Shelf\ndraw_shop\nend", [{1_u32, "`module Shelf`"}, {2_u32, "`draw_shop`"}]}],
  "AnnotationDef" => [{"annotation Shelf\nend", [{1_u32, "`annotation Shelf`"}]}],
  "While"         => [{"while (\ndraw_shop\n)\ndraw_shop\nend", [{2_u32, "`draw_shop`"}, {4_u32, "`draw_shop`"}]}],
  "Until"         => [{"until (\ndraw_shop\n)\ndraw_shop\nend", [{2_u32, "`draw_shop`"}, {4_u32, "`draw_shop`"}]}],
  "Generic"       => [
    {"A(typeof(\ndraw_shop\n))", [{1_u32, "`A(typeof(draw_shop))`"}, {1_u32, "`typeof(draw_shop)`"}, {2_u32, "`draw_shop`"}]},
    {"A(a: typeof(\ndraw_shop\n))", [{1_u32, "`A(a: typeof(draw_shop))`"}, {1_u32, "`typeof(draw_shop)`"}, {2_u32, "`draw_shop`"}]},
  ],
  "TypeDeclaration"  => [{"a : typeof(\ndraw_shop\n) = (\ndraw_shop\n)", [{1_u32, "`a : typeof(draw_shop) = (`"}, {1_u32, "`typeof(draw_shop)`"}, {2_u32, "`draw_shop`"}, {4_u32, "`draw_shop`"}]}],
  "UninitializedVar" => [{"a = uninitialized typeof(\ndraw_shop\n)", [{1_u32, "`a = uninitialized typeof(draw_shop)`"}, {1_u32, "`typeof(draw_shop)`"}, {2_u32, "`draw_shop`"}]}],
  "Rescue"           => [{"begin\n1\nrescue a : A(typeof(\ndraw_shop\n))\ndraw_shop\nend", [{1_u32, "`rescue a : A(typeof(draw_shop))`"}, {3_u32, "`rescue a : A(typeof(draw_shop))`"}, {3_u32, "`A(typeof(draw_shop))`"}, {3_u32, "`typeof(draw_shop)`"}, {4_u32, "`draw_shop`"}, {6_u32, "`draw_shop`"}]}],
  "ExceptionHandler" => [{"begin\ndraw_shop\nrescue\ndraw_shop\nelse\ndraw_shop\nensure\ndraw_shop\nend", [{1_u32, "`draw_shop`"}, {2_u32, "`draw_shop`"}, {3_u32, "`rescue`"}, {4_u32, "`draw_shop`"}, {6_u32, "`draw_shop`"}, {8_u32, "`draw_shop`"}]}],
  "ProcLiteral"      => [{"->(a : typeof(\ndraw_shop\n)) do\ndraw_shop\nend", [{1_u32, "`->(a : typeof(draw_shop)) do`"}, {1_u32, "`def ->`"}, {1_u32, "`typeof(draw_shop)`"}, {2_u32, "`draw_shop`"}, {4_u32, "`draw_shop`"}]}],
  "ProcPointer"      => [{"->shelve(typeof(\ndraw_shop\n))", [{1_u32, "`->shelve(typeof(draw_shop))`"}, {1_u32, "`typeof(draw_shop)`"}, {2_u32, "`draw_shop`"}]}],
  "Union"            => [{"a = uninitialized A | typeof(\ndraw_shop\n)", [{1_u32, "`a = uninitialized A | typeof(draw_shop)`"}, {1_u32, "`A | typeof(draw_shop)`"}, {1_u32, "`typeof(draw_shop)`"}, {2_u32, "`draw_shop`"}]}],
  "Self"             => [{"a = uninitialized self", [{1_u32, "`a = uninitialized self`"}, {1_u32, "`self`"}]}],
  "Return"           => [{"def shelve\nreturn (\ndraw_shop\n)\nend", [{1_u32, "`def shelve`"}, {2_u32, "`return (`"}, {3_u32, "`draw_shop`"}]}],
  "Break"            => [{"while true\nbreak (\ndraw_shop\n)\nend", [{2_u32, "`break (`"}, {3_u32, "`draw_shop`"}]}],
  "Next"             => [{"shelve do\nnext (\ndraw_shop\n)\nend", [{1_u32, "`shelve`"}, {2_u32, "`next (`"}, {3_u32, "`draw_shop`"}]}],
  "Yield"            => [
    {"def shelve\nyield (\ndraw_shop\n)\nend", [{1_u32, "`def shelve`"}, {2_u32, "`yield (`"}, {3_u32, "`draw_shop`"}]},
    {"def shelve\nwith (\ndraw_shop\n) yield 1\nend", [{1_u32, "`def shelve`"}, {2_u32, "`with (`"}, {3_u32, "`draw_shop`"}]},
  ],
  "Include"           => [{"class A\ninclude B(typeof(\ndraw_shop\n))\nend", [{1_u32, "`class A`"}, {2_u32, "`include B(typeof(draw_shop))`"}, {2_u32, "`B(typeof(draw_shop))`"}, {2_u32, "`typeof(draw_shop)`"}, {3_u32, "`draw_shop`"}]}],
  "Extend"            => [{"class A\nextend B(typeof(\ndraw_shop\n))\nend", [{1_u32, "`class A`"}, {2_u32, "`extend B(typeof(draw_shop))`"}, {2_u32, "`B(typeof(draw_shop))`"}, {2_u32, "`typeof(draw_shop)`"}, {3_u32, "`draw_shop`"}]}],
  "LibDef"            => [{"lib A\nend", [{1_u32, "`lib A`"}]}],
  "FunDef"            => [{"fun shelve(a : typeof(\ndraw_shop\n)) : typeof(\ndraw_shop\n)\ndraw_shop\nend", [{1_u32, "`fun shelve(a : typeof(draw_shop)) : typeof(draw_shop)`"}, {1_u32, "`typeof(draw_shop)`"}, {2_u32, "`draw_shop`"}, {3_u32, "`typeof(draw_shop)`"}, {4_u32, "`draw_shop`"}, {6_u32, "`draw_shop`"}]}],
  "TypeDef"           => [{"lib A\ntype B = C\nend", [{1_u32, "`lib A`"}, {2_u32, "`type B = C`"}]}],
  "CStructOrUnionDef" => [{"lib A\nstruct B\na : C\nend\nend", [{1_u32, "`lib A`"}, {2_u32, "`struct B`"}, {3_u32, "`a : C`"}]}],
  "EnumDef"           => [{"enum A\nB = (\ndraw_shop\n)\ndef shelve\ndraw_shop\nend\nend", [{1_u32, "`enum A`"}, {3_u32, "`draw_shop`"}, {5_u32, "`def shelve`"}, {6_u32, "`draw_shop`"}]}],
  "ExternalVar"       => [{"lib A\n$a : B\nend", [{1_u32, "`lib A`"}, {2_u32, "`$a : B`"}]}],
  "Alias"             => [{"alias A = typeof(\ndraw_shop\n)", [{1_u32, "`alias A = typeof(draw_shop)`"}, {1_u32, "`typeof(draw_shop)`"}, {2_u32, "`draw_shop`"}]}],
  "Metaclass"         => [{"a = uninitialized A.class", [{1_u32, "`a = uninitialized A.class`"}, {1_u32, "`A.class`"}]}],
  "Cast"              => [{"(\ndraw_shop\n).as(typeof(\ndraw_shop\n))", [{1_u32, "`(draw_shop).as(typeof(draw_shop))`"}, {2_u32, "`draw_shop`"}, {3_u32, "`typeof(draw_shop)`"}, {4_u32, "`draw_shop`"}]}],
  "NilableCast"       => [{"(\ndraw_shop\n).as?(typeof(\ndraw_shop\n))", [{1_u32, "`(draw_shop).as?(typeof(draw_shop))`"}, {2_u32, "`draw_shop`"}, {3_u32, "`typeof(draw_shop)`"}, {4_u32, "`draw_shop`"}]}],
  "TypeOf"            => [{"typeof(\ndraw_shop\n)", [{1_u32, "`typeof(draw_shop)`"}, {2_u32, "`draw_shop`"}]}],
  "Annotation"        => [{"@[A(\ndraw_shop\n, a:\ndraw_shop\n)]", [{1_u32, "`@[A(draw_shop, a: draw_shop)]`"}, {2_u32, "`draw_shop`"}, {4_u32, "`draw_shop`"}]}],
  "MacroExpression"   => [
    {"{{\ndraw_shop()\n}}", [{1_u32, "macro code"}, {2_u32, "`draw_shop`"}]},
    {"{%\ndraw_shop()\n%}", [{1_u32, "macro code"}, {2_u32, "`draw_shop`"}]},
  ],
  "MacroLiteral"  => [{"{% if true %}\ndraw_shop\n{% end %}", [{2_u32, "`draw_shop`"}]}],
  "MacroVerbatim" => [{"{% verbatim do %}\ndraw_shop\n{% end %}", [{2_u32, "`draw_shop`"}]}],
  "MacroIf"       => [
    {"{% if true %}\ndraw_shop\n{% else %}\ndraw_shop\n{% end %}", [{2_u32, "`draw_shop`"}, {4_u32, "`draw_shop`"}]},
    {"{% unless true %}\ndraw_shop\n{% end %}", [{2_u32, "`draw_shop`"}]},
    {"{% begin %}\ndraw_shop\n{% end %}", [{2_u32, "`draw_shop`"}]},
  ],
  "MacroFor"      => [{"{% for a in [1] %}\ndraw_shop\n{% end %}", [{2_u32, "`draw_shop`"}]}],
  "Underscore"    => [{"a = uninitialized _", [{1_u32, "`a = uninitialized _`"}, {1_u32, "`_`"}]}],
  "Splat"         => [{"shelve(*(\ndraw_shop\n))", [{1_u32, "`shelve`"}, {1_u32, "`draw_shop`"}, {2_u32, "`draw_shop`"}]}],
  "DoubleSplat"   => [{"shelve(**(\ndraw_shop\n))", [{1_u32, "`shelve`"}, {1_u32, "`draw_shop`"}, {2_u32, "`draw_shop`"}]}],
  "MagicConstant" => [{"def shelve(a = __LINE__)\nend", [{1_u32, "`def shelve`"}, {1_u32, "`__LINE__`"}]}],
  "Asm"           => [
    {"asm(\"a\" :: \"b\"((\ndraw_shop\n)))", [{1_u32, "`asm(\"a\" :: \"b\"((`"}, {1_u32, "`\"b\"((`"}, {2_u32, "`draw_shop`"}]},
    {"asm(\"a\" :: \"b\"((\ndraw_shop\n)),\n\"c\"((\ndraw_shop\n)))", [{1_u32, "`asm(\"a\" :: \"b\"((`"}, {1_u32, "`\"b\"((`"}, {2_u32, "`draw_shop`"}, {1_u32, "`\"c\"((`"}, {5_u32, "`draw_shop`"}]},
  ],
  "AsmOperand" => [{"asm(\"a\" : \"=r\"(@a) : \"b\"((\ndraw_shop\n)))", [{1_u32, "`asm(\"a\" : \"=r\"(@a) : \"b\"((`"}, {1_u32, %(`"=r"(@a)`)}, {1_u32, "`@a`"}, {1_u32, "`\"b\"((`"}, {2_u32, "`draw_shop`"}]}],
}

# The classes the parser writes into no tree of a routes file, and why.
LIST_OF_NODE_CLASSES_WITHOUT_CODE = {
  "ASTNode"           => "abstract",
  "BinaryOp"          => "abstract",
  "UnaryExpression"   => "abstract",
  "ControlExpression" => "abstract",
  "DocumentedVar"     => "read only for documentation",
  "MacroVar"          => "stands in the text of a macro, which is not read",
}

# The classes with a rule of their own that no remark names, and why.
LIST_OF_NODE_CLASSES_WITHOUT_A_REMARK = {
  "And"           => "both sides are read",
  "Arg"           => "stands in the method that is named",
  "Assign"        => "the value is read",
  "Block"         => "stands behind the call that is named",
  "Case"          => "every branch is read",
  "If"            => "both branches are read",
  "MacroFor"      => "the body is read",
  "MacroIf"       => "both branches are read",
  "MacroLiteral"  => "the text is read as code",
  "MacroVerbatim" => "the body is read",
  "Or"            => "both sides are read",
  "Unless"        => "both branches are read",
  "Until"         => "the condition and the body are read",
  "While"         => "the condition and the body are read",
}

# The calls of the places below that Amber knows. They are read, and no remark
# names them.
LIST_OF_CALLS_LEFT_OUT = %w[
  routes namespace resources websocket get api_version constraint pipeline plug configure port= session []=
]

# A place that can hold an expression: its *template* has `CODE` where that
# stands, and what is named in it beside the code, by the line of the template or
# by the line *behind* the code.
struct PlaceForCode
  getter template : String
  getter list_of_remarks : Array(DeclaredRemark)
  getter list_of_remarks_behind : Array(DeclaredRemark)
  # Whether `Shop.new` is an object handed to Amber here.
  getter? takes_an_object : Bool

  # Takes the template and the remarks on either side of its code.
  def initialize(@template : String, @list_of_remarks : Array(DeclaredRemark) = SILENT,
                 @list_of_remarks_behind : Array(DeclaredRemark) = SILENT, @takes_an_object : Bool = false) : Nil
  end

  # Inserts *code* into the template.
  def source_with(code : String) : String
    template.sub("CODE", code)
  end

  # Every remark promised for *code* in this place, by the lines of the file.
  def remarks_with(code : String, list_of_remarks_of_code : Array(DeclaredRemark)) : Array(DeclaredRemark)
    line_count_before = template.partition("CODE").first.count('\n').to_u32
    line_count_through = line_count_before + code.count('\n') + 1
    list_of_remarks_of_code = list_of_remarks_of_code - [{1_u32, "`new`"}] if takes_an_object? && code.starts_with?("Shop.new")
    (list_of_remarks +
      list_of_remarks_of_code.map { |line_number, subject| {line_number + line_count_before, subject} } +
      list_of_remarks_behind.map { |line_number, subject| {line_number + line_count_through, subject} }).uniq
  end
end

LIST_OF_PLACES = {
  "a statement"                      => PlaceForCode.new("CODE"),
  "a statement of a routes block"    => PlaceForCode.new("routes :web do\nCODE\nend"),
  "a statement of the configuration" => PlaceForCode.new("Amber::Server.configure do |app|\nCODE\nend"),
  "a statement of a pipeline"        => PlaceForCode.new("pipeline :web do\nCODE\nend"),
  "the block of an unknown call"     => PlaceForCode.new("stock do\nCODE\nend", [{1_u32, "`stock`"}]),
  "a class"                          => PlaceForCode.new("class Shop\nCODE\nend", [{1_u32, "`class Shop`"}]),
  "macro code"                       => PlaceForCode.new("{% if A %}\nCODE\n{% end %}"),
  "a condition of if"                => PlaceForCode.new("if (\nCODE\n)\nend"),
  "a branch of if"                   => PlaceForCode.new("if true\nCODE\nend"),
  "a condition of unless"            => PlaceForCode.new("unless (\nCODE\n)\nend"),
  "a condition of while"             => PlaceForCode.new("while (\nCODE\n)\nend"),
  "a condition of until"             => PlaceForCode.new("until (\nCODE\n)\nend"),
  "the value of case"                => PlaceForCode.new("case (\nCODE\n)\nwhen 1\nend"),
  "a condition of when"              => PlaceForCode.new("case 1\nwhen (\nCODE\n)\nend"),
  "the left side of &&"              => PlaceForCode.new("(\nCODE\n) && true"),
  "the right side of &&"             => PlaceForCode.new("true && (\nCODE\n)"),
  "the left side of ||"              => PlaceForCode.new("(\nCODE\n) || true"),
  "the right side of ||"             => PlaceForCode.new("true || (\nCODE\n)"),
  "the operand of !"                 => PlaceForCode.new("!(\nCODE\n)"),
  "an operand of +"                  => PlaceForCode.new("1 + (\nCODE\n)", [{1_u32, "`+`"}]),
  "a receiver"                       => PlaceForCode.new("(\nCODE\n).stock", list_of_remarks_behind: [{1_u32, "`stock`"}]),
  "an argument"                      => PlaceForCode.new("stock(1, (\nCODE\n))", [{1_u32, "`stock`"}]),
  "a named argument"                 => PlaceForCode.new("stock(shelf: (\nCODE\n))", [{1_u32, "`stock`"}]),
  "a block argument"                 => PlaceForCode.new("stock(&(\nCODE\n))", [{1_u32, "`stock`"}]),
  "an assigned value"                => PlaceForCode.new("shelf = (\nCODE\n)"),
  "a constant's value"               => PlaceForCode.new("SHELF = (\nCODE\n)"),
  "a default value"                  => PlaceForCode.new("def stock(shelf = (\nCODE\n))\nend", [{1_u32, "`def stock`"}]),
  "an element of an array"           => PlaceForCode.new("[(\nCODE\n)]"),
  "a value of a hash"                => PlaceForCode.new("{1 => (\nCODE\n)}"),
  "an interpolation"                 => PlaceForCode.new(%("\#{(\nCODE\n)}")),
  "the path of a route"              => PlaceForCode.new("get((\nCODE\n), PetController, :index)"),
  "the controller of a route"        => PlaceForCode.new(%(get("/a", (\nCODE\n), :index))),
  "the constraints of a route"       => PlaceForCode.new(%(get("/a", PetController, :index, constraints: {"id" => (\nCODE\n)})), takes_an_object: true),
  "the controller of resources"      => PlaceForCode.new(%(resources("/a", (\nCODE\n), only: [:index]))),
  "the filter of resources"          => PlaceForCode.new(%(resources("/a", PetController, only: (\nCODE\n)))),
  "the socket of websocket"          => PlaceForCode.new(%(websocket("/a", (\nCODE\n)))),
  "the scope of a routes block"      => PlaceForCode.new("routes(:web, (\nCODE\n)) do\nend"),
  "the scope of namespace"           => PlaceForCode.new("namespace((\nCODE\n)) do\nend"),
  "the version of api_version"       => PlaceForCode.new("api_version((\nCODE\n)) do\nend"),
  "the constraint of a block"        => PlaceForCode.new("constraint((\nCODE\n)) do\nend", takes_an_object: true),
  "the argument of plug"             => PlaceForCode.new("pipeline :web do\nplug((\nCODE\n))\nend", takes_an_object: true),
  "the valve of a pipeline"          => PlaceForCode.new("pipeline((\nCODE\n)) do\nend"),
  "the block of a route"             => PlaceForCode.new(%(get("/a", PetController, :index) do\nCODE\nend)),
  "the value of a setting"           => PlaceForCode.new("Amber::Server.configure do |app|\napp.port = (\nCODE\n)\nend", takes_an_object: true),
  "the key of a setting"             => PlaceForCode.new("Amber::Server.configure do |app|\napp.session[(\nCODE\n)] = 1\nend"),
}

# The places whose code stands in parentheses, which hold one expression each.
PLACES_IN_PARENTHESES = LIST_OF_PLACES.select { |_, place| place.template.includes?("(\nCODE\n)") }.keys

# What the parser says to code in a place that cannot hold it: by that message,
# the places and the code.
LIST_OF_REFUSED_CODE = {
  "unterminated parenthesized expression" => {PLACES_IN_PARENTHESES, [
    "a, b = (\ndraw_shop\n), (\ndraw_shop\n)",
    "A[(\ndraw_shop\n)], b = 1, 2",
  ]},
  "unexpected token: \"/\"" => {["a class"], [
    "/a/",
    "/\#{\ndraw_shop\n}/",
  ]},
  "can't require inside type declarations" => {["a class"], [
    "require \"./a\"",
    "require \"a\"",
  ]},
  "can't define def inside def" => {["a default value"], [
    "def shelve(a = (\ndraw_shop\n))\nend",
    "def shelve(@[A(\ndraw_shop\n)] a)\nend",
    "def shelve\ndraw_shop\nend",
    "def shelve(a, b = (\ndraw_shop\n), **c : typeof(\ndraw_shop\n))\nend",
    "def shelve(&a : typeof(\ndraw_shop\n)) : typeof(\ndraw_shop\n)\nend",
    "private def shelve\ndraw_shop\nend",
    "def shelve\nreturn (\ndraw_shop\n)\nend",
    "def shelve\nyield (\ndraw_shop\n)\nend",
    "def shelve\nwith (\ndraw_shop\n) yield 1\nend",
    "def shelve(a = __LINE__)\nend",
  ]},
  "can't define macro inside def" => {["a default value"], [
    "macro shelve\nend",
    "macro shelve(a = (\ndraw_shop\n))\nend",
    "macro shelve(@[A(\ndraw_shop\n)] **a)\nend",
    "macro shelve(&a : typeof(\ndraw_shop\n))\nend",
  ]},
  "can't require inside def" => {["a default value"], [
    "require \"./a\"",
    "require \"a\"",
  ]},
  "can't define class inside def" => {["a default value"], [
    "class Shelf\ndraw_shop\nend",
    "class Shelf < A(typeof(\ndraw_shop\n))\nend",
    "class A\ninclude B(typeof(\ndraw_shop\n))\nend",
    "class A\nextend B(typeof(\ndraw_shop\n))\nend",
  ]},
  "can't define module inside def" => {["a default value"], [
    "module Shelf\ndraw_shop\nend",
  ]},
  "can't define annotation inside def" => {["a default value"], [
    "annotation Shelf\nend",
  ]},
  "can't define lib inside def" => {["a default value"], [
    "lib A\nend",
    "lib A\ntype B = C\nend",
    "lib A\nstruct B\na : C\nend\nend",
    "lib A\n$a : B\nend",
  ]},
  "can't define fun inside def" => {["a default value"], [
    "fun shelve(a : typeof(\ndraw_shop\n)) : typeof(\ndraw_shop\n)\ndraw_shop\nend",
  ]},
  "can't define enum inside def" => {["a default value"], [
    "enum A\nB = (\ndraw_shop\n)\ndef shelve\ndraw_shop\nend\nend",
  ]},
  "can't define alias inside def" => {["a default value"], [
    "alias A = typeof(\ndraw_shop\n)",
  ]},
  "unexpected token: \":\"" => {["a default value"], [
    "a : typeof(\ndraw_shop\n) = (\ndraw_shop\n)",
  ]},
}
