#!/bin/bash
# Runs the AmneziaWG tunnel (awg0) beside WireGuard (wg0).
#
#   awg0.sh start       run by EC2 user-data: fetch the config, start awg0.service
#   awg0.sh configure   run by awg0.service after the daemon starts
#   awg0.sh teardown    run by awg0.service when it stops
#
# The whole server config (keys, disguise settings and devices) is one SSM
# SecureString, /vpn-wireguard/AWG_SERVER_CONFIG, written by
# scripts/amneziawg-devices.sh in the vpn-deploy repo. AmneziaWG is optional: with
# no parameter, `start` does nothing and succeeds.
set -euo pipefail

SSM_REGION="${SSM_REGION:-eu-west-1}"
PARAM=/vpn-wireguard/AWG_SERVER_CONFIG
CONF=/etc/wireguard/awg0.conf
AWG=/opt/wireguard/awg
SOCKET=/var/run/amneziawg/awg0.sock
# Must match the client profiles amneziawg-devices.sh creates
ADDRESS=10.66.66.1/24
MTU=1280

start() {
  local attempt output fetched=""
  # Instance-profile credentials can lag instance start, so retry.
  for attempt in 1 2 3 4 5; do
    if output=$(aws ssm get-parameter --name "${PARAM}" --with-decryption \
        --region "${SSM_REGION}" --query Parameter.Value --output text 2>&1); then
      fetched=1
      break
    fi
    case "${output}" in
      *ParameterNotFound*) echo "${PARAM} is not set: AmneziaWG is not in use"; return 0 ;;
    esac
    echo "Attempt ${attempt} to fetch ${PARAM} failed, retrying" >&2
    sleep $((attempt * 2))
  done
  if [ -z "${fetched}" ]; then
    echo "Unable to fetch ${PARAM} from SSM in ${SSM_REGION}: ${output}" >&2
    return 1
  fi

  (umask 077 && printf '%s\n' "${output}" > "${CONF}")
  chmod 600 "${CONF}"
  systemctl enable awg0.service
  systemctl restart awg0.service
  echo "AmneziaWG is running"
}

configure() {
  local _
  for _ in $(seq 50); do
    [ -S "${SOCKET}" ] && break
    sleep 0.1
  done
  "${AWG}" setconf awg0 "${CONF}"
  ip address replace "${ADDRESS}" dev awg0
  ip link set awg0 mtu "${MTU}" up

  nft -f - <<'EOF'
add table inet amneziawg
delete table inet amneziawg
table inet amneziawg {
  chain postrouting {
    type nat hook postrouting priority srcnat; policy accept;
    iifname "awg0" oifname != "awg0" masquerade
  }
  chain forward {
    type filter hook forward priority filter; policy accept;
    iifname "awg0" tcp flags syn tcp option maxseg size set rt mtu
    oifname "awg0" tcp flags syn tcp option maxseg size set rt mtu
  }
}
EOF
}

teardown() {
  ip link delete awg0 2>/dev/null || true
  nft delete table inet amneziawg 2>/dev/null || true
}

case "${1:-}" in
  start) start ;;
  configure) configure ;;
  teardown) teardown ;;
  *) echo "usage: $0 start|configure|teardown" >&2; exit 2 ;;
esac
