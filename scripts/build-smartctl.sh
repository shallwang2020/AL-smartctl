#!/bin/sh
# Build smartctl for one Android ABI (or, with --host, natively).
#
# Usage:
#   build-smartctl.sh <aarch64-linux-android|x86_64-linux-android> [api]
#   build-smartctl.sh --host <build-dir>     # native smoke test
#
# Environment:
#   SMARTMONTOOLS_SRC   unpacked smartmontools-7.5 source dir (required)
#   BIONIC_SRC          AOSP bionic checkout (required for Android)
#   ZIG                 path to the zig binary (required for Android)
#   BUILD_ROOT          scratch dir (default: ./work)
#   DIST_DIR            output dir (default: ./dist)
#
# No proxy / host-environment variables are read or embedded.
set -eu

die() { echo "build-smartctl.sh: $*" >&2; exit 1; }

BUILD_ROOT=${BUILD_ROOT:-$PWD/work}
DIST_DIR=${DIST_DIR:-$PWD/dist}
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

if [ "${1:-}" = "--host" ]; then
  # Native build with the system C++ compiler: only used to smoke-test
  # the generated config.h.  Produces $2/smartctl-host.
  [ -n "${SMARTMONTOOLS_SRC:-}" ] || die "SMARTMONTOOLS_SRC not set"
  OUT=${2:?usage: build-smartctl.sh --host <dir>}
  mkdir -p "$OUT"
  python3 "$SCRIPT_DIR/gen-config.py" x86_64-pc-linux-gnu 34 "$OUT/config.h"
  sed -i 's/^#define HAVE_LINUX_COMPILER_H 1/\/\/ no linux\/compiler.h on this host/' "$OUT/config.h"
  (cd "$SMARTMONTOOLS_SRC" && ./getversion.sh -i > "$OUT/svnversion.h") \
      || printf '/* svnversion.h (fallback) */\n' > "$OUT/svnversion.h"
  SRCS="smartctl.cpp atacmdnames.cpp atacmds.cpp ataidentify.cpp ataprint.cpp \
dev_ata_cmd_set.cpp dev_intelliprop.cpp dev_interface.cpp dev_jmb39x_raid.cpp \
farmcmds.cpp farmprint.cpp json.cpp knowndrives.cpp nvmecmds.cpp nvmeprint.cpp \
scsicmds.cpp scsiata.cpp scsinvme.cpp scsiprint.cpp utility.cpp os_linux.cpp \
cciss.cpp dev_areca.cpp"
  OBJS=""
  for f in $SRCS; do
    o=$OUT/${f%.cpp}.o
    g++ -std=c++17 -O1 -DHAVE_CONFIG_H \
        -DSMARTMONTOOLS_SYSCONFDIR='"/etc"' \
        -DSMARTMONTOOLS_SMARTDSCRIPTDIR='"/etc"' \
        -I"$OUT" -I"$SMARTMONTOOLS_SRC" -c "$SMARTMONTOOLS_SRC/$f" -o "$o"
    OBJS="$OBJS $o"
  done
  g++ -std=c++17 -O1 $OBJS -o "$OUT/smartctl-host" -pthread
  echo "host build OK: $OUT/smartctl-host"
  exit 0
fi

TRIPLE=${1:?usage: build-smartctl.sh <triple> [api-level]}
API=${2:-26}
[ -n "${SMARTMONTOOLS_SRC:-}" ] || die "SMARTMONTOOLS_SRC not set"
[ -n "${BIONIC_SRC:-}" ] || die "BIONIC_SRC not set"
[ -n "${ZIG:-}" ] || die "ZIG not set"
[ -x "$ZIG" ] || die "ZIG is not executable: $ZIG"

WORK=$BUILD_ROOT/$TRIPLE
SYSROOT=$WORK/sysroot
mkdir -p "$WORK" "$DIST_DIR"

# 1. Bionic sysroot for this ABI.
if [ ! -f "$SYSROOT/usr/lib/$TRIPLE/$API/libc.so" ]; then
  sh "$SCRIPT_DIR/build-sysroot.sh" "$TRIPLE" "$API" "$BIONIC_SRC" "$ZIG" "$SYSROOT"
fi

# 2. config.h (configure-equivalent; see gen-config.py) + svnversion.h.
python3 "$SCRIPT_DIR/gen-config.py" "$TRIPLE" "$API" "$WORK/config.h"
(cd "$SMARTMONTOOLS_SRC" && ./getversion.sh -i > "$WORK/svnversion.h") \
    || printf '/* svnversion.h (fallback) */\n' > "$WORK/svnversion.h"

