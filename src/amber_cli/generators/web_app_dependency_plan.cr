require "../locked_shard"
require "../pinned_releases"

module AmberCLI::Generators
  # Everything `amber new` decides about a web app's dependencies: the
  # `shard.lock` it writes, how Minecart installs, and which commands are left
  # for the person who created the app.
  # :nodoc:
  record WebAppDependencyPlan,
    # The text of the `shard.lock`, or nil on Windows, where Minecart writes it
    # during the first install.
    shard_lock : String?,
    list_of_install_arguments : Array(String),
    should_install_now : Bool,
    list_of_next_commands : Array(String)

  # The one decision about a web app's dependencies.
  # :nodoc:
  struct WebAppDependencyPlan
    # Decides from the chosen *database* (`pg`, `mysql` or `sqlite`), the
    # platform and `--no-deps`. Raises `UnknownDatabaseError` for any other
    # database.
    #
    # The recorded checksums are those of a macOS or Linux checkout. A Windows
    # checkout hashes differently, so there Minecart resolves the pins of
    # `shard.yml` and records its own.
    def self.decide(database : String, is_windows : Bool, should_skip_installation : Bool) : WebAppDependencyPlan
      list_of_locked_shards = AmberCLI.list_of_pinned_releases_for(database).map(&.locked_shard)
      shard_lock = is_windows ? nil : AmberCLI.shard_lock_content(list_of_locked_shards)
      list_of_install_arguments = ["install", is_windows ? "--strict-pinning" : "--frozen"]

      list_of_next_commands = [] of String
      if should_skip_installation
        list_of_next_commands << command_line(list_of_install_arguments)
        list_of_next_commands << "minecart assistant init"
      end
      # Said unless the first install above is that same command.
      if is_windows || !should_skip_installation
        list_of_next_commands << "minecart install --frozen  # For later installs"
      end

      new(shard_lock, list_of_install_arguments, !should_skip_installation, list_of_next_commands)
    end

    # Leaves exactly this plan's `shard.lock` in *project_path*. A lock found
    # there belonged to the `shard.yml` that `amber new` has just replaced, so
    # it is replaced too, or removed when Minecart writes the lock.
    # collar: none, it writes the text the plan already holds and refuses nothing
    def write_shard_lock(project_path : String) : Nil
      lock_path = File.join(project_path, "shard.lock")
      if lock_text = shard_lock
        File.write(lock_path, lock_text)
      else
        File.delete?(lock_path)
      end
    end

    # The commands that open "Run it" in the app's README.
    # collar: none, it chooses between fixed commands and refuses nothing
    def list_of_readme_commands : Array(String)
      should_install_now ? ["minecart install --frozen"] : list_of_next_commands
    end

    # What the app's README says about where its `shard.lock` comes from.
    # collar: none, it chooses between fixed sentences and refuses nothing
    def readme_lock_note : String
      if shard_lock
        "`amber new` writes a `shard.lock` with `sha256-v2:` checksums. Minecart installs\n" \
        "exactly what it records and adds `.claude/` assistant files."
      else
        "Minecart writes `shard.lock` with a `sha256-v2:` checksum for every dependency\n" \
        "during the first install, and adds `.claude/` assistant files."
      end
    end

    # The first install as a person types it.
    def install_command : String
      self.class.command_line(list_of_install_arguments)
    end

    # collar: none, it joins fixed words and refuses nothing
    protected def self.command_line(list_of_arguments : Array(String)) : String
      "minecart #{list_of_arguments.join(' ')}"
    end
  end
end
