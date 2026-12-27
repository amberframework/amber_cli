# frozen_string_literal: true

# CI and Build and Test both cover main. Unknown events and incomplete
# context leave the full suite in Build and Test.
module LinuxSuite
  def self.owner(event, ref, base)
    case event
    when "pull_request"
      return "ci" if base == "main" && ref.to_s.match?(%r{\Arefs/pull/[1-9][0-9]*/merge\z})
    when "push"
      return "ci" if ref == "refs/heads/main" && base.to_s.empty?
    end
    "build"
  end
end

if $PROGRAM_NAME == __FILE__
  puts "owner=#{LinuxSuite.owner(ENV["GITHUB_EVENT_NAME"], ENV["GITHUB_REF"], ENV["GITHUB_BASE_REF"])}"
end
