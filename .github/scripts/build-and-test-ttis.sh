#!/usr/bin/env bash
# No-hardware install → export schema → validate → verify → import round-trip
# for one distro.
#
# Run as an unprivileged user (with passwordless sudo) inside the target distro,
# from the repo root. Installs the golden stack via tt-installer at golden.json
# pins, then captures the actually-installed versions with --export-schema into
# golden/<distro>.ttis — that exported file is what gets released.
#
# install.sh and ttis.sh both come from a tt-installer release, selected by
# INSTALLER_REPO / INSTALLER_TAG (default: tenstorrent + golden.json `installer`).
set -euo pipefail

GOLDEN_JSON="${GOLDEN_JSON:-./golden.json}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Output path mirrors the distro (id-version) and the architecture we built on,
# matching the release layout. The pins are not architecture-independent -- sfpi
# in particular ships per-arch -- so the name has to say which arch it describes.
# shellcheck disable=SC1091
. /etc/os-release
DISTRO="${ID:-unknown}-${VERSION_ID:-unknown}"
case "$(uname -m)" in
  x86_64) ARCH=amd64 ;;
  aarch64) ARCH=arm64 ;;
  riscv64) ARCH=riscv64 ;;
  *) ARCH="$(uname -m)" ;;
esac
TTIS="golden/${DISTRO}-${ARCH}.ttis"
# Set for amd64 only: tt-installer releases before the arch suffix ask for the
# unqualified name, and every manifest published so far was amd64. Keep that name
# as an alias so those releases keep resolving; drop it once the installer floor
# understands the suffix.
TTIS_COMPAT=""

INSTALLER_VER="$(jq -r '.installer' "${GOLDEN_JSON}")"
INSTALLER_REPO="${INSTALLER_REPO:-tenstorrent/tt-installer}"
INSTALLER_TAG="${INSTALLER_TAG:-v${INSTALLER_VER}}"
TTIS_URL="${TTIS_URL:-https://github.com/${INSTALLER_REPO}/releases/download/${INSTALLER_TAG}/ttis.sh}"

echo "── Install golden stack from ${INSTALLER_REPO}@${INSTALLER_TAG} + export schema → ${TTIS} ──"
GOLDEN_JSON="${GOLDEN_JSON}" bash "${SCRIPT_DIR}/golden-install.sh" --export "${TTIS}"

echo "── Exported ${TTIS} ──"
cat "${TTIS}"

if [[ "${ARCH}" = amd64 ]]; then
  TTIS_COMPAT="golden/${DISTRO}.ttis"
  cp "${TTIS}" "${TTIS_COMPAT}"
  echo "── Also wrote ${TTIS_COMPAT} (compatibility alias) ──"
fi

echo "── Fetch ttis.sh (${TTIS_URL}) ──"
curl -fsSL "${TTIS_URL}" -o /tmp/ttis.sh

echo "── Validate ${TTIS} ──"
bash /tmp/ttis.sh validate "${TTIS}"

echo "── Verify installed versions match golden.json ──"
GOLDEN_JSON="${GOLDEN_JSON}" bash "${SCRIPT_DIR}/verify-versions.sh"

echo "── Import round-trip (proves the exported file is consumable) ──"
case "$(jq -r '.meta.distro_family' "${TTIS}")" in
  apt) PM=apt-get ;;
  dnf) PM=dnf ;;
  *) echo "unexpected distro_family in ${TTIS}" >&2; exit 1 ;;
esac
DID="$(jq -r '.meta.distro_id' "${TTIS}")"
PKG_MANAGER="${PM}" DISTRO_ID="${DID}" TTIS_FILE="${TTIS}" bash -c '
  source /tmp/ttis.sh
  ttis_import "${TTIS_FILE}"
  [[ "${_arg_install_kmd:-}" =~ ^(on|off)$ ]] || { echo "round-trip: _arg_install_kmd not set"; exit 1; }
  echo "round-trip ok: kmd=${_arg_kmd_version:-} tools=${_arg_systools_version:-} sfpi=${_arg_sfpi_version:-} smi=${_arg_smi_version:-} flash=${_arg_flash_version:-} fw=${_arg_fw_version:-}"
'

echo "All .ttis checks passed for ${TTIS}${TTIS_COMPAT:+ (alias ${TTIS_COMPAT})}"
