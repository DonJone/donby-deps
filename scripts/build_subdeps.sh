#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "${SCRIPT_DIR}/common.sh"

ARCH="${HOST_ARCH}"
CLEAN=0

while [ "$#" -gt 0 ]; do
    case "$1" in
        --arch) shift; ARCH="$(normalize_arch "${1:-}")" ;;
        --clean) CLEAN=1 ;;
        -h|--help)
            echo "Usage: $0 [--arch arm64|x86_64] [--clean]"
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
STAMP_DIR="${ARCH_BUILD}/stamps"
CROSS_FILE="${ARCH_BUILD}/macos-${ARCH}.cross"

if [ "${CLEAN}" = "1" ]; then
    rm -rf "${STATIC_PREFIX}" "${STAMP_DIR}"
fi

mkdir -p "${SRC_ROOT}" "${STATIC_PREFIX}/lib/pkgconfig" "${OUT_PREFIX}/lib/pkgconfig" "${STAMP_DIR}"

export PATH="${HOST_BIN}:/usr/bin:/bin:/usr/sbin:/sbin"
export MACOSX_DEPLOYMENT_TARGET
export PKG_CONFIG_PATH="${STATIC_PREFIX}/lib/pkgconfig:${OUT_PREFIX}/lib/pkgconfig"
export PKG_CONFIG_LIBDIR="${STATIC_PREFIX}/lib/pkgconfig:${OUT_PREFIX}/lib/pkgconfig"

write_meson_cross_file "${ARCH}" "${HOST_BIN}" "${STATIC_PREFIX}" "${CROSS_FILE}"
MESON_ARCH_ARGS=()
if [ "${ARCH}" != "${HOST_ARCH}" ]; then
    MESON_ARCH_ARGS=(--cross-file "${CROSS_FILE}")
fi

export CC="/usr/bin/clang"
export CXX="/usr/bin/clang++"
export CFLAGS="-arch ${ARCH} -mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET} -O3 -I${STATIC_PREFIX}/include"
export CXXFLAGS="-arch ${ARCH} -mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET} -O3 -I${STATIC_PREFIX}/include"
export LDFLAGS="-arch ${ARCH} -mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET} -L${STATIC_PREFIX}/lib -Wl,-headerpad_max_install_names"

# ---------------------------------------------------------------------------
# 1. Static internal sub-dependencies (linked into FFmpeg and libass)
# ---------------------------------------------------------------------------

if [ ! -f "${STAMP_DIR}/dav1d-${DAV1D_VER}.done" ]; then
    log "[subdeps:${ARCH}] Building static dav1d ${DAV1D_VER}..."
    tb="$(fetch_tarball "${DAV1D_URL}" "dav1d-${DAV1D_VER}.tar.gz")"
    src="${SRC_ROOT}/dav1d-${DAV1D_VER}"
    extract_tarball "${tb}" "${src}"
    meson setup "${src}/_build" "${src}" \
        ${MESON_ARCH_ARGS[@]+"${MESON_ARCH_ARGS[@]}"} \
        --prefix="${STATIC_PREFIX}" --libdir=lib --buildtype=release \
        -Ddefault_library=static \
        -Denable_tools=false -Denable_tests=false -Denable_examples=false -Denable_docs=false \
        -Denable_asm=true
    meson compile -C "${src}/_build" -j "${CPU_COUNT}"
    meson install -C "${src}/_build"
    touch "${STAMP_DIR}/dav1d-${DAV1D_VER}.done"
fi

if [ ! -f "${STAMP_DIR}/openssl-${OPENSSL_VER}.done" ]; then
    log "[subdeps:${ARCH}] Building static OpenSSL ${OPENSSL_VER}..."
    tb="$(fetch_tarball "${OPENSSL_URL}" "openssl-${OPENSSL_VER}.tar.gz")"
    src="${SRC_ROOT}/openssl-${OPENSSL_VER}"
    extract_tarball "${tb}" "${src}"
    ossl_target="darwin64-arm64-cc"
    [ "${ARCH}" = "x86_64" ] && ossl_target="darwin64-x86_64-cc"
    (
        cd "${src}"
        ./Configure "${ossl_target}" \
            --prefix="${STATIC_PREFIX}" \
            --libdir=lib \
            no-shared no-apps no-tests no-docs no-dso \
            "-arch ${ARCH}" "-mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET}"
        make -j "${CPU_COUNT}" build_libs
        make install_dev
    )
    touch "${STAMP_DIR}/openssl-${OPENSSL_VER}.done"
