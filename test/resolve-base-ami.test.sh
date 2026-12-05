#!/bin/bash
# The base AMI must be the newest build on the HIGHEST kernel line, compared
# numerically. A wrong answer here silently moves the image to an older kernel.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "$0")/lib.sh"
echo "resolve-base-ami.sh"

mkdir "${TMP}/bin"
cat > "${TMP}/bin/aws" <<'FAKE'
#!/bin/bash
cat "${FAKE_IMAGES}"
FAKE
chmod +x "${TMP}/bin/aws"

images() { while [ "$#" -gt 1 ]; do printf '%s\t%s\n' "$1" "$2"; shift 2; done; }
resolve() { PATH="${TMP}/bin:${PATH}" FAKE_IMAGES="${TMP}/images" bash "${REPO_ROOT}/scripts/resolve-base-ami.sh" eu-west-1 2>"${TMP}/stderr"; }

images al2023-ami-2023.12.20261204.0-kernel-6.1-arm64 ami-61new \
       al2023-ami-2023.12.20261120.0-kernel-6.1-arm64 ami-61old \
       al2023-ami-2023.12.20261203.0-kernel-6.12-arm64 ami-612 \
       al2023-ami-2023.12.20261120.0-kernel-6.18-arm64 ami-618old \
       al2023-ami-2023.12.20261201.0-kernel-6.18-arm64 ami-618new > "${TMP}/images"
assert_eq ami-618new "$(resolve)" "highest kernel line wins even when an older line has the newest build"
assert_contains "kernel 6.12" "$(cat "${TMP}/stderr")" "summary lists every kernel line on stderr"

images al2023-ami-2023.12.20261204.0-kernel-6.9-arm64 ami-69 \
       al2023-ami-2023.12.20261204.0-kernel-6.12-arm64 ami-612 > "${TMP}/images"
assert_eq ami-612 "$(resolve)" "kernel lines compare numerically (6.12 > 6.9)"

images al2023-ami-2023.9.20260101.0-kernel-6.1-arm64 ami-old \
       al2023-ami-2023.12.20251001.0-kernel-6.1-arm64 ami-new > "${TMP}/images"
assert_eq ami-new "$(resolve)" "builds compare numerically (2023.12 > 2023.9)"

images al2023-ami-2023.12.20261204.0-kernel-6.1-arm64 ami-good \
       al2023-ami-minimal-2023.12.20261204.0-kernel-6.18-arm64 ami-minimal \
       al2023-ami-2023.12.20261204.0-kernel-6.18-arm64-extra ami-junk \
       al2023-ami-2023.12.20261204.0-kernel-6.18-x86_64 ami-x86 > "${TMP}/images"
out=$(resolve)
assert_eq ami-good "${out}" "names that do not match the pattern are ignored"
assert_eq 1 "$(printf '%s\n' "${out}" | wc -l | tr -d ' ')" "stdout is only the AMI id"

: > "${TMP}/images"
out=$(resolve); rc=$?
assert_eq 1 "${rc}" "no AMIs: exits non-zero"
assert_eq "" "${out}" "no AMIs: prints nothing on stdout"
assert_contains "no al2023" "$(cat "${TMP}/stderr")" "no AMIs: says why"

finish
