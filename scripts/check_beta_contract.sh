#!/usr/bin/env bash
set -euo pipefail

shard_version="$(awk '/^version:/ { print $2; exit }' shard.yml)"
cli_version="$(sed -n 's/.*VERSION = "\([^"]*\)".*/\1/p' src/amber_cli.cr | head -1)"
test "$shard_version" = "2.0.33"
test "$cli_version" = "$shard_version"

grep -F 'github: amberframework/amber' src/amber_cli/commands/new_command.cr
grep -Fx 'crystal: ">= 1.22.0, < 2.0"' src/amber_cli/templates/app/shard.yml.ecr
grep -F 'commit: #{AmberRelease::COMMIT} # v#{AmberRelease::VERSION}' src/amber_cli/commands/new_command.cr
grep -F 'COMMIT  = "0ebea9c8314bcfc6a166840e43715888d6c68099"' src/amber_cli/amber_release.cr
grep -F 'TREE    = "4054ca7fc5025fc575a03435f325f1eff6c89110"' src/amber_cli/amber_release.cr
grep -F 'CHECKSUM = "sha256-v2:03479f99679d7ba717e1ddedea386fdc7b82f8fe870c7aec8621b63caed0a4b4"' src/amber_cli/amber_release.cr
grep -F 'template: ecr' src/amber_cli/commands/new_command.cr
grep -F 'model: grant' src/amber_cli/commands/new_command.cr
grep -F 'database: #{database}' src/amber_cli/commands/new_command.cr
grep -F 'github: crimson-knight/grant' src/amber_cli/commands/new_command.cr
grep -F 'github: amberframework/asset_pipeline' src/amber_cli/commands/new_command.cr
grep -F 'commit: #{GrantRelease::COMMIT} # v#{GrantRelease::VERSION}' src/amber_cli/commands/new_command.cr
grep -F 'commit: #{AssetPipelineRelease::COMMIT} # v#{AssetPipelineRelease::VERSION}' src/amber_cli/commands/new_command.cr
grep -F 'COMMIT   = "5e6e3dbd77194c699ac4da30b0fc57a4cb7dba4b"' src/amber_cli/pinned_releases.cr
grep -F 'CHECKSUM = "sha256-v2:785fdd77cc8b05ba3171326f577379a5acaa6c8caf0d41ed0c28faa84918239b"' src/amber_cli/pinned_releases.cr
grep -F 'COMMIT   = "8cf6749bfc6df133d0fcc646a37216141e97906d"' src/amber_cli/pinned_releases.cr
grep -F 'CHECKSUM = "sha256-v2:b1a8a42f52a0c13ab4dc0b2818be37726a70c1273221f900a851e2c0b121ca0a"' src/amber_cli/pinned_releases.cr
grep -F 'commit: <%= AmberCLI::GrantRelease::COMMIT %> # v<%= AmberCLI::GrantRelease::VERSION %>' src/amber_cli/templates/app/shard.yml.ecr
grep -F 'github: amberframework/asset_pipeline' src/amber_cli/templates/app/shard.yml.ecr
grep -F 'commit: <%= AmberCLI::AssetPipelineRelease::COMMIT %> # v<%= AmberCLI::AssetPipelineRelease::VERSION %>' src/amber_cli/templates/app/shard.yml.ecr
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
grep -F 'content_type "#{content_type}"' src/amber_cli/commands/generate.cr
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
grep -F '[string]$FrameworkRepository = "amberframework/amber"' scripts/smoke_generated_web.ps1
grep -F '"    github: $FrameworkRepository"' scripts/smoke_generated_web.ps1
grep -Fx 'require "grant/adapter/sqlite/grant_engine"' src/amber_cli/templates/app/config/database.cr.ecr
test -s src/amber_cli/templates/app/config/assets.cr.ecr
grep -F 'Your new idea' src/amber_cli/commands/new_command.cr
grep -F -- '--amber-accent: #e96918' src/amber_cli/commands/new_command.cr
grep -F 'Your new idea' src/amber_cli/templates/app/src/views/home/index.ecr.ecr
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

if grep -Eir 'crimson-knight/(amber|gemma)' src/amber_cli/templates/app src/amber_cli/commands/new_command.cr; then
  echo "supported web template contains a personal Amber or Gemma dependency" >&2
  exit 1
fi

if find src/amber_cli/templates/app -iname '*slang*' -print | grep -q .; then
  echo "supported web template still contains a Slang template" >&2
  exit 1
fi

echo "Amber CLI beta contract checks passed"
