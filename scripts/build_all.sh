#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "${SCRIPT_DIR}/common.sh"

TARGET_ARCH="${HOST_ARCH}"
FFMPEG_LOCAL_SRC=""
APPLY_PATCHES=0
CLEAN=0
DO_PACKAGE=0
RELEASE_VER="${DONBY_DEPS_VERSION}"

while [ "$#" -gt 0 ]; do
    case "$1" in
        --arch) shift; TARGET_ARCH="${1:-}" ;;
        --ffmpeg-src) shift; FFMPEG_LOCAL_SRC="${1:-}" ;;
        --apply-patches) APPLY_PATCHES=1 ;;
        --clean) CLEAN=1 ;;
        --package) DO_PACKAGE=1 ;;
        --version) shift; RELEASE_VER="${1:-}" ;;
        -h|--help)
            cat <<EOF
Usage: $0 [--arch arm64|x86_64|all] [--ffmpeg-src <path>] [--apply-patches] [--clean] [--package] [--version <ver>]

Builds all Donby media dependencies, normalizes @rpath install names, verifies
Mach-O compatibility (minos <= ${MAX_DYLIB_MINOS}, zero Homebrew/libhvf refs),
and optionally packages dist/donby-deps-<ver>-macos-<arch>.tar.xz + SHA256SUMS.txt.
EOF
            exit 0
            ;;
        *) die "Unknown argument: $1" ;;
    esac
    shift
done

ARCHES=()
if [ "${TARGET_ARCH}" = "all" ]; then
    ARCHES=(arm64 x86_64)
else
    ARCHES=("$(normalize_arch "${TARGET_ARCH}")")
fi

build_one() {
    local arch="$1"
    local sub_args=(--arch "${arch}")
    [ "${CLEAN}" = "1" ] && sub_args+=(--clean)
    "${SCRIPT_DIR}/build_subdeps.sh" "${sub_args[@]}"

    local ff_args=(--arch "${arch}")
    [ -n "${FFMPEG_LOCAL_SRC}" ] && ff_args+=(--ffmpeg-src "${FFMPEG_LOCAL_SRC}")
    [ "${APPLY_PATCHES}" = "1" ] && ff_args+=(--apply-patches)
    "${SCRIPT_DIR}/build_ffmpeg.sh" "${ff_args[@]}"

    local out_prefix="${BUILD_ROOT}/${arch}/prefix"
    python3 -B "${SCRIPT_DIR}/fixup_and_verify.py" "${out_prefix}" "${arch}" "${MAX_DYLIB_MINOS}"

    if [ "${DO_PACKAGE}" = "1" ]; then
        mkdir -p "${DIST_DIR}"
        local archive="${DIST_DIR}/donby-deps-${RELEASE_VER}-macos-${arch}.tar.xz"
        log "Packaging ${archive}..."
        # Package only include/, lib/ (with pkgconfig), and donby-prefix/
        tar -C "${out_prefix}" -cJf "${archive}" include lib donby-prefix
        log "Created ${archive} ($(du -h "${archive}" | awk '{print $1}'))"
    fi
}

for a in "${ARCHES[@]}"; do
    build_one "${a}"
done

if [ "${DO_PACKAGE}" = "1" ]; then
    (
        cd "${DIST_DIR}"
        shasum -a 256 donby-deps-"${RELEASE_VER}"-macos-*.tar.xz > SHA256SUMS.txt
        log "Wrote ${DIST_DIR}/SHA256SUMS.txt:"
        cat SHA256SUMS.txt
    )
fi
