# Exact text expected by the generated hook, setup and real compiler specs.
module AgentHookMessages
  FIRST_STOP = %({"hook_event_name":"Stop","stop_hook_active":false})
  REPAIR     = "Repair this now: the next stop ends the turn. If you cannot repair it, say in your answer that the app does not compile and name the error that is left. " \
               "After each repair, repeat this check from the app root until it prints nothing:\nsh .amber/amber-agent-hook errors\n"
end
