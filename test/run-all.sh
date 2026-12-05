#!/bin/bash
# Runs every test in test/. Needs only bash and python3: no AWS, no Packer.
cd "$(dirname "$0")/.." || exit 1
status=0
for t in test/*.test.sh; do [ -e "${t}" ] || continue; echo "== ${t}"; bash "${t}" || status=1; done
for t in test/*.test.py; do [ -e "${t}" ] || continue; echo "== ${t}"; python3 -I "${t}" || status=1; done
if [ "${status}" -eq 0 ]; then echo "all tests passed"; else echo "TESTS FAILED" >&2; fi
exit "${status}"
