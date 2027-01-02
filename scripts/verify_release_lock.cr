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
# The first form below prints the commit the accepted lock records for SHARD.
# The second prints the commit of a chosen Gemma. Its entry needs the right
# form and every other release is still held to its pin.
#
#   crystal-alpha run scripts/verify_release_lock.cr -- commit-of SHARD LOCK DATABASE
#   crystal-alpha run scripts/verify_release_lock.cr -- commit-of-chosen-gemma LOCK DATABASE
#
# Accepted: exit 0 and exactly LOCK_OK, or the commit, on stdout.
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

chosen_gemma = ARGV.size == 3 && ARGV[0] == "commit-of-chosen-gemma"
if chosen_gemma
  ARGV.shift
  shard_name = "gemma"
elsif ARGV.size == 4 && ARGV[0] == "commit-of"
  ARGV.shift
  shard_name = ARGV.shift
elsif ARGV.size != 2 && ARGV.size != 5
  refuse_the_call("verify_release_lock [commit-of SHARD | commit-of-chosen-gemma] LOCK DATABASE, or LOCK DATABASE AMBER_COMMIT AMBER_REPOSITORY AMBER_MANIFEST")
end

begin
  lock = File.read(ARGV[0])
  required = AmberCLI.list_of_pinned_releases_for(ARGV[1]).map(&.for_the_lock)
  required.reject! { |release| release.shard_name == "gemma" } if chosen_gemma
  pinned_repositories = PinnedRepositories.from_yaml(File.read(File.join(__DIR__, "pinned_releases.yml")))
  expected_sources = pinned_repositories.releases.to_h { |row| {row.name, git_address(row.repo)} }
  if ARGV.size == 5
    selected_amber = AmberCLI::LockDecision::SelectedAmber.new(commit: ARGV[2], manifest: File.read(ARGV[4]))
    expected_sources["amber"] = git_address(ARGV[3])
  end
rescue error : IO::Error | AmberCLI::UnknownDatabaseError
  refuse_the_call(error.message || error.class.name)
end

decision = AmberCLI::LockDecision.new(
  lock,
  required,
  AmberCLI::LIST_OF_MYSQL_PINNED_RELEASES.map(&.for_the_lock),
  platform: AmberCLI::LockDecision::Platform.of_this_program,
  selected_amber: selected_amber,
  expected_sources: expected_sources,
)
if refusal = decision.perform
  STDERR.puts "LOCK_REFUSED #{refusal.reason.to_s.underscore} #{refusal.shard_name || "-"}: #{refusal.message}"
  exit 10
end
unless shard_name
  puts "LOCK_OK"
  exit
end
commit = decision.recorded_commit(shard_name)
unless commit
  STDERR.puts "LOCK_REFUSED no_commit #{shard_name}: shard.lock records no commit for #{shard_name}"
  exit 10
end
puts commit
