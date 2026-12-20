#!/usr/bin/env bash
set -euo pipefail

# Deterministic build & user-local install script for orbital-hyprtasking.
# Compiles directly with Meson/Ninja (no hyprpm, no sudo, no live plugin load).

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd -- "${SCRIPT_DIR}/.." && pwd -P)"

BUILD_DIR="${ORBITAL_HYPRTASKING_BUILD_DIR:-${REPO_ROOT}/build}"
INSTALL_DIR="${ORBITAL_HYPRTASKING_INSTALL_DIR:-${XDG_DATA_HOME:-${HOME}/.local/share}/orbital-hyprtasking}"
BUILD_TYPE="${ORBITAL_HYPRTASKING_BUILD_TYPE:-release}"
CLEAN_BUILD=1
CHECK_ONLY=0
STRICT_LIVE_ABI=0

REQUIRED_PKGS=(
  hyprland
  aquamarine
  hyprutils
  hyprcursor
  hyprgraphics
  hyprlang
  pixman-1
  libdrm
  pangocairo
  libinput
  libudev
  wayland-server
  xkbcommon
)

usage() {
  cat <<'EOF'
Usage: scripts/build.sh [OPTIONS]

Build orbital-hyprtasking with Meson/Ninja (without hyprpm) and install
libhyprtasking.so to ~/.local/share/orbital-hyprtasking/ without sudo or
loading into a live Hyprland session.

Options:
  --incremental       Reuse existing build directory instead of wiping it first
  --build-dir PATH    Override Meson build directory (default: ./build)
  --install-dir PATH  Override install directory
                      (default: $XDG_DATA_HOME/orbital-hyprtasking)
  --buildtype TYPE    Meson buildtype: release|debugoptimized|debug|plain
                      (default: release)
  --check-only        Validate toolchain, pkg-config, and ABI without building
  --strict-live-abi   Fail if running compositor ABI differs from headers
  -h, --help          Show this help message
EOF
}

log_info() { printf '[INFO] %s\n' "$*"; }
log_ok()   { printf '[OK]   %s\n' "$*"; }
log_warn() { printf '[WARN] %s\n' "$*" >&2; }
die()      { printf '[ERR]  %s\n' "$*" >&2; exit 1; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --incremental)
      CLEAN_BUILD=0
      shift
      ;;
    --build-dir)
      [[ $# -ge 2 ]] || die "--build-dir requires a path argument"
      BUILD_DIR="$2"
      shift 2
      ;;
    --install-dir)
      [[ $# -ge 2 ]] || die "--install-dir requires a path argument"
      INSTALL_DIR="$2"
      shift 2
      ;;
    --buildtype)
      [[ $# -ge 2 ]] || die "--buildtype requires a value"
      BUILD_TYPE="$2"
      shift 2
      ;;
    --check-only)
      CHECK_ONLY=1
      shift
      ;;
    --strict-live-abi)
      STRICT_LIVE_ABI=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "Unknown option: $1 (use --help)"
      ;;
  esac
done

case "${BUILD_TYPE}" in
  release|debugoptimized|debug|plain) ;;
  *) die "Invalid --buildtype: ${BUILD_TYPE}" ;;
esac

if [[ "${EUID}" -eq 0 ]]; then
  die "Do not run as root/sudo; installs to user directory (${INSTALL_DIR})."
fi

if [[ -d "${HOME}/.local/bin" && ":${PATH}:" != *":${HOME}/.local/bin:"* ]]; then
  export PATH="${HOME}/.local/bin:${PATH}"
fi

for cmd in pkg-config meson ninja install find c++ grep awk sed sha256sum nm strings; do
  command -v "${cmd}" >/dev/null 2>&1 || die "Missing required command: ${cmd}"
done

for pkg in "${REQUIRED_PKGS[@]}"; do
  pkg-config --exists "${pkg}" || die "Missing pkg-config package: ${pkg}"
done

