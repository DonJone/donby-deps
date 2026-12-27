#!/usr/bin/env python3
"""Normalize @rpath install names, build donby-prefix, and verify Mach-O compatibility."""

from collections import deque
import os
import struct
import subprocess
import sys

MH_MAGIC_64 = 0xFEEDFACF
MH_CIGAM_64 = 0xCFFAEDFE
FAT_MAGIC = 0xCAFEBABE
FAT_CIGAM = 0xBEBAFECA

CPU_TYPE_X86_64 = 0x01000007
CPU_TYPE_ARM64 = 0x0100000C
CPU_NAME_MAP = {
    CPU_TYPE_X86_64: "x86_64",
    CPU_TYPE_ARM64: "arm64",
}

LC_LOAD_DYLIB = 0xC
LC_ID_DYLIB = 0xD
LC_LOAD_WEAK_DYLIB = 0x80000018
LC_REEXPORT_DYLIB = 0x8000001F
LC_LAZY_LOAD_DYLIB = 0x20
LC_LOAD_UPWARD_DYLIB = 0x80000023
LC_VERSION_MIN_MACOSX = 0x24
LC_BUILD_VERSION = 0x32
LC_RPATH = 0x8000001C

DYLIB_LOAD_CMDS = {
    LC_LOAD_DYLIB,
    LC_LOAD_WEAK_DYLIB,
    LC_REEXPORT_DYLIB,
    LC_LAZY_LOAD_DYLIB,
    LC_LOAD_UPWARD_DYLIB,
}

REQUIRED_HEADERS = (
    "libavformat/avformat.h",
    "libavcodec/avcodec.h",
    "libavutil/avutil.h",
    "libswresample/swresample.h",
    "libswscale/swscale.h",
    "ass/ass.h",
    "libbluray/bluray.h",
    "udfread/udfread.h",
)

REQUIRED_HEADER_DIRS = (
    "libavformat",
    "libavcodec",
    "libavutil",
    "libswresample",
    "libswscale",
    "ass",
    "libbluray",
    "udfread",
)

REQUIRED_LIBS = (
    "avformat",
    "avcodec",
    "avutil",
    "swresample",
    "swscale",
    "ass",
    "bluray",
    "udfread",
)


def parse_macho(path: str) -> dict:
    with open(path, "rb") as f:
        data = f.read()

    if len(data) < 32:
        raise ValueError(f"Not a Mach-O file: {path}")

    magic = struct.unpack_from("<I", data, 0)[0]
    slices = []
    if magic in (MH_MAGIC_64, MH_CIGAM_64):
        slices.append((0, len(data)))
    elif magic in (FAT_MAGIC, FAT_CIGAM):
        nfat = struct.unpack_from(">I", data, 4)[0]
        for i in range(nfat):
            _, _, offset, size, _ = struct.unpack_from(">IIIII", data, 8 + i * 20)
            slices.append((offset, size))
    else:
        raise ValueError(f"Unsupported Mach-O magic 0x{magic:x} in {path}")

    archs: list[str] = []
    deps: list[str] = []
    id_dylib: str | None = None
    minos_list: list[tuple[int, int, int]] = []

    for offset, _ in slices:
        s_magic = struct.unpack_from("<I", data, offset)[0]
        if s_magic not in (MH_MAGIC_64, MH_CIGAM_64):
            continue
        endian = "<" if s_magic == MH_MAGIC_64 else ">"
        cputype, _, _, ncmds, _ = struct.unpack_from(f"{endian}IIIII", data, offset + 4)
        archs.append(CPU_NAME_MAP.get(cputype, f"0x{cputype:x}"))

        pos = offset + 32
        for _ in range(ncmds):
            cmd, cmdsize = struct.unpack_from(f"{endian}II", data, pos)
            if cmd in DYLIB_LOAD_CMDS or cmd == LC_ID_DYLIB:
                str_off = struct.unpack_from(f"{endian}I", data, pos + 8)[0]
                raw = data[pos + str_off : pos + cmdsize].split(b"\x00", 1)[0]
                name = raw.decode("utf-8", errors="replace")
                if cmd == LC_ID_DYLIB:
                    id_dylib = name
                else:
                    deps.append(name)
            elif cmd == LC_BUILD_VERSION:
                _, minos, _ = struct.unpack_from(f"{endian}III", data, pos + 8)
                minos_list.append(((minos >> 16) & 0xFFFF, (minos >> 8) & 0xFF, minos & 0xFF))
            elif cmd == LC_VERSION_MIN_MACOSX:
                ver = struct.unpack_from(f"{endian}I", data, pos + 8)[0]
                minos_list.append(((ver >> 16) & 0xFFFF, (ver >> 8) & 0xFF, ver & 0xFF))
            pos += cmdsize

    return {
        "archs": sorted(set(archs)),
        "id": id_dylib,
        "deps": deps,
        "minos": minos_list,
    }


def is_system_lib(dep: str) -> bool:
    return dep.startswith(("/usr/lib/", "/System/Library/"))


