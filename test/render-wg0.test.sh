#!/bin/bash
# Runs the real render-wg0.sh and wg0.conf.template against a stand-in for the aws
# CLI and a stub wg-quick, so a broken template or renderer is caught on the pull
# request instead of during a six-minute AMI build.
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "$0")/lib.sh"
echo "render-wg0.sh"

mkdir "${TMP}/bin"
# Same stand-in the image's compatibility gate uses (scripts/test-image.sh).
cat > "${TMP}/bin/aws" <<'FAKE'
#!/bin/bash
name=""
while [ $# -gt 0 ]; do
  if [ "$1" = "--name" ]; then name="$2"; fi
  shift
done
case "${name}" in
  */SERVER_PRIVATE_KEY) printf '%s\n' "${TEST_SERVER_KEY}" ;;
  */CLIENT_PEERS)       printf '%s\n' "${TEST_CLIENT_PEERS}" ;;
  */MTU)                if [ -n "${TEST_MTU:-}" ]; then printf '%s\n' "${TEST_MTU}"; else exit 254; fi ;;
  *) echo "unexpected parameter: ${name}" >&2; exit 253 ;;
esac
FAKE
cat > "${TMP}/bin/wg-quick" <<'STUB'
#!/bin/bash
[ "$1" = strip ] && exit 0
exit 1
STUB
chmod +x "${TMP}/bin/aws" "${TMP}/bin/wg-quick"

CONF="${TMP}/wg0.conf"
# Point the script at the repo template and a temp output file, nothing else.
sed -e "s#^TEMPLATE=.*#TEMPLATE=\"${REPO_ROOT}/scripts/wg0.conf.template\"#" \
    -e "s#^CONF=.*#CONF=\"${CONF}\"#" "${REPO_ROOT}/scripts/render-wg0.sh" > "${TMP}/render.sh"

render() { PATH="${TMP}/bin:${PATH}" TEST_SERVER_KEY="$1" TEST_CLIENT_PEERS="$2" TEST_MTU="${3:-}" bash "${TMP}/render.sh" 2>&1; }
mode() { python3 -I -c 'import os,sys;print(oct(os.stat(sys.argv[1]).st_mode & 0o777)[2:])' "$1"; }

PEERS="PEERONEpub=,10.0.0.2/32
  PEERTWOpub= , 10.0.0.3/32

"
out=$(render "SERVERKEYabc=" "${PEERS}"); rc=$?
conf=$(cat "${CONF}" 2>/dev/null)
assert_eq 0 "${rc}" "renders successfully"
assert_contains "PrivateKey = SERVERKEYabc=" "${conf}" "server key is rendered"
assert_contains "MTU = 1420" "${conf}" "MTU falls back to 1420 when the parameter is unset"
assert_contains "PublicKey = PEERONEpub=" "${conf}" "first peer is rendered"
assert_contains "AllowedIPs = 10.0.0.3/32" "${conf}" "second peer is rendered, whitespace stripped"
assert_eq 2 "$(grep -c '^\[Peer\]' "${CONF}")" "blank peer lines produce no extra [Peer] sections"
assert_not_contains "__" "${conf}" "no unreplaced placeholders"
assert_contains "[Interface]" "${conf}" "keeps the interface section from the template"
assert_contains "nft add table inet wireguard" "${conf}" "keeps the PostUp nftables rules from the template"
assert_eq 600 "$(mode "${CONF}")" "config is mode 600"
assert_contains "Rendered" "${out}" "reports success"

render "SERVERKEYabc=" "PEERONEpub=,10.0.0.2/32" 1380 >/dev/null
assert_contains "MTU = 1380" "$(cat "${CONF}")" "an MTU parameter overrides the default"

finish
