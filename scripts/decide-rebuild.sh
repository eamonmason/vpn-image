#!/bin/bash
# Decides whether the WireGuard image must be rebuilt. A pure function of its
# environment, so it can be tested without AWS.
#
#   EVENT_NAME   github.event_name (push, schedule, workflow_dispatch)
#   FORCE        "true" to force a rebuild
#   LATEST_BASE  base AMI chosen by resolve-base-ami.sh (required)
#   PUBLISHED    AMI currently in SSM; may be empty
#   BUILT_FROM   BaseAmiId tag of PUBLISHED; may be empty or "None"
#
# Prints two lines: build=true|false and reason=<text>.
set -euo pipefail

: "${EVENT_NAME:?EVENT_NAME is required}"
: "${LATEST_BASE:?LATEST_BASE is required}"
FORCE="${FORCE:-}"
PUBLISHED="${PUBLISHED:-}"
BUILT_FROM="${BUILT_FROM:-}"

if [ "${EVENT_NAME}" = push ]; then
  build=true; reason="Rebuild: the image definition changed (push to main)."
elif [ "${FORCE}" = true ]; then
  build=true; reason="Rebuild: forced from workflow_dispatch."
elif [ -z "${PUBLISHED}" ]; then
  build=true; reason="Rebuild: no image is published yet."
elif [ "${BUILT_FROM}" = "${LATEST_BASE}" ]; then
  build=false; reason="Up to date: the published image is built on the newest base AMI."
else
  build=true; reason="Rebuild: a newer base AMI or kernel is available (or the published image predates base-AMI tagging)."
fi

echo "build=${build}"
echo "reason=${reason}"