fi

if [ ! -f "${STAMP_DIR}/freetype-${FREETYPE_VER}.done" ]; then
    log "[subdeps:${ARCH}] Building static FreeType ${FREETYPE_VER}..."
    tb="$(fetch_tarball "${FREETYPE_URL}" "freetype-${FREETYPE_VER}.tar.xz")"
    src="${SRC_ROOT}/freetype-${FREETYPE_VER}"
    extract_tarball "${tb}" "${src}"
    meson setup "${src}/_build" "${src}" \
        ${MESON_ARCH_ARGS[@]+"${MESON_ARCH_ARGS[@]}"} \
        --prefix="${STATIC_PREFIX}" --libdir=lib --buildtype=release \
        -Ddefault_library=static \
        -Dbrotli=disabled -Dbzip2=disabled -Dharfbuzz=disabled -Dhvf=disabled -Dpng=disabled -Dzlib=system -Dtests=disabled
    meson compile -C "${src}/_build" -j "${CPU_COUNT}"
    meson install -C "${src}/_build"
    touch "${STAMP_DIR}/freetype-${FREETYPE_VER}.done"
fi

if [ ! -f "${STAMP_DIR}/fribidi-${FRIBIDI_VER}.done" ]; then
    log "[subdeps:${ARCH}] Building static FriBidi ${FRIBIDI_VER}..."
    tb="$(fetch_tarball "${FRIBIDI_URL}" "fribidi-${FRIBIDI_VER}.tar.xz")"
    src="${SRC_ROOT}/fribidi-${FRIBIDI_VER}"
    extract_tarball "${tb}" "${src}"
    meson setup "${src}/_build" "${src}" \
        ${MESON_ARCH_ARGS[@]+"${MESON_ARCH_ARGS[@]}"} \
        --prefix="${STATIC_PREFIX}" --libdir=lib --buildtype=release \
        -Ddefault_library=static \
        -Ddocs=false -Dbin=false -Dtests=false
    meson compile -C "${src}/_build" -j "${CPU_COUNT}"
    meson install -C "${src}/_build"
    touch "${STAMP_DIR}/fribidi-${FRIBIDI_VER}.done"
fi

if [ ! -f "${STAMP_DIR}/harfbuzz-${HARFBUZZ_VER}.done" ]; then
    log "[subdeps:${ARCH}] Building static HarfBuzz ${HARFBUZZ_VER}..."
    tb="$(fetch_tarball "${HARFBUZZ_URL}" "harfbuzz-${HARFBUZZ_VER}.tar.xz")"
    src="${SRC_ROOT}/harfbuzz-${HARFBUZZ_VER}"
    extract_tarball "${tb}" "${src}"
    meson setup "${src}/_build" "${src}" \
        ${MESON_ARCH_ARGS[@]+"${MESON_ARCH_ARGS[@]}"} \
        --prefix="${STATIC_PREFIX}" --libdir=lib --buildtype=release \
        -Ddefault_library=static \
        -Dtests=disabled -Ddocs=disabled -Dutilities=disabled \
        -Dglib=disabled -Dgobject=disabled -Dcairo=disabled -Dicu=disabled -Dgraphite2=disabled \
        -Dcoretext=enabled -Dfreetype=enabled
    meson compile -C "${src}/_build" -j "${CPU_COUNT}"
    meson install -C "${src}/_build"
    touch "${STAMP_DIR}/harfbuzz-${HARFBUZZ_VER}.done"
fi

if [ ! -f "${STAMP_DIR}/libunibreak-${LIBUNIBREAK_VER}.done" ]; then
    log "[subdeps:${ARCH}] Building static libunibreak ${LIBUNIBREAK_VER}..."
    tb="$(fetch_tarball "${LIBUNIBREAK_URL}" "libunibreak-${LIBUNIBREAK_VER}.tar.gz")"
    src="${SRC_ROOT}/libunibreak-${LIBUNIBREAK_VER}"
    extract_tarball "${tb}" "${src}"
    triple="$(gnu_host_triple "${ARCH}")"
    (
        cd "${src}"
        ./configure \
            --prefix="${STATIC_PREFIX}" \
            --libdir="${STATIC_PREFIX}/lib" \
            --host="${triple}" \
            --disable-shared --enable-static \
            CC="/usr/bin/clang" \
            CFLAGS="-arch ${ARCH} -mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET} -O3 -fPIC" \
            LDFLAGS="-arch ${ARCH} -mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET}"
        make -j "${CPU_COUNT}"
        make install
    )
    touch "${STAMP_DIR}/libunibreak-${LIBUNIBREAK_VER}.done"
