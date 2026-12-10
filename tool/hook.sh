#!/usr/bin/env bash
# Runs a local git hook's command with the tools it needs on PATH, however git
# was started: `bash tool/hook.sh <command> [args...]` in .pre-commit-config.yaml.
#
# A terminal has them because a login shell put them on PATH. Git started from
# an editor or git GUI launched from the desktop has whatever the desktop
# session had, so a hook dies with "command not found" and the GUI reports the
# failed commit or push in its own words. Nothing is wrong with the repository.
#
# Prepends rather than appends the mise shims, so a pin in mise.toml beats a
# system copy; other install directories are only used for a tool that is
# otherwise missing, so a PATH that already has it wins.
set -euo pipefail

ensure() {
  tool=$1
  shift
  command -v "$tool" >/dev/null 2>&1 && return 0
  for dir in "$@"; do
    if [ -x "$dir/$tool" ]; then
      PATH="$dir:$PATH"
      return 0
    fi
  done
}

data="${MISE_DATA_DIR:-${XDG_DATA_HOME:-${HOME:-}/.local/share}/mise}"
[ -d "$data/shims" ] && PATH="$data/shims:$PATH"

# Add a line per toolchain this repository's hooks call.
ensure mise "${HOME:-}/.local/bin" /opt/homebrew/bin /usr/local/bin
ensure cargo "${HOME:-}/.cargo/bin"
ensure fvm "${HOME:-}/fvm/bin" "${HOME:-}/.pub-cache/bin" /opt/homebrew/bin /usr/local/bin
ensure node "${HOME:-}/.volta/bin" /opt/homebrew/bin /usr/local/bin
ensure pnpm "${PNPM_HOME:-${HOME:-}/.local/share/pnpm}" "${HOME:-}/.volta/bin" /opt/homebrew/bin
ensure trufflehog "${HOME:-}/.local/bin" /opt/homebrew/bin /usr/local/bin "${HOME:-}/go/bin"
export PATH

# Worktree and submodule commits export these; tools then read the wrong repository.
unset GIT_DIR GIT_INDEX_FILE

command -v "${1:?usage: hook.sh <command> [args...]}" >/dev/null 2>&1 || {
  echo "hook.sh: '$1' is not on PATH. Run \`mise install\`, or see the install hint in README.md." >&2
  exit 127
}
exec "$@"
