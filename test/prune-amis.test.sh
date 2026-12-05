#!/bin/bash
# prune-amis.sh deletes AMIs and snapshots, so these tests cover what it must
# never do (delete the AMI SSM points at, delete in a region it cannot verify)
# as well as what it must do.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "$0")/lib.sh"
echo "prune-amis.sh"

FIX="${TMP}/fix"; LOG="${TMP}/calls.log"
mkdir -p "${TMP}/bin" "${FIX}"
cat > "${TMP}/bin/aws" <<'FAKE'
#!/bin/bash
# Fake aws: serves fixtures from $FIX and records every mutating call in $LOG.
region=""; image=""; snap=""
args=("$@")
for ((i = 0; i < ${#args[@]}; i++)); do
  case "${args[$i]}" in
    --region) region="${args[$((i + 1))]}" ;;
    --image-id) image="${args[$((i + 1))]}" ;;
    --snapshot-id) snap="${args[$((i + 1))]}" ;;
  esac
done
case "$1 $2" in
  "ssm get-parameter")     f="${FIX}/ssm_${region}"; [ -f "${f}" ] || exit 254; cat "${f}" ;;
  "ec2 describe-images")   cat "${FIX}/images_${region}" ;;
  "ec2 deregister-image")  echo "deregister ${region} ${image}" >> "${LOG}" ;;
  "ec2 delete-snapshot")   echo "delete-snapshot ${region} ${snap}" >> "${LOG}" ;;
  *) echo "unexpected: $*" >> "${LOG}.unexpected"; exit 99 ;;
esac
FAKE
chmod +x "${TMP}/bin/aws"

reset() { rm -rf "${FIX}" "${LOG}" "${LOG}.unexpected"; mkdir -p "${FIX}"; : > "${LOG}"; }
row() { printf '%s\t%s\t%s\n' "$1" "$2" "$3"; }
prune() { PATH="${TMP}/bin:${PATH}" FIX="${FIX}" LOG="${LOG}" bash "${REPO_ROOT}/scripts/prune-amis.sh" "$@" 2>&1; }
calls() { cat "${LOG}"; }

# Four AMIs, deliberately out of order. 'a' is a 2023 image copied in 2026.
standard_images() {
  { row wireguard-server-2026-09-28-1139 ami-c snap-c
    row wireguard-server-2023-11-21-1150 ami-a snap-a
    row wireguard-server-2026-12-05-2105 ami-d snap-d
    row wireguard-server-2026-04-20-2006 ami-b snap-b; } > "${FIX}/images_r1"
}

reset; standard_images; echo ami-d > "${FIX}/ssm_r1"
KEEP_AMIS=2 prune r1 >/dev/null; rc=$?
assert_eq 0 "${rc}" "keeps the newest two: exits 0"
assert_eq "deregister r1 ami-a
delete-snapshot r1 snap-a
deregister r1 ami-b
delete-snapshot r1 snap-b" "$(calls)" "removes exactly the two oldest by NAME (the 2023 image is oldest), AMI before snapshot"

reset; standard_images; echo ami-a > "${FIX}/ssm_r1"
KEEP_AMIS=2 prune r1 >/dev/null
assert_not_contains "ami-a" "$(calls)" "never removes the AMI SSM points at, even when it is the oldest"
assert_contains "deregister r1 ami-b" "$(calls)" "still removes the other old AMI"

reset; standard_images; echo ami-d > "${FIX}/ssm_r1"
KEEP_AMIS=3 prune r1 >/dev/null
assert_eq "deregister r1 ami-a
delete-snapshot r1 snap-a" "$(calls)" "KEEP_AMIS=3 removes only one"

reset; standard_images; echo ami-d > "${FIX}/ssm_r1"
KEEP_AMIS=10 prune r1 >/dev/null
assert_eq "" "$(calls)" "fewer images than KEEP_AMIS: removes nothing"

reset; row wireguard-server-2026-01-01-0000 ami-x None > "${FIX}/images_r1"
row wireguard-server-2026-02-01-0000 ami-y snap-y >> "${FIX}/images_r1"
echo ami-y > "${FIX}/ssm_r1"
KEEP_AMIS=1 prune r1 >/dev/null
assert_eq "deregister r1 ami-x" "$(calls)" "an AMI with no snapshot is deregistered without a snapshot delete"

reset; standard_images; echo ami-d > "${FIX}/ssm_r1"
out=$(KEEP_AMIS=2 DRY_RUN=1 prune r1)
assert_eq "" "$(calls)" "DRY_RUN=1 makes no mutating call"
assert_contains "would remove ami-a" "${out}" "DRY_RUN=1 says what it would remove"

# r2 has no readable SSM value: it must be skipped, and must not stop r1.
reset; standard_images; echo ami-d > "${FIX}/ssm_r1"
cp "${FIX}/images_r1" "${FIX}/images_r2"
out=$(KEEP_AMIS=2 prune r2 r1); rc=$?
assert_eq 1 "$([ "${rc}" -ne 0 ] && echo 1 || echo 0)" "an unreadable SSM value makes the run fail"
assert_not_contains " r2 " "$(calls)" "nothing is removed in a region whose SSM value cannot be read"
assert_contains "deregister r1 ami-a" "$(calls)" "other regions are still pruned"
assert_contains "r2: cannot read the SSM value" "${out}" "says which region was skipped"

reset; standard_images; : > "${FIX}/ssm_r1"
KEEP_AMIS=2 prune r1 >/dev/null; rc=$?
assert_eq 1 "$([ "${rc}" -ne 0 ] && echo 1 || echo 0)" "an EMPTY SSM value is treated as unreadable"
assert_eq "" "$(calls)" "an empty SSM value removes nothing"

reset; standard_images; echo ami-d > "${FIX}/ssm_r1"
KEEP_AMIS=0 prune r1 >/dev/null; rc=$?
assert_eq 2 "${rc}" "KEEP_AMIS=0 is rejected"
KEEP_AMIS=abc prune r1 >/dev/null; rc=$?
assert_eq 2 "${rc}" "a non-numeric KEEP_AMIS is rejected"
PATH="${TMP}/bin:${PATH}" bash "${REPO_ROOT}/scripts/prune-amis.sh" >/dev/null 2>&1; rc=$?
assert_eq 2 "${rc}" "no regions given is rejected"
assert_eq "" "$(calls)" "rejected runs make no calls"
assert_eq "no" "$([ -e "${LOG}.unexpected" ] && echo yes || echo no)" "no unexpected aws calls were made"

finish
