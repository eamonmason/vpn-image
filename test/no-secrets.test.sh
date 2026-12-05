#!/bin/bash
# The image is keyless by design: keys come from SSM at boot. No WireGuard key may
# ever be committed. A key is 44 base64 characters ending in "=".
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "$0")/lib.sh"
echo "no committed WireGuard keys"

PATTERN='(PrivateKey|PresharedKey)[[:space:]]*=[[:space:]]*[A-Za-z0-9+/]{43}='

# The pattern must really match a key, or this test would pass vacuously.
key=$(python3 -I -c 'import base64,os;print(base64.b64encode(os.urandom(32)).decode())')
printf 'PrivateKey = %s\n' "${key}" > "${TMP}/sample"
if grep -qE "${PATTERN}" "${TMP}/sample"; then ok "pattern detects a real-looking key"; else bad "pattern does not detect a key"; fi

hits=$(grep -rIlE --exclude-dir=.git "${PATTERN}" "${REPO_ROOT}" 2>/dev/null || true)
assert_eq "" "${hits}" "no WireGuard key in the repository"

finish
