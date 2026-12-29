module AmberCLI::Git
  # Runs one Git command in a folder and ends it after a time limit.
  #
  # The command sees the folder's own repository: the settings with which a Git hook
  # points every command at another one are cleared.
  #
  # ```
  # AmberCLI::Git::RunGit.new("/work/my_app", ["init", "--quiet"]).perform.ending
  # # => Worked
  # ```
  class RunGit
    # How the command ended.
    enum Ending
      Worked
      Missing
      Failed
    end

    # The end of the command with what it wrote. *words* say what went wrong. A command
    # that did not run, or was ended by a signal, has no *exit_code*.
    record Answer, ending : Ending, output : String = "", words : String = "", exit_code : Int32? = nil

    # Clears each name that `git rev-parse --local-env-vars` prints, and one that Git
    # before 2.40 printed as well.
    ENVIRONMENT = {
      "GIT_ALTERNATE_OBJECT_DIRECTORIES" => nil,
      "GIT_CONFIG"                       => nil,
      "GIT_CONFIG_PARAMETERS"            => nil,
      "GIT_CONFIG_COUNT"                 => nil,
      "GIT_OBJECT_DIRECTORY"             => nil,
      "GIT_DIR"                          => nil,
      "GIT_WORK_TREE"                    => nil,
      "GIT_IMPLICIT_WORK_TREE"           => nil,
      "GIT_GRAFT_FILE"                   => nil,
      "GIT_INDEX_FILE"                   => nil,
      "GIT_NO_REPLACE_OBJECTS"           => nil,
      "GIT_REPLACE_REF_BASE"             => nil,
      "GIT_PREFIX"                       => nil,
      "GIT_SHALLOW_FILE"                 => nil,
      "GIT_COMMON_DIR"                   => nil,
      "GIT_INTERNAL_SUPER_PREFIX"        => nil,
    }

    # Limits each Git call to 30 seconds.
    TIME_LIMIT = 30.seconds

    # *git_command* is the Git program, looked up on `PATH` when it is a bare name.
    # *input* supplies standard input for commands that read paths from it.
    def initialize(@folder_path : String, @list_of_arguments : Array(String), @git_command : String = "git", @time_limit : Time::Span = TIME_LIMIT, *, @input : String? = nil)
    end

    # Runs the command and says how it ended. A missing or stalled Git is an answer too.
    def perform : Answer
      output = IO::Memory.new
      errors = IO::Memory.new
      input = if content = @input
                IO::Memory.new(content)
              else
                Process::Redirect::Close
              end
      process = Process.new(@git_command, @list_of_arguments, env: ENVIRONMENT, chdir: @folder_path, input: input, output: output, error: errors)
      finished = Channel(Process::Status).new(1)
      spawn { finished.send(process.wait) }

      select
      when status = finished.receive
        ending = status.success? ? Ending::Worked : Ending::Failed
        Answer.new(ending, output.to_s, errors.to_s.strip, status.exit_code?)
      when timeout(@time_limit)
        # Git may be gone while a program that it started still holds its output.
        process.terminate(graceful: false) if process.exists?
        Answer.new(Ending::Failed, words: "it did not finish within #{@time_limit.total_seconds.to_u32} s and was ended")
      end
    rescue File::NotFoundError
      Answer.new(Ending::Missing)
    rescue error : File::Error
      Answer.new(Ending::Failed, words: error.message || error.class.name)
    end
  end
end
