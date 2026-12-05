#!/bin/bash
# Prints the ID of the AMI the image should be built on: the newest Amazon Linux
# 2023 arm64 AMI on the HIGHEST kernel line (6.1 < 6.12 < 6.18, compared
# numerically), and the latest build within that line.
#
# Why not "most recent by creation date": AL2023 publishes several kernel lines
# side by side, and an older line's patch release can be created after a newer
# line's, which would move the image to an OLDER kernel.
#
# The CI check job runs this once and passes the result to Packer, so the AMI that
# is built is exactly the one that was checked. For a local build:
#   packer build -var source_ami="$(bash scripts/resolve-base-ami.sh eu-west-1)" .
#
# Stdout is only the AMI ID; a per-kernel-line summary goes to stderr.
set -euo pipefail

region="${1:?usage: resolve-base-ami.sh <region>}"

aws ec2 describe-images --owners amazon --region "${region}" \
  --filters 'Name=name,Values=al2023-ami-2023*-kernel-*-arm64' \
            'Name=architecture,Values=arm64' \
            'Name=root-device-type,Values=ebs' \
            'Name=virtualization-type,Values=hvm' \
  --query 'Images[].[Name,ImageId]' --output text |
python3 -c '
import re, sys
# e.g. al2023-ami-2023.12.20261204.0-kernel-6.1-arm64
pat = re.compile(r"^al2023-ami-(\d+(?:\.\d+)*)-kernel-(\d+)\.(\d+)-arm64$")
best = {}
for line in sys.stdin:
    parts = line.split()
    if len(parts) != 2:
        continue
    name, ami = parts
    m = pat.match(name)
    if not m:
        continue
    build = tuple(int(x) for x in m.group(1).split("."))
    kernel = (int(m.group(2)), int(m.group(3)))
    if kernel not in best or build > best[kernel][0]:
        best[kernel] = (build, name, ami)
if not best:
    sys.exit("resolve-base-ami: no al2023-ami-2023*-kernel-<major>.<minor>-arm64 AMIs found")
for k in sorted(best):
    print("kernel %d.%d: latest %s (%s)" % (k + (best[k][1], best[k][2])), file=sys.stderr)
print(best[max(best)][2])
'
