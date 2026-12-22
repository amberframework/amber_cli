#!/usr/bin/env bash
set -euo pipefail

shard_version="$(awk '/^version:/ { print $2; exit }' shard.yml)"
cli_version="$(sed -n 's/.*VERSION = "\([^"]*\)".*/\1/p' src/amber_cli.cr | head -1)"
test "$shard_version" = "2.0.29"
test "$cli_version" = "$shard_version"

grep -F 'github: amberframework/amber' src/amber_cli/commands/new_command.cr
grep -Fx 'crystal: ">= 1.22.0, < 2.0"' src/amber_cli/templates/app/shard.yml.ecr
grep -F 'commit: #{AmberRelease::COMMIT} # v#{AmberRelease::VERSION}' src/amber_cli/commands/new_command.cr
grep -F 'COMMIT  = "f8f542f406798c284e12acdf111b27d18887844a"' src/amber_cli/amber_release.cr
grep -F 'TREE    = "ff7426cf73dc62d4cdcfd9b5b685b7a12c4c540b"' src/amber_cli/amber_release.cr
grep -F 'CHECKSUM = "sha256-v2:5b5e3a25033e103788ab0fdb2f27704d4221248e705c904597b8d2cd1936c27e"' src/amber_cli/amber_release.cr
grep -F 'template: ecr' src/amber_cli/commands/new_command.cr
grep -F 'model: grant' src/amber_cli/commands/new_command.cr
grep -F 'database: #{database}' src/amber_cli/commands/new_command.cr
grep -F 'github: crimson-knight/grant' src/amber_cli/commands/new_command.cr
grep -F 'github: amberframework/asset_pipeline' src/amber_cli/commands/new_command.cr
grep -F 'commit: #{GrantRelease::COMMIT} # v#{GrantRelease::VERSION}' src/amber_cli/commands/new_command.cr
grep -F 'commit: #{AssetPipelineRelease::COMMIT} # v#{AssetPipelineRelease::VERSION}' src/amber_cli/commands/new_command.cr
grep -F 'COMMIT   = "db6cea351c9b2a7df5821911f035f8bbea3f7ffa"' src/amber_cli/pinned_releases.cr
grep -F 'CHECKSUM = "sha256-v2:1519e2d2032eeb665ae65b8b1dcedf964d8f7fa3f4ce9415dc369981df06b328"' src/amber_cli/pinned_releases.cr
grep -F 'COMMIT   = "40e1f534c3dbc9eb98d4afc86b6e839d5513b8ea"' src/amber_cli/pinned_releases.cr
grep -F 'CHECKSUM = "sha256-v2:981f05dec2fc76ac4c7b7d5270c34d13d2cfbe13d19319c2ed7dbadc5913f16f"' src/amber_cli/pinned_releases.cr
grep -F 'commit: db6cea351c9b2a7df5821911f035f8bbea3f7ffa # v0.32.2' src/amber_cli/templates/app/shard.yml.ecr
grep -F 'github: amberframework/asset_pipeline' src/amber_cli/templates/app/shard.yml.ecr
grep -F 'commit: 40e1f534c3dbc9eb98d4afc86b6e839d5513b8ea # v0.44.2' src/amber_cli/templates/app/shard.yml.ecr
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
# and the install uses reviewed tap commits, so each install guide taps both
# taps, trusts the three formulae, fetches and pins both taps, then installs, in
# that order, with the pin and install steps chained by && so a failed fetch or
# checkout stops the install.
# require_ordered_lines comes from scripts/ordered_lines.sh; run its boundary
# cases first so a broken matcher cannot pass the docs.
"$(dirname "$0")/ordered_lines_test.sh"
. "$(dirname "$0")/ordered_lines.sh"
for doc in README.md docs/guides/ai-assistants.md; do
  require_ordered_lines "$doc" \
    'brew tap crimson-knight/agent-crystal' \
    'brew tap amberframework/amber_cli' \
    'brew trust --formula crimson-knight/agent-crystal/agent-crystal amberframework/amber_cli/minecart amberframework/amber_cli/amber_cli' \
    'git -C "$(brew --repo crimson-knight/agent-crystal)" fetch origin &&' \
    'git -C "$(brew --repo crimson-knight/agent-crystal)" checkout --detach bdd8c299845d12081905f70615ce25641568e656 &&' \
    'git -C "$(brew --repo amberframework/amber_cli)" fetch origin &&' \
    'git -C "$(brew --repo amberframework/amber_cli)" checkout --detach 4ce433bb47c855afa7a660e4e5f48b9ff5b4bc4e &&' \
    'HOMEBREW_NO_AUTO_UPDATE=1 brew install amberframework/amber_cli/amber_cli'
done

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
