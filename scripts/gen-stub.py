#!/usr/bin/env python3
"""Generate a link-time-only stub shared library from a Bionic .map.txt.

Usage: gen-stub.py <map.txt> <arch> <api-level> <output.S>

The output assembly file defines every exported symbol of the library
as an empty function (or a zeroed object for '# var' entries), filtered
by the ``introduced=`` annotations for the requested API level.

The resulting .so contains no real code.  It exists only so that the
linker can record DT_NEEDED / undefined-symbol entries -- exactly like
the stub libraries shipped in the Android NDK sysroot.  At run time
the real /system/lib/libc.so (etc.) supplies the implementations.
"""
import re
import sys

# Symbols already defined by crtbegin_so.o / crtbegin_dynamic.o when a
# shared library is linked; duplicating them would clash.
EXCLUDE = {'pthread_atfork', '__dso_handle', 'atexit',
           '__atexit_handler_wrapper'}


def parse(path, arch, api):
    syms, seen = [], set()
    for raw in open(path):
        m = re.match(r'\s*([A-Za-z_][A-Za-z0-9_]*);(.*)$', raw)
        if not m:
            continue
        name, rest = m.groups()
        if name in EXCLUDE:
            continue
        for a, n in re.findall(r'introduced(?:-([A-Za-z0-9_]+))?=(\d+)', rest):
            if a in ('', arch) and int(n) > api:
                break
        else:
            if name not in seen:
                seen.add(name)
                syms.append((name, '# var' in rest))
    return syms


def main():
    if len(sys.argv) != 5:
        sys.exit('usage: gen-stub.py <map.txt> <arch> <api-level> <output.S>')
    path, arch, api, out = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4]
    syms = parse(path, arch, api)
    with open(out, 'w') as f:
        f.write('\t.text\n')
        for name, is_var in syms:
            f.write('\t.global %s\n' % name)
            if is_var:
                f.write('\t.type %s, @object\n%s:\n\t.zero 8\n' % (name, name))
            else:
                f.write('\t.type %s, @function\n%s:\n\tret\n\t.size %s, .-%s\n'
                        % (name, name, name, name))
    print('%s: %d symbols (arch=%s api=%d)' % (out, len(syms), arch, api))


if __name__ == '__main__':
    main()
