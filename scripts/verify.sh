#!/bin/sh
# Verify the built Android smartctl binaries without a device:
# ELF machine/interpreter, dynamic dependencies, API-26 note, 16 KiB
# alignment, and that every undefined symbol is available in the
# API 26 Bionic stub set (i.e. nothing introduced later / glibc-only).
#
# Usage: verify.sh [dist-dir] [bionic-dir]
set -eu

DIST=${1:-$PWD/dist}
BIONIC=${2:-${BIONIC_SRC:-}}

fail=0
check() { # <desc> <ok:0/1>
  if [ "$2" = 0 ]; then echo "  OK   $1"; else echo "  FAIL $1"; fail=1; fi
}

for f in "$DIST"/smartctl-aarch64-linux-android "$DIST"/smartctl-x86_64-linux-android; do
  [ -f "$f" ] || { echo "missing $f"; fail=1; continue; }
  echo "== $f"
  case "$f" in
    *aarch64*) want_machine='AArch64' ;;
    *x86_64*)  want_machine='Advanced Micro Devices X86-64' ;;
  esac
  readelf -h "$f" | grep -q "$want_machine"; check "ELF machine $want_machine" $?
  readelf -h "$f" | grep -q 'Type:.*DYN'; check "PIE (DYN)" $?
  readelf -lW "$f" | grep -q 'Requesting program interpreter: /system/bin/linker64'
  check "interpreter /system/bin/linker64" $?
  readelf -d "$f" | grep -q '(NEEDED).*\[libc.so\]'; check "needs libc.so" $?
  readelf -d "$f" | grep -q '(NEEDED).*\[libdl.so\]'; check "needs libdl.so" $?
  # No other NEEDED entries (in particular no glibc/libstdc++ .so).
  n_needed=$(readelf -d "$f" | grep -c '(NEEDED)' || true)
  [ "$n_needed" -le 2 ]; check "at most 2 NEEDED (got $n_needed)" $?
  # Android API 26 = 0x1a in .note.android.ident
  readelf -n "$f" | grep -q 'description data: 1a 00 00 00'
  check ".note.android.ident API 26" $?
  # >= 16 KiB LOAD alignment (Android 15+ page-size compatibility)
  align=$(readelf -lW "$f" | grep ' LOAD ' | head -1 | awk '{print $NF}')
  case "$align" in 0x4000|0x10000) check "first LOAD aligned $align (>=16KiB)" 0 ;; *) check "first LOAD aligned $align (>=16KiB)" 1 ;; esac
  readelf --dyn-syms "$f" | grep -q 'UND __libc_init'; check "calls __libc_init (Bionic _start)" $?
  strings "$f" | grep -q '^smartctl$'; check "embedded smartctl strings" $?
  strings "$f" | grep -qiE 'glibc|http_proxy|https_proxy' && { check "no glibc/proxy strings" 1; } || check "no glibc/proxy strings" 0
  if [ -n "$BIONIC" ]; then
    python3 - "$f" "$BIONIC" <<'PY' || fail=1
import re, subprocess, sys
sys.path.insert(0, 'scripts')
from importlib.machinery import SourceFileLoader
gen = SourceFileLoader('gen_stub', 'scripts/gen-stub.py').load_module()
arch = 'arm64' if 'aarch64' in sys.argv[1] else 'x86_64'
allowed = set()
for name in ('libc/libc.map.txt', 'libm/libm.map.txt', 'libdl/libdl.map.txt'):
    for n, _v in gen.parse(sys.argv[2] + '/' + name, arch, 26):
        allowed.add(n)
# libc++ / compiler-rt symbols are statically linked, so the dynamic
# undefined list should only contain Bionic API-26 symbols.
out = subprocess.run(['readelf', '-W', '--dyn-syms', sys.argv[1]],
                     capture_output=True, text=True).stdout
und = {l.split()[-1] for l in out.splitlines()
       if ' UND ' in l and l.split()[-1] not in ('', 'main', 'UND')}
extra = sorted(s for s in und if s not in allowed)
print('  undefined symbols: %d, not in API-26 Bionic set: %s' % (len(und), extra[:10]))
sys.exit(1 if extra else 0)
PY
  fi
done
[ "$fail" = 0 ] && echo "ALL CHECKS PASSED" || echo "CHECKS FAILED"
exit $fail
