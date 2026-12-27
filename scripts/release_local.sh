#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=common.sh
source "${SCRIPT_DIR}/common.sh"

VERSION="${DONBY_DEPS_VERSION}"
ARCH_MODE="all"
CLEAN=0

while [ "$#" -gt 0 ]; do
    case "$1" in
        --version) shift; VERSION="${1:-}" ;;
        --arch) shift; ARCH_MODE="${1:-}" ;;
        --clean) CLEAN=1 ;;
        -h|--help)
            cat <<EOF
Usage: $0 [--version <ver>] [--arch all|arm64|x86_64] [--clean]

Locally builds, verifies (minos <= ${MAX_DYLIB_MINOS}, zero Homebrew/libhvf refs),
packages arm64 + x86_64 (zero Rosetta), and uploads the GitHub Release via gh.
Tag format: v<version> (default: v${DONBY_DEPS_VERSION}).
EOF
            exit 0
            ;;
        *)
            if [[ "$1" != -* ]]; then
                VERSION="$1"
            else
                die "Unknown argument: $1"
            fi
            ;;
    esac
    shift
done

VERSION="${VERSION#v}"
TAG="v${VERSION}"

command -v gh >/dev/null 2>&1 || die "gh CLI is required for local release upload."

build_args=(--arch "${ARCH_MODE}" --version "${VERSION}" --package)
[ "${CLEAN}" = "1" ] && build_args+=(--clean)
"${SCRIPT_DIR}/build_all.sh" "${build_args[@]}"

ASSETS=()
for a in arm64 x86_64; do
    f="${DIST_DIR}/donby-deps-${VERSION}-macos-${a}.tar.xz"
    [ -f "${f}" ] && ASSETS+=("${f}")
done
[ "${#ASSETS[@]}" -gt 0 ] || die "No packaged archives found under ${DIST_DIR}."

(
    cd "${DIST_DIR}"
    shasum -a 256 donby-deps-"${VERSION}"-macos-*.tar.xz > SHA256SUMS.txt
)
ASSETS+=("${DIST_DIR}/SHA256SUMS.txt")

log "Pushing main branch..."
git -C "${REPO_ROOT}" push origin main

log "Publishing GitHub Release ${TAG} with ${#ASSETS[@]} assets..."
if gh release view "${TAG}" >/dev/null 2>&1; then
    gh release upload "${TAG}" "${ASSETS[@]}" --clobber
else
    gh release create "${TAG}" "${ASSETS[@]}" \
        --target main \
        --title "donby-deps ${TAG}" \
        --notes "Minimal LGPLv3-clean macOS 13.0+ media dependencies (FFmpeg ${FFMPEG_VER}, dav1d ${DAV1D_VER}, OpenSSL ${OPENSSL_VER}, libass ${LIBASS_VER}, libbluray ${LIBBLURAY_VER}, libudfread ${LIBUDFREAD_VER}). Built and Mach-O verified locally for arm64 and x86_64."
fi

log "Syncing local tag ${TAG} with origin..."
git -C "${REPO_ROOT}" fetch origin tag "${TAG}" --force
git -C "${REPO_ROOT}" tag -f "${TAG}" origin/main
git -C "${REPO_ROOT}" push -f origin "${TAG}"

log "Release published: $(gh release view "${TAG}" --json url -q .url)"