HYPRLAND_VER="$(pkg-config --modversion hyprland)"
AQUAMARINE_VER="$(pkg-config --modversion aquamarine)"
HYPRUTILS_VER="$(pkg-config --modversion hyprutils)"
HYPRCURSOR_VER="$(pkg-config --modversion hyprcursor)"
HYPRGRAPHICS_VER="$(pkg-config --modversion hyprgraphics)"
HYPRLANG_VER="$(pkg-config --modversion hyprlang)"

log_ok "pkg-config hyprland=${HYPRLAND_VER} aq=${AQUAMARINE_VER} hu=${HYPRUTILS_VER} hg=${HYPRGRAPHICS_VER} hc=${HYPRCURSOR_VER} hlg=${HYPRLANG_VER}"

find_version_header() {
  local flag dir candidate
  for flag in $(pkg-config --cflags-only-I hyprland); do
    dir="${flag#-I}"
    for candidate in "${dir}/src/version.h" "${dir}/hyprland/src/version.h"; do
      if [[ -f "${candidate}" ]]; then
        printf '%s\n' "${candidate}"
        return 0
      fi
    done
  done
  if [[ -f /usr/include/hyprland/src/version.h ]]; then
    printf '%s\n' "/usr/include/hyprland/src/version.h"
    return 0
  fi
  return 1
}

