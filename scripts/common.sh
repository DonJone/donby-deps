#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../versions.env
source "${REPO_ROOT}/versions.env"

BUILD_ROOT="${DONBY_DEPS_BUILD_ROOT:-${REPO_ROOT}/build}"
CACHE_DIR="${DONBY_DEPS_CACHE_DIR:-${REPO_ROOT}/.cache/tarballs}"
DIST_DIR="${DONBY_DEPS_DIST_DIR:-${REPO_ROOT}/dist}"
HOST_ARCH="$(uname -m)"
CPU_COUNT="$(sysctl -n hw.ncpu 2>/dev/null || echo 4)"

log() {
    printf '==> %s\n' "$*"
}

die() {
    printf 'ERROR: %s\n' "$*" >&2
    exit 1
}

normalize_arch() {
    case "$1" in
        arm64|aarch64) echo "arm64" ;;
        x86_64|x64) echo "x86_64" ;;
        *) die "Unsupported architecture: $1 (expected arm64 or x86_64)" ;;
    esac
}

meson_cpu_family() {
    case "$1" in
        arm64) echo "aarch64" ;;
        x86_64) echo "x86_64" ;;
        *) die "Unsupported architecture: $1" ;;
    esac
}

gnu_host_triple() {
    case "$1" in
        arm64) echo "aarch64-apple-darwin" ;;
        x86_64) echo "x86_64-apple-darwin" ;;
        *) die "Unsupported architecture: $1" ;;
    esac
}

# Create a clean host-tools bin directory containing ONLY build executables
# so /opt/homebrew or /usr/local never enter PATH during compilation.
setup_isolated_host_tools() {
    local arch="$1"
    local host_bin="${BUILD_ROOT}/host-bin"
    mkdir -p "${host_bin}"

    local search_path="${PATH}:/opt/homebrew/bin:/usr/local/bin"
    local py_bin
    for py_bin in "${HOME}"/Library/Python/*/bin; do
        [ -d "${py_bin}" ] && search_path="${search_path}:${py_bin}"
    done

    local required_tools=(meson ninja pkg-config)
    if [ "${arch}" = "x86_64" ]; then
        required_tools+=(nasm)
    fi

    local missing=()
    local tool found
    for tool in "${required_tools[@]}"; do
        found="$(PATH="${search_path}" command -v "${tool}" 2>/dev/null || true)"
        if [ -z "${found}" ]; then
            missing+=("${tool}")
        else
            ln -sf "${found}" "${host_bin}/${tool}"
        fi
    done

    if [ "${#missing[@]}" -gt 0 ]; then
        die "Missing required host build tools: ${missing[*]}. Install with: brew install ${missing[*]}"
    fi

    # Optional nasm on arm64 (harmless if absent)
    found="$(PATH="${search_path}" command -v nasm 2>/dev/null || true)"
    [ -n "${found}" ] && ln -sf "${found}" "${host_bin}/nasm"

    echo "${host_bin}"
}

fetch_tarball() {
    local url="$1"
    local filename="$2"
    mkdir -p "${CACHE_DIR}"
    local dest="${CACHE_DIR}/${filename}"
    if [ ! -f "${dest}" ]; then
        log "Downloading ${filename}..."
        local tmp="${dest}.part.$$"
        curl -fsSL --retry 3 --retry-delay 2 "${url}" -o "${tmp}"
        mv "${tmp}" "${dest}"
    fi
    echo "${dest}"
}

extract_tarball() {
    local tarball="$1"
    local dest_dir="$2"
    rm -rf "${dest_dir}"
    mkdir -p "${dest_dir}"
    tar -xf "${tarball}" -C "${dest_dir}" --strip-components=1
}

write_meson_cross_file() {
    local arch="$1"
    local host_bin="$2"
    local static_prefix="$3"
    local out_file="$4"
    local cpu_fam
    cpu_fam="$(meson_cpu_family "${arch}")"

    cat > "${out_file}" <<EOF
[binaries]
c = ['/usr/bin/clang', '-arch', '${arch}', '-mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET}']
cpp = ['/usr/bin/clang++', '-arch', '${arch}', '-mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET}']
ar = '/usr/bin/ar'
strip = '/usr/bin/strip'
pkg-config = '${host_bin}/pkg-config'

[built-in options]
c_args = ['-I${static_prefix}/include']
cpp_args = ['-I${static_prefix}/include']
c_link_args = ['-arch', '${arch}', '-mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET}', '-L${static_prefix}/lib', '-Wl,-headerpad_max_install_names']
cpp_link_args = ['-arch', '${arch}', '-mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET}', '-L${static_prefix}/lib', '-Wl,-headerpad_max_install_names']

[host_machine]
system = 'darwin'
cpu_family = '${cpu_fam}'
cpu = '${arch}'
endian = 'little'
EOF
}

apply_patch_series() {
    local src_dir="$1"
    local series_file="$2"
    local patch_root
    patch_root="$(dirname "${series_file}")"

    [ -f "${series_file}" ] || return 0

    local count=0
    local line
    while IFS= read -r line || [ -n "${line}" ]; do
        line="${line%%#*}"
        line="$(printf '%s' "${line}" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')"
        [ -z "${line}" ] && continue
        local patch_path="${patch_root}/${line}"
        [ -f "${patch_path}" ] || die "Patch listed in series not found: ${patch_path}"
        log "Applying FFmpeg patch: ${line}"
        patch -d "${src_dir}" -p1 --batch --forward < "${patch_path}"
        count=$((count + 1))
    done < "${series_file}"

    if [ "${count}" -eq 0 ]; then
        log "No FFmpeg patches active in $(basename "${series_file}")."
    fi
}
