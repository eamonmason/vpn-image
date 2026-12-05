#!/bin/bash
# Tiny assertion helpers for test/*.test.sh. Works on bash 3.2 (macOS) and Linux.
# shellcheck disable=SC2034  # variables are used by the sourcing test
REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
FAILURES=0
TMP=$(mktemp -d)
trap 'rm -rf "${TMP}"' EXIT

ok()  { echo "  ok    $*"; }
bad() { echo "  FAIL  $*" >&2; FAILURES=$((FAILURES + 1)); }

assert_eq() { # expected actual description
  if [ "$1" = "$2" ]; then ok "$3"; else bad "$3 (expected '$1', got '$2')"; fi
}
assert_contains() { # needle haystack description
  case "$2" in *"$1"*) ok "$3" ;; *) bad "$3 (no '$1' in: $2)" ;; esac
}
assert_not_contains() { # needle haystack description
  case "$2" in *"$1"*) bad "$3 ('$1' unexpectedly in: $2)" ;; *) ok "$3" ;; esac
}
finish() {
  if [ "${FAILURES}" -gt 0 ]; then
    echo "${FAILURES} failure(s)" >&2
    exit 1
  fi
}
