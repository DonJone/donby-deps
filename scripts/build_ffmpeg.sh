#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "${SCRIPT_DIR}/common.sh"

ARCH="${HOST_ARCH}"
FFMPEG_LOCAL_SRC="${FFMPEG_LOCAL_SRC:-}"
APPLY_PATCHES_ON_LOCAL=0

while [ "$#" -gt 0 ]; do
    case "$1" in
        --arch) shift; ARCH="$(normalize_arch "${1:-}")" ;;
        --ffmpeg-src) shift; FFMPEG_LOCAL_SRC="${1:-}" ;;
        --apply-patches) APPLY_PATCHES_ON_LOCAL=1 ;;
        -h|--help)
            cat <<EOF
Usage: $0 [--arch arm64|x86_64] [--ffmpeg-src <path>] [--apply-patches]

Builds trimmed, pure-LGPLv3 FFmpeg shared libraries (libavformat, libavcodec,
libavutil, libswresample, libswscale) for Donby.
When --ffmpeg-src is omitted, downloads FFMPEG_VER (${FFMPEG_VER}) from versions.env
and applies patches/ffmpeg/series.
When --ffmpeg-src is provided (for example /Users/don/git/FFmpeg), compiles
out-of-tree without modifying the local git working tree.
EOF
            exit 0
            ;;
        *) die "Unknown argument: $1" ;;
    esac
    shift
done

ARCH="$(normalize_arch "${ARCH}")"
HOST_BIN="$(setup_isolated_host_tools "${ARCH}")"
ARCH_BUILD="${BUILD_ROOT}/${ARCH}"
SRC_ROOT="${ARCH_BUILD}/src"
STATIC_PREFIX="${ARCH_BUILD}/static"
OUT_PREFIX="${ARCH_BUILD}/prefix"
FFMPEG_OBJ="${ARCH_BUILD}/ffmpeg-obj"

[ -f "${STATIC_PREFIX}/lib/libdav1d.a" ] || die "Static dav1d missing. Run ./scripts/build_subdeps.sh --arch ${ARCH} first."
[ -f "${STATIC_PREFIX}/lib/libssl.a" ] || die "Static OpenSSL missing. Run ./scripts/build_subdeps.sh --arch ${ARCH} first."

mkdir -p "${SRC_ROOT}" "${OUT_PREFIX}"
rm -rf "${FFMPEG_OBJ}"
mkdir -p "${FFMPEG_OBJ}"

if [ -n "${FFMPEG_LOCAL_SRC}" ]; then
    [ -d "${FFMPEG_LOCAL_SRC}" ] || die "Local FFmpeg source directory not found: ${FFMPEG_LOCAL_SRC}"
    if [ "${APPLY_PATCHES_ON_LOCAL}" = "1" ]; then
        FFMPEG_SRC="${SRC_ROOT}/ffmpeg-local-patched"
        rm -rf "${FFMPEG_SRC}"
        cp -R "${FFMPEG_LOCAL_SRC}" "${FFMPEG_SRC}"
        apply_patch_series "${FFMPEG_SRC}" "${REPO_ROOT}/patches/ffmpeg/series"
    else
        FFMPEG_SRC="$(cd "${FFMPEG_LOCAL_SRC}" && pwd)"
    fi
    log "[ffmpeg:${ARCH}] Building from local source: ${FFMPEG_SRC}"
else
    tb="$(fetch_tarball "${FFMPEG_URL}" "ffmpeg-${FFMPEG_VER}.tar.xz")"
    FFMPEG_SRC="${SRC_ROOT}/ffmpeg-${FFMPEG_VER}"
    extract_tarball "${tb}" "${FFMPEG_SRC}"
    apply_patch_series "${FFMPEG_SRC}" "${REPO_ROOT}/patches/ffmpeg/series"
    log "[ffmpeg:${ARCH}] Building FFmpeg ${FFMPEG_VER} (pure LGPLv3, Donby-trimmed)..."
fi

export PATH="${HOST_BIN}:/usr/bin:/bin:/usr/sbin:/sbin"
export MACOSX_DEPLOYMENT_TARGET
export PKG_CONFIG_PATH="${STATIC_PREFIX}/lib/pkgconfig"
export PKG_CONFIG_LIBDIR="${STATIC_PREFIX}/lib/pkgconfig"

FFMPEG_ARCH="aarch64"
ARCH_EXTRA_FLAGS=(--enable-neon)
if [ "${ARCH}" = "x86_64" ]; then
    FFMPEG_ARCH="x86_64"
    ARCH_EXTRA_FLAGS=(--x86asmexe="${HOST_BIN}/nasm")
fi

CROSS_FLAGS=()
if [ "${ARCH}" != "${HOST_ARCH}" ]; then
    CROSS_FLAGS=(--enable-cross-compile --arch="${FFMPEG_ARCH}" --target-os=darwin)
fi

EXTRA_CFLAGS="-arch ${ARCH} -mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET} -O3 -I${STATIC_PREFIX}/include"
EXTRA_LDFLAGS="-arch ${ARCH} -mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET} -L${STATIC_PREFIX}/lib -Wl,-headerpad_max_install_names -Wl,-rpath,@loader_path"

(
    cd "${FFMPEG_OBJ}"
    "${FFMPEG_SRC}/configure" \
        --prefix="${OUT_PREFIX}" \
        --cc="/usr/bin/clang -arch ${ARCH}" \
        --cxx="/usr/bin/clang++ -arch ${ARCH}" \
        --ar="/usr/bin/ar" \
        --ranlib="/usr/bin/ranlib" \
        --strip="/usr/bin/strip" \
        --pkg-config="${HOST_BIN}/pkg-config" \
        --pkg-config-flags="--static" \
        ${CROSS_FLAGS[@]+"${CROSS_FLAGS[@]}"} \
        ${ARCH_EXTRA_FLAGS[@]+"${ARCH_EXTRA_FLAGS[@]}"} \
        --enable-version3 \
        --enable-shared \
        --disable-static \
        --enable-pic \
        --disable-programs \
        --disable-doc \
        --disable-debug \
        --disable-avdevice \
        --disable-avfilter \
        --disable-autodetect \
        --enable-pthreads \
        --enable-zlib \
        --enable-bzlib \
        --enable-iconv \
        --enable-videotoolbox \
        --enable-audiotoolbox \
        --enable-libdav1d \
        --enable-openssl \
        --disable-encoders \
        --enable-encoder=aac,h264_videotoolbox \
        --disable-muxers \
        --enable-muxer=mpegts,mp4 \
        --enable-demuxers \
        --enable-decoders \
        --enable-parsers \
        --enable-bsfs \
        --enable-protocols \
        --extra-cflags="${EXTRA_CFLAGS}" \
        --extra-ldflags="${EXTRA_LDFLAGS}" \
        --extra-libs="-liconv"

    make -j "${CPU_COUNT}"
    make install
)

log "[ffmpeg:${ARCH}] Installed to ${OUT_PREFIX}."
