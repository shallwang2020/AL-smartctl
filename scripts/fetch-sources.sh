#!/bin/sh
# Fetch the pinned upstream sources needed to build smartctl.
#
#   smartmontools 7.5   -- official GitHub tag RELEASE_7_5 (codeload)
#   AOSP bionic         -- github.com/android/platform_bionic @
#                          61b82c36 (2024-07-16, the NDK r27 date)
#   Zig 0.17.1          -- PyPI ziglang wheel (LLVM-based C/C++ compiler)
#
# Usage: fetch-sources.sh [download-dir]      (default: ./work/downloads)
# This script reads no proxy/host environment variables and writes none.
set -eu

DL=${1:-$PWD/work/downloads}
mkdir -p "$DL"

# --- smartmontools 7.5 (official GitHub release tag) ---------------------
if [ ! -f "$DL/smartmontools-7.5.tar.gz" ]; then
  curl -fL -o "$DL/smartmontools-7.5.tar.gz" \
    https://codeload.github.com/smartmontools/smartmontools/tar.gz/refs/tags/RELEASE_7_5
fi
echo "ef721052992f2f6a57b369da625abd8dc30417e7a1e7234857619f8fc43fd4bc  $DL/smartmontools-7.5.tar.gz" \
  | sha256sum -c - >/dev/null \
  || { echo "smartmontools-7.5.tar.gz SHA-256 mismatch" >&2; exit 1; }
if [ ! -d "$DL/smartmontools-RELEASE_7_5" ]; then
  tar -xzf "$DL/smartmontools-7.5.tar.gz" -C "$DL"
fi

# --- AOSP bionic @ NDK r27 date -----------------------------------------
if [ ! -d "$DL/platform_bionic" ]; then
  git clone --depth 1 https://github.com/android/platform_bionic.git \
    "$DL/platform_bionic"
  cd "$DL/platform_bionic"
  git fetch --depth 1 origin 61b82c36e6a95537bf8d3e509c3b21db5c30fa8b
  git checkout --quiet FETCH_HEAD
  cd - >/dev/null
fi

# --- Zig 0.17.1 (PyPI) ----------------------------------------------------
if [ ! -x "$DL/ziglang/zig" ]; then
  pip3 install --target="$DL/pyzig" ziglang==0.17.1
  ln -sfn "$DL/pyzig/ziglang" "$DL/ziglang"
fi

cat <<EOF
Sources ready:
  SMARTMONTOOLS_SRC=$DL/smartmontools-RELEASE_7_5/smartmontools
  BIONIC_SRC=$DL/platform_bionic
  ZIG=$DL/ziglang/zig
EOF
