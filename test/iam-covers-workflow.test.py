"""Drift test: the IAM role must allow what the CI code actually calls.

Catches the class of bug where a workflow gains an `aws ssm get-parameter` call
and the role (deployed separately, by hand) was never updated: the run then fails
with AccessDenied only after the build has already published. Stdlib only.

Scope: calls made by CI itself (the workflow and the scripts it runs on the
runner). Packer's own EC2 permissions and the code that runs ON the image
(render-wg0.sh, test-image.sh) use other credentials and are not checked here.
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
iam = (ROOT / "iam/github-oidc-role.yaml").read_text()

allowed = set(re.findall(r"^\s*-\s*((?:ec2|ssm):[A-Za-z]+)\s*$", iam, re.M))
allowed_regions = set(re.findall(r"^\s*-\s*([a-z]{2}-[a-z]+-\d)\s*$", iam, re.M))
ssm_resource = re.search(r"parameter(/vpn-wireguard/[A-Za-z_]+)", iam)

# `aws ec2 wait <waiter>` is implemented with Describe* calls.
WAITERS = {"image-available": "DescribeImages", "image-exists": "DescribeImages"}

sources = [ROOT / ".github/workflows/packer.yml"] + [
    ROOT / "scripts" / n for n in ("prune-amis.sh", "resolve-base-ami.sh", "decide-rebuild.sh")
]

failures = []
used = {}
for path in sources:
    text = path.read_text()
    for m in re.finditer(r"\baws\s+(ec2|ssm)\s+([a-z][a-z0-9-]*)(?:\s+([a-z][a-z0-9-]*))?", text):
        service, cmd, sub = m.groups()
        if cmd == "wait":
            if sub not in WAITERS:
                failures.append(f"{path.name}: `aws {service} wait {sub}` is not in WAITERS; add its IAM mapping")
                continue
            action = f"{service}:{WAITERS[sub]}"
        else:
            action = f"{service}:" + "".join(w.capitalize() for w in cmd.split("-"))
        used.setdefault(action, path.name)

for action, where in sorted(used.items()):
    if action in allowed:
        print(f"  ok    {action} is allowed (used in {where})")
    else:
        failures.append(f"{where} calls {action} but iam/github-oidc-role.yaml does not allow it")

workflow = (ROOT / ".github/workflows/packer.yml").read_text()
prune = (ROOT / "scripts/prune-amis.sh").read_text()
regions = set(re.findall(r"\b(?:us|eu|ap|ca|sa|me|af)-[a-z]+-\d\b", workflow))
for region in sorted(regions):
    if region in allowed_regions:
        print(f"  ok    region {region} is allowed")
    else:
        failures.append(f"packer.yml uses region {region} but the role's aws:RequestedRegion list does not include it")
if not allowed_regions:
    failures.append("could not read the allowed region list from the IAM template")

# The role can only write/read the one SSM parameter.
names = set(re.findall(r"/vpn-wireguard/([A-Za-z_]+)", workflow + prune))
if ssm_resource is None:
    failures.append("could not find the SSM parameter resource in the IAM template")
else:
    allowed_name = ssm_resource.group(1).rsplit("/", 1)[1]
    for name in sorted(names):
        if name == allowed_name:
            print(f"  ok    SSM parameter {name} is covered by the role's resource")
        else:
            failures.append(f"CI touches SSM parameter {name} but the role only covers {allowed_name}")

print("iam-covers-workflow")
for f in failures:
    print(f"  FAIL  {f}", file=sys.stderr)
sys.exit(1 if failures else 0)
