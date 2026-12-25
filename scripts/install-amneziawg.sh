#!/bin/bash
# Builds AmneziaWG into the image. AmneziaWG is WireGuard with its traffic
# disguised, for networks that block WireGuard. Amazon Linux has no package for it,
# so it is built from pinned upstream commits and the build tools are then removed.
#
# Like WireGuard it holds no keys and is not enabled here: EC2 user-data runs
# `awg0.sh start` at boot.
set -euo pipefail

# amneziawg-go v3.1.20261221 and amneziawg-tools v3.1.20260812
GO_COMMIT=1015ffbe5c7c17b1911521bdd9c8f63b8bfc5c11
TOOLS_COMMIT=ee0f0a9aa34ff0a0da4b3433b9512781cfe02843

SRC=/tmp/provisioning-scripts
BUILD=/var/tmp/amneziawg-build

fetch() { # fetch <repo> <commit>
  git init -q "${BUILD}/$1"
  git -C "${BUILD}/$1" fetch -q --depth 1 "https://github.com/amnezia-vpn/$1" "$2"
  git -C "${BUILD}/$1" -c advice.detachedHead=false checkout -q FETCH_HEAD
}

echo "Installing AmneziaWG"
rm -rf "${BUILD}"
mkdir -p "${BUILD}/tmp" /opt/wireguard
dnf -y -q install golang git make gcc

fetch amneziawg-go "${GO_COMMIT}"
fetch amneziawg-tools "${TOOLS_COMMIT}"
# Amazon Linux's Go fetches modules from many separate sites by default; use the
# standard module proxy. /tmp is a small RAM disk, so build outside it.
(cd "${BUILD}/amneziawg-go" &&
  HOME="${BUILD}" GOTMPDIR="${BUILD}/tmp" GOFLAGS=-modcacherw GOTOOLCHAIN=auto \
    GOPROXY=https://proxy.golang.org,direct go build -trimpath -o "${BUILD}/amneziawg" .)
make -s -C "${BUILD}/amneziawg-tools/src" wg

install -m 755 "${BUILD}/amneziawg" /opt/wireguard/amneziawg-go
install -m 755 "${BUILD}/amneziawg-tools/src/wg" /opt/wireguard/awg
install -m 755 "${SRC}/awg0.sh" /opt/wireguard/awg0.sh
install -m 644 "${SRC}/awg0.service" /etc/systemd/system/awg0.service

rm -rf "${BUILD}"
# Removes exactly what the install above added, dependencies included.
dnf -y -q history undo last
