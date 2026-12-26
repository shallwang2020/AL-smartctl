#!/usr/bin/env bash
set -Eeuo pipefail

# Surface the failing command in GitHub Actions annotations when this
# script is used by CI.  This also makes local failures easier to diagnose.
trap 'rc=$?; echo "::error::build-android.sh failed (exit $rc) at ${BASH_SOURCE[0]}:${LINENO}: $BASH_COMMAND" >&2; exit $rc' ERR

usage() {
  echo "Usage: ANDROID_NDK_ROOT=/path/to/ndk $0 <x86_64|arm64-v8a>" >&2
  exit 2
}

[[ $# -eq 1 ]] || usage
abi=$1
case "$abi" in
  x86_64)
    target=x86_64-linux-android
    ;;
  arm64-v8a)
    target=aarch64-linux-android
    ;;
  *)
    usage
    ;;
esac

ndk_root=${ANDROID_NDK_ROOT:-${ANDROID_NDK_HOME:-}}
[[ -n "$ndk_root" && -d "$ndk_root" ]] || {
  echo "Set ANDROID_NDK_ROOT to an installed Android NDK directory." >&2
  exit 1
}
ndk_root=$(cd "$ndk_root" && pwd)
toolchain="$ndk_root/toolchains/llvm/prebuilt/linux-x86_64"
[[ -x "$toolchain/bin/llvm-ar" ]] || {
  echo "Android NDK Linux x86_64 LLVM toolchain not found under $ndk_root." >&2
  exit 1
}

repo_root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
work_dir=$(mktemp -d "${TMPDIR:-/tmp}/smartctl-android.XXXXXX")
trap 'rm -rf "$work_dir"' EXIT

archive="$work_dir/smartmontools-7.5.tar.gz"
curl -fL --retry 3 \
  https://github.com/smartmontools/smartmontools/releases/download/RELEASE_7_5/smartmontools-7.5.tar.gz \
  -o "$archive"
echo "690b83ca331378da9ea0d9d61008c4b22dde391387b9bbad7f29387f2595f76e  $archive" \
  | sha256sum --check --status || {
  echo "smartmontools source archive SHA-256 mismatch." >&2
  exit 1
}
tar -xzf "$archive" -C "$work_dir"

# Bionic added glob()/globfree() in API 28.  The CI targets API 26,
# so apply the same compatibility patch used by the local Android build.
(
  cd "$work_dir/smartmontools-7.5"
  patch -p1 --silent < "$repo_root/patches/android-glob-pre28.patch"
)

build_dir="$work_dir/build-$abi"
mkdir -p "$build_dir"
cd "$build_dir"

export CC="$toolchain/bin/${target}26-clang"
export CXX="$toolchain/bin/${target}26-clang++"
export AR="$toolchain/bin/llvm-ar"
export RANLIB="$toolchain/bin/llvm-ranlib"
export STRIP="$toolchain/bin/llvm-strip"
export CFLAGS="-O2 -DNDEBUG -fPIE -ffunction-sections -fdata-sections"
export CXXFLAGS="$CFLAGS -static-libstdc++"
export LDFLAGS="-pie -Wl,--gc-sections -Wl,-z,relro,-z,now"

"$work_dir/smartmontools-7.5/configure" \
  --build="$("$work_dir/smartmontools-7.5/config.guess")" \
  --host="$target" \
  --prefix=/usr \
  --with-initscriptdir=no \
  --with-libcap-ng=no \
  --with-libsystemd=no
make -j2 smartctl

output_dir="$repo_root/dist/android/$abi"
mkdir -p "$output_dir"
install -m 0755 smartctl "$output_dir/smartctl"

readelf="$toolchain/bin/llvm-readelf"
"$readelf" -h "$output_dir/smartctl" | grep -q 'Type:.*DYN' || {
  echo "Output is not a position-independent ELF executable." >&2
  exit 1
}
"$readelf" -l "$output_dir/smartctl" | grep -q '/system/bin/linker64' || {
  echo "Output does not use the Android 64-bit system linker." >&2
  exit 1
}
if "$readelf" -d "$output_dir/smartctl" | grep -E 'NEEDED.*(libc\+\+_shared|libstdc\+\+)' ; then
  echo "Output unexpectedly depends on an extra C++ runtime library." >&2
  exit 1
fi

echo "Built $output_dir/smartctl"
"$readelf" -h "$output_dir/smartctl" | grep -E 'Class:|Machine:|Type:'
"$readelf" -d "$output_dir/smartctl" | grep NEEDED || true
