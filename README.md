# donby-deps

Minimal, LGPL-clean macOS (`arm64` and `x86_64`, `minos <= 13.0`) prebuilt media dependencies for [Donby](https://github.com/DonJone/Donby).

## What This Repository Builds

Only the 8 shared libraries that Donby links directly are exposed under `donby-prefix/lib`:

- FFmpeg (`libavformat`, `libavcodec`, `libavutil`, `libswresample`, `libswscale`)
  - Pure LGPLv3 (`--enable-version3`, no `--enable-gpl`; cleanly compatible with static OpenSSL 3.5 Apache-2.0).
  - VideoToolbox + AudioToolbox hardware acceleration.
  - Static `libdav1d` (AV1 software decode) and static `OpenSSL 3.5 LTS` (`SSL_CERT_FILE` / `ca_file` TLS).
  - Trimmed encoders (`aac`, `h264_videotoolbox`) and muxers (`mpegts`, `mp4`); `avfilter`, `avdevice`, and CLI tools disabled.
- `libass` (CoreText backend; static `freetype`, `fribidi`, `harfbuzz`, `libunibreak`; no `fontconfig`).
- `libudfread` and `libbluray`.

All internal sub-dependencies are compiled statically and linked into the 8 shared libraries so `Donby.app/Contents/Frameworks` stays small (~8 dylibs instead of 60+) with zero `/opt/homebrew` or `/usr/local` references.

## Local Build Prerequisites

Build tools only (strictly excluded from target library search paths):

```bash
brew install meson ninja pkg-config nasm
```

## Build Commands

```bash
# Build native arm64 (or current host arch)
./scripts/build_all.sh --arch arm64

# Cross-compile x86_64 on Apple Silicon (zero Rosetta)
./scripts/build_all.sh --arch x86_64

# Build and package both architectures into dist/*.tar.xz + SHA256SUMS.txt
./scripts/build_all.sh --arch all --package

# Test a local FFmpeg working tree without editing versions.env
./scripts/build_all.sh --arch arm64 --ffmpeg-src /Users/don/git/FFmpeg
```

## Patch Workflow with `/Users/don/git/FFmpeg`

Keep `/Users/don/git/FFmpeg` clean for upstream FFmpeg PRs. When a PR benefits Donby before upstream releases it:

```bash
# Export an upstream PR branch into patches/ffmpeg/upstream/ and register it in series
./scripts/import_ffmpeg_patch.sh upstream origin/master..fix-my-optimization

# Export a Donby-only patch (cannot be upstreamed) into patches/ffmpeg/donby/
./scripts/import_ffmpeg_patch.sh donby origin/master..donby-custom-hook
```

Remove entries from `patches/ffmpeg/series` and delete the `.patch` file once upstream FFmpeg ships a release that includes the fix.

## Release Automation

Push a tag matching `v*` (or trigger `.github/workflows/build.yml` manually) to build both `arm64` and `x86_64` on `macos-26`, verify Mach-O compatibility (`minos <= 13.0`, zero Homebrew/libhvf refs), and publish the release tarballs with `SHA256SUMS.txt`.