# 2b. Build from a private copy of the sources so Android patches can
#     be applied without touching the pristine upstream checkout.
#     (patches/android-glob-pre28.patch: Bionic has no glob() before
#     API 28, so get_dev_list enumerates directories instead.)
SRC_COPY=$WORK/src
rm -rf "$SRC_COPY"
cp -a "$SMARTMONTOOLS_SRC" "$SRC_COPY"
(cd "$SRC_COPY" && patch -p1 --silent < "$SCRIPT_DIR/../patches/android-glob-pre28.patch")

# 3. zig build: one module, all smartctl sources, link_libc + link_libcpp.
#    The sources are exactly smartctl_SOURCES + os_deps from
#    smartmontools 7.5 Makefile.am (smartctl only, no smartd).
REL_SRC=src
cat > "$WORK/build.zig" <<EOF
const std = @import("std");
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});
    const mod = b.createModule(.{
        .root_source_file = b.path("stub.zig"),
        .target = target,
        .optimize = optimize,
        .link_libc = true,
        .link_libcpp = true,
    });
    mod.addIncludePath(b.path("."));
    mod.addIncludePath(b.path("$REL_SRC"));
    mod.addCSourceFiles(.{
        .files = &.{
            "smartctl.cpp", "atacmdnames.cpp", "atacmds.cpp",
            "ataidentify.cpp", "ataprint.cpp", "dev_ata_cmd_set.cpp",
            "dev_intelliprop.cpp", "dev_interface.cpp",
            "dev_jmb39x_raid.cpp", "farmcmds.cpp", "farmprint.cpp",
            "json.cpp", "knowndrives.cpp", "nvmecmds.cpp",
            "nvmeprint.cpp", "scsicmds.cpp", "scsiata.cpp",
            "scsinvme.cpp", "scsiprint.cpp", "utility.cpp",
            "os_linux.cpp", "cciss.cpp", "dev_areca.cpp",
        },
        .root = b.path("$REL_SRC"),
        .flags = &.{
            "-std=c++17", "-DHAVE_CONFIG_H",
            "-DSMARTMONTOOLS_SYSCONFDIR=\\"/etc\\"",
            "-DSMARTMONTOOLS_SMARTDSCRIPTDIR=\\"/etc\\"",
            "-D_GNU_SOURCE",
            // zig build-exe defaults to -Werror; two upstream warnings
            // are intentional (build-date banner, snprintf self-test).
            "-Wno-error=date-time", "-Wno-error=format-truncation",
            // Rename the C++ main() so Zig can provide its own entry
            // point; the shim below calls it by its mangled name
            // (_Z13smartctl_mainiPPc for int smartctl_main(int, char**)).
            "-Dmain=smartctl_main",
        },
    });
    const exe = b.addExecutable(.{ .name = "smartctl", .root_module = mod });
    // Android 15+ devices may use 16 KiB pages; keep LOAD segments
    // 16 KiB aligned on both ABIs (aarch64 already defaults to this).
    exe.link_z_max_page_size = 16384;
    b.installArtifact(exe);
}
EOF
cat > "$WORK/stub.zig" <<'ZIGEOF'
const smartctl_main = @extern(*const fn(c_int, [*][*]u8) callconv(.c) c_int, .{ .name = "_Z13smartctl_mainiPPc" });
pub fn main(init: @import("std").process.Init.Minimal) void {
    const args = init.args.vector;
    var argv: [64]?[*]u8 = undefined;
    for (&argv) |*p| p.* = null;
    const n = @min(args.len, argv.len - 1);
    for (args[0..n], 0..) |a, i| argv[i] = @constCast(@ptrCast(a));
    const rc = smartctl_main(@intCast(n), @ptrCast(&argv));
    @import("std").process.exit(@intCast(rc));
}
ZIGEOF

rm -rf "$WORK/zig-out" "$WORK/.zig-cache"
(cd "$WORK" && "$ZIG" build -Dtarget="$TRIPLE.$API" -Doptimize=ReleaseSmall \
    --libc "$SYSROOT/android-libc-$TRIPLE.txt" -j2)

OUT_BIN=$DIST_DIR/smartctl-$TRIPLE
cp "$WORK/zig-out/bin/smartctl" "$OUT_BIN"
chmod 755 "$OUT_BIN"
echo "built: $OUT_BIN"
