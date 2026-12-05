"""Supply-chain hygiene: nothing in CI may follow a moving ref.

A workflow action on `@main`, or a Packer plugin with no upper bound, lets an
upstream change break (or compromise) the pipeline with no change in this repo.
Dependabot keeps pinned action versions current. Stdlib only.
"""
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
# First-party reusable workflows (the owner's own repos) may follow a branch on
# purpose, e.g. a shared Dependabot auto-merge workflow. Third parties may not.
FIRST_PARTY = ("eamonmason/",)
failures = []
print("pinning")

for wf in sorted((ROOT / ".github/workflows").glob("*.y*ml")):
    text = wf.read_text()
    for m in re.finditer(r"^\s*-?\s*uses:\s*(\S+)", text, re.M):
        ref = m.group(1)
        if ref.startswith("./"):
            continue
        if ref.startswith(FIRST_PARTY):
            print(f"  ok    {wf.name}: {ref} (first-party, not pinned by policy)")
            continue
        if "@" not in ref:
            failures.append(f"{wf.name}: `{ref}` has no version")
        elif ref.rsplit("@", 1)[1] in ("main", "master", "HEAD", "latest"):
            failures.append(f"{wf.name}: `{ref}` follows a moving ref; pin a version tag")
        else:
            print(f"  ok    {wf.name}: {ref}")
    for m in re.finditer(r"\S+:latest\b", text):
        failures.append(f"{wf.name}: `{m.group(0)}` uses the latest tag; pin a version")

for hcl in sorted(ROOT.glob("*.pkr.hcl")):
    text = hcl.read_text()
    for m in re.finditer(r'version\s*=\s*"([^"]+)"\s*\n\s*source\s*=\s*"([^"]+)"', text):
        constraint, source = m.groups()
        if "~>" in constraint or "<" in constraint or re.fullmatch(r"=?\s*\d[\d.]*", constraint):
            print(f"  ok    {hcl.name}: plugin {source} {constraint}")
        else:
            failures.append(f"{hcl.name}: plugin {source} constraint '{constraint}' has no upper bound")

for f in failures:
    print(f"  FAIL  {f}", file=sys.stderr)
sys.exit(1 if failures else 0)