VERSION_HEADER="$(find_version_header)" || die "Could not locate Hyprland src/version.h via pkg-config"
GIT_COMMIT_HASH="$(sed -n 's/^#define[[:space:]]\+GIT_COMMIT_HASH[[:space:]]\+"\([^"]\+\)".*/\1/p' "${VERSION_HEADER}" | head -n1)"
[[ -n "${GIT_COMMIT_HASH}" ]] || die "Failed to parse GIT_COMMIT_HASH from ${VERSION_HEADER}"

# Matches __hyprland_api_get_client_hash() in <hyprland/src/plugins/PluginAPI.hpp>
strip_patch() {
  local v="$1"
  if [[ "${v}" == *.*.* ]]; then
    printf '%s\n' "${v%.*}"
  else
    printf '%s\n' "${v}"
  fi
}

EXPECTED_ABI="${GIT_COMMIT_HASH}_aq_$(strip_patch "${AQUAMARINE_VER}")_hu_$(strip_patch "${HYPRUTILS_VER}")_hg_$(strip_patch "${HYPRGRAPHICS_VER}")_hc_$(strip_patch "${HYPRCURSOR_VER}")_hlg_$(strip_patch "${HYPRLANG_VER}")"
log_ok "Expected plugin ABI hash (from headers + pkg-config): ${EXPECTED_ABI}"

# Verify <lua.hpp> is resolvable (upstream issue #120 guard)
if ! printf '#include <lua.hpp>\n' | c++ -E -x c++ - >/dev/null 2>&1; then
  die "<lua.hpp> is not resolvable by c++; install lua headers before building."
fi
log_ok "<lua.hpp> header check passed"

# Compare against live compositor ABI if hyprctl is reachable
if command -v hyprctl >/dev/null 2>&1; then
  if HYPRCTL_OUT="$(hyprctl version 2>/dev/null)"; then
    LIVE_ABI="$(printf '%s\n' "${HYPRCTL_OUT}" | sed -n 's/^Version ABI string:[[:space:]]*//p' | head -n1)"
    if [[ -n "${LIVE_ABI}" ]]; then
      if [[ "${LIVE_ABI}" == "${EXPECTED_ABI}" ]]; then
        log_ok "Live Hyprland compositor ABI matches build ABI"
      else
        if [[ "${STRICT_LIVE_ABI}" -eq 1 ]]; then
          die "Live compositor ABI (${LIVE_ABI}) != build ABI (${EXPECTED_ABI})"
        fi
        log_warn "Live compositor ABI (${LIVE_ABI}) differs from build headers (${EXPECTED_ABI}). Restart Hyprland before loading the rebuilt plugin."
      fi
    else
      log_info "hyprctl did not report Version ABI string; skipping live ABI check"
    fi
  else
    log_info "No active Hyprland IPC session detected; skipping live ABI check"
  fi
fi

if [[ "${CHECK_ONLY}" -eq 1 ]]; then
  log_ok "Check-only validation passed."
  exit 0
fi

if [[ "${CLEAN_BUILD}" -eq 1 && -d "${BUILD_DIR}" ]]; then
  log_info "Cleaning build directory: ${BUILD_DIR}"
  rm -rf "${BUILD_DIR}"
fi

if [[ ! -f "${BUILD_DIR}/build.ninja" ]]; then
  log_info "Configuring Meson (${BUILD_TYPE}) in ${BUILD_DIR}"
  meson setup "${BUILD_DIR}" "${REPO_ROOT}" --buildtype="${BUILD_TYPE}"
else
  log_info "Reconfiguring existing Meson build in ${BUILD_DIR}"
  meson setup --reconfigure "${BUILD_DIR}" "${REPO_ROOT}" --buildtype="${BUILD_TYPE}"
fi

COMPAT_HPP="${BUILD_DIR}/hyprland-version-compat.hpp"
[[ -f "${COMPAT_HPP}" ]] || die "Generated compat header missing: ${COMPAT_HPP}"

verify_compat_macro() {
  local macro="$1" expected="$2"
  grep -Eq "^#define[[:space:]]+${macro}[[:space:]]+\"${expected}\"" "${COMPAT_HPP}" \
    || die "${COMPAT_HPP} mismatch for ${macro} (expected \"${expected}\")"
}

verify_compat_macro "AQUAMARINE_VERSION" "${AQUAMARINE_VER}"
verify_compat_macro "HYPRLANG_VERSION" "${HYPRLANG_VER}"
verify_compat_macro "HYPRUTILS_VERSION" "${HYPRUTILS_VER}"
verify_compat_macro "HYPRCURSOR_VERSION" "${HYPRCURSOR_VER}"
verify_compat_macro "HYPRGRAPHICS_VERSION" "${HYPRGRAPHICS_VER}"
log_ok "Verified generated ${COMPAT_HPP} against pkg-config versions"

log_info "Compiling libhyprtasking.so via meson compile"
meson compile -C "${BUILD_DIR}"

BUILT_SO="${BUILD_DIR}/libhyprtasking.so"
[[ -f "${BUILT_SO}" ]] || die "Build succeeded but ${BUILT_SO} was not produced"

# Verify exported Hyprland plugin entry points and embedded commit/version strings
DYNSYMS="$(nm -D --defined-only "${BUILT_SO}")"
for sym in pluginAPIVersion pluginInit pluginExit; do
  if ! printf '%s\n' "${DYNSYMS}" | grep -E "[[:space:]]${sym}$" >/dev/null; then
    die "Missing exported symbol ${sym} in ${BUILT_SO}"
  fi
done

SO_STRINGS="$(strings "${BUILT_SO}")"
for expected_str in "${GIT_COMMIT_HASH}" "${AQUAMARINE_VER}" "${HYPRUTILS_VER}" "${HYPRGRAPHICS_VER}" "${HYPRCURSOR_VER}" "${HYPRLANG_VER}"; do
  if ! printf '%s\n' "${SO_STRINGS}" | grep -Fx "${expected_str}" >/dev/null; then
    die "Expected ABI component (${expected_str}) not found in ${BUILT_SO}"
  fi
done
log_ok "Verified plugin entry points and embedded ABI strings in ${BUILT_SO}"

INSTALL_PATH="${INSTALL_DIR}/libhyprtasking.so"
TMP_INSTALL_PATH="${INSTALL_PATH}.tmp.$$"
mkdir -p "${INSTALL_DIR}"
install -m 0755 "${BUILT_SO}" "${TMP_INSTALL_PATH}"
mv -f "${TMP_INSTALL_PATH}" "${INSTALL_PATH}"

SHA256="$(sha256sum "${INSTALL_PATH}" | awk '{print $1}')"
log_ok "Installed ${INSTALL_PATH} (sha256: ${SHA256})"
log_info "ABI target: ${EXPECTED_ABI}"
log_info "Plugin was NOT loaded into live Hyprland (per build script contract)."
