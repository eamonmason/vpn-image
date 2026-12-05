#!/bin/bash
# Truth table for the rebuild decision.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "$0")/lib.sh"
echo "decide-rebuild.sh"

decide() { # event force latest published built_from
  EVENT_NAME="$1" FORCE="$2" LATEST_BASE="$3" PUBLISHED="$4" BUILT_FROM="$5" \
    bash "${REPO_ROOT}/scripts/decide-rebuild.sh" | sed -n 's/^build=//p'
}
assert_eq true  "$(decide push '' ami-new ami-pub ami-new)"               "push always rebuilds, even if up to date"
assert_eq true  "$(decide workflow_dispatch true ami-new ami-pub ami-new)" "forced run rebuilds, even if up to date"
assert_eq false "$(decide workflow_dispatch false ami-new ami-pub ami-new)" "manual run without force skips when up to date"
assert_eq false "$(decide schedule '' ami-new ami-pub ami-new)"           "schedule skips when the published image is built on the newest base"
assert_eq true  "$(decide schedule '' ami-new ami-pub ami-old)"           "schedule rebuilds when a newer base exists"
assert_eq true  "$(decide schedule '' ami-new ami-pub None)"              "schedule rebuilds when the published image has no BaseAmiId tag ('None')"
assert_eq true  "$(decide schedule '' ami-new ami-pub '')"                "schedule rebuilds when the tag lookup returned nothing"
assert_eq true  "$(decide schedule '' ami-new '' '')"                     "schedule rebuilds when nothing is published yet"

out=$(EVENT_NAME=schedule LATEST_BASE=ami-new PUBLISHED=ami-pub BUILT_FROM=ami-new bash "${REPO_ROOT}/scripts/decide-rebuild.sh")
assert_contains "reason=Up to date" "${out}" "prints a human-readable reason"
assert_eq 2 "$(printf '%s\n' "${out}" | wc -l | tr -d ' ')" "prints exactly build= and reason= lines"

EVENT_NAME=schedule bash "${REPO_ROOT}/scripts/decide-rebuild.sh" >/dev/null 2>&1; rc=$?
assert_eq 1 "$([ "${rc}" -ne 0 ] && echo 1 || echo 0)" "missing LATEST_BASE is an error, not a silent 'skip'"

finish
