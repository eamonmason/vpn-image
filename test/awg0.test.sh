#!/bin/bash
# Runs `awg0.sh start` against stand-ins for the aws CLI and systemctl. The tunnel
# itself is tested during the image build (scripts/test-image.sh).
set -uo pipefail
# shellcheck source=test/lib.sh
. "$(dirname "$0")/lib.sh"
echo "awg0.sh start"

mkdir "${TMP}/bin"
cat > "${TMP}/bin/aws" <<'FAKE'
#!/bin/bash
echo call >> "${CALLS}"
case "${MODE}" in
  ok) printf '[Interface]\nListenPort = 41443\n' ;;
  missing) echo "An error occurred (ParameterNotFound) when calling the GetParameter operation" >&2; exit 254 ;;
  denied) echo "An error occurred (AccessDeniedException)" >&2; exit 254 ;;
esac
FAKE
cat > "${TMP}/bin/systemctl" <<'FAKE'
#!/bin/bash
echo "systemctl $*" >> "${CALLS}"
FAKE
printf '#!/bin/bash\n' > "${TMP}/bin/sleep"
chmod +x "${TMP}"/bin/*

CONF="${TMP}/awg0.conf"
export CALLS="${TMP}/calls"
sed "s#^CONF=.*#CONF=\"${CONF}\"#" "${REPO_ROOT}/scripts/awg0.sh" > "${TMP}/awg0.sh"
start() { : > "${CALLS}"; PATH="${TMP}/bin:${PATH}" MODE="$1" bash "${TMP}/awg0.sh" start 2>&1; }

out=$(start missing); rc=$?
assert_eq 0 "${rc}" "not set up: succeeds"
assert_contains "not in use" "${out}" "not set up: says so"
assert_eq "call" "$(cat "${CALLS}")" "not set up: no retries and no service started"

out=$(start denied); rc=$?
assert_eq 1 "${rc}" "cannot read the parameter: fails"
assert_eq 5 "$(grep -c '^call' "${CALLS}")" "cannot read the parameter: retries five times"
assert_not_contains systemctl "$(cat "${CALLS}")" "cannot read the parameter: no service started"
if [ -e "${CONF}" ]; then bad "cannot read the parameter: wrote a config"; else ok "cannot read the parameter: writes no config"; fi

start ok >/dev/null; rc=$?
assert_eq 0 "${rc}" "set up: succeeds"
assert_contains "ListenPort = 41443" "$(cat "${CONF}")" "set up: writes the config"
assert_eq 600 "$(python3 -I -c 'import os,sys;print(oct(os.stat(sys.argv[1]).st_mode & 0o777)[2:])' "${CONF}")" "set up: config is mode 600"
assert_contains "systemctl restart awg0.service" "$(cat "${CALLS}")" "set up: starts the service"

finish
