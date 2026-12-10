#!/usr/bin/env bash
# The one definition of green, run by CI and by hand: `bash tool/check.sh`.
# `bash tool/check.sh test` runs only the tests (the pre-push hook).
#
# Locally the SDK is fvm's (pinned in .fvmrc). CI installs that same version
# and has no fvm, so there it is the `flutter` and `dart` on PATH.
set -euo pipefail
cd "$(dirname "$0")/.."
root="$PWD"

if [ -n "${CI:-}" ]; then
  flutter=(flutter)
  dart=(dart)
else
  flutter=(bash "$root/tool/hook.sh" fvm flutter)
  dart=(bash "$root/tool/hook.sh" fvm dart)
fi

# The example is not a sample: its tests are the only end-to-end run of the
# editor, so they run with the package's on every check.
tests() {
  "${flutter[@]}" test
  (cd example && "${flutter[@]}" test)
}

if [ "${1:-}" = test ]; then tests; exit; fi

"${flutter[@]}" pub get
(cd example && "${flutter[@]}" pub get)
"${dart[@]}" format --output=none --set-exit-if-changed lib test benchmark example
"${dart[@]}" analyze --fatal-infos lib test benchmark example
tests
