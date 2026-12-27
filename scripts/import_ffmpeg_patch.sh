#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

if [ "$#" -lt 2 ] || [ "$#" -gt 3 ]; then
    cat <<EOF >&2
Usage: $0 <upstream|donby> <git-rev-range> [ffmpeg-repo]

Examples:
  $0 upstream origin/master..fix-rgb2rgb-unaligned-load
  $0 donby origin/master..donby-custom-hook /Users/don/git/FFmpeg

Exports commits from the local FFmpeg git repository into patches/ffmpeg/<bucket>/
and registers them in patches/ffmpeg/series.
EOF
    exit 2
fi

BUCKET="$1"
REV_RANGE="$2"
FFMPEG_REPO="${3:-${FFMPEG_REPO:-/Users/don/git/FFmpeg}}"

case "${BUCKET}" in
    upstream|donby) ;;
    *)
        echo "ERROR: Bucket must be 'upstream' or 'donby' (got '${BUCKET}')." >&2
        exit 1
        ;;
esac

[ -d "${FFMPEG_REPO}/.git" ] || {
    echo "ERROR: Not a git repository: ${FFMPEG_REPO}" >&2
    exit 1
}

OUT_DIR="${REPO_ROOT}/patches/ffmpeg/${BUCKET}"
SERIES_FILE="${REPO_ROOT}/patches/ffmpeg/series"
mkdir -p "${OUT_DIR}"

generated="$(git -C "${FFMPEG_REPO}" format-patch --no-signature -o "${OUT_DIR}" "${REV_RANGE}")"
if [ -z "${generated}" ]; then
    echo "ERROR: No commits found in range '${REV_RANGE}'." >&2
    exit 1
fi

while IFS= read -r abs_patch; do
    [ -z "${abs_patch}" ] && continue
    rel_entry="${BUCKET}/$(basename "${abs_patch}")"
    if ! grep -Fxq "${rel_entry}" "${SERIES_FILE}" 2>/dev/null; then
        printf '%s\n' "${rel_entry}" >> "${SERIES_FILE}"
        echo "==> Added to series: ${rel_entry}"
    else
        echo "==> Updated existing patch in series: ${rel_entry}"
    fi
done <<< "${generated}"
