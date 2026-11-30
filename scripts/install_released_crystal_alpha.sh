#!/usr/bin/env bash
# Installs the released compiler (crystal-alpha, the agent-crystal formula) from
# pinned sources. The release workflow and the vision gate share this installer:
#   1. Homebrew itself at a pinned Homebrew/brew commit (installed at that commit
#      where the runner has none, as on ubuntu-24.04-arm);
#   2. the crimson-knight/agent-crystal tap at a pinned commit, whose formula must
#      name the expected version;
#   3. agent-crystal poured from its bottle; Homebrew checks the bottle against the
#      sha256 in the formula and refuses a mismatch. --force-bottle makes a missing
#      bottle fail instead of building from source;
#   4. pcre2, only when INSTALL_PCRE2_CONTROL=1, for the vision gate's positive
#      control (-Duse_pcre2). Release builds leave it unset.
#
# usage: install_released_crystal_alpha.sh BREW_COMMIT TAP_COMMIT COMPILER_VERSION EVIDENCE_FILE
set -euo pipefail

brew_commit="$1"
tap_commit="$2"
compiler_version="$3"
evidence_file="$4"
tap=crimson-knight/agent-crystal
formula="$tap/agent-crystal"

for commit in "$brew_commit" "$tap_commit"; do
  if [[ ! "$commit" =~ ^[0-9a-f]{40}$ ]]; then
    echo "not a full 40-hex commit: $commit" >&2
    exit 2
  fi
done

export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 HOMEBREW_NO_ANALYTICS=1 HOMEBREW_NO_ENV_HINTS=1
export HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK=1

if [[ "$(uname -s)" == Darwin ]]; then
  prefix=/opt/homebrew
  repository=/opt/homebrew
else
  prefix=/home/linuxbrew/.linuxbrew
  repository=/home/linuxbrew/.linuxbrew/Homebrew
fi

pin_repository() { # directory url commit
  git -C "$1" fetch --quiet --depth=1 "$2" "$3"
  git -C "$1" checkout --quiet --force --detach FETCH_HEAD
  local head
  head="$(git -C "$1" rev-parse HEAD)"
  if [[ "$head" != "$3" ]]; then
    echo "$1 is at $head, expected $3" >&2
    exit 1
  fi
}

if [[ ! -x "$prefix/bin/brew" ]]; then
  if [[ "$(uname -s)" == Darwin ]]; then
    echo "no Homebrew at $prefix" >&2
    exit 1
  fi
  echo "Installing Homebrew at $brew_commit into $prefix"
  sudo mkdir -p "$prefix"
  sudo chown -R "$(id -u):$(id -g)" /home/linuxbrew
  git init --quiet "$repository"
  mkdir -p "$prefix/bin"
  ln -sfn ../Homebrew/bin/brew "$prefix/bin/brew"
fi
pin_repository "$repository" https://github.com/Homebrew/brew "$brew_commit"
eval "$("$prefix/bin/brew" shellenv)"
brew --version

brew tap "$tap" >/dev/null 2>&1 || brew tap "$tap"
tap_repository="$(brew --repository "$tap")"
pin_repository "$tap_repository" https://github.com/crimson-knight/homebrew-agent-crystal "$tap_commit"
if ! grep -Fq "version \"$compiler_version\"" "$tap_repository/Formula/agent-crystal.rb"; then
  echo "the formula at $tap_commit does not name version $compiler_version" >&2
  grep -n '^  version' "$tap_repository/Formula/agent-crystal.rb" >&2 || true
  exit 1
fi
if brew trust --help >/dev/null 2>&1; then
  brew trust --formula "$formula"
fi

brew install --force-bottle "$formula"
poured="$(brew info --json=v2 "$formula" | ruby -rjson -e 'puts JSON.parse(STDIN.read)["formulae"][0]["installed"][0]["poured_from_bottle"]')"
installed="$(brew list --versions agent-crystal)"
if [[ "$poured" != true ]]; then
  echo "agent-crystal was not poured from its bottle" >&2
  exit 1
fi
if [[ "$installed" != "agent-crystal $compiler_version" ]]; then
  echo "installed: $installed; expected agent-crystal $compiler_version" >&2
  exit 1
fi
if [[ "${INSTALL_PCRE2_CONTROL:-0}" == 1 ]]; then
  brew install --force-bottle pcre2
fi

crystal_version="$(crystal-alpha --version)"
if [[ "$crystal_version" != *"Crystal ${compiler_version%%-*} "* ]]; then
  echo "crystal-alpha --version does not name Crystal ${compiler_version%%-*}: $crystal_version" >&2
  exit 1
fi
keg_binary="$(brew --cellar agent-crystal)/$compiler_version/libexec/agent-crystal-bin"
test -x "$keg_binary"

{
  echo "homebrew_commit=$(git -C "$repository" rev-parse HEAD)"
  echo "homebrew_version=$(brew --version | head -1)"
  echo "tap_commit=$(git -C "$tap_repository" rev-parse HEAD)"
  echo "agent_crystal=$installed poured_from_bottle=$poured"
  echo "bottle_sha256_in_formula:"
  grep -E 'sha256 cellar' "$tap_repository/Formula/agent-crystal.rb"
  echo "crystal_alpha=$(command -v crystal-alpha)"
  echo "crystal_alpha_binary=$keg_binary"
  if command -v sha256sum >/dev/null 2>&1; then
    echo "crystal_alpha_binary_sha256=$(sha256sum "$keg_binary" | cut -d' ' -f1)"
  else
    echo "crystal_alpha_binary_sha256=$(shasum -a 256 "$keg_binary" | cut -d' ' -f1)"
  fi
  echo "crystal_alpha_version=$(echo "$crystal_version" | tr '\n' ' ')"
  echo "installed formulae:"
  brew list --versions
} > "$evidence_file"
cat "$evidence_file"

if [[ -n "${GITHUB_PATH:-}" ]]; then
  echo "$prefix/bin" >> "$GITHUB_PATH"
  echo "$prefix/sbin" >> "$GITHUB_PATH"
fi
