#!/usr/bin/env bash
set -euo pipefail

shard_version="$(awk '/^version:/ { print $2; exit }' shard.yml)"
cli_version="$(sed -n 's/.*VERSION = "\([^"]*\)".*/\1/p' src/amber_cli.cr | head -1)"
test "$shard_version" = "2.0.26"
test "$cli_version" = "$shard_version"

grep -F 'github: amberframework/amber' src/amber_cli/commands/new_command.cr
grep -F 'commit: #{AmberRelease::COMMIT} # v#{AmberRelease::VERSION}' src/amber_cli/commands/new_command.cr
grep -F 'COMMIT  = "19ee27724652306fc28453f621a4110aaa3c56d1"' src/amber_cli/amber_release.cr
grep -F 'TREE    = "5692dd937e4f7fd0906fae08ab22f8b8af40cc1a"' src/amber_cli/amber_release.cr
grep -F 'CHECKSUM = "sha256-v2:953a523467bd9427ef1cb2545c6d2cc60b2cb5ddb6e12cf8ea4585af7f3203d2"' src/amber_cli/amber_release.cr
grep -F 'template: ecr' src/amber_cli/commands/new_command.cr
grep -F 'model: grant' src/amber_cli/commands/new_command.cr
grep -F 'database: #{database}' src/amber_cli/commands/new_command.cr
grep -F 'github: crimson-knight/grant' src/amber_cli/commands/new_command.cr
grep -F 'github: amberframework/asset_pipeline' src/amber_cli/commands/new_command.cr
grep -F 'commit: #{GrantRelease::COMMIT} # v#{GrantRelease::VERSION}' src/amber_cli/commands/new_command.cr
grep -F 'commit: #{AssetPipelineRelease::COMMIT} # v#{AssetPipelineRelease::VERSION}' src/amber_cli/commands/new_command.cr
grep -F 'COMMIT   = "4f8363ecfa22504dafa618554ec7b0a61ce9a5a3"' src/amber_cli/pinned_releases.cr
grep -F 'CHECKSUM = "sha256-v2:a9d45eef6d4aafbf99e075334a7f1bcc2bb8deebf3931ed1ff1b9c8e98e8ef22"' src/amber_cli/pinned_releases.cr
grep -F 'COMMIT   = "86e3170302421fbb0d9f91a0f570f6940079cb49"' src/amber_cli/pinned_releases.cr
grep -F 'CHECKSUM = "sha256-v2:ac675c569ebb84bb87bcd96d473a7c76b476feca9a1c5351c3e31a02d5b2d6d1"' src/amber_cli/pinned_releases.cr
grep -F 'commit: 4f8363ecfa22504dafa618554ec7b0a61ce9a5a3 # v0.31.2' src/amber_cli/templates/app/shard.yml.ecr
grep -F 'github: amberframework/asset_pipeline' src/amber_cli/templates/app/shard.yml.ecr
grep -F 'commit: 86e3170302421fbb0d9f91a0f570f6940079cb49 # v0.42.1' src/amber_cli/templates/app/shard.yml.ecr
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
test -s src/amber_cli/templates/app/config/database.cr.ecr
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
require_ordered_lines() {
  local doc="$1"
  shift
  local missing
  # Compares each line with its leading indentation removed, so a continued
  # command inside a code block still counts as one whole line.
  missing="$(printf '%s\n' "$@" | awk '
    NR == FNR { wanted[++count] = $0; next }
    { line = $0; sub(/^[ \t]+/, "", line); if (found < count && line == wanted[found + 1]) found++ }
    END { if (found < count) print wanted[found + 1] }' - "$doc")"
  if [ -n "$missing" ]; then
    echo "$doc is missing this Homebrew install line, or has it out of order: $missing" >&2
    exit 1
  fi
}
for doc in README.md docs/guides/ai-assistants.md; do
  require_ordered_lines "$doc" \
    'brew tap crimson-knight/agent-crystal' \
    'brew tap amberframework/amber_cli' \
    'brew trust --formula crimson-knight/agent-crystal/agent-crystal amberframework/amber_cli/minecart amberframework/amber_cli/amber_cli' \
    'git -C "$(brew --repo crimson-knight/agent-crystal)" fetch origin &&' \
    'git -C "$(brew --repo crimson-knight/agent-crystal)" checkout --detach 0f9253ae5b38c046ae06eebb09461812cb59d69a &&' \
    'git -C "$(brew --repo amberframework/amber_cli)" fetch origin &&' \
    'git -C "$(brew --repo amberframework/amber_cli)" checkout --detach 3514efee814ac622976c8e722f364cc6566f9760 &&' \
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
