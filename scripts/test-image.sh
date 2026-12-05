#!/bin/bash
# Compatibility gate for the WireGuard AMI. Packer runs this as root on the build
# instance BEFORE the AMI is created, so a non-zero exit fails the build: no AMI
# is created, nothing is copied to other regions and SSM keeps pointing at the
# last good image.
#
#   test-image.sh pre-reboot    right after install-wireguard.sh
#   test-image.sh post-reboot   after a reboot (the image must survive a boot)
#
# It exercises the real render-wg0.sh and wg0.conf.template with throwaway keys
# and a stand-in for the aws CLI, so no real secret is read and nothing from the
# test is left behind in the image.
set -euo pipefail

phase="${1:?usage: test-image.sh pre-reboot|post-reboot}"
WORK=""

pass() { echo "ok    [${phase}] $*"; }
warn() { echo "WARN  [${phase}] $*" >&2; }
fail() { echo "FAIL  [${phase}] $*" >&2; exit 1; }

cleanup() {
  wg-quick down wg0 >/dev/null 2>&1 || true
  rm -f /etc/wireguard/wg0.conf
  if [ -n "${WORK}" ]; then rm -rf "${WORK}"; fi
}
trap cleanup EXIT

static_checks() {
  local bin cc
  for bin in wg wg-quick nft aws ip ss; do
    command -v "${bin}" >/dev/null || fail "${bin} is missing (render-wg0.sh / wg-quick need it)"
  done
  pass "$(wg --version | head -1); $(nft --version); kernel $(uname -r)"
  rpm -q wireguard-tools nftables | sed 's/^/        /'

  [ -x /opt/wireguard/render-wg0.sh ] || fail "/opt/wireguard/render-wg0.sh missing or not executable"
  [ -f /opt/wireguard/wg0.conf.template ] || fail "/opt/wireguard/wg0.conf.template missing"

  modprobe wireguard || fail "the wireguard kernel module does not load on kernel $(uname -r)"
  grep -q '^wireguard' <<<"$(lsmod)" || fail "wireguard module is not loaded after modprobe"

  if systemctl is-enabled --quiet wg-quick@wg0 2>/dev/null; then
    fail "wg-quick@wg0 is enabled; it must only start after user-data renders the config"
  fi
  [ ! -e /etc/wireguard/wg0.conf ] || fail "a wg0.conf is baked into the image"

  [ "$(sysctl -n net.ipv4.ip_forward)" = 1 ] || fail "net.ipv4.ip_forward is not 1"
  [ "$(sysctl -n net.ipv6.conf.all.forwarding)" = 1 ] || fail "net.ipv6.conf.all.forwarding is not 1"

  # BBR is a performance preference, not a correctness requirement: warn only.
  cc=$(sysctl -n net.ipv4.tcp_congestion_control)
  if [ "${cc}" = bbr ]; then pass "tcp congestion control is bbr"; else warn "tcp congestion control is '${cc}', not bbr"; fi
  pass "static checks"
}

functional_test() {
  local conf=/etc/wireguard/wg0.conf server_key peer_pub nft_rules needle
  WORK=$(mktemp -d)
  mkdir "${WORK}/bin"
  server_key=$(wg genkey)
  peer_pub=$(wg genkey | wg pubkey)

  # Stand-in for `aws ssm get-parameter --name /vpn-wireguard/<NAME> ...`.
  cat > "${WORK}/bin/aws" <<'SHIM'
#!/bin/bash
name=""
while [ $# -gt 0 ]; do
  if [ "$1" = "--name" ]; then name="$2"; fi
  shift
done
case "${name}" in
  */SERVER_PRIVATE_KEY) printf '%s\n' "${TEST_SERVER_KEY}" ;;
  */CLIENT_PEERS)       printf '%s\n' "${TEST_CLIENT_PEERS}" ;;
  */MTU)                exit 254 ;;   # unset: the renderer must fall back to its default
  *) echo "unexpected parameter: ${name}" >&2; exit 253 ;;
esac
SHIM
  chmod +x "${WORK}/bin/aws"

  PATH="${WORK}/bin:${PATH}" \
  TEST_SERVER_KEY="${server_key}" \
  TEST_CLIENT_PEERS="${peer_pub},10.0.0.2/32" \
    /opt/wireguard/render-wg0.sh || fail "render-wg0.sh failed on this image"

  [ -f "${conf}" ] || fail "the renderer did not write ${conf}"
  [ "$(stat -c %a "${conf}")" = 600 ] || fail "${conf} is not mode 600"
  grep -qF "PrivateKey = ${server_key}" "${conf}" || fail "the server key was not rendered"
  grep -qF "PublicKey = ${peer_pub}" "${conf}" || fail "the peer was not rendered"
  grep -q '^MTU = 1420$' "${conf}" || fail "the default MTU (1420) was not applied"
  if grep -q '__' "${conf}"; then fail "unreplaced placeholder left in the rendered config"; fi
  pass "render-wg0.sh renders a valid config"

  timeout 60 wg-quick up wg0 || fail "wg-quick up wg0 failed (check the PostUp nft rules against this nftables version)"
  grep -qF "${peer_pub}" <<<"$(wg show wg0)" || fail "the peer is not loaded on wg0"
  [ "$(wg show wg0 listen-port)" = 51820 ] || fail "wg0 is not listening on 51820"
  grep -q '10.0.0.1/24' <<<"$(ip -o -4 addr show dev wg0)" || fail "wg0 does not have 10.0.0.1/24"
  [ "$(cat /sys/class/net/wg0/mtu)" = 1420 ] || fail "wg0 MTU is not 1420"
  nft_rules=$(nft list table inet wireguard) || fail "the nft table 'inet wireguard' was not created"
  for needle in masquerade dnat maxseg; do
    grep -q "${needle}" <<<"${nft_rules}" || fail "the nft ruleset has no '${needle}' rule"
  done
  pass "wg-quick up: interface, peer, MTU and nftables rules are in place"

  timeout 60 wg-quick down wg0 || fail "wg-quick down wg0 failed"
  if nft list table inet wireguard >/dev/null 2>&1; then fail "PostDown left the nft table behind"; fi
  rm -f "${conf}"
  pass "wg-quick down cleans up"
}

verify_keyless() {
  # A WireGuard private key is 44 base64 characters ending in "=". The image must
  # hold none (keys come from SSM at boot).
  if grep -rIlE 'PrivateKey *= *[A-Za-z0-9+/]{43}=' /etc /opt /root /home /tmp /var/tmp 2>/dev/null; then
    fail "a WireGuard private key is present in the image"
  fi
  pass "no private key in the image"
}

case "${phase}" in
  pre-reboot)  static_checks; functional_test ;;
  post-reboot) static_checks; functional_test; verify_keyless ;;
  *) fail "unknown phase '${phase}'" ;;
esac
pass "all checks passed"
