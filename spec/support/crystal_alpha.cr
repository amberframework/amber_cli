# The crystal-alpha on *search_path*, by default PATH. A stock Crystal accepts
# other depths of nesting, so its build would answer another question.
def crystal_alpha_command(search_path : String? = ENV["PATH"]?) : String
  Process.find_executable("crystal-alpha", path: search_path) ||
    raise "this spec builds the CLI with crystal-alpha, and there is none on PATH"
end
