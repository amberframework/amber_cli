#!/usr/bin/env bash
set -euo pipefail

shard_version="$(awk '/^version:/ { print $2; exit }' shard.yml)"
cli_version="$(sed -n 's/.*VERSION = "\([^"]*\)".*/\1/p' src/amber_cli.cr | head -1)"
test "$shard_version" = "2.0.35"
test "$cli_version" = "$shard_version"

grep -F 'github: amberframework/amber' src/amber_cli/commands/new_command.cr
ruby -r ./scripts/pinned_releases -e '
  releases = PinnedReleases.new(Dir.pwd)
  releases.check_published_web_minimum(releases.check_web_compiler)
'
grep -F 'commit: #{AmberRelease::COMMIT} # v#{AmberRelease::VERSION}' src/amber_cli/commands/new_command.cr
grep -F 'COMMIT  = "a946d294d17d771972dc0da7dd67af58824d6748"' src/amber_cli/amber_release.cr
grep -F 'TREE    = "5ceed45ae52bd81743d69ad4f5b91c75af0d83d7"' src/amber_cli/amber_release.cr
grep -F 'CHECKSUM = "sha256-v2:b8b2a313696e8dd1c81262dadac9eee9be600aabcec67a7d7ecc11b376499b03"' src/amber_cli/amber_release.cr
ruby scripts/pinned_releases.rb check
ruby <<'RUBY'
{
  'src/amber_cli/commands/new_command.cr' => 'commit: #{GemmaRelease::COMMIT} # v#{GemmaRelease::VERSION}',
  'src/amber_cli/templates/app/shard.yml.ecr' => 'commit: 2b79e810e86ada133f79cb689a9eac473e130f32 # v0.8.2'
}.each do |path, pin|
  expected = ['gemma:', 'github: crimson-knight/gemma', pin]
  blocks = File.readlines(path).map(&:strip).each_cons(3).select { |lines| lines.first == 'gemma:' }
  abort "#{path}: expected one Gemma dependency with #{pin}" unless blocks == [expected]
end
RUBY
grep -F 'CHECKSUM = "sha256-v2:38926cc074766e5ecfe99e3aa9bf1030c5dc3ef5e3e39ed60d36e95573e2591e"' src/amber_cli/pinned_releases.cr
grep -F 'template: ecr' src/amber_cli/commands/new_command.cr
grep -F 'model: grant' src/amber_cli/commands/new_command.cr
grep -F 'database: #{database}' src/amber_cli/commands/new_command.cr
grep -F 'github: crimson-knight/grant' src/amber_cli/commands/new_command.cr
grep -F 'github: amberframework/asset_pipeline' src/amber_cli/commands/new_command.cr
grep -F 'commit: #{GrantRelease::COMMIT} # v#{GrantRelease::VERSION}' src/amber_cli/commands/new_command.cr
grep -F 'commit: #{AssetPipelineRelease::COMMIT} # v#{AssetPipelineRelease::VERSION}' src/amber_cli/commands/new_command.cr
grep -F 'COMMIT   = "2d187a4f2e6a9daa7664a34aa90c6786dc3f46b2"' src/amber_cli/pinned_releases.cr
grep -F 'CHECKSUM = "sha256-v2:c29116f168a3e5a4efda8b04d4a27988ac8d15a54de0cf37b5d622a33e706284"' src/amber_cli/pinned_releases.cr
grep -F 'COMMIT   = "f585e791b462632c8d71d28c6afc1273b2b0d1ba"' src/amber_cli/pinned_releases.cr
grep -F 'CHECKSUM = "sha256-v2:4eeca3dc5c99a2094f5f33b1d4545c87a847401f0b9994932f03f547d6a876f0"' src/amber_cli/pinned_releases.cr
grep -F 'commit: 2d187a4f2e6a9daa7664a34aa90c6786dc3f46b2 # v0.32.6' src/amber_cli/templates/app/shard.yml.ecr
grep -F 'github: amberframework/asset_pipeline' src/amber_cli/templates/app/shard.yml.ecr
grep -F 'commit: f585e791b462632c8d71d28c6afc1273b2b0d1ba # v0.45.0' src/amber_cli/templates/app/shard.yml.ecr
grep -F 'github: amberframework/amber' src/amber_cli/generators/native_app.cr
grep -F 'commit: #{AmberCLI::AmberRelease::COMMIT} # v#{AmberCLI::AmberRelease::VERSION}' src/amber_cli/generators/native_app.cr
grep -F 'commit: #{AmberCLI::AssetPipelineRelease::COMMIT} # v#{AmberCLI::AssetPipelineRelease::VERSION}' src/amber_cli/generators/native_app.cr
grep -F 'commit: #{AmberCLI::GrantRelease::COMMIT} # v#{AmberCLI::GrantRelease::VERSION}' src/amber_cli/generators/native_app.cr
grep -F '$(SHARDS) install --frozen' src/amber_cli/generators/native_app.cr
grep -F 'GC_ARCHIVE_SHA256="#{AmberCLI::BoehmGcRelease::SHA256}"' src/amber_cli/generators/native_app.cr
if grep -F 'version: ~>' src/amber_cli/generators/native_app.cr; then
  echo "native app template pins a dependency by version range" >&2
  exit 1
fi
if grep -F 'branch:' src/amber_cli/generators/native_app.cr; then
  echo "native app template contains a mutable dependency branch" >&2
  exit 1
fi
if grep -F 'shards install || true' src/amber_cli/generators/native_app.cr; then
  echo "native app setup masks dependency installation failures" >&2
  exit 1
fi
# `amber database` runs on Grant, so the CLI carries no C or OpenSSL database driver.
grep -F 'github: crimson-knight/grant' shard.yml
grep -F 'Grant::Tasks::Database' src/amber_cli/database/run_database_task.cr
for driver in amberframework/micrate will/crystal-pg crystal-lang/crystal-sqlite3 crystal-lang/crystal-mysql; do
  if grep -F "github: $driver" shard.yml; then
    echo "shard.yml still depends on $driver" >&2
    exit 1
  fi
done
grep -F 'info "  2. Bind it in a controller: schema :create, #{class_name}Schema"' src/amber_cli/commands/generate.cr
grep -F 'FORM_CONTENT_TYPES = ["application/x-www-form-urlencoded", "multipart/form-data"]' src/amber_cli/commands/generate.cr
grep -F 'content_type #{accepted_content_types.map(&.inspect).join(", ")}' src/amber_cli/commands/generate.cr
grep -F 'schema :create, #{class_name}Schema' src/amber_cli/commands/generate.cr
grep -F 'schema :update, #{class_name}Schema' src/amber_cli/commands/generate.cr
grep -F 'schema = validated_as(#{class_name}Schema)' src/amber_cli/commands/generate.cr
grep -F 'protected def handle_schema_validation_failure(' src/amber_cli/commands/generate.cr
if grep -F '#   schema = #{class_name}Schema.new(data)' src/amber_cli/commands/generate.cr; then
  echo "schema generator still teaches direct construction as the controller path" >&2
  exit 1
fi

grep -F 'scripts/smoke_generated_web.sh ./amber' .github/workflows/release.yml
test -x scripts/check_generated_app_linkage.sh
grep -F 'scripts/check_generated_app_linkage.sh ./amber' .github/workflows/ci.yml
if grep -R -F 'AMBER_CANDIDATE_FRAMEWORK' .github/workflows; then
  echo "CI workflows must test the published framework emitted by the template" >&2
  exit 1
fi
ruby "$(dirname "$0")/release_lock_check_test.rb"
grep -F '[string]$FrameworkRepository = "amberframework/amber"' scripts/smoke_generated_web.ps1
grep -F '"    github: $FrameworkRepository"' scripts/smoke_generated_web.ps1
grep -Fx 'require "grant/adapter/sqlite/grant_engine"' src/amber_cli/templates/app/config/database.cr.ecr
test -s src/amber_cli/templates/app/config/assets.cr.ecr
grep -F 'Your new idea' src/amber_cli/commands/new_command.cr
grep -F -- '--amber-accent: #e96918' src/amber_cli/commands/new_command.cr
grep -F 'Your new idea' src/amber_cli/templates/app/src/views/home/index.ecr.ecr
for page in src/amber_cli/commands/new_command.cr src/amber_cli/templates/app/src/views/home/index.ecr.ecr; do
  grep -F 'Amber V2 release candidate</span>' "$page"
done
for readme in src/amber_cli/commands/new_command.cr src/amber_cli/templates/app/README.md.ecr; do
  grep -F 'for the Amber V2 release candidate' "$readme"
  grep -F '[Amber V2 guide](https://github.com/amberframework/amber/blob/v2.0.0-rc.1/docs/release-candidate-1/first-app.md)' "$readme"
done
grep -F 'Amber V2 is a release candidate.' README.md
grep -F 'Amber V2 is a release candidate.' .github/SECURITY.md
test -s src/amber_cli/templates/app/app/assets/stylesheets/app.css
test -s src/amber_cli/templates/app/app/assets/javascript/app.js
test -s src/amber_cli/templates/app/app/assets/images/amber-crystal.svg
test -s src/amber_cli/templates/app/app/assets/images/favicon.svg
test ! -e src/amber_cli/templates/app/public/css/app.css
test ! -e src/amber_cli/templates/app/public/js/app.js
grep -F 'url("../images/amber-crystal.svg")' src/amber_cli/templates/app/app/assets/stylesheets/app.css
grep -F 'stylesheet_link_tag("stylesheets/app.css")' src/amber_cli/templates/app/src/views/layouts/application.ecr.ecr
grep -F 'javascript_importmap_tag({"app" => "javascript/app.js"}' src/amber_cli/templates/app/src/views/layouts/application.ecr.ecr
grep -F 'favicon_tag("images/favicon.svg")' src/amber_cli/templates/app/src/views/layouts/application.ecr.ecr
grep -F 'image_tag("images/amber-crystal.svg"' src/amber_cli/templates/app/src/views/home/index.ecr.ecr
grep -F '/public/assets/' src/amber_cli/templates/app/.gitignore.ecr
# Homebrew 7 loads formulae from non-official taps only after they are trusted,
# so each install guide taps both taps, trusts the three formulae, then installs,
# in that order. The formulae pin each release and its checksums.
# require_ordered_lines comes from scripts/ordered_lines.sh; run its boundary
# cases first so a broken matcher cannot pass the docs.
"$(dirname "$0")/ordered_lines_test.sh"
. "$(dirname "$0")/ordered_lines.sh"
for doc in README.md docs/ONBOARDING.md docs/guides/ai-assistants.md; do
  require_ordered_lines "$doc" \
    'brew tap crimson-knight/agent-crystal' \
    'brew tap amberframework/amber_cli' \
    'brew trust --formula crimson-knight/agent-crystal/agent-crystal amberframework/amber_cli/minecart amberframework/amber_cli/amber_cli' \
    'brew install amberframework/amber_cli/amber_cli'
done

"$(dirname "$0")/installed_versions_test.sh"
# fixed_tap_revisions.rb keeps fixed tap commits out of the guides.
ruby "$(dirname "$0")/fixed_tap_revisions_test.rb"
ruby "$(dirname "$0")/fixed_tap_revisions.rb" README.md docs/ONBOARDING.md docs/guides/*.md

files=(
  README.md
  RELEASE_NOTES_V2.0.3.md
  RELEASE_NOTES_V2.0.4.md
  RELEASE_NOTES_V2.0.6.md
  RELEASE_SETUP.md
  .github/ISSUE_TEMPLATE/release-checklist.md
  docs/*.md
)

if grep -Ein 'amberframework/amber-cli|brew install amber-cli|brew install amber_cli|docs\.amberframework\.org' "${files[@]}" src/amber_cli/*.cr src/amber_cli/commands/*.cr; then
  echo "Amber CLI docs contain an untrusted or incomplete Homebrew install path" >&2
  exit 1
fi

if grep -Eir 'crimson-knight/amber' src/amber_cli/templates/app src/amber_cli/commands/new_command.cr; then
  echo "supported web template contains a personal Amber dependency" >&2
  exit 1
fi

if find src/amber_cli/templates/app -iname '*slang*' -print | grep -q .; then
  echo "supported web template still contains a Slang template" >&2
  exit 1
fi

echo "Amber CLI release candidate contract checks passed"
