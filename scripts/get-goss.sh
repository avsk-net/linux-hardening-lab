#!/usr/bin/env bash
# Download a pinned Goss release and verify its SHA-256 before using it. Installs to .lab/goss.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.." || exit 1
VERSION="${GOSS_VERSION:-0.4.10}"
BASE="https://github.com/goss-org/goss/releases/download/v${VERSION}"
ARCHIVE="goss_${VERSION}_linux_x86_64.tar.gz"
[[ -x .lab/goss ]] && .lab/goss --version 2>/dev/null | grep -q "${VERSION}" && { echo "goss ${VERSION} present"; exit 0; }
mkdir -p .lab; tmp="$(mktemp -d)"; trap 'rm -rf "${tmp}"' EXIT
curl -fsSL -o "${tmp}/${ARCHIVE}" "${BASE}/${ARCHIVE}"
curl -fsSL -o "${tmp}/SHA256SUMS" "${BASE}/goss_${VERSION}_SHA256SUMS"
(cd "${tmp}" && grep " ${ARCHIVE}\$" SHA256SUMS | sha256sum -c -)
tar -xzf "${tmp}/${ARCHIVE}" -C "${tmp}"
install -m 755 "${tmp}/goss" .lab/goss
.lab/goss --version
