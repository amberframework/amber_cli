module AmberCLI::Routes
  # One route as the routes file declares it, with the line it stands on.
  # *note* says which part of it could not be read; nil when all of it was.
  record WrittenRoute,
    verb : String,
    uri_pattern : String,
    controller_name : String,
    action_name : String,
    pipeline_name : String,
    scope : String,
    note : String?,
    line_number : UInt32
end
