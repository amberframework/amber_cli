module AmberCLI::MCP
  # What an application on the pinned Amber already has, written by
  # scripts/probe_amber_names.rb from generated applications.
  module AmberNames
    # The Amber these names were read from.
    AMBER_COMMIT = "f8f542f406798c284e12acdf111b27d18887844a"

    # The methods of a controller that answer the same call as an action.
    LIST_OF_CONTROLLER_METHODS = Set.new(%w[
      accepts_request_type action_name class client_ip colorize context controller_name
      controller_name_no_underscore cookies crystal_type_id csrf_metatag csrf_tag csrf_token dup
      extension_request_type favicon_tag filters flash format hash inspect itself l legacy_params link_back
      merge_request_data names_answered_only_from_validated_data object_id original_params params
      parse_request_body port pretty_inspect raw_params redirect_back request request_data requested_url
      respond_with response route route_params_of_this_request route_resource route_scope session submit_button
      t tag_attributes to_json to_pretty_json to_s to_yaml validate_request validated_params validated_schema
      validation_result valve
    ])

    # The methods of a schema that answer the same call as one of its fields.
    LIST_OF_SCHEMA_METHODS = Set.new(%w[
      build_validation_data class colorize crystal_type_id dup errors hash inspect itself object_id parse
      pretty_inspect raw_data run_validators to_h to_json to_pretty_json to_s to_yaml validate
      validate_additional_properties validate_conditionals validate_fields validate_required_fields
      validate_typed validated_data
    ])

    # The top-level constants, of Crystal and the shards a generated
    # application and its specs require, and of the application itself.
    LIST_OF_TOP_LEVEL_CONSTANTS = Set.new(%w[
      ARGF ARGV AlwaysInline Amber ApplicationController ArgumentError Array AssetPipeline Atomic Backtracer
      Base64 Beryl BitArray Bool Box Bytes CallConvention Channel Char Class Colorize Comparable Components
      Compress CompressedResponsePipe Crypto Crystal DB Deprecated Deque Digest Dir DivisionByZeroError ECR ENV
      EOL Enum Enumerable Errno Exception ExceptionPage Experimental Extern Fiber File FileUtils Flags Float
      Float32 Float64 GC Grant HTML HTTP Hash HomeController IO IPSocket IndexError Indexable Int Int128 Int16
      Int32 Int64 Int8 Intrinsics InvalidByteSequenceError Iterable Iterator JSON KeyError LLVM Levenshtein
      LibAmberGC LibAmberRequestSlots LibAmberResource LibBrotliEncodeIntrinsics LibC LibCrystalMain LibGC
      LibIntrinsics LibM LibUnwind Link Log MIME Math Mica Mutex MySql Naked NamedTuple Nil NilAssertionError
      NoInline NoReturn NotImplementedError Number Object OptionParser OverflowError Override Packed Path
      Pointer PrettyPrint Primitive Proc Process Raises Random Range Reference ReferenceStorage Regex
      ReturnsTwice RuntimeError STDERR STDIN STDOUT SemanticVersion Set Signal SiteFooter SiteHeader Slice
      Socket Spec StaticArray Steppable String StringPool Struct Symbol Sync System SystemError TCPServer
      TCPSocket TargetFeature Termios Thread ThreadLocal Time Tuple TypeBound TypeCastError TypeOnce UDPSocket
      UInt128 UInt16 UInt32 UInt64 UInt8 UNIXServer UNIXSocket URI UUID Unicode Union VaList Value Void
      WaitGroup WasiError WeakRef WinError YAML
    ])
  end
end
