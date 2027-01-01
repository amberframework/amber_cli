# Holds the shard.lock of a generated web app to the releases `amber new` pins.
# The generated-app smoke tests run it:
#
#   crystal-alpha run scripts/verify_release_lock.cr -- LOCK DATABASE [AMBER_COMMIT AMBER_REPOSITORY AMBER_MANIFEST]
#
# The last three name the Amber under test in place of the pinned release: its
# commit, its repository such as amberframework/amber, and the path of its
# shard.yml. Every release must also come from the repository that
# scripts/pinned_releases.yml names for it.
#
# Accepted: exit 0 and exactly LOCK_OK on stdout.
# Refused:  exit 10 and "LOCK_REFUSED <reason> <shard or ->: <message>" on stderr.
# A wrong call or a file that cannot be read: exit 64 and "LOCK_USAGE: ..." on stderr.
require "yaml"
require "../src/amber_cli/pinned_releases"

# The part of scripts/pinned_releases.yml that names each release's repository.
struct PinnedRepositories
  include YAML::Serializable

  struct Row
    include YAML::Serializable

    getter name : String
    getter repo : String
  end

  getter releases : Array(Row)
end

def refuse_the_call(message : String) : NoReturn
  STDERR.puts "LOCK_USAGE: #{message}"
  exit 64
end

def git_address(repository : String) : String
  "https://github.com/#{repository}.git"
end

unless ARGV.size == 2 || ARGV.size == 5
  refuse_the_call("verify_release_lock LOCK DATABASE [AMBER_COMMIT AMBER_REPOSITORY AMBER_MANIFEST]")
end

begin
  lock = File.read(ARGV[0])
  required = AmberCLI.list_of_pinned_releases_for(ARGV[1]).map(&.for_the_lock)
  pinned_repositories = PinnedRepositories.from_yaml(File.read(File.join(__DIR__, "pinned_releases.yml")))
  expected_sources = pinned_repositories.releases.to_h { |row| {row.name, git_address(row.repo)} }
  if ARGV.size == 5
    selected_amber = AmberCLI::LockDecision::SelectedAmber.new(commit: ARGV[2], manifest: File.read(ARGV[4]))
    expected_sources["amber"] = git_address(ARGV[3])
  end
rescue error : IO::Error | AmberCLI::UnknownDatabaseError
  refuse_the_call(error.message || error.class.name)
end

refusal = AmberCLI::LockDecision.new(
  lock,
  required,
  AmberCLI::LIST_OF_MYSQL_PINNED_RELEASES.map(&.for_the_lock),
  platform: AmberCLI::LockDecision::Platform.of_this_program,
  selected_amber: selected_amber,
  expected_sources: expected_sources,
).perform
if refusal
  STDERR.puts "LOCK_REFUSED #{refusal.reason.to_s.underscore} #{refusal.shard_name || "-"}: #{refusal.message}"
  exit 10
end
puts "LOCK_OK"