def normalize_install_names(lib_dir: str) -> None:
    real_dylibs = sorted(
        os.path.join(lib_dir, f)
        for f in os.listdir(lib_dir)
        if f.endswith(".dylib") and not os.path.islink(os.path.join(lib_dir, f))
    )

    # Map every basename and symlink basename in lib_dir to @rpath/<name>
    known_names = {
        f for f in os.listdir(lib_dir) if f.endswith(".dylib")
    }

    for path in real_dylibs:
        info = parse_macho(path)
        base = os.path.basename(path)
        args = ["install_name_tool"]
        changed = False

        desired_id = f"@rpath/{base}"
        if info["id"] != desired_id:
            args.extend(["-id", desired_id])
            changed = True

        for dep in info["deps"]:
            if is_system_lib(dep):
                continue
            dep_base = os.path.basename(dep)
            if dep_base in known_names and dep != f"@rpath/{dep_base}":
                args.extend(["-change", dep, f"@rpath/{dep_base}"])
                changed = True

        if changed:
            args.append(path)
            subprocess.run(args, check=True)


def build_donby_prefix(prefix: str) -> str:
    donby_prefix = os.path.join(prefix, "donby-prefix")
    inc_out = os.path.join(donby_prefix, "include")
    lib_out = os.path.join(donby_prefix, "lib")
    if os.path.exists(donby_prefix):
        subprocess.run(["rm", "-rf", donby_prefix], check=True)
    os.makedirs(inc_out, exist_ok=True)
    os.makedirs(lib_out, exist_ok=True)

    for d in REQUIRED_HEADER_DIRS:
        os.symlink(os.path.join("..", "..", "include", d), os.path.join(inc_out, d))

    lib_dir = os.path.join(prefix, "lib")
    for lib in REQUIRED_LIBS:
        prefix_str = f"lib{lib}"
        for entry in sorted(os.listdir(lib_dir)):
            if entry.endswith(".dylib") and (
                entry == f"{prefix_str}.dylib" or entry.startswith(f"{prefix_str}.")
            ):
                os.symlink(os.path.join("..", "..", "lib", entry), os.path.join(lib_out, entry))

    return donby_prefix


def verify_prefix(prefix: str, target_arch: str, max_minos: int) -> None:
    donby_prefix = os.path.join(prefix, "donby-prefix")
    lib_dir = os.path.join(prefix, "lib")

    for h in REQUIRED_HEADERS:
        hp = os.path.join(donby_prefix, "include", h)
        if not os.path.isfile(hp):
            raise SystemExit(f"ERROR: Missing required header: {hp}")

    roots = []
    for lib in REQUIRED_LIBS:
        p = os.path.join(donby_prefix, "lib", f"lib{lib}.dylib")
        rp = os.path.realpath(p)
        if not os.path.isfile(rp):
            raise SystemExit(f"ERROR: Missing required dylib: {p}")
        roots.append(rp)

    seen: set[str] = set()
    queue: deque[str] = deque(roots)
    seen.update(roots)

    errors: list[str] = []
    highest_minos = (0, 0, 0)

    while queue:
        cur = queue.popleft()
        info = parse_macho(cur)
        base = os.path.basename(cur)

        if target_arch not in info["archs"]:
            errors.append(f"{base}: arch mismatch (got {info['archs']}, expected {target_arch})")

        if not info["minos"]:
            errors.append(f"{base}: missing LC_BUILD_VERSION/LC_VERSION_MIN_MACOSX")
        else:
            for ver in info["minos"]:
                if ver > highest_minos:
                    highest_minos = ver
                if ver[0] > max_minos:
                    errors.append(f"{base}: minos {ver[0]}.{ver[1]} exceeds macOS {max_minos}")

        for dep in info["deps"]:
            if dep == "/usr/lib/libhvf.dylib":
                errors.append(f"{base}: forbidden macOS 26+ dependency {dep}")
                continue
            if dep.startswith(("/opt/homebrew/", "/usr/local/")):
                errors.append(f"{base}: leaked external dependency {dep}")
                continue
            if is_system_lib(dep):
                continue
            if dep.startswith("@rpath/"):
                cand = os.path.realpath(os.path.join(lib_dir, dep[len("@rpath/") :]))
                if not os.path.isfile(cand):
                    errors.append(f"{base}: unresolved @rpath dependency {dep}")
                elif cand not in seen:
                    seen.add(cand)
                    queue.append(cand)
            else:
                errors.append(f"{base}: unexpected non-@rpath dependency {dep}")

    if errors:
        print("ERROR: Mach-O verification failed:", file=sys.stderr)
        for e in errors:
            print(f"  - {e}", file=sys.stderr)
        raise SystemExit(1)

    total_bytes = sum(os.path.getsize(p) for p in seen)
    mb = total_bytes / (1024 * 1024)
    print(
        f"==> Verified {len(seen)} {target_arch} dylibs ({mb:.1f} MB total, "
        f"highest minos={highest_minos[0]}.{highest_minos[1]}, <= macOS {max_minos}, "
        f"zero Homebrew/libhvf refs)."
    )


def main() -> None:
    if len(sys.argv) != 4:
        print(f"Usage: {sys.argv[0]} <prefix> <arm64|x86_64> <max_minos>", file=sys.stderr)
        raise SystemExit(2)

    prefix = os.path.abspath(sys.argv[1])
    target_arch = sys.argv[2]
    max_minos = int(sys.argv[3])

    normalize_install_names(os.path.join(prefix, "lib"))
    build_donby_prefix(prefix)
    verify_prefix(prefix, target_arch, max_minos)


if __name__ == "__main__":
    main()
