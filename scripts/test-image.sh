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
  systemctl disable --now awg0.service >/dev/null 2>&1 || true
  pkill -f 'amneziawg-go -f awgclient' 2>/dev/null || true
  ip netns delete awgclient 2>/dev/null || true
  rm -f /etc/wireguard/wg0.conf /etc/wireguard/awg0.conf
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

  for bin in amneziawg-go awg awg0.sh; do
    [ -x "/opt/wireguard/${bin}" ] || fail "/opt/wireguard/${bin} missing or not executable"
  done
  if systemctl is-enabled --quiet awg0.service 2>/dev/null; then
    fail "awg0.service is enabled; it must only start after user-data fetches the config"
  fi

  if systemctl is-enabled --quiet wg-quick@wg0 2>/dev/null; then
    fail "wg-quick@wg0 is enabled; it must only start after user-data renders the config"
  fi
  [ ! -e /etc/wireguard/wg0.conf ] || fail "a wg0.conf is baked into the image"
  [ ! -e /etc/wireguard/awg0.conf ] || fail "an awg0.conf is baked into the image"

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

# Starts the real awg0.service with throwaway keys and connects a real client to it
# from a separate network namespace.
amneziawg_test() {
  local awg=/opt/wireguard/awg server_key client_key disguise bin
  if [ -z "${WORK}" ]; then WORK=$(mktemp -d); fi
  bin="${WORK}/awg-bin"
  mkdir -p "${bin}"

  cat > "${bin}/aws" <<'SHIM'
#!/bin/bash
echo "An error occurred (ParameterNotFound) when calling the GetParameter operation" >&2
exit 254
SHIM
  chmod +x "${bin}/aws"
  PATH="${bin}:${PATH}" /opt/wireguard/awg0.sh start || fail "awg0.sh must succeed when AmneziaWG is not set up"
  [ ! -e /etc/wireguard/awg0.conf ] || fail "awg0.sh wrote a config with no parameter set"

  server_key=$("${awg}" genkey)
  client_key=$("${awg}" genkey)
  disguise=$(printf '%s\n' 'S1 = 40' 'S2 = 70' 'H1 = 11111' 'H2 = 22222' 'H3 = 33333' 'H4 = 44444')
  cat > "${WORK}/awg-server.conf" <<EOF
[Interface]
PrivateKey = ${server_key}
ListenPort = 41443
${disguise}

[Peer]
PublicKey = $("${awg}" pubkey <<<"${client_key}")
AllowedIPs = 10.66.66.2/32
EOF
  cat > "${WORK}/awg-client.conf" <<EOF
[Interface]
PrivateKey = ${client_key}
Jc = 3
Jmin = 50
Jmax = 200
${disguise}

[Peer]
PublicKey = $("${awg}" pubkey <<<"${server_key}")
Endpoint = 192.0.2.1:41443
AllowedIPs = 10.66.66.0/24
EOF
  printf '#!/bin/bash\ncat "%s"\n' "${WORK}/awg-server.conf" > "${bin}/aws"
  PATH="${bin}:${PATH}" /opt/wireguard/awg0.sh start || fail "awg0.sh start failed"
  systemctl is-active --quiet awg0.service || fail "awg0.service is not running"
  [ "$(stat -c %a /etc/wireguard/awg0.conf)" = 600 ] || fail "awg0.conf is not mode 600"
  grep -q masquerade <<<"$(nft list table inet amneziawg)" || fail "awg0 has no masquerade rule"

  ip netns add awgclient
  ip link add awgtest0 type veth peer name awgtest1 netns awgclient
  ip address add 192.0.2.1/30 dev awgtest0
  ip link set awgtest0 up
  ip -n awgclient address add 192.0.2.2/30 dev awgtest1
  ip -n awgclient link set awgtest1 up
  ip netns exec awgclient /opt/wireguard/amneziawg-go -f awgclient >/dev/null 2>&1 &
  sleep 2
  ip netns exec awgclient "${awg}" setconf awgclient "${WORK}/awg-client.conf" || fail "the client config was rejected"
  ip -n awgclient address add 10.66.66.2/24 dev awgclient
  ip -n awgclient link set awgclient mtu 1280 up
  ip netns exec awgclient ping -c 3 -W 5 10.66.66.1 >/dev/null || fail "no traffic through the AmneziaWG tunnel"
  pass "AmneziaWG: a client connects and traffic passes"

  systemctl disable --now awg0.service >/dev/null 2>&1
  if nft list table inet amneziawg >/dev/null 2>&1; then fail "stopping awg0 left its nft table behind"; fi
  pkill -f 'amneziawg-go -f awgclient' || true
  ip netns delete awgclient
  rm -f /etc/wireguard/awg0.conf "${WORK}"/awg-*.conf
  pass "AmneziaWG stops cleanly"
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
  pre-reboot)  static_checks; functional_test; amneziawg_test ;;
  post-reboot) static_checks; functional_test; amneziawg_test; verify_keyless ;;
  *) fail "unknown phase '${phase}'" ;;
esac
pass "all checks passed"