fi

# ---------------------------------------------------------------------------
# 2. Shared Donby media libraries (libass, libudfread, libbluray)
# ---------------------------------------------------------------------------

if [ ! -f "${STAMP_DIR}/libass-${LIBASS_VER}.done" ]; then
    log "[subdeps:${ARCH}] Building shared libass ${LIBASS_VER} (CoreText, static subdeps)..."
    tb="$(fetch_tarball "${LIBASS_URL}" "libass-${LIBASS_VER}.tar.xz")"
    src="${SRC_ROOT}/libass-${LIBASS_VER}"
    extract_tarball "${tb}" "${src}"
    # libharfbuzz.a is C++ and CoreText requires ApplicationServices/CoreFoundation.
    meson setup "${src}/_build" "${src}" \
        ${MESON_ARCH_ARGS[@]+"${MESON_ARCH_ARGS[@]}"} \
        --prefix="${OUT_PREFIX}" --libdir=lib --buildtype=release \
        -Ddefault_library=shared \
        -Dcoretext=enabled -Dfontconfig=disabled -Ddirectwrite=disabled \
        -Dasm=enabled -Dtest=disabled -Dprofile=disabled -Dcompare=disabled \
        -Dfuzz=disabled -Dcheckasm=disabled \
        -Dc_link_args="['-arch', '${ARCH}', '-mmacosx-version-min=${MACOSX_DEPLOYMENT_TARGET}', '-L${STATIC_PREFIX}/lib', '-lc++', '-Wl,-headerpad_max_install_names']"
    meson compile -C "${src}/_build" -j "${CPU_COUNT}"
    meson install -C "${src}/_build"
    touch "${STAMP_DIR}/libass-${LIBASS_VER}.done"
fi

if [ ! -f "${STAMP_DIR}/libudfread-${LIBUDFREAD_VER}.done" ]; then
    log "[subdeps:${ARCH}] Building shared libudfread ${LIBUDFREAD_VER}..."
    tb="$(fetch_tarball "${LIBUDFREAD_URL}" "libudfread-${LIBUDFREAD_VER}.tar.gz")"
    src="${SRC_ROOT}/libudfread-${LIBUDFREAD_VER}"
    extract_tarball "${tb}" "${src}"
    meson setup "${src}/_build" "${src}" \
        ${MESON_ARCH_ARGS[@]+"${MESON_ARCH_ARGS[@]}"} \
        --prefix="${OUT_PREFIX}" --libdir=lib --buildtype=release \
        -Ddefault_library=shared
    meson compile -C "${src}/_build" -j "${CPU_COUNT}"
    meson install -C "${src}/_build"
    touch "${STAMP_DIR}/libudfread-${LIBUDFREAD_VER}.done"
fi

if [ ! -f "${STAMP_DIR}/libbluray-${LIBBLURAY_VER}.done" ]; then
    log "[subdeps:${ARCH}] Building shared libbluray ${LIBBLURAY_VER}..."
    tb="$(fetch_tarball "${LIBBLURAY_URL}" "libbluray-${LIBBLURAY_VER}.tar.xz")"
    src="${SRC_ROOT}/libbluray-${LIBBLURAY_VER}"
    extract_tarball "${tb}" "${src}"
    meson setup "${src}/_build" "${src}" \
        ${MESON_ARCH_ARGS[@]+"${MESON_ARCH_ARGS[@]}"} \
        --prefix="${OUT_PREFIX}" --libdir=lib --buildtype=release \
        -Ddefault_library=shared \
        -Denable_tools=false -Denable_examples=false -Denable_docs=false \
        -Dbdj_jar=disabled -Dembed_udfread=false \
        -Dfreetype=disabled -Dfontconfig=disabled -Dlibxml2=disabled
    meson compile -C "${src}/_build" -j "${CPU_COUNT}"
    meson install -C "${src}/_build"
    touch "${STAMP_DIR}/libbluray-${LIBBLURAY_VER}.done"
fi

log "[subdeps:${ARCH}] Complete."
