#!/bin/bash
# Removes old wireguard-server-* AMIs and their snapshots, keeping the newest
# KEEP_AMIS per region. It never removes the AMI that SSM
# /vpn-wireguard/WIREGUARD_IMAGE points at, and it refuses to touch a region whose
# SSM value it cannot read.
#
#   KEEP_AMIS=2 DRY_RUN=1 bash scripts/prune-amis.sh eu-west-1 us-east-1 ...
#
# Names are wireguard-server-YYYY-MM-DD-HHMM, so a plain sort is chronological.
# CreationDate is not used: for a copied AMI it is the copy date, which would make
# a 2023 image copied in 2026 look new.
#
# Portable on purpose (no mapfile, no `head -n -N`): CI runs it on Linux, the
# tests also run on macOS.
set -euo pipefail

KEEP_AMIS="${KEEP_AMIS:-2}"
DRY_RUN="${DRY_RUN:-0}"

if [ "$#" -lt 1 ]; then
  echo "usage: prune-amis.sh <region>..." >&2
  exit 2
fi
case "${KEEP_AMIS}" in
  ''|*[!0-9]*) echo "KEEP_AMIS must be a whole number, got '${KEEP_AMIS}'" >&2; exit 2 ;;
esac
if [ "${KEEP_AMIS}" -lt 1 ]; then
  echo "KEEP_AMIS must be at least 1" >&2
  exit 2
fi

prune_region() {
  local region=$1 current candidates name ami snap

  if ! current=$(aws ssm get-parameter --name /vpn-wireguard/WIREGUARD_IMAGE \
        --region "${region}" --query Parameter.Value --output text) || [ -z "${current}" ]; then
    echo "${region}: cannot read the SSM value, refusing to prune this region" >&2
    return 1
  fi

  candidates=$(aws ec2 describe-images --owners self --region "${region}" \
      --filters 'Name=name,Values=wireguard-server-*' \
      --query 'Images[].[Name,ImageId,BlockDeviceMappings[0].Ebs.SnapshotId]' \
      --output text |
    LC_ALL=C sort |
    awk -v keep="${KEEP_AMIS}" '{ a[NR] = $0 } END { for (i = 1; i <= NR - keep; i++) print a[i] }')

  while read -r name ami snap; do
    [ -n "${ami}" ] || continue
    if [ "${ami}" = "${current}" ]; then
      echo "${region}: keeping ${ami} (${name}), it is the SSM value"
      continue
    fi
    if [ "${DRY_RUN}" = 1 ]; then
      echo "${region}: would remove ${ami} (${name}) and ${snap}"
      continue
    fi
    echo "${region}: removing ${ami} (${name}) and ${snap}"
    aws ec2 deregister-image --image-id "${ami}" --region "${region}"
    if [ -n "${snap}" ] && [ "${snap}" != None ]; then
      aws ec2 delete-snapshot --snapshot-id "${snap}" --region "${region}"
    fi
  done <<<"${candidates}"
}

failed=0
for region in "$@"; do
  prune_region "${region}" || failed=1
done
exit "${failed}"
